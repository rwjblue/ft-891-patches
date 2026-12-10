/*
 * Behavioral model for the FT-891 11-07 SSB BFO shortcut patch.
 *
 * Original code (MIT). Mirrors the exact state transitions implemented in
 * entry.s so host C unit tests can exhaustively check every guard bit and
 * chord combination without hardware.
 */

#ifndef FT891_SSB_BFO_SHORTCUT_H
#define FT891_SSB_BFO_SHORTCUT_H

#include <stdbool.h>
#include <stdint.h>

#define KEY_CODE_F 1u
#define KEY_MATRIX_F_PLUS_CLAR 0x12000000u
#define MENU_INDEX_SSB_BFO 0x62u

#define SPECIAL_MODE_GUARD_MASK 0x80u /* bit 7: write / LED test mode */
#define RADIO_MODE_GUARD_MASK 0x89u   /* bit 7: align, bit 3: menu, bit 0: reset */
#define POPUP_SCREEN_GUARD_MASK 0xf0u /* bits 7..4: F-LIST, Band, Mode, Meter/AGC */
#define CW_EDIT_GUARD_MASK 0x80u      /* bit 7: CW text editor active */
#define LIST_SCREEN_GUARD_MASK 0x90u  /* bit 7: Memory list, bit 4: QMB list */

#define RADIO_MODE_MENU_EDIT_BIT 0x04u
#define RADIO_MODE_MENU_ACTIVE_BIT 0x08u
#define KEY_EVENT_SUPPRESS_BIT 0x01u

typedef struct {
    uint8_t active_key_code;
    uint32_t debounced_key_matrix;
    uint8_t panel_special_mode_flags;
    uint8_t radio_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t cw_edit_and_list_flags;
    uint8_t panel_list_screen_flags;
    uint8_t key_event_flags;
    uint8_t menu_selected_index;
    uint8_t menu_cursor_row;
    unsigned int beep_calls;
    unsigned int stock_multi_press_calls;
} SsbBfoState;

static inline bool ssb_bfo_shortcut_step(SsbBfoState *s) {
    if (s->active_key_code != KEY_CODE_F) {
        s->stock_multi_press_calls++;
        return false;
    }
    if (s->debounced_key_matrix != KEY_MATRIX_F_PLUS_CLAR) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->panel_special_mode_flags & SPECIAL_MODE_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->radio_mode_flags & RADIO_MODE_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->panel_popup_screen_flags & POPUP_SCREEN_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->cw_edit_and_list_flags & CW_EDIT_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->panel_list_screen_flags & LIST_SCREEN_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }

    s->menu_selected_index = MENU_INDEX_SSB_BFO;
    s->menu_cursor_row = 0u;
    s->radio_mode_flags =
        (uint8_t)((s->radio_mode_flags & (uint8_t)~RADIO_MODE_MENU_EDIT_BIT) |
                  RADIO_MODE_MENU_ACTIVE_BIT);
    s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
    s->beep_calls++;
    return true;
}

#endif
