/*
 * Behavioral model for the FT-891 Universal Favorites patch ([F]+[A]/[B]/[C]).
 *
 * Original code (MIT). Supports binding each of the 3 slots ([F]+[A], [F]+[B],
 * [F]+[C]) to EITHER any of the 159 numbered menu items (0x00..0x9e) OR any of
 * the 43 F-LIST front-panel functions (0xc0..0xea = 0xc0 + func_id), leaving
 * [CLAR] and [F]+[CLAR] untouched for RIT/XIT and future soft-key paging (#1).
 */

#ifndef FT891_MENU_FAVORITES_H
#define FT891_MENU_FAVORITES_H

#include <stdbool.h>
#include <stdint.h>

#include "include/dynamic_power.h"
#include "include/rx_guards.h"

#define KEY_CODE_F 1u
#define KEY_CODE_A 2u
#define KEY_CODE_B 3u
#define KEY_CODE_C 5u

#define KEY_MATRIX_F_PLUS_A 0x06000000u
#define KEY_MATRIX_F_PLUS_B 0x0a000000u
#define KEY_MATRIX_F_PLUS_C 0x22000000u

#define MENU_MAX_INDEX 0x9eu /* 158 (18-03) */
#define TOOL_PWR_CODE 0xa5u  /* TOOL:PWR (dynamic TX power) */
#define FLIST_TAG_BASE 0xc0u /* 0xc0..0xea -> F-LIST function ID 0..42 */
#define FLIST_MAX_ID 0x2au   /* 42 */
#define FLIST_TAG_MAX (FLIST_TAG_BASE + FLIST_MAX_ID)

#define DEFAULT_SLOT_A (FLIST_TAG_BASE + 15u) /* 0xcf: F-LIST DNR */
#define DEFAULT_SLOT_B (FLIST_TAG_BASE + 5u)  /* 0xc5: F-LIST IPO */
#define DEFAULT_SLOT_C (FLIST_TAG_BASE + 10u) /* 0xca: F-LIST WDH */

#define FAV_RAM_MAGIC 0xfa55u
#define FAV_FRAM_MAGIC 0x46u /* 'F' */

#define SPECIAL_MODE_GUARD_MASK FT891_GUARD_SPECIAL /* bit 7: write/LED test, bit 1: Version Info */
#define RADIO_MODE_NORMAL_GUARD FT891_GUARD_RADIO_NORMAL
#define RADIO_MODE_BROWSE_MASK FT891_GUARD_RADIO_BROWSE_MASK
#define RADIO_MODE_BROWSE_VAL FT891_GUARD_RADIO_BROWSE_VAL
#define POPUP_SCREEN_GUARD_MASK FT891_GUARD_POPUP_HIGH
#define POPUP_FLIST_ONLY_VAL FT891_GUARD_POPUP_FLIST_ONLY
#define CW_EDIT_GUARD_MASK FT891_GUARD_CW_EDIT
#define CW_TEMP_FUNC_BIT 0x02u /* bit 1: temporary focused function active */
#define LIST_SCREEN_GUARD_MASK FT891_GUARD_LIST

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
    uint8_t active_function_id;
    uint8_t softkey_temp_func_id;
    uint16_t softkey_focus_timer;
    uint16_t panel_popup_aux_timer;
    uint8_t wait_display_flags;
    uint8_t synth_tx_pwr_band_group; /* 0xff23af: 0..3 HF, 4..5 50 MHz */
    uint8_t synth_tx_mode_id;        /* 0xff23ab: 0/1 SSB, 4 AM, else other */
    uint8_t live_menu; /* zero when the live overlay is closed */
    bool live_is_auto; /* true when live_menu was opened via TOOL:PWR (tag 0x51) */
    unsigned int beep_error_calls;
    bool func_press_arms_aux;

    /* Simulated F-LIST cursor return value and dispatch hooks */
    uint8_t flist_cursor_func_id;
    bool func_press_arms_toast;
    bool func_press_sets_suppress;

    uint16_t fav_ram_magic;
    uint8_t fav_ram_buf[4]; /* [0] = 'F', [1..3] = slots A, B, C */
    uint8_t fram[4];        /* FRAM 0x5800..0x5803 */

    unsigned int beep_click_calls;
    unsigned int beep_confirm_calls;
    unsigned int fram_read_calls;
    unsigned int fram_write_calls;
    unsigned int func_press_calls;
    unsigned int func_short_release_calls;
    uint8_t last_func_press_id;
    uint8_t last_func_press_popup_flags;
    uint8_t last_func_short_release_id;
    unsigned int stock_press_calls;
    unsigned int stock_short_release_calls;
    unsigned int stock_long_hold_calls;
    unsigned int stock_multi_press_calls;
} MenuFavState;

static inline bool fav_entry_is_valid(uint8_t val) {
    return (val <= MENU_MAX_INDEX) ||
           (val == TOOL_PWR_CODE) ||
           (val >= FLIST_TAG_BASE && val <= FLIST_TAG_MAX);
}

static inline uint8_t fav_resolve_tx_pwr(const MenuFavState *s) {
    return dp_shared_resolve_tx_pwr(s->synth_tx_pwr_band_group, s->synth_tx_mode_id);
}

static inline void fav_live_format_toast(
    const MenuFavState *s,
    uint8_t toast_buf[28],
    const uint8_t formatted_value[14],
    const uint8_t stock_title[14]
) {
    dp_shared_format_menu_toast(
        toast_buf, s->live_menu, s->live_is_auto, formatted_value, stock_title
    );
}

static inline int fav_key_to_slot(uint8_t key_code) {
    switch (key_code) {
    case KEY_CODE_A:
        return 0;
    case KEY_CODE_B:
        return 1;
    case KEY_CODE_C:
        return 2;
    default:
        return -1;
    }
}

static inline int fav_matrix_to_slot(uint32_t matrix) {
    switch (matrix) {
    case KEY_MATRIX_F_PLUS_A:
        return 0;
    case KEY_MATRIX_F_PLUS_B:
        return 1;
    case KEY_MATRIX_F_PLUS_C:
        return 2;
    default:
        return -1;
    }
}

static inline int fav_menu_browse_slot(const MenuFavState *s) {
    if ((s->panel_special_mode_flags & SPECIAL_MODE_GUARD_MASK) != 0u) {
        return -1;
    }
    if ((s->radio_mode_flags & RADIO_MODE_BROWSE_MASK) != RADIO_MODE_BROWSE_VAL) {
        return -1;
    }
    return fav_key_to_slot(s->active_key_code);
}

static inline void fav_ensure_loaded(MenuFavState *s) {
    if (s->fav_ram_magic == FAV_RAM_MAGIC) {
        return;
    }
    s->fram_read_calls++;
    for (int i = 0; i < 4; i++) {
        s->fav_ram_buf[i] = s->fram[i];
    }
    bool valid = (s->fav_ram_buf[0] == FAV_FRAM_MAGIC);
    for (int i = 1; i <= 3; i++) {
        if (!fav_entry_is_valid(s->fav_ram_buf[i])) {
            valid = false;
        }
    }
    if (!valid) {
        s->fav_ram_buf[0] = FAV_FRAM_MAGIC;
        s->fav_ram_buf[1] = DEFAULT_SLOT_A;
        s->fav_ram_buf[2] = DEFAULT_SLOT_B;
        s->fav_ram_buf[3] = DEFAULT_SLOT_C;
    }
    s->fav_ram_magic = FAV_RAM_MAGIC;
}

static inline void fav_save_slot(MenuFavState *s, int slot, uint8_t value) {
    fav_ensure_loaded(s);
    s->fav_ram_buf[0] = FAV_FRAM_MAGIC;
    s->fav_ram_buf[1 + slot] = value;
    s->fram_write_calls++;
    for (int i = 0; i < 4; i++) {
        s->fram[i] = s->fav_ram_buf[i];
    }
}

static inline bool fav_bind_mods(MenuFavState *s, int slot, uint8_t code) {
    if (slot < 0 || slot > 2 || code != TOOL_PWR_CODE) {
        return false;
    }
    fav_save_slot(s, slot, code);
    return true;
}

static inline bool fav_key_press_step(MenuFavState *s) {
    if (fav_menu_browse_slot(s) < 0) {
        s->stock_press_calls++;
        return false;
    }
    /* Click and leave key_event_flags bit 0 clear so long-hold timer runs. */
    s->beep_click_calls++;
    return true;
}

static inline bool fav_short_release_step(MenuFavState *s) {
    if (fav_menu_browse_slot(s) < 0) {
        s->stock_short_release_calls++;
        return false;
    }
    /* Released early: consume cleanly without changing favorites or soft keys. */
    s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
    return true;
}

static inline bool fav_long_hold_step(MenuFavState *s) {
    int slot = fav_menu_browse_slot(s);
    if (slot < 0) {
        s->stock_long_hold_calls++;
        return false;
    }
    if (s->menu_selected_index <= MENU_MAX_INDEX) {
        fav_save_slot(s, slot, s->menu_selected_index);
    }
    s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
    s->beep_confirm_calls++;
    return true;
}

static inline bool fav_reject_momentary(MenuFavState *s, uint8_t fid) {
    if (fid != 18u && fid != 19u && fid != 41u && fid != 42u) return false;
    s->key_event_flags |= KEY_EVENT_SUPPRESS_BIT;
    s->beep_error_calls++;
    return true;
}

static inline bool fav_multi_press_step(MenuFavState *s) {
    /* Suppress accidental second-key chords while holding A/B/C in menu browse. */
    if (fav_menu_browse_slot(s) >= 0) {
        s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
        return true;
    }

    if (s->active_key_code != KEY_CODE_F) {
        s->stock_multi_press_calls++;
        return false;
    }
    int slot = fav_matrix_to_slot(s->debounced_key_matrix);
    if (slot < 0 || (s->wait_display_flags & 0x80u)) {
        s->stock_multi_press_calls++;
        return false;
    }
    if ((s->panel_special_mode_flags & SPECIAL_MODE_GUARD_MASK) != 0u ||
        (s->radio_mode_flags & RADIO_MODE_NORMAL_GUARD) != 0u ||
        (s->cw_edit_and_list_flags & CW_EDIT_GUARD_MASK) != 0u ||
        (s->panel_list_screen_flags & LIST_SCREEN_GUARD_MASK) != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }

    uint8_t popups = (uint8_t)(s->panel_popup_screen_flags & POPUP_SCREEN_GUARD_MASK);

    /* Inside F-LIST (bit 7 only): bind highlighted F-LIST function to slot. */
    if (popups == POPUP_FLIST_ONLY_VAL) {
        uint8_t func_id = s->flist_cursor_func_id;
        if (fav_reject_momentary(s, func_id)) return true;
        if (func_id <= FLIST_MAX_ID) {
            fav_save_slot(s, slot, (uint8_t)(FLIST_TAG_BASE + func_id));
            s->panel_popup_screen_flags =
                (uint8_t)(s->panel_popup_screen_flags & (uint8_t)~0x80u);
            s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
            s->beep_confirm_calls++;
            return true;
        }
        s->stock_multi_press_calls++;
        return false;
    }

    /* Any other popup active -> pass through untouched. */
    if (popups != 0u) {
        s->stock_multi_press_calls++;
        return false;
    }

    /* Normal operating screen: recall saved Menu item or F-LIST function. */
    fav_ensure_loaded(s);
    uint8_t entry = s->fav_ram_buf[1 + slot];
    if (entry >= FLIST_TAG_BASE && entry <= FLIST_TAG_MAX) {
        uint8_t func_id = (uint8_t)(entry - FLIST_TAG_BASE);
        if (fav_reject_momentary(s, func_id)) return true;
        s->active_function_id = func_id;
        s->panel_popup_aux_timer = 0u;
        s->panel_popup_screen_flags &= (uint8_t)~0x08u;
        /* Isolate this dispatch from any pre-existing focus timer/temp focus. */
        s->softkey_focus_timer = 0u;
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~CW_TEMP_FUNC_BIT);
        s->key_event_flags =
            (uint8_t)(s->key_event_flags & (uint8_t)~KEY_EVENT_SUPPRESS_BIT);
        s->panel_popup_screen_flags = (uint8_t)(s->panel_popup_screen_flags | 0x80u);

        s->func_press_calls++;
        s->last_func_press_id = func_id;
        s->last_func_press_popup_flags = s->panel_popup_screen_flags;
        if (s->func_press_arms_aux) s->panel_popup_aux_timer = 200u;
        if (s->func_press_arms_toast) {
            s->softkey_focus_timer = 200u;
        }
        if (s->func_press_sets_suppress) {
            s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
        }

        s->panel_popup_screen_flags =
            (uint8_t)(s->panel_popup_screen_flags & (uint8_t)~0x80u);

        if ((s->key_event_flags & KEY_EVENT_SUPPRESS_BIT) == 0u) {
            s->func_short_release_calls++;
            s->last_func_short_release_id = func_id;
        }
        if (s->softkey_focus_timer || s->panel_popup_aux_timer) {
            s->softkey_temp_func_id = func_id;
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags | CW_TEMP_FUNC_BIT);
        }
        s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
        return true;
    }

    bool is_auto = false;
    if (entry == TOOL_PWR_CODE) {
        entry = fav_resolve_tx_pwr(s);
        is_auto = true;
    }
    if (entry == 0x0cu || entry == 0x62u || (entry >= 0x84u && entry <= 0x89u)) {
        if (!(s->radio_mode_flags & 0x06u) && !(s->panel_popup_screen_flags & 0x08u) &&
            !(s->panel_special_mode_flags & 2u)) {
            s->live_menu = entry;
            s->live_is_auto = is_auto;
        }
    } else {
        s->menu_selected_index = entry;
        s->menu_cursor_row = 0u;
        s->radio_mode_flags =
            (uint8_t)((s->radio_mode_flags & (uint8_t)~RADIO_MODE_MENU_EDIT_BIT) |
                      RADIO_MODE_MENU_ACTIVE_BIT);
    }
    s->key_event_flags = (uint8_t)(s->key_event_flags | KEY_EVENT_SUPPRESS_BIT);
    s->beep_confirm_calls++;
    return true;
}

static inline void fav_clear_stale_temp_focus(MenuFavState *s) {
    if ((s->cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) == 0u) {
        return;
    }
    if (s->softkey_temp_func_id > FLIST_MAX_ID) {
        return;
    }
    if (s->softkey_focus_timer != 0u || s->panel_popup_aux_timer != 0u) {
        return;
    }
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~CW_TEMP_FUNC_BIT);
}

static inline void fav_stock_turn_step(
    MenuFavState *s,
    void (*stock_route)(MenuFavState *)
) {
    fav_clear_stale_temp_focus(s);
    bool preserve = (s->cw_edit_and_list_flags & CW_TEMP_FUNC_BIT) != 0u &&
                    s->softkey_temp_func_id <= FLIST_MAX_ID &&
                    s->softkey_focus_timer != 0u;
    uint8_t saved_fid = s->softkey_temp_func_id;
    stock_route(s);
    if (preserve &&
        s->softkey_focus_timer != 0u &&
        (s->panel_popup_screen_flags & 0xf8u) == 0u &&
        s->softkey_temp_func_id == saved_fid) {
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags | CW_TEMP_FUNC_BIT);
    }
}

#include "include/menu_abbr_table.h"

static inline void fav_f_preview(
    MenuFavState *s,
    uint8_t *payload,
    const uint8_t function_labels[43][6]
) {
    fav_ensure_loaded(s);
    for (int slot = 0; slot < 3; slot++) {
        uint8_t entry = s->fav_ram_buf[1 + slot];
        uint8_t *dst = payload + 100 + slot * 6;
        if (entry <= MENU_MAX_INDEX) {
            const char *abbr = &FAV_MENU_ABBR_TABLE[entry * 3u];
            dst[0] = 0x83u;
            dst[1] = (uint8_t)abbr[0];
            dst[2] = (uint8_t)abbr[1];
            dst[3] = (uint8_t)abbr[2];
            dst[4] = ' ';
            dst[5] = ' ';
        } else if (entry == TOOL_PWR_CODE) {
            dst[0] = 0x83u;
            dst[1] = 'P';
            dst[2] = 'W';
            dst[3] = 'R';
            dst[4] = ' ';
            dst[5] = ' ';
        } else if (entry >= FLIST_TAG_BASE && entry <= FLIST_TAG_MAX) {
            uint8_t fid = (uint8_t)(entry - FLIST_TAG_BASE);
            dst[0] = (uint8_t)((function_labels[fid][0] & 0x07u) | 0x80u);
            for (int j = 1; j < 6; j++) {
                dst[j] = function_labels[fid][j];
            }
        }
    }
}

#endif
