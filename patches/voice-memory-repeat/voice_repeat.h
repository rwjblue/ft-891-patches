/*
 * FT-891 MAIN 01-10: SSB Voice-Memory CQ Repeat reference model.
 *
 * Clean-room freestanding C99 behavioral model for patches/voice-memory-repeat.
 * Mirrors entry.s + menu.s state machine, Menu 19-18 VMR DELAY (EX1918) +
 * FRAM persistence, fail-closed TX/context/fault guards, and Display Bus
 * top-right banner formatting.
 */
#ifndef FT891_VOICE_REPEAT_H
#define FT891_VOICE_REPEAT_H

#include <stdint.h>

#include "include/rx_guards.h"
#include "include/key_action.h"
#include "include/tx_bus_probe.h"

#define VMR_MAGIC                 0x5652u /* 'VR' cold-boot guard */
#define VMR_CFG_RAM_MAGIC         0x5644u /* 'VD' FRAM-loaded cache guard */
#define VMR_FRAM_TAG_V1           0x56u   /* 'V' (legacy v1) */
#define VMR_FRAM_VER_V1           0x01u
#define VMR_FRAM_TAG_V2           0x57u   /* 'W' (v2) */

#define VMR_DELAY_1S              0u
#define VMR_DELAY_2S              1u
#define VMR_DELAY_3S              2u
#define VMR_DELAY_4S              3u
#define VMR_DELAY_5S              4u
#define VMR_DELAY_6S              5u
#define VMR_DELAY_7S              6u
#define VMR_DELAY_8S              7u
#define VMR_DELAY_9S              8u
#define VMR_DELAY_10S             9u
#define VMR_DELAY_15S             10u
#define VMR_DELAY_20S             11u
#define VMR_DELAY_30S             12u
#define VMR_DELAY_45S             13u
#define VMR_DELAY_60S             14u
#define VMR_DELAY_90S             15u
#define VMR_DELAY_2M              16u
#define VMR_DELAY_3M              17u
#define VMR_DELAY_5M              18u
#define VMR_DELAY_COUNT           19u
#define VMR_DELAY_DEFAULT         VMR_DELAY_5S

#define VMR_REPEATS_INF_OPT       0u
#define VMR_REPEATS_COUNT         11u   /* 0=INF, 1..10 */
#define VMR_REPEATS_DEFAULT       VMR_REPEATS_INF_OPT
#define VMR_REPEATS_INF           0xffu /* runtime sentinel in repeats_remaining */

#define VMR_MB_OP_GET             0u
#define VMR_MB_OP_SET             1u
#define VMR_MB_OP_COMMIT          2u

#define VMR_STATE_IDLE            0u
#define VMR_STATE_REQUEST_START   1u
#define VMR_STATE_PLAYING         2u
#define VMR_STATE_WAIT_RX         3u
#define VMR_STATE_LISTEN          4u

#define VMR_EOF_NONE              0u
#define VMR_EOF_NORMAL            1u /* DSP 0xC7 (ch | 0x20) -> dvs_dsp_ack_flags bit 0 */
#define VMR_EOF_ERROR             2u /* DSP 0xC7 (ch | 0x40) -> dvs_dsp_ack_flags bit 1 */

#define VMR_EVENT_INIT            0u
#define VMR_EVENT_TICK            1u
#define VMR_EVENT_CANCEL          2u
#define VMR_EVENT_CLEANUP         3u

#define VMR_START_TIMEOUT_TICKS   250u   /* 2.5 s to reach confirmed TX */
#define VMR_PLAY_TIMEOUT_TICKS    2500u  /* 25.0 s max single playback (20 s slot + margin) */
#define VMR_WAIT_RX_TIMEOUT_TICKS 300u   /* 3.0 s max TX->RX teardown */
#define VMR_PB_OFF_NOTICE_TICKS   150u   /* 1.5 s brief PB OFF top-right banner */
#define VMR_SUB_TICKS_PER_SEC     100u   /* 100 x 10 ms = 1 s */

#define VMR_FLIST_CH1             FT891_FLIST_CH1
#define VMR_FLIST_CH5             FT891_FLIST_CH5

#define VMR_KEY_MULTI             FT891_KEY_MULTI
#define VMR_KEY_A                 FT891_KEY_A
#define VMR_KEY_B                 FT891_KEY_B
#define VMR_KEY_C                 FT891_KEY_C
#define VMR_KEY_FH2_1             FT891_KEY_FH2_1
#define VMR_KEY_FH2_2             FT891_KEY_FH2_2
#define VMR_KEY_FH2_3             FT891_KEY_FH2_3
#define VMR_KEY_FH2_4             FT891_KEY_FH2_4
#define VMR_KEY_FH2_5             FT891_KEY_FH2_5
#define VMR_KEY_FH2_MEM           FT891_KEY_FH2_MEM
#define VMR_KEY_FH2_ENT           FT891_KEY_FH2_ENT
#define VMR_KEY_FH2_DEC           FT891_KEY_FH2_DEC

typedef struct {
    /* Volatile patch RAM (0xFF9070..0xFF9086, 22 B) */
    uint16_t magic;
    uint8_t state;
    uint8_t channel;
    uint8_t pending_press;
    uint8_t pending_ch;
    uint8_t snap_mode;
    uint8_t snap_enc1;
    uint32_t snap_rx_hz;
    uint8_t repeats_remaining;       /* 0xff=INF, or 10..0 finite repeats left */
    uint8_t pending_key;             /* key code 0..31 (2=A,3=B,5=C,0x10..0x14=FH-2 1..5) */
    uint16_t phase_ticks;
    uint16_t listen_secs;
    uint8_t listen_sub;
    uint8_t eof_seen;
    uint8_t arm_hold_active;         /* 0/1: 1 while arming key pending_key is still held */
    uint8_t notice_ticks;            /* 150..0 x 10 ms countdown for brief PB OFF banner */

    /* Menu 19-18/19-19 RAM cache (0xFF9598..0xFF959C) + simulated FRAM (0x5ECC..0x5ED0) */
    uint16_t cfg_magic;
    uint8_t delay_preset;            /* 0..18 */
    uint8_t repeat_limit;            /* 0=INF, 1..10 */
    uint8_t fram[4];                 /* persisted 4 B v2 record ('W', delay, repeats, csum) */
    uint16_t fram_read_calls;
    uint16_t fram_write_calls;

    /* Stock MAIN RAM / I/O inputs */
    uint8_t debounced_key_matrix[4]; /* 0xFF2410..0xFF2413 */
    uint8_t operating_mode;          /* 0xFF2070 (low nibble: 0=LSB, 1=USB) */
    uint8_t ssb_mode_option_flags;   /* 0xFF207A (bit 1 = F-LIST PB voice TX enable) */
    uint8_t proc_eq_and_split_flags; /* 0xFF8CD3 (bit 4 = SPLIT) */
    uint32_t rx_hz;                  /* 0xFF23A2 (synth_rx_effective_hz) */
    uint8_t panel_enc1_raw;          /* 0xFF241F */
    uint8_t panel_link_flags;        /* 0xFF202F */
    uint8_t dsp_link_flags;          /* 0xFF202C (bit 7 = DSP link ready) */
    uint8_t panel_test_mode_flags;   /* 0xFF2033 (bit 3) */
    uint8_t panel_special_mode_flags;/* 0xFF2045 (bits 7,1) */
    uint8_t radio_mode_flags;        /* 0xFF2023 (bits 7,3,0) */
    uint8_t cw_edit_and_list_flags;  /* 0xFF2024 (bit 7) */
    uint8_t panel_list_screen_flags; /* 0xFF2032 (bits 7,6,4) */
    uint8_t panel_popup_screen_flags;/* 0xFF2031 (bits 7..3) */
    uint16_t panel_aux_popup_timer;  /* 0xFF247E */
    uint16_t softkey_focus_timer;    /* 0xFF247A */
    uint8_t key_event_flags;         /* 0xFF200F */
    uint8_t tuner_active_flags;      /* 0xFF202B (bit 1 = scope active) */
    uint8_t vfo_temp_and_tx_flags;   /* 0xFF201A (bit 6 = temp-memory preview) */
    uint8_t quick_dial_rounding_flags;/* 0xFF201C (bit 6 = direct frequency entry) */
    uint8_t soft_key_assignments[3]; /* 0xFF8CEE..0xFF8CF0 (A, B, C func IDs) */

    uint8_t tx_rx_seq_state;         /* 0xFF23FC */
    uint8_t wait_display_flags;      /* 0xFF2011 (bit 7 = TX active) */
    uint8_t rx_busy_flags;           /* 0xFF2017 (bit 2 = TOT warning banner) */
    uint8_t apo_and_mem_banner_flags;/* 0xFF2025 (bit 6 = APO warning banner) */
    uint8_t io_phdr;                 /* 0xFFFBA4 (bit 2 = RF gate) */
    uint8_t io_port2;                /* 0xFFFF41 (active-low: b7 PTT, b6 TX-REQ, b4 DATA PTT, b3..2 CW) */
    uint8_t mox_flags;               /* 0xFF2018 (bit 4 = DVS TX request) */
    uint8_t cat_control_flags;       /* 0xFF2034 (bit 7 = CAT TX) */
    uint8_t cw_spot_flags;           /* 0xFF2019 (bits 2..1) */
    uint8_t cw_mem_play_rec_flags;   /* 0xFF202E (bits 6..5) */
    uint8_t dvs_status_flags;        /* 0xFF2040 (bits 7..6 = rec/arm) */
    uint8_t dvs_dsp_ack_flags;       /* 0xFF2041 (b7 active, b5 wait play, b1 err, b0 EOF) */
    uint8_t dvs_channel_state;       /* 0xFF2E9C (6..10 = playing CH1..CH5) */
    uint8_t keyer_or_dvs_sel_ch;     /* 0xFF242F (0..4) */
    uint8_t atas_active_and_tx_flags;/* 0xFF2054 (bits 7,5,4 = queued/active/TX; bit 6 idle selected) */
    uint8_t wait_tuner_flags;        /* 0xFF2027 (bits 7..6) */
    uint8_t scan_status_flags;       /* 0xFF2026 (bit 7) */
    uint8_t swr_display_flags;       /* 0xFF2013 (bits 6,4 = PLL/Hi-SWR) */

    /* Environment / test hooks */
    uint8_t tx_bus_active;           /* non-zero if optional TX Bus (Quick Tune/Sweep) active */
    uint8_t tx_band_allowed;         /* result of tx_band_check_update() */

    /* Observable side-effect counters */
    uint16_t dvs_play_calls;
    uint8_t last_play_ch;
    uint16_t dvs_stop_calls;
    uint16_t oneshot_calls;
    uint8_t last_oneshot_ch;
    uint16_t confirm_beeps;
    uint16_t error_beeps;
} vmr_state_t;

static const uint16_t VMR_DELAY_SECS_TABLE[VMR_DELAY_COUNT] = {
    1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 15u, 20u, 30u, 45u, 60u, 90u, 120u, 180u, 300u
};

static inline uint8_t vmr_fram_v2_checksum(uint8_t delay_preset, uint8_t repeat_limit) {
    return (uint8_t)(~(VMR_FRAM_TAG_V2 ^ delay_preset ^ repeat_limit));
}

static inline void vmr_cfg_ensure_loaded(vmr_state_t *s) {
    if (s->cfg_magic == VMR_CFG_RAM_MAGIC) return;
    s->fram_read_calls++;
    uint8_t preset = VMR_DELAY_DEFAULT;
    uint8_t repeats = VMR_REPEATS_DEFAULT;
    if (s->fram[0] == VMR_FRAM_TAG_V2) {
        uint8_t d = s->fram[1];
        uint8_t r = s->fram[2];
        if (d < VMR_DELAY_COUNT &&
            r < VMR_REPEATS_COUNT &&
            s->fram[3] == vmr_fram_v2_checksum(d, r)) {
            preset = d;
            repeats = r;
        }
    } else if (s->fram[0] == VMR_FRAM_TAG_V1 &&
               s->fram[1] == VMR_FRAM_VER_V1 &&
               s->fram[3] == (uint8_t)(~s->fram[2])) {
        uint8_t packed = s->fram[2];
        uint8_t rep = (uint8_t)(packed >> 4);
        if (rep < VMR_REPEATS_COUNT) {
            uint8_t d1 = (uint8_t)(packed & 0x0fu);
            if (d1 < 5u) {
                preset = d1;
            } else if (d1 == 5u) {
                preset = VMR_DELAY_8S; /* 5 -> 7 (+2) */
            } else {
                preset = (uint8_t)(d1 + 3u); /* 6..15 -> 9..18 (+3) */
            }
            repeats = rep;
        }
    }
    s->delay_preset = preset;
    s->repeat_limit = repeats;
    s->cfg_magic = VMR_CFG_RAM_MAGIC;
}

static inline void vmr_cfg_save_fram(vmr_state_t *s) {
    uint8_t preset = (s->delay_preset < VMR_DELAY_COUNT) ? s->delay_preset : VMR_DELAY_DEFAULT;
    uint8_t repeats = (s->repeat_limit < VMR_REPEATS_COUNT) ? s->repeat_limit : VMR_REPEATS_DEFAULT;
    s->delay_preset = preset;
    s->repeat_limit = repeats;
    s->fram[0] = VMR_FRAM_TAG_V2;
    s->fram[1] = preset;
    s->fram[2] = repeats;
    s->fram[3] = vmr_fram_v2_checksum(preset, repeats);
    s->fram_write_calls++;
}

static inline uint8_t vmr_delay_menu_ops(vmr_state_t *s, uint8_t op, uint8_t val) {
    vmr_cfg_ensure_loaded(s);
    if (op == VMR_MB_OP_SET) {
        if (val < VMR_DELAY_COUNT) {
            s->delay_preset = val;
        }
    } else if (op == VMR_MB_OP_COMMIT) {
        vmr_cfg_save_fram(s);
    }
    return s->delay_preset;
}

static inline uint8_t vmr_repeats_menu_ops(vmr_state_t *s, uint8_t op, uint8_t val) {
    vmr_cfg_ensure_loaded(s);
    if (op == VMR_MB_OP_SET) {
        if (val < VMR_REPEATS_COUNT) {
            s->repeat_limit = val;
        }
    } else if (op == VMR_MB_OP_COMMIT) {
        vmr_cfg_save_fram(s);
    }
    return s->repeat_limit;
}

/* Configured listening-gap seconds without accessing FRAM (matches menu.s). */
static inline uint16_t vmr_effective_interval_seconds(const vmr_state_t *s) {
    uint8_t preset = (s->cfg_magic == VMR_CFG_RAM_MAGIC && s->delay_preset < VMR_DELAY_COUNT)
        ? s->delay_preset
        : VMR_DELAY_DEFAULT;
    return VMR_DELAY_SECS_TABLE[preset];
}

/* Configured repeat limit (0=INF, 1..10) without accessing FRAM (matches menu.s). */
static inline uint8_t vmr_get_repeat_limit(const vmr_state_t *s) {
    return (s->cfg_magic == VMR_CFG_RAM_MAGIC && s->repeat_limit < VMR_REPEATS_COUNT)
        ? s->repeat_limit
        : VMR_REPEATS_DEFAULT;
}

static inline void vmr_reset_ram(vmr_state_t *s) {
    s->magic = VMR_MAGIC;
    s->state = VMR_STATE_IDLE;
    s->channel = 0u;
    s->pending_press = 0u;
    s->pending_ch = 0u;
    s->snap_mode = 0u;
    s->snap_enc1 = 0u;
    s->snap_rx_hz = 0u;
    s->repeats_remaining = 0u;
    s->pending_key = 0u;
    s->phase_ticks = 0u;
    s->listen_secs = 0u;
    s->listen_sub = 0u;
    s->eof_seen = VMR_EOF_NONE;
    s->arm_hold_active = 0u;
    s->notice_ticks = 0u;
}

static inline void vmr_ensure_init(vmr_state_t *s) {
    if (s->magic != VMR_MAGIC) {
        vmr_reset_ram(s);
    }
}

static inline int vmr_common_guards_no_pb_ok(const vmr_state_t *s) {
    if ((s->operating_mode & 0x0fu) >= 2u) return 0; /* LSB(0) / USB(1) only */
    if ((s->proc_eq_and_split_flags & 0x10u) != 0u) return 0; /* simplex only */
    if ((s->panel_link_flags & 0x80u) == 0u) return 0; /* one frame retry (bit 4) isn't a disconnect */
    if ((s->dsp_link_flags & 0x80u) == 0u) return 0;
    if ((s->panel_test_mode_flags & FT891_GUARD_PANEL_TEST) != 0u) return 0;
    if (!ft891_chord_screen_base_ok(
            s->panel_special_mode_flags,
            s->panel_list_screen_flags,
            s->cw_edit_and_list_flags
        )) return 0;
    if ((s->radio_mode_flags & FT891_GUARD_RADIO_NORMAL) != 0u) return 0;
    if ((s->panel_popup_screen_flags & FT891_GUARD_POPUP_ALL) != 0u) return 0;
    if ((s->quick_dial_rounding_flags & FT891_GUARD_DIRECT_FREQ) != 0u) return 0;
    if ((s->io_port2 & 0xdcu) != 0xdcu) return 0; /* Mic/DATA PTT, TX-REQ, CW key/paddle */
    if ((s->cat_control_flags & FT891_GUARD_CAT_TX) != 0u) return 0;
    if ((s->cw_spot_flags & (FT891_GUARD_CW_SPOT_TX | FT891_GUARD_CW_SPOT_AUD)) != 0u) return 0;
    if ((s->cw_mem_play_rec_flags & FT891_GUARD_CW_MEM) != 0u) return 0;
    if ((s->dvs_status_flags & FT891_GUARD_DVS) != 0u) return 0;
    if ((s->atas_active_and_tx_flags & FT891_GUARD_ATAS) != 0u) return 0;
    if ((s->wait_tuner_flags & FT891_GUARD_WAIT_TUNER) != 0u) return 0;
    if ((s->scan_status_flags & FT891_GUARD_SCAN) != 0u) return 0;
    if ((s->swr_display_flags & 0x50u) != 0u) return 0;
    if (s->tx_rx_seq_state >= 10u) return 0;
    if (tx_bus_probe_is_busy(TXB_ABI_QT, s->tx_bus_active, 0u, 0u)) return 0;
    return 1;
}

static inline int vmr_common_guards_ok(const vmr_state_t *s) {
    if ((s->ssb_mode_option_flags & 0x02u) == 0u) return 0; /* F-LIST PB must be ON */
    return vmr_common_guards_no_pb_ok(s);
}

static inline int vmr_start_guards_ok(const vmr_state_t *s) {
    if (s->tx_rx_seq_state != 0u) return 0;
    if ((s->wait_display_flags & FT891_GUARD_WAIT_TX) != 0u) return 0;
    if ((s->io_phdr & FT891_GUARD_PHDR_TX) != 0u) return 0;
    if ((s->mox_flags & FT891_GUARD_MOX) != 0u) return 0;
    if ((s->dvs_dsp_ack_flags & 0xe0u) != 0u) return 0;
    return 1;
}

static inline int vmr_can_start(const vmr_state_t *s) {
    if (!vmr_common_guards_ok(s)) return 0;
    if (!vmr_start_guards_ok(s)) return 0;
    if (!s->tx_band_allowed) return 0;
    return 1;
}

static inline uint8_t vmr_any_other_key_down(vmr_state_t *s) {
    return ft891_key_any_other_down_32(
        s->debounced_key_matrix,
        s->pending_key,
        &s->arm_hold_active
    );
}

/* Cancel armed repeat immediately; stop DVS only if owned by our channel. */
static inline void vmr_abort(vmr_state_t *s) {
    uint8_t owned_ch = s->channel;
    uint8_t was_armed = (s->state != VMR_STATE_IDLE);
    s->state = VMR_STATE_IDLE;
    s->eof_seen = VMR_EOF_NONE;
    s->phase_ticks = 0u;
    s->listen_secs = 0u;
    s->listen_sub = 0u;
    s->repeats_remaining = 0u;
    s->arm_hold_active = 0u;
    s->notice_ticks = 0u;
    if (was_armed &&
        (s->dvs_dsp_ack_flags & 0x80u) != 0u &&
        s->dvs_channel_state == (uint8_t)(owned_ch + 6u)) {
        /* Stock dvs_stop_and_clear only clears DVS state and mox_flags bit 4. */
        s->dvs_stop_calls++;
        s->dvs_channel_state = 0u;
        s->mox_flags &= (uint8_t)~0x10u;
        s->dvs_dsp_ack_flags = 0u;
    }
}

static inline void vmr_trigger_dvs(vmr_state_t *s, uint8_t ch) {
    s->eof_seen = VMR_EOF_NONE;
    s->notice_ticks = 0u;
    s->state = VMR_STATE_REQUEST_START;
    s->phase_ticks = VMR_START_TIMEOUT_TICKS;
    s->keyer_or_dvs_sel_ch = ch;
    s->dvs_play_calls++;
    s->last_play_ch = ch;
    /* Stock dvs_channel_play_or_toggle(ch) sets active flags and DVS MOX bit 4. */
    s->dvs_channel_state = (uint8_t)(ch + 6u);
    s->dvs_dsp_ack_flags |= 0xa0u;
    s->mox_flags |= 0x10u;
}

static inline int vmr_start_repeat(vmr_state_t *s, uint8_t ch, uint8_t key) {
    vmr_ensure_init(s);
    vmr_cfg_ensure_loaded(s);
    if (ch > 4u || s->state != VMR_STATE_IDLE || !vmr_can_start(s)) {
        if (ch <= 4u && s->state == VMR_STATE_IDLE &&
            (s->ssb_mode_option_flags & 0x02u) == 0u &&
            vmr_common_guards_no_pb_ok(s) &&
            vmr_start_guards_ok(s)) {
            s->notice_ticks = VMR_PB_OFF_NOTICE_TICKS;
            s->pending_key = key;
            s->arm_hold_active = 1u;
        }
        s->error_beeps++;
        return 0;
    }
    s->channel = ch;
    s->pending_key = key;
    s->snap_mode = (uint8_t)(s->operating_mode & 0x0fu);
    s->snap_enc1 = s->panel_enc1_raw;
    s->snap_rx_hz = s->rx_hz;
    uint8_t lim = vmr_get_repeat_limit(s);
    s->repeats_remaining = (lim == 0u) ? VMR_REPEATS_INF : lim;
    s->arm_hold_active = 1u;
    vmr_trigger_dvs(s, ch);
    s->confirm_beeps++;
    return 1;
}

/* Hook wrapper after stock dsp_rx_dvs_reply_handler (0x02046c). */
static inline void vmr_on_dvs_reply(vmr_state_t *s) {
    vmr_ensure_init(s);
    if (s->state != VMR_STATE_REQUEST_START && s->state != VMR_STATE_PLAYING) {
        return;
    }
    if ((s->dvs_dsp_ack_flags & 0x80u) == 0u ||
        s->dvs_channel_state != (uint8_t)(s->channel + 6u)) {
        return;
    }
    if ((s->dvs_dsp_ack_flags & 0x02u) != 0u) {
        s->eof_seen = VMR_EOF_ERROR;
    } else if ((s->dvs_dsp_ack_flags & 0x01u) != 0u) {
        s->eof_seen = VMR_EOF_NORMAL;
    }
}

/* Key Bus modal_key[6] callback (phases 0..5). Returns 1 if consumed. */
static inline uint8_t vmr_modal_key(vmr_state_t *s, uint8_t key, uint8_t phase) {
    vmr_ensure_init(s);
    if (s->state != VMR_STATE_IDLE) {
        if (phase == 0u || phase == 3u) {
            uint8_t armed_key = s->pending_key;
            uint8_t armed_ch = s->channel;
            vmr_abort(s);
            uint8_t resolved = ft891_key_resolve_flist_id(
                key,
                s->soft_key_assignments,
                s->quick_dial_rounding_flags
            );
            if (key == VMR_KEY_MULTI ||
                key == armed_key ||
                resolved == (uint8_t)(VMR_FLIST_CH1 + armed_ch)) {
                s->key_event_flags |= 0x01u;
                return 1u; /* MULTI, arming key, or cross-surface same channel stops cleanly */
            }
        }
        return 0u;
    }

    if (phase == 0u || phase == 3u) {
        s->notice_ticks = 0u;
        s->arm_hold_active = 0u;
    }

    if (phase == 0u) {
        s->pending_press = 0u;
        /* If stock one-shot DVS playback is already active, pass through so press stops it immediately. */
        if ((s->dvs_dsp_ack_flags & 0x80u) != 0u) return 0u;
        if (s->panel_aux_popup_timer != 0u || s->softkey_focus_timer != 0u) return 0u;
        if ((s->cw_edit_and_list_flags & 0x80u) != 0u) return 0u;
        if ((s->dvs_status_flags & 0xc0u) != 0u) return 0u;
        if ((s->operating_mode & 0x0fu) >= 2u) return 0u;

        /* Clean operating screen: front-panel A/B/C (CH1..CH5) or FH-2 1..5 */
        if ((s->panel_popup_screen_flags & 0xf8u) != 0u) return 0u;
        if ((s->panel_list_screen_flags & 0xd0u) != 0u) return 0u;
        if ((s->radio_mode_flags & 0x89u) != 0u) return 0u;
        if ((s->panel_test_mode_flags & 0x08u) != 0u) return 0u;
        if ((s->panel_special_mode_flags & 0x82u) != 0u) return 0u;
        if ((s->tuner_active_flags & 0x02u) != 0u) return 0u;
        if ((s->vfo_temp_and_tx_flags & 0x40u) != 0u) return 0u;
        if ((s->quick_dial_rounding_flags & FT891_GUARD_DIRECT_FREQ) != 0u) return 0u;
        uint8_t fid = ft891_key_resolve_flist_id(
            key,
            s->soft_key_assignments,
            s->quick_dial_rounding_flags
        );
        if (fid < VMR_FLIST_CH1 || fid > VMR_FLIST_CH5) return 0u;
        s->pending_press = 1u;
        s->pending_key = key;
        s->pending_ch = (uint8_t)(fid - VMR_FLIST_CH1);
        return 1u;
    }

    if (phase == 1u && s->pending_press && key == s->pending_key) {
        uint8_t ch = s->pending_ch;
        s->pending_press = 0u;
        s->oneshot_calls++;
        s->last_oneshot_ch = ch;
        return 1u;
    }

    if (phase == 2u && s->pending_press && key == s->pending_key) {
        uint8_t ch = s->pending_ch;
        s->pending_press = 0u;
        s->key_event_flags |= 0x01u;
        (void)vmr_start_repeat(s, ch, key);
        return 1u;
    }

    if (phase == 5u && s->pending_press && key == s->pending_key) {
        s->pending_press = 0u;
        return 1u;
    }

    return 0u;
}

/* Key Bus turn[3] callback: cancel armed repeat on MULTI rotation, fall through. */
static inline uint8_t vmr_turn(vmr_state_t *s) {
    vmr_ensure_init(s);
    s->notice_ticks = 0u;
    if (s->state != VMR_STATE_IDLE) {
        vmr_abort(s);
    } else {
        s->arm_hold_active = 0u;
    }
    return 0u;
}

static inline int vmr_rx_restored(const vmr_state_t *s) {
    return s->tx_rx_seq_state == 0u &&
           (s->wait_display_flags & 0x80u) == 0u &&
           (s->io_phdr & 0x04u) == 0u &&
           (s->dvs_dsp_ack_flags & 0x80u) == 0u &&
           (s->mox_flags & 0x10u) == 0u;
}

/* Lifecycle Bus slot 1 callback (INIT=0, TICK=1, CANCEL=2, CLEANUP=3). */
static inline void vmr_lifecycle(vmr_state_t *s, uint8_t event) {
    if (event == VMR_EVENT_INIT) {
        vmr_reset_ram(s);
        return;
    }
    vmr_ensure_init(s);
    if (event == VMR_EVENT_CANCEL || event == VMR_EVENT_CLEANUP) {
        vmr_abort(s);
        s->pending_press = 0u;
        return;
    }
    if (event != VMR_EVENT_TICK) {
        return;
    }
    if (s->state == VMR_STATE_IDLE) {
        if (s->notice_ticks == 0u) return;
        if ((s->ssb_mode_option_flags & 0x02u) != 0u ||
            !vmr_common_guards_no_pb_ok(s) ||
            !vmr_start_guards_ok(s) ||
            vmr_any_other_key_down(s) != 0u) {
            s->notice_ticks = 0u;
            s->arm_hold_active = 0u;
            return;
        }
        if (--s->notice_ticks == 0u) {
            s->arm_hold_active = 0u;
        }
        return;
    }

    /* Continuous safety & context checks while armed. */
    if (vmr_any_other_key_down(s) != 0u) {
        vmr_abort(s);
        return;
    }

    if (!vmr_common_guards_ok(s) ||
        (s->operating_mode & 0x0fu) != s->snap_mode ||
        s->rx_hz != s->snap_rx_hz ||
        s->panel_enc1_raw != s->snap_enc1 ||
        (s->mox_flags & 0xe8u) != 0u ||
        (s->state == VMR_STATE_LISTEN && (s->mox_flags & 0xf8u) != 0u)) {
        vmr_abort(s);
        return;
    }

    switch (s->state) {
    case VMR_STATE_REQUEST_START:
        if (s->eof_seen == VMR_EOF_ERROR) {
            vmr_abort(s);
            return;
        }
        if (s->eof_seen == VMR_EOF_NORMAL) {
            s->eof_seen = VMR_EOF_NONE;
            s->state = VMR_STATE_WAIT_RX;
            s->phase_ticks = VMR_WAIT_RX_TIMEOUT_TICKS;
            return;
        }
        if ((s->dvs_dsp_ack_flags & 0x80u) == 0u ||
            s->dvs_channel_state != (uint8_t)(s->channel + 6u)) {
            vmr_abort(s);
            return;
        }
        if (s->tx_rx_seq_state == 3u && (s->wait_display_flags & 0x80u) != 0u) {
            s->state = VMR_STATE_PLAYING;
            s->phase_ticks = VMR_PLAY_TIMEOUT_TICKS;
            return;
        }
        if (s->phase_ticks == 0u || --s->phase_ticks == 0u) {
            vmr_abort(s);
        }
        return;

    case VMR_STATE_PLAYING:
        if (s->eof_seen == VMR_EOF_ERROR) {
            vmr_abort(s);
            return;
        }
        if (s->eof_seen == VMR_EOF_NORMAL) {
            s->eof_seen = VMR_EOF_NONE;
            s->state = VMR_STATE_WAIT_RX;
            s->phase_ticks = VMR_WAIT_RX_TIMEOUT_TICKS;
            return;
        }
        if ((s->dvs_dsp_ack_flags & 0x80u) == 0u ||
            s->dvs_channel_state != (uint8_t)(s->channel + 6u)) {
            /* Playback stopped without normal EOF (stop, timeout, or link reset). */
            vmr_abort(s);
            return;
        }
        if (s->phase_ticks == 0u || --s->phase_ticks == 0u) {
            vmr_abort(s);
        }
        return;

    case VMR_STATE_WAIT_RX:
        if (vmr_rx_restored(s)) {
            if (s->repeats_remaining == 0u) {
                vmr_abort(s);
                return;
            }
            uint16_t secs = vmr_effective_interval_seconds(s);
            if (secs == 0u) {
                vmr_abort(s);
                return;
            }
            s->state = VMR_STATE_LISTEN;
            s->listen_secs = secs;
            s->listen_sub = VMR_SUB_TICKS_PER_SEC;
            return;
        }
        if (s->phase_ticks == 0u || --s->phase_ticks == 0u) {
            vmr_abort(s);
        }
        return;

    case VMR_STATE_LISTEN:
        if ((s->dvs_dsp_ack_flags & 0x80u) != 0u || s->tx_rx_seq_state != 0u) {
            vmr_abort(s);
            return;
        }
        if (s->listen_sub > 0u) {
            s->listen_sub--;
        }
        if (s->listen_sub == 0u) {
            if (s->listen_secs > 0u) {
                s->listen_secs--;
            }
            if (s->listen_secs == 0u) {
                if (s->repeats_remaining == 0u || !vmr_can_start(s)) {
                    vmr_abort(s);
                    return;
                }
                if (s->repeats_remaining != VMR_REPEATS_INF) {
                    s->repeats_remaining--;
                }
                vmr_trigger_dvs(s, s->channel);
                return;
            }
            s->listen_sub = VMR_SUB_TICKS_PER_SEC;
        }
        return;

    default:
        vmr_abort(s);
        return;
    }
}

/*
 * Display Bus slot 5 callback (0x44314): writes the 6-char top-right PLAY
 * status banner (frame[163..168] = payload[162..167], frame[8] = payload[7]).
 * Returns 1 if written, 0 if untouched/yielded.
 */
static inline int vmr_display_frame(const vmr_state_t *s, uint8_t frame[183]) {
    if (frame[0] != 0x20u) return 0;
    if (s->magic != VMR_MAGIC || s->state > VMR_STATE_LISTEN) {
        return 0;
    }
    if (s->state == VMR_STATE_IDLE && s->notice_ticks == 0u) {
        return 0;
    }
    if ((s->radio_mode_flags & 0x80u) != 0u) return 0;
    if ((s->tuner_active_flags & 0x02u) != 0u) return 0;
    if ((s->rx_busy_flags & 0x04u) != 0u) return 0;            /* TOT */
    if ((s->apo_and_mem_banner_flags & 0x40u) != 0u) return 0; /* APO */
    if ((s->dvs_status_flags & 0xc0u) != 0u) return 0;         /* REC */
    if ((s->cw_mem_play_rec_flags & 0x60u) != 0u) return 0;    /* CW mem */

    uint8_t flags = frame[8]; /* payload[7] = op_overlay_flags */
    if ((flags & 0x10u) != 0u) return 0;
    if ((s->state == VMR_STATE_IDLE || s->state >= VMR_STATE_WAIT_RX) && (flags & 0x04u) != 0u) {
        return 0;
    }

    if (s->state == VMR_STATE_IDLE) {
        frame[163] = 'P';
        frame[164] = 'B';
        frame[165] = ' ';
        frame[166] = 'O';
        frame[167] = 'F';
        frame[168] = 'F';
    } else if (s->state == VMR_STATE_LISTEN) {
        uint16_t secs = s->listen_secs;
        if (secs >= 60u) {
            uint8_t mins = (uint8_t)(secs / 60u);
            uint8_t rem = (uint8_t)(secs % 60u);
            frame[163] = 'R';
            frame[164] = ' ';
            frame[165] = (uint8_t)('0' + mins);
            frame[166] = ':';
            frame[167] = (uint8_t)('0' + (rem / 10u));
            frame[168] = (uint8_t)('0' + (rem % 10u));
        } else {
            uint8_t tens = (uint8_t)(secs / 10u);
            uint8_t ones = (uint8_t)(secs % 10u);
            frame[163] = 'R';
            frame[164] = 'P';
            frame[165] = 'T';
            frame[166] = (tens == 0u) ? ' ' : (uint8_t)('0' + tens);
            frame[167] = (uint8_t)('0' + ones);
            frame[168] = 's';
        }
    } else {
        frame[163] = 'R';
        frame[164] = 'P';
        frame[165] = 'T';
        frame[166] = ' ';
        frame[167] = 'T';
        frame[168] = 'X';
    }
    frame[8] = (uint8_t)((flags & (uint8_t)~0x10u) | 0x04u);
    return 1;
}

#endif /* FT891_VOICE_REPEAT_H */
