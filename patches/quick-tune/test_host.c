/* Host unit tests for patches/quick-tune reference logic. */
#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "quick_tune.h"

static txb_state_t make_idle_state(void) {
    txb_state_t s;
    memset(&s, 0, sizeof(s));
    s.panel_link = 0x80u;
    s.tx_band_allowed = 1u;
    s.panel_enc1_raw = 0x42u;
    s.tx_meter_swr_bar = 0x55u;
    s.tx_meter_swr = 0x22u;
    s.panel_meter_mode_byte = 0x10u; /* TX + PO */
    s.payload_meter_mode_byte = 0x10u;
    return s;
}

static void select_tool(txb_state_t *s) {
    s->held_keys = 1u;
    qt_run_rx(s);
    s->held_keys = 0u;
}

static void start(txb_state_t *s) {
    select_tool(s);
    assert(s->active == (TXB_REQUEST | TXB_POWER_LOCK));
}

static void test_single_press(void) {
    txb_state_t s = make_idle_state();
    qt_run_rx(&s); /* no key */
    assert(!s.active);
    s.held_keys = 3u; /* chord */
    qt_run_rx(&s);
    assert(!s.active);
    s.panel_link = 0x90u;
    select_tool(&s);
    assert(!s.active);
    s.panel_link = 0x80u;
    start(&s);
    assert(qt_on_modal_key(&s, 3u)); /* another key during the push */
    assert(s.active == TXB_POWER_LOCK);
    select_tool(&s);
    assert(s.active == TXB_POWER_LOCK && !s.ticks);
}

static void test_cold_boot_and_start_stop(void) {
    txb_state_t s = make_idle_state();
    /* Simulate uninitialized garbage RAM on cold boot. */
    s.ram_magic = 0xbeefu;
    s.active = 1u;
    s.ticks = 999u;

    /* First poll must initialize to idle and never key TX. */
    txb_on_seq_poll(&s);
    assert(s.ram_magic == TXB_MAGIC);
    assert(s.active == 0u);
    assert(s.ticks == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* Out of band: beep, no request. */
    s.tx_band_allowed = 0u;
    select_tool(&s);
    assert(s.active == 0u);
    assert(s.error_beeps == 1u);

    s.tx_band_allowed = 1u;
    start(&s);
    assert(s.ticks == TXB_TIMEOUT_TICKS);
    assert(s.enc1_snap == 0x42u);
    txb_on_seq_poll(&s);
    assert((s.cw_spot_flags & 0x02u) != 0u);
    assert(s.atas_active_and_tx_flags == 0u);

    assert(qt_on_modal_key(&s, 0u));
    assert(s.active == TXB_POWER_LOCK);
    assert(txb_power_cap(&s, 100u) == 5u);
    txb_on_seq_poll(&s);
    assert((s.cw_spot_flags & 0x02u) == 0u);
}

static void test_power_cap_and_swr_meter(void) {
    txb_state_t s = make_idle_state();
    uint8_t bar = 0u, cat = 0u;

    /* Idle: passes stock power and meter through untouched. */
    assert(txb_power_cap(&s, 100u) == 100u);
    assert(txb_power_cap(&s, 50u) == 50u);
    qt_meter_bar(&s, 0x99u, 0x88u, &bar, &cat);
    assert(bar == 0x99u && cat == 0x88u);
    s.wait_display_flags = 0x80u;
    qt_meter_badge(&s);
    assert(s.panel_meter_mode_byte == 0x10u);

    /* Active: caps to 5 W (min(5, active_power)) and forces SWR bar + badge. */
    s.wait_display_flags = 0x00u;
    start(&s);
    assert(txb_power_cap(&s, 100u) == 5u);
    assert(txb_power_cap(&s, 10u) == 5u);
    assert(txb_power_cap(&s, 5u) == 5u);
    assert(txb_power_cap(&s, 3u) == 3u);

    qt_meter_bar(&s, 0x99u, 0x88u, &bar, &cat);
    assert(bar == 0x55u && cat == 0x22u);

    /* Badge only overrides during active TX (wait_display_flags bit 7). */
    qt_meter_badge(&s);
    assert(s.panel_meter_mode_byte == 0x10u);
    s.wait_display_flags = 0x80u;
    s.panel_meter_mode_byte = 0x50u; /* peak hold + TX + PO */
    qt_meter_badge(&s);
    assert(s.panel_meter_mode_byte == 0x52u); /* peak hold + TX + SWR */
    assert(s.payload_meter_mode_byte == 0x52u);
}

static void test_modal_key_and_all_aborts(void) {
    txb_state_t s = make_idle_state();

    /* Holding and releasing the original push leave the tune alone. */
    start(&s);
    assert(qt_on_modal_key(&s, 2u));
    assert(qt_on_modal_key(&s, 1u));
    assert(s.active & TXB_REQUEST);
    assert(qt_on_modal_key(&s, 0u));
    assert(s.active == TXB_POWER_LOCK);
    assert((s.key_event_flags & 0x01u) != 0u);
    assert(!qt_on_modal_key(&s, 0u));

    /* A second key can be visible in the matrix without a chord event. */
    s = make_idle_state();
    start(&s);
    s.held_keys = 1u;
    txb_on_seq_poll(&s);
    assert(s.active & TXB_REQUEST);
    s.held_keys |= 2u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* VFO dial movement aborts immediately. */
    s = make_idle_state();
    start(&s);
    s.panel_enc1_raw = 0x43u;
    txb_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* [BAND]/[FAST] in debounced_key_matrix_1 abort immediately even with bandupdown. */
    s = make_idle_state();
    start(&s);
    s.debounced_key_matrix_1 = 0x10u; /* FAST */
    txb_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* Mic PTT aborts immediately. */
    s = make_idle_state();
    start(&s);
    s.mox_flags = 0x80u;
    txb_on_seq_poll(&s);
    assert(s.active == 0u);

    /* Real external DATA PTT aborts quick-tune while leaving real DATA PTT keyed. */
    s = make_idle_state();
    start(&s);
    s.ext_data_ptt_active = 1u;
    txb_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) != 0u);

    /* Transient stock Hi-SWR (bit 4) does not abort Quick Tune (allows external
     * ATU relay hunts to finish under stock ALC); hardware SWR/PLL alarm (bit 6)
     * still aborts immediately. */
    s = make_idle_state();
    start(&s);
    s.swr_display_flags = 0x18u;
    txb_on_seq_poll(&s);
    assert(s.active == (TXB_REQUEST | TXB_POWER_LOCK));
    assert((s.cw_spot_flags & 0x02u) != 0u);
    s.swr_display_flags = 0x40u;
    txb_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* Sequencer lockout (state 10) aborts cleanly. */
    s = make_idle_state();
    start(&s);
    s.tx_rx_seq_state = 10u;
    txb_on_seq_poll(&s);
    assert(s.active == TXB_POWER_LOCK);
}

static void test_ten_second_auto_stop(void) {
    txb_state_t s = make_idle_state();
    start(&s);

    /* Non-10ms ticks must not decrement the timer. */
    s.dial_motion_flags = 0x08u;
    for (int i = 0; i < 50; i++) {
        txb_on_seq_poll(&s);
    }
    assert(s.active & TXB_REQUEST);
    assert(s.ticks == TXB_TIMEOUT_TICKS);

    /* 999 x 10 ms ticks keep carrier active; 1000th stops cleanly. */
    s.dial_motion_flags = 0x01u;
    for (int i = 0; i < 999; i++) {
        txb_on_seq_poll(&s);
        assert(s.active & TXB_REQUEST);
        assert((s.cw_spot_flags & 0x02u) != 0u);
    }
    assert(s.ticks == 1u);
    txb_on_seq_poll(&s);
    assert(s.active == 0u);
    assert(s.ticks == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);
}

static void test_non_operating_screen_guards(void) {
    txb_state_t s = make_idle_state();
    s.radio_mode_flags = 0x08u; /* Menu open */
    select_tool(&s);
    assert(!s.active);

    s = make_idle_state();
    s.panel_popup_screen_flags = 0x80u; /* F-LIST open */
    select_tool(&s);
    assert(!s.active);

    s = make_idle_state();
    s.atas_active_and_tx_flags = 0x20u; /* ATAS active */
    select_tool(&s);
    assert(!s.active);

    s = make_idle_state();
    s.wait_tuner_flags = 0x80u; /* FC-50 tuning */
    select_tool(&s);
    assert(!s.active);

    s = make_idle_state();
    s.scan_status_flags = 0x80u; /* Scan active */
    select_tool(&s);
    assert(!s.active);
}

static void test_power_lock_survives_concurrent_tx_and_teardown(void) {
    txb_state_t s = make_idle_state();
    start(&s);
    s.mox_flags = 0x20u;
    s.tx_rx_seq_state = 3u;
    txb_on_seq_poll(&s);
    assert(s.active == TXB_POWER_LOCK && txb_power_cap(&s, 100u) == 5u);
    s.mox_flags = 0u;
    s.tx_rx_seq_state = 4u;
    txb_on_seq_poll(&s);
    assert(txb_power_cap(&s, 100u) == 5u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 4u;
    txb_on_seq_poll(&s);
    assert(txb_power_cap(&s, 100u) == 5u);
    s.io_phdr = 0u;
    s.wait_display_flags = 0x80u;
    txb_on_seq_poll(&s);
    assert(txb_power_cap(&s, 100u) == 5u);
    s.wait_display_flags = 0u;
    txb_on_seq_poll(&s);
    assert(txb_power_cap(&s, 100u) == 100u);
}

static void test_settings(void) {
    static const uint8_t seconds[] = {2, 3, 5, 10, 15, 20, 25, 30};
    for (unsigned i = 0; i < sizeof(seconds); i++) {
        for (uint8_t w = 5; w <= 10; w++) {
            txb_state_t s = make_idle_state();
            s.held_keys = 4;
            txb_start(&s, TXB_QUICK_TUNE, 1, w, seconds[i]);
            assert(s.ticks == 100u * seconds[i]);
            assert(txb_power_cap(&s, 100) == w && txb_power_cap(&s, 5) == 5);
            txb_cancel(&s, TXB_QUICK_TUNE);
            txb_start(&s, TXB_QUICK_TUNE, 1, 10, 30);
            assert(txb_power_cap(&s, 100) == w);
            s.held_keys = 0;
            txb_on_seq_poll(&s);
            txb_run_rx(&s, TXB_SCAN);
            assert(txb_power_cap(&s, 100) == 5 && s.ticks == 25);
        }
    }
}

static void test_stable_window(void) {
    qt_window_t w = {0};
    for (unsigned i = 0; i <= 100; ++i) {
        /* 1.4 to 1.5 inclusive. Both endpoints and timer wrap matter. */
        assert(qt_stable(&w, 1000-i, i*10, true, false, 2, 128, 120,
                         i % 2 ? 20 : 24) == (i == 100));
    }
    assert(!qt_stable(&w, 899, 1010u % 256, true, false, 2, 128, 120, 0));
    assert(w.low == 10 && !w.intervals);
    assert(!qt_stable(&w, 898, 1020u % 256, true, false, 2, 128, 60, 0));
    assert(!w.low); /* forward collapse */
    assert(!qt_stable(&w, 897, 1030u % 256, true, false, 2, 255, 120, 0));
    assert(!w.low);
    assert(!qt_stable(&w, 896, 1040u % 256, true, true, 2, 128, 120, 0));
    assert(!w.low);
    assert(!qt_stable(&w, 895, 1060u % 256, true, false, 2, 128, 120, 0));
    assert(!w.armed); /* stale scheduler even with adjacent countdown values */
    for (unsigned i = 1; i < 100; ++i)
        assert(!qt_stable(&w, 895-i, 1060+i*10, true, false, 2, 128, 120, 24));
    assert(w.intervals == 49);
    assert(!qt_stable(&w, 794, 2060u % 256, true, false, 2, 128, 120, 24));
    assert(!w.armed); /* missed meter update at 490 ms */
}

int main(void) {
    test_stable_window();
    test_settings();
    test_single_press();
    test_power_lock_survives_concurrent_tx_and_teardown();
    test_cold_boot_and_start_stop();
    test_power_cap_and_swr_meter();
    test_modal_key_and_all_aborts();
    test_ten_second_auto_stop();
    test_non_operating_screen_guards();
    printf("quick-tune host C tests: 9/9 passed\n");
    return 0;
}
