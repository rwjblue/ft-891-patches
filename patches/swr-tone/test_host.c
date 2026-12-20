/* Host C99 unit tests for patches/swr-tone/swr_tone.h. */
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

#include "swr_tone.h"

static SwrToneEnv make_active_env(uint8_t owner) {
    SwrToneEnv e;
    memset(&e, 0, sizeof(e));
    e.fram[0] = ST_FRAM_MAGIC;
    e.fram[1] = 1u;
    e.tx_bus.abi_main = 0x5401u;
    e.tx_bus.abi_sweep = 0x5301u;
    if (owner == 1u) {
        e.tx_bus.quick_tune_status = 3u;
    } else if (owner == 2u) {
        e.tx_bus.sweep_status = 3u;
    }
    e.rx.tx_rx_seq_state = 3u;
    e.rx.wait_display_flags = 0x80u;
    e.rx.io_phdr = 0x04u;
    e.tick_elapsed_delta = 10u;
    e.dial_motion_flags = 0x01u;
    e.power_group = 2u;
    e.scale_low = 128u;
    e.scale_mid = 128u;
    e.scale_high = 128u;
    e.forward = 100u;
    e.reflected = 20u; /* 1.5:1 */
    e.menu_beep_level = 50u;
    return e;
}

static void settle_and_start(SwrToneEnv *e) {
    st_tick_body(e); /* IDLE -> SETTLING */
    assert(e->state == ST_STATE_SETTLING);
    st_tick_body(e); /* 10 ms */
    assert(e->state == ST_STATE_SETTLING);
    st_tick_body(e); /* 20 ms */
    assert(e->state == ST_STATE_SETTLING);
    st_tick_body(e); /* 30 ms -> PLAYING */
    assert(e->state == ST_STATE_PLAYING);
}

static void test_lut_exactness_and_clamping(void) {
    const uint16_t expected_lut[31] = {
        0x0b56u, 0x0ba2u, 0x0befu, 0x0c3fu, 0x0c91u, 0x0ce5u, 0x0d3bu, 0x0d94u,
        0x0deeu, 0x0e4cu, 0x0eabu, 0x0f0du, 0x0f72u, 0x0fd9u, 0x1043u, 0x10b0u,
        0x111fu, 0x1192u, 0x1207u, 0x127fu, 0x12fbu, 0x137au, 0x13fcu, 0x1482u,
        0x150bu, 0x1597u, 0x1628u, 0x16bcu, 0x1754u, 0x17f0u, 0x1890u,
    };
    for (unsigned i = 0; i < 31u; ++i) {
        assert(kStPitchLut[i] == expected_lut[i]);
        assert(st_pitch_for_swr10((uint8_t)(10u + i)) == expected_lut[i]);
        if (i > 0u) {
            assert(kStPitchLut[i] > kStPitchLut[i - 1u]);
        }
    }
    assert(st_step_to_hz(st_pitch_for_swr10(10u)) == 480u);
    assert(st_step_to_hz(st_pitch_for_swr10(15u)) == 546u);
    assert(st_step_to_hz(st_pitch_for_swr10(20u)) == 621u);
    assert(st_step_to_hz(st_pitch_for_swr10(25u)) == 707u);
    assert(st_step_to_hz(st_pitch_for_swr10(30u)) == 804u);
    assert(st_step_to_hz(st_pitch_for_swr10(40u)) == 1040u);
    assert(st_pitch_for_swr10(99u) == 0x1890u);
    assert(st_pitch_for_swr10(0u) == 0x0b56u);
}

static void test_slew_convergence(void) {
    /* Upward slew from 480 Hz to 1040 Hz must converge monotonically to exact target. */
    uint16_t cur = 0x0b56u;
    uint16_t target = 0x1890u;
    for (unsigned step = 0; step < 16u; ++step) {
        uint16_t next = st_slew_step(cur, target);
        assert(next >= cur && next <= target);
        cur = next;
    }
    assert(cur == target);

    /* Downward slew from 1040 Hz to 480 Hz must converge monotonically to exact target. */
    cur = 0x1890u;
    target = 0x0b56u;
    for (unsigned step = 0; step < 16u; ++step) {
        uint16_t next = st_slew_step(cur, target);
        assert(next <= cur && next >= target);
        cur = next;
    }
    assert(cur == target);

    /* |diff| == 1 snaps immediately in both directions. */
    assert(st_slew_step(0x1000u, 0x1001u) == 0x1001u);
    assert(st_slew_step(0x1001u, 0x1000u) == 0x1000u);
    assert(st_slew_step(0x1000u, 0x1000u) == 0x1000u);
}

static void test_cold_boot_and_chord_toggle_and_toast(void) {
    SwrToneEnv e;
    memset(&e, 0, sizeof(e));
    e.fram[0] = 0xffu;
    e.fram[1] = 0xffu;
    e.tx_bus.abi_main = 0x5401u;
    e.tx_bus.abi_sweep = 0x5301u;
    e.dial_motion_flags = 0x01u;

    /* Erased FRAM defaults OFF. */
    st_ensure_loaded(&e);
    assert(e.ram_magic == ST_RAM_MAGIC);
    assert(e.enabled == 0u);
    assert(e.fram_reads == 1u);

    /* Corrupt value > 1 also defaults OFF. */
    e.ram_magic = 0u;
    e.fram[0] = ST_FRAM_MAGIC;
    e.fram[1] = 2u;
    st_ensure_loaded(&e);
    assert(e.enabled == 0u);

    /* [F]+[A>M] toggles ON, persists FRAM, beeps, and arms 150-tick toast. */
    assert(st_f_chord(&e) == 1u);
    assert(e.enabled == 1u);
    assert(e.fram[0] == ST_FRAM_MAGIC && e.fram[1] == 1u);
    assert(e.fram_writes == 1u);
    assert(e.beep_click_calls == 1u);
    assert(e.toast_ticks == ST_TOAST_TICKS);

    /* Display Bus Slot 3 renders ON toast when clear. */
    uint8_t frame[183];
    memset(frame, 0, sizeof(frame));
    frame[0] = 0x20u;
    st_toast_frame(&e, frame);
    assert((frame[8] & 0x01u) == 0x01u);
    assert(memcmp(&frame[125], "   SWR TONE         ON      ", 28u) == 0);

    /* Yields when any overlay bit in 0x67 is already set. */
    const uint8_t masks[5] = {0x01u, 0x02u, 0x04u, 0x20u, 0x40u};
    for (unsigned i = 0; i < 5u; ++i) {
        memset(frame, 0, sizeof(frame));
        frame[0] = 0x20u;
        frame[8] = masks[i];
        st_toast_frame(&e, frame);
        assert(frame[8] == masks[i]);
        assert(frame[125] == 0u);
    }

    /* Toggling OFF renders OFF toast and timer still counts down to 0 when disabled! */
    assert(st_f_chord(&e) == 1u);
    assert(e.enabled == 0u);
    assert(e.fram[1] == 0u);
    assert(e.toast_ticks == ST_TOAST_TICKS);
    memset(frame, 0, sizeof(frame));
    frame[0] = 0x20u;
    st_toast_frame(&e, frame);
    assert(memcmp(&frame[125], "   SWR TONE        OFF      ", 28u) == 0);

    for (unsigned i = 0; i < ST_TOAST_TICKS; ++i) {
        st_tick_body(&e);
    }
    assert(e.toast_ticks == 0u);
    memset(frame, 0, sizeof(frame));
    frame[0] = 0x20u;
    st_toast_frame(&e, frame);
    assert(frame[8] == 0u);

    /* Chord refused during TX, menus, popups, scope, ATAS, FC-50, or busy tx-bus. */
    e.rx.wait_display_flags = 0x80u;
    assert(st_f_chord(&e) == 0u);
    e.rx.wait_display_flags = 0u;

    static const uint8_t allowed_modes[] = {0x02u, 0x04u, 0x06u};
    for (size_t i = 0; i < sizeof(allowed_modes); ++i) {
        e.rx.radio_mode_flags = allowed_modes[i]; /* sticky/stale post-Menu-edit bits allowed */
        assert(st_f_chord(&e) == 1u);
        assert(e.enabled == 1u);
        assert(st_f_chord(&e) == 1u);
        assert(e.enabled == 0u);
    }

    static const uint8_t blocked_modes[] = {0x01u, 0x08u, 0x0cu, 0x80u};
    for (size_t i = 0; i < sizeof(blocked_modes); ++i) {
        e.rx.radio_mode_flags = blocked_modes[i];
        assert(st_f_chord(&e) == 0u);
    }
    e.rx.radio_mode_flags = 0u;

    /* Stale FC-50 wait_tuner_flags bit 6 (0x40) is allowed; active bit 7 (0x80) blocks. */
    e.rx.wait_tuner_flags = 0x40u;
    assert(st_f_chord(&e) == 1u);
    assert(st_f_chord(&e) == 1u);
    e.rx.wait_tuner_flags = 0x80u;
    assert(st_f_chord(&e) == 0u);
    e.rx.wait_tuner_flags = 0u;

    e.rx.panel_popup_screen_flags = 0x80u; /* popup */
    assert(st_f_chord(&e) == 0u);
    e.rx.panel_popup_screen_flags = 0u;

    e.tx_bus.quick_tune_status = 3u;
    assert(st_f_chord(&e) == 0u);
    e.tx_bus.quick_tune_status = 0u;
}

static void test_quick_tune_and_sweep_qualification_and_gates(void) {
    /* Quick Tune: fresh start loads exact pitch immediately; reflected==0 -> 480 Hz. */
    SwrToneEnv e = make_active_env(1u);
    e.reflected = 0u;
    settle_and_start(&e);
    assert(e.cur_step == 0x0b56u);
    assert(e.sidetone_phase_step == 0x0b56u);
    assert(e.sidetone_phase_accum == 0u);
    assert(e.pwm_enable_calls == 1u);
    assert(e.dac_update_calls == 1u);
    assert(e.audio_dac_ch8_cache == 50u);

    /* Live slew on 10 ms pulse only (not on non-pulse passes). */
    e.reflected = 50u; /* 3.0:1 -> 0x12fb */
    e.dial_motion_flags = 0u;
    st_tick_body(&e);
    assert(e.cur_step == 0x0b56u);
    e.dial_motion_flags = 1u;
    st_tick_body(&e);
    assert(e.cur_step > 0x0b56u && e.cur_step < 0x12fbu);
    for (unsigned i = 0; i < 16u; ++i) {
        st_tick_body(&e);
    }
    assert(e.cur_step == 0x12fbu);

    /* SWR Sweep: reflected==0 and swr10>=30 stay silent; 1.5:1 plays 546 Hz. */
    e = make_active_env(2u);
    e.reflected = 0u;
    for (unsigned i = 0; i < 6u; ++i) {
        st_tick_body(&e);
    }
    assert(e.state == ST_STATE_SETTLING);
    assert(e.pwm_enable_calls == 0u);

    e.reflected = 50u; /* 3.0:1 -> silent in sweep */
    st_tick_body(&e);
    assert(e.state == ST_STATE_SETTLING);
    assert(e.pwm_enable_calls == 0u);

    e.reflected = 20u; /* 1.5:1 -> starts immediately since already settled */
    st_tick_body(&e);
    assert(e.state == ST_STATE_PLAYING);
    assert(e.cur_step == 0x0ce5u);

    /* Verify every single silence/fault gate stops immediately from PLAYING. */
    const unsigned n_cases = 18u;
    for (unsigned c = 0; c < n_cases; ++c) {
        SwrToneEnv g = make_active_env(1u);
        settle_and_start(&g);
        switch (c) {
            case 0: g.enabled = 0u; break;
            case 1: g.tx_bus.quick_tune_status = 2u; break; /* draining */
            case 2: g.rx.tx_rx_seq_state = 6u; break;
            case 3: g.rx.wait_display_flags = 0u; break;
            case 4: g.rx.io_phdr = 0u; break;
            case 5: g.swr_display_flags = 0x08u; break; /* HI-SWR */
            case 6: g.swr_display_flags = 0x10u; break; /* HI-SWR alert */
            case 7: g.swr_display_flags = 0x40u; break; /* PLL unlock */
            case 8: g.rx_busy_flags = 0x04u; break; /* TOT warning */
            case 9: g.rx_busy_flags = 0x08u; break; /* TOT expired */
            case 10: g.rx_busy_flags = 0x10u; break; /* PLL abort */
            case 11: g.rx.mox_flags = 0x80u; break; /* competing MIC PTT */
            case 12: g.rx.cat_control_flags = 0x80u; break; /* CAT TX */
            case 13: g.rx.atas_active_and_tx_flags = 0x10u; break;
            case 14: g.rx.wait_tuner_flags = 0x80u; break;
            case 15: g.rx.radio_mode_flags = 0x80u; break; /* Service Alignment */
            case 16: g.tick_elapsed_delta = 150u; break; /* stale tick */
            case 17: g.forward = 9u; break; /* weak forward */
        }
        st_tick_body(&g);
        assert(g.state == ST_STATE_STOPPING);
        assert(g.sidetone_stop_calls == 1u);
        assert(g.sidetone_env_state == 2u && g.sidetone_env_step == 45u);

        /* 8 ms failsafe cleanly restores io_tier_3, bit 5, env, and DAC. */
        g.tick_elapsed_delta = 4u;
        st_tick_body(&g);
        assert(g.state == ST_STATE_STOPPING);
        st_tick_body(&g);
        assert(g.state == ST_STATE_IDLE);
        assert((g.io_tier_3 & 0x01u) == 0u);
        assert((g.sidetone_active_flags & 0x20u) == 0u);
        assert(g.sidetone_env_state == 0u);
        assert(g.io_tgrb_3 == 0x1fu && g.sidetone_pwm_sample == 0x1fu);
        assert(g.audio_dac_ch8_cache == 0u);
    }

    /* Additional sample-level rejections: clipped, bad scale, bad group, overflow, overrange. */
    for (unsigned c = 0; c < 7u; ++c) {
        SwrToneEnv g = make_active_env(1u);
        settle_and_start(&g);
        switch (c) {
            case 0: g.forward = 255u; break;
            case 1: g.reflected = 255u; break;
            case 2: g.scale_mid = 0u; break;
            case 3: g.scale_mid = 255u; break;
            case 4: g.power_group = 5u; break;
            case 5: g.reflected = 200u; g.scale_mid = 200u; break; /* 40000 >= 32768 */
            case 6: g.forward = 50u; g.reflected = 50u; break; /* R >= F -> 0xFEFE */
        }
        st_tick_body(&g);
        assert(g.state == ST_STATE_STOPPING);
        assert(g.sidetone_stop_calls == 1u);
    }
}

static void test_preemption_and_hardware_release_and_stale_sim_decay(void) {
    /* Stock preemption during PLAYING yields WITHOUT calling sidetone_stop(). */
    SwrToneEnv e = make_active_env(1u);
    settle_and_start(&e);
    e.beep_playback_flags = 0x20u;
    e.sidetone_active_flags |= 0x80u;
    st_tick_body(&e);
    assert(e.state == ST_STATE_IDLE);
    assert(e.sidetone_stop_calls == 0u);

    /* Active hardware ramp during STOPPING (env_step < 45) is never clipped by failsafe. */
    e = make_active_env(1u);
    settle_and_start(&e);
    e.tx_bus.quick_tune_status = 0u;
    st_tick_body(&e);
    assert(e.state == ST_STATE_STOPPING);
    e.sidetone_env_step = 20u; /* hardware ISR actively stepping */
    e.tick_elapsed_delta = 10u;
    st_tick_body(&e);
    assert(e.state == ST_STATE_STOPPING);
    assert((e.io_tier_3 & 0x01u) == 1u); /* untouched! */
    /* When hardware ISR finishes and clears bit 5, transition to IDLE cleanly. */
    e.sidetone_active_flags &= (uint8_t)~0x20u;
    e.sidetone_env_state = 0u;
    st_tick_body(&e);
    assert(e.state == ST_STATE_IDLE);

    /* Stale RadioSim pre-TX key-beep decay (0xa0, env_state=2, env_step=45) clears bit 7 and starts. */
    e = make_active_env(1u);
    e.sidetone_active_flags = 0xa0u;
    e.sidetone_env_state = 2u;
    e.sidetone_env_step = 45u;
    settle_and_start(&e);
    assert(e.sidetone_active_flags == 0x20u); /* bit 7 cleared, only bit 5 set */
    assert(e.cur_step == 0x0ce5u);
}

int main(void) {
    test_lut_exactness_and_clamping();
    test_slew_convergence();
    test_cold_boot_and_chord_toggle_and_toast();
    test_quick_tune_and_sweep_qualification_and_gates();
    test_preemption_and_hardware_release_and_stale_sim_decay();
    return 0;
}
