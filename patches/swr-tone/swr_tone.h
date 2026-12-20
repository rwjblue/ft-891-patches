/*
 * Reference C99 mirror of patches/swr-tone/entry.s for host unit tests.
 * Original code (MIT).
 */
#ifndef FT891_SWR_TONE_H
#define FT891_SWR_TONE_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "include/rx_guards.h"
#include "include/swr_math.h"
#include "include/tx_bus_probe.h"

#define ST_FRAM_MAGIC 0x53u
#define ST_RAM_MAGIC 0x5354u
#define ST_TOAST_TICKS 150u
#define ST_SETTLE_MS 30u
#define ST_STALE_MS 150u
#define ST_STOP_FAILSAFE_MS 8u

enum {
    ST_STATE_IDLE = 0,
    ST_STATE_SETTLING = 1,
    ST_STATE_PLAYING = 2,
    ST_STATE_STOPPING = 3,
};

/* Exact 31-entry falling-pitch phase-step LUT (swr10 = 10..40, 480..1040 Hz). */
static const uint16_t kStPitchLut[31] = {
    0x0b56u, 0x0ba2u, 0x0befu, 0x0c3fu, 0x0c91u, 0x0ce5u, 0x0d3bu, 0x0d94u,
    0x0deeu, 0x0e4cu, 0x0eabu, 0x0f0du, 0x0f72u, 0x0fd9u, 0x1043u, 0x10b0u,
    0x111fu, 0x1192u, 0x1207u, 0x127fu, 0x12fbu, 0x137au, 0x13fcu, 0x1482u,
    0x150bu, 0x1597u, 0x1628u, 0x16bcu, 0x1754u, 0x17f0u, 0x1890u,
};

typedef struct {
    uint16_t abi_main;
    uint16_t abi_sweep;
    uint8_t quick_tune_status;
    uint8_t sweep_status;
} StTxBusState;

typedef struct {
    uint8_t wait_display_flags;
    uint8_t tx_rx_seq_state;
    uint8_t mox_flags;
    uint8_t cw_spot_flags;
    uint8_t cat_control_flags;
    uint8_t io_phdr;
    uint8_t panel_special_mode_flags;
    uint8_t panel_list_screen_flags;
    uint8_t cw_edit_and_list_flags;
    uint8_t tuner_active_flags;
    uint8_t vfo_temp_and_tx_flags;
    uint8_t radio_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t panel_test_mode_flags;
    uint8_t atas_active_and_tx_flags;
    uint8_t wait_tuner_flags;
} StRxFlags;

typedef struct {
    /* 8 B patch scratch RAM (0xFF900C..0xFF9013) */
    uint16_t ram_magic;
    uint8_t enabled;
    uint8_t toast_ticks;
    uint8_t state;
    uint8_t timer_ms;
    uint16_t cur_step;

    /* 2 B external FRAM (0x5B64..0x5B65) */
    uint8_t fram[2];
    unsigned fram_reads;
    unsigned fram_writes;

    /* Public tx-bus state */
    StTxBusState tx_bus;

    /* Stock RX/TX/screen/fault flags & meters */
    StRxFlags rx;
    uint8_t dial_motion_flags;
    uint8_t swr_display_flags;
    uint8_t rx_busy_flags;
    uint8_t tick_elapsed_delta;
    uint8_t power_group;
    uint8_t scale_low;
    uint8_t scale_mid;
    uint8_t scale_high;
    uint8_t forward;
    uint8_t reflected;

    /* Stock TPU3 / DAC / beep state */
    uint8_t sidetone_active_flags;
    uint8_t beep_playback_flags;
    uint8_t sidetone_1750_flags;
    uint16_t sidetone_phase_accum;
    uint16_t sidetone_phase_step;
    uint8_t sidetone_env_state;
    uint8_t sidetone_env_step;
    uint8_t sidetone_pwm_sample;
    uint8_t io_tier_3;
    uint16_t io_tgrb_3;
    uint8_t menu_beep_level;
    uint8_t audio_dac_ch8_cache;

    /* Call counters for verification */
    unsigned pwm_enable_calls;
    unsigned sidetone_stop_calls;
    unsigned dac_update_calls;
    unsigned beep_click_calls;
} SwrToneEnv;

static inline uint16_t st_step_to_hz(uint16_t step) {
    return (uint16_t)(((uint32_t)step * 10840u + 32768u) >> 16);
}

static inline uint16_t st_pitch_for_swr10(uint8_t swr10) {
    if (swr10 < 10u) {
        swr10 = 10u;
    } else if (swr10 > 40u) {
        swr10 = 40u;
    }
    return kStPitchLut[swr10 - 10u];
}

static inline uint16_t st_slew_step(uint16_t cur, uint16_t target) {
    int16_t diff = (int16_t)(target - cur);
    if (diff == 0) {
        return cur;
    }
    if (diff == 1 || diff == -1) {
        return target;
    }
    return (uint16_t)(cur + (diff >> 1));
}

static inline bool st_lookup_scale(
    uint8_t power_group,
    uint8_t scale_low,
    uint8_t scale_mid,
    uint8_t scale_high,
    uint8_t *out
) {
    if (power_group == 0u) {
        *out = scale_low;
        return true;
    }
    if (power_group > 4u) {
        return false;
    }
    *out = (power_group == 4u) ? scale_high : scale_mid;
    return true;
}

static inline void st_reset_idle(SwrToneEnv *e) {
    e->state = ST_STATE_IDLE;
    e->timer_ms = 0u;
    e->cur_step = 0u;
}

static inline void st_ensure_loaded(SwrToneEnv *e) {
    if (e->ram_magic == ST_RAM_MAGIC) {
        return;
    }
    e->fram_reads++;
    if (e->fram[0] == ST_FRAM_MAGIC && e->fram[1] < 2u) {
        e->enabled = e->fram[1];
    } else {
        e->enabled = 0u;
    }
    e->toast_ticks = 0u;
    st_reset_idle(e);
    e->ram_magic = ST_RAM_MAGIC;
}

static inline void st_save_fram(SwrToneEnv *e, uint8_t val) {
    e->fram[0] = ST_FRAM_MAGIC;
    e->fram[1] = val;
    e->fram_writes++;
}

static inline uint8_t st_sat_add_timer(SwrToneEnv *e) {
    uint16_t sum = (uint16_t)e->timer_ms + (uint16_t)e->tick_elapsed_delta;
    e->timer_ms = sum > 255u ? 255u : (uint8_t)sum;
    return e->timer_ms;
}

static inline bool st_stock_tpu3_busy(const SwrToneEnv *e) {
    return ((e->sidetone_1750_flags & 0xc0u) != 0u) ||
           ((e->sidetone_active_flags & 0xdbu) != 0u) ||
           ((e->beep_playback_flags & 0x38u) != 0u);
}

static inline bool st_tpu3_ready_to_start(SwrToneEnv *e) {
    if ((e->sidetone_1750_flags & 0xc0u) != 0u ||
        (e->beep_playback_flags & 0x38u) != 0u ||
        (e->sidetone_active_flags & 0x5bu) != 0u) {
        return false;
    }
    if ((e->sidetone_active_flags & 0xa0u) == 0u) {
        return true;
    }
    if (e->sidetone_env_state == 2u && e->sidetone_env_step == 45u) {
        e->sidetone_active_flags &= (uint8_t)~0x80u;
        return true;
    }
    return false;
}

static inline uint8_t st_query_owner(const SwrToneEnv *e) {
    if (e->tx_bus.abi_main != TXB_ABI_QT) {
        return 0u;
    }
    if (e->tx_bus.quick_tune_status == 3u) {
        return 1u;
    }
    if (e->tx_bus.abi_sweep == TXB_ABI_SWEEP && e->tx_bus.sweep_status == 3u) {
        return 2u;
    }
    return 0u;
}

static inline void st_stock_pwm_enable(SwrToneEnv *e) {
    e->pwm_enable_calls++;
    e->sidetone_env_state = 0u;
    e->sidetone_env_step = 0u;
    e->sidetone_pwm_sample = 0x1fu;
    e->io_tier_3 |= 0x01u;
    e->sidetone_active_flags |= 0x20u;
}

static inline void st_stock_sidetone_stop(SwrToneEnv *e) {
    e->sidetone_stop_calls++;
    e->beep_playback_flags &= 0x77u;
    e->sidetone_1750_flags &= 0x7fu;
    e->sidetone_active_flags &= 0xbcu;
    e->sidetone_env_state = 2u;
    e->sidetone_env_step = 45u;
}

static inline void st_stock_dac_update(SwrToneEnv *e) {
    e->dac_update_calls++;
    if ((e->sidetone_1750_flags & 0x40u) == 0u &&
        (e->sidetone_active_flags & 0x18u) == 0u &&
        (e->sidetone_active_flags & 0xa0u) != 0u) {
        e->audio_dac_ch8_cache = e->menu_beep_level;
    } else {
        e->audio_dac_ch8_cache = 0u;
    }
}

static inline bool st_tx_fault_clear(const SwrToneEnv *e) {
    return ((e->swr_display_flags & FT891_GUARD_SWR_ANY_FAULT) == 0u) &&
           ((e->rx_busy_flags & 0x1cu) == 0u) &&
           ((e->rx.mox_flags & FT891_GUARD_MOX) == 0u) &&
           ((e->rx.cat_control_flags & FT891_GUARD_CAT_TX) == 0u) &&
           ((e->rx.atas_active_and_tx_flags & FT891_GUARD_ATAS) == 0u) &&
           ((e->rx.wait_tuner_flags & FT891_GUARD_WAIT_TUNER) == 0u) &&
           ((e->rx.radio_mode_flags & 0x80u) == 0u);
}

static inline void st_trigger_stop(SwrToneEnv *e) {
    st_stock_sidetone_stop(e);
    e->state = ST_STATE_STOPPING;
    e->timer_ms = 0u;
    e->cur_step = 0u;
}

static inline void st_tick_body(SwrToneEnv *e) {
    st_ensure_loaded(e);

    if (e->toast_ticks != 0u) {
        if ((e->rx.wait_display_flags & FT891_GUARD_WAIT_TX) != 0u ||
            e->rx.tx_rx_seq_state != 0u) {
            e->toast_ticks = 0u;
        } else if ((e->dial_motion_flags & 0x01u) != 0u) {
            e->toast_ticks--;
        }
    }

    if (e->state == ST_STATE_STOPPING) {
        if (st_stock_tpu3_busy(e) ||
            (e->sidetone_active_flags & 0x20u) == 0u ||
            e->sidetone_env_state != 2u) {
            st_reset_idle(e);
            return;
        }
        if (st_sat_add_timer(e) < ST_STOP_FAILSAFE_MS) {
            return;
        }
        if (e->sidetone_env_step != 45u) {
            return;
        }
        e->io_tier_3 &= (uint8_t)~0x01u;
        e->sidetone_active_flags &= (uint8_t)~0x20u;
        e->sidetone_env_state = 0u;
        e->sidetone_env_step = 0u;
        e->io_tgrb_3 = 0x001fu;
        e->sidetone_pwm_sample = 0x1fu;
        st_stock_dac_update(e);
        st_reset_idle(e);
        return;
    }

    if (e->state == ST_STATE_PLAYING) {
        if (st_stock_tpu3_busy(e) || (e->sidetone_active_flags & 0x20u) == 0u) {
            st_reset_idle(e);
            return;
        }
    }

    uint8_t owner = st_query_owner(e);
    bool gates_ok = (e->enabled != 0u) && (owner != 0u) &&
                    (e->rx.tx_rx_seq_state == 3u) &&
                    ((e->rx.wait_display_flags & FT891_GUARD_WAIT_TX) != 0u) &&
                    ((e->rx.io_phdr & FT891_GUARD_PHDR_TX) != 0u) &&
                    st_tx_fault_clear(e) &&
                    (e->tick_elapsed_delta < ST_STALE_MS);

    if (!gates_ok) {
        if (e->state == ST_STATE_PLAYING) {
            st_trigger_stop(e);
        } else {
            st_reset_idle(e);
        }
        return;
    }

    if (e->state == ST_STATE_IDLE) {
        e->state = ST_STATE_SETTLING;
        e->timer_ms = 0u;
        e->cur_step = 0u;
        return;
    }

    if (e->state == ST_STATE_SETTLING) {
        if (st_sat_add_timer(e) < ST_SETTLE_MS) {
            return;
        }
        e->timer_ms = ST_SETTLE_MS;
    }

    uint8_t scale = 0u;
    bool sample_ok =
        st_lookup_scale(
            e->power_group, e->scale_low, e->scale_mid, e->scale_high, &scale
        ) &&
        scale != 0u && scale != 255u && e->forward >= 10u &&
        e->forward != 255u && e->reflected != 255u &&
        !(owner == 2u && e->reflected == 0u) &&
        (((uint16_t)e->reflected * (uint16_t)scale) < 32768u);

    uint8_t swr10 = SWR_INVALID;
    if (sample_ok) {
        struct swr_tenths pair = swr_sample(e->forward, e->reflected, scale, 1u);
        swr10 = pair.ceiling;
        if (swr10 >= SWR_HIGH || swr10 < 10u || (owner == 2u && swr10 >= 30u)) {
            sample_ok = false;
        }
    }

    if (!sample_ok) {
        if (e->state == ST_STATE_PLAYING) {
            st_trigger_stop(e);
        }
        return;
    }

    uint16_t target_step = st_pitch_for_swr10(swr10);
    if (e->state == ST_STATE_SETTLING) {
        if (!st_tpu3_ready_to_start(e)) {
            return;
        }
        e->cur_step = target_step;
        e->sidetone_phase_accum = 0u;
        e->sidetone_phase_step = target_step;
        st_stock_pwm_enable(e);
        st_stock_dac_update(e);
        e->state = ST_STATE_PLAYING;
        return;
    }

    if ((e->dial_motion_flags & 0x01u) == 0u) {
        return;
    }
    uint16_t next_step = st_slew_step(e->cur_step, target_step);
    if (next_step != e->cur_step) {
        e->cur_step = next_step;
        e->sidetone_phase_step = next_step;
    }
}

static inline uint8_t st_f_chord(SwrToneEnv *e) {
    bool safe_rx =
        ft891_tx_idle_ok(
            e->rx.wait_display_flags,
            e->rx.tx_rx_seq_state,
            e->rx.mox_flags,
            e->rx.cw_spot_flags,
            e->rx.cat_control_flags,
            e->rx.io_phdr
        ) &&
        ft891_screen_base_ok(
            e->rx.panel_special_mode_flags,
            e->rx.panel_list_screen_flags,
            e->rx.cw_edit_and_list_flags,
            e->rx.tuner_active_flags,
            e->rx.vfo_temp_and_tx_flags
        ) &&
        ((e->rx.radio_mode_flags & FT891_GUARD_RADIO_NORMAL) == 0u) &&
        ((e->rx.panel_popup_screen_flags & FT891_GUARD_POPUP_ALL) == 0u) &&
        ((e->rx.panel_test_mode_flags & FT891_GUARD_PANEL_TEST) == 0u) &&
        ((e->rx.atas_active_and_tx_flags & FT891_GUARD_ATAS) == 0u) &&
        ((e->rx.wait_tuner_flags & FT891_GUARD_WAIT_TUNER) == 0u) &&
        !tx_bus_probe_is_busy(
            e->tx_bus.abi_main,
            e->tx_bus.quick_tune_status,
            e->tx_bus.abi_sweep,
            e->tx_bus.sweep_status
        );
    if (!safe_rx) {
        return 0u;
    }
    st_ensure_loaded(e);
    e->enabled = (uint8_t)((e->enabled ^ 1u) & 1u);
    st_save_fram(e, e->enabled);
    e->toast_ticks = ST_TOAST_TICKS;
    e->beep_click_calls++;
    return 1u;
}

static inline void st_toast_frame(const SwrToneEnv *e, uint8_t frame[183]) {
    if (e->ram_magic != ST_RAM_MAGIC || e->toast_ticks == 0u) {
        return;
    }
    if ((frame[8] & 0x67u) != 0u) {
        return;
    }
    if ((e->swr_display_flags & FT891_GUARD_SWR_ANY_FAULT) != 0u ||
        (e->rx.wait_display_flags & FT891_GUARD_WAIT_TX) != 0u) {
        return;
    }
    static const char kOn[29] = "   SWR TONE         ON      ";
    static const char kOff[29] = "   SWR TONE        OFF      ";
    memcpy(&frame[125], e->enabled ? kOn : kOff, 28u);
    frame[8] |= 0x01u;
}

#endif /* FT891_SWR_TONE_H */
