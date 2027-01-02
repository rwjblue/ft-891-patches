/* Reference model for MODS grid bookkeeping and brief-[F]-hold F-LIST
 * backward page stepping (Issue #332). Actual hook locations and PANEL layout
 * are tested in RadioSim. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

static bool intercept(uint8_t next, unsigned count, bool open, bool grid_rx) {
    return next == 0 && count && !open && grid_rx;
}

static unsigned move(unsigned index, unsigned count, bool reverse) {
    if (reverse) return index ? index - 1 : count - 1;
    return index + 1 < count ? index + 1 : 0;
}

typedef struct {
    uint8_t stock_page;  /* 0..5 */
    uint8_t fp_active;   /* 0 = stock, 1 = MODS */
    uint8_t fp_cursor;   /* 0..11 */
    uint8_t fp_count;    /* 0..12 */
    uint8_t opt_flags;   /* 0xff8da0 bits 7=FM(3), 6=REC(4), 5=ATAS(5) */
} FlistState;

static uint8_t last_enabled_stock(uint8_t flags) {
    if (flags & 0x20u) return 5u;
    if (flags & 0x40u) return 4u;
    if (flags & 0x80u) return 3u;
    return 2u;
}

static void step_prev_page(FlistState *s) {
    if (s->fp_active != 0u) {
        if (s->fp_count >= 7u && s->fp_cursor >= 6u) {
            s->fp_cursor = 0u;
            return;
        }
        s->fp_active = 0u;
        s->stock_page = last_enabled_stock(s->opt_flags);
        return;
    }
    if (s->stock_page == 0u) {
        uint8_t last = last_enabled_stock(s->opt_flags);
        if (s->fp_count != 0u) {
            s->stock_page = last;
            s->fp_active = 1u;
            if (s->fp_count >= 7u) {
                if (s->fp_cursor < 6u || s->fp_cursor >= s->fp_count) s->fp_cursor = 6u;
            } else if (s->fp_cursor >= s->fp_count) {
                s->fp_cursor = 0u;
            }
            return;
        }
        s->stock_page = last;
        return;
    }
    uint8_t p = s->stock_page > 5u ? 6u : s->stock_page;
    for (;;) {
        p--;
        if (p < 3u) break;
        if (p == 5u && (s->opt_flags & 0x20u)) break;
        if (p == 4u && (s->opt_flags & 0x40u)) break;
        if (p == 3u && (s->opt_flags & 0x80u)) break;
    }
    s->stock_page = p;
}

static bool is_brief_hold(uint8_t prior_cue, uint8_t key_hold_timer) {
    return prior_cue != 0u || (key_hold_timer >= 1u && key_hold_timer <= 100u);
}

int main(void) {
    assert(!intercept(0, 0, false, true));
    for (unsigned n = 1; n <= 6; ++n) {
        assert(intercept(0, n, false, true));
        assert(!intercept(0, n, true, true));
        assert(!intercept(0, n, false, false));
        for (unsigned i = 1; i < 6; ++i) assert(!intercept(i, n, false, true));
        for (unsigned i = 0; i < n; ++i) {
            assert(move(i, n, false) == (i + 1) % n);
            assert(move(i, n, true) == (i + n - 1) % n);
        }
    }

    /* Threshold boundaries: 1..100 ticks remaining (500..995 ms) = brief hold. */
    assert(!is_brief_hold(0u, 200u));
    assert(!is_brief_hold(0u, 101u));
    assert(is_brief_hold(0u, 100u));
    assert(is_brief_hold(0u, 1u));
    assert(!is_brief_hold(0u, 0u));
    assert(is_brief_hold(1u, 0u));

    /* Full reverse cycle across all 8 optional-page combinations and 0/2/7 tools. */
    const uint8_t tool_counts[] = {0u, 2u, 7u};
    for (unsigned t = 0; t < 3; ++t) {
        uint8_t cnt = tool_counts[t];
        for (unsigned bits = 0; bits < 8u; ++bits) {
            uint8_t flags = (uint8_t)(bits << 5);
            FlistState s = {0u, 0u, 0u, cnt, flags};
            uint8_t expected_stock[6];
            unsigned n_stock = 0;
            expected_stock[n_stock++] = 0u;
            expected_stock[n_stock++] = 1u;
            expected_stock[n_stock++] = 2u;
            if (flags & 0x80u) expected_stock[n_stock++] = 3u;
            if (flags & 0x40u) expected_stock[n_stock++] = 4u;
            if (flags & 0x20u) expected_stock[n_stock++] = 5u;

            if (cnt >= 7u) {
                step_prev_page(&s);
                assert(s.fp_active == 1u && s.fp_cursor == 6u);
                step_prev_page(&s);
                assert(s.fp_active == 1u && s.fp_cursor == 0u);
            } else if (cnt > 0u) {
                step_prev_page(&s);
                assert(s.fp_active == 1u && s.fp_cursor == 0u);
            }
            for (int i = (int)n_stock - 1; i >= 0; --i) {
                step_prev_page(&s);
                assert(s.fp_active == 0u && s.stock_page == expected_stock[i]);
            }
        }
    }

    puts("function-pages: stock wrap, cursor bounds, and brief-F step-back passed");
    return 0;
}
