"""Offline unit tests for tools/check_allocations.py."""

import tempfile
import unittest
from pathlib import Path

from tools.check_allocations import load_upstream, validate_allocations


class AllocationCheckTests(unittest.TestCase):
    def _make_patch(self, root, name, cave_addr, cave_size, ram_range=None):
        pdir = root / name
        pdir.mkdir()
        (pdir / "entry.s").write_text(".h8300sx\n.text\n.global _e\n_e:\n\trts\n")
        ram_block = ""
        if ram_range:
            ram_block = f"""
[allocations]
[[allocations.main_ram]]
start = {ram_range[0]:#x}
end = {ram_range[1]:#x}
note = "test"
"""
        spec = pdir / "patch.toml"
        spec.write_text(
            f"""name = "{name}"
version = "0.1"
note = "fixture"

[target.main]
release = "01-10"

[[target.main.place]]
address = {cave_addr:#x}
sources = ["entry.s"]
over = "erased"
size = {cave_size}
{ram_block}
""",
            encoding="utf-8",
        )
        return spec

    def test_upstream_snapshot_is_internally_consistent(self):
        counts = validate_allocations([])
        self.assertGreater(counts["main_cave"], 10)
        self.assertGreater(counts["main_ram"], 10)

    def test_rejects_flash_cave_overlap_with_upstream(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = self._make_patch(Path(tmp), "clash", 0x2F600, 32)
            with self.assertRaisesRegex(ValueError, "main_cave: overlap"):
                validate_allocations([spec], upstream=load_upstream())

    def test_rejects_ram_overlap_with_upstream(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = self._make_patch(
                Path(tmp), "ramclash", 0x40000, 32, (0xFF8F08, 0xFF8F0A)
            )
            with self.assertRaisesRegex(ValueError, "main_ram: overlap"):
                validate_allocations([spec], upstream=load_upstream())

    def test_accepts_disjoint_high_cave_and_ram(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(Path(tmp), "mod_a", 0x40000, 64, (0xFF9000, 0xFF9004))
            b = self._make_patch(Path(tmp), "mod_b", 0x40040, 64, (0xFF9004, 0xFF9008))
            counts = validate_allocations([a, b], upstream=load_upstream())
            self.assertGreaterEqual(counts["main_cave"], 18)


if __name__ == "__main__":
    unittest.main()
