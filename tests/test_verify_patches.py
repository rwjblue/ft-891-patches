"""Offline unit tests for tools/verify_patches.py."""

import re
import tempfile
import unittest
from pathlib import Path

from tools.patchbuild import Region
from tools.verify_patches import (
    audit_disassembly,
    audit_hook_disassembly,
    audit_ptr_region,
    parse_place_text_ends,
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
        audit_ptr_region(good, known_addrs={0x40400, 0x40404})
        with self.assertRaisesRegex(ValueError, "not an instruction entry"):
            audit_ptr_region(good, known_addrs={0x40402})
        short = Region(0x40008, b"\x00\x04", erased=True)
        with self.assertRaisesRegex(ValueError, "expected 4-byte pointer"):
            audit_ptr_region(short, known_addrs={0x40400})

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

    def test_menu_favorites_abbreviations_doc_matches_asm_and_c_table(self):
        root = Path(__file__).resolve().parents[1] / "patches" / "menu-favorites"
        asm_text = (root / "entry.s").read_text(encoding="utf-8")
        c_text = (root / "menu_favorites.h").read_text(encoding="utf-8")
        doc_text = (root / "menu-abbreviations.md").read_text(encoding="utf-8")

        asm_section = asm_text.split("fav_menu_abbr_table:", 1)[1]
        asm_joined = "".join(re.findall(r'\.ascii\s+"([^"]+)"', asm_section))

        c_section = c_text.split("FAV_MENU_ABBR_TABLE", 1)[1].split(";", 1)[0]
        c_joined = "".join(re.findall(r'"([^"]+)"', c_section))

        doc_rows = re.findall(
            r"^\|\s*`\d\d-\d\d`\s*\|\s*`([^`]{3})`\s*\|", doc_text, re.M
        )
        doc_joined = "".join(doc_rows)

        self.assertEqual(len(doc_rows), 159)
        self.assertEqual(asm_joined, doc_joined)
        self.assertEqual(c_joined, doc_joined)


if __name__ == "__main__":
    unittest.main()
