/* Host C behavioral unit tests for Momentary Band Badge (band-badge). */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum {
    EV_INIT = 0,
    EV_TICK = 1,
    EV_CANCEL = 2,
    EV_CLEANUP = 3,
    HOLD_TICKS = 200,
    BAND_COUNT = 13,
    FLAG_INIT = 0x80,
    OP_FLAGS = 8,
    OP_METER_MODE = 13,
    TOP_CENTER = 153,
    FRAME_LEN = 183,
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
    uint8_t swr_display_flags;
    uint8_t radio_mode;
    uint8_t scan_flags;
    uint8_t tuner_flags;
    uint8_t popup_flags;
    uint16_t splash_timer;
};

static const char *const EXPECTED_TOASTS[BAND_COUNT] = {
    "   160M   ", /*  0 */
    "   80M    ", /*  1 */
    "   60M    ", /*  2 */
    "   40M    ", /*  3 */
    "   30M    ", /*  4 */
    "   20M    ", /*  5 */
    "   17M    ", /*  6 */
    "   15M    ", /*  7 */
    "   12M    ", /*  8 */
    "   10M    ", /*  9 */
    "    6M    ", /* 10 */
    "    MW    ", /* 11 */
    "   GEN    ", /* 12 */
};

static const char LABELS[BAND_COUNT][4] = {
    {'1', '6', '0', 'M'},
    {'8', '0', 'M', ' '},
    {'6', '0', 'M', ' '},
    {'4', '0', 'M', ' '},
    {'3', '0', 'M', ' '},
    {'2', '0', 'M', ' '},
    {'1', '7', 'M', ' '},
    {'1', '5', 'M', ' '},
    {'1', '2', 'M', ' '},
    {'1', '0', 'M', ' '},
    {' ', '6', 'M', ' '},
    {' ', 'M', 'W', ' '},
    {'G', 'E', 'N', ' '},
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
        return;
    }
    if ((e->popup_flags & 0x40u) != 0) {
        /* BAND SELECT open: clear active toast, preserve LAST so commit shows toast. */
        s->ticks = 0;
        return;
    }
    if ((e->popup_flags & 0xb8u) != 0 || (e->radio_mode & 0x89u) != 0 ||
        (e->scan_flags & 0x80u) != 0 || (e->tuner_flags & 0x02u) != 0 ||
        (e->vfo_mem_flags & 0x7eu) != 0 || (e->qmb_flags & 0x01u) != 0) {
        s->ticks = 0;
        s->last = cur;
        return;
    }

    if (cur != s->last) {
        s->last = cur;
        if (cur < BAND_COUNT) {
            s->shown = cur;
            s->ticks = HOLD_TICKS;
        } else {
            s->ticks = 0;
        }
        return;
    }

    if (s->ticks > 0) {
        s->ticks--;
    }
}

static void draw(const struct band_badge_state *s, const struct env *e, uint8_t frame[FRAME_LEN]) {
    if (s->ticks == 0 || (e->wait_flags & 0x80u) != 0 || (frame[OP_METER_MODE] & 0x10u) != 0 ||
        (frame[OP_FLAGS] & 0x67u) != 0 || (e->swr_display_flags & 0x50u) != 0 ||
        s->shown >= BAND_COUNT) {
        return;
    }
    memset(&frame[TOP_CENTER], ' ', 3);
    memcpy(&frame[TOP_CENTER + 3], LABELS[s->shown], 4);
    memset(&frame[TOP_CENTER + 7], ' ', 3);
    frame[OP_FLAGS] |= 0x02u;
}

static void assert_toast(const struct band_badge_state *s, const struct env *e, const char *want) {
    uint8_t frame[FRAME_LEN];
    memset(frame, 0, sizeof(frame));
    frame[0] = 0x20u;
    draw(s, e, frame);
    if (want == NULL) {
        assert((frame[OP_FLAGS] & 0x02u) == 0u);
    } else {
        assert((frame[OP_FLAGS] & 0x02u) != 0u);
        assert(memcmp(&frame[TOP_CENTER], want, 10) == 0);
    }
}

int main(void) {
    struct band_badge_state s = {0};
    struct env e = {.vfo_band_indices = 0x33u, .vfo_mem_flags = 0x80u};

    /* 1. INIT snapshots baseline without flashing a toast. */
    lifecycle(&s, &e, EV_INIT);
    assert_toast(&s, &e, NULL);
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);

    /* 2. All 13 band indices produce centered 10-char toasts and expire in 200 ticks. */
    for (uint8_t b = 0; b < BAND_COUNT; ++b) {
        uint8_t next = (uint8_t)((b + 1u) % BAND_COUNT);
        e.vfo_band_indices = (uint8_t)(0x30u | next);
        lifecycle(&s, &e, EV_TICK);
        assert(s.ticks == HOLD_TICKS);
        assert_toast(&s, &e, EXPECTED_TOASTS[next]);
    }

    /* Countdown expires exactly on the 200th idle tick. */
    for (int i = 0; i < HOLD_TICKS - 1; ++i) {
        lifecycle(&s, &e, EV_TICK);
        assert_toast(&s, &e, EXPECTED_TOASTS[0]);
    }
    lifecycle(&s, &e, EV_TICK);
    assert(s.ticks == 0);
    assert_toast(&s, &e, NULL);

    /* 3. Stock BAND SELECT popup clears while open and shows toast on commit. */
    e.vfo_band_indices = 0x35u; /* 20M */
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, EXPECTED_TOASTS[5]);
    e.popup_flags = 0x40u;
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);
    assert(s.last == 5);
    e.popup_flags = 0x00u;
    e.vfo_band_indices = 0x39u; /* committed 10M via stock BAND SELECT */
    lifecycle(&s, &e, EV_TICK);
    assert(s.last == 9);
    assert_toast(&s, &e, EXPECTED_TOASTS[9]);

    /* 4. Stock BAND SELECT cancelled on same band stays quiet. */
    e.popup_flags = 0x40u;
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);
    e.popup_flags = 0x00u;
    lifecycle(&s, &e, EV_TICK); /* still 10M */
    assert_toast(&s, &e, NULL);

    /* 5. Draw yields to TX frames, stock/earlier overlays (0x67), and SWR/PLL faults (0x50). */
    e.vfo_band_indices = 0x3au; /* 6M */
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, EXPECTED_TOASTS[10]);

    {
        uint8_t frame[FRAME_LEN];
        memset(frame, 0, sizeof(frame));
        frame[0] = 0x20u;
        frame[OP_METER_MODE] = 0x10u; /* TX meter */
        draw(&s, &e, frame);
        assert((frame[OP_FLAGS] & 0x02u) == 0u);
    }
    static const uint8_t busy_overlays[] = {0x01u, 0x02u, 0x04u, 0x20u, 0x40u};
    for (size_t i = 0; i < sizeof(busy_overlays); ++i) {
        uint8_t frame[FRAME_LEN];
        memset(frame, 0, sizeof(frame));
        frame[0] = 0x20u;
        frame[OP_FLAGS] = busy_overlays[i];
        memcpy(&frame[TOP_CENTER], "  STABLE  ", 10);
        draw(&s, &e, frame);
        assert(frame[OP_FLAGS] == busy_overlays[i]);
        assert(memcmp(&frame[TOP_CENTER], "  STABLE  ", 10) == 0);
    }
    e.swr_display_flags = 0x10u;
    assert_toast(&s, &e, NULL);
    e.swr_display_flags = 0x40u;
    assert_toast(&s, &e, NULL);
    e.swr_display_flags = 0x00u;
    assert_toast(&s, &e, EXPECTED_TOASTS[10]);

    /* 6. TX, F-LIST/MODE/DSP popups, Menu, Scan, Scope, Memory, QMB, CANCEL all clear toast. */
    e.popup_flags = 0x80u; /* F-LIST */
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);
    e.popup_flags = 0x00u;
    e.vfo_band_indices = 0x3bu; /* MW */
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, EXPECTED_TOASTS[11]);

    e.wait_flags = 0x80u;
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);
    e.wait_flags = 0x00u;
    e.vfo_band_indices = 0x3cu; /* GEN */
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, EXPECTED_TOASTS[12]);
    lifecycle(&s, &e, EV_CANCEL);
    assert_toast(&s, &e, NULL);

    /* 7. Invalid band nibble (>12) never indexes out of bounds. */
    e.vfo_band_indices = 0x3fu;
    lifecycle(&s, &e, EV_TICK);
    assert(s.ticks == 0);
    assert_toast(&s, &e, NULL);

    /* 8. VFO-B nibble changes alone do not trigger a toast. */
    e.vfo_band_indices = 0x35u;
    lifecycle(&s, &e, EV_INIT);
    e.vfo_band_indices = 0xa5u;
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, NULL);

    /* 9. Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) keep toast working; 0x89 bits block. */
    static const uint8_t allowed_modes[] = {0x02u, 0x04u, 0x06u};
    for (size_t i = 0; i < sizeof(allowed_modes); ++i) {
        e.radio_mode = allowed_modes[i];
        e.vfo_band_indices = (uint8_t)(0xa0u | (i + 1u));
        lifecycle(&s, &e, EV_TICK);
        assert_toast(&s, &e, EXPECTED_TOASTS[i + 1u]);
    }
    static const uint8_t blocked_modes[] = {0x01u, 0x08u, 0x0cu, 0x80u};
    for (size_t i = 0; i < sizeof(blocked_modes); ++i) {
        e.radio_mode = blocked_modes[i];
        e.vfo_band_indices = (uint8_t)(0xa0u | ((i + 4u) % BAND_COUNT));
        lifecycle(&s, &e, EV_TICK);
        assert_toast(&s, &e, NULL);
    }
    e.radio_mode = 0x02u;
    e.vfo_band_indices = 0xa5u;
    lifecycle(&s, &e, EV_TICK);
    assert_toast(&s, &e, EXPECTED_TOASTS[5]);
    e.radio_mode = 0x00u;

    puts("PASS band-badge host tests");
    return 0;
}
