/*
 * Host C99 unit tests for patches/dynamic-power (TOOL:PWR, code 0xa5).
 */

#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "dynamic_power.h"

static void test_resolution_matrix_matches_stock_power_slot_for_mode(void) {
    /* Exhaustively test band_group 0..5 x tx_mode 0..9 against c/menu_items.c. */
    for (uint8_t band = 0u; band < 6u; ++band) {
        uint8_t base = (band < 4u) ? DP_MENU_HF_SSB : DP_MENU_6M_SSB;
        for (uint8_t mode = 0u; mode < 10u; ++mode) {
            uint8_t expected;
            if (mode == 0u || mode == 1u) {
                expected = base; /* LSB / USB */
            } else if (mode == 4u) {
                expected = (uint8_t)(base + 1u); /* AM */
            } else {
                expected = (uint8_t)(base + 2u); /* CW / FM / RTTY / DATA */
            }
            assert(dp_resolve_tx_pwr(band, mode) == expected);
        }
    }
}

static void test_draw_select_and_ignored_opcodes(void) {
    DynamicPowerState s;
    memset(&s, 0, sizeof(s));
    s.has_fpw1 = true;

    uint8_t cell[6] = {0};
    assert(dp_tool_call(&s, DP_OP_DRAW, cell) == 0u);
    assert(cell[0] == 3u && memcmp(cell + 1, "PWR  ", 5) == 0);
    assert(!s.aux_close_calls && !s.fpw1_recall_calls && !s.beep_confirm_calls);

    assert(dp_tool_call(&s, DP_OP_SELECT, 0) == DP_CLOSE_RET);
    assert(!s.aux_close_calls && !s.fpw1_recall_calls && !s.beep_confirm_calls);

    for (uint8_t op = 2u; op <= 6u; ++op) {
        assert(dp_tool_call(&s, op, 0) == 0u);
    }
    assert(dp_tool_call(&s, 9u, 0) == 0u);
    assert(!s.aux_close_calls && !s.fpw1_recall_calls && !s.beep_confirm_calls);
}

static void test_run_rx_and_shortcut_with_fdp1_fpw1_and_fallback(void) {
    for (int i = 0; i < 2; ++i) {
        uint8_t op = (i == 0) ? DP_OP_RUN_RX : DP_OP_SHORTCUT;
        DynamicPowerState s;
        /* With FDP1 (Menu Favorites 1.11+): preferred auto-power live recall. */
        memset(&s, 0, sizeof(s));
        s.has_fdp1 = true;
        s.has_fpw1 = true;
        s.synth_tx_pwr_band_group = 4u; /* 50 MHz */
        s.synth_tx_mode_id = 2u;        /* CW-U -> 16-06 (0x89) */
        s.panel_popup_screen_flags = 0x08u; /* active aux popup (e.g. WDH) */

        assert(dp_tool_call(&s, op, 0) == 0u);
        assert(s.aux_close_calls == 1u);
        assert((s.panel_popup_screen_flags & 0x08u) == 0u);
        assert(s.fdp1_recall_calls == 1u);
        assert(s.last_fdp1_menu == DP_MENU_6M_PWR);
        assert(s.fpw1_recall_calls == 0u);
        assert(s.beep_confirm_calls == 1u);
        assert((s.radio_mode_flags & 0x08u) == 0u);

        /* With legacy FPW1 only (older Menu Favorites): falls back to FPW1. */
        memset(&s, 0, sizeof(s));
        s.has_fpw1 = true;
        s.synth_tx_pwr_band_group = 4u;
        s.synth_tx_mode_id = 2u;

        assert(dp_tool_call(&s, op, 0) == 0u);
        assert(s.fdp1_recall_calls == 0u);
        assert(s.fpw1_recall_calls == 1u);
        assert(s.last_fpw1_menu == DP_MENU_6M_PWR);
        assert(s.beep_confirm_calls == 1u);

        /* Without FDP1 or FPW1: graceful fallback to stock Menu browse on resolved row. */
        memset(&s, 0, sizeof(s));
        s.synth_tx_pwr_band_group = 1u; /* HF */
        s.synth_tx_mode_id = 4u;        /* AM -> 16-02 (0x85) */
        s.menu_cursor_row = 3u;
        s.radio_mode_flags = 0x00u;

        assert(dp_tool_call(&s, op, 0) == 0u);
        assert(s.aux_close_calls == 1u);
        assert(s.fdp1_recall_calls == 0u);
        assert(s.fpw1_recall_calls == 0u);
        assert(s.menu_selected_index == DP_MENU_HF_AM);
        assert(s.menu_cursor_row == 0u);
        assert(s.radio_mode_flags == 0x08u);
        assert(s.beep_confirm_calls == 1u);
    }
}

static void test_rx_guards_fail_closed(void) {
    const struct {
        size_t offset;
        uint8_t value;
    } blocks[] = {
        {offsetof(DynamicPowerState, wait_display_flags), 0x80u},
        {offsetof(DynamicPowerState, tx_rx_seq_state), 0x01u},
        {offsetof(DynamicPowerState, mox_flags), 0x40u},
        {offsetof(DynamicPowerState, cw_spot_flags), 0x02u},
        {offsetof(DynamicPowerState, cat_control_flags), 0x80u},
        {offsetof(DynamicPowerState, io_phdr), 0x04u},
        {offsetof(DynamicPowerState, tuner_active_flags), 0x02u},
        {offsetof(DynamicPowerState, vfo_temp_and_tx_flags), 0x40u},
        {offsetof(DynamicPowerState, radio_mode_flags), 0x01u},
        {offsetof(DynamicPowerState, radio_mode_flags), 0x08u},
        {offsetof(DynamicPowerState, radio_mode_flags), 0x0cu},
        {offsetof(DynamicPowerState, radio_mode_flags), 0x80u},
        {offsetof(DynamicPowerState, panel_popup_screen_flags), 0x80u},
        {offsetof(DynamicPowerState, panel_list_screen_flags), 0x80u},
        {offsetof(DynamicPowerState, panel_special_mode_flags), 0x02u},
        {offsetof(DynamicPowerState, cw_edit_and_list_flags), 0x80u},
    };
    for (size_t i = 0; i < sizeof(blocks) / sizeof(blocks[0]); ++i) {
        DynamicPowerState s;
        memset(&s, 0, sizeof(s));
        s.has_fpw1 = true;
        *((uint8_t *)&s + blocks[i].offset) = blocks[i].value;
        assert(dp_tool_call(&s, DP_OP_RUN_RX, 0) == 0u);
        assert(dp_tool_call(&s, DP_OP_SHORTCUT, 0) == 0u);
        assert(!s.aux_close_calls && !s.fpw1_recall_calls && !s.beep_confirm_calls);
    }

    /* Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) must still allow TOOL:PWR. */
    static const uint8_t allowed_modes[] = {0x02u, 0x04u, 0x06u};
    for (size_t i = 0; i < sizeof(allowed_modes); ++i) {
        DynamicPowerState s;
        memset(&s, 0, sizeof(s));
        s.has_fpw1 = true;
        s.radio_mode_flags = allowed_modes[i];
        assert(dp_tool_call(&s, DP_OP_RUN_RX, 0) == 0u);
        assert(s.fpw1_recall_calls == 1u && s.beep_confirm_calls == 1u);
    }
}

int main(void) {
    test_resolution_matrix_matches_stock_power_slot_for_mode();
    test_draw_select_and_ignored_opcodes();
    test_run_rx_and_shortcut_with_fdp1_fpw1_and_fallback();
    test_rx_guards_fail_closed();
    puts("dynamic-power host C tests: 4/4 passed");
    return 0;
}
