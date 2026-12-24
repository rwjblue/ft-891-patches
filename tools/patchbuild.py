"""Compile declarative patch.toml specs into 891flash JSON; never writes to a radio.

Compatibility module retained for unmigrated Python simrun/acceptance callers
until Tier 2/3 ports to TypeScript (canonical implementation: tools/patchbuild.ts).
"""

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import tomllib
from dataclasses import asdict, dataclass, fields
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROFILE_PATH = ROOT / "data" / "stock-2022-12.toml"
HOOK_SIZE = 4
PTR_SIZE = 4
LIFECYCLE_TABLE = range(0x48200, 0x48220)  # MAIN ABI 1, byte addresses
MODS_TOOLS_BASE = tuple(range(0x49000, 0x49018, PTR_SIZE))
MODS_TOOLS_EXT = tuple(range(0x49E80, 0x49E98, PTR_SIZE))
MODS_TOOLS = (*MODS_TOOLS_BASE, *MODS_TOOLS_EXT)
MODS_DESCRIPTORS = 0x49E00
MODS_PAGE_DESCRIPTOR = 0x49E30
MODS_DESCRIPTORS_EXT = 0x49E38
MENU_BUS_SLOTS_START = 0x51000
MENU_BUS_MAX_SLOTS = 96
MENU_BUS_TABLE = range(
    MENU_BUS_SLOTS_START, MENU_BUS_SLOTS_START + MENU_BUS_MAX_SLOTS * PTR_SIZE, PTR_SIZE
)
MENU_BUS_KINDS = ("bool", "enum", "int", "callback")
MENU_NUMBER = re.compile(r"^19-(0[1-9]|[1-8][0-9]|9[0-6])$")
PRINTABLE_ASCII = re.compile(r"^[\x20-\x7e]+$")
ROM_SECTIONS = (".text", ".rodata")
SYMBOL = re.compile(r"[A-Za-z_][A-Za-z_0-9]*")
PATCH_ID = re.compile(r"[a-z][a-z0-9_-]{1,39}")
HEX_BYTES = re.compile(r"(?:[0-9a-fA-F]{2})+")
SEMVER = re.compile(r"^\d+\.\d+\.\d+$")
MAJOR_MINOR = re.compile(r"^(\d+\.\d+)(?:\.\d+)?$")
FRAM_LIMIT = 0x8000
FRAM_ACCESS_MODES = ("read", "write", "rw")
TESTING_STATUSES = ("bench", "cpu", "issue", "untested")
TESTING_LABELS = {
    "bench": "Radio tested",
    "cpu": "Simulator tested",
    "issue": "Known issue",
    "untested": "Untested",
}
GCC_FLAGS = [
    "-msx",
    "-std=c99",
    "-Os",
    "-ffreestanding",
    "-fomit-frame-pointer",
    "-fno-jump-tables",
]


@dataclass(frozen=True)
class Region:
    address: int
    data: bytes
    erased: bool = False
    expect: bytes | None = None


@dataclass(frozen=True)
class Place:
    address: int
    sources: tuple[str, ...]
    headers: tuple[str, ...]
    over: str
    size: int | None

    def region(self, data):
        if self.size is not None and len(data) != self.size:
            raise ValueError(
                f"place {self.address:#x}: expected {self.size} bytes, got {len(data)}"
            )
        expect = b"\xff" * len(data) if self.over == "erased" else None
        return Region(self.address, data, self.over == "erased", expect)


DSP_WRITABLE_ARG_REGS = ("A4", "B4", "A6", "B6", "A8", "B8")


@dataclass(frozen=True)
class Hook:
    address: int
    insn: str
    symbol: str
    expect: bytes | None = None
    parallel: bool | None = None
    writable_args: tuple[str, ...] = ()


@dataclass(frozen=True)
class Ptr:
    address: int
    symbol: str
    over: str = "stock"
    expect: bytes | None = None

    def resolved_expect(self):
        if self.expect is not None:
            return self.expect
        return b"\xff" * PTR_SIZE if self.over == "erased" else None


@dataclass(frozen=True)
class SpanClaim:
    start: int
    end: int
    note: str = ""


@dataclass(frozen=True)
class FramAccessClaim:
    start: int
    end: int
    access: str
    note: str = ""


@dataclass(frozen=True)
class HardwareGuard:
    codec: str
    compatible_versions: tuple[str, ...]
    incompatible_versions: tuple[str, ...]


@dataclass(frozen=True)
class Allocations:
    main_ram: tuple[SpanClaim, ...] = ()
    fram: tuple[SpanClaim, ...] = ()
    fram_access: tuple[FramAccessClaim, ...] = ()
    main_slots: tuple[SpanClaim, ...] = ()
    panel_slots: tuple[SpanClaim, ...] = ()
    dsp_l2_cave: tuple[SpanClaim, ...] = ()
    dsp_l2_ram: tuple[SpanClaim, ...] = ()


@dataclass(frozen=True)
class Target:
    base_name: str
    base_size: int
    base_sha256: str
    places: tuple[Place, ...]
    hooks: tuple[Hook, ...]
    ptrs: tuple[Ptr, ...]
    edits: tuple[Region, ...]
    symbols: dict[str, int]
    release: str = ""
    image_format: str = "flat"
    hardware_guard: HardwareGuard | None = None
    allow_dvs_nor_reads: bool = False


@dataclass(frozen=True)
class Testing:
    status: str
    tested_version: str | None = None
    note: str | None = None


@dataclass(frozen=True)
class Lifecycle:
    abi: int
    slot: int


@dataclass(frozen=True)
class Workspace:
    abi: int
    owner_id: int
    size: int


@dataclass(frozen=True)
class Action:
    type: str
    id: str
    label: str
    assignable: bool
    code: int
    callback: str | None

    def descriptor(self, ptrs):
        # Slots 0..5 use 0x49e00..0x49e2f, PAGE:MODS stays at 0x49e30..0x49e37,
        # and extended slots 6..11 use 0x49e38..0x49e67. Legacy registrations
        # leave their row erased.
        if self.type == "page":
            address = MODS_PAGE_DESCRIPTOR
        else:
            matches = [
                p.address
                for p in ptrs
                if p.symbol == self.callback
                and p.address in MODS_TOOLS
                and p.over == "erased"
            ]
            if len(matches) != 1:
                raise ValueError(f"{self.id}: expected one matching MODS registration")
            slot = MODS_TOOLS.index(matches[0])
            if slot < len(MODS_TOOLS_BASE):
                address = MODS_DESCRIPTORS + 8 * slot
            else:
                address = MODS_DESCRIPTORS_EXT + 8 * (slot - len(MODS_TOOLS_BASE))
        data = bytes((self.code, self.assignable, len(self.label))) + self.label.encode(
            "ascii"
        ).ljust(5)
        return Region(address, data, True, b"\xff" * 8)


@dataclass(frozen=True)
class MenuOption:
    value: int
    label: str
    description: str = ""


@dataclass(frozen=True)
class MenuItem:
    menu: str
    descriptor: str
    title: str
    kind: str
    default: int
    min: int
    max: int
    step: int
    summary: str
    options: tuple[MenuOption, ...] = ()
    unit: str | None = None
    read_only: bool = False
    vfo_refresh: bool = False

    @property
    def slot(self) -> int:
        return int(self.menu[3:]) - 1

    @property
    def ptr_address(self) -> int:
        return MENU_BUS_SLOTS_START + PTR_SIZE * self.slot

    @property
    def cat(self) -> str:
        return f"EX19{self.menu[3:]}"

    @property
    def cat_digits(self) -> int:
        if self.max <= 9:
            return 1
        if self.max <= 99:
            return 2
        return 3

    @property
    def kind_flags_byte(self) -> int:
        code = MENU_BUS_KINDS.index(self.kind)
        if self.read_only:
            code |= 0x10
        if self.vfo_refresh:
            code |= 0x20
        return code


@dataclass(frozen=True)
class Spec:
    root: Path
    name: str
    version: str
    note: str
    targets: dict[str, Target]
    allocations: Allocations = Allocations()
    requires: tuple[str, ...] = ()
    conflicts: tuple[str, ...] = ()
    testing: Testing | None = None
    lifecycle: Lifecycle | None = None
    workspace: Workspace | None = None
    bus_abi: int | None = None
    actions: tuple[Action, ...] = ()
    aliases: tuple[str, ...] = ()
    menu_items: tuple[MenuItem, ...] = ()


def major_minor(version):
    if not isinstance(version, str):
        return None
    match = MAJOR_MINOR.fullmatch(version.strip())
    return match.group(1) if match else None


def effective_testing(spec):
    """Resolve effective (status, note) using SemVer major.minor carryover."""
    testing = spec.testing
    if testing is None:
        return ("untested", None)
    if testing.status == "bench":
        if major_minor(spec.version) == testing.tested_version:
            return ("bench", testing.note)
        return ("cpu", None)
    return (testing.status, testing.note)


def load_profile(path=PROFILE_PATH):
    with Path(path).open("rb") as f:
        return tomllib.load(f)


def _table(value, keys, where):
    if not isinstance(value, dict):
        raise ValueError(f"{where}: expected a table")
    if unknown := value.keys() - set(keys.split()):
        raise ValueError(f"{where}: unknown fields: {', '.join(sorted(unknown))}")


def _text(value, where):
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{where}: expected a nonempty string")
    return value


def _array(value, where):
    if not isinstance(value, list):
        raise ValueError(f"{where}: expected an array")
    return value


def _address(value, where, *, even=False):
    if type(value) is not int:
        raise ValueError(f"{where}: address must be an integer")
    if even and value % 2:
        raise ValueError(f"{where}: address must be even")
    return value


def _optional_expect(value, where, expected_len=None):
    if value is None:
        return None
    if not isinstance(value, str) or not HEX_BYTES.fullmatch(value):
        raise ValueError(f"{where}: expect must be nonempty pairs of hex digits")
    raw = bytes.fromhex(value)
    if expected_len is not None and len(raw) != expected_len:
        raise ValueError(
            f"{where}: expect must be {expected_len} bytes, got {len(raw)}"
        )
    return raw


def _check_spans(spans, limit, where):
    end = 0
    for start, length in sorted(spans):
        if length <= 0:
            raise ValueError(f"{where}: empty region at {start:#x}")
        if start < 0 or start + length > limit:
            raise ValueError(f"{where}: region at {start:#x} is outside the image")
        if start < end:
            raise ValueError(f"{where}: overlapping regions at {start:#x}")
        end = start + length


def _files(root, values, extensions, where):
    paths = []
    for value in _array(values, where):
        path = Path(_text(value, where))
        if path.suffix not in extensions:
            raise ValueError(f"{where}: expected a {' or '.join(extensions)} file")
        if (
            path.is_absolute()
            or ".." in path.parts
            or path.parts[0].startswith(("-", "@"))
        ):
            raise ValueError(f"{where}: use relative paths within the spec directory")
        full = root / path
        if full.resolve() != full:
            raise ValueError(f"{where}: symlink paths are not supported: {path}")
        if not full.is_file():
            raise ValueError(f"{where}: missing file {path}")
        paths.append(path.as_posix())
    return tuple(paths)


def _place(root, value, where, *, board="main"):
    _table(value, "address sources headers over size", where)
    address = _address(value.get("address"), where, even=True)
    if board == "dsp" and address % 4:
        raise ValueError(f"{where}: DSP address must be 4-byte aligned")
    over = value.get("over", "erased")
    if over not in ("erased", "stock"):
        raise ValueError(f'{where}: over must be "erased" or "stock"')
    size = value.get("size")
    if size is not None and (type(size) is not int or size <= 0):
        raise ValueError(f"{where}: size must be a positive integer")
    if board == "dsp" and size is not None and size % 4:
        raise ValueError(f"{where}: DSP place size must be a multiple of 4")
    extensions = (".s",) if board == "dsp" else (".s", ".c")
    sources = _files(root, value.get("sources"), extensions, f"{where}.sources")
    if not sources:
        raise ValueError(f"{where}: sources must not be empty")
    headers = _files(root, value.get("headers", []), (".h",), f"{where}.headers")
    if board == "dsp" and headers:
        raise ValueError(f"{where}: DSP places do not accept C headers")
    return Place(address, sources, headers, over, size)


def _symbol(value, where):
    if not isinstance(value, str) or not SYMBOL.fullmatch(value):
        raise ValueError(f"{where}: expected a symbol identifier")
    return value


def _hook(value, where, *, board="main"):
    _table(value, "address insn symbol expect parallel writable_args", where)
    if board != "dsp" and "parallel" in value:
        raise ValueError(f"{where}.parallel: only supported on DSP targets")
    if board != "dsp" and "writable_args" in value:
        raise ValueError(f"{where}.writable_args: only supported on DSP targets")
    address = _address(value.get("address"), where, even=True)
    if board == "dsp" and address % 4:
        raise ValueError(f"{where}: DSP hook address must be 4-byte aligned")
    insn = value.get("insn")
    allowed = ("b", "callp") if board == "dsp" else ("jsr", "jmp")
    if insn not in allowed:
        raise ValueError(f"{where}: insn must be {' or '.join(allowed)}")
    expect = _optional_expect(
        value.get("expect"), f"{where}.expect", expected_len=HOOK_SIZE
    )
    parallel = value.get("parallel")
    if parallel is not None:
        if type(parallel) is not bool:
            raise ValueError(f"{where}.parallel: expected a boolean")
        if expect is not None and bool(expect[0] & 1) != parallel:
            raise ValueError(
                f"{where}: parallel={parallel} conflicts with expect word parallel bit ({bool(expect[0] & 1)})"
            )
    writable_args_raw = value.get("writable_args")
    writable_args: list[str] = []
    if writable_args_raw is not None:
        if not isinstance(writable_args_raw, list) or not writable_args_raw:
            raise ValueError(
                f"{where}.writable_args: expected a non-empty list of DSP argument registers"
            )
        seen_regs: set[str] = set()
        for reg in writable_args_raw:
            if not isinstance(reg, str) or reg not in DSP_WRITABLE_ARG_REGS:
                raise ValueError(
                    f"{where}.writable_args: expected one of {', '.join(DSP_WRITABLE_ARG_REGS)}, got {reg!r}"
                )
            if reg in seen_regs:
                raise ValueError(f"{where}.writable_args: duplicate register {reg!r}")
            seen_regs.add(reg)
            writable_args.append(reg)
    return Hook(
        address,
        insn,
        _symbol(value.get("symbol"), where),
        expect,
        parallel,
        tuple(writable_args),
    )


def _ptr(value, where):
    _table(value, "address symbol over expect", where)
    address = _address(value.get("address"), where, even=True)
    over = value.get("over", "stock")
    if over not in ("erased", "stock"):
        raise ValueError(f'{where}: over must be "erased" or "stock"')
    expect = _optional_expect(
        value.get("expect"), f"{where}.expect", expected_len=PTR_SIZE
    )
    if over == "erased" and expect is not None and expect != b"\xff" * PTR_SIZE:
        raise ValueError(f'{where}: over = "erased" conflicts with non-ff expect')
    return Ptr(address, _symbol(value.get("symbol"), where), over, expect)


def _patch_ids(value, where):
    if value is None:
        return ()
    seen = set()
    items = []
    for entry in _array(value, where):
        if not isinstance(entry, str) or not PATCH_ID.fullmatch(entry):
            raise ValueError(
                f"{where}: expected lowercase patch id (e.g. key-bus), got {entry!r}"
            )
        if entry in seen:
            raise ValueError(f"{where}: duplicate patch id {entry!r}")
        seen.add(entry)
        items.append(entry)
    return tuple(items)


def _edit(value, where, *, board="main"):
    _table(value, "address hex expect", where)
    address = _address(value.get("address"), where)
    raw = value.get("hex")
    if not isinstance(raw, str) or not HEX_BYTES.fullmatch(raw):
        raise ValueError(f"{where}: hex must be nonempty pairs of hex digits")
    data = bytes.fromhex(raw)
    if board == "dsp":
        if address % 4:
            raise ValueError(f"{where}: DSP bytes address must be 4-byte aligned")
        if len(data) % 4:
            raise ValueError(f"{where}: DSP bytes length must be a multiple of 4")
    expect = _optional_expect(
        value.get("expect"), f"{where}.expect", expected_len=len(data)
    )
    return Region(address, data, expect=expect)


def _claims(value, where):
    claims = []
    for i, entry in enumerate(_array(value, where)):
        item_where = f"{where}[{i}]"
        _table(entry, "start end note", item_where)
        start = _address(entry.get("start"), f"{item_where}.start")
        end = _address(entry.get("end"), f"{item_where}.end")
        if end <= start:
            raise ValueError(f"{item_where}: end must be greater than start")
        note = entry.get("note", "")
        if not isinstance(note, str):
            raise ValueError(f"{item_where}.note: expected a string")
        claims.append(SpanClaim(start, end, note))
    return tuple(claims)


def _fram_access_claims(value, where):
    claims = []
    for i, entry in enumerate(_array(value, where)):
        item_where = f"{where}[{i}]"
        _table(entry, "start end access note", item_where)
        start = _address(entry.get("start"), f"{item_where}.start")
        end = _address(entry.get("end"), f"{item_where}.end")
        if end <= start:
            raise ValueError(f"{item_where}: end must be greater than start")
        if end > FRAM_LIMIT:
            raise ValueError(
                f"{item_where}: [{start:#x}, {end:#x}) exceeds 32 KiB FRAM limit ({FRAM_LIMIT:#x})"
            )
        access = _text(entry.get("access"), f"{item_where}.access")
        if access not in FRAM_ACCESS_MODES:
            raise ValueError(
                f"{item_where}.access: expected one of {', '.join(FRAM_ACCESS_MODES)}, got {access!r}"
            )
        note = _text(entry.get("note"), f"{item_where}.note")
        claims.append(FramAccessClaim(start, end, access, note))
    return tuple(claims)


def _allocations(value):
    if value is None:
        return Allocations()
    _table(
        value,
        "main_ram fram fram_access main_slots panel_slots dsp_l2_cave dsp_l2_ram",
        "allocations",
    )
    return Allocations(
        main_ram=_claims(value.get("main_ram", []), "allocations.main_ram"),
        fram=_claims(value.get("fram", []), "allocations.fram"),
        fram_access=_fram_access_claims(
            value.get("fram_access", []), "allocations.fram_access"
        ),
        main_slots=_claims(value.get("main_slots", []), "allocations.main_slots"),
        panel_slots=_claims(value.get("panel_slots", []), "allocations.panel_slots"),
        dsp_l2_cave=_claims(value.get("dsp_l2_cave", []), "allocations.dsp_l2_cave"),
        dsp_l2_ram=_claims(value.get("dsp_l2_ram", []), "allocations.dsp_l2_ram"),
    )


def _action(entry):
    _table(entry, "type id label assignable code callback", "actions")
    kind = entry.get("type")
    if kind not in ("page", "tool"):
        raise ValueError("actions: expected page or tool")
    key = _text(entry.get("id"), "actions.id")
    label = _text(entry.get("label"), "actions.label")
    if not re.fullmatch(r"[A-Z][A-Z0-9]{0,17}", key) or not re.fullmatch(
        r"[A-Z0-9]{1,5}", label
    ):
        raise ValueError("actions: invalid v1 ID or LCD label")
    if type(entry.get("assignable")) is not bool:
        raise ValueError("actions.assignable: explicit boolean required")
    code = entry.get("code")
    if type(code) is not int or not 0xA0 <= code < 0xFF:
        raise ValueError("actions.code: expected stable byte 0xa0..0xfe")
    callback = entry.get("callback")
    if kind == "tool":
        _symbol(callback, "actions.callback")
    elif callback is not None:
        raise ValueError("actions: page cannot have a callback")
    return Action(kind, key, label, entry["assignable"], code, callback)


def validate_actions(actions):
    ids, codes = set(), set()
    for action in actions:
        if (action.type, action.id) in ids or action.code in codes:
            raise ValueError(
                f"duplicate MODS action ID or code: {action.type}:{action.id} ({action.code:#x})"
            )
        ids.add((action.type, action.id))
        codes.add(action.code)


def _u8_field(value, where):
    if type(value) is not int or not 0 <= value <= 255:
        raise ValueError(f"{where}: expected integer 0..255")
    return value


def _menu_option(entry, where):
    _table(entry, "value label description", where)
    val = _u8_field(entry.get("value"), f"{where}.value")
    label = _text(entry.get("label"), f"{where}.label")
    if len(label) > 10 or not PRINTABLE_ASCII.fullmatch(label):
        raise ValueError(f"{where}.label: expected 1..10 printable ASCII chars")
    desc = entry.get("description", "")
    if desc != "":
        desc = _text(desc, f"{where}.description")
    return MenuOption(val, label, desc)


def _menu_item(entry, where):
    _table(
        entry,
        "menu descriptor title kind default min max step unit read_only vfo_refresh summary options",
        where,
    )
    menu = _text(entry.get("menu"), f"{where}.menu")
    if not MENU_NUMBER.fullmatch(menu):
        raise ValueError(f"{where}.menu: expected '19-01'..'19-96', got {menu!r}")
    descriptor = _symbol(entry.get("descriptor"), f"{where}.descriptor")
    title = _text(entry.get("title"), f"{where}.title")
    if len(title) > 15 or not PRINTABLE_ASCII.fullmatch(title):
        raise ValueError(f"{where}.title: expected 1..15 printable ASCII chars")
    kind = entry.get("kind")
    if kind not in MENU_BUS_KINDS:
        raise ValueError(
            f"{where}.kind: expected one of {', '.join(MENU_BUS_KINDS)}, got {kind!r}"
        )
    summary = _text(entry.get("summary"), f"{where}.summary")
    default = _u8_field(entry.get("default"), f"{where}.default")
    read_only = entry.get("read_only", False)
    if type(read_only) is not bool:
        raise ValueError(f"{where}.read_only: expected boolean")
    vfo_refresh = entry.get("vfo_refresh", False)
    if type(vfo_refresh) is not bool:
        raise ValueError(f"{where}.vfo_refresh: expected boolean")
    unit = entry.get("unit")
    if unit is not None:
        unit = _text(unit, f"{where}.unit")
    raw_opts = _array(entry.get("options", []), f"{where}.options")
    options = tuple(
        _menu_option(opt, f"{where}.options[{i}]") for i, opt in enumerate(raw_opts)
    )

    if kind == "bool":
        lo = _u8_field(entry.get("min", 0), f"{where}.min")
        hi = _u8_field(entry.get("max", 1), f"{where}.max")
        step = _u8_field(entry.get("step", 1), f"{where}.step")
        if (lo, hi, step) != (0, 1, 1):
            raise ValueError(f"{where}: bool items must have min=0, max=1, step=1")
        if default not in (0, 1):
            raise ValueError(f"{where}.default: bool default must be 0 or 1")
        if options:
            if [o.value for o in options] != [0, 1] or [o.label for o in options] != [
                "OFF",
                "ON",
            ]:
                raise ValueError(
                    f"{where}.options: bool options must be values [0, 1] with labels ['OFF', 'ON']"
                )
    elif kind == "enum":
        if len(options) < 2:
            raise ValueError(f"{where}.options: enum items require at least 2 options")
        if [o.value for o in options] != list(range(len(options))):
            raise ValueError(
                f"{where}.options: enum option values must be contiguous 0..{len(options) - 1}"
            )
        lo = _u8_field(entry.get("min", 0), f"{where}.min")
        hi = _u8_field(entry.get("max", len(options) - 1), f"{where}.max")
        step = _u8_field(entry.get("step", 1), f"{where}.step")
        if lo != 0 or hi != len(options) - 1 or step != 1:
            raise ValueError(
                f"{where}: enum items must have min=0, max={len(options) - 1}, step=1"
            )
        if not lo <= default <= hi:
            raise ValueError(f"{where}.default: {default} outside [{lo}, {hi}]")
    else:
        if "min" not in entry or "max" not in entry:
            raise ValueError(f"{where}: {kind} items require explicit min and max")
        lo = _u8_field(entry["min"], f"{where}.min")
        hi = _u8_field(entry["max"], f"{where}.max")
        step = _u8_field(entry.get("step", 1), f"{where}.step")
        if step < 1:
            raise ValueError(f"{where}.step: must be >= 1")
        if not lo <= default <= hi:
            raise ValueError(f"{where}.default: {default} outside [{lo}, {hi}]")
        if kind == "int" and options:
            raise ValueError(f"{where}.options: int items cannot declare options")
        if kind == "callback" and options:
            seen = set()
            for opt in options:
                if not lo <= opt.value <= hi:
                    raise ValueError(
                        f"{where}.options: value {opt.value} outside [{lo}, {hi}]"
                    )
                if opt.value in seen:
                    raise ValueError(
                        f"{where}.options: duplicate option value {opt.value}"
                    )
                seen.add(opt.value)

    return MenuItem(
        menu=menu,
        descriptor=descriptor,
        title=title,
        kind=kind,
        default=default,
        min=lo,
        max=hi,
        step=step,
        summary=summary,
        options=options,
        unit=unit,
        read_only=read_only,
        vfo_refresh=vfo_refresh,
    )


def validate_menu_items(items):
    seen = set()
    for item in items:
        if item.menu in seen:
            raise ValueError(f"duplicate Menu Bus item number: {item.menu}")
        seen.add(item.menu)


def _dsp_version_list(value, where):
    entries = _array(value, where)
    if not entries:
        raise ValueError(f"{where}: expected a nonempty array of DSP version strings")
    seen = set()
    out = []
    for item in entries:
        ver = _text(item, where).strip()
        if ver in seen:
            raise ValueError(f"{where}: duplicate DSP version {ver!r}")
        seen.add(ver)
        out.append(ver)
    return tuple(out)


def _target(root, board, value, profile, actions):
    where = f"target.{board}"
    if board not in ("main", "panel", "dsp"):
        raise ValueError(f"{where}: unsupported target; use main, panel, or dsp")
    if board == "dsp":
        _table(
            value,
            "release hardware_codec compatible_dsp_versions incompatible_dsp_versions allow_dvs_nor_reads place hook bytes symbols",
            where,
        )
    else:
        _table(value, "release place hook ptr bytes symbols", where)
    release = _text(value.get("release"), f"{where}.release")
    component = next(
        (
            c
            for c in profile["component"]
            if (c["board"], c["version"]) == (board.upper(), release)
        ),
        None,
    )
    if component is None:
        raise ValueError(f"{where}: unknown release {release!r}")

    hardware_guard = None
    if board == "dsp":
        codec = _text(value.get("hardware_codec"), f"{where}.hardware_codec")
        compatible = _dsp_version_list(
            value.get("compatible_dsp_versions"), f"{where}.compatible_dsp_versions"
        )
        incompatible = _dsp_version_list(
            value.get("incompatible_dsp_versions"),
            f"{where}.incompatible_dsp_versions",
        )
        if release not in compatible:
            raise ValueError(
                f"{where}.compatible_dsp_versions: must include release {release!r}"
            )
        if overlap := set(compatible) & set(incompatible):
            raise ValueError(
                f"{where}: DSP versions cannot be both compatible and incompatible: "
                f"{', '.join(sorted(overlap))}"
            )
        hardware_guard = HardwareGuard(
            codec=codec,
            compatible_versions=compatible,
            incompatible_versions=incompatible,
        )
        allow_dvs_nor_reads_raw = value.get("allow_dvs_nor_reads", False)
        if type(allow_dvs_nor_reads_raw) is not bool:
            raise ValueError(f"{where}.allow_dvs_nor_reads: expected a boolean")
        allow_dvs_nor_reads = allow_dvs_nor_reads_raw
    else:
        allow_dvs_nor_reads = False

    def entries(key):
        return _array(value.get(key, []), f"{where}.{key}")

    places = tuple(
        _place(root, v, f"{where}.place[{i}]", board=board)
        for i, v in enumerate(entries("place"))
    )
    hooks = tuple(
        _hook(v, f"{where}.hook[{i}]", board=board)
        for i, v in enumerate(entries("hook"))
    )
    ptrs = (
        ()
        if board == "dsp"
        else tuple(_ptr(v, f"{where}.ptr[{i}]") for i, v in enumerate(entries("ptr")))
    )
    edits = tuple(
        _edit(v, f"{where}.bytes[{i}]", board=board)
        for i, v in enumerate(entries("bytes"))
    )
    if board == "main":
        edits += tuple(a.descriptor(ptrs) for a in actions)
    if not (places or hooks or ptrs or edits):
        raise ValueError(f"{where}: no regions")
    symbols = value.get("symbols", {})
    if not isinstance(symbols, dict):
        raise ValueError(f"{where}.symbols: expected a table")
    addr_max = 0xFFFFFFFF if board == "dsp" else 0xFFFFFF
    addr_bits = "32-bit" if board == "dsp" else "24-bit"
    for name, address in symbols.items():
        _symbol(name, f"{where}.symbols")
        if not 0 <= _address(address, f"{where}.symbols.{name}") <= addr_max:
            raise ValueError(f"{where}.symbols.{name}: expected a {addr_bits} address")
    for hook in hooks:
        if not places or hook.symbol in symbols:
            raise ValueError(f"{where}.hook: {hook.symbol} must be a placed symbol")
    for ptr in ptrs:
        if not places or ptr.symbol in symbols:
            raise ValueError(f"{where}.ptr: {ptr.symbol} must be a placed symbol")

    if board == "dsp":
        base_addr = component["image_base"]
        limit = component["decoded_bytes"]
        _check_spans(
            [
                *((p.address - base_addr, p.size or 4) for p in places),
                *((h.address - base_addr, HOOK_SIZE) for h in hooks),
                *((e.address - base_addr, len(e.data)) for e in edits),
            ],
            limit,
            where,
        )
        return Target(
            component["name"],
            component["bytes"],
            component["sha256"],
            places,
            hooks,
            (),
            edits,
            symbols,
            release=release,
            image_format="dat-l2",
            hardware_guard=hardware_guard,
            allow_dvs_nor_reads=allow_dvs_nor_reads,
        )

    limit = component["decoded_bytes"]
    _check_spans(
        [
            *((p.address, p.size or 1) for p in places),
            *((h.address, HOOK_SIZE) for h in hooks),
            *((p.address, PTR_SIZE) for p in ptrs),
            *((e.address, len(e.data)) for e in edits),
        ],
        limit,
        where,
    )
    return Target(
        Path(component["name"]).with_suffix(".bin").name,
        limit,
        component["decoded_sha256"],
        places,
        hooks,
        ptrs,
        edits,
        symbols,
        release=release,
        image_format="flat",
    )


def _testing(value):
    if value is None:
        return None
    _table(value, "status tested_version note", "testing")
    status = _text(value.get("status"), "testing.status")
    if status not in TESTING_STATUSES:
        raise ValueError(
            f"testing.status: expected one of {', '.join(TESTING_STATUSES)}, got {status!r}"
        )
    tested_version = value.get("tested_version")
    if tested_version is not None:
        tested_version = _text(tested_version, "testing.tested_version")
        if not re.fullmatch(r"\d+\.\d+", tested_version):
            raise ValueError(
                f"testing.tested_version: expected MAJOR.MINOR (e.g. '1.0'), got {tested_version!r}"
            )
    if status == "bench" and tested_version is None:
        raise ValueError("testing.tested_version: required when status is 'bench'")
    note = value.get("note")
    if note is not None:
        note = _text(note, "testing.note")
    return Testing(status=status, tested_version=tested_version, note=note)


def _bus_client(value, key, model):
    if key not in value:
        return None
    entry = value[key]
    names = [field.name for field in fields(model)]
    _table(entry, " ".join(names), key)
    return model(**{k: _address(entry.get(k), f"{key}.{k}") for k in names})


def read_spec(path, *, profile=None):
    path = Path(path).resolve(strict=True)
    with path.open("rb") as f:
        value = tomllib.load(f)
    _table(
        value,
        "name version note target allocations requires conflicts aliases testing lifecycle workspace bus_abi actions menu_items",
        "spec",
    )
    targets = value.get("target")
    if not isinstance(targets, dict) or not targets:
        raise ValueError("spec: expected at least one target table")
    requires = _patch_ids(value.get("requires"), "spec.requires")
    conflicts = _patch_ids(value.get("conflicts"), "spec.conflicts")
    slug = path.parent.name
    aliases = _patch_ids(value.get("aliases"), "spec.aliases")
    if slug in aliases:
        raise ValueError("spec.aliases: cannot alias itself")
    if slug in requires:
        raise ValueError(f"spec.requires: patch {slug!r} cannot require itself")
    if slug in conflicts:
        raise ValueError(f"spec.conflicts: patch {slug!r} cannot conflict with itself")
    if overlap := set(requires) & set(conflicts):
        raise ValueError(
            f"spec: patches cannot be in both requires and conflicts: {', '.join(sorted(overlap))}"
        )
    actions = tuple(_action(a) for a in _array(value.get("actions", []), "actions"))
    validate_actions(actions)
    if actions and "main" not in targets:
        raise ValueError("actions: require MAIN")
    if any(a.type == "page" for a in actions) and slug != "function-pages":
        raise ValueError("actions: only function-pages owns the MODS page")
    menu_items = tuple(
        _menu_item(m, f"menu_items[{i}]")
        for i, m in enumerate(_array(value.get("menu_items", []), "menu_items"))
    )
    validate_menu_items(menu_items)
    if menu_items and "main" not in targets:
        raise ValueError("menu_items: require MAIN")
    if profile is None:
        profile = load_profile()
    return Spec(
        path.parent,
        *(_text(value.get(k), k) for k in ("name", "version", "note")),
        {k: _target(path.parent, k, v, profile, actions) for k, v in targets.items()},
        _allocations(value.get("allocations")),
        requires,
        conflicts,
        _testing(value.get("testing")),
        _bus_client(value, "lifecycle", Lifecycle),
        _bus_client(value, "workspace", Workspace),
        _address(value["bus_abi"], "bus_abi") if "bus_abi" in value else None,
        actions,
        aliases,
        menu_items,
    )


def binutils_dir():
    if env_dir := os.environ.get("H8_BINUTILS_DIR"):
        return Path(env_dir)
    if found := shutil.which("h8300-elf-as"):
        return Path(found).resolve().parent
    return (
        Path(
            subprocess.check_output(
                ["mise", "where", "http:h8300-elf@2.47"], text=True
            ).strip()
        )
        / "bin"
    )


def compile_c(source, obj, bindir, docker_image, *, root, headers=()):
    assembler = obj.with_suffix(".s")
    command = [
        "h8300-linux-gnu-gcc",
        *GCC_FLAGS,
        "-I.",
        "-S",
        source,
        "-o",
        "-",
    ]
    if docker_image:
        bundle = io.BytesIO()
        with tarfile.open(fileobj=bundle, mode="w") as tar:
            for path in (source, *headers):
                tar.add(root / path, arcname=path)
        command = [
            "docker",
            "run",
            "--pull=never",
            "--rm",
            "-i",
            "--network",
            "none",
            "--read-only",
            "--tmpfs",
            "/tmp",
            docker_image,
            "sh",
            "-ec",
            'cd /tmp; tar xf -; exec "$@"',
            "sh",
            *command,
        ]
        inputs = bundle.getvalue()
    else:
        inputs = None
    with assembler.open("wb") as out:
        subprocess.run(command, cwd=root, input=inputs, stdout=out, check=True)
    subprocess.run([bindir / "h8300-elf-as", "-o", obj, assembler], check=True)


def linker_script(target, place_objects, hook_objects, ptr_objects=()):
    sections = []
    for i, (place, objects) in enumerate(
        zip(target.places, place_objects, strict=True)
    ):
        text_inputs = [f"{obj}(.text .text.*)" for obj in objects]
        rodata_inputs = [f"{obj}(.rodata .rodata.*)" for obj in objects]
        sections.append(
            (
                place.address,
                f".place{i}",
                [*text_inputs, f"__place{i}_text_end = .;", *rodata_inputs],
            )
        )
    for i, (hook, obj) in enumerate(zip(target.hooks, hook_objects, strict=True)):
        sections.append((hook.address, f".hook{i}", [f"{obj}(.text)"]))
    for i, (ptr, obj) in enumerate(zip(target.ptrs, ptr_objects, strict=True)):
        sections.append((ptr.address, f".ptr{i}", [f"{obj}(.text)"]))

    lines = ['OUTPUT_FORMAT("elf32-h8300")', "OUTPUT_ARCH(h8300sx)"]
    lines.extend(
        f'"{name}" = {address:#x};' for name, address in target.symbols.items()
    )
    lines.append("SECTIONS {")
    for address, section, inputs in sorted(sections):
        lines.append(f"  {section} {address:#x} : {{ {' '.join(inputs)} }}")
    lines.extend(
        [
            "  /DISCARD/ : { *(.comment .note.GNU-stack) }",
            "  .unsupported (NOLOAD) : { *(COMMON) *(*) }",
            '  ASSERT(SIZEOF(.unsupported) == 0, "patch cannot contain .data, .bss, common or other unsupported sections")',
            "}",
        ]
    )
    return "\n".join(lines) + "\n"


def check_rom_sections(source, listing):
    rows = re.findall(
        r"^[ \t]*\d+[ \t]+(.+?)[ \t]+([0-9a-fA-F]+)(?:[ \t]+[0-9a-fA-F]+){3}"
        r"[ \t]+2\*\*\d+[ \t]*(.*)$",
        listing,
        flags=re.M,
    )
    if not rows:
        raise ValueError(f"{source}: could not read input section headers")
    for name, size, attributes in rows:
        if int(size, 16) and any(
            name == kind or name.startswith(kind + ".") for kind in ROM_SECTIONS
        ):
            flags = {flag.strip() for flag in attributes.split(",")}
            if (
                not {"CONTENTS", "ALLOC", "LOAD", "READONLY"} <= flags
                or "THREAD_LOCAL" in flags
            ):
                raise ValueError(
                    f"{source}: {name} must contain read-only, loadable ROM bytes"
                )


def check_hook_symbols(hooks, places, listing):
    sections = {f".place{i}": place for i, place in enumerate(places)}
    wanted = {hook.symbol for hook in hooks}
    found = set()
    for line in listing.splitlines():
        fields = line.split()
        if len(fields) < 5 or fields[-1] not in wanted or fields[1][0] not in "gwu":
            continue
        for field in fields[2:-1]:
            if field in sections:
                region = sections[field]
                address = int(fields[0], 16)
                if (
                    address % 2 == 0
                    and region.address <= address < region.address + len(region.data)
                ):
                    found.add(fields[-1])
    if missing := wanted - found:
        raise ValueError(
            f"hook target must be an even placed symbol: {', '.join(sorted(missing))}"
        )


def link_target(target, root, bindir, gcc_image, work):
    if target.image_format == "dat-l2":
        from tools.c674x import link_dsp_target

        regions, _, _ = link_dsp_target(target, root)
        return regions
    if not (target.places or target.hooks or target.ptrs):
        return []
    for hook in target.hooks:
        if hook.parallel:
            raise ValueError(
                f"hook {hook.address:#x}: parallel is only supported on DSP targets"
            )
        if hook.writable_args:
            raise ValueError(
                f"hook {hook.address:#x}: writable_args is only supported on DSP targets"
            )
    work.mkdir()

    def tool(name):
        return bindir / f"h8300-elf-{name}"

    def assemble(source, obj):
        subprocess.run(
            [tool("as"), "-mach=h8300sx", "-I", ROOT, "-o", obj, source],
            cwd=root,
            check=True,
        )

    places = []
    for i, place in enumerate(target.places):
        objects = []
        for j, source in enumerate(place.sources):
            obj = work / f"place{i}_{j}.o"
            if source.endswith(".c"):
                compile_c(
                    source, obj, bindir, gcc_image, root=root, headers=place.headers
                )
            else:
                assemble(root / source, obj)
            headers = subprocess.check_output([tool("objdump"), "-hw", obj], text=True)
            check_rom_sections(source, headers)
            defined = subprocess.check_output(
                [tool("nm"), "-P", "--defined-only", obj], text=True
            )
            for line in defined.splitlines():
                name, kind, *_ = line.split()
                if kind == "C":
                    raise ValueError(f"{source}: common symbol {name} requires RAM")
                if name in target.symbols:
                    raise ValueError(f"{source}: {name} also defined as a stock symbol")
            objects.append(obj.name)
        places.append(objects)

    hooks = []
    for i, hook in enumerate(target.hooks):
        source = work / f"hook{i}.s"
        obj = source.with_suffix(".o")
        source.write_text(
            f".h8300sx\n.text\n\t{hook.insn} @{hook.symbol}:24\n", encoding="ascii"
        )
        assemble(source, obj)
        hooks.append(obj.name)

    ptrs = []
    for i, ptr in enumerate(target.ptrs):
        source = work / f"ptr{i}.s"
        obj = source.with_suffix(".o")
        source.write_text(f".h8300sx\n.text\n\t.long {ptr.symbol}\n", encoding="ascii")
        assemble(source, obj)
        ptrs.append(obj.name)

    (work / "patch.x").write_text(
        linker_script(target, places, hooks, ptrs), encoding="ascii"
    )
    subprocess.run(
        [
            tool("ld"),
            "-m",
            "h8300sxelf",
            "--no-relax",
            "--no-demangle",
            "-T",
            "patch.x",
            "-Map",
            "linked.map",
            "-o",
            "linked.elf",
            *(obj for group in places for obj in group),
            *hooks,
            *ptrs,
        ],
        cwd=work,
        check=True,
    )

    def extract(section):
        raw = work / f"{section[1:]}.bin"
        subprocess.run(
            [tool("objcopy"), "-j", section, "-O", "binary", "linked.elf", raw],
            cwd=work,
            check=True,
        )
        return raw.read_bytes()

    regions = [p.region(extract(f".place{i}")) for i, p in enumerate(target.places)]
    if target.hooks or target.ptrs:
        listing = subprocess.check_output(
            [tool("objdump"), "-t", work / "linked.elf"], text=True
        )
        check_hook_symbols((*target.hooks, *target.ptrs), regions, listing)
    for i, hook in enumerate(target.hooks):
        data = extract(f".hook{i}")
        if len(data) != HOOK_SIZE:
            raise ValueError(
                f"hook {hook.address:#x}: expected {HOOK_SIZE} bytes, got {len(data)}"
            )
        regions.append(Region(hook.address, data, expect=hook.expect))
    for i, ptr in enumerate(target.ptrs):
        data = extract(f".ptr{i}")
        if len(data) != PTR_SIZE:
            raise ValueError(
                f"ptr {ptr.address:#x}: expected {PTR_SIZE} bytes, got {len(data)}"
            )
        regions.append(
            Region(
                ptr.address,
                data,
                erased=ptr.over == "erased",
                expect=ptr.resolved_expect(),
            )
        )
    return regions


def read_images(paths, spec):
    if not paths:
        return {}
    limit = max(t.base_size for t in spec.targets.values())
    images = {}
    for path in paths:
        with path.open("rb") as f:
            image = f.read(limit + 1)
        identity = len(image), hashlib.sha256(image).hexdigest()
        matches = [
            board
            for board, t in spec.targets.items()
            if identity == (t.base_size, t.base_sha256)
        ]
        if len(matches) != 1:
            raise ValueError(
                f"{path}: size and SHA-256 must match exactly one decoded stock target"
            )
        (board,) = matches
        if board in images:
            raise ValueError(f"{path}: duplicate image for {board}")
        images[board] = image
    if missing := spec.targets.keys() - images.keys():
        raise ValueError(f"missing decoded image for {', '.join(sorted(missing))}")
    return images


def _dep_target_boards(spec, dep):
    """Return the set of target board names declared by dependency `dep`'s patch.toml."""
    candidates = [spec.root.parent / dep / "patch.toml"]
    repo_candidate = ROOT / "patches" / dep / "patch.toml"
    if repo_candidate not in candidates:
        candidates.append(repo_candidate)
    for path in candidates:
        if path.is_file():
            with path.open("rb") as f:
                data = tomllib.load(f)
            targets = data.get("target")
            if isinstance(targets, dict) and targets:
                return set(targets.keys())
            raise ValueError(f"{path}: expected nonempty target table")
    raise ValueError(
        f"{spec.root.name}: cannot resolve target boards for required patch {dep!r}"
    )


def patch_document(spec, linked, images, *, stackable=False, dep_targets=None):
    per_target_requires = None
    if len(spec.targets) > 1 and spec.requires:
        resolved = {
            dep: (
                set(dep_targets[dep])
                if dep_targets is not None and dep in dep_targets
                else _dep_target_boards(spec, dep)
            )
            for dep in spec.requires
        }
        per_target_requires = {
            board: [dep for dep in spec.requires if board in resolved[dep]]
            for board in spec.targets
        }

    targets = {}
    derived_dsp_caves = []
    for board, target in spec.targets.items():
        if target.image_format == "dat-l2":
            from tools.c674x import (
                DSP_L2_RESERVED_LOW_END,
                L2_RAM_BASE,
                L2_RAM_SIZE,
                compose_dsp_dat,
                parse_dsp_dat,
            )

            all_regions = sorted(
                [*linked[board], *target.edits], key=lambda r: r.address
            )
            _check_spans(
                ((r.address - L2_RAM_BASE, len(r.data)) for r in all_regions),
                L2_RAM_SIZE,
                board,
            )
            for region in all_regions:
                if region.address < DSP_L2_RESERVED_LOW_END:
                    raise ValueError(
                        f"{board}: region [{region.address:#x}, {region.address + len(region.data):#x}) "
                        f"overlaps reserved low L2 [{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
                    )
            section_rows = []
            region_rows = []
            guard = target.hardware_guard
            if guard is None:
                raise ValueError(f"{board}: missing required hardware_guard metadata")
            out = targets[board] = {
                "base_name": target.base_name,
                "base_size": target.base_size,
                "base_sha256": target.base_sha256,
                "format": "dat-l2",
                "dsp_release": target.release,
                "hardware_guard": {
                    "codec": guard.codec,
                    "compatible_versions": list(guard.compatible_versions),
                    "incompatible_versions": list(guard.incompatible_versions),
                },
            }
            if per_target_requires is not None:
                out["requires"] = per_target_requires[board]
            out["sections"] = section_rows
            out["regions"] = region_rows

            stock_table = parse_dsp_dat(images[board]) if images else None
            hook_by_addr = {h.address: h for h in target.hooks}
            for region in all_regions:
                if region.erased:
                    section_rows.append(
                        {"address": f"{region.address:#x}", "hex": region.data.hex()}
                    )
                    derived_dsp_caves.append(
                        {
                            "start": region.address,
                            "end": region.address + len(region.data),
                            "note": "dsp L2 cave",
                        }
                    )
                    continue
                region_data = region.data
                row = {"offset": f"{region.address:#x}", "hex": region_data.hex()}
                if stock_table is not None:
                    sec = next(
                        (
                            s
                            for s in stock_table.sections
                            if s.address <= region.address
                            and region.address + len(region_data) <= s.end
                        ),
                        None,
                    )
                    if sec is None:
                        raise ValueError(
                            f"{board}: region {region.address:#x} is outside all stock DSP sections"
                        )
                    rel = region.address - sec.address
                    original = sec.data[rel : rel + len(region_data)]
                    if region.expect is not None and region.expect != original:
                        raise ValueError(
                            f"{board}: expect mismatch at {region.address:#x}: "
                            f"spec has {region.expect.hex()}, image has {original.hex()}"
                        )
                    hook = hook_by_addr.get(region.address)
                    if (
                        hook is not None
                        and hook.parallel is None
                        and hook.expect is None
                        and len(region_data) == HOOK_SIZE
                    ):
                        # Preserve the stock execute-packet parallel bit (bit 0) unless explicitly overridden.
                        stock_pbit = original[0] & 1
                        if (region_data[0] & 1) != stock_pbit:
                            region_data = (
                                bytes([(region_data[0] & ~1) | stock_pbit])
                                + region_data[1:]
                            )
                            row["hex"] = region_data.hex()
                    row["expect"] = original.hex()
                elif stackable:
                    if region.expect is None:
                        raise ValueError(
                            f"{board}: region {region.address:#x} needs expect bytes for --stackable"
                        )
                    row["expect"] = region.expect.hex()
                region_rows.append(row)

            if images:
                composed = compose_dsp_dat(images[board], [out])
                if not stackable:
                    out["result_sha256"] = hashlib.sha256(composed).hexdigest()
            continue

        regions = sorted([*linked[board], *target.edits], key=lambda r: r.address)
        _check_spans(
            ((r.address, len(r.data)) for r in regions), target.base_size, board
        )
        rows = []
        out = targets[board] = {
            "base_name": target.base_name,
            "base_size": target.base_size,
            "base_sha256": target.base_sha256,
        }
        if per_target_requires is not None:
            out["requires"] = per_target_requires[board]
        out["regions"] = rows
        if images:
            image = images[board]
            result = bytearray(image)
        for region in regions:
            row = {"offset": f"{region.address:#x}", "hex": region.data.hex()}
            if images:
                span = slice(region.address, region.address + len(region.data))
                original = image[span]
                if region.erased and original != b"\xff" * len(region.data):
                    raise ValueError(
                        f"{board}: region {region.address:#x} is not erased (0xff)"
                    )
                if region.expect is not None and region.expect != original:
                    raise ValueError(
                        f"{board}: expect mismatch at {region.address:#x}: "
                        f"spec has {region.expect.hex()}, image has {original.hex()}"
                    )
                row["expect"] = original.hex()
                result[span] = region.data
            elif stackable:
                if region.expect is None:
                    raise ValueError(
                        f"{board}: region {region.address:#x} needs expect bytes for --stackable"
                    )
                row["expect"] = region.expect.hex()
            rows.append(row)
        if images and not stackable:
            out["result_sha256"] = hashlib.sha256(result).hexdigest()
    doc = {}
    if PATCH_ID.fullmatch(spec.root.name):
        doc["id"] = spec.root.name
    doc["name"] = spec.name
    doc["version"] = spec.version
    doc["note"] = spec.note
    if spec.aliases:
        doc["aliases"] = list(spec.aliases)
    if spec.requires:
        doc["requires"] = list(spec.requires)
    if spec.conflicts:
        doc["conflicts"] = list(spec.conflicts)
    if spec.testing is not None:
        status, note = effective_testing(spec)
        testing_doc = {"status": status}
        if spec.testing.tested_version is not None:
            testing_doc["tested_version"] = spec.testing.tested_version
        if note is not None:
            testing_doc["note"] = note
        doc["testing"] = testing_doc
    has_dsp = "dsp" in spec.targets
    alloc_dict = {}
    for bucket, claims in asdict(spec.allocations).items():
        if bucket == "fram_access" and not claims:
            continue
        if bucket in ("dsp_l2_cave", "dsp_l2_ram"):
            if not has_dsp and not claims:
                continue
            if bucket == "dsp_l2_cave" and not claims and derived_dsp_caves:
                alloc_dict[bucket] = derived_dsp_caves
                continue
        alloc_dict[bucket] = list(claims)
    doc["allocations"] = alloc_dict
    doc["targets"] = targets
    return doc


def ensure_outside_vcs(path: Path) -> Path:
    """Resolve `path` and refuse any path inside a Git or Jujutsu repository."""
    resolved = path.expanduser().resolve()
    for candidate in (resolved, *resolved.parents):
        if (candidate / ".git").exists() or (candidate / ".jj").exists():
            raise ValueError(
                f"refusing to write firmware artifacts inside VCS repo {candidate}: {resolved}"
            )
    return resolved


def build_patch(
    spec_path,
    out_path,
    *,
    images=(),
    gcc_image=None,
    stackable=False,
    overwrite=False,
):
    if out_path.is_symlink():
        raise ValueError("refusing to write through an output symlink")
    if images or stackable:
        out_path = ensure_outside_vcs(out_path)
    if not overwrite and os.path.lexists(out_path):
        raise ValueError("choose a new output file or pass --overwrite")
    spec = read_spec(spec_path)
    matched = read_images(images, spec)
    linked = {board: [] for board in spec.targets}
    needs_h8 = any(
        t.image_format != "dat-l2" and (t.places or t.hooks or t.ptrs)
        for t in spec.targets.values()
    )
    bindir = binutils_dir() if needs_h8 else None
    with tempfile.TemporaryDirectory(prefix="ft891-patch-") as temp:
        for board, target in spec.targets.items():
            if target.image_format == "dat-l2":
                linked[board] = link_target(
                    target, spec.root, bindir, gcc_image, Path(temp) / board
                )
            elif target.places or target.hooks or target.ptrs:
                linked[board] = link_target(
                    target, spec.root, bindir, gcc_image, Path(temp) / board
                )
    document = patch_document(spec, linked, matched, stackable=stackable)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    # Never truncate a hard-linked destination, even with --overwrite.
    with tempfile.TemporaryDirectory(dir=out_path.parent) as temp:
        staged = Path(temp) / "patch.json"
        staged.write_text(json.dumps(document, indent=2) + "\n", encoding="utf-8")
        if overwrite:
            staged.replace(out_path)
        else:
            os.link(staged, out_path)
    return out_path


def main():
    cli = argparse.ArgumentParser(prog="mise run build-patch", description=__doc__)
    cli.add_argument("spec", type=Path, help="patch.toml beside its .c/.s sources")
    cli.add_argument("--out", type=Path, required=True, help="output 891flash JSON")
    cli.add_argument(
        "--image",
        type=Path,
        action="append",
        default=[],
        help="decoded stock image (once per target); requires output outside Git/jj",
    )
    cli.add_argument(
        "--gcc-image", help="local H8 GCC Docker image; otherwise use GCC on PATH"
    )
    cli.add_argument(
        "--stackable",
        action="store_true",
        help="emit expect bytes without result_sha256 for stacking; output outside Git/jj",
    )
    cli.add_argument(
        "--overwrite",
        action="store_true",
        help="allow replacing an existing output file",
    )
    args = cli.parse_args()
    try:
        print(
            build_patch(
                args.spec,
                args.out,
                images=args.image,
                gcc_image=args.gcc_image,
                stackable=args.stackable,
                overwrite=args.overwrite,
            )
        )
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        cli.exit(1, f"build-patch: {error}\n")


if __name__ == "__main__":
    main()
