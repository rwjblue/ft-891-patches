/*
 * Shared host reference SWR ratio math (canonical home for swr-meter,
 * atas-tune, swr-hold, swr-plot, and swr-replay).
 *
 * Original code (MIT). Keep in lockstep with include/swr_math.inc and
 * patches/swr-meter/meter.s.
 */
#ifndef FT891_SHARED_SWR_MATH_H
#define FT891_SHARED_SWR_MATH_H

#include <stdbool.h>
#include <stdint.h>

enum { SWR_HIGH = 254, SWR_INVALID = 255 };

struct swr_tenths {
    uint8_t floor, ceiling;
};

/* Both inputs in the same units: corrected bytes or Q7 counts. */
static inline struct swr_tenths swr_ratio(uint16_t f, uint16_t r)
{
    uint32_t n = 10u * ((uint32_t)f + r);
    if (r >= f || n > 99u * (uint32_t)(f - r))
        return (struct swr_tenths){ SWR_HIGH, SWR_HIGH };
    uint16_t d = f - r;
    return (struct swr_tenths){ (uint8_t)(n / d), (uint8_t)((n + d - 1u) / d) };
}

/* Preserve the ATAS coarse floor, settled ceiling and high clamp. */
static inline struct swr_tenths swr_corrected(uint8_t f, uint8_t r)
{
    if (f < 10u) return (struct swr_tenths){ SWR_INVALID, SWR_INVALID };
    struct swr_tenths value = swr_ratio(f, r);
    if (value.floor == SWR_HIGH) return (struct swr_tenths){ 99, 99 };
    return value;
}

/* Qualification is the producer's responsibility, not inferred from bytes. */
static inline struct swr_tenths swr_sample(uint8_t f, uint8_t r, uint8_t scale,
                                           uint8_t qualified)
{
    if (qualified != 1 || f < 10 || f == 255 || r == 255 || !scale || scale == 255)
        return (struct swr_tenths){ SWR_INVALID, SWR_INVALID };
    return swr_ratio((uint16_t)(f * 128u), (uint16_t)(r * (uint16_t)scale));
}

#endif /* FT891_SHARED_SWR_MATH_H */
