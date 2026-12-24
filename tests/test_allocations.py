"""Offline unit tests for tools/check_allocations.py."""

import tempfile
import unittest
from pathlib import Path

from tools.check_allocations import load_upstream, validate_allocations
from tools.patchbuild import read_spec


class AllocationCheckTests(unittest.TestCase):
    def test_radio_patches_leave_room_for_acceptance_fixtures(self):
        # The SWR session and stop probes also need scratch bytes. Catch
        # collisions here without needing private firmware to boot RadioSim.
        # badge-probe is a synthetic Badge Bus client fixture tested only
        # without real badge-bus clients (it occupies Badge Bus slots 2 & 3
        # and Lifecycle Bus slot 7). The SWR session probe borrows eco-dim's
        # lifecycle slot and cw-decode's MODS slot. The stop probe borrows
        # cw-decode's lifecycle slot. These are tested in separate images.
        root = Path(__file__).parents[1]
        patch_paths = sorted((root / "patches").glob("*/patch.toml"))
        validate_allocations(patch_paths)

        fixture_paths = sorted((root / "tests/acceptance").glob("*/fixture.toml"))
        non_exclusive_fixtures = [
            p
            for p in fixture_paths
            if p.parent.name
            not in {"badge-probe", "swr-session", "swr-stop", "tx-interrupt"}
        ]
        validate_allocations([*patch_paths, *non_exclusive_fixtures])

        for probes, owners in (
            (("swr-session",), {"eco-dim", "cw-decode"}),
            (("swr-stop", "tx-interrupt"), {"cw-decode"}),
        ):
            fixtures = [
                root / "tests" / "acceptance" / probe / "fixture.toml"
                for probe in probes
            ]
            other_patches = [p for p in patch_paths if p.parent.name not in owners]
            validate_allocations([*other_patches, *non_exclusive_fixtures, *fixtures])

        badge_probe = root / "tests/acceptance/badge-probe/fixture.toml"
        non_badge_clients = [
            p for p in patch_paths if "badge-bus" not in read_spec(p).requires
        ]
        validate_allocations([*non_badge_clients, badge_probe])

    def _make_patch(
        self,
        root,
        name,
        cave_addr,
        cave_size,
        ram_range=None,
        hook_addr=None,
        *,
        requires=(),
        conflicts=(),
        slots_range=None,
        ptrs=(),
    ):
        pdir = root / name
        pdir.mkdir()
        (pdir / "entry.s").write_text(".h8300sx\n.text\n.global _e\n_e:\n\trts\n")
        size_line = f"size = {cave_size}\n" if cave_size is not None else ""
        meta_lines = []
        if requires:
            meta_lines.append(
                "requires = [" + ", ".join(f'"{r}"' for r in requires) + "]"
            )
        if conflicts:
            meta_lines.append(
                "conflicts = [" + ", ".join(f'"{c}"' for c in conflicts) + "]"
            )
        meta_block = ("\n".join(meta_lines) + "\n") if meta_lines else ""
        hook_block = ""
        if hook_addr is not None:
            hook_block = f"""
[[target.main.hook]]
address = {hook_addr:#x}
insn = "jmp"
symbol = "_e"
"""
        ptr_blocks = []
        for addr, over in ptrs:
            ptr_blocks.append(
                f"""
[[target.main.ptr]]
address = {addr:#x}
symbol = "_e"
over = "{over}"
"""
            )
        ptr_block = "".join(ptr_blocks)
        alloc_parts = []
        if ram_range:
            alloc_parts.append(
                f"""
[[allocations.main_ram]]
start = {ram_range[0]:#x}
end = {ram_range[1]:#x}
note = "test"
"""
            )
        if slots_range:
            alloc_parts.append(
                f"""
[[allocations.main_slots]]
start = {slots_range[0]:#x}
end = {slots_range[1]:#x}
note = "slots"
"""
            )
        alloc_block = ("\n[allocations]" + "".join(alloc_parts)) if alloc_parts else ""
        spec = pdir / "patch.toml"
        spec.write_text(
            f"""name = "{name}"
version = "0.1"
note = "fixture"
{meta_block}
[target.main]
release = "01-10"

[[target.main.place]]
address = {cave_addr:#x}
sources = ["entry.s"]
over = "erased"
{size_line}{hook_block}{ptr_block}{alloc_block}
""",
            encoding="utf-8",
        )
        return spec

    def test_sweep_can_only_import_matching_provider_symbols(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            provider = self._make_patch(
                root, "function-pages", 0x49000, 32, (0xFF9050, 0xFF9054)
            )
            provider.write_text(
                provider.read_text() + "\n[target.main.symbols]\nfp_active = 0xff9050\n"
            )
            client = self._make_patch(
                root, "swr-sweep", 0x4C000, 32, requires=("function-pages",)
            )
            valid = (
                client.read_text() + "\n[target.main.symbols]\nfp_active = 0xff9050\n"
            )
            client.write_text(valid)
            validate_allocations([provider, client])
            for bad in (
                valid.replace("9050", "9051"),
                valid.replace('"function-pages"', ""),
            ):
                client.write_text(bad)
                with self.assertRaisesRegex(ValueError, "fp_active"):
                    validate_allocations([provider, client])

    def test_softkey_pages_reads_only_the_optional_grid_count(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            client = self._make_patch(root, "softkey-pages", 0x46C00, 32)
            valid = (
                client.read_text() + "\n[target.main.symbols]\nfp_count = 0xff9052\n"
            )
            client.write_text(valid)
            validate_allocations([client])
            grid = self._make_patch(
                root, "function-pages", 0x49000, 32, (0xFF9050, 0xFF9054)
            )
            grid.write_text(
                grid.read_text() + "\n[target.main.symbols]\nfp_count = 0xff9051\n"
            )
            with self.assertRaisesRegex(ValueError, "fp_count"):
                validate_allocations([client, grid])
            for bad in (
                valid.replace("9052", "9051"),
                valid.replace("count", "cursor"),
            ):
                client.write_text(bad)
                with self.assertRaisesRegex(ValueError, "fp_"):
                    validate_allocations([client])

    def test_menu_favorites_modekeys_inputs_require_exact_upstream_storage(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            spec = self._make_patch(root, "menu-favorites", 0x40600, 32)
            base = spec.read_text() + "\n[target.main.symbols]\n"
            valid = base + "modekeys_magic = 0xff8f0a\n"
            spec.write_text(valid)
            validate_allocations([spec])
            upstream = load_upstream()
            rows = upstream["main_ram"]
            magic = next(row for row in rows if row["start"] == 0xFF8F0A)
            others = [row for row in rows if row != magic]
            for replacement in (
                [],
                [{**magic, "patch": "other"}],
                [{**magic, "end": 0xFF8F0B}],
            ):
                with self.assertRaisesRegex(ValueError, "modekeys_magic"):
                    validate_allocations(
                        [spec], {**upstream, "main_ram": others + replacement}
                    )
            for bad in (
                valid.replace("8f0a", "8f0c"),
                valid.replace("magic", "scratch"),
            ):
                spec.write_text(bad)
                with self.assertRaisesRegex(ValueError, "modekeys_"):
                    validate_allocations([spec])
            other = self._make_patch(root, "other", 0x40700, 32)
            other.write_text(valid)
            with self.assertRaisesRegex(ValueError, "scratch symbol modekeys_magic"):
                validate_allocations([other])

    def test_bus_registry(self):
        providers = [
            Path(__file__).parents[1] / "patches" / name / "patch.toml"
            for name in ("lifecycle-bus", "scratch-bus")
        ]
        lifecycle = "[lifecycle]\nabi = 1\nslot = 1\n"
        workspace = "[workspace]\nabi = 1\nowner_id = 1\nsize = 44\n"
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            a = self._make_patch(
                root,
                "first",
                0x49000,
                32,
                requires=("lifecycle-bus", "scratch-bus"),
                ptrs=((0x48204, "erased"),),
            )
            base = a.read_text()
            valid = base + lifecycle + workspace
            a.write_text(valid)
            validate_allocations([*providers, a])
            for bad, error in [
                (base, "missing lifecycle"),
                (base + lifecycle, "missing workspace"),
                (valid.replace(', "scratch-bus"', ""), "both providers"),
                (valid.replace("slot = 1", "slot = 0"), "slot 0"),
                (valid.replace("slot = 1", "slot = 8"), "lifecycle ABI"),
                (valid.replace("slot = 1", "slot = 2"), "matching callback"),
                (valid.replace("abi = 1", "abi = 2", 1), "lifecycle ABI"),
                (
                    base + lifecycle + workspace.replace("abi = 1", "abi = 2"),
                    "workspace ABI",
                ),
                (valid.replace("size = 44", "size = 97"), "workspace ABI"),
                (valid.replace("size = 44", "size = 0"), "workspace ABI"),
                (valid.replace("owner_id = 1", "owner_id = 255"), "workspace ABI"),
                (valid.replace("size = 44", "size = true"), "integer"),
                (
                    valid + "[[allocations.main_ram]]\nstart=0xff909c\nend=0xff909e\n",
                    "overlap",
                ),
            ]:
                with (
                    self.subTest(error=error),
                    self.assertRaisesRegex(ValueError, error),
                ):
                    a.write_text(bad)
                    validate_allocations([*providers, a])
            a.write_text(valid)
            b = self._make_patch(
                root,
                "second",
                0x49100,
                32,
                requires=("lifecycle-bus", "scratch-bus"),
                ptrs=((0x48208, "erased"),),
            )
            second = (
                b.read_text() + lifecycle.replace("slot = 1", "slot = 2") + workspace
            )
            b.write_text(
                second.replace("slot = 2", "slot = 1").replace("0x48208", "0x48204")
            )
            with self.assertRaisesRegex(ValueError, "slot 1 already"):
                validate_allocations([*providers, a, b])
            b.write_text(second)
            with self.assertRaisesRegex(ValueError, "owner ID already"):
                validate_allocations([*providers, a, b])
            b.write_text(second.replace("owner_id = 1", "owner_id = 2"))
            validate_allocations([*providers, a, b])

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

    def test_upstream_rom_hooks_guard_both_boards_and_partial_edits(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = self._make_patch(Path(tmp), "demo", 0x40000, 2, hook_addr=0xCE88)
            with self.assertRaisesRegex(ValueError, "main_hooks: overlap.*bandupdown"):
                validate_allocations([spec])
            for board, release, addr in (
                ("main", "01-10", 0x192DC),
                ("panel", "01-01", 0x5A75),
            ):
                spec.write_text(f'''name = "demo"
version = "1"
note = "test"
[target.{board}]
release = "{release}"
[[target.{board}.bytes]]
address = {addr}
hex = "01"
''')
                with self.assertRaisesRegex(ValueError, f"{board}_hooks: overlap"):
                    validate_allocations([spec])

    def test_experimental_arenas_and_scratch_symbols(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = self._make_patch(Path(tmp), "demo", 0x40000, 2)
            base = spec.read_text()
            for bucket, lo, hi in (
                ("fram", 0x5800, 0x6000),
                ("main_ram", 0xFF8F40, 0xFFB000),
            ):
                for start in (lo - 1, hi - 1):
                    spec.write_text(
                        base
                        + f"\n[[allocations.{bucket}]]\nstart = {start}\nend = {start + 2}\n"
                    )
                    # Isolate the arena boundary from the relocated scope RAM.
                    with self.assertRaisesRegex(ValueError, "outside arena"):
                        validate_allocations(
                            [spec], {**load_upstream(), "main_ram": []}
                        )
            for addr in (0xFF8F00, 0xFF9002, 0xFFBFDF):
                spec.write_text(
                    base + f"\n[target.main.symbols]\nscratch = {addr}\n"
                    "[[allocations.main_ram]]\nstart = 0xff9000\nend = 0xff9002\n"
                )
                with self.assertRaisesRegex(ValueError, "scratch symbol"):
                    validate_allocations([spec])

    def test_accepts_disjoint_high_cave_and_ram(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(Path(tmp), "mod_a", 0x40000, 64, (0xFF9000, 0xFF9004))
            b = self._make_patch(Path(tmp), "mod_b", 0x40040, 64, (0xFF9004, 0xFF9008))
            counts = validate_allocations([a, b], upstream=load_upstream())
            self.assertGreaterEqual(counts["main_cave"], 18)

    def test_rejects_erased_cave_without_explicit_size(self):
        with tempfile.TemporaryDirectory() as tmp:
            spec = self._make_patch(Path(tmp), "unsized", 0x2F5FE, None)
            with self.assertRaisesRegex(ValueError, "must set an explicit size"):
                validate_allocations([spec], upstream=load_upstream())

    def test_rejects_overlapping_hooks_across_patches(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(Path(tmp), "mod_a", 0x40000, 64, hook_addr=0x00CF8C)
            b = self._make_patch(Path(tmp), "mod_b", 0x40040, 64, hook_addr=0x00CF8E)
            with self.assertRaisesRegex(ValueError, "main_hooks: overlap"):
                validate_allocations([a, b], upstream=load_upstream())

    def test_allows_disjoint_erased_ptrs_inside_required_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp),
                "key-bus",
                0x40280,
                128,
                hook_addr=0x00CF28,
                slots_range=(0x40000, 0x40280),
            )
            fav = self._make_patch(
                Path(tmp),
                "menu-favorites",
                0x40400,
                128,
                requires=("key-bus",),
                ptrs=((0x40008, "erased"), (0x4000C, "erased")),
            )
            idle = self._make_patch(
                Path(tmp),
                "shift-multi",
                0x40500,
                128,
                requires=("key-bus",),
                ptrs=((0x40000, "erased"), (0x40080, "erased")),
            )
            validate_allocations([bus, fav, idle], upstream=load_upstream())

    def test_rejects_pointer_split_across_two_key_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp), "key-bus", 0x40280, 128, slots_range=(0x40000, 0x40280)
            )
            client = self._make_patch(
                Path(tmp),
                "client",
                0x40400,
                64,
                requires=("key-bus",),
                ptrs=((0x40002, "erased"),),
            )
            with self.assertRaisesRegex(ValueError, "not aligned to a 4-byte slot"):
                validate_allocations([bus, client])

    def test_rejects_erased_ptr_in_slots_without_requires(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp), "key-bus", 0x40280, 128, slots_range=(0x40000, 0x40280)
            )
            rogue = self._make_patch(
                Path(tmp), "rogue-mod", 0x40400, 64, ptrs=((0x40008, "erased"),)
            )
            with self.assertRaisesRegex(ValueError, "not listed in requires"):
                validate_allocations([bus, rogue], upstream=load_upstream())

    def test_rejects_colliding_erased_ptrs_in_same_slot(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp), "key-bus", 0x40280, 128, slots_range=(0x40000, 0x40280)
            )
            a = self._make_patch(
                Path(tmp),
                "mod-a",
                0x40400,
                64,
                requires=("key-bus",),
                ptrs=((0x40008, "erased"),),
            )
            b = self._make_patch(
                Path(tmp),
                "mod-b",
                0x40500,
                64,
                requires=("key-bus",),
                ptrs=((0x40008, "erased"),),
            )
            with self.assertRaisesRegex(ValueError, "main_ptrs: overlap"):
                validate_allocations([bus, a, b], upstream=load_upstream())

    def test_rejects_place_overlapping_reserved_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp), "key-bus", 0x40280, 128, slots_range=(0x40000, 0x40280)
            )
            bad = self._make_patch(
                Path(tmp), "bad-cave", 0x40100, 64, requires=("key-bus",)
            )
            with self.assertRaisesRegex(ValueError, "main_cave: overlap"):
                validate_allocations([bus, bad], upstream=load_upstream())

    def test_allows_symmetric_conflicts_and_rejects_asymmetric(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(
                Path(tmp),
                "alt-a",
                0x40000,
                64,
                hook_addr=0x00CF8C,
                conflicts=("alt-b",),
            )
            b = self._make_patch(
                Path(tmp),
                "alt-b",
                0x40000,
                64,
                hook_addr=0x00CF8C,
                conflicts=("alt-a",),
            )
            validate_allocations([a, b], upstream=load_upstream())

        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(Path(tmp), "alt-a", 0x40000, 64, conflicts=("alt-b",))
            b = self._make_patch(Path(tmp), "alt-b", 0x40100, 64)
            with self.assertRaisesRegex(ValueError, "does not declare conflict"):
                validate_allocations([a, b], upstream=load_upstream())

    def test_rejects_erased_ptr_colliding_with_bytes_or_stock_ptr(self):
        with tempfile.TemporaryDirectory() as tmp:
            bus = self._make_patch(
                Path(tmp), "key-bus", 0x40280, 128, slots_range=(0x40000, 0x40280)
            )
            a = self._make_patch(
                Path(tmp),
                "mod-a",
                0x40400,
                64,
                requires=("key-bus",),
                ptrs=((0x40008, "erased"),),
            )
            b = self._make_patch(
                Path(tmp),
                "mod-b",
                0x40500,
                64,
                ptrs=((0x40008, "stock"),),
            )
            with self.assertRaisesRegex(ValueError, "main_hooks: overlap"):
                validate_allocations([bus, a, b], upstream=load_upstream())

        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(
                Path(tmp), "mod-a", 0x40400, 64, ptrs=((0x40300, "erased"),)
            )
            b = self._make_patch(
                Path(tmp), "mod-b", 0x40500, 64, ptrs=((0x40300, "stock"),)
            )
            with self.assertRaisesRegex(ValueError, "main_ptrs: overlap"):
                validate_allocations([a, b], upstream=load_upstream())

    def test_allows_conflicting_alternative_straddling_other_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(
                Path(tmp),
                "alt-a",
                0x40280,
                64,
                slots_range=(0x40000, 0x40010),
                conflicts=("alt-b",),
            )
            b = self._make_patch(
                Path(tmp),
                "alt-b",
                0x40400,
                64,
                ptrs=((0x4000E, "erased"),),
                conflicts=("alt-a",),
            )
            validate_allocations([a, b], upstream=load_upstream())

    def test_upstream_hook_overlap_requires_declared_conflict(self):
        with tempfile.TemporaryDirectory() as tmp:
            ok = self._make_patch(
                Path(tmp),
                "hybrid-ok",
                0x40000,
                32,
                hook_addr=0x15EE,
                conflicts=("modekeys",),
            )
            validate_allocations([ok], upstream=load_upstream())
            bad_hook = self._make_patch(
                Path(tmp),
                "hybrid-no-conflict",
                0x40100,
                32,
                hook_addr=0x15EE,
            )
            with self.assertRaisesRegex(ValueError, "main_hooks: overlap.*modekeys"):
                validate_allocations([bad_hook], upstream=load_upstream())
            bad_cave = self._make_patch(
                Path(tmp),
                "hybrid-cave-clash",
                0x2F600,
                32,
                conflicts=("modekeys",),
            )
            with self.assertRaisesRegex(ValueError, "main_cave: overlap"):
                validate_allocations([bad_cave], upstream=load_upstream())

    def test_rejects_unknown_requires_and_cycles(self):
        with tempfile.TemporaryDirectory() as tmp:
            orphan = self._make_patch(
                Path(tmp), "orphan-mod", 0x40000, 64, requires=("missing-bus",)
            )
            with self.assertRaisesRegex(ValueError, "requires unknown patch"):
                validate_allocations([orphan], upstream=load_upstream())

        with tempfile.TemporaryDirectory() as tmp:
            a = self._make_patch(Path(tmp), "cyc-a", 0x40000, 64, requires=("cyc-b",))
            b = self._make_patch(Path(tmp), "cyc-b", 0x40100, 64, requires=("cyc-a",))
            with self.assertRaisesRegex(ValueError, "dependency cycle"):
                validate_allocations([a, b], upstream=load_upstream())

    def test_fram_access_validation(self):
        def make_fram_patch(root, name, fram_block):
            pdir = root / name
            pdir.mkdir()
            (pdir / "entry.s").write_text(".h8300sx\n.text\n.global _e\n_e:\n\trts\n")
            spec = pdir / "patch.toml"
            spec.write_text(
                f"""name = "{name}"
version = "0.1"
note = "fixture"

[allocations]
{fram_block}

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
            return spec

        # Valid: stock write + upstream read alongside exclusive experimental FRAM.
        with tempfile.TemporaryDirectory() as tmp:
            ok = make_fram_patch(
                Path(tmp),
                "fram-ok",
                """[[allocations.fram]]
start = 0x5810
end = 0x5820
note = "owned"

[[allocations.fram_access]]
start = 0x016e
end = 0x0171
access = "write"
note = "stock sync"

[[allocations.fram_access]]
start = 0x5600
end = 0x560e
access = "read"
note = "legacy read"
""",
            )
            validate_allocations([ok], upstream=load_upstream())

        # Reject: write intersecting experimental_fram arena.
        with tempfile.TemporaryDirectory() as tmp:
            bad = make_fram_patch(
                Path(tmp),
                "fram-exp-write",
                """[[allocations.fram_access]]
start = 0x5900
end = 0x5910
access = "write"
note = "wrong bucket"
""",
            )
            with self.assertRaisesRegex(ValueError, "experimental_fram"):
                validate_allocations([bad], upstream=load_upstream())

        # Reject: write colliding with upstream allocated FRAM (modekeys 0x5600..0x560e).
        with tempfile.TemporaryDirectory() as tmp:
            bad = make_fram_patch(
                Path(tmp),
                "fram-upstream-write",
                """[[allocations.fram_access]]
start = 0x5600
end = 0x5602
access = "rw"
note = "clobbers upstream"
""",
            )
            with self.assertRaisesRegex(ValueError, "collides with allocated fram"):
                validate_allocations([bad], upstream=load_upstream())

        # Reject: overlapping own allocations.fram.
        with tempfile.TemporaryDirectory() as tmp:
            bad = make_fram_patch(
                Path(tmp),
                "fram-own-overlap",
                """[[allocations.fram]]
start = 0x5810
end = 0x5820
note = "owned"

[[allocations.fram_access]]
start = 0x5818
end = 0x5820
access = "read"
note = "redundant"
""",
            )
            with self.assertRaisesRegex(ValueError, "overlaps own allocations.fram"):
                validate_allocations([bad], upstream=load_upstream())

    def test_menu_items_require_parity_and_unique_numbers(self):
        def make_provider(root):
            pdir = root / "menu-bus"
            pdir.mkdir()
            (pdir / "entry.s").write_text(".h8300sx\n.text\n.global _e\n_e:\n\trts\n")
            spec = pdir / "patch.toml"
            spec.write_text(
                """name = "menu-bus"
version = "0.1.0"
bus_abi = 1
note = "provider"

[[allocations.main_slots]]
start = 0x51000
end = 0x51180
note = "slots"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x51184
sources = ["entry.s"]
over = "erased"
size = 2
""",
                encoding="utf-8",
            )
            return spec

        def make_consumer(root, slug, cave, extra_toml):
            pdir = root / slug
            pdir.mkdir()
            (pdir / "entry.s").write_text(".h8300sx\n.text\n.global _e\n_e:\n\trts\n")
            spec = pdir / "patch.toml"
            spec.write_text(
                f"""name = "{slug}"
version = "0.1.0"
note = "consumer"
requires = ["menu-bus"]
{extra_toml}
[target.main]
release = "01-10"

[[target.main.place]]
address = {cave:#x}
sources = ["entry.s"]
over = "erased"
size = 2
""",
                encoding="utf-8",
            )
            return spec

        # Valid consumer passes.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bus = make_provider(root)
            c = make_consumer(
                root,
                "mod-a",
                0x52000,
                """
[[menu_items]]
menu = "19-01"
descriptor = "_e"
title = "MOD A"
kind = "bool"
default = 0
summary = "Toggle mod A."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
""",
            )
            validate_allocations([bus, c], upstream=load_upstream())

        # Missing [[menu_items]] for an erased ptr in 0x51000..0x51180 fails.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bus = make_provider(root)
            c = make_consumer(
                root,
                "mod-a",
                0x52000,
                """
[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
""",
            )
            with self.assertRaisesRegex(
                ValueError, "requires matching \\[\\[menu_items\\]\\]"
            ):
                validate_allocations([bus, c], upstream=load_upstream())

        # Mismatched menu number vs ptr address fails.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bus = make_provider(root)
            c = make_consumer(
                root,
                "mod-a",
                0x52000,
                """
[[menu_items]]
menu = "19-02"
descriptor = "_e"
title = "MOD A"
kind = "bool"
default = 0
summary = "Wrong slot."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
""",
            )
            with self.assertRaisesRegex(ValueError, "must match erased"):
                validate_allocations([bus, c], upstream=load_upstream())

        # Duplicate menu number across two patches fails.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bus = make_provider(root)
            body = """
[[menu_items]]
menu = "19-01"
descriptor = "_e"
title = "DUP"
kind = "bool"
default = 0
summary = "Duplicate."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
"""
            a = make_consumer(root, "mod-a", 0x52000, body)
            b = make_consumer(root, "mod-b", 0x52100, body)
            with self.assertRaisesRegex(
                ValueError, "duplicate Menu Bus item number: 19-01"
            ):
                validate_allocations([bus, a, b], upstream=load_upstream())

    def test_dsp_l2_cave_ram_and_scope_hook_collision_checks(self):
        def make_dsp(
            root, name, cave_addr, cave_size, *, hook_addr=0x11815170, ram=None
        ):
            pdir = root / name
            pdir.mkdir()
            (pdir / "dsp_entry.s").write_text(
                "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
                encoding="utf-8",
            )
            ram_block = ""
            if ram is not None:
                ram_block = (
                    "\n[allocations]\n[[allocations.dsp_l2_ram]]\n"
                    f'start = {ram[0]:#x}\nend = {ram[1]:#x}\nnote = "scratch"\n'
                )
            spec = pdir / "patch.toml"
            spec.write_text(
                f"""name = "{name}"
version = "0.1.0"
note = "dsp fixture"
{ram_block}
[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = {cave_addr:#x}
sources = ["dsp_entry.s"]
over = "erased"
size = {cave_size}

[[target.dsp.hook]]
address = {hook_addr:#x}
insn = "b"
symbol = "dsp_entry"
""",
                encoding="utf-8",
            )
            return spec

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ok = make_dsp(root, "dsp-ok", 0x1183E000, 32, ram=(0x11838000, 0x11838020))
            counts = validate_allocations([ok], upstream=load_upstream())
            self.assertGreaterEqual(counts["dsp_l2_cave"], 3)
            self.assertGreaterEqual(counts["dsp_l2_ram"], 2)

            # Reject collision with ft891_scope DSP hook at 0x1180EB24
            clash_hook = make_dsp(
                root, "dsp-hook-clash", 0x1183E100, 32, hook_addr=0x1180EB24
            )
            with self.assertRaisesRegex(ValueError, "dsp_hooks: overlap.*scope"):
                validate_allocations([clash_hook], upstream=load_upstream())

            # Reject DSP cave outside experimental_dsp_l2_cave (inside ft891_scope cave)
            clash_cave = make_dsp(root, "dsp-cave-clash", 0x1183F000, 32)
            with self.assertRaisesRegex(ValueError, "dsp_l2_cave.*outside arena"):
                validate_allocations([clash_cave], upstream=load_upstream())

            # Reject DSP RAM colliding with ft891_scope buffers at 0x1183A000
            clash_ram = make_dsp(
                root, "dsp-ram-clash", 0x1183E200, 32, ram=(0x1183A000, 0x1183A040)
            )
            with self.assertRaisesRegex(ValueError, "dsp_l2_ram: overlap"):
                validate_allocations([clash_ram], upstream=load_upstream())

            # Reject cumulative co-installable DSP sections exceeding 131,072 B with ft891_scope
            # FT891_SCOPE_DAT_SIZE (127,988) + (8 + 1600) + (8 + 1600) = 131,204 > 131,072
            big_a = make_dsp(root, "dsp-big-a", 0x1183D000, 1600, hook_addr=0x11815170)
            big_b = make_dsp(root, "dsp-big-b", 0x1183D800, 1600, hook_addr=0x11815180)
            validate_allocations([big_a], upstream=load_upstream())
            with self.assertRaisesRegex(ValueError, "dsp_dat_budget.*2-sector NOR"):
                validate_allocations([big_a, big_b], upstream=load_upstream())

            # Mutually conflicting DSP patches do not stack together so budget check passes
            big_a.write_text(
                big_a.read_text().replace(
                    'note = "dsp fixture"',
                    'note = "dsp fixture"\nconflicts = ["dsp-big-b"]',
                ),
                encoding="utf-8",
            )
            big_b.write_text(
                big_b.read_text().replace(
                    'note = "dsp fixture"',
                    'note = "dsp fixture"\nconflicts = ["dsp-big-a"]',
                ),
                encoding="utf-8",
            )
            validate_allocations([big_a, big_b], upstream=load_upstream())

            # Scope-conflicting 3,204-byte cave passes (124,260 + 3,212 <= 131,072),
            # whereas exceeding stock 2-sector ceiling still fails.
            solo_ok = make_dsp(
                root, "dsp-solo-ok", 0x1183D000, 3204, hook_addr=0x11815190
            )
            solo_ok.write_text(
                solo_ok.read_text().replace(
                    'note = "dsp fixture"',
                    'note = "dsp fixture"\nconflicts = ["scope"]',
                ),
                encoding="utf-8",
            )
            validate_allocations([solo_ok], upstream=load_upstream())

            solo_too_big = make_dsp(
                root, "dsp-solo-big", 0x1183D000, 6812, hook_addr=0x118151A0
            )
            solo_too_big.write_text(
                solo_too_big.read_text().replace(
                    'note = "dsp fixture"',
                    'note = "dsp fixture"\nconflicts = ["scope"]',
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "dsp_dat_budget.*stock DSP image"):
                validate_allocations([solo_too_big], upstream=load_upstream())

    def test_optional_function_pages_action_without_requires(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fp = self._make_patch(
                root,
                "function-pages",
                0x49020,
                32,
                slots_range=(0x49E80, 0x49E98),
            )
            fp.write_text(
                fp.read_text()
                + """
[[allocations.main_slots]]
start = 0x49e00
end = 0x49e68
note = "descriptors"
""",
                encoding="utf-8",
            )
            # Optional MODS tool with [[actions]] does not need requires = ["function-pages"].
            opt = self._make_patch(
                root, "opt-tool", 0x43180, 32, ptrs=((0x49E80, "erased"),)
            )
            opt.write_text(
                opt.read_text()
                + """
[[actions]]
type = "tool"
id = "OPT"
label = "OPT"
assignable = true
code = 0xaf
callback = "_e"
""",
                encoding="utf-8",
            )
            validate_allocations([fp, opt], upstream=load_upstream())

            # Without [[actions]], an erased ptr in function-pages slots is still rejected.
            rogue = self._make_patch(
                root, "rogue-tool", 0x43200, 32, ptrs=((0x49E84, "erased"),)
            )
            with self.assertRaisesRegex(ValueError, "not listed in requires"):
                validate_allocations([fp, rogue], upstream=load_upstream())


if __name__ == "__main__":
    unittest.main()
