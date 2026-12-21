/*
 * Host behavioral unit tests for patches/band-key (MAIN 01-10, key-bus).
 *
 * Models Menu 19-05 BAND KEY (0=PICKER, 1=UP-DN) on key-bus slots 11/12 across
 * PICKER pass-through, normal-screen guards, UP-DN single tap, FAST+BAND chord
 * & repeat (either press order), FAST alone, TX lockout, and runtime switching.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    uint8_t mode;            /* 0 = PICKER, 1 = UP-DN */
    uint8_t phase;           /* 0 = unspent FAST, 1 = spent FAST after chord */
    uint8_t screen_blocked;  /* non-zero when Menu / F-LIST / popup is open */
    uint32_t matrix_be;      /* big-endian debounced_key_matrix */
    uint8_t dispatch_state;
    uint8_t active_key;
    uint8_t hold_timer;
    uint8_t tx_blocked;
    int band_up_count;
    int band_down_count;
    int fast_toggle_count;
} BandKeySim;

static bool bk_updn_normal(const BandKeySim *s) {
    return s->mode != 0u && s->screen_blocked == 0u;
}

static uint8_t bk_fast_press(BandKeySim *s) {
    if (!bk_updn_normal(s)) return 0u;
    s->phase = 0u;
    return 1u;
}

static uint8_t bk_fast_long(BandKeySim *s) {
    if (!bk_updn_normal(s)) return 0u;
    s->hold_timer = 200u;
    return 1u;
}

static uint8_t bk_fast_release(BandKeySim *s) {
    if (!bk_updn_normal(s)) {
        s->phase = 0u;
        return 0u;
    }
    uint8_t spent = s->phase;
    s->phase = 0u;
    if (!spent) {
        s->fast_toggle_count++;
    }
    return 1u;
}

static uint8_t bk_band_release(BandKeySim *s) {
    if (!bk_updn_normal(s)) return 0u;
    s->phase = 0u;
    if (!s->tx_blocked) {
        s->band_up_count++;
    }
    return 1u;
}

static uint8_t bk_chord_multi(BandKeySim *s) {
    if (!bk_updn_normal(s)) return 0u;
    if (s->matrix_be != 0x00180000u) return 0u;
    s->phase = 1u;
    if (!s->tx_blocked) {
        s->band_down_count++;
    }
    s->active_key = 12u;
    s->dispatch_state = 1u;
    s->hold_timer = 200u;
    return 1u;
}

int main(void) {
    BandKeySim s = {0};

    /* PICKER mode passes every event straight through to stock. */
    s.mode = 0u;
    assert(bk_band_release(&s) == 0u);
    assert(bk_fast_press(&s) == 0u);
    assert(bk_fast_release(&s) == 0u);
    assert(bk_chord_multi(&s) == 0u);
    assert(s.band_up_count == 0 && s.band_down_count == 0 && s.fast_toggle_count == 0);

    /* UP-DN mode on non-operating screen (Menu/F-LIST/popup) passes through. */
    s.mode = 1u;
    s.screen_blocked = 1u;
    assert(bk_band_release(&s) == 0u);
    assert(bk_fast_press(&s) == 0u);
    assert(bk_fast_release(&s) == 0u);
    assert(bk_chord_multi(&s) == 0u);
    s.screen_blocked = 0u;

    /* Short BAND release steps UP. */
    assert(bk_band_release(&s) == 1u);
    assert(s.band_up_count == 1);

    /* FAST alone toggles FAST on release (even after > 1 s hold). */
    assert(bk_fast_press(&s) == 1u);
    assert(bk_fast_long(&s) == 1u);
    assert(s.hold_timer == 200u);
    assert(bk_fast_release(&s) == 1u);
    assert(s.fast_toggle_count == 1);

    /* FAST + repeated BAND taps -> two DOWN steps, zero FAST toggle. */
    assert(bk_fast_press(&s) == 1u);
    s.matrix_be = 0x00180000u;
    assert(bk_chord_multi(&s) == 1u);
    assert(s.band_down_count == 1 && s.dispatch_state == 1u && s.active_key == 12u);
    assert(bk_chord_multi(&s) == 1u);
    assert(s.band_down_count == 2);
    assert(bk_fast_release(&s) == 1u);
    assert(s.fast_toggle_count == 1 && s.phase == 0u);

    /* Extra key held alongside FAST+BAND is not consumed as Band Down. */
    s.matrix_be = 0x02180000u;
    assert(bk_chord_multi(&s) == 0u);
    assert(s.band_down_count == 2);

    /* TX lockout blocks UP and DOWN while still suppressing stock popups. */
    s.tx_blocked = 1u;
    assert(bk_band_release(&s) == 1u);
    s.matrix_be = 0x00180000u;
    assert(bk_chord_multi(&s) == 1u);
    assert(s.band_up_count == 1 && s.band_down_count == 2);

    puts("PASS band-key host tests");
    return 0;
}
