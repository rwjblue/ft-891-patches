"""Exhaustive offline unit tests for patches/cessb (zero vendor firmware required)."""

from __future__ import annotations

import hashlib
import struct
import unittest
from dataclasses import replace
from pathlib import Path

from tools import c674x
from tools import patchbuild as pb

PATCH_DIR = Path(__file__).resolve().parent
SPEC_PATH = PATCH_DIR / "patch.toml"

CAVE_BASE = 0x1183D000
CAVE_SIZE = 1632
RAM_BASE = 0x11839000
RAM_END = 0x11839D00


def _synthetic_stock_dat() -> bytes:
    """Create a synthetic stock .dat covering cessb, dsp-idle, cat-dvs-upload, and scope hooks."""
    entry = 0x11802000
    return c674x.serialize_dsp_dat(
        entry,
        [
            (0x11802000, bytes(32)),
            (0x11804060, bytes(32)),  # cat-dvs-upload INT5 hook (0x11804064)
            (0x11809280, bytes(32)),  # dsp-idle DNR/DNF hooks
            (0x1180A6C0, bytes(32)),  # cessb_proc_bypass hook (0x1180a6cc)
            (0x1180EB20, bytes(32)),  # ft891_scope hook (0x1180eb24)
            (0x1180EBE0, bytes(32)),  # cat-dvs-upload UART0 cmd hook (0x1180ebe0)
            (0x1180EC60, bytes(32)),  # cat-dvs-upload UART0 poll hook (0x1180ec70)
            (0x11812EC0, bytes(0xC0)),  # dsp-idle INT7 edits
            (0x11815160, bytes(32)),  # dsp-idle main loop hook
            (0x11815C60, bytes(32)),  # cessb_mod_ssb_hook (0x11815c70)
        ],
    )


class CessbPatchTests(unittest.TestCase):
    def setUp(self) -> None:
        self.spec = pb.read_spec(SPEC_PATH)
        self.dsp = self.spec.targets["dsp"]
        self.regions, self.objs, self.placed_syms = c674x.link_dsp_target(
            self.dsp, self.spec.root
        )
        self.assertEqual(len(self.objs), 1)
        self.obj = self.objs[0]

    def test_spec_metadata_allocations_and_hardware_guard(self) -> None:
        self.assertEqual(self.spec.version, "0.2.1")
        self.assertEqual(self.spec.conflicts, ())
        self.assertEqual(set(self.spec.targets), {"main", "dsp"})
        self.assertEqual(self.spec.requires, ("menu-bus",))
        self.assertEqual(len(self.spec.menu_items), 1)
        self.assertEqual(self.spec.menu_items[0].menu, "19-13")
        self.assertEqual(self.dsp.release, "02-05")
        self.assertEqual(self.dsp.image_format, "dat-l2")
        self.assertIsNotNone(self.dsp.hardware_guard)
        self.assertEqual(self.dsp.hardware_guard.codec, "CS4270")
        self.assertEqual(self.dsp.hardware_guard.compatible_versions, ("02-05",))
        self.assertEqual(
            self.dsp.hardware_guard.incompatible_versions, ("02-06", "02-08")
        )
        self.assertEqual(len(self.spec.allocations.dsp_l2_ram), 1)
        ram_claim = self.spec.allocations.dsp_l2_ram[0]
        self.assertEqual((ram_claim.start, ram_claim.end), (RAM_BASE, RAM_END))
        self.assertEqual(len(self.spec.allocations.dsp_l2_cave), 1)
        cave_claim = self.spec.allocations.dsp_l2_cave[0]
        self.assertEqual(
            (cave_claim.start, cave_claim.end), (CAVE_BASE, CAVE_BASE + CAVE_SIZE)
        )

    def test_cave_size_alignment_and_packet_safety(self) -> None:
        self.assertEqual(self.obj.base_address, CAVE_BASE)
        self.assertEqual(len(self.obj.data), CAVE_SIZE)
        self.assertEqual(len(self.obj.data) % 32, 0)
        self.assertEqual(self.placed_syms["cessb_proc_bypass"], CAVE_BASE)
        for name in (
            "cessb_mod_ssb_hook",
            "cessb_fir_pair",
            "cessb_mag_sq",
            "cessb_scale_mag",
            "cessb_div_scale",
            "cessb_weaver_rot",
            "cessb_weaver_lut",
            "cessb_consts",
            "cessb_poly_q15",
            "cessb_fir_q15",
        ):
            self.assertIn(name, self.placed_syms)

        # Every code word 7 of every 32-byte fetch packet must NEVER have compact nibble 0xE.
        for insn in self.obj.instructions:
            if not insn.is_data and (insn.address & 0x1F) == 0x1C:
                self.assertNotEqual(
                    insn.word >> 28,
                    0xE,
                    f"code word 7 at {insn.address:#x} has compact nibble 0xE: {insn.word:#010x}",
                )

    def test_hooks_preserve_parallel_p_bit(self) -> None:
        edits = {r.address: struct.unpack("<I", r.data)[0] for r in self.regions[1:]}
        self.assertEqual(set(edits), {0x1180A6CC, 0x11815C70})
        for addr, word in edits.items():
            self.assertEqual(word & 1, 1, f"hook at {addr:#x} must preserve p=1")
            self.assertEqual(
                (word >> 28) & 0xF, 0x1, f"hook at {addr:#x} must be CALLP"
            )

    def test_zero_emifa_references_and_static_audit_passes(self) -> None:
        self.assertEqual(c674x.find_emifa_references(self.obj), [])
        for name, addr in self.dsp.symbols.items():
            self.assertFalse(
                c674x.EMIFA_CS2_START <= addr < c674x.EMIFA_CS2_END,
                f"symbol {name} ({addr:#x}) must not target EMIFA NOR flash",
            )
        verified = c674x.audit_dsp_target(self.dsp, self.spec.root, patch_name="cessb")
        self.assertGreater(verified, 300)

    def test_clean_room_dat_l2_and_four_way_stack_under_two_sector_ceiling(
        self,
    ) -> None:
        dsp_only_spec = replace(self.spec, targets={"dsp": self.dsp})
        doc = pb.patch_document(dsp_only_spec, {"dsp": self.regions}, {})
        dsp_doc = doc["targets"]["dsp"]
        self.assertEqual(dsp_doc["format"], "dat-l2")
        self.assertEqual(dsp_doc["dsp_release"], "02-05")
        self.assertEqual(len(dsp_doc["sections"]), 1)
        self.assertEqual(dsp_doc["sections"][0]["address"], "0x1183d000")
        self.assertEqual(len(dsp_doc["regions"]), 2)
        for row in dsp_doc["regions"]:
            self.assertNotIn("expect", row)

        # Verify full 4-way stack budget: ft891_scope + dsp-idle + cat-dvs-upload + cessb <= 128 KiB.
        idle_spec = pb.read_spec(PATCH_DIR.parent / "dsp-idle" / "patch.toml")
        idle_regions, idle_objs, _ = c674x.link_dsp_target(
            idle_spec.targets["dsp"], idle_spec.root
        )
        dvs_spec = pb.read_spec(PATCH_DIR.parent / "cat-dvs-upload" / "patch.toml")
        dvs_regions, dvs_objs, _ = c674x.link_dsp_target(
            dvs_spec.targets["dsp"], dvs_spec.root
        )
        four_way_total = (
            c674x.FT891_SCOPE_DAT_SIZE
            + (len(idle_objs[0].data) + 8)
            + (len(dvs_objs[0].data) + 8)
            + (len(self.obj.data) + 8)
        )
        self.assertLessEqual(four_way_total, c674x.DSP_TWO_SECTOR_CEILING)

        # Synthetic .dat 4-way stacking commutativity & collision checks.
        stock = _synthetic_stock_dat()
        sha = hashlib.sha256(stock).hexdigest()
        cessb_synth = {
            "id": "cessb",
            "targets": {
                "dsp": {**dsp_doc, "base_size": len(stock), "base_sha256": sha}
            },
        }
        idle_doc = pb.patch_document(idle_spec, {"dsp": idle_regions}, {})
        idle_synth = {
            "id": "dsp-idle",
            "targets": {
                "dsp": {
                    **idle_doc["targets"]["dsp"],
                    "base_size": len(stock),
                    "base_sha256": sha,
                }
            },
        }
        dvs_only = replace(dvs_spec, targets={"dsp": dvs_spec.targets["dsp"]})
        dvs_doc = pb.patch_document(dvs_only, {"dsp": dvs_regions}, {})
        dvs_synth = {
            "id": "cat-dvs-upload",
            "targets": {
                "dsp": {
                    **dvs_doc["targets"]["dsp"],
                    "base_size": len(stock),
                    "base_sha256": sha,
                }
            },
        }
        scope_peer = {
            "id": "synthetic-scope",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": sha,
                    "format": "dat-l2",
                    "sections": [{"address": "0x1183f000", "hex": "00" * 64}],
                    "regions": [
                        {
                            "offset": "0x1180eb24",
                            "hex": struct.pack("<I", 0x10609C13).hex(),
                        }
                    ],
                }
            },
        }
        abcd = c674x.compose_dsp_dat(
            stock, [scope_peer, idle_synth, dvs_synth, cessb_synth]
        )
        dcba = c674x.compose_dsp_dat(
            stock, [cessb_synth, dvs_synth, idle_synth, scope_peer]
        )
        self.assertEqual(len(abcd), len(dcba))
        _, l2_abcd = c674x.decode_dsp_l2_image(abcd)
        _, l2_dcba = c674x.decode_dsp_l2_image(dcba)
        self.assertEqual(l2_abcd, l2_dcba)

        for clash_addr in ("0x1180a6cc", "0x11815c70"):
            clash = {
                "id": f"clash-{clash_addr}",
                "targets": {
                    "dsp": {
                        "base_size": len(stock),
                        "base_sha256": sha,
                        "format": "dat-l2",
                        "sections": [],
                        "regions": [{"offset": clash_addr, "hex": "00000000"}],
                    }
                },
            }
            with self.assertRaisesRegex(ValueError, "L2 byte collision"):
                c674x.compose_dsp_dat(stock, [cessb_synth, clash])


if __name__ == "__main__":
    unittest.main()
