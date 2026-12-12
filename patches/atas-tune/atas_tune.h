/*
 * Clean-room C99 behavioral reference model for patches/atas-tune.
 * Mirrors entry.s state transitions and arithmetic for host unit testing.
 */
#ifndef FT891_ATAS_TUNE_H
#define FT891_ATAS_TUNE_H

#include <stdint.h>

#define AT_FRAM_MAGIC 0xA7u
#define AT_PRESET_COUNT 5u
#define AT_COARSE_CAPTURE_SWR10 28u /* < 28 => <= 2.7:1 */
#define AT_COARSE_TIMEOUT_TICKS 4500u /* 45 s per direction */
#define AT_SETTLE_TICKS 8u /* 80 ms coast-down + ADC settle */
#define AT_PULSE_LOW_BAND_TICKS 2u /* 20 ms micro-pulse on < 10 MHz (40 m) */
#define AT_PULSE_HIGH_BAND_TICKS 4u /* 40 ms pulse on >= 10 MHz (30 m-6 m) */
#define AT_MAX_FINE_STEPS 40u
#define AT_MAX_REV_STEPS 6u
#define AT_TOAST_DURATION_TICKS 35u /* ~1.75 s at ~20 Hz operating frames */

enum at_fine_phase {
    AT_PHASE_SETTLE = 0,
    AT_PHASE_PULSE = 1,
    AT_PHASE_FINAL_PULSE = 2,
    AT_PHASE_FINAL_SETTLE = 3,
};

static const uint8_t AT_TARGET_SWR10[AT_PRESET_COUNT] = {
    15u, /* 0: <= 1.5:1 (default) */
    18u, /* 1: <= 1.8:1 */
    20u, /* 2: <= 2.0:1 */
    0u,  /* 3: MIN dip-seek with soft-landing */
    13u, /* 4: <= 1.3:1 */
};

static inline uint8_t at_calc_swr10(uint8_t fwd, uint8_t rev)
{
    uint32_t num;
    uint32_t den;
    uint32_t q;
    if (fwd < 10u) {
        return UINT8_MAX;
    }
    if (rev >= fwd) {
        return 99u;
    }
    num = 10u * ((uint32_t)fwd + (uint32_t)rev);
    den = (uint32_t)fwd - (uint32_t)rev;
    q = num / den;
    if (q < 10u) {
        return 10u;
    }
    if (q > 99u) {
        return 99u;
    }
    return (uint8_t)q;
}

struct at_sim_state {
    uint8_t target_idx;
    uint8_t toast_ticks;
    uint8_t fine_phase;
    uint8_t fine_timer;
    uint8_t best_swr;
    uint8_t step_count;
    uint8_t rev_flags;
    uint8_t flat_cnt;

    /* Stock MAIN RAM / registers modeled */
    uint8_t seq_state;
    uint16_t delay_timer;
    uint32_t target_freq_hz;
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
    uint32_t preset_writes;
    uint32_t save_freq_calls;
    uint32_t complete_calls;
    uint32_t abort_calls;
    uint32_t fram_save_17c_calls;
};

static inline int at_f_chord(struct at_sim_state *s, uint8_t tuner_select)
{
    if ((tuner_select & 7u) != 2u) {
        return 0;
    }
    s->target_idx = (s->target_idx + 1u) % AT_PRESET_COUNT;
    s->toast_ticks = AT_TOAST_DURATION_TICKS;
    s->preset_writes++;
    return 1;
}

static inline void at_reset_fine(struct at_sim_state *s)
{
    s->fine_phase = AT_PHASE_SETTLE;
    s->fine_timer = 0u;
    s->best_swr = 99u;
    s->step_count = 0u;
    s->rev_flags = 0u;
    s->flat_cnt = 0u;
}

static inline void at_abort_err(struct at_sim_state *s)
{
    s->abort_calls++;
    s->persisted_flags &= 0xbfu;
    s->fram_save_17c_calls++;
    s->motor_stop_voltage_calls++;
    s->active_flags &= 0xcfu;
    s->seq_state = 8u;
    s->delay_timer = 100u;
    at_reset_fine(s);
}

/* Round up only for fine tuning. Coarse capture retains its strict < 2.8 test. */
static inline uint8_t at_settled_sample(const struct at_sim_state *s)
{
    uint8_t swr = at_calc_swr10(s->fwd_raw, s->rev_cal);
    if (s->target_idx >= AT_PRESET_COUNT) {
        return UINT8_MAX;
    }
    if (swr < 99u && (10u * (s->fwd_raw + s->rev_cal)) % (s->fwd_raw - s->rev_cal)) {
        ++swr;
    }
    return swr;
}

static inline void at_finish(struct at_sim_state *s)
{
    uint8_t current = at_settled_sample(s);
    uint8_t limit = s->target_idx < AT_PRESET_COUNT ? AT_TARGET_SWR10[s->target_idx] : 0u;
    if (limit ? current > limit : (s->best_swr >= 99u || current > 23u ||
                                   current > s->best_swr + 1u)) {
        at_abort_err(s);
        return;
    }
    s->complete_calls++;
    s->save_freq_calls++;
    s->persisted_flags |= 0x40u;
    s->fram_save_17c_calls++;
    s->motor_stop_voltage_calls++;
    s->active_flags &= 0xcfu;
    s->seq_state = 8u;
    s->delay_timer = 100u;
    at_reset_fine(s);
}

static inline void at_step_10ms(struct at_sim_state *s)
{
    uint8_t swr10;
    uint8_t pulse_ticks;
    uint8_t target;

    if (s->toast_ticks > 0u) {
        s->toast_ticks--;
    }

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

    /* State 6: pulsed fine-tune + configurable SWR target + 1-tap reverse step-back */
    pulse_ticks = (s->target_freq_hz < 10000000u)
                      ? AT_PULSE_LOW_BAND_TICKS
                      : AT_PULSE_HIGH_BAND_TICKS;
    target = (s->target_idx < AT_PRESET_COUNT) ? AT_TARGET_SWR10[s->target_idx] : 15u;

    if (s->fine_phase == AT_PHASE_PULSE) {
        if (s->fine_timer > 0u) {
            s->fine_timer--;
        }
        if (s->fine_timer == 0u) {
            s->motor_stop_voltage_calls++;
            s->step_count++;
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
            return;
        }
    }

    swr10 = at_settled_sample(s);
    if (target != 0u && swr10 <= target) {
        at_finish(s);
        return;
    }

    if (swr10 == UINT8_MAX || s->step_count >= AT_MAX_FINE_STEPS) {
        at_abort_err(s);
        return;
    }

    if (s->best_swr == 99u) {
        s->best_swr = swr10;
        s->flat_cnt = 0u;
        s->motor_start_calls++;
        s->fine_phase = AT_PHASE_PULSE;
        s->fine_timer = pulse_ticks;
        return;
    }

    if ((s->rev_flags & 1u) == 0u) {
        if (swr10 < s->best_swr) {
            s->best_swr = swr10;
            s->flat_cnt = 0u;
            s->motor_start_calls++;
            s->fine_phase = AT_PHASE_PULSE;
            s->fine_timer = pulse_ticks;
            return;
        }
        if (swr10 == s->best_swr) {
            s->flat_cnt++;
            if (s->flat_cnt >= 2u && swr10 <= 13u) {
                at_finish(s);
                return;
            }
            s->motor_start_calls++;
            s->fine_phase = AT_PHASE_PULSE;
            s->fine_timer = pulse_ticks;
            return;
        }
        /* swr10 > best_swr: stepped past minimum -> flip direction & step back.
         * Repurpose flat_cnt as rev_prev_swr to track reverse-walk trend across backlash. */
        s->persisted_flags ^= 0x80u;
        s->flat_cnt = swr10;
        s->rev_flags = 1u;
        s->motor_start_calls++;
        s->fine_phase = AT_PHASE_PULSE;
        s->fine_timer = pulse_ticks;
        return;
    }

    /* Reversed walk back into the dip (flat_cnt holds previous reverse swr10) */
    {
        uint8_t rev_steps = (uint8_t)(s->rev_flags >> 1);
        uint8_t rev_prev = s->flat_cnt;
        if (swr10 < s->best_swr) {
            s->best_swr = swr10;
            s->flat_cnt = swr10;
            if (rev_steps < AT_MAX_REV_STEPS) {
                s->rev_flags = (uint8_t)(s->rev_flags + 2u);
                s->motor_start_calls++;
                s->fine_phase = AT_PHASE_PULSE;
                s->fine_timer = pulse_ticks;
                return;
            }
            at_finish(s);
            return;
        }
        if (swr10 == s->best_swr) {
            at_finish(s);
            return;
        }
        /* Still improving or flat (e.g. partial reverse step / gear backlash dead-band):
         * allow bounded retries in the same reverse direction rather than exiting early! */
        if (swr10 <= rev_prev) {
            if (rev_steps >= AT_MAX_REV_STEPS) {
                at_finish(s);
                return;
            }
            s->flat_cnt = swr10;
            s->rev_flags = (uint8_t)(s->rev_flags + 2u);
            s->motor_start_calls++;
            s->fine_phase = AT_PHASE_PULSE;
            s->fine_timer = pulse_ticks;
            return;
        }
        /* Reverse trend stopped improving and stepped past best_swr -> 1-tick micro-nudge */
        if (rev_steps > 0u && swr10 > (uint8_t)(s->best_swr + 1u)) {
            s->persisted_flags ^= 0x80u;
            s->motor_start_calls++;
            s->fine_phase = AT_PHASE_FINAL_PULSE;
            s->fine_timer = 1u;
            return;
        }
        at_finish(s);
    }
}

#endif /* FT891_ATAS_TUNE_H */
