/*
 * Pure C99 behavioral model for patches/beacon-bus.
 * Mirrors the shared UTC clock, session mutual exclusion, AD9834 DDS2 FSK
 * polarity/ping-pong/restore, effective power clamping, 37-char stepping,
 * and 16-bit rotate-add-invert FRAM checksum in entry.s / rf.s / ui_disp.s.
 *
 * Original code (MIT).
 */

#ifndef FT891_BEACON_BUS_H
#define FT891_BEACON_BUS_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    uint8_t active_client;
    uint8_t synced;
    uint8_t utc_h;
    uint8_t utc_m;
    uint8_t utc_s;
    uint16_t utc_ms;
    uint8_t prev_tick;
    uint32_t dds2_base;
    uint32_t freq0;
    uint32_t freq1;
    uint8_t ph3;
    uint8_t saved_ph3;
    uint16_t lfsr;
} BeaconBusState;

static inline void bb_init(BeaconBusState *s, uint8_t init_tick) {
    memset(s, 0, sizeof(*s));
    s->prev_tick = init_tick;
    uint16_t seed = (uint16_t)(0xace1u ^ init_tick);
    s->lfsr = seed ? seed : 0xace1u;
}

static inline bool bb_session_claim(BeaconBusState *s, uint8_t client_id) {
    if (s->active_client != 0u && s->active_client != client_id) {
        return false;
    }
    s->active_client = client_id;
    return true;
}

static inline void bb_session_release(BeaconBusState *s, uint8_t client_id) {
    if (s->active_client == client_id) {
        s->active_client = 0u;
    }
}

static inline void bb_advance_ms(BeaconBusState *s, uint8_t cur_tick) {
    uint8_t dt = (uint8_t)(cur_tick - s->prev_tick);
    s->prev_tick = cur_tick;
    uint16_t ms = (uint16_t)(s->utc_ms + dt);
    while (ms >= 1000u) {
        ms = (uint16_t)(ms - 1000u);
        if (++s->utc_s >= 60u) {
            s->utc_s = 0u;
            if (++s->utc_m >= 60u) {
                s->utc_m = 0u;
                if (++s->utc_h >= 24u) {
                    s->utc_h = 0u;
                }
            }
        }
    }
    s->utc_ms = ms;
}

static inline void bb_sync_slot(BeaconBusState *s, uint8_t kind, uint8_t cur_tick) {
    if (kind == 0u) {
        s->utc_m = (uint8_t)(s->utc_m & 0xfeu);
        s->utc_s = 0u;
    } else {
        s->utc_s = (uint8_t)((s->utc_s / 15u) * 15u);
    }
    s->utc_ms = 0u;
    s->prev_tick = cur_tick;
    s->synced = 1u;
}

/*
 * AD9834 DDS2 FSK keying:
 * - High-side 1st TX mixer inverts 1st IF -> subtract delta from dds2_base
 *   to shift transmitted RF UP by +delta_Hz.
 * - Q1117 hardware inverter between MAIN PH3 and AD9834 FSELECT:
 *     PH3 == 0 -> FSELECT == 1 -> FREQ1 active -> write inactive FREQ0, set PH3 = 1
 *     PH3 == 1 -> FSELECT == 0 -> FREQ0 active -> write inactive FREQ1, clr PH3 = 0
 * Returns true if the inactive register was written (zero active-reg glitch).
 */
static inline bool bb_dds2_apply_delta(BeaconBusState *s, uint32_t delta) {
    uint32_t target = s->dds2_base - delta;
    if ((s->ph3 & 0x08u) == 0u) {
        s->freq0 = target;
        s->ph3 |= 0x08u;
        return true;
    } else {
        s->freq1 = target;
        s->ph3 &= (uint8_t)~0x08u;
        return true;
    }
}

static inline void bb_dds2_restore(BeaconBusState *s, bool in_steady_tx) {
    if (s->dds2_base == 0u) return;
    uint32_t base = s->dds2_base;
    s->dds2_base = 0u;
    if (in_steady_tx) {
        for (int i = 0; i < 2; i++) {
            if ((s->ph3 & 0x08u) == 0u) {
                s->freq0 = base;
                s->ph3 |= 0x08u;
            } else {
                s->freq1 = base;
                s->ph3 &= (uint8_t)~0x08u;
            }
        }
    }
    if (s->saved_ph3 & 0x08u) s->ph3 |= 0x08u;
    else s->ph3 &= (uint8_t)~0x08u;
}

static inline uint8_t bb_calc_eff_pwr(uint8_t cfg_pwr, uint8_t is_6m, uint8_t force_5w,
                                      uint8_t hf_pwr, uint8_t pwr_6m) {
    if (cfg_pwr == 0u || force_5w != 0u) return 5u;
    uint8_t cap = is_6m ? pwr_6m : hf_pwr;
    return (cap >= 10u) ? 10u : 5u;
}

static inline uint16_t bb_fram_cksum(const uint8_t *buf, uint8_t len, uint16_t seed) {
    uint16_t acc = seed;
    for (uint8_t i = 0; i < len; i++) {
        acc = (uint16_t)(acc + buf[i]);
        acc = (uint16_t)((acc << 1) | (acc >> 15));
    }
    return (uint16_t)~acc;
}

static inline char bb_step_char37(char cur, bool ccw) {
    static const char tbl[] = " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    uint8_t idx = 0u;
    for (uint8_t i = 0; i < 37u; i++) {
        if (tbl[i] == cur) {
            idx = i;
            break;
        }
    }
    if (!ccw) idx = (uint8_t)((idx + 1u) % 37u);
    else idx = (idx == 0u) ? 36u : (uint8_t)(idx - 1u);
    return tbl[idx];
}

#endif
