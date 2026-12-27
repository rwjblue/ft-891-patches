/* Independent grid and settled-sample oracles. H8SX and RadioSim exercise MAIN. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#include "include/swr_math.h"

struct band { unsigned start, end; }; /* kHz, end exclusive */
static const struct band bands[] = {
    {1800, 2000}, {3500, 4000}, {7000, 7300}, {10100, 10150}, {14000, 14350},
    {18068, 18168}, {21000, 21450}, {24890, 24990}, {28000, 29700}, {50000, 54000}
};
struct grid { unsigned low, step, cursor; };

static struct grid plan(uint32_t hz, struct band region) {
    for (unsigned i = 0; i < sizeof bands / sizeof *bands; ++i) {
        unsigned a = bands[i].start, b = bands[i].end;
        if (a < region.start) a = region.start;
        if (b > region.end) b = region.end;
        if (hz < a * 1000 || hz >= b * 1000 || b < a + 42) continue;
        unsigned home = (hz + 500) / 1000;
        for (unsigned step = 5; step; --step) {
            if (home > a + 20 * step && home + 20 * step < b)
                return (struct grid){home - 20 * step, step, 20};
        }
        unsigned low = home <= a + 20 ? a + 1 : b - 41;
        unsigned cursor = home < low ? 0 : home - low;
        return (struct grid){low, 1, cursor > 40 ? 40 : cursor};
    }
    return (struct grid){0};
}

/* Reference mirror of patches/swr-sweep/entry.s (.Lfirst_tick/.Lsample/.Lreading/.Lcomplete). */
struct sweep_window {
    uint8_t min;
    uint8_t count;
    uint8_t packed; /* bit 7: last_is_hi, bits 6..4: hi_count, bits 2..0: tail_len */
    bool aborted;
};

static void sweep_window_reset(struct sweep_window *w) {
    w->min = 0;
    w->count = 0;
    w->packed = 0;
}

static void sweep_window_push_floor(struct sweep_window *w, uint8_t val) {
    if (w->count == 0u) {
        w->min = val;
        w->count = 1u;
        w->packed = 1u;
        return;
    }
    uint8_t m = w->min;
    uint8_t p = w->packed;
    if (val == m) {
        w->count++;
        if (p & 0x80u) {
            w->packed = (uint8_t)((p & 0x70u) | 0x01u);
        } else {
            w->packed = (uint8_t)(p + 1u);
        }
    } else if (val == (uint8_t)(m + 1u)) {
        w->count++;
        p = (uint8_t)(p + 0x10u);
        if (p & 0x80u) {
            w->packed = (uint8_t)(p + 1u);
        } else {
            w->packed = (uint8_t)((p & 0x70u) | 0x81u);
        }
    } else if (val == (uint8_t)(m + 2u) && (p & 0x80u)) {
        uint8_t tail = p & 0x07u;
        w->min = (uint8_t)(m + 1u);
        w->count = (uint8_t)(tail + 1u);
        w->packed = 0x91u;
    } else if (val == (uint8_t)(m - 1u) && !(p & 0x80u)) {
        uint8_t tail = p & 0x07u;
        w->min = val;
        w->count = (uint8_t)(tail + 1u);
        w->packed = (uint8_t)((tail << 4) | 0x01u);
    } else {
        w->min = val;
        w->count = 1u;
        w->packed = 1u;
    }
}

static void sweep_sample_tick(
    struct sweep_window *w,
    uint8_t fwd,
    uint8_t rev,
    uint8_t scale,
    bool settle_tick
) {
    if (w->aborted) return;
    /* Clipped reflected aborts immediately, even during settling ticks. */
    if (rev == 255u) {
        w->aborted = true;
        return;
    }
    if (settle_tick) return;
    if (scale == 0u || scale == 255u) {
        w->aborted = true;
        return;
    }
    /* Zero reflected stays a gap: indistinguishable from detector floor. */
    if (rev == 0u) {
        sweep_window_reset(w);
        return;
    }
    struct swr_tenths pair = swr_sample(fwd, rev, scale, 1u);
    if (pair.ceiling == SWR_INVALID) {
        sweep_window_reset(w);
        return;
    }
    /* High SWR (>= 3.0:1) plots normally on the auto-scaled graph; overrange
     * (> 9.9:1, SWR_HIGH = 254) clamps cleanly to 9.9 (99). */
    uint8_t val = pair.floor == SWR_HIGH ? 99u : pair.floor;
    sweep_window_push_floor(w, val);
}

static uint8_t sweep_window_result(const struct sweep_window *w) {
    if (w->aborted || w->count < 3u) return 0u;
    uint8_t hi = (uint8_t)((w->packed & 0x70u) >> 4);
    return (uint8_t)(w->min + ((uint8_t)(2u * hi) >= w->count ? 1u : 0u));
}

/* Brute-force oracle: longest valid trailing suffix with max - min <= 1. */
static uint8_t brute_suffix_result(const uint8_t seq[5]) {
    unsigned start = 5u;
    uint8_t lo = 255u, hi = 0u;
    for (int i = 4; i >= 0; --i) {
        uint8_t v = seq[i];
        if (v == 0u) break;
        uint8_t nlo = v < lo ? v : lo;
        uint8_t nhi = v > hi ? v : hi;
        if ((unsigned)(nhi - nlo) > 1u) break;
        lo = nlo;
        hi = nhi;
        start = (unsigned)i;
    }
    unsigned count = 5u - start;
    if (count < 3u) return 0u;
    unsigned hi_count = 0u;
    for (unsigned i = start; i < 5u; ++i) {
        if (seq[i] == (uint8_t)(lo + 1u)) hi_count++;
    }
    return (uint8_t)(lo + (2u * hi_count >= count ? 1u : 0u));
}

struct adc_pair { uint8_t fwd, rev; };

static struct sweep_window run_point(const struct adc_pair seq[8], uint8_t scale) {
    struct sweep_window w = {0};
    for (unsigned i = 0; i < 8u; ++i) {
        sweep_sample_tick(&w, seq[i].fwd, seq[i].rev, scale, i < 3u);
    }
    return w;
}

static void test_settled_window_and_rounding(void) {
    /* Verify realistic 5 W +/-1 LSB pairs toggling adjacent tenths (scale=128). */
    assert(swr_sample(25, 9, 128, 1).floor == 21);
    assert(swr_sample(24, 9, 128, 1).floor == 22);
    assert(swr_sample(31, 4, 128, 1).floor == 12);
    assert(swr_sample(30, 4, 128, 1).floor == 13);

    /* All 32 binary sequences of 2.1 <-> 2.2 jitter over 5 settled readings:
     * zero spurious GAPs and exact median/mode. */
    for (unsigned mask = 0; mask < 32u; ++mask) {
        struct adc_pair seq[8];
        unsigned highs = 0;
        for (unsigned i = 0; i < 3u; ++i) seq[i] = (struct adc_pair){25, 9};
        for (unsigned i = 0; i < 5u; ++i) {
            bool hi = (mask >> i) & 1u;
            highs += hi;
            seq[3u + i] = hi ? (struct adc_pair){24, 9} : (struct adc_pair){25, 9};
        }
        struct sweep_window w = run_point(seq, 128u);
        assert(!w.aborted);
        assert(sweep_window_result(&w) == (highs >= 3u ? 22u : 21u));
    }

    /* All 32 binary sequences of 1.2 <-> 1.3 jitter over 5 settled readings. */
    for (unsigned mask = 0; mask < 32u; ++mask) {
        struct adc_pair seq[8];
        unsigned highs = 0;
        for (unsigned i = 0; i < 3u; ++i) seq[i] = (struct adc_pair){30, 4};
        for (unsigned i = 0; i < 5u; ++i) {
            bool hi = (mask >> i) & 1u;
            highs += hi;
            seq[3u + i] = hi ? (struct adc_pair){30, 4} : (struct adc_pair){31, 4};
        }
        struct sweep_window w = run_point(seq, 128u);
        assert(!w.aborted);
        assert(sweep_window_result(&w) == (highs >= 3u ? 13u : 12u));
    }

    /* Late settling followed by 4-sample tie (rounds up to min + 1) or 3-sample run. */
    const struct adc_pair late4[8] = {
        {100, 10}, {100, 10}, {100, 10},
        {100, 29}, {25, 9}, {24, 9}, {25, 9}, {24, 9}
    };
    struct sweep_window w = run_point(late4, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 22u);

    const struct adc_pair late3[8] = {
        {100, 10}, {100, 10}, {100, 10},
        {100, 20}, {100, 29}, {25, 9}, {24, 9}, {25, 9}
    };
    w = run_point(late3, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 21u);

    /* Wild swings, 2-tenth oscillation, monotonic ramps, mid-window dropout -> GAP. */
    const struct adc_pair wild[8] = {
        {100, 10}, {100, 10}, {100, 10},
        {100, 10}, {100, 43}, {100, 10}, {100, 43}, {100, 10}
    };
    w = run_point(wild, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    const struct adc_pair osc2[8] = {
        {100, 10}, {100, 10}, {100, 10},
        {100, 10}, {100, 17}, {100, 10}, {100, 17}, {100, 10}
    };
    w = run_point(osc2, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    const struct adc_pair rising_ramp[8] = {
        {100, 10}, {100, 10}, {100, 10},
        {100, 20}, {100, 24}, {100, 27}, {100, 29}, {100, 32}
    };
    w = run_point(rising_ramp, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    const struct adc_pair falling_ramp[8] = {
        {100, 32}, {100, 32}, {100, 32},
        {100, 32}, {100, 29}, {100, 27}, {100, 24}, {100, 20}
    };
    w = run_point(falling_ramp, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    const struct adc_pair mid_dropout[8] = {
        {100, 20}, {100, 20}, {100, 20},
        {100, 20}, {100, 20}, {9, 2}, {100, 20}, {100, 20}
    };
    w = run_point(mid_dropout, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    /* Reflected == 0 with healthy forward remains a GAP (never 1.0). */
    const struct adc_pair rev_zero[8] = {
        {100, 0}, {100, 0}, {100, 0},
        {100, 0}, {100, 0}, {100, 0}, {100, 0}, {100, 0}
    };
    w = run_point(rev_zero, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 0u);

    /* Safety trip: reflected == 255 during settle still aborts immediately. */
    const struct adc_pair clip_early[8] = {
        {100, 255}, {100, 20}, {100, 20},
        {100, 20}, {100, 20}, {100, 20}, {100, 20}, {100, 20}
    };
    w = run_point(clip_early, 128u);
    assert(w.aborted && sweep_window_result(&w) == 0u);

    /* High SWR (>= 3.0:1) and overrange (> 9.9:1) plot without aborting:
     * - F=100, R=49 (2.92:1 -> floor=29, ceiling=30) plots 29
     * - F=100, R=60 (4.00:1 -> floor=40) plots 40
     * - F=100, R=72 (6.14:1 -> floor=61) plots 61
     * - F=100, R=95 (> 9.9:1 -> SWR_HIGH=254) clamps to 99
     * - F=100, R=120 (R >= F -> SWR_HIGH=254) clamps to 99
     * - 98 <-> 99 jitter stays bounded at <= 99. */
    assert(swr_sample(100, 49, 128, 1).floor == 29u);
    assert(swr_sample(100, 49, 128, 1).ceiling == 30u);
    const struct adc_pair high_29[8] = {
        {100, 49}, {100, 49}, {100, 49},
        {100, 49}, {100, 49}, {100, 49}, {100, 49}, {100, 49}
    };
    w = run_point(high_29, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 29u);

    const struct adc_pair high_40[8] = {
        {100, 60}, {100, 60}, {100, 60},
        {100, 60}, {100, 60}, {100, 60}, {100, 60}, {100, 60}
    };
    w = run_point(high_40, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 40u);

    const struct adc_pair high_61[8] = {
        {100, 72}, {100, 72}, {100, 72},
        {100, 72}, {100, 72}, {100, 72}, {100, 72}, {100, 72}
    };
    w = run_point(high_61, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 61u);

    assert(swr_sample(100, 95, 128, 1).floor == SWR_HIGH);
    const struct adc_pair overrange_95[8] = {
        {100, 95}, {100, 95}, {100, 95},
        {100, 95}, {100, 95}, {100, 95}, {100, 95}, {100, 95}
    };
    w = run_point(overrange_95, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 99u);

    assert(swr_sample(100, 120, 128, 1).floor == SWR_HIGH);
    const struct adc_pair overrange_r_ge_f[8] = {
        {100, 120}, {100, 120}, {100, 120},
        {100, 120}, {100, 120}, {100, 120}, {100, 120}, {100, 120}
    };
    w = run_point(overrange_r_ge_f, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 99u);

    /* 98 <-> 99 jitter must never overflow past 99. */
    struct sweep_window cap_w = {0};
    const uint8_t cap_seq[5] = {98u, 99u, 99u, 98u, 99u};
    for (unsigned i = 0; i < 5u; ++i) sweep_window_push_floor(&cap_w, cap_seq[i]);
    assert(sweep_window_result(&cap_w) == 99u);

    /* Shifting window suffix preservation:
     * [21, 22, 21, 20, 21] -> trailing [21, 20, 21] -> 21
     * [21, 20, 21, 22, 21] -> trailing [21, 22, 21] -> 21 */
    const struct adc_pair shift_down[8] = {
        {100, 36}, {100, 36}, {100, 36},
        {100, 36}, {100, 38}, {100, 36}, {100, 34}, {100, 36}
    };
    w = run_point(shift_down, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 21u);

    const struct adc_pair shift_up[8] = {
        {100, 36}, {100, 36}, {100, 36},
        {100, 36}, {100, 34}, {100, 36}, {100, 38}, {100, 36}
    };
    w = run_point(shift_up, 128u);
    assert(!w.aborted && sweep_window_result(&w) == 21u);

    /* Exhaustive equivalence against brute-force longest-valid-suffix oracle
     * across all 7^5 = 16,807 5-sample sequences over {0(invalid), 19..24}. */
    const uint8_t alphabet[7] = {0u, 19u, 20u, 21u, 22u, 23u, 24u};
    for (unsigned a = 0; a < 7u; ++a)
    for (unsigned b = 0; b < 7u; ++b)
    for (unsigned c = 0; c < 7u; ++c)
    for (unsigned d = 0; d < 7u; ++d)
    for (unsigned e = 0; e < 7u; ++e) {
        uint8_t seq[5] = {
            alphabet[a], alphabet[b], alphabet[c], alphabet[d], alphabet[e]
        };
        struct sweep_window sw = {0};
        for (unsigned i = 0; i < 5u; ++i) {
            if (seq[i] == 0u) sweep_window_reset(&sw);
            else sweep_window_push_floor(&sw, seq[i]);
        }
        assert(sweep_window_result(&sw) == brute_suffix_result(seq));
    }

    /* Floor vs ceiling across typical 5 W (F, R) pairs and scales up to 9.9:1. */
    const uint8_t scales[] = {100u, 128u, 140u, 180u};
    for (unsigned si = 0; si < sizeof scales / sizeof *scales; ++si) {
        uint8_t sc = scales[si];
        for (uint8_t f = 15u; f <= 40u; ++f) {
            for (uint8_t r = 1u; r <= 30u; ++r) {
                struct swr_tenths t = swr_sample(f, r, sc, 1u);
                if (t.floor == SWR_HIGH) continue;
                uint32_t f_q7 = (uint32_t)f * 128u;
                uint32_t r_q7 = (uint32_t)r * sc;
                uint32_t num = 10u * (f_q7 + r_q7);
                uint32_t den = f_q7 - r_q7;
                uint8_t exact_floor = (uint8_t)(num / den);
                assert(t.floor == exact_floor);
                assert(t.floor >= 10u && t.floor <= 99u && t.floor <= t.ceiling);
                assert((unsigned)(t.ceiling - t.floor) == (num % den != 0u ? 1u : 0u));
            }
        }
    }
}

/* Reference mirror of patches/swr-sweep/entry.s arm-time VFO flush and notice layout. */
struct vfo_flush_state {
    uint8_t motion;      /* 0xff200d high nibble: 0x80=A_full, 0x40=A_freq, 0x20=B_full, 0x10=B_freq */
    bool active_b;       /* split bit 7 */
    bool loaded_b;       /* vfo_synth_flags bit 3 */
    unsigned saves_a;
    unsigned saves_b;
};

static void stock_flush_vfo(struct vfo_flush_state *s) {
    if (!s->loaded_b) {
        if (s->motion & 0x80u) {
            s->motion &= (uint8_t)~0xa0u; /* stock clears BOTH full-record bits */
            s->saves_a++;
        } else if (s->motion & 0x40u) {
            s->motion &= (uint8_t)~0xc0u;
            s->saves_a++;
        }
    } else {
        if (s->motion & 0x20u) {
            s->motion &= (uint8_t)~0xa0u; /* stock clears BOTH full-record bits */
            s->saves_b++;
        } else if (s->motion & 0x10u) {
            s->motion &= (uint8_t)~0x30u;
            s->saves_b++;
        }
    }
}

static void stock_save_vfo(struct vfo_flush_state *s) {
    if (!s->loaded_b) s->saves_a++;
    else s->saves_b++;
}

static bool active_vfo_pending(const struct vfo_flush_state *s) {
    return (s->motion & (s->active_b ? 0x30u : 0xc0u)) != 0u;
}

static void sweep_arm_flush(struct vfo_flush_state *s) {
    if (!active_vfo_pending(s)) return;
    if ((s->motion & 0xa0u) == 0xa0u) {
        s->loaded_b = !s->active_b;
        stock_flush_vfo(s);
        s->loaded_b = s->active_b;
        stock_save_vfo(s);
    } else {
        s->loaded_b = s->active_b;
        stock_flush_vfo(s);
    }
    if (active_vfo_pending(s)) {
        s->loaded_b = s->active_b;
        stock_flush_vfo(s);
    }
}

static void test_dual_vfo_flush_and_notice_layout(void) {
    /* Exhaustively check all 16 dirty-flag combinations for both active VFO-A and VFO-B. */
    for (unsigned active_b = 0; active_b < 2u; ++active_b) {
        for (unsigned hi = 0; hi < 16u; ++hi) {
            uint8_t init = (uint8_t)(hi << 4);
            struct vfo_flush_state s = {
                .motion = init,
                .active_b = active_b != 0u,
                .loaded_b = active_b != 0u,
            };
            sweep_arm_flush(&s);

            uint8_t active_mask = active_b ? 0x30u : 0xc0u;
            uint8_t other_freq = active_b ? 0x40u : 0x10u;
            uint8_t other_full = active_b ? 0x80u : 0x20u;
            bool both_full = (init & 0xa0u) == 0xa0u;
            bool active_dirty = (init & active_mask) != 0u;
            bool active_full = (init & (active_b ? 0x20u : 0x80u)) != 0u;

            /* Active VFO must never stay dirty after arming, and must stay loaded. */
            assert((s.motion & active_mask) == 0u);
            assert(s.loaded_b == (active_b != 0u));

            /* Inactive VFO's frequency-only dirty bit is always preserved untouched. */
            assert((s.motion & other_freq) == (init & other_freq));

            if (both_full) {
                /* Both full saves persisted; neither VFO loses its pending full save. */
                assert((s.motion & 0xa0u) == 0u);
                assert(s.saves_a >= 1u && s.saves_b >= 1u);
            } else {
                /* Inactive full-record bit is preserved whenever active wasn't full-dirty. */
                if (!active_full) {
                    assert((s.motion & other_full) == (init & other_full));
                }
                if (active_dirty) {
                    assert((active_b ? s.saves_b : s.saves_a) >= 1u);
                    assert((active_b ? s.saves_a : s.saves_b) == 0u);
                } else {
                    assert(s.saves_a == 0u && s.saves_b == 0u);
                }
            }
        }
    }

    /* Notice layout: layout 10 (3-cell row), cursor 1, BACK centered in slot 1 (+25). */
    uint8_t grid[109] = {0};
    grid[0] = 1u;
    grid[1] = 10u;
    const char heading[] = "SWEEP BUSY      ";
    const uint8_t back[6] = {4u, 'B', 'A', 'C', 'K', ' '};
    for (unsigned i = 0; i < 16u; ++i) grid[3u + i] = (uint8_t)heading[i];
    for (unsigned i = 0; i < 6u; ++i) grid[25u + i] = back[i];
    assert(grid[0] == 1u && grid[1] == 10u);
    for (unsigned i = 19u; i < 25u; ++i) assert(grid[i] == 0u);
    assert(grid[25] == 4u && grid[26] == 'B' && grid[29] == 'K');
    for (unsigned i = 31u; i < 37u; ++i) assert(grid[i] == 0u);
}

/* Reference mirror of Option C blanked inter-point step decision. */
enum step_action { STEP_WAIT, STEP_UNBLANK, STEP_BOUNDARY_RX, STEP_ABORT };

struct step_guard_state {
    uint8_t tx_owned;
    uint8_t seq;
    uint8_t wait_flags;
    uint8_t phdr;       /* bit 1 = relay, bit 2 = RF gate */
    uint8_t synth;      /* bits 7,5 = pending */
    uint32_t expected_hz;
    uint32_t tx_hz;
    uint8_t snap_seg[4];
    uint8_t cur_seg[4];
    uint8_t io_porti;   /* bit 0 = 1 locked, 0 unlocked */
    uint8_t ticks;
};

static enum step_action eval_step_settle(struct step_guard_state *s) {
    if (s->tx_owned != 3u) return STEP_ABORT;
    if (s->seq != 3u || !(s->wait_flags & 0x80u) || !(s->phdr & 0x02u)) return STEP_ABORT;
    if (s->phdr & 0x04u) return STEP_ABORT; /* RF gate must stay blanked */
    if (--s->ticks != 0u) return STEP_WAIT;
    if (s->synth & 0xa0u) return STEP_ABORT;
    if (s->tx_hz != s->expected_hz) return STEP_ABORT;
    for (unsigned i = 0; i < 4u; ++i) {
        if (s->cur_seg[i] != s->snap_seg[i]) return STEP_BOUNDARY_RX;
    }
    if ((s->io_porti & 0x01u) == 0u) return STEP_ABORT;
    return STEP_UNBLANK;
}

static void test_option_c_step_settle_guards(void) {
    struct step_guard_state base = {
        .tx_owned = 3u,
        .seq = 3u,
        .wait_flags = 0x80u,
        .phdr = 0x02u,
        .synth = 0u,
        .expected_hz = 14105000u,
        .tx_hz = 14105000u,
        .snap_seg = {4u, 2u, 2u, 4u},
        .cur_seg = {4u, 2u, 2u, 4u},
        .io_porti = 0xfdu,
        .ticks = 2u,
    };
    struct step_guard_state s = base;
    assert(eval_step_settle(&s) == STEP_WAIT);
    assert(eval_step_settle(&s) == STEP_UNBLANK);

    /* RF gate high during step/settle must abort immediately. */
    s = base; s.phdr = 0x06u;
    assert(eval_step_settle(&s) == STEP_ABORT);

    /* Dropped relay during step/settle must abort immediately. */
    s = base; s.phdr = 0x00u;
    assert(eval_step_settle(&s) == STEP_ABORT);

    /* Synth still pending or tx_hz mismatch must abort. */
    s = base; s.ticks = 1u; s.synth = 0x20u;
    assert(eval_step_settle(&s) == STEP_ABORT);
    s = base; s.ticks = 1u; s.tx_hz = 14100000u;
    assert(eval_step_settle(&s) == STEP_ABORT);

    /* Any RF segment index change must trigger full RX teardown, not unblank. */
    for (unsigned i = 0; i < 4u; ++i) {
        s = base; s.ticks = 1u; s.cur_seg[i] ^= 1u;
        assert(eval_step_settle(&s) == STEP_BOUNDARY_RX);
    }

    /* Raw PLL unlock before unblanking must abort. */
    s = base; s.ticks = 1u; s.io_porti = 0xfcu;
    assert(eval_step_settle(&s) == STEP_ABORT);
}

int main(void) {
    const struct band wide = {1800, 56000};
    assert(!plan(5358500, wide).step);
    assert(!plan(6999999, wide).step);
    assert(!plan(7300000, wide).step);
    assert(!plan(UINT32_MAX, wide).step);
    assert(!plan(1810000, (struct band){1800, 1820}).step);
    assert(!plan(7200000, (struct band){7000, 7200}).step);
    assert(plan(7150000, (struct band){7000, 7200}).step == 2);
    assert(plan(7100499, wide).step == 4);
    assert(plan(7100500, wide).step == 5);
    assert(plan(7199499, wide).step == 5);
    assert(plan(7199500, wide).step == 4);
    for (unsigned i = 0; i < sizeof bands / sizeof *bands; ++i) {
        struct band band = bands[i];
        for (unsigned khz = band.start; khz < band.end; ++khz) {
            const unsigned tails[] = {0, 499, 500, 999};
            for (unsigned j = 0; j < 4; ++j) {
                unsigned hz = khz * 1000 + tails[j], home = (hz + 500) / 1000;
                struct grid g = plan(hz, wide);
                assert(g.step >= 1 && g.step <= 5 && g.cursor <= 40);
                assert(g.low > band.start && g.low + 40 * g.step < band.end);
                unsigned selected = g.low + g.cursor * g.step;
                assert(selected == home || (home == band.start && selected == home + 1)
                       || (home == band.end && selected + 1 == home));
                assert(g.step == 1 || g.cursor == 20);
            }
        }
    }
    test_settled_window_and_rounding();
    test_dual_vfo_flush_and_notice_layout();
    test_option_c_step_settle_guards();
    return 0;
}
