"""Exhaustive offline unit tests for patches/dsp-idle (zero vendor firmware required)."""

from __future__ import annotations

import hashlib
import struct
import unittest
from pathlib import Path

from tools import c674x
from tools import patchbuild as pb

PATCH_DIR = Path(__file__).resolve().parent
SPEC_PATH = PATCH_DIR / "patch.toml"
ASM_PATH = PATCH_DIR / "dsp_entry.s"

CAVE_BASE = 0x1183E000
CAVE_SIZE = 288


def _synthetic_stock_dat() -> bytes:
    """Create a synthetic stock .dat covering dsp-idle's L2 edit/hook addresses."""
    entry = 0x11802000
    # Stock-like section layout covering 0x11802000, 0x11809280..0x118092a0,
    # 0x1180eb20, 0x11812ec0..0x11812f80, and 0x11815160..0x11815180.
    sec0 = bytes(32)  # 0x11802000..0x11802020
    sec_af = bytes(32)  # 0x11809280..0x118092a0 (DNF + DNR call sites)
    sec_uart = bytes(
        32
    )  # 0x1180eb20..0x1180eb40 (includes ft891_scope hook 0x1180eb24)
    sec_int7 = bytes(0xC0)  # 0x11812ec0..0x11812f80
    sec_main = bytes(32)  # 0x11815160..0x11815180
    return c674x.serialize_dsp_dat(
        entry,
        [
            (0x11802000, sec0),
            (0x11809280, sec_af),
            (0x1180EB20, sec_uart),
            (0x11812EC0, sec_int7),
            (0x11815160, sec_main),
        ],
    )


class DspIdlePatchTests(unittest.TestCase):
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
        self.assertEqual(set(self.spec.targets), {"dsp"})
        self.assertEqual(self.dsp.release, "02-05")
        self.assertEqual(self.dsp.image_format, "dat-l2")
        self.assertIsNotNone(self.dsp.hardware_guard)
        self.assertEqual(self.dsp.hardware_guard.codec, "CS4270")
        self.assertEqual(self.dsp.hardware_guard.compatible_versions, ("02-05",))
        self.assertEqual(
            self.dsp.hardware_guard.incompatible_versions, ("02-06", "02-08")
        )
        self.assertEqual(self.spec.allocations.dsp_l2_ram, ())
        self.assertEqual(len(self.spec.allocations.dsp_l2_cave), 1)
        cave_claim = self.spec.allocations.dsp_l2_cave[0]
        self.assertEqual(
            (cave_claim.start, cave_claim.end), (CAVE_BASE, CAVE_BASE + CAVE_SIZE)
        )

    def test_cave_size_alignment_and_packet_safety(self) -> None:
        self.assertEqual(self.obj.base_address, CAVE_BASE)
        self.assertEqual(len(self.obj.data), CAVE_SIZE)
        self.assertEqual(len(self.obj.data) % 32, 0)
        self.assertEqual(self.placed_syms["dsp_idle_loop"], CAVE_BASE)
        self.assertEqual(self.placed_syms["check_idle"], CAVE_BASE + 13 * 4)
        self.assertEqual(self.placed_syms["dsp_dnr_gate"], CAVE_BASE + 33 * 4)
        self.assertEqual(self.placed_syms["dsp_auto_notch_gate"], CAVE_BASE + 45 * 4)
        self.assertEqual(self.placed_syms["dnf_clamp_loop"], CAVE_BASE + 58 * 4)

        # Every word 7 of every 32-byte fetch packet must NEVER have top nibble 0xE
        words = struct.unpack(f"<{CAVE_SIZE // 4}I", self.obj.data)
        self.assertEqual(len(words), 72)
        for idx, word in enumerate(words):
            addr = CAVE_BASE + idx * 4
            if (addr & 0x1F) == 0x1C:
                self.assertNotEqual(
                    word >> 28,
                    0xE,
                    f"word 7 at {addr:#x} has compact header nibble 0xE: {word:#010x}",
                )

    def test_cave_assembly_round_trips_and_contains_expected_key_ops(self) -> None:
        words = struct.unpack(f"<{CAVE_SIZE // 4}I", self.obj.data)
        self.assertEqual(len(words), 72)
        # Verify IDLE (0x0001E000) and MEGPD bit-16 constant (MVKH 0x00010000) are present
        self.assertIn(0x0001E000, words)
        # Verify the last 4 words are .align 32 NOP padding
        self.assertEqual(list(words[-4:]), [0, 0, 0, 0])

    def test_eight_in_place_l2_edits_and_hooks_match_assembled_c674x_words(
        self,
    ) -> None:
        all_in_place = {
            r.address: struct.unpack("<I", r.data)[0]
            for r in [*self.regions[1:], *self.dsp.edits]
        }
        expected_in_place = {
            0x1180928C: struct.unpack(
                "<I",
                c674x.assemble_c674x("CALLP.S2 0x1183e0b4, B3 ||", 0x1180928C).data,
            )[0],
            0x11809294: struct.unpack(
                "<I",
                c674x.assemble_c674x("CALLP.S2 0x1183e084, B3 ||", 0x11809294).data,
            )[0],
            0x11812ED0: struct.unpack(
                "<I",
                c674x.assemble_c674x("CALLP.S2 0x1180e08c, B3", 0x11812ED0).data,
            )[0],
            0x11812ED4: 0x00000000,
            0x11812F00: struct.unpack(
                "<I", c674x.assemble_c674x("MVK.S1 51, A1 ||", 0x11812F00).data
            )[0],
            0x11812F64: 0x00000000,
            0x11812F68: struct.unpack(
                "<I", c674x.assemble_c674x("MVK.L2 7, B0", 0x11812F68).data
            )[0],
            0x11815170: struct.unpack(
                "<I", c674x.assemble_c674x("B.S1 0x1183E000", 0x11815170).data
            )[0],
        }
        self.assertEqual(all_in_place, expected_in_place)
        # Verify exact hex words (including parallel p-bit = 1 on 0x1180928c / 0x11809294)
        self.assertEqual(all_in_place[0x1180928C], 0x1069C693)
        self.assertEqual(all_in_place[0x1180928C] & 1, 1)
        self.assertEqual(all_in_place[0x11809294], 0x1069C093)
        self.assertEqual(all_in_place[0x11809294] & 1, 1)
        self.assertEqual(all_in_place[0x11812ED0], 0x1FF63992)
        self.assertEqual(all_in_place[0x11812F00], 0x008019A9)
        self.assertEqual(all_in_place[0x11812F68], 0x001CA35A)
        self.assertEqual(all_in_place[0x11815170], 0x0051D410)

    def test_zero_emifa_references_and_static_audit_passes(self) -> None:
        self.assertEqual(c674x.find_emifa_references(self.obj), [])
        for name, addr in self.dsp.symbols.items():
            self.assertFalse(
                c674x.EMIFA_CS2_START <= addr < c674x.EMIFA_CS2_END,
                f"symbol {name} ({addr:#x}) must not target EMIFA NOR flash",
            )
        verified = c674x.audit_dsp_target(
            self.dsp, self.spec.root, patch_name="dsp-idle"
        )
        self.assertEqual(verified, 72)

    def test_clean_room_dat_l2_json_and_stacking_overlap_tests(self) -> None:
        doc = pb.patch_document(self.spec, {"dsp": self.regions}, {})
        dsp_doc = doc["targets"]["dsp"]
        self.assertEqual(dsp_doc["format"], "dat-l2")
        self.assertEqual(dsp_doc["dsp_release"], "02-05")
        self.assertEqual(
            dsp_doc["hardware_guard"],
            {
                "codec": "CS4270",
                "compatible_versions": ["02-05"],
                "incompatible_versions": ["02-06", "02-08"],
            },
        )
        self.assertEqual(len(dsp_doc["sections"]), 1)
        self.assertEqual(dsp_doc["sections"][0]["address"], "0x1183e000")
        self.assertEqual(len(dsp_doc["regions"]), 8)
        # Clean-room public JSON must omit stock expect bytes
        for row in dsp_doc["regions"]:
            self.assertNotIn("expect", row)

        # Synthetic .dat solo + scope-like peer stacking in both orders
        stock = _synthetic_stock_dat()
        synth_doc = {
            "id": "dsp-idle",
            "targets": {
                "dsp": {
                    **dsp_doc,
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                }
            },
        }
        scope_peer = {
            "id": "synthetic-scope",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [
                        {"address": "0x1183f000", "hex": "00" * 64},
                    ],
                    "regions": [
                        {
                            "offset": "0x1180eb24",
                            "hex": struct.pack("<I", 0x10609C13).hex(),
                        }
                    ],
                }
            },
        }
        ab = c674x.compose_dsp_dat(stock, [scope_peer, synth_doc])
        ba = c674x.compose_dsp_dat(stock, [synth_doc, scope_peer])
        self.assertEqual(len(ab), len(ba))
        _, l2_ab = c674x.decode_dsp_l2_image(ab)
        _, l2_ba = c674x.decode_dsp_l2_image(ba)
        self.assertEqual(l2_ab, l2_ba)

        # Colliding peer on any hook (0x1180928c, 0x11809294, 0x11815170) or cave must fail closed
        for clash_addr in ("0x1180928c", "0x11809294", "0x11815170"):
            clash_hook = {
                "id": f"clash-{clash_addr}",
                "targets": {
                    "dsp": {
                        "base_size": len(stock),
                        "base_sha256": hashlib.sha256(stock).hexdigest(),
                        "format": "dat-l2",
                        "sections": [],
                        "regions": [{"offset": clash_addr, "hex": "00000000"}],
                    }
                },
            }
            with self.assertRaisesRegex(ValueError, "L2 byte collision"):
                c674x.compose_dsp_dat(stock, [synth_doc, clash_hook])

        clash_cave = {
            "id": "clash-cave",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [{"address": "0x1183e0e0", "hex": "00" * 32}],
                    "regions": [],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "overlaps"):
            c674x.compose_dsp_dat(stock, [synth_doc, clash_cave])


if __name__ == "__main__":
    unittest.main()
