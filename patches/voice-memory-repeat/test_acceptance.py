"""Real-firmware dual-MCU acceptance tests for patches/voice-memory-repeat.

Verifies real-firmware F-LIST stock pass-through, Elecraft-style soft-key
[A]/[B]/[C] short=one-shot vs long=repeat, DSP 0x47 wire commands, async
0xC7 normal EOF and empty-slot replies through stock MAIN 0x0203DE/0x02046C,
full RX teardown before the 04-04 listen countdown, Badge Bus TX/countdown
readout, 5-repeat auto-disarm, safety cancellation, and full-stack safety
with softkey-pages P1/P2 and menu-favorites.
"""

from __future__ import annotations

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase

VMR_RAM = 0xFF9070
VMR_MAGIC = VMR_RAM + 0
VMR_STATE = VMR_RAM + 2
VMR_CH = VMR_RAM + 3
VMR_PENDING_PRESS = VMR_RAM + 4
VMR_REPEATS_REM = VMR_RAM + 12
VMR_EOF_SEEN = VMR_RAM + 19

VMR_STATE_IDLE = 0
VMR_STATE_REQUEST_START = 1
VMR_STATE_PLAYING = 2
VMR_STATE_WAIT_RX = 3
VMR_STATE_LISTEN = 4

MOX_FLAGS = 0xFF2018
DVS_ACK_FLAGS = 0xFF2041
DVS_CH_STATE = 0xFF2E9C
TX_RX_SEQ = 0xFF23FC
PANEL_GRID = 0xFF2A19


class _VoiceRepeatHelpers:
    """Shared F-LIST navigation and DSP 0x47 inspection helpers."""

    def _u8(self, addr: int) -> int:
        return self.ram(addr, 1)[0]

    def _dvs_cmds_since(self, start_count: int) -> list[int]:
        count = self.sim.dsp_summary().cmd_count - start_count
        log = self.sim.dsp_log()
        self.assertGreaterEqual(count, 0)
        self.assertLessEqual(count, len(log), "DSP command log overflowed")
        return [c.arg for c in log[len(log) - count :] if c.op == 0x47]

    def _highlight_flist_label(self, label: bytes) -> None:
        """Open F-LIST, find the page containing label (e.g. b'CH1'), highlight it."""
        self.assert_on_operating_screen()
        found_slot = None
        seen_pages = []
        for _ in range(8):
            self.tap("F", settle_ms=180)
            self.assert_in_flist()
            grid = self.panel_ram(PANEL_GRID, 80)
            cells = []
            item_idx = 0
            for s in range(10):
                cell_len = grid[19 + 6 * s] & 0x07
                cell = grid[20 + 6 * s : 20 + 6 * s + cell_len].strip(b" \x00")
                cells.append(cell)
                if cell_len == 0 or not cell:
                    continue
                if cell == label:
                    found_slot = item_idx
                    break
                item_idx += 1
            seen_pages.append((grid[3:11].strip(), cells))
            if found_slot is not None:
                break
        self.assertIsNotNone(
            found_slot, f"F-LIST item {label!r} not found in pages {seen_pages!r}"
        )
        for _ in range(12):
            cur = self.panel_ram(PANEL_GRID, 1)[0]
            if cur == found_slot:
                return
            self.turn_multi(1, step_ms=60, settle_ms=220)
        self.fail(f"could not move F-LIST cursor to slot {found_slot} ({label!r})")

    def _enable_pb(self) -> None:
        """Toggle F-LIST PB on if not already enabled (0xFF207A bit 1)."""
        if not (self._u8(0xFF207A) & 0x02):
            self._highlight_flist_label(b"PB")
            self.tap("MULTI", hold_ms=100, settle_ms=200)
            if self.in_flist():
                self.tap("CLAR", settle_ms=200)
            self.assert_on_operating_screen()
        self.assertTrue(self._u8(0xFF207A) & 0x02, "F-LIST PB did not enable")

    def _setup_usb_simplex(self, interval_s: int = 5, *, pb_on: bool = True) -> None:
        self.cat("FA014200000;", wait_ms=100)
        self.cat("MD02;", wait_ms=100)
        self.cat("ST0;", wait_ms=100)
        self.cat("EX05111;", wait_ms=150)
        self.cat(f"EX0404{interval_s:03d};", wait_ms=150)
        self.assert_cat("EX0404;", f"EX0404{interval_s:03d};")
        if pb_on:
            self._enable_pb()
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)

    def _assign_ch_to_softkey(self, ch_label: bytes = b"CH1", key: str = "A") -> None:
        """Assign CH1..CH5 to soft key A/B/C via standard F-LIST long-hold."""
        self._highlight_flist_label(ch_label)
        self.long_hold(key, hold_ms=1150, settle_ms=250)
        self.assert_on_operating_screen()
        slot = {"A": 0, "B": 1, "C": 2}[key]
        self.assert_softkey(slot, ch_label.decode("ascii"))

    def _arm_softkey_repeat(self, key: str = "A", expected_ch: int = 0) -> list[int]:
        """Long-hold soft key A/B/C (already assigned to CH1..CH5) until PLAYING."""
        before = self.sim.dsp_summary().cmd_count
        self.long_hold(key, hold_ms=1150, settle_ms=300)
        self.assert_on_operating_screen()
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_PLAYING,
            timeout_ms=600,
            poll_ms=20,
            description=f"voice-memory-repeat on {key} entered PLAYING",
        )
        self.wait_until(
            lambda: self._u8(TX_RX_SEQ) == 3 and bool(self._u8(MOX_FLAGS) & 0x10),
            timeout_ms=600,
            poll_ms=20,
            description="DVS TX keyed",
        )
        self.assertEqual(self._u8(VMR_CH), expected_ch)
        return self._dvs_cmds_since(before)


class VoiceMemoryRepeatAcceptance(_VoiceRepeatHelpers, RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "badge-bus",
        "voice-memory-repeat",
    )

    def test_boot_and_restart_stay_idle_zero_rf(self) -> None:
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self.dsp().tx_active)
        self.power_cycle()
        self.advance(400)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assert_wdt_healthy()

    def test_flist_multi_stays_stock_short_and_long(self) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._highlight_flist_label(b"CH1")
        before = self.sim.dsp_summary().cmd_count
        self.tap("MULTI", hold_ms=120, settle_ms=300)
        # Patch must remain IDLE and stock one-shot playback must run (0x47 0x2064).
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(VMR_PENDING_PRESS), 0)
        cmds = self._dvs_cmds_since(before)
        self.assertIn(0x2064, cmds, f"expected stock DVS CH1 play 0x2064, got {cmds!r}")
        # Stop stock one-shot, then confirm long-hold MULTI in F-LIST stays stock (never arms repeat).
        self.tap("MULTI", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        if not self.in_flist():
            self._highlight_flist_label(b"CH1")
        before_lh = self.sim.dsp_summary().cmd_count
        self.long_hold("MULTI", hold_ms=1150, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertIn(0x2064, self._dvs_cmds_since(before_lh))
        self.assert_wdt_healthy()

    def test_long_hold_refused_when_interval_off_or_pb_off_or_wrong_mode_or_split(
        self,
    ) -> None:
        # 0. F-LIST PB OFF (local speaker monitor only, no TX)
        self._setup_usb_simplex(interval_s=5, pb_on=False)
        self.assertFalse(self._u8(0xFF207A) & 0x02)
        self._assign_ch_to_softkey(b"CH1", "A")
        before = self.sim.dsp_summary().cmd_count
        self.long_hold("A", hold_ms=1150, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._dvs_cmds_since(before), [])

        # 1. Interval OFF (04-04 = 0)
        self._setup_usb_simplex(interval_s=0)
        before = self.sim.dsp_summary().cmd_count
        self.long_hold("A", hold_ms=1150, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._dvs_cmds_since(before), [])

        # 2. CW mode (not USB/LSB -> passes straight through to stock CW memory)
        self.cat("FA014060000;", wait_ms=100)
        self.cat("MD03;", wait_ms=100)
        self.cat("ST0;", wait_ms=100)
        self.cat("EX0404005;", wait_ms=150)
        self.assert_cat("MD0;", "MD03;")
        before = self.sim.dsp_summary().cmd_count
        self.long_hold("A", hold_ms=1150, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._dvs_cmds_since(before), [])

        # 3. Split active on USB
        self.cat("FA014200000;", wait_ms=100)
        self.cat("FB014205000;", wait_ms=100)
        self.cat("MD02;", wait_ms=100)
        self.cat("ST1;", wait_ms=100)
        self.cat("EX0404005;", wait_ms=150)
        self.assert_cat("MD0;", "MD02;")
        self.assert_cat("ST;", "ST1;")
        before = self.sim.dsp_summary().cmd_count
        self.long_hold("A", hold_ms=1150, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._dvs_cmds_since(before), [])
        self.assert_wdt_healthy()

    def test_long_hold_arms_tx_shows_badge_and_multi_cancels(self) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        cmds = self._arm_softkey_repeat("A", expected_ch=0)
        self.assertIn(0x2064, cmds, f"expected DVS CH1 start 0x2064, got {cmds!r}")
        self.assertEqual(self._u8(DVS_CH_STATE), 6)

        # Badge Bus should publish RP1 / TX on the operating frame.
        self.advance(250)
        op = self.operating_payload(board="panel")
        self.assertIn(b"\xc0RP1", op[56:100])

        # Any front-panel key (MULTI tap) cancels immediately and sends DVS stop 0x0000.
        before_stop = self.sim.dsp_summary().cmd_count
        self.tap("MULTI", settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        stop_cmds = self._dvs_cmds_since(before_stop)
        self.assertIn(0x0000, stop_cmds, f"expected DVS stop 0x0000, got {stop_cmds!r}")
        # Badge disappears once idle
        self.advance(250)
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        self.assert_wdt_healthy()

    def test_softkey_a_short_oneshot_long_repeat_and_tap_cancel(self) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")

        # 1. Short tap A -> stock one-shot (0x47 0x2064, repeat stays IDLE)
        before = self.sim.dsp_summary().cmd_count
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertIn(0x2064, self._dvs_cmds_since(before))

        # 2. Second tap A while stock one-shot is playing passes through to stop it immediately
        before_stop = self.sim.dsp_summary().cmd_count
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertIn(0x0000, self._dvs_cmds_since(before_stop))
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 3. Long hold A (~1 s) on operating screen -> arms repeat on CH1 with 5 repeats cap
        cmds = self._arm_softkey_repeat("A", expected_ch=0)
        self.assertEqual(self._u8(VMR_REPEATS_REM), 5)
        self.assertIn(0x2064, cmds)
        self.advance(250)
        self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])

        # 4. Tap A again while repeating -> cancels cleanly without re-triggering one-shot
        before_cancel = self.sim.dsp_summary().cmd_count
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        cancel_cmds = self._dvs_cmds_since(before_cancel)
        self.assertIn(0x0000, cancel_cmds)
        self.assertNotIn(0x2064, cancel_cmds)
        self.assert_wdt_healthy()

    def test_cancel_on_multi_turn_vfo_turn_cat_and_mic_ptt(self) -> None:
        # 1. MULTI turn cancels
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        self._arm_softkey_repeat("A", expected_ch=0)
        self.turn_multi(1, step_ms=60, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 2. VFO dial turn cancels immediately during TX
        self._arm_softkey_repeat("A", expected_ch=0)
        self.turn_vfo(1, step_ms=60, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 3. CAT MOX (MX1;) takes over cleanly during PLAYING; MX0; returns to RX.
        self._arm_softkey_repeat("A", expected_ch=0)
        self.advance(250)
        self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        self.assertEqual(self.cat("MX1;", wait_ms=250), "")
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
        self.assertEqual(self._u8(TX_RX_SEQ), 3)
        self.advance(250)
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        self.assertEqual(self.cat("MX0;", wait_ms=250), "")
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self.dsp().tx_active)

        # 4. Mic PTT takes over cleanly (patch disarms & clears DVS bit 4 while Mic PTT keeps TX)
        self._arm_softkey_repeat("A", expected_ch=0)
        self.ptt(True, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
        self.assertEqual(self._u8(TX_RX_SEQ), 3)
        self.ptt(False, settle_ms=250)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assert_wdt_healthy()

    def test_cancel_on_cat_commands_during_playing_and_listen(self) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        self.sim.set_dvs_playback(duration_ms=2000)
        armed_ready = self.sim.snapshot()

        # 1. During PLAYING: CAT commands accepted by stock firmware during DVS TX
        #    (EX0404000; disables beacon interval, PB00; stops DVS, MX1; takes over MOX TX).
        #    Stock CAT rejects/ignores FA/MD/ST/TX1 while DVS TX is already active.
        for label, cmd, release_cmd, expect_stop_0000 in (
            ("EX0404", "EX0404000;", None, True),
            ("PB00", "PB00;", None, True),
            ("MX1", "MX1;", "MX0;", True),
        ):
            with self.subTest(phase="PLAYING", cmd=label):
                self.sim.restore(armed_ready)
                self._arm_softkey_repeat("A", expected_ch=0)
                self.advance(250)
                self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
                before = self.sim.dsp_summary().cmd_count
                reply = self.cat(cmd, wait_ms=250)
                self.assertEqual(reply, "", f"{cmd} failed during PLAYING: {reply!r}")
                self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
                self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
                if expect_stop_0000:
                    self.assertIn(0x0000, self._dvs_cmds_since(before))
                self.advance(250)
                self.assertNotIn(
                    b"\xc0RP1", self.operating_payload(board="panel")[56:100]
                )
                if release_cmd is not None:
                    self.assertEqual(self._u8(TX_RX_SEQ), 3)
                    self.assertEqual(self.cat(release_cmd, wait_ms=250), "")
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
                self.assertFalse(self.dsp().tx_active)

        # 2. During LISTEN (RX gap): every CAT TX / freq / mode / split / interval command
        #    cancels immediately, clears the badge, leaves zero stuck TX, and never re-triggers.
        self.sim.restore(armed_ready)
        self.sim.set_dvs_playback(duration_ms=600)
        self._arm_softkey_repeat("A", expected_ch=0)
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_LISTEN,
            timeout_ms=1500,
            poll_ms=20,
            description="entered LISTEN for CAT cancel matrix",
        )
        self.advance(250)
        self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        listening_snap = self.sim.snapshot()

        for label, cmd, release_cmd in (
            ("TX1", "TX1;", "TX0;"),
            ("MX1", "MX1;", "MX0;"),
            ("FA", "FA014210000;", None),
            ("MD", "MD03;", None),
            ("ST", "ST1;", None),
            ("EX0404", "EX0404000;", None),
        ):
            with self.subTest(phase="LISTEN", cmd=label):
                self.sim.restore(listening_snap)
                before = self.sim.dsp_summary().cmd_count
                self.assertEqual(self.cat(cmd, wait_ms=250), "")
                self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
                self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
                self.advance(250)
                self.assertNotIn(
                    b"\xc0RP1", self.operating_payload(board="panel")[56:100]
                )
                if release_cmd is not None:
                    self.assertEqual(self._u8(TX_RX_SEQ), 3)
                    self.assertEqual(self.cat(release_cmd, wait_ms=250), "")
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
                self.assertFalse(self.dsp().tx_active)
                self.advance(5500)
                self.assertEqual(self._dvs_cmds_since(before), [])
                self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assert_wdt_healthy()

    def test_e2e_multicycle_eof_listen_countdown_and_5_repeat_auto_disarm(
        self,
    ) -> None:
        self._setup_usb_simplex(interval_s=2)
        self._assign_ch_to_softkey(b"CH1", "A")
        self.sim.set_dvs_playback(duration_ms=600)

        cursor = self.sim.dsp_summary().cmd_count
        self._arm_softkey_repeat("A", expected_ch=0)
        self.assertEqual(self._u8(VMR_REPEATS_REM), 5)
        play_count = sum(1 for c in self._dvs_cmds_since(cursor) if c == 0x2064)
        cursor = self.sim.dsp_summary().cmd_count

        # Play 1 (initial) + 5 repeats = 6 plays total.
        for expected_rem in (5, 4, 3, 2, 1):
            self.assertEqual(self._u8(VMR_REPEATS_REM), expected_rem)
            # Wait for DSP 0xC7 normal EOF -> WAIT_RX -> LISTEN (RX restored).
            self.wait_until(
                lambda: self._u8(VMR_STATE) == VMR_STATE_LISTEN,
                timeout_ms=1500,
                poll_ms=20,
                description=f"entered LISTEN after play (rem={expected_rem})",
            )
            self.assertEqual(self._u8(TX_RX_SEQ), 0)
            self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
            if expected_rem == 5:
                # Verify Badge Bus shows RP1 + countdown (02s or 01s) during listen gap.
                self.advance(250)
                badges = self.operating_payload(board="panel")[56:100]
                self.assertIn(b"\xc0RP1", badges)
                self.assertTrue(
                    b"\xc002s" in badges or b"\xc001s" in badges,
                    f"expected listen countdown badge, got {badges!r}",
                )

            # Wait for 2 s listen gap to expire and re-trigger next play.
            self.wait_until(
                lambda: (
                    self._u8(VMR_STATE) == VMR_STATE_PLAYING
                    and self._u8(VMR_REPEATS_REM) == expected_rem - 1
                ),
                timeout_ms=3200,
                poll_ms=20,
                description=f"re-triggered repeat (rem={expected_rem - 1})",
            )
            self.assertEqual(self._u8(TX_RX_SEQ), 3)
            play_count += sum(1 for c in self._dvs_cmds_since(cursor) if c == 0x2064)
            cursor = self.sim.dsp_summary().cmd_count

        # Final (6th) play finishes -> RX recovers -> auto-disarms cleanly to IDLE.
        self.assertEqual(self._u8(VMR_REPEATS_REM), 0)
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_IDLE,
            timeout_ms=1500,
            poll_ms=20,
            description="auto-disarmed to IDLE after 5th repeat",
        )
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self._u8(MOX_FLAGS) & 0x10)
        self.advance(250)
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])

        # Confirm exactly 6 CH1 starts (1 initial + 5 repeats) and zero extra TX afterward.
        before_quiet = self.sim.dsp_summary().cmd_count
        self.advance(3000)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertEqual(self._dvs_cmds_since(before_quiet), [])
        self.assertEqual(play_count, 6, f"expected 6 plays, got {play_count}")
        self.assert_wdt_healthy()

    def test_e2e_cancel_during_listen_and_empty_slot_abort(self) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        self._assign_ch_to_softkey(b"CH2", "B")
        # CH1 recorded (600 ms); CH2 empty (bit 1 -> DSP sends [0xC7, 0x41]).
        self.sim.set_dvs_playback(duration_ms=600, empty_mask=0x02)

        # 1. Cancel cleanly during the 5 s LISTEN countdown by tapping A.
        self._arm_softkey_repeat("A", expected_ch=0)
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_LISTEN,
            timeout_ms=1500,
            poll_ms=20,
            description="CH1 entered LISTEN",
        )
        self.advance(250)
        badges = self.operating_payload(board="panel")[56:100]
        self.assertIn(b"\xc0RP1", badges)
        before_cancel = self.sim.dsp_summary().cmd_count
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertEqual(self._dvs_cmds_since(before_cancel), [])
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        self.advance(5500)
        self.assertEqual(self._dvs_cmds_since(before_cancel), [])

        # 2. Empty slot CH2 on B -> DSP [0xC7, 0x41] aborts immediately with zero retry.
        before_empty = self.sim.dsp_summary().cmd_count
        self.long_hold("B", hold_ms=1150, settle_ms=400)
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_IDLE and self._u8(TX_RX_SEQ) == 0,
            timeout_ms=1500,
            poll_ms=20,
            description="empty slot CH2 aborted to IDLE",
        )
        self.advance(5500)
        empty_cmds = [c for c in self._dvs_cmds_since(before_empty) if c == 0x2164]
        self.assertEqual(
            len(empty_cmds), 1, f"empty slot must not retry, got {empty_cmds!r}"
        )
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assert_wdt_healthy()


class VoiceMemoryRepeatTxBusAcceptance(_VoiceRepeatHelpers, RadioTestCase):
    """Exercise voice-memory-repeat's TX-Bus guard alongside tx-bus + quick-tune."""

    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "badge-bus",
        "function-pages",
        "menu-favorites",
        "softkey-pages",
        "tx-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
        "voice-memory-repeat",
    )

    def test_tx_bus_idle_works_active_quick_tune_blocks_and_cancels_listen(
        self,
    ) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        self.assert_cat(
            "FK01W,MODEKEYS,SSBB,TOOL:QTUNE;",
            "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;",
        )
        self.advance(200)
        self.assert_softkey(1, "QTUNE")

        # 1. With tx-bus + quick-tune installed and idle, voice-memory-repeat arms & cancels cleanly.
        cmds = self._arm_softkey_repeat("A", expected_ch=0)
        self.assertIn(0x2064, cmds)
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 2. While quick-tune owns TX Bus, long-holding [A] is refused (zero DVS commands).
        self.tap("B", settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(self._u8(TX_RX_SEQ), 3)
        before_blocked = self.sim.dsp_summary().cmd_count
        self.long_hold("A", hold_ms=1150, settle_ms=250)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._dvs_cmds_since(before_blocked), [])
        # Quick Tune aborted on key press or can be stopped cleanly to return to idle RX.
        if self.dsp().tx_active:
            self.tap("CLAR", settle_ms=300)
        self.assertFalse(self.dsp().tx_active)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 3. During LISTEN, starting quick-tune cancels voice-memory-repeat immediately.
        self.sim.set_dvs_playback(duration_ms=600)
        self._arm_softkey_repeat("A", expected_ch=0)
        self.wait_until(
            lambda: self._u8(VMR_STATE) == VMR_STATE_LISTEN,
            timeout_ms=1500,
            poll_ms=20,
            description="entered LISTEN before quick-tune",
        )
        self.advance(250)
        self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        before_qt = self.sim.dsp_summary().cmd_count
        self.tap("B", settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.advance(250)
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        if self.dsp().tx_active:
            self.tap("CLAR", settle_ms=300)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self.dsp().tx_active)
        # Advancing past the 5 s listen interval emits zero DVS starts.
        self.advance(5500)
        self.assertEqual(self._dvs_cmds_since(before_qt), [])
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assert_wdt_healthy()


class VoiceMemoryRepeatTxBusGuardTests(_VoiceRepeatHelpers, RadioTestCase):
    """Isolate voice-memory-repeat's TX-Bus guard (tx_call 0x0100 & 0x0200).

    Builds the real tx-bus + voice-memory-repeat stack (without quick-tune's
    modal key handler) and restores the stock jsr at 0x02e670 so real tx_abi
    (0x42500) and tx_call (0x42504) run unmodified while txb_active can be
    held busy with zero stock TX/spot flags and zero front-panel key events.
    """

    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "badge-bus",
        "tx-bus",
        "voice-memory-repeat",
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches)
        assert main[0x42500:0x42504] == bytes.fromhex("54015301")
        assert main[0x02E670] == 0x5E
        image = bytearray(main)
        image[0x02E670:0x02E674] = bytes.fromhex("5e02f0a6")
        return bytes(image), panel

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def _set_tx_bus_active(self, active_byte: int) -> None:
        self._set_main_ram(0xFF9030, b"QT\x00\x00" + bytes([active_byte, 0]))

    def test_tx_bus_guard_blocks_arming_and_cancels_listen_for_both_owners(
        self,
    ) -> None:
        self._setup_usb_simplex(interval_s=5)
        self._assign_ch_to_softkey(b"CH1", "A")
        self.sim.set_dvs_playback(duration_ms=600)
        ready = self.sim.snapshot()

        # Owner 1 (Quick Tune: txb_active = 0x02 -> tx_call(0x0100) == 2)
        # Owner 2 (SWR Sweep:  txb_active = 0x06 -> tx_call(0x0200) == 2)
        for owner, active_byte in (("quick-tune", 0x02), ("swr-sweep", 0x06)):
            with self.subTest(phase="arm-refused", owner=owner):
                self.sim.restore(ready)
                self._set_tx_bus_active(active_byte)
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
                self.assertEqual(self._u8(0xFF2019) & 0x06, 0)
                before = self.sim.dsp_summary().cmd_count
                self.long_hold("A", hold_ms=1150, settle_ms=250)
                self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
                self.assertEqual(self._dvs_cmds_since(before), [])
                self.assertEqual(self._u8(TX_RX_SEQ), 0)

            with self.subTest(phase="listen-cancelled", owner=owner):
                self.sim.restore(ready)
                self._set_tx_bus_active(0x00)
                self._arm_softkey_repeat("A", expected_ch=0)
                self.wait_until(
                    lambda: self._u8(VMR_STATE) == VMR_STATE_LISTEN,
                    timeout_ms=1500,
                    poll_ms=20,
                    description=f"entered LISTEN before {owner} TX-Bus claim",
                )
                self.advance(250)
                self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
                before = self.sim.dsp_summary().cmd_count

                # Assert TX-Bus ownership with zero front-panel keys and zero TX/spot flags.
                self._set_tx_bus_active(active_byte)
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
                self.assertEqual(self._u8(0xFF2019) & 0x06, 0)
                self.wait_until(
                    lambda: self._u8(VMR_STATE) == VMR_STATE_IDLE,
                    timeout_ms=200,
                    poll_ms=10,
                    description=f"LISTEN cancelled by {owner} TX-Bus guard",
                )
                self.advance(250)
                self.assertNotIn(
                    b"\xc0RP1", self.operating_payload(board="panel")[56:100]
                )
                self.advance(5500)
                self.assertEqual(self._dvs_cmds_since(before), [])
                self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
                self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assert_wdt_healthy()


class StackedVoiceMemoryRepeatAcceptance(_VoiceRepeatHelpers, RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "badge-bus",
        "function-pages",
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
        "tx-bus",
        "quick-tune",
        "swr-meter",
        "menu-bus",
        "swr-hold",
        "s-meter-hold",
        "cat-atas-tune",
        "voice-memory-repeat",
    )
    upstream_patches = UPSTREAM_RECOMMENDED

    def test_stacked_p1_p2_and_shift_favorite_behaviors(self) -> None:
        self._setup_usb_simplex(interval_s=5)

        # 1. Page 1 (P1): assign CH1 to A via stock F-LIST long-hold, and bind B to
        #    a Menu override (16-03 HF PWR) via softkey-pages CAT FK so we test mixed
        #    stock-CH + Menu-override cancellation during TX (softkey-pages modal_key[3]
        #    consumes B during TX before voice-memory-repeat modal_key[6]).
        self._assign_ch_to_softkey(b"CH1", "A")
        self.assert_cat(
            "FK01W,MODEKEYS,SSBB,MENU:1603;", "FK01V,MODEKEYS,SSBB,MENU:1603;"
        )
        self.advance(200)
        self.assert_softkey(1, "HFP")

        cmds_p1 = self._arm_softkey_repeat("A", expected_ch=0)
        self.assertIn(0x2064, cmds_p1)
        self.advance(250)
        self.assertIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])
        before_b_cancel = self.sim.dsp_summary().cmd_count
        self.tap("B", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertIn(0x0000, self._dvs_cmds_since(before_b_cancel))

        # Re-arm A and verify tapping A cancels cleanly too.
        self._arm_softkey_repeat("A", expected_ch=0)
        self.tap("A", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 2. Flip to Page 2 (P2) via [F] + [CLAR], assign CH2 to B, verify short=once, long=repeat.
        self.chord("F", "CLAR", settle_ms=300)
        self.assert_on_operating_screen()
        self._assign_ch_to_softkey(b"CH2", "B")

        before_p2_short = self.sim.dsp_summary().cmd_count
        self.tap("B", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertIn(0x2164, self._dvs_cmds_since(before_p2_short))
        self.tap("B", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        cmds_p2 = self._arm_softkey_repeat("B", expected_ch=1)
        self.assertIn(0x2164, cmds_p2)
        self.assertEqual(self._u8(VMR_REPEATS_REM), 5)
        self.advance(250)
        self.assertIn(b"\xc0RP2", self.operating_payload(board="panel")[56:100])
        self.tap("B", hold_ms=120, settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # 3. Shift favorite ([F] + [A] via menu-favorites) bound to CH1 plays one-shot only.
        self._highlight_flist_label(b"CH1")
        self.chord("F", "A", settle_ms=300)
        self.assert_on_operating_screen()
        before_shift = self.sim.dsp_summary().cmd_count
        self.chord("F", "A", settle_ms=300)
        self.assertEqual(self._u8(VMR_STATE), VMR_STATE_IDLE)
        self.assertIn(0x2064, self._dvs_cmds_since(before_shift))
        self.assert_wdt_healthy()
