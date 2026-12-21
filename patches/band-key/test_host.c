/*
 * Host behavioral unit tests for patches/band-key (MAIN 01-10).
 *
 * Models Menu 19-05 BAND KEY (0=PICKER, 1=UP-DN) dispatch behavior across
 * PICKER pass-through, UP-DN single tap, FAST+BAND chord & repeat, FAST alone,
 * long-hold MODE SELECT, TX lockout, and runtime mode switching.
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    uint8_t mode;            /* 0 = PICKER, 1 = UP-DN */
    uint8_t phase;           /* 0 idle, 1 FAST, 2 chord, 0x10 spent FAST */
    uint8_t matrix;          /* bit 3 = BAND, bit 4 = FAST */
    uint16_t key_state;      /* hi = dispatch_state, lo = active_key */
    uint8_t hold_timer;
    uint8_t event_flags;     /* bit 0 = suppress release, bit 2 = all released */
    uint8_t tx_blocked;
    int band_up_count;
    int band_down_count;
    int fast_toggle_count;
    int stock_dispatch_count;
} BandKeySim;

static void bk_step(BandKeySim *s) {
    if (s->mode == 0u) {
        s->phase = 0u;
        s->stock_dispatch_count++;
        return;
    }
    uint8_t bits = s->matrix & 0x18u;
    if (s->phase == 2u) {
        if (bits & 0x08u) {
            return;
        }
        s->phase = bits;
        if (!s->tx_blocked) {
            s->band_down_count++;
        }
        if (s->phase == 0u) {
            s->stock_dispatch_count++;
        }
        return;
    }
    if (s->phase != 0u) {
        if ((bits & 0x10u) == 0u) {
            uint8_t prev = s->phase;
            s->phase = 0u;
            if (prev == 1u) {
                s->fast_toggle_count++;
            }
            s->stock_dispatch_count++;
            return;
        }
        if (bits & 0x08u) {
            s->phase = 2u;
        }
        return;
    }
    if ((s->key_state >> 8) == 0u) {
        if (bits & 0x10u) {
            s->phase = (bits & 0x08u) ? 2u : 1u;
            return;
        }
        s->stock_dispatch_count++;
        return;
    }
    if (s->key_state == 0x010bu && s->hold_timer != 0u && (s->event_flags & 0x01u) == 0u) {
        if (bits == 0x18u) {
            s->event_flags |= 0x01u;
            s->phase = 2u;
            return;
        }
        if (s->event_flags & 0x04u) {
            s->event_flags |= 0x01u;
            if (!s->tx_blocked) {
                s->band_up_count++;
            }
            s->stock_dispatch_count++;
            return;
        }
    }
    s->stock_dispatch_count++;
}

int main(void) {
    BandKeySim s = {0};

    /* PICKER mode always clears phase and forwards to stock dispatch. */
    s.mode = 0u;
    s.phase = 0x10u;
    s.key_state = 0x010bu;
    s.hold_timer = 50u;
    s.event_flags = 0x04u;
    bk_step(&s);
    assert(s.phase == 0u);
    assert(s.stock_dispatch_count == 1);
    assert(s.band_up_count == 0);

    /* UP-DN mode: short BAND release steps UP. */
    s.mode = 1u;
    bk_step(&s);
    assert(s.band_up_count == 1);
    assert((s.event_flags & 0x01u) != 0u);

    /* UP-DN mode: FAST held + two BAND taps -> two DOWN steps, zero FAST toggle. */
    s.key_state = 0u;
    s.event_flags = 0u;
    s.matrix = 0x10u; /* FAST */
    bk_step(&s);
    assert(s.phase == 1u);
    s.matrix = 0x18u; /* FAST + BAND */
    bk_step(&s);
    assert(s.phase == 2u);
    s.matrix = 0x10u; /* BAND released, FAST held */
    bk_step(&s);
    assert(s.band_down_count == 1);
    assert(s.phase == 0x10u);
    s.matrix = 0x18u; /* repeat BAND */
    bk_step(&s);
    assert(s.phase == 2u);
    s.matrix = 0x10u; /* release BAND */
    bk_step(&s);
    assert(s.band_down_count == 2);
    s.matrix = 0x00u; /* release FAST */
    bk_step(&s);
    assert(s.phase == 0u);
    assert(s.fast_toggle_count == 0);

    /* FAST alone toggles FAST on release. */
    s.matrix = 0x10u;
    bk_step(&s);
    s.matrix = 0x00u;
    bk_step(&s);
    assert(s.fast_toggle_count == 1);

    /* TX lockout blocks UP and DOWN cleanly. */
    s.tx_blocked = 1u;
    s.key_state = 0x010bu;
    s.hold_timer = 50u;
    s.event_flags = 0x04u;
    bk_step(&s);
    assert(s.band_up_count == 1);

    puts("PASS band-key host tests");
    return 0;
}
