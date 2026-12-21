/* Independent grid oracle. The H8SX and RadioSim tests exercise MAIN itself. */
#include <assert.h>
#include <stdint.h>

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
    return 0;
}
