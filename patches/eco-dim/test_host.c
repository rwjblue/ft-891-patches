/*
 * Host C99 unit tests for patches/eco-dim.
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "eco_dim.h"

static EcoTickInputs idle_inputs(void) {
    EcoTickInputs in;
    memset(&in, 0, sizeof(in));
    in.io_port1 = 0x7fu; /* bit 3 high = [PWR/LOCK] released */
    in.io_port2 = 0xffu; /* bits 2,3,4,6,7 high = unkeyed */
    in.operating_mode = 0u; /* USB */
    return in;
}

static void test_fram_validation_and_corrupt_fallback(void) {
    uint8_t buf[4];

    for (uint8_t p = 0; p < ECO_PRESET_COUNT; p++) {
        eco_fram_encode(p, buf);
        assert(buf[0] == 'E');
        assert(buf[1] == p);
        assert(buf[2] == 0u);
        assert(buf[3] == (uint8_t)~p);
        assert(eco_fram_decode(buf) == p);
    }

    /* Erased / zeroed / bad magic / bad checksum / out-of-range / nonzero flags -> OFF */
    uint8_t erased[4] = {0xffu, 0xffu, 0xffu, 0xffu};
    uint8_t zeroed[4] = {0x00u, 0x00u, 0x00u, 0x00u};
    uint8_t bad_range[4] = {'E', 5u, 0u, (uint8_t)~5u};
    uint8_t bad_crc[4] = {'E', 2u, 0u, 0x00u};
    uint8_t bad_flags[4] = {'E', 2u, 1u, (uint8_t)~2u};
    assert(eco_fram_decode(erased) == ECO_PRESET_OFF);
    assert(eco_fram_decode(zeroed) == ECO_PRESET_OFF);
    assert(eco_fram_decode(bad_range) == ECO_PRESET_OFF);
    assert(eco_fram_decode(bad_crc) == ECO_PRESET_OFF);
    assert(eco_fram_decode(bad_flags) == ECO_PRESET_OFF);
}

static void test_two_stage_progression_and_wire_encoding(void) {
    uint8_t fram[4];
    eco_fram_encode(ECO_PRESET_15S, fram);
    EcoMainState s;
    eco_init(&s, fram);
    EcoTickInputs in = idle_inputs();

    /* Seed encoders on first tick */
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);

    /* User settings: contrast=8, lcd=10 (0x8a); led=7, key=6 (0x76) */
    EcoWireFrame f = eco_encode_payload(&s, 0x8au, 0x76u, false, false);
    assert(f.payload_byte4 == 0x8au);
    assert(f.payload_byte5 == 0x76u);
    assert(f.payload_byte170 == 0x00u);

    /* Advance to T-1 (1499 ticks total): still Active */
    for (int i = 1; i < 1499; i++) {
        eco_tick_10ms(&s, &in);
    }
    assert(s.stage == ECO_STAGE_ACTIVE);

    /* Tick 1500 (15.00 s): Stage 1 Dim */
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_DIM);
    f = eco_encode_payload(&s, 0x8au, 0x76u, false, false);
    assert(f.payload_byte4 == 0x81u); /* contrast=8 untouched, lcd=1 */
    assert(f.payload_byte5 == 0x71u); /* led=7 untouched, key=1 */
    assert(f.payload_byte170 == 0x00u);

    /* Advance to 2*T-1 (2999 ticks): still Stage 1 */
    for (int i = 1500; i < 2999; i++) {
        eco_tick_10ms(&s, &in);
    }
    assert(s.stage == ECO_STAGE_DIM);

    /* Tick 3000 (30.00 s): Stage 2 Off */
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_OFF);

    /* RX idle in Stage 2: wire nibbles are 1 (never 0!), byte 170 = 0x03, LED clamped to 1 */
    f = eco_encode_payload(&s, 0x8au, 0x76u, false, false);
    assert(f.payload_byte4 == 0x81u);
    assert(f.payload_byte5 == 0x11u);
    assert(f.payload_byte170 == 0x03u);

    /* TX active in Stage 2 (e.g. DATA/CW TX): TX LED stays full user level (7)! */
    f = eco_encode_payload(&s, 0x8au, 0x76u, true, false);
    assert(f.payload_byte4 == 0x81u);
    assert(f.payload_byte5 == 0x71u);
    assert(f.payload_byte170 == 0x03u);
}

static void test_glare_guard_and_manual_zero(void) {
    uint8_t fram[4];
    eco_fram_encode(ECO_PRESET_15S, fram);
    EcoMainState s;
    eco_init(&s, fram);

    /* Active with manual 02-03=00 (bright-sun POTA): never swallows keys, safe wire encoding */
    EcoWireFrame f = eco_encode_payload(&s, 0x80u, 0x50u, false, false);
    assert(f.payload_byte4 == 0x81u);
    assert(f.payload_byte5 == 0x51u);
    assert(f.payload_byte170 == (ECO_OFF_BIT_LCD | ECO_OFF_BIT_KEY));
    assert(!eco_on_key_press(&s, 2u)); /* A key passes through! */

    /* Stage 1 with manual 02-03=00: min(0, 1) == 0 (never flashes up to 1!) */
    s.stage = ECO_STAGE_DIM;
    f = eco_encode_payload(&s, 0x80u, 0x00u, false, false);
    assert(f.payload_byte4 == 0x81u);
    assert(f.payload_byte5 == 0x11u);
    assert(f.payload_byte170 == (ECO_OFF_BIT_LCD | ECO_OFF_BIT_KEY | ECO_OFF_BIT_LED));

    /* Service/panel-test bypass skips Stage 2 auto-dimming, but STILL sanitizes
     * any manually saved 00 dimmer level so nibble 0 is never transmitted. */
    s.stage = ECO_STAGE_OFF;
    f = eco_encode_payload(&s, 0x80u, 0x76u, false, true);
    assert(f.payload_byte4 == 0x81u);
    assert(f.payload_byte5 == 0x76u);
    assert(f.payload_byte170 == ECO_OFF_BIT_LCD);
    f = eco_encode_payload(&s, 0x8au, 0x76u, false, true);
    assert(f.payload_byte4 == 0x8au);
    assert(f.payload_byte5 == 0x76u);
    assert(f.payload_byte170 == 0x00u);
}

static void test_wake_and_ignore_matrix(void) {
    uint8_t fram[4];
    eco_fram_encode(ECO_PRESET_15S, fram);
    EcoMainState s;
    eco_init(&s, fram);
    EcoTickInputs in = idle_inputs();
    eco_tick_10ms(&s, &in); /* seed encoders */

    /* Encoders wake Stage 2 */
    s.stage = ECO_STAGE_OFF;
    in.enc1 = 1u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);

    s.stage = ECO_STAGE_OFF;
    in.enc2 = 1u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);

    s.stage = ECO_STAGE_OFF;
    in.enc3 = 1u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);

    /* [PWR/LOCK] wakes Stage 2 */
    s.stage = ECO_STAGE_OFF;
    in.io_port1 = (uint8_t)(0x7fu & ~0x08u);
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);
    in.io_port1 = 0x7fu;

    /* Non-DATA Mic PTT wakes Stage 2 across LSB/USB/CW-U/CW-L/AM/FM (modes 0..5) */
    for (uint8_t m = 0u; m <= 5u; m++) {
        s.stage = ECO_STAGE_OFF;
        in.operating_mode = m;
        in.mox_flags = 0x80u;
        eco_tick_10ms(&s, &in);
        assert(s.stage == ECO_STAGE_ACTIVE);
    }
    in.mox_flags = 0u;

    /* RTTY/DATA Mic PTT does NOT wake Stage 2 across modes 6..9 */
    for (uint8_t m = 6u; m <= 9u; m++) {
        s.stage = ECO_STAGE_OFF;
        in.operating_mode = m;
        in.mox_flags = 0x80u;
        eco_tick_10ms(&s, &in);
        assert(s.stage == ECO_STAGE_OFF);
    }
    in.mox_flags = 0u;
    in.operating_mode = 0u;

    /* CW paddle does NOT wake Stage 2, DOES reset idle timer when Active */
    s.stage = ECO_STAGE_OFF;
    in.io_port2 = (uint8_t)(0xffu & ~0x08u); /* dot low */
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_OFF);

    eco_wake(&s);
    s.idle_ticks = 900u;
    eco_tick_10ms(&s, &in);
    assert(s.idle_ticks == 1u); /* reset to 0 then incremented by 1 for tick */
    in.io_port2 = 0xffu;

    /* Safety alarms: HI-SWR, TOT, APO 1-min all wake Stage 2 */
    s.stage = ECO_STAGE_OFF;
    in.swr_display_flags = 0x10u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);
    in.swr_display_flags = 0u;

    s.stage = ECO_STAGE_OFF;
    in.rx_busy_flags = 0x04u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);
    in.rx_busy_flags = 0u;

    s.stage = ECO_STAGE_OFF;
    in.apo_banner_flags = 0x40u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_ACTIVE);
    in.apo_banner_flags = 0u;

    /* Squelch BUSY (rx_busy_flags bit 0) does NOT wake */
    s.stage = ECO_STAGE_OFF;
    in.rx_busy_flags = 0x01u;
    eco_tick_10ms(&s, &in);
    assert(s.stage == ECO_STAGE_OFF);
    in.rx_busy_flags = 0u;
}

static void test_first_press_swallow_and_quick_toggle(void) {
    uint8_t fram[4];
    eco_fram_encode(ECO_PRESET_OFF, fram);
    EcoMainState s;
    eco_init(&s, fram);

    /* Quick toggle Active -> Stage 2 */
    eco_toggle_dark(&s);
    assert(s.stage == ECO_STAGE_OFF);
    assert((s.flags & ECO_FLAG_MANUAL_DARK) != 0u);

    /* Stage 2 front-panel key (A=2): wakes AND swallows */
    assert(eco_on_key_press(&s, 2u) == true);
    assert(s.stage == ECO_STAGE_ACTIVE);

    /* Re-enter dark, test mic key (16): wakes and passes through (NOT swallowed) */
    eco_toggle_dark(&s);
    assert(s.stage == ECO_STAGE_OFF);
    assert(eco_on_key_press(&s, 16u) == false);
    assert(s.stage == ECO_STAGE_ACTIVE);

    /* Stage 1 Dim: key wakes AND passes through, and toggle does NOT double-darken */
    s.stage = ECO_STAGE_DIM;
    assert(eco_on_key_press(&s, 1u) == false); /* [F] pressed while dimmed */
    assert(s.stage == ECO_STAGE_ACTIVE);
    assert((s.flags & ECO_FLAG_WAS_DIMMED) != 0u);
    eco_toggle_dark(&s); /* [F]+[FAST] completes -> stays Active! */
    assert(s.stage == ECO_STAGE_ACTIVE);
    assert((s.flags & ECO_FLAG_WAS_DIMMED) == 0u);
    /* Next toggle while Active -> enters Stage 2 Dark */
    eco_toggle_dark(&s);
    assert(s.stage == ECO_STAGE_OFF);
}

static void test_panel_pwm_stop_and_restore(void) {
    EcoPanelState p;
    memset(&p, 0, sizeof(p));
    p.io_dadr0 = 0xffu;

    /* Normal active frame: LCD=5, Key=4, LED=7 */
    EcoWireFrame active = {0x85u, 0x74u, 0x00u};
    eco_panel_apply(&p, &active);
    assert(p.ch3_cache == 5u && p.ch3_en == 1u && p.ch3_cmp == 60u);
    assert(p.tmr1_cache == 4u && p.tmr1_tcr == 0x09u && p.tmr1_tcorb == 40u);
    assert(p.tmr0_cache == 7u && p.tmr0_tcr == 0x09u && p.tmr0_tcorb == 100u);
    assert(p.io_dadr0 == 0xffu);

    /* Stage 2 off frame: LCD & Key off (bits 0..1), LED dimmed to 1 */
    EcoWireFrame dark = {0x81u, 0x11u, 0x03u};
    eco_panel_apply(&p, &dark);
    assert(p.ch3_cache == 0u && p.ch3_en == 0u && p.ch3_cmp == 0u && p.ch3_ctl == 0u);
    assert(p.tmr1_cache == 0u && p.tmr1_tcr == 0u && p.tmr1_tcsr == 0u && p.tmr1_tcorb == 0u);
    assert(p.tmr0_cache == 1u && p.tmr0_tcr == 0x09u && p.tmr0_tcorb == 1u);
    assert(p.io_dadr0 == 0xffu);

    /* Stage 2 TX frame: LCD & Key stay off, TX LED jumps to 7 */
    EcoWireFrame dark_tx = {0x81u, 0x71u, 0x03u};
    eco_panel_apply(&p, &dark_tx);
    assert(p.ch3_en == 0u && p.tmr1_tcr == 0u);
    assert(p.tmr0_cache == 7u && p.tmr0_tcr == 0x09u && p.tmr0_tcorb == 100u);
    assert(p.io_dadr0 == 0xffu);

    /* Wake back to level 1 (even same nibble 1!): ch3_cache==0 forces restore! */
    EcoWireFrame wake_lvl1 = {0x81u, 0x71u, 0x00u};
    eco_panel_apply(&p, &wake_lvl1);
    assert(p.ch3_cache == 1u && p.ch3_en == 1u && p.ch3_cmp == 1u);
    assert(p.tmr1_cache == 1u && p.tmr1_tcr == 0x09u && p.tmr1_tcorb == 1u);
    assert(p.io_dadr0 == 0xffu);
}

int main(void) {
    test_fram_validation_and_corrupt_fallback();
    test_two_stage_progression_and_wire_encoding();
    test_glare_guard_and_manual_zero();
    test_wake_and_ignore_matrix();
    test_first_press_swallow_and_quick_toggle();
    test_panel_pwm_stop_and_restore();
    puts("eco-dim host tests: PASS");
    return 0;
}
