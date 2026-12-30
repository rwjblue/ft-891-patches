/*
 * Shared host reference model for byte 43 (tuner path) of the 44-byte SWR
 * plot record shared by swr-replay, swr-sweep, and swr-plot.
 *
 * Original code (MIT). Keep in lockstep with include/swr_tuner_path.inc.
 */
#ifndef FT891_SHARED_SWR_TUNER_PATH_H
#define FT891_SHARED_SWR_TUNER_PATH_H

#include <stdint.h>

/* Wire values for byte 43 (path) of the 44-byte SWR plot record.
   0..2 preserve backward compatibility with older swr-replay builds. */
enum swr_tuner_path {
    SWR_PATH_UNKNOWN = 0, /* TNR ?   (legacy / unverified external tuner) */
    SWR_PATH_BYPASS  = 1, /* TNR BYP (detected FC-50 bypassed) */
    SWR_PATH_IN_LINE = 2, /* TNR IN  (detected FC-50 in-circuit) */
    SWR_PATH_ATAS    = 3, /* ATAS    (Menu 16-15 TUNER SELECT = ATAS) */
    SWR_PATH_OFF     = 4  /* TNR OFF (Menu 16-15 TUNER SELECT = OFF or LAMP) */
};

/* Resolve byte 43 (path) from live MAIN 01-10 tuner state:
   - menu_tuner_select (0xff8e09): bits 2..0 -> 0=OFF, 1=EXTERNAL, 2=ATAS, 3=LAMP
   - wait_tuner_flags  (0xff2027): bit 4 (0x10) = FC-50 detected
   - tuner_active      (0xff202b): bit 0 (0x01) = FC-50 in-circuit */
static inline uint8_t swr_resolve_tuner_path(uint8_t menu_tuner_select,
                                             uint8_t wait_tuner_flags,
                                             uint8_t tuner_active)
{
    switch (menu_tuner_select & 7u) {
    case 0u: /* OFF */
    case 3u: /* LAMP */
        return SWR_PATH_OFF;
    case 2u: /* ATAS */
        return SWR_PATH_ATAS;
    case 1u: /* EXTERNAL */
        if ((wait_tuner_flags & 0x10u) == 0u) return SWR_PATH_UNKNOWN;
        return (tuner_active & 0x01u) ? SWR_PATH_IN_LINE : SWR_PATH_BYPASS;
    default:
        return SWR_PATH_UNKNOWN;
    }
}

#endif /* FT891_SHARED_SWR_TUNER_PATH_H */
