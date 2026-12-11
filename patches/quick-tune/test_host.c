/* Host unit tests for patches/quick-tune reference logic. */
#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "quick_tune.h"

static qt_state_t make_idle_state(void) {
    qt_state_t s;
    memset(&s, 0, sizeof(s));
    s.tx_band_allowed = 1u;
    s.panel_enc1_raw = 0x42u;
    s.tx_meter_swr_bar = 0x55u;
    s.tx_meter_swr = 0x22u;
    s.panel_meter_mode_byte = 0x10u; /* TX + PO */
    s.payload_meter_mode_byte = 0x10u;
    return s;
}

static void test_cold_boot_and_start_stop(void) {
    qt_state_t s = make_idle_state();
    /* Simulate uninitialized garbage RAM on cold boot. */
    s.ram_magic = 0xbeefu;
    s.active = 1u;
    s.ticks = 999u;

    /* First poll must initialize to idle and never key TX. */
    qt_on_seq_poll(&s);
    assert(s.ram_magic == QT_MAGIC);
    assert(s.active == 0u);
    assert(s.ticks == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* Out-of-band [F]+[A/B] rejects with error beep and never activates. */
    s.tx_band_allowed = 0u;
    assert(qt_on_f_chord(&s) == 1u);
    assert(s.active == 0u);
    assert(s.error_beeps == 1u);

    /* In-band [F]+[A/B] activates with 1000 x 10 ms timer and VFO snapshot. */
    s.tx_band_allowed = 1u;
    assert(qt_on_f_chord(&s) == 1u);
    assert(s.active & QT_REQUEST);
    assert(s.ticks == QT_TIMEOUT_TICKS);
    assert(s.enc1_snap == 0x42u);

    /* Next sequencer poll asserts cw_spot_flags bit 1 without touching ATAS. */
    qt_on_seq_poll(&s);
    assert((s.cw_spot_flags & 0x02u) != 0u);
    assert(s.atas_active_and_tx_flags == 0u);

    /* Pressing [F]+[A/B] again toggles off cleanly. */
    assert(qt_on_f_chord(&s) == 1u);
    assert(s.active == QT_POWER_LOCK);
    assert(qt_power_cap(&s, 100u) == 5u);
    qt_on_seq_poll(&s);
    assert((s.cw_spot_flags & 0x02u) == 0u);
}

static void test_power_cap_and_swr_meter(void) {
    qt_state_t s = make_idle_state();
    uint8_t bar = 0u, cat = 0u;

    /* Idle: passes stock power and meter through untouched. */
    assert(qt_power_cap(&s, 100u) == 100u);
    assert(qt_power_cap(&s, 50u) == 50u);
    qt_meter_bar(&s, 0x99u, 0x88u, &bar, &cat);
    assert(bar == 0x99u && cat == 0x88u);
    s.wait_display_flags = 0x80u;
    qt_meter_badge(&s);
    assert(s.panel_meter_mode_byte == 0x10u);

    /* Active: caps to 5 W (min(5, active_power)) and forces SWR bar + badge. */
    s.wait_display_flags = 0x00u;
    assert(qt_on_f_chord(&s) == 1u);
    assert(qt_power_cap(&s, 100u) == 5u);
    assert(qt_power_cap(&s, 10u) == 5u);
    assert(qt_power_cap(&s, 5u) == 5u);
    assert(qt_power_cap(&s, 3u) == 3u);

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
    qt_state_t s = make_idle_state();

    /* Non-zero phases during active tune consume without aborting; phase 0 aborts. */
    assert(qt_on_f_chord(&s) == 1u);
    assert(qt_on_modal_key(&s, 12u, 3u) == 1u);
    assert(s.active & QT_REQUEST);
    assert(qt_on_modal_key(&s, 1u, 0u) == 1u);
    assert(s.active == QT_POWER_LOCK);
    assert((s.key_event_flags & 0x01u) != 0u);
    assert(qt_on_modal_key(&s, 1u, 0u) == 0u);

    /* VFO dial movement aborts immediately. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.panel_enc1_raw = 0x43u;
    qt_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* [BAND]/[FAST] in debounced_key_matrix_1 abort immediately even with bandupdown. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.debounced_key_matrix_1 = 0x10u; /* FAST */
    qt_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);

    /* Mic PTT aborts immediately. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.mox_flags = 0x80u;
    qt_on_seq_poll(&s);
    assert(s.active == 0u);

    /* Real external DATA PTT aborts quick-tune while leaving real DATA PTT keyed. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.ext_data_ptt_active = 1u;
    qt_on_seq_poll(&s);
    assert(s.active == 0u);
    assert((s.cw_spot_flags & 0x02u) != 0u);

    /* Hi-SWR flag (bit 4) and SWR/PLL alarm (bit 6) abort immediately. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.swr_display_flags = 0x10u;
    qt_on_seq_poll(&s);
    assert(s.active == 0u);

    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.swr_display_flags = 0x40u;
    qt_on_seq_poll(&s);
    assert(s.active == 0u);

    /* Sequencer lockout (state 10) aborts cleanly. */
    s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);
    s.tx_rx_seq_state = 10u;
    qt_on_seq_poll(&s);
    assert(s.active == QT_POWER_LOCK);
}

static void test_ten_second_auto_stop(void) {
    qt_state_t s = make_idle_state();
    assert(qt_on_f_chord(&s) == 1u);

    /* Non-10ms ticks must not decrement the timer. */
    s.dial_motion_flags = 0x08u;
    for (int i = 0; i < 50; i++) {
        qt_on_seq_poll(&s);
    }
    assert(s.active & QT_REQUEST);
    assert(s.ticks == QT_TIMEOUT_TICKS);

    /* 999 x 10 ms ticks keep carrier active; 1000th stops cleanly. */
    s.dial_motion_flags = 0x01u;
    for (int i = 0; i < 999; i++) {
        qt_on_seq_poll(&s);
        assert(s.active & QT_REQUEST);
        assert((s.cw_spot_flags & 0x02u) != 0u);
    }
    assert(s.ticks == 1u);
    qt_on_seq_poll(&s);
    assert(s.active == 0u);
    assert(s.ticks == 0u);
    assert((s.cw_spot_flags & 0x02u) == 0u);
}

static void test_non_operating_screen_guards(void) {
    qt_state_t s = make_idle_state();
    s.radio_mode_flags = 0x08u; /* Menu open */
    assert(qt_on_f_chord(&s) == 0u);
    assert(s.active == 0u);

    s = make_idle_state();
    s.panel_popup_screen_flags = 0x80u; /* F-LIST open */
    assert(qt_on_f_chord(&s) == 0u);

    s = make_idle_state();
    s.atas_active_and_tx_flags = 0x20u; /* ATAS active */
    assert(qt_on_f_chord(&s) == 0u);

    s = make_idle_state();
    s.wait_tuner_flags = 0x80u; /* FC-50 tuning */
    assert(qt_on_f_chord(&s) == 0u);

    s = make_idle_state();
    s.scan_status_flags = 0x80u; /* Scan active */
    assert(qt_on_f_chord(&s) == 0u);
}

static void test_power_lock_survives_concurrent_tx_and_teardown(void) {
    qt_state_t s = make_idle_state();
    assert(qt_on_f_chord(&s));
    s.mox_flags = 0x20u;
    s.tx_rx_seq_state = 3u;
    qt_on_seq_poll(&s);
    assert(s.active == QT_POWER_LOCK && qt_power_cap(&s, 100u) == 5u);
    s.mox_flags = 0u;
    s.tx_rx_seq_state = 4u;
    qt_on_seq_poll(&s);
    assert(qt_power_cap(&s, 100u) == 5u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 4u;
    qt_on_seq_poll(&s);
    assert(qt_power_cap(&s, 100u) == 5u);
    s.io_phdr = 0u;
    s.wait_display_flags = 0x80u;
    qt_on_seq_poll(&s);
    assert(qt_power_cap(&s, 100u) == 5u);
    s.wait_display_flags = 0u;
    qt_on_seq_poll(&s);
    assert(qt_power_cap(&s, 100u) == 100u);
}

int main(void) {
    test_power_lock_survives_concurrent_tx_and_teardown();
    test_cold_boot_and_start_stop();
    test_power_cap_and_swr_meter();
    test_modal_key_and_all_aborts();
    test_ten_second_auto_stop();
    test_non_operating_screen_guards();
    printf("quick-tune host C tests: 6/6 passed\n");
    return 0;
}
