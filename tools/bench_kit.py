"""Build a checksum-verified staged bench-testing kit outside any Git/jj repo.

Compatibility module retained for unmigrated Python acceptance tests until Tier 3
ports to TypeScript (canonical implementation: tools/bench-kit.ts).

Prepares decoded stock images, stackable `.patch.json` files (with real stock
`expect` bytes), independent candidate `.bin` images, a `SHA256SUMS.txt` manifest,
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
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Mapping, Sequence

from tools.acceptance import (
    FLASH_REVISION,
    FLASH_SIZE,
    UPSTREAM_RECOMMENDED,
    _apply_region_checked,
    _verify_board_image,
    discover_flash_patches_dir,
    load_stock_dsp_dat,
    load_stock_images,
    patch_regions,
    read_upstream_patch,
)
from tools.c674x import compose_dsp_dat, link_dsp_target
from tools.check_allocations import check_no_overlaps, validate_allocations
from tools.patchbuild import (
    PATCH_ID,
    PROFILE_PATH,
    ROOT,
    Region,
    _allocations,
    _patch_ids,
    binutils_dir,
    ensure_outside_vcs,
    link_target,
    load_profile,
    patch_document,
    read_spec,
)

LOCAL_PATCH_ORDER: tuple[str, ...] = (
    "band-filters",
    "data-wide-default",
    "key-bus",
    "display-bus",
    "menu-favorites",
    "shift-multi",
    "softkey-pages",
    "lifecycle-bus",
    "function-pages",
    "profiles",
    "tx-bus",
    "swr-meter",
    "quick-tune",
    "menu-bus",
    "atas-tune",
    "dual-tx-meter",
)


@dataclass(frozen=True)
class BenchStage:
    slug: str
    title: str
    local_patches: tuple[str, ...]
    upstream_patches: tuple[str, ...] = ()
    panel_patches: tuple[str, ...] = ()

    @property
    def main_patches(self) -> tuple[str, ...]:
        return self.local_patches + self.upstream_patches


# Each candidate starts from stock, not from the preceding stage.
BENCH_STAGES: tuple[BenchStage, ...] = (
    BenchStage(
        "stage-2a-band-filters",
        "Stage 2A — band-filters",
        ("menu-bus", "band-filters"),
    ),
    BenchStage(
        "stage-2a-data-wide-default",
        "Stage 2A — DATA width",
        ("menu-bus", "data-wide-default"),
    ),
    BenchStage(
        "stage-2b-ui",
        "Stage 2B — UI",
        ("key-bus", "display-bus", "menu-favorites", "shift-multi", "softkey-pages"),
    ),
    BenchStage(
        "stage-2b-profiles",
        "Stage 2B — Profiles",
        ("key-bus", "lifecycle-bus", "function-pages", "profiles"),
    ),
    BenchStage(
        "stage-2b-quick-tune",
        "Stage 2B — Quick Tune",
        (
            "key-bus",
            "lifecycle-bus",
            "function-pages",
            "tx-bus",
            "display-bus",
            "menu-bus",
            "swr-meter",
            "quick-tune",
        ),
    ),
    BenchStage(
        "stage-2b-atas-tune",
        "Stage 2B — ATAS",
        ("key-bus", "menu-bus", "atas-tune"),
    ),
    BenchStage(
        "stage-2c-dual-tx-meter",
        "Stage 2C — Dual TX meter",
        ("menu-bus", "dual-tx-meter"),
        panel_patches=("dual-tx-meter",),
    ),
    BenchStage(
        "stage-2d-recommended-16mod",
        "Stage 2D — Full 16-mod Recommended Pack with Display Bus",
        LOCAL_PATCH_ORDER,
        UPSTREAM_RECOMMENDED,
        panel_patches=("dual-tx-meter", "ft891_voltmeter"),
    ),
)


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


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
    wanted = {
        comp["name"].upper(): comp
        for comp in profile["component"]
        if comp["board"].lower() in ("main", "panel")
    }
    found = {}
    with zipfile.ZipFile(zip_path) as zf:
        for info in zf.infolist():
            comp = wanted.get(Path(info.filename).name.upper())
            if not comp or info.is_dir():
                continue
            board = comp["board"].lower()
            if board in found:
                raise ValueError(f"duplicate stock SFL for {board}")
            data = _verify_board_image(
                zf.read(info), comp["bytes"], comp["sha256"], comp["name"]
            )
            found[board] = (comp["name"], data)
    if set(found) != {"main", "panel"}:
        raise ValueError("archive must include both MAIN and PANEL SFL files")
    return found


def _validate_stack(docs: dict[str, dict]) -> None:
    # Upstream files historically had no id. Accept ft891_ filenames and
    # canonical IDs (e.g. ifshift_preserve) on either side of a dependency.
    ids = {}
    claims = {}
    for name, doc in docs.items():
        for alias in (name, doc.get("id", name)):
            if not isinstance(alias, str) or not PATCH_ID.fullmatch(alias):
                raise ValueError(f"{name}: invalid patch id {alias!r}")
            key = alias.removeprefix("ft891_")
            if ids.setdefault(key, name) != name:
                raise ValueError(f"duplicate patch id: {key}")
        for field in ("allocations", "conflicts", "requires"):
            if field in doc and doc[field] is None:
                raise ValueError(f"{name}: invalid null {field}")
        allocations = _allocations(doc.get("allocations"))
        for bucket, spans in vars(allocations).items():
            for span in spans:
                claims.setdefault(bucket, []).append((span.start, span.end, name))

    for name, doc in docs.items():
        for field in ("requires", "conflicts"):
            for ref in _patch_ids(doc.get(field), f"{name}.{field}"):
                other = ids.get(ref.removeprefix("ft891_"))
                if field == "requires" and (not other or other == name):
                    raise ValueError(f"{name} requires {ref}")
                if field == "conflicts" and other:
                    raise ValueError(f"{name} conflicts with {other}")
    for bucket, entries in claims.items():
        check_no_overlaps(entries, bucket)


def compose_stage_images(
    stock_main: bytes,
    stock_panel: bytes,
    patch_docs: dict[str, dict],
    stage: BenchStage,
) -> tuple[bytes, bytes]:
    """Validate and apply exactly the documents that will ship with the kit."""
    names = stage.main_patches
    if len(names) != len(set(names)):
        raise ValueError(f"{stage.slug}: duplicate patch")
    missing = set(names) - patch_docs.keys()
    if missing:
        raise ValueError(f"{stage.slug}: missing patch documents: {sorted(missing)}")
    if not set(stage.panel_patches).issubset(names):
        raise ValueError(f"{stage.slug}: unidentified PANEL patch")
    docs = {name: patch_docs[name] for name in names}
    _validate_stack(docs)
    stock = {"main": stock_main, "panel": stock_panel}
    buffers = {board: bytearray(data) for board, data in stock.items()}
    written = {board: bytearray(len(data)) for board, data in stock.items()}
    for name, doc in docs.items():
        targets = patch_regions(doc, stock, name)
        expected = {"main", "panel"} if name in stage.panel_patches else {"main"}
        if targets.keys() != expected:
            raise ValueError(
                f"{stage.slug}: unexpected board targets for {name}: {sorted(targets)}"
            )
        for board, regions in targets.items():
            for region in regions:
                _apply_region_checked(
                    buffers[board], written[board], region, board=board, owner=name
                )
    return bytes(buffers["main"]), bytes(buffers["panel"])


def _flash_sum(data: bytes) -> str:
    """Expected 0x4B reply for a decoded MAIN or PANEL image, not a file hash."""
    if len(data) != FLASH_SIZE:
        raise ValueError(f"expected {FLASH_SIZE} decoded MCU bytes, got {len(data)}")
    # December 2022 YFSW023 adds this after summing the image for both MCUs.
    # It does not establish boot ROM coverage or imply any extra file bytes.
    return f"0x{sum(data) + 0x01FE0000:08X}"


def _discover_dsp_0205_patches(profile: dict) -> list[str]:
    """Return local DSP patch slugs targeting DSP 02-05 (CS4270)."""
    patches_dir = ROOT / "patches"
    if not patches_dir.is_dir():
        return []
    found: list[str] = []
    for pdir in sorted(patches_dir.iterdir()):
        spec_path = pdir / "patch.toml"
        if not pdir.is_dir() or not spec_path.is_file():
            continue
        spec = read_spec(spec_path, profile=profile)
        dsp = spec.targets.get("dsp")
        if (
            dsp is not None
            and dsp.hardware_guard is not None
            and dsp.release == "02-05"
            and dsp.hardware_guard.codec == "CS4270"
            and "02-05" in dsp.hardware_guard.compatible_versions
        ):
            found.append(pdir.name)
    return found


def _format_bench_commands(
    out_dir: Path,
    built_stages: Sequence[BenchStage],
    has_upstream: bool,
    flash_sums: dict[str, str],
    dsp_0205_patches: Sequence[str] = (),
    dsp_sha256s: Mapping[str, str] | None = None,
) -> str:
    lines = [
        "# FT-891 Weekend Bench Flash Kit",
        "",
        f"Generated locally into `{out_dir}` (outside Git/jj).",
        "",
        "> **These are independent builds, not a test sequence.** Follow the [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md), including two verified FRAM captures. The full pack includes Quick Tune and ATAS; it is not the restricted Step 2D trial. Use a rated 50 ohm dummy load for transmitter checks. Live ATAS tuning requires a separate antenna setup, never the dummy load.",
        "",
        "## 1. Verify integrity before flashing",
        "",
        "```sh",
        f'cd "{out_dir}"',
        "shasum -a 256 -c SHA256SUMS.txt",
        "```",
        "",
        "## Before each board update (including stock recovery)",
        "",
        f"Use the tools built from `rwjblue/891flash@{FLASH_REVISION}`, even for stock. A dry run checks the bootloader, not the contents of flash. Verify the physical radio and target board separately.",
        "",
        "Back up settings. Turn off the radio and DC supply, unplug DC and disconnect the antenna, microphone, key, accessories and other cables. Use only stable DC and the update USB cable. Close CAT software and confirm the target board and image before writing.",
        "",
        "- **MAIN:** With the PSU OFF, slide rear PGM LEFT. Reconnect DC and USB, then switch on the supply. Leave the screen blank; never press [PWR/LOCK] with PGM LEFT. After the update, switch the PSU OFF before returning PGM RIGHT.",
        "- **PANEL writes are blocked in the kit**, including stock rollback. Keep both halves of paired stages offline, including in the GUI. The hosted study's experimental checksum path is separate. Neither a complete map nor a checksum qualifies PANEL readback through MAIN.",
        "- Do not interrupt power or USB during programming or verification. Require both the expected 0x4B total below and a full same-session byte comparison. Missing or mismatched results mean stop: do not retry, transmit or advance to another board.",
        "- These are [Yaesu updater predictions](https://github.com/rwjblue/ft-891-firmware-study/issues/190), not SHA-256: sum the 393,216 decoded bytes and add 0x01FE0000. These totals do not authorize a write.",
        "- The [paired Web Flasher report](https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-12.md#paired-main-and-panel) "
        "for `0CC-000QC7` describes one radio, not a kit stage. The hosted PANEL check is checksum only, "
        "not full readback. The installed files and running relay are unknown.",
        "- For candidates with band-filters, restore stock MAIN before Service Alignment Mode. Check XIT before transmitting.",
        "",
        "| Image | Expected 0x4B sum |",
        "| --- | --- |",
        *(f"| `{path}` | `{value}` |" for path, value in sorted(flash_sums.items())),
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
        + "` as the firmware folder, select only a MAIN-only stage below. Do not start a paired install. The names below are patch file stems. Each candidate starts from stock; the lists are not cumulative.",
        "",
        "## 3. Option B — Headless CLI (`ft891flash`)",
        "",
        "Replace `$PORT` with your CP210x Enhanced CAT serial device (run `ft891flash --list` first, and verify with `--dry-run` before writing):",
        "",
        "```sh",
        "# MAIN file and handshake check only: follow the PSU and PGM procedure above",
        f'ft891flash --dry-run --main "$PORT" "{out_dir}/stock/AH065_M_V0110.bin"',
        "```",
        "",
    ]

    for stage in built_stages:
        lines.append(f"### {stage.title}")
        lines.append("")
        lines.append("- MAIN: " + ", ".join(stage.main_patches))
        if stage.panel_patches:
            lines.append("- PANEL: " + ", ".join(stage.panel_patches))
            lines.extend(
                [
                    "",
                    "**Offline only.** Do not install either half. Verify the files without a port:",
                    "",
                    "```sh",
                    f'ft891flash --main --preflight "{out_dir}/stages/{stage.slug}/AH065_M_V0110.bin"',
                    f'ft891flash --panel --preflight "{out_dir}/stages/{stage.slug}/AH065_P_V0101.bin"',
                    "```",
                    "",
                ]
            )
            continue
        else:
            lines.append(
                "- PANEL: stock (no write). Rollback: restore stock MAIN only; leave PANEL untouched."
            )
        lines.append("")
        lines.append("```sh")
        lines.append(
            f'ft891flash --main --readback "$PORT" "{out_dir}/stages/{stage.slug}/AH065_M_V0110.bin"'
        )
        lines.append("```")
        lines.append("")

    if has_upstream:
        lines.extend(
            [
                "Recommended patch files verified against the pinned revision above.",
                "",
            ]
        )
    else:
        lines.extend(
            [
                f"> **Note:** Stage 2D (16-mod Recommended Pack) was omitted. Re-run with `--flash-dir /path/to/891flash` at `rwjblue/891flash@{FLASH_REVISION}`.",
                "",
            ]
        )

    if dsp_0205_patches:
        lines.extend(
            [
                "## Optional DSP 02-05 (CS4270-only) stages",
                "",
                "> **WARNING — HARDWARE CHECK REQUIRED (`Menu 18-02 == 02-05` ONLY):** "
                "These opt-in DSP stages target **CS4270** hardware (`Menu 18-02 DSP VERSION == 02-05`) only. "
                "Do **NOT** flash them to `V02-06` or rev-5 `V02-08` (`TLV320AIC3204`) radios — confirm `Menu 18-02` reads `02-05` before entering `DSP WRITE MODE` (`[PWR/LOCK]+[F]+[C]`). "
                "DSP stages are excluded from universal Stage 2D.",
                "",
            ]
        )
        stock_dsp_sha = (dsp_sha256s or {}).get("stock", "<sha256>")
        for name in dsp_0205_patches:
            stage_dsp_sha = (dsp_sha256s or {}).get(name, "<sha256>")
            lines.extend(
                [
                    f"### DSP 02-05 — `{name}` (opt-in, CS4270-only)",
                    "",
                    f"- DSP (`02-05` / `CS4270` only): `{name}`",
                    "- Stock recovery: flash `stock/AH065_V0205.dat` via `ft891flash --dsp --installed-version 02-05`.",
                    "",
                    "```sh",
                    "# 1. Normal mode (read-only CAT version check — confirms installed DSP == 02-05):",
                    'ft891flash --check-versions "$PORT"',
                    "# 2. Enter DSP WRITE MODE ([PWR/LOCK]+[F]+[C]), then flash with version and SHA-256 guards:",
                    f'ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:{stage_dsp_sha}" "$PORT" "{out_dir}/stages/dsp-0205-{name}/AH065_V0205.dat"',
                    "# Stock DSP 02-05 rollback:",
                    f'ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:{stock_dsp_sha}" "$PORT" "{out_dir}/stock/AH065_V0205.dat"',
                    "```",
                    "",
                ]
            )

    lines.extend(
        [
            "## 4. Stock MAIN rollback",
            "",
            "For a MAIN-only trial, stop after restoring MAIN. Never write PANEL to undo a MAIN-only change.",
            "",
            "```sh",
            f'ft891flash --main --readback "$PORT" "{out_dir}/stock/AH065_M_V0110.bin"',
            "```",
            "",
        ]
    )
    lines.extend(
        [
            "## Interrupted write or failed verification",
            "",
            "If erase completion is unknown (including an erase timeout), keep power on and USB connected. Do not retry or power-cycle while erase may still be active. If unsure, contact Yaesu service. Proceed with recovery only once idle.",
            "",
            "A mixed pair of complete images is not an interrupted-write test. Do not boot normally or transmit with an incomplete image. For MAIN only, follow the stock procedure above. For PANEL consult Yaesu service; do not bypass the write block. If update mode is unavailable, consult Yaesu service. After successful recovery, power down, confirm PGM RIGHT, restart and verify versions in 18-01 and 18-03.",
            "",
            "Record physical trials separately in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).",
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
    dsp_path: Path | None = None,
    flash_dir: Path | None = None,
    gcc_image: str | None = None,
    overwrite: bool = False,
    include_dsp_0205: bool = False,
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

    stock_sfls = _extract_stock_sfls(zip_path) if zip_path is not None else {}
    validate_allocations(
        [ROOT / "patches" / name / "patch.toml" for name in LOCAL_PATCH_ORDER]
    )
    patch_docs: dict[str, dict] = {}
    stock_images = {"main": stock_main, "panel": stock_panel}

    with tempfile.TemporaryDirectory(prefix="ft891-bench-kit-") as tmp:
        tmp_path = Path(tmp)
        for name in LOCAL_PATCH_ORDER:
            spec = read_spec(ROOT / "patches" / name / "patch.toml", profile=profile)
            linked_by_board: dict[str, list[Region]] = {}
            for board, target in spec.targets.items():
                work = tmp_path / name / board
                work.parent.mkdir(parents=True, exist_ok=True)
                linked = link_target(target, spec.root, bindir, gcc_image, work)
                linked_by_board[board] = linked
            patch_docs[name] = patch_document(
                spec, linked_by_board, stock_images, stackable=True
            )

    upstream_sources = {}
    if flash_patches_dir is not None:
        for name in UPSTREAM_RECOMMENDED:
            src = flash_patches_dir / f"{name}.patch.json"
            upstream_sources[name] = read_upstream_patch(src)
            patch_docs[name] = json.loads(upstream_sources[name])

    # Compose and collision-check all applicable stages before writing anything
    stage_outputs: list[tuple[BenchStage, bytes, bytes]] = []
    for stage in BENCH_STAGES:
        if stage.upstream_patches and flash_patches_dir is None:
            continue
        m_img, p_img = compose_stage_images(stock_main, stock_panel, patch_docs, stage)
        stage_outputs.append((stage, m_img, p_img))

    # Opt-in DSP 02-05 (CS4270-only) stages — never part of universal Stage 2D
    stock_dsp: bytes | None = None
    dsp_patch_docs: dict[str, dict] = {}
    dsp_stage_outputs: list[tuple[str, bytes]] = []
    if include_dsp_0205:
        stock_dsp = load_stock_dsp_dat(zip_path=zip_path, dsp_path=dsp_path)
        if stock_dsp is None:
            raise ValueError(
                "--include-dsp-0205 requires --zip (containing AH065_V0205.dat) or --dsp"
            )
        dsp_names = _discover_dsp_0205_patches(profile)
        for name in dsp_names:
            spec = read_spec(ROOT / "patches" / name / "patch.toml", profile=profile)
            dsp_spec = replace(spec, targets={"dsp": spec.targets["dsp"]})
            linked_dsp, _, _ = link_dsp_target(dsp_spec.targets["dsp"], dsp_spec.root)
            doc = patch_document(
                dsp_spec, {"dsp": linked_dsp}, {"dsp": stock_dsp}, stackable=True
            )
            dsp_patch_docs[name] = doc
            dsp_stage_outputs.append((name, compose_dsp_dat(stock_dsp, [doc])))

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
    flash_sums = {}

    def write_tracked(path: Path, data: bytes) -> None:
        _ensure_safe_output_path(resolved_out, path)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        manifest_files.append(path)
        if path.suffix == ".bin":
            flash_sums[path.relative_to(resolved_out).as_posix()] = _flash_sum(data)

    write_tracked(stock_dir / "AH065_M_V0110.bin", stock_main)
    write_tracked(stock_dir / "AH065_P_V0101.bin", stock_panel)
    for sfl_name, sfl_bytes in stock_sfls.values():
        write_tracked(stock_dir / sfl_name, sfl_bytes)
    if stock_dsp is not None:
        write_tracked(stock_dir / "AH065_V0205.dat", stock_dsp)

    for name in LOCAL_PATCH_ORDER:
        payload = (json.dumps(patch_docs[name], indent=2) + "\n").encode("utf-8")
        write_tracked(patches_dir / f"{name}.patch.json", payload)

    for name, doc in dsp_patch_docs.items():
        payload = (json.dumps(doc, indent=2) + "\n").encode("utf-8")
        write_tracked(patches_dir / f"{name}.patch.json", payload)

    for name, raw in upstream_sources.items():
        write_tracked(patches_dir / f"{name}.patch.json", raw)

    built_stages: list[BenchStage] = []
    for stage, m_img, p_img in stage_outputs:
        sdir = stages_dir / stage.slug
        write_tracked(sdir / "AH065_M_V0110.bin", m_img)
        if stage.panel_patches:
            write_tracked(sdir / "AH065_P_V0101.bin", p_img)
        built_stages.append(stage)

    dsp_sha256s: dict[str, str] = {}
    if stock_dsp is not None:
        dsp_sha256s["stock"] = _sha256_bytes(stock_dsp)
    for name, dat_bytes in dsp_stage_outputs:
        sdir = stages_dir / f"dsp-0205-{name}"
        write_tracked(sdir / "AH065_V0205.dat", dat_bytes)
        dsp_sha256s[name] = _sha256_bytes(dat_bytes)

    commands_md = _format_bench_commands(
        resolved_out,
        built_stages,
        has_upstream=flash_patches_dir is not None,
        flash_sums=flash_sums,
        dsp_0205_patches=list(dsp_patch_docs),
        dsp_sha256s=dsp_sha256s,
    )
    write_tracked(resolved_out / "BENCH_COMMANDS.md", commands_md.encode("utf-8"))

    checksum_lines = [
        f"{_sha256_bytes(p.read_bytes())}  {p.relative_to(resolved_out).as_posix()}"
        for p in sorted(manifest_files)
    ]
    sums_path = resolved_out / "SHA256SUMS.txt"
    _ensure_safe_output_path(resolved_out, sums_path)
    sum_comments = [
        f"# Expected 0x4B User MAT {value}  {path}"
        for path, value in sorted(flash_sums.items())
    ]
    sums_path.write_text(
        "\n".join(checksum_lines + sum_comments) + "\n", encoding="utf-8"
    )

    return {
        "out_dir": str(resolved_out),
        "local_patches": list(LOCAL_PATCH_ORDER),
        "dsp_0205_patches": list(dsp_patch_docs),
        "upstream_patches": list(upstream_sources),
        "stages": [s.slug for s in built_stages]
        + [f"dsp-0205-{name}" for name in dsp_patch_docs],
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
        "--dsp",
        dest="dsp_path",
        type=Path,
        default=None,
        help="Path to stock AH065_V0205.dat (for --include-dsp-0205 without --zip).",
    )
    p.add_argument(
        "--include-dsp-0205",
        action="store_true",
        help="Opt-in: include DSP 02-05 (CS4270-only, Menu 18-02 == 02-05) stages outside Stage 2D.",
    )
    p.add_argument(
        "--flash-dir",
        type=Path,
        default=None,
        help=f"Path to rwjblue/891flash at {FLASH_REVISION} (or its patches/ dir) for Stage 2D.",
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
            dsp_path=args.dsp_path,
            flash_dir=args.flash_dir,
            gcc_image=args.gcc_image,
            overwrite=args.overwrite,
            include_dsp_0205=args.include_dsp_0205,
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
