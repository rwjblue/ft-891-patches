/*
 * Behavioral model for patches/key-bus (MAIN 01-10 shared 32-key hook bus).
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s so
 * host C unit tests can exhaustively verify dispatch and [F]-chord decoding.
 */

#ifndef FT891_KEY_BUS_H
#define FT891_KEY_BUS_H

#include <stdbool.h>
#include <stdint.h>

#define KEY_BUS_NUM_KEYS 32u
#define KEY_BUS_KEY_F 1u
#define KEY_BUS_NO_KEY 0xffu

typedef bool (*KeyBusHandler)(void *ctx, uint8_t key_code);

typedef struct {
    uint8_t active_key_code;
    uint8_t debounced_key_matrix[4]; /* 0xff2410..0xff2413 */

    KeyBusHandler press[KEY_BUS_NUM_KEYS];
    KeyBusHandler short_release[KEY_BUS_NUM_KEYS];
    KeyBusHandler long_hold[KEY_BUS_NUM_KEYS];
    KeyBusHandler multi_press[KEY_BUS_NUM_KEYS];
    KeyBusHandler f_chord[KEY_BUS_NUM_KEYS];

    unsigned int stock_press_calls;
    unsigned int stock_short_release_calls;
    unsigned int stock_long_hold_calls;
    unsigned int stock_multi_press_calls;
} KeyBusState;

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

static inline bool key_bus_press(KeyBusState *s, void *ctx) {
    if (key_bus_call_slot(s->press, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_press_calls++;
    return false;
}

static inline bool key_bus_short_release(KeyBusState *s, void *ctx) {
    if (key_bus_call_slot(s->short_release, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_short_release_calls++;
    return false;
}

static inline bool key_bus_long_hold(KeyBusState *s, void *ctx) {
    if (key_bus_call_slot(s->long_hold, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_long_hold_calls++;
    return false;
}

static inline bool key_bus_multi_press(KeyBusState *s, void *ctx) {
    uint8_t second_key = key_bus_decode_f_chord(s);
    if (second_key != KEY_BUS_NO_KEY &&
        key_bus_call_slot(s->f_chord, ctx, second_key)) {
        return true;
    }
    if (key_bus_call_slot(s->multi_press, ctx, s->active_key_code)) {
        return true;
    }
    s->stock_multi_press_calls++;
    return false;
}

#endif
