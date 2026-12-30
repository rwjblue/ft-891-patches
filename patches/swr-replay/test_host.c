#include <assert.h>
#include <stddef.h>
#include "replay.h"

int main(void)
{
    struct replay r;
    assert(sizeof r == 44 && offsetof(struct replay, count) == 41);
    assert(offsetof(struct replay, cursor) == 42 && offsetof(struct replay, path) == 43);
    /* Discard at every progress boundary. Late samples and cursor events
       cannot restore a partial trace, even if the caller repeats cleanup. */
    for (unsigned filled = 0; filled <= POINTS; ++filled) {
        begin(&r, BYPASS);
        for (unsigned i = 0; i < filled; ++i) assert(append(&r, 12, VALID));
        if (filled == POINTS) assert(inspect(&r, 30));
        discard(&r);
        discard(&r);
        assert(!append(&r, 10, VALID) && !inspect(&r, 0));
        assert(r.path == UNKNOWN && r.cursor == NO_CURSOR);
        for (int i = 0; i < POINTS; i++) assert(r.tenths[i] == 0);
    }
    begin(&r, BYPASS);
    assert(append(&r, 12, VALID));
    for (int q = ABSENT; q <= WRONG_FREQ; q++) {
        assert(append(&r, 10, q));
        assert(r.tenths[r.count - 1] == 0);
    }
    assert(!inspect(&r, 0));

    begin(&r, UNKNOWN);
    assert(append_pair(&r, 100, 0, 128, VALID) && r.tenths[0] == 10);
    assert(append_pair(&r, 9, 8, 128, VALID) && !r.tenths[1]);
    assert(append_pair(&r, 100, 129, 255, VALID) && !r.tenths[2]);
    assert(append_pair(&r, 100, 130, 253, VALID) && !r.tenths[3]);
    assert(append_pair(&r, 100, 0, 128, STALE) && !r.tenths[4]);
    assert(append_pair(&r, 128, 26, 128, VALID) && r.tenths[5] == 16);

    begin(&r, IN_LINE);
    assert(append(&r, 9, VALID) && append(&r, 100, VALID));
    assert(append(&r, 266, VALID)); /* must not narrow to 1.0 */
    assert(!r.tenths[0] && !r.tenths[1] && !r.tenths[2]);
    assert(append(&r, 10, VALID) && append(&r, 99, VALID));
    while (r.count < POINTS) assert(append(&r, 19, VALID));
    assert(!append(&r, 20, VALID));
    assert(r.tenths[3] == 10 && r.tenths[4] == 99 && r.path == IN_LINE);
    for (int i = 0; i < POINTS; i++) assert(inspect(&r, i) && r.cursor == i);
    assert(!inspect(&r, POINTS) && r.cursor == 40);

    /* Extended path values (ATAS and OFF) and host tuner-path resolver. */
    begin(&r, ATAS);
    assert(r.path == 3 && r.path == SWR_PATH_ATAS);
    begin(&r, OFF);
    assert(r.path == 4 && r.path == SWR_PATH_OFF);

    for (unsigned hi = 0; hi <= 0xf8u; hi += 0x08u) {
        for (unsigned sel = 0; sel < 8u; sel++) {
            uint8_t s = (uint8_t)(hi | sel);
            for (unsigned w = 0; w < 2u; w++) {
                uint8_t wait = w ? 0x10u : 0x00u;
                for (unsigned a = 0; a < 2u; a++) {
                    uint8_t act = a ? 0x01u : 0x00u;
                    uint8_t got = swr_resolve_tuner_path(s, wait, act);
                    uint8_t want = SWR_PATH_UNKNOWN;
                    if (sel == 0u || sel == 3u) want = SWR_PATH_OFF;
                    else if (sel == 2u) want = SWR_PATH_ATAS;
                    else if (sel == 1u && w) want = a ? SWR_PATH_IN_LINE : SWR_PATH_BYPASS;
                    assert(got == want);
                }
            }
        }
    }
    return 0;
}
