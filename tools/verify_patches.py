"""Verify patch directory completeness, H8SX linking, and static disassembly safety.

Compatibility module retained for unmigrated Python sim_contracts/test_mods_actions
callers until Tier 2/3 ports to TypeScript (canonical implementation: tools/verify-patches.ts).
"""

import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from tools.c674x import audit_dsp_target
from tools.patchbuild import (
    LIFECYCLE_TABLE,
    MENU_BUS_TABLE,
    MODS_TOOLS,
    PTR_SIZE,
    SEMVER,
    binutils_dir,
    effective_testing,
    link_target,
    read_spec,
)

ROOT = Path(__file__).resolve().parents[1]
PATCHES_DIR = ROOT / "patches"
CATALOG_PATH = PATCHES_DIR / "README.md"

REQUIRED_FILES = (
    "patch.toml",
    "README.md",
    "bench-card.md",
    "test_host.c",
    "test_sim.s",
)

DSP_REQUIRED_FILES = (
    "patch.toml",
    "README.md",
    "bench-card.md",
    "test-dsp.test.ts",
)

INSN_RE = re.compile(
    r"^\s*([0-9a-fA-F]+):\s+((?:[0-9a-fA-F]{2}\s+)+)\t(\S+)(?:\s+(.*))?$"
)
REL_BRANCH_MNEMONICS = frozenset(
    {
        "bra",
        "bsr",
        "brn",
        "bhi",
        "bls",
        "bcc",
        "bhs",
        "bcs",
        "blo",
        "bne",
        "beq",
        "bvc",
        "bvs",
        "bpl",
        "bmi",
        "bge",
        "blt",
        "bgt",
        "ble",
    }
)
REL_TARGET_RE = re.compile(r"\(0x([0-9a-fA-F]+)\)")
ABS_TARGET_RE = re.compile(r"@0x([0-9a-fA-F]+):(?:16|24|32)")
HAZARD_PATTERNS = (
    (
        re.compile(r"^01\s+40\s+6d\s+(?:f0|70)\b"),
        "stc/ldc ccr stack op (known broken in GNU h8300-elf-run simulator)",
    ),
    (
        re.compile(r"^01\s+0a\s+48\b"),
        "H8SX memory-operand cmp.l (raises SIGILL in GNU h8300-elf-run simulator)",
    ),
)


RADIO_MODE_FLAGS_ADDR = 0xFF2023
WAIT_TUNER_FLAGS_ADDR = 0xFF2027
RX_GUARD_ENTRY_RE = re.compile(
    r"^\s*RX_GUARD_ENTRY\s+([A-Za-z_][A-Za-z0-9_]*)\s*,\s*(0x[0-9a-fA-F]+|[0-9]+)\b"
)
MOV_BYTE_SYM_RE = re.compile(
    r"^\s*mov\.b\s+@([A-Za-z_][A-Za-z0-9_]*):24\s*,\s*([a-z0-9]+)\b", re.IGNORECASE
)
BNE_BEQ_RE = re.compile(r"^\s*b(?:ne|eq)(?::\d+)?\b", re.IGNORECASE)


def audit_radio_mode_guard_sources(patch_dir, main_target):
    """Reject RX guards on 0xff2023 bits 1..2 or 0xff2027 bit 6 that can stick set."""
    radio_syms = {
        name
        for name, addr in main_target.symbols.items()
        if addr == RADIO_MODE_FLAGS_ADDR
    }
    tuner_syms = {
        name
        for name, addr in main_target.symbols.items()
        if addr == WAIT_TUNER_FLAGS_ADDR
    }
    if not radio_syms and not tuner_syms:
        return []
    errors = []
    seen_sources = set()
    for place in main_target.places:
        for src in place.sources:
            if not src.endswith(".s") or src in seen_sources:
                continue
            seen_sources.add(src)
            src_path = patch_dir / src
            if not src_path.is_file():
                continue
            lines = src_path.read_text(encoding="utf-8").splitlines()
            prev_unmasked_sym = None
            for lineno, raw in enumerate(lines, start=1):
                code = raw.split(";", 1)[0].strip()
                if not code:
                    continue
                m = RX_GUARD_ENTRY_RE.match(code)
                if m and m.group(1) in radio_syms:
                    mask = int(m.group(2), 0)
                    if mask & 0x06:
                        errors.append(
                            f"patches/{patch_dir.name}/{src}:{lineno}: RX_GUARD_ENTRY {m.group(1)}, {m.group(2)} "
                            "tests sticky/stale 0xff2023 bits 1..2 (use 0x89 or 0x80; active Menu edit has bit 3 set)"
                        )
                if m and m.group(1) in tuner_syms:
                    mask = int(m.group(2), 0)
                    if mask & 0x40:
                        errors.append(
                            f"patches/{patch_dir.name}/{src}:{lineno}: RX_GUARD_ENTRY {m.group(1)}, {m.group(2)} "
                            "tests sticky 0xff2027 bit 6 (use 0x80; bit 7 is always set during active FC-50 tuning)"
                        )
                if prev_unmasked_sym is not None and BNE_BEQ_RE.match(code):
                    errors.append(
                        f"patches/{patch_dir.name}/{src}:{lineno}: unmasked branch on 0xff2023 ({prev_unmasked_sym}) "
                        "tests sticky/stale bits 1..2 (mask with #0x89 before branching)"
                    )
                mov_m = MOV_BYTE_SYM_RE.match(code)
                prev_unmasked_sym = (
                    mov_m.group(1) if (mov_m and mov_m.group(1) in radio_syms) else None
                )
    return errors


def discover_patch_dirs(patches_dir=PATCHES_DIR):
    if not patches_dir.is_dir():
        return []
    return sorted(
        p for p in patches_dir.iterdir() if p.is_dir() and not p.name.startswith(".")
    )


def verify_patch_structure(
    patches_dir=PATCHES_DIR, catalog_path=CATALOG_PATH, *, names=None
):
    dirs = discover_patch_dirs(patches_dir)
    if names:
        wanted = set(names)
        missing_dirs = sorted(wanted - {d.name for d in dirs})
        if missing_dirs:
            raise ValueError(f"unknown patch directories: {', '.join(missing_dirs)}")
        dirs = [d for d in dirs if d.name in wanted]

    catalog_text = (
        catalog_path.read_text(encoding="utf-8") if catalog_path.is_file() else ""
    )
    errors = []
    for patch_dir in dirs:
        spec_path = patch_dir / "patch.toml"
        spec = None
        if spec_path.is_file():
            try:
                spec = read_spec(spec_path)
            except ValueError as exc:
                errors.append(f"patches/{patch_dir.name}/patch.toml: {exc}")

        require_acceptance_suite = True
        if spec is not None and set(spec.targets) == {"dsp"}:
            required = DSP_REQUIRED_FILES
            require_acceptance_suite = False
        elif spec is not None and "dsp" in spec.targets:
            required = (*REQUIRED_FILES, "test-dsp.test.ts")
        else:
            required = REQUIRED_FILES

        for req in required:
            if not (patch_dir / req).is_file():
                errors.append(f"patches/{patch_dir.name}: missing required file {req}")

        if require_acceptance_suite:
            has_ts = (patch_dir / "test-acceptance.ts").is_file()
            has_py = (patch_dir / "test_acceptance.py").is_file()
            if has_ts and has_py:
                errors.append(
                    f"patches/{patch_dir.name}: found both test-acceptance.ts and test_acceptance.py; keep only one"
                )
            elif not has_ts and not has_py:
                errors.append(
                    f"patches/{patch_dir.name}: missing required acceptance suite (test-acceptance.ts or test_acceptance.py)"
                )

        if spec is not None:
            main = spec.targets.get("main")
            if main:
                callbacks = {p.symbol for p in main.ptrs if p.address in MODS_TOOLS}
                declared = {a.callback for a in spec.actions if a.type == "tool"}
                if callbacks != declared or (
                    patch_dir.name == "function-pages"
                    and not any(a.type == "page" for a in spec.actions)
                ):
                    errors.append(
                        f"{patch_dir.name}: every MODS registration needs an explicit action policy"
                    )
                errors.extend(audit_radio_mode_guard_sources(patch_dir, main))
            dsp = spec.targets.get("dsp")
            if dsp:
                try:
                    audit_dsp_target(
                        dsp,
                        patch_dir,
                        patch_name=patch_dir.name,
                        conflicts_with_scope="scope" in spec.conflicts,
                    )
                except ValueError as exc:
                    errors.append(f"patches/{patch_dir.name}: {exc}")
            if not SEMVER.fullmatch(spec.version):
                errors.append(
                    f"patches/{patch_dir.name}/patch.toml: version must be SemVer MAJOR.MINOR.PATCH, got {spec.version!r}"
                )
            if spec.testing is None:
                errors.append(
                    f"patches/{patch_dir.name}/patch.toml: missing required [testing] table"
                )
            else:
                eff_status, _ = effective_testing(spec)
                major = (
                    int(spec.version.split(".")[0])
                    if SEMVER.fullmatch(spec.version)
                    else 0
                )
                if eff_status == "bench" and major < 1:
                    errors.append(
                        f"patches/{patch_dir.name}/patch.toml: radio-tested patches must be >= 1.0.0, got {spec.version!r}"
                    )
                if (
                    spec.testing.status == "bench"
                    and spec.testing.tested_version is not None
                    and int(spec.testing.tested_version.split(".")[0]) < 1
                ):
                    errors.append(
                        f"patches/{patch_dir.name}/patch.toml: testing.tested_version for bench must be >= 1.0, got {spec.testing.tested_version!r}"
                    )
        if catalog_path.is_file() and f"{patch_dir.name}/README.md" not in catalog_text:
            errors.append(
                f"patches/README.md: missing catalog entry for {patch_dir.name}"
            )
    if errors:
        raise ValueError("\n".join(errors))
    return dirs


def parse_instructions(listing):
    instructions = []
    for line in listing.splitlines():
        match = INSN_RE.match(line)
        if not match:
            continue
        addr = int(match.group(1), 16)
        raw_hex = " ".join(match.group(2).lower().split())
        mnemonic = match.group(3).lower()
        operands = (match.group(4) or "").strip()
        instructions.append((addr, raw_hex, mnemonic, operands))
    return instructions


def audit_disassembly(
    listing,
    *,
    place_range,
    place_ranges=None,
    all_insn_addrs=None,
    allowed_symbols,
    label="<disassembly>",
):
    """Audit objdump -d output for branch bounds, jump targets, and known hazards."""
    instructions = parse_instructions(listing)
    if not instructions:
        raise ValueError(f"{label}: objdump produced no instructions")

    if place_ranges is None:
        place_ranges = [place_range]
    local_lo, local_hi = place_range
    local_addrs = {addr for addr, _, _, _ in instructions}
    known_addrs = all_insn_addrs if all_insn_addrs is not None else local_addrs

    def in_any_place(address):
        return any(lo <= address < hi for lo, hi in place_ranges)

    errors = []
    for addr, raw_hex, mnemonic, operands in instructions:
        for pattern, reason in HAZARD_PATTERNS:
            if pattern.search(raw_hex):
                errors.append(f"{label} @ {addr:#x}: {mnemonic} {operands} — {reason}")

        if mnemonic in REL_BRANCH_MNEMONICS:
            target_match = REL_TARGET_RE.search(operands)
            if not target_match:
                errors.append(
                    f"{label} @ {addr:#x}: could not parse branch target in {mnemonic} {operands!r}"
                )
                continue
            target = int(target_match.group(1), 16)
            if not (local_lo <= target < local_hi):
                errors.append(
                    f"{label} @ {addr:#x}: {mnemonic} target {target:#x} escapes cave "
                    f"[{local_lo:#x}, {local_hi:#x}) (likely signed 8-bit branch wrap; use :16)"
                )
            elif target not in local_addrs:
                errors.append(
                    f"{label} @ {addr:#x}: {mnemonic} target {target:#x} does not land "
                    f"on an instruction boundary"
                )
        elif mnemonic in ("jmp", "jsr"):
            target_match = ABS_TARGET_RE.search(operands)
            if target_match:
                target = int(target_match.group(1), 16)
                if in_any_place(target):
                    if target not in known_addrs:
                        errors.append(
                            f"{label} @ {addr:#x}: {mnemonic} target {target:#x} inside "
                            f"cave is not on an instruction boundary"
                        )
                elif target not in allowed_symbols:
                    errors.append(
                        f"{label} @ {addr:#x}: {mnemonic} target {target:#x} is neither "
                        f"in a placed cave nor declared in [target.*.symbols]"
                    )

    if errors:
        raise ValueError("\n".join(errors))
    return len(instructions)


def audit_hook_disassembly(listing, *, expected_insn, known_addrs, label="<hook>"):
    instructions = parse_instructions(listing)
    if len(instructions) != 1:
        raise ValueError(
            f"{label}: expected 1 hook instruction, decoded {len(instructions)}"
        )
    addr, _raw_hex, mnemonic, operands = instructions[0]
    if mnemonic != expected_insn:
        raise ValueError(
            f"{label} @ {addr:#x}: expected {expected_insn}, decoded {mnemonic}"
        )
    target_match = ABS_TARGET_RE.search(operands)
    if not target_match:
        raise ValueError(
            f"{label} @ {addr:#x}: could not parse hook target in {operands!r}"
        )
    target = int(target_match.group(1), 16)
    if target not in known_addrs:
        raise ValueError(
            f"{label} @ {addr:#x}: hook target {target:#x} is not an instruction "
            f"entry inside a placed cave"
        )


def _read_placed_bytes(place_regions, address, length):
    for region in place_regions:
        lo = region.address
        hi = lo + len(region.data)
        if lo <= address and address + length <= hi:
            off = address - lo
            return region.data[off : off + length]
    return None


def audit_menu_item_descriptors(
    menu_items, *, ptr_regions, place_regions, known_addrs, label="<menu_items>"
):
    """Cross-check linked 32-byte MENU_BUS_DESC (and enum labels) against [[menu_items]]."""
    if not menu_items:
        return
    ptrs_by_addr = {r.address: int.from_bytes(r.data, "big") for r in ptr_regions}
    for item in menu_items:
        desc_addr = ptrs_by_addr.get(item.ptr_address)
        if desc_addr is None:
            raise ValueError(
                f"{label}: {item.menu} ({item.descriptor}) missing linked ptr at {item.ptr_address:#x}"
            )
        raw = _read_placed_bytes(place_regions, desc_addr, 32)
        if raw is None:
            raise ValueError(
                f"{label}: {item.menu} descriptor at {desc_addr:#x} does not fit inside a placed cave"
            )
        abi, kind_flags, default_val, min_val, max_val, step_val, group_id, reserved = (
            raw[:8]
        )
        options_ptr = int.from_bytes(raw[8:12], "big")
        ops_ptr = int.from_bytes(raw[12:16], "big")
        title_bytes = raw[16:31]
        if abi != 1:
            raise ValueError(f"{label}: {item.menu} descriptor ABI {abi} != 1")
        if kind_flags != item.kind_flags_byte:
            raise ValueError(
                f"{label}: {item.menu} kind_flags {kind_flags:#x} != declared {item.kind_flags_byte:#x}"
            )
        if (default_val, min_val, max_val, step_val) != (
            item.default,
            item.min,
            item.max,
            item.step,
        ):
            raise ValueError(
                f"{label}: {item.menu} descriptor (default,min,max,step) "
                f"{(default_val, min_val, max_val, step_val)} != declared "
                f"{(item.default, item.min, item.max, item.step)}"
            )
        if (group_id, reserved) != (0, 0):
            raise ValueError(
                f"{label}: {item.menu} descriptor group_id/reserved must be (0, 0)"
            )
        if ops_ptr not in range(0x40000, 0x60000, 2) or ops_ptr not in known_addrs:
            raise ValueError(
                f"{label}: {item.menu} ops_ptr {ops_ptr:#x} must be an even instruction entry in [0x40000, 0x60000)"
            )
        expected_title = item.title.encode("ascii").ljust(15)
        if title_bytes != expected_title:
            raise ValueError(
                f"{label}: {item.menu} descriptor title {title_bytes!r} != declared {expected_title!r}"
            )
        if item.kind == "enum":
            if options_ptr not in range(0x40000, 0x60000, 2):
                raise ValueError(
                    f"{label}: {item.menu} options_ptr {options_ptr:#x} must be even in [0x40000, 0x60000)"
                )
            expected_opts = b"".join(
                opt.label.encode("ascii").ljust(10) for opt in item.options
            )
            actual_opts = _read_placed_bytes(
                place_regions, options_ptr, len(expected_opts)
            )
            if actual_opts != expected_opts:
                raise ValueError(
                    f"{label}: {item.menu} enum labels at {options_ptr:#x} do not match [[menu_items]] options"
                )


def audit_ptr_region(region, *, board, known_addrs, place_bounds=None, label="<ptr>"):
    if len(region.data) != PTR_SIZE:
        raise ValueError(
            f"{label}: expected {PTR_SIZE}-byte pointer, got {len(region.data)}"
        )
    target = int.from_bytes(region.data, "big")
    if board == "main" and region.address in MENU_BUS_TABLE:
        if target not in range(0x40000, 0x60000, 2):
            raise ValueError(
                f"{label} @ {region.address:#x}: menu-bus descriptor {target:#x} "
                "must be an even address in [0x40000, 0x60000)"
            )
        if place_bounds is not None:
            if not any(lo <= target < hi for lo, hi in place_bounds):
                raise ValueError(
                    f"{label} @ {region.address:#x}: menu-bus descriptor {target:#x} "
                    "does not lie inside a placed cave"
                )
        elif target not in known_addrs:
            raise ValueError(
                f"{label} @ {region.address:#x}: pointer target {target:#x} is not an "
                f"instruction entry inside a placed cave"
            )
        return
    # Match the runtime checks before indirect calls through these MAIN tables.
    for name, slots in (
        ("lifecycle", LIFECYCLE_TABLE),
        ("MODS", MODS_TOOLS),
        ("display", range(0x44300, 0x44310)),
        ("badge", range(0x4D000, 0x4D020)),
    ):
        if (
            board == "main"
            and region.address in slots
            and target not in range(0x40000, 0x60000, 2)
        ):
            raise ValueError(
                f"{label} @ {region.address:#x}: {name} callback {target:#x} "
                "must be an even address in [0x40000, 0x60000)"
            )
    if target not in known_addrs:
        raise ValueError(
            f"{label} @ {region.address:#x}: pointer target {target:#x} is not an "
            f"instruction entry inside a placed cave"
        )


def parse_place_text_ends(symtab_listing):
    ends = {}
    for line in symtab_listing.splitlines():
        fields = line.split()
        if (
            len(fields) >= 5
            and fields[-1].startswith("__place")
            and fields[-1].endswith("_text_end")
        ):
            match = re.fullmatch(r"__place(\d+)_text_end", fields[-1])
            if match:
                ends[int(match.group(1))] = int(fields[0], 16)
    return ends


def verify_patch_build_and_audit(patch_dir, bindir, *, gcc_image=None):
    spec = read_spec(patch_dir / "patch.toml")
    objdump = bindir / "h8300-elf-objdump" if bindir is not None else None
    total_insns = 0

    with tempfile.TemporaryDirectory(prefix=f"ft891-verify-{patch_dir.name}-") as tmp:
        tmp_path = Path(tmp)
        for board, target in spec.targets.items():
            if board == "dsp":
                total_insns += audit_dsp_target(
                    target,
                    spec.root,
                    patch_name=f"patches/{patch_dir.name} (dsp)",
                    conflicts_with_scope="scope" in spec.conflicts,
                )
                continue
            work = tmp_path / board
            regions = link_target(target, spec.root, bindir, gcc_image, work)
            if not (target.places or target.hooks or target.ptrs):
                continue
            place_regions = regions[: len(target.places)]
            symtab = subprocess.check_output(
                [objdump, "-t", work / "linked.elf"], text=True
            )
            text_ends = parse_place_text_ends(symtab)
            place_ranges = [
                (r.address, text_ends.get(i, r.address + len(r.data)))
                for i, r in enumerate(place_regions)
            ]
            allowed_symbols = set(target.symbols.values())
            listings = []
            all_insn_addrs = set()
            for i, (lo, hi) in enumerate(place_ranges):
                if hi <= lo:
                    listings.append(None)
                    continue
                listing = subprocess.check_output(
                    [
                        objdump,
                        "-d",
                        "-j",
                        f".place{i}",
                        f"--stop-address={hi:#x}",
                        work / "linked.elf",
                    ],
                    text=True,
                )
                listings.append(listing)
                all_insn_addrs.update(
                    addr for addr, _, _, _ in parse_instructions(listing)
                )
            for i, listing in enumerate(listings):
                if listing is None:
                    continue
                total_insns += audit_disassembly(
                    listing,
                    place_range=place_ranges[i],
                    place_ranges=place_ranges,
                    all_insn_addrs=all_insn_addrs,
                    allowed_symbols=allowed_symbols,
                    label=f"patches/{patch_dir.name} ({board} .place{i})",
                )
            for i, hook in enumerate(target.hooks):
                hook_listing = subprocess.check_output(
                    [objdump, "-d", "-j", f".hook{i}", work / "linked.elf"],
                    text=True,
                )
                audit_hook_disassembly(
                    hook_listing,
                    expected_insn=hook.insn,
                    known_addrs=all_insn_addrs,
                    label=f"patches/{patch_dir.name} ({board} .hook{i})",
                )
            ptr_regions = regions[len(target.places) + len(target.hooks) :]
            place_bounds = [(r.address, r.address + len(r.data)) for r in place_regions]
            for i, ptr_region in enumerate(ptr_regions):
                audit_ptr_region(
                    ptr_region,
                    board=board,
                    known_addrs=all_insn_addrs,
                    place_bounds=place_bounds,
                    label=f"patches/{patch_dir.name} ({board} .ptr{i})",
                )
            if board == "main" and spec.menu_items:
                audit_menu_item_descriptors(
                    spec.menu_items,
                    ptr_regions=ptr_regions,
                    place_regions=place_regions,
                    known_addrs=all_insn_addrs,
                    label=f"patches/{patch_dir.name} (main menu_items)",
                )
    return total_insns


def main():
    cli = argparse.ArgumentParser(
        prog="verify-patches",
        description="Verify patch structure, H8SX linking, and static disassembly safety.",
    )
    cli.add_argument(
        "--structure-only",
        action="store_true",
        help="Run offline structure/catalog checks only (no H8 toolchain required).",
    )
    cli.add_argument(
        "--gcc-image",
        help="Optional local H8 GCC Docker image for .c patch sources.",
    )
    cli.add_argument("patch", nargs="*", help="Optional patch names under patches/.")
    args = cli.parse_args()

    try:
        dirs = verify_patch_structure(names=args.patch or None)
        if args.structure_only:
            print(f"Patch structure check passed ({len(dirs)} patch dirs)")
            return 0
        needs_h8 = any(
            any(b != "dsp" for b in read_spec(d / "patch.toml").targets) for d in dirs
        )
        bindir = binutils_dir() if needs_h8 else None
        for patch_dir in dirs:
            spec = read_spec(patch_dir / "patch.toml")
            insns = verify_patch_build_and_audit(
                patch_dir, bindir, gcc_image=args.gcc_image
            )
            arch = "C674x" if set(spec.targets) == {"dsp"} else "H8SX"
            print(
                f"PASS {arch} build & static audit: patches/{patch_dir.name} "
                f"({insns} instructions verified)"
            )
    except (ValueError, RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"verify-patches: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
