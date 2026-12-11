"""Offline unit tests for tools/new_patch.py."""

import tempfile
import unittest
from pathlib import Path

from tools.check_allocations import load_upstream, validate_allocations
from tools.new_patch import next_free_address, scaffold_patch
from tools.verify_patches import verify_patch_structure


class NewPatchTests(unittest.TestCase):
    def test_next_free_address_respects_gaps_and_alignment(self):
        addr = next_free_address(
            0x40000,
            0x60000,
            [(0x40000, 0x403F4)],
            size=256,
            alignment=0x10,
        )
        self.assertEqual(addr, 0x40400)

    def test_next_free_address_enforces_arena_hi_with_span_above_arena(self):
        with self.assertRaisesRegex(ValueError, "no free"):
            next_free_address(
                0xFF9000,
                0xFF9400,
                [(0xFF9500, 0xFF9502)],
                size=0x500,
                alignment=2,
            )

    def test_scaffold_patch_produces_valid_structure_and_allocations(self):
        with tempfile.TemporaryDirectory() as tmp:
            patches_dir = Path(tmp)
            upstream = load_upstream()
            first = scaffold_patch(
                "alpha-mod",
                patches_dir=patches_dir,
                upstream=upstream,
                ram_bytes=4,
                fram_bytes=2,
            )
            second = scaffold_patch(
                "beta-mod",
                patches_dir=patches_dir,
                upstream=upstream,
                ram_bytes=4,
                fram_bytes=2,
            )
            self.assertEqual(first["cave_addr"], 0x40000)
            self.assertEqual(first["ram_span"], (0xFF9000, 0xFF9004))
            self.assertEqual(first["fram_span"], (0x5800, 0x5802))

            self.assertEqual(second["cave_addr"], 0x40010)
            self.assertEqual(second["ram_span"], (0xFF9004, 0xFF9008))
            self.assertEqual(second["fram_span"], (0x5802, 0x5804))

            catalog = patches_dir / "README.md"
            catalog.write_text(
                "alpha-mod/README.md\nbeta-mod/README.md\n", encoding="utf-8"
            )
            verify_patch_structure(patches_dir, catalog)
            validate_allocations(
                sorted(patches_dir.glob("*/patch.toml")), upstream=upstream
            )
            (patches_dir / "alpha-mod" / "test_acceptance.py").unlink()
            with self.assertRaisesRegex(
                ValueError, "missing required file test_acceptance.py"
            ):
                verify_patch_structure(patches_dir, catalog)

    def test_scaffold_handles_ram_only_fram_only_and_zero_allocations(self):
        with tempfile.TemporaryDirectory() as tmp:
            patches_dir = Path(tmp)
            upstream = load_upstream()
            combos = (
                ("zero-mod", 0, 0),
                ("ram-only", 4, 0),
                ("fram-only", 0, 2),
                ("both-mod", 4, 2),
            )
            for name, ram_bytes, fram_bytes in combos:
                scaffold_patch(
                    name,
                    patches_dir=patches_dir,
                    upstream=upstream,
                    ram_bytes=ram_bytes,
                    fram_bytes=fram_bytes,
                )
            catalog = patches_dir / "README.md"
            catalog.write_text(
                "\n".join(f"{name}/README.md" for name, _, _ in combos) + "\n",
                encoding="utf-8",
            )
            verify_patch_structure(patches_dir, catalog)
            validate_allocations(
                sorted(patches_dir.glob("*/patch.toml")), upstream=upstream
            )

    def test_scaffold_avoids_reserved_slots_and_erased_ptrs(self):
        with tempfile.TemporaryDirectory() as tmp:
            patches_dir = Path(tmp)
            upstream = load_upstream()
            bus_dir = patches_dir / "key-bus"
            bus_dir.mkdir()
            (bus_dir / "entry.s").write_text(
                ".h8300sx\n.text\n.global _e\n_e:\n\trts\n"
            )
            (bus_dir / "patch.toml").write_text(
                """name = "Key Bus"
version = "0.1"
note = "fixture"

[allocations]
[[allocations.main_slots]]
start = 0x40000
end = 0x40280
note = "slot table"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40280
sources = ["entry.s"]
over = "erased"
size = 16
""",
                encoding="utf-8",
            )
            info = scaffold_patch(
                "next-mod", patches_dir=patches_dir, upstream=upstream
            )
            self.assertEqual(info["cave_addr"], 0x40290)


if __name__ == "__main__":
    unittest.main()
