/*
 * Behavioral model for patches/idle-multi (FT-891 MAIN 01-10 two-dial MULTI patch).
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s so
 * host C unit tests exhaustively verify Dial 1 (plain idle MULTI fallback),
 * Dial 2 ([F] + turn MULTI shifted dial), on-radio binding (long-hold MULTI
 * and [F] + push MULTI), FRAM persistence, and sentinel-owned toast routing.
 */

#ifndef FT891_IDLE_MULTI_H
#define FT891_IDLE_MULTI_H

#include <stdbool.h>
#include <stdint.h>

#define IM_KEY_MULTI 0u
#define IM_KEY_F 1u
#define IM_MATRIX_F_ONLY 0x02000000u

#define IM_MENU_MAX_EDITABLE 0x9au /* 01-01..16-23 (excludes 17-01 RESET & 18-xx RO) */
#define IM_FLIST_TAG_BASE 0xc0u    /* 0xc0..0xea = 0xc0 + func_id 0..42 */
#define IM_FLIST_MAX_ID 0x2au      /* 42 */

#define IM_DEFAULT_DIAL1 (IM_FLIST_TAG_BASE + 10u) /* 0xca = WDH (IF Width) */
#define IM_DEFAULT_DIAL2 0x84u                     /* 16-01 HF SSB PWR */

#define IM_RAM_MAGIC 0x1d1eu
#define IM_FRAM_MAGIC 0x4du /* 'M' */
#define IM_TOAST_SENTINEL 0xfeu

/* Bitmasks of stock multi_knob_adjust_dispatch (0x00bd20) adjustable func IDs:
 *   0..31:  2, 3, 8, 9, 10, 11, 12, 14, 15, 17, 30 -> 0x4002df0c
 *   32..47: 32, 33, 36, 37, 38, 39, 44             -> 0x10f3 */
#define IM_ADJ_MASK_LO 0x4002df0cu
#define IM_ADJ_MASK_HI 0x10f3u

#define IM_SPECIAL_GUARD 0x80u
#define IM_RADIO_NORMAL_GUARD 0x89u
#define IM_RADIO_BROWSE_MASK 0x8du
#define IM_RADIO_BROWSE_VAL 0x08u
#define IM_RADIO_DIRTY_BIT 0x02u
#define IM_RADIO_EDIT_BIT 0x04u
#define IM_POPUP_ALL_MASK 0xf8u
#define IM_POPUP_HIGH_MASK 0xf0u
#define IM_POPUP_FLIST_ONLY 0x80u
#define IM_CW_EDIT_GUARD 0x80u
#define IM_CW_TEMP_FUNC_BIT 0x02u
#define IM_LIST_GUARD 0x90u
#define IM_TUNER_ACTIVE_BIT 0x02u
#define IM_KEY_SUPPRESS_BIT 0x01u

typedef struct {
    uint8_t active_key_code;
    uint32_t debounced_key_matrix;
    uint8_t panel_special_mode_flags;
    uint8_t radio_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t cw_edit_and_list_flags;
    uint8_t panel_list_screen_flags;
    uint8_t key_event_flags;
    uint8_t wait_display_flags;
    bool stock_adjust_inactive;
    uint8_t stock_adjust_popup;
    uint8_t tuner_active_flags;
    uint8_t softkey_and_scope_flags;
    uint8_t soft_key_assignments[3];
    uint8_t menu_selected_index;
    uint8_t softkey_temp_func_id;
    uint16_t softkey_focus_timer;

    /* Simulated radio hooks & state */
    uint8_t flist_cursor_func_id;
    bool stock_adjust_clears_temp_bit;
    uint8_t toast_buf[28];

    /* Scratch RAM (0xFF9006..0xFF900b) + FRAM (0x5804..0x5806) */
    bool shift_owned; /* 0xff9017: valid only while F remains held */
    uint16_t ram_magic;
    uint8_t ram_buf[3]; /* [0] = 'M', [1] = dial1, [2] = dial2 */
    uint8_t toast_entry; /* 0x00..0x9a menu or 0xc0..0xea F-LIST, else 0xff */
    uint8_t fram[3];

    /* Observability */
    unsigned int fram_read_calls;
    unsigned int fram_write_calls;
    unsigned int beep_click_calls;
    unsigned int beep_confirm_calls;
    unsigned int stock_adjust_calls;
    uint8_t last_stock_adjust_temp_id;
    uint8_t last_stock_adjust_cw_flags;
    unsigned int menu_edit_step_calls;
    uint8_t last_menu_edit_idx;
    unsigned int menu_save_calls;
    unsigned int stock_toast_calls;
    uint8_t last_stock_toast_temp_id;
    unsigned int menu_format_calls;
    uint8_t last_menu_format_idx;
    unsigned int stock_key_press_calls;
    unsigned int stock_key_short_release_calls;
} IdleMultiState;

static inline bool im_is_stock_adjustable(uint8_t func_id) {
    if (func_id < 32u) {
        return ((IM_ADJ_MASK_LO >> func_id) & 1u) != 0u;
    }
    if (func_id < 48u) {
        return ((IM_ADJ_MASK_HI >> (func_id - 32u)) & 1u) != 0u;
    }
    return false;
}

static inline bool im_is_bindable_flist(uint8_t func_id) {
    return (func_id <= IM_FLIST_MAX_ID) && im_is_stock_adjustable(func_id);
}

static inline bool im_entry_is_valid(uint8_t val) {
    if (val <= IM_MENU_MAX_EDITABLE) {
        return true;
    }
    if (val >= IM_FLIST_TAG_BASE) {
        return im_is_bindable_flist((uint8_t)(val - IM_FLIST_TAG_BASE));
    }
    return false;
}

static inline void im_ensure_loaded(IdleMultiState *s) {
    if (s->ram_magic == IM_RAM_MAGIC) {
        return;
    }
    s->fram_read_calls++;
    for (int i = 0; i < 3; i++) {
        s->ram_buf[i] = s->fram[i];
    }
    bool valid = (s->ram_buf[0] == IM_FRAM_MAGIC) &&
                 im_entry_is_valid(s->ram_buf[1]) &&
                 im_entry_is_valid(s->ram_buf[2]);
    if (!valid) {
        s->ram_buf[0] = IM_FRAM_MAGIC;
        s->ram_buf[1] = IM_DEFAULT_DIAL1;
        s->ram_buf[2] = IM_DEFAULT_DIAL2;
        s->fram_write_calls++;
        for (int i = 0; i < 3; i++) {
            s->fram[i] = s->ram_buf[i];
        }
    }
    s->toast_entry = 0xffu;
    s->ram_magic = IM_RAM_MAGIC;
}

static inline void im_save_dial(IdleMultiState *s, int dial_idx, uint8_t val) {
    im_ensure_loaded(s);
    s->ram_buf[0] = IM_FRAM_MAGIC;
    s->ram_buf[1 + dial_idx] = val;
    s->fram_write_calls++;
    for (int i = 0; i < 3; i++) {
        s->fram[i] = s->ram_buf[i];
    }
}

static inline bool im_in_menu_browse(const IdleMultiState *s) {
    return ((s->panel_special_mode_flags & IM_SPECIAL_GUARD) == 0u) &&
           ((s->radio_mode_flags & IM_RADIO_BROWSE_MASK) == IM_RADIO_BROWSE_VAL) &&
           (s->menu_selected_index <= IM_MENU_MAX_EDITABLE);
}

static inline bool im_in_bindable_flist(const IdleMultiState *s, uint8_t *out_func_id) {
    if ((s->panel_special_mode_flags & IM_SPECIAL_GUARD) != 0u ||
        (s->radio_mode_flags & IM_RADIO_NORMAL_GUARD) != 0u ||
        (s->cw_edit_and_list_flags & IM_CW_EDIT_GUARD) != 0u ||
        (s->panel_list_screen_flags & IM_LIST_GUARD) != 0u ||
        (s->panel_popup_screen_flags & IM_POPUP_HIGH_MASK) != IM_POPUP_FLIST_ONLY ||
        s->softkey_focus_timer != 0u) {
        return false;
    }
    if (!im_is_bindable_flist(s->flist_cursor_func_id)) {
        return false;
    }
    if (out_func_id != 0) {
        *out_func_id = s->flist_cursor_func_id;
    }
    return true;
}

static inline bool im_key_press(IdleMultiState *s, uint8_t key_code) {
    if (key_code == IM_KEY_F) {
        s->shift_owned = false;
        return false;
    }
    if (key_code != IM_KEY_MULTI) {
        return false;
    }
    if (im_in_menu_browse(s) || im_in_bindable_flist(s, 0)) {
        return true; /* short release delegates the click to stock */
    }
    return false;
}

static inline bool im_short_release(IdleMultiState *s, uint8_t key_code) {
    if (key_code != IM_KEY_MULTI) {
        return false;
    }
    if (im_in_menu_browse(s)) {
        s->stock_key_press_calls++;
        s->beep_click_calls++;
        s->radio_mode_flags = (uint8_t)(s->radio_mode_flags | IM_RADIO_EDIT_BIT);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        return true;
    }
    if (im_in_bindable_flist(s, 0)) {
        s->stock_key_press_calls++;
        s->beep_click_calls++;
        if ((s->key_event_flags & IM_KEY_SUPPRESS_BIT) == 0u) {
            s->stock_key_short_release_calls++;
        }
        return true;
    }
    return false;
}

static inline bool im_multi_press(IdleMultiState *s, uint8_t key_code) {
    if (key_code != IM_KEY_MULTI) {
        return false;
    }
    if (im_in_menu_browse(s) || im_in_bindable_flist(s, 0)) {
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        return true;
    }
    return false;
}

static inline bool im_long_hold(IdleMultiState *s, uint8_t key_code) {
    if (key_code != IM_KEY_MULTI) {
        return false;
    }
    if (im_in_menu_browse(s)) {
        im_save_dial(s, 0, s->menu_selected_index);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        s->beep_confirm_calls++;
        return true;
    }
    uint8_t func_id = 0u;
    if (im_in_bindable_flist(s, &func_id)) {
        im_save_dial(s, 0, (uint8_t)(IM_FLIST_TAG_BASE + func_id));
        s->panel_popup_screen_flags =
            (uint8_t)(s->panel_popup_screen_flags & (uint8_t)~IM_POPUP_FLIST_ONLY);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        s->beep_confirm_calls++;
        return true;
    }
    return false;
}

static inline bool im_f_chord(IdleMultiState *s, uint8_t second_key) {
    if (second_key != IM_KEY_MULTI) {
        return false;
    }
    if (im_in_menu_browse(s)) {
        im_save_dial(s, 1, s->menu_selected_index);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        s->beep_confirm_calls++;
        return true;
    }
    uint8_t func_id = 0u;
    if (im_in_bindable_flist(s, &func_id)) {
        im_save_dial(s, 1, (uint8_t)(IM_FLIST_TAG_BASE + func_id));
        s->panel_popup_screen_flags =
            (uint8_t)(s->panel_popup_screen_flags & (uint8_t)~IM_POPUP_FLIST_ONLY);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        s->beep_confirm_calls++;
        return true;
    }
    return false;
}

static inline void im_dispatch_binding(IdleMultiState *s, uint8_t entry) {
    if (entry >= IM_FLIST_TAG_BASE) {
        uint8_t func_id = (uint8_t)(entry - IM_FLIST_TAG_BASE);
        s->softkey_temp_func_id = func_id;
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags | IM_CW_TEMP_FUNC_BIT);

        s->stock_adjust_calls++;
        s->last_stock_adjust_temp_id = s->softkey_temp_func_id;
        s->last_stock_adjust_cw_flags = s->cw_edit_and_list_flags;
        s->panel_popup_screen_flags |= s->stock_adjust_popup;
        s->softkey_focus_timer = (s->stock_adjust_inactive || s->stock_adjust_popup) ? 0u : 200u;
        if (s->stock_adjust_clears_temp_bit) {
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~IM_CW_TEMP_FUNC_BIT);
        }
        /* Mark temp focus with private sentinel 0xfe so any external action
         * (e.g., menu-favorites recalling even the same func_id) immediately
         * replaces 0xfe and never collides with idle-multi ownership. */
        if (s->softkey_focus_timer != 0u) {
            s->toast_entry = entry;
            s->softkey_temp_func_id = IM_TOAST_SENTINEL;
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags | IM_CW_TEMP_FUNC_BIT);
        } else {
            s->cw_edit_and_list_flags &= (uint8_t)~IM_CW_TEMP_FUNC_BIT;
            s->toast_entry = (s->panel_popup_screen_flags & 0x18u) ? entry : 0xffu;
        }
        return;
    }

    /* Scrollable Menu item (0x00..0x9a) */
    uint8_t saved_idx = s->menu_selected_index;
    s->menu_selected_index = entry;
    s->radio_mode_flags =
        (uint8_t)(s->radio_mode_flags & (uint8_t)~IM_RADIO_DIRTY_BIT);
    s->menu_edit_step_calls++;
    s->last_menu_edit_idx = s->menu_selected_index;
    s->radio_mode_flags = (uint8_t)(s->radio_mode_flags | IM_RADIO_DIRTY_BIT);
    s->menu_save_calls++;
    s->radio_mode_flags =
        (uint8_t)(s->radio_mode_flags & (uint8_t)~IM_RADIO_DIRTY_BIT);
    s->menu_selected_index = saved_idx;

    s->toast_entry = entry;
    s->softkey_temp_func_id = IM_TOAST_SENTINEL;
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags | IM_CW_TEMP_FUNC_BIT);
    s->softkey_focus_timer = 200u;
}

static inline void im_multi_knob_turn(IdleMultiState *s) {
    bool continuing = s->active_key_code == IM_KEY_F &&
                      s->debounced_key_matrix == IM_MATRIX_F_ONLY &&
                      s->shift_owned;
    /* Before any handoff to stock, only clear temporary focus if it still carries our
     * private sentinel (0xfe). Any external temp focus (even for the same
     * func_id via menu-favorites) has softkey_temp_func_id != 0xfe and is
     * left completely intact for stock multi_knob_adjust_dispatch. */
    if ((s->cw_edit_and_list_flags & IM_CW_TEMP_FUNC_BIT) != 0u &&
        s->softkey_temp_func_id == IM_TOAST_SENTINEL) {
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~IM_CW_TEMP_FUNC_BIT);
        s->softkey_focus_timer = 0u;
    }
    if ((s->wait_display_flags & 0x80u) ||
        (s->debounced_key_matrix && (s->key_event_flags & IM_KEY_SUPPRESS_BIT) && !continuing)) goto stock;

    /* Dial 2: [F] held alone on clean operating screen */
    if ((s->panel_special_mode_flags & IM_SPECIAL_GUARD) == 0u &&
        s->active_key_code == IM_KEY_F &&
        s->debounced_key_matrix == IM_MATRIX_F_ONLY &&
        (s->panel_popup_screen_flags & IM_POPUP_ALL_MASK) == 0u &&
        (s->tuner_active_flags & IM_TUNER_ACTIVE_BIT) == 0u) {
        im_ensure_loaded(s);
        s->key_event_flags = (uint8_t)(s->key_event_flags | IM_KEY_SUPPRESS_BIT);
        s->shift_owned = true;
        im_dispatch_binding(s, s->ram_buf[2]);
        return;
    }

    /* Dial 1 fires ONLY when stock multi_knob_adjust_dispatch would be a no-op */
    bool stock_is_idle = false;
    if ((s->panel_special_mode_flags & IM_SPECIAL_GUARD) == 0u &&
        (s->panel_popup_screen_flags & IM_POPUP_ALL_MASK) == 0u &&
        (s->tuner_active_flags & IM_TUNER_ACTIVE_BIT) == 0u &&
        (s->cw_edit_and_list_flags & IM_CW_TEMP_FUNC_BIT) == 0u &&
        (s->softkey_and_scope_flags & 0x80u) == 0u) {
        uint8_t slot = (uint8_t)(s->softkey_and_scope_flags & 0x03u);
        if (slot < 3u && !im_is_stock_adjustable(s->soft_key_assignments[slot])) {
            stock_is_idle = true;
        }
    }

    if (stock_is_idle) {
        im_ensure_loaded(s);
        im_dispatch_binding(s, s->ram_buf[1]);
        return;
    }

stock:
    /* Pass straight through to stock multi_knob_adjust_dispatch */
    s->stock_adjust_calls++;
    s->last_stock_adjust_temp_id = s->softkey_temp_func_id;
    s->last_stock_adjust_cw_flags = s->cw_edit_and_list_flags;
}

static inline bool im_toast_overlay(IdleMultiState *s) {
    if (s->softkey_focus_timer != 0u &&
        (s->cw_edit_and_list_flags & IM_CW_TEMP_FUNC_BIT) != 0u &&
        s->softkey_temp_func_id == IM_TOAST_SENTINEL &&
        s->ram_magic == IM_RAM_MAGIC) {
        if (s->toast_entry <= IM_MENU_MAX_EDITABLE) {
            for (int i = 0; i < 28; i++) {
                s->toast_buf[i] = 0x20u;
            }
            s->menu_format_calls++;
            s->last_menu_format_idx = s->toast_entry;
            return true;
        }
        if (s->toast_entry >= IM_FLIST_TAG_BASE &&
            im_is_bindable_flist((uint8_t)(s->toast_entry - IM_FLIST_TAG_BASE))) {
            s->softkey_temp_func_id = (uint8_t)(s->toast_entry - IM_FLIST_TAG_BASE);
            s->stock_toast_calls++;
            s->last_stock_toast_temp_id = s->softkey_temp_func_id;
            s->softkey_temp_func_id = IM_TOAST_SENTINEL;
            return true;
        }
    }
    s->stock_toast_calls++;
    s->last_stock_toast_temp_id = s->softkey_temp_func_id;
    return false;
}

static inline void im_f_preview(
    IdleMultiState *s,
    uint8_t *payload,
    const uint8_t (*menu_labels)[35],
    const uint8_t (*function_labels)[6]
) {
    im_ensure_loaded(s);
    payload[36] = (uint8_t)(payload[36] | 0x01u);
    for (int i = 0; i < 15; i++) {
        payload[41 + i] = ' ';
    }
    payload[41] = 'M';
    payload[42] = 'L';
    payload[43] = 'T';
    payload[44] = ':';

    uint8_t dial2 = s->ram_buf[2];
    if (dial2 <= IM_MENU_MAX_EDITABLE) {
        for (int i = 0; i < 11; i++) {
            payload[45 + i] = menu_labels[dial2][15 + i];
        }
    } else if (dial2 >= IM_FLIST_TAG_BASE && dial2 <= (IM_FLIST_TAG_BASE + IM_FLIST_MAX_ID)) {
        uint8_t fid = (uint8_t)(dial2 - IM_FLIST_TAG_BASE);
        for (int i = 0; i < 5; i++) {
            payload[45 + i] = function_labels[fid][1 + i];
        }
    }
}

#endif
