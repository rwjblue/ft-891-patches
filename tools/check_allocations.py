"""Verify patches/*/patch.toml never collide with fventuri/891flash or each other.

Compatibility module retained for unmigrated Python acceptance/bench_kit/sweep_fixture
callers until Tier 3 ports to TypeScript (canonical implementation: tools/check-allocations.ts).
"""

import sys
import tomllib
from pathlib import Path

from tools.c674x import (
    DSP_TWO_SECTOR_CEILING,
    FT891_SCOPE_DAT_SIZE,
    STOCK_DSP_DAT_SIZE,
)
from tools.patchbuild import (
    HOOK_SIZE,
    LIFECYCLE_TABLE,
    MENU_BUS_TABLE,
    PTR_SIZE,
    read_spec,
    validate_actions,
    validate_menu_items,
)

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM_PATH = ROOT / "data" / "upstream-allocations.toml"
PATCHES_DIR = ROOT / "patches"


def load_upstream(path=UPSTREAM_PATH):
    with Path(path).open("rb") as f:
        return tomllib.load(f)


def _owner_slug(owner, *, include_upstream=False):
    prefixes = (
        ("patch:", "slots:", "upstream:") if include_upstream else ("patch:", "slots:")
    )
    for prefix in prefixes:
        if owner.startswith(prefix):
            return owner[len(prefix) :]
    return None


def check_no_overlaps(
    entries, kind, *, allowed_conflicts=frozenset(), include_upstream=False
):
    ordered = sorted(entries, key=lambda item: (item[0], item[1]))
    active = []
    for start, end, owner in ordered:
        if end <= start:
            raise ValueError(
                f"{kind}: invalid empty span [{start:#x}, {end:#x}) in {owner}"
            )
        active = [(a_end, a_owner) for a_end, a_owner in active if a_end > start]
        slug = _owner_slug(owner, include_upstream=include_upstream)
        for a_end, a_owner in active:
            a_slug = _owner_slug(a_owner, include_upstream=include_upstream)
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


def _validate_bus_clients(specs):
    # ABI 1: one ordered table. Client claims are logical, not additional
    # physical RAM allocations. Only the providers own those ranges.
    owners = {}
    slots = {}
    for slug, spec in specs.items():
        if slug in (
            "badge-bus",
            "display-bus",
            "lifecycle-bus",
            "menu-bus",
            "scratch-bus",
            "tx-bus",
        ):
            if spec.bus_abi != 1:
                raise ValueError(f"{slug}: unsupported provider ABI")
        elif spec.bus_abi is not None:
            raise ValueError(f"{slug}: unexpected bus provider")
        main = spec.targets.get("main")
        callbacks = (
            [
                p.address
                for p in main.ptrs
                if p.over == "erased" and p.address in LIFECYCLE_TABLE
            ]
            if main
            else []
        )
        client = spec.lifecycle
        if client:
            if client.abi != 1 or not 0 <= client.slot < 8:
                raise ValueError(f"{slug}: invalid lifecycle ABI or slot")
            if client.slot in slots:
                raise ValueError(
                    f"{slug}: lifecycle slot {client.slot} already assigned to {slots[client.slot]}"
                )
            slots[client.slot] = slug
            if (client.slot == 0) != (slug == "scratch-bus"):
                raise ValueError(f"{slug}: lifecycle slot 0 reserved for scratch-bus")
            if "lifecycle-bus" not in spec.requires or callbacks != [
                LIFECYCLE_TABLE.start + PTR_SIZE * client.slot
            ]:
                raise ValueError(
                    f"{slug}: lifecycle requires provider and matching callback pointer"
                )
        elif callbacks or "lifecycle-bus" in spec.requires or slug == "scratch-bus":
            raise ValueError(f"{slug}: missing lifecycle declaration")

        lease = spec.workspace
        if lease:
            if not client or "scratch-bus" not in spec.requires:
                raise ValueError(
                    f"{slug}: workspace requires both providers and a lifecycle callback"
                )
            if (
                lease.abi != 1
                or not 1 <= lease.size <= 96
                or not 1 <= lease.owner_id <= 254
            ):
                raise ValueError(f"{slug}: invalid workspace ABI, size or owner ID")
            if lease.owner_id in owners:
                raise ValueError(
                    f"{slug}: workspace owner ID already assigned to {owners[lease.owner_id]}"
                )
            owners[lease.owner_id] = slug
        elif "scratch-bus" in spec.requires:
            raise ValueError(f"{slug}: missing workspace declaration")

        menu_ptrs = (
            {
                p.address: p.symbol
                for p in main.ptrs
                if p.over == "erased" and p.address in MENU_BUS_TABLE
            }
            if main
            else {}
        )
        if spec.menu_items:
            if "menu-bus" not in spec.requires:
                raise ValueError(f"{slug}: menu_items require 'menu-bus' in requires")
            declared = {m.ptr_address: m.descriptor for m in spec.menu_items}
            if menu_ptrs != declared:
                raise ValueError(
                    f"{slug}: [[menu_items]] entries must match erased [[target.main.ptr]] "
                    f"registrations in menu-bus slots (0x51000..0x51180)"
                )
        elif menu_ptrs:
            raise ValueError(
                f"{slug}: erased ptr in menu-bus slots requires matching [[menu_items]] declaration"
            )


# Explicitly shared words, by consumer and exporting dependency. Never
# treat every byte of a required provider's scratch space as public.
SHARED_MAIN_SYMBOLS = {
    "swr-sweep": {
        "txb_active": "tx-bus",
        "fp_active": "function-pages",
        "fp_cursor": "function-pages",
    },
}


# Menu Favorites accesses these fields only after matching the optional
# community modekeys implementation. They remain upstream allocations.
MODEKEYS_INPUTS = {
    "modekeys_class": (0xFF8F08, 1),
    "modekeys_magic": (0xFF8F0A, 2),
    "modekeys_current": (0xFF8F0D, 1),
    "modekeys_shadow": (0xFF8F10, 3),
}


def _max_compatible_overhead(
    dsp_overheads: list[tuple[str, int]],
    allowed_conflicts: set[tuple[str, str]],
) -> tuple[int, list[str]]:
    best_overhead = 0
    best_subset: list[str] = []

    def search(idx: int, chosen: list[str], total: int) -> None:
        nonlocal best_overhead, best_subset
        if total > best_overhead:
            best_overhead = total
            best_subset = list(chosen)
        if idx == len(dsp_overheads):
            return
        remaining = sum(ov for _, ov in dsp_overheads[idx:])
        if total + remaining <= best_overhead:
            return
        slug, overhead = dsp_overheads[idx]
        if all((slug, other) not in allowed_conflicts for other in chosen):
            chosen.append(slug)
            search(idx + 1, chosen, total + overhead)
            chosen.pop()
        search(idx + 1, chosen, total)

    search(0, [], 0)
    return best_overhead, best_subset


def _check_dsp_stacked_dat_budget(specs_by_slug, allowed_conflicts):
    """Verify co-installable DSP sections fit the 131,072 B (2-sector NOR) ceiling."""
    scope_compatible: list[tuple[str, int]] = []
    all_dsp: list[tuple[str, int]] = []
    for slug, spec in sorted(specs_by_slug.items()):
        dsp = spec.targets.get("dsp")
        if dsp is None:
            continue
        overhead = sum(8 + p.size for p in dsp.places if p.over == "erased" and p.size)
        if not overhead:
            continue
        all_dsp.append((slug, overhead))
        if "scope" not in spec.conflicts:
            scope_compatible.append((slug, overhead))

    if scope_compatible:
        best_overhead, best_subset = _max_compatible_overhead(
            scope_compatible, allowed_conflicts
        )
        stacked_size = FT891_SCOPE_DAT_SIZE + best_overhead
        if stacked_size > DSP_TWO_SECTOR_CEILING:
            names = ", ".join(best_subset)
            raise ValueError(
                f"dsp_dat_budget: co-installable DSP patches ({names}) stacked with ft891_scope "
                f"require {stacked_size} bytes ({FT891_SCOPE_DAT_SIZE} + {best_overhead}), "
                f"exceeding {DSP_TWO_SECTOR_CEILING}-byte (2-sector NOR) ceiling"
            )

    if all_dsp:
        best_overhead, best_subset = _max_compatible_overhead(
            all_dsp, allowed_conflicts
        )
        solo_stacked_size = STOCK_DSP_DAT_SIZE + best_overhead
        if solo_stacked_size > DSP_TWO_SECTOR_CEILING:
            names = ", ".join(best_subset)
            raise ValueError(
                f"dsp_dat_budget: co-installable DSP patches ({names}) on stock DSP image "
                f"require {solo_stacked_size} bytes ({STOCK_DSP_DAT_SIZE} + {best_overhead}), "
                f"exceeding {DSP_TWO_SECTOR_CEILING}-byte (2-sector NOR) ceiling"
            )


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
    _validate_bus_clients(specs_by_slug)
    validate_actions(a for spec in specs_by_slug.values() for a in spec.actions)
    validate_menu_items(m for spec in specs_by_slug.values() for m in spec.menu_items)

    def upstream_spans(kind):
        return [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get(kind, [])
        ]

    buckets = {
        kind: upstream_spans(kind)
        for kind in (
            "main_cave",
            "panel_cave",
            "main_ram",
            "fram",
            "dsp_l2_cave",
            "dsp_l2_ram",
        )
    }
    flash_hooks = {
        kind: upstream_spans(kind)
        for kind in ("main_hooks", "panel_hooks", "dsp_hooks")
    }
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
            key = "dsp_l2_cave" if board == "dsp" else f"{board}_cave"
            hook_key = f"{board}_hooks"
            lo, hi = (
                arenas["experimental_dsp_l2_cave"] if board == "dsp" else arenas[key]
            )
            if board == "dsp":
                exp_ram_lo, exp_ram_hi = arenas["experimental_dsp_l2_ram"]
                for symbol, address in target.symbols.items():
                    if exp_ram_lo <= address < exp_ram_hi and not any(
                        c.start <= address < c.end for c in spec.allocations.dsp_l2_ram
                    ):
                        raise ValueError(
                            f"{label}: DSP scratch symbol {symbol} at {address:#x} "
                            "is not declared in allocations.dsp_l2_ram"
                        )
            if board == "main":
                for symbol, address in target.symbols.items():
                    # FKA1 and menu-favorites FAV/MULTI FK read this byte only
                    # after checking FPA1. The grid need not be selected, but
                    # its ABI still owns the address.
                    if (
                        slug in ("softkey-pages", "menu-favorites")
                        and symbol == "fp_count"
                    ):
                        grid = specs_by_slug.get("function-pages")
                        if address != 0xFF9052 or (
                            grid
                            and (
                                "main" not in grid.targets
                                or grid.targets["main"].symbols.get(symbol) != address
                            )
                        ):
                            raise ValueError(f"{label}: expected fp_count from FPA1")
                        continue
                    if slug == "menu-favorites" and symbol in MODEKEYS_INPUTS:
                        expected, width = MODEKEYS_INPUTS[symbol]
                        if address != expected or not any(
                            row["patch"] == "FT-891 Per-Mode Soft Keys"
                            and row["start"] <= address
                            and address + width <= row["end"]
                            for row in upstream.get("main_ram", [])
                        ):
                            raise ValueError(
                                f"{label}: expected {symbol} from upstream modekeys"
                            )
                        continue
                    provider = SHARED_MAIN_SYMBOLS.get(slug, {}).get(symbol)
                    if provider:
                        exported = (
                            specs_by_slug[provider].targets.get("main")
                            if provider in spec.requires
                            else None
                        )
                        if not exported or exported.symbols.get(symbol) != address:
                            raise ValueError(
                                f"{label}: expected {symbol} from required {provider}"
                            )
                        continue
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
                    if board == "dsp" and spec.allocations.dsp_l2_cave:
                        if not any(
                            c.start <= place.address and end <= c.end
                            for c in spec.allocations.dsp_l2_cave
                        ):
                            raise ValueError(
                                f"{key}: {label} cave [{place.address:#x}, {end:#x}) "
                                "is not covered by declared allocations.dsp_l2_cave"
                            )
                    else:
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
                # Generated MODS descriptors share the registration rules.
                if edit.erased:
                    erased_ptrs[board].append(
                        (
                            edit.address,
                            edit.address + len(edit.data),
                            slug,
                            spec.requires,
                        )
                    )
                    continue
                flash_hooks[hook_key].append(
                    (edit.address, edit.address + len(edit.data), label)
                )
        for claim in spec.allocations.main_ram:
            buckets["main_ram"].append((claim.start, claim.end, label))
        for claim in spec.allocations.fram:
            buckets["fram"].append((claim.start, claim.end, label))
        for claim in spec.allocations.dsp_l2_cave:
            buckets["dsp_l2_cave"].append((claim.start, claim.end, label))
        for claim in spec.allocations.dsp_l2_ram:
            buckets["dsp_l2_ram"].append((claim.start, claim.end, label))

    for kind, items in buckets.items():
        check_no_overlaps(items, kind, allowed_conflicts=allowed_conflicts)
    for kind, items in flash_hooks.items():
        check_no_overlaps(
            items, kind, allowed_conflicts=allowed_conflicts, include_upstream=True
        )

    # DSP L2 SRAM is a single unified address space: caves, scratch RAM, and hooks must not collide.
    check_no_overlaps(
        [*buckets["dsp_l2_cave"], *buckets["dsp_l2_ram"], *flash_hooks["dsp_hooks"]],
        "dsp_l2",
        allowed_conflicts=allowed_conflicts,
        include_upstream=True,
    )
    _check_dsp_stacked_dat_budget(specs_by_slug, allowed_conflicts)

    for kind in ("main_ram", "fram", "dsp_l2_cave", "dsp_l2_ram"):
        lo, hi = arenas[f"experimental_{kind}"]
        for start, end, owner in buckets[kind]:
            if owner.startswith("patch:") and (start < lo or end > hi):
                raise ValueError(
                    f"{kind}: {owner} [{start:#x}, {end:#x}) outside arena [{lo:#x}, {hi:#x})"
                )

    fram_arena_lo, fram_arena_hi = arenas["experimental_fram"]
    for slug, spec in specs_by_slug.items():
        if not spec.allocations.fram_access:
            continue
        label = f"patch:{slug}"
        own_access = [
            (claim.start, claim.end, label) for claim in spec.allocations.fram_access
        ]
        check_no_overlaps(own_access, f"fram_access ({label})")
        for claim in spec.allocations.fram_access:
            for owned in spec.allocations.fram:
                if claim.start < owned.end and claim.end > owned.start:
                    raise ValueError(
                        f"fram_access: {label} [{claim.start:#x}, {claim.end:#x}) "
                        f"overlaps own allocations.fram [{owned.start:#x}, {owned.end:#x})"
                    )
            if claim.access in ("write", "rw"):
                if claim.start < fram_arena_hi and claim.end > fram_arena_lo:
                    raise ValueError(
                        f"fram_access: {label} write [{claim.start:#x}, {claim.end:#x}) "
                        f"intersects experimental_fram [{fram_arena_lo:#x}, {fram_arena_hi:#x}); "
                        "use allocations.fram for patch-owned FRAM writes"
                    )
                for f_start, f_end, f_owner in buckets["fram"]:
                    if claim.start < f_end and claim.end > f_start:
                        raise ValueError(
                            f"fram_access: {label} write [{claim.start:#x}, {claim.end:#x}) "
                            f"collides with allocated fram [{f_start:#x}, {f_end:#x}) ({f_owner})"
                        )

    for board in ("main", "panel"):
        key = f"{board}_cave"
        hook_key = f"{board}_hooks"
        if flash_hooks[hook_key]:
            check_no_overlaps(
                [*buckets[key], *flash_hooks[hook_key]],
                hook_key,
                allowed_conflicts=allowed_conflicts,
                include_upstream=True,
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
                    if (start - slot_start) % PTR_SIZE:
                        raise ValueError(
                            f"{key}: {label} erased ptr {start:#x} is not aligned "
                            f"to a {PTR_SIZE}-byte slot of patch:{provider}"
                        )
                    if provider != slug and provider not in requires:
                        # Optional MODS action integration: a standalone patch that
                        # declares [[actions]] may register into function-pages slots
                        # without forcing a hard runtime dependency on function-pages.
                        if not (
                            provider == "function-pages" and specs_by_slug[slug].actions
                        ):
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
                include_upstream=True,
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
