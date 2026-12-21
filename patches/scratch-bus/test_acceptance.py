"""Exercise actual installed entry addresses with an in-memory test subscriber."""

import tempfile
from dataclasses import replace
from pathlib import Path

from tools.acceptance import RadioTestCase
from tools.acceptance_contracts import ContractOverlaySpec
from tools.patchbuild import Place, Ptr, binutils_dir, link_target, read_spec


class ScratchBus(RadioTestCase):
    patches = ("lifecycle-bus", "scratch-bus")

    def test_no_implicit_consumer(self):
        self.assert_on_operating_screen()
        before = self.sim.fram_bytes()
        self.advance(500)
        self.assert_ram(0xFF9094, bytes(6) + b"\x01\x00" + bytes(96))
        self.assertEqual(self.sim.fram_bytes(), before)


class SyntheticLease(RadioTestCase):
    existing = (
        "key-bus",
        "display-bus",
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
        "lifecycle-bus",
        "function-pages",
        "profiles",
        "tx-bus",
        "swr-meter",
        "quick-tune",
        "menu-bus",
        "atas-tune",
    )
    patches = (*existing, "scratch-bus")
    contract_overlays = (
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

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches)
        image = bytearray(main)
        root = Path(__file__).resolve().parent
        provider = read_spec(root / "patch.toml").targets["main"]
        probe = replace(
            provider,
            places=(Place(0x48800, ("probe.s",), (), "erased", None),),
            ptrs=(Ptr(0x48204, "_probe", "erased"),),
        )
        with tempfile.TemporaryDirectory() as tmp:
            for r in link_target(
                probe, root, binutils_dir(), None, Path(tmp) / "probe"
            ):
                span = slice(r.address, r.address + len(r.data))
                if image[span] != b"\xff" * len(r.data):
                    raise ValueError("test subscriber collision")
                image[span] = r.data
        return bytes(image), panel

    def test_existing_ui_and_persistence(self):
        def exercise():
            yield self.lcd()
            self.tap("F")
            self.assert_in_flist()
            self.turn_multi(1)
            yield self.lcd()
            self.tap("F")  # next function page
            self.assert_in_flist()
            yield self.lcd()
            yield self.sim.fram_bytes()

        observed = list(exercise())
        self.assert_ram(0xFF909C, b"\xa5" * 96)
        self.restore_baseline(self._session.boot_snapshot(self.existing)[0])
        self.assertEqual(observed, list(exercise()))

    def test_order_timeout_cancel_and_restart(self):
        for _ in range(2):
            self.assert_on_operating_screen()
            self.assertFalse(self.sim.status().tx_led)
            self.assert_ram(0xFF90FC, b"\x01\x04")  # one INIT, probe complete
            self.assert_ram(0xFF9094, (0x301).to_bytes(4))
            self.assert_ram(0xFF909A, b"\x02\x00")
            self.assert_ram(0xFF909C, b"\xa5" * 96)
            start = int.from_bytes(self.ram(0xFF90FE, 2))
            self.advance(1000)
            ticks = int.from_bytes(self.ram(0xFF90FE, 2)) - start
            self.assertTrue(95 <= ticks <= 105, ticks)
            self.tap("F")
            self.assert_in_flist()
            self.turn_multi(1)
            self.assert_ram(0xFF909C, b"\xa5" * 96)
            self.power_cycle()
