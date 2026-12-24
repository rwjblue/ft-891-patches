"""Offline unit tests for tools/verify_patches.py."""

import tempfile
import unittest
from pathlib import Path

from tools.patchbuild import MenuItem, MenuOption, Region
from tools.verify_patches import (
    audit_disassembly,
    audit_hook_disassembly,
    audit_menu_item_descriptors,
    audit_ptr_region,
    parse_place_text_ends,
    verify_patch_build_and_audit,
    verify_patch_structure,
)


class VerifyPatchesTests(unittest.TestCase):
    def test_audit_accepts_valid_cave_branches_and_declared_calls(self):
        listing = """
Disassembly of section .place0:

00040000 <_entry>:
   40000:	a8 9e       	cmp.b	#0x9e,r0l
   40002:	58 30 00 04 	bls	.+4 (0x4000a)
   40006:	5e 01 e8 3a 	jsr	@0x1e83a:24
   4000a:	5a 00 d4 6c 	jmp	@0xd46c:24
"""
        count = audit_disassembly(
            listing,
            place_range=(0x40000, 0x4000E),
            allowed_symbols={0x1E83A, 0xD46C},
        )
        self.assertEqual(count, 4)

    def test_audit_rejects_wrapped_branch_escaping_cave(self):
        # Simulates the signed 8-bit branch wrap-around (46 96 -> .-106).
        listing = """
   40000:	a8 01       	cmp.b	#0x1,r0l
   40002:	46 96       	bne	.-106 (0x3ff9a)
   40004:	54 70       	rts
"""
        with self.assertRaisesRegex(ValueError, "escapes cave"):
            audit_disassembly(
                listing,
                place_range=(0x40000, 0x40006),
                allowed_symbols=set(),
            )

    def test_audit_rejects_undeclared_absolute_call_target(self):
        listing = """
   40000:	5e 01 23 44 	jsr	@0x12344:24
   40004:	54 70       	rts
"""
        with self.assertRaisesRegex(
            ValueError, "neither in a placed cave nor declared"
        ):
            audit_disassembly(
                listing,
                place_range=(0x40000, 0x40006),
                allowed_symbols={0x1E83A},
            )

    def test_audit_rejects_known_simulator_hazard_opcodes(self):
        listing_ccr = """
   40000:	01 40 6d f0 	stc	ccr,@-er7
   40004:	54 70       	rts
"""
        with self.assertRaisesRegex(ValueError, "stc/ldc ccr stack op"):
            audit_disassembly(
                listing_ccr,
                place_range=(0x40000, 0x40006),
                allowed_symbols=set(),
            )

        listing_cmp = """
   40000:	01 0a 48 27 	cmp.l	@0x48020:32,er7
   40008:	54 70       	rts
"""
        with self.assertRaisesRegex(ValueError, "memory-operand cmp.l"):
            audit_disassembly(
                listing_cmp,
                place_range=(0x40000, 0x4000A),
                allowed_symbols=set(),
            )

    def test_audit_hook_disassembly_validates_target_and_insn(self):
        listing = "   cf8c:\t5a 04 00 00 \tjmp\t@0x40000:24\n"
        audit_hook_disassembly(
            listing, expected_insn="jmp", known_addrs={0x40000, 0x40004}
        )
        with self.assertRaisesRegex(ValueError, "not an instruction entry"):
            audit_hook_disassembly(listing, expected_insn="jmp", known_addrs={0x40002})

    def test_audit_ptr_region_validates_target_and_length(self):
        good = Region(0x40008, bytes.fromhex("00040400"), erased=True)
        audit_ptr_region(good, board="main", known_addrs={0x40400, 0x40404})
        with self.assertRaisesRegex(ValueError, "not an instruction entry"):
            audit_ptr_region(good, board="main", known_addrs={0x40402})
        short = Region(0x40008, b"\x00\x04", erased=True)
        with self.assertRaisesRegex(ValueError, "expected 4-byte pointer"):
            audit_ptr_region(short, board="main", known_addrs={0x40400})

    def test_lifecycle_pointer_must_be_dispatchable_even_at_an_instruction(self):
        label = "patches/test-client (main .ptr0)"
        for target in (0x3F000, 0x40001, 0x60000):
            with (
                self.subTest(target=target),
                self.assertRaisesRegex(
                    ValueError, f"test-client.*0x48208.*lifecycle.*{target:#x}"
                ),
            ):
                audit_ptr_region(
                    Region(0x48208, target.to_bytes(4, "big"), erased=True),
                    board="main",
                    known_addrs={target},
                    label=label,
                )

        for slot, target in ((0x48200, 0x40000), (0x4821C, 0x5FFFE)):
            with self.subTest(slot=slot, target=target):
                ptr = Region(slot, target.to_bytes(4, "big"), erased=True)
                audit_ptr_region(ptr, board="main", known_addrs={target})
                with self.assertRaisesRegex(ValueError, "not an instruction entry"):
                    audit_ptr_region(ptr, board="main", known_addrs={target - 2})

    def test_display_callbacks_must_be_dispatchable(self):
        for slot in (0x44308, 0x4430C, 0x4D000, 0x4D00C):
            for target in (0x3FFFE, 0x40001, 0x60000):
                with (
                    self.subTest(slot=slot, target=target),
                    self.assertRaisesRegex(ValueError, "callback"),
                ):
                    audit_ptr_region(
                        Region(slot, target.to_bytes(4, "big"), erased=True),
                        board="main",
                        known_addrs={target},
                    )

    def test_menu_bus_descriptor_pointer_allows_rodata_inside_place_bounds(self):
        # Even pointer inside placed cave (not an instruction entry) passes.
        ptr = Region(0x51008, (0x52100).to_bytes(4, "big"), erased=True)
        audit_ptr_region(
            ptr,
            board="main",
            known_addrs={0x52000},
            place_bounds=[(0x52000, 0x52140)],
        )
        # Pointer outside placed cave fails.
        with self.assertRaisesRegex(ValueError, "does not lie inside a placed cave"):
            audit_ptr_region(
                ptr,
                board="main",
                known_addrs={0x52000},
                place_bounds=[(0x52000, 0x52080)],
            )
        # Odd or out-of-range descriptor pointers fail.
        for bad in (0x3FFFE, 0x52001, 0x60000):
            with (
                self.subTest(bad=bad),
                self.assertRaisesRegex(ValueError, "menu-bus descriptor"),
            ):
                audit_ptr_region(
                    Region(0x51000, bad.to_bytes(4, "big"), erased=True),
                    board="main",
                    known_addrs=set(),
                    place_bounds=[(0x30000, 0x61000)],
                )

    def test_audit_menu_item_descriptors_verifies_binary_parity(self):
        item = MenuItem(
            menu="19-03",
            descriptor="my_desc",
            title="BAND KEY",
            kind="enum",
            default=1,
            min=0,
            max=1,
            step=1,
            summary="Band key mode.",
            options=(MenuOption(0, "PICKER"), MenuOption(1, "UP-DN")),
            vfo_refresh=True,
        )
        ops_addr = 0x52000
        desc_addr = 0x52020
        opts_addr = 0x52040
        good_desc = (
            bytes([1, 0x21, 1, 0, 1, 1, 0, 0])
            + opts_addr.to_bytes(4, "big")
            + ops_addr.to_bytes(4, "big")
            + b"BAND KEY       "
            + b"\x00"
        )
        good_opts = b"PICKER    UP-DN     "
        cave = bytearray(0x60)
        cave[0x20:0x40] = good_desc
        cave[0x40:0x54] = good_opts
        ptr_regions = [Region(0x51008, desc_addr.to_bytes(4, "big"), erased=True)]
        place_regions = [Region(0x52000, bytes(cave), erased=True)]

        audit_menu_item_descriptors(
            (item,),
            ptr_regions=ptr_regions,
            place_regions=place_regions,
            known_addrs={ops_addr},
        )

        # Drift in title or enum label fails closed.
        bad_cave = bytearray(cave)
        bad_cave[0x40:0x46] = b"BROKEN"
        with self.assertRaisesRegex(ValueError, "enum labels"):
            audit_menu_item_descriptors(
                (item,),
                ptr_regions=ptr_regions,
                place_regions=[Region(0x52000, bytes(bad_cave), erased=True)],
                known_addrs={ops_addr},
            )

    def test_lifecycle_range_does_not_apply_to_other_tables(self):
        for board, slot in (("main", 0x40008), ("panel", 0x48208)):
            with self.subTest(board=board, slot=slot):
                audit_ptr_region(
                    Region(slot, (0x3F000).to_bytes(4, "big"), erased=True),
                    board=board,
                    known_addrs={0x3F000},
                )

    def test_structure_check_catches_missing_required_file_and_catalog_entry(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pdir = root / "demo-mod"
            pdir.mkdir()
            (pdir / "entry.s").write_text(".h8300sx\n.text\n_e:\n\trts\n")
            (pdir / "patch.toml").write_text(
                """name = "demo"
version = "0.1"
note = "demo"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]
over = "erased"
size = 2
""",
                encoding="utf-8",
            )
            catalog = root / "README.md"
            catalog.write_text("# Patches\n", encoding="utf-8")
            with self.assertRaisesRegex(
                ValueError, "missing required file bench-card.md"
            ):
                verify_patch_structure(root, catalog)

    def test_parse_place_text_ends_extracts_rodata_boundary(self):
        symtab = """
00040600 g       .place0\t00000000 _entry
00040984 g       .place0\t00000000 __place0_text_end
00040984 l       .place0\t00000000 fav_menu_abbr_table
00041200 g       .place1\t00000000 __place1_text_end
"""
        self.assertEqual(parse_place_text_ends(symtab), {0: 0x40984, 1: 0x41200})

    def test_verify_patch_build_and_audit_accepts_bytes_only_patch(self):
        with tempfile.TemporaryDirectory() as tmp:
            pdir = Path(tmp) / "bytes-only"
            pdir.mkdir()
            (pdir / "patch.toml").write_text(
                """name = "Bytes Only"
version = "0.1"
note = "Single-byte ROM edits."

[target.main]
release = "01-10"

[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                encoding="utf-8",
            )
            insns = verify_patch_build_and_audit(pdir, Path("/nonexistent-binutils"))
            self.assertEqual(insns, 0)

    def test_structure_check_enforces_semver_and_testing_table(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pdir = root / "demo-mod"
            pdir.mkdir()
            for req in (
                "README.md",
                "bench-card.md",
                "test_host.c",
                "test_sim.s",
                "test_acceptance.py",
            ):
                (pdir / req).write_text("placeholder\n", encoding="utf-8")
            (pdir / "entry.s").write_text(".h8300sx\n.text\n_e:\n\trts\n")
            catalog = root / "README.md"
            catalog.write_text("demo-mod/README.md\n", encoding="utf-8")

            # Rejects non-SemVer version and missing [testing]
            (pdir / "patch.toml").write_text(
                """name = "demo"
version = "0.1"
note = "demo"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "SemVer"):
                verify_patch_structure(root, catalog)

            # Rejects bench patch below 1.0.0
            (pdir / "patch.toml").write_text(
                """name = "demo"
version = "0.2.0"
note = "demo"

[testing]
status = "bench"
tested_version = "0.2"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, ">= 1.0.0"):
                verify_patch_structure(root, catalog)

            # Accepts 1.0.0 bench patch
            (pdir / "patch.toml").write_text(
                """name = "demo"
version = "1.0.0"
note = "demo"

[testing]
status = "bench"
tested_version = "1.0"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                encoding="utf-8",
            )
            verify_patch_structure(root, catalog)

    def test_structure_check_rejects_sticky_radio_mode_rx_guards(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "patches"
            pdir = root / "demo"
            pdir.mkdir(parents=True)
            for fname in (
                "README.md",
                "bench-card.md",
                "test_host.c",
                "test_sim.s",
                "test_acceptance.py",
            ):
                (pdir / fname).write_text("ok\n", encoding="utf-8")
            catalog = root / "README.md"
            catalog.write_text("[demo](demo/README.md)\n", encoding="utf-8")
            (pdir / "patch.toml").write_text(
                """name = "demo"
version = "0.1.0"
note = "demo"

[testing]
status = "cpu"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x50600
sources = ["entry.s"]
over = "erased"
size = 64

[target.main.symbols]
radio_mode_flags = 0xff2023
wait_tuner_flags = 0xff2027
""",
                encoding="utf-8",
            )

            for bad_mask in ("0x8f", "0x8d", "0x06", "0x02", "0x04"):
                (pdir / "entry.s").write_text(
                    f"\tRX_GUARD_ENTRY radio_mode_flags, {bad_mask}\n",
                    encoding="utf-8",
                )
                with self.assertRaisesRegex(ValueError, "0xff2023 bits 1\\.\\.2"):
                    verify_patch_structure(root, catalog)

            for bad_tuner in ("0xc0", "0x40"):
                (pdir / "entry.s").write_text(
                    f"\tRX_GUARD_ENTRY wait_tuner_flags, {bad_tuner}\n",
                    encoding="utf-8",
                )
                with self.assertRaisesRegex(ValueError, "0xff2027 bit 6"):
                    verify_patch_structure(root, catalog)

            (pdir / "entry.s").write_text(
                "\tmov.b @radio_mode_flags:24, r0l\n\tbne .Lskip:16\n",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "unmasked branch on 0xff2023"):
                verify_patch_structure(root, catalog)

            for good_asm in (
                "\tRX_GUARD_ENTRY radio_mode_flags, 0x89\n",
                "\tRX_GUARD_ENTRY radio_mode_flags, 0x80\n",
                "\tRX_GUARD_ENTRY wait_tuner_flags, 0x80\n",
                "\tmov.b @radio_mode_flags:24, r0l\n\tand.b #0x89, r0l\n\tbne .Lskip:16\n",
                "\tmov.b @radio_mode_flags:24, r0l\n\tand.b #0x8d, r0l\n\tcmp.b #0x08, r0l\n\tbne .Lskip:16\n",
            ):
                (pdir / "entry.s").write_text(good_asm, encoding="utf-8")
                verify_patch_structure(root, catalog)

    def test_structure_check_supports_dsp_only_patch_without_h8_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "patches"
            pdir = root / "demo-dsp"
            pdir.mkdir(parents=True)
            for fname in ("README.md", "bench-card.md", "test-dsp.test.ts"):
                (pdir / fname).write_text("ok\n", encoding="utf-8")
            (pdir / "dsp_entry.s").write_text(
                "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            (pdir / "patch.toml").write_text(
                """name = "Demo DSP"
version = "0.1.0"
note = "DSP-only fixture."

[testing]
status = "cpu"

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
            catalog = root / "README.md"
            catalog.write_text("[demo-dsp](demo-dsp/README.md)\n", encoding="utf-8")
            verify_patch_structure(root, catalog)
            self.assertEqual(verify_patch_build_and_audit(pdir, None), 8)

            # Missing test-dsp.test.ts must fail
            (pdir / "test-dsp.test.ts").unlink()
            with self.assertRaisesRegex(
                ValueError, "missing required file test-dsp.test.ts"
            ):
                verify_patch_structure(root, catalog)


if __name__ == "__main__":
    unittest.main()
