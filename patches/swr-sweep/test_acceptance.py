"""Exercise the selectable SWR Sweep patch stack on stock MAIN and PANEL."""

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase

BASE = (
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "scratch-bus",
    "swr-meter",
    "swr-replay",
    "swr-sweep",
)
TOKEN, PHASE, TRACE = 0xFF90FC, 0xFF9092, 0xFF909C
SB_TOKEN, SB_TTL, SB_PHASE = 0xFF9094, 0xFF9098, 0xFF909A
TX, SEQ, BUS, GRID = 0xFF23A6, 0xFF23FC, 0xFF9034, 0xFF2A19
REST, NEXT, RESULT = b"\x0a", b"\x0b", b"\x08"
BLANK, STEP_SETTLE = b"\x0c", b"\x0d"


class ScanStack(RadioTestCase):
    patches = BASE
    scale = 128

    def assert_released(self):
        self.assert_ram(TOKEN, bytes(4))
        self.assert_ram(PHASE, bytes(2))
        self.assert_ram(0xFF901F, bytes(1))
        self.assert_ram(0xFF905D, bytes(1))

    def assert_centered_notice(self, reason):
        self.assertEqual(self.panel_ram(GRID, 2), b"\x01\x0a")
        self.assertEqual(self.panel_ram(GRID + 3, 16).rstrip(), reason)
        self.assertEqual(self.panel_ram(GRID + 19, 6), bytes(6))
        self.assertEqual(self.panel_ram(GRID + 25, 6), b"\x84BACK ")
        self.assertEqual(self.panel_ram(GRID + 31, 6), bytes(6))

    @classmethod
    def stack_fram_setup(cls):
        def _seed_scan_fram(fram: bytearray) -> None:
            # Distinct synthetic 5/10/20/50/100 W curves, not hardware settings.
            for band in range(10):
                offset = 0x3C + 15 * band
                fram[offset : offset + 15] = bytes(
                    [0xC0] * 3 + [0x90] * 3 + [0x60] * 3 + [0x40] * 3 + [0x20] * 3
                )
            for offset in (0xDF, 0xE3, 0xE7):
                fram[offset] = cls.scale

        return _seed_scan_fram, f"swr-sweep-all-bands-{cls.scale}"

    def setup_vfo(self, setup):
        # A CAT command sent while boot is settling can be lost. Send mode (MD)
        # before frequency (FA) so stock CW pitch offset does not shift FA away
        # from the requested exact frequency, then verify both before opening MODS.
        cmds = [c + ";" for c in setup.split(";") if c]
        ordered = [c for c in cmds if c.startswith("MD")] + [
            c for c in cmds if not c.startswith("MD")
        ]
        fa_cmd = next((c for c in cmds if c.startswith("FA")), None)
        md_cmd = next((c for c in cmds if c.startswith("MD")), None)
        for _ in range(5):
            for cmd in ordered:
                self.cat(cmd, wait_ms=150)
            ok_fa = fa_cmd is None or self.cat("FA;") == fa_cmd
            ok_md = md_cmd is None or self.cat("MD0;") == md_cmd
            if ok_fa and ok_md:
                break
        else:
            self.fail(f"Could not establish {setup}")

    def select_sweep(self, setup="FA014200000;MD02;"):
        self.setup_vfo(setup)
        self.highlight_mod(b"SWEEP")
        self.assert_ram(BUS, bytes(1))

    def start(self, *, repeat=False):
        self.press("MULTI", settle_ms=1250 if repeat else 110)
        self.assert_ram(PHASE, bytes([1]))
        self.assert_ram(BUS, bytes(1))
        self.release("MULTI", settle_ms=1)

    def gate(self):
        return bool(self.sim.main_io_shadow(0xFFFBA4) & 4)

    def relay(self):
        return bool(self.sim.main_io_shadow(0xFFFBA4) & 2)

    def hz(self):
        return int.from_bytes(self.ram(TX, 4))

    def stopped(self, expected_hz=14_200_000):
        self.advance(450)
        self.assert_released()
        self.assert_ram(TRACE, bytes(64))
        self.assert_ram(BUS, bytes(1))
        self.assert_ram(SEQ, bytes(1))
        self.assertFalse(self.gate())
        self.assertFalse(self.relay())
        self.assertEqual(self.ram(0xFF2019)[0] & 0x40, 0)
        self.assert_ram(0xFF23FE, bytes(1))
        self.assertEqual(self.hz(), expected_hz)
        self.assert_wdt_healthy()

    def enter_rest(self):
        self.select_sweep()
        self.start(repeat=True)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(lambda: self.ram(PHASE) == REST, poll_ms=5, timeout_ms=10_000)
        self.assertEqual(self.hz(), 14_200_000)
        self.assertFalse(self.gate())
        self.assert_ram(TRACE + 41, b"\x29")

    def snapshot_ram(self, *writes):
        """Modify a private in-memory RadioSim snapshot, never the stock image."""
        snap = bytearray(self.sim.snapshot())
        prefix = self.ram(0xFF2000, 64)
        self.assertEqual(snap.count(prefix), 1)
        base = snap.index(prefix) - 0xFF2000
        for addr, value in writes:
            snap[base + addr : base + addr + len(value)] = value
        self.sim.restore(bytes(snap))

    def operating_state(self):
        status = self.sim.status()
        dsp = self.dsp()
        self.assertFalse(status.tx_led or dsp.tx_active or status.atas_motor_dir)
        return (
            self.ram(0xFF20CA, 180),  # active mode and VFO settings
            self.ram(0xFF2372, 8),  # both VFOs
            self.ram(0xFF20B8, 6),  # offset and active frequency
            self.ram(0xFF8CD3),  # split
            self.ram(0xFF8D1F),  # meter selection
            self.ram(0xFF8DCC, 6),  # power settings
            dsp.rx_mode,
            # Command 0x51 caches the last TX, not the current RX mode.
            # Check the next ordinary PTT separately after dismissal.
            dsp.width_code,
            dsp.rx_if_shift,
            dsp.tx_if_shift,
            status.fc50_cmd_count,
        )

    def sweep(self, center, mode, *, step=5, bottom=None, cursor=20):
        self.select_sweep(f"FA{center:09d};MD0{mode};PC050;")
        original = self.operating_state()
        self.start()
        writes = self.sim.status().fram_write_count
        before = self.sim.fram_bytes()
        if bottom is None:
            bottom = (center + 500) // 1000 - 20 * step
        self.assert_ram(TRACE + 42, bytes([step, cursor]) + bottom.to_bytes(2))
        points, durations = [], []
        last = self.hz()
        on = None
        was_relay = False
        relay_rises = 0
        relay_falls = 0
        for ms in range(0, 12_000, 5):
            self.advance(5)
            hz = self.hz()
            gate = self.gate()
            relay = self.relay()
            if relay and not was_relay:
                relay_rises += 1
            elif not relay and was_relay:
                relay_falls += 1
            was_relay = relay
            if hz != last:
                self.assertIsNone(on)
                self.assertFalse(gate)
                if len(points) == 0 or len(points) == 41:
                    self.assertFalse(relay)
                    self.assert_ram(SEQ, bytes(1))
                    self.assert_ram(BUS, bytes(1))
                else:
                    self.assertTrue(relay)
                    self.assert_ram(SEQ, bytes([3]))
                    self.assert_ram(BUS, bytes([7]))
                last = hz
            if gate:
                self.assertTrue(relay)
                self.assert_ram(BUS, bytes([7]))
                if on is None:
                    on = ms
                    points.append(hz)
                    # Two explicit gaps and a dip, supplied only after key-up.
                    i = len(points) - 1
                    self.set_meters(
                        fwd_power=0 if i == 5 else 100,
                        rev_power=0 if i == 30 else 8 + abs(i - 17),
                        settle_ms=0,
                    )
                if ms - on >= 55:
                    self.assert_ram(0xFF2401, bytes([0x20]))
                    self.assert_ram(0xFF2403, bytes([0x20]))
            elif on is not None:
                durations.append(ms - on)
                on = None
            if self.ram(PHASE, 1) == bytes([8]):
                break
        self.assertEqual(points, [(bottom + step * i) * 1000 for i in range(41)])
        self.assertEqual(len(durations), 41)
        self.assertEqual(relay_rises, 1)
        self.assertEqual(relay_falls, 1)
        self.assertFalse(self.relay())
        self.assertEqual(self.ram(0xFF2019)[0] & 0x40, 0)
        self.assert_ram(0xFF23FE, bytes(1))
        self.assertTrue(all(65 <= t <= 105 for t in durations), durations)
        self.assert_ram(PHASE, bytes([8]))
        self.assertEqual(self.hz(), center)
        self.advance(350)
        self.assertEqual(self.operating_state(), original)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), before)
        tag = b"SPLT1\0" if step == 5 else b"SPLT2" + bytes([step])
        self.assertEqual(self.panel_ram(GRID + 2, 6), tag)
        self.assertEqual(int.from_bytes(self.panel_ram(GRID + 63, 2)), bottom)
        trace = self.panel_ram(GRID + 65, 44)
        self.assertEqual(trace[41:], bytes([41, cursor, 0]))
        self.assertEqual([i for i, v in enumerate(trace[:41]) if not v], [5, 30])
        self.assertEqual(trace[17], 11)
        self.assertGreater(trace[0], trace[17])
        self.assertGreater(trace[40], trace[17])
        prior = self.lcd()
        direction = -1 if cursor == 40 else 1
        self.turn_multi(direction)
        self.advance(250)
        self.assertEqual(self.panel_ram(GRID + 65 + 42), bytes([cursor + direction]))
        self.assertNotEqual(prior, self.lcd())
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.assert_released()
        self.assertFalse(self.gate())
        self.tap("F")
        self.ptt(True, settle_ms=230)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(self.dsp().tx_mode, original[6])
        self.assertEqual(self.hz(), center)
        self.ptt(False)
        self.assert_wdt_healthy()


class FrontPanelScan(ScanStack):
    def check_pass(self, center, *, dirty=False):
        self.highlight_mod(b"SWEEP")
        self.assertEqual(self.hz(), center)
        original = self.operating_state()
        writes = self.sim.status().fram_write_count
        if dirty:
            self.assertEqual(self.ram(0xFF200D)[0] & 0xC0, 0x40)
        self.start()
        if dirty:
            # Plain VFO: the stock save writes the band pair and a 90-byte record.
            self.assertEqual(self.sim.status().fram_write_count - writes, 92)
            self.assertEqual(
                self.sim.fram_bytes()[0x9F6:0x9FA], center.to_bytes(4, "big")
            )
        saved = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        points = []
        keyed_ms = 0
        checked = []
        for _ in range(1200):
            self.advance(10)
            if self.gate():
                self.assert_ram(BUS, b"\x07")
                if not keyed_ms:
                    points.append(self.hz())
                keyed_ms += 10
                if keyed_ms == 60:
                    self.assertIn(self.dsp().tx_mode_name, ("CW-U", "CW-L"))
                    self.assert_ram(0xFF2401, b"\x20")
                    self.assert_ram(0xFF2403, b"\x20")
                    checked.append(self.hz())
            else:
                keyed_ms = 0
            if self.ram(PHASE) == RESULT:
                break
        low = ((center + 500) // 1000) * 1000 - 100_000
        self.assertEqual(points, list(range(low, low + 200001, 5000)))
        self.assertEqual(checked, points)
        self.assert_ram(PHASE, RESULT)
        self.advance(350)
        self.assertEqual(self.hz(), center)
        self.assertEqual(self.operating_state(), original)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), saved)
        self.assert_wdt_healthy()

    def test_tuned_lsb(self):
        self.setup_vfo("FA007158990;MD01;")
        self.turn_vfo(1)
        self.check_pass(7_159_000, dirty=True)

    def test_panel_cw_to_lsb(self):
        self.cat("MD03;", wait_ms=350)
        self.cat("FA007158300;", wait_ms=350)
        self.assertEqual(self.ram(0xFF200D)[0] & 0xC0, 0)
        self.long_hold("BAND", hold_ms=1200, settle_ms=350)
        for _ in range(16):
            self.sim.turn_main_dial(-5, step_ms=0)
            self.advance(35)  # scroll the stock MODE picker, not the VFO
        self.advance(3200)
        self.assert_ram(0xFF20CA, b"\x00")
        self.check_pass(7_159_000, dirty=True)

    def test_tuned_cw(self):
        self.cat("MD03;", wait_ms=350)
        self.cat("FA007158995;", wait_ms=350)
        self.turn_vfo(1)
        self.assert_ram(0xFF20CA, b"\x02")
        self.check_pass(7_159_000, dirty=True)

    def test_reboot_mid_pass_keeps_dial_frequency(self):
        self.setup_vfo("FA007158990;MD01;")
        self.turn_vfo(1)
        self.highlight_mod(b"SWEEP")
        self.start(repeat=True)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(self.gate, poll_ms=5)
        self.assertEqual(self.hz(), 7_059_000)
        self.power_cycle()
        self.assert_released()
        self.assertFalse(self.gate())
        self.assertEqual(self.hz(), 7_159_000)

    def test_active_b(self):
        self.cat("FA007155000;FB007159000;", wait_ms=500)
        fram = bytearray(self.sim.fram_bytes())
        fram[0x153] |= 0x80  # stock RX selector, not the split bit
        self.sim.load_fram(fram)
        self.power_cycle()
        self.assertEqual(self.ram(0xFF8CD3)[0] & 0x90, 0x80)
        self.assertEqual(self.hz(), 7_159_000)
        self.turn_vfo(1)
        self.assertEqual(self.ram(0xFF200D)[0] & 0x30, 0x10)
        self.check_pass(7_159_010)
        self.assertEqual(
            self.sim.fram_bytes()[0x17AC:0x17B0], (7_159_010).to_bytes(4, "big")
        )

    def test_switching_receiver_does_not_park_a_scan_point(self):
        self.select_sweep()
        records = self.ram(0xFF20CA, 180)
        self.start()
        self.wait_until(self.gate, poll_ms=5)
        self.assertNotEqual(self.hz(), 14_200_000)
        self.snapshot_ram((0xFF8CD3, b"\x80"))
        self.advance(500)
        self.assert_released()
        self.assertFalse(self.gate())
        self.assert_ram(0xFF20CA, records)

    def test_pending_full_and_frequency_saved_only_at_home(self):
        self.select_sweep()
        self.snapshot_ram((0xFF200D, b"\xd0"))  # A full + frequency, B frequency
        self.start()
        self.assertEqual(self.ram(0xFF200D)[0] & 0xF0, 0x10)
        self.wait_until(self.gate, poll_ms=5)
        self.tap("F")
        self.stopped()
        self.assertEqual(self.ram(0xFF200D)[0] & 0xF0, 0x10)

    def test_dual_full_record_save_flushes_both_vfos_and_sweeps(self):
        # Issue #291: stock MAIN sets 0xff200d bit 7 (VFO-A) or bit 5 (VFO-B)
        # without flushing on common front-panel operations and clears BOTH bits
        # on a full flush. Verify SWEEP flushes both records safely (no lost
        # saves, no SWEEP BUSY latch) for both active VFO-A and active VFO-B.
        self.setup_vfo("FA014200000;MD02;")
        self.cat("FB007150000;", wait_ms=300)
        # Modify both RAM VFO records without flushing, then mark 0xf0 dirty.
        self.snapshot_ram(
            (0xFF20CA + 74, (14_215_000).to_bytes(4, "big")),
            (0xFF23A2, (14_215_000).to_bytes(4, "big")),
            (0xFF23A6, (14_215_000).to_bytes(4, "big")),
            (0xFF2124 + 74, (7_165_000).to_bytes(4, "big")),
            (0xFF200D, b"\xf0"),
        )
        self.highlight_mod(b"SWEEP")
        self.start()
        # Both full saves cleared, active A freq bit cleared, inactive B freq bit preserved.
        self.assertEqual(self.ram(0xFF200D)[0] & 0xF0, 0x10)
        self.assertEqual(self.ram(0xFF2012)[0] & 0x08, 0x00)
        # Confirm both modified VFO records were persisted to FRAM!
        fram_after = self.sim.fram_bytes()
        self.assertIn((14_215_000).to_bytes(4, "big"), fram_after)
        self.assertIn((7_165_000).to_bytes(4, "big"), fram_after)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(
            lambda: self.ram(PHASE) == RESULT, poll_ms=10, timeout_ms=12_000
        )
        self.assertEqual(self.hz(), 14_215_000)
        self.assert_ram(SB_PHASE, b"\x01")
        self.tap("F")
        self.stopped(14_215_000)

        # Now repeat with VFO-B active (split bit 7 = 1) and 0xf0 dirty.
        self.cat("FA014200000;FB007159000;", wait_ms=500)
        fram = bytearray(self.sim.fram_bytes())
        fram[0x153] |= 0x80
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assertEqual(self.ram(0xFF8CD3)[0] & 0x90, 0x80)
        self.snapshot_ram(
            (0xFF20CA + 74, (14_225_000).to_bytes(4, "big")),
            (0xFF2124 + 74, (7_175_000).to_bytes(4, "big")),
            (0xFF23A2, (7_175_000).to_bytes(4, "big")),
            (0xFF23A6, (7_175_000).to_bytes(4, "big")),
            (0xFF200D, b"\xf0"),
        )
        self.highlight_mod(b"SWEEP")
        self.start()
        self.assertEqual(self.ram(0xFF200D)[0] & 0xF0, 0x40)
        self.assertEqual(self.ram(0xFF2012)[0] & 0x08, 0x08)
        fram_after_b = self.sim.fram_bytes()
        self.assertIn((14_225_000).to_bytes(4, "big"), fram_after_b)
        self.assertIn((7_175_000).to_bytes(4, "big"), fram_after_b)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(
            lambda: self.ram(PHASE) == RESULT, poll_ms=10, timeout_ms=12_000
        )
        self.assertEqual(self.hz(), 7_175_000)
        self.assert_ram(SB_PHASE, b"\x01")
        self.tap("F")
        self.stopped(7_175_000)

    def test_new_dial_save_before_release_cancels(self):
        self.select_sweep()
        self.press("MULTI", settle_ms=110)
        self.snapshot_ram((0xFF200D, b"\x40"))
        self.release("MULTI", settle_ms=1)
        self.stopped()
        self.assertEqual(self.ram(0xFF200D)[0] & 0x40, 0x40)

    def test_simplex_modes(self):
        boot = self.sim.snapshot()
        for md, mode in (
            ("7", 3),
            ("5", 4),
            ("4", 5),
            ("6", 6),
            ("9", 7),
            ("8", 8),
            ("C", 9),
        ):
            with self.subTest(md=md):
                self.sim.restore(boot)
                self.cat(f"MD0{md};", wait_ms=350)
                self.cat("FA014200370;", wait_ms=350)
                self.assert_ram(0xFF20CA, bytes([mode]))
                self.check_pass(14_200_370)


class AdaptiveScan(ScanStack):
    def test_regional_40m_limit(self):
        # Simulate a stock profile ending at 7.2 MHz. The old 200 kHz
        # plan would start and then fail partway through this pass.
        fram = bytearray(self.sim.fram_bytes())
        fram[7] = 2
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_ram(0xFF200B, b"\x02")
        self.sweep(7_150_000, 1, step=2)

    def test_repeat_narrow_grid(self):
        self.select_sweep("FA010105370;MD03;")
        self.start(repeat=True)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(lambda: self.ram(PHASE) == REST, poll_ms=5, timeout_ms=10000)
        self.assertEqual(self.hz(), 10_105_370)
        self.advance(350)
        self.assertEqual(self.panel_ram(GRID + 2, 6), b"VPLT2\x01")
        self.wait_until(self.gate, poll_ms=5)
        self.assertEqual(self.hz(), 10_101_000)
        self.advance(500)
        self.assertEqual(self.panel_ram(GRID + 2, 6), b"UPLT2\x01")
        self.tap("MULTI")
        self.advance(350)
        self.assert_ram(PHASE, RESULT)
        self.assertEqual(self.hz(), 10_105_370)
        self.assertEqual(self.panel_ram(GRID + 2, 6), b"WPLT2\x01")
        self.assertEqual(self.panel_ram(GRID + 65 + 42), b"\x04")
        self.assertFalse(self.gate())

    def test_160m(self):
        self.sweep(1_900_000, 1, step=4)

    def test_80m(self):
        self.sweep(3_570_000, 1, step=3)

    def test_40m_lower_edge(self):
        self.sweep(7_000_000, 1, step=1, bottom=7001, cursor=0)

    def test_30m_upper_edge(self):
        self.sweep(10_149_900, 2, step=1, bottom=10109, cursor=40)

    def test_20m_cw(self):
        self.sweep(14_050_000, 3, step=2)

    def test_20m_phone(self):
        self.sweep(14_300_000, 2, step=2)

    def test_17m(self):
        self.sweep(18_118_000, 2, step=2)

    def test_15m(self):
        self.sweep(21_200_000, 2)

    def test_12m(self):
        self.sweep(24_940_000, 2, step=2)

    def test_10m(self):
        self.sweep(28_400_000, 2)

    def test_6m(self):
        self.sweep(50_125_000, 2)


class AutomaticScan(ScanStack):
    def test_20m_scan(self):
        self.sweep(14_200_370, 2)

    def test_repeat_renews_after_complete_passes_beyond_old_lease(self):
        self.select_sweep()
        self.start(repeat=True)
        start = self.sim.status()
        fram = self.sim.fram_bytes()
        home = 14_200_000
        points, rests, handoffs = [], [], []
        was_on = False
        prior_phase = None
        token = self.ram(TOKEN, 4)
        seen_refresh = False
        passes = 8
        for ms in range(10, 110_001, 10):
            self.advance(10)
            gate = self.gate()
            phase = self.ram(PHASE)
            self.assertNotIn(phase, (b"\0", RESULT), (ms, len(points)))
            if gate and not was_on:
                lap, slot = divmod(len(points), 41)
                points.append(self.hz())
                self.set_meters(
                    fwd_power=100,
                    rev_power=0 if lap == 1 and slot == 0 else (20, 10, 15)[lap % 3],
                    settle_ms=0,
                )
            was_on = gate
            if phase in (REST, NEXT):
                self.assertEqual(self.hz(), home)
                self.assertFalse(gate)
                self.assertFalse(self.relay())
                self.assert_ram(SEQ, b"\0")
                self.assert_ram(BUS, b"\0")
            if phase == REST and prior_phase != REST:
                rests.append(ms)
                self.assertEqual(len(points), 41 * len(rests))
            current_token = self.ram(TOKEN, 4)
            if current_token != token:
                self.assertEqual(phase, NEXT)
                self.assertEqual(
                    int.from_bytes(current_token), int.from_bytes(token) + 256
                )
                self.assertEqual(len(points), 41 * len(rests))
                self.assertGreaterEqual(ms - rests[-1], 1500)
                self.assertGreaterEqual(int.from_bytes(self.ram(SB_TTL, 2)), 3999)
                self.assert_ram(SB_TOKEN, current_token)
                handoffs.append(ms)
                token = current_token
            if (
                44 <= len(points) <= 48
                and self.panel_ram(GRID + 2) == b"U"
                and self.panel_ram(GRID + 65 + 42)[0] >= 2
            ):
                record = self.panel_ram(GRID + 65, 44)
                self.assertEqual(record[0], 0)  # gap replaces the old reading
                self.assertEqual(record[1], 12)
                self.assertEqual(record[40], 0)  # no stale tail at the new cursor
                self.assertIn(record[42], range(2, 8))
                seen_refresh = True
            if len(rests) == passes:
                break
            prior_phase = phase
        self.assertTrue(seen_refresh)
        self.assertEqual(len(rests), passes)
        self.assertEqual(len(handoffs), passes - 1)
        self.assertGreater(handoffs[-1], 40_000)
        self.assertEqual(
            points, list(range(home - 100_000, home + 100_001, 5000)) * passes
        )
        self.tap("MULTI")
        self.advance(2000)  # no automatic restart after a pause during RX rest
        self.assert_ram(PHASE, RESULT)
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"SPLT1")
        self.assertEqual(self.panel_ram(GRID + 65, 41), bytes([12]) * 41)
        self.assertEqual(self.hz(), home)
        self.assert_ram(TOKEN, bytes(4))
        self.assert_ram(TRACE, bytes(64))
        self.assert_ram(SB_PHASE, b"\x01")  # free, no display timeout
        self.assertFalse(self.gate())
        self.tap("F")
        self.stopped()
        self.assertEqual(self.sim.status().fram_write_count, start.fram_write_count)
        self.assertEqual(self.sim.fram_bytes(), fram)

    def test_rx_rest_and_next_pass_faults_do_not_restart(self):
        self.enter_rest()
        for phase in (REST, NEXT):
            self.wait_until(lambda: self.ram(PHASE, 2) == phase + b"\x01", poll_ms=1)
            saved = self.sim.snapshot()
            token = self.ram(SB_TOKEN, 4)
            for addr, value in (
                (0xFF9091, b"\x07"),  # global cancel, including at the handoff
                (SB_TTL, b"\x00\x01"),  # expiry on the next tick wins over renewal
                (TRACE + 58, b"\x00\x00"),  # overdue budget cannot wrap around
                (TRACE + 58, b"\x00\x01"),  # no advancement on the deadline tick
                (TRACE + 41, b"\x28"),  # not a completed 41-point pass
                (TRACE + 41, b"\xff"),  # invalid point counter
                (PHASE + 1, b"\x00"),  # invalid countdown cannot wrap around
                (0xFF202F, b"\x00"),  # loss of PANEL ready
                (0xFF2031, b"\x40"),  # stock popup wins
                (0xFF2011, b"\x80"),  # stock TX/display indication is not RX
            ):
                with self.subTest(phase=phase, addr=hex(addr), value=value.hex()):
                    self.sim.restore(saved)
                    self.snapshot_ram((addr, value))
                    for _ in range(15):
                        self.advance(10)
                        self.assertFalse(self.ram(BUS)[0] & 1)
                        self.assertFalse(self.gate())
                    if addr == 0xFF2011:
                        # The synthetic stuck TX indication does not clear on
                        # its own. The consumer must wait rather than assume RX.
                        self.assert_ram(PHASE, b"\x09")
                        self.assert_ram(TOKEN, token)
                        self.snapshot_ram((addr, b"\0"))
                    self.stopped()
                    self.advance(1600)
                    self.assert_released()
                    self.assert_ram(SB_TOKEN, token)
            self.sim.restore(saved)

    def test_rest_ack_stall_does_not_extend_the_deadline(self):
        self.enter_rest()
        token = self.ram(TOKEN, 4)
        # Keep the stock PANEL TX-busy state stuck without a transmitter.
        # At ticks=1, the next acknowledged pulse would otherwise renew.
        self.snapshot_ram(
            (0xFF202F, b"\xc0"), (PHASE + 1, b"\x01"), (TRACE + 58, b"\x00\x05")
        )
        self.advance(25)
        self.assert_ram(PHASE, REST + b"\x01")
        self.assertLess(int.from_bytes(self.ram(TRACE + 58, 2)), 5)
        for _ in range(12):
            self.advance(10)
            self.assertFalse(self.gate())
            self.assert_ram(BUS, b"\0")
        self.stopped()
        self.assert_ram(SB_TOKEN, token)

    def test_lease_generation_carry_and_exhaustion(self):
        self.enter_rest()
        saved = self.sim.snapshot()
        for generation, expected in (
            (0x00FFFF05, 0x01000005),  # carry across two generation bytes
            (0xFFFFFE05, 0xFFFFFF05),  # last valid generation
            (0xFFFFFF05, 0),  # no wrap or retry
        ):
            with self.subTest(generation=hex(generation)):
                self.sim.restore(saved)
                token = generation.to_bytes(4)
                self.snapshot_ram(
                    (TOKEN, token), (SB_TOKEN, token), (PHASE + 1, b"\x01")
                )
                if expected:
                    self.wait_until(lambda: self.ram(PHASE) == NEXT, poll_ms=1)
                    self.assert_ram(TOKEN, expected.to_bytes(4))
                    self.assert_ram(TRACE + 41, b"\x29")
                    self.assertFalse(self.gate())
                    self.assertEqual(self.hz(), 14_200_000)
                    self.wait_until(self.gate, poll_ms=2)
                    self.assertEqual(self.hz(), 14_100_000)
                    self.tap("F")
                self.stopped()
                self.assert_ram(SB_TOKEN, (expected or generation).to_bytes(4))
                self.assert_ram(SB_PHASE, b"\x01")

    def test_rest_preserves_external_vfo_changes_and_stock_ptt(self):
        self.enter_rest()
        self.cat("FA014225000;")
        self.advance(1800)
        self.assert_released()
        self.assertEqual(self.hz(), 14_225_000)
        self.assertFalse(self.gate())
        self.enter_rest()
        token = self.ram(SB_TOKEN, 4)
        self.ptt(True, settle_ms=220)
        self.assertTrue(self.gate())
        self.assertEqual(self.hz(), 14_200_000)
        self.assert_ram(BUS, b"\0")
        self.ptt(False)
        self.advance(1800)
        self.stopped()
        self.assert_ram(SB_TOKEN, token)

    def test_pause_inspect_restart_and_exit(self):
        self.select_sweep()
        self.start(repeat=True)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=1200)
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"UPLT1")
        self.tap("MULTI")
        self.advance(350)
        self.assertEqual(self.hz(), 14_200_000)
        self.assert_ram(PHASE, b"\x08")
        self.assert_ram(TOKEN, bytes(4))
        self.assert_ram(BUS, bytes(1))
        self.assertFalse(self.gate())
        frozen = self.panel_ram(GRID + 65, 44)
        self.assertEqual(frozen[0], 15)
        self.assertEqual(frozen[40], 0)
        self.turn_multi(-1)
        self.advance(300)
        self.assertEqual(self.panel_ram(GRID + 65 + 42), b"\x13")
        self.start()
        self.advance(500)
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"TPLT1")
        self.tap("MULTI")
        self.advance(350)
        self.assert_ram(PHASE, b"\x08")
        self.start(repeat=True)
        self.advance(500)
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"UPLT1")
        self.tap("F")
        self.stopped()

    def test_ptt_during_pause_discards_partial_result(self):
        self.select_sweep()
        self.start()
        self.wait_until(self.gate, poll_ms=2)
        self.press("MULTI", settle_ms=0)
        self.wait_until(lambda: self.ram(PHASE) == b"\x09", poll_ms=1)
        self.ptt(True, settle_ms=150)
        self.release("MULTI")
        self.assert_ram(PHASE, b"\x09")
        self.ptt(False)
        self.stopped()

    def test_overlong_hold_cancelled(self):
        self.select_sweep()
        self.long_hold("MULTI", hold_ms=2450)
        self.stopped()

    def test_cancel_does_not_advance(self):
        self.select_sweep()
        self.start()
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        for phase in (2, 3, 4, 12, 13):
            self.wait_until(
                lambda: self.ram(PHASE, 1) == bytes([phase]), poll_ms=2, timeout_ms=300
            )
            saved = self.sim.snapshot()
            expected_hz = self.hz()
            for action in ("CLAR", "MULTI", "F", "turn", "mic", "data"):
                with self.subTest(phase=phase, action=action):
                    self.sim.restore(saved)
                    if action in ("data", "mic"):
                        data = action == "data"
                        self.ptt(True, data=data, settle_ms=350)
                        self.assertFalse(self.ram(BUS, 1)[0] & 1)
                        self.assertEqual(self.hz(), expected_hz)
                        self.ptt(False, data=data)
                    elif action == "turn":
                        self.turn_multi(1)
                    else:
                        self.tap(action)
                    if action == "MULTI":
                        self.advance(250)
                        self.assert_ram(PHASE, b"\x08")
                        self.tap("F")
                    self.stopped()
            self.sim.restore(saved)
        # Also verify end-of-pass DRAIN (5) and QUIET (6) cancellation paths.
        for phase in (5, 6):
            self.wait_until(
                lambda: self.ram(PHASE, 1) == bytes([phase]),
                poll_ms=2,
                timeout_ms=8_000,
            )
            saved = self.sim.snapshot()
            expected_hz = self.hz()
            for action in ("F", "MULTI", "mic"):
                with self.subTest(phase=phase, action=action):
                    self.sim.restore(saved)
                    if action == "mic":
                        self.ptt(True, data=False, settle_ms=350)
                        self.assertFalse(self.ram(BUS, 1)[0] & 1)
                        self.assertEqual(self.hz(), expected_hz)
                        self.ptt(False, data=False)
                    else:
                        self.tap(action)
                    if action == "MULTI":
                        self.advance(250)
                        self.assert_ram(PHASE, b"\x08")
                        self.tap("F")
                    self.stopped()
            self.sim.restore(saved)

    def test_relay_held_1ms_invariants_timeouts_and_segment_boundary(self):
        # 1. Fine-grained 1 ms trace of a complete 41-point pass:
        #    - io_phdr bit 1 (TX/RX relay) cycles 0->1->0 exactly ONCE.
        #    - io_phdr bit 2 (RF carrier gate) drops to 0 before EVERY frequency step
        #      and stays 0 on every sample where tx_hz updates.
        self.select_sweep("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.start()
        relay_rises = relay_falls = gate_rises = gate_falls = 0
        was_relay = was_gate = False
        last_hz = self.hz()
        step_hzs = []
        for _ in range(9_000):
            self.advance(1)
            relay = self.relay()
            gate = self.gate()
            hz = self.hz()
            if relay and not was_relay:
                relay_rises += 1
            elif not relay and was_relay:
                relay_falls += 1
            if gate and not was_gate:
                self.assertTrue(relay)
                gate_rises += 1
            elif not gate and was_gate:
                gate_falls += 1
            if hz != last_hz:
                self.assertFalse(gate, f"RF gate high during freq step {last_hz}->{hz}")
                step_hzs.append(hz)
                last_hz = hz
            was_relay, was_gate = relay, gate
            if self.ram(PHASE) == RESULT:
                break
        self.assert_ram(PHASE, RESULT)
        self.assertEqual(relay_rises, 1)
        self.assertEqual(relay_falls, 1)
        self.assertEqual(gate_rises, 41)
        self.assertEqual(gate_falls, 41)
        self.assertEqual(
            step_hzs,
            [*range(14_100_000, 14_300_001, 5_000), 14_200_000],
        )
        self.tap("F")
        self.stopped()
        self.long_hold("F")  # exit MODS back to operating screen

        # 2. TX Bus per-point burst timeout during SAMPLE and pass timeout during BLANK.
        self.select_sweep("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.start()
        self.wait_until(lambda: self.ram(PHASE) == b"\x04", poll_ms=2)
        self.snapshot_ram((0xFF957B, b"\x01"))  # txb_burst_ticks -> imminent expiry
        self.stopped()

        self.select_sweep("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.start()
        self.wait_until(lambda: self.ram(PHASE) == BLANK, poll_ms=1, timeout_ms=500)
        self.snapshot_ram((0xFF9032, b"\x00\x01"))  # txb_ticks -> imminent pass expiry
        self.stopped()

        # 3. Simulated RF segment boundary during STEP_SETTLE forces full RX teardown
        #    (DRAIN -> QUIET) and re-keys cleanly without hot-switching.
        self.select_sweep("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.start()
        self.wait_until(
            lambda: self.ram(PHASE) == STEP_SETTLE, poll_ms=1, timeout_ms=500
        )
        # Perturb snapshot byte scratch[46] (saved lpf_band) so STEP_SETTLE sees a segment mismatch.
        orig_lpf = self.ram(TRACE + 46)[0]
        self.snapshot_ram((TRACE + 46, bytes([orig_lpf ^ 1])))
        saw_drain = False
        saw_rx = False
        saw_rekey = False
        for _ in range(400):
            self.advance(5)
            if self.ram(PHASE) == b"\x05":
                saw_drain = True
            if saw_drain and not self.relay() and not self.gate():
                saw_rx = True
            if saw_rx and self.relay() and self.gate() and self.hz() == 14_105_000:
                saw_rekey = True
                break
        self.assertTrue(saw_drain)
        self.assertTrue(saw_rx)
        self.assertTrue(saw_rekey)
        self.tap("F")
        self.stopped()

    def test_faults_with_carrier(self):
        self.select_sweep()
        self.start()
        self.wait_until(lambda: self.ram(PHASE) == b"\x04", poll_ms=2)
        saved = self.sim.snapshot()
        for addr, value in (
            (0xFF9091, b"\x07"),  # lifecycle cancellation
            (SB_TTL, b"\x00\x01"),  # lease expiry
            (TRACE + 58, b"\x00\x01"),  # scan deadline
            (0xFF202F, b"\x00"),  # lost PANEL ready
        ):
            with self.subTest(addr=hex(addr)):
                self.sim.restore(saved)
                self.snapshot_ram((addr, value))
                self.stopped()
        self.sim.restore(saved)
        self.set_meters(fwd_power=100, rev_power=60, settle_ms=0)
        self.stopped()

    def test_refuse_erased_scale(self):
        self.cold_boot_erased_fram()
        self.select_sweep()
        self.long_hold("MULTI")
        self.stopped()
        self.assertEqual(self.panel_ram(GRID + 3, 16).rstrip(), b"CHECK SWR CAL")

    def test_no_restart_after_reset(self):
        self.select_sweep()
        self.start()
        self.wait_until(self.gate, poll_ms=5)
        self.power_cycle()
        self.stopped()
        self.enter_rest()
        self.wait_until(lambda: self.ram(PHASE) == NEXT, poll_ms=1, timeout_ms=4000)
        self.power_cycle()
        self.advance(1700)
        self.stopped()

    def denied(self, setup, reason):
        self.select_sweep(setup)
        self.tap("MULTI")
        self.advance(350)
        self.assert_released()
        self.assert_ram(BUS, bytes(1))
        self.assertFalse(self.gate())
        self.assert_centered_notice(reason)
        self.tap("MULTI")  # BACK, never a fresh request
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.assert_released()

    def test_refuse_60m_even_with_wide_tx_table(self):
        fram = bytearray(self.sim.fram_bytes())
        fram[7] = 0x40
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_ram(0xFF200B, b"\x40")
        self.denied("FA005358500;MD03;", b"NO SWEEP RANGE")

    def test_refuse_outside_band(self):
        self.denied("FA014350000;MD02;", b"NO SWEEP RANGE")

    def test_refuse_split(self):
        self.denied("FA014200000;MD02;ST1;", b"USE SIMPLEX VFO")

    def test_consecutive_sweeps_across_exit_restart_pause_and_abort(self):
        # Back-to-back passes must release scratch cleanly and never latch SWEEP BUSY.
        self.select_sweep("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)

        # Pass 1: normal completion -> review -> exit via F -> re-run from MODS.
        self.start()
        self.wait_until(
            lambda: self.ram(PHASE) == RESULT, poll_ms=10, timeout_ms=12_000
        )
        self.assert_ram(SB_PHASE, b"\x01")
        self.assert_ram(TOKEN, bytes(4))
        gen1 = int.from_bytes(self.ram(SB_TOKEN, 4))
        self.assertEqual(gen1 & 0xFF, 5)
        self.tap("F")
        self.advance(200)
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")

        # Pass 2: normal completion -> restart directly via MULTI from frozen review.
        self.start()
        self.wait_until(
            lambda: self.ram(PHASE) == RESULT, poll_ms=10, timeout_ms=12_000
        )
        self.assert_ram(SB_PHASE, b"\x01")
        gen2 = int.from_bytes(self.ram(SB_TOKEN, 4))
        self.assertEqual(gen2, gen1 + 256)

        # Pass 3: direct MULTI restart -> pause mid-pass -> exit via F.
        self.start()
        self.advance(600)
        self.tap("MULTI")
        self.advance(350)
        self.assert_ram(PHASE, RESULT)
        self.assert_ram(SB_PHASE, b"\x01")
        gen3 = int.from_bytes(self.ram(SB_TOKEN, 4))
        self.assertEqual(gen3, gen2 + 256)
        self.tap("F")
        self.advance(200)

        # Pass 4: high-SWR abort -> re-enter MODS -> SWEEP -> Pass 5 succeeds.
        self.set_meters(fwd_power=100, rev_power=60, settle_ms=0)
        self.start()
        self.stopped()
        self.assert_ram(SB_PHASE, b"\x01")
        gen4 = int.from_bytes(self.ram(SB_TOKEN, 4))
        self.assertEqual(gen4, gen3 + 256)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.highlight_mod(b"SWEEP")
        self.start()
        self.wait_until(
            lambda: self.ram(PHASE) == RESULT, poll_ms=10, timeout_ms=12_000
        )
        self.assert_ram(SB_PHASE, b"\x01")
        self.assertEqual(int.from_bytes(self.ram(SB_TOKEN, 4)), gen4 + 256)
        self.tap("F")
        self.stopped()

    def test_adc_jitter_no_spurious_gaps_and_instability_still_gaps(self):
        # Reproduce real-hardware 5 W +/-1 LSB ADC jitter toggling adjacent
        # tenths on 10 m (2.1 <-> 2.2) and 30 m (1.2 <-> 1.3), plus true
        # instability, reflected==0, weak forward, and floor rounding checks.
        self.select_sweep("FA028070000;MD03;")
        original = self.operating_state()
        writes = self.sim.status().fram_write_count
        before = self.sim.fram_bytes()
        self.start()
        point = -1
        was_on = False
        tick_in_point = 0
        for _ in range(2600):
            self.advance(5)
            gate = self.gate()
            if gate:
                if not was_on:
                    point += 1
                    tick_in_point = 0
                if point < 20:
                    # 5 W 10 m +/-1 LSB jitter: F=25/24, R=9 -> floor 21 <-> 22
                    fwd = 25 if (tick_in_point // 2) % 2 == 0 else 24
                    rev = 9
                elif point < 35:
                    # 5 W 30 m +/-1 LSB jitter: F=31/30, R=4 -> floor 12 <-> 13
                    fwd = 30 if (tick_in_point // 2) % 2 == 0 else 31
                    rev = 4
                elif point == 35:
                    # Wild instability (1.2 <-> 2.5): must still record GAP.
                    fwd = 100
                    rev = 10 if (tick_in_point // 2) % 2 == 0 else 43
                elif point == 36:
                    # Reflected == 0 with healthy forward: must stay GAP.
                    fwd, rev = 100, 0
                elif point == 37:
                    # Weak forward (< 10): must stay GAP.
                    fwd, rev = 9, 2
                else:
                    # Steady F=100, R=8 (1.1739): floor 11, not ceiling 12.
                    fwd, rev = 100, 8
                self.set_meters(fwd_power=fwd, rev_power=rev, settle_ms=0)
                tick_in_point += 1
            was_on = gate
            if self.ram(PHASE) == RESULT:
                break
        self.assertEqual(point, 40)
        self.assert_ram(PHASE, RESULT)
        self.advance(350)
        self.assertEqual(self.hz(), 28_070_000)
        self.assertEqual(self.operating_state(), original)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), before)
        trace = self.panel_ram(GRID + 65, 41)
        # Zero spurious GAPs across all 35 jittered bins.
        for i in range(20):
            self.assertIn(trace[i], (21, 22), f"bin {i}: {trace[i]}")
        for i in range(20, 35):
            self.assertIn(trace[i], (12, 13), f"bin {i}: {trace[i]}")
        # Only truly unstable / rev==0 / weak-forward bins drop to GAP.
        self.assertEqual([i for i, v in enumerate(trace) if not v], [35, 36, 37])
        self.assertEqual(list(trace[38:41]), [11, 11, 11])
        self.tap("F")
        self.stopped(28_070_000)

    def test_ceiling_trip_at_291_still_aborts(self):
        # F=100, R=49 (scale=128) gives exact 2.9216: floor=29, ceiling=30.
        # Display switched to floor, but the >= 3.0 trip must stay conservative.
        self.select_sweep()
        self.set_meters(fwd_power=100, rev_power=49, settle_ms=0)
        self.start()
        points = []
        was_on = False
        for _ in range(1200):
            self.advance(5)
            gate = self.gate()
            if gate and not was_on:
                points.append(self.hz())
            was_on = gate
            if self.ram(PHASE) in (b"\0", RESULT):
                break
        self.assertEqual(points, [14_100_000])
        self.stopped()
        self.assert_ram(0xFF9050, b"\0")


class DetectorClip(ScanStack):
    # #101: stock's corrected byte wraps at this synthetic scale when R = 255.
    scale = 129

    def assert_aborted_without_low(self):
        frozen = ((0xFF9020, 16), (0xFF9040, 16), (0xFF9064, 12))
        self.stopped()
        self.assert_ram(0xFF9050, b"\0")  # not a frozen result tool
        for addr, size in frozen:
            self.assert_ram(addr, bytes(size))

    def test_reflected_full_scale_stops_like_the_adjacent_high_reading(self):
        for reflected in (254, 255):
            with self.subTest(reflected=reflected):
                self.select_sweep()
                self.set_meters(fwd_power=100, rev_power=reflected, settle_ms=0)
                self.start()
                points = []
                was_on = False
                for _ in range(2200):
                    self.advance(5)
                    gate = self.gate()
                    if gate and not was_on:
                        points.append(self.hz())
                    was_on = gate
                    if self.ram(PHASE) in (b"\0", RESULT):
                        break
                self.assertEqual(points, [14_100_000])
                self.assert_aborted_without_low()

    def test_transient_clip_after_renewal_aborts_without_a_stale_low(self):
        self.enter_rest()
        self.wait_until(lambda: self.ram(PHASE) == NEXT, poll_ms=1, timeout_ms=4000)
        self.wait_until(self.gate, poll_ms=1, timeout_ms=500)
        self.assertEqual(self.hz(), 14_100_000)
        self.wait_until(lambda: not self.gate(), poll_ms=1, timeout_ms=200)
        self.wait_until(self.gate, poll_ms=1, timeout_ms=500)
        self.assertEqual(self.hz(), 14_105_000)
        # Clipping occurs before the late readings, after a valid point and
        # with an old curve still available. Returning to valid is not a retry.
        self.set_meters(fwd_power=100, rev_power=255, settle_ms=25)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        for _ in range(170):
            self.advance(10)
            if self.gate():
                self.assertEqual(self.hz(), 14_105_000)
            self.assertNotEqual(self.ram(PHASE), RESULT)
        self.assert_aborted_without_low()
        self.assert_ram(SB_PHASE, b"\x01")


class MixedScan(ScanStack):
    patches = (
        *BASE,
        "display-bus",
        "quick-tune",
        "profiles",
        "dual-tx-meter",
        "menu-bus",
        "atas-tune",
    )

    def test_40m_scan(self):
        self.sweep(7_150_000, 1)

    def test_quick_tune_still_owns_its_request_after_repeat(self):
        self.enter_rest()
        self.wait_until(lambda: self.ram(PHASE) == NEXT, poll_ms=1, timeout_ms=4000)
        self.wait_until(self.gate, poll_ms=2, timeout_ms=500)
        self.assertEqual(self.hz(), 14_100_000)
        self.tap("F")
        self.stopped()
        self.cat("FA014200000;MD02;")
        self.start_quick_tune()
        self.assert_ram(BUS, b"\x03")
        self.assertTrue(self.gate())
        self.tap("CLAR")
        self.stopped()


class StackedScan(ScanStack):
    upstream_patches = UPSTREAM_RECOMMENDED
    patches = (
        *MixedScan.patches,
        "menu-favorites",
        "shift-multi",
        "band-filters",
        "softkey-pages",
        "data-wide-default",
        "swr-plot",
    )

    def test_full_stack(self):
        self.sweep(14_200_000, 2)

    def test_repeat_after_front_panel_tuning(self):
        self.setup_vfo("FA007158990;MD01;")
        self.turn_vfo(1)
        self.assertEqual(self.hz(), 7_159_000)
        self.highlight_mod(b"SWEEP")
        self.start(repeat=True)
        saved = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(lambda: self.ram(PHASE) == REST, poll_ms=10, timeout_ms=12000)
        self.assertEqual(self.hz(), 7_159_000)
        self.wait_until(self.gate, poll_ms=5)
        self.assertEqual(self.hz(), 7_059_000)
        self.tap("MULTI")
        self.assert_ram(PHASE, RESULT)
        self.assertEqual(self.hz(), 7_159_000)
        self.assertEqual(self.sim.fram_bytes(), saved)
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_busy_lease_preserved(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"PLOT ")
        self.tap("MULTI")
        self.tap("MULTI")
        token = self.ram(0xFF9094, 4)
        self.assertEqual(token[-1], 4)
        payload = self.ram(TRACE, 52)
        self.select_sweep()
        self.long_hold("MULTI")
        self.advance(350)
        self.assert_released()
        self.assert_ram(BUS, bytes(1))
        self.assert_ram(0xFF9094, token)
        self.assert_ram(TRACE, payload)
        self.assertFalse(self.gate())
        self.assert_centered_notice(b"SWEEP BUSY")
        # Confirm the inverted [BACK] box renders in the horizontal center (x=57..101),
        # not in the leftmost 4-cell slot.
        lcd = self.lcd()
        center_band = sum(lcd[2 * 160 + x].bit_count() for x in range(57, 102))
        left_band = sum(lcd[2 * 160 + x].bit_count() for x in range(3, 48))
        right_band = sum(lcd[2 * 160 + x].bit_count() for x in range(111, 156))
        self.assertGreater(center_band, left_band * 2)
        self.assertGreater(center_band, right_band * 2)


class SweepShortcut(ScanStack):
    patches = (*BASE, "softkey-pages")

    def assign(self):
        self.select_sweep()
        self.long_hold("A")
        self.assert_fram(0x5BB4, b"M\0\xa2\x5d")
        self.long_hold("F")
        self.assert_softkey(0, "SWEEP", board="panel")

    def test_one_pass_never_repeats_or_uses_grid_hold_mode(self):
        self.assign()
        self.press("A", settle_ms=160)
        self.assert_ram(PHASE, b"\x01")  # Request accepted before release.
        self.assert_ram(BUS, b"\0")
        self.release("A", settle_ms=0)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        points = []
        keyed = False
        for _ in range(2400):
            self.advance(5)
            if self.gate() and not keyed:
                self.assert_ram(BUS, b"\x07")
                points.append(self.hz())
            keyed = self.gate()
            self.assertNotIn(self.ram(PHASE), (REST, NEXT))
            if self.ram(PHASE) == RESULT:
                break
        self.assertEqual(points, list(range(14_100_000, 14_300_001, 5000)))
        self.advance(2000)
        self.assert_ram(PHASE, RESULT)
        self.assertEqual(self.hz(), 14_200_000)
        self.assertFalse(self.gate())
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"SPLT1")
        self.tap("F")
        self.assert_released()

    def test_long_hold_chord_and_late_release_cancel_then_abort(self):
        self.assign()
        for ms, chord in ((1400, False), (2600, False), (400, True)):
            self.sim.key_down("A")
            for elapsed in range(ms + 600):
                if chord and elapsed == 150:
                    self.sim.key_down("F")
                if chord and elapsed == 300:
                    self.sim.key_up("F")
                if elapsed == ms:
                    self.sim.key_up("A")
                self.advance(1)
                self.assert_ram(BUS, b"\0")
                self.assert_ram(SEQ, b"\0")
                self.assertFalse(self.gate())
                self.assertEqual(self.hz(), 14_200_000)
            self.assert_released()
        self.tap("A", settle_ms=1)
        self.wait_until(self.gate, poll_ms=2)
        self.tap("A")
        self.stopped()


class StackedShortcut(ScanStack):
    patches = StackedScan.patches
    upstream_patches = UPSTREAM_RECOMMENDED

    def test_shortcut_resolves_sweep_not_remembered_qtune_and_rechecks_lease(self):
        self.select_sweep()
        self.long_hold("C")
        self.long_hold("F")
        self.assert_softkey(2, "SWEEP", board="panel")
        self.highlight_mod(b"PLOT ")
        self.tap("MULTI")
        self.tap("MULTI")
        token = self.ram(SB_TOKEN, 4)
        self.assertEqual(token[-1], 4)
        self.tap("C")
        self.assert_released()
        self.assert_ram(SB_TOKEN, token)
        self.assert_ram(BUS, b"\0")
        self.power_cycle()
        self.setup_vfo("FA014200000;MD02;")
        self.assert_ram(0xFF9051, b"\0")  # QTUNE
        self.assert_softkey(2, "SWEEP", board="panel")
        self.tap("C", settle_ms=0)
        self.wait_until(self.gate, poll_ms=2)
        self.assert_ram(BUS, b"\x07")
        self.assert_ram(0xFF9051, b"\x03")  # SWEEP
        self.advance(180)
        self.assertEqual(self.panel_ram(GRID + 2, 5), b"TPLT1")
        self.tap("F")
        self.stopped()
