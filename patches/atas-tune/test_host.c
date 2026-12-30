#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "atas_tune.h"

static uint8_t rev_for_swr10(uint8_t fwd, uint8_t swr10)
{
    if (swr10 <= 10u) {
        return 0u;
    }
    /* Pick a sample whose ceiling is <= swr10. */
    uint8_t r = (uint8_t)(((uint32_t)fwd * (swr10 - 10u)) / (swr10 + 10u));
    while (r > 0u && swr_corrected(fwd, r).ceiling > swr10) {
        r--;
    }
    return r;
}

static void init_state(struct at_sim_state *s)
{
    memset(s, 0, sizeof(*s));
    at_reset_fine(s);
    s->target_idx = AT_DEFAULT_PRESET;
    s->target_freq_hz = 7100000u;
    s->last_tuned_freq_hz = 14200000u;
    s->tx_rx_seq_state = 3u;
    s->fwd_raw = 128u;
}

static void run_pulse_and_settle(struct at_sim_state *s, uint8_t pulse_ticks,
                                 uint8_t fwd, uint8_t rev)
{
    s->fwd_raw = fwd;
    s->rev_cal = rev;
    for (unsigned i = 0u; i < (unsigned)pulse_ticks + AT_SETTLE_TICKS; ++i) {
        at_step_10ms(s);
    }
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

static void test_fram_decode_and_legacy_migration(void)
{
    /* Erased or corrupt FRAM defaults to preset 1 (<=1.5) */
    assert(at_decode_fram_preset(0xffu, 0xffu) == AT_PRESET_1_5);
    assert(at_decode_fram_preset(0x00u, 0u) == AT_PRESET_1_5);
    assert(at_decode_fram_preset(AT_FRAM_MAGIC, 5u) == AT_PRESET_1_5);
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 5u) == AT_PRESET_1_5);

    /* Native 0xA8 monotonic presets */
    for (uint8_t idx = 0u; idx < AT_PRESET_COUNT; ++idx) {
        assert(at_decode_fram_preset(AT_FRAM_MAGIC, idx) == idx);
    }

    /* Legacy 0xA7 migration: old (<=1.5, <=1.8, <=2.0, MIN DIP, <=1.3) ->
     * new (<=1.3, <=1.5, <=1.8, <=2.0, MIN DIP) */
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 0u) == AT_PRESET_1_5);
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 1u) == AT_PRESET_1_8);
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 2u) == AT_PRESET_2_0);
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 3u) == AT_PRESET_MIN_DIP);
    assert(at_decode_fram_preset(AT_FRAM_LEGACY_MAGIC, 4u) == AT_PRESET_1_3);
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

    /* Verify direction flip on timeout expiry, then hard abort on second expiry */
    init_state(&s);
    s.seq_state = 4u;
    s.persisted_flags = 0x40u;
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
    assert((s.persisted_flags & 0x40u) == 0u);
    assert(s.seq_state == 8u);
}

static void test_adaptive_pulse_widths_and_stiction(void)
{
    struct at_sim_state s;

    /* 40 m (< 10 MHz): > 2.2:1 uses 60 ms approach; <= 2.2:1 uses 40 ms fine */
    init_state(&s);
    s.target_idx = AT_PRESET_1_5;
    s.target_freq_hz = 7100000u;
    s.seq_state = 6u;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 27u);
    at_step_10ms(&s);
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_APPROACH_LOW_BAND_TICKS);

    /* 2 pulses of motor stiction (flat 2.7:1) must continue stepping forward */
    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 27u));
    assert(s.seq_state == 6u && s.fine_phase == AT_PHASE_PULSE);
    assert((s.rev_flags & 1u) == 0u);
    assert(s.fine_timer == AT_APPROACH_LOW_BAND_TICKS);

    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 27u));
    assert(s.seq_state == 6u && s.fine_phase == AT_PHASE_PULSE);
    assert((s.rev_flags & 1u) == 0u);

    /* Stiction breaks -> drops to 2.0:1 -> switches to 40 ms fine pulse */
    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 20u));
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_PULSE_LOW_BAND_TICKS);

    /* Reaches <= 1.5:1 -> completes */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 15u));
    assert(s.complete_calls == 1u && s.seq_state == 8u);

    /* 20 m (>= 10 MHz): > 2.2:1 uses 80 ms approach; <= 2.2:1 uses 50 ms fine */
    init_state(&s);
    s.target_idx = AT_PRESET_1_5;
    s.target_freq_hz = 14200000u;
    s.seq_state = 6u;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 26u);
    at_step_10ms(&s);
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_APPROACH_HIGH_BAND_TICKS);

    run_pulse_and_settle(&s, AT_APPROACH_HIGH_BAND_TICKS, 128u, rev_for_swr10(128u, 19u));
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_PULSE_HIGH_BAND_TICKS);
}

static void test_5w_adc_jitter_immunity(void)
{
    /* At ~5-10 W (fwd ≈ 60), ±1 LSB ADC jitter causes ±0.1-0.2 SWR flicker.
     * Forward walk at 2.7:1, 2.2:1, and 1.6:1 must NOT falsely reverse or abort. */
    static const struct {
        uint8_t base_fwd;
        uint8_t base_rev;
    } points[] = {
        {60u, 27u}, /* ~2.7:1: (61,26)->25, (60,27)->27, (59,28)->29 */
        {60u, 22u}, /* ~2.2:1: (61,21)->21, (60,22)->22, (59,23)->23 */
        {60u, 14u}, /* ~1.6:1: (61,13)->16, (60,14)->17, (59,15)->17 */
    };

    for (size_t p = 0; p < sizeof(points) / sizeof(points[0]); ++p) {
        struct at_sim_state s;
        init_state(&s);
        s.target_idx = AT_PRESET_1_3; /* keep walking through all three points */
        s.seq_state = 6u;
        s.fine_timer = AT_SETTLE_TICKS;
        s.persisted_flags = 0x40u;

        /* Alternate -1 LSB / +1 LSB across 10 ms ticks for 6 consecutive pulses */
        for (unsigned step = 0u; step < 6u; ++step) {
            for (unsigned t = 0u; t < 20u && s.seq_state == 6u; ++t) {
                int8_t d = ((t + step) & 1u) ? 1 : -1;
                s.fwd_raw = (uint8_t)(points[p].base_fwd + d);
                s.rev_cal = (uint8_t)(points[p].base_rev - d);
                at_step_10ms(&s);
                if (s.fine_phase == AT_PHASE_PULSE && s.fine_timer == 1u) {
                    /* Finish pulse and start next settle */
                }
            }
            assert(s.seq_state == 6u);
            assert((s.rev_flags & 1u) == 0u);
            assert((s.persisted_flags & 0x80u) == 0u);
            assert(s.abort_calls == 0u && s.soft_fail_calls == 0u);
        }

        /* Also test step-level +0.1/+0.2 single-sample jitter spike at this point */
        init_state(&s);
        s.target_idx = AT_PRESET_1_3;
        s.seq_state = 6u;
        s.fine_timer = AT_SETTLE_TICKS;
        s.fwd_raw = points[p].base_fwd;
        s.rev_cal = points[p].base_rev;
        for (unsigned i = 0u; i < AT_SETTLE_TICKS; ++i) at_step_10ms(&s);
        uint8_t pulse = s.fine_timer;
        /* Single worse spike (+1 LSB rev, -1 LSB fwd) */
        run_pulse_and_settle(&s, pulse, (uint8_t)(points[p].base_fwd - 1u),
                             (uint8_t)(points[p].base_rev + 1u));
        assert(s.seq_state == 6u);
        assert((s.rev_flags & 1u) == 0u);
        assert((s.persisted_flags & 0x80u) == 0u);
        /* Next sample returns to baseline -> worse_cnt resets */
        pulse = s.fine_timer;
        run_pulse_and_settle(&s, pulse, points[p].base_fwd, points[p].base_rev);
        assert(s.seq_state == 6u && (s.rev_flags & 1u) == 0u);
        assert((s.flat_cnt & 0xf0u) == 0u);
    }
}

static void test_reverse_equal_unmet_and_upslope_recovery(void)
{
    struct at_sim_state s;

    /* Reversed walk returning to best_swr=27 when target is <=1.5 must NOT abort;
     * it must continue stepping in reverse into the real dip (27 -> 23 -> 19 -> 15). */
    init_state(&s);
    s.target_idx = AT_PRESET_1_5;
    s.persisted_flags = 0x40u;
    s.seq_state = 6u;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 27u);
    at_step_10ms(&s); /* best=27, approach pulse (6) */
    /* On > 2.0:1 skirt, require 2 consecutive worsening samples before reversing */
    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 30u));
    assert((s.rev_flags & 1u) == 0u);
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 30u));
    assert((s.rev_flags & 1u) == 1u);
    assert((s.persisted_flags & 0x80u) == 0x80u);

    /* Reverse step lands back on 27 (== best_swr, target 15 still unmet!) */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 27u));
    assert(s.seq_state == 6u && s.abort_calls == 0u && s.soft_fail_calls == 0u);
    assert((s.rev_flags & 1u) == 1u);

    /* Continues down through 23 -> 19 -> 15 -> completes! */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 23u));
    assert(s.seq_state == 6u && s.best_swr == 23u);
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 19u));
    assert(s.seq_state == 6u && s.best_swr == 19u);
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 15u));
    assert(s.complete_calls == 1u && s.seq_state == 8u);

    /* False-reversal up-slope recovery: if first reverse step climbs up-slope (30 -> 33)
     * while target is unmet, recover back to forward walk once (re_searched=1) and converge. */
    init_state(&s);
    s.target_idx = AT_PRESET_1_5;
    s.persisted_flags = 0x40u;
    s.seq_state = 6u;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 27u);
    at_step_10ms(&s);
    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 30u));
    assert((s.rev_flags & 1u) == 0u);
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 30u));
    assert((s.rev_flags & 1u) == 1u && (s.persisted_flags & 0x80u) == 0x80u);

    /* First reverse step climbs to 33 -> recovers back to forward walk! */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 33u));
    assert(s.seq_state == 6u);
    assert((s.rev_flags & 1u) == 0u);
    assert((s.rev_flags & 4u) == 4u); /* re_searched latched */
    assert((s.persisted_flags & 0x80u) == 0u); /* direction restored! */
    assert(s.best_swr == 33u);

    /* Walks cleanly down 25 -> 18 -> 15 -> completes! */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 25u));
    run_pulse_and_settle(&s, AT_APPROACH_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 18u));
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 15u));
    assert(s.complete_calls == 1u && s.seq_state == 8u);
}

static void test_fine_tune_target_stop_and_min_dip_stepback(void)
{
    struct at_sim_state s;
    unsigned i;

    /* Preset 1 (<= 1.5:1): stops immediately once settled SWR <= 1.5:1 */
    init_state(&s);
    s.target_idx = AT_PRESET_1_5;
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

    /* Preset 4 (MIN DIP): 2.2 -> 1.2 -> rises to 1.5 -> reverse backlash (1.5, 1.4) -> 1.2 */
    init_state(&s);
    s.target_idx = AT_PRESET_MIN_DIP;
    s.seq_state = 6u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = 1u;
    s.rev_cal = rev_for_swr10(128u, 22u);
    at_step_10ms(&s);
    assert(s.fine_phase == AT_PHASE_PULSE);
    assert(s.fine_timer == AT_PULSE_LOW_BAND_TICKS);

    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 12u));
    assert(s.best_swr == 12u && s.fine_phase == AT_PHASE_PULSE);

    /* Overshoot to 1.5:1 (+3 >= +2) -> reverses immediately */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 15u));
    assert((s.persisted_flags & 0x80u) == 0x80u);
    assert((s.rev_flags & 1u) == 1u);

    /* 2 deadband/backlash pulses (unchanged 1.5, then partial 1.4) stay reversed */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 15u));
    assert((s.persisted_flags & 0x80u) == 0x80u && s.complete_calls == 0u);
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 14u));
    assert((s.persisted_flags & 0x80u) == 0x80u && s.complete_calls == 0u);

    /* Lands back at 1.2:1 -> completes cleanly */
    run_pulse_and_settle(&s, AT_PULSE_LOW_BAND_TICKS, 128u, rev_for_swr10(128u, 12u));
    assert(s.complete_calls == 1u && s.seq_state == 8u);
}

/* Closed-loop physical ATAS-120A valley simulation (20 m & 40 m, stiction + 5 W jitter). */
static uint8_t sim_valley_swr10(int32_t pos_um, int32_t target_um,
                                uint32_t halfwidth_um, uint8_t min_swr10)
{
    int64_t diff = (int64_t)pos_um - (int64_t)target_um;
    uint64_t adiff = (uint64_t)(diff < 0 ? -diff : diff);
    if (adiff > (uint64_t)halfwidth_um * 10u) {
        return 99u;
    }
    uint64_t add = (10u * adiff * adiff) / ((uint64_t)halfwidth_um * (uint64_t)halfwidth_um);
    uint64_t v = (uint64_t)min_swr10 + add;
    return (uint8_t)(v > 99u ? 99u : v);
}

static void test_closed_loop_40m_and_20m_dips_with_stiction_and_jitter(void)
{
    static const struct {
        uint32_t freq_hz;
        uint32_t halfwidth_um;
        int32_t start_offset_um;
        uint8_t min_swr10;
        uint8_t preset;
        uint8_t max_expected_swr10;
        uint8_t expect_success;
    } scenarios[] = {
        /* 40 m narrow dip (600 um halfwidth) across all 5 presets */
        {7100000u, 600u, 1200, 12u, AT_PRESET_1_3, 13u, 1u},
        {7100000u, 600u, 1200, 12u, AT_PRESET_1_5, 15u, 1u},
        {7100000u, 600u, 1200, 12u, AT_PRESET_1_8, 18u, 1u},
        {7100000u, 600u, 1200, 12u, AT_PRESET_2_0, 20u, 1u},
        {7100000u, 600u, 1200, 12u, AT_PRESET_MIN_DIP, 13u, 1u},
        /* 40 m marginal 2.2:1 antenna in MIN DIP */
        {7100000u, 600u, 900, 22u, AT_PRESET_MIN_DIP, 23u, 1u},
        /* 20 m broader dip (3500 um halfwidth) across all 5 presets */
        {14200000u, 3500u, 6000, 12u, AT_PRESET_1_3, 13u, 1u},
        {14200000u, 3500u, 6000, 12u, AT_PRESET_1_5, 15u, 1u},
        {14200000u, 3500u, 6000, 12u, AT_PRESET_1_8, 18u, 1u},
        {14200000u, 3500u, 6000, 12u, AT_PRESET_2_0, 20u, 1u},
        {14200000u, 3500u, 6000, 12u, AT_PRESET_MIN_DIP, 13u, 1u},
        /* Unachievable <=1.3 on 1.7:1 antenna -> soft-fail preserving bit 6 */
        {7100000u, 600u, 1200, 17u, AT_PRESET_1_3, 99u, 0u},
    };

    for (size_t c = 0; c < sizeof(scenarios) / sizeof(scenarios[0]); ++c) {
        struct at_sim_state s;
        init_state(&s);
        s.target_idx = scenarios[c].preset;
        s.target_freq_hz = scenarios[c].freq_hz;
        s.seq_state = 4u;
        s.delay_timer = 4500u;
        s.persisted_flags = 0x40u; /* bit 6 initially valid, bit 7 = 0 */

        int32_t pos = scenarios[c].start_offset_um;
        int32_t vel_um_per_10ms = 0;
        uint8_t last_dir_bit = 0u;
        uint8_t deadband_ticks = 0u;
        uint8_t motor_on = 1u; /* State 4 starts with motor running */
        uint32_t prev_starts = 0u;
        uint32_t prev_stops = 0u;

        for (unsigned tick = 0u; tick < 3000u && s.seq_state != 8u; ++tick) {
            uint8_t dir_bit = (s.persisted_flags & 0x80u) ? 1u : 0u;
            if (motor_on) {
                if (dir_bit != last_dir_bit) {
                    last_dir_bit = dir_bit;
                    deadband_ticks = 5u; /* 50 ms backlash deadband on reversal */
                }
                if (deadband_ticks > 0u) {
                    deadband_ticks--;
                } else {
                    int32_t target_v = dir_bit ? 130 : -130;
                    if (vel_um_per_10ms < target_v) vel_um_per_10ms += 30;
                    if (vel_um_per_10ms > target_v) vel_um_per_10ms -= 30;
                }
            } else {
                if (vel_um_per_10ms > 0) {
                    vel_um_per_10ms = (vel_um_per_10ms > 30) ? (vel_um_per_10ms - 30) : 0;
                } else if (vel_um_per_10ms < 0) {
                    vel_um_per_10ms = (vel_um_per_10ms < -30) ? (vel_um_per_10ms + 30) : 0;
                }
            }
            pos += vel_um_per_10ms;

            uint8_t true_swr = sim_valley_swr10(pos, 0, scenarios[c].halfwidth_um,
                                                scenarios[c].min_swr10);
            /* Simulate ~7 W ADC reading with ±1 LSB jitter when in State 6 */
            uint8_t fwd = 64u;
            uint8_t rev = rev_for_swr10(fwd, true_swr);
            if (s.seq_state == 6u && rev > 0u && rev < fwd - 2u) {
                int8_t j = (tick & 1u) ? 1 : -1;
                if (j > 0 && (tick % 3u == 0u)) rev++;
                else if (j < 0 && (tick % 3u == 1u) && rev > 0u) rev--;
            }
            s.fwd_raw = fwd;
            s.rev_cal = rev;

            at_step_10ms(&s);
            if (s.motor_start_calls != prev_starts) {
                motor_on = 1u;
                prev_starts = s.motor_start_calls;
            }
            if (s.motor_stop_voltage_calls != prev_stops) {
                motor_on = 0u;
                prev_stops = s.motor_stop_voltage_calls;
            }
        }

        assert(s.seq_state == 8u);
        uint8_t final_swr = sim_valley_swr10(pos, 0, scenarios[c].halfwidth_um,
                                             scenarios[c].min_swr10);
        if (scenarios[c].expect_success) {
            assert(s.complete_calls == 1u);
            assert(s.abort_calls == 0u && s.soft_fail_calls == 0u);
            assert((s.persisted_flags & 0x40u) == 0x40u);
            assert(final_swr <= scenarios[c].max_expected_swr10);
        } else {
            assert(s.complete_calls == 0u);
            assert(s.soft_fail_calls == 1u && s.abort_calls == 0u);
            assert(s.error_beep_calls == 1u);
            assert(s.save_freq_calls == 1u);
            /* Position marker invalidated so neither previous nor target freq short-circuits */
            assert(s.last_tuned_freq_hz == (scenarios[c].freq_hz ^ 1u));
            /* Crucial: bit 6 preserved and pre-State-6 direction bit 7 restored! */
            assert((s.persisted_flags & 0x40u) == 0x40u);
            assert((s.persisted_flags & 0x80u) == 0x00u);
        }
    }
}

static void test_failed_settle_and_bit6_hygiene(void)
{
    struct at_sim_state s;

    /* Case 0: step budget exhaustion with valid RF -> soft-fail preserves bit 6,
     * restores bit 7, and invalidates last_tuned_freq_hz with target_freq_hz ^ 1 */
    init_state(&s);
    s.seq_state = 6u;
    s.persisted_flags = 0x40u | 0x80u; /* bit 6=1, original bit 7=0 -> flipped to 1 */
    s.rev_flags = 0x03u; /* in_rev + dir_flipped */
    s.best_swr = 23u;
    s.step_count = AT_MAX_FINE_STEPS;
    s.rev_cal = 64u; /* 3.0:1 */
    at_step_10ms(&s);
    assert(s.seq_state == 8u);
    assert(s.soft_fail_calls == 1u && s.abort_calls == 0u);
    assert(s.error_beep_calls == 1u);
    assert(!s.complete_calls && s.save_freq_calls == 1u);
    assert(s.last_tuned_freq_hz == (s.target_freq_hz ^ 1u));
    assert((s.persisted_flags & 0x40u) == 0x40u); /* bit 6 preserved! */
    assert((s.persisted_flags & 0x80u) == 0x00u); /* bit 7 restored! */

    /* Case 0b: soft-fail with bit 6 == 0 (cold-start) does NOT save any frequency */
    init_state(&s);
    s.seq_state = 6u;
    s.persisted_flags = 0x00u;
    s.best_swr = 23u;
    s.step_count = AT_MAX_FINE_STEPS;
    s.rev_cal = 64u;
    at_step_10ms(&s);
    assert(s.seq_state == 8u && s.soft_fail_calls == 1u && s.save_freq_calls == 0u);
    assert((s.persisted_flags & 0x40u) == 0u);
    assert(s.last_tuned_freq_hz == 14200000u);

    /* Case 1 & 2: low forward power on settle or final settle -> hard abort clears bit 6 */
    for (unsigned i = 1u; i <= 2u; ++i) {
        init_state(&s);
        s.seq_state = 6u;
        s.persisted_flags = 0x40u | 0x80u;
        s.rev_flags = 0x02u; /* dir_flipped */
        s.fwd_raw = 9u;
        s.fine_phase = (i == 1u) ? AT_PHASE_SETTLE : AT_PHASE_FINAL_SETTLE;
        at_step_10ms(&s);
        assert(s.seq_state == 8u && s.abort_calls == 1u && s.soft_fail_calls == 0u);
        assert(!s.complete_calls && !s.save_freq_calls);
        assert((s.persisted_flags & 0x40u) == 0u); /* bit 6 cleared on true RF fault */
        assert((s.persisted_flags & 0x80u) == 0u); /* bit 7 restored */
    }

    /* Case 3: low forward power on penultimate settle tick -> hard abort */
    init_state(&s);
    s.seq_state = 6u;
    s.persisted_flags = 0x40u;
    s.fine_phase = AT_PHASE_SETTLE;
    s.fine_timer = 2u;
    s.fwd_raw = 9u;
    at_step_10ms(&s); /* timer 2->1 captures 0xff in sample_prev */
    assert(s.seq_state == 6u && s.sample_prev == UINT8_MAX);
    s.fwd_raw = 128u;
    s.rev_cal = 0u;
    at_step_10ms(&s); /* timer 1->0 rejects 0xff sample_prev */
    assert(s.seq_state == 8u && s.abort_calls == 1u);
    assert((s.persisted_flags & 0x40u) == 0u);
}

static void test_finish_requires_current_match(void)
{
    /* Settled samples with a prior valid bit (0x40):
     * - success=1: commits match, sets bit 6, saves freq.
     * - hard_abort=1 (low power / invalid preset): hard-aborts, clears bit 6.
     * - success=0, hard_abort=0 (SWR unmet with valid RF): soft-fails, preserves bit 6. */
    static const struct {
        uint8_t preset, phase, best, rev_flags, prev, fwd, rev, success, hard_abort;
    } cases[] = {
        {AT_PRESET_1_5, AT_PHASE_FINAL_SETTLE, 14, 0x09, 16, 128, 26, 0, 0}, /* just over 1.5 */
        {AT_PRESET_1_5, AT_PHASE_FINAL_SETTLE, 14, 0x09, 16, 125, 25, 1, 0}, /* exactly 1.5 */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 12, 0x09, 14, 128, 22, 0, 0}, /* failed nudge */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 12, 0x09, 14, 128, 16, 1, 0}, /* within 0.1 */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 12, 0x09, 14, 9, 0, 0, 1}, /* low power */
        {5, AT_PHASE_FINAL_SETTLE, 12, 0x09, 14, 128, 0, 0, 1}, /* invalid preset */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 99, 0x09, 14, 128, 0, 0, 0}, /* no baseline */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 23, 0x09, 24, 128, 51, 0, 0}, /* over 2.3 */
        {AT_PRESET_MIN_DIP, AT_PHASE_FINAL_SETTLE, 22, 0x09, 24, 128, 50, 1, 0},
        {AT_PRESET_MIN_DIP, AT_PHASE_SETTLE, 13, 0x01, 17, 128, 51, 0, 0}, /* missed first reverse */
        {AT_PRESET_MIN_DIP, AT_PHASE_SETTLE, 13, 0x51, 30, 128, 64, 0, 0}, /* reverse exhausted (10) */
        {AT_PRESET_1_5, AT_PHASE_SETTLE, 20, 0x51, 23, 128, 32, 0, 0}, /* better, not matched */
        {AT_PRESET_MIN_DIP, AT_PHASE_SETTLE, 13, 0x51, 99, 128, 128, 0, 0}, /* saturated */
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        struct at_sim_state s;
        init_state(&s);
        s.seq_state = 6u;
        s.active_flags = 0x30u;
        s.persisted_flags = 0x40u;
        s.target_idx = cases[i].preset;
        s.fine_phase = cases[i].phase;
        s.fine_timer = (cases[i].phase == AT_PHASE_FINAL_SETTLE) ? 2u : 1u;
        s.best_swr = cases[i].best;
        s.rev_flags = cases[i].rev_flags;
        s.flat_cnt = cases[i].prev;
        if (cases[i].phase == AT_PHASE_FINAL_SETTLE) {
            at_step_10ms(&s);
            assert(!s.save_freq_calls && !s.complete_calls && !s.abort_calls && !s.soft_fail_calls);
        }
        s.fwd_raw = cases[i].fwd;
        s.rev_cal = cases[i].rev;
        at_step_10ms(&s);
        assert(s.seq_state == 8u && s.motor_stop_voltage_calls == 1u);
        assert(!(s.active_flags & 0x30u));
        assert(s.complete_calls == cases[i].success);
        assert(s.save_freq_calls == (uint32_t)(!cases[i].hard_abort));
        assert(s.last_tuned_freq_hz ==
               (cases[i].success ? s.target_freq_hz
                                 : (cases[i].hard_abort ? 14200000u : (s.target_freq_hz ^ 1u))));
        assert(s.abort_calls == cases[i].hard_abort);
        assert(s.soft_fail_calls == (uint32_t)(!cases[i].success && !cases[i].hard_abort));
        assert(!!(s.persisted_flags & 0x40u) == !cases[i].hard_abort);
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

    /* PLL unlock during State 4 or 6 aborts immediately & clears bit 6 */
    init_state(&s);
    s.seq_state = 6u;
    s.persisted_flags = 0x40u;
    s.swr_display_flags = 0x40u;
    at_step_10ms(&s);
    assert(s.abort_calls == 1u);
    assert((s.persisted_flags & 0x40u) == 0u);
    assert(s.seq_state == 8u);

    /* TX drop during State 4 aborts immediately & clears bit 6 */
    init_state(&s);
    s.seq_state = 4u;
    s.persisted_flags = 0x40u;
    s.tx_rx_seq_state = 0u;
    at_step_10ms(&s);
    assert(s.abort_calls == 1u);
    assert((s.persisted_flags & 0x40u) == 0u);
    assert(s.seq_state == 8u);
}

int main(void)
{
    test_swr_math();
    test_fram_decode_and_legacy_migration();
    test_coarse_capture_and_timeout_cap();
    test_adaptive_pulse_widths_and_stiction();
    test_5w_adc_jitter_immunity();
    test_reverse_equal_unmet_and_upslope_recovery();
    test_fine_tune_target_stop_and_min_dip_stepback();
    test_closed_loop_40m_and_20m_dips_with_stiction_and_jitter();
    test_failed_settle_and_bit6_hygiene();
    test_finish_requires_current_match();
    test_safety_and_delegation();
    puts("atas-tune host behavioral tests passed");
    return 0;
}
