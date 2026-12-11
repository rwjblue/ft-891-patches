"""Verify patches/*/patch.toml never collide with fventuri/891flash or each other."""

import sys
import tomllib
from pathlib import Path

from tools.patchbuild import HOOK_SIZE, PTR_SIZE, read_spec

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM_PATH = ROOT / "data" / "upstream-allocations.toml"
PATCHES_DIR = ROOT / "patches"


def load_upstream(path=UPSTREAM_PATH):
    with Path(path).open("rb") as f:
        return tomllib.load(f)


def _owner_slug(owner):
    for prefix in ("patch:", "slots:"):
        if owner.startswith(prefix):
            return owner[len(prefix) :]
    return None


def check_no_overlaps(entries, kind, *, allowed_conflicts=frozenset()):
    ordered = sorted(entries, key=lambda item: (item[0], item[1]))
    active = []
    for start, end, owner in ordered:
        if end <= start:
            raise ValueError(
                f"{kind}: invalid empty span [{start:#x}, {end:#x}) in {owner}"
            )
        active = [(a_end, a_owner) for a_end, a_owner in active if a_end > start]
        slug = _owner_slug(owner)
        for a_end, a_owner in active:
            a_slug = _owner_slug(a_owner)
            if (
                slug is not None
                and a_slug is not None
                and slug != a_slug
                and (slug, a_slug) in allowed_conflicts
            ):
                continue
            raise ValueError(
                f"{kind}: overlap [{start:#x}, {end:#x}) ({owner}) "
                f"collides with prior span ending {a_end:#x} ({a_owner})"
            )
        active.append((end, owner))


def _validate_dependencies(specs_by_slug):
    for slug, spec in specs_by_slug.items():
        for dep in spec.requires:
            if dep not in specs_by_slug:
                raise ValueError(
                    f"requires: patch:{slug} requires unknown patch {dep!r}"
                )

    state = {}

    def visit(slug, stack):
        mark = state.get(slug, 0)
        if mark == 2:
            return
        if mark == 1:
            cycle = " -> ".join([*stack[stack.index(slug) :], slug])
            raise ValueError(f"requires: dependency cycle detected: {cycle}")
        state[slug] = 1
        stack.append(slug)
        for dep in specs_by_slug[slug].requires:
            visit(dep, stack)
        stack.pop()
        state[slug] = 2

    for slug in specs_by_slug:
        visit(slug, [])

    allowed_conflicts = set()
    for slug, spec in specs_by_slug.items():
        for other in spec.conflicts:
            if other in specs_by_slug and slug not in specs_by_slug[other].conflicts:
                raise ValueError(
                    f"conflicts: patch:{slug} declares conflict with patch:{other}, "
                    f"but patch:{other} does not declare conflict with patch:{slug}"
                )
            allowed_conflicts.add((slug, other))
            allowed_conflicts.add((other, slug))
    return frozenset(allowed_conflicts)


def validate_allocations(patch_specs, upstream=None):
    if upstream is None:
        upstream = load_upstream()
    arenas = upstream["arenas"]

    specs_by_slug = {}
    for spec_path in sorted(patch_specs):
        slug = Path(spec_path).parent.name
        if slug in specs_by_slug:
            raise ValueError(f"duplicate patch directory slug {slug!r}")
        specs_by_slug[slug] = read_spec(spec_path)

    allowed_conflicts = _validate_dependencies(specs_by_slug)

    def upstream_spans(kind):
        return [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get(kind, [])
        ]

    buckets = {
        kind: upstream_spans(kind)
        for kind in ("main_cave", "panel_cave", "main_ram", "fram")
    }
    flash_hooks = {kind: upstream_spans(kind) for kind in ("main_hooks", "panel_hooks")}
    slot_tables: dict[str, list[tuple[int, int, str]]] = {
        "main": [],
        "panel": [],
    }
    erased_ptrs: dict[str, list[tuple[int, int, str, tuple[str, ...]]]] = {
        "main": [],
        "panel": [],
    }

    for slug, spec in specs_by_slug.items():
        label = f"patch:{slug}"
        for board, slots in (
            ("main", spec.allocations.main_slots),
            ("panel", spec.allocations.panel_slots),
        ):
            key = f"{board}_cave"
            lo, hi = arenas[key]
            for claim in slots:
                if claim.start < lo or claim.end > hi:
                    raise ValueError(
                        f"{key}: slots:{slug} [{claim.start:#x}, {claim.end:#x}) "
                        f"outside arena [{lo:#x}, {hi:#x})"
                    )
                buckets[key].append((claim.start, claim.end, f"slots:{slug}"))
                slot_tables[board].append((claim.start, claim.end, slug))

        for board, target in spec.targets.items():
            key = f"{board}_cave"
            hook_key = f"{board}_hooks"
            lo, hi = arenas[key]
            if board == "main":
                for symbol, address in target.symbols.items():
                    if 0xFF8F00 <= address < 0xFFBFE0 and not any(
                        c.start <= address < c.end for c in spec.allocations.main_ram
                    ):
                        raise ValueError(
                            f"{label}: scratch symbol {symbol} at {address:#x} "
                            "is not declared in allocations.main_ram"
                        )
            for place in target.places:
                if place.over == "erased":
                    if place.size is None:
                        raise ValueError(
                            f"{key}: {label} cave at {place.address:#x} must set an "
                            f"explicit size for allocation checking"
                        )
                    end = place.address + place.size
                    if place.address < lo or end > hi:
                        raise ValueError(
                            f"{key}: {label} cave [{place.address:#x}, {end:#x}) "
                            f"outside arena [{lo:#x}, {hi:#x})"
                        )
                    buckets[key].append((place.address, end, label))
                elif place.size is not None:
                    flash_hooks[hook_key].append(
                        (place.address, place.address + place.size, label)
                    )
                else:
                    raise ValueError(
                        f"{hook_key}: {label} stock placement at {place.address:#x} "
                        f"must set an explicit size for allocation checking"
                    )
            for hook in target.hooks:
                flash_hooks[hook_key].append(
                    (hook.address, hook.address + HOOK_SIZE, label)
                )
            for ptr in target.ptrs:
                end = ptr.address + PTR_SIZE
                if ptr.over == "erased":
                    if ptr.address < lo or end > hi:
                        raise ValueError(
                            f"{key}: {label} erased ptr [{ptr.address:#x}, {end:#x}) "
                            f"outside arena [{lo:#x}, {hi:#x})"
                        )
                    erased_ptrs[board].append((ptr.address, end, slug, spec.requires))
                else:
                    flash_hooks[hook_key].append((ptr.address, end, label))
            for edit in target.edits:
                flash_hooks[hook_key].append(
                    (edit.address, edit.address + len(edit.data), label)
                )
        for claim in spec.allocations.main_ram:
            buckets["main_ram"].append((claim.start, claim.end, label))
        for claim in spec.allocations.fram:
            buckets["fram"].append((claim.start, claim.end, label))

    for kind, items in (*buckets.items(), *flash_hooks.items()):
        check_no_overlaps(items, kind, allowed_conflicts=allowed_conflicts)

    for kind in ("main_ram", "fram"):
        lo, hi = arenas[f"experimental_{kind}"]
        for start, end, owner in buckets[kind]:
            if owner.startswith("patch:") and (start < lo or end > hi):
                raise ValueError(
                    f"{kind}: {owner} [{start:#x}, {end:#x}) outside arena [{lo:#x}, {hi:#x})"
                )

    for board in ("main", "panel"):
        key = f"{board}_cave"
        hook_key = f"{board}_hooks"
        if flash_hooks[hook_key]:
            check_no_overlaps(
                [*buckets[key], *flash_hooks[hook_key]],
                hook_key,
                allowed_conflicts=allowed_conflicts,
            )
        non_slot_caves = [
            item for item in buckets[key] if not item[2].startswith("slots:")
        ]
        ptr_entries = []
        for start, end, slug, requires in erased_ptrs[board]:
            label = f"patch:{slug}"
            for slot_start, slot_end, provider in slot_tables[board]:
                if (slug, provider) in allowed_conflicts:
                    continue
                if start < slot_end and end > slot_start:
                    if start < slot_start or end > slot_end:
                        raise ValueError(
                            f"{key}: {label} erased ptr [{start:#x}, {end:#x}) "
                            f"straddles reserved slots [{slot_start:#x}, {slot_end:#x}) "
                            f"of patch:{provider}"
                        )
                    if provider != slug and provider not in requires:
                        raise ValueError(
                            f"{key}: {label} erased ptr [{start:#x}, {end:#x}) "
                            f"falls inside reserved slots of patch:{provider}, "
                            f"which is not listed in requires"
                        )
            ptr_entries.append((start, end, label))
        if ptr_entries:
            check_no_overlaps(
                [*non_slot_caves, *flash_hooks[hook_key], *ptr_entries],
                f"{board}_ptrs",
                allowed_conflicts=allowed_conflicts,
            )

    return {kind: len(items) for kind, items in buckets.items()}


def main():
    specs = sorted(PATCHES_DIR.glob("*/patch.toml"))
    counts = validate_allocations(specs)
    summary = ", ".join(f"{k}={v}" for k, v in counts.items())
    print(f"Allocation check passed ({len(specs)} patch specs; {summary})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
