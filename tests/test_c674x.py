"""Offline unit tests for tools/c674x.py and [target.dsp] build/audit support."""

from __future__ import annotations

import hashlib
import struct
import tempfile
import unittest
from pathlib import Path

from tools import c674x
from tools import patchbuild as pb


def _synthetic_stock_dat() -> bytes:
    """Create a minimal valid synthetic C674x `.dat` (zero vendor bytes)."""
    entry = 0x11802000
    sec0 = struct.pack("<8I", *[0x00000000] * 8)  # 32 B @ 0x11802000
    sec1 = struct.pack("<16I", *[0x00000000] * 16)  # 64 B @ 0x11810000
    return c674x.serialize_dsp_dat(
        entry,
        [(0x11802000, sec0), (0x11810000, sec1)],
    )


def _make_legacy_dat_patch(
    stock_dat: bytes,
    edit_l2_addr: int,
    edit_bytes: bytes,
    new_sec_addr: int,
    new_sec_data: bytes,
) -> dict:
    """Synthesize a legacy `"format": "dat"` patch (like ft891_scope) from a synthetic stock .dat."""
    table = c674x.parse_dsp_dat(stock_dat)
    target_sec = next(s for s in table.sections if s.address <= edit_l2_addr < s.end)
    edit_file_off = target_sec.file_offset + (edit_l2_addr - target_sec.address)

    # Compose the expected patched .dat using serialize_dsp_dat
    patched_secs = []
    for s in table.sections:
        buf = bytearray(s.data)
        if s.address == target_sec.address:
            rel = edit_l2_addr - s.address
            buf[rel : rel + len(edit_bytes)] = edit_bytes
        patched_secs.append((s.address, bytes(buf)))
    patched_secs.append((new_sec_addr, new_sec_data))
    patched_dat = c674x.serialize_dsp_dat(table.entry_point, patched_secs)

    # Express as legacy file-offset regions (header + edit + terminator overwrite + append)
    term_off = len(stock_dat) - 4
    return {
        "id": "synthetic_legacy",
        "name": "Synthetic Legacy DSP Patch",
        "version": "1.0",
        "note": "Unit test fixture.",
        "targets": {
            "dsp": {
                "base_name": "SYNTH.dat",
                "base_size": len(stock_dat),
                "base_sha256": hashlib.sha256(stock_dat).hexdigest(),
                "result_sha256": hashlib.sha256(patched_dat).hexdigest(),
                "format": "dat",
                "result_size": len(patched_dat),
                "regions": [
                    {
                        "offset": "0x0",
                        "hex": patched_dat[0:8].hex(),
                        "expect": stock_dat[0:8].hex(),
                    },
                    {
                        "offset": hex(edit_file_off),
                        "hex": edit_bytes.hex(),
                        "expect": stock_dat[
                            edit_file_off : edit_file_off + len(edit_bytes)
                        ].hex(),
                    },
                    {
                        "offset": hex(term_off),
                        "hex": patched_dat[term_off : term_off + 4].hex(),
                        "expect": stock_dat[term_off : term_off + 4].hex(),
                    },
                    {
                        "offset": hex(len(stock_dat)),
                        "hex": patched_dat[len(stock_dat) :].hex(),
                    },
                ],
            }
        },
    }


class C674xAssemblerTests(unittest.TestCase):
    def _word(self, asm: str, base: int = 0x1183E000, symbols=None) -> int:
        obj = c674x.assemble_c674x(asm, base, symbols=symbols)
        self.assertEqual(len(obj.data), 4)
        return struct.unpack("<I", obj.data)[0]

    def test_known_good_instruction_encodings(self) -> None:
        # NOP / NOP n / IDLE
        self.assertEqual(self._word("NOP"), 0x00000000)
        self.assertEqual(self._word("NOP 1"), 0x00000000)
        self.assertEqual(self._word("NOP 2"), 0x00002000)
        self.assertEqual(self._word("NOP 5"), 0x00008000)
        self.assertEqual(self._word("IDLE"), 0x0001E000)

        # MVK / MVKL / MVKH (.S, .L, .D)
        self.assertEqual(self._word("MVK.S1 10000, A1 ||"), 0x00938829)
        self.assertEqual(self._word("MVK.S1 51, A1 ||"), 0x008019A9)
        self.assertEqual(self._word("MVKL.S1 0x1183fe13, A0"), 0x007F09A8)
        self.assertEqual(self._word("MVKH.S1 0x1183fe13, A0"), 0x0008C1E8)
        self.assertEqual(self._word("MVK.L1 0, A0"), 0x0000A358)
        self.assertEqual(self._word("[B0] MVK.L2 7, B0"), 0x201CA35A)
        self.assertEqual(self._word("MVK.L2 7, B0"), 0x001CA35A)
        self.assertEqual(self._word("MVK.D1 3, A2"), 0x01006040)

        # Memory loads & stores (LDHU, LDW, LDBU, STW, STB)
        self.assertEqual(self._word("STW.D1T1 A0, *A10"), 0x00280274)
        self.assertEqual(self._word("LDW.D1T1 *A1, A2"), 0x01040264)
        self.assertEqual(self._word("LDHU.D1T1 *A1, A0"), 0x00040204)
        self.assertEqual(self._word("LDBU.D1T1 *+A1[3], A4"), 0x02046214)
        self.assertEqual(self._word("STB.D2T2 B5, *+B2[1]"), 0x028822B6)

        # ALU (OR, ADD, SUB, CMPEQ, ZERO)
        self.assertEqual(self._word("OR.L1 A2, A3, A2"), 0x010C4FF8)
        self.assertEqual(self._word("OR.S1 1, A2, A3"), 0x018826A0)
        self.assertEqual(self._word("ADD.L1 A1, A2, A3"), 0x01882078)
        self.assertEqual(self._word("ADD.L1 5, A2, A3"), 0x0188A058)
        self.assertEqual(self._word("SUB.L1 A2, A2, A2"), 0x010840F8)
        self.assertEqual(self._word("ZERO.L1 A2"), 0x010840F8)
        self.assertEqual(self._word("CMPEQ.L1 0, A1, A0"), 0x00040A58)
        self.assertEqual(self._word("CMPEQ.L2 B1, B2, B0"), 0x00082A7A)

        # Branches & CALLP (relative to 32-byte fetch-packet base!)
        # 0x11815170 -> FP 0x11815160; target 0x11815160 -> disp 0
        self.assertEqual(self._word("B.S1 0x11815160", base=0x11815170), 0x00000010)
        # 0x11815170 -> FP 0x11815160; target 0x1183E000 -> disp 0xa3a8
        self.assertEqual(self._word("B.S1 0x1183E000", base=0x11815170), 0x0051D410)
        # 0x1180eb24 -> FP 0x1180eb20; target 0x1183f000 -> disp 0xc138
        self.assertEqual(
            self._word("CALLP.S2 0x1183F000, B3 ||", base=0x1180EB24), 0x10609C13
        )
        # 0x11812ed0 -> FP 0x11812ec0; target 0x1180e08c -> disp -0x138d
        self.assertEqual(
            self._word("CALLP.S2 0x1180E08C, B3", base=0x11812ED0), 0x1FF63992
        )
        # Predicated branch [A0] / [!A0]
        self.assertEqual(
            self._word("[A0] B.S1 0x1183E000", base=0x1183E020), 0xCFFFFC10
        )
        self.assertEqual(
            self._word("[!A0] B.S1 0x1183E040", base=0x1183E014), 0xD0000810
        )
        # BNOP disp12 + count (non-compact packet: word displacement from FP)
        self.assertEqual(
            self._word("BNOP.S1 0x1183E020, 5", base=0x1183E004), 0x0008A120
        )
        # Register branch B.S2 B3 and BNOP.S2 B3, 5
        self.assertEqual(self._word("B.S2 B3"), 0x000C0362)
        self.assertEqual(self._word("BNOP.S2 B3, 5"), 0x008CA362)

    def test_parallel_align_word_and_labels(self) -> None:
        src = """
        start:
            MVKL.S1 0x11825c9c, A1
        ||  ZERO.L2 B0
            MVKH.S1 0x11825c9c, A1
            B.S1 start
            NOP 5
            .align 32
        data_tbl:
            .word 0x12345678, start
        """
        obj = c674x.assemble_c674x(src, 0x1183E000)
        self.assertEqual(obj.symbols["start"], 0x1183E000)
        self.assertEqual(obj.symbols["data_tbl"], 0x1183E020)
        self.assertEqual(len(obj.data), 40)
        words = struct.unpack("<10I", obj.data)
        self.assertEqual(words[0] & 1, 1)  # parallel bit set by leading ||
        self.assertEqual(words[1] & 1, 0)
        self.assertEqual(words[8], 0x12345678)
        self.assertEqual(words[9], 0x1183E000)

    def test_encode_dsp_hook_and_range_checks(self) -> None:
        b_bytes = c674x.encode_dsp_hook(0x11815170, "b", 0x1183E000)
        self.assertEqual(b_bytes, struct.pack("<I", 0x0051D410))
        c_bytes = c674x.encode_dsp_hook(0x1180EB24, "callp", 0x1183F000, parallel=True)
        self.assertEqual(c_bytes, struct.pack("<I", 0x10609C13))
        with self.assertRaisesRegex(ValueError, "4-byte aligned"):
            c674x.encode_dsp_hook(0x11815172, "b", 0x1183E000)
        with self.assertRaisesRegex(ValueError, "reserved low L2"):
            c674x.encode_dsp_hook(0x11801FFC, "b", 0x1183E000)
        with self.assertRaisesRegex(ValueError, "reserved low L2"):
            c674x.encode_dsp_hook(0x11815170, "b", 0x11801000)
        with self.assertRaisesRegex(ValueError, "L2 RAM"):
            c674x.encode_dsp_hook(0x11815170, "b", 0x1283E000)
        with self.assertRaisesRegex(ValueError, "unsupported DSP hook"):
            c674x.encode_dsp_hook(0x11815170, "jmp", 0x1183E000)


class DspDatCompositionTests(unittest.TestCase):
    def test_dat_round_trip_and_validation(self) -> None:
        stock = _synthetic_stock_dat()
        table = c674x.parse_dsp_dat(stock)
        self.assertEqual(table.file_length, len(stock))
        self.assertEqual(table.entry_point, 0x11802000)
        self.assertEqual(len(table.sections), 2)

        # Bad checksum rejected
        bad_csum = bytearray(stock)
        bad_csum[4] ^= 0x01
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            c674x.parse_dsp_dat(bytes(bad_csum))

        # Bad length rejected
        with self.assertRaisesRegex(ValueError, "does not match file size"):
            c674x.parse_dsp_dat(stock + b"\x00\x00\x00\x00")

    def test_legacy_dat_lift_and_dat_l2_stacking_both_orders(self) -> None:
        stock = _synthetic_stock_dat()
        legacy = _make_legacy_dat_patch(
            stock,
            edit_l2_addr=0x11810004,
            edit_bytes=struct.pack("<I", 0x10609C13),
            new_sec_addr=0x1183F000,
            new_sec_data=struct.pack("<4I", 0x00000000, 0x00002000, 0x0001E000, 0),
        )
        # Solo legacy lift must reproduce original result_sha256 byte-for-byte
        solo_legacy = c674x.compose_dsp_dat(stock, [legacy])
        self.assertEqual(
            hashlib.sha256(solo_legacy).hexdigest(),
            legacy["targets"]["dsp"]["result_sha256"],
        )

        dat_l2 = {
            "id": "synthetic-l2",
            "targets": {
                "dsp": {
                    "base_name": "SYNTH.dat",
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [
                        {
                            "address": "0x1183e000",
                            "hex": struct.pack("<4I", 0x0001E000, 0, 0, 0).hex(),
                        }
                    ],
                    "regions": [
                        {
                            "offset": "0x11810010",
                            "hex": struct.pack("<I", 0x0051D410).hex(),
                            "expect": "00000000",
                        }
                    ],
                }
            },
        }

        ab = c674x.compose_dsp_dat(stock, [legacy, dat_l2])
        ba = c674x.compose_dsp_dat(stock, [dat_l2, legacy])
        self.assertEqual(len(ab), len(ba))
        _, l2_ab = c674x.decode_dsp_l2_image(ab)
        _, l2_ba = c674x.decode_dsp_l2_image(ba)
        self.assertEqual(l2_ab, l2_ba)

    def test_overlap_and_two_sector_ceiling_rejection(self) -> None:
        stock = _synthetic_stock_dat()
        p1 = {
            "id": "p1",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [{"address": "0x1183e000", "hex": "00" * 16}],
                    "regions": [{"offset": "0x11810000", "hex": "11223344"}],
                }
            },
        }
        p2_edit_clash = {
            "id": "p2",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [],
                    "regions": [{"offset": "0x11810000", "hex": "55667788"}],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "L2 byte collision"):
            c674x.compose_dsp_dat(stock, [p1, p2_edit_clash])

        p2_sec_clash = {
            "id": "p2",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [{"address": "0x1183e008", "hex": "00" * 16}],
                    "regions": [],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "overlaps"):
            c674x.compose_dsp_dat(stock, [p1, p2_sec_clash])

        with self.assertRaisesRegex(ValueError, "2-sector NOR"):
            c674x.compose_dsp_dat(stock, [p1], max_bytes=len(stock) + 8)

        # Reserved low L2 [0x11800000, 0x11802000) must be rejected for sections and edits
        stock_with_low = c674x.serialize_dsp_dat(
            0x11802000,
            [
                (0x11800000, bytes(32)),
                (0x11802000, bytes(32)),
                (0x11810000, bytes(64)),
            ],
        )
        p_low_edit = {
            "id": "p-low-edit",
            "targets": {
                "dsp": {
                    "base_size": len(stock_with_low),
                    "base_sha256": hashlib.sha256(stock_with_low).hexdigest(),
                    "format": "dat-l2",
                    "sections": [],
                    "regions": [{"offset": "0x11800000", "hex": "11223344"}],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "reserved low L2"):
            c674x.compose_dsp_dat(stock_with_low, [p_low_edit])

        p_low_sec = {
            "id": "p-low-sec",
            "targets": {
                "dsp": {
                    "base_size": len(stock),
                    "base_sha256": hashlib.sha256(stock).hexdigest(),
                    "format": "dat-l2",
                    "sections": [{"address": "0x11801fe0", "hex": "00" * 32}],
                    "regions": [],
                }
            },
        }
        with self.assertRaisesRegex(ValueError, "reserved low L2"):
            c674x.compose_dsp_dat(stock, [p_low_sec])


class DspSpecAndAuditTests(unittest.TestCase):
    def _write_dsp_spec(
        self,
        root: Path,
        asm: str,
        *,
        extra_target: str = "",
        guard_lines: str | None = None,
        size: int | None = None,
    ) -> Path:
        pdir = root / "demo-dsp"
        pdir.mkdir(exist_ok=True)
        (pdir / "dsp_entry.s").write_text(asm, encoding="utf-8")
        if guard_lines is None:
            guard_lines = (
                'hardware_codec = "CS4270"\n'
                'compatible_dsp_versions = ["02-05"]\n'
                'incompatible_dsp_versions = ["02-06", "02-08"]\n'
            )
        size_line = f"size = {size}\n" if size is not None else ""
        spec = pdir / "patch.toml"
        spec.write_text(
            f"""name = "Demo DSP"
version = "0.1.0"
note = "Unit test DSP spec."

[testing]
status = "cpu"

[target.dsp]
release = "02-05"
{guard_lines}
[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
{size_line}
[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
{extra_target}
""",
            encoding="utf-8",
        )
        return spec

    def test_mandatory_hardware_guard_enforced_in_read_spec(self) -> None:
        good_asm = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            spec = pb.read_spec(self._write_dsp_spec(root, good_asm))
            dsp = spec.targets["dsp"]
            self.assertEqual(dsp.image_format, "dat-l2")
            self.assertEqual(dsp.hardware_guard.codec, "CS4270")
            self.assertEqual(dsp.hardware_guard.compatible_versions, ("02-05",))
            self.assertEqual(
                dsp.hardware_guard.incompatible_versions, ("02-06", "02-08")
            )

            # Missing any mandatory hardware_guard field must fail read_spec()
            bad_guards = [
                (
                    'compatible_dsp_versions = ["02-05"]\nincompatible_dsp_versions = ["02-06"]\n',
                    "hardware_codec",
                ),
                (
                    'hardware_codec = "CS4270"\nincompatible_dsp_versions = ["02-06"]\n',
                    "compatible_dsp_versions",
                ),
                (
                    'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-05"]\n',
                    "incompatible_dsp_versions",
                ),
                (
                    'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-06"]\nincompatible_dsp_versions = ["02-08"]\n',
                    "must include release",
                ),
                (
                    'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-05"]\nincompatible_dsp_versions = ["02-05", "02-08"]\n',
                    "both compatible and incompatible",
                ),
            ]
            for guard_block, pattern in bad_guards:
                with self.assertRaisesRegex(ValueError, pattern):
                    pb.read_spec(
                        self._write_dsp_spec(root, good_asm, guard_lines=guard_block)
                    )

    def test_audit_dsp_target_catches_hazards(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            # Valid code passes
            good = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n"
            spec = pb.read_spec(self._write_dsp_spec(root, good, size=32))
            count = c674x.audit_dsp_target(spec.targets["dsp"], spec.root)
            self.assertEqual(count, 8)

            # Missing 5 delay slots after B
            bad_delay = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 3\n"
            spec = pb.read_spec(self._write_dsp_spec(root, bad_delay))
            with self.assertRaisesRegex(ValueError, "delay-slot"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # BNOP with count < 5 must validate remaining delay slots
            bad_bnop_data = "dsp_entry:\n  BNOP.S1 dsp_entry, 0\n  .word 0xdeadbeef\n"
            spec = pb.read_spec(self._write_dsp_spec(root, bad_bnop_data))
            with self.assertRaisesRegex(ValueError, "BNOP delay slot reaches .word"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            bad_bnop_reg_short = "dsp_entry:\n  BNOP.S2 B3, 2\n  NOP 2\n"
            spec = pb.read_spec(self._write_dsp_spec(root, bad_bnop_reg_short))
            with self.assertRaisesRegex(ValueError, "BNOP has only 4/5 delay-slot"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            good_bnop_split = "dsp_entry:\n  BNOP.S1 dsp_entry, 3\n  NOP 2\n"
            spec = pb.read_spec(self._write_dsp_spec(root, good_bnop_split))
            c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            good_bnop_full = "dsp_entry:\n  BNOP.S2 B3, 5\n"
            spec = pb.read_spec(self._write_dsp_spec(root, good_bnop_full))
            c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # IDLE inside B delay slots
            bad_idle = "dsp_entry:\n  B.S1 dsp_entry\n  IDLE\n  NOP 5\n"
            spec = pb.read_spec(self._write_dsp_spec(root, bad_idle))
            with self.assertRaisesRegex(ValueError, "IDLE.*inside B's 5 delay slots"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Word 7 with 0xE top nibble (compact FP header hazard)
            bad_fp = (
                "dsp_entry:\n"
                "  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n"
                "  .word 0xE0000000\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_fp))
            with self.assertRaisesRegex(ValueError, "word 7 has top nibble 0xE"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # EMIFA NOR flash address construction rejected
            bad_emifa = (
                "dsp_entry:\n"
                "  MVKL.S1 0x60000000, A1\n"
                "  MVKH.S1 0x60000000, A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_emifa))
            with self.assertRaisesRegex(ValueError, "EMIFA NOR flash"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Direct calls and indirect references to DVS NOR writers rejected
            for writer in sorted(c674x.DSP_DVS_NOR_WRITERS):
                bad_call = (
                    "dsp_entry:\n"
                    f"  CALLP.S2 {writer:#x}, B3\n"
                    "  B.S1 dsp_entry\n"
                    "  NOP 5\n"
                )
                spec = pb.read_spec(
                    self._write_dsp_spec(
                        root,
                        bad_call,
                        extra_target=f"\n[target.dsp.symbols]\ndvs_fn = {writer:#x}\n",
                    )
                )
                with self.assertRaisesRegex(ValueError, "DVS NOR writer"):
                    c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            bad_indirect_writer = (
                "dsp_entry:\n"
                "  MVKL.S2 0x1180ac34, B4\n"
                "  MVKH.S2 0x1180ac34, B4\n"
                "  B.S2 B4\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_indirect_writer))
            with self.assertRaisesRegex(ValueError, "DVS NOR writer"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Computed register branch destination targeting DVS NOR writer (0x1180ac30 + 4 = 0x1180ac34)
            bad_computed_writer = (
                "dsp_entry:\n"
                "  MVKL.S2 0x1180ac30, B4\n"
                "  MVKH.S2 0x1180ac30, B4\n"
                "  ADD.D2 B4, 4, B4\n"
                "  BNOP.S2 B4, 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_computed_writer))
            with self.assertRaisesRegex(ValueError, "DVS NOR writer.*0x1180ac34"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Reading dsp_dvs_state (0x11833300..0x11833327) is allowed, but writing it is rejected
            good_dvs_read = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833310, A1\n"
                "  MVKH.S1 0x11833310, A1\n"
                "  LDHU.D1T1 *A1, A0\n"
                "  NOP 4\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, good_dvs_read))
            c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            bad_dvs_write = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833310, A1\n"
                "  MVKH.S1 0x11833310, A1\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_write))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            bad_dvs_offset_write = (
                "dsp_entry:\n"
                "  MVKL.S1 0x118332fc, A1\n"
                "  MVKH.S1 0x118332fc, A1\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *+A1[1]\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_offset_write))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # SUB.D immediate into dsp_dvs_state (0x11833328 - 4 = 0x11833324) must be rejected
            bad_dvs_sub_d_write = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833328, A1\n"
                "  MVKH.S1 0x11833328, A1\n"
                "  SUB.D1 A1, 4, A1\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_sub_d_write))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833324"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Arithmetic between MVKL and MVKH must preserve the modified low half
            bad_dvs_mvkl_add_mvkh_write = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  ADD.D1 A1, 4, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_mvkl_add_mvkh_write))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833304"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Predicated register clear must preserve non-executed forbidden address path
            bad_dvs_predicated_clear = (
                "dsp_entry:\n"
                "  ZERO.L2 B0\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  [B0] ZERO.L1 A1\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_predicated_clear))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Store in parallel with register clobber reads pre-packet base address
            bad_dvs_parallel_clear = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  ZERO.L1 A2\n"
                "  ZERO.L1 A1\n"
                "|| STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_parallel_clear))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Branch skipping register clear preserves forbidden address at target
            bad_dvs_branch_skip_clear = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  ZERO.L1 A2\n"
                "  B.S1 store\n"
                "  NOP 5\n"
                "  ZERO.L1 A1\n"
                "store:\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_branch_skip_clear))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Delay-slot arithmetic before branch completes updates target address
            bad_dvs_delay_slot_add = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  ZERO.L1 A2\n"
                "  B.S1 store\n"
                "  ADD.D1 A1, 4, A1\n"
                "  NOP 4\n"
                "  ZERO.L1 A1\n"
                "store:\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_delay_slot_add))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833304"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Register branch (BNOP.S2 B4, 5) to tracked label propagates forbidden address
            bad_dvs_reg_branch = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  MVKL.S2 store, B4\n"
                "  MVKH.S2 store, B4\n"
                "  ZERO.L1 A2\n"
                "  BNOP.S2 B4, 5\n"
                "  ZERO.L1 A1\n"
                "store:\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_reg_branch))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Register branch into .word data inside cave must be rejected
            bad_reg_branch_to_word = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  MVKL.S2 payload, B4\n"
                "  MVKH.S2 payload, B4\n"
                "  BNOP.S2 B4, 5\n"
                "payload:\n"
                "  .word 0x01040274\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_reg_branch_to_word))
            with self.assertRaisesRegex(ValueError, "non-instruction or undeclared"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Fall-through directly into .word data inside cave must be rejected
            bad_fallthrough_to_word = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  .word 0x01040274\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_fallthrough_to_word))
            with self.assertRaisesRegex(ValueError, "non-instruction or undeclared"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Overwriting load destination inside 4 load delay slots must be rejected
            bad_load_overwrite_delay = (
                "dsp_entry:\n"
                "  LDW.D1T1 *A4, A1\n"
                "  ZERO.L1 A1\n"
                "  NOP 4\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_load_overwrite_delay))
            with self.assertRaisesRegex(
                ValueError,
                "overwrites load destination A1 inside LDW's 4 load delay slots",
            ):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Reading load destination inside 4 load delay slots must be rejected
            bad_load_read_delay = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11825c9c, A1\n"
                "  MVKH.S1 0x11825c9c, A1\n"
                "  LDHU.D1T1 *A1, A0\n"
                "  NOP 2\n"
                "  [A0] B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_load_read_delay))
            with self.assertRaisesRegex(ValueError, "4 load delay slots"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Register-to-register copy (OR.L1 A1, A1, A3) propagates forbidden address
            bad_dvs_reg_copy = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  OR.L1 A1, A1, A3\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A3\n"
                "  B.S1 dsp_entry\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_reg_copy))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Saturated pointer-increment loop (>64 values) fails closed conservatively
            bad_dvs_saturated_loop = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833100, A1\n"
                "  MVKH.S1 0x11833100, A1\n"
                "  ZERO.L1 A2\n"
                "loop:\n"
                "  STW.D1T1 A2, *A1\n"
                "  ADD.D1 A1, 4, A1\n"
                "  B.S1 loop\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_dvs_saturated_loop))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Label inside parallel execute packet using trailing '||' syntax rejected
            bad_trailing_parallel_label = (
                "dsp_entry:\n"
                "  ZERO.L1 A1 ||\n"
                "inside: ZERO.L2 B1\n"
                "  B.S1 inside\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_trailing_parallel_label))
            with self.assertRaisesRegex(ValueError, "inside a parallel execute packet"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Numeric branch targeting mid-packet companion rejected
            bad_mid_packet_branch = (
                "dsp_entry:\n"
                "  ZERO.L1 A1 ||\n"
                "  ZERO.L2 B1\n"
                "  B.S1 0x1183e004\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_mid_packet_branch))
            with self.assertRaisesRegex(ValueError, "not an instruction boundary"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # In-place bytes edit in reserved low L2 [0x11800000, 0x11802000) rejected
            spec = pb.read_spec(
                self._write_dsp_spec(
                    root,
                    good,
                    size=32,
                    extra_target='\n[[target.dsp.bytes]]\naddress = 0x11801000\nhex = "00000000"\n',
                )
            )
            with self.assertRaisesRegex(ValueError, "reserved low L2"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # 2-sector NOR budget overflow when stacked with ft891_scope
            spec = pb.read_spec(self._write_dsp_spec(root, good, size=32))
            with self.assertRaisesRegex(ValueError, "2-sector NOR"):
                c674x.audit_dsp_target(
                    spec.targets["dsp"],
                    spec.root,
                    max_stacked_bytes=c674x.FT891_SCOPE_DAT_SIZE + 16,
                )

            # Scope-conflicting 3,204-byte cave fits solo stock image (127,472 <= 131,072)
            # but exceeds stacked budget with ft891_scope (131,200 > 131,072).
            large_cave_3204 = (
                "dsp_entry:\n  BNOP.S2 B3, 5\n" + "  NOP\n" * 800
            )  # 801 words = 3,204 bytes
            spec = pb.read_spec(self._write_dsp_spec(root, large_cave_3204, size=3204))
            with self.assertRaisesRegex(ValueError, "stacked with ft891_scope"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)
            c674x.audit_dsp_target(
                spec.targets["dsp"], spec.root, conflicts_with_scope=True
            )
            with self.assertRaisesRegex(ValueError, "solo DSP image"):
                c674x.audit_dsp_target(
                    spec.targets["dsp"],
                    spec.root,
                    conflicts_with_scope=True,
                    max_stacked_bytes=c674x.STOCK_DSP_DAT_SIZE + 3204,
                )

            # Clobbering B3 via load strips return provenance and is rejected
            bad_clobbered_b3_load = (
                "dsp_entry:\n"
                "  MVKL.S1 target_word, A4\n"
                "  MVKH.S1 target_word, A4\n"
                "  LDW.D1T2 *A4, B3\n"
                "  NOP 4\n"
                "  BNOP.S2 B3, 5\n"
                "target_word:\n"
                "  .word 0x1180ac34\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_clobbered_b3_load))
            with self.assertRaisesRegex(
                ValueError, "indirect register branch uses unprovable/dynamic target"
            ):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Arithmetic on incoming B3 strips return provenance and is rejected
            bad_modified_b3_add = "dsp_entry:\n  ADD.D2 B3, 4, B3\n  BNOP.S2 B3, 5\n"
            spec = pb.read_spec(self._write_dsp_spec(root, bad_modified_b3_add))
            with self.assertRaisesRegex(
                ValueError, "indirect register branch uses unprovable/dynamic target"
            ):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Saving unmodified B3 via identity OR 0 across CALLP and returning passes
            good_saved_b3 = (
                "dsp_entry:\n"
                "  OR.L2 0, B3, B10\n"
                "  CALLP.S2 helper, B3\n"
                "  OR.L2 0, B10, B3\n"
                "  BNOP.S2 B3, 5\n"
                "helper:\n"
                "  BNOP.S2 B3, 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, good_saved_b3))
            c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

    def test_clean_room_dat_l2_document_emission_without_binutils(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            asm = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n"
            spec_path = self._write_dsp_spec(root, asm, size=32)
            out_path = root / "dsp.patch.json"
            pb.build_patch(spec_path, out_path)
            doc = __import__("json").loads(out_path.read_text(encoding="utf-8"))
            dsp = doc["targets"]["dsp"]
            self.assertEqual(dsp["format"], "dat-l2")
            self.assertEqual(dsp["dsp_release"], "02-05")
            self.assertEqual(
                dsp["hardware_guard"],
                {
                    "codec": "CS4270",
                    "compatible_versions": ["02-05"],
                    "incompatible_versions": ["02-06", "02-08"],
                },
            )
            self.assertEqual(len(dsp["sections"]), 1)
            self.assertEqual(dsp["sections"][0]["address"], "0x1183e000")
            self.assertEqual(len(dsp["regions"]), 1)
            self.assertEqual(dsp["regions"][0]["offset"], "0x11815170")
            self.assertNotIn("expect", dsp["regions"][0])
            self.assertEqual(len(doc["allocations"]["dsp_l2_cave"]), 1)
            self.assertEqual(doc["allocations"]["dsp_l2_ram"], [])

    def test_verify_dsp_patch_composition_supports_mixed_target_spec(self) -> None:
        from unittest.mock import patch

        from tools import acceptance

        stock_dat = c674x.serialize_dsp_dat(
            0x11802000,
            [(0x11802000, bytes(32)), (0x11815160, bytes(32))],
        )
        profile = {
            "component": [
                {
                    "board": "MAIN",
                    "version": "01-10",
                    "name": "AH065_M_V0110.SFL",
                    "bytes": 16,
                    "sha256": "0" * 64,
                    "decoded_bytes": 0x60000,
                    "decoded_sha256": "0" * 64,
                },
                {
                    "board": "DSP",
                    "version": "02-05",
                    "name": "AH065_V0205.dat",
                    "bytes": len(stock_dat),
                    "sha256": hashlib.sha256(stock_dat).hexdigest(),
                    "image_base": 0x11800000,
                    "decoded_bytes": 0x40000,
                },
            ]
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pdir = root / "patches" / "mixed-dsp"
            pdir.mkdir(parents=True)
            (pdir / "dsp_entry.s").write_text(
                "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            (pdir / "patch.toml").write_text(
                """name = "Mixed MAIN+DSP"
version = "0.1.0"
note = "Unit test mixed target."

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "01"

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
""",
                encoding="utf-8",
            )
            real_read_spec = pb.read_spec
            with (
                patch.object(acceptance, "ROOT", root),
                patch.object(
                    acceptance,
                    "read_spec",
                    side_effect=lambda path: real_read_spec(path, profile=profile),
                ),
            ):
                summary = acceptance.verify_dsp_patch_composition(
                    "mixed-dsp", stock_dat
                )
            self.assertEqual(summary["patch"], "mixed-dsp")
            self.assertEqual(summary["solo_sections"], 3)
            self.assertFalse(summary["conflicts_with_scope"])

            # A DSP patch declaring conflicts = ["scope"] skips scope composition
            # even when it hooks the same L2 address as ft891_scope.
            scope_patch = root / "ft891_scope.patch.json"
            scope_patch.write_text(
                __import__("json").dumps(
                    {
                        "name": "ft891_scope",
                        "targets": {
                            "dsp": {
                                "format": "dat-l2",
                                "regions": [
                                    {"offset": "0x11815170", "data": "ffffffff"}
                                ],
                                "sections": [],
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            (pdir / "patch.toml").write_text(
                (pdir / "patch.toml")
                .read_text(encoding="utf-8")
                .replace(
                    'note = "Unit test mixed target."',
                    'note = "Unit test mixed target."\nconflicts = ["scope"]',
                ),
                encoding="utf-8",
            )
            with (
                patch.object(acceptance, "ROOT", root),
                patch.object(
                    acceptance,
                    "read_spec",
                    side_effect=lambda path: real_read_spec(path, profile=profile),
                ),
            ):
                solo_only = acceptance.verify_dsp_patch_composition(
                    "mixed-dsp", stock_dat, scope_patch_path=scope_patch
                )
            self.assertTrue(solo_only["conflicts_with_scope"])
            self.assertNotIn("stacked_l2_sha256", solo_only)

    def test_multi_place_dsp_target_resolves_cross_cave_symbols(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "multi-cave"
            root.mkdir()
            (root / "entry.s").write_text(
                "dsp_entry:\n  B.S1 helper_fn\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            (root / "helper.s").write_text(
                "helper_fn:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "Multi Cave DSP"
version = "0.1.0"
note = "Cross-cave branch test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"
size = 32

[[target.dsp.place]]
address = 0x1183e100
sources = ["helper.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
""",
                encoding="utf-8",
            )
            spec = pb.read_spec(spec_path)
            count = c674x.audit_dsp_target(spec.targets["dsp"], spec.root)
            self.assertEqual(count, 16)

            # Cross-cave CFG propagation catches dsp_dvs_state write in cave B from cave A pointer
            (root / "entry.s").write_text(
                "dsp_entry:\n"
                "  MVKL.S1 0x11833300, A1\n"
                "  MVKH.S1 0x11833300, A1\n"
                "  B.S1 helper_fn\n"
                "  NOP 5\n"
                "  .align 32\n",
                encoding="utf-8",
            )
            (root / "helper.s").write_text(
                "helper_fn:\n"
                "  ZERO.L1 A2\n"
                "  STW.D1T1 A2, *A1\n"
                "  BNOP.S2 B3, 5\n"
                "  .align 32\n",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Contiguous adjacent places propagate fall-through register state across objects
            (root / "entry.s").write_text(
                "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n",
                encoding="utf-8",
            )
            (root / "helper.s").write_text(
                "helper_fn:\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  BNOP.S2 B3, 5\n",
                encoding="utf-8",
            )
            spec_path.write_text(
                """name = "Adjacent Cave DSP"
version = "0.1.0"
note = "Contiguous fall-through test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"
size = 8

[[target.dsp.place]]
address = 0x1183e008
sources = ["helper.s"]
over = "erased"
size = 12

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
""",
                encoding="utf-8",
            )
            adj_spec = pb.read_spec(spec_path)
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833300"):
                c674x.audit_dsp_target(adj_spec.targets["dsp"], adj_spec.root)

    def test_dsp_hook_preserves_parallel_bit_and_rejects_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "parallel-hook"
            root.mkdir()
            (root / "dsp_entry.s").write_text(
                "dsp_entry:\n  BNOP.S2 B3, 5\n  .align 32\n", encoding="utf-8"
            )

            def write_spec(hook_extra: str) -> Path:
                spec_path = root / "patch.toml"
                spec_path.write_text(
                    f"""name = "Parallel Hook DSP"
version = "0.1.0"
note = "Parallel hook test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x1180eb24
insn = "callp"
symbol = "dsp_entry"
{hook_extra}
""",
                    encoding="utf-8",
                )
                return spec_path

            # Derives parallel=True from expect word's bit 0 (0x01 in little-endian byte 0)
            spec_expect = pb.read_spec(write_spec('expect = "01000000"\n'))
            regions, _, _ = c674x.link_dsp_target(spec_expect.targets["dsp"], root)
            self.assertEqual(regions[1].data[0] & 1, 1)

            # Explicit parallel=true sets bit 0 even without expect
            spec_explicit = pb.read_spec(write_spec("parallel = true\n"))
            regions, _, _ = c674x.link_dsp_target(spec_explicit.targets["dsp"], root)
            self.assertEqual(regions[1].data[0] & 1, 1)

            # Explicit parallel=false conflicting with expect parallel bit fails loudly
            with self.assertRaisesRegex(ValueError, "conflicts with expect"):
                pb.read_spec(write_spec('expect = "01000000"\nparallel = false\n'))

            # Stock-image build preserves stock word bit 0 when neither expect nor parallel is set
            stock_dat = c674x.serialize_dsp_dat(
                0x11802000,
                [
                    (0x11802000, bytes(32)),
                    (
                        0x1180EB20,
                        struct.pack("<8I", 0, 0x00000001, 0, 0, 0, 0, 0, 0),
                    ),
                ],
            )
            profile = {
                "component": [
                    {
                        "board": "DSP",
                        "version": "02-05",
                        "name": "AH065_V0205.dat",
                        "bytes": len(stock_dat),
                        "sha256": hashlib.sha256(stock_dat).hexdigest(),
                        "image_base": 0x11800000,
                        "decoded_bytes": 0x40000,
                    }
                ]
            }
            spec_auto = pb.read_spec(write_spec(""), profile=profile)
            regions, _, _ = c674x.link_dsp_target(spec_auto.targets["dsp"], root)
            doc = pb.patch_document(
                spec_auto, {"dsp": regions}, {"dsp": stock_dat}, stackable=True
            )
            hook_hex = doc["targets"]["dsp"]["regions"][0]["hex"]
            self.assertEqual(bytes.fromhex(hook_hex)[0] & 1, 1)

    def test_sth_cmpgtsp_cmpltsp_assembly_and_audit(self) -> None:
        asm = """
entry:
    STH.D1T1   A0, *A1
    STH.D2T2   B2, *+B4[3]
    CMPGTSP.S1 A7, A5, A1
    CMPLTSP.S1 A7, A6, A2
    CMPGTSP.S2X B7, A5, B1
    CMPLTSP.S2 B7, B6, B2
    B.S2       B3
    NOP        5
"""
        obj = c674x.assemble_c674x(asm, 0x1183E000)
        words = struct.unpack(f"<{len(obj.data) // 4}I", obj.data)
        # STH.D1T1 A0, *A1 -> reg=0, base=1, off=0, mode=1, y=0, op=0x54, s=0
        self.assertEqual(words[0], 0x00040254)
        # STH.D2T2 B2, *+B4[3] -> reg=2, base=4, off=3, mode=1, y=1, op=0x54, s=1
        self.assertEqual(
            words[1], (2 << 23) | (4 << 18) | (3 << 13) | (1 << 9) | (1 << 7) | 0x54 | 2
        )
        # CMPGTSP.S1 A7, A5, A1 -> dst=1, s2=5, s1=7, x=0, op=0x0e60, s=0
        self.assertEqual(words[2], 0x0094EE60)
        # CMPLTSP.S1 A7, A6, A2 -> dst=2, s2=6, s1=7, x=0, op=0x0ea0, s=0
        self.assertEqual(words[3], 0x0118EEA0)
        # CMPGTSP.S2X B7, A5, B1 -> dst=1, s2=5, s1=7, x=1, op=0x0e60, s=1
        self.assertEqual(words[4], 0x0094FE62)
        # CMPLTSP.S2 B7, B6, B2 -> dst=2, s2=6, s1=7, x=0, op=0x0ea0, s=1
        self.assertEqual(words[5], 0x0118EEA2)

        # Reject immediate operand and wrong unit on CMPGTSP / CMPLTSP
        with self.assertRaisesRegex(ValueError, "3 register operands"):
            c674x.assemble_c674x("CMPGTSP.S1 1, A5, A1", 0x1183E000)
        with self.assertRaisesRegex(ValueError, "requires .S1 or .S2"):
            c674x.assemble_c674x("CMPLTSP.L1 A7, A6, A2", 0x1183E000)

        # STH writing into dsp_dvs_state (0x11833300..0x11833327) must be caught
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad_sth = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11833310, A1\n"
                "  MVKH.S1 0x11833310, A1\n"
                "  ZERO.L1 A0\n"
                "  STH.D1T1 A0, *A1\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_sth))
            with self.assertRaisesRegex(ValueError, "dsp_dvs_state.*0x11833310"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # CMPGTSP reading a freshly loaded register inside 4 load delay slots must fail
            bad_cmp_hazard = (
                "dsp_entry:\n"
                "  MVKL.S1 0x11832000, A4\n"
                "  MVKH.S1 0x11832000, A4\n"
                "  LDW.D1T1 *A4, A7\n"
                "  NOP 3\n"
                "  CMPGTSP.S1 A7, A5, A1\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(self._write_dsp_spec(root, bad_cmp_hazard))
            with self.assertRaisesRegex(ValueError, "A7.*load delay slots"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

    def test_writable_args_hook_contract_soundness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def write_arg_spec(asm: str, extra_hook: str = "") -> Path:
                (root / "entry.s").write_text(asm, encoding="utf-8")
                spec_path = root / "patch.toml"
                spec_path.write_text(
                    f"""name = "Writable Arg Test"
version = "0.1.0"
note = "Test writable_args audit."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"

[[target.dsp.hook]]
address = 0x1180928c
insn = "callp"
symbol = "dsp_entry"
writable_args = ["A4"]
{extra_hook}
[target.dsp.symbols]
helper = 0x1180d800
""",
                    encoding="utf-8",
                )
                return spec_path

            # Positive-stride loop over declared writable_args = ["A4"] passes
            good_loop = (
                "dsp_entry:\n"
                "  MVK.S2 48, B0\n"
                "  ZERO.L1 A5\n"
                "loop:\n"
                "  STW.D1T1 A5, *A4\n"
                "  ADD.L2 -1, B0, B0\n"
                "  [B0] B.S2 loop\n"
                "  ADD.D1 A4, 4, A4\n"
                "  NOP 4\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(write_arg_spec(good_loop))
            c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Second hook targeting same symbol WITHOUT writable_args fails closed
            spec = pb.read_spec(
                write_arg_spec(
                    good_loop,
                    extra_hook=(
                        "\n[[target.dsp.hook]]\n"
                        "address = 0x11809294\n"
                        'insn = "callp"\n'
                        'symbol = "dsp_entry"\n'
                    ),
                )
            )
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Negative-stride arithmetic on A4 fails closed
            bad_neg_stride = (
                "dsp_entry:\n"
                "  ZERO.L1 A5\n"
                "  ADD.L1 -4, A4, A4\n"
                "  STW.D1T1 A5, *A4\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(write_arg_spec(bad_neg_stride))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Negative pre-offset store *-A4[1] fails closed
            bad_neg_offset = (
                "dsp_entry:\n  ZERO.L1 A5\n  STW.D1T1 A5, *-A4[1]\n  B.S2 B3\n  NOP 5\n"
            )
            spec = pb.read_spec(write_arg_spec(bad_neg_offset))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Register-register addition on A4 fails closed
            bad_reg_add = (
                "dsp_entry:\n"
                "  ZERO.L1 A5\n"
                "  MVK.S1 4, A1\n"
                "  ADD.D1 A4, A1, A4\n"
                "  STW.D1T1 A5, *A4\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(write_arg_spec(bad_reg_add))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Indirect branch through A4 fails closed (buffer ptr is not code/return addr)
            bad_branch_arg = "dsp_entry:\n  B.S2X A4\n  NOP 5\n"
            spec = pb.read_spec(write_arg_spec(bad_branch_arg))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic target"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

            # Store through *A4 after CALLP clobbers caller-saved A4 fails closed
            bad_after_callp = (
                "dsp_entry:\n"
                "  CALLP.S2 helper, B3\n"
                "  ZERO.L1 A5\n"
                "  STW.D1T1 A5, *A4\n"
                "  B.S2 B3\n"
                "  NOP 5\n"
            )
            spec = pb.read_spec(write_arg_spec(bad_after_callp))
            with self.assertRaisesRegex(ValueError, "unprovable/dynamic base address"):
                c674x.audit_dsp_target(spec.targets["dsp"], spec.root)

    def test_new_mnemonics_and_fp4_hazards(self) -> None:
        src = """
        entry:
          LDH.D1T1   *+A4[1], A5
          NOP 4
          AND.L1     15, A5, A6
          AND.S2     B4, B5, B6
          AND.D1     A5, A6, A7
          SHL.S1     A6, 1, A8
          SHRU.S2    B6, 4, B7
          SHR.S1     A5, 2, A9
          CMPLT.L1   0, A5, A1
          CMPGT.L1   A6, A5, A2
          CMPLTU.L2  10, B4, B0
          CMPGTU.L2  B4, B5, B1
          INTSP.L1   A5, A4
          NOP 3
          MPYSP.M1   A4, A6, A7
          NOP 3
          BNOP.S2    B3, 5
        """
        obj = c674x.assemble_c674x(src, 0x1183E200)
        words = [i.word for i in obj.instructions]
        # LDH.D1T1 *+A4[1], A5: dst=5, base=4, off=1, mode=1, s=0, op=0x44
        self.assertEqual(words[0], (5 << 23) | (4 << 18) | (1 << 13) | (1 << 9) | 0x44)
        # AND.L1 15, A5, A6: dst=6, s2=5, scst5=15, op=0x0F58
        self.assertEqual(words[2], (6 << 23) | (5 << 18) | (15 << 13) | 0x0F58)
        # SHL.S1 A6, 1, A8: dst=8, s2=6, ucst5=1, op=0x0CA0
        self.assertEqual(words[5], (8 << 23) | (6 << 18) | (1 << 13) | 0x0CA0)
        # INTSP.L1 A5, A4: dst=4, s2=5, op=0x0958
        self.assertEqual(words[12], (4 << 23) | (5 << 18) | 0x0958)
        # MPYSP.M1 A4, A6, A7: dst=7, s2=6, s1=4, op=0x0E00
        self.assertEqual(words[14], (7 << 23) | (6 << 18) | (4 << 13) | 0x0E00)

        # Missing 3rd delay slot after INTSP must be caught statically
        bad_intsp = "entry:\n  INTSP.L1 A5, A4\n  NOP 2\n  MPYSP.M1 A4, A6, A7\n  NOP 3\n  BNOP.S2 B3, 5\n"
        bad_obj = c674x.assemble_c674x(bad_intsp, 0x1183E200)
        _, _, hazards = c674x._audit_dsp_cfg(bad_obj)
        self.assertTrue(
            any("4-cycle FP delay slots" in h for h in hazards),
            hazards,
        )

    def test_bounded_ring_store_and_readonly_dvs_nor_audit(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "dvs-nor-read"
            root.mkdir()

            def write_spec(asm_text: str, *, allow_reads: bool) -> Path:
                (root / "dsp_entry.s").write_text(asm_text, encoding="utf-8")
                spec_path = root / "patch.toml"
                spec_path.write_text(
                    f"""name = "DVS NOR Read Audit Test"
version = "0.1.0"
note = "Tests bounded ring stores and read-only DVS NOR allowance."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]
allow_dvs_nor_reads = {"true" if allow_reads else "false"}

[[target.dsp.place]]
address = 0x1183e200
sources = ["dsp_entry.s"]
over = "erased"

[[target.dsp.hook]]
address = 0x1180ec70
insn = "callp"
symbol = "dsp_entry"
parallel = true
""",
                    encoding="utf-8",
                )
                return spec_path

            # Bounded masked ring store + read-only LDHU from [0x60180000, 0x60400000) passes when opted in
            good_asm = """
            dsp_entry:
              MVKL.S1 0x11838400, A5
              MVKH.S1 0x11838400, A5
              LDW.D1T1 *A5, A6
              NOP 4
              MVK.S1 0x1FF, A7
              AND.L1 A7, A6, A6
              SHL.S1 A6, 1, A6
              MVKL.S1 0x11838000, A8
              MVKH.S1 0x11838000, A8
              OR.L1 A8, A6, A8
              STH.D1T1 A4, *A8
              MVKL.S1 0x60180000, A9
              MVKH.S1 0x60180000, A9
              LDHU.D1T1 *A9, A4
              NOP 4
              BNOP.S2 B3, 5
            """
            spec_ok = pb.read_spec(write_spec(good_asm, allow_reads=True))
            self.assertGreater(c674x.audit_dsp_target(spec_ok.targets["dsp"], root), 0)

            # Same code without allow_dvs_nor_reads=true must reject EMIFA reference
            spec_disallowed = pb.read_spec(write_spec(good_asm, allow_reads=False))
            with self.assertRaisesRegex(
                ValueError, "EMIFA NOR flash address 0x60180000"
            ):
                c674x.audit_dsp_target(spec_disallowed.targets["dsp"], root)

            # Even with allow_dvs_nor_reads=true, SBL address (< 0x60180000) MUST still be rejected
            bad_sbl_read = """
            dsp_entry:
              MVKL.S1 0x6017fffe, A9
              MVKH.S1 0x6017fffe, A9
              LDHU.D1T1 *A9, A4
              NOP 4
              BNOP.S2 B3, 5
            """
            spec_sbl = pb.read_spec(write_spec(bad_sbl_read, allow_reads=True))
            with self.assertRaisesRegex(
                ValueError, "EMIFA NOR flash address 0x6017fffe"
            ):
                c674x.audit_dsp_target(spec_sbl.targets["dsp"], root)

            # Even with allow_dvs_nor_reads=true, ANY store to DVS NOR MUST still be rejected
            bad_nor_store = """
            dsp_entry:
              MVKL.S1 0x60180000, A9
              MVKH.S1 0x60180000, A9
              STH.D1T1 A4, *A9
              BNOP.S2 B3, 5
            """
            spec_store = pb.read_spec(write_spec(bad_nor_store, allow_reads=True))
            with self.assertRaisesRegex(
                ValueError, "writes EMIFA NOR flash at 0x60180000"
            ):
                c674x.audit_dsp_target(spec_store.targets["dsp"], root)

    def test_cessb_fp_and_mv_encodings_and_fp4_hazard_audit(self) -> None:
        asm = """
        entry:
          ADDSP.L1  A4, A5, A6
          SUBSP.L2X B4, A5, B6
          RCPSP.S1  A4, A7
          RSQRSP.S2X A5, B7
          MV.L1     A6, A8
          MV.S2     B6, B8
          MV.D1     A7, A9
          NOP       3
          BNOP.S2   B3, 5
        """
        obj = c674x.assemble_c674x(asm, base_address=0x1183D000)
        words = [i.word for i in obj.instructions[:7]]
        # ADDSP.L1 A4, A5, A6 -> dst=6, s2=5, s1=4, x=0, op=0x10<<5|0x18 = 0x218, s=0
        self.assertEqual(words[0], (6 << 23) | (5 << 18) | (4 << 13) | 0x0218)
        # SUBSP.L2X B4, A5, B6 -> dst=6, s2=5, s1=4, x=1, op=0x11<<5|0x18 = 0x238, s=1
        self.assertEqual(
            words[1], (6 << 23) | (5 << 18) | (4 << 13) | (1 << 12) | 0x0238 | 2
        )
        # RCPSP.S1 A4, A7 -> dst=7, s2=4, x=0, base=0x0F60, s=0
        self.assertEqual(words[2], (7 << 23) | (4 << 18) | 0x0F60)
        # RSQRSP.S2X A5, B7 -> dst=7, s2=5, x=1, base=0x0FA0, s=1
        self.assertEqual(words[3], (7 << 23) | (5 << 18) | (1 << 12) | 0x0FA0 | 2)
        # MV encodes as OR 0, src, dst on .L/.S/.D
        self.assertEqual(words[4], (8 << 23) | (6 << 18) | (0x7E << 5) | 0x18)
        self.assertEqual(words[5], (8 << 23) | (6 << 18) | (0x1A << 6) | 0x20 | 2)
        self.assertEqual(words[6], (9 << 23) | (7 << 18) | 0x08F0)

        # Verify ADDSP 3-delay-slot (4-cycle) FP latency hazard is caught by audit
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad_asm = """
            dsp_entry:
              ADDSP.L1  A4, A5, A6
              NOP       2
              ADDSP.L1  A6, A5, A7
              NOP       3
              BNOP.S2   B3, 5
              NOP       1
              NOP       1
              NOP       1
            """
            (root / "dsp_entry.s").write_text(bad_asm, encoding="utf-8")
            spec_text = """
name = "ADDSP Hazard Test"
version = "0.1.0"
note = "Synthetic ADDSP 4-cycle latency hazard test."
[testing]
status = "cpu"
note = "Unit test fixture."
[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]
[[target.dsp.place]]
address = 0x1183d000
sources = ["dsp_entry.s"]
over = "erased"
size = 32
"""
            spec_path = root / "patch.toml"
            spec_path.write_text(spec_text, encoding="utf-8")
            spec = pb.read_spec(spec_path)
            with self.assertRaisesRegex(ValueError, "FP4|latency|ADDSP"):
                c674x.audit_dsp_target(spec.targets["dsp"], root)


if __name__ == "__main__":
    unittest.main()
