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
CAVE_SIZE = 352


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
        self.assertEqual(self.spec.version, "0.2.0")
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
        self.assertEqual(self.placed_syms["check_idle"], CAVE_BASE + 14 * 4)
        self.assertEqual(self.placed_syms["dsp_dnr_gate"], CAVE_BASE + 44 * 4)
        self.assertEqual(self.placed_syms["dsp_auto_notch_gate"], CAVE_BASE + 58 * 4)
        self.assertEqual(self.placed_syms["dnf_clamp_loop"], CAVE_BASE + 72 * 4)

        # Every word 7 of every 32-byte fetch packet must NEVER have top nibble 0xE
        words = struct.unpack(f"<{CAVE_SIZE // 4}I", self.obj.data)
        self.assertEqual(len(words), 88)
        for idx, word in enumerate(words):
            addr = CAVE_BASE + idx * 4
            if (addr & 0x1F) == 0x1C:
                self.assertNotEqual(
                    word >> 28,
                    0xE,
                    f"word 7 at {addr:#x} has compact header nibble 0xE: {word:#010x}",
                )

    def test_every_assembled_cave_word_matches_expected_encoding(self) -> None:
        words = struct.unpack(f"<{CAVE_SIZE // 4}I", self.obj.data)
        syms = self.dsp.symbols

        def disp21(pc: int, target: int) -> int:
            return ((target - (pc & ~0x1F)) // 4) & 0x1FFFFF

        def callp_b3(pc: int, target: int) -> int:
            return 0x10000000 | (disp21(pc, target) << 7) | 0x12

        def b_s1(pc: int, target: int, pred: int = 0) -> int:
            return (pred << 28) | (disp21(pc, target) << 7) | 0x10

        def b_s2(pc: int, target: int, pred: int = 0) -> int:
            return (pred << 28) | (disp21(pc, target) << 7) | 0x12

        def mvkl_s1(val: int, dst: int) -> int:
            return (dst << 23) | ((val & 0xFFFF) << 7) | 0x28

        def mvkh_s1(val: int, dst: int) -> int:
            return (dst << 23) | (((val >> 16) & 0xFFFF) << 7) | 0x68

        check_idle = CAVE_BASE + 14 * 4
        dnf_clamp_loop = CAVE_BASE + 72 * 4
        expected = [
            # 0..6: CALLP dsp_uart0_cmd_task + check dsp_audio_frame_ready
            callp_b3(CAVE_BASE + 0x00, syms["dsp_uart0_cmd_task"]),
            mvkl_s1(syms["dsp_audio_frame_ready"], 1),
            mvkh_s1(syms["dsp_audio_frame_ready"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0x14, check_idle, pred=0xD),  # [!A0] B.S1 check_idle
            0x00008000,  # NOP 5
            # 7..13: SPIDAT0 = 0 + CALLP dsp_main_process_task + loop
            mvkl_s1(syms["spidat0"], 1),
            mvkh_s1(syms["spidat0"], 1),
            0x010840F8,  # ZERO.L1 A2 (SUB.L1 A2, A2, A2)
            0x01040274,  # STW.D1T1 A2, *A1
            callp_b3(CAVE_BASE + 0x2C, syms["dsp_main_process_task"]),
            b_s1(CAVE_BASE + 0x30, CAVE_BASE),
            0x00008000,  # NOP 5
            # 14..19: check dsp_uart0_rx_count
            mvkl_s1(syms["dsp_uart0_rx_count"], 1),
            mvkh_s1(syms["dsp_uart0_rx_count"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0x48, CAVE_BASE, pred=0xC),  # [A0] B.S1 dsp_idle_loop
            0x00008000,  # NOP 5
            # 20..25: check dsp_tx_active_flag
            mvkl_s1(syms["dsp_tx_active_flag"], 1),
            mvkh_s1(syms["dsp_tx_active_flag"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0x60, CAVE_BASE, pred=0xC),
            0x00008000,  # NOP 5
            # 26..31: check dsp_dvs_stage
            mvkl_s1(syms["dsp_dvs_stage"], 1),
            mvkh_s1(syms["dsp_dvs_stage"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0x78, CAVE_BASE, pred=0xC),
            0x00008000,  # NOP 5
            # 32..43: PDCCMD |= 0x00010000; NOP 2; IDLE; B dsp_idle_loop; NOP 5
            mvkl_s1(syms["pdccmd"], 1),
            mvkh_s1(syms["pdccmd"], 1),
            0x01040264,  # LDW.D1T1 *A1, A2
            mvkl_s1(0x00010000, 3),
            mvkh_s1(0x00010000, 3),
            0x00002000,  # NOP 2
            0x010C4FF8,  # OR.L1 A2, A3, A2
            0x01040274,  # STW.D1T1 A2, *A1
            0x00002000,  # NOP 2
            0x0001E000,  # IDLE
            b_s1(CAVE_BASE + 0xA8, CAVE_BASE),
            0x00008000,  # NOP 5
            # 44..57: dsp_dnr_gate (check dsp_reg_dnr_level -> dsp_dnr_update;
            #         else check dsp_dnr_prev_level -> dsp_dnr_init; else B.S2 B3)
            mvkl_s1(syms["dsp_reg_dnr_level"], 1),
            mvkh_s1(syms["dsp_reg_dnr_level"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0xC0, syms["dsp_dnr_update"], pred=0xC),
            0x00008000,  # NOP 5
            mvkl_s1(syms["dsp_dnr_prev_level"], 1),
            mvkh_s1(syms["dsp_dnr_prev_level"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0xD8, syms["dsp_dnr_init"], pred=0xC),
            0x00008000,  # NOP 5
            0x000C0362,  # B.S2 B3
            0x00008000,  # NOP 5
            # 58..71: dsp_auto_notch_gate (check dsp_reg_auto_notch -> dsp_auto_notch_run;
            #         else clear 0x11822006 + setup [-0.9f, +0.9f] clamp constants)
            mvkl_s1(syms["dsp_reg_auto_notch"], 1),
            mvkh_s1(syms["dsp_reg_auto_notch"], 1),
            0x00040204,  # LDHU.D1T1 *A1, A0
            0x00006000,  # NOP 4
            b_s1(CAVE_BASE + 0xF8, syms["dsp_auto_notch_run"], pred=0xC),
            0x00008000,  # NOP 5
            mvkl_s1(syms["dsp_auto_notch_cached_command"], 1),
            mvkh_s1(syms["dsp_auto_notch_cached_command"], 1),
            0x00040254,  # STH.D1T1 A0, *A1
            mvkl_s1(0x3F666666, 5),
            mvkh_s1(0x3F666666, 5),
            mvkl_s1(0xBF666666, 6),
            mvkh_s1(0xBF666666, 6),
            0x0000182A,  # MVK.S2 48, B0
            # 72..83: dnf_clamp_loop (48-sample [-0.9f, +0.9f] in-place limiter) + B.S2 B3
            0x03900264,  # LDW.D1T1 *A4, A7
            0x0003E05A,  # ADD.L2 -1, B0, B0
            0x00004000,  # NOP 3
            0x0094EE60,  # CMPGTSP.S1 A7, A5, A1
            0x0118EEA0,  # CMPLTSP.S1 A7, A6, A2
            0x82900274,  # [A1] STW.D1T1 A5, *A4
            0xA3100274,  # [A2] STW.D1T1 A6, *A4
            b_s2(
                CAVE_BASE + 0x13C, dnf_clamp_loop, pred=0x2
            ),  # [B0] B.S2 dnf_clamp_loop
            0x02108940,  # ADD.D1 A4, 4, A4
            0x00006000,  # NOP 4
            0x000C0362,  # B.S2 B3
            0x00008000,  # NOP 5
            # 84..87: .align 32 NOP padding
            0x00000000,
            0x00000000,
            0x00000000,
            0x00000000,
        ]
        self.assertEqual(list(words), expected)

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
                c674x.assemble_c674x("CALLP.S2 0x1183e0e8, B3 ||", 0x1180928C).data,
            )[0],
            0x11809294: struct.unpack(
                "<I",
                c674x.assemble_c674x("CALLP.S2 0x1183e0b0, B3 ||", 0x11809294).data,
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
        self.assertEqual(all_in_place[0x1180928C], 0x1069CD13)
        self.assertEqual(all_in_place[0x1180928C] & 1, 1)
        self.assertEqual(all_in_place[0x11809294], 0x1069C613)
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
        self.assertEqual(verified, 88)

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
                    "sections": [{"address": "0x1183e120", "hex": "00" * 32}],
                    "regions": [],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "overlaps"):
            c674x.compose_dsp_dat(stock, [synth_doc, clash_cave])


if __name__ == "__main__":
    unittest.main()
