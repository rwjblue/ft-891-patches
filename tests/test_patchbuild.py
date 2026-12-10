"""Offline unit tests for tools/patchbuild.py."""

import tempfile
import unittest
from pathlib import Path

from tools import patchbuild as pb


class PatchBuildTests(unittest.TestCase):
    def _write_fixture(self, root, extra_toml=""):
        (root / "entry.s").write_text(
            ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n"
        )
        spec_path = root / "patch.toml"
        spec_path.write_text(
            f"""name = "Synthetic Patch"
version = "0.1"
note = "Unit test fixture."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "_entry"
expect = "5e002000"

[target.main.symbols]
_stock_fn = 0x2000
{extra_toml}
""",
            encoding="utf-8",
        )
        return spec_path

    def test_reads_spec_with_expect_and_allocations(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec_path = self._write_fixture(
                Path(tmp),
                """
[allocations]
[[allocations.main_ram]]
start = 0xFF9000
end = 0xFF9004
note = "scratch state"
""",
            )
            spec = pb.read_spec(spec_path)
            self.assertEqual(spec.name, "Synthetic Patch")
            self.assertEqual(
                spec.targets["main"].hooks[0].expect, bytes.fromhex("5e002000")
            )
            self.assertEqual(len(spec.allocations.main_ram), 1)
            self.assertEqual(spec.allocations.main_ram[0].start, 0xFF9000)

    def test_rejects_bad_hook_expect_length(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "entry.s").write_text(
                ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n"
            )
            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "Bad Expect"
version = "0.1"
note = "Short expect."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]

[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "_entry"
expect = "5e00"
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "4 bytes"):
                pb.read_spec(spec_path)

    def test_stackable_document_populates_erased_and_hook_expect(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = pb.read_spec(self._write_fixture(Path(tmp)))
            linked = {
                "main": [
                    pb.Region(0x40000, b"\x54\x70", erased=True, expect=b"\xff\xff"),
                    pb.Region(
                        0x1000, b"\x5e\x04\x00\x00", expect=bytes.fromhex("5e002000")
                    ),
                ]
            }
            doc = pb.patch_document(spec, linked, {}, stackable=True)
            regions = doc["targets"]["main"]["regions"]
            self.assertEqual(regions[0]["offset"], "0x1000")
            self.assertEqual(regions[0]["expect"], "5e002000")
            self.assertEqual(regions[1]["offset"], "0x40000")
            self.assertEqual(regions[1]["expect"], "ffff")
            self.assertNotIn("result_sha256", doc["targets"]["main"])

    def test_stackable_rejects_missing_hook_expect(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = pb.read_spec(self._write_fixture(Path(tmp)))
            linked = {
                "main": [
                    pb.Region(0x40000, b"\x54\x70", erased=True, expect=b"\xff\xff"),
                    pb.Region(0x1000, b"\x5e\x04\x00\x00", expect=None),
                ]
            }
            with self.assertRaisesRegex(ValueError, "needs expect bytes"):
                pb.patch_document(spec, linked, {}, stackable=True)


if __name__ == "__main__":
    unittest.main()
