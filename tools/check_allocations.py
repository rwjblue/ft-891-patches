"""Verify patches/*/patch.toml never collide with fventuri/891flash or each other."""

import sys
import tomllib
from pathlib import Path

from tools.patchbuild import read_spec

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

    for spec_path in sorted(patch_specs):
        spec = read_spec(spec_path)
        label = f"patch:{spec_path.parent.name}"
        for board, target in spec.targets.items():
            key = f"{board}_cave"
            lo, hi = arenas[key]
            for place in target.places:
                if place.over == "erased":
                    size = place.size or 1
                    end = place.address + size
                    if place.address < lo or end > hi:
                        raise ValueError(
                            f"{key}: {label} cave [{place.address:#x}, {end:#x}) "
                            f"outside arena [{lo:#x}, {hi:#x})"
                        )
                    buckets[key].append((place.address, end, label))
        for claim in spec.allocations.main_ram:
            buckets["main_ram"].append((claim.start, claim.end, label))
        for claim in spec.allocations.fram:
            buckets["fram"].append((claim.start, claim.end, label))

    for kind, items in buckets.items():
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
