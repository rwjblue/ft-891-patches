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

    def test_reads_ptrs_slots_and_dependency_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "my-feature"
            root.mkdir()
            (root / "entry.s").write_text(
                ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n"
            )
            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "Feature Patch"
version = "0.1"
note = "Uses key-bus ptr slot."
aliases = ["former-id"]
requires = ["key-bus"]
conflicts = ["other-feature"]

[allocations]
[[allocations.main_slots]]
start = 0x41000
end = 0x41010
note = "sub-slots"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.ptr]]
address = 0x40008
symbol = "_entry"
over = "erased"

[[target.main.ptr]]
address = 0x00d248
symbol = "_entry"
over = "stock"
expect = "0000d280"
""",
                encoding="utf-8",
            )
            spec = pb.read_spec(spec_path)
            self.assertEqual(spec.requires, ("key-bus",))
            self.assertEqual(spec.conflicts, ("other-feature",))
            self.assertEqual(len(spec.allocations.main_slots), 1)
            self.assertEqual(spec.allocations.main_slots[0].start, 0x41000)
            ptrs = spec.targets["main"].ptrs
            self.assertEqual(len(ptrs), 2)
            self.assertEqual(ptrs[0].resolved_expect(), b"\xff\xff\xff\xff")
            self.assertEqual(ptrs[1].resolved_expect(), bytes.fromhex("0000d280"))

            linked = {
                "main": [
                    pb.Region(0x40400, b"\x54\x70", erased=True, expect=b"\xff\xff"),
                    pb.Region(
                        0x40008,
                        b"\x00\x04\x04\x00",
                        erased=True,
                        expect=b"\xff\xff\xff\xff",
                    ),
                ]
            }
            doc = pb.patch_document(spec, linked, {}, stackable=True)
            self.assertEqual(doc["id"], "my-feature")
            self.assertEqual(doc["aliases"], ["former-id"])
            self.assertEqual(
                doc["allocations"],
                {
                    "main_slots": [
                        {"start": 0x41000, "end": 0x41010, "note": "sub-slots"}
                    ],
                    "panel_slots": [],
                    "main_ram": [],
                    "fram": [],
                },
            )
            self.assertEqual(doc["requires"], ["key-bus"])
            self.assertEqual(doc["conflicts"], ["other-feature"])
            self.assertEqual(doc["targets"]["main"]["regions"][0]["offset"], "0x40008")
            self.assertEqual(doc["targets"]["main"]["regions"][0]["expect"], "ffffffff")

    def test_rejects_invalid_ptr_and_dependency_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "bad-mod"
            root.mkdir()
            (root / "entry.s").write_text(
                ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n"
            )

            cases = [
                ('aliases = ["bad-mod"]', "cannot alias itself"),
                ('aliases = ["old", "old"]', "duplicate patch id"),
                ('aliases = ["Old"]', "expected lowercase patch id"),
                (
                    'requires = ["bad-mod"]',
                    "cannot require itself",
                ),
                (
                    'requires = ["key-bus"]\nconflicts = ["key-bus"]',
                    "both requires and conflicts",
                ),
            ]
            for header, pattern in cases:
                spec_path = root / "patch.toml"
                spec_path.write_text(
                    f"""name = "Bad"
version = "0.1"
note = "Bad metadata."
{header}

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2
""",
                    encoding="utf-8",
                )
                with self.assertRaisesRegex(ValueError, pattern):
                    pb.read_spec(spec_path)

            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "Bad Ptr"
version = "0.1"
note = "Erased ptr with non-ff expect."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.ptr]]
address = 0x40008
symbol = "_entry"
over = "erased"
expect = "00001234"
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "conflicts with non-ff expect"):
                pb.read_spec(spec_path)

    def test_private_outputs_and_overwrite(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            (repo / ".git").mkdir(parents=True)
            spec_dir = root / "bytes-only"
            spec_dir.mkdir()
            spec = spec_dir / "patch.toml"
            spec.write_text(
                'name = "Bytes Only"\n'
                'version = "0.1.0"\n'
                'note = "Single-byte test fixture."\n'
                "[target.main]\n"
                'release = "01-10"\n'
                "[[target.main.bytes]]\n"
                "address = 0x001e75\n"
                'hex = "10"\n',
                encoding="utf-8",
            )
            for kwargs in ({"stackable": True}, {"images": (root / "not-read.bin",)}):
                with self.assertRaisesRegex(ValueError, "inside VCS"):
                    pb.build_patch(spec, repo / "patch.json", **kwargs)
            out = root / "out.json"
            original = repo / "keep"
            original.write_text("unchanged")
            out.symlink_to(original)
            with self.assertRaisesRegex(ValueError, "symlink"):
                pb.build_patch(spec, out, overwrite=True)
            out.unlink()
            out.hardlink_to(original)
            with self.assertRaisesRegex(ValueError, "overwrite"):
                pb.build_patch(spec, out)
            pb.build_patch(spec, out, overwrite=True)
            self.assertIn('"allocations"', out.read_text())
            self.assertEqual(original.read_text(), "unchanged")

    def test_bytes_only_target_skips_linking_and_emits_edit_regions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "bytes-only"
            root.mkdir()
            spec_path = root / "patch.toml"
            spec_path.write_text(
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
            spec = pb.read_spec(spec_path)
            linked = pb.link_target(
                spec.targets["main"],
                spec.root,
                Path("/nonexistent-binutils"),
                None,
                root / "work",
            )
            self.assertEqual(linked, [])
            doc = pb.patch_document(spec, {"main": linked}, {})
            self.assertEqual(
                doc["targets"]["main"]["regions"],
                [{"offset": "0x1000", "hex": "10"}],
            )

    def test_testing_metadata_and_semver_carryover(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "radio-mod"
            root.mkdir()
            (root / "entry.s").write_text(".h8300sx\n.text\n_e:\n\trts\n")
            spec_path = root / "patch.toml"

            def load(version, testing_block):
                spec_path.write_text(
                    f"""name = "Radio Mod"
version = "{version}"
note = "Test."
{testing_block}
[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                    encoding="utf-8",
                )
                return pb.read_spec(spec_path)

            # Matching major.minor (including patch bump) keeps bench status.
            s1 = load(
                "1.0.0",
                '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"',
            )
            self.assertEqual(pb.effective_testing(s1), ("bench", "OK"))
            doc1 = pb.patch_document(s1, {"main": []}, {})
            self.assertEqual(
                doc1["testing"],
                {"status": "bench", "tested_version": "1.0", "note": "OK"},
            )

            s2 = load(
                "1.0.2",
                '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"',
            )
            self.assertEqual(pb.effective_testing(s2), ("bench", "OK"))

            # Minor or major bump without retesting resets to simulator-tested (cpu).
            s3 = load(
                "1.1.0",
                '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"',
            )
            self.assertEqual(pb.effective_testing(s3), ("cpu", None))
            doc3 = pb.patch_document(s3, {"main": []}, {})
            self.assertEqual(
                doc3["testing"], {"status": "cpu", "tested_version": "1.0"}
            )

            # bench requires tested_version.
            with self.assertRaisesRegex(ValueError, "tested_version"):
                load("1.0.0", '[testing]\nstatus = "bench"')

    def test_fram_access_parsing_and_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "fram-mod"
            root.mkdir()
            (root / "entry.s").write_text(".h8300sx\n.text\n_e:\n\trts\n")
            spec_path = root / "patch.toml"

            def load(alloc_block):
                spec_path.write_text(
                    f"""name = "FRAM Mod"
version = "1.0.0"
note = "Test."

[allocations]
{alloc_block}

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
""",
                    encoding="utf-8",
                )
                return pb.read_spec(spec_path)

            spec = load(
                """[[allocations.fram_access]]
start = 0x016e
end = 0x0171
access = "write"
note = "Sync stock soft_key_assignments"

[[allocations.fram_access]]
start = 0x5600
end = 0x560e
access = "read"
note = "Legacy migration read"
"""
            )
            self.assertEqual(
                spec.allocations.fram_access,
                (
                    pb.FramAccessClaim(
                        0x016E, 0x0171, "write", "Sync stock soft_key_assignments"
                    ),
                    pb.FramAccessClaim(0x5600, 0x560E, "read", "Legacy migration read"),
                ),
            )

            with self.assertRaisesRegex(ValueError, "access"):
                load(
                    '[[allocations.fram_access]]\nstart = 0x16e\nend = 0x171\naccess = "exec"\nnote = "bad"'
                )
            with self.assertRaisesRegex(ValueError, "note"):
                load(
                    '[[allocations.fram_access]]\nstart = 0x16e\nend = 0x171\naccess = "read"\nnote = ""'
                )
            with self.assertRaisesRegex(ValueError, "32 KiB FRAM"):
                load(
                    '[[allocations.fram_access]]\nstart = 0x7ff0\nend = 0x8004\naccess = "read"\nnote = "too high"'
                )

    def test_multi_target_emits_per_target_requires(self):
        # Real eco-dim spec: MAIN requires four MAIN-only buses; PANEL requires none.
        eco_spec = pb.read_spec(pb.ROOT / "patches" / "eco-dim" / "patch.toml")
        eco_doc = pb.patch_document(eco_spec, {"main": [], "panel": []}, {})
        self.assertEqual(
            eco_doc["requires"],
            ["key-bus", "lifecycle-bus", "menu-bus"],
        )
        self.assertEqual(
            eco_doc["targets"]["main"]["requires"],
            ["key-bus", "lifecycle-bus", "menu-bus"],
        )
        self.assertEqual(eco_doc["targets"]["panel"]["requires"], [])

        # Multi-target patch requiring MAIN-only menu-bus keeps panel requires empty.
        dtm_spec = pb.read_spec(pb.ROOT / "patches" / "dual-tx-meter" / "patch.toml")
        dtm_doc = pb.patch_document(dtm_spec, {"main": [], "panel": []}, {})
        self.assertEqual(dtm_doc["requires"], ["menu-bus"])
        self.assertEqual(dtm_doc["targets"]["main"]["requires"], ["menu-bus"])
        self.assertEqual(dtm_doc["targets"]["panel"]["requires"], [])

        # Multi-target patch without requires does not emit per-target requires.
        with tempfile.TemporaryDirectory() as tmp_no_req:
            no_req_dir = Path(tmp_no_req) / "dual-no-req"
            no_req_dir.mkdir()
            no_req_path = no_req_dir / "patch.toml"
            no_req_path.write_text(
                'name = "Dual No Req"\nversion = "0.1.0"\nnote = "standalone"\n'
                '[target.main]\nrelease = "01-10"\n'
                '[[target.main.bytes]]\naddress = 0x1000\nhex = "10"\n'
                '[target.panel]\nrelease = "01-01"\n'
                '[[target.panel.bytes]]\naddress = 0x1000\nhex = "20"\n',
                encoding="utf-8",
            )
            no_req_spec = pb.read_spec(no_req_path)
            no_req_doc = pb.patch_document(no_req_spec, {"main": [], "panel": []}, {})
            self.assertNotIn("requires", no_req_doc)
            self.assertNotIn("requires", no_req_doc["targets"]["main"])
            self.assertNotIn("requires", no_req_doc["targets"]["panel"])

        # Mixed MAIN-only, PANEL-only, and dual-MCU dependencies filter per board.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for slug, boards in (
                ("main-bus", ("main",)),
                ("panel-bus", ("panel",)),
                ("dual-bus", ("main", "panel")),
            ):
                d = root / slug
                d.mkdir()
                sections = []
                if "main" in boards:
                    sections.append(
                        '[target.main]\nrelease = "01-10"\n'
                        '[[target.main.bytes]]\naddress = 0x1000\nhex = "10"\n'
                    )
                if "panel" in boards:
                    sections.append(
                        '[target.panel]\nrelease = "01-01"\n'
                        '[[target.panel.bytes]]\naddress = 0x1000\nhex = "20"\n'
                    )
                (d / "patch.toml").write_text(
                    f'name = "{slug}"\nversion = "0.1.0"\nnote = "dep"\n'
                    + "\n".join(sections),
                    encoding="utf-8",
                )

            mod_dir = root / "dual-feature"
            mod_dir.mkdir()
            spec_path = mod_dir / "patch.toml"
            spec_path.write_text(
                """name = "Dual Feature"
version = "0.1.0"
note = "Multi-board consumer."
requires = ["main-bus", "panel-bus", "dual-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"

[target.panel]
release = "01-01"
[[target.panel.bytes]]
address = 0x1004
hex = "bb"
""",
                encoding="utf-8",
            )
            spec = pb.read_spec(spec_path)
            doc = pb.patch_document(spec, {"main": [], "panel": []}, {})
            self.assertEqual(doc["requires"], ["main-bus", "panel-bus", "dual-bus"])
            self.assertEqual(
                doc["targets"]["main"]["requires"], ["main-bus", "dual-bus"]
            )
            self.assertEqual(
                doc["targets"]["panel"]["requires"], ["panel-bus", "dual-bus"]
            )

            # Single-target patch keeps only top-level requires.
            single_dir = root / "single-feature"
            single_dir.mkdir()
            single_spec_path = single_dir / "patch.toml"
            single_spec_path.write_text(
                """name = "Single Feature"
version = "0.1.0"
note = "MAIN-only consumer."
requires = ["main-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"
""",
                encoding="utf-8",
            )
            single_doc = pb.patch_document(
                pb.read_spec(single_spec_path), {"main": []}, {}
            )
            self.assertEqual(single_doc["requires"], ["main-bus"])
            self.assertNotIn("requires", single_doc["targets"]["main"])

            # Unknown dependency fails closed rather than silently dropping a requirement.
            bad_dir = root / "bad-dual"
            bad_dir.mkdir()
            bad_spec_path = bad_dir / "patch.toml"
            bad_spec_path.write_text(
                """name = "Bad Dual"
version = "0.1.0"
note = "Missing dep."
requires = ["missing-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"

[target.panel]
release = "01-01"
[[target.panel.bytes]]
address = 0x1004
hex = "bb"
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "cannot resolve target boards"):
                pb.patch_document(
                    pb.read_spec(bad_spec_path), {"main": [], "panel": []}, {}
                )

    def test_parses_and_validates_menu_items(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec_path = self._write_fixture(
                Path(tmp),
                """
[[menu_items]]
menu = "19-01"
descriptor = "my_enum_desc"
title = "BAND KEY"
kind = "enum"
default = 1
vfo_refresh = true
summary = "Choose BAND key behavior."
options = [
  { value = 0, label = "PICKER", description = "Stock/mode-select BAND SELECT." },
  { value = 1, label = "UP-DN", description = "One-press band stepping." },
]

[[menu_items]]
menu = "19-96"
descriptor = "my_int_desc"
title = "WAIT DEFER"
kind = "int"
default = 10
min = 0
max = 30
step = 5
unit = "fr"
read_only = true
summary = "WAIT hold-off frames."
""",
            )
            spec = pb.read_spec(spec_path)
            self.assertEqual(len(spec.menu_items), 2)
            first, second = spec.menu_items
            self.assertEqual(
                (first.menu, first.slot, first.cat), ("19-01", 0, "EX1901")
            )
            self.assertEqual(first.ptr_address, 0x51000)
            self.assertEqual(first.kind_flags_byte, 0x21)
            self.assertEqual(first.cat_digits, 1)
            self.assertEqual(
                (second.menu, second.slot, second.cat), ("19-96", 95, "EX1996")
            )
            self.assertEqual(second.ptr_address, 0x5117C)
            self.assertEqual(second.kind_flags_byte, 0x12)
            self.assertEqual(second.cat_digits, 2)

        # Reject bad menu numbers, non-contiguous enum values, and int options.
        bad_cases = [
            ('menu = "18-01"', "19-01"),
            ('menu = "19-00"', "19-01"),
            ('menu = "19-97"', "19-01"),
        ]
        for menu_line, pattern in bad_cases:
            with tempfile.TemporaryDirectory() as tmp:
                spec_path = self._write_fixture(
                    Path(tmp),
                    f"""
[[menu_items]]
{menu_line}
descriptor = "d"
title = "BAD"
kind = "bool"
default = 0
summary = "Bad menu."
""",
                )
                with self.assertRaisesRegex(ValueError, pattern):
                    pb.read_spec(spec_path)

        with tempfile.TemporaryDirectory() as tmp:
            spec_path = self._write_fixture(
                Path(tmp),
                """
[[menu_items]]
menu = "19-02"
descriptor = "d"
title = "BAD INT"
kind = "int"
default = 1
min = 0
max = 2
summary = "Bad int."
options = [{ value = 0, label = "ZERO" }]
""",
            )
            with self.assertRaisesRegex(ValueError, "int items cannot declare options"):
                pb.read_spec(spec_path)

    def test_dsp_target_dat_l2_with_synthetic_image_populates_expect_and_sha(self):
        from tools import c674x

        stock_dat = c674x.serialize_dsp_dat(
            0x11802000,
            [
                (0x11802000, b"\x00" * 32),
                (0x11815160, b"\x00" * 32),
            ],
        )
        profile = {
            "component": [
                {
                    "board": "DSP",
                    "version": "02-05",
                    "name": "AH065_V0205.dat",
                    "bytes": len(stock_dat),
                    "sha256": __import__("hashlib").sha256(stock_dat).hexdigest(),
                    "image_base": 0x11800000,
                    "decoded_bytes": 0x40000,
                }
            ]
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "dsp-demo"
            root.mkdir()
            (root / "dsp_entry.s").write_text(
                "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            spec_path = root / "patch.toml"
            spec_path.write_text(
                """name = "DSP Demo"
version = "0.1.0"
note = "Synthetic DSP target."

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
            spec = pb.read_spec(spec_path, profile=profile)
            linked = pb.link_target(spec.targets["dsp"], spec.root, None, None, root)
            solo = pb.patch_document(
                spec, {"dsp": linked}, {"dsp": stock_dat}, stackable=False
            )
            stackable = pb.patch_document(
                spec, {"dsp": linked}, {"dsp": stock_dat}, stackable=True
            )
            self.assertEqual(solo["targets"]["dsp"]["format"], "dat-l2")
            self.assertEqual(solo["targets"]["dsp"]["regions"][0]["expect"], "00000000")
            self.assertIn("result_sha256", solo["targets"]["dsp"])
            self.assertNotIn("result_size", solo["targets"]["dsp"])
            self.assertNotIn("result_sha256", stackable["targets"]["dsp"])
            self.assertNotIn("result_size", stackable["targets"]["dsp"])

    def test_hook_parallel_dsp_only_and_validation(self):
        import struct

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "par-dsp"
            root.mkdir()
            (root / "dsp_entry.s").write_text(
                "dsp_gate:\n  B.S2 B3\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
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
address = 0x1180928c
insn = "callp"
symbol = "dsp_gate"
parallel = true

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_gate"
""",
                encoding="utf-8",
            )
            spec = pb.read_spec(spec_path)
            hooks = spec.targets["dsp"].hooks
            self.assertTrue(hooks[0].parallel)
            self.assertIsNone(hooks[1].parallel)
            regions = pb.link_target(spec.targets["dsp"], spec.root, None, None, root)
            by_addr = {r.address: struct.unpack("<I", r.data)[0] for r in regions[1:]}
            self.assertEqual(by_addr[0x1180928C] & 1, 1)
            self.assertEqual(by_addr[0x11815170] & 1, 0)

            # Non-boolean parallel rejected
            spec_path.write_text(
                spec_path.read_text(encoding="utf-8").replace(
                    "parallel = true", "parallel = 1"
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "parallel: expected a boolean"):
                pb.read_spec(spec_path)

            # parallel rejected on non-DSP target in TOML
            main_root = Path(tmp) / "par-main"
            main_root.mkdir()
            (main_root / "entry.s").write_text(
                ".h8300sx\n.text\n.global foo\nfoo:\n  rts\n", encoding="utf-8"
            )
            main_spec_path = main_root / "patch.toml"
            main_spec_path.write_text(
                """name = "Bad Main Parallel"
version = "0.1.0"
note = "Invalid parallel hook on MAIN."

[target.main]
release = "01-10"
[[target.main.place]]
address = 0x5c000
sources = ["entry.s"]
[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "foo"
parallel = true
""",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(
                ValueError, "parallel: only supported on DSP targets"
            ):
                pb.read_spec(main_spec_path)

            # Programmatic Hook(parallel=True) on non-DSP target fails loudly in link_target
            main_spec_path.write_text(
                main_spec_path.read_text(encoding="utf-8").replace(
                    "parallel = true\n", ""
                ),
                encoding="utf-8",
            )
            main_spec = pb.read_spec(main_spec_path)
            t = main_spec.targets["main"]
            bad_target = pb.Target(
                t.base_name,
                t.base_size,
                t.base_sha256,
                t.places,
                (pb.Hook(0x1000, "jsr", "foo", parallel=True),),
                t.ptrs,
                t.edits,
                t.symbols,
                release=t.release,
                image_format=t.image_format,
            )
            with self.assertRaisesRegex(
                ValueError, "parallel is only supported on DSP targets"
            ):
                pb.link_target(
                    bad_target,
                    main_spec.root,
                    Path(tmp),
                    None,
                    Path(tmp) / "work",
                )

            # writable_args validation on DSP and non-DSP targets
            spec_path.write_text(
                spec_path.read_text(encoding="utf-8").replace(
                    "parallel = 1", 'parallel = true\nwritable_args = ["A4"]'
                ),
                encoding="utf-8",
            )
            spec = pb.read_spec(spec_path)
            self.assertEqual(spec.targets["dsp"].hooks[0].writable_args, ("A4",))

            spec_path.write_text(
                spec_path.read_text(encoding="utf-8").replace(
                    'writable_args = ["A4"]', 'writable_args = ["B3"]'
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "writable_args: expected one of"):
                pb.read_spec(spec_path)

            spec_path.write_text(
                spec_path.read_text(encoding="utf-8").replace(
                    'writable_args = ["B3"]', 'writable_args = ["A4", "A4"]'
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "duplicate register"):
                pb.read_spec(spec_path)

            main_spec_path.write_text(
                main_spec_path.read_text(encoding="utf-8") + 'writable_args = ["A4"]\n',
                encoding="utf-8",
            )
            with self.assertRaisesRegex(
                ValueError, "writable_args: only supported on DSP targets"
            ):
                pb.read_spec(main_spec_path)

            bad_wa_target = pb.Target(
                t.base_name,
                t.base_size,
                t.base_sha256,
                t.places,
                (pb.Hook(0x1000, "jsr", "foo", writable_args=("A4",)),),
                t.ptrs,
                t.edits,
                t.symbols,
                release=t.release,
                image_format=t.image_format,
            )
            with self.assertRaisesRegex(
                ValueError, "writable_args is only supported on DSP targets"
            ):
                pb.link_target(
                    bad_wa_target,
                    main_spec.root,
                    Path(tmp),
                    None,
                    Path(tmp) / "work",
                )


if __name__ == "__main__":
    unittest.main()
