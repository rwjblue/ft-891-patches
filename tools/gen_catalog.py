"""Refresh the stacking table without rewriting the operator guide."""

from tools.patchbuild import TESTING_LABELS, effective_testing, read_spec
from tools.verify_patches import CATALOG_PATH, discover_patch_dirs


def stacking_table():
    rows = [
        "| Patch | Version | Status | Board: cave bytes | RAM | FRAM | Requires | Conflicts |",
        "| --- | --- | --- | --- | ---: | ---: | --- | --- |",
    ]
    for folder in discover_patch_dirs():
        spec = read_spec(folder / "patch.toml")
        status, _ = effective_testing(spec)
        boards = []
        for board, target in spec.targets.items():
            sizes = [p.size for p in target.places if p.over == "erased"]
            size = "unsized" if None in sizes else str(sum(sizes))
            boards.append(f"{board.upper()}: {size}")
        ram = sum(c.end - c.start for c in spec.allocations.main_ram)
        fram = sum(c.end - c.start for c in spec.allocations.fram)
        name = folder.name
        cells = [
            f"[`{name}`]({name}/patch.toml) · [test]({name}/bench-card.md)",
            f"`{spec.version}`",
            TESTING_LABELS[status],
            ", ".join(boards),
            str(ram),
            str(fram),
            ", ".join(spec.requires) or "—",
            ", ".join(spec.conflicts) or "—",
        ]
        rows.append("| " + " | ".join(cells) + " |")
    return "\n".join(rows)


def render_catalog(text):
    start = "<!-- catalog:start -->"
    end = "<!-- catalog:end -->"
    before, rest = text.split(start)
    _, after = rest.split(end)
    return f"{before}{start}\n\n{stacking_table()}\n\n{end}{after}"


if __name__ == "__main__":
    CATALOG_PATH.write_text(
        render_catalog(CATALOG_PATH.read_text(encoding="utf-8")), encoding="utf-8"
    )
