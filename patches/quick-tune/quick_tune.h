/* Quick Tune is the first client of TX Bus ABI 1. */
#ifndef FT891_QUICK_TUNE_H
#define FT891_QUICK_TUNE_H

#include "../tx-bus/tx_bus.h"
#include "include/swr_math.h"
#define QT_METER_SWR 2u

/* Zero on each accepted request. The first qualifying reading is the
 * start of a window, not the first elapsed interval. */
typedef struct {
    uint16_t previous, ms;
    uint8_t clock, intervals, armed, low, high, peak, group;
} qt_window_t;

static inline bool qt_stable(qt_window_t *w, uint16_t ticks, uint8_t now,
                             bool transmitting, bool warning, uint8_t group,
                             uint8_t scale, uint8_t fwd, uint8_t rev) {
    uint8_t delta = (uint8_t)(now - w->clock);
    if (!transmitting || w->previous != ticks + 1 || !delta || delta > 15) {
        *w = (qt_window_t){.previous = transmitting ? ticks : 0, .clock = now};
        return false;
    }
    w->previous = ticks;
    w->clock = now;
    w->ms += delta;
    w->intervals++;
    bool complete = w->intervals >= 50 && w->ms >= 500;
    if (!w->armed && !complete) return false;
    w->armed = 1;
    struct swr_tenths s = swr_sample(fwd, rev, scale, !warning && group <= 4);
    if (s.ceiling != SWR_INVALID && fwd > w->peak) w->peak = fwd;
    if (s.ceiling > 15 || 5 * fwd < 4 * w->peak) {
        s = (struct swr_tenths){0, 0};
    } else if (w->low && group == w->group) {
        if (s.floor < w->low) w->low = s.floor;
        if (s.ceiling > w->high) w->high = s.ceiling;
        if (w->high - w->low <= 1) return complete;
    }
    w->group = group;
    w->low = s.floor;
    w->high = s.ceiling;
    w->ms = w->intervals = 0;
    return false;
}

static inline void qt_run_rx(txb_state_t *s) {
    txb_run_rx(s, TXB_QUICK_TUNE);
}

static inline uint8_t qt_requested(txb_state_t *s) {
    return txb_status(s, TXB_QUICK_TUNE) == (TXB_REQUEST | TXB_POWER_LOCK);
}

static inline uint8_t qt_on_modal_key(txb_state_t *s, uint8_t phase) {
    if (!qt_requested(s)) {
        return 0u;
    }
    if (phase == 0u || phase == 3u) {
        txb_cancel(s, TXB_QUICK_TUNE);
        s->key_event_flags |= 0x01u;
    }
    return 1u;
}

static inline void qt_meter_bar(txb_state_t *s, uint8_t stock_bar, uint8_t stock_cat,
                                uint8_t *out_bar, uint8_t *out_cat) {
    if (qt_requested(s)) {
        *out_bar = s->tx_meter_swr_bar;
        *out_cat = s->tx_meter_swr;
    } else {
        *out_bar = stock_bar;
        *out_cat = stock_cat;
    }
}

static inline void qt_meter_badge(txb_state_t *s) {
    if (qt_requested(s) && (s->wait_display_flags & 0x80u) != 0u) {
        uint8_t mode = (uint8_t)((s->panel_meter_mode_byte & 0xf0u) | QT_METER_SWR);
        s->panel_meter_mode_byte = mode;
        s->payload_meter_mode_byte = mode;
    }
}

#endif
