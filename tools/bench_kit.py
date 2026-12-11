"""Build a checksum-verified staged bench-testing kit outside any Git/jj repo.

Prepares decoded stock images, stackable `.patch.json` files (with real stock
`expect` bytes), pre-composed Stage 2A..2D `.bin` images matching
`ft-891-firmware-study/docs/bench-playbook.md`, a `SHA256SUMS.txt` manifest,
and a `BENCH_COMMANDS.md` cheat sheet for `891flash` / `ft891flash`.

Never touches a serial port or flashes a radio, and refuses any `--out-dir`
inside a Git or Jujutsu repository.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from tools.acceptance import (
    _apply_region_checked,
    _load_upstream_patch_regions,
    discover_flash_patches_dir,
    load_stock_images,
)
from tools.patchbuild import (
    PROFILE_PATH,
    ROOT,
    Region,
    binutils_dir,
    link_target,
    load_profile,
    patch_document,
    read_spec,
)

LOCAL_PATCH_ORDER: tuple[str, ...] = (
    "band-filters",
    "data-wide-default",
    "key-bus",
    "menu-favorites",
    "idle-multi",
    "softkey-pages",
    "profiles",
    "quick-tune",
    "atas-tune",
    "dual-tx-meter",
)

UPSTREAM_RECOMMENDED: tuple[str, ...] = (
    "ft891_voltmeter",
    "ft891_bandupdown",
    "ft891_quickdial_fine",
    "ft891_waitdefer",
)


@dataclass(frozen=True)
class BenchStage:
    slug: str
    title: str
    local_patches: tuple[str, ...]
    upstream_patches: tuple[str, ...]
    writes_panel: bool
    requires_upstream: bool = False


BENCH_STAGES: tuple[BenchStage, ...] = (
    BenchStage(
        slug="stage-2a-band-filters",
        title="Stage 2A — band-filters (MAIN only, 2 bytes)",
        local_patches=("band-filters",),
        upstream_patches=(),
        writes_panel=False,
    ),
    BenchStage(
        slug="stage-2b-key-bus-suite",
        title="Stage 2B — key-bus v0.3 + front-panel plugins + band-filters + data-wide-default + quick-tune + atas-tune (MAIN only)",
        local_patches=(
            "band-filters",
            "data-wide-default",
            "key-bus",
            "menu-favorites",
            "idle-multi",
            "softkey-pages",
            "profiles",
            "quick-tune",
            "atas-tune",
        ),
        upstream_patches=(),
        writes_panel=False,
    ),
    BenchStage(
        slug="stage-2c-dual-tx-meter",
        title="Stage 2C — Stage 2B + dual-tx-meter (MAIN + PANEL)",
        local_patches=LOCAL_PATCH_ORDER,
        upstream_patches=(),
        writes_panel=True,
    ),
    BenchStage(
        slug="stage-2d-recommended-14mod",
        title="Stage 2D — Full 14-mod Recommended Pack (10 local + 4 upstream 891flash)",
        local_patches=LOCAL_PATCH_ORDER,
        upstream_patches=UPSTREAM_RECOMMENDED,
        writes_panel=True,
        requires_upstream=True,
    ),
)


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def ensure_outside_vcs(out_dir: Path) -> Path:
    """Resolve `out_dir` and refuse any path inside a Git or Jujutsu repository."""
    resolved = out_dir.expanduser().resolve()
    for candidate in (resolved, *resolved.parents):
        if (candidate / ".git").exists() or (candidate / ".jj").exists():
            raise ValueError(
                f"refusing to write firmware bench artifacts inside VCS repo {candidate}: {resolved}"
            )
    return resolved


def _ensure_safe_output_path(root: Path, path: Path) -> None:
    """Reject symlinked descendants and verify resolved destination stays under `root` and outside VCS."""
    rel = path.relative_to(root)
    cur = root
    for part in rel.parts:
        cur = cur / part
        if cur.is_symlink():
            raise ValueError(
                f"refusing to follow symlink inside output directory: {cur}"
            )
    resolved = ensure_outside_vcs(path)
    if resolved != root and root not in resolved.parents:
        raise ValueError(f"resolved path escapes output directory: {resolved}")


def _clean_managed_outputs(resolved_out: Path) -> None:
    """Remove previously managed bench-kit subtrees/files so stale artifacts cannot survive --overwrite."""
    managed = [
        resolved_out / name
        for name in (
            "stock",
            "patches",
            "stages",
            "BENCH_COMMANDS.md",
            "SHA256SUMS.txt",
        )
    ]
    # Validate every managed entry before deleting anything: refuse symlinks or nested VCS checkouts.
    for target in managed:
        if target.is_symlink():
            raise ValueError(
                f"refusing to overwrite symlink inside output directory: {target}"
            )
        if target.is_dir():
            for dirpath, dirnames, filenames in os.walk(target, followlinks=False):
                cur = Path(dirpath)
                for entry in (*dirnames, *filenames):
                    child = cur / entry
                    if entry in (".git", ".jj"):
                        raise ValueError(
                            f"refusing to delete nested VCS checkout inside output directory: {child}"
                        )
                    if child.is_symlink():
                        raise ValueError(
                            f"refusing to delete symlink inside output directory: {child}"
                        )

    for target in managed:
        if target.is_dir():
            shutil.rmtree(target)
        elif target.exists():
            target.unlink()


def _extract_stock_sfls(zip_path: Path) -> dict[str, tuple[str, bytes]]:
    """Extract raw AH065_M_V0110.SFL and AH065_P_V0101.SFL members from Yaesu's zip."""
    profile = load_profile(PROFILE_PATH)
    wanted: dict[str, str] = {}
    for comp in profile.get("component", ()):
        board = str(comp.get("board", "")).lower()
        if board in ("main", "panel"):
            wanted[str(comp["name"])] = board
    found: dict[str, tuple[str, bytes]] = {}
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            base = Path(info.filename).name
            if base in wanted:
                found[wanted[base]] = (base, zf.read(info.filename))
    return found


def compose_stage_images(
    stock_main: bytes,
    stock_panel: bytes,
    compiled_local: dict[str, dict[str, list[Region]]],
    stage: BenchStage,
    flash_patches_dir: Path | None,
) -> tuple[bytes, bytes]:
    """Compose and collision-check MAIN + PANEL images for one bench stage."""
    main_buf = bytearray(stock_main)
    panel_buf = bytearray(stock_panel)
    main_written = bytearray(len(main_buf))
    panel_written = bytearray(len(panel_buf))

    def apply_regions(owner: str, by_board: dict[str, list[Region]]) -> None:
        for board, regions in by_board.items():
            if board == "main":
                for reg in regions:
                    _apply_region_checked(
                        main_buf, main_written, reg, board="main", owner=owner
                    )
            elif board == "panel":
                for reg in regions:
                    _apply_region_checked(
                        panel_buf, panel_written, reg, board="panel", owner=owner
                    )
            else:
                raise ValueError(f"{owner}: unsupported board target {board!r}")

    for name in stage.local_patches:
        apply_regions(f"patches/{name}", compiled_local[name])

    for up_name in stage.upstream_patches:
        if flash_patches_dir is None:
            raise ValueError(
                f"{stage.slug}: upstream patch {up_name!r} requires --flash-dir"
            )
        apply_regions(
            f"891flash/{up_name}",
            _load_upstream_patch_regions(up_name, flash_patches_dir),
        )

    return bytes(main_buf), bytes(panel_buf)


def _format_bench_commands(
    out_dir: Path,
    built_stages: Sequence[BenchStage],
    has_upstream: bool,
) -> str:
    lines = [
        "# FT-891 Weekend Bench Flash Kit",
        "",
        f"Generated locally into `{out_dir}` (outside Git/jj). Never transmit without a 50 ohm dummy load.",
        "",
        "## 1. Verify integrity before flashing",
        "",
        "```sh",
        f'cd "{out_dir}"',
        "shasum -a 256 -c SHA256SUMS.txt",
        "```",
        "",
        "## 2. Option A — WebSerial GUI (`891flash`)",
        "",
        "Point `891flash` at this kit's `patches/` folder so all compiled stackable `.patch.json` files appear directly in the browser checklist:",
        "",
        "```sh",
        f'891flash -patches "{out_dir}/patches"',
        "```",
        "",
        "Select `"
        + str(out_dir / "stock")
        + "` as the firmware folder, tick the stage's patches, and flash one board at a time.",
        "",
        "## 3. Option B — Headless CLI (`ft891flash`)",
        "",
        "Replace `$PORT` with your CP210x Enhanced CAT serial device (run `ft891flash --list` first, and verify with `--dry-run` before writing):",
        "",
        "```sh",
        "# Read-only bootloader handshake check (MAIN PGM switch LEFT -> power on)",
        f'ft891flash --dry-run --main "$PORT" "{out_dir}/stock/AH065_M_V0110.bin"',
        "```",
        "",
    ]

    for stage in built_stages:
        lines.append(f"### {stage.title}")
        lines.append("")
        lines.append("```sh")
        lines.append(
            f'ft891flash --main "$PORT" "{out_dir}/stages/{stage.slug}/AH065_M_V0110.bin"'
        )
        if stage.writes_panel:
            lines.append(
                f'ft891flash --panel "$PORT" "{out_dir}/stages/{stage.slug}/AH065_P_V0101.bin"'
            )
        lines.append("```")
        lines.append("")

    if not has_upstream:
        lines.extend(
            [
                "> **Note:** Sibling `fventuri/891flash/patches/` was not found, so Stage 2D (14-mod Recommended Pack) was omitted. Re-run with `--flash-dir /path/to/891flash` to include upstream `voltmeter`, `bandupdown`, `quickdial_fine`, and `waitdefer`.",
                "",
            ]
        )

    lines.extend(
        [
            "## 4. Immediate stock revert",
            "",
            "```sh",
            f'ft891flash --main "$PORT" "{out_dir}/stock/AH065_M_V0110.bin"',
            f'ft891flash --panel "$PORT" "{out_dir}/stock/AH065_P_V0101.bin"',
            "```",
            "",
        ]
    )
    return "\n".join(lines)


def build_bench_kit(
    *,
    out_dir: Path,
    zip_path: Path | None = None,
    main_path: Path | None = None,
    panel_path: Path | None = None,
    flash_dir: Path | None = None,
    gcc_image: str | None = None,
    overwrite: bool = False,
) -> dict[str, object]:
    """Compile all patches and assemble a checksum-verified staged bench kit."""
    resolved_out = ensure_outside_vcs(out_dir)
    if resolved_out.exists() and any(resolved_out.iterdir()) and not overwrite:
        raise FileExistsError(
            f"output directory is not empty: {resolved_out} (pass --overwrite to replace)"
        )

    stock_main, stock_panel = load_stock_images(
        zip_path=zip_path,
        main_path=main_path,
        panel_path=panel_path,
    )
    flash_patches_dir = discover_flash_patches_dir(flash_dir)
    bindir = binutils_dir()
    profile = load_profile(PROFILE_PATH)

    compiled_local: dict[str, dict[str, list[Region]]] = {}
    patch_docs: dict[str, dict[str, object]] = {}
    stock_images = {"main": stock_main, "panel": stock_panel}

    with tempfile.TemporaryDirectory(prefix="ft891-bench-kit-") as tmp:
        tmp_path = Path(tmp)
        for name in LOCAL_PATCH_ORDER:
            spec = read_spec(ROOT / "patches" / name / "patch.toml", profile=profile)
            linked_by_board: dict[str, list[Region]] = {}
            all_by_board: dict[str, list[Region]] = {}
            for board, target in spec.targets.items():
                work = tmp_path / name / board
                work.parent.mkdir(parents=True, exist_ok=True)
                linked = link_target(target, spec.root, bindir, gcc_image, work)
                linked_by_board[board] = linked
                all_by_board[board] = sorted(
                    [*linked, *target.edits], key=lambda r: r.address
                )
            compiled_local[name] = all_by_board
            patch_docs[name] = patch_document(
                spec, linked_by_board, stock_images, stackable=True
            )

    # Compose and collision-check all applicable stages before writing anything
    stage_outputs: list[tuple[BenchStage, bytes, bytes]] = []
    for stage in BENCH_STAGES:
        if stage.requires_upstream and flash_patches_dir is None:
            continue
        m_img, p_img = compose_stage_images(
            stock_main, stock_panel, compiled_local, stage, flash_patches_dir
        )
        stage_outputs.append((stage, m_img, p_img))

    # Clean previously managed artifacts before recreating directories
    if resolved_out.exists():
        _clean_managed_outputs(resolved_out)
    else:
        resolved_out.mkdir(parents=True, exist_ok=True)

    stock_dir = resolved_out / "stock"
    patches_dir = resolved_out / "patches"
    stages_dir = resolved_out / "stages"
    stock_dir.mkdir(parents=True, exist_ok=True)
    patches_dir.mkdir(parents=True, exist_ok=True)
    stages_dir.mkdir(parents=True, exist_ok=True)

    manifest_files: list[Path] = []

    def write_tracked(path: Path, data: bytes) -> None:
        _ensure_safe_output_path(resolved_out, path)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        manifest_files.append(path)

    write_tracked(stock_dir / "AH065_M_V0110.bin", stock_main)
    write_tracked(stock_dir / "AH065_P_V0101.bin", stock_panel)
    if zip_path is not None:
        for _board, (sfl_name, sfl_bytes) in sorted(
            _extract_stock_sfls(zip_path).items()
        ):
            write_tracked(stock_dir / sfl_name, sfl_bytes)

    for name in LOCAL_PATCH_ORDER:
        payload = (json.dumps(patch_docs[name], indent=2) + "\n").encode("utf-8")
        write_tracked(patches_dir / f"{name}.patch.json", payload)

    upstream_copied: list[str] = []
    if flash_patches_dir is not None:
        for up_name in UPSTREAM_RECOMMENDED:
            src = flash_patches_dir / f"{up_name}.patch.json"
            if src.is_file():
                write_tracked(patches_dir / src.name, src.read_bytes())
                upstream_copied.append(up_name)

    built_stages: list[BenchStage] = []
    for stage, m_img, p_img in stage_outputs:
        sdir = stages_dir / stage.slug
        write_tracked(sdir / "AH065_M_V0110.bin", m_img)
        if stage.writes_panel:
            write_tracked(sdir / "AH065_P_V0101.bin", p_img)
        built_stages.append(stage)

    commands_md = _format_bench_commands(
        resolved_out,
        built_stages,
        has_upstream=flash_patches_dir is not None,
    )
    commands_path = resolved_out / "BENCH_COMMANDS.md"
    _ensure_safe_output_path(resolved_out, commands_path)
    commands_path.write_text(commands_md, encoding="utf-8")

    checksum_lines = [
        f"{_sha256_bytes(p.read_bytes())}  {p.relative_to(resolved_out).as_posix()}"
        for p in sorted(manifest_files)
    ]
    sums_path = resolved_out / "SHA256SUMS.txt"
    _ensure_safe_output_path(resolved_out, sums_path)
    sums_path.write_text("\n".join(checksum_lines) + "\n", encoding="utf-8")

    return {
        "out_dir": str(resolved_out),
        "local_patches": list(LOCAL_PATCH_ORDER),
        "upstream_patches": upstream_copied,
        "stages": [s.slug for s in built_stages],
        "files_hashed": len(checksum_lines),
    }


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description=(
            "Build a staged, checksum-verified FT-891 weekend bench flash kit "
            "strictly outside any Git/jj repository."
        )
    )
    p.add_argument(
        "--out-dir",
        required=True,
        type=Path,
        help="Destination directory outside any Git/jj checkout (e.g. /tmp/ft891-bench-kit).",
    )
    p.add_argument(
        "--zip",
        dest="zip_path",
        type=Path,
        default=None,
        help="Path to official FT-891_Firmware_Update_2022_12.zip.",
    )
    p.add_argument(
        "--main",
        dest="main_path",
        type=Path,
        default=None,
        help="Path to decoded AH065_M_V0110.bin (when not passing --zip).",
    )
    p.add_argument(
        "--panel",
        dest="panel_path",
        type=Path,
        default=None,
        help="Path to decoded AH065_P_V0101.bin (when not passing --zip).",
    )
    p.add_argument(
        "--flash-dir",
        type=Path,
        default=None,
        help="Optional path to fventuri/891flash (or its patches/ dir) for Stage 2D.",
    )
    p.add_argument(
        "--gcc-image",
        default=None,
        help="Optional container image override for H8SX GCC builds.",
    )
    p.add_argument(
        "--overwrite",
        action="store_true",
        help="Allow writing into an existing non-empty output directory.",
    )
    return p


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        summary = build_bench_kit(
            out_dir=args.out_dir,
            zip_path=args.zip_path,
            main_path=args.main_path,
            panel_path=args.panel_path,
            flash_dir=args.flash_dir,
            gcc_image=args.gcc_image,
            overwrite=args.overwrite,
        )
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(
        f"Bench kit ready at {summary['out_dir']} "
        f"({len(summary['stages'])} stages, {summary['files_hashed']} checksummed files)"
    )
    print(f"  Verify:  cd {summary['out_dir']!r} && shasum -a 256 -c SHA256SUMS.txt")
    print(f"  Guide:   {Path(str(summary['out_dir'])) / 'BENCH_COMMANDS.md'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
