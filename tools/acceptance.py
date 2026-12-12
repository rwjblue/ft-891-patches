"""Ember-QUnit-style acceptance test harness for FT-891 firmware patches.

Runs real compiled H8SX patches on the full dual-MCU simulator
(`ft-891-firmware-study`'s ``RadioSim``) with sub-millisecond snapshot/restore
isolation between tests.

No Yaesu firmware is bundled or committed in this repository; operators pass
their own official ``FT-891_Firmware_Update_2022_12.zip`` (or pre-decoded
``AH065_M_V0110.bin`` + ``AH065_P_V0101.bin``) via CLI flags or environment
variables:

    mise -E h8 run test-acceptance --zip /path/to/FT-891_Firmware_Update_2022_12.zip
    FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance menu-favorites
"""

from __future__ import annotations

import argparse
import atexit
import concurrent.futures
import contextlib
import hashlib
import io
import json
import multiprocessing
import os
import sys
import tempfile
import time
import tomllib
import unittest
import zipfile
from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from tools.patchbuild import (
    PROFILE_PATH,
    ROOT,
    Region,
    binutils_dir,
    link_target,
    load_profile,
    read_spec,
)

FLASH_PIN = tomllib.loads((ROOT / "data/891flash.toml").read_text(encoding="utf-8"))
FLASH_REVISION = FLASH_PIN["revision"]
UPSTREAM_RECOMMENDED = tuple(FLASH_PIN["recommended_sha256"])

FLASH_SIZE = 393216  # 384 KiB H8SX/1653 flash
LCD_W = 160
LCD_H = 48
LCD_FB_SIZE = 960

# Clean-room 43-byte additive cipher table for Yaesu FT-891 .SFL files
# (documented in MIT-licensed fventuri/ft891-internals and fventuri/891flash).
_SFL_CIPHER_TABLE = (
    0x1E,
    0x27,
    0x1B,
    0x12,
    0x11,
    0x16,
    0x19,
    0x17,
    0x24,
    0x25,
    0x29,
    0x1C,
    0x0D,
    0x0B,
    0x06,
    0x04,
    0x03,
    0x01,
    0x02,
    0x05,
    0x07,
    0x0C,
    0x0E,
    0x0F,
    0x18,
    0x1D,
    0x20,
    0x22,
    0x2A,
    0x2B,
    0x08,
    0x09,
    0x0A,
    0x10,
    0x13,
    0x14,
    0x15,
    0x1A,
    0x1F,
    0x21,
    0x28,
    0x23,
    0x26,
)

# Stock MAIN 01-10 RAM addresses (see ft-891-firmware-study data/map/MAIN-01-10/).
MAIN_RADIO_MODE_FLAGS = 0xFF2023
MAIN_CW_EDIT_LIST_FLAGS = 0xFF2024
MAIN_PANEL_POPUP_FLAGS = 0xFF2031
MAIN_PANEL_LIST_FLAGS = 0xFF2032
MAIN_PANEL_SPECIAL_FLAGS = 0xFF2045
MAIN_TX_RX_SEQ_STATE = 0xFF23FC
MAIN_SOFTKEY_FOCUS_TIMER = 0xFF247A
MAIN_OP_PAYLOAD_BASE = 0xFF2494
MAIN_MENU_SELECTED_INDEX = 0xFF8CD6
MAIN_SOFT_KEY_ASSIGNMENTS = 0xFF8CEE

# Operating-screen 0x20 payload field offsets (identical on MAIN 0xFF2494 and PANEL 0xFF295B).
PANEL_OP_PAYLOAD_BASE = 0xFF295B
OP_OFF_VFO_MEM_KIND = 0
OP_OFF_OVERLAY_FLAGS = 7
OP_OFF_METER_MODE = 12
OP_OFF_METER_VALUE = 13
OP_OFF_SUB_FREQ_FLAGS = 36
OP_OFF_SUB_TEXT_LINE = 41  # 15 ASCII bytes
OP_OFF_SOFTKEY_0 = 100  # 4 x 6 bytes (100..123)
OP_OFF_TOAST_CENTER = 124  # 28 ASCII bytes (14 + 14)
OP_OFF_DUAL_TX_MODE = 168  # dual-tx-meter wire byte 0
OP_OFF_DUAL_TX_BAR = 169  # dual-tx-meter wire byte 1

# Dual TX secondary meter mode IDs (matches patches/dual-tx-meter: 0 = off, 0x80 | scale).
METER_NAMES = {
    0x00: "NONE",
    0x80: "PO",
    0x81: "ALC",
    0x82: "SWR",
    0x83: "COMP",
    0x84: "ID",
}
METER_IDS = {name: code for code, name in METER_NAMES.items()}

SHIFT_LABELS_PATH = ROOT / "patches" / "menu-favorites" / "shift-labels.toml"


class AcceptanceConfigError(RuntimeError):
    """Raised when local stock firmware or ft-891-firmware-study is missing."""


@dataclass(frozen=True)
class SoftKey:
    """Decoded 6-byte operating-screen bottom soft-key slot."""

    label: str
    inverted: bool
    blinking: bool
    raw_attr: int


@dataclass(frozen=True)
class MenuState:
    """Current numbered Menu UI state read from MAIN RAM."""

    open: bool
    editing: bool
    index: int
    menu_id: str | None


@dataclass(frozen=True)
class DualTxMeterState:
    """Live dual-TX meter wire state observed on both MAIN and PANEL MCUs."""

    primary_mode_byte: int
    primary_bar: int
    main_secondary_mode: int
    main_secondary_bar: int
    panel_secondary_mode: int
    panel_secondary_bar: int

    @property
    def main_secondary_name(self) -> str:
        return METER_NAMES.get(
            self.main_secondary_mode, f"0x{self.main_secondary_mode:02x}"
        )

    @property
    def panel_secondary_name(self) -> str:
        return METER_NAMES.get(
            self.panel_secondary_mode, f"0x{self.panel_secondary_mode:02x}"
        )


def _parse_srec(rec: str) -> tuple[str, int, bytes]:
    if len(rec) < 4 or rec[0] != "S":
        raise ValueError("invalid S-record header")
    rtype = rec[1]
    try:
        count = int(rec[2:4], 16)
    except ValueError as exc:
        raise ValueError(f"invalid S{rtype} byte count") from exc
    if count < 2 or len(rec) < 4 + count * 2:
        raise ValueError(f"truncated S{rtype} record")
    try:
        raw = bytes.fromhex(rec[4 : 4 + count * 2])
    except ValueError as exc:
        raise ValueError(f"invalid hex in S{rtype} record") from exc
    if (count + sum(raw)) & 0xFF != 0xFF:
        raise ValueError(f"bad checksum in S{rtype} record")
    if rtype == "0":
        return ("skip", 0, b"")
    if rtype in ("7", "8", "9"):
        return ("end", 0, b"")
    addr_lens = {"1": 2, "2": 3, "3": 4}
    addr_len = addr_lens.get(rtype)
    if addr_len is None:
        return ("skip", 0, b"")
    data_len = count - addr_len - 1
    if data_len < 0:
        raise ValueError(f"invalid S{rtype} data length")
    addr = int.from_bytes(raw[:addr_len], "big")
    return ("data", addr, raw[addr_len : addr_len + data_len])


def decode_sfl(raw: bytes, *, flash_size: int = FLASH_SIZE) -> bytes:
    """Decode a Yaesu FT-891 ``.SFL`` stream into a raw 384 KiB flash image."""
    image = bytearray(b"\xff" * flash_size)
    ctr = 0
    vs_seen = False
    data_records = 0
    table = _SFL_CIPHER_TABLE
    table_len = len(table)

    for line in raw.splitlines():
        if not line or line.startswith(b";"):
            continue
        if line.startswith(b"VS"):
            vs_seen = True
            prefix = "S0"
            enc = line[2:]
        elif not vs_seen:
            continue
        else:
            prefix = ""
            enc = line

        chars = [prefix]
        for b in enc:
            plain = (b - table[ctr]) & 0xFF
            ctr = (ctr + 1) % table_len
            chars.append(chr(plain))
        decoded = "".join(chars)
        kind, addr, data = _parse_srec(decoded)
        if kind == "end":
            if data_records == 0:
                raise ValueError("SFL ended before any firmware data records")
            return bytes(image)
        if kind == "data":
            data_records += 1
            if addr < flash_size:
                end = min(addr + len(data), flash_size)
                image[addr:end] = data[: end - addr]

    if not vs_seen:
        raise ValueError("no VS record found — not a valid Yaesu .SFL file")
    if data_records == 0:
        raise ValueError("SFL contained no firmware data records")
    return bytes(image)


def _decode_firmware_bytes(raw: bytes, *, filename: str = "") -> bytes:
    if len(raw) == FLASH_SIZE and not filename.lower().endswith(".sfl"):
        return raw
    return decode_sfl(raw)


def _verify_board_image(
    data: bytes, expected_size: int, expected_sha256: str, label: str
) -> bytes:
    if len(data) != expected_size:
        raise ValueError(
            f"{label}: expected {expected_size} bytes, got {len(data)} bytes"
        )
    digest = hashlib.sha256(data).hexdigest()
    if digest != expected_sha256:
        raise ValueError(
            f"{label}: SHA-256 mismatch (got {digest[:12]}..., "
            f"expected {expected_sha256[:12]}...)"
        )
    return data


def load_stock_images(
    *,
    zip_path: Path | None = None,
    main_path: Path | None = None,
    panel_path: Path | None = None,
    profile_path: Path = PROFILE_PATH,
) -> tuple[bytes, bytes]:
    """Load and SHA-256-verify stock MAIN 01-10 and PANEL 01-01 flash images."""
    profile = load_profile(profile_path)
    by_board = {str(c["board"]).lower(): c for c in profile["component"]}
    main_meta = by_board["main"]
    panel_meta = by_board["panel"]

    if zip_path is not None:
        if not zip_path.is_file():
            raise AcceptanceConfigError(f"stock firmware zip not found: {zip_path}")
        main_raw: bytes | None = None
        panel_raw: bytes | None = None
        with zipfile.ZipFile(zip_path) as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                base = Path(info.filename).name.upper()
                if base == "AH065_M_V0110.SFL":
                    main_raw = zf.read(info)
                elif base == "AH065_P_V0101.SFL":
                    panel_raw = zf.read(info)
        if main_raw is None or panel_raw is None:
            raise ValueError(
                f"{zip_path}: archive must contain AH065_M_V0110.SFL and AH065_P_V0101.SFL"
            )
        main_img = _verify_board_image(
            decode_sfl(main_raw),
            main_meta["decoded_bytes"],
            main_meta["decoded_sha256"],
            "MAIN 01-10 (from zip)",
        )
        panel_img = _verify_board_image(
            decode_sfl(panel_raw),
            panel_meta["decoded_bytes"],
            panel_meta["decoded_sha256"],
            "PANEL 01-01 (from zip)",
        )
        return main_img, panel_img

    if main_path is not None and panel_path is not None:
        if not main_path.is_file():
            raise AcceptanceConfigError(f"MAIN firmware file not found: {main_path}")
        if not panel_path.is_file():
            raise AcceptanceConfigError(f"PANEL firmware file not found: {panel_path}")
        main_img = _verify_board_image(
            _decode_firmware_bytes(main_path.read_bytes(), filename=main_path.name),
            main_meta["decoded_bytes"],
            main_meta["decoded_sha256"],
            str(main_path),
        )
        panel_img = _verify_board_image(
            _decode_firmware_bytes(panel_path.read_bytes(), filename=panel_path.name),
            panel_meta["decoded_bytes"],
            panel_meta["decoded_sha256"],
            str(panel_path),
        )
        return main_img, panel_img

    raise AcceptanceConfigError(
        "No stock FT-891 firmware configured. Pass --zip /path/to/FT-891_Firmware_Update_2022_12.zip "
        "(or --main ... --panel ...), or set FT891_STOCK_ZIP (or FT891_MAIN_BIN + FT891_PANEL_BIN)."
    )


def decode_softkeys(payload: bytes) -> list[SoftKey]:
    """Decode the 4 bottom soft-key boxes from a 0x20 operating payload buffer."""
    out: list[SoftKey] = []
    for slot in range(4):
        off = OP_OFF_SOFTKEY_0 + slot * 6
        raw = payload[off : off + 6]
        attr = raw[0]
        length = min(attr & 0x07, 5)
        label = raw[1 : 1 + length].decode("ascii", errors="replace").strip()
        out.append(
            SoftKey(
                label=label,
                inverted=bool(attr & 0x80),
                blinking=bool(attr & 0x40),
                raw_attr=attr,
            )
        )
    return out


def decode_sub_line(payload: bytes) -> str | None:
    """Decode the 15-char Page 4 sub-display text line if enabled."""
    if not (payload[OP_OFF_SUB_FREQ_FLAGS] & 0x01):
        return None
    raw = payload[OP_OFF_SUB_TEXT_LINE : OP_OFF_SUB_TEXT_LINE + 15]
    return raw.decode("ascii", errors="replace").rstrip()


def decode_toast_text(payload: bytes) -> str:
    """Decode the 28-character center toast buffer (lines 1 + 2)."""
    raw = payload[OP_OFF_TOAST_CENTER : OP_OFF_TOAST_CENTER + 28]
    return raw.replace(b"\x00", b" ").decode("ascii", errors="replace").strip()


def load_menu_id_tables(
    path: Path = SHIFT_LABELS_PATH,
) -> tuple[dict[str, int], dict[int, str]]:
    """Return (menu_id -> index, index -> menu_id) from shift-labels.toml."""
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    id_to_index: dict[str, int] = {}
    index_to_id: dict[int, str] = {}
    for idx, entry in enumerate(data["menu"]):
        mid = str(entry["id"])
        id_to_index[mid] = idx
        index_to_id[idx] = mid
    return id_to_index, index_to_id


def lcd_region_diff_count(
    fb_a: bytes,
    fb_b: bytes,
    *,
    region: tuple[int, int, int, int] | None = None,
) -> int:
    """Count differing pixels between two 160x48 framebuffers (optional x,y,w,h box)."""
    if len(fb_a) != LCD_FB_SIZE or len(fb_b) != LCD_FB_SIZE:
        raise ValueError(f"expected {LCD_FB_SIZE}-byte LCD framebuffers")
    x0, y0, w, h = region if region is not None else (0, 0, LCD_W, LCD_H)
    x1 = min(LCD_W, x0 + w)
    y1 = min(LCD_H, y0 + h)
    diff = 0
    for y in range(max(0, y0), y1):
        page = y >> 3
        bit = 1 << (y & 7)
        base = page * LCD_W
        for x in range(max(0, x0), x1):
            if (fb_a[base + x] ^ fb_b[base + x]) & bit:
                diff += 1
    return diff


def discover_study_dir(explicit: Path | None = None) -> Path:
    """Locate the sibling rwjblue/ft-891-firmware-study checkout."""
    candidates: list[Path] = []
    if explicit is not None:
        candidates.append(explicit.expanduser())
    env_dir = os.environ.get("FT891_STUDY_DIR")
    if env_dir:
        candidates.append(Path(env_dir).expanduser())
    # Sibling checkout next to this repo (or next to main repo if in a workspace)
    candidates.append(ROOT.parent / "ft-891-firmware-study")
    candidates.append(
        Path.home() / "src" / "github" / "rwjblue" / "ft-891-firmware-study"
    )
    for cand in candidates:
        if (cand / "ft891study" / "radiosim.py").is_file():
            return cand.resolve()
    raise AcceptanceConfigError(
        "Could not locate ft-891-firmware-study (needed for RadioSim). "
        "Pass --study-dir /path/to/ft-891-firmware-study or set FT891_STUDY_DIR."
    )


def discover_flash_patches_dir(explicit: Path | None = None) -> Path | None:
    """Do not fall back to a different checkout for a configured source."""
    configured = explicit or os.environ.get("FT891_FLASH_DIR")
    roots = (
        [Path(configured).expanduser()]
        if configured
        else [ROOT.parent / "891flash", Path.home() / "src/github/rwjblue/891flash"]
    )
    for root in roots:
        for candidate in (root / "patches", root):
            if candidate.is_dir() and any(candidate.glob("*.patch.json")):
                return candidate.resolve()
    if configured:
        raise AcceptanceConfigError(
            f"No 891flash patches in {configured}; use rwjblue/891flash at {FLASH_REVISION}"
        )
    return None


def read_upstream_patch(path: Path) -> bytes:
    """Verify the exact bytes consumed, including from a patches-only export."""
    raw = path.read_bytes()
    name = path.name.removesuffix(".patch.json")
    expected = FLASH_PIN["recommended_sha256"].get(name)
    if expected is not None and hashlib.sha256(raw).hexdigest() != expected:
        raise ValueError(
            f"{path}: patch SHA-256 mismatch; use rwjblue/891flash at {FLASH_REVISION}"
        )
    return raw


def import_radiosim(study_dir: Path | None = None) -> Any:
    """Import and return ``ft891study.radiosim`` with snapshot/restore verified."""
    resolved = discover_study_dir(study_dir)
    resolved_str = str(resolved)
    if resolved_str not in sys.path:
        sys.path.insert(0, resolved_str)
    import ft891study.radiosim as radiosim_mod

    if not hasattr(radiosim_mod.RadioSim, "snapshot") or not hasattr(
        radiosim_mod.RadioSim, "restore"
    ):
        raise AcceptanceConfigError(
            f"{resolved} has an older ft891study.radiosim without snapshot()/restore(); "
            "pull latest rwjblue/ft-891-firmware-study."
        )
    return radiosim_mod


def _apply_region_checked(
    buf: bytearray,
    written: bytearray,
    region: Region,
    *,
    board: str,
    owner: str,
) -> None:
    start = region.address
    end = start + len(region.data)
    if start < 0 or end > len(buf):
        raise ValueError(
            f"{owner} ({board}): region {start:#x}..{end:#x} out of range ({len(buf):#x})"
        )
    for i in range(start, end):
        if written[i]:
            raise ValueError(
                f"{owner} ({board}): byte collision at {i:#x} with an earlier patch in stack"
            )
    original = bytes(buf[start:end])
    if region.erased and original != b"\xff" * len(region.data):
        raise ValueError(f"{owner} ({board}): region {start:#x} is not erased (0xff)")
    if region.expect is not None and original != region.expect:
        raise ValueError(
            f"{owner} ({board}): expect mismatch at {start:#x}: "
            f"expected {region.expect.hex()}, stock has {original.hex()}"
        )
    buf[start:end] = region.data
    written[start:end] = b"\x01" * len(region.data)


def _load_upstream_patch_regions(
    patch_name: str, flash_patches_dir: Path, stock: dict[str, bytes]
) -> dict[str, list[Region]]:
    filename = (
        patch_name if patch_name.endswith(".patch.json") else f"{patch_name}.patch.json"
    )
    path = flash_patches_dir / filename
    if not path.is_file():
        raise FileNotFoundError(f"upstream patch JSON not found: {path}")
    return patch_regions(json.loads(read_upstream_patch(path)), stock, patch_name)


def patch_regions(
    doc: dict, stock: dict[str, bytes], name: str
) -> dict[str, list[Region]]:
    """Bind every target to pristine stock, never to a partly composed buffer."""
    targets = doc.get("targets")
    if not isinstance(targets, dict) or not targets:
        raise ValueError(f"{name}: missing patch targets")
    out: dict[str, list[Region]] = {}
    for board, target in targets.items():
        if board not in stock:
            raise ValueError(f"{name}: unexpected board {board!r}")
        if (
            not isinstance(target, dict)
            or not target.get("regions")
            or type(target.get("base_size")) is not int
            or not isinstance(target.get("base_sha256"), str)
        ):
            raise ValueError(f"{name}: missing {board} regions or stock fingerprint")
        _verify_board_image(
            stock[board],
            target["base_size"],
            target["base_sha256"],
            f"{name} ({board})",
        )
        regions: list[Region] = []
        for row in target.get("regions", []):
            off_raw = row["offset"]
            addr = int(off_raw, 0) if isinstance(off_raw, str) else int(off_raw)
            data = bytes.fromhex(row["hex"])
            if not data:
                raise ValueError(f"{name}: empty {board} region at {addr:#x}")
            expect_hex = row.get("expect")
            expect = bytes.fromhex(expect_hex) if expect_hex else None
            regions.append(Region(addr, data, erased=False, expect=expect))
        out[board] = regions
    return out


class AcceptanceSession:
    """Shared session that caches stock images, compiled patches, and cold-boot snapshots."""

    def __init__(
        self,
        *,
        stock_main: bytes,
        stock_panel: bytes,
        radiosim_mod: Any,
        gcc_image: str | None = None,
        flash_patches_dir: Path | None = None,
        boot_settle_ms: int = 6200,
        wdt_timeout_ms: int = 350,
    ) -> None:
        self.stock_main = stock_main
        self.stock_panel = stock_panel
        self.radiosim = radiosim_mod
        self.gcc_image = gcc_image
        self.flash_patches_dir = flash_patches_dir
        self.boot_settle_ms = boot_settle_ms
        # Leave margin below the ~379 ms hardware watchdog period.
        if not 1 <= wdt_timeout_ms <= 350:
            raise ValueError("wdt_timeout_ms must be between 1 and 350")
        self.wdt_timeout_ms = wdt_timeout_ms
        self._bindir: Path | None = None
        self._compiled_patches: dict[str, dict[str, list[Region]]] = {}
        self._boot_snapshots: dict[
            tuple[tuple[str, ...], tuple[str, ...]], tuple[bytes, bytes]
        ] = {}
        self._sim: Any | None = None
        self.menu_id_to_index, self.menu_index_to_id = load_menu_id_tables()

    def close(self) -> None:
        if self._sim is not None:
            self._sim.close()
            self._sim = None

    def shared_sim(self) -> Any:
        if self._sim is None:
            self._sim = self.radiosim.RadioSim()
        return self._sim

    def compile_local_patch(self, name: str) -> dict[str, list[Region]]:
        if name in self._compiled_patches:
            return self._compiled_patches[name]
        spec_path = ROOT / "patches" / name / "patch.toml"
        if not spec_path.is_file():
            raise ValueError(f"unknown local patch {name!r} (missing {spec_path})")
        spec = read_spec(spec_path)
        if self._bindir is None:
            self._bindir = binutils_dir()
        compiled: dict[str, list[Region]] = {}
        with tempfile.TemporaryDirectory(prefix=f"ft891-accept-{name}-") as tmp:
            tmp_path = Path(tmp)
            for board, target in spec.targets.items():
                work = tmp_path / board
                linked = link_target(
                    target, spec.root, self._bindir, self.gcc_image, work
                )
                compiled[board] = sorted(
                    [*linked, *target.edits], key=lambda r: r.address
                )
        self._compiled_patches[name] = compiled
        return compiled

    def build_stack(
        self,
        patches: Sequence[str] = (),
        upstream_patches: Sequence[str] = (),
    ) -> tuple[bytes, bytes]:
        main_buf = bytearray(self.stock_main)
        panel_buf = bytearray(self.stock_panel)
        main_written = bytearray(len(main_buf))
        panel_written = bytearray(len(panel_buf))

        def apply_map(owner: str, board_regions: dict[str, list[Region]]) -> None:
            for board, regions in board_regions.items():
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

        for patch_name in patches:
            apply_map(f"patches/{patch_name}", self.compile_local_patch(patch_name))

        for up_name in upstream_patches:
            if self.flash_patches_dir is None:
                raise AcceptanceConfigError(
                    f"upstream patch {up_name!r} requires FT891_FLASH_DIR "
                    f"(rwjblue/891flash at {FLASH_REVISION})"
                )
            apply_map(
                f"891flash/{up_name}",
                _load_upstream_patch_regions(
                    up_name,
                    self.flash_patches_dir,
                    {"main": self.stock_main, "panel": self.stock_panel},
                ),
            )

        return bytes(main_buf), bytes(panel_buf)

    def boot_snapshot(
        self,
        patches: Sequence[str] = (),
        upstream_patches: Sequence[str] = (),
    ) -> tuple[bytes, bytes]:
        """Return ``(snapshot_bytes, booted_lcd_bytes)`` for a patch stack (cached)."""
        key = (tuple(patches), tuple(upstream_patches))
        cached = self._boot_snapshots.get(key)
        if cached is not None:
            return cached

        main_img, panel_img = self.build_stack(patches, upstream_patches)
        with self.radiosim.RadioSim(main_img, panel_img) as sim:
            self._arm_wdt(sim)
            self._boot_to_settled_operating(sim)
            result = (sim.snapshot(), sim.lcd_bytes())
        self._boot_snapshots[key] = result
        return result

    def _arm_wdt(self, sim: Any) -> None:
        if self.wdt_timeout_ms > 0 and hasattr(sim, "set_wdt_timeout"):
            sim.set_wdt_timeout(
                main_ms=self.wdt_timeout_ms,
                panel_ms=self.wdt_timeout_ms,
            )

    def _boot_to_settled_operating(self, sim: Any) -> None:
        sim.boot_to_operating(timeout_ms=4500, poll_ms=100)
        elapsed = sim.status().sim_ms
        if elapsed < self.boot_settle_ms:
            sim.step_ms(self.boot_settle_ms - elapsed)


_ACTIVE_SESSION: AcceptanceSession | None = None


def set_active_session(session: AcceptanceSession | None) -> None:
    global _ACTIVE_SESSION
    _ACTIVE_SESSION = session


def get_active_session() -> AcceptanceSession:
    global _ACTIVE_SESSION
    if _ACTIVE_SESSION is not None:
        return _ACTIVE_SESSION

    zip_env = os.environ.get("FT891_STOCK_ZIP")
    main_env = os.environ.get("FT891_MAIN_BIN")
    panel_env = os.environ.get("FT891_PANEL_BIN")
    stock_main, stock_panel = load_stock_images(
        zip_path=Path(zip_env).expanduser() if zip_env else None,
        main_path=Path(main_env).expanduser() if main_env else None,
        panel_path=Path(panel_env).expanduser() if panel_env else None,
    )
    radiosim_mod = import_radiosim()
    session = AcceptanceSession(
        stock_main=stock_main,
        stock_panel=stock_panel,
        radiosim_mod=radiosim_mod,
        gcc_image=os.environ.get("FT891_GCC_IMAGE") or None,
        flash_patches_dir=discover_flash_patches_dir(),
    )
    _ACTIVE_SESSION = session
    return session


class RadioTestCase(unittest.TestCase):
    """Ember-QUnit-inspired base class for FT-891 dual-MCU acceptance tests.

    Subclasses declare the patch stack under test:

        class MyPatchTests(RadioTestCase):
            patches = ("key-bus", "menu-favorites")
            upstream_patches = ()
    """

    patches: tuple[str, ...] = ()
    upstream_patches: tuple[str, ...] = ()

    _session: AcceptanceSession
    _boot_snapshot: bytes
    sim: Any

    @classmethod
    def setUpClass(cls) -> None:
        super().setUpClass()
        try:
            session = get_active_session()
        except AcceptanceConfigError as exc:
            raise unittest.SkipTest(str(exc)) from exc

        if cls.upstream_patches and session.flash_patches_dir is None:
            raise unittest.SkipTest(
                "upstream 891flash patches directory not found "
                f"(set FT891_FLASH_DIR to rwjblue/891flash at {FLASH_REVISION})"
            )

        cls._session = session
        cls._boot_snapshot, _ = session.boot_snapshot(cls.patches, cls.upstream_patches)

    def setUp(self) -> None:
        super().setUp()
        self.sim = self._session.shared_sim()
        self.sim.restore(self._boot_snapshot)
        self._session._arm_wdt(self.sim)

    # ------------------------------------------------------------------
    # Actions (front-panel keys, encoders, PTT, ADC meters, CAT, power)
    # ------------------------------------------------------------------

    def advance(self, ms: int) -> None:
        self.sim.step_ms(ms)

    def wait_until(
        self,
        predicate: Any,
        *,
        timeout_ms: int = 5000,
        poll_ms: int = 50,
        description: str = "condition",
    ) -> int:
        """Advance simulated time in ``poll_ms`` increments until ``predicate()`` is truthy."""
        if poll_ms <= 0:
            raise ValueError("poll_ms must be > 0")
        if timeout_ms < 0:
            raise ValueError("timeout_ms must be >= 0")
        elapsed = 0
        while not predicate():
            if elapsed >= timeout_ms:
                self.fail(
                    f"timed out after {timeout_ms} ms waiting for {description}\n"
                    f"{self.format_screen_debug()}"
                )
            chunk = min(poll_ms, timeout_ms - elapsed)
            self.sim.step_ms(chunk)
            elapsed += chunk
        return elapsed

    def press(self, key: str | int, *, settle_ms: int = 60) -> None:
        self.sim.key_down(key)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def release(self, key: str | int, *, settle_ms: int = 120) -> None:
        self.sim.key_up(key)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def tap(self, key: str | int, *, hold_ms: int = 100, settle_ms: int = 260) -> None:
        self.sim.key_down(key)
        self.sim.step_ms(hold_ms)
        self.sim.key_up(key)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def long_hold(
        self, key: str | int, *, hold_ms: int = 1250, settle_ms: int = 260
    ) -> None:
        self.sim.key_down(key)
        self.sim.step_ms(hold_ms)
        self.sim.key_up(key)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    @contextlib.contextmanager
    def hold(
        self, key: str | int, *, hold_ms: int = 550, release_settle_ms: int = 260
    ) -> Iterator[None]:
        """Hold ``key`` for ``hold_ms``, yield while held, then release and settle."""
        self.sim.key_down(key)
        try:
            if hold_ms > 0:
                self.sim.step_ms(hold_ms)
            yield
        finally:
            self.sim.key_up(key)
            if release_settle_ms > 0:
                self.sim.step_ms(release_settle_ms)

    def chord(
        self,
        modifier: str | int,
        key: str | int,
        *,
        pre_ms: int = 400,
        key_ms: int = 150,
        settle_ms: int = 260,
    ) -> None:
        """Hold ``modifier`` for ``pre_ms``, tap ``key``, release both, and settle."""
        with self.hold(modifier, hold_ms=pre_ms, release_settle_ms=settle_ms):
            self.sim.key_down(key)
            self.sim.step_ms(key_ms)
            self.sim.key_up(key)
            self.sim.step_ms(80)

    def turn_multi(
        self, steps: int, *, step_ms: int = 50, settle_ms: int = 200
    ) -> None:
        self.sim.turn_multi(steps, step_ms=step_ms)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def turn_vfo(self, steps: int, *, step_ms: int = 40, settle_ms: int = 120) -> None:
        self.sim.turn_main_dial(steps, step_ms=step_ms)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def ptt(self, on: bool = True, *, data: bool = False, settle_ms: int = 200) -> None:
        self.sim.set_ptt(mic=on and not data, data=on and data)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def cw_key(
        self,
        *,
        dot: bool = False,
        dash: bool = False,
        tx_req: bool = False,
        settle_ms: int = 200,
    ) -> None:
        """Set active-low CW dot/dash paddle or TX-REQ inputs on MAIN IO_PORT2."""
        self.sim.set_cw_key(dot=dot, dash=dash, tx_req=tx_req)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def set_fc50(
        self, *, attached: bool = True, wait_ms: int = 250, settle_ms: int = 100
    ) -> None:
        """Attach or detach the virtual FC-50 external tuner on MAIN SCI6."""
        self.sim.set_fc50(attached=attached, wait_ms=wait_ms)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def turn_enc3(self, steps: int, *, step_ms: int = 35, settle_ms: int = 150) -> None:
        """Turn the RF/SQL secondary encoder (`PANEL 0xfffb26`)."""
        self.sim.turn_enc3(steps, step_ms=step_ms)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def set_af_pot(self, value: int, *, settle_ms: int = 100) -> None:
        """Set PANEL AN0 AF gain potentiometer value (0..255)."""
        self.sim.set_af_pot(value)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def set_meters(self, *, settle_ms: int = 150, **kwargs: int) -> None:
        self.sim.set_meters(**kwargs)
        if settle_ms > 0:
            self.sim.step_ms(settle_ms)

    def cat(self, command: str, *, wait_ms: int = 100) -> str:
        cmd = command if command.endswith(";") else f"{command};"
        return str(self.sim.cat(cmd, wait_ms=wait_ms))

    def cold_boot_erased_fram(self) -> None:
        """Erase all FRAM, then seed only RadioSim power-on/calibration defaults."""
        erased = b"\xff" * len(self.sim.fram_bytes())
        self.sim.load_fram(erased)
        self.assertEqual(self.sim.fram_bytes(), erased)
        # Without the power-on marker MAIN stays off, even with a live PANEL.
        self.sim.power_cycle()
        self.assertEqual(self.fram(0x5800, 0x800), erased[0x5800:0x6000])
        self._session._arm_wdt(self.sim)
        self._session._boot_to_settled_operating(self.sim)

    def power_cycle(self) -> None:
        """Power-cycle both MCUs while preserving 32 KiB SPI FRAM contents."""
        self.sim.power_cycle()
        self._session._boot_to_settled_operating(self.sim)

    # ------------------------------------------------------------------
    # State & display readers
    # ------------------------------------------------------------------

    def operating_payload(self, *, board: str = "main") -> bytes:
        if board == "main":
            return bytes(self.sim.read_main_ram_bytes(MAIN_OP_PAYLOAD_BASE, 184))
        if board == "panel":
            return bytes(
                self.sim.read_panel_ram(PANEL_OP_PAYLOAD_BASE + i) for i in range(184)
            )
        raise ValueError(f"unknown board {board!r}")

    def softkeys(self, *, board: str = "main") -> list[SoftKey]:
        return decode_softkeys(self.operating_payload(board=board))

    def sub_line(self, *, board: str = "main") -> str | None:
        return decode_sub_line(self.operating_payload(board=board))

    def toast_timer(self) -> int:
        raw = self.sim.read_main_ram_bytes(MAIN_SOFTKEY_FOCUS_TIMER, 2)
        return int.from_bytes(raw, "big")

    def toast(self, *, board: str = "main") -> str | None:
        payload = self.operating_payload(board=board)
        overlay = payload[OP_OFF_OVERLAY_FLAGS]
        if self.toast_timer() == 0 and (overlay & 0x3F) == 0:
            return None
        text = decode_toast_text(payload)
        return text if text else None

    def menu_state(self) -> MenuState:
        flags = self.sim.read_main_ram(MAIN_RADIO_MODE_FLAGS)
        idx = self.sim.read_main_ram(MAIN_MENU_SELECTED_INDEX)
        is_open = bool(flags & 0x08)
        editing = bool(flags & 0x04)
        return MenuState(
            open=is_open,
            editing=editing,
            index=idx,
            menu_id=self._session.menu_index_to_id.get(idx),
        )

    def in_flist(self) -> bool:
        popup = self.sim.read_main_ram(MAIN_PANEL_POPUP_FLAGS)
        return (popup & 0xF0) == 0x80

    def on_operating_screen(self) -> bool:
        special = self.sim.read_main_ram(MAIN_PANEL_SPECIAL_FLAGS)
        mode = self.sim.read_main_ram(MAIN_RADIO_MODE_FLAGS)
        popup = self.sim.read_main_ram(MAIN_PANEL_POPUP_FLAGS)
        cw = self.sim.read_main_ram(MAIN_CW_EDIT_LIST_FLAGS)
        lst = self.sim.read_main_ram(MAIN_PANEL_LIST_FLAGS)
        return (
            (special & 0x80) == 0
            and (mode & 0x88) == 0
            and (popup & 0xF0) == 0
            and (cw & 0x80) == 0
            and (lst & 0x90) == 0
        )

    def dual_tx_meter(self) -> DualTxMeterState:
        mp = self.operating_payload(board="main")
        pp = self.operating_payload(board="panel")
        return DualTxMeterState(
            primary_mode_byte=mp[OP_OFF_METER_MODE],
            primary_bar=mp[OP_OFF_METER_VALUE],
            main_secondary_mode=mp[OP_OFF_DUAL_TX_MODE],
            main_secondary_bar=mp[OP_OFF_DUAL_TX_BAR],
            panel_secondary_mode=pp[OP_OFF_DUAL_TX_MODE],
            panel_secondary_bar=pp[OP_OFF_DUAL_TX_BAR],
        )

    def fram(self, addr: int, length: int = 1) -> bytes:
        raw = self.sim.fram_bytes()
        return bytes(raw[addr : addr + length])

    def ram(self, addr: int, length: int = 1) -> bytes:
        return bytes(self.sim.read_main_ram_bytes(addr, length))

    def panel_ram(self, addr: int, length: int = 1) -> bytes:
        return bytes(self.sim.read_panel_ram(addr + i) for i in range(length))

    def lcd(self) -> bytes:
        return bytes(self.sim.lcd_bytes())

    def dsp(self) -> Any:
        return self.sim.dsp_summary()

    def menu_index(self, menu_id: str | int) -> int:
        if isinstance(menu_id, int):
            return menu_id
        if menu_id not in self._session.menu_id_to_index:
            raise KeyError(f"unknown FT-891 menu ID {menu_id!r}")
        return self._session.menu_id_to_index[menu_id]

    def format_screen_debug(self) -> str:
        sk = self.softkeys()
        sk_str = " ".join(
            f"[{'*' if k.inverted else ''}{k.label or '---'}]" for k in sk
        )
        ms = self.menu_state()
        st = self.sim.status()
        lines = [
            f"t={st.sim_ms}ms tx={st.tx_led} rx={st.rx_led} "
            f"op={self.on_operating_screen()} flist={self.in_flist()} "
            f"menu=({ms.open}, edit={ms.editing}, idx={ms.index:#x}/{ms.menu_id})",
            f"softkeys: {sk_str}",
            f"sub_line: {self.sub_line()!r}  toast: {self.toast()!r} (timer={self.toast_timer()})",
        ]
        braille = self._session.radiosim.render_lcd_braille(self.lcd())
        lines.extend(braille)
        return "\n".join(lines)

    # ------------------------------------------------------------------
    # Ember-QUnit-style assertions
    # ------------------------------------------------------------------

    def assert_softkeys(
        self,
        *expected: str,
        inverted: Sequence[bool | None] | bool | None = None,
        board: str = "main",
    ) -> None:
        actual = self.softkeys(board=board)
        labels = tuple(k.label for k in actual[: len(expected)])
        self.assertEqual(
            labels,
            expected,
            f"softkeys mismatch on {board}: got {labels}, expected {expected}\n"
            f"{self.format_screen_debug()}",
        )
        if inverted is not None:
            inv_list = (
                [inverted] * len(expected)
                if isinstance(inverted, bool)
                else list(inverted)
            )
            for idx, want_inv in enumerate(inv_list):
                if want_inv is not None:
                    self.assertEqual(
                        actual[idx].inverted,
                        want_inv,
                        f"softkey slot {idx} ({actual[idx].label!r}) inverted="
                        f"{actual[idx].inverted}, expected {want_inv}\n"
                        f"{self.format_screen_debug()}",
                    )

    def assert_softkey(
        self,
        slot: int,
        label: str,
        *,
        inverted: bool | None = None,
        board: str = "main",
    ) -> None:
        sk = self.softkeys(board=board)[slot]
        self.assertEqual(
            sk.label,
            label,
            f"softkey[{slot}]={sk.label!r}, expected {label!r}\n"
            f"{self.format_screen_debug()}",
        )
        if inverted is not None:
            self.assertEqual(
                sk.inverted,
                inverted,
                f"softkey[{slot}] ({sk.label!r}) inverted={sk.inverted}, expected {inverted}\n"
                f"{self.format_screen_debug()}",
            )

    def assert_sub_line(
        self, expected: str | None, *, contains: bool = False, board: str = "main"
    ) -> None:
        actual = self.sub_line(board=board)
        if expected is None:
            self.assertIsNone(
                actual,
                f"expected no sub_line, got {actual!r}\n{self.format_screen_debug()}",
            )
        elif contains:
            self.assertIsNotNone(
                actual,
                f"expected sub_line containing {expected!r}, got None\n"
                f"{self.format_screen_debug()}",
            )
            assert actual is not None
            self.assertIn(
                expected,
                actual,
                f"sub_line {actual!r} does not contain {expected!r}\n"
                f"{self.format_screen_debug()}",
            )
        else:
            self.assertEqual(
                actual,
                expected,
                f"sub_line mismatch: got {actual!r}, expected {expected!r}\n"
                f"{self.format_screen_debug()}",
            )

    def assert_toast(self, expected_substring: str, *, board: str = "main") -> None:
        actual = self.toast(board=board)
        self.assertIsNotNone(
            actual,
            f"expected active toast containing {expected_substring!r}, got None\n"
            f"{self.format_screen_debug()}",
        )
        assert actual is not None
        self.assertIn(
            expected_substring,
            actual,
            f"toast {actual!r} does not contain {expected_substring!r}\n"
            f"{self.format_screen_debug()}",
        )

    def assert_no_toast(self) -> None:
        actual = self.toast()
        self.assertIsNone(
            actual,
            f"expected no toast overlay, got {actual!r}\n{self.format_screen_debug()}",
        )

    def assert_in_menu(
        self, menu_id: str | int | None = None, *, editing: bool | None = None
    ) -> None:
        ms = self.menu_state()
        self.assertTrue(
            ms.open,
            f"expected numbered Menu to be open\n{self.format_screen_debug()}",
        )
        if menu_id is not None:
            want_idx = self.menu_index(menu_id)
            self.assertEqual(
                ms.index,
                want_idx,
                f"expected Menu {menu_id} (idx {want_idx:#x}), "
                f"got {ms.menu_id} (idx {ms.index:#x})\n{self.format_screen_debug()}",
            )
        if editing is not None:
            self.assertEqual(
                ms.editing,
                editing,
                f"expected menu editing={editing}, got {ms.editing}\n"
                f"{self.format_screen_debug()}",
            )

    def assert_in_flist(self) -> None:
        self.assertTrue(
            self.in_flist(),
            f"expected F-LIST screen to be open\n{self.format_screen_debug()}",
        )

    def assert_on_operating_screen(self) -> None:
        self.assertTrue(
            self.on_operating_screen(),
            f"expected normal operating screen\n{self.format_screen_debug()}",
        )

    def assert_dual_tx_meter(
        self,
        expected_mode: str | int,
        *,
        min_bar: int | None = None,
        max_bar: int | None = None,
    ) -> None:
        want = (
            METER_IDS[expected_mode.upper()]
            if isinstance(expected_mode, str)
            else int(expected_mode)
        )
        dm = self.dual_tx_meter()
        self.assertEqual(
            dm.main_secondary_mode,
            want,
            f"MAIN dual-TX secondary mode={dm.main_secondary_name}, "
            f"expected {METER_NAMES.get(want, want)}\n{self.format_screen_debug()}",
        )
        self.assertEqual(
            dm.panel_secondary_mode,
            want,
            f"PANEL dual-TX secondary mode={dm.panel_secondary_name}, "
            f"expected {METER_NAMES.get(want, want)}\n{self.format_screen_debug()}",
        )
        if min_bar is not None:
            self.assertGreaterEqual(dm.main_secondary_bar, min_bar)
            self.assertGreaterEqual(dm.panel_secondary_bar, min_bar)
        if max_bar is not None:
            self.assertLessEqual(dm.main_secondary_bar, max_bar)
            self.assertLessEqual(dm.panel_secondary_bar, max_bar)

    def assert_cat(
        self, command: str, expected: str, *, prefix: bool = False, wait_ms: int = 100
    ) -> str:
        reply = self.cat(command, wait_ms=wait_ms)
        if prefix:
            self.assertTrue(
                reply.startswith(expected),
                f"CAT {command!r} replied {reply!r}, expected prefix {expected!r}",
            )
        else:
            self.assertEqual(
                reply,
                expected,
                f"CAT {command!r} replied {reply!r}, expected {expected!r}",
            )
        return reply

    def assert_wdt_healthy(
        self,
        *,
        max_main_gap_ms: int = 200,
        max_panel_gap_ms: int = 50,
        min_main_kicks: int = 100,
        min_panel_kicks: int = 100,
    ) -> None:
        """Assert both MAIN and PANEL watchdogs are armed, serviced, and overflow-free."""
        st = self.sim.status()
        self.assertTrue(st.main_wdt_enabled, "MAIN WDT expected enabled")
        self.assertTrue(st.panel_wdt_enabled, "PANEL WDT expected enabled")
        self.assertEqual(st.main_wdt_overflows, 0, "MAIN WDT overflowed")
        self.assertEqual(st.panel_wdt_overflows, 0, "PANEL WDT overflowed")
        self.assertGreaterEqual(st.main_wdt_kicks, min_main_kicks)
        self.assertGreaterEqual(st.panel_wdt_kicks, min_panel_kicks)
        self.assertLessEqual(
            st.main_wdt_max_gap_ms,
            max_main_gap_ms,
            f"MAIN WDT peak gap {st.main_wdt_max_gap_ms} ms > {max_main_gap_ms} ms",
        )
        self.assertLessEqual(
            st.panel_wdt_max_gap_ms,
            max_panel_gap_ms,
            f"PANEL WDT peak gap {st.panel_wdt_max_gap_ms} ms > {max_panel_gap_ms} ms",
        )

    def assert_fram(self, addr: int, expected: bytes) -> None:
        actual = self.fram(addr, len(expected))
        self.assertEqual(
            actual,
            expected,
            f"FRAM[{addr:#x}..{addr + len(expected):#x}]={actual.hex()}, "
            f"expected {expected.hex()}",
        )

    def assert_ram(self, addr: int, expected: bytes) -> None:
        actual = self.ram(addr, len(expected))
        self.assertEqual(
            actual,
            expected,
            f"MAIN RAM[{addr:#x}..{addr + len(expected):#x}]={actual.hex()}, "
            f"expected {expected.hex()}",
        )

    def assert_lcd_changed(
        self,
        before: bytes,
        *,
        region: tuple[int, int, int, int] | None = None,
        min_diff_pixels: int = 1,
    ) -> int:
        diff = lcd_region_diff_count(before, self.lcd(), region=region)
        self.assertGreaterEqual(
            diff,
            min_diff_pixels,
            f"expected >= {min_diff_pixels} changed LCD pixels in region {region}, got {diff}\n"
            f"{self.format_screen_debug()}",
        )
        return diff

    def assert_lcd_unchanged(
        self,
        before: bytes,
        *,
        region: tuple[int, int, int, int] | None = None,
    ) -> None:
        diff = lcd_region_diff_count(before, self.lcd(), region=region)
        self.assertEqual(
            diff,
            0,
            f"expected 0 changed LCD pixels in region {region}, got {diff}\n"
            f"{self.format_screen_debug()}",
        )

    def assert_lcd_diff_against_stock(
        self,
        *,
        region: tuple[int, int, int, int] | None = None,
        min_diff_pixels: int = 1,
    ) -> int:
        _, stock_lcd = self._session.boot_snapshot((), ())
        diff = lcd_region_diff_count(stock_lcd, self.lcd(), region=region)
        self.assertGreaterEqual(
            diff,
            min_diff_pixels,
            f"expected >= {min_diff_pixels} pixels differing from stock in region {region}, "
            f"got {diff}\n{self.format_screen_debug()}",
        )
        return diff


def discover_acceptance_modules(
    filters: Sequence[str] = (),
) -> list[Path]:
    """Find per-patch ``patches/*/test_acceptance.py`` and ``tests/acceptance/test_*.py``."""
    found: list[Path] = []
    patches_dir = ROOT / "patches"
    if patches_dir.is_dir():
        for p in sorted(patches_dir.iterdir()):
            cand = p / "test_acceptance.py"
            if p.is_dir() and cand.is_file():
                found.append(cand)
    acc_dir = ROOT / "tests" / "acceptance"
    if acc_dir.is_dir():
        found.extend(sorted(acc_dir.glob("test_*.py")))

    if not filters:
        return found

    selected: list[Path] = []
    for path in found:
        rel = path.relative_to(ROOT).as_posix()
        patch_name = (
            path.parent.name if path.parent.parent == patches_dir else path.stem
        )
        if any(f == patch_name or f in rel for f in filters):
            selected.append(path)
    if not selected:
        raise ValueError(
            f"no acceptance test modules matched filter(s): {', '.join(filters)}"
        )
    return selected


def _iter_tests(suite: unittest.TestSuite) -> Iterator[unittest.TestCase]:
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from _iter_tests(item)
        else:
            yield item


def _load_suite(paths: Sequence[Path], *, start_idx: int = 0) -> unittest.TestSuite:
    import importlib.util

    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    for offset, path in enumerate(paths):
        idx = start_idx + offset
        mod_name = f"_ft891_acceptance_{idx}_{path.parent.name}_{path.stem}"
        spec = importlib.util.spec_from_file_location(mod_name, path)
        if spec is None or spec.loader is None:
            raise RuntimeError(f"could not load {path}")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        suite.addTests(loader.loadTestsFromModule(mod))
    return suite


def parse_jobs(raw: str | int | None) -> int:
    """Parse ``--jobs`` (positive integer or ``auto``)."""
    if raw is None:
        return max(1, os.cpu_count() or 1)
    if isinstance(raw, int):
        if isinstance(raw, bool) or raw < 1:
            raise ValueError(
                f"--jobs must be a positive integer or 'auto', got {raw!r}"
            )
        return raw
    text = raw.strip().lower()
    if not text or text == "auto":
        return max(1, os.cpu_count() or 1)
    try:
        val = int(text)
    except ValueError as exc:
        raise ValueError(
            f"--jobs must be a positive integer or 'auto', got {raw!r}"
        ) from exc
    if val < 1:
        raise ValueError(f"--jobs must be >= 1, got {val}")
    return val


def _order_modules_for_parallel(modules: Sequence[Path]) -> list[Path]:
    """Schedule integration suites and higher-test-count suites first to cut tail latency."""
    acc_dir = ROOT / "tests" / "acceptance"

    def _key(path: Path) -> tuple[int, int, str]:
        is_integration = path.parent == acc_dir
        try:
            test_count = path.read_text(encoding="utf-8").count("def test_")
        except OSError:
            test_count = 0
        return (0 if is_integration else 1, -test_count, path.as_posix())

    return sorted(modules, key=_key)


_WORKER_SESSION: AcceptanceSession | None = None


def _close_worker_session() -> None:
    global _WORKER_SESSION
    if _WORKER_SESSION is not None:
        set_active_session(None)
        _WORKER_SESSION.close()
        _WORKER_SESSION = None


def _init_worker(
    stock_main: bytes,
    stock_panel: bytes,
    study_dir: Path,
    flash_patches_dir: Path | None,
    gcc_image: str | None,
) -> None:
    global _WORKER_SESSION
    radiosim_mod = import_radiosim(study_dir)
    _WORKER_SESSION = AcceptanceSession(
        stock_main=stock_main,
        stock_panel=stock_panel,
        radiosim_mod=radiosim_mod,
        gcc_image=gcc_image,
        flash_patches_dir=flash_patches_dir,
    )
    set_active_session(_WORKER_SESSION)
    atexit.register(_close_worker_session)


def _run_module_worker(
    mod_path: Path,
    idx: int,
    pattern: str | None,
    verbosity: int,
) -> dict[str, Any]:
    rel = (
        mod_path.relative_to(ROOT).as_posix()
        if mod_path.is_relative_to(ROOT)
        else str(mod_path)
    )
    suite = _load_suite([mod_path], start_idx=idx)
    if pattern:
        filtered = unittest.TestSuite()
        for test in _iter_tests(suite):
            if pattern in test.id():
                filtered.addTest(test)
        suite = filtered
    if suite.countTestCases() == 0:
        return {
            "module": rel,
            "tests_run": 0,
            "ok": True,
            "failures": 0,
            "errors": 0,
            "skipped": 0,
            "elapsed": 0.0,
            "output": "",
        }
    buf = io.StringIO()
    t0 = time.monotonic()
    runner = unittest.TextTestRunner(stream=buf, verbosity=verbosity)
    result = runner.run(suite)
    elapsed = time.monotonic() - t0
    return {
        "module": rel,
        "tests_run": result.testsRun,
        "ok": result.wasSuccessful(),
        "failures": len(result.failures),
        "errors": len(result.errors),
        "skipped": len(result.skipped),
        "elapsed": elapsed,
        "output": buf.getvalue(),
    }


def _run_modules_parallel(
    modules: Sequence[Path],
    *,
    jobs: int,
    stock_main: bytes,
    stock_panel: bytes,
    study_dir: Path,
    flash_patches_dir: Path | None,
    gcc_image: str | None,
    pattern: str | None,
    verbosity: int,
) -> int:
    ordered = _order_modules_for_parallel(modules)
    worker_count = min(jobs, len(ordered))
    ctx = multiprocessing.get_context("spawn")
    t_all = time.monotonic()
    total_tests = 0
    total_failures = 0
    total_errors = 0
    total_skipped = 0
    suites_executed = 0
    all_ok = True

    with concurrent.futures.ProcessPoolExecutor(
        max_workers=worker_count,
        mp_context=ctx,
        initializer=_init_worker,
        initargs=(stock_main, stock_panel, study_dir, flash_patches_dir, gcc_image),
    ) as pool:
        future_to_mod = {
            pool.submit(_run_module_worker, mod_path, idx, pattern, verbosity): mod_path
            for idx, mod_path in enumerate(ordered)
        }
        for fut in concurrent.futures.as_completed(future_to_mod):
            res = fut.result()
            if res["tests_run"] == 0 and res["ok"] and res["skipped"] == 0:
                continue
            suites_executed += 1
            total_tests += res["tests_run"]
            total_failures += res["failures"]
            total_errors += res["errors"]
            total_skipped += res["skipped"]
            if not res["ok"]:
                all_ok = False
            if not res["ok"]:
                status = "FAIL"
            elif res["tests_run"] == 0 and res["skipped"] > 0:
                status = "SKIP"
            else:
                status = "PASS"
            detail = (
                f"{res['tests_run']} tests, {res['skipped']} skipped"
                if res["skipped"]
                else f"{res['tests_run']} tests"
            )
            print(
                f"=== [{status}] {res['module']} ({detail}, {res['elapsed']:.1f}s) ===",
                file=sys.stderr,
                flush=True,
            )
            if res["output"]:
                print(res["output"].rstrip(), file=sys.stderr, flush=True)

    wall_s = time.monotonic() - t_all
    summary_parts = [f"{total_tests} tests"]
    if total_failures:
        summary_parts.append(f"failures={total_failures}")
    if total_errors:
        summary_parts.append(f"errors={total_errors}")
    if total_skipped:
        summary_parts.append(f"skipped={total_skipped}")
    verdict = "OK" if all_ok else "FAILED"
    print(
        f"\nAcceptance summary ({', '.join(summary_parts)}) across "
        f"{suites_executed} suites ({worker_count} workers) in {wall_s:.1f}s — {verdict}",
        file=sys.stderr,
        flush=True,
    )
    return 0 if all_ok else 1


def main(argv: Sequence[str] | None = None) -> int:
    cli = argparse.ArgumentParser(
        prog="test-acceptance",
        description="Run dual-MCU acceptance tests for FT-891 patches using RadioSim.",
    )
    cli.add_argument(
        "--zip",
        type=Path,
        default=None,
        help="Path to official FT-891_Firmware_Update_2022_12.zip (or set FT891_STOCK_ZIP).",
    )
    cli.add_argument(
        "--main",
        type=Path,
        default=None,
        help="Path to AH065_M_V0110.bin/.SFL (or set FT891_MAIN_BIN).",
    )
    cli.add_argument(
        "--panel",
        type=Path,
        default=None,
        help="Path to AH065_P_V0101.bin/.SFL (or set FT891_PANEL_BIN).",
    )
    cli.add_argument(
        "--study-dir",
        type=Path,
        default=None,
        help="Path to rwjblue/ft-891-firmware-study checkout (or set FT891_STUDY_DIR).",
    )
    cli.add_argument(
        "--flash-dir",
        type=Path,
        default=None,
        help=f"Path to rwjblue/891flash at {FLASH_REVISION} (or its patches/ dir) for Recommended Pack tests.",
    )
    cli.add_argument(
        "--gcc-image",
        default=os.environ.get("FT891_GCC_IMAGE") or None,
        help="Optional local H8 GCC Docker image for .c patch sources.",
    )
    cli.add_argument(
        "-j",
        "--jobs",
        default=os.environ.get("FT891_ACCEPTANCE_JOBS", "auto"),
        help="Parallel suite worker processes (positive integer or 'auto', default: auto).",
    )
    cli.add_argument(
        "-q", "--quiet", action="store_true", help="Minimal unittest output."
    )
    cli.add_argument(
        "-k",
        dest="pattern",
        default=None,
        help="Only run test methods/classes matching this substring.",
    )
    cli.add_argument(
        "filters",
        nargs="*",
        help="Optional patch names or suite filters (e.g., menu-favorites dual-tx-meter).",
    )
    args = cli.parse_args(argv)

    zip_path = args.zip or (
        Path(os.environ["FT891_STOCK_ZIP"]).expanduser()
        if os.environ.get("FT891_STOCK_ZIP")
        else None
    )
    main_path = args.main or (
        Path(os.environ["FT891_MAIN_BIN"]).expanduser()
        if os.environ.get("FT891_MAIN_BIN")
        else None
    )
    panel_path = args.panel or (
        Path(os.environ["FT891_PANEL_BIN"]).expanduser()
        if os.environ.get("FT891_PANEL_BIN")
        else None
    )

    try:
        jobs = parse_jobs(args.jobs)
        stock_main, stock_panel = load_stock_images(
            zip_path=zip_path, main_path=main_path, panel_path=panel_path
        )
        resolved_study_dir = discover_study_dir(args.study_dir)
        radiosim_mod = import_radiosim(resolved_study_dir)
        modules = discover_acceptance_modules(args.filters)
        flash_patches_dir = discover_flash_patches_dir(args.flash_dir)
    except (AcceptanceConfigError, ValueError) as exc:
        print(f"test-acceptance: {exc}", file=sys.stderr)
        return 2

    verbosity = 1 if args.quiet else 2

    if jobs > 1 and len(modules) > 1:
        # Build libft891sim once before spawning workers so all processes reuse it.
        if hasattr(radiosim_mod, "build_shared_library"):
            radiosim_mod.build_shared_library()
        return _run_modules_parallel(
            modules,
            jobs=jobs,
            stock_main=stock_main,
            stock_panel=stock_panel,
            study_dir=resolved_study_dir,
            flash_patches_dir=flash_patches_dir,
            gcc_image=args.gcc_image,
            pattern=args.pattern,
            verbosity=verbosity,
        )

    session = AcceptanceSession(
        stock_main=stock_main,
        stock_panel=stock_panel,
        radiosim_mod=radiosim_mod,
        gcc_image=args.gcc_image,
        flash_patches_dir=flash_patches_dir,
    )
    set_active_session(session)
    try:
        suite = _load_suite(modules)
        if args.pattern:
            filtered = unittest.TestSuite()
            for test in _iter_tests(suite):
                if args.pattern in test.id():
                    filtered.addTest(test)
            suite = filtered
        runner = unittest.TextTestRunner(verbosity=verbosity)
        result = runner.run(suite)
        return 0 if result.wasSuccessful() else 1
    finally:
        set_active_session(None)
        session.close()


if __name__ == "__main__":
    from tools.acceptance import main as _entry_main

    sys.exit(_entry_main())
