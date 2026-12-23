"""Offline unit tests for patches/cat-dvs-upload DSP 02-05 target (zero stock firmware required)."""

from __future__ import annotations

import hashlib
import struct
import unittest
from pathlib import Path

from tools import c674x
from tools import patchbuild as pb

PATCH_DIR = Path(__file__).resolve().parent
SPEC_PATH = PATCH_DIR / "patch.toml"

CAVE_BASE = 0x1183E200
CAVE_SIZE = 1088


def _synthetic_stock_dat() -> bytes:
    """Create a synthetic stock .dat covering cat-dvs-upload's L2 hook sites."""
    entry = 0x11802000
    return c674x.serialize_dsp_dat(
        entry,
        [
            (0x11802000, bytes(32)),
            (0x11804060, bytes(32)),  # INT5 non-TX DVS recording hook @ 0x11804064
            (0x1180EB20, bytes(32)),  # ft891_scope hook @ 0x1180EB24
            (0x1180EBE0, bytes(32)),  # UART0 3-byte write ACK @ 0x1180EBE0
            (0x1180EC60, bytes(32)),  # UART0 1-byte poll @ 0x1180EC70
        ],
    )


class CatDvsUploadDspTests(unittest.TestCase):
    def setUp(self) -> None:
        self.spec = pb.read_spec(SPEC_PATH)
        self.dsp = self.spec.targets["dsp"]
        self.regions, self.objs, self.placed_syms = c674x.link_dsp_target(
            self.dsp, self.spec.root
        )
        self.assertEqual(len(self.objs), 1)
        self.obj = self.objs[0]

    def test_spec_metadata_allocations_and_hardware_guard(self) -> None:
        self.assertEqual(self.spec.version, "0.1.1")
        self.assertEqual(self.spec.conflicts, ())
        self.assertEqual(set(self.spec.targets), {"main", "dsp"})
        self.assertEqual(self.dsp.release, "02-05")
        self.assertEqual(self.dsp.image_format, "dat-l2")
        self.assertTrue(self.dsp.allow_dvs_nor_reads)
        self.assertIsNotNone(self.dsp.hardware_guard)
        assert self.dsp.hardware_guard is not None
        self.assertEqual(self.dsp.hardware_guard.codec, "CS4270")
        self.assertEqual(self.dsp.hardware_guard.compatible_versions, ("02-05",))
        self.assertEqual(
            self.dsp.hardware_guard.incompatible_versions, ("02-06", "02-08")
        )
        self.assertEqual(len(self.spec.allocations.dsp_l2_ram), 1)
        ram_claim = self.spec.allocations.dsp_l2_ram[0]
        self.assertEqual((ram_claim.start, ram_claim.end), (0x11838000, 0x11838480))
        self.assertEqual(len(self.spec.allocations.dsp_l2_cave), 1)
        cave_claim = self.spec.allocations.dsp_l2_cave[0]
        self.assertEqual(
            (cave_claim.start, cave_claim.end), (CAVE_BASE, CAVE_BASE + CAVE_SIZE)
        )

    def test_cave_alignment_entry_symbols_and_word7_safety(self) -> None:
        self.assertEqual(self.obj.base_address, CAVE_BASE)
        self.assertEqual(len(self.obj.data), CAVE_SIZE)
        self.assertEqual(len(self.obj.data) % 32, 0)
        for sym in (
            "dsp_upload_cmd_hook",
            "dsp_upload_poll_hook",
            "dsp_upload_int5_hook",
            "adpcm_step_table",
        ):
            self.assertIn(sym, self.placed_syms)

        words = struct.unpack(f"<{CAVE_SIZE // 4}I", self.obj.data)
        for idx, word in enumerate(words):
            addr = CAVE_BASE + idx * 4
            if (addr & 0x1F) == 0x1C:
                self.assertNotEqual(
                    word >> 28,
                    0xE,
                    f"word 7 at {addr:#x} has compact header nibble 0xE: {word:#010x}",
                )

    def test_static_audit_and_emifa_read_only_discipline(self) -> None:
        audited = c674x.audit_dsp_target(self.dsp, self.spec.root)
        self.assertGreater(audited, 200)
        # Without allow_dvs_nor_reads, the DVS NOR readback address range is flagged
        self.assertNotEqual(
            c674x.find_emifa_references(self.obj, allow_dvs_nor_reads=False), []
        )
        # With allow_dvs_nor_reads=True, zero SBL/write violations exist
        self.assertEqual(
            c674x.find_emifa_references(self.obj, allow_dvs_nor_reads=True), []
        )

    def test_three_hooks_preserve_parallel_bit_and_synthetic_dat_composes(self) -> None:
        hook_addrs = [h.address for h in self.dsp.hooks]
        self.assertEqual(hook_addrs, [0x11804064, 0x1180EBE0, 0x1180EC70])
        for h in self.dsp.hooks:
            self.assertTrue(h.parallel)

        stock_dat = _synthetic_stock_dat()
        dsp_spec = pb.Spec(
            name=self.spec.name,
            version=self.spec.version,
            note=self.spec.note,
            root=self.spec.root,
            targets={"dsp": self.dsp},
            testing=self.spec.testing,
            conflicts=self.spec.conflicts,
            allocations=self.spec.allocations,
        )
        public_doc = pb.patch_document(dsp_spec, {"dsp": self.regions}, None)
        dsp_doc = public_doc["targets"]["dsp"]
        for row in dsp_doc["regions"]:
            self.assertNotIn("expect", row)

        synth_doc = {
            "id": "cat-dvs-upload",
            "targets": {
                "dsp": {
                    **dsp_doc,
                    "base_size": len(stock_dat),
                    "base_sha256": hashlib.sha256(stock_dat).hexdigest(),
                }
            },
        }
        composed = c674x.compose_dsp_dat(stock_dat, [synth_doc])
        self.assertLessEqual(len(composed), c674x.DSP_TWO_SECTOR_CEILING)
        _, l2 = c674x.decode_dsp_l2_image(composed)
        for addr in hook_addrs:
            word = struct.unpack_from("<I", l2, addr - 0x11800000)[0]
            self.assertEqual(word & 1, 1, f"hook at {addr:#x} lost parallel p-bit")


if __name__ == "__main__":
    unittest.main()
