/* Hold policy on top of the shared wide-ratio oracle. */
#include <assert.h>
#include "include/swr_math.h"

static unsigned peak(unsigned old, uint8_t f, uint8_t r, uint8_t scale) {
    if ((unsigned)r * scale >= 256u * 128u) return old;
    unsigned v = swr_sample(f, r, scale, 1).floor;
    if (v == SWR_INVALID) return old;
    if (v == SWR_HIGH) v = 99;
    return v > old ? v : old;
}

int main(void) {
    assert(peak(0, 9, 0, 128) == 0);
    assert(peak(0, 10, 0, 128) == 10);
    assert(peak(0, 128, 128, 128) == 99);
    assert(peak(0, 100, 129, 255) == 0);
    assert(peak(0, 100, 130, 254) == 0);
    assert(peak(0, 255, 99, 128) == 0);
    assert(peak(0, 100, 255, 128) == 0);
    unsigned v = peak(0, 128, 13, 128);
    assert(v == 12);
    v = peak(v, 128, 27, 128);
    assert(v == 15);
    assert(peak(v, 128, 15, 128) == 15);
    return 0;
}
