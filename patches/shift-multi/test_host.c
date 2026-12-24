/*
 * Host C99 unit tests for patches/shift-multi.
 */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "shift_multi.h"

static ShiftMultiState make_base_state(void) {
    ShiftMultiState s;
    memset(&s, 0, sizeof(s));
    memset(s.fram, 0xff, sizeof(s.fram)); /* uninitialized FRAM */
    s.stock_adjust_clears_temp_bit = true;
    return s;
}

static void test_adjustable_bitmask_and_validity(void) {
    const uint8_t adj[] = {2,  3,  8,  9,  10, 11, 12, 14, 15,
                           17, 30, 32, 33, 36, 37, 38, 39, 44};
    bool expected[48] = {false};
    for (size_t i = 0; i < sizeof(adj); i++) {
        expected[adj[i]] = true;
    }
    for (uint8_t id = 0; id < 48u; id++) {
        assert(sm_is_stock_adjustable(id) == expected[id]);
    }
    assert(!sm_is_stock_adjustable(48u));
    assert(!sm_is_stock_adjustable(0xfeu));

    assert(sm_entry_is_valid(0x00u));
    assert(sm_entry_is_valid(0x84u));
    assert(sm_entry_is_valid(0x9au));
    assert(sm_entry_is_valid(0x9bu)); /* 17-01 browse-only now bindable */
    assert(sm_entry_is_valid(0x9eu)); /* 18-03 browse-only now bindable */
    assert(!sm_entry_is_valid(0x9fu));
    assert(sm_entry_is_valid(0xa0u)); /* PAGE:MODS */
    assert(sm_entry_is_valid(0xa1u)); /* TOOL:QTUNE */
    assert(sm_entry_is_valid(0xa4u)); /* TOOL:PLOT */
    assert(sm_entry_is_valid(SM_TOOL_PWR_CODE));
    assert(sm_entry_is_valid(0xa7u)); /* TOOL:CWDEC */

    assert(sm_entry_is_valid(SM_FLIST_TAG_BASE + 10u)); /* WDH (rotary) */
    assert(sm_entry_is_valid(SM_FLIST_TAG_BASE + 30u)); /* SPD (rotary) */
    assert(sm_entry_is_valid(SM_FLIST_TAG_BASE + 0u));  /* TNR (toggle -> F+push) */
    assert(sm_entry_is_valid(SM_FLIST_TAG_BASE + 4u));  /* SPL (toggle -> F+push) */
    assert(!sm_entry_is_valid(SM_FLIST_TAG_BASE + 18u)); /* MOX (momentary) */
    assert(!sm_entry_is_valid(SM_FLIST_TAG_BASE + 19u)); /* TXW (momentary) */
    assert(!sm_entry_is_valid(SM_FLIST_TAG_BASE + 41u)); /* ATAS UP (momentary) */
    assert(!sm_entry_is_valid(SM_FLIST_TAG_BASE + 42u)); /* ATAS DN (momentary) */
    assert(!sm_entry_is_valid(SM_FLIST_TAG_BASE + 44u));
}

static void test_stock_turn_and_same_id_favorite_isolation(void) {
    ShiftMultiState s = make_base_state();
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 1u);
    assert(!s.fram_read_calls && !s.fram_write_calls);
    assert(!s.menu_edit_step_calls);

    /* A stale old binding must not invalidate the shifted assignment. */
    s.fram[0] = SM_FRAM_MAGIC_LEGACY;
    s.fram[2] = SM_FLIST_TAG_BASE + 10u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 2u && s.last_stock_adjust_temp_id == 10u);
    assert(!s.fram_write_calls);
    assert(s.softkey_temp_func_id == SM_TOAST_SENTINEL);
    assert(sm_toast_overlay(&s));
    assert(s.last_stock_toast_temp_id == 10u);
    assert(s.softkey_temp_func_id == SM_TOAST_SENTINEL);

    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    s.softkey_temp_func_id = 10u; /* recalled by Menu Favorites */
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 3u && s.last_stock_adjust_temp_id == 10u);
    assert(s.last_stock_adjust_cw_flags & SM_CW_TEMP_FUNC_BIT);
}

static void test_shifted_menu_dial_and_toast(void) {
    ShiftMultiState s = make_base_state();
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.menu_selected_index = 0x11u;

    sm_multi_knob_turn(&s);
    assert(s.fram_write_calls == 0u); /* lazy seed: 0 FRAM writes on boot/turn */
    assert(s.ram_buf[0] == 0x00u && s.ram_buf[2] == SM_TOOL_PWR_CODE);
    assert((s.key_event_flags & SM_KEY_SUPPRESS_BIT) != 0u);
    assert(s.menu_edit_step_calls == 1u);
    assert(s.last_menu_edit_idx == 0x84u); /* band=0, mode=0 -> 16-01 */
    assert(s.menu_save_calls == 1u);
    assert(s.menu_selected_index == 0x11u);
    assert((s.radio_mode_flags & SM_RADIO_DIRTY_BIT) == 0u);
    assert(s.softkey_temp_func_id == SM_TOAST_SENTINEL);
    assert(s.softkey_focus_timer == 200u);

    s.status_overlay_flags = 0x08u;
    assert(sm_toast_overlay(&s));
    assert(s.status_overlay_flags == 0x09u);
    assert(s.menu_format_calls == 1u);
    assert(s.last_menu_format_idx == 0x84u);
    assert(s.stock_toast_calls == 0u);

    /* A pause between shifted turns must not hand the knob to Quick Dial. */
    s.softkey_focus_timer = 0u;
    s.cw_edit_and_list_flags = 0u;
    sm_multi_knob_turn(&s);
    assert(s.menu_edit_step_calls == 2u && !s.stock_adjust_calls);

    /* Releasing [F] immediately dismisses our 0xfe toast on the next overlay
     * frame, while leaving external/stock toasts untouched. */
    s.key_event_flags = 0u;
    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    assert(!sm_toast_overlay(&s));
    assert((s.cw_edit_and_list_flags & SM_CW_TEMP_FUNC_BIT) == 0u);
    assert(s.softkey_focus_timer == 0u);
    assert(s.stock_toast_calls == 1u);

    /* Subsequent plain MULTI turn hands straight to stock */
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 1u);
    assert((s.last_stock_adjust_cw_flags & SM_CW_TEMP_FUNC_BIT) == 0u);
    assert(s.softkey_focus_timer == 0u);

    /* A new, consumed F press cannot inherit the prior hold. */
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    assert(!sm_f_press(&s));
    s.key_event_flags = SM_KEY_SUPPRESS_BIT;
    sm_multi_knob_turn(&s);
    assert(s.menu_edit_step_calls == 2u && s.stock_adjust_calls == 2u);
}

static void test_on_radio_binding_menu_and_flist(void) {
    ShiftMultiState s = make_base_state();
    s.radio_mode_flags = SM_RADIO_BROWSE_VAL;
    /* Browse-only 17-01 (0x9b) binds cleanly; F+turn is safe no-op; F+push opens browse. */
    s.menu_selected_index = 0x9bu;
    assert(sm_f_press(&s));
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.fram[0] == SM_FRAM_MAGIC && s.fram[2] == 0x9bu && s.beep_confirm_calls == 1u);
    s.radio_mode_flags = 0u;
    s.menu_selected_index = 0x10u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_event_flags = 0u;
    sm_multi_knob_turn(&s);
    assert(s.menu_edit_step_calls == 0u && s.softkey_focus_timer == 0u);
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.menu_selected_index == 0x9bu && (s.radio_mode_flags & SM_RADIO_BROWSE_VAL));

    s.radio_mode_flags = SM_RADIO_BROWSE_VAL;
    s.menu_selected_index = 0x62u;
    assert(sm_f_press(&s));
    assert(sm_menu_exit(&s));
    assert(!sm_menu_exit(&s));
    s.radio_mode_flags = SM_RADIO_BROWSE_VAL;
    assert(sm_f_press(&s));
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(!sm_menu_exit(&s));
    assert(s.fram[0] == SM_FRAM_MAGIC && s.fram[2] == 0x62u && s.beep_confirm_calls == 3u);
    assert(s.key_event_flags & SM_KEY_SUPPRESS_BIT);
    /* Momentary F-LIST (MOX=18) is rejected; non-adjustable toggle (SPL=4) binds and runs on F+push. */
    s.radio_mode_flags = 0u;
    s.panel_popup_screen_flags = SM_POPUP_FLIST_ONLY;
    s.flist_cursor_func_id = 18u;
    assert(!sm_f_chord(&s, SM_KEY_MULTI));
    s.flist_cursor_func_id = 4u;
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.fram[0] == SM_FRAM_MAGIC && s.fram[2] == 0xc4u && s.beep_confirm_calls == 4u);
    assert(s.panel_popup_screen_flags == 0u);
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.flist_press_calls == 1u && s.last_flist_press_id == 4u);
    s.panel_popup_screen_flags = SM_POPUP_FLIST_ONLY;
    s.flist_cursor_func_id = 30u;
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.fram[0] == SM_FRAM_MAGIC && s.fram[2] == 0xdeu && s.beep_confirm_calls == 5u);
    assert(s.panel_popup_screen_flags == 0u);
}

static void test_f_preview_renders_menu_and_flist(void) {
    uint8_t menu_labels[159][35];
    uint8_t func_labels[43][6];
    uint8_t payload[128];
    memset(menu_labels, ' ', sizeof(menu_labels));
    memset(func_labels, ' ', sizeof(func_labels));
    memset(payload, 0, sizeof(payload));

    memcpy(&menu_labels[0x84][0], "16-01TX GNRL   HF SSB PWR          ", 35);
    memcpy(&menu_labels[0x85][0], "16-02TX GNRL   HF AM PWR           ", 35);
    memcpy(&menu_labels[0x86][0], "16-03TX GNRL   HF PWR              ", 35);
    memcpy(&menu_labels[0x87][0], "16-04TX GNRL   50M SSB PWR         ", 35);
    memcpy(&menu_labels[0x88][0], "16-05TX GNRL   50M AM PWR          ", 35);
    memcpy(&menu_labels[0x89][0], "16-06TX GNRL   50M PWR             ", 35);
    func_labels[30][0] = 0x33u;
    memcpy(&func_labels[30][1], "SPD  ", 5);

    /* Default Shift MULTI = TOOL:PWR -> resolves active TX VFO bucket with 0 FRAM writes */
    ShiftMultiState s = make_base_state();
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(s.fram_write_calls == 0u);
    assert((payload[36] & 0x01u) != 0u);
    assert(memcmp(&payload[41], "MLT:HF SSB PWR ", 15) == 0);

    s.synth_tx_pwr_band_group = 4u; /* 50 MHz */
    s.synth_tx_mode_id = 2u;        /* CW-U -> 16-06 50M PWR */
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:50M PWR    ", 15) == 0);

    /* F-LIST Shift MULTI = SPD -> "MLT:SPD        " */
    s.ram_buf[2] = SM_FLIST_TAG_BASE + 30u;
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:SPD        ", 15) == 0);
}

static void test_migration_and_dynamic_power_buckets(void) {
    /* Legacy 'M' + 0x84 migrates to TOOL:PWR (0xa5) with 0 FRAM writes */
    ShiftMultiState s = make_base_state();
    s.fram[0] = SM_FRAM_MAGIC_LEGACY;
    s.fram[1] = 0x77u;
    s.fram[2] = 0x84u;
    sm_ensure_loaded(&s);
    assert(s.fram_write_calls == 0u);
    assert(s.ram_buf[0] == SM_FRAM_MAGIC_LEGACY && s.ram_buf[1] == 0x77u &&
           s.ram_buf[2] == SM_TOOL_PWR_CODE);

    /* Legacy 'M' + custom (SPD 0xde) stays untouched */
    s = make_base_state();
    s.fram[0] = SM_FRAM_MAGIC_LEGACY;
    s.fram[1] = 0x55u;
    s.fram[2] = 0xdeu;
    sm_ensure_loaded(&s);
    assert(s.fram_write_calls == 0u);
    assert(s.ram_buf[0] == SM_FRAM_MAGIC_LEGACY && s.ram_buf[1] == 0x55u &&
           s.ram_buf[2] == 0xdeu);

    /* Explicit 'S' + 0x84 sticks as 16-01 */
    s = make_base_state();
    s.fram[0] = SM_FRAM_MAGIC;
    s.fram[1] = 0x55u;
    s.fram[2] = 0x84u;
    sm_ensure_loaded(&s);
    assert(s.fram_write_calls == 0u);
    assert(s.ram_buf[0] == SM_FRAM_MAGIC && s.ram_buf[2] == 0x84u);

    /* Exhaustive 6x10 resolution matrix + shared AUTO:... + W toast */
    static const char *const kAutoTitles[6] = {
        "AUTO:HF SSB   ",
        "AUTO:HF AM    ",
        "AUTO:HF OTHER ",
        "AUTO:50M SSB  ",
        "AUTO:50M AM   ",
        "AUTO:50M OTHER",
    };
    const uint8_t val50[15] = "50            ";
    const uint8_t stock_title[15] = "HF SSB PWR    ";
    s = make_base_state();
    for (uint8_t band = 0u; band < 6u; ++band) {
        for (uint8_t mode = 0u; mode < 10u; ++mode) {
            uint8_t expected = (band < 4u ? 0x84u : 0x87u) +
                               (mode < 2u ? 0u : (mode == 4u ? 1u : 2u));
            s.synth_tx_pwr_band_group = band;
            s.synth_tx_mode_id = mode;
            s.menu_selected_index = 0x11u;
            s.active_key_code = SM_KEY_F;
            s.debounced_key_matrix = SM_MATRIX_F_ONLY;
            s.key_event_flags = 0u;
            sm_multi_knob_turn(&s);
            assert(s.last_menu_edit_idx == expected);
            assert(s.last_menu_save_cursor == 0x11u);
            assert(s.menu_selected_index == 0x11u);
            assert(s.toast_entry == (uint8_t)(SM_AUTO_TOAST_BASE + (expected - 0x84u)));
            assert(sm_toast_overlay_with_labels(&s, val50, stock_title));
            assert(s.last_menu_format_idx == expected);
            assert(memcmp(s.toast_buf, kAutoTitles[expected - 0x84u], 14) == 0);
            assert(memcmp(s.toast_buf + 14, "50W           ", 14) == 0);
        }
    }
    assert(s.fram_write_calls == 0u);

    /* Direct 16-01 binding uses stock title + W; non-power menu (0x8a) omits W. */
    s.toast_entry = 0x84u;
    assert(sm_toast_overlay_with_labels(&s, val50, stock_title));
    assert(memcmp(s.toast_buf, "HF SSB PWR    ", 14) == 0);
    assert(memcmp(s.toast_buf + 14, "50W           ", 14) == 0);

    {
        const uint8_t val_nonpwr[15] = "12            ";
        const uint8_t title_nonpwr[15] = "TX DELAY      ";
        s.toast_entry = 0x8au;
        assert(sm_toast_overlay_with_labels(&s, val_nonpwr, title_nonpwr));
        assert(memcmp(s.toast_buf, "TX DELAY      ", 14) == 0);
        assert(memcmp(s.toast_buf + 14, "12            ", 14) == 0);
    }
}

static void test_inactive_adjuster_and_tx_passthrough(void) {
    ShiftMultiState s = make_base_state();
    sm_save_dial(&s, 0xcau);
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.stock_adjust_clears_temp_bit = false;
    s.stock_adjust_inactive = true;
    sm_multi_knob_turn(&s);
    assert(s.toast_entry == 0xffu && !(s.cw_edit_and_list_flags & 2u));
    s.stock_adjust_inactive = false;
    s.stock_adjust_popup = 8u;
    sm_multi_knob_turn(&s);
    assert(s.toast_entry == 0xcau && !(s.cw_edit_and_list_flags & 2u));
    assert(s.panel_aux_popup_timer == SM_AUX_TIMER_SENTINEL);
    s.panel_popup_screen_flags = 0u;
    s.panel_aux_popup_timer = 0u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.softkey_temp_func_id = SM_TOAST_SENTINEL;
    s.cw_edit_and_list_flags = SM_CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 100u;
    s.wait_display_flags = 0x80u;
    sm_multi_knob_turn(&s);
    assert(!(s.last_stock_adjust_cw_flags & SM_CW_TEMP_FUNC_BIT));
    assert(!s.menu_edit_step_calls && !s.menu_save_calls);
}

static void test_dsp_bar_and_agc_popup_ownership_and_handback(void) {
    /* 1. DSP-bar binding (WDH=10): multi-turn stays owned; plain turn closes
     *    our 0x534d popup and hands back to stock; stock 200-tick popup stays intact. */
    ShiftMultiState s = make_base_state();
    sm_save_dial(&s, SM_FLIST_TAG_BASE + 10u);
    s.stock_adjust_popup = 0x08u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_dispatch_state = 1u;

    /* Click 1 & Click 2 while holding [F] */
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 1u && s.last_stock_adjust_temp_id == 10u);
    assert((s.panel_popup_screen_flags & 0x08u) != 0u);
    assert(s.panel_aux_popup_timer == SM_AUX_TIMER_SENTINEL);
    assert((s.cw_edit_and_list_flags & SM_CW_TEMP_FUNC_BIT) == 0u);

    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 2u && s.last_stock_adjust_temp_id == 10u);
    assert(s.last_stock_adjust_popup_flags == 0u); /* closed before dispatch */
    assert(s.popup_aux_close_calls == 1u);
    assert(s.panel_aux_popup_timer == SM_AUX_TIMER_SENTINEL);

    /* Release [F]: next overlay frame closes our 0x534d DSP bar immediately
     * without waiting for a plain MULTI turn, while stock timer=200 stays open. */
    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    s.key_dispatch_state = 0u;
    assert(!sm_toast_overlay(&s));
    assert(s.popup_aux_close_calls == 2u);
    assert((s.panel_popup_screen_flags & 0x08u) == 0u);
    assert(s.panel_aux_popup_timer == 0u);
    assert(s.toast_entry == 0xffu);

    /* Stock/favorite DSP bar (timer=200 != 0x534d) stays untouched on both
     * overlay frames and plain MULTI turns. */
    s.panel_popup_screen_flags = 0x08u;
    s.panel_aux_popup_timer = 200u;
    assert(!sm_toast_overlay(&s));
    assert(s.popup_aux_close_calls == 2u);
    assert((s.panel_popup_screen_flags & 0x08u) != 0u);
    sm_multi_knob_turn(&s);
    assert(s.popup_aux_close_calls == 2u);
    assert((s.last_stock_adjust_popup_flags & 0x08u) != 0u);

    /* Direct transition: active plain DSP bar (timer=200) -> [F] press dismisses
     * (setting key_event_flags bit 0) -> sm_f_press marks SM_TURN so immediate
     * [F]+turn MULTI fires Shift MULTI; a chord (key_dispatch_state==2) blocks it. */
    assert(!sm_f_press(&s));
    assert(s.f_state == SM_TURN);
    s.panel_popup_screen_flags = 0x08u; /* even if bar were still open, dispatch closes it */
    s.panel_aux_popup_timer = 200u;
    s.key_event_flags = SM_KEY_SUPPRESS_BIT;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_dispatch_state = 1u;
    sm_multi_knob_turn(&s);
    assert(s.popup_aux_close_calls == 3u);
    assert(s.last_stock_adjust_temp_id == 10u);
    assert((s.last_stock_adjust_popup_flags & 0x08u) == 0u);
    assert(s.panel_aux_popup_timer == SM_AUX_TIMER_SENTINEL);

    /* Multi-key chord (key_dispatch_state==2) must not continue as Shift MULTI */
    s.key_dispatch_state = 2u;
    unsigned int prev_calls = s.stock_adjust_calls;
    sm_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == prev_calls + 1u);
    assert((s.last_stock_adjust_cw_flags & SM_CW_TEMP_FUNC_BIT) == 0u);

    /* 2. Meter/AGC binding (AGC=14): bit 4 stays owned across clicks, closes on
     *    plain handback, leaves foreign MTR (type=0) alone, and _sm_f_press clears
     *    stale 0xce once bit 4 expires. */
    s = make_base_state();
    sm_save_dial(&s, SM_FLIST_TAG_BASE + 14u);
    s.stock_adjust_popup = 0x10u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_dispatch_state = 1u;
    sm_multi_knob_turn(&s);
    assert((s.panel_popup_screen_flags & 0x10u) != 0u);
    assert(s.toast_entry == 0xceu && s.panel_meter_agc_popup_type == 1u);

    /* Click 2 while still holding [F] */
    sm_multi_knob_turn(&s);
    assert(s.popup_meter_agc_close_calls == 1u);
    assert(s.last_stock_adjust_temp_id == 14u);
    assert((s.panel_popup_screen_flags & 0x10u) != 0u);

    /* Releasing [F] closes owned AGC popup immediately on the next overlay frame */
    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    s.key_dispatch_state = 0u;
    assert(!sm_toast_overlay(&s));
    assert(s.popup_meter_agc_close_calls == 2u);
    assert((s.panel_popup_screen_flags & 0x10u) == 0u);
    assert(s.toast_entry == 0xffu);

    /* Foreign MTR popup (type 0 != AGC) is not closed on overlay or plain turn */
    s.toast_entry = 0xceu;
    s.panel_popup_screen_flags = 0x10u;
    s.panel_meter_agc_popup_type = 0u;
    assert(!sm_toast_overlay(&s));
    assert(s.popup_meter_agc_close_calls == 2u);
    assert((s.panel_popup_screen_flags & 0x10u) != 0u);
    sm_multi_knob_turn(&s);
    assert(s.popup_meter_agc_close_calls == 2u);
    assert((s.last_stock_adjust_popup_flags & 0x10u) != 0u);

    /* Stale 0xce cleared on next [F] press once bit 4 is gone */
    s.panel_popup_screen_flags = 0u;
    assert(!sm_f_press(&s));
    assert(s.toast_entry == 0xffu);
}

static void test_menubus_bind_turn_preview_and_ro_reject(void) {
    uint8_t menu_labels[159][35];
    uint8_t func_labels[43][6];
    uint8_t payload[128];
    memset(menu_labels, ' ', sizeof(menu_labels));
    memset(func_labels, ' ', sizeof(func_labels));
    memset(payload, 0, sizeof(payload));

    ShiftMultiState s = make_base_state();
    s.fram[0] = SM_FRAM_MAGIC;
    s.fram[1] = 0x77u; /* reserved byte must survive 'S' -> 'B' -> 'S' transitions */
    s.fram[2] = 0x84u;
    s.mbh1_available = true;
    s.mb_slot_installed[1] = true; /* 19-02 live 159 */
    memcpy(s.mb_slot_title[1], "SWR TONE       ", 15);
    s.mb_slot_installed[7] = true; /* 19-08 live 160 */
    memcpy(s.mb_slot_title[7], "SWR HOLD       ", 15);
    s.mb_slot_installed[95] = true; /* 19-96 live 161 READ_ONLY */
    s.mb_slot_read_only[95] = true;
    memcpy(s.mb_slot_title[95], "PROBE RO       ", 15);

    /* READ_ONLY 19-96 defers [F], binds ['B', 0x77, 95], is no-op on turn, and opens browse on F+push */
    s.radio_mode_flags = SM_RADIO_BROWSE_VAL;
    s.menu_selected_index = 161u;
    assert(sm_f_press(&s));
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.fram[0] == SM_FRAM_MAGIC_MENUBUS && s.fram[1] == 0x77u && s.fram[2] == 95u);
    s.radio_mode_flags = 0u;
    s.menu_selected_index = 0u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_event_flags = 0u;
    sm_multi_knob_turn(&s);
    assert(s.mb_step_calls == 0u && s.softkey_focus_timer == 0u);
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.menu_selected_index == 161u && (s.radio_mode_flags & SM_RADIO_BROWSE_VAL));

    /* MODS tool QTUNE (0xa1): previews "MLT:QTUNE", safe no-op on turn, dispatches on F+push */
    s.radio_mode_flags = 0u;
    sm_save_dial(&s, 0xa1u);
    s.fpa1_present = true;
    s.mods_code_installed[1] = true;
    s.mods_labels[1][0] = 5u;
    memcpy(&s.mods_labels[1][1], "QTUNE", 5);
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:QTUNE      ", 15) == 0);
    s.key_event_flags = 0u;
    sm_multi_knob_turn(&s);
    assert(s.mods_dispatch_calls == 0u && s.softkey_focus_timer == 0u);
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.mods_dispatch_calls == 1u && s.last_mods_dispatch_code == 0xa1u);

    /* Editable 19-08 defers [F] and binds ['B', 0x77, 7] */
    s.radio_mode_flags = SM_RADIO_BROWSE_VAL;
    s.menu_selected_index = 160u;
    assert(sm_f_press(&s));
    assert(sm_f_chord(&s, SM_KEY_MULTI));
    assert(s.fram[0] == SM_FRAM_MAGIC_MENUBUS && s.fram[1] == 0x77u && s.fram[2] == 7u);

    /* Cold reload keeps ['B', 0x77, 7]; preview shows "MLT:SWR HOLD   " */
    s.ram_magic = 0u;
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:SWR HOLD   ", 15) == 0);

    /* [F]+turn MULTI steps slot 7 and arms tag 0x9f toast */
    s.radio_mode_flags = 0u;
    s.active_key_code = SM_KEY_F;
    s.debounced_key_matrix = SM_MATRIX_F_ONLY;
    s.key_event_flags = 0u;
    sm_multi_knob_turn(&s);
    assert(s.mb_step_calls == 1u && s.last_mb_step_slot == 7u);
    assert(s.toast_entry == SM_MENUBUS_TOAST_TAG);
    assert(sm_toast_overlay(&s));
    assert(s.mb_toast_calls == 1u);

    /* Uninstalled slot 7: preview shows "MLT:19-XX N/A  ", turn is clean no-op */
    s.mb_slot_installed[7] = false;
    s.softkey_focus_timer = 0u;
    s.cw_edit_and_list_flags = 0u;
    sm_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:19-XX N/A  ", 15) == 0);
    sm_multi_knob_turn(&s);
    assert(s.mb_step_calls == 1u && s.softkey_focus_timer == 0u);
}

int main(void) {
    test_inactive_adjuster_and_tx_passthrough();
    test_dsp_bar_and_agc_popup_ownership_and_handback();
    test_adjustable_bitmask_and_validity();
    test_stock_turn_and_same_id_favorite_isolation();
    test_shifted_menu_dial_and_toast();
    test_on_radio_binding_menu_and_flist();
    test_f_preview_renders_menu_and_flist();
    test_migration_and_dynamic_power_buckets();
    test_menubus_bind_turn_preview_and_ro_reject();
    puts("shift-multi host C tests: 9/9 passed");
    return 0;
}
