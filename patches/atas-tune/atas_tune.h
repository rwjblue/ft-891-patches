/*
 * Clean-room C99 behavioral reference model for patches/atas-tune.
 * Mirrors entry.s state transitions and arithmetic in strict 1:1 lockstep.
 */
#ifndef FT891_ATAS_TUNE_H
#define FT891_ATAS_TUNE_H

#include <stdint.h>
#include "include/swr_math.h"

#define AT_FRAM_MAGIC 0xA8u
#define AT_FRAM_LEGACY_MAGIC 0xA7u
#define AT_PRESET_COUNT 5u
#define AT_DEFAULT_PRESET 1u /* <= 1.5:1 */
#define AT_COARSE_CAPTURE_SWR10 28u /* < 28 => <= 2.7:1 */
#define AT_COARSE_TIMEOUT_TICKS 4500u /* 45 s per direction */
#define AT_SETTLE_TICKS 10u /* 100 ms coast-down + bias-T + ADC settle */
#define AT_APPROACH_SWR10 22u /* > 2.2:1 uses approach pulse in forward walk */
#define AT_APPROACH_LOW_BAND_TICKS 6u /* 60 ms approach on < 10 MHz */
#define AT_APPROACH_HIGH_BAND_TICKS 8u /* 80 ms approach on >= 10 MHz */
#define AT_PULSE_LOW_BAND_TICKS 4u /* 40 ms fine pulse on < 10 MHz */
#define AT_PULSE_HIGH_BAND_TICKS 5u /* 50 ms fine pulse on >= 10 MHz */
#define AT_FINAL_NUDGE_TICKS 3u /* 30 ms final micro-nudge */
#define AT_MAX_FINE_STEPS 60u
#define AT_MAX_REV_STEPS 10u
#define AT_SKIRT_HYST_SWR10 20u
#define AT_MIN_DIP_MAX_SWR10 23u

enum at_fine_phase {
    AT_PHASE_SETTLE = 0,
    AT_PHASE_PULSE = 1,
    AT_PHASE_FINAL_PULSE = 2,
    AT_PHASE_FINAL_SETTLE = 3,
};

enum at_preset_index {
    AT_PRESET_1_3 = 0,
    AT_PRESET_1_5 = 1,
    AT_PRESET_1_8 = 2,
    AT_PRESET_2_0 = 3,
    AT_PRESET_MIN_DIP = 4,
};

static const uint8_t AT_TARGET_SWR10[AT_PRESET_COUNT] = {
    13u, /* 0: <= 1.3:1 */
    15u, /* 1: <= 1.5:1 (default) */
    18u, /* 2: <= 1.8:1 */
    20u, /* 3: <= 2.0:1 */
    0u,  /* 4: MIN dip-seek with soft-landing */
};

static inline uint8_t at_decode_fram_preset(uint8_t magic, uint8_t val)
{
    if (val >= AT_PRESET_COUNT) {
        return AT_DEFAULT_PRESET;
    }
    if (magic == AT_FRAM_MAGIC) {
        return val;
    }
    if (magic == AT_FRAM_LEGACY_MAGIC) {
        uint8_t migrated = (uint8_t)(val + 1u);
        return (migrated < AT_PRESET_COUNT) ? migrated : 0u;
    }
    return AT_DEFAULT_PRESET;
}

static inline uint8_t at_calc_swr10(uint8_t fwd, uint8_t rev)
{
    return swr_corrected(fwd, rev).floor;
}

struct at_sim_state {
    uint8_t target_idx;
    uint8_t sample_prev;
    uint8_t fine_phase;
    uint8_t fine_timer;
    uint8_t best_swr;
    uint8_t step_count;
    uint8_t rev_flags; /* bit0=in_rev, bit1=dir_flipped, bit2=re_searched, bits7..3=rev_steps */
    uint8_t flat_cnt;  /* fwd: low4=flat high4=worse; rev: rev_prev */

    /* Stock MAIN RAM / registers modeled */
    uint8_t seq_state;
    uint16_t delay_timer;
    uint32_t target_freq_hz;
    uint32_t last_tuned_freq_hz;
    uint8_t active_flags;
    uint8_t persisted_flags;
    uint8_t swr_display_flags;
    uint8_t tx_rx_seq_state;
    uint8_t fwd_raw;
    uint8_t rev_cal;

    /* Observable side effects */
    uint32_t motor_start_calls;
    uint32_t motor_stop_voltage_calls;
    uint32_t stock_step_calls;
    uint32_t save_freq_calls;
    uint32_t complete_calls;
    uint32_t abort_calls;
    uint32_t soft_fail_calls;
    uint32_t error_beep_calls;
    uint32_t fram_save_17c_calls;
};

static inline void at_reset_fine(struct at_sim_state *s)
{
    s->sample_prev = 0u;
    s->fine_phase = AT_PHASE_SETTLE;
    s->fine_timer = 0u;
    s->best_swr = 99u;
    s->step_count = 0u;
    s->rev_flags = 0u;
    s->flat_cnt = 0u;
}

static inline void at_restore_dir(struct at_sim_state *s)
{
    if ((s->rev_flags & 0x02u) != 0u) {
        s->persisted_flags ^= 0x80u;
    }
}

static inline void at_exit_state8(struct at_sim_state *s)
{
    s->fram_save_17c_calls++;
    s->motor_stop_voltage_calls++;
    s->active_flags &= 0xcfu;
    s->seq_state = 8u;
    s->delay_timer = 100u;
    at_reset_fine(s);
}

static inline void at_abort_err(struct at_sim_state *s)
{
    at_restore_dir(s);
    s->abort_calls++;
    s->error_beep_calls++;
    s->persisted_flags &= 0xbfu;
    at_exit_state8(s);
}

static inline void at_soft_fail(struct at_sim_state *s)
{
    at_restore_dir(s);
    if ((s->persisted_flags & 0x40u) != 0u) {
        s->last_tuned_freq_hz = s->target_freq_hz ^ 1u;
        s->save_freq_calls++;
    }
    s->soft_fail_calls++;
    s->error_beep_calls++;
    at_exit_state8(s);
}

/* Round up only for fine tuning. Coarse capture retains its strict < 2.8 test. */
static inline uint8_t at_settled_sample(const struct at_sim_state *s)
{
    if (s->target_idx >= AT_PRESET_COUNT) return UINT8_MAX;
    return swr_corrected(s->fwd_raw, s->rev_cal).ceiling;
}

static inline void at_finish(struct at_sim_state *s)
{
    uint8_t current = at_settled_sample(s);
    if (current == UINT8_MAX) {
        at_abort_err(s);
        return;
    }
    uint8_t limit = AT_TARGET_SWR10[s->target_idx];
    if (limit ? current > limit
              : (s->best_swr >= 99u || current > AT_MIN_DIP_MAX_SWR10 ||
                 current > (uint8_t)(s->best_swr + 1u))) {
        at_soft_fail(s);
        return;
    }
    s->complete_calls++;
    s->last_tuned_freq_hz = s->target_freq_hz;
    s->save_freq_calls++;
    s->persisted_flags |= 0x40u;
    at_exit_state8(s);
}

static inline void at_fire_pulse(struct at_sim_state *s, uint8_t ticks)
{
    s->fine_timer = ticks;
    s->motor_start_calls++;
    s->fine_phase = AT_PHASE_PULSE;
}

static inline uint8_t at_fwd_pulse_ticks(uint8_t fine_ticks, uint8_t swr10)
{
    if (swr10 <= AT_APPROACH_SWR10) {
        return fine_ticks;
    }
    return (fine_ticks == AT_PULSE_LOW_BAND_TICKS)
               ? AT_APPROACH_LOW_BAND_TICKS
               : AT_APPROACH_HIGH_BAND_TICKS;
}

static inline void at_step_10ms(struct at_sim_state *s)
{
    uint8_t swr10;
    uint8_t raw_swr;
    uint8_t prev_sample;
    uint8_t fine_ticks;
    uint8_t target;

    if (s->seq_state != 4u && s->seq_state != 6u) {
        at_reset_fine(s);
        s->stock_step_calls++;
        return;
    }

    /* Safety check shared by States 4 & 6: PLL unlock or TX drop */
    if ((s->swr_display_flags & 0x40u) != 0u || s->tx_rx_seq_state != 3u) {
        at_abort_err(s);
        return;
    }

    if (s->seq_state == 4u) {
        swr10 = at_calc_swr10(s->fwd_raw, s->rev_cal);
        if (s->delay_timer > AT_COARSE_TIMEOUT_TICKS) {
            s->delay_timer = AT_COARSE_TIMEOUT_TICKS;
        }
        if (swr10 < AT_COARSE_CAPTURE_SWR10) {
            s->motor_stop_voltage_calls++;
            at_reset_fine(s);
            s->fine_phase = AT_PHASE_SETTLE;
            s->fine_timer = AT_SETTLE_TICKS;
            s->seq_state = 6u;
            return;
        }
        if (s->delay_timer > 0u) {
            s->delay_timer--;
        }
        if (s->delay_timer != 0u) {
            return;
        }
        s->motor_stop_voltage_calls++;
        if ((s->active_flags & 0x04u) == 0u) {
            s->persisted_flags ^= 0x80u;
            s->fram_save_17c_calls++;
            s->active_flags |= 0x04u;
            s->seq_state = 5u;
            s->delay_timer = 100u;
            return;
        }
        at_abort_err(s);
        return;
    }

    /* State 6: adaptive pulsed fine-tune + hysteresis + soft-fail */
    if (s->fine_phase == AT_PHASE_PULSE) {
        if (s->fine_timer > 0u) {
            s->fine_timer--;
        }
        if (s->fine_timer == 0u) {
            s->motor_stop_voltage_calls++;
            s->step_count++;
            s->sample_prev = 0u;
            s->fine_phase = AT_PHASE_SETTLE;
            s->fine_timer = AT_SETTLE_TICKS;
        }
        return;
    }

    if (s->fine_phase == AT_PHASE_FINAL_PULSE) {
        if (s->fine_timer > 0u) {
            s->fine_timer--;
        }
        if (s->fine_timer == 0u) {
            s->motor_stop_voltage_calls++;
            s->fine_phase = AT_PHASE_FINAL_SETTLE;
            s->fine_timer = AT_SETTLE_TICKS;
        }
        return;
    }

    if (s->fine_phase == AT_PHASE_FINAL_SETTLE) {
        if (s->fine_timer > 0u) {
            s->fine_timer--;
        }
        if (s->fine_timer == 0u) {
            at_finish(s);
        }
        return;
    }

    /* AT_PHASE_SETTLE */
    if (s->fine_timer > 0u) {
        s->fine_timer--;
        if (s->fine_timer > 0u) {
            if (s->fine_timer == 1u) {
                s->sample_prev = at_settled_sample(s);
            }
            return;
        }
    }

    raw_swr = at_settled_sample(s);
    prev_sample = s->sample_prev;
    s->sample_prev = 0u;
    if (raw_swr == UINT8_MAX || prev_sample == UINT8_MAX) {
        at_abort_err(s);
        return;
    }

    swr10 = (prev_sample == 0u) ? raw_swr : (uint8_t)((uint8_t)(raw_swr + prev_sample) >> 1);
    fine_ticks = (s->target_freq_hz < 10000000u)
                     ? AT_PULSE_LOW_BAND_TICKS
                     : AT_PULSE_HIGH_BAND_TICKS;
    target = AT_TARGET_SWR10[s->target_idx];

    if (target != 0u && raw_swr <= target) {
        at_finish(s);
        return;
    }

    if (s->step_count >= AT_MAX_FINE_STEPS) {
        at_soft_fail(s);
        return;
    }

    if (s->best_swr == 99u) {
        s->best_swr = swr10;
        s->flat_cnt = 0u;
        at_fire_pulse(s, at_fwd_pulse_ticks(fine_ticks, swr10));
        return;
    }

    if ((s->rev_flags & 1u) == 0u) {
        if (swr10 < s->best_swr) {
            s->best_swr = swr10;
            s->flat_cnt = 0u;
            at_fire_pulse(s, at_fwd_pulse_ticks(fine_ticks, swr10));
            return;
        }
        if (swr10 == s->best_swr) {
            uint8_t flat = (uint8_t)(s->flat_cnt & 0x0fu);
            if (flat < 15u) {
                flat++;
            }
            s->flat_cnt = flat;
            if (flat >= 2u && target == 0u && raw_swr <= 13u) {
                at_finish(s);
                return;
            }
            at_fire_pulse(s, at_fwd_pulse_ticks(fine_ticks, swr10));
            return;
        }
        /* Worsening sample: require 2 consecutive worsening samples on the
         * > 2.0:1 skirt, or >= +0.2 near resonance (<= 2.0:1). */
        {
            uint8_t worse = (uint8_t)(s->flat_cnt & 0xf0u);
            if (worse < 0xf0u) {
                worse = (uint8_t)(worse + 0x10u);
            }
            s->flat_cnt = worse;
            if (worse < 0x20u &&
                (s->best_swr > AT_SKIRT_HYST_SWR10 || swr10 < (uint8_t)(s->best_swr + 2u))) {
                at_fire_pulse(s, fine_ticks);
                return;
            }
            s->persisted_flags ^= 0x80u;
            s->flat_cnt = swr10;
            s->rev_flags = (uint8_t)(((s->rev_flags & 0x06u) ^ 0x02u) | 0x01u);
            at_fire_pulse(s, fine_ticks);
            return;
        }
    }

    /* Reversed walk back into the dip (flat_cnt holds rev_prev) */
    {
        uint8_t rev_steps = (uint8_t)(s->rev_flags >> 3);
        uint8_t rev_prev = s->flat_cnt;
        if (swr10 < s->best_swr) {
            s->best_swr = swr10;
            s->flat_cnt = swr10;
            if (rev_steps < AT_MAX_REV_STEPS) {
                s->rev_flags = (uint8_t)(s->rev_flags + 8u);
                at_fire_pulse(s, fine_ticks);
                return;
            }
            at_finish(s);
            return;
        }
        if (target == 0u && raw_swr <= AT_MIN_DIP_MAX_SWR10 &&
            raw_swr <= (uint8_t)(s->best_swr + 1u)) {
            at_finish(s);
            return;
        }
        if (swr10 <= rev_prev) {
            if (rev_steps >= AT_MAX_REV_STEPS) {
                at_finish(s);
                return;
            }
            s->flat_cnt = swr10;
            s->rev_flags = (uint8_t)(s->rev_flags + 8u);
            at_fire_pulse(s, fine_ticks);
            return;
        }
        /* Reverse trend climbing up-slope (swr10 > rev_prev) */
        if (rev_steps == 0u) {
            if ((s->rev_flags & 0x04u) == 0u &&
                (target != 0u || s->best_swr > AT_MIN_DIP_MAX_SWR10)) {
                s->persisted_flags ^= 0x80u;
                s->rev_flags = (uint8_t)(((s->rev_flags & 0x02u) ^ 0x02u) | 0x04u);
                s->best_swr = swr10;
                s->flat_cnt = 0u;
                at_fire_pulse(s, fine_ticks);
                return;
            }
            at_finish(s);
            return;
        }
        if (swr10 > (uint8_t)(s->best_swr + 1u)) {
            s->persisted_flags ^= 0x80u;
            s->rev_flags ^= 0x02u;
            s->motor_start_calls++;
            s->fine_phase = AT_PHASE_FINAL_PULSE;
            s->fine_timer = AT_FINAL_NUDGE_TICKS;
            return;
        }
        at_finish(s);
    }
}

#endif /* FT891_ATAS_TUNE_H */
