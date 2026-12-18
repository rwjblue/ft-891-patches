/* Boundary oracle for the exact-frequency mapping and detector policy. */
#include <assert.h>
#include "include/swr_math.h"

static int slot(uint32_t hz, uint16_t base_khz) {
    uint32_t start = (uint32_t)base_khz * 1000;
    if (hz < start || hz > start + 200000 || (hz - start) % 5000) return -1;
    return (hz - start) / 5000;
}

int main(void) {
    for (unsigned base = 1000; base <= 55900; base += 100) {
        for (int i = -1; i <= 41; ++i) {
            uint32_t hz = base * 1000 + i * 5000;
            assert(slot(hz, base) == (i >= 0 && i <= 40 ? i : -1));
            assert(slot(hz + 1, base) == -1);
            assert(slot(hz - 1, base) == -1);
        }
    }
    assert(swr_sample(100, 20, 128, 1).ceiling == 15);
    assert(swr_sample(100, 10, 128, 1).ceiling == 13);
    return 0;
}
