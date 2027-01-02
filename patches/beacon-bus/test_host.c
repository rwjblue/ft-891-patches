/*
 * Host C99 unit tests for patches/beacon-bus.
 */

#include <assert.h>
#include <stdio.h>

#include "beacon_bus.h"

int main(void) {
    BeaconBusState s;
    bb_init(&s, 250u);

    /* 1. Session mutual exclusion */
    assert(bb_session_claim(&s, 1u));
    assert(bb_session_claim(&s, 1u));
    assert(!bb_session_claim(&s, 2u));
    bb_session_release(&s, 2u); /* non-owner cannot release */
    assert(!bb_session_claim(&s, 2u));
    bb_session_release(&s, 1u);
    assert(bb_session_claim(&s, 2u));
    bb_session_release(&s, 2u);

    /* 2. Wrap-safe 1 ms UTC clock rollover across midnight */
    s.utc_h = 23u;
    s.utc_m = 59u;
    s.utc_s = 59u;
    s.utc_ms = 995u;
    bb_advance_ms(&s, 4u); /* (uint8_t)(4 - 250) == 10 ms */
    assert(s.utc_h == 0u && s.utc_m == 0u && s.utc_s == 0u && s.utc_ms == 5u);

    /* 3. Shared slot sync (even-min :00 and 15 s boundaries) */
    s.utc_m = 13u;
    s.utc_s = 44u;
    bb_sync_slot(&s, 1u, 10u);
    assert(s.synced == 1u && s.utc_m == 13u && s.utc_s == 30u && s.utc_ms == 0u);
    bb_sync_slot(&s, 0u, 20u);
    assert(s.synced == 1u && s.utc_m == 12u && s.utc_s == 0u && s.utc_ms == 0u);

    /* 4. AD9834 DDS2 high-side LO subtraction + Q1117 inverter ping-pong + restore */
    s.dds2_base = 0x003293a2u;
    s.freq0 = s.dds2_base;
    s.freq1 = s.dds2_base;
    s.ph3 = 0x00u; /* FSELECT = 1 -> FREQ1 active */
    s.saved_ph3 = 0x00u;
    assert(bb_dds2_apply_delta(&s, 49u));
    assert(s.freq0 == 0x003293a2u - 49u);
    assert((s.ph3 & 0x08u) == 0x08u); /* switched to FREQ0 */
    assert(bb_dds2_apply_delta(&s, 97u));
    assert(s.freq1 == 0x003293a2u - 97u);
    assert((s.ph3 & 0x08u) == 0x00u); /* switched to FREQ1 */
    bb_dds2_restore(&s, true);
    assert(s.dds2_base == 0u);
    assert(s.freq0 == 0x003293a2u && s.freq1 == 0x003293a2u);
    assert((s.ph3 & 0x08u) == 0x00u);

    /* 5. Effective power clamping */
    assert(bb_calc_eff_pwr(0u, 0u, 0u, 100u, 100u) == 5u);
    assert(bb_calc_eff_pwr(1u, 0u, 0u, 100u, 5u) == 10u);
    assert(bb_calc_eff_pwr(1u, 1u, 0u, 100u, 5u) == 5u);
    assert(bb_calc_eff_pwr(1u, 0u, 1u, 100u, 100u) == 5u);

    /* 6. 37-char stepping */
    assert(bb_step_char37(' ', false) == 'A');
    assert(bb_step_char37(' ', true) == '9');
    assert(bb_step_char37('9', false) == ' ');

    /* 7. FRAM checksum compatibility (WSPR seed 0xA55A, SOTAmāt seed 0x5A3C) */
    uint8_t sample[4] = {0x57u, 0x03u, 'N', '1'};
    uint16_t c1 = bb_fram_cksum(sample, 4u, 0xa55au);
    uint16_t c2 = bb_fram_cksum(sample, 4u, 0x5a3cu);
    assert(c1 != c2);

    puts("beacon-bus host C tests passed");
    return 0;
}
