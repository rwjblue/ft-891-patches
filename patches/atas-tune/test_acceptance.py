"""Real-firmware dual-MCU acceptance tests for patches/atas-tune."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

MAIN_ATAS_ACTIVE_FLAGS = 0xFF2054
MAIN_ATAS_SEQ_STATE = 0xFF8B7F
MAIN_AT_TARGET_IDX = 0xFF9038
MAIN_AT_TOAST_TICKS = 0xFF9039
FRAM_AT_CONFIG = 0x5B60


class AtasTuneAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "menu-bus", "atas-tune")

    def _u8(self, addr: int) -> int:
        return self.sim.read_main_ram_bytes(addr, 1)[0]

    def _run_atas_tune(
        self, *, max_ms: int = 75000, oc_at_ms: int = 0
    ) -> tuple[bool, int]:
        """Trigger TNR bound on soft key [A] and step until ATAS completes or times out."""
        self.tap("A", settle_ms=50)
        for ms in range(0, max_ms, 50):
            if oc_at_ms and ms == oc_at_ms:
                self.sim.set_atas(
                    attached=True,
                    pos_um=-1,
                    min_swr10=12,
                    coast_ms=45,
                    overcurrent=True,
                )
            self.sim.step_ms(50)
            seq = self._u8(MAIN_ATAS_SEQ_STATE)
            flags = self._u8(MAIN_ATAS_ACTIVE_FLAGS)
            if ms >= 400 and seq == 0 and (flags & 0x20) == 0:
                return True, ms + 50
        return False, max_ms

    def test_off_and_external_ignore_preset_chord(self) -> None:
        initial = self.sim.snapshot()
        for selection in (0, 1):
            with self.subTest(selection=selection):
                self.sim.restore(initial)
                self.cat(f"EX1615{selection};")
                self.assertEqual(self._u8(0xFF8E09) & 7, selection)
                before = self.fram(FRAM_AT_CONFIG, 2)
                self.chord("F", "VM", settle_ms=100)
                self.assertEqual(self.fram(FRAM_AT_CONFIG, 2), before)
                self.assertEqual(self._u8(MAIN_AT_TOAST_TICKS), 0)
                self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 0)

    def test_preset_cycling_live_banner_and_fram_persistence(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 0)

        self.cat("EX16152;")
        # Cycle 0 (1.5) -> 1 (1.8) -> 2 (2.0) -> 3 (MIN DIP)
        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 1)
        self.assertGreater(self._u8(MAIN_AT_TOAST_TICKS), 0)
        self.assert_sub_line("ATAS SWR<=1.8", contains=True)
        self.assertEqual(self.fram(FRAM_AT_CONFIG, 2), bytes([0xA7, 1]))

        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 2)
        self.assert_sub_line("ATAS SWR<=2.0", contains=True)

        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 3)
        self.assert_sub_line("ATAS: MIN DIP", contains=True)
        self.assertEqual(self.fram(FRAM_AT_CONFIG, 2), bytes([0xA7, 3]))

        # Power cycle -> preset 3 persists cleanly from FRAM 0x5B60
        self.power_cycle()
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 3)

        self.cat("EX16152;")
        # Cycle 3 -> 4 (1.3) -> 0 (1.5)
        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 4)
        self.assert_sub_line("ATAS SWR<=1.3", contains=True)

        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 0)
        self.assert_sub_line("ATAS SWR<=1.5", contains=True)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_only_current_settled_match_commits(self) -> None:
        # Seed a prior valid 40 m tune so the virtual motor skips homing.
        self.tap("F")
        self.long_hold("A")
        self.cat("EX16152;")
        image = bytearray(self.sim.fram_bytes())
        previous = (7100000).to_bytes(4, "big")
        image[0x17D] = 0x40
        image[0x17E:0x182] = previous
        image[FRAM_AT_CONFIG : FRAM_AT_CONFIG + 2] = bytes([0xA7, 3])
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.sim.set_atas(attached=True, pos_um=469000, min_swr10=12, coast_ms=45)
        self.cat("FA007150000;", wait_ms=150)
        ready = self.sim.snapshot()

        # Model missed steps and backlash with controlled reverse ADC inputs
        # after coarse capture. None drops forward power below the floor.
        for name, preset, samples, success in (
            ("missed reverse step", 3, [7, 23, 28], False),
            ("backlash recovered", 3, [7, 23, 23, 7], True),
            ("reverse exhausted", 3, [7, 23] + [23] * 7, False),
            ("nudge missed dip", 3, [7, 23, 20, 23, 16], False),
            ("nudge lost power", 3, [7, 23, 20, 23, None], False),
            ("nudge recovered", 3, [7, 23, 20, 23, 7], True),
            ("MIN above ceiling", 3, [28, 30, 28], False),
            ("above selected target", 0, [16, 23, 16], False),
            ("target reached", 0, [7], True),
        ):
            with self.subTest(case=name):
                self.sim.restore(ready)
                if preset == 0:
                    for _ in range(2):
                        self.chord("F", "VM", settle_ms=80)
                self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), preset)
                self.tap("A", settle_ms=0)
                self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) == 6, poll_ms=5)
                self.sim.set_atas(attached=False)
                for index, rev in enumerate(samples):
                    self.sim.set_meters(
                        fwd_power=9 if rev is None else 128, rev_power=rev or 0
                    )
                    self.wait_until(
                        lambda: self._u8(0xFF903A) in (0, 3), timeout_ms=50, poll_ms=2
                    )
                    if name.startswith("nudge") and index == len(samples) - 1:
                        self.assertEqual(self._u8(0xFF903A), 3)  # final settle
                    self.wait_until(
                        lambda: (
                            self._u8(0xFF903A) in (1, 2)
                            or self._u8(MAIN_ATAS_SEQ_STATE) == 8
                        ),
                        timeout_ms=100,
                        poll_ms=2,
                    )
                    if index < len(samples) - 1:
                        self.assertEqual(self._u8(MAIN_ATAS_SEQ_STATE), 6)
                        self.assert_fram(0x17E, previous)
                self.assertEqual(self._u8(MAIN_ATAS_SEQ_STATE), 8)
                self.assertFalse(self._u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x30)
                self.assertEqual(self._u8(0xFF245F), 0x60)  # motor stop voltage
                self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) == 0)
                self.assertEqual(self._u8(0xFF245F), 0)
                self.assertFalse(self.dsp().tx_active)
                self.assertEqual(bool(self._u8(0xFF8CFD) & 0x40), success)
                self.assertEqual(bool(self.fram(0x17D, 1)[0] & 0x40), success)
                expected = (7150000).to_bytes(4, "big") if success else previous
                self.assert_fram(0x17E, expected)
                self.assert_ram(0xFF8CFE, expected)
                if not success:
                    self.tap("A", settle_ms=100)
                    self.assertNotEqual(self._u8(MAIN_ATAS_SEQ_STATE), 0)

    def test_40m_soft_landing_marginal_ground_and_overcurrent(self) -> None:
        self.assert_on_operating_screen()
        # Bind F-LIST slot 0 (TNR) to soft key [A] so every tune runs from the operating screen
        self.tap("F")
        self.assert_in_flist()
        self.long_hold("A")
        self.assert_on_operating_screen()

        self.sim.set_atas(attached=True, pos_um=250000, min_swr10=12, coast_ms=45)
        self.cat("EX16152;FA007100000;", wait_ms=150)

        # 1. Select preset 3 (MIN DIP) and cold-start tune 40 m (7.100 MHz) with 45 ms coast.
        #    Stock MAIN overshoots to 3.1:1; patched must lock near dead-center (<= 1.3:1)!
        for _ in range(3):
            self.chord("F", "VM", settle_ms=80)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 3)

        done, _elapsed = self._run_atas_tune(max_ms=75000)
        self.assertTrue(done, "40 m MIN DIP cold-start tune timed out")
        st_min = self.sim.status()
        self.assertLessEqual(st_min.atas_swr10, 13)
        self.assert_fram(0x17E, (7100000).to_bytes(4, "big"))
        self.assertTrue(self.fram(0x17D, 1)[0] & 0x40)
        self.assertLessEqual(abs(st_min.atas_pos_um - st_min.atas_target_um), 250)
        self.assert_on_operating_screen()

        # Snapshot with FRAM validly synced to 7.100 MHz so subsequent 40 m QSYs skip 60 s homing!
        snap_40m = self.sim.snapshot()

        # 2. Default <= 1.5:1 preset on 40 m QSY (7.150 MHz, 45 ms coast) -> stops <= 1.6:1
        self.sim.restore(snap_40m)
        for _ in range(2):
            self.chord("F", "VM", settle_ms=80)
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 0)
        self.sim.set_atas(attached=True, pos_um=-1, min_swr10=12, coast_ms=45)
        self.cat("FA007150000;", wait_ms=150)
        done, elapsed = self._run_atas_tune(max_ms=10000)
        self.assertTrue(done, "40 m <= 1.5:1 tune timed out")
        self.assertLess(elapsed, 6000)
        self.assertLessEqual(self.sim.status().atas_swr10, 16)
        self.assert_fram(0x17E, (7150000).to_bytes(4, "big"))
        self.assertTrue(self.fram(0x17D, 1)[0] & 0x40)

        # 3. Marginal ground plane (min_swr=2.2:1, above stock < 2.1:1 capture!).
        #    Stock blows into the 500 mm end-stop; patched must capture & lock cleanly at <= 2.3:1!
        self.sim.restore(snap_40m)
        self.sim.set_atas(attached=True, pos_um=-1, min_swr10=22, coast_ms=45)
        self.cat("FA007150000;", wait_ms=150)
        done, elapsed = self._run_atas_tune(max_ms=10000)
        self.assertTrue(done, "40 m 2.2:1 marginal-ground tune ran away")
        self.assertLess(elapsed, 6000)
        st_marg = self.sim.status()
        self.assertLessEqual(st_marg.atas_swr10, 23)
        self.assertLess(st_marg.atas_pos_um, 495000)
        self.assert_fram(0x17E, (7150000).to_bytes(4, "big"))
        self.assertTrue(self.fram(0x17D, 1)[0] & 0x40)

        # Freeze meter inputs after coarse capture to force a flat mismatch or PA dropout.
        self.sim.restore(snap_40m)
        for _ in range(2):
            self.chord("F", "VM", settle_ms=80)
        self.cat("FA007150000;", wait_ms=150)
        self.tap("A", settle_ms=0)
        self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) == 6, poll_ms=5)
        self.sim.set_atas(attached=False)
        captured = self.sim.snapshot()
        previous = self.fram(0x017E, 4)
        for fwd, rev in ((128, 64), (9, 0)):
            with self.subTest(fwd=fwd):
                self.sim.restore(captured)
                self.sim.set_meters(fwd_power=fwd, rev_power=rev)
                if rev:
                    self.wait_until(lambda: self._u8(0xFF903D) == 40, poll_ms=5)
                self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) == 8)
                self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) == 0)
                self.assertEqual(self.fram(0x017E, 4), previous)
                self.assertEqual(self.ram(0xFF8CFE, 4), previous)
                self.assertFalse(self.dsp().tx_active)
                self.tap("A")
                self.wait_until(lambda: self._u8(MAIN_ATAS_SEQ_STATE) != 0)

        # 4. Stock overcurrent safety (IO_PORTA bit 7) aborts cleanly mid-tune!
        self.sim.restore(snap_40m)
        self.sim.set_atas(attached=True, pos_um=-1, min_swr10=12, coast_ms=45)
        self.cat("FA007200000;", wait_ms=150)
        done, elapsed = self._run_atas_tune(max_ms=5000, oc_at_ms=200)
        self.assertTrue(done, "ATAS overcurrent abort did not finish")
        self.assertLess(elapsed, 2500)
        self.assertFalse(self.dsp().tx_active)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_menu_1901_and_cat_ex1901_sync_with_chord_and_persist(self) -> None:
        # Cold boot default: 0 (<=1.5)
        self.assertEqual(self.cat("EX1901;"), "EX19010;")
        self.assertEqual(self.cat("EX19015;"), "?;")

        # Write 3 (MIN DIP) over CAT -> persists immediately & updates live RAM
        self.assertEqual(self.cat("EX19013;"), "")
        self.assertEqual(self.cat("EX1901;"), "EX19013;")
        self.assertEqual(self._u8(MAIN_AT_TARGET_IDX), 3)
        self.assertEqual(self.fram(FRAM_AT_CONFIG, 2), bytes([0xA7, 3]))

        # [F]+[V/M] chord advances from 3 -> 4 (<=1.3), reflected by CAT EX1901;
        self.cat("EX16152;")
        self.chord("F", "VM", settle_ms=100)
        self.assertEqual(self.cat("EX1901;"), "EX19014;")
        self.power_cycle()
        self.assertEqual(self.cat("EX1901;"), "EX19014;")

        # Open Menu 19-01, verify rendered row, edit CCW 4 -> 0 (via CLAR default reset), commit
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(1)  # 19-01
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-01")
        self.assertEqual(raw[5:15], b"MODS      ")
        self.assertEqual(raw[15:30], b"ATAS TARGET    ")
        self.assertEqual(raw[35:45], b"<=1.3     ")
        self.tap("MULTI")
        self.tap("CLAR")  # reset to default 0 (<=1.5)
        self.assertEqual(self.panel_ram(0xFF2A8C + row * 50 + 35, 10), b"<=1.5     ")
        self.tap("MULTI")  # commit
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assertEqual(self.cat("EX1901;"), "EX19010;")
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)
