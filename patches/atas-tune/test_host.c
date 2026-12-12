#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "atas_tune.h"

static uint8_t rev_for_swr10(uint8_t fwd, uint8_t swr10)
{
    if (swr10 <= 10u) {
        return 0u;
    }
    /* Pick a sample at or just below the requested upper bound. */
    return (uint8_t)(((uint32_t)fwd * (swr10 - 10u)) / (swr10 + 10u));
}

static void init_state(struct at_sim_state *s)
{
    memset(s, 0, sizeof(*s));
    at_reset_fine(s);
    s->target_freq_hz = 7100000u;
    s->tx_rx_seq_state = 3u;
    s->fwd_raw = 128u;
}

static void test_swr_math(void)
{
    for (uint8_t fwd = 0; fwd < 10u; ++fwd) {
        assert(at_calc_swr10(fwd, 0u) == UINT8_MAX);
    }
    assert(at_calc_swr10(10u, 0u) == 10u);
    assert(at_calc_swr10(128u, 128u) == 99u);
    assert(at_calc_swr10(128u, 127u) == 99u);
    assert(at_calc_swr10(128u, 0u) == 10u);
    assert(at_calc_swr10(128u, 11u) == 11u);
    assert(at_calc_swr10(128u, 26u) == 15u);
    assert(at_calc_swr10(128u, 43u) == 20u);
    assert(at_calc_swr10(128u, 60u) == 27u);
}

static void test_coarse_capture_and_timeout_cap(void)
{
    struct at_sim_state s;
    init_state(&s);
    s.seq_state = 4u;
    s.delay_timer = 6000u;
    s.rev_cal = rev_for_swr10(128u, 35u); /* 3.5:1 - outside capture */

    at_step_10ms(&s);
    assert(s.seq_state == 4u);
    assert(s.delay_timer == AT_COARSE_TIMEOUT_TICKS - 1u);

    /* Marginal 2.5:1 (25 < 28) captures immediately and brakes motor */
    s.rev_cal = rev_for_swr10(128u, 25u);
    at_step_10ms(&s);
    assert(s.seq_state == 6u);
    assert(s.motor_stop_voltage_calls == 1u);
    assert(s.fine_phase == AT_PHASE_SETTLE);
    assert(s.fine_timer == AT_SETTLE_TICKS);

    /* Verify direction flip on timeout expiry, then abort on second expiry */
    init_state(&s);
    s.seq_state = 4u;
    s.delay_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 80u);
    at_step_10ms(&s);
    assert(s.seq_state == 5u);
    assert((s.persisted_flags & 0x80u) == 0x80u);
    assert((s.active_flags & 0x04u) == 0x04u);

    s.seq_state = 4u;
    s.delay_timer = 1u;
    at_step_10ms(&s);
    assert(s.abort_calls == 1u);
    assert(s.seq_state == 8u);
}

static void test_fine_tune_target_stop_and_min_dip_stepback(void)
{
    struct at_sim_state s;
    unsigned i;

    /* Preset 0 (<= 1.5:1): stops immediately once settled SWR <= 1.5:1 */
    init_state(&s);
    s.target_idx = 0u;
    s.seq_state = 6u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = AT_SETTLE_TICKS;
    s.rev_cal = rev_for_swr10(128u, 15u);
    for (i = 0u; i < AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.complete_calls == 1u);
    assert(s.seq_state == 8u);
    assert((s.persisted_flags & 0x40u) == 0x40u);

    /* Preset 3 (MIN DIP): crawls down 2.2 -> 1.6 -> 1.2 -> rises to 1.5 -> steps back to 1.2 */
    init_state(&s);
    s.target_idx = 3u; /* MIN */
    s.seq_state = 6u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 22u);
    at_step_10ms(&s); /* settles at 2.2, starts 20 ms pulse (40 m) */
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_PULSE_LOW_BAND_TICKS);

    /* Finish pulse (2 ticks) + settle (8 ticks) at 1.2:1 */
    s.rev_cal = rev_for_swr10(128u, 12u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.best_swr == 12u);
    assert(s.fine_phase == AT_PHASE_PULSE);

    /* Next pulse overshoots to 1.5:1 -> flips direction and fires 1 reverse step-back */
    s.rev_cal = rev_for_swr10(128u, 15u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert((s.persisted_flags & 0x80u) == 0x80u);
    assert((s.rev_flags & 1u) == 1u);
    assert(s.fine_phase == AT_PHASE_PULSE);

    /* Step-back lands back in the 1.2:1 null -> completes cleanly! */
    s.rev_cal = rev_for_swr10(128u, 12u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.complete_calls == 1u);
    assert(s.seq_state == 8u);

    /* Partial reverse step (gear backlash): 22 -> 20 -> 24 (flip) -> 23 (improving!) -> 20.
     * Must keep walking in the SAME reverse direction at 23 instead of flipping back to 24! */
    init_state(&s);
    s.target_idx = 3u; /* MIN */
    s.seq_state = 6u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 22u);
    at_step_10ms(&s); /* settles at 22 */
    assert(s.best_swr == 22u);

    s.rev_cal = rev_for_swr10(128u, 20u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.best_swr == 20u);

    s.rev_cal = rev_for_swr10(128u, 24u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert((s.persisted_flags & 0x80u) == 0x80u); /* flipped to reverse */
    assert(s.fine_phase == AT_PHASE_PULSE);

    /* First reverse step lands at 23 (improving from 24 toward 20): MUST stay reversed! */
    s.rev_cal = rev_for_swr10(128u, 23u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert((s.persisted_flags & 0x80u) == 0x80u); /* did NOT flip away! */
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.complete_calls == 0u);

    /* Second reverse step reaches 20 -> completes cleanly right in the dip! */
    s.rev_cal = rev_for_swr10(128u, 20u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.complete_calls == 1u);
    assert(s.seq_state == 8u);

    /* Zero-movement dead-band backlash: 22 -> 20 -> 24 (flip) -> 24 (unchanged!) -> 20.
     * Must retry in reverse (bounded by AT_MAX_REV_STEPS) instead of stopping at 24! */
    init_state(&s);
    s.target_idx = 3u; /* MIN */
    s.seq_state = 6u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 22u);
    at_step_10ms(&s);
    s.rev_cal = rev_for_swr10(128u, 20u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    s.rev_cal = rev_for_swr10(128u, 24u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert((s.persisted_flags & 0x80u) == 0x80u);

    /* Unchanged reading 24 after backlash-absorbed reverse pulse: MUST retry in reverse */
    s.rev_cal = rev_for_swr10(128u, 24u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert((s.persisted_flags & 0x80u) == 0x80u);
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.complete_calls == 0u);

    /* Next reverse step clears backlash and lands at 20 -> completes! */
    s.rev_cal = rev_for_swr10(128u, 20u);
    for (i = 0u; i < AT_PULSE_LOW_BAND_TICKS + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(&s);
    }
    assert(s.complete_calls == 1u);
    assert(s.seq_state == 8u);
}

static void test_preset_gate_and_failed_settle(void)
{
    struct at_sim_state s;
    init_state(&s);
    assert(!at_f_chord(&s, 0));
    assert(!at_f_chord(&s, 1));
    assert(!s.preset_writes && !s.toast_ticks && !s.target_idx);
    assert(at_f_chord(&s, 0x82));
    assert(s.preset_writes == 1 && s.toast_ticks && s.target_idx == 1);

    for (unsigned i = 0; i < 3; ++i) {
        init_state(&s);
        s.seq_state = 6;
        if (i == 0) {
            s.best_swr = 23;
            s.step_count = AT_MAX_FINE_STEPS;
            s.rev_cal = 64; /* 3.0:1 */
        } else {
            s.fwd_raw = 9;
            s.fine_phase = i == 1 ? AT_PHASE_SETTLE : AT_PHASE_FINAL_SETTLE;
        }
        at_step_10ms(&s);
        assert(s.seq_state == 8 && s.abort_calls == 1);
        assert(!s.complete_calls && !s.save_freq_calls);
    }
}

static void test_finish_requires_current_match(void)
{
    /* Settled samples with a stale valid bit from the previous frequency. */
    static const struct {
        uint8_t preset, phase, best, rev_flags, prev, fwd, rev, success;
    } cases[] = {
        {0, AT_PHASE_FINAL_SETTLE, 14, 3, 16, 128, 26, 0}, /* just over 1.5 */
        {0, AT_PHASE_FINAL_SETTLE, 14, 3, 16, 125, 25, 1}, /* exactly 1.5 */
        {3, AT_PHASE_FINAL_SETTLE, 12, 3, 14, 128, 22, 0}, /* failed nudge */
        {3, AT_PHASE_FINAL_SETTLE, 12, 3, 14, 128, 16, 1}, /* within 0.1 */
        {3, AT_PHASE_FINAL_SETTLE, 12, 3, 14, 9, 0, 0},
        {5, AT_PHASE_FINAL_SETTLE, 12, 3, 14, 128, 0, 0}, /* invalid preset */
        {3, AT_PHASE_FINAL_SETTLE, 99, 3, 14, 128, 0, 0}, /* no baseline */
        {3, AT_PHASE_FINAL_SETTLE, 23, 3, 24, 128, 51, 0}, /* over 2.3 */
        {3, AT_PHASE_FINAL_SETTLE, 22, 3, 24, 128, 50, 1},
        {3, AT_PHASE_SETTLE, 13, 1, 17, 128, 51, 0}, /* missed first reverse */
        {3, AT_PHASE_SETTLE, 13, 13, 30, 128, 64, 0}, /* reverse exhausted */
        {0, AT_PHASE_SETTLE, 20, 13, 23, 128, 32, 0}, /* better, not matched */
        {3, AT_PHASE_SETTLE, 13, 13, 99, 128, 128, 0}, /* saturated */
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        struct at_sim_state s;
        init_state(&s);
        s.seq_state = 6;
        s.active_flags = 0x30;
        s.persisted_flags = 0x40;
        s.target_idx = cases[i].preset;
        s.fine_phase = cases[i].phase;
        s.fine_timer = 2;
        s.best_swr = cases[i].best;
        s.rev_flags = cases[i].rev_flags;
        s.flat_cnt = cases[i].prev;
        at_step_10ms(&s);
        assert(!s.save_freq_calls && !s.complete_calls && !s.abort_calls);
        s.fwd_raw = cases[i].fwd;
        s.rev_cal = cases[i].rev;
        at_step_10ms(&s);
        assert(s.seq_state == 8 && s.motor_stop_voltage_calls == 1);
        assert(!(s.active_flags & 0x30));
        assert(s.complete_calls == cases[i].success);
        assert(s.save_freq_calls == cases[i].success);
        assert(s.abort_calls == !cases[i].success);
        assert(!!(s.persisted_flags & 0x40) == cases[i].success);
    }
}

static void test_safety_and_delegation(void)
{
    struct at_sim_state s;

    /* Manual UP/DOWN (States 9..15) and States 0..3/5/7/8 delegate untouched */
    init_state(&s);
    s.seq_state = 9u;
    at_step_10ms(&s);
    assert(s.stock_step_calls == 1u);

    /* PLL unlock during State 4 or 6 aborts immediately */
    init_state(&s);
    s.seq_state = 6u;
    s.swr_display_flags = 0x40u;
    at_step_10ms(&s);
    assert(s.abort_calls == 1u);
    assert(s.seq_state == 8u);

    /* TX drop during State 4 aborts immediately */
    init_state(&s);
    s.seq_state = 4u;
    s.tx_rx_seq_state = 0u;
    at_step_10ms(&s);
    assert(s.abort_calls == 1u);
    assert(s.seq_state == 8u);
}

int main(void)
{
    test_swr_math();
    test_coarse_capture_and_timeout_cap();
    test_fine_tune_target_stop_and_min_dip_stepback();
    test_preset_gate_and_failed_settle();
    test_finish_requires_current_match();
    test_safety_and_delegation();
    puts("atas-tune host behavioral tests passed");
    return 0;
}
