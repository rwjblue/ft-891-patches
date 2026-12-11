/*
 * Host C99 unit tests for patches/dual-tx-meter (MAIN + PANEL).
 */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "dual_tx_meter.h"

static DualTxMainState make_main(void) {
    DualTxMainState s;
    memset(&s, 0, sizeof(s));
    s.tx_meter_po_bar = 0xc0u;
    s.tx_meter_alc = 0x55u;
    s.tx_meter_swr_bar = 0x33u;
    memset(s.payload_tail, 0xaa, sizeof(s.payload_tail));
    return s;
}

static DualTxPanelState make_panel(void) {
    DualTxPanelState s;
    memset(&s, 0, sizeof(s));
    for (uint8_t idx = 0u; idx < DTM_SCALE_MAX; idx++) {
        for (uint8_t col = 0u; col < DTM_BADGE_W; col++) {
            s.badge_bitmaps[idx][col] =
                (uint8_t)((0x40u | ((idx + 1u) << 3) | (col & 7u)) & 0x7fu);
        }
    }
    /* Sentinel side-badge and gutter bytes that must never be clobbered */
    memset(s.page4, 0x00, sizeof(s.page4));
    for (uint8_t x = 0u; x < 20u; x++) {
        s.page4[x] = 0xa5u;
    }
    s.page4[20] = 0x5au;
    s.page4[40] = 0x3cu;
    s.page4[139] = 0xc3u;
    for (uint8_t x = 140u; x < DTM_LCD_WIDTH; x++) {
        s.page4[x] = 0x5au;
    }
    return s;
}

static void assert_side_regions_untouched(const DualTxPanelState *p) {
    for (uint8_t x = 0u; x < 20u; x++) {
        assert(p->page4[x] == 0xa5u);
    }
    assert(p->page4[20] == 0x5au);
    assert(p->page4[40] == 0x3cu);
    assert(p->page4[139] == 0xc3u);
    for (uint8_t x = 140u; x < DTM_LCD_WIDTH; x++) {
        assert(p->page4[x] == 0x5au);
    }
}

static void test_main_auto_pairing_and_gates(void) {
    /* RX clears offsets 168..169 and still calls stock status badge */
    DualTxMainState s = make_main();
    s.panel_meter_mode_byte = 0x00u; /* PO */
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    dtm_main_hook(&s);
    assert(s.status_badge_calls == 1u);
    assert(s.payload_tail[6] == 0x00u);
    assert(s.payload_tail[7] == 0x00u);

    /* Alignment/service mode stays 100% stock even if TX bit is set */
    s = make_main();
    s.radio_mode_flags = DTM_RADIO_ALIGN_BIT;
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    dtm_main_hook(&s);
    assert(s.payload_tail[6] == 0x00u);
    assert(s.payload_tail[7] == 0x00u);

    /* All 5 normal primary TX scales pair cleanly without duplicating primary */
    const struct {
        uint8_t primary_mode_byte;
        uint8_t expect_mode;
        uint8_t expect_val;
    } cases[] = {
        {0x90u | DTM_SCALE_PO,   DTM_MODE_ACTIVE_BIT | DTM_SCALE_SWR, 0x33u},
        {0x10u | DTM_SCALE_ALC,  DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO,  0xc0u},
        {0xd0u | DTM_SCALE_SWR,  DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO,  0xc0u},
        {0x10u | DTM_SCALE_COMP, DTM_MODE_ACTIVE_BIT | DTM_SCALE_ALC, 0x55u},
        {0x50u | DTM_SCALE_ID,   DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO,  0xc0u},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        s = make_main();
        s.wait_display_flags = DTM_WAIT_TX_BIT;
        s.io_phdr = DTM_IO_TX_KEY_BIT;
        s.panel_meter_mode_byte = cases[i].primary_mode_byte;
        dtm_main_hook(&s);
        assert(s.payload_tail[6] == cases[i].expect_mode);
        assert(s.payload_tail[7] == cases[i].expect_val);
        assert((s.payload_tail[6] & 0x07u) != (cases[i].primary_mode_byte & 0x07u));
    }

    /* Out-of-range primary scale (e.g. 5=VDD) stays disabled */
    s = make_main();
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    s.panel_meter_mode_byte = 0x15u;
    dtm_main_hook(&s);
    assert(s.payload_tail[6] == 0x00u);
    assert(s.payload_tail[7] == 0x00u);

    /* Hardware PTT unkeyed (io_phdr bit 2 = 0): active badge, zeroed bar */
    s = make_main();
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.panel_meter_mode_byte = 0x10u | DTM_SCALE_PO;
    dtm_main_hook(&s);
    assert(s.payload_tail[6] == (DTM_MODE_ACTIVE_BIT | DTM_SCALE_SWR));
    assert(s.payload_tail[7] == 0x00u);

    /* Tuner mute active (tuner_active_flags bit 1 = 1): active badge, zeroed bar */
    s = make_main();
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    s.tuner_active_flags = DTM_TUNER_MUTE_BIT;
    s.panel_meter_mode_byte = 0x10u | DTM_SCALE_SWR;
    dtm_main_hook(&s);
    assert(s.payload_tail[6] == (DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO));
    assert(s.payload_tail[7] == 0x00u);
}

static void test_panel_fallback_and_scaling(void) {
    /* RX (bit 7 clear) falls back to stock draw_sub_display_area */
    DualTxPanelState p = make_panel();
    p.op_tx_meter2_mode = DTM_SCALE_SWR;
    p.op_tx_meter2_value = 0x80u;
    dtm_panel_hook(&p);
    assert(p.stock_sub_display_calls == 1u);
    assert(p.badge_blit_calls == 0u);
    assert_side_regions_untouched(&p);

    /* Invalid scale >= 5 falls back to stock draw_sub_display_area */
    p = make_panel();
    p.op_tx_meter2_mode = DTM_MODE_ACTIVE_BIT | 5u;
    dtm_panel_hook(&p);
    assert(p.stock_sub_display_calls == 1u);
    assert(p.badge_blit_calls == 0u);

    /* Scaling boundary checks */
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 0u) == 0u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 1u) == 0u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 2u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 128u) == 48u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 255u) == 96u);
    /* SWR minimum 1-column indicator when val == 0 */
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 0u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 1u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 255u) == 96u);
}

static void test_panel_framebuffer_geometry_and_e2e(void) {
    /* End-to-end: MAIN PO primary + SWR 0 -> PANEL draws SWR badge + 1-col floor + ticks */
    DualTxMainState m = make_main();
    m.wait_display_flags = DTM_WAIT_TX_BIT;
    m.io_phdr = DTM_IO_TX_KEY_BIT;
    m.panel_meter_mode_byte = 0x10u | DTM_SCALE_PO;
    m.tx_meter_swr_bar = 0u;
    dtm_main_hook(&m);

    DualTxPanelState p = make_panel();
    p.op_tx_meter2_mode = m.payload_tail[6];
    p.op_tx_meter2_value = m.payload_tail[7];
    dtm_panel_hook(&p);

    assert(p.stock_sub_display_calls == 0u);
    assert(p.badge_blit_calls == 1u);
    assert(p.last_badge_idx == DTM_SCALE_SWR);
    assert_side_regions_untouched(&p);

    for (uint8_t i = 0u; i < DTM_BADGE_W; i++) {
        assert(p.page4[DTM_BADGE_X + i] == p.badge_bitmaps[DTM_SCALE_SWR][i]);
        assert((p.page4[DTM_BADGE_X + i] & 0x80u) == 0u);
    }
    assert(p.page4[DTM_BAR_X] == DTM_PIX_BORDER);
    assert(p.page4[DTM_BAR_X + 1u] == DTM_PIX_FILL); /* SWR 1-col floor */
    assert(p.page4[DTM_BAR_X + 2u] == DTM_PIX_EMPTY);
    assert(p.page4[DTM_BAR_X + 1u + 24u] == DTM_PIX_TICK);
    assert(p.page4[DTM_BAR_X + 1u + 48u] == DTM_PIX_TICK);
    assert(p.page4[DTM_BAR_X + 1u + 72u] == DTM_PIX_TICK);
    assert(p.page4[DTM_BAR_X + DTM_BAR_TOTAL_W - 1u] == DTM_PIX_BORDER);

    /* Full-scale PO secondary (val = 255): all 96 inner cols filled, bit 7 clear */
    m.panel_meter_mode_byte = 0x10u | DTM_SCALE_SWR;
    m.tx_meter_po_bar = 255u;
    dtm_main_hook(&m);

    p = make_panel();
    p.op_tx_meter2_mode = m.payload_tail[6];
    p.op_tx_meter2_value = m.payload_tail[7];
    dtm_panel_hook(&p);
    assert(p.last_badge_idx == DTM_SCALE_PO);
    assert_side_regions_untouched(&p);
    assert(p.page4[DTM_BAR_X] == DTM_PIX_BORDER);
    for (uint8_t col = 0u; col < DTM_BAR_INNER_W; col++) {
        assert(p.page4[DTM_BAR_X + 1u + col] == DTM_PIX_FILL);
    }
    assert(p.page4[DTM_BAR_X + DTM_BAR_TOTAL_W - 1u] == DTM_PIX_BORDER);
    for (uint8_t x = DTM_BADGE_X; x < DTM_BAR_X + DTM_BAR_TOTAL_W; x++) {
        if (x != 40u) {
            assert((p.page4[x] & 0x80u) == 0u);
        }
    }
}

int main(void) {
    test_main_auto_pairing_and_gates();
    test_panel_fallback_and_scaling();
    test_panel_framebuffer_geometry_and_e2e();
    puts("dual-tx-meter host C tests: 3/3 passed");
    return 0;
}
