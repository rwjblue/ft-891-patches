/* Host C behavioral unit tests for Momentary Band Badge (band-badge). */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

enum {
    EV_INIT = 0,
    EV_TICK = 1,
    EV_CANCEL = 2,
    EV_CLEANUP = 3,
    HOLD_TICKS = 200,
    BAND_COUNT = 13,
    FLAG_INIT = 0x80,
    FLAG_SUPPRESS = 0x01,
};

struct band_badge_state {
    uint8_t ticks;
    uint8_t shown;
    uint8_t last;
    uint8_t flags;
};

struct env {
    uint8_t vfo_band_indices;
    uint8_t vfo_mem_flags;
    uint8_t qmb_flags;
    uint8_t wait_flags;
    uint8_t radio_mode;
    uint8_t scan_flags;
    uint8_t tuner_flags;
    uint8_t popup_flags;
    uint16_t splash_timer;
};

static const uint32_t LABELS[BAND_COUNT] = {
    0xc0313630u, /*  0: 160 */
    0xc038304du, /*  1: 80M */
    0xc036304du, /*  2: 60M */
    0xc034304du, /*  3: 40M */
    0xc033304du, /*  4: 30M */
    0xc032304du, /*  5: 20M */
    0xc031374du, /*  6: 17M */
    0xc031354du, /*  7: 15M */
    0xc031324du, /*  8: 12M */
    0xc031304du, /*  9: 10M */
    0xe0364d20u, /* 10: 6M  */
    0xe04d5720u, /* 11: MW  */
    0xc047454eu, /* 12: GEN */
};

static void lifecycle(struct band_badge_state *s, const struct env *e, uint8_t ev) {
    if (ev == EV_INIT) {
        s->ticks = 0;
        s->shown = 0;
        s->last = e->vfo_band_indices & 0x0fu;
        s->flags = FLAG_INIT;
        return;
    }
    if (ev != EV_TICK) {
        s->ticks = 0;
        return;
    }

    uint8_t cur = e->vfo_band_indices & 0x0fu;
    if ((s->flags & FLAG_INIT) == 0) {
        s->ticks = 0;
        s->shown = 0;
        s->last = cur;
        s->flags = FLAG_INIT;
        return;
    }
    if (e->splash_timer != 0 || (e->wait_flags & 0x80u) != 0) {
        s->ticks = 0;
        s->last = cur;
        s->flags &= (uint8_t)~FLAG_SUPPRESS;
        return;
    }
    if ((e->popup_flags & 0x40u) != 0) {
        s->ticks = 0;
        s->last = cur;
        s->flags |= FLAG_SUPPRESS;
        return;
    }
    if ((e->radio_mode & 0x89u) != 0 || (e->scan_flags & 0x80u) != 0 ||
        (e->tuner_flags & 0x02u) != 0 || (e->vfo_mem_flags & 0x7eu) != 0 ||
        (e->qmb_flags & 0x01u) != 0) {
        s->ticks = 0;
        s->last = cur;
        s->flags &= (uint8_t)~FLAG_SUPPRESS;
        return;
    }

    if (cur != s->last) {
        s->last = cur;
        if ((s->flags & FLAG_SUPPRESS) != 0) {
            s->flags &= (uint8_t)~FLAG_SUPPRESS;
            s->ticks = 0;
        } else if (cur < BAND_COUNT) {
            s->shown = cur;
            s->ticks = HOLD_TICKS;
        } else {
            s->ticks = 0;
        }
        return;
    }

    s->flags &= (uint8_t)~FLAG_SUPPRESS;
    if (s->ticks > 0) {
        s->ticks--;
    }
}

static uint32_t draw(const struct band_badge_state *s, uint8_t tx_flag) {
    if (tx_flag != 0 || s->ticks == 0 || s->shown >= BAND_COUNT) {
        return 0;
    }
    return LABELS[s->shown];
}

int main(void) {
    struct band_badge_state s = {0};
    struct env e = {.vfo_band_indices = 0x33u, .vfo_mem_flags = 0x80u};

    /* 1. INIT snapshots baseline without flashing a badge. */
    lifecycle(&s, &e, EV_INIT);
    assert(draw(&s, 0) == 0);
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == 0);

    /* 2. All 13 band indices produce expected labels and expire in 200 ticks. */
    for (uint8_t b = 0; b < BAND_COUNT; ++b) {
        e.vfo_band_indices = (uint8_t)(0x30u | ((b + 1u) % BAND_COUNT));
        lifecycle(&s, &e, EV_TICK);
        assert(s.ticks == HOLD_TICKS);
        assert(draw(&s, 0) == LABELS[(b + 1u) % BAND_COUNT]);
        assert(draw(&s, 0x10) == 0); /* withdrawn on TX */
    }

    /* Countdown expires exactly on the 200th idle tick. */
    for (int i = 0; i < HOLD_TICKS - 1; ++i) {
        lifecycle(&s, &e, EV_TICK);
        assert(draw(&s, 0) != 0);
    }
    lifecycle(&s, &e, EV_TICK);
    assert(s.ticks == 0);
    assert(draw(&s, 0) == 0);

    /* 3. Stock BAND SELECT popup suppresses its commit transition, then resets. */
    e.vfo_band_indices = 0x35u;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == LABELS[5]);
    e.popup_flags = 0x40u;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == 0);
    e.popup_flags = 0x00u;
    e.vfo_band_indices = 0x39u; /* committed 10M via stock BAND SELECT */
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == 0);
    assert(s.last == 9);
    /* Next non-popup band change shows normally. */
    e.vfo_band_indices = 0x3au;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == LABELS[10]);

    /* 4. Stock BAND SELECT cancelled on same band clears suppress flag. */
    e.popup_flags = 0x40u;
    lifecycle(&s, &e, EV_TICK);
    e.popup_flags = 0x00u;
    lifecycle(&s, &e, EV_TICK); /* same band */
    e.vfo_band_indices = 0x3bu;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == LABELS[11]);

    /* 5. TX, Menu, Scan, Scope, Memory, QMB, CANCEL all clear badge. */
    e.wait_flags = 0x80u;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == 0);
    e.wait_flags = 0x00u;
    e.vfo_band_indices = 0x3cu;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == LABELS[12]);
    lifecycle(&s, &e, EV_CANCEL);
    assert(draw(&s, 0) == 0);

    /* 6. Invalid band nibble (>12) never indexes out of bounds. */
    e.vfo_band_indices = 0x3fu;
    lifecycle(&s, &e, EV_TICK);
    assert(s.ticks == 0);
    assert(draw(&s, 0) == 0);

    /* 7. VFO-B nibble changes alone do not trigger a badge. */
    e.vfo_band_indices = 0x35u;
    lifecycle(&s, &e, EV_INIT);
    e.vfo_band_indices = 0xa5u;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == 0);

    /* 8. Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) keep badge working; 0x89 bits block. */
    static const uint8_t allowed_modes[] = {0x02u, 0x04u, 0x06u};
    for (size_t i = 0; i < sizeof(allowed_modes); ++i) {
        e.radio_mode = allowed_modes[i];
        e.vfo_band_indices = (uint8_t)(0xa0u | (i + 1u));
        lifecycle(&s, &e, EV_TICK);
        assert(draw(&s, 0) == LABELS[i + 1u]);
    }
    static const uint8_t blocked_modes[] = {0x01u, 0x08u, 0x0cu, 0x80u};
    for (size_t i = 0; i < sizeof(blocked_modes); ++i) {
        e.radio_mode = blocked_modes[i];
        e.vfo_band_indices = (uint8_t)(0xa0u | ((i + 4u) % BAND_COUNT));
        lifecycle(&s, &e, EV_TICK);
        assert(draw(&s, 0) == 0);
    }
    e.radio_mode = 0x02u;
    e.vfo_band_indices = 0xa5u;
    lifecycle(&s, &e, EV_TICK);
    assert(draw(&s, 0) == LABELS[5]);
    e.radio_mode = 0x00u;

    puts("PASS band-badge host tests");
    return 0;
}
