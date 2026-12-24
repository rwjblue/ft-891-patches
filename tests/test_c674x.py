"""Python integration tests for remaining patchbuild.py / acceptance.py DSP callers.

The full C674x assembler, .dat/dat-l2 composer, and static auditor suite now lives in
tests/c674x.test.ts and patches/*/test-dsp.test.ts (testing tools/c674x/). Keep these
integration checks until tools/patchbuild.py and tools/acceptance.py move to TypeScript.
"""

from __future__ import annotations

import hashlib
import json
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tools import acceptance, c674x
from tools import patchbuild as pb


class PythonDspCallerIntegrationTests(unittest.TestCase):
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

    def test_clean_room_dat_l2_document_emission_without_binutils(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            asm = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n"
            spec_path = self._write_dsp_spec(root, asm, size=32)
            out_path = root / "dsp.patch.json"
            pb.build_patch(spec_path, out_path)
            doc = json.loads(out_path.read_text(encoding="utf-8"))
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

            scope_patch = root / "ft891_scope.patch.json"
            scope_patch.write_text(
                json.dumps(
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

    def test_patch_document_preserves_stock_parallel_bit(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "parallel-hook"
            root.mkdir()
            (root / "dsp_entry.s").write_text(
                "dsp_entry:\n  BNOP.S2 B3, 5\n  .align 32\n", encoding="utf-8"
            )
            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "Parallel Hook DSP"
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
""",
                encoding="utf-8",
            )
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
            spec_auto = pb.read_spec(spec_path, profile=profile)
            regions, _, _ = c674x.link_dsp_target(spec_auto.targets["dsp"], root)
            doc = pb.patch_document(
                spec_auto, {"dsp": regions}, {"dsp": stock_dat}, stackable=True
            )
            hook_hex = doc["targets"]["dsp"]["regions"][0]["hex"]
            self.assertEqual(bytes.fromhex(hook_hex)[0] & 1, 1)


if __name__ == "__main__":
    unittest.main()
