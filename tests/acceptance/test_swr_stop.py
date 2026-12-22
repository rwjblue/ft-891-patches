"""RadioSim baselines for #101. These are not SWEEP release criteria."""

import tempfile
from dataclasses import replace
from pathlib import Path

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase, _apply_region_checked
from tools.acceptance_contracts import ContractOverlaySpec
from tools.check_allocations import validate_allocations
from tools.patchbuild import ROOT, binutils_dir, link_target, read_spec

FIXTURE = Path(__file__).with_name("swr-stop") / "fixture.toml"
INTERRUPT = Path(__file__).with_name("tx-interrupt") / "fixture.toml"
PHASE = 0xFF905E
ELAPSED = 0xFF905F
PHDR = 0xFFFBA4
QT_ACTIVE = 0xFF9034


class StockPowerFloor(RadioTestCase):
    def test_cw_below_five_watts_rejected_not_clamped(self):
        # All six power menus, three region columns, min/max pairs.
        limits = self._session.stock_main[0xC968:0xC98C]
        self.assertEqual(set(limits[::2]), {5})
        for frequency in (14_200_000, 50_150_000):
            with self.subTest(frequency=frequency):
                self.cat(f"MD03;FA{frequency:09d};PC010;")
                self.assertEqual(
                    self.cat("FA;MD0;PC;"), f"FA{frequency:09d};MD03;PC010;"
                )
                for value in (1, 4):
                    self.assertEqual(self.cat(f"PC{value:03d};"), "?;")
                    self.assertEqual(self.cat("PC;"), "PC010;")
                self.assertEqual(self.cat("PC005;PC;"), "PC005;")
                self.assertFalse(self.sim.main_io_shadow(PHDR) & 4)


class StopProbe(RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "scratch-bus",
        "function-pages",
        "tx-bus",
        "display-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
    )
    stall_ms = 0
    clear_gate = None  # No interrupt wrapper for baseline measurements.
    contract_overlays = (
        ContractOverlaySpec(
            name="swr-stop:probe",
            code_ranges=((0x48A00, 0x48A60),),
            ram_ranges=((0xFF905E, 0xFF905F),),
            lifecycle_slot=4,
            lifecycle_entry=0x48A00,
            max_callback_fg_insns=2_500_000,
            symbols=((0x48A00, "_observe"),),
        ),
        ContractOverlaySpec(
            name="tx-interrupt:probe",
            code_ranges=((0x48800, 0x48860),),
            ram_ranges=((0xFF905F, 0xFF9060),),
            symbols=((0x48800, "_tick"),),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        fixtures = {FIXTURE: {"stall_ms": cls.stall_ms}}
        if cls.clear_gate is not None:
            # Import the owners' actual symbols; don't allocate mirrors.
            bus = read_spec(ROOT / "patches/tx-bus/patch.toml")
            fixtures[INTERRUPT] = {
                "clear_gate": int(cls.clear_gate),
                "phase": read_spec(FIXTURE).targets["main"].symbols["phase"],
                "txb_active": bus.targets["main"].symbols["txb_active"],
            }
        # The in-memory probe uses CW Decode's lifecycle slot in this stack.
        patch_specs = (ROOT / "patches").glob("*/patch.toml")
        validate_allocations(
            [*(p for p in patch_specs if p.parent.name != "cw-decode"), *fixtures]
        )
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image, written = bytearray(main), bytearray(len(main))
        with tempfile.TemporaryDirectory() as tmp:
            for path, symbols in fixtures.items():
                spec = read_spec(path)
                target = spec.targets["main"]
                target = replace(target, symbols={**target.symbols, **symbols})
                for region in link_target(
                    target, spec.root, binutils_dir(), None, Path(tmp) / spec.root.name
                ):
                    if path == INTERRUPT and not region.erased:
                        if region.address != 88 * 4:
                            raise ValueError("expected only the TGI0A vector")
                        region = replace(
                            region,
                            expect=target.symbols["stock_tick"].to_bytes(4, "big"),
                        )
                    _apply_region_checked(
                        image, written, region, board="main", owner=spec.root.name
                    )
        return bytes(image), panel

    def start_probe(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"QTUNE")
        self.assert_ram(PHASE, b"\0")
        self.assertFalse(self.sim.main_io_shadow(PHDR) & 4)
        self.press("MULTI", settle_ms=0)
        self.wait_until(lambda: self.ram(PHASE)[0], timeout_ms=300, poll_ms=1)
        self.assertTrue(self.sim.main_io_shadow(PHDR) & 4)

    def check_cleanup(self):
        self.wait_until(lambda: self.ram(PHASE) == b"\x03", timeout_ms=50, poll_ms=1)
        # Allow two more nominal ticks. CLEANUP is not an RF-off acknowledgement.
        self.advance(20)
        self.assert_ram(QT_ACTIVE, b"\x03")
        self.assertTrue(self.sim.main_io_shadow(PHDR) & 4)
        self.release("MULTI")
        self.tap("CLAR")
        self.assert_ram(QT_ACTIVE, b"\0")
        self.assertFalse(self.sim.main_io_shadow(PHDR) & 4)
        self.assertFalse(self.dsp().tx_active)
        self.assert_wdt_healthy()


class ForegroundCancel(StopProbe):
    def test_dispatch_does_not_own_the_carrier(self):
        self.start_probe()
        self.check_cleanup()


class StalledForeground(StopProbe):
    stall_ms = 120

    def test_watchdog_does_not_bound_a_hundred_ms_point(self):
        # Use the clock divider and counter programmed by stock MAIN rather
        # than the acceptance harness's shorter wall-time override.
        self.sim.set_wdt_timeout(main_ms=0, panel_ms=self._session.wdt_timeout_ms)
        self.start_probe()
        before = self.sim.status()
        self.assertTrue(before.main_wdt_enabled)
        self.assert_ram(0xFF9091, b"\x07")  # pending global cancellation
        for _ in range(105):
            self.advance(1)
            self.assert_ram(PHASE, b"\x01")
            self.assertTrue(self.sim.main_io_shadow(PHDR) & 4)
        after = self.sim.status()
        self.assertEqual(after.sim_ms - before.sim_ms, 105)
        self.assertGreater(after.panel_wdt_kicks, before.panel_wdt_kicks)
        self.assertEqual(after.main_wdt_kicks, before.main_wdt_kicks)
        self.assertEqual(after.main_wdt_overflows, 0)
        self.assert_ram(0xFF9091, b"\x07")
        self.check_cleanup()


class InterruptStop(StopProbe):
    stall_ms = 120
    clear_gate = False

    def interrupt_abort(self, *, ptt=False):
        self.sim.set_wdt_timeout(main_ms=0, panel_ms=self._session.wdt_timeout_ms)
        self.start_probe()
        before = self.sim.status()
        self.assertTrue(before.main_wdt_enabled)
        self.assertLess(self.ram(ELAPSED)[0], 3)
        if ptt:
            self.sim.set_ptt(mic=True)
        self.advance(70)
        self.assert_ram(QT_ACTIVE, b"\x03")
        self.assertTrue(self.sim.main_io_shadow(PHDR) & 4)
        self.wait_until(lambda: self.ram(ELAPSED)[0] == 75, timeout_ms=10, poll_ms=1)
        for _ in range(30):
            self.assert_ram(PHASE, b"\x01")
            self.assert_ram(QT_ACTIVE, b"\x02")  # withdrawn, power lock retained
            self.assertEqual(
                bool(self.sim.main_io_shadow(PHDR) & 4), not self.clear_gate
            )
            self.advance(1)
        after = self.sim.status()
        self.assertEqual(after.main_wdt_kicks, before.main_wdt_kicks)
        self.assertEqual(after.main_wdt_overflows, 0)
        self.assertGreater(after.panel_wdt_kicks, before.panel_wdt_kicks)
        self.assertEqual(after.fram_write_count, before.fram_write_count)

    def verify_rx(self):
        self.release("MULTI", settle_ms=500)
        self.assert_ram(PHASE, b"\x03")
        self.assert_ram(QT_ACTIVE, b"\0")
        self.assertFalse(self.sim.main_io_shadow(PHDR) & 4)
        self.assertFalse(self.dsp().tx_active)
        self.assert_wdt_healthy()

    def test_abort_during_stall(self):
        self.interrupt_abort()
        self.verify_rx()


class OneShotClear(InterruptStop):
    clear_gate = True

    def test_no_mod_request_leaves_stock_ptt_alone(self):
        self.sim.set_wdt_timeout(main_ms=0, panel_ms=self._session.wdt_timeout_ms)
        self.cat("FA014200000;MD02;")
        self.sim.set_ptt(mic=True)
        self.wait_until(lambda: self.ram(ELAPSED)[0] == 75, timeout_ms=300, poll_ms=1)
        self.assert_ram(PHASE, b"\x01")
        self.assert_ram(QT_ACTIVE, b"\0")
        self.assertTrue(self.sim.main_io_shadow(PHDR) & 4)
        self.ptt(False, settle_ms=500)
        self.assertFalse(self.sim.main_io_shadow(PHDR) & 4)
        self.assertFalse(self.dsp().tx_active)
        self.assert_wdt_healthy()

    def test_held_ptt_rekeys_after_one_shot_clear(self):
        self.interrupt_abort(ptt=True)
        self.wait_until(
            lambda: self.sim.main_io_shadow(PHDR) & 4, timeout_ms=150, poll_ms=1
        )
        self.assert_ram(QT_ACTIVE, b"\x02")
        self.assert_ram(PHASE, b"\x03")
        self.sim.set_ptt()
        self.verify_rx()


class StackedStop(StalledForeground):
    upstream_patches = UPSTREAM_RECOMMENDED
    patches = (
        *StopProbe.patches,
        "menu-favorites",
        "shift-multi",
        "dual-tx-meter",
        "band-filters",
        "softkey-pages",
        "profiles",
        "data-wide-default",
    )


class StackedClear(OneShotClear):
    upstream_patches = UPSTREAM_RECOMMENDED
    patches = (*StackedStop.patches, "atas-tune")
