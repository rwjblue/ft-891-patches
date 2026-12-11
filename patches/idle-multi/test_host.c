/*
 * Host C99 unit tests for patches/idle-multi.
 */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "idle_multi.h"

static IdleMultiState make_base_state(void) {
    IdleMultiState s;
    memset(&s, 0, sizeof(s));
    memset(s.fram, 0xff, sizeof(s.fram)); /* uninitialized FRAM */
    s.soft_key_assignments[0] = 4u;       /* SPL (non-adjustable toggle) */
    s.soft_key_assignments[1] = 3u;       /* MON (adjustable) */
    s.soft_key_assignments[2] = 1u;       /* VOX (non-adjustable toggle) */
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
        assert(im_is_stock_adjustable(id) == expected[id]);
    }
    assert(!im_is_stock_adjustable(48u));
    assert(!im_is_stock_adjustable(0xfeu));

    assert(im_entry_is_valid(0x00u));
    assert(im_entry_is_valid(0x84u));
    assert(im_entry_is_valid(0x9au));
    assert(!im_entry_is_valid(0x9bu));
    assert(!im_entry_is_valid(0x9eu));

    assert(im_entry_is_valid(IM_FLIST_TAG_BASE + 10u)); /* WDH */
    assert(im_entry_is_valid(IM_FLIST_TAG_BASE + 30u)); /* SPD */
    assert(!im_entry_is_valid(IM_FLIST_TAG_BASE + 0u)); /* TNR */
    assert(!im_entry_is_valid(IM_FLIST_TAG_BASE + 4u)); /* SPL */
    assert(!im_entry_is_valid(IM_FLIST_TAG_BASE + 44u));
}

static void test_dial1_idle_only_and_same_id_favorite_isolation(void) {
    /* Focused on soft key A = SPL (non-adjustable), bit 7 clear -> Dial 1 fires */
    IdleMultiState s = make_base_state();
    s.softkey_and_scope_flags = 0x00u;
    im_multi_knob_turn(&s);
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 1u);
    assert(s.stock_adjust_calls == 1u);
    assert(s.last_stock_adjust_temp_id == 10u); /* default Dial 1 = WDH */
    assert(s.softkey_temp_func_id == IM_TOAST_SENTINEL);
    assert((s.cw_edit_and_list_flags & IM_CW_TEMP_FUNC_BIT) != 0u);

    /* Toast overlay temporarily reveals WDH (10) to stock renderer, then restores 0xfe */
    assert(im_toast_overlay(&s));
    assert(s.stock_toast_calls == 1u);
    assert(s.last_stock_toast_temp_id == 10u);
    assert(s.softkey_temp_func_id == IM_TOAST_SENTINEL);

    /* Regression test: Dial 2 bound to WDH (10) while focused soft key is MON (3);
     * after adjusting Dial 2, menu-favorites recalls the SAME func_id (WDH = 10)
     * before the toast expires. Next plain MULTI turn MUST adjust WDH, NOT MON! */
    im_save_dial(&s, 1, (uint8_t)(IM_FLIST_TAG_BASE + 10u)); /* Dial 2 = WDH */
    s.softkey_and_scope_flags = 0x01u;                       /* focus B = MON */
    s.active_key_code = IM_KEY_F;
    s.debounced_key_matrix = IM_MATRIX_F_ONLY;
    im_multi_knob_turn(&s);
    assert(s.softkey_temp_func_id == IM_TOAST_SENTINEL);

    /* menu-favorites recalls WDH (10) while timer is still 200 */
    s.key_event_flags = 0u;
    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    s.softkey_temp_func_id = 10u;
    s.cw_edit_and_list_flags = IM_CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 200u;

    /* Plain MULTI turn preserves menu-favorites' WDH temp focus (10 != 0xfe) */
    im_multi_knob_turn(&s);
    assert(s.last_stock_adjust_temp_id == 10u);
    assert((s.last_stock_adjust_cw_flags & IM_CW_TEMP_FUNC_BIT) != 0u);

    /* Without menu-favorites replacement, releasing [F] after Dial 2 clears 0xfe
     * and immediately resumes stock MON adjustment on plain MULTI turn */
    s.active_key_code = IM_KEY_F;
    s.debounced_key_matrix = IM_MATRIX_F_ONLY;
    im_multi_knob_turn(&s);
    assert(s.softkey_temp_func_id == IM_TOAST_SENTINEL);

    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    im_multi_knob_turn(&s);
    assert((s.last_stock_adjust_cw_flags & IM_CW_TEMP_FUNC_BIT) == 0u);
    assert(s.softkey_focus_timer == 0u);

    /* Quick Dial (bit 7) and Clarifier (slot 3) always pass straight to stock */
    s.softkey_and_scope_flags = 0x80u;
    unsigned int prev = s.stock_adjust_calls;
    im_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == prev + 1u);

    s.softkey_and_scope_flags = 0x03u;
    im_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == prev + 2u);
}

static void test_dial2_shifted_menu_dial_and_toast(void) {
    IdleMultiState s = make_base_state();
    s.softkey_and_scope_flags = 0x80u; /* Quick Dial active */
    s.active_key_code = IM_KEY_F;
    s.debounced_key_matrix = IM_MATRIX_F_ONLY;
    s.menu_selected_index = 0x11u;

    im_multi_knob_turn(&s);
    assert((s.key_event_flags & IM_KEY_SUPPRESS_BIT) != 0u);
    assert(s.menu_edit_step_calls == 1u);
    assert(s.last_menu_edit_idx == 0x84u);
    assert(s.menu_save_calls == 1u);
    assert(s.menu_selected_index == 0x11u);
    assert((s.radio_mode_flags & IM_RADIO_DIRTY_BIT) == 0u);
    assert(s.softkey_temp_func_id == IM_TOAST_SENTINEL);
    assert(s.softkey_focus_timer == 200u);

    assert(im_toast_overlay(&s));
    assert(s.menu_format_calls == 1u);
    assert(s.last_menu_format_idx == 0x84u);
    assert(s.stock_toast_calls == 0u);

    /* A pause between shifted turns must not hand the knob to Quick Dial. */
    s.softkey_focus_timer = 0u;
    s.cw_edit_and_list_flags = 0u;
    im_multi_knob_turn(&s);
    assert(s.menu_edit_step_calls == 2u && !s.stock_adjust_calls);

    /* Releasing [F] and turning plain MULTI clears 0xfe so stock resumes */
    s.key_event_flags = 0u;
    s.active_key_code = 0u;
    s.debounced_key_matrix = 0u;
    im_multi_knob_turn(&s);
    assert(s.stock_adjust_calls == 1u);
    assert((s.last_stock_adjust_cw_flags & IM_CW_TEMP_FUNC_BIT) == 0u);
    assert(s.softkey_focus_timer == 0u);
    assert(!im_toast_overlay(&s));
    assert(s.stock_toast_calls == 1u);

    /* A new, consumed F press cannot inherit the prior hold. */
    s.active_key_code = IM_KEY_F;
    s.debounced_key_matrix = IM_MATRIX_F_ONLY;
    assert(!im_key_press(&s, IM_KEY_F));
    s.key_event_flags = IM_KEY_SUPPRESS_BIT;
    im_multi_knob_turn(&s);
    assert(s.menu_edit_step_calls == 2u && s.stock_adjust_calls == 2u);
}

static void test_on_radio_binding_menu_and_flist(void) {
    IdleMultiState s = make_base_state();

    s.radio_mode_flags = IM_RADIO_BROWSE_VAL;
    s.menu_selected_index = 0x62u;
    assert(im_key_press(&s, IM_KEY_MULTI));
    assert(s.beep_click_calls == 0u);
    assert(im_short_release(&s, IM_KEY_MULTI));
    assert(s.beep_click_calls == 1u);
    assert((s.radio_mode_flags & IM_RADIO_EDIT_BIT) != 0u);
    assert(s.fram_write_calls == 0u);

    s.radio_mode_flags = IM_RADIO_BROWSE_VAL;
    assert(im_long_hold(&s, IM_KEY_MULTI));
    assert(s.fram[1] == 0x62u);
    assert(s.beep_confirm_calls == 1u);

    s.menu_selected_index = 0x86u;
    assert(im_f_chord(&s, IM_KEY_MULTI));
    assert(s.fram[2] == 0x86u);
    assert(s.beep_confirm_calls == 2u);

    s.menu_selected_index = 0x9bu; /* 17-01 RESET */
    assert(!im_key_press(&s, IM_KEY_MULTI));
    assert(!im_long_hold(&s, IM_KEY_MULTI));
    assert(!im_f_chord(&s, IM_KEY_MULTI));

    s.radio_mode_flags = 0u;
    s.panel_popup_screen_flags = IM_POPUP_FLIST_ONLY;
    s.flist_cursor_func_id = 4u; /* SPL */
    assert(!im_key_press(&s, IM_KEY_MULTI));
    assert(!im_long_hold(&s, IM_KEY_MULTI));
    assert(!im_f_chord(&s, IM_KEY_MULTI));

    s.key_event_flags = 0u;
    s.flist_cursor_func_id = 3u; /* MON */
    assert(im_key_press(&s, IM_KEY_MULTI));
    assert(im_short_release(&s, IM_KEY_MULTI));
    assert(s.stock_key_press_calls == 2u);
    assert(s.stock_key_short_release_calls == 1u);

    assert(im_long_hold(&s, IM_KEY_MULTI));
    assert(s.fram[1] == (IM_FLIST_TAG_BASE + 3u));
    assert((s.panel_popup_screen_flags & IM_POPUP_FLIST_ONLY) == 0u);

    s.panel_popup_screen_flags = IM_POPUP_FLIST_ONLY;
    s.flist_cursor_func_id = 30u; /* SPD */
    assert(im_f_chord(&s, IM_KEY_MULTI));
    assert(s.fram[2] == (IM_FLIST_TAG_BASE + 30u));
    assert((s.panel_popup_screen_flags & IM_POPUP_FLIST_ONLY) == 0u);
}

static void test_f_preview_renders_dial2_menu_and_flist(void) {
    uint8_t menu_labels[159][35];
    uint8_t func_labels[43][6];
    uint8_t payload[128];
    memset(menu_labels, ' ', sizeof(menu_labels));
    memset(func_labels, ' ', sizeof(func_labels));
    memset(payload, 0, sizeof(payload));

    memcpy(&menu_labels[0x84][0], "16-01TX GNRL   HF SSB PWR          ", 35);
    func_labels[30][0] = 0x33u;
    memcpy(&func_labels[30][1], "SPD  ", 5);

    /* Default Dial 2 = 16-01 HF SSB PWR -> "MLT:HF SSB PWR " */
    IdleMultiState s = make_base_state();
    im_f_preview(&s, payload, menu_labels, func_labels);
    assert((payload[36] & 0x01u) != 0u);
    assert(memcmp(&payload[41], "MLT:HF SSB PWR ", 15) == 0);

    /* F-LIST Dial 2 = SPD -> "MLT:SPD        " */
    s.ram_buf[2] = IM_FLIST_TAG_BASE + 30u;
    im_f_preview(&s, payload, menu_labels, func_labels);
    assert(memcmp(&payload[41], "MLT:SPD        ", 15) == 0);
}

static void test_inactive_adjuster_and_tx_passthrough(void) {
    IdleMultiState s = make_base_state();
    s.stock_adjust_clears_temp_bit = false;
    s.stock_adjust_inactive = true;
    im_multi_knob_turn(&s);
    assert(s.toast_entry == 0xffu && !(s.cw_edit_and_list_flags & 2u));
    s.stock_adjust_inactive = false;
    s.stock_adjust_popup = 8u;
    im_multi_knob_turn(&s);
    assert(s.toast_entry == 0xcau && !(s.cw_edit_and_list_flags & 2u));
    s.panel_popup_screen_flags = 0u;
    s.active_key_code = IM_KEY_F;
    s.debounced_key_matrix = IM_MATRIX_F_ONLY;
    s.softkey_temp_func_id = IM_TOAST_SENTINEL;
    s.cw_edit_and_list_flags = IM_CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 100u;
    s.wait_display_flags = 0x80u;
    im_multi_knob_turn(&s);
    assert(!(s.last_stock_adjust_cw_flags & IM_CW_TEMP_FUNC_BIT));
    assert(!s.menu_edit_step_calls && !s.menu_save_calls);
}

int main(void) {
    test_inactive_adjuster_and_tx_passthrough();
    test_adjustable_bitmask_and_validity();
    test_dial1_idle_only_and_same_id_favorite_isolation();
    test_dial2_shifted_menu_dial_and_toast();
    test_on_radio_binding_menu_and_flist();
    test_f_preview_renders_dial2_menu_and_flist();
    puts("idle-multi host C tests: 6/6 passed");
    return 0;
}
