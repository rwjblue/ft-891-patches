/*
 * Behavioral model for patches/key-bus (MAIN 01-10 shared 32-key hook bus
 * with 2.0 s [F] Menu long-hold, 250 ms peek-and-cancel, and f_preview).
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s so
 * host C unit tests can exhaustively verify dispatch, [F] hold timing,
 * peek-and-cancel release, and Shift-layer preview callbacks.
 */

#ifndef FT891_KEY_BUS_H
#define FT891_KEY_BUS_H

#include <stdbool.h>
#include <stdint.h>

#include "include/rx_guards.h"

#define KEY_BUS_NUM_KEYS 32u
#define KEY_BUS_NUM_PREVIEW 8u
#define KEY_BUS_NUM_MODAL 8u
#define KEY_BUS_NUM_TURN 8u
#define KEY_BUS_PHASE_PRESS 0u
#define KEY_BUS_PHASE_SHORT_RELEASE 1u
#define KEY_BUS_PHASE_LONG_HOLD 2u
#define KEY_BUS_PHASE_MULTI_PRESS 3u
#define KEY_BUS_PHASE_REPEAT 4u
#define KEY_BUS_PHASE_FINAL 5u
#define KEY_BUS_KEY_F 1u
#define KEY_BUS_NO_KEY 0xffu
#define KEY_BUS_HOLD_RELOAD 200u
#define KEY_BUS_PREVIEW_THRESHOLD 150u /* 200 - 50 ticks = 250 ms */

typedef bool (*KeyBusHandler)(void *ctx, uint8_t key_code);
typedef bool (*KeyBusModalHandler)(void *ctx, uint8_t key_code, uint8_t phase);
typedef void (*KeyBusPreviewHandler)(void *ctx, uint8_t *payload);

typedef struct {
    uint8_t key_dispatch_state;       /* 0xff2408 */
    uint8_t active_key_code;          /* 0xff2409 */
    uint8_t key_hold_timer;           /* 0xff240b */
    uint8_t debounced_key_matrix[4];  /* 0xff2410..0xff2413 */
    uint8_t key_event_flags;          /* 0xff200f (bit 0 = suppress) */
    uint8_t wait_display_flags;       /* 0xff2011 (bit 7 = TX) */
    uint8_t radio_mode_flags;         /* 0xff2023 */
    uint8_t cw_edit_and_list_flags;   /* 0xff2024 */
    uint8_t panel_popup_screen_flags; /* 0xff2031 */
    uint8_t panel_list_screen_flags;  /* 0xff2032 */
    uint8_t vfo_temp_and_tx_flags;
    uint8_t panel_test_mode_flags;
    uint8_t panel_tx_trigger_flags;
    uint8_t panel_special_mode_flags; /* 0xff2045 */
    uint8_t f_hold_flags;             /* 0xff9016 (bit 0 = 2nd 1 s phase) */

    KeyBusHandler press[KEY_BUS_NUM_KEYS];
    KeyBusHandler short_release[KEY_BUS_NUM_KEYS];
    KeyBusHandler long_hold[KEY_BUS_NUM_KEYS];
    KeyBusHandler multi_press[KEY_BUS_NUM_KEYS];
    KeyBusHandler f_chord[KEY_BUS_NUM_KEYS];
    KeyBusPreviewHandler f_preview[KEY_BUS_NUM_PREVIEW];
    KeyBusModalHandler modal_key[KEY_BUS_NUM_MODAL];
    KeyBusModalHandler turn[KEY_BUS_NUM_TURN];

    unsigned int stock_press_calls;
    unsigned int stock_short_release_calls;
    unsigned int stock_long_hold_calls;
    unsigned int stock_multi_press_calls;
    unsigned int stock_softkey_format_calls;
} KeyBusState;

static inline bool key_bus_allows_shift(const KeyBusState *s) {
    return !(s->panel_special_mode_flags & FT891_GUARD_SPECIAL) &&
           !(s->vfo_temp_and_tx_flags & FT891_GUARD_VFO_MEM_TEMP) &&
           !(s->panel_test_mode_flags & FT891_GUARD_PANEL_TEST) &&
           !(s->panel_tx_trigger_flags & FT891_GUARD_PANEL_TX_TRIGGER);
}

static inline bool key_bus_is_normal_screen(const KeyBusState *s) {
    return key_bus_allows_shift(s) &&
           ((s->radio_mode_flags & FT891_GUARD_RADIO_NORMAL) == 0u) &&
           ((s->cw_edit_and_list_flags & FT891_GUARD_CW_EDIT) == 0u) &&
           ((s->panel_list_screen_flags & FT891_GUARD_LIST) == 0u) &&
           ((s->panel_popup_screen_flags & FT891_GUARD_POPUP_HIGH) == 0u) &&
           ((s->wait_display_flags & FT891_GUARD_WAIT_TX) == 0u);
}

static inline bool key_bus_has_f_shift_consumers(const KeyBusState *s) {
    for (uint8_t i = 0u; i < KEY_BUS_NUM_KEYS; i++) {
        if (s->f_chord[i] != 0) {
            return true;
        }
    }
    for (uint8_t i = 0u; i < KEY_BUS_NUM_PREVIEW; i++) {
        if (s->f_preview[i] != 0) {
            return true;
        }
    }
    return false;
}

static inline bool key_bus_f_past_preview(const KeyBusState *s) {
    return (s->f_hold_flags != 0u) ||
           (s->key_hold_timer <= KEY_BUS_PREVIEW_THRESHOLD);
}

static inline uint8_t key_bus_decode_f_chord(const KeyBusState *s) {
    if (s->active_key_code != KEY_BUS_KEY_F) {
        return KEY_BUS_NO_KEY;
    }
    if ((s->debounced_key_matrix[0] & 0x02u) == 0u) {
        return KEY_BUS_NO_KEY;
    }

    uint8_t found_count = 0u;
    uint8_t found_key = KEY_BUS_NO_KEY;
    for (uint8_t byte_idx = 0u; byte_idx < 4u; byte_idx++) {
        uint8_t b = s->debounced_key_matrix[byte_idx];
        if (byte_idx == 0u) {
            b = (uint8_t)(b & (uint8_t)~0x02u);
        }
        if (b == 0u) {
            continue;
        }
        if (found_count != 0u) {
            return KEY_BUS_NO_KEY;
        }
        if ((uint8_t)(b & (uint8_t)(b - 1u)) != 0u) {
            return KEY_BUS_NO_KEY;
        }
        uint8_t bit = 0u;
        while ((b & 1u) == 0u) {
            b >>= 1u;
            bit++;
        }
        found_key = (uint8_t)((byte_idx * 8u) + bit);
        found_count = 1u;
    }
    return (found_count == 1u) ? found_key : KEY_BUS_NO_KEY;
}

static inline bool key_bus_call_slot(
    KeyBusHandler const table[KEY_BUS_NUM_KEYS],
    void *ctx,
    uint8_t key_code
) {
    if (key_code >= KEY_BUS_NUM_KEYS) {
        return false;
    }
    KeyBusHandler fn = table[key_code];
    if (fn == 0) {
        return false;
    }
    return fn(ctx, key_code);
}

static inline bool key_bus_turn(const KeyBusState *s, void *ctx, uint8_t steps, uint8_t flags) {
    for (uint8_t i = 0; i < KEY_BUS_NUM_TURN; i++) {
        if (s->turn[i] && s->turn[i](ctx, steps, flags & 4u)) {
            return true;
        }
    }
    return false;
}

static inline bool key_bus_call_modal(
    const KeyBusState *s,
    void *ctx,
    uint8_t phase
) {
    for (uint8_t i = phase >= KEY_BUS_PHASE_REPEAT ? 4u : 0u; i < KEY_BUS_NUM_MODAL; i++) {
        if (s->modal_key[i] != 0 &&
            s->modal_key[i](ctx, s->active_key_code, phase)) {
            return true;
        }
    }
    return false;
}

static inline bool key_bus_press(KeyBusState *s, void *ctx) {
    if (s->active_key_code == KEY_BUS_KEY_F) {
        s->f_hold_flags = 0u;
    }
    if (key_bus_call_modal(s, ctx, KEY_BUS_PHASE_PRESS)) {
        return true;
    }
    if (key_bus_call_slot(s->press, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_press_calls++;
    return false;
}

static inline bool key_bus_short_release(KeyBusState *s, void *ctx) {
    if (key_bus_call_modal(s, ctx, KEY_BUS_PHASE_SHORT_RELEASE) ||
        key_bus_call_slot(s->short_release, ctx, s->active_key_code)) {
        s->key_event_flags |= 1u;
        return true;
    }
    if (s->active_key_code == KEY_BUS_KEY_F) {
        if (key_bus_has_f_shift_consumers(s) && key_bus_is_normal_screen(s) &&
            key_bus_f_past_preview(s)) {
            s->f_hold_flags = 0u;
            s->key_event_flags = (uint8_t)(s->key_event_flags | 0x01u);
            return true;
        }
        s->f_hold_flags = 0u;
    }
    s->stock_short_release_calls++;
    return false;
}

static inline bool key_bus_long_hold(KeyBusState *s, void *ctx) {
    if (key_bus_call_modal(s, ctx, KEY_BUS_PHASE_LONG_HOLD)) {
        return true;
    }
    if (s->active_key_code == KEY_BUS_KEY_F) {
        if (key_bus_has_f_shift_consumers(s) && key_bus_is_normal_screen(s) &&
            s->f_hold_flags == 0u) {
            s->f_hold_flags = 1u;
            s->key_hold_timer = KEY_BUS_HOLD_RELOAD;
            return true;
        }
        s->f_hold_flags = 0u;
    }
    if (key_bus_call_slot(s->long_hold, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_long_hold_calls++;
    return false;
}

static inline bool key_bus_multi_press(KeyBusState *s, void *ctx) {
    if (key_bus_call_modal(s, ctx, KEY_BUS_PHASE_MULTI_PRESS)) {
        return true;
    }
    uint8_t second_key = key_bus_decode_f_chord(s);
    if (key_bus_allows_shift(s) && second_key != KEY_BUS_NO_KEY &&
        key_bus_call_slot(s->f_chord, ctx, second_key)) {
        s->f_hold_flags = 0u;
        return true;
    }
    if (key_bus_call_slot(s->multi_press, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_multi_press_calls++;
    return false;
}

static inline void key_bus_softkey_preview(
    KeyBusState *s,
    void *ctx,
    uint8_t *payload
) {
    s->stock_softkey_format_calls++;
    if (s->key_dispatch_state != 1u || s->active_key_code != KEY_BUS_KEY_F) {
        return;
    }
    if ((s->key_event_flags & 0x01u) != 0u) {
        return;
    }
    if (!key_bus_f_past_preview(s) || !key_bus_is_normal_screen(s)) {
        return;
    }
    for (uint8_t i = 0u; i < KEY_BUS_NUM_PREVIEW; i++) {
        if (s->f_preview[i] != 0) {
            s->f_preview[i](ctx, payload);
        }
    }
}

#endif
