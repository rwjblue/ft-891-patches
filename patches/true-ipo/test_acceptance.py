"""Dual-MCU RadioSim acceptance tests for FT-891 True IPO (true-ipo)."""

from __future__ import annotations

from tools.acceptance import RadioTestCase, RecommendedLayeredStack

MAIN_IO_PDDR = 0xFFFF5C
MAIN_IO_PDDDR = 0xFFFB8C
MAIN_IO_PMDR = 0xFFEE51
MAIN_SYNTH_CHANGE_FLAGS = 0xFF2014
MAIN_BAND_CHANGE_PULSE_TIMER = 0xFF23D3
MAIN_FLIST_SELECTED_INDEX = 0xFF8CF2

FLIST_FUNCTION_IDS = {
    "IPO": 5,
    "ATT": 6,
}

ATT_IPO_MASK = 0xC0
AM_FM_MASK = 0x30

# (label, ra_cmd, pa_cmd, expected_pddr_67, expected_cache_10)
ALL_STATES = (
    ("normal-rx", "RA00;", "PA01;", 0x80, 1),
    ("true-ipo", "RA00;", "PA00;", 0x00, 0),
    ("att-only", "RA01;", "PA01;", 0xC0, 3),
    ("att-and-ipo", "RA01;", "PA00;", 0x40, 2),
)


class _TrueIpoHelpers:
    """Shared Port D / F-LIST / CAT probes for true-ipo acceptance classes."""

    def _pd67(self) -> int:
        return self.sim.main_io_shadow(MAIN_IO_PDDR) & ATT_IPO_MASK

    def _cache10(self) -> int:
        return self.ram(MAIN_SYNTH_CHANGE_FLAGS, 1)[0] & 0x03

    def _set_cat_state(self, ra_cmd: str, pa_cmd: str) -> None:
        self.assertEqual(self.cat(ra_cmd, wait_ms=140), "")
        self.assertEqual(self.cat(pa_cmd, wait_ms=140), "")

    def _assert_state(
        self, ra_cmd: str, pa_cmd: str, expected_pd: int, expected_cache: int
    ) -> None:
        self.assert_cat("RA0;", ra_cmd)
        self.assert_cat("PA0;", pa_cmd)
        self.assertEqual(
            self.sim.main_io_shadow(MAIN_IO_PDDDR) & ATT_IPO_MASK, ATT_IPO_MASK
        )
        self.assertEqual(self._pd67(), expected_pd)
        self.assertEqual(self._cache10(), expected_cache)

    def _toggle_flist_item(self, label: str) -> None:
        target_id = FLIST_FUNCTION_IDS[label]
        self.assert_on_operating_screen()
        self.tap("F")
        self.assert_in_flist()
        for _ in range(8):
            if self.flist_selected_label() == "FUNCTION-1":
                break
            self.tap("F", settle_ms=180)
        self.assertEqual(
            self.flist_selected_label(),
            "FUNCTION-1",
            "Could not reach FUNCTION-1 F-LIST page",
        )
        cur = self.ram(MAIN_FLIST_SELECTED_INDEX, 1)[0]
        delta = target_id - cur
        if delta != 0:
            self.turn_multi(delta, step_ms=40, settle_ms=160)
        self.assertEqual(
            self.ram(MAIN_FLIST_SELECTED_INDEX, 1)[0],
            target_id,
            f"Could not highlight F-LIST item {label!r} (index {target_id})",
        )
        self.tap("MULTI")
        self.advance(200)
        if not self.on_operating_screen():
            self.long_hold("F")
        self.assert_on_operating_screen()


class TrueIpoAcceptance(_TrueIpoHelpers, RadioTestCase):
    patches = ("true-ipo",)

    def test_cat_all_four_states_and_mode_pins_intact(self) -> None:
        # Exercise all 4 (ATT, IPO) combinations over CAT and verify exact
        # (PD6, PD7) truth table and synth_change_flags cache.
        for name, ra_cmd, pa_cmd, expected_pd, expected_cache in ALL_STATES:
            with self.subTest(state=name):
                self._set_cat_state(ra_cmd, pa_cmd)
                self._assert_state(ra_cmd, pa_cmd, expected_pd, expected_cache)

        # Verify AM (PD4 = 0x10) and FM (PD5 = 0x20) Port D pins stay untouched
        # while True IPO (PD6 = 0, PD7 = 0) is active.
        self._set_cat_state("RA00;", "PA00;")
        for md_cmd, expected_am_fm in (
            ("MD02;", 0x00),
            ("MD05;", 0x10),
            ("MD04;", 0x20),
        ):
            with self.subTest(mode=md_cmd):
                self.assertEqual(self.cat(md_cmd, wait_ms=160), "")
                self.assertEqual(self._pd67(), 0x00)
                self.assertEqual(
                    self.sim.main_io_shadow(MAIN_IO_PDDR) & AM_FM_MASK,
                    expected_am_fm,
                )
        self.assert_wdt_healthy()

    def test_flist_ipo_and_att_toggles_all_four_states(self) -> None:
        # Start from known Normal RX (ATT=OFF, IPO=OFF -> 0x80).
        self._set_cat_state("RA00;", "PA01;")
        self._assert_state("RA00;", "PA01;", 0x80, 1)

        # F-LIST IPO ON -> True IPO (PD6=0, PD7=0 -> 0x00).
        self._toggle_flist_item("IPO")
        self._assert_state("RA00;", "PA00;", 0x00, 0)

        # F-LIST ATT ON -> ATT + IPO (PD6=1, PD7=0 -> 0x40).
        self._toggle_flist_item("ATT")
        self._assert_state("RA01;", "PA00;", 0x40, 2)

        # F-LIST IPO OFF -> ATT-only (PD6=1, PD7=1 -> 0xc0).
        self._toggle_flist_item("IPO")
        self._assert_state("RA01;", "PA01;", 0xC0, 3)

        # F-LIST ATT OFF -> Normal RX (PD6=0, PD7=1 -> 0x80).
        self._toggle_flist_item("ATT")
        self._assert_state("RA00;", "PA01;", 0x80, 1)
        self.assert_wdt_healthy()

    def test_all_4x4_transitions_cache_and_pm2_blanking_pulse(self) -> None:
        # Program VFO-A and VFO-B to the same frequency and mode so VFO A/B
        # swaps (SV;) atomically switch (ATT, IPO) without any band change or
        # intermediate CAT state.
        for src_name, src_ra, src_pa, src_pd, src_cache in ALL_STATES:
            for dst_name, dst_ra, dst_pa, dst_pd, dst_cache in ALL_STATES:
                with self.subTest(transition=f"{src_name}->{dst_name}"):
                    # Program destination state into VFO-A, then swap to VFO-B
                    # and program source state into VFO-A (now active).
                    for cmd in ("FA014200000;", "MD02;", dst_ra, dst_pa, "SV;"):
                        self.assertEqual(self.cat(cmd, wait_ms=140), "")
                    for cmd in ("FA014200000;", "MD02;", src_ra, src_pa):
                        self.assertEqual(self.cat(cmd, wait_ms=140), "")
                    # Let any setup PM2 pulse expire completely.
                    self.advance(50)
                    self._assert_state(src_ra, src_pa, src_pd, src_cache)
                    self.assertEqual(self.ram(MAIN_BAND_CHANGE_PULSE_TIMER, 1)[0], 0)
                    self.assertEqual(self.sim.main_io_shadow(MAIN_IO_PMDR) & 0x04, 0)

                    # Trigger atomic VFO swap and sample PM2 / timer every 1 ms.
                    self.assertEqual(self.cat("SV;", wait_ms=5), "")
                    saw_pm2 = False
                    max_timer = 0
                    for _ in range(30):
                        self.advance(1)
                        if self.sim.main_io_shadow(MAIN_IO_PMDR) & 0x04:
                            saw_pm2 = True
                        t = self.ram(MAIN_BAND_CHANGE_PULSE_TIMER, 1)[0]
                        if t > max_timer:
                            max_timer = t

                    self._assert_state(dst_ra, dst_pa, dst_pd, dst_cache)
                    if src_name != dst_name:
                        self.assertTrue(
                            saw_pm2,
                            f"{src_name}->{dst_name} must assert PM2 blanking pulse",
                        )
                        self.assertGreater(
                            max_timer,
                            0,
                            f"{src_name}->{dst_name} must reload band_change_pulse_timer",
                        )
                        self.assertLessEqual(max_timer, 14)
                    else:
                        self.assertFalse(
                            saw_pm2,
                            f"{src_name}->{dst_name} self-transition must not fire PM2",
                        )
                        self.assertEqual(max_timer, 0)
        self.assert_wdt_healthy()

    def test_power_cycle_persistence_and_tx_rx_round_trip(self) -> None:
        # Save True IPO (ATT=OFF, IPO=ON) and verify cold-boot restores 0x00.
        self._set_cat_state("RA00;", "PA00;")
        self._assert_state("RA00;", "PA00;", 0x00, 0)
        self.power_cycle()
        self._assert_state("RA00;", "PA00;", 0x00, 0)

        # Verify PTT TX/RX round-trip keeps True IPO intact on RX return.
        self.ptt(True, settle_ms=220)
        self.assertTrue(self.sim.status().tx_led)
        self.ptt(False, settle_ms=220)
        self.assertFalse(self.sim.status().tx_led)
        self._assert_state("RA00;", "PA00;", 0x00, 0)
        self.assert_wdt_healthy()


class TrueIpoRecommendedStackAcceptance(
    _TrueIpoHelpers, RecommendedLayeredStack, RadioTestCase
):
    """Coexistence of true-ipo with the full Recommended stack."""

    extra_patches = ("true-ipo",)

    def test_stacks_cleanly_with_recommended_pack(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("ID;", "ID0650;")

        # All four (ATT, IPO) states work under the full Recommended stack.
        for name, ra_cmd, pa_cmd, expected_pd, expected_cache in ALL_STATES:
            with self.subTest(state=name):
                self._set_cat_state(ra_cmd, pa_cmd)
                self._assert_state(ra_cmd, pa_cmd, expected_pd, expected_cache)

        # Toggle back to True IPO via F-LIST and verify Recommended Shift
        # preview still works alongside true-ipo.
        self._set_cat_state("RA00;", "PA01;")
        self._toggle_flist_item("IPO")
        self._assert_state("RA00;", "PA00;", 0x00, 0)

        with self.hold("F", hold_ms=560):
            self.assert_softkey(3, "PG2", inverted=True, board="panel")
        self.assert_wdt_healthy()
