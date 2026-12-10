/*
 * Host C99 unit tests for patches/ssb-bfo-shortcut.
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>

#include "ssb_bfo_shortcut.h"

static SsbBfoState make_chord_state(void) {
    SsbBfoState s = {0};
    s.active_key_code = KEY_CODE_F;
    s.debounced_key_matrix = KEY_MATRIX_F_PLUS_CLAR;
    s.menu_selected_index = 0x15u;
    s.menu_cursor_row = 3u;
    s.radio_mode_flags = 0x26u; /* unrelated bits 5 & 1 + stale edit bit 2 */
    s.key_event_flags = 0x1au;  /* unrelated scan/debounced bits */
    return s;
}

static void assert_passthrough_untouched(const SsbBfoState *before,
                                         const SsbBfoState *after) {
    assert(after->menu_selected_index == before->menu_selected_index);
    assert(after->menu_cursor_row == before->menu_cursor_row);
    assert(after->radio_mode_flags == before->radio_mode_flags);
    assert(after->key_event_flags == before->key_event_flags);
    assert(after->beep_calls == 0u);
    assert(after->stock_multi_press_calls == 1u);
}

static void test_happy_path_opens_ssb_bfo(void) {
    SsbBfoState s = make_chord_state();
    bool handled = ssb_bfo_shortcut_step(&s);

    assert(handled);
    assert(s.menu_selected_index == 0x62u);
    assert(s.menu_cursor_row == 0u);
    /* bit 2 cleared, bit 3 set, unrelated bits 5 & 1 preserved */
    assert(s.radio_mode_flags == 0x2au);
    /* bit 0 set, unrelated bits preserved */
    assert(s.key_event_flags == 0x1bu);
    assert(s.beep_calls == 1u);
    assert(s.stock_multi_press_calls == 0u);
}

static void test_wrong_primary_key_passes_through(void) {
    const uint8_t other_keys[] = {0u, 2u, 3u, 4u, 5u, 11u, 31u};
    for (size_t i = 0; i < sizeof(other_keys); i++) {
        SsbBfoState before = make_chord_state();
        before.active_key_code = other_keys[i];
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }
}

static void test_wrong_key_matrix_passes_through(void) {
    const uint32_t other_matrices[] = {
        0x00000000u, /* no keys */
        0x02000000u, /* [F] alone */
        0x10000000u, /* [CLAR] alone */
        0x16000000u, /* [F] + [CLAR] + [A] */
        0x02080000u, /* [F] + [BAND] */
        0x12010000u, /* [F] + [CLAR] + extra byte-1 key */
        0x12000100u, /* [F] + [CLAR] + extra byte-2 mic key */
        0x12000001u, /* [F] + [CLAR] + extra byte-3 key */
    };
    for (size_t i = 0; i < sizeof(other_matrices) / sizeof(other_matrices[0]); i++) {
        SsbBfoState before = make_chord_state();
        before.debounced_key_matrix = other_matrices[i];
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }
}

static void test_guard_flags_block_interception(void) {
    const uint8_t radio_guards[] = {0x80u, 0x08u, 0x01u};
    for (size_t i = 0; i < sizeof(radio_guards); i++) {
        SsbBfoState before = make_chord_state();
        before.radio_mode_flags |= radio_guards[i];
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }

    {
        SsbBfoState before = make_chord_state();
        before.panel_special_mode_flags = 0x80u;
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }

    const uint8_t popup_guards[] = {0x80u, 0x40u, 0x20u, 0x10u};
    for (size_t i = 0; i < sizeof(popup_guards); i++) {
        SsbBfoState before = make_chord_state();
        before.panel_popup_screen_flags = popup_guards[i];
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }

    {
        SsbBfoState before = make_chord_state();
        before.cw_edit_and_list_flags = 0x80u;
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }

    const uint8_t list_guards[] = {0x80u, 0x10u};
    for (size_t i = 0; i < sizeof(list_guards); i++) {
        SsbBfoState before = make_chord_state();
        before.panel_list_screen_flags = list_guards[i];
        SsbBfoState after = before;
        assert(!ssb_bfo_shortcut_step(&after));
        assert_passthrough_untouched(&before, &after);
    }
}

static void test_non_blocking_bits_still_trigger(void) {
    SsbBfoState s = make_chord_state();
    s.panel_special_mode_flags = 0x7fu;
    s.panel_popup_screen_flags = 0x0fu;
    s.cw_edit_and_list_flags = 0x7fu;
    s.panel_list_screen_flags = 0x6fu;
    s.radio_mode_flags = 0x76u; /* all non-guard bits set, including edit bit 2 */

    assert(ssb_bfo_shortcut_step(&s));
    assert(s.menu_selected_index == 0x62u);
    assert(s.menu_cursor_row == 0u);
    assert(s.radio_mode_flags == 0x7au);
    assert(s.beep_calls == 1u);
    assert(s.stock_multi_press_calls == 0u);
}

int main(void) {
    test_happy_path_opens_ssb_bfo();
    test_wrong_primary_key_passes_through();
    test_wrong_key_matrix_passes_through();
    test_guard_flags_block_interception();
    test_non_blocking_bits_still_trigger();
    puts("ssb-bfo-shortcut host C tests: 5/5 passed");
    return 0;
}
