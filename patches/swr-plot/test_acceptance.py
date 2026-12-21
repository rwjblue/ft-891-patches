"""Use only RadioSim inputs. PLOT must never request TX or set frequency."""

from tools.acceptance import RadioTestCase

TOKEN = 0xFF9054
DATA = 0xFF909C
GRID = 0xFF2A19
BASE = (
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "scratch-bus",
    "swr-meter",
    "swr-replay",
    "swr-plot",
)


class PlotStack(RadioTestCase):
    patches = BASE

    def prepare(self):
        def _build_prepared() -> bytes:
            # Synthetic group 1..3 calibration, not a suggested radio setting.
            fram = bytearray(self.sim.fram_bytes())
            fram[0xE3] = 128
            self.sim.load_fram(bytes(fram))
            self.power_cycle()
            self.assert_ram(0xFF8C7B, b"\x80")
            self.cat("FA014200000;MD02;")
            self.open_plot()
            self.assert_ram(DATA + 44, (14100).to_bytes(2))
            self.assert_ram(DATA, bytes(41))
            self.tap("MULTI")
            self.assert_on_operating_screen()
            return self.sim.snapshot()

        tag = f"swr-plot-prepared:{self.patches}:{self.upstream_patches}"
        snap = self._session.cached_snapshot(tag, _build_prepared)
        self.sim.restore(snap)
        self._session._arm_wdt(self.sim)

    def open_plot(self):
        self.highlight_mod(b"PLOT ")
        self.tap("MULTI")
        self.advance(200)
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"PLT1")
        self.assertFalse(self.sim.main_io_shadow(0xFFFBA4) & 4)
        self.assertFalse(self.dsp().tx_active)

    def reading(self, frequency, forward, reflected):
        self.cat(f"FA{frequency:09d};")
        self.set_meters(fwd_power=forward, rev_power=reflected)
        self.ptt(True, settle_ms=250)
        self.assert_ram(0xFF23A6, frequency.to_bytes(4))
        self.ptt(False, settle_ms=350)
        self.assertEqual(self.cat("FA;"), f"FA{frequency:09d};")
        self.assert_wdt_healthy()


class ManualPlot(PlotStack):
    def test_collect_and_inspect(self):
        self.prepare()
        self.reading(14_200_000, 100, 20)
        self.reading(14_210_000, 100, 10)
        expected = bytes(20) + bytes([15, 0, 13]) + bytes(18)
        self.assert_ram(DATA, expected)
        self.open_plot()
        self.assertEqual(self.panel_ram(GRID + 63, 2), (14100).to_bytes(2))
        self.assertEqual(self.panel_ram(GRID + 65, 44), expected + bytes([41, 22, 0]))
        before = self.lcd()
        settings = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        self.turn_multi(-1)
        self.advance(250)
        self.assertNotEqual(self.lcd(), before)
        self.assert_ram(DATA + 42, bytes([21]))
        self.assertEqual(self.cat("FA;"), "FA014210000;")
        self.assertEqual(self.sim.fram_bytes(), settings)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertFalse(self.sim.main_io_shadow(0xFFFBA4) & 4)
        self.long_hold("MULTI")
        self.assert_ram(TOKEN, bytes(4))
        self.assert_ram(DATA, bytes(52))
        self.assert_on_operating_screen()

    def test_off_grid_and_invalid_pairs(self):
        self.prepare()
        self.reading(14_200_000, 100, 20)
        self.reading(14_200_010, 100, 1)
        self.reading(14_305_000, 100, 1)
        self.assert_ram(DATA + 20, bytes([15]))
        for fwd, rev in ((9, 8), (100, 0), (255, 10), (100, 255), (100, 99)):
            with self.subTest(fwd=fwd, rev=rev):
                self.reading(14_200_000, fwd, rev)
                self.assert_ram(DATA, bytes(41))
        self.power_cycle()
        self.assert_ram(TOKEN, bytes(4))

    def test_no_background_recording_or_erased_calibration(self):
        self.reading(14_200_000, 100, 20)
        self.assert_ram(TOKEN, bytes(4))
        self.open_plot()
        self.tap("MULTI")
        self.assert_ram(0xFF8C7B, b"\xff")
        self.reading(14_200_000, 100, 20)
        self.assert_ram(DATA, bytes(41))


class QuickTunePlot(PlotStack):
    patches = (
        *BASE,
        "tx-bus",
        "display-bus",
        "quick-tune",
        "dual-tx-meter",
        "profiles",
        "menu-bus",
        "atas-tune",
    )

    def test_independent_quick_tune_and_review(self):
        self.prepare()
        self.set_meters(fwd_power=100, rev_power=20)
        self.start_quick_tune()
        self.assert_ram(DATA + 20, bytes([15]))
        self.tap("CLAR", settle_ms=500)
        self.assert_ram(0xFF9034, b"\0")
        self.open_plot()
        self.assertEqual(self.panel_ram(GRID + 65 + 20), bytes([15]))
        self.assert_ram(0xFF9034, b"\0")
        self.assert_wdt_healthy()
