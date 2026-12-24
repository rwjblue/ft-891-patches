/* Shift MULTI behavioral model. Keep in lockstep with entry.s. */

#ifndef FT891_SHIFT_MULTI_H
#define FT891_SHIFT_MULTI_H

#include <stdbool.h>
#include <stdint.h>

#include "include/dynamic_power.h"
#include "include/menu_live.h"
#include "include/rx_guards.h"

#define SM_KEY_MULTI 0u
#define SM_KEY_F 1u
#define SM_MATRIX_F_ONLY 0x02000000u

#define SM_MENU_MAX_EDITABLE 0x9au /* 01-01..16-23 (rotary editable) */
#define SM_MENU_MAX_INDEX 0x9eu    /* 01-01..18-03 (all 159 stock menu items) */
#define SM_MODS_MIN 0xa0u          /* durable MODS action codes (0xa0..0xbf) */
#define SM_MODS_MAX 0xbfu
#define SM_TOOL_PWR_CODE DP_SHARED_ACTION_CODE /* TOOL:PWR (band- and mode-aware dynamic TX power) */
#define SM_AUTO_TOAST_BASE 0xb0u   /* 0xb0..0xb5 = auto-resolved 16-01..16-06 */
#define SM_AUTO_TOAST_MAX 0xb5u
#define SM_FLIST_TAG_BASE 0xc0u    /* 0xc0..0xea = 0xc0 + func_id 0..42 */
#define SM_FLIST_MAX_ID 0x2au      /* 42 */

#define SM_DEFAULT_BINDING SM_TOOL_PWR_CODE /* TOOL:PWR (dynamic TX power) */

#define SM_RAM_MAGIC 0x1d1eu
#define SM_FRAM_MAGIC_LEGACY 0x4du  /* 'M' (v0.4 legacy record) */
#define SM_FRAM_MAGIC 0x53u         /* 'S' (v0.5+ explicit record) */
#define SM_FRAM_MAGIC_MENUBUS 0x42u /* 'B' (v0.7+ Menu Bus 19-xx physical slot_k) */
#define SM_MENUBUS_MAX_SLOTS 96u
#define SM_MENUBUS_TOAST_TAG 0x9fu
#define SM_TOAST_SENTINEL 0xfeu
#define SM_AUX_TIMER_SENTINEL 0x534du /* "SM" in panel_aux_popup_timer */

/* Bitmasks of stock multi_knob_adjust_dispatch (0x00bd20) adjustable func IDs:
 *   0..31:  2, 3, 8, 9, 10, 11, 12, 14, 15, 17, 30 -> 0x4002df0c
 *   32..47: 32, 33, 36, 37, 38, 39, 44             -> 0x10f3 */
#define SM_ADJ_MASK_LO 0x4002df0cu
#define SM_ADJ_MASK_HI 0x10f3u

#define SM_SPECIAL_GUARD FT891_GUARD_SPECIAL
#define SM_RADIO_NORMAL_GUARD FT891_GUARD_RADIO_NORMAL
#define SM_RADIO_BROWSE_MASK FT891_GUARD_RADIO_BROWSE_MASK
#define SM_RADIO_BROWSE_VAL FT891_GUARD_RADIO_BROWSE_VAL
#define SM_RADIO_DIRTY_BIT 0x02u
#define SM_POPUP_ALL_MASK FT891_GUARD_POPUP_ALL
#define SM_POPUP_HIGH_MASK FT891_GUARD_POPUP_HIGH
#define SM_POPUP_FLIST_ONLY FT891_GUARD_POPUP_FLIST_ONLY
#define SM_CW_EDIT_GUARD FT891_GUARD_CW_EDIT
#define SM_CW_TEMP_FUNC_BIT 0x02u
#define SM_LIST_GUARD FT891_GUARD_LIST
#define SM_TUNER_ACTIVE_BIT FT891_GUARD_TUNER_SCOPE
#define SM_KEY_SUPPRESS_BIT 0x01u

typedef struct {
    uint8_t key_dispatch_state;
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
    uint8_t menu_selected_index;
    uint8_t synth_tx_pwr_band_group; /* 0xff23af: 0..3 HF, 4..5 50 MHz */
    uint8_t synth_tx_mode_id;        /* 0xff23ab: 0/1 SSB, 4 AM, else other */
    uint8_t softkey_temp_func_id;
    uint16_t softkey_focus_timer;
    uint16_t panel_meter_agc_popup_timer;
    uint16_t panel_aux_popup_timer;
    uint8_t panel_meter_agc_popup_type;

    /* Simulated radio hooks & state */
    uint8_t flist_cursor_func_id;
    bool stock_adjust_clears_temp_bit;
    uint8_t status_overlay_flags;
    uint8_t toast_buf[28];

    /* Scratch RAM (0xFF9006..0xFF900b) + FRAM (0x5804..0x5806) */
    enum { SM_PASS, SM_TURN, SM_EXIT_PENDING } f_state; /* 0xff9017 */
    uint16_t ram_magic;
    uint8_t ram_buf[3]; /* [0] = 'S'/'M'/0x00, [1] = reserved, [2] = effective binding */
    uint8_t toast_entry; /* 0x00..0x9a menu or 0xc0..0xea F-LIST, else 0xff */
    uint8_t fram[3];

    /* Observability */
    unsigned int fram_read_calls;
    unsigned int fram_write_calls;
    unsigned int beep_confirm_calls;
    unsigned int stock_adjust_calls;
    uint8_t last_stock_adjust_temp_id;
    uint8_t last_stock_adjust_cw_flags;
    uint8_t last_stock_adjust_popup_flags;
    unsigned int popup_aux_close_calls;
    unsigned int popup_meter_agc_close_calls;
    unsigned int menu_edit_step_calls;
    uint8_t last_menu_edit_idx;
    unsigned int menu_save_calls;
    uint8_t last_menu_save_cursor;
    unsigned int stock_toast_calls;
    uint8_t last_stock_toast_temp_id;
    unsigned int menu_format_calls;
    uint8_t last_menu_format_idx;
    /* Menu Bus (MBH1) mock state */
    bool mbh1_available;
    bool mb_slot_installed[SM_MENUBUS_MAX_SLOTS];
    bool mb_slot_read_only[SM_MENUBUS_MAX_SLOTS];
    uint8_t mb_slot_title[SM_MENUBUS_MAX_SLOTS][15];
    unsigned int mb_step_calls;
    uint8_t last_mb_step_slot;
    unsigned int mb_toast_calls;
    /* Non-rotary [F]+push MULTI recall observability */
    bool fpa1_present;
    bool mods_code_installed[32];
    uint8_t mods_labels[32][6];
    unsigned int mods_dispatch_calls;
    uint8_t last_mods_dispatch_code;
    unsigned int flist_press_calls;
    uint8_t last_flist_press_id;
    unsigned int beep_error_calls;
    uint8_t menu_cursor_row;
} ShiftMultiState;

static inline bool sm_is_stock_adjustable(uint8_t func_id) {
    if (func_id < 32u) {
        return ((SM_ADJ_MASK_LO >> func_id) & 1u) != 0u;
    }
    if (func_id < 48u) {
        return ((SM_ADJ_MASK_HI >> (func_id - 32u)) & 1u) != 0u;
    }
    return false;
}

static inline bool sm_is_bindable_flist(uint8_t func_id) {
    return (func_id <= SM_FLIST_MAX_ID) &&
           func_id != 18u && func_id != 19u && func_id != 41u && func_id != 42u;
}

static inline bool sm_entry_is_valid(uint8_t val) {
    if (val <= SM_MENU_MAX_INDEX || (val >= SM_MODS_MIN && val <= SM_MODS_MAX)) {
        return true;
    }
    if (val >= SM_FLIST_TAG_BASE) {
        return sm_is_bindable_flist((uint8_t)(val - SM_FLIST_TAG_BASE));
    }
    return false;
}

static inline uint8_t sm_resolve_tx_pwr(const ShiftMultiState *s) {
    return dp_shared_resolve_tx_pwr(s->synth_tx_pwr_band_group, s->synth_tx_mode_id);
}

static inline void sm_ensure_loaded(ShiftMultiState *s) {
    if (s->ram_magic == SM_RAM_MAGIC) {
        return;
    }
    s->fram_read_calls++;
    for (int i = 0; i < 3; i++) {
        s->ram_buf[i] = s->fram[i];
    }
    bool valid = false;
    if (s->ram_buf[0] == SM_FRAM_MAGIC) {
        valid = sm_entry_is_valid(s->ram_buf[2]);
    } else if (s->ram_buf[0] == SM_FRAM_MAGIC_MENUBUS) {
        valid = s->ram_buf[2] < SM_MENUBUS_MAX_SLOTS;
    } else if (s->ram_buf[0] == SM_FRAM_MAGIC_LEGACY &&
               !(s->ram_buf[2] >= SM_MODS_MIN && s->ram_buf[2] <= SM_MODS_MAX)) {
        if (s->ram_buf[2] == 0x84u) {
            s->ram_buf[2] = SM_TOOL_PWR_CODE;
            valid = true;
        } else {
            valid = sm_entry_is_valid(s->ram_buf[2]);
        }
    }
    if (!valid) {
        s->ram_buf[0] = 0x00u; /* unpersisted default (lazy seed: 0 FRAM writes) */
        s->ram_buf[1] = 0xcau;
        s->ram_buf[2] = SM_DEFAULT_BINDING;
    }
    s->toast_entry = 0xffu;
    s->ram_magic = SM_RAM_MAGIC;
}

static inline void sm_save_dial(ShiftMultiState *s, uint8_t val) {
    sm_ensure_loaded(s);
    s->ram_buf[0] = SM_FRAM_MAGIC;
    s->ram_buf[2] = val;
    s->fram_write_calls++;
    for (int i = 0; i < 3; i++) {
        s->fram[i] = s->ram_buf[i];
    }
}

static inline void sm_save_dial_mb(ShiftMultiState *s, uint8_t slot_k) {
    sm_ensure_loaded(s);
    s->ram_buf[0] = SM_FRAM_MAGIC_MENUBUS;
    s->ram_buf[2] = slot_k;
    s->fram_write_calls++;
    for (int i = 0; i < 3; i++) {
        s->fram[i] = s->ram_buf[i];
    }
}

static inline bool sm_in_menu_browse(const ShiftMultiState *s) {
    if ((s->panel_special_mode_flags & SM_SPECIAL_GUARD) != 0u ||
        (s->radio_mode_flags & SM_RADIO_BROWSE_MASK) != SM_RADIO_BROWSE_VAL) {
        return false;
    }
    if (s->menu_selected_index <= SM_MENU_MAX_INDEX) {
        return true;
    }
    if (s->menu_selected_index >= 159u && s->mbh1_available) {
        unsigned int n = (unsigned int)(s->menu_selected_index - 159u);
        for (unsigned int k = 0u; k < SM_MENUBUS_MAX_SLOTS; ++k) {
            if (!s->mb_slot_installed[k]) {
                continue;
            }
            if (n == 0u) {
                return true;
            }
            n--;
        }
    }
    return false;
}

static inline bool sm_on_base_rx_screen(const ShiftMultiState *s) {
    return (s->panel_special_mode_flags & SM_SPECIAL_GUARD) == 0u &&
           (s->radio_mode_flags & SM_RADIO_NORMAL_GUARD) == 0u &&
           (s->cw_edit_and_list_flags & SM_CW_EDIT_GUARD) == 0u &&
           (s->panel_list_screen_flags & SM_LIST_GUARD) == 0u;
}

static inline bool sm_in_bindable_flist(const ShiftMultiState *s, uint8_t *out_func_id) {
    if (!sm_on_base_rx_screen(s) ||
        (s->panel_popup_screen_flags & SM_POPUP_HIGH_MASK) != SM_POPUP_FLIST_ONLY ||
        s->softkey_focus_timer != 0u) {
        return false;
    }
    if (!sm_is_bindable_flist(s->flist_cursor_func_id)) {
        return false;
    }
    if (out_func_id != 0) {
        *out_func_id = s->flist_cursor_func_id;
    }
    return true;
}

static inline bool sm_f_press(ShiftMultiState *s) {
    if ((s->panel_popup_screen_flags & 0x10u) == 0u &&
        s->ram_magic == SM_RAM_MAGIC &&
        (s->toast_entry == 0xccu || s->toast_entry == 0xceu)) {
        s->toast_entry = 0xffu;
    }
    if (sm_in_menu_browse(s)) {
        s->f_state = SM_EXIT_PENDING;
        return true;
    }
    if (sm_on_base_rx_screen(s) &&
        (s->panel_popup_screen_flags & SM_POPUP_HIGH_MASK) == 0u &&
        ((s->panel_popup_screen_flags & 0x08u) != 0u || s->softkey_focus_timer != 0u)) {
        s->f_state = SM_TURN;
    } else {
        s->f_state = SM_PASS;
    }
    return false;
}

static inline bool sm_menu_exit(ShiftMultiState *s) {
    if (s->f_state != SM_EXIT_PENDING) return false;
    s->f_state = SM_PASS;
    if (!(s->radio_mode_flags & SM_RADIO_BROWSE_VAL)) return false;
    s->radio_mode_flags &= (uint8_t)~SM_RADIO_BROWSE_VAL;
    return true;
}

static inline bool sm_f_chord(ShiftMultiState *s, uint8_t second_key) {
    if (second_key != SM_KEY_MULTI) {
        return false;
    }
    if (sm_in_menu_browse(s)) {
        if (s->menu_selected_index <= SM_MENU_MAX_INDEX) {
            sm_save_dial(s, s->menu_selected_index);
        } else {
            unsigned int n = (unsigned int)(s->menu_selected_index - 159u);
            uint8_t slot_k = 0xffu;
            for (unsigned int k = 0u; k < SM_MENUBUS_MAX_SLOTS; ++k) {
                if (!s->mb_slot_installed[k]) continue;
                if (n == 0u) {
                    slot_k = (uint8_t)k;
                    break;
                }
                n--;
            }
            if (slot_k >= SM_MENUBUS_MAX_SLOTS) {
                return false;
            }
            sm_save_dial_mb(s, slot_k);
        }
        s->key_event_flags = (uint8_t)(s->key_event_flags | SM_KEY_SUPPRESS_BIT);
        s->f_state = SM_PASS;
        s->beep_confirm_calls++;
        return true;
    }
    uint8_t func_id = 0u;
    if (sm_in_bindable_flist(s, &func_id)) {
        sm_save_dial(s, (uint8_t)(SM_FLIST_TAG_BASE + func_id));
        s->panel_popup_screen_flags =
            (uint8_t)(s->panel_popup_screen_flags & (uint8_t)~SM_POPUP_FLIST_ONLY);
        s->key_event_flags = (uint8_t)(s->key_event_flags | SM_KEY_SUPPRESS_BIT);
        s->f_state = SM_PASS;
        s->beep_confirm_calls++;
        return true;
    }
    /* Normal RX: [F] + push MULTI invokes non-rotary bindings. */
    if ((s->wait_display_flags & 0x80u) != 0u ||
        !sm_on_base_rx_screen(s) ||
        (s->panel_popup_screen_flags & SM_POPUP_HIGH_MASK) != 0u ||
        (s->tuner_active_flags & SM_TUNER_ACTIVE_BIT) != 0u) {
        return false;
    }
    sm_ensure_loaded(s);
    if (s->ram_buf[0] == SM_FRAM_MAGIC_MENUBUS) {
        uint8_t k = s->ram_buf[2];
        if (!s->mbh1_available || k >= SM_MENUBUS_MAX_SLOTS || !s->mb_slot_installed[k]) {
            s->beep_error_calls++;
            s->f_state = SM_PASS;
            s->key_event_flags |= SM_KEY_SUPPRESS_BIT;
            return true;
        }
        if (!s->mb_slot_read_only[k]) {
            return false; /* rotary: use F + turn */
        }
        uint8_t live = 159u;
        for (uint8_t j = 0u; j < k; ++j) {
            if (s->mb_slot_installed[j]) live++;
        }
        s->menu_selected_index = live;
        s->menu_cursor_row = 0u;
        s->radio_mode_flags = (uint8_t)((s->radio_mode_flags & (uint8_t)~0x04u) | 0x08u);
        s->beep_confirm_calls++;
        s->f_state = SM_PASS;
        s->key_event_flags |= SM_KEY_SUPPRESS_BIT;
        return true;
    }
    uint8_t val = s->ram_buf[2];
    if (val > SM_MENU_MAX_EDITABLE && val <= SM_MENU_MAX_INDEX) {
        s->menu_selected_index = val;
        s->menu_cursor_row = 0u;
        s->radio_mode_flags = (uint8_t)((s->radio_mode_flags & (uint8_t)~0x04u) | 0x08u);
        s->beep_confirm_calls++;
        s->f_state = SM_PASS;
        s->key_event_flags |= SM_KEY_SUPPRESS_BIT;
        return true;
    }
    if (val >= SM_MODS_MIN && val <= SM_MODS_MAX && val != SM_TOOL_PWR_CODE) {
        uint8_t idx = (uint8_t)(val - SM_MODS_MIN);
        if (!s->fpa1_present || !s->mods_code_installed[idx]) {
            s->beep_error_calls++;
        } else {
            s->mods_dispatch_calls++;
            s->last_mods_dispatch_code = val;
        }
        s->f_state = SM_PASS;
        s->key_event_flags |= SM_KEY_SUPPRESS_BIT;
        return true;
    }
    if (val >= SM_FLIST_TAG_BASE && val <= (SM_FLIST_TAG_BASE + SM_FLIST_MAX_ID)) {
        uint8_t fid = (uint8_t)(val - SM_FLIST_TAG_BASE);
        if (sm_is_stock_adjustable(fid)) {
            return false; /* rotary: use F + turn */
        }
        if (!sm_is_bindable_flist(fid)) {
            s->beep_error_calls++;
        } else {
            s->flist_press_calls++;
            s->last_flist_press_id = fid;
        }
        s->f_state = SM_PASS;
        s->key_event_flags |= SM_KEY_SUPPRESS_BIT;
        return true;
    }
    return false;
}

static inline void sm_close_aux_popup(ShiftMultiState *s) {
    s->panel_popup_screen_flags &= (uint8_t)~0x08u;
    s->panel_aux_popup_timer = 0u;
    s->popup_aux_close_calls++;
}

static inline void sm_menu_step_cb(void *ctx, uint8_t menu_idx) {
    ShiftMultiState *s = (ShiftMultiState *)ctx;
    s->menu_edit_step_calls++;
    s->last_menu_edit_idx = menu_idx;
    s->radio_mode_flags = (uint8_t)(s->radio_mode_flags | SM_RADIO_DIRTY_BIT);
}

static inline void sm_menu_save_cb(void *ctx, uint8_t cursor_at_save) {
    ShiftMultiState *s = (ShiftMultiState *)ctx;
    s->menu_save_calls++;
    s->last_menu_save_cursor = cursor_at_save;
}
static inline void sm_dispatch_binding(ShiftMultiState *s, uint8_t entry) {
    if ((s->panel_popup_screen_flags & 0x08u) != 0u) {
        sm_close_aux_popup(s);
    }
    if (s->ram_buf[0] == SM_FRAM_MAGIC_MENUBUS) {
        if (s->mbh1_available && entry < SM_MENUBUS_MAX_SLOTS && s->mb_slot_installed[entry] &&
            !s->mb_slot_read_only[entry]) {
            s->mb_step_calls++;
            s->last_mb_step_slot = entry;
            s->toast_entry = SM_MENUBUS_TOAST_TAG;
            s->softkey_temp_func_id = SM_TOAST_SENTINEL;
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags | SM_CW_TEMP_FUNC_BIT);
            s->softkey_focus_timer = 200u;
        }
        return;
    }
    uint8_t toast_tag = entry;
    if (entry == SM_TOOL_PWR_CODE) {
        entry = sm_resolve_tx_pwr(s);
        toast_tag = (uint8_t)(SM_AUTO_TOAST_BASE + (entry - DP_SHARED_MENU_HF_SSB));
    }
    if (entry >= SM_FLIST_TAG_BASE) {
        uint8_t func_id = (uint8_t)(entry - SM_FLIST_TAG_BASE);
        if (!sm_is_stock_adjustable(func_id)) {
            return; /* non-rotary toggle: invoke via F + push MULTI, no-op on turn */
        }
        s->softkey_temp_func_id = func_id;
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags | SM_CW_TEMP_FUNC_BIT);

        s->stock_adjust_calls++;
        s->last_stock_adjust_temp_id = s->softkey_temp_func_id;
        s->last_stock_adjust_cw_flags = s->cw_edit_and_list_flags;
        s->last_stock_adjust_popup_flags = s->panel_popup_screen_flags;
        s->panel_popup_screen_flags |= s->stock_adjust_popup;
        if (s->stock_adjust_popup & 0x08u) {
            s->panel_aux_popup_timer = 200u;
        }
        if (s->stock_adjust_popup & 0x10u) {
            s->panel_meter_agc_popup_timer = 200u;
            s->panel_meter_agc_popup_type = (func_id == 14u) ? 1u : 0u;
        }
        s->softkey_focus_timer = (s->stock_adjust_inactive || s->stock_adjust_popup) ? 0u : 200u;
        if (s->stock_adjust_clears_temp_bit) {
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~SM_CW_TEMP_FUNC_BIT);
        }
        /* Mark temp focus with private sentinel 0xfe so any external action
         * (e.g., menu-favorites recalling even the same func_id) immediately
         * replaces 0xfe and never collides with shift-multi ownership. */
        if (s->softkey_focus_timer != 0u) {
            s->toast_entry = entry;
            s->softkey_temp_func_id = SM_TOAST_SENTINEL;
            s->cw_edit_and_list_flags =
                (uint8_t)(s->cw_edit_and_list_flags | SM_CW_TEMP_FUNC_BIT);
        } else {
            s->cw_edit_and_list_flags &= (uint8_t)~SM_CW_TEMP_FUNC_BIT;
            if ((s->panel_popup_screen_flags & 0x08u) != 0u) {
                s->panel_aux_popup_timer = SM_AUX_TIMER_SENTINEL;
                s->toast_entry = entry;
            } else if ((s->panel_popup_screen_flags & 0x10u) != 0u) {
                s->toast_entry = entry;
            } else {
                s->toast_entry = 0xffu;
            }
        }
        return;
    }

    if (entry > SM_MENU_MAX_EDITABLE) {
        return; /* non-rotary Menu 17-18 or MODS tool: safe no-op on turn */
    }
    /* Scrollable Menu item (0x00..0x9a) */
    menu_live_edit_and_save(
        &s->menu_selected_index,
        &s->radio_mode_flags,
        entry,
        sm_menu_step_cb,
        sm_menu_save_cb,
        s
    );

    s->toast_entry = toast_tag;
    s->softkey_temp_func_id = SM_TOAST_SENTINEL;
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags | SM_CW_TEMP_FUNC_BIT);
    s->softkey_focus_timer = 200u;
}

static inline void sm_close_own_popup(ShiftMultiState *s) {
    if ((s->cw_edit_and_list_flags & SM_CW_TEMP_FUNC_BIT) != 0u &&
        s->softkey_temp_func_id == SM_TOAST_SENTINEL) {
        s->cw_edit_and_list_flags =
            (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~SM_CW_TEMP_FUNC_BIT);
        s->softkey_focus_timer = 0u;
    }
    if ((s->panel_popup_screen_flags & 0x08u) != 0u &&
        s->panel_aux_popup_timer == SM_AUX_TIMER_SENTINEL) {
        sm_close_aux_popup(s);
        s->toast_entry = 0xffu;
    } else if ((s->panel_popup_screen_flags & 0x10u) != 0u &&
               s->ram_magic == SM_RAM_MAGIC &&
               s->panel_meter_agc_popup_type < 2u &&
               s->toast_entry == (uint8_t)(0xccu + (s->panel_meter_agc_popup_type << 1u))) {
        s->panel_popup_screen_flags &= (uint8_t)~0x10u;
        s->panel_meter_agc_popup_timer = 0u;
        s->popup_meter_agc_close_calls++;
        s->toast_entry = 0xffu;
    }
}

static inline void sm_multi_knob_turn(ShiftMultiState *s) {
    bool continuing = s->active_key_code == SM_KEY_F &&
                      s->debounced_key_matrix == SM_MATRIX_F_ONLY &&
                      s->key_dispatch_state != 2u &&
                      s->f_state == SM_TURN;
    /* Before any handoff to stock, clear only our own temporary display focus
     * (0xfe toast sentinel, 0x534d DSP-bar timer sentinel, or owned Meter/AGC
     * popup). External/stock/favorite popups stay untouched. */
    sm_close_own_popup(s);
    if ((s->wait_display_flags & 0x80u) ||
        (s->debounced_key_matrix && (s->key_event_flags & SM_KEY_SUPPRESS_BIT) && !continuing)) goto stock;

    /* Shift MULTI: [F] held alone on clean operating screen (aux DSP bar allowed) */
    if ((s->panel_special_mode_flags & SM_SPECIAL_GUARD) == 0u &&
        s->active_key_code == SM_KEY_F &&
        s->debounced_key_matrix == SM_MATRIX_F_ONLY &&
        (s->panel_popup_screen_flags & SM_POPUP_HIGH_MASK) == 0u &&
        (s->tuner_active_flags & SM_TUNER_ACTIVE_BIT) == 0u) {
        sm_ensure_loaded(s);
        s->key_event_flags = (uint8_t)(s->key_event_flags | SM_KEY_SUPPRESS_BIT);
        s->f_state = SM_TURN;
        sm_dispatch_binding(s, s->ram_buf[2]);
        return;
    }

stock:
    /* Pass straight through to stock multi_knob_adjust_dispatch */
    s->stock_adjust_calls++;
    s->last_stock_adjust_temp_id = s->softkey_temp_func_id;
    s->last_stock_adjust_cw_flags = s->cw_edit_and_list_flags;
    s->last_stock_adjust_popup_flags = s->panel_popup_screen_flags;
}

static inline bool sm_toast_overlay_with_labels(
    ShiftMultiState *s,
    const uint8_t formatted_value[14],
    const uint8_t stock_title[14]
) {
    if (s->debounced_key_matrix != SM_MATRIX_F_ONLY) {
        sm_close_own_popup(s);
        s->stock_toast_calls++;
        s->last_stock_toast_temp_id = s->softkey_temp_func_id;
        return false;
    }
    if (s->softkey_focus_timer != 0u &&
        (s->cw_edit_and_list_flags & SM_CW_TEMP_FUNC_BIT) != 0u &&
        s->softkey_temp_func_id == SM_TOAST_SENTINEL &&
        s->ram_magic == SM_RAM_MAGIC) {
        bool is_auto = s->toast_entry >= SM_AUTO_TOAST_BASE &&
                       s->toast_entry <= SM_AUTO_TOAST_MAX;
        if (s->toast_entry == SM_MENUBUS_TOAST_TAG && s->ram_buf[0] == SM_FRAM_MAGIC_MENUBUS &&
            s->mbh1_available && s->ram_buf[2] < SM_MENUBUS_MAX_SLOTS &&
            s->mb_slot_installed[s->ram_buf[2]]) {
            s->status_overlay_flags |= 1u;
            s->mb_toast_calls++;
            return true;
        }
        if (s->toast_entry <= SM_MENU_MAX_EDITABLE || is_auto) {
            uint8_t idx = is_auto
                              ? (uint8_t)(DP_SHARED_MENU_HF_SSB +
                                          (s->toast_entry - SM_AUTO_TOAST_BASE))
                              : s->toast_entry;
            dp_shared_format_menu_toast(
                s->toast_buf, idx, is_auto, formatted_value, stock_title
            );
            s->status_overlay_flags |= 1u;
            s->menu_format_calls++;
            s->last_menu_format_idx = idx;
            return true;
        }
        if (s->toast_entry >= SM_FLIST_TAG_BASE &&
            sm_is_stock_adjustable((uint8_t)(s->toast_entry - SM_FLIST_TAG_BASE))) {
            s->softkey_temp_func_id = (uint8_t)(s->toast_entry - SM_FLIST_TAG_BASE);
            s->stock_toast_calls++;
            s->last_stock_toast_temp_id = s->softkey_temp_func_id;
            s->softkey_temp_func_id = SM_TOAST_SENTINEL;
            return true;
        }
    }
    s->stock_toast_calls++;
    s->last_stock_toast_temp_id = s->softkey_temp_func_id;
    return false;
}

static inline bool sm_toast_overlay(ShiftMultiState *s) {
    static const uint8_t kBlank[14] = {
        ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ',
    };
    return sm_toast_overlay_with_labels(s, kBlank, kBlank);
}

static inline void sm_f_preview(
    ShiftMultiState *s,
    uint8_t *payload,
    const uint8_t (*menu_labels)[35],
    const uint8_t (*function_labels)[6]
) {
    sm_ensure_loaded(s);
    payload[36] = (uint8_t)(payload[36] | 0x01u);
    for (int i = 0; i < 15; i++) {
        payload[41 + i] = ' ';
    }
    payload[41] = 'M';
    payload[42] = 'L';
    payload[43] = 'T';
    payload[44] = ':';

    if (s->ram_buf[0] == SM_FRAM_MAGIC_MENUBUS) {
        uint8_t k = s->ram_buf[2];
        if (s->mbh1_available && k < SM_MENUBUS_MAX_SLOTS && s->mb_slot_installed[k]) {
            for (int i = 0; i < 11; i++) {
                payload[45 + i] = s->mb_slot_title[k][i];
            }
        } else {
            static const uint8_t kNa[12] = "19-XX N/A  ";
            for (int i = 0; i < 11; i++) {
                payload[45 + i] = kNa[i];
            }
        }
        return;
    }

    uint8_t binding = s->ram_buf[2];
    if (binding == SM_TOOL_PWR_CODE) {
        binding = sm_resolve_tx_pwr(s);
    }
    if (binding <= SM_MENU_MAX_INDEX) {
        for (int i = 0; i < 11; i++) {
            payload[45 + i] = menu_labels[binding][15 + i];
        }
    } else if (binding >= SM_MODS_MIN && binding <= SM_MODS_MAX) {
        uint8_t idx = (uint8_t)(binding - SM_MODS_MIN);
        if (s->fpa1_present && s->mods_code_installed[idx]) {
            for (int i = 0; i < 5; i++) {
                payload[45 + i] = s->mods_labels[idx][1 + i];
            }
        } else {
            payload[45] = 'N';
            payload[46] = '/';
            payload[47] = 'A';
        }
    } else if (binding >= SM_FLIST_TAG_BASE && binding <= (SM_FLIST_TAG_BASE + SM_FLIST_MAX_ID)) {
        uint8_t fid = (uint8_t)(binding - SM_FLIST_TAG_BASE);
        for (int i = 0; i < 5; i++) {
            payload[45 + i] = function_labels[fid][1 + i];
        }
    }
}

#endif
