"""Offline unit tests for tools/check_allocations.py."""

import tempfile
import unittest
from pathlib import Path

from tools.check_allocations import load_upstream, validate_allocations


class AllocationCheckTests(unittest.TestCase):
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
                ("main_ram", 0xFF9000, 0xFF9400),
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
                "idle-multi",
                0x40500,
                128,
                requires=("key-bus",),
                ptrs=((0x40000, "erased"), (0x40080, "erased")),
            )
            validate_allocations([bus, fav, idle], upstream=load_upstream())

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


if __name__ == "__main__":
    unittest.main()
