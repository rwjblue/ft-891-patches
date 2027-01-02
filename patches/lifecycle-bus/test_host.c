/* Reference model: one foreground pass, immutable ordered subscribers (16 slots: 0..7 + 8..15). */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

enum event { INIT, TICK, CANCEL, CLEANUP };
struct bus {
    bool initialized;
    uint8_t pending;
    uint16_t subscribers;
};

static void request(struct bus *b, uint8_t reason)
{
    if (!b->pending) b->pending = reason;
}

static unsigned pass(struct bus *b, bool slow, uint16_t *log)
{
    uint8_t reason = b->pending;
    b->pending = 0;
    unsigned n = 0;
    const enum event order[] = { INIT, CANCEL, CLEANUP, TICK };
    for (unsigned p = 0; p < 4; ++p) {
        enum event e = order[p];
        if (e == INIT && b->initialized) continue;
        if (e == TICK && !slow) continue;
        if (e >= CANCEL && !reason) continue;
        for (unsigned i = 0; i < 16; ++i) {
            if (!(b->subscribers & (1u << i))) continue;
            log[n++] = (uint16_t)((e >= CANCEL ? (unsigned)reason << 8 : 0u) | (e << 4) | i);
        }
    }
    b->initialized = true;
    return n;
}

static void check_mask(uint16_t mask)
{
    struct bus b = { .subscribers = mask };
    uint16_t log[64];
    request(&b, 0);
    request(&b, 7);
    request(&b, 8);
    unsigned n = pass(&b, true, log), k = 0;
    const unsigned expected[] = { 0, 0x720, 0x730, 0x10 };
    for (unsigned j = 0; j < 4; ++j)
        for (unsigned i = 0; i < 16; ++i)
            if (mask & (1u << i)) assert(log[k++] == expected[j] + i);
    assert(n == k && b.pending == 0);
    assert(pass(&b, false, log) == 0);
    assert(pass(&b, true, log) == n / 4);
}

int main(void)
{
    /* Exhaustive check of all 256 base-table masks (slots 0..7). */
    for (unsigned mask = 0; mask < 256; ++mask) {
        check_mask((uint16_t)mask);
    }
    /* Exhaustive check of all 256 extended-table masks (slots 8..15). */
    for (unsigned mask = 0; mask < 256; ++mask) {
        check_mask((uint16_t)(mask << 8));
    }
    /* Mixed base + extended masks across slot boundaries (0..7 then 8..15). */
    const uint16_t mixed[] = { 0x0101, 0x8080, 0x8181, 0x0305, 0xa55a, 0xffff };
    for (unsigned i = 0; i < sizeof(mixed) / sizeof(mixed[0]); ++i) {
        check_mask(mixed[i]);
    }
    return 0;
}
