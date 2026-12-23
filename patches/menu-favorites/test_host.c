/*
 * Host C99 unit tests for patches/menu-favorites.
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "menu_favorites.h"

static MenuFavState make_normal_chord(uint32_t matrix) {
    MenuFavState s;
    memset(&s, 0, sizeof(s));
    s.active_key_code = KEY_CODE_F;
    s.debounced_key_matrix = matrix;
    s.menu_selected_index = 0x15u;
    s.menu_cursor_row = 3u;
    s.radio_mode_flags = 0x20u; /* unrelated flag */
    s.key_event_flags = 0x1au;
    memset(s.fram, 0xff, sizeof(s.fram)); /* erased/uninitialized FRAM */
    memset(s.fram_mb, 0xff, sizeof(s.fram_mb));
    return s;
}

static void test_first_boot_uses_ram_defaults_and_recalls_all_three(void) {
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);

    /* [F]+[A] uses defaults on cold boot and recalls F-LIST DNR (15) */
    assert(fav_multi_press_step(&s));
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 0u);
    assert(s.fav_ram_magic == FAV_RAM_MAGIC);
    assert(s.fram[0] == 0xffu);
    assert(s.fav_ram_buf[1] == DEFAULT_SLOT_A);
    assert(s.fav_ram_buf[2] == DEFAULT_SLOT_B);
    assert(s.fav_ram_buf[3] == DEFAULT_SLOT_C);
    assert(s.live_menu == 0u);
    assert(s.func_press_calls == 1u && s.last_func_press_id == 15u);
    assert(s.menu_selected_index == 0x15u && s.menu_cursor_row == 3u);
    assert(s.radio_mode_flags == 0x20u);
    assert(s.key_event_flags == 0x1bu);
    assert(s.beep_confirm_calls == 0u);
    assert(s.stock_multi_press_calls == 0u);

    /* [F]+[B] hits RAM cache (no extra FRAM I/O) and recalls F-LIST IPO (5) */
    s.radio_mode_flags = 0x00u;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_B;
    assert(fav_multi_press_step(&s));
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 0u);
    assert(s.func_press_calls == 2u && s.last_func_press_id == 5u);
    assert(s.menu_selected_index == 0x15u);

    /* [F]+[C] recalls F-LIST WDH (10) */
    s.radio_mode_flags = 0x00u;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_C;
    assert(fav_multi_press_step(&s));
    assert(s.func_press_calls == 3u && s.last_func_press_id == 10u);
    assert(s.menu_selected_index == 0x15u);
}

static void test_corrupt_fram_reseeds_while_valid_mixed_fram_loads_cleanly(void) {
    /* Invalid gap values (> 0xea) or 0x9f without valid sidecar force re-seed */
    const uint8_t bad_vals[] = {0x9fu, 0xebu, 0xf0u, 0xffu};
    for (size_t i = 0; i < sizeof(bad_vals); i++) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_C);
        s.fram[0] = FAV_FRAM_MAGIC;
        s.fram[1] = 0x0cu;
        s.fram[2] = 0xc4u;
        s.fram[3] = bad_vals[i];
        assert(fav_multi_press_step(&s));
        assert(s.fram_read_calls == 1u);
        assert(s.fram_write_calls == 0u);
        assert(s.fav_ram_buf[3] == DEFAULT_SLOT_C);
        assert(s.func_press_calls == 1u && s.last_func_press_id == 10u);
    }

    /* Valid mixed Menu + F-LIST FRAM loads without writing */
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    s.fram[0] = FAV_FRAM_MAGIC;
    s.fram[1] = 0x9eu; /* max valid menu index 18-03 */
    s.fram[2] = 0xc0u; /* min valid F-LIST ID 0 (TNR) */
    s.fram[3] = 0xeau; /* max valid F-LIST ID 42 */
    assert(fav_multi_press_step(&s));
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 0u);
    assert(s.menu_selected_index == 0x9eu);
}

static void test_live_allowlist(void) {
    for (unsigned int n = 0; n <= MENU_MAX_INDEX; ++n) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = 0;
        s.fram[0] = FAV_FRAM_MAGIC;
        s.fram[1] = (uint8_t)n;
        s.fram[2] = s.fram[3] = DEFAULT_SLOT_C;
        assert(fav_multi_press_step(&s));
        assert(!s.fram_write_calls && !s.func_press_calls);
        if (n == 0x0cu || n == 0x62u || (n >= 0x84u && n <= 0x89u)) {
            assert(s.live_menu == n && !s.radio_mode_flags);
            assert(s.menu_selected_index == 0x15u && s.menu_cursor_row == 3u);
        } else {
            assert(!s.live_menu && s.menu_selected_index == n);
            assert(s.radio_mode_flags == RADIO_MODE_MENU_ACTIVE_BIT);
        }
    }

    /* Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) must still allow live overlay recall. */
    static const uint8_t allowed_modes[] = {0x02u, 0x04u, 0x06u};
    for (size_t i = 0; i < sizeof(allowed_modes); ++i) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = allowed_modes[i];
        s.fram[0] = FAV_FRAM_MAGIC;
        s.fram[1] = 0x84u;
        s.fram[2] = s.fram[3] = DEFAULT_SLOT_C;
        assert(fav_multi_press_step(&s));
        assert(s.live_menu == 0x84u && s.radio_mode_flags == allowed_modes[i]);
    }

    /* Active Menu (0x08), Menu edit (0x0c), alignment (0x80), and reset (0x01) still block. */
    static const uint8_t blocked_modes[] = {0x01u, 0x08u, 0x0cu, 0x80u};
    for (size_t i = 0; i < sizeof(blocked_modes); ++i) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = blocked_modes[i];
        s.fram[0] = FAV_FRAM_MAGIC;
        s.fram[1] = 0x84u;
        s.fram[2] = s.fram[3] = DEFAULT_SLOT_C;
        assert(!fav_multi_press_step(&s));
        assert(s.live_menu == 0u);
    }
}

static void test_menu_browse_rebind_and_short_tap_safety(void) {
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    s.radio_mode_flags = RADIO_MODE_MENU_ACTIVE_BIT; /* browse mode: bit 3=1, bit 2=0 */
    s.menu_selected_index = 0x42u;
    s.active_key_code = KEY_CODE_B;
    s.key_event_flags = 0x00u;

    /* Key-down clicks and keeps bit 0 clear so hold timer runs */
    assert(fav_key_press_step(&s));
    assert(s.beep_click_calls == 1u);
    assert((s.key_event_flags & KEY_EVENT_SUPPRESS_BIT) == 0u);

    /* Early release suppresses without writing FRAM */
    assert(fav_short_release_step(&s));
    assert((s.key_event_flags & KEY_EVENT_SUPPRESS_BIT) != 0u);
    assert(s.fram_write_calls == 0u);
    assert(s.stock_short_release_calls == 0u);

    /* Second key while holding [B] in menu browse is suppressed */
    s.key_event_flags = 0x00u;
    assert(fav_multi_press_step(&s));
    assert((s.key_event_flags & KEY_EVENT_SUPPRESS_BIT) != 0u);
    assert(s.stock_multi_press_calls == 0u);

    /* Full long-hold saves menu_selected_index to slot B in RAM & FRAM */
    s.key_event_flags = 0x00u;
    assert(fav_long_hold_step(&s));
    assert(s.fram[0] == FAV_FRAM_MAGIC);
    assert(s.fram[1] == DEFAULT_SLOT_A);
    assert(s.fram[2] == 0x42u);
    assert(s.fram[3] == DEFAULT_SLOT_C);
    assert(s.beep_confirm_calls == 1u);
    assert((s.key_event_flags & KEY_EVENT_SUPPRESS_BIT) != 0u);

    /* Cold-boot recall reads back 0x42u from FRAM */
    s.fav_ram_magic = 0u;
    s.radio_mode_flags = 0x00u;
    s.menu_selected_index = 0x00u;
    s.active_key_code = KEY_CODE_F;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_B;
    assert(fav_multi_press_step(&s));
    assert(s.menu_selected_index == 0x42u);
}

static void test_flist_bind_and_recall_toggle_and_adjustable(void) {
    /* Bind F-LIST function 4 (SPL) to slot B via [F]+[B] inside F-LIST */
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_B);
    s.panel_popup_screen_flags = 0x80u; /* F-LIST open */
    s.flist_cursor_func_id = 4u;        /* SPL */
    assert(fav_multi_press_step(&s));
    assert(s.fram[2] == (FLIST_TAG_BASE + 4u));
    assert((s.panel_popup_screen_flags & 0x80u) == 0u); /* F-LIST closed */
    assert(s.beep_confirm_calls == 1u);

    /* Recall SPL on normal operating screen: runs press + short-release */
    s.radio_mode_flags = 0x00u;
    s.func_press_arms_toast = false;
    s.func_press_sets_suppress = false;
    assert(fav_multi_press_step(&s));
    assert(s.active_function_id == 4u);
    assert(s.func_press_calls == 1u);
    assert(s.last_func_press_id == 4u);
    assert((s.last_func_press_popup_flags & 0x80u) != 0u);
    assert((s.panel_popup_screen_flags & 0x80u) == 0u);
    assert(s.func_short_release_calls == 1u);
    assert(s.last_func_short_release_id == 4u);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u);

    /* Bind adjustable function 10 (WDH) to slot C and recall with toast armed */
    s.panel_popup_screen_flags = 0x80u;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_C;
    s.flist_cursor_func_id = 10u;
    assert(fav_multi_press_step(&s));
    assert(s.fram[3] == (FLIST_TAG_BASE + 10u));

    s.func_press_arms_toast = true;
    s.func_press_sets_suppress = true; /* simulates error/toast-handled press */
    assert(fav_multi_press_step(&s));
    assert(s.func_press_calls == 2u);
    assert(s.func_short_release_calls == 1u); /* skipped because suppress bit set */
    assert(s.softkey_temp_func_id == 10u);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u);

    /* Consecutive recall: non-adjustable SPL while WDH's timer (200) is active
       must clear prior focus instead of mistaking the leftover timer as SPL's. */
    assert(s.softkey_focus_timer == 200u);
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_B;
    s.func_press_arms_toast = false;
    s.func_press_sets_suppress = false;
    assert(fav_multi_press_step(&s));
    assert(s.func_press_calls == 3u);
    assert(s.func_short_release_calls == 2u);
    assert(s.softkey_focus_timer == 0u);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u);
    assert(s.softkey_temp_func_id == 10u);
}

static void test_clar_and_guards_always_pass_through(void) {
    /* [F]+[CLAR] is untouched (reserved for soft-key paging / CLAR) */
    {
        MenuFavState s = make_normal_chord(0x12000000u);
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
        assert(s.beep_confirm_calls == 0u);
    }

    /* [CLAR] in menu browse and edit modes passes through untouched */
    {
        MenuFavState s = make_normal_chord(0x12000000u);
        s.radio_mode_flags = RADIO_MODE_MENU_ACTIVE_BIT;
        s.active_key_code = 4u;
        assert(!fav_key_press_step(&s));
        assert(!fav_short_release_step(&s));
        assert(!fav_long_hold_step(&s));
        assert(s.stock_press_calls == 1u);
        assert(s.stock_short_release_calls == 1u);
        assert(s.stock_long_hold_calls == 1u);
    }

    /* A stale edit or dirty Menu flag must never become live dial focus. */
    for (uint8_t flag = 2u; flag <= 4u; flag <<= 1) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = flag;
        assert(fav_multi_press_step(&s));
        assert(!s.live_menu && s.menu_selected_index == 0x15u);
        assert(s.radio_mode_flags == flag && !s.fram_write_calls);
    }

    /* Menu EDIT mode (bit 2 set) passes [A] through untouched */
    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = RADIO_MODE_MENU_ACTIVE_BIT | RADIO_MODE_MENU_EDIT_BIT;
        s.active_key_code = KEY_CODE_A;
        assert(!fav_key_press_step(&s));
        assert(!fav_long_hold_step(&s));
        assert(s.stock_press_calls == 1u);
        assert(s.stock_long_hold_calls == 1u);
    }

    /* Non-F-LIST popups, alignment, special mode, CW edit, and list guards */
    const uint8_t bad_popups[] = {0x40u, 0x20u, 0x10u, 0xc0u};
    for (size_t i = 0; i < sizeof(bad_popups); i++) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.panel_popup_screen_flags = bad_popups[i];
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
    }

    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.panel_special_mode_flags = 0x80u;
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
    }
    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = 0x80u; /* alignment */
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
    }
    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.cw_edit_and_list_flags = 0x80u;
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
    }
    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.panel_list_screen_flags = 0x90u;
        assert(!fav_multi_press_step(&s));
        assert(s.stock_multi_press_calls == 1u);
    }
}

static void test_f_preview_renders_menu_mnemonics_and_flist_labels(void) {
    assert(sizeof(FAV_MENU_ABBR_TABLE) == 159u * 3u + 1u);

    uint8_t flist_labels[43][6];
    memset(flist_labels, ' ', sizeof(flist_labels));
    flist_labels[5][0] = 0x33u; /* len 3 */
    memcpy(&flist_labels[5][1], "IPO  ", 5);
    flist_labels[10][0] = 0x33u; /* len 3 */
    memcpy(&flist_labels[10][1], "WDH  ", 5);
    flist_labels[15][0] = 0x33u; /* len 3 */
    memcpy(&flist_labels[15][1], "DNR  ", 5);

    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    uint8_t payload[128];
    memset(payload, 0, sizeof(payload));

    /* First-boot defaults: DNR (15), IPO (5), WDH (10) */
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x83u && memcmp(&payload[101], "DNR  ", 5) == 0);
    assert(payload[106] == 0x83u && memcmp(&payload[107], "IPO  ", 5) == 0);
    assert(payload[112] == 0x83u && memcmp(&payload[113], "WDH  ", 5) == 0);

    /* Numbered menu mnemonics: 04-01 (KEY), 16-01 (HSP), 11-07 (BFO) */
    s.fav_ram_buf[1] = 0x0cu;
    s.fav_ram_buf[2] = 0x84u;
    s.fav_ram_buf[3] = 0x62u;
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x83u && memcmp(&payload[101], "KEY  ", 5) == 0);
    assert(payload[106] == 0x83u && memcmp(&payload[107], "HSP  ", 5) == 0);
    assert(payload[112] == 0x83u && memcmp(&payload[113], "BFO  ", 5) == 0);

    /* Mixed menu + F-LIST + TOOL:PWR: slot A = TOOL:PWR (0xa5), B = WDH, C = 18-03 (VLC) */
    s.fav_ram_buf[1] = TOOL_PWR_CODE;
    s.fav_ram_buf[2] = FLIST_TAG_BASE + 10u;
    s.fav_ram_buf[3] = MENU_MAX_INDEX;
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x83u && memcmp(&payload[101], "PWR  ", 5) == 0);
    assert(payload[106] == 0x83u && memcmp(&payload[107], "WDH  ", 5) == 0);
    assert(payload[112] == 0x83u && memcmp(&payload[113], "VLC  ", 5) == 0);
}

static void test_tool_pwr_bind_and_dynamic_resolution(void) {
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_B);
    /* Any durable MODS code (0xa0..0xbf) on valid slots 0..2 can bind via FBM1 */
    assert(!fav_bind_mods(&s, 0, 0x9fu));
    assert(!fav_bind_mods(&s, 0, 0xc0u));
    assert(!fav_bind_mods(&s, 3, TOOL_PWR_CODE));
    assert(s.fram_write_calls == 0u);
    assert(fav_bind_mods(&s, 0, 0xa1u)); /* TOOL:QTUNE */
    assert(s.fram_write_calls == 1u && s.fram[1] == 0xa1u);
    assert(fav_bind_mods(&s, 1, TOOL_PWR_CODE));
    assert(s.fram_write_calls == 2u && s.fram[2] == TOOL_PWR_CODE);

    /* MODS preview & recall via FPA1 (QTUNE installed -> inverted QTUNE & dispatch; absent -> N/A & error beep) */
    uint8_t flist_labels[43][6];
    memset(flist_labels, ' ', sizeof(flist_labels));
    uint8_t payload[128];
    memset(payload, 0, sizeof(payload));
    s.fpa1_present = true;
    s.mods_code_installed[1] = true;
    s.mods_labels[1][0] = 5u;
    memcpy(&s.mods_labels[1][1], "QTUNE", 5);
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x85u && memcmp(&payload[101], "QTUNE", 5) == 0);
    s.radio_mode_flags = 0u;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_A;
    assert(fav_multi_press_step(&s));
    assert(s.mods_dispatch_calls == 1u && s.last_mods_dispatch_code == 0xa1u);
    s.mods_code_installed[1] = false;
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x83u && memcmp(&payload[101], "N/A  ", 5) == 0);
    assert(fav_multi_press_step(&s));
    assert(s.mods_dispatch_calls == 1u && s.beep_error_calls == 1u);
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_B;

    /* Cold boot preserves 0xa5 and resolves all 6 band/mode buckets with AUTO:... + W toast */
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
    for (uint8_t band = 0u; band < 6u; ++band) {
        for (uint8_t mode = 0u; mode < 10u; ++mode) {
            uint8_t expected = (band < 4u ? 0x84u : 0x87u) +
                               (mode < 2u ? 0u : (mode == 4u ? 1u : 2u));
            s.fav_ram_magic = 0u;
            s.live_menu = 0u;
            s.live_is_auto = false;
            s.radio_mode_flags = 0u;
            s.synth_tx_pwr_band_group = band;
            s.synth_tx_mode_id = mode;
            assert(fav_multi_press_step(&s));
            assert(s.live_menu == expected);
            assert(s.live_is_auto);

            uint8_t toast[28];
            fav_live_format_toast(&s, toast, val50, stock_title);
            assert(memcmp(toast, kAutoTitles[expected - 0x84u], 14) == 0);
            assert(memcmp(toast + 14, "50W           ", 14) == 0);
        }
    }

    /* Direct 16-01 favorite keeps stock title + W suffix (live_is_auto == false). */
    s.live_menu = 0x84u;
    s.live_is_auto = false;
    {
        uint8_t toast[28];
        fav_live_format_toast(&s, toast, val50, stock_title);
        assert(memcmp(toast, "HF SSB PWR    ", 14) == 0);
        assert(memcmp(toast + 14, "50W           ", 14) == 0);
    }
}

static void test_reject_hold_actions_and_honor_tx_and_aux_focus(void) {
    const uint8_t blocked[] = {18, 19, 41, 42};
    for (unsigned i = 0; i < sizeof(blocked); i++) {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_B);
        s.panel_popup_screen_flags = 0x80u;
        s.flist_cursor_func_id = blocked[i];
        uint8_t before = s.fram[2];
        assert(fav_multi_press_step(&s));
        assert(s.fram[2] == before && s.beep_error_calls == 1u);
        s.panel_popup_screen_flags = 0u;
        fav_save_slot(&s, 1, FLIST_TAG_BASE + blocked[i]);
        assert(fav_multi_press_step(&s));
        assert(!s.func_press_calls && !s.func_short_release_calls && s.beep_error_calls == 2u);
    }
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_B);
    s.wait_display_flags = 0x80u;
    assert(!fav_multi_press_step(&s));
    s.wait_display_flags = 0u;
    fav_save_slot(&s, 1, FLIST_TAG_BASE + 10u);
    s.func_press_arms_aux = true;
    assert(fav_multi_press_step(&s));
    assert(s.softkey_temp_func_id == 10u && (s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT));
}

static void stock_clear_temp_and_arm(MenuFavState *s) {
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~CW_TEMP_FUNC_BIT);
    s->softkey_focus_timer = 200u;
}

static void stock_handoff_to_shift_multi(MenuFavState *s) {
    s->softkey_temp_func_id = 0xfeu;
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags | CW_TEMP_FUNC_BIT);
    s->softkey_focus_timer = 200u;
}

static void stock_clear_toast(MenuFavState *s) {
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~CW_TEMP_FUNC_BIT);
    s->softkey_focus_timer = 0u;
}

static void stock_open_popup(MenuFavState *s) {
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~CW_TEMP_FUNC_BIT);
    s->panel_popup_screen_flags = (uint8_t)(s->panel_popup_screen_flags | 0x08u);
    s->softkey_focus_timer = 200u;
}

static void test_temp_focus_preserved_and_stale_cleared(void) {
    /* Toast favorite (e.g. SPD=30): stock clears bit 1 on turn, wrapper restores it. */
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    s.softkey_temp_func_id = 30u;
    s.cw_edit_and_list_flags = CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 200u;
    fav_stock_turn_step(&s, stock_clear_temp_and_arm);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u);
    assert(s.softkey_temp_func_id == 30u);
    assert(s.softkey_focus_timer == 200u);

    /* Handoff to shift-multi (sentinel 0xfe) is never overwritten. */
    fav_stock_turn_step(&s, stock_handoff_to_shift_multi);
    assert(s.softkey_temp_func_id == 0xfeu);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u);
    /* Stale cleanup never touches shift-multi's 0xfe sentinel. */
    s.softkey_focus_timer = 0u;
    s.panel_popup_aux_timer = 0u;
    fav_clear_stale_temp_focus(&s);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u);

    /* If stock clears the toast timer or opens a popup, bit 1 stays clear. */
    s.softkey_temp_func_id = 30u;
    s.cw_edit_and_list_flags = CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 200u;
    fav_stock_turn_step(&s, stock_clear_toast);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u);

    s.softkey_temp_func_id = 30u;
    s.cw_edit_and_list_flags = CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 200u;
    s.panel_popup_screen_flags = 0u;
    fav_stock_turn_step(&s, stock_open_popup);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u);

    /* Orphaned DSP-bar dismissal (both timers 0, fid <= 42) clears bit 1. */
    s.softkey_temp_func_id = 10u;
    s.cw_edit_and_list_flags = CW_TEMP_FUNC_BIT;
    s.softkey_focus_timer = 0u;
    s.panel_popup_aux_timer = 200u;
    fav_clear_stale_temp_focus(&s);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u);
    s.panel_popup_aux_timer = 0u;
    fav_clear_stale_temp_focus(&s);
    assert((s.cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u);
}

static void test_menubus_sidecar_bind_preview_recall_and_ordinal_stability(void) {
    /* 1. Absent MBH1 on Menu 19-xx long-hold: error beep, no confirm beep, no FRAM write. */
    {
        MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
        s.radio_mode_flags = RADIO_MODE_MENU_ACTIVE_BIT;
        s.menu_selected_index = 159u;
        s.active_key_code = KEY_CODE_A;
        s.mbh1_present = false;
        assert(fav_long_hold_step(&s));
        assert(s.beep_error_calls == 1u && s.beep_confirm_calls == 0u);
        assert(s.fram_write_calls == 0u && s.fram_mb_write_calls == 0u);
    }

    /* 2. With MBH1 + sparse slots 1 (19-02), 7 (19-08), 95 (19-96 RO):
          bind live index 160 (slot 7 -> 19-08) to A and 161 (slot 95 RO -> 19-96) to B. */
    MenuFavState s = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    s.mbh1_present = true;
    s.mb_slot_installed[1] = true;
    s.mb_slot_installed[7] = true;
    s.mb_slot_installed[95] = true;
    s.mb_slot_read_only[95] = true;

    s.radio_mode_flags = RADIO_MODE_MENU_ACTIVE_BIT;
    s.menu_selected_index = 160u; /* slot 7 (19-08) */
    s.active_key_code = KEY_CODE_A;
    assert(fav_long_hold_step(&s));
    assert(s.beep_confirm_calls == 1u && s.beep_error_calls == 0u);
    /* Atomic write order: 0x5bf0 (2) first, 0x5800 (1) second. */
    assert(s.last_fram_write_order_len == 2u);
    assert(s.last_fram_write_order[0] == 2u && s.last_fram_write_order[1] == 1u);
    assert(s.fram[1] == FAV_MENUBUS_TAG && s.fram_mb[0] == FAV_MB_FRAM_MAGIC && s.fram_mb[1] == 7u);

    s.menu_selected_index = 161u; /* slot 95 (19-96 RO) */
    s.active_key_code = KEY_CODE_B;
    assert(fav_long_hold_step(&s));
    assert(s.fram[2] == FAV_MENUBUS_TAG && s.fram_mb[2] == 95u);

    /* 3. Shift preview renders inverted "19-08" and "19-96"; ordinal shift after adding slot 0 (19-01). */
    s.mb_slot_installed[0] = true; /* 19-08 moves 160 -> 161; 19-96 moves 161 -> 162 */
    s.fav_ram_magic = 0u;          /* simulate cold boot */
    s.fram_mb_read_calls = 0u;
    uint8_t flist_labels[43][6];
    memset(flist_labels, ' ', sizeof(flist_labels));
    flist_labels[10][0] = 0x33u;
    memcpy(&flist_labels[10][1], "WDH  ", 5);
    uint8_t payload[128];
    memset(payload, 0, sizeof(payload));
    fav_f_preview(&s, payload, flist_labels);
    assert(s.fram_mb_read_calls == 1u); /* sidecar loaded because 0x9f present */
    assert(payload[100] == 0x85u && memcmp(&payload[101], "19-08", 5) == 0);
    assert(payload[106] == 0x85u && memcmp(&payload[107], "19-96", 5) == 0);

    /* 4. Recall editable 19-08 opens live_is_menubus on slot 7; recall RO 19-96 opens Menu browse at 162. */
    s.radio_mode_flags = 0u;
    s.active_key_code = KEY_CODE_F;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_A;
    assert(fav_multi_press_step(&s));
    assert(s.live_is_menubus && s.live_menu == 7u && s.radio_mode_flags == 0u);

    s.live_is_menubus = false;
    s.live_menu = 0u;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_B;
    assert(fav_multi_press_step(&s));
    assert(!s.live_is_menubus && s.radio_mode_flags == RADIO_MODE_MENU_ACTIVE_BIT);
    assert(s.menu_selected_index == 162u);

    /* 5. Uninstalled consumer mod renders inverted "N/A" and error-beeps on recall. */
    s.mb_slot_installed[7] = false;
    s.radio_mode_flags = 0u;
    fav_f_preview(&s, payload, flist_labels);
    assert(payload[100] == 0x83u && memcmp(&payload[101], "N/A  ", 5) == 0);
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_A;
    s.beep_error_calls = 0u;
    assert(fav_multi_press_step(&s));
    assert(s.beep_error_calls == 1u && !s.live_is_menubus && s.radio_mode_flags == 0u);

    /* 6. Lazy read: non-Menu-19 FRAM performs 0 reads of 0x5bf0. */
    MenuFavState s2 = make_normal_chord(KEY_MATRIX_F_PLUS_A);
    s2.fram[0] = FAV_FRAM_MAGIC;
    s2.fram[1] = 0x0cu;
    s2.fram[2] = DEFAULT_SLOT_B;
    s2.fram[3] = DEFAULT_SLOT_C;
    fav_ensure_loaded(&s2);
    assert(s2.fram_read_calls == 1u && s2.fram_mb_read_calls == 0u);
}

int main(void) {
    test_reject_hold_actions_and_honor_tx_and_aux_focus();
    test_temp_focus_preserved_and_stale_cleared();
    test_first_boot_uses_ram_defaults_and_recalls_all_three();
    test_live_allowlist();
    test_corrupt_fram_reseeds_while_valid_mixed_fram_loads_cleanly();
    test_menu_browse_rebind_and_short_tap_safety();
    test_flist_bind_and_recall_toggle_and_adjustable();
    test_clar_and_guards_always_pass_through();
    test_f_preview_renders_menu_mnemonics_and_flist_labels();
    test_tool_pwr_bind_and_dynamic_resolution();
    test_menubus_sidecar_bind_preview_recall_and_ordinal_stability();
    puts("menu-favorites host C tests: 11/11 passed");
    return 0;
}
