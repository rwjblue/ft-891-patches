#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "voice_repeat.h"

static void init_op_frame(uint8_t frame[183], uint8_t overlay_flags, const char *top_right) {
    memset(frame, 0, 183);
    frame[0] = 0x20u;
    frame[8] = overlay_flags;
    memcpy(&frame[163], top_right, 6);
}

static vmr_state_t idle_ssb_radio(void) {
    vmr_state_t s = {0};
    memset(s.fram, 0xff, sizeof(s.fram)); /* erased FRAM */
    s.operating_mode = 1u;       /* USB */
    s.ssb_mode_option_flags = 0x02u; /* F-LIST PB (voice TX) enabled */
    s.rx_hz = 14250000u;
    s.panel_link_flags = 0x80u;
    s.dsp_link_flags = 0x80u;
    s.io_port2 = 0xffu;          /* all active-low PTT/CW pins idle */
    s.tx_band_allowed = 1u;
    vmr_lifecycle(&s, VMR_EVENT_INIT);
    assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_5S) == VMR_DELAY_5S);
    return s;
}

static void arm_from_softkey(vmr_state_t *s, uint8_t ch) {
    s->soft_key_assignments[0] = (uint8_t)(VMR_FLIST_CH1 + ch);
    assert(vmr_modal_key(s, VMR_KEY_A, 0u) == 1u);
    assert(vmr_modal_key(s, VMR_KEY_A, 2u) == 1u);
}

static void complete_one_cycle(vmr_state_t *s, uint16_t play_ticks, uint16_t rx_teardown_ticks) {
    /* Confirm TX */
    s->tx_rx_seq_state = 3u;
    s->wait_display_flags = 0x80u;
    s->io_phdr = 0x04u;
    vmr_lifecycle(s, VMR_EVENT_TICK);
    assert(s->state == VMR_STATE_PLAYING);

    for (uint16_t i = 0; i < play_ticks; ++i) {
        vmr_lifecycle(s, VMR_EVENT_TICK);
        assert(s->state == VMR_STATE_PLAYING);
    }

    /* DSP 0xC7 normal EOF (bit 0) -> stock mode_change_task clears DVS flags */
    s->dvs_dsp_ack_flags |= 0x01u;
    vmr_on_dvs_reply(s);
    s->dvs_dsp_ack_flags = 0u;
    s->dvs_channel_state = 0u;
    s->mox_flags &= (uint8_t)~0x10u;

    vmr_lifecycle(s, VMR_EVENT_TICK);
    assert(s->state == VMR_STATE_WAIT_RX);

    /* Teardown still in progress -> must NOT enter LISTEN yet */
    for (uint16_t i = 0; i < rx_teardown_ticks; ++i) {
        vmr_lifecycle(s, VMR_EVENT_TICK);
        assert(s->state == VMR_STATE_WAIT_RX);
    }

    /* RX restored */
    s->tx_rx_seq_state = 0u;
    s->wait_display_flags = 0u;
    s->io_phdr = 0u;
    vmr_lifecycle(s, VMR_EVENT_TICK);
    assert(s->state == VMR_STATE_LISTEN);
}

int main(void) {
    /* 1. Menu 19-18 VMR DELAY (19 presets) & Menu 19-19 VMR REPEATS (INF + 1..10) FRAM v2 + v1 migration */
    {
        vmr_state_t s = {0};
        memset(s.fram, 0xff, sizeof(s.fram));
        /* Erased FRAM -> defaults to delay 5s (4) and repeats INF (0) */
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);
        assert(s.fram_read_calls == 1u);
        assert(vmr_effective_interval_seconds(&s) == 5u);
        assert(vmr_get_repeat_limit(&s) == 0u);
        /* Subsequent GETs use RAM cache without re-reading FRAM */
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);
        assert(s.fram_read_calls == 1u);
        /* Out-of-range SET rejected for both items */
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_COUNT) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_SET, VMR_REPEATS_COUNT) == VMR_REPEATS_DEFAULT);
        /* Check all 19 delay presets (1s..10s in 1 s steps + 15s..5m) */
        const uint16_t expected_secs[VMR_DELAY_COUNT] = {
            1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 15u, 20u, 30u, 45u, 60u, 90u, 120u, 180u, 300u
        };
        for (uint8_t p = 0u; p < VMR_DELAY_COUNT; ++p) {
            assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, p) == p);
            assert(vmr_effective_interval_seconds(&s) == expected_secs[p]);
        }
        /* Check all 11 repeat presets (0=INF, 1..10) */
        for (uint8_t r = 0u; r < VMR_REPEATS_COUNT; ++r) {
            assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_SET, r) == r);
            assert(vmr_get_repeat_limit(&s) == r);
        }
        /* Persist 6s (5) + 3 repeats and 5m (18) + 5 repeats to v2 FRAM and reload after cold-boot RAM clear */
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_6S) == VMR_DELAY_6S);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_SET, 3u) == 3u);
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_COMMIT, 0u) == VMR_DELAY_6S);
        assert(s.fram[0] == VMR_FRAM_TAG_V2 && s.fram[1] == VMR_DELAY_6S &&
               s.fram[2] == 3u && s.fram[3] == vmr_fram_v2_checksum(VMR_DELAY_6S, 3u));
        s.cfg_magic = 0u; s.delay_preset = 0u; s.repeat_limit = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_6S);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == 3u);
        assert(vmr_effective_interval_seconds(&s) == 6u);

        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_5M) == VMR_DELAY_5M);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_SET, 5u) == 5u);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_COMMIT, 0u) == 5u);
        assert(s.fram_write_calls == 2u);
        assert(s.fram[0] == VMR_FRAM_TAG_V2 && s.fram[1] == VMR_DELAY_5M &&
               s.fram[2] == 5u && s.fram[3] == vmr_fram_v2_checksum(VMR_DELAY_5M, 5u));
        s.cfg_magic = 0u; s.delay_preset = 0u; s.repeat_limit = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_5M);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == 5u);
        assert(vmr_effective_interval_seconds(&s) == 300u);
        assert(vmr_get_repeat_limit(&s) == 5u);

        /* Corrupt v2 fields (out-of-range delay/repeats or bad checksum) -> fallback to defaults (5s, INF) */
        s.fram[1] = VMR_DELAY_COUNT; s.fram[2] = 2u; s.fram[3] = vmr_fram_v2_checksum(VMR_DELAY_COUNT, 2u);
        s.cfg_magic = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);

        s.fram[1] = VMR_DELAY_7S; s.fram[2] = VMR_REPEATS_COUNT; s.fram[3] = vmr_fram_v2_checksum(VMR_DELAY_7S, VMR_REPEATS_COUNT);
        s.cfg_magic = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);

        s.fram[1] = VMR_DELAY_5M; s.fram[2] = 5u; s.fram[3] = (uint8_t)(vmr_fram_v2_checksum(VMR_DELAY_5M, 5u) ^ 0x01u);
        s.cfg_magic = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);

        /* Backward-compatible v1 -> v2 migration across all 16 legacy presets */
        const uint8_t v1_to_v2[16] = {
            VMR_DELAY_1S, VMR_DELAY_2S, VMR_DELAY_3S, VMR_DELAY_4S, VMR_DELAY_5S,
            VMR_DELAY_8S, VMR_DELAY_10S, VMR_DELAY_15S, VMR_DELAY_20S, VMR_DELAY_30S,
            VMR_DELAY_45S, VMR_DELAY_60S, VMR_DELAY_90S, VMR_DELAY_2M, VMR_DELAY_3M, VMR_DELAY_5M
        };
        const uint16_t v1_secs[16] = {
            1u, 2u, 3u, 4u, 5u, 8u, 10u, 15u, 20u, 30u, 45u, 60u, 90u, 120u, 180u, 300u
        };
        for (uint8_t v1_idx = 0u; v1_idx < 16u; ++v1_idx) {
            uint8_t rep = (uint8_t)((v1_idx % 10u) + 1u);
            uint8_t packed = (uint8_t)((rep << 4) | v1_idx);
            s.fram[0] = VMR_FRAM_TAG_V1;
            s.fram[1] = VMR_FRAM_VER_V1;
            s.fram[2] = packed;
            s.fram[3] = (uint8_t)(~packed);
            s.cfg_magic = 0u;
            assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == v1_to_v2[v1_idx]);
            assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == rep);
            assert(vmr_effective_interval_seconds(&s) == v1_secs[v1_idx]);
            assert(vmr_get_repeat_limit(&s) == rep);
        }
        /* Corrupt v1 record (invalid repeats nibble >= 11 or bad complement) -> fallback to defaults */
        s.fram[0] = VMR_FRAM_TAG_V1; s.fram[1] = VMR_FRAM_VER_V1;
        s.fram[2] = 0xb6u; s.fram[3] = (uint8_t)(~0xb6u);
        s.cfg_magic = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);
        s.fram[2] = 0x35u; s.fram[3] = (uint8_t)((~0x35u) ^ 0x01u);
        s.cfg_magic = 0u;
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_DELAY_DEFAULT);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_DEFAULT);
    }

    /* 2. Cold boot / warm restart never armed */
    {
        vmr_state_t s = idle_ssb_radio();
        uint8_t frame[183];
        init_op_frame(frame, 0x00u, "      ");
        assert(s.state == VMR_STATE_IDLE);
        assert(vmr_display_frame(&s, frame) == 0);
        assert(frame[8] == 0x00u && memcmp(&frame[163], "      ", 6) == 0);
        s.magic = 0x1234u;
        s.state = VMR_STATE_LISTEN;
        assert(vmr_display_frame(&s, frame) == 0);
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE && s.magic == VMR_MAGIC);
    }

    /* 3. F-LIST stays 100% stock: MULTI and A/B/C inside F-LIST always pass through */
    {
        vmr_state_t s = idle_ssb_radio();
        s.panel_popup_screen_flags = 0x80u;
        s.soft_key_assignments[0] = VMR_FLIST_CH1;
        assert(vmr_modal_key(&s, VMR_KEY_MULTI, 0u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_MULTI, 1u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_MULTI, 2u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_A, 2u) == 0u);
        assert(s.state == VMR_STATE_IDLE);
    }

    /* 4. Three full cycles at 5 s interval: full RX gap starts only after RX restored */
    {
        vmr_state_t s = idle_ssb_radio();
        arm_from_softkey(&s, 2u); /* CH3 */
        assert(s.state == VMR_STATE_REQUEST_START);
        assert(s.dvs_play_calls == 1u && s.last_play_ch == 2u);
        assert(s.confirm_beeps == 1u);

        /* Top-right banner replaces stock PLAY with RPT TX (6-char, bit 2 set, bit 4 clear) */
        uint8_t frame[183];
        init_op_frame(frame, 0x04u, " PLAY ");
        assert(vmr_display_frame(&s, frame) == 1);
        assert((frame[8] & 0x14u) == 0x04u && memcmp(&frame[163], "RPT TX", 6) == 0);

        for (unsigned cycle = 0; cycle < 3; ++cycle) {
            complete_one_cycle(&s, 100u, 15u);
            assert(s.listen_secs == 5u && s.listen_sub == 100u);
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert((frame[8] & 0x14u) == 0x04u && memcmp(&frame[163], "RPT 5s", 6) == 0);

            for (unsigned tick = 0; tick < 499u; ++tick) {
                vmr_lifecycle(&s, VMR_EVENT_TICK);
                assert(s.state == VMR_STATE_LISTEN);
            }
            /* 500th tick triggers next cycle */
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_REQUEST_START);
            assert(s.dvs_play_calls == (uint16_t)(cycle + 2u));
            assert(s.last_play_ch == 2u);
        }

        /* Pressing MULTI cancels cleanly and stops DVS */
        assert(vmr_modal_key(&s, 0u, 0u) == 1u);
        assert(s.state == VMR_STATE_IDLE);
        assert(s.dvs_stop_calls == 1u);
        assert((s.mox_flags & 0x10u) == 0u);
    }

    /* 5. Idle ATAS selection (0xFF2054 bit 6) is allowed; active ATAS (0xB0) blocks */
    {
        vmr_state_t s = idle_ssb_radio();
        s.atas_active_and_tx_flags = 0x40u;
        arm_from_softkey(&s, 0u);
        assert(s.state == VMR_STATE_REQUEST_START);
        s.atas_active_and_tx_flags = 0xc0u; /* queued ATAS start */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE);
    }

    /* 5b. Stale FC-50 wait_tuner_flags bit 6 (0x40) is allowed; active bit 7 (0x80) blocks */
    {
        vmr_state_t s = idle_ssb_radio();
        s.wait_tuner_flags = 0x40u;
        arm_from_softkey(&s, 0u);
        assert(s.state == VMR_STATE_REQUEST_START);
        s.wait_tuner_flags = 0x80u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE);
    }

    /* 6. Refusal conditions on initial start */
    {
        vmr_state_t base = idle_ssb_radio();
        /* Out-of-the-box erased FRAM loads default 5s (preset 4) on first arm */
        vmr_state_t s = base;
        s.cfg_magic = 0u;
        memset(s.fram, 0xff, sizeof(s.fram));
        arm_from_softkey(&s, 0u); assert(s.state == VMR_STATE_REQUEST_START);
        assert(s.delay_preset == VMR_DELAY_DEFAULT);
        /* F-LIST PB off (local monitor only, no TX) -> error beep + brief PB OFF banner */
        s = base; s.ssb_mode_option_flags = 0x00u;
        s.debounced_key_matrix[0] = 0x04u; /* A held down at long-hold */
        arm_from_softkey(&s, 0u);
        assert(s.state == VMR_STATE_IDLE && s.error_beeps == 1u && s.dvs_play_calls == 0u);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS && s.arm_hold_active == 1u);
        /* Holding A after refusal does not clear PB OFF prematurely */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS - 1u);
        /* Releasing A clears arm_hold_active while keeping PB OFF visible */
        s.debounced_key_matrix[0] = 0x00u;
        assert(vmr_modal_key(&s, VMR_KEY_A, 5u) == 0u); /* final release passes without clearing */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.arm_hold_active == 0u && s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS - 2u);
        {
            uint8_t frame[183];
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert((frame[8] & 0x14u) == 0x04u && memcmp(&frame[163], "PB OFF", 6) == 0);
            /* Yields to pre-existing top-right status (bit 2), 5-char (bit 4), and TOT/APO/REC */
            init_op_frame(frame, 0x04u, " OTHER");
            assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " OTHER", 6) == 0);
            init_op_frame(frame, 0x14u, " TOT  ");
            assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " TOT  ", 6) == 0);
            s.rx_busy_flags = 0x04u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 0);
            s.rx_busy_flags = 0x00u;
        }
        /* Expires cleanly after remaining ticks */
        for (uint8_t i = 0; i < VMR_PB_OFF_NOTICE_TICKS - 2u; ++i) {
            vmr_lifecycle(&s, VMR_EVENT_TICK);
        }
        assert(s.notice_ticks == 0u);
        /* Clears immediately on key press, MULTI turn, PB ON, mode change, or TX */
        s = base; s.ssb_mode_option_flags = 0x00u; arm_from_softkey(&s, 0u);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS);
        assert(vmr_modal_key(&s, VMR_KEY_MULTI, 0u) == 0u && s.notice_ticks == 0u);

        s = base; s.ssb_mode_option_flags = 0x00u; arm_from_softkey(&s, 0u);
        vmr_turn(&s); assert(s.notice_ticks == 0u);

        s = base; s.ssb_mode_option_flags = 0x00u; arm_from_softkey(&s, 0u);
        s.ssb_mode_option_flags = 0x02u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.notice_ticks == 0u);
        /* Once PB is ON, repeat arms immediately */
        arm_from_softkey(&s, 0u); assert(s.state == VMR_STATE_REQUEST_START);

        s = base; s.ssb_mode_option_flags = 0x00u; arm_from_softkey(&s, 0u);
        s.operating_mode = 2u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.notice_ticks == 0u);

        s = base; s.ssb_mode_option_flags = 0x00u; arm_from_softkey(&s, 0u);
        s.tx_rx_seq_state = 1u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.notice_ticks == 0u);

        /* SPLIT (with PB ON or PB OFF) -> error beep only, NO PB OFF banner */
        s = base; s.proc_eq_and_split_flags = 0x10u;
        arm_from_softkey(&s, 0u); assert(s.state == VMR_STATE_IDLE && s.error_beeps == 1u && s.notice_ticks == 0u);
        s = base; s.ssb_mode_option_flags = 0x00u; s.proc_eq_and_split_flags = 0x10u;
        arm_from_softkey(&s, 0u); assert(s.state == VMR_STATE_IDLE && s.error_beeps == 1u && s.notice_ticks == 0u);
        /* Out of TX band (PB ON) -> error beep only, NO PB OFF banner */
        s = base; s.tx_band_allowed = 0u;
        arm_from_softkey(&s, 0u); assert(s.state == VMR_STATE_IDLE && s.error_beeps == 1u && s.notice_ticks == 0u);
        /* CW mode -> soft key A passes straight through to stock */
        s = base; s.operating_mode = 2u; s.soft_key_assignments[0] = VMR_FLIST_CH1;
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 0u);
        /* Recording armed -> passes through to stock */
        s = base; s.dvs_status_flags = 0x40u; s.soft_key_assignments[0] = VMR_FLIST_CH1;
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 0u);
    }

    /* 7. Manual Mic PTT during PLAYING and during LISTEN cancels without clobbering PTT */
    {
        vmr_state_t s = idle_ssb_radio();
        arm_from_softkey(&s, 0u);
        s.tx_rx_seq_state = 3u; s.wait_display_flags = 0x80u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_PLAYING);
        s.io_port2 &= (uint8_t)~0x80u; /* Mic PTT low */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE);
        assert(s.dvs_stop_calls == 1u);
        assert((s.io_port2 & 0x80u) == 0u); /* PTT untouched */

        /* Also during LISTEN (no stray dvs_stop_and_clear when DVS is idle) */
        s = idle_ssb_radio();
        arm_from_softkey(&s, 0u);
        complete_one_cycle(&s, 10u, 2u);
        assert(s.state == VMR_STATE_LISTEN);
        s.io_port2 &= (uint8_t)~0x80u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE);
        assert(s.dvs_stop_calls == 0u);
    }

    /* 8. Empty slot (0xC7 ch|0x40 -> bit 1), wrong channel notification, timeout, faults, session cap */
    {
        /* Empty slot */
        vmr_state_t s = idle_ssb_radio();
        arm_from_softkey(&s, 1u);
        s.dvs_dsp_ack_flags |= 0x02u;
        vmr_on_dvs_reply(&s);
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE);

        /* Wrong channel notification ignored */
        s = idle_ssb_radio();
        arm_from_softkey(&s, 1u);
        s.dvs_channel_state = 6u; /* CH1, not our CH2 (7) */
        s.dvs_dsp_ack_flags |= 0x01u;
        vmr_on_dvs_reply(&s);
        assert(s.eof_seen == VMR_EOF_NONE);

        /* Start timeout */
        s = idle_ssb_radio();
        arm_from_softkey(&s, 0u);
        for (uint16_t i = 0; i < VMR_START_TIMEOUT_TICKS; ++i) {
            vmr_lifecycle(&s, VMR_EVENT_TICK);
        }
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* Context drift: VFO dial, frequency, mode, MULTI turn, DSP link drop */
        s = idle_ssb_radio(); arm_from_softkey(&s, 0u); s.panel_enc1_raw++; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.state == VMR_STATE_IDLE);
        s = idle_ssb_radio(); arm_from_softkey(&s, 0u); s.rx_hz += 100u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.state == VMR_STATE_IDLE);
        s = idle_ssb_radio(); arm_from_softkey(&s, 0u); s.operating_mode = 0u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.state == VMR_STATE_IDLE);
        s = idle_ssb_radio(); arm_from_softkey(&s, 0u); vmr_turn(&s); assert(s.state == VMR_STATE_IDLE);
        s = idle_ssb_radio(); arm_from_softkey(&s, 0u); s.dsp_link_flags = 0u; vmr_lifecycle(&s, VMR_EVENT_TICK); assert(s.state == VMR_STATE_IDLE);

        /* Live per-second countdown formatting: R 5:00 / R 4:59 / R 1:00 / RPT59s / RPT10s / RPT 1s */
        s = idle_ssb_radio();
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_5M) == VMR_DELAY_5M);
        arm_from_softkey(&s, 4u);
        complete_one_cycle(&s, 2000u, 1u); /* full 20 s slot */
        assert(s.listen_secs == 300u);
        {
            uint8_t frame[183];
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert((frame[8] & 0x14u) == 0x04u && memcmp(&frame[163], "R 5:00", 6) == 0);

            s.listen_secs = 299u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "R 4:59", 6) == 0);

            s.listen_secs = 90u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "R 1:30", 6) == 0);

            s.listen_secs = 60u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "R 1:00", 6) == 0);

            s.listen_secs = 59u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "RPT59s", 6) == 0);

            s.listen_secs = 10u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "RPT10s", 6) == 0);

            s.listen_secs = 1u;
            init_op_frame(frame, 0x00u, "      ");
            assert(vmr_display_frame(&s, frame) == 1);
            assert(memcmp(&frame[163], "RPT 1s", 6) == 0);
        }

        /* Default INF (19-19 = 0): continues past 10 repeats (12 repeats = 13 plays) until cancelled */
        s = idle_ssb_radio();
        assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_30S) == VMR_DELAY_30S);
        assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_GET, 0u) == VMR_REPEATS_INF_OPT);
        arm_from_softkey(&s, 0u);
        assert(s.repeats_remaining == VMR_REPEATS_INF);
        for (unsigned r = 0; r < 12u; ++r) {
            complete_one_cycle(&s, 2000u, 5u);
            assert(s.state == VMR_STATE_LISTEN && s.listen_secs == 30u);
            for (unsigned t = 0; t < 3000u; ++t) {
                vmr_lifecycle(&s, VMR_EVENT_TICK);
            }
            assert(s.state == VMR_STATE_REQUEST_START);
        }
        assert(s.dvs_play_calls == 13u && s.repeats_remaining == VMR_REPEATS_INF);
        /* Operator key press cancels cleanly */
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 1u);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* Finite repeat counts (19-19 = 1 and 19-19 = 3) stop cleanly after N repeats (N+1 plays) */
        const uint8_t finite_counts[2] = { 1u, 3u };
        for (unsigned ci = 0; ci < 2u; ++ci) {
            uint8_t n = finite_counts[ci];
            s = idle_ssb_radio();
            assert(vmr_delay_menu_ops(&s, VMR_MB_OP_SET, VMR_DELAY_1S) == VMR_DELAY_1S);
            assert(vmr_repeats_menu_ops(&s, VMR_MB_OP_SET, n) == n);
            arm_from_softkey(&s, 0u);
            assert(s.repeats_remaining == n);
            for (unsigned r = 0; r < n; ++r) {
                complete_one_cycle(&s, 50u, 2u);
                assert(s.state == VMR_STATE_LISTEN && s.listen_secs == 1u);
                for (unsigned t = 0; t < 100u; ++t) {
                    vmr_lifecycle(&s, VMR_EVENT_TICK);
                }
                assert(s.state == VMR_STATE_REQUEST_START);
            }
            assert(s.dvs_play_calls == (uint16_t)(1u + n) && s.repeats_remaining == 0u);
            /* Final play completes -> RX recovers -> auto-disarms straight to IDLE (no trailing listen) */
            s.tx_rx_seq_state = 3u; s.wait_display_flags = 0x80u; s.io_phdr = 0x04u;
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_PLAYING);
            s.dvs_dsp_ack_flags |= 0x01u; vmr_on_dvs_reply(&s);
            s.dvs_dsp_ack_flags = 0u; s.dvs_channel_state = 0u; s.mox_flags &= (uint8_t)~0x10u;
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_WAIT_RX);
            s.tx_rx_seq_state = 0u; s.wait_display_flags = 0u; s.io_phdr = 0u;
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_IDLE);
            assert(s.dvs_play_calls == (uint16_t)(1u + n));
        }

        /* 25 s per-play DSP watchdog still aborts cleanly if EOF never arrives */
        s = idle_ssb_radio();
        arm_from_softkey(&s, 0u);
        s.tx_rx_seq_state = 3u; s.wait_display_flags = 0x80u; s.io_phdr = 0x04u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_PLAYING);
        for (uint16_t t = 0; t < VMR_PLAY_TIMEOUT_TICKS; ++t) {
            vmr_lifecycle(&s, VMR_EVENT_TICK);
        }
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);
    }

    /* 9. Elecraft-style soft keys A/B/C assigned to CH1..CH5: short=once, long=repeat, tap=stop */
    {
        const uint8_t sk_keys[3] = { VMR_KEY_A, VMR_KEY_B, VMR_KEY_C };
        for (int slot = 0; slot < 3; ++slot) {
            vmr_state_t s = idle_ssb_radio();
            s.soft_key_assignments[slot] = (uint8_t)(VMR_FLIST_CH1 + slot);

            /* Short tap -> stock one-shot */
            assert(vmr_modal_key(&s, sk_keys[slot], 0u) == 1u);
            assert(s.dvs_play_calls == 0u && s.oneshot_calls == 0u);
            assert(vmr_modal_key(&s, sk_keys[slot], 1u) == 1u);
            assert(s.oneshot_calls == 1u && s.last_oneshot_ch == (uint8_t)slot);
            assert(s.state == VMR_STATE_IDLE);

            /* Long hold -> arms repeat */
            assert(vmr_modal_key(&s, sk_keys[slot], 0u) == 1u);
            assert(vmr_modal_key(&s, sk_keys[slot], 2u) == 1u);
            assert(s.state == VMR_STATE_REQUEST_START);
            assert(s.dvs_play_calls == 1u && s.last_play_ch == (uint8_t)slot);

            /* Tapping the same soft key stops cleanly without firing one-shot */
            assert(vmr_modal_key(&s, sk_keys[slot], 0u) == 1u);
            assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);
            assert(s.oneshot_calls == 1u);

            /* While F-LIST is open, A/B/C must pass through (keep soft-key assignment stock!) */
            s.panel_popup_screen_flags = 0x80u;
            assert(vmr_modal_key(&s, sk_keys[slot], 0u) == 0u);

            /* While a stock one-shot is already playing, A/B/C passes through for instant stop */
            s.panel_popup_screen_flags = 0x00u;
            s.dvs_dsp_ack_flags = 0x80u;
            assert(vmr_modal_key(&s, sk_keys[slot], 0u) == 0u);
        }

        /* Non-CH soft key (e.g. TNR = 0) passes straight through */
        vmr_state_t s = idle_ssb_radio();
        s.soft_key_assignments[0] = 0u;
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 0u);
    }

    /* 10. Debounced key matrix cancels even when an earlier modal_key slot consumes the key */
    {
        vmr_state_t s = idle_ssb_radio();
        s.debounced_key_matrix[0] = 0x04u; /* A still held at long-hold */
        arm_from_softkey(&s, 0u);
        assert(s.state == VMR_STATE_REQUEST_START);
        /* Holding A after confirmation must NOT cancel repeat */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_REQUEST_START);
        /* Releasing A clears arm_hold_active without cancelling */
        s.debounced_key_matrix[0] = 0x00u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_REQUEST_START && s.arm_hold_active == 0u);
        /* Pressing B (e.g. bound to Menu/MODS in softkey-pages slot 3) cancels on tick */
        s.debounced_key_matrix[0] = 0x08u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* Pressing a second key while A is still held also cancels immediately */
        s = idle_ssb_radio();
        s.debounced_key_matrix[0] = 0x04u;
        arm_from_softkey(&s, 0u);
        s.debounced_key_matrix[0] = 0x0cu; /* A + B */
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* Mic keypad press (byte 2) cancels immediately too */
        s = idle_ssb_radio();
        arm_from_softkey(&s, 0u);
        s.debounced_key_matrix[2] = 0x01u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);
    }

    /* 11. Display Bus top-right banner yields to TOT/APO/REC/CW/alignment/scope/foreign */
    {
        vmr_state_t base = idle_ssb_radio();
        arm_from_softkey(&base, 0u);
        uint8_t frame[183];

        /* Non-0x20 opcode untouched */
        init_op_frame(frame, 0x00u, "      ");
        frame[0] = 0x43u;
        assert(vmr_display_frame(&base, frame) == 0);
        assert(frame[8] == 0x00u && memcmp(&frame[163], "      ", 6) == 0);

        /* TOT blink-off (bit 2 set, bit 4 clear, spaces) must not be overwritten */
        vmr_state_t s = base;
        s.rx_busy_flags = 0x04u;
        init_op_frame(frame, 0x04u, "      ");
        assert(vmr_display_frame(&s, frame) == 0);
        assert(memcmp(&frame[163], "      ", 6) == 0);

        /* APO blink-off must not be overwritten */
        s = base;
        s.apo_and_mem_banner_flags = 0x40u;
        init_op_frame(frame, 0x04u, "      ");
        assert(vmr_display_frame(&s, frame) == 0);
        assert(memcmp(&frame[163], "      ", 6) == 0);

        /* REC / CW mem / alignment / scope / 5-char bit 4 all yield */
        s = base; s.dvs_status_flags = 0x80u;
        init_op_frame(frame, 0x14u, " REC  ");
        assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " REC  ", 6) == 0);

        s = base; s.cw_mem_play_rec_flags = 0x20u;
        init_op_frame(frame, 0x04u, " PLAY ");
        assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " PLAY ", 6) == 0);

        s = base; s.radio_mode_flags = 0x80u;
        init_op_frame(frame, 0x04u, " 13.8V");
        assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " 13.8V", 6) == 0);

        s = base; s.tuner_active_flags = 0x02u;
        init_op_frame(frame, 0x00u, "      ");
        assert(vmr_display_frame(&s, frame) == 0 && frame[8] == 0x00u);

        init_op_frame(frame, 0x14u, " TOT  ");
        assert(vmr_display_frame(&base, frame) == 0 && memcmp(&frame[163], " TOT  ", 6) == 0);

        /* WAIT_RX and LISTEN yield to any pre-existing top-right status (bit 2 set) */
        s = base;
        complete_one_cycle(&s, 10u, 2u);
        assert(s.state == VMR_STATE_LISTEN);
        init_op_frame(frame, 0x04u, " 13.8V");
        assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " 13.8V", 6) == 0);
        s.state = VMR_STATE_WAIT_RX;
        init_op_frame(frame, 0x04u, " OTHER");
        assert(vmr_display_frame(&s, frame) == 0 && memcmp(&frame[163], " OTHER", 6) == 0);
        /* WAIT_RX with free top-right shows RPT TX (flicker-free teardown) */
        init_op_frame(frame, 0x00u, "      ");
        assert(vmr_display_frame(&s, frame) == 1);
        assert((frame[8] & 0x14u) == 0x04u && memcmp(&frame[163], "RPT TX", 6) == 0);
    }

    /* 12. FH-2 remote keypad 1..5 (0x10..0x14): short=once, long=repeat, byte-2 hold mask,
     *     cross-surface cancel, PB OFF hold, and stock pass-throughs (MEM, direct freq, CW, other FH-2) */
    {
        /* Standalone FH-2 works for all 5 channels even with A/B/C bound to non-CH functions */
        for (uint8_t ch = 0u; ch < 5u; ++ch) {
            vmr_state_t s = idle_ssb_radio();
            uint8_t key = (uint8_t)(VMR_KEY_FH2_1 + ch);
            uint8_t bit = (uint8_t)(1u << ch);
            s.soft_key_assignments[0] = 0u; /* TNR */
            s.soft_key_assignments[1] = 1u; /* VOX */
            s.soft_key_assignments[2] = 3u; /* MON */

            /* Short tap -> stock one-shot on release */
            assert(vmr_modal_key(&s, key, 0u) == 1u);
            assert(s.oneshot_calls == 0u && s.dvs_play_calls == 0u);
            assert(vmr_modal_key(&s, key, 1u) == 1u);
            assert(s.oneshot_calls == 1u && s.last_oneshot_ch == ch && s.state == VMR_STATE_IDLE);

            /* Second press while stock one-shot active -> pass through to stop immediately */
            s.dvs_dsp_ack_flags = 0x80u;
            assert(vmr_modal_key(&s, key, 0u) == 0u);
            s.dvs_dsp_ack_flags = 0x00u;

            /* Long hold -> arms repeat; holding FH-2 bit in byte 2 stays armed across ticks */
            s.debounced_key_matrix[2] = bit;
            assert(vmr_modal_key(&s, key, 0u) == 1u);
            assert(vmr_modal_key(&s, key, 2u) == 1u);
            assert(s.state == VMR_STATE_REQUEST_START && s.channel == ch);
            assert(s.arm_hold_active == 1u && s.dvs_play_calls == 1u && s.last_play_ch == ch);
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_REQUEST_START && s.arm_hold_active == 1u);

            /* Pressing a second key while FH-2 key still held cancels immediately */
            s.debounced_key_matrix[0] = 0x04u; /* front-panel A */
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

            /* Re-arm, release FH-2 key -> clears arm_hold_active, stays armed; re-tap cancels & consumes */
            s.debounced_key_matrix[0] = 0x00u;
            s.debounced_key_matrix[2] = bit;
            assert(vmr_modal_key(&s, key, 0u) == 1u);
            assert(vmr_modal_key(&s, key, 2u) == 1u);
            s.debounced_key_matrix[2] = 0x00u;
            vmr_lifecycle(&s, VMR_EVENT_TICK);
            assert(s.state == VMR_STATE_REQUEST_START && s.arm_hold_active == 0u);
            assert(vmr_modal_key(&s, key, 0u) == 1u);
            assert(s.state == VMR_STATE_IDLE && s.oneshot_calls == 1u);
        }

        /* Cross-surface cancel: arm on FH-2 1 (CH1), tap front-panel [A]=CH1 -> consumes cleanly;
         * arm on front-panel [A]=CH1, tap FH-2 1 -> consumes cleanly;
         * arm on FH-2 1 (CH1), tap FH-2 2 (CH2) -> cancels and passes through! */
        vmr_state_t s = idle_ssb_radio();
        s.soft_key_assignments[0] = VMR_FLIST_CH1;
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 1u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 2u) == 1u);
        assert(s.state == VMR_STATE_REQUEST_START && s.channel == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_A, 0u) == 1u);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u && s.oneshot_calls == 0u);

        s = idle_ssb_radio();
        s.soft_key_assignments[0] = VMR_FLIST_CH1;
        arm_from_softkey(&s, 0u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 1u);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u && s.oneshot_calls == 0u);

        s = idle_ssb_radio();
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 1u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 2u) == 1u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_2, 0u) == 0u); /* different channel passes through */
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* FH-2 long-hold with PB OFF keeps PB OFF banner alive while FH-2 key stays held */
        s = idle_ssb_radio();
        s.ssb_mode_option_flags = 0x00u;
        s.debounced_key_matrix[2] = 0x08u; /* FH-2 button 4 (0x13) */
        assert(vmr_modal_key(&s, VMR_KEY_FH2_4, 0u) == 1u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_4, 2u) == 1u);
        assert(s.state == VMR_STATE_IDLE && s.error_beeps == 1u && s.dvs_play_calls == 0u);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS && s.arm_hold_active == 1u);
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS - 1u && s.arm_hold_active == 1u);
        s.debounced_key_matrix[2] = 0x00u;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.notice_ticks == VMR_PB_OFF_NOTICE_TICKS - 2u && s.arm_hold_active == 0u);

        /* Direct frequency entry (quick_dial_rounding_flags bit 6 = 0x40):
         * FH-2 1..5 passes straight through to stock, and entering direct freq aborts armed repeat. */
        s = idle_ssb_radio();
        s.quick_dial_rounding_flags = FT891_GUARD_DIRECT_FREQ;
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_5, 0u) == 0u);
        assert(ft891_key_resolve_flist_id(VMR_KEY_FH2_1, s.soft_key_assignments, s.quick_dial_rounding_flags) == FT891_FLIST_NONE);

        s = idle_ssb_radio();
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 1u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 2u) == 1u);
        s.quick_dial_rounding_flags = FT891_GUARD_DIRECT_FREQ;
        vmr_lifecycle(&s, VMR_EVENT_TICK);
        assert(s.state == VMR_STATE_IDLE && s.dvs_stop_calls == 1u);

        /* FH-2 MEM recording (dvs_status_flags bit 6), CW mode, and other FH-2 keys pass through */
        s = idle_ssb_radio();
        s.dvs_status_flags = 0x40u;
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 0u);

        s = idle_ssb_radio();
        s.operating_mode = 2u; /* CW-L */
        assert(vmr_modal_key(&s, VMR_KEY_FH2_1, 0u) == 0u);

        s = idle_ssb_radio();
        assert(vmr_modal_key(&s, VMR_KEY_FH2_MEM, 0u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_ENT, 0u) == 0u);
        assert(vmr_modal_key(&s, VMR_KEY_FH2_DEC, 0u) == 0u);

        /* Defensive check: ft891_key_any_other_down_32 handles out-of-range key >= 32 fail-closed */
        uint8_t m[4] = { 0u, 0u, 0u, 0x80u };
        uint8_t act = 1u;
        assert(ft891_key_any_other_down_32(m, 32u, &act) == 0x80u && act == 0u);
        /* Valid key 31 (byte 3 bit 7) is masked when held */
        act = 1u;
        assert(ft891_key_any_other_down_32(m, 31u, &act) == 0u && act == 1u);
    }

    puts("voice-memory-repeat host C tests: 12/12 passed");
    return 0;
}
