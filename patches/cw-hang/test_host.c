/* Host unit tests for patches/cw-hang (CW Auto Hang Delay). */

#include <assert.h>
#include <stdint.h>
#include <string.h>

#include "cw_hang.h"

static ch_radio_t make_clean_cw_radio(uint8_t wpm) {
    ch_radio_t r;
    memset(&r, 0, sizeof(r));
    r.operating_mode = 0x02u;            /* CW-U */
    r.proc_eq_and_split_flags = 0x00u;   /* simplex */
    r.menu_cw_data_rtty_ssb_ptt = 0x00u; /* 07-12 PC KEYING OFF */
    r.menu_cw_weight_bkin_disp = 0x00u;  /* 07-08 SEMI */
    r.cw_bkin_and_apf_flags = 0x02u;     /* Break-In ON */
    r.vox_and_keyer_flags = 0x40u;       /* Keyer ON */
    r.menu_cw_keyer_type = 0x30u;        /* ELEKEY-B */
    r.active_cw_speed_wpm = wpm;
    r.io_port2 = 0xffu;                  /* all active-low inputs released */
    r.stock_bkin_delay_ms = 300u;
    return r;
}

static void test_formula_and_bounds(void) {
    assert(ch_calc_auto_hang_ms(0u) == 0u);
    assert(ch_calc_auto_hang_ms(3u) == 0u);
    assert(ch_calc_auto_hang_ms(61u) == 0u);
    assert(ch_calc_auto_hang_ms(255u) == 0u);

    assert(ch_calc_auto_hang_ms(4u) == 1500u);  /* 8 * 300 = 2400 -> 1500 */
    assert(ch_calc_auto_hang_ms(6u) == 1500u);  /* 8 * 200 = 1600 -> 1500 */
    assert(ch_calc_auto_hang_ms(7u) == 1368u);  /* 8 * 171 */
    assert(ch_calc_auto_hang_ms(12u) == 800u);  /* 8 * 100 */
    assert(ch_calc_auto_hang_ms(20u) == 480u);  /* 8 * 60 */
    assert(ch_calc_auto_hang_ms(30u) == 320u);  /* 8 * 40 */
    assert(ch_calc_auto_hang_ms(60u) == 160u);  /* 8 * 20 */

    for (unsigned w = 4u; w <= 60u; ++w) {
        uint16_t got = ch_calc_auto_hang_ms((uint8_t)w);
        uint16_t dit = (uint16_t)(1200u / w);
        uint16_t want = (uint16_t)(dit * 8u);
        if (want > 1500u) want = 1500u;
        assert(got == want);
    }
}

static void test_fram_validation_and_load(void) {
    ch_state_t st;
    memset(&st, 0, sizeof(st));
    ch_radio_t r = make_clean_cw_radio(20u);

    /* Unloaded state always reports FIXED. */
    assert(ch_get_mode(&st) == CH_MODE_FIXED);

    /* Corrupt/erased FRAM defaults to FIXED. */
    uint8_t erased[4] = { 0xffu, 0xffu, 0xffu, 0xffu };
    ch_tx_poll_observe(&st, &r, erased);
    assert(st.loaded == CH_LOADED_MAGIC);
    assert(ch_get_mode(&st) == CH_MODE_FIXED);

    /* Bad complement defaults to FIXED. */
    memset(&st, 0, sizeof(st));
    uint8_t bad_comp[4] = { CH_FRAM_TAG, CH_FRAM_VERSION, CH_MODE_AUTO, 0x00u };
    ch_tx_poll_observe(&st, &r, bad_comp);
    assert(ch_get_mode(&st) == CH_MODE_FIXED);

    /* Valid AUTO record loads cleanly. */
    memset(&st, 0, sizeof(st));
    uint8_t valid_auto[4] = { CH_FRAM_TAG, CH_FRAM_VERSION, CH_MODE_AUTO, 0xfeu };
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(ch_get_mode(&st) == CH_MODE_AUTO);
}

static void test_live_paddle_and_veto_lifecycle(void) {
    ch_state_t st;
    memset(&st, 0, sizeof(st));
    ch_radio_t r = make_clean_cw_radio(20u);
    uint8_t valid_auto[4] = { CH_FRAM_TAG, CH_FRAM_VERSION, CH_MODE_AUTO, 0xfeu };
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(ch_get_mode(&st) == CH_MODE_AUTO);

    /* Live paddle start: physical DOT pressed, idle -> state 1 + key-down. */
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    ch_keyer_pre(&st, &r);
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x21u; /* key-down + last-element bit 5 */
    ch_keyer_post(&st, &r);
    assert(st.live == 1u && st.veto == 0u);

    /* Sequencer in active TX (state 3), CW TX flag set, contacts released. */
    r.io_port2 = 0xffu;
    r.tx_rx_seq_state = 3u;
    r.cw_spot_flags = 0x20u;
    r.mox_flags = 0x20u; /* CW's own derived TX request must not veto */
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(st.live == 1u && st.veto == 0u);
    assert(ch_hang_select(&st, &r) == 480u);

    /* CW-R (mode 3) also works. */
    r.operating_mode = 0x03u;
    assert(ch_hang_select(&st, &r) == 480u);

    /* Brief MIC PTT overlap clears before hang -> veto persists! */
    r.mox_flags = 0xa0u;
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(st.veto == 1u && st.live == 0u);
    r.mox_flags = 0x20u;
    assert(ch_hang_select(&st, &r) == 300u);

    /* Return to clean RX (even with bit 5 of cw_keyer_ctrl_flags set) resets veto. */
    r.tx_rx_seq_state = 0u;
    r.cw_spot_flags = 0x00u;
    r.mox_flags = 0x00u;
    r.cw_keyer_state = 0u;
    r.cw_keyer_ctrl_flags = 0x20u; /* bit 5 stays set after a dah */
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(st.veto == 0u && st.live == 0u);
}

static void test_exclusions_and_busy_writes(void) {
    ch_state_t st;
    memset(&st, 0, sizeof(st));
    ch_radio_t r = make_clean_cw_radio(30u);
    uint8_t valid_auto[4] = { CH_FRAM_TAG, CH_FRAM_VERSION, CH_MODE_AUTO, 0xfeu };
    ch_tx_poll_observe(&st, &r, valid_auto);

    /* Memory playback interrupted by paddle -> pre-call latches veto before stock clears it. */
    r.cw_mem_play_rec_flags = 0x40u;
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    ch_keyer_pre(&st, &r);
    r.cw_mem_play_rec_flags = 0x00u;
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x01u;
    ch_keyer_post(&st, &r);
    assert(st.veto == 1u && st.live == 0u);

    /* Reset to clean RX. */
    r.io_port2 = 0xffu;
    r.cw_keyer_state = 0u;
    r.cw_keyer_ctrl_flags = 0x00u;
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(st.veto == 0u);

    /* BUG mode (0x10) must not qualify even when state -> 1. */
    r.menu_cw_keyer_type = 0x10u;
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    ch_keyer_pre(&st, &r);
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x01u;
    ch_keyer_post(&st, &r);
    assert(st.veto == 1u && st.live == 0u);

    /* Reset and verify PC KEYING ON blocks AUTO even for physical paddles. */
    r = make_clean_cw_radio(30u);
    ch_tx_poll_observe(&st, &r, valid_auto);
    r.menu_cw_data_rtty_ssb_ptt = 0x04u; /* DAKY */
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    ch_keyer_pre(&st, &r);
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x01u;
    ch_keyer_post(&st, &r);
    assert(st.live == 0u);

    /* Busy write rejection during pending keying or TX. */
    r = make_clean_cw_radio(20u);
    ch_tx_poll_observe(&st, &r, valid_auto);
    assert(ch_get_mode(&st) == CH_MODE_AUTO);
    r.io_port2 = (uint8_t)(0xffu & ~0x08u); /* paddle down */
    assert(ch_menu_set(&st, &r, CH_MODE_FIXED) == CH_MODE_AUTO);
    uint8_t fram_out[4] = { 0 };
    assert(!ch_menu_commit(&st, &r, fram_out));

    /* Clean RX write succeeds. */
    r.io_port2 = 0xffu;
    assert(ch_menu_set(&st, &r, CH_MODE_FIXED) == CH_MODE_FIXED);
    assert(ch_menu_commit(&st, &r, fram_out));
    assert(fram_out[0] == CH_FRAM_TAG && fram_out[1] == CH_FRAM_VERSION);
    assert(fram_out[2] == CH_MODE_FIXED && fram_out[3] == 0xffu);
}

int main(void) {
    test_formula_and_bounds();
    test_fram_validation_and_load();
    test_live_paddle_and_veto_lifecycle();
    test_exclusions_and_busy_writes();
    return 0;
}
