/*
 * Host C99 unit tests for patches/key-bus.
 */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "key_bus.h"

typedef struct {
    unsigned int calls;
    uint8_t last_key;
    uint8_t last_phase;
    bool consume;
    unsigned int preview_calls;
    unsigned int modal_calls;
    bool modal_consume;
} Spy;

static bool spy_modal(void *ctx, uint8_t key_code, uint8_t phase) {
    Spy *spy = (Spy *)ctx;
    spy->modal_calls++;
    spy->last_key = key_code;
    spy->last_phase = phase;
    return spy->modal_consume;
}

static bool spy_handler(void *ctx, uint8_t key_code) {
    Spy *spy = (Spy *)ctx;
    spy->calls++;
    spy->last_key = key_code;
    return spy->consume;
}

static void spy_preview_a(void *ctx, uint8_t *payload) {
    Spy *spy = (Spy *)ctx;
    spy->preview_calls++;
    payload[100] = 0x83u;
    payload[101] = 'P';
    payload[102] = 'W';
    payload[103] = 'R';
}

static void spy_preview_b(void *ctx, uint8_t *payload) {
    Spy *spy = (Spy *)ctx;
    spy->preview_calls++;
    payload[118] = 0x83u;
    payload[119] = 'P';
    payload[120] = 'G';
    payload[121] = '2';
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
            assert(decoded == KEY_BUS_NO_KEY);
        } else {
            assert(decoded == k);
        }
    }

    KeyBusState bad = {0};
    bad.active_key_code = 2u;
    bad.debounced_key_matrix[0] = 0x06u;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    bad.active_key_code = KEY_BUS_KEY_F;
    bad.debounced_key_matrix[0] = 0x04u;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    bad.debounced_key_matrix[0] = 0x0eu;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);

    bad.debounced_key_matrix[0] = 0x06u;
    bad.debounced_key_matrix[2] = 0x01u;
    assert(key_bus_decode_f_chord(&bad) == KEY_BUS_NO_KEY);
}

static void test_phase_dispatch_and_fallthrough(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, 0xffu, true, 0, 0, false};

    s.press[2] = spy_handler;
    s.short_release[3] = spy_handler;
    s.long_hold[5] = spy_handler;
    s.multi_press[4] = spy_handler;

    s.active_key_code = 2u;
    assert(key_bus_press(&s, &spy));
    assert(spy.calls == 1u && spy.last_key == 2u && s.stock_press_calls == 0u);

    s.active_key_code = 3u;
    assert(key_bus_short_release(&s, &spy));
    assert(s.key_event_flags & 1u);
    assert(spy.calls == 2u && spy.last_key == 3u && s.stock_short_release_calls == 0u);

    s.active_key_code = 5u;
    assert(key_bus_long_hold(&s, &spy));
    assert(spy.calls == 3u && spy.last_key == 5u && s.stock_long_hold_calls == 0u);

    s.active_key_code = 4u;
    assert(key_bus_multi_press(&s, &spy));
    assert(spy.calls == 4u && spy.last_key == 4u && s.stock_multi_press_calls == 0u);

    spy.consume = false;
    s.active_key_code = 2u;
    assert(!key_bus_press(&s, &spy));
    assert(spy.calls == 5u && s.stock_press_calls == 1u);

    s.active_key_code = 0u;
    assert(!key_bus_press(&s, &spy));
    assert(s.stock_press_calls == 2u);

    s.active_key_code = 32u;
    assert(!key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 1u);
}

static void test_f_chord_priority_and_fallback_to_multi_press(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, 0xffu, true, 0, 0, false};

    s.f_chord[0] = spy_handler;
    s.active_key_code = KEY_BUS_KEY_F;
    s.debounced_key_matrix[0] = 0x03u;
    uint8_t *flags[] = {&s.panel_special_mode_flags, &s.vfo_temp_and_tx_flags,
                        &s.panel_test_mode_flags, &s.panel_tx_trigger_flags};
    const uint8_t masks[] = {2, 64, 8, 128};
    for (unsigned i = 0; i < sizeof(masks); ++i) {
        *flags[i] = masks[i];
        assert(!key_bus_is_normal_screen(&s));
        assert(!key_bus_multi_press(&s, &spy));
        assert(!spy.calls);
        *flags[i] = 0;
    }
    s.stock_multi_press_calls = 0;
    s.multi_press[KEY_BUS_KEY_F] = spy_handler;

    s.active_key_code = KEY_BUS_KEY_F;
    s.f_hold_flags = 1u;
    s.debounced_key_matrix[0] = 0x03u;
    assert(key_bus_multi_press(&s, &spy));
    assert(spy.calls == 1u && spy.last_key == 0u && s.stock_multi_press_calls == 0u);
    assert(s.f_hold_flags == 0u);

    spy.consume = false;
    assert(!key_bus_multi_press(&s, &spy));
    assert(spy.calls == 3u && spy.last_key == KEY_BUS_KEY_F &&
           s.stock_multi_press_calls == 1u);
}

static void test_f_stock_timing_without_shift_consumers(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, 0xffu, false, 0, 0, false};
    uint8_t payload[128];

    /* Non-Shift consumers (press/modal/turn) must NOT activate 2.0 s [F] hold. */
    s.press[2] = spy_handler;
    s.short_release[3] = spy_handler;
    s.long_hold[5] = spy_handler;
    s.multi_press[4] = spy_handler;
    s.modal_key[0] = spy_modal;
    s.turn[0] = spy_modal;

    assert(!key_bus_has_f_shift_consumers(&s));

    /* Holding [F] 400..800 ms (timer=100 <= 150) and releasing opens stock F-LIST. */
    memset(payload, 0, sizeof(payload));
    s.key_dispatch_state = 1u;
    s.active_key_code = KEY_BUS_KEY_F;
    s.key_hold_timer = 100u;
    key_bus_press(&s, &spy);
    key_bus_softkey_preview(&s, &spy, payload);
    assert(s.stock_softkey_format_calls == 1u);
    assert(!key_bus_short_release(&s, &spy));
    assert(s.stock_short_release_calls == 1u);
    assert((s.key_event_flags & 0x01u) == 0u);
    assert(s.f_hold_flags == 0u);

    /* Holding [F] 1.0 s opens stock Menu immediately (no 2.0 s reload). */
    s.key_hold_timer = 0u;
    assert(!key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 1u);
    assert(s.f_hold_flags == 0u);
    assert(s.key_hold_timer == 0u);

    /* Populating ONLY f_chord[31] activates 2.0 s hold + peek-and-cancel. */
    s.f_chord[KEY_BUS_NUM_KEYS - 1u] = spy_handler;
    assert(key_bus_has_f_shift_consumers(&s));
    s.key_hold_timer = 100u;
    assert(key_bus_short_release(&s, &spy));
    assert(s.stock_short_release_calls == 1u);
    assert((s.key_event_flags & 0x01u) != 0u);
    s.key_event_flags = 0u;
    s.key_hold_timer = 0u;
    assert(key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 1u);
    assert(s.f_hold_flags == 1u);
    assert(s.key_hold_timer == KEY_BUS_HOLD_RELOAD);

    /* Populating ONLY f_preview[7] also activates 2.0 s hold + peek-and-cancel + preview. */
    s.f_chord[KEY_BUS_NUM_KEYS - 1u] = 0;
    s.f_hold_flags = 0u;
    s.f_preview[KEY_BUS_NUM_PREVIEW - 1u] = spy_preview_b;
    assert(key_bus_has_f_shift_consumers(&s));
    s.key_hold_timer = 150u;
    key_bus_softkey_preview(&s, &spy, payload);
    assert(spy.preview_calls == 1u);
    assert(payload[118] == 0x83u && payload[119] == 'P' && payload[121] == '2');
    s.key_hold_timer = 0u;
    assert(key_bus_long_hold(&s, &spy));
    assert(s.f_hold_flags == 1u);
    assert(s.key_hold_timer == KEY_BUS_HOLD_RELOAD);
}

static void test_f_2s_hold_peek_cancel_and_preview(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, 0xffu, true, 0, 0, false};
    uint8_t payload[128];

    s.f_preview[0] = spy_preview_a;
    s.f_preview[1] = spy_preview_b;

    /* Quick tap [F] (< 250 ms -> timer 175 > 150): no preview, opens F-LIST */
    memset(payload, 0, sizeof(payload));
    s.key_dispatch_state = 1u;
    s.active_key_code = KEY_BUS_KEY_F;
    s.key_hold_timer = 175u;
    key_bus_press(&s, &spy);
    key_bus_softkey_preview(&s, &spy, payload);
    assert(spy.preview_calls == 0u);
    assert(!key_bus_short_release(&s, &spy));
    assert(s.stock_short_release_calls == 1u);
    assert((s.key_event_flags & 0x01u) == 0u);

    /* Hold [F] past 250 ms (timer = 150): preview fires, release cancels quietly */
    memset(payload, 0, sizeof(payload));
    s.key_hold_timer = 150u;
    key_bus_softkey_preview(&s, &spy, payload);
    assert(spy.preview_calls == 2u);
    assert(payload[100] == 0x83u && payload[101] == 'P' && payload[103] == 'R');
    assert(payload[118] == 0x83u && payload[119] == 'P' && payload[121] == '2');

    assert(key_bus_short_release(&s, &spy));
    assert(s.stock_short_release_calls == 1u); /* did NOT open F-LIST */
    assert((s.key_event_flags & 0x01u) != 0u);

    /* 1.0 s hold extends to 2.0 s; preview stays live during 2nd second */
    s.key_event_flags = 0u;
    s.key_hold_timer = 0u;
    assert(key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 0u);
    assert(s.f_hold_flags == 1u);
    assert(s.key_hold_timer == KEY_BUS_HOLD_RELOAD);

    /* Even with timer=195 (> 150), f_hold_flags==1 keeps preview active */
    s.key_hold_timer = 195u;
    key_bus_softkey_preview(&s, &spy, payload);
    assert(spy.preview_calls == 4u);

    /* 2.0 s expiry clears flag and opens stock Menu */
    s.key_hold_timer = 0u;
    assert(!key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 1u);
    assert(s.f_hold_flags == 0u);

    /* Non-normal screen (F-LIST open or TX): no preview, stock 1.0 s hold */
    s.panel_popup_screen_flags = 0x80u;
    s.key_hold_timer = 100u;
    key_bus_softkey_preview(&s, &spy, payload);
    assert(spy.preview_calls == 4u);
    assert(!key_bus_long_hold(&s, &spy));
    assert(s.stock_long_hold_calls == 2u);
}

static void test_modal_key_interception_and_fallthrough(void) {
    KeyBusState s = {0};
    Spy spy = {0, 0xffu, 0xffu, true, 0, 0, true};

    s.modal_key[0] = spy_modal;
    s.press[0] = spy_handler;
    s.short_release[0] = spy_handler;
    s.long_hold[0] = spy_handler;

    s.active_key_code = 0u;
    assert(key_bus_press(&s, &spy));
    assert(spy.modal_calls == 1u && spy.last_phase == KEY_BUS_PHASE_PRESS && spy.calls == 0u);
    assert(key_bus_short_release(&s, &spy));
    assert(spy.modal_calls == 2u && spy.last_phase == KEY_BUS_PHASE_SHORT_RELEASE && spy.calls == 0u);
    assert(key_bus_long_hold(&s, &spy));
    assert(spy.modal_calls == 3u && spy.last_phase == KEY_BUS_PHASE_LONG_HOLD && spy.calls == 0u);

    /* When modal is inactive (returns false), regular per-key plugin runs */
    spy.modal_consume = false;
    assert(key_bus_press(&s, &spy));
    assert(spy.modal_calls == 4u && spy.calls == 1u);
}

static void test_extended_slots(void) {
    KeyBusState s = {0};
    Spy spy = {.modal_consume = true};
    s.modal_key[0] = spy_modal;
    assert(!key_bus_call_modal(&s, &spy, KEY_BUS_PHASE_REPEAT));
    s.modal_key[7] = spy_modal;
    assert(key_bus_call_modal(&s, &spy, KEY_BUS_PHASE_FINAL));
    assert(spy.modal_calls == 1 && spy.last_phase == 5);
    assert(!key_bus_turn(&s, &spy, 1, 0));
    s.turn[7] = spy_modal;
    assert(key_bus_turn(&s, &spy, 3, 0xff));
    assert(spy.last_key == 3 && spy.last_phase == 4);
}

int main(void) {
    test_extended_slots();
    test_f_chord_decode_all_32_keys();
    test_phase_dispatch_and_fallthrough();
    test_f_chord_priority_and_fallback_to_multi_press();
    test_f_stock_timing_without_shift_consumers();
    test_f_2s_hold_peek_cancel_and_preview();
    test_modal_key_interception_and_fallthrough();
    puts("key-bus host C tests: 7/7 passed");
    return 0;
}
