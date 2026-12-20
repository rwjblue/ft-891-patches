"""Exercise the synthetic SWEEP subscriber only in a dual-MCU simulator."""

import tempfile
from dataclasses import replace
from pathlib import Path

from tools.acceptance import RadioTestCase, _apply_region_checked
from tools.acceptance_contracts import ContractOverlaySpec
from tools.check_allocations import validate_allocations
from tools.patchbuild import (
    ROOT,
    Hook,
    Place,
    Ptr,
    binutils_dir,
    link_target,
    read_spec,
)

FIXTURE = Path(__file__).with_name("swr-session") / "fixture.toml"
GRID = 0xFF2A19
PRIVATE = 0xFF9058
TOKEN = 0xFF9094
PHASE = TOKEN + 6
RECORD = TOKEN + 8
SAMPLES = bytes(
    [
        28,
        27,
        25,
        23,
        21,
        20,
        19,
        18,
        16,
        16,
        15,
        14,
        13,
        13,
        13,
        13,
        12,
        13,
        13,
        13,
        13,
        13,
        14,
        14,
        14,
        15,
        16,
        16,
        17,
        18,
        19,
        20,
        20,
        22,
        23,
        24,
        25,
        26,
        28,
        29,
        30,
    ]
)


class SessionStack(RadioTestCase):
    busy = False
    patches = (
        "key-bus",
        "lifecycle-bus",
        "scratch-bus",
        "function-pages",
        "swr-replay",
    )
    contract_overlays = (
        ContractOverlaySpec(
            name="swr-session:fixture",
            code_ranges=((0x49A00, 0x49C40),),
            ram_ranges=((0xFF9058, 0xFF905D),),
            lifecycle_slot=3,
            max_scratch_bytes=44,
            scratch_owner_id=3,
            symbols=((0x49A00, "_sweep"),),
        ),
    )

    @classmethod
    def targets(cls, spec):
        return spec.targets["main"], None

    @classmethod
    def stack_images(cls, session):
        # swr-session occupies synthetic Lifecycle Bus slot 3, which is used by
        # eco-dim in production stacks (never combined with this fixture).
        patch_specs = [
            p
            for p in (ROOT / "patches").glob("*/patch.toml")
            if p.parent.name != "eco-dim"
        ]
        validate_allocations([*patch_specs, FIXTURE])
        main, panel = session.build_stack(cls.patches)
        images = {"main": bytearray(main), "panel": bytearray(panel)}
        masks = {k: bytearray(len(v)) for k, v in images.items()}
        spec = read_spec(FIXTURE)
        with tempfile.TemporaryDirectory() as tmp:

            def add(target, root, name, board="main"):
                for region in link_target(
                    target, root, binutils_dir(), None, Path(tmp) / name
                ):
                    _apply_region_checked(
                        images[board], masks[board], region, board=board, owner=name
                    )

            main_target, panel_target = cls.targets(spec)
            add(main_target, spec.root, "SWEEP")
            if panel_target is not None:
                add(panel_target, spec.root, "display", "panel")
            if cls.busy:
                # Reuse the scratch supervisor's slot 1 sentinel owner.
                root = ROOT / "patches/scratch-bus"
                probe = replace(
                    read_spec(root / "patch.toml").targets["main"],
                    places=(Place(0x48800, ("probe.s",), (), "erased", None),),
                    ptrs=(Ptr(0x48204, "_probe", "erased"),),
                )
                add(probe, root, "probe")
        return bytes(images["main"]), bytes(images["panel"])

    def open_page(self):
        for _ in range(4):
            self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 19, 6), b"\x05SWEEP")


class BusyWorkspace(SessionStack):
    busy = True
    contract_overlays = (
        *SessionStack.contract_overlays,
        ContractOverlaySpec(
            name="scratch-bus:probe",
            code_ranges=((0x48800, 0x48A00),),
            ram_ranges=((0xFF90FC, 0xFF9100),),
            lifecycle_slot=1,
            lifecycle_entry=0x48800,
            max_scratch_bytes=96,
            symbols=((0x48800, "_probe"),),
        ),
    )

    def test_refuse_foreign_lease(self):
        self.open_page()
        for _ in range(2):
            self.tap("MULTI")
            self.assert_ram(PRIVATE, bytes(5))
            self.assert_ram(TOKEN, (0x301).to_bytes(4))
            self.assert_ram(PHASE, b"\x02")
            self.assert_ram(RECORD, b"\xa5" * 96)


class RunningSession(SessionStack):
    def assert_idle(self):
        self.assert_ram(PRIVATE, bytes(5))
        self.assert_ram(PHASE, b"\x01")
        self.assert_ram(RECORD, bytes(96))

    def open_page(self):
        super().open_page()
        self.assert_idle()

    def assert_running(self):
        self.assert_ram(PHASE, b"\x02")
        self.assert_ram(PRIVATE, self.ram(TOKEN, 4))
        record = self.ram(RECORD, 44)
        count = record[41]
        self.assertGreater(count, 0)
        self.assertLess(count, 41)
        self.assertEqual(
            record, SAMPLES[:count].ljust(41, b"\0") + bytes([count, 255, 1])
        )

    def operating_state(self):
        status = self.sim.status()
        dsp = self.dsp()
        self.assertFalse(status.tx_led or dsp.tx_active or status.atas_motor_dir)
        return (
            self.ram(0xFF2372, 8),  # both VFOs
            self.ram(0xFF20B8, 6),  # clarifier offset and active frequency
            self.ram(0xFF8CD3),  # split
            self.ram(0xFF8D1F),  # meter selection
            self.ram(0xFF8DCC, 6),  # HF and 50 MHz power settings
            dsp.rx_mode,
            dsp.tx_mode,
            dsp.width_code,
            dsp.rx_if_shift,
            dsp.tx_if_shift,
            status.fc50_cmd_count,
            status.fram_write_count,
            self.sim.fram_bytes(),
        )

    def interrupt(self):
        self.open_page()
        before = self.operating_state()
        self.tap("MULTI")
        self.assert_running()
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"SIM1")
        self.advance(900)
        self.assert_idle()
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.assertEqual(before, self.operating_state())
        self.advance(800)
        self.assert_idle()


class LostAck(RunningSession):
    @classmethod
    def targets(cls, spec):
        main, _ = super().targets(spec)
        panel = read_spec(ROOT / "patches/swr-replay/patch.toml").targets["panel"]
        return main, replace(
            panel,
            places=(Place(0x10A00, ("drop-ack.s",), (), "erased", None),),
            hooks=(Hook(0x9460, "jsr", "_drop_ack", bytes.fromhex("5e00967e")),),
        )

    def test_lost_ack_discards_unfinished_record(self):
        self.interrupt()
        self.assert_ram(PHASE + 1, b"\x01")  # link loss, not expiry
        self.tap("MULTI")
        self.assert_running()  # fresh gesture and generation required
        self.assert_ram(TOKEN, bytes([0, 0, 2, 3]))


class ShortLease(RunningSession):
    @classmethod
    def targets(cls, spec):
        main, panel = super().targets(spec)
        return replace(main, symbols={**main.symbols, "lease_ticks": 60}), panel

    def test_expire_mid_trace(self):
        self.interrupt()
        self.assert_ram(PHASE + 1, b"\xff")


class InjectedEvent(RunningSession):
    scenario: int
    contract_overlays = (
        ContractOverlaySpec(
            name="swr-session:fixture",
            code_ranges=((0x49A00, 0x49C40), (0x49D00, 0x49E00)),
            ram_ranges=((0xFF9058, 0xFF905D),),
            lifecycle_slot=3,
            max_scratch_bytes=44,
            scratch_owner_id=3,
            symbols=((0x49A00, "_sweep"), (0x49D00, "_interrupt")),
        ),
    )

    @classmethod
    def targets(cls, spec):
        main, panel = super().targets(spec)
        event, tool = main.ptrs
        return replace(
            main,
            places=(*main.places, Place(0x49D00, ("interrupt.s",), (), "erased", None)),
            ptrs=(event, replace(tool, symbol="_interrupt")),
            symbols={**main.symbols, "scenario": cls.scenario},
        ), panel


class Fault(InjectedEvent):
    scenario = 1

    def test_global_fault_closes_the_grid(self):
        self.open_page()
        before = self.operating_state()
        self.tap("MULTI")
        self.assert_running()
        self.advance(800)
        self.assert_on_operating_screen()
        self.assert_idle()
        self.assert_ram(PHASE + 1, b"\x07")
        self.assertEqual(before, self.operating_state())
        self.advance(600)
        self.assert_idle()


class WarningOverlay(InjectedEvent):
    scenario = 2

    def test_warning_preempts_trace(self):
        self.open_page()
        page = self.lcd()
        before = self.operating_state()
        self.tap("MULTI")
        self.assert_running()
        self.wait_until(lambda: self.toast(board="panel"), timeout_ms=600, poll_ms=5)
        self.advance(15)  # let PANEL finish the stock flush
        self.assert_toast("SIM WARNING", board="panel")
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.assertNotEqual(page, self.lcd())
        self.assert_idle()
        self.advance(800)
        self.assert_idle()
        self.assertEqual(page, self.lcd())
        self.assertEqual(before, self.operating_state())


class WithProfiles(RunningSession):
    patches = (*RunningSession.patches, "profiles")

    def test_back_releases_preview_and_routes_turns_to_the_picker(self):
        self.open_page()
        self.assertEqual(self.panel_ram(GRID + 25, 6), b"\x05PROFL")
        before = self.operating_state()
        self.tap("MULTI")
        self.assert_running()
        self.tap("F")
        self.assert_idle()
        self.assertEqual(self.panel_ram(GRID), b"\0")
        self.turn_multi(1)
        self.tap("MULTI")
        self.turn_multi(1)
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 2: EMPTY")
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID), b"\x01")
        self.assert_idle()
        self.assertEqual(before, self.operating_state())


class ReplaySession(RunningSession):
    def test_hold_once_complete_and_dismiss(self):
        self.open_page()
        page = self.lcd()
        before = self.operating_state()
        self.long_hold("MULTI")
        self.assert_running()
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"SIM1")
        self.assertTrue(0 < self.panel_ram(GRID + 65 + 41)[0] < 41)
        self.assertEqual(before, self.operating_state())
        self.advance(2500)
        self.assert_ram(RECORD, SAMPLES + bytes([41, 30, 1]))
        self.advance(500)
        self.assertEqual(self.panel_ram(GRID + 65, 44), SAMPLES + bytes([41, 30, 1]))
        original = self.lcd()
        # Same page-order pixels as the direct-call PANEL renderer.
        self.assertEqual(original[2], 185)  # inverted S in SIM
        self.assertEqual(original[160 + 119], 46)  # cursor
        self.assertEqual(original[4 * 160 + 70], 112)  # minimum
        self.turn_multi(1)
        self.assertEqual(self.panel_ram(GRID + 65, 44), SAMPLES + bytes([41, 31, 1]))
        self.assertEqual(self.lcd()[4 * 160 + 70], 112)
        self.assertEqual(before, self.operating_state())
        self.assertNotEqual(self.lcd(), original)
        self.turn_multi(-1)
        self.assertEqual(self.lcd(), original)
        self.tap("MULTI")
        self.assert_idle()
        self.assertEqual(self.lcd(), page)
        self.assertEqual(before, self.operating_state())
        self.long_hold("F")
        self.assert_on_operating_screen()

        def scope():
            self.assert_softkey(1, "SCP")
            self.tap("B")
            self.advance(500)
            self.assertTrue(self.ram(0xFF202B)[0] & 2)
            # Compare level, span, RX/TX/center and softkeys against stock.
            # The simulator samples noise at different times in each boot.
            block = self.panel_ram(0xFF2B8F, 184)
            self.assertGreater(len(set(block[15:166])), 1)
            return block[:15], block[166:]

        actual = scope()
        self.restore_baseline(self._session.boot_snapshot(())[0])
        self.assertEqual(actual, scope())

    def test_no_transient_requests(self):
        self.open_page()
        before = self.operating_state()
        vfos, offset_and_frequency = before[:2]
        self.sim.key_down("MULTI")
        for ms in range(4000):
            if ms == 100:
                self.sim.key_up("MULTI")
            elif ms == 3600:
                self.sim.key_down("MULTI")
            elif ms == 3700:
                self.sim.key_up("MULTI")
            self.advance(1)
            self.assertEqual(self.ram(0xFF2018)[0] & 0x4F, 0)  # MOX/REQ/VOX
            self.assertEqual(self.ram(0xFF201C)[0] & 0x80, 0)  # TXW
            self.assert_ram(0xFF23FC, b"\0")  # sequencer
            self.assert_ram(0xFF2372, vfos)
            self.assert_ram(0xFF20B8, offset_and_frequency)
            if ms == 3500:
                self.assert_ram(RECORD, SAMPLES + bytes([41, 30, 1]))
        self.assert_idle()
        self.assertEqual(before, self.operating_state())

    def test_competing_inputs_discard_progress(self):
        self.open_page()
        page = self.lcd()
        before = self.operating_state()
        for action in (lambda: self.turn_multi(1), lambda: self.tap("A")):
            self.tap("MULTI")
            self.assert_running()
            action()
            self.advance(350)
            self.assert_idle()
            self.assertEqual(self.lcd(), page)
            self.assertEqual(self.operating_state(), before)

    def test_cancel_and_expire(self):
        self.open_page()
        self.tap("MULTI")
        self.assert_running()
        self.tap("MULTI")
        self.assert_idle()
        self.tap("MULTI")
        self.assert_running()
        self.assert_ram(TOKEN, bytes([0, 0, 2, 3]))
        self.advance(8200)
        self.assert_idle()
        self.assert_ram(PHASE + 1, b"\xff")
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")

    def test_long_f_dismisses_without_resume(self):
        self.open_page()
        self.tap("MULTI")
        self.assert_running()
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assert_idle()

    def test_leave_grid_and_restart(self):
        self.open_page()
        self.tap("MULTI")
        self.assert_running()
        self.tap("F")
        self.assert_idle()
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")
        for _ in range(3):
            self.tap("F")
        self.assert_idle()
        self.tap("MULTI")
        self.assert_running()
        self.power_cycle()
        self.assert_idle()
        self.assert_on_operating_screen()
