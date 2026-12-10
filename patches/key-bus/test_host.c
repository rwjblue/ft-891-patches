/*
 * Host C99 unit tests for patches/key-bus.
 */

#include <assert.h>
#include <stdio.h>

#include "key_bus.h"

typedef struct {
    unsigned int calls;
    uint8_t last_key;
    bool consume;
} Spy;

static bool spy_handler(void *ctx, uint8_t key_code) {
    Spy *spy = (Spy *)ctx;
    spy->calls++;
    spy->last_key = key_code;
    return spy->consume;
}

static void test_f_chord_decode_all_32_keys(void) {
    for (uint8_t k = 0u; k < 32u; k++) {
        KeyBusState s = {0};
        s.active_key_code = KEY_BUS_KEY_F;
        s.debounced_key_matrix[0] = 0x02u;
        s.debounced_key_matrix[k / 8u] =
            (uint8_t)(s.debounced_key_matrix[k / 8u] | (uint8_t)(1u << (k % 8u)));

        uint8_t decoded = key_bus_decode_f_chord(&s);
        if (k == KEY_BUS_KEY_F) {
            /* Only [F] held -> not a 2-key chord */
            assert(decoded == KEY_BUS_NO_KEY);
        } else {
            assert(decoded == k);
        }
    }

    /* Wrong active_key_code or missing [F] bit -> rejected */
    KeyBusState bad = {0};
    bad.active_key_code = 2u;
    bad.debounced_key_matrix[0] = 0x06u;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    bad.active_key_code = KEY_BUS_KEY_F;
    bad.debounced_key_matrix[0] = 0x04u;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    /* Three keys held in same byte or across two bytes -> rejected */
    bad.debounced_key_matrix[0] = 0x0eu; /* [F] + [A] + [B] */
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    bad.debounced_key_matrix[0] = 0x06u; /* [F] + [A] */
    bad.debounced_key_matrix[2] = 0x01u; /* + key 16 */
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);
}

static void test_phase_dispatch_and_fallthrough(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, true};

    s.press[2] = spy_handler;
    s.short_release[3] = spy_handler;
    s.long_hold[5] = spy_handler;
    s.multi_press[4] = spy_handler;

    /* Handled paths */
    s.active_key_code = 2u;
    assert(key_bus_press(&s, &spy));
    assert(spy.calls == 1u && spy.last_key == 2u && s.stock_press_calls == 0u);

    s.active_key_code = 3u;
    assert(key_bus_short_release(&s, &spy));
    assert(spy.calls == 2u && spy.last_key == 3u && s.stock_short_release_calls == 0u);

    s.active_key_code = 5u;
    assert(key_bus_long_hold(&s, &spy));
    assert(spy.calls == 3u && spy.last_key == 5u && s.stock_long_hold_calls == 0u);

    s.active_key_code = 4u;
    assert(key_bus_multi_press(&s, &spy));
    assert(spy.calls == 4u && spy.last_key == 4u && s.stock_multi_press_calls == 0u);

    /* Unhandled handler return -> falls through to stock */
    spy.consume = false;
    s.active_key_code = 2u;
    assert(!key_bus_press(&s, &spy));
    assert(spy.calls == 5u && s.stock_press_calls == 1u);

    /* Empty slot and out-of-range key code -> falls through to stock */
    s.active_key_code = 0u;
    assert(!key_bus_press(&s, &spy));
    assert(s.stock_press_calls == 2u);

    s.active_key_code = 32u;
    assert(!key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 1u);
}

static void test_f_chord_priority_and_fallback_to_multi_press(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, true};

    s.f_chord[0] = spy_handler;
    s.multi_press[KEY_BUS_KEY_F] = spy_handler;

    /* [F] + MULTI handled by f_chord[0] without touching multi_press[1] */
    s.active_key_code = KEY_BUS_KEY_F;
    s.debounced_key_matrix[0] = 0x03u;
    assert(key_bus_multi_press(&s, &spy));
    assert(spy.calls == 1u && spy.last_key == 0u && s.stock_multi_press_calls == 0u);

    /* If f_chord[0] returns false, key-bus tries multi_press[1] and then stock */
    spy.consume = false;
    assert(!key_bus_multi_press(&s, &spy));
    assert(spy.calls == 3u && spy.last_key == KEY_BUS_KEY_F &&
           s.stock_multi_press_calls == 1u);
}

int main(void) {
    test_f_chord_decode_all_32_keys();
    test_phase_dispatch_and_fallthrough();
    test_f_chord_priority_and_fallback_to_multi_press();
    puts("key-bus host C tests: 3/3 passed");
    return 0;
}
