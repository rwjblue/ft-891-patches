/*
 * Host C99 unit tests for patches/dual-tx-meter (MAIN + PANEL + Menu 19-14).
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
    s.tx_meter_id = 0x77u;
    s.comp_bar_val = 0x99u;
    /* Fresh erased FRAM defaults to AUTO */
    s.fram[0] = 0xffu;
    s.fram[1] = 0xffu;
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
    /* RX clears offsets 168..169, still calls stock status badge, and skips FRAM */
    DualTxMainState s = make_main();
    s.panel_meter_mode_byte = 0x00u; /* PO */
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    dtm_main_hook(&s);
    assert(s.status_badge_calls == 1u);
    assert(s.fram_reads == 0u);
    assert(s.payload_tail[6] == 0x00u);
    assert(s.payload_tail[7] == 0x00u);

    /* Alignment/service mode stays 100% stock even if TX bit is set */
    s = make_main();
    s.radio_mode_flags = DTM_RADIO_ALIGN_BIT;
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.io_phdr = DTM_IO_TX_KEY_BIT;
    dtm_main_hook(&s);
    assert(s.fram_reads == 0u);
    assert(s.payload_tail[6] == 0x00u);
    assert(s.payload_tail[7] == 0x00u);

    /* All 5 normal primary TX scales pair cleanly in AUTO without duplicating primary */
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
        assert(s.fram_reads == 1u);
        assert(s.payload_tail[6] == cases[i].expect_mode);
        assert(s.payload_tail[7] == cases[i].expect_val);
        assert((s.payload_tail[6] & 0x07u) != (cases[i].primary_mode_byte & 0x07u));
        /* Second TX frame hits RAM cache without re-reading FRAM */
        dtm_main_hook(&s);
        assert(s.fram_reads == 1u);
    }

    /* Out-of-range primary scale (e.g. 5=VDD) stays disabled in AUTO */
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

static void test_menu_19_14_persistence_and_explicit_meters(void) {
    /* Fresh erased FRAM defaults to AUTO (0) */
    DualTxMainState s = make_main();
    assert(dtm_menu_ops(&s, MB_OP_GET, 0u) == DTM_CFG_AUTO);
    assert(s.fram_reads == 1u);
    assert(s.fram_writes == 0u);

    /* Out-of-range SET is rejected without changing RAM */
    assert(dtm_menu_ops(&s, MB_OP_SET, DTM_CFG_COUNT) == DTM_CFG_AUTO);
    assert(dtm_menu_ops(&s, MB_OP_SET, 0xffu) == DTM_CFG_AUTO);

    /* SET + COMMIT persists [0xab, val] and survives cold boot */
    assert(dtm_menu_ops(&s, MB_OP_SET, DTM_CFG_ALC) == DTM_CFG_ALC);
    assert(s.fram_writes == 0u);
    assert(dtm_menu_ops(&s, MB_OP_COMMIT, 0u) == DTM_CFG_ALC);
    assert(s.fram_writes == 1u);
    assert(s.fram[0] == DTM_FRAM_MAGIC);
    assert(s.fram[1] == DTM_CFG_ALC);

    /* Simulate cold boot (RAM cleared, FRAM preserved) */
    s.ram_magic = 0u;
    s.ram_setting = 0u;
    assert(dtm_menu_ops(&s, MB_OP_GET, 0u) == DTM_CFG_ALC);
    assert(s.fram_reads == 2u);

    /* Out-of-range FRAM byte with valid magic falls back to AUTO (0) */
    s = make_main();
    s.fram[0] = DTM_FRAM_MAGIC;
    s.fram[1] = 6u;
    assert(dtm_menu_ops(&s, MB_OP_GET, 0u) == DTM_CFG_AUTO);

    /* Corrupt FRAM magic falls back to AUTO (0) */
    s = make_main();
    s.fram[0] = 0x55u;
    s.fram[1] = DTM_CFG_ID;
    assert(dtm_menu_ops(&s, MB_OP_GET, 0u) == DTM_CFG_AUTO);

    /* Explicit choices 1..5 emit the chosen scale regardless of primary meter */
    const struct {
        uint8_t cfg;
        uint8_t primary;
        uint8_t expect_mode;
        uint8_t expect_val;
        uint8_t expect_comp_calls;
    } explicit_cases[] = {
        {DTM_CFG_PO,   DTM_SCALE_PO,   DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO,   0xc0u, 0u},
        {DTM_CFG_ALC,  DTM_SCALE_SWR,  DTM_MODE_ACTIVE_BIT | DTM_SCALE_ALC,  0x55u, 0u},
        {DTM_CFG_SWR,  DTM_SCALE_SWR,  DTM_MODE_ACTIVE_BIT | DTM_SCALE_SWR,  0x33u, 0u},
        {DTM_CFG_COMP, DTM_SCALE_PO,   DTM_MODE_ACTIVE_BIT | DTM_SCALE_COMP, 0x99u, 1u},
        {DTM_CFG_ID,   DTM_SCALE_ALC,  DTM_MODE_ACTIVE_BIT | DTM_SCALE_ID,   0x77u, 0u},
    };
    for (size_t i = 0; i < sizeof(explicit_cases) / sizeof(explicit_cases[0]); i++) {
        s = make_main();
        s.wait_display_flags = DTM_WAIT_TX_BIT;
        s.io_phdr = DTM_IO_TX_KEY_BIT;
        s.panel_meter_mode_byte = (uint8_t)(0x10u | explicit_cases[i].primary);
        assert(dtm_menu_ops(&s, MB_OP_SET, explicit_cases[i].cfg) == explicit_cases[i].cfg);
        dtm_main_hook(&s);
        assert(s.payload_tail[6] == explicit_cases[i].expect_mode);
        assert(s.payload_tail[7] == explicit_cases[i].expect_val);
        assert(s.comp_calc_calls == explicit_cases[i].expect_comp_calls);
    }

    /* COMP secondary skips meter_calc_comp when PTT unkeyed or tuner muted */
    s = make_main();
    s.wait_display_flags = DTM_WAIT_TX_BIT;
    s.panel_meter_mode_byte = 0x10u | DTM_SCALE_PO;
    dtm_menu_ops(&s, MB_OP_SET, DTM_CFG_COMP);
    dtm_main_hook(&s); /* io_phdr bit 2 == 0 */
    assert(s.payload_tail[6] == (DTM_MODE_ACTIVE_BIT | DTM_SCALE_COMP));
    assert(s.payload_tail[7] == 0x00u);
    assert(s.comp_calc_calls == 0u);

    s.io_phdr = DTM_IO_TX_KEY_BIT;
    s.tuner_active_flags = DTM_TUNER_MUTE_BIT;
    dtm_main_hook(&s);
    assert(s.payload_tail[6] == (DTM_MODE_ACTIVE_BIT | DTM_SCALE_COMP));
    assert(s.payload_tail[7] == 0x00u);
    assert(s.comp_calc_calls == 0u);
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

    /* Scaling boundary checks (full-width 96 inner cols) */
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 0u) == 0u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 1u) == 0u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 2u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 128u) == 48u);
    assert(dtm_panel_scale_cols(DTM_SCALE_PO, 255u) == 96u);
    /* SWR minimum 1-column indicator when val == 0 */
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 0u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 1u) == 1u);
    assert(dtm_panel_scale_cols(DTM_SCALE_SWR, 255u) == 96u);

    /* Scaling boundary checks (CW-split compact 32 inner cols) */
    assert(dtm_panel_scale_cols_width(DTM_SCALE_PO, 0u, DTM_SPLIT_BAR_INNER_W) == 0u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_PO, 3u, DTM_SPLIT_BAR_INNER_W) == 0u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_PO, 4u, DTM_SPLIT_BAR_INNER_W) == 1u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_PO, 128u, DTM_SPLIT_BAR_INNER_W) == 16u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_PO, 255u, DTM_SPLIT_BAR_INNER_W) == 32u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_SWR, 0u, DTM_SPLIT_BAR_INNER_W) == 1u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_SWR, 128u, DTM_SPLIT_BAR_INNER_W) == 16u);
    assert(dtm_panel_scale_cols_width(DTM_SCALE_SWR, 255u, DTM_SPLIT_BAR_INNER_W) == 32u);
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

    /* End-to-end: explicit COMP and ID render their stock badges cleanly on PANEL */
    for (uint8_t cfg = DTM_CFG_PO; cfg <= DTM_CFG_ID; cfg++) {
        uint8_t want_scale = (uint8_t)(cfg - 1u);
        m = make_main();
        m.wait_display_flags = DTM_WAIT_TX_BIT;
        m.io_phdr = DTM_IO_TX_KEY_BIT;
        m.panel_meter_mode_byte = 0x10u | DTM_SCALE_SWR;
        dtm_menu_ops(&m, MB_OP_SET, cfg);
        dtm_main_hook(&m);

        p = make_panel();
        p.op_tx_meter2_mode = m.payload_tail[6];
        p.op_tx_meter2_value = m.payload_tail[7];
        dtm_panel_hook(&p);

        assert(p.stock_sub_display_calls == 0u);
        assert(p.last_badge_idx == want_scale);
        assert_side_regions_untouched(&p);
        for (uint8_t i = 0u; i < DTM_BADGE_W; i++) {
            assert(p.page4[DTM_BADGE_X + i] == p.badge_bitmaps[want_scale][i]);
        }
    }

    /* Full-scale PO secondary (val = 255): all 96 inner cols filled, bit 7 clear */
    m = make_main();
    m.wait_display_flags = DTM_WAIT_TX_BIT;
    m.io_phdr = DTM_IO_TX_KEY_BIT;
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

static void test_panel_cw_decode_horizontal_split(void) {
    /* Upper bits of byte 172 without bit 0 must stay full-width (96 inner cols) */
    DualTxPanelState p = make_panel();
    p.op_tx_meter2_mode = DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO;
    p.op_tx_meter2_value = 0u;
    p.op_cw_decode_flags = 0xfeu;
    memcpy(p.op_sub_text_line, "12345CQ N1RWJ/?", DTM_SUB_TEXT_LEN);
    dtm_panel_hook(&p);
    assert(p.small_text_calls == 0u);
    assert(p.page4[DTM_BAR_X + DTM_BAR_TOTAL_W - 1u] == DTM_PIX_BORDER);
    assert(p.page4[DTM_BAR_X + 1u + 24u] == DTM_PIX_TICK);
    assert_side_regions_untouched(&p);

    /* Split mode: SWR val=0 -> 1-col floor, ticks at 8/16/24, 2-px gap, right 10 chars */
    p = make_panel();
    p.op_tx_meter2_mode = DTM_MODE_ACTIVE_BIT | DTM_SCALE_SWR;
    p.op_tx_meter2_value = 0u;
    p.op_cw_decode_flags = 0xa1u; /* bit 0 set + upper bits set */
    memcpy(p.op_sub_text_line, "ABCDE  CQ N1RWJ", DTM_SUB_TEXT_LEN);
    dtm_panel_hook(&p);
    assert(p.stock_sub_display_calls == 0u);
    assert(p.badge_blit_calls == 1u);
    assert(p.last_badge_idx == DTM_SCALE_SWR);
    assert(p.small_text_calls == 1u);
    assert(p.last_text_x == 77u);
    assert(p.last_text_ybit == 1u);
    assert(p.last_text_len == 10u);
    assert(memcmp(p.last_text, "  CQ N1RWJ", 10) == 0);
    assert_side_regions_untouched(&p);

    assert(p.page4[41] == DTM_PIX_BORDER);
    assert(p.page4[42] == DTM_PIX_FILL);  /* SWR 1-col floor */
    assert(p.page4[43] == DTM_PIX_EMPTY);
    assert(p.page4[42 + 8] == DTM_PIX_TICK);  /* x=50 */
    assert(p.page4[42 + 16] == DTM_PIX_TICK); /* x=58 */
    assert(p.page4[42 + 24] == DTM_PIX_TICK); /* x=66 */
    assert(p.page4[74] == DTM_PIX_BORDER);
    assert(p.page4[75] == 0x00u); /* 2-px blank gap */
    assert(p.page4[76] == 0x00u);
    assert(p.page4[77] == 0x00u); /* leading space of "  CQ N1RWJ" */
    assert(p.page4[89] == DTM_PIX_TEXT_MODEL); /* 'C' at char index 2: 77 + 12 */
    assert(p.page4[135] == DTM_PIX_TEXT_MODEL); /* 'J' last glyph col: 77 + 9*6 + 4 */
    assert(p.page4[136] == 0x00u); /* trailing blank col */
    assert(p.page4[137] == 0x00u);
    assert(p.page4[138] == 0x00u);

    /* Split mode: PO val=128 -> exact 16 filled cols, tick at 16 visible, tick at 24 visible */
    p = make_panel();
    p.op_tx_meter2_mode = DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO;
    p.op_tx_meter2_value = 128u;
    p.op_cw_decode_flags = DTM_CW_LINE_ACTIVE_BIT;
    memcpy(p.op_sub_text_line, "0123456789ABCDE", DTM_SUB_TEXT_LEN);
    dtm_panel_hook(&p);
    assert(memcmp(p.last_text, "56789ABCDE", 10) == 0);
    for (uint8_t col = 0u; col < 16u; col++) {
        assert(p.page4[42u + col] == DTM_PIX_FILL);
    }
    assert(p.page4[42 + 16] == DTM_PIX_TICK);
    assert(p.page4[42 + 17] == DTM_PIX_EMPTY);
    assert(p.page4[42 + 24] == DTM_PIX_TICK);
    assert(p.page4[74] == DTM_PIX_BORDER);

    /* Split mode: PO val=255 -> all 32 inner cols filled, right border x=74, bit 7 clear */
    p = make_panel();
    p.op_tx_meter2_mode = DTM_MODE_ACTIVE_BIT | DTM_SCALE_PO;
    p.op_tx_meter2_value = 255u;
    p.op_cw_decode_flags = DTM_CW_LINE_ACTIVE_BIT;
    memcpy(p.op_sub_text_line, "ZZZZZ1RWJ CQ/? ", DTM_SUB_TEXT_LEN);
    dtm_panel_hook(&p);
    assert(memcmp(p.last_text, "1RWJ CQ/? ", 10) == 0);
    assert(p.page4[41] == DTM_PIX_BORDER);
    for (uint8_t col = 0u; col < DTM_SPLIT_BAR_INNER_W; col++) {
        assert(p.page4[42u + col] == DTM_PIX_FILL);
    }
    assert(p.page4[74] == DTM_PIX_BORDER);
    assert(p.page4[75] == 0x00u);
    assert(p.page4[76] == 0x00u);
    for (uint8_t x = DTM_BADGE_X; x <= 138u; x++) {
        if (x != 40u) {
            assert((p.page4[x] & 0x80u) == 0u);
        }
    }
    assert_side_regions_untouched(&p);
}

int main(void) {
    test_main_auto_pairing_and_gates();
    test_menu_19_14_persistence_and_explicit_meters();
    test_panel_fallback_and_scaling();
    test_panel_framebuffer_geometry_and_e2e();
    test_panel_cw_decode_horizontal_split();
    puts("dual-tx-meter host C tests: 5/5 passed");
    return 0;
}
