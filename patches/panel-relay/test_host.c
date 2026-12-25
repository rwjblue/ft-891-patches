/* Arithmetic contract only. test_sim.s and test-acceptance.ts run entry.s. */
#include <assert.h>
#include <stdint.h>

int main(void)
{
    /* Every starting index, including a full queue across wrap. The byte
     * after either ring belongs to the other ring or the caller. */
    for (unsigned rd = 0; rd < 256; rd++) {
        for (unsigned used = 0; used < 256; used++) {
            uint8_t wr = rd + used;
            uint8_t next = wr + 1;
            assert((wr == rd) == (used == 0));
            assert((next == rd) == (used == 255));
            assert((uint8_t)(wr - rd) == used);
            assert(4 + wr < 260 && 260 + wr < 516);
        }
    }
    /* Ideal, continuously serviced shifter. Count even the holding byte
     * against the ring. A finite reply fits; an unlimited sender cannot. */
    unsigned queued = 0, end = 0, peak = 0;
    for (unsigned i = 0; i < 4096; i++) {
        unsigned now = i * 160;
        queued++;
        while (queued && end <= now) {
            end += 176;
            queued--;
        }
        if (queued > peak) peak = queued;
        if (i == 116 || i == 1029) assert(peak < 255);
    }
    assert(peak > 255);
    return 0;
}
