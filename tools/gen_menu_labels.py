"""Generate and validate menu-favorites Shift-preview tables and docs from TOML."""

import argparse
import sys
import tomllib
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
INCLUDE_DIR = ROOT / "include"
MENU_FAV_DIR = ROOT / "patches" / "menu-favorites"
SPEC_PATH = MENU_FAV_DIR / "shift-labels.toml"

EXPECTED_MENU_COUNT = 159
EXPECTED_FLIST_COUNT = 44
EXPECTED_GROUP_COUNTS = {
    "01": 3,
    "02": 7,
    "03": 2,
    "04": 11,
    "05": 20,
    "06": 7,
    "07": 13,
    "08": 12,
    "09": 6,
    "10": 11,
    "11": 9,
    "12": 4,
    "13": 2,
    "14": 7,
    "15": 18,
    "16": 23,
    "17": 1,
    "18": 3,
}


def load_and_validate(spec_path=SPEC_PATH):
    with Path(spec_path).open("rb") as f:
        data = tomllib.load(f)

    groups = data.get("group", [])
    flist = data.get("flist", [])
    menus = data.get("menu", [])
    reserved = data.get("reserved", [])

    group_names = {}
    for entry in groups:
        code = entry.get("code")
        name = entry.get("name")
        if not isinstance(code, str) or not isinstance(name, str) or not name.strip():
            raise ValueError(f"invalid group entry: {entry!r}")
        if code in group_names:
            raise ValueError(f"duplicate group code {code!r}")
        group_names[code] = name
    if set(group_names) != set(EXPECTED_GROUP_COUNTS):
        raise ValueError("group codes must match stock FT-891 groups 01..18")

    if len(flist) != EXPECTED_FLIST_COUNT:
        raise ValueError(
            f"expected {EXPECTED_FLIST_COUNT} [[flist]] entries, got {len(flist)}"
        )
    flist_labels = set()
    for expected_id, entry in enumerate(flist):
        fid = entry.get("id")
        label = entry.get("label")
        desc = entry.get("description")
        if fid != expected_id:
            raise ValueError(
                f"flist[{expected_id}]: expected id {expected_id}, got {fid!r}"
            )
        if not isinstance(label, str) or not label.strip():
            raise ValueError(f"flist[{expected_id}]: empty label")
        if not isinstance(desc, str) or not desc.strip():
            raise ValueError(f"flist[{expected_id}]: empty description")
        if label in flist_labels:
            raise ValueError(f"duplicate flist label {label!r}")
        flist_labels.add(label)

    reserved_set = set()
    for label in reserved:
        if not isinstance(label, str) or not label.strip():
            raise ValueError(f"invalid reserved label {label!r}")
        reserved_set.add(label)

    if len(menus) != EXPECTED_MENU_COUNT:
        raise ValueError(
            f"expected {EXPECTED_MENU_COUNT} [[menu]] entries, got {len(menus)}"
        )

    expected_ids = [
        f"{code}-{idx:02d}"
        for code, count in EXPECTED_GROUP_COUNTS.items()
        for idx in range(1, count + 1)
    ]
    seen_abbrs = {}
    disallowed = flist_labels | reserved_set
    for i, (entry, expected_id) in enumerate(zip(menus, expected_ids, strict=True)):
        mid = entry.get("id")
        abbr = entry.get("abbr")
        desc = entry.get("description")
        if mid != expected_id:
            raise ValueError(f"menu[{i}]: expected id {expected_id!r}, got {mid!r}")
        if (
            not isinstance(abbr, str)
            or len(abbr) != 3
            or any(not (0x20 <= ord(ch) <= 0x7E) or ch in '"\\' for ch in abbr)
        ):
            raise ValueError(
                f"menu {mid}: abbr must be 3 safe printable ASCII chars, got {abbr!r}"
            )
        if not isinstance(desc, str) or not desc.strip():
            raise ValueError(f"menu {mid}: empty description")
        if abbr in seen_abbrs:
            raise ValueError(
                f"duplicate menu abbr {abbr!r}: used by both {seen_abbrs[abbr]} and {mid}"
            )
        if abbr in disallowed:
            raise ValueError(
                f"menu {mid}: abbr {abbr!r} collides with F-LIST or reserved label"
            )
        seen_abbrs[abbr] = mid

    return {
        "group_names": group_names,
        "flist": flist,
        "menus": menus,
        "reserved": sorted(reserved_set),
    }


def _menus_by_group(menus):
    grouped = defaultdict(list)
    for entry in menus:
        grouped[entry["id"].split("-", 1)[0]].append(entry)
    return grouped


def render_asm(parsed):
    grouped = _menus_by_group(parsed["menus"])
    lines = [
        "; AUTO-GENERATED from patches/menu-favorites/shift-labels.toml.",
        "; Do not edit by hand — run `mise run gen-menu-labels`.",
        ";",
        "; 159 x 3-char original Shift-preview mnemonics for FT-891 menus 01-01..18-03",
        "; (477 bytes + 1 pad byte = 478 bytes even-aligned in .rodata), plus a shared",
        "; 6-byte soft-key label formatter macro.",
        "",
        "; Write [hdr, c0, c1, c2, ' ', ' '] to @er2 for menu index r0l (0..158).",
        "; Clobbers: er0, r1h. Preserves: r1l, er2..er6, sp.",
        ".macro MENU_ABBR_WRITE_SOFTKEY hdr",
        "\tmov.b\t#3, r0h",
        "\tmulxu.b\tr0h, r0",
        "\textu.l\ter0",
        "\tadd.l\t#fav_menu_abbr_table, er0",
        "\tmov.b\t#\\hdr, r1h",
        "\tmov.b\tr1h, @er2",
        "\tmov.b\t@er0+, r1h",
        "\tmov.b\tr1h, @(1:16, er2)",
        "\tmov.b\t@er0+, r1h",
        "\tmov.b\tr1h, @(2:16, er2)",
        "\tmov.b\t@er0, r1h",
        "\tmov.b\tr1h, @(3:16, er2)",
        "\tmov.w\t#0x2020, r0",
        "\tmov.w\tr0, @(4:16, er2)",
        ".endm",
        "",
        "\t.section .rodata",
        "\t.align 2",
        "",
        "\t.global fav_menu_abbr_table",
        "fav_menu_abbr_table:",
    ]
    for code in EXPECTED_GROUP_COUNTS:
        items = grouped[code]
        first, last = items[0]["id"], items[-1]["id"]
        span = first if first == last else f"{first}..{last}"
        lines.append(f"\t; {span} ({len(items)})")
        for start in range(0, len(items), 10):
            chunk = "".join(item["abbr"] for item in items[start : start + 10])
            lines.append(f'\t.ascii "{chunk}"')
    lines.append("\t.byte 0x00\t\t\t; pad to even length (478 B)")
    lines.append("\t.text")
    return "\n".join(lines) + "\n"


def render_c_header(parsed):
    grouped = _menus_by_group(parsed["menus"])
    lines = [
        "/*",
        " * AUTO-GENERATED from patches/menu-favorites/shift-labels.toml.",
        " * Do not edit by hand — run `mise run gen-menu-labels`.",
        " */",
        "",
        "#ifndef FT891_MENU_ABBR_TABLE_H",
        "#define FT891_MENU_ABBR_TABLE_H",
        "",
        f"static const char FAV_MENU_ABBR_TABLE[{EXPECTED_MENU_COUNT} * 3 + 1] =",
    ]
    chunks = []
    for code in EXPECTED_GROUP_COUNTS:
        items = grouped[code]
        for start in range(0, len(items), 10):
            chunks.append("".join(item["abbr"] for item in items[start : start + 10]))
    for i, chunk in enumerate(chunks):
        suffix = ";" if i == len(chunks) - 1 else ""
        lines.append(f'    "{chunk}"{suffix}')
    lines.extend(["", "#endif /* FT891_MENU_ABBR_TABLE_H */"])
    return "\n".join(lines) + "\n"


def render_markdown(parsed):
    grouped = _menus_by_group(parsed["menus"])
    group_names = parsed["group_names"]
    lines = [
        "<!-- AUTO-GENERATED from patches/menu-favorites/shift-labels.toml. -->",
        "<!-- Do not edit by hand — run `mise run gen-menu-labels`. -->",
        "",
        "# Shift-Preview Labels (Menu Abbreviations & `F-LIST` Reference)",
        "",
        "When you hold **`[F]`** for ~250 ms on the normal operating screen, `key-bus` activates the live Shift-layer preview and `menu-favorites` displays an inverted **3-character** label inside each of the three bottom soft-key boxes (`[A]`, `[B]`, `[C]`).",
        "",
        "- **Numbered Menu favorites (`01-01`–`18-03`):** rendered from the 159-entry mnemonic table below (`include/menu_abbr_table.inc`, 478 B in `.rodata`, generated from [`shift-labels.toml`](shift-labels.toml)). Every menu code is globally unique and guaranteed not to collide with any `F-LIST` label or reserved soft-key label (`"
        + "`, `".join(parsed["reserved"])
        + "`).",
        "- **`F-LIST` favorites (`0`–`42`):** rendered directly from stock MAIN `function_labels` (`0x005b38`) with the box inverted — never copied into our table. Listed below for one-stop reference.",
        "",
        "## Numbered Menu Abbreviations (`01-01`–`18-03`)",
    ]
    for code in EXPECTED_GROUP_COUNTS:
        lines.extend(
            [
                "",
                f"### {code} — {group_names[code]}",
                "",
                "| Menu | Label | Meaning |",
                "| --- | :---: | --- |",
            ]
        )
        for item in grouped[code]:
            lines.append(
                f"| `{item['id']}` | `{item['abbr']}` | {item['description']} |"
            )

    lines.extend(
        [
            "",
            "## Stock `F-LIST` Labels (`0`–`43`)",
            "",
            "These native stock labels appear inverted when bound as an `F-LIST` favorite (or in slot 43 as the stock `[CLAR]` box label before `softkey-pages` replaces it with `PG1`/`PG2`):",
            "",
            "| ID | Label | Meaning |",
            "| ---: | :---: | --- |",
        ]
    )
    for item in parsed["flist"]:
        lines.append(f"| `{item['id']}` | `{item['label']}` | {item['description']} |")

    return "\n".join(lines) + "\n"


def outputs_for(parsed, out_dir=MENU_FAV_DIR):
    out_dir = Path(out_dir)
    include_dir = (
        INCLUDE_DIR if out_dir.resolve() == MENU_FAV_DIR.resolve() else out_dir
    )
    return {
        include_dir / "menu_abbr_table.inc": render_asm(parsed),
        include_dir / "menu_abbr_table.h": render_c_header(parsed),
        out_dir / "menu-abbreviations.md": render_markdown(parsed),
    }


def main():
    cli = argparse.ArgumentParser(
        prog="gen-menu-labels",
        description=__doc__,
    )
    cli.add_argument(
        "--check",
        action="store_true",
        help="Validate TOML invariants and fail if any generated file is out of date.",
    )
    cli.add_argument(
        "--spec",
        type=Path,
        default=SPEC_PATH,
        help="Path to shift-labels.toml.",
    )
    args = cli.parse_args()

    try:
        parsed = load_and_validate(args.spec)
    except (OSError, ValueError, tomllib.TOMLDecodeError) as exc:
        print(f"gen-menu-labels: {exc}", file=sys.stderr)
        return 1

    expected = outputs_for(parsed, out_dir=args.spec.parent)
    if args.check:
        stale = []
        for path, content in expected.items():
            if not path.is_file() or path.read_text(encoding="utf-8") != content:
                stale.append(path.relative_to(ROOT).as_posix())
        if stale:
            print(
                "gen-menu-labels: generated files out of date (run `mise run gen-menu-labels`): "
                + ", ".join(stale),
                file=sys.stderr,
            )
            return 1
        print(
            f"Shift-label check passed ({len(parsed['menus'])} unique menu codes, "
            f"{len(parsed['flist'])} F-LIST labels, 0 collisions, {len(expected)} generated files in sync)"
        )
        return 0

    for path, content in expected.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"wrote {path.relative_to(ROOT).as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
