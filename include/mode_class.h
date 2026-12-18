/*
 * Shared operating-mode to 4-class soft-key bank mapping:
 *   0 = SSB (LSB=0, USB=1)
 *   1 = CW  (CW-U=2, CW-L=3)
 *   2 = DATA/RTTY (RTTY-L=6, RTTY-U=7, DATA-L=8, DATA-U=9)
 *   3 = FM/AM (AM=4, FM=5)
 *
 * Original code (MIT). Keep in lockstep with include/mode_class.inc.
 */

#ifndef FT891_SHARED_MODE_CLASS_H
#define FT891_SHARED_MODE_CLASS_H

#include <stdbool.h>
#include <stdint.h>

static inline bool ft891_mode_class_valid(uint8_t operating_mode) {
    return (operating_mode & 0x0fu) < 10u;
}

static inline uint8_t ft891_mode_class(uint8_t operating_mode) {
    static const uint8_t kTable[10] = {0u, 0u, 1u, 1u, 3u, 3u, 2u, 2u, 2u, 2u};
    uint8_t nibble = (uint8_t)(operating_mode & 0x0fu);
    return (nibble < 10u) ? kTable[nibble] : 0u;
}

#endif /* FT891_SHARED_MODE_CLASS_H */
