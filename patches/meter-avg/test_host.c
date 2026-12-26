/* Host unit tests for patches/meter-avg (Ghost Meter). */

#include <assert.h>
#include <stdint.h>
#include <string.h>

#include "meter_avg.h"

static ma_radio_t make_rx_radio(uint8_t level) {
    ma_radio_t r;
    memset(&r, 0, sizeof(r));
    r.dial_motion_flags = 0x01u;
    r.tick_elapsed_delta = 10u;
    r.panel_meter_value = level;
    r.rx_hz = 14074000u;
    r.operating_mode = 0x01u; /* USB */
    return r;
}

static void step_samples(ma_state_t *st, ma_radio_t *r, const uint8_t fram[4], int n, uint8_t val) {
    r->panel_meter_value = val;
    r->dial_motion_flags = 0x01u;
    r->tick_elapsed_delta = 10u;
    for (int i = 0; i < n; ++i) {
        ma_observe_tick(st, r, fram);
    }
}

static void test_rounding_and_window_step(void) {
    ma_state_t st;
    memset(&st, 0, sizeof(st));
    uint8_t fram_rxpo[4] = { MA_FRAM_TAG, MA_FRAM_VERSION, MA_MODE_RX_PO, (uint8_t)~MA_MODE_RX_PO };
    ma_radio_t r = make_rx_radio(64u);

    /* First pass initializes context & starts 100 ms settling. */
    ma_observe_tick(&st, &r, fram_rxpo);
    assert(st.loaded == MA_LOADED_MAGIC);
    assert(ma_get_mode(&st) == MA_MODE_RX_PO);
    assert(st.pub_byte == 0u);

    /* 90 ms still settling, 100 ms finishes settling + takes 1st sample. */
    step_samples(&st, &r, fram_rxpo, 9, 64u);
    assert(st.settle_ms == 10u && st.count == 0u && st.pub_byte == 0u);

    /* Next 9 samples (count 1..9) stay hidden; 10th sample shows! */
    step_samples(&st, &r, fram_rxpo, 9, 64u);
    assert(st.count == 9u && st.pub_byte == 0u);
    step_samples(&st, &r, fram_rxpo, 1, 64u);
    assert(st.count == 10u && st.pub_byte == 26u); /* round(64*98/256)=25 -> byte 26 */

    /* Complete 50 samples of 64, then 50 samples of 192 -> mean 128 -> 49 cols -> byte 50. */
    step_samples(&st, &r, fram_rxpo, 40, 64u);
    assert(st.count == 50u && st.sum == 3200u);
    step_samples(&st, &r, fram_rxpo, 50, 192u);
    assert(st.count == 100u && st.sum == 12800u);
    assert(st.pub_byte == 50u); /* 49 cols + 1 */
    assert(ma_publish_byte(&st, &r, 0x00u) == 50u);

    /* Genuine zero counts and publishes byte 1 (column 0). */
    step_samples(&st, &r, fram_rxpo, 100, 0u);
    assert(st.count == 100u && st.sum == 0u);
    assert(st.pub_byte == 1u);
}

static void test_missed_samples_and_stale_timeout(void) {
    ma_state_t st;
    memset(&st, 0, sizeof(st));
    uint8_t fram_rx[4] = { MA_FRAM_TAG, MA_FRAM_VERSION, MA_MODE_RX, (uint8_t)~MA_MODE_RX };
    ma_radio_t r = make_rx_radio(128u);

    ma_observe_tick(&st, &r, fram_rx);
    step_samples(&st, &r, fram_rx, 109, 128u); /* 90 ms settle + 100 samples */
    assert(st.count == 100u && st.pub_byte == 50u);

    /* 50 ms without samples ages out 5 old buckets without duplicating values. */
    r.dial_motion_flags = 0x00u;
    r.tick_elapsed_delta = 10u;
    for (int i = 0; i < 5; ++i) {
        ma_observe_tick(&st, &r, fram_rx);
    }
    assert(st.count == 95u && st.stale_ms == 50u && st.pub_byte == 50u);

    /* 100 ms more without samples reaches 150 ms stale timeout -> clears & restarts settling. */
    for (int i = 0; i < 10; ++i) {
        ma_observe_tick(&st, &r, fram_rx);
    }
    assert(st.count == 0u && st.pub_byte == 0u && st.settle_ms == MA_SETTLE_MS);
}

static void test_tx_po_overrides_and_cw_gate_gap(void) {
    ma_state_t st;
    memset(&st, 0, sizeof(st));
    uint8_t fram_rxpo[4] = { MA_FRAM_TAG, MA_FRAM_VERSION, MA_MODE_RX_PO, (uint8_t)~MA_MODE_RX_PO };
    ma_radio_t r = make_rx_radio(0u);
    ma_observe_tick(&st, &r, fram_rxpo);

    /* Enter active TX PO */
    r.wait_display_flags = 0x80u;
    r.tx_rx_seq_state = 3u;
    r.io_phdr = 0x04u;
    r.tx_meter_select = 0x00u; /* PO */
    ma_observe_tick(&st, &r, fram_rxpo);
    step_samples(&st, &r, fram_rxpo, 19, 128u);
    assert(st.active_dir == 2u && st.pub_byte == 50u);
    assert(ma_publish_byte(&st, &r, 0x10u) == 50u);
    /* Frame scale mismatch (SWR=0x12) must reject at publication! */
    assert(ma_publish_byte(&st, &r, 0x12u) == 0u);

    /* ATAS bit 5 or external-tuner bit 7 override must reject at publication AND clear on tick! */
    r.atas_active_and_tx_flags = 0x20u;
    assert(ma_publish_byte(&st, &r, 0x10u) == 0u);
    ma_observe_tick(&st, &r, fram_rxpo);
    assert(st.pub_byte == 0u);
    r.atas_active_and_tx_flags = 0x00u;

    /* Re-establish TX PO, then test CW gate gap (io_phdr bit 2 drops). */
    ma_observe_tick(&st, &r, fram_rxpo);
    step_samples(&st, &r, fram_rxpo, 19, 128u);
    assert(st.pub_byte == 50u);
    r.io_phdr = 0x00u;
    assert(ma_publish_byte(&st, &r, 0x10u) == 0u);
    ma_observe_tick(&st, &r, fram_rxpo);
    assert(st.pub_byte == 0u && st.active_dir == 0u);
}

static void test_panel_composition_and_peak_collision(void) {
    uint8_t bar[MA_BAR_COLS];

    /* 1. White notch inside filled bar (0x7c -> 0x44) at avg=49 (cols 47..48). */
    memset(bar, 0, sizeof(bar));
    memset(bar, 0x7cu, 60u);
    ma_panel_compose(bar, 0x20u, 50u, 0x00u, 0x00u, 0x40u, 0u);
    assert(bar[46] == 0x7cu && bar[47] == 0x44u && bar[48] == 0x44u && bar[49] == 0x7cu);

    /* 2. Black tick beyond live bar (0x00 -> 0x38) at avg=49 when live bar is 20 cols. */
    memset(bar, 0, sizeof(bar));
    memset(bar, 0x7cu, 20u);
    ma_panel_compose(bar, 0x20u, 50u, 0x00u, 0x00u, 0x40u, 0u);
    assert(bar[47] == 0x38u && bar[48] == 0x38u);

    /* 3. Genuine zero (op_meter_avg=1 -> avg_cols=0) clamps cleanly to cols [0, 1]. */
    memset(bar, 0, sizeof(bar));
    ma_panel_compose(bar, 0x20u, 1u, 0x00u, 0x00u, 0x40u, 0u);
    assert(bar[0] == 0x38u && bar[1] == 0x38u && bar[2] == 0x00u);

    /* 4. Full-scale endpoint (op_meter_avg=99 -> avg_cols=98) clamps to cols [96, 97]. */
    memset(bar, 0x7cu, sizeof(bar));
    ma_panel_compose(bar, 0x20u, 99u, 0x00u, 0x00u, 0x40u, 0u);
    assert(bar[95] == 0x7cu && bar[96] == 0x44u && bar[97] == 0x44u);

    /* 5. Peak collision: peak at 128 (pk=49, cols 47..48) hides overlapping/touching avg. */
    memset(bar, 0, sizeof(bar));
    bar[47] = 0x7cu;
    bar[48] = 0x7cu;
    ma_panel_compose(bar, 0x20u, 50u, 0x40u, 0x00u, 0x40u, 128u);
    assert(bar[47] == 0x7cu && bar[48] == 0x7cu); /* untouched! */

    /* Peak-expiry clear (meter_and_bcd_flags bit 2 = 0x04) allows average to draw. */
    memset(bar, 0, sizeof(bar));
    ma_panel_compose(bar, 0x20u, 50u, 0x40u, 0x04u, 0x40u, 128u);
    assert(bar[47] == 0x38u && bar[48] == 0x38u);

    /* 6. Non-operating screen (0x72 quick list) must never draw. */
    memset(bar, 0, sizeof(bar));
    ma_panel_compose(bar, 0x72u, 50u, 0x00u, 0x00u, 0x40u, 0u);
    assert(bar[47] == 0x00u && bar[48] == 0x00u);
}

int main(void) {
    test_rounding_and_window_step();
    test_missed_samples_and_stale_timeout();
    test_tx_po_overrides_and_cw_gate_gap();
    test_panel_composition_and_peak_collision();
    return 0;
}
