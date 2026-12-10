"""Verify patches/*/patch.toml never collide with fventuri/891flash or each other."""

import sys
import tomllib
from pathlib import Path

from tools.patchbuild import HOOK_SIZE, read_spec

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM_PATH = ROOT / "data" / "upstream-allocations.toml"
PATCHES_DIR = ROOT / "patches"


def load_upstream(path=UPSTREAM_PATH):
    with Path(path).open("rb") as f:
        return tomllib.load(f)


def check_no_overlaps(entries, kind):
    ordered = sorted(entries, key=lambda item: (item[0], item[1]))
    prev_end = -1
    prev_owner = None
    for start, end, owner in ordered:
        if end <= start:
            raise ValueError(
                f"{kind}: invalid empty span [{start:#x}, {end:#x}) in {owner}"
            )
        if start < prev_end:
            raise ValueError(
                f"{kind}: overlap [{start:#x}, {end:#x}) ({owner}) "
                f"collides with prior span ending {prev_end:#x} ({prev_owner})"
            )
        prev_end = end
        prev_owner = owner


def validate_allocations(patch_specs, upstream=None):
    if upstream is None:
        upstream = load_upstream()
    arenas = upstream["arenas"]
    buckets = {
        "main_cave": [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get("main_cave", [])
        ],
        "panel_cave": [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get("panel_cave", [])
        ],
        "main_ram": [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get("main_ram", [])
        ],
        "fram": [
            (r["start"], r["end"], f"upstream:{r['patch']}")
            for r in upstream.get("fram", [])
        ],
    }

    flash_hooks: dict[str, list[tuple[int, int, str]]] = {
        "main_hooks": [],
        "panel_hooks": [],
    }

    for spec_path in sorted(patch_specs):
        spec = read_spec(spec_path)
        label = f"patch:{spec_path.parent.name}"
        for board, target in spec.targets.items():
            key = f"{board}_cave"
            hook_key = f"{board}_hooks"
            lo, hi = arenas[key]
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
            for edit in target.edits:
                flash_hooks[hook_key].append(
                    (edit.address, edit.address + len(edit.data), label)
                )
        for claim in spec.allocations.main_ram:
            buckets["main_ram"].append((claim.start, claim.end, label))
        for claim in spec.allocations.fram:
            buckets["fram"].append((claim.start, claim.end, label))

    for kind, items in (*buckets.items(), *flash_hooks.items()):
        check_no_overlaps(items, kind)
    return {kind: len(items) for kind, items in buckets.items()}


def main():
    specs = sorted(PATCHES_DIR.glob("*/patch.toml"))
    counts = validate_allocations(specs)
    summary = ", ".join(f"{k}={v}" for k, v in counts.items())
    print(f"Allocation check passed ({len(specs)} patch specs; {summary})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
