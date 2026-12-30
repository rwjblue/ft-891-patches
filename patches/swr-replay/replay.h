/* Host-side replay producer only. No radio state, settings or I/O. */
#ifndef SWR_REPLAY_H
#define SWR_REPLAY_H

#include <stdbool.h>
#include <stdint.h>
#include "include/swr_math.h"
#include "include/swr_tuner_path.h"

enum { POINTS = 41, NO_CURSOR = 255 };
enum path {
    UNKNOWN = SWR_PATH_UNKNOWN,
    BYPASS = SWR_PATH_BYPASS,
    IN_LINE = SWR_PATH_IN_LINE,
    ATAS = SWR_PATH_ATAS,
    OFF = SWR_PATH_OFF
};
enum quality { VALID, ABSENT, STALE, UNSETTLED, WEAK, SATURATED, FOLDBACK, WRONG_FREQ };

/* The 44 bytes consumed by _swr_render. A gap takes a slot, never shifts X. */
struct replay {
    uint8_t tenths[POINTS];
    uint8_t count;
    uint8_t cursor;
    uint8_t path;
};

static inline void discard(struct replay *r)
{
    *r = (struct replay){ .count = 255, .cursor = NO_CURSOR };
}

static inline void begin(struct replay *r, enum path path)
{
    *r = (struct replay){ .cursor = NO_CURSOR, .path = path };
}

static inline bool append(struct replay *r, unsigned tenths, enum quality quality)
{
    if (r->count >= POINTS) return false;
    bool valid = quality == VALID && tenths >= 10 && tenths <= 99;
    r->tenths[r->count++] = valid ? tenths : 0;
    return true;
}

/* Synthetic input only. Out-of-range samples leave gaps. This helper does
   not determine whether a transmission may continue. */
static inline bool append_pair(struct replay *r, uint8_t forward, uint8_t reflected,
                               uint8_t scale, enum quality quality)
{
    struct swr_tenths sample = swr_sample(forward, reflected, scale, quality == VALID);
    return append(r, sample.ceiling, quality);
}

static inline bool inspect(struct replay *r, unsigned index)
{
    if (r->count != POINTS || index >= POINTS) return false;
    r->cursor = index;
    return true;
}
#endif
