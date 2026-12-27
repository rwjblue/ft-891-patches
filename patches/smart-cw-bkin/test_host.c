/* Host unit tests for patches/smart-cw-bkin (Smart CW Break-In Delay). */

#include <assert.h>
#include <stdint.h>
#include <string.h>

#include "smart_cw_bkin.h"

static scb_radio_t make_clean_cw_radio(uint8_t wpm) {
    scb_radio_t r;
    memset(&r, 0, sizeof(r));
    r.operating_mode = 0x02u;            /* CW-U */
    r.proc_eq_and_split_flags = 0x00u;   /* simplex */
    r.menu_cw_data_rtty_ssb_ptt = 0x00u; /* 07-12 PC KEYING OFF */
    r.menu_cw_weight_bkin_disp = 0x00u;  /* 07-08 SEMI */
    r.cw_bkin_and_apf_flags = 0x02u;     /* Break-In ON */
    r.vox_and_keyer_flags = 0x40u;       /* Keyer ON */
    r.menu_cw_qsk_delay = 0x80u;         /* 07-13 = 25ms (bits 7..6 = 2), 07-09 = AUTO 8d (0) */
    r.menu_cw_keyer_type = 0x30u;        /* ELEKEY-B */
    r.active_cw_speed_wpm = wpm;
    r.cw_bkin_delay_setting_ms = 200u;
    r.io_port2 = 0xffu;                  /* all active-low inputs released */
    return r;
}

static void test_formula_all_presets_and_clamps(void) {
    /* Out-of-range WPM and FIXED return 0. */
    assert(scb_calc_auto_ms(SCB_MODE_8D, 0u) == 0u);
    assert(scb_calc_auto_ms(SCB_MODE_8D, 3u) == 0u);
    assert(scb_calc_auto_ms(SCB_MODE_8D, 61u) == 0u);
    assert(scb_calc_auto_ms(SCB_MODE_FIXED, 20u) == 0u);

    /* Spot checks across presets and WPMs (120 ms floor and 1500 ms ceiling). */
    assert(scb_calc_auto_ms(SCB_MODE_4D, 20u) == 240u);
    assert(scb_calc_auto_ms(SCB_MODE_7D, 20u) == 420u);
    assert(scb_calc_auto_ms(SCB_MODE_8D, 20u) == 480u);
    assert(scb_calc_auto_ms(SCB_MODE_10D, 20u) == 600u);
    assert(scb_calc_auto_ms(SCB_MODE_14D, 20u) == 840u);
    assert(scb_calc_auto_ms(SCB_MODE_21D, 20u) == 1260u);

    /* 120 ms floor on fast 4d (45 WPM: 4*26=104 -> 120; 60 WPM: 4*20=80 -> 120). */
    assert(scb_calc_auto_ms(SCB_MODE_4D, 45u) == 120u);
    assert(scb_calc_auto_ms(SCB_MODE_4D, 60u) == 120u);
    assert(scb_calc_auto_ms(SCB_MODE_7D, 60u) == 140u);

    /* 1500 ms ceiling on slow presets (15 WPM 21d: 21*80=1680 -> 1500; 4 WPM 4d: 4*300=1200). */
    assert(scb_calc_auto_ms(SCB_MODE_21D, 15u) == 1500u);
    assert(scb_calc_auto_ms(SCB_MODE_4D, 4u) == 1200u);
    assert(scb_calc_auto_ms(SCB_MODE_7D, 4u) == 1500u);

    /* Exhaustive verification over all 6 presets x 4..60 WPM. */
    static const uint8_t dits[6] = { 8u, 4u, 7u, 10u, 14u, 21u };
    for (uint8_t m = 0u; m < 6u; ++m) {
        for (unsigned w = 4u; w <= 60u; ++w) {
            uint16_t dit = (uint16_t)(1200u / w);
            uint16_t want = (uint16_t)(dit * dits[m]);
            if (want < 120u) want = 120u;
            if (want > 1500u) want = 1500u;
            assert(scb_calc_auto_ms(m, (uint8_t)w) == want);
        }
    }
}

static void test_menu_scroll_format_default_and_qsk_isolation(void) {
    scb_radio_t r = make_clean_cw_radio(20u);
    char buf[16];

    /* Default is AUTO 8d (0), preserving 07-13 bits 7..6 = 0x80. */
    assert(scb_menu_is_default(&r));
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A8d 480ms      ") == 0);

    /* Reserved 7 normalizes cleanly to AUTO 8d (0). */
    r.menu_cw_qsk_delay = 0xc7u;
    assert(scb_get_mode(&r) == SCB_MODE_8D);
    assert(scb_menu_is_default(&r));
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A8d 480ms      ") == 0);

    /* Reset to 07-13=0x80, AUTO 8d. Scroll down to bottom clamp (AUTO 4d). */
    r.menu_cw_qsk_delay = 0x80u;
    scb_menu_dec(&r);
    assert(scb_get_mode(&r) == SCB_MODE_7D && !scb_menu_is_default(&r));
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A7d 420ms      ") == 0);

    scb_menu_dec(&r);
    assert(scb_get_mode(&r) == SCB_MODE_4D);
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A4d 240ms      ") == 0);

    /* Non-wrapping clamp at AUTO 4d. */
    scb_menu_dec(&r);
    assert(scb_get_mode(&r) == SCB_MODE_4D);
    assert((r.menu_cw_qsk_delay & 0xf8u) == 0x80u);

    /* Ascending scroll across all 6 AUTO presets into 30msec..40msec. */
    const char *want_asc[] = {
        "A7d 420ms      ",
        "A8d 480ms      ",
        "A10d 600ms     ",
        "A14d 840ms     ",
        "A21d1260ms     ",
        "30msec         ",
        "40msec         ",
    };
    for (size_t i = 0; i < sizeof(want_asc) / sizeof(want_asc[0]); ++i) {
        scb_menu_inc(&r);
        scb_menu_format_value(&r, buf);
        assert(strcmp(buf, want_asc[i]) == 0);
        assert((r.menu_cw_qsk_delay & 0xf8u) == 0x80u);
    }
    assert(scb_get_mode(&r) == SCB_MODE_FIXED && r.cw_bkin_delay_setting_ms == 40u);

    /* Descending from 40msec -> 30msec -> AUTO 21d (restores safe 200 ms fallback!). */
    scb_menu_dec(&r);
    assert(scb_get_mode(&r) == SCB_MODE_FIXED && r.cw_bkin_delay_setting_ms == 30u);
    scb_menu_dec(&r);
    assert(scb_get_mode(&r) == SCB_MODE_21D && r.cw_bkin_delay_setting_ms == 200u);

    /* 4-digit ceiling formatting check at 10 WPM: 1-digit dit keeps space, 2-digit dit compacts. */
    r.active_cw_speed_wpm = 10u;
    scb_set_mode(&r, SCB_MODE_14D);
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A14d1500ms     ") == 0);
    r.active_cw_speed_wpm = 4u;
    scb_set_mode(&r, SCB_MODE_8D);
    scb_menu_format_value(&r, buf);
    assert(strcmp(buf, "A8d 1500ms     ") == 0);

    /* [CLAR] reset restores AUTO 8d + 200 ms without disturbing bits 7..3. */
    r.cw_bkin_delay_setting_ms = 750u;
    scb_set_mode(&r, SCB_MODE_FIXED);
    scb_menu_reset_default(&r);
    assert(scb_get_mode(&r) == SCB_MODE_8D);
    assert(r.cw_bkin_delay_setting_ms == 200u);
    assert((r.menu_cw_qsk_delay & 0xf8u) == 0x80u);
}

static void test_cat_ex0709_and_sd(void) {
    scb_radio_t r = make_clean_cw_radio(20u);
    char reply[12];
    bool wrote_fram = false;

    /* Default EX0709; reports 0008;. */
    scb_cat_ex_read(&r, reply);
    assert(strcmp(reply, "EX07090008;") == 0);

    /* Valid AUTO codes preserve existing valid fixed ms (500 ms). */
    assert(scb_cat_ex_write(&r, "0500"));
    assert(scb_get_mode(&r) == SCB_MODE_FIXED && r.cw_bkin_delay_setting_ms == 500u);
    scb_cat_ex_read(&r, reply);
    assert(strcmp(reply, "EX07090500;") == 0);

    const char *auto_codes[] = { "0004", "0007", "0008", "0010", "0014", "0021" };
    for (size_t i = 0; i < 6u; ++i) {
        assert(scb_cat_ex_write(&r, auto_codes[i]));
        scb_cat_ex_read(&r, reply);
        char expect[12];
        snprintf(expect, sizeof(expect), "EX0709%s;", auto_codes[i]);
        assert(strcmp(reply, expect) == 0);
        assert(r.cw_bkin_delay_setting_ms == 500u); /* valid fixed fallback preserved */
        assert((r.menu_cw_qsk_delay & 0xf8u) == 0x80u);
    }

    /* Invalid EX0709 writes rejected without mutating state. */
    const char *bad_ex[] = { "0000", "0005", "0025", "0035", "3010", "00A8" };
    for (size_t i = 0; i < sizeof(bad_ex) / sizeof(bad_ex[0]); ++i) {
        assert(!scb_cat_ex_write(&r, bad_ex[i]));
        assert(scb_get_mode(&r) == SCB_MODE_21D);
    }

    /* Invalid SD writes rejected without mutating AUTO mode or writing FRAM. */
    assert(!scb_cat_sd_write(&r, "0020", &wrote_fram) && !wrote_fram);
    assert(!scb_cat_sd_write(&r, "3010", &wrote_fram) && !wrote_fram);
    assert(!scb_cat_sd_write(&r, "ABCD", &wrote_fram) && !wrote_fram);
    assert(scb_get_mode(&r) == SCB_MODE_21D);

    /* Valid SD write switches to FIXED, flags FRAM write, truncates non-10 like stock. */
    assert(scb_cat_sd_write(&r, "0125", &wrote_fram));
    assert(wrote_fram);
    assert(scb_get_mode(&r) == SCB_MODE_FIXED);
    assert(r.cw_bkin_delay_setting_ms == 120u);
    assert((r.menu_cw_qsk_delay & 0xf8u) == 0x80u);

    /* Subsequent SD write when already FIXED skips redundant FRAM write. */
    assert(scb_cat_sd_write(&r, "0300", &wrote_fram));
    assert(!wrote_fram);
    assert(r.cw_bkin_delay_setting_ms == 300u);
}

static void test_live_paddle_veto_and_exclusions(void) {
    scb_state_t st;
    memset(&st, 0, sizeof(st));
    scb_radio_t r = make_clean_cw_radio(20u);
    r.cw_bkin_delay_setting_ms = 300u;

    /* Live paddle start qualifies in default AUTO 8d -> 480 ms. */
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    scb_keyer_pre(&st, &r);
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x21u;
    scb_keyer_post(&st, &r);
    assert(st.live == 1u && st.veto == 0u);

    r.io_port2 = 0xffu;
    r.tx_rx_seq_state = 3u;
    r.cw_spot_flags = 0x20u;
    r.mox_flags = 0x20u;
    scb_tx_poll_observe(&st, &r);
    assert(scb_hang_select(&st, &r) == 480u);

    /* Switching preset changes computed delay (4d @ 45 WPM -> 120 ms floor). */
    scb_set_mode(&r, SCB_MODE_4D);
    r.active_cw_speed_wpm = 45u;
    assert(scb_hang_select(&st, &r) == 120u);

    /* FIXED mode uses stock 300 ms. */
    scb_set_mode(&r, SCB_MODE_FIXED);
    assert(scb_hang_select(&st, &r) == 300u);

    /* Back to AUTO 8d, MIC PTT overlap latches veto until clean RX. */
    scb_set_mode(&r, SCB_MODE_8D);
    r.active_cw_speed_wpm = 20u;
    r.mox_flags = 0xa0u;
    scb_tx_poll_observe(&st, &r);
    assert(st.veto == 1u && st.live == 0u);
    r.mox_flags = 0x20u;
    assert(scb_hang_select(&st, &r) == 300u);

    /* Clean RX clears veto. */
    r.tx_rx_seq_state = 0u;
    r.cw_spot_flags = 0x00u;
    r.mox_flags = 0x00u;
    r.cw_keyer_state = 0u;
    r.cw_keyer_ctrl_flags = 0x20u;
    scb_tx_poll_observe(&st, &r);
    assert(st.veto == 0u && st.live == 0u);

    /* Memory playback interrupted by paddle vetoes before stock clears flag. */
    r.cw_mem_play_rec_flags = 0x40u;
    r.io_port2 = (uint8_t)(0xffu & ~0x08u);
    scb_keyer_pre(&st, &r);
    r.cw_mem_play_rec_flags = 0x00u;
    r.cw_keyer_state = 1u;
    r.cw_keyer_ctrl_flags = 0x01u;
    scb_keyer_post(&st, &r);
    assert(st.veto == 1u && st.live == 0u);
}

int main(void) {
    test_formula_all_presets_and_clamps();
    test_menu_scroll_format_default_and_qsk_isolation();
    test_cat_ex0709_and_sd();
    test_live_paddle_veto_and_exclusions();
    return 0;
}
