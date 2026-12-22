"""Pure-Python MIT C674x micro-assembler, DSP .dat / dat-l2 composer, and static auditor.

Encodes uncompressed 32-bit little-endian TMS320C674x instructions (TI SPRUFE8B)
without requiring proprietary TI Code Generation Tools, composes multi-patch DSP
boot tables in L2 address space (matching 891flash's "dat-l2" schema and lifting
legacy "dat" patches transparently), and statically audits DSP patch targets.
"""

from __future__ import annotations

import hashlib
import re
import struct
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

L2_RAM_BASE = 0x11800000
L2_RAM_SIZE = 0x40000  # 256 KiB internal L2 SRAM on TMS320C6746
L2_RAM_END = L2_RAM_BASE + L2_RAM_SIZE
DSP_L2_RESERVED_LOW_END = (
    0x11802000  # Low 8 KiB reserved (vectors/boot/SBL, matching 891flash)
)
DAT_HEADER_SIZE = 12  # <III: [file_length, byte_sum(data[8:]), entry_point]
DSP_TWO_SECTOR_CEILING = 0x20000  # 131,072 B (2 x 64 KiB NOR sectors)
STOCK_DSP_DAT_SIZE = 124260  # Stock AH065_V0205.dat length (data/stock-2022-12.toml)
FT891_SCOPE_DAT_SIZE = 127988  # Hardware-proven ft891_scope AH065_V0205.dat length
EMIFA_CS2_START = 0x60000000
EMIFA_DVS_NOR_START = 0x60180000  # SBL boot flash occupies [0x60000000, 0x60180000)
EMIFA_CS2_END = 0x60400000
DSP_DVS_NOR_WRITERS: frozenset[int] = frozenset({0x1180AC34, 0x1180AB28, 0x1180AA78})
DSP_DVS_STATE_START = 0x11833300
DSP_DVS_STATE_END = (
    0x11833328  # Half-open [0x11833300, 0x11833328) == 0x11833300..0x11833327
)

DISP21_MIN = -(1 << 20)
DISP21_MAX = (1 << 20) - 1
DISP12_MIN = -(1 << 11)
DISP12_MAX = (1 << 11) - 1

_PREDICATES: dict[str, tuple[int, int]] = {
    "B0": (1, 0),
    "!B0": (1, 1),
    "B1": (2, 0),
    "!B1": (2, 1),
    "B2": (3, 0),
    "!B2": (3, 1),
    "A1": (4, 0),
    "!A1": (4, 1),
    "A2": (5, 0),
    "!A2": (5, 1),
    "A0": (6, 0),
    "!A0": (6, 1),
}

_REG_RE = re.compile(r"^([ABab])([0-9]|[12][0-9]|3[01])$")
_LABEL_RE = re.compile(r"^([A-Za-z_.][A-Za-z0-9_.$]*):(.*)$")
_PRED_RE = re.compile(r"^\[\s*(!?[ABab][012])\s*\]\s*(.*)$")
_MEM_RE = re.compile(
    r"^\*(?:(?P<sign>[+-])(?P<base_off>[ABab]\d+)\[(?P<disp>[^\]]+)\]|(?P<base>[ABab]\d+))$"
)
_IDENT_RE = re.compile(r"^[A-Za-z_.][A-Za-z0-9_.$]*$")


@dataclass(frozen=True)
class BootSection:
    index: int
    file_offset: int
    address: int
    size: int
    data: bytes

    @property
    def end(self) -> int:
        return self.address + self.size


@dataclass(frozen=True)
class DspBootTable:
    file_length: int
    checksum: int
    entry_point: int
    sections: tuple[BootSection, ...]

    @property
    def loaded_bytes(self) -> int:
        return sum(section.size for section in self.sections)


@dataclass(frozen=True)
class DspInPlaceEdit:
    address: int
    data: bytes
    expect: bytes | None = None


@dataclass(frozen=True)
class DspNewSection:
    address: int
    data: bytes


@dataclass(frozen=True)
class NormalizedDspPatch:
    name: str
    in_place_edits: tuple[DspInPlaceEdit, ...]
    new_sections: tuple[DspNewSection, ...]


@dataclass(frozen=True)
class AssembledInsn:
    address: int
    word: int
    lineno: int
    mnemonic: str
    is_data: bool = False
    branch_target: int | None = None
    branch_kind: str | None = None  # "b" | "callp" | "bnop" | "b_reg" | "bnop_reg"
    nop_cycles: int = 1
    parallel: bool = False


@dataclass(frozen=True)
class AssembledObject:
    base_address: int
    data: bytes
    symbols: dict[str, int]
    instructions: tuple[AssembledInsn, ...]

    @property
    def end_address(self) -> int:
        return self.base_address + len(self.data)

    @property
    def insn_addrs(self) -> frozenset[int]:
        return frozenset(i.address for i in self.instructions if not i.is_data)

    @property
    def packet_entry_addrs(self) -> frozenset[int]:
        entries: set[int] = set()
        in_parallel = False
        for insn in self.instructions:
            if insn.is_data:
                in_parallel = False
                continue
            if not in_parallel:
                entries.add(insn.address)
            in_parallel = insn.parallel
        return frozenset(entries)


def _strip_comment(line: str) -> str:
    for marker in (";", "//"):
        idx = line.find(marker)
        if idx != -1:
            line = line[:idx]
    return line.strip()


def _parse_reg(token: str, where: str) -> tuple[int, int]:
    """Return ``(side, reg_num)`` with side 0=A, 1=B."""
    m = _REG_RE.fullmatch(token.strip())
    if not m:
        raise ValueError(
            f"{where}: expected C674x register A0..A31 or B0..B31, got {token!r}"
        )
    side = 0 if m.group(1).upper() == "A" else 1
    return side, int(m.group(2))


def _is_reg(token: str) -> bool:
    return _REG_RE.fullmatch(token.strip()) is not None


def _eval_expr(token: str, symbols: Mapping[str, int], where: str) -> int:
    text = token.strip()
    if not text:
        raise ValueError(f"{where}: empty expression")
    # Support simple symbol/integer and symbol +/- offset
    m = re.fullmatch(
        r"([A-Za-z_.][A-Za-z0-9_.$]*)\s*([+-])\s*(0x[0-9a-fA-F]+|\d+)", text
    )
    if m:
        sym_name, op, off_str = m.groups()
        if sym_name not in symbols:
            raise ValueError(f"{where}: undefined symbol {sym_name!r}")
        val = symbols[sym_name]
        off = int(off_str, 0)
        return val + off if op == "+" else val - off
    if _IDENT_RE.fullmatch(text):
        if text not in symbols:
            raise ValueError(f"{where}: undefined symbol {text!r}")
        return symbols[text]
    try:
        return int(text, 0)
    except ValueError as exc:
        raise ValueError(f"{where}: invalid integer or symbol {text!r}") from exc


def _check_signed(val: int, bits: int, where: str) -> int:
    lo = -(1 << (bits - 1))
    hi = (1 << (bits - 1)) - 1
    if not lo <= val <= hi:
        raise ValueError(
            f"{where}: signed {bits}-bit immediate {val} out of [{lo}, {hi}]"
        )
    return val & ((1 << bits) - 1)


def _check_unsigned(val: int, bits: int, where: str) -> int:
    hi = (1 << bits) - 1
    if not 0 <= val <= hi:
        raise ValueError(
            f"{where}: unsigned {bits}-bit immediate {val} out of [0, {hi}]"
        )
    return val


def _encode_pred(pred: tuple[int, int] | None) -> int:
    if pred is None:
        return 0
    creg, z = pred
    return (creg << 29) | (z << 28)


def _split_operands(text: str) -> list[str]:
    if not text.strip():
        return []
    return [part.strip() for part in text.split(",")]


def _parse_unit(mnemonic_raw: str) -> tuple[str, str | None]:
    if "." in mnemonic_raw:
        op, unit = mnemonic_raw.split(".", 1)
        return op.upper(), unit.upper()
    return mnemonic_raw.upper(), None


def _branch_disp(pc: int, target: int, bits: int, where: str) -> int:
    if target % 4 != 0:
        raise ValueError(f"{where}: branch target {target:#x} is not 4-byte aligned")
    fp = pc & ~0x1F
    delta_bytes = target - fp
    if delta_bytes % 4 != 0:
        raise ValueError(
            f"{where}: branch displacement {delta_bytes:#x} is not word-aligned"
        )
    disp = delta_bytes // 4
    lo = -(1 << (bits - 1))
    hi = (1 << (bits - 1)) - 1
    if not lo <= disp <= hi:
        raise ValueError(
            f"{where}: branch target {target:#x} from FP {fp:#x} "
            f"(word disp {disp}) exceeds {bits}-bit signed range [{lo}, {hi}]"
        )
    return disp & ((1 << bits) - 1)


def encode_dsp_hook(
    address: int,
    insn: str,
    target_address: int,
    *,
    parallel: bool = False,
) -> bytes:
    """Encode a 32-bit C674x hook instruction (`b` or `callp`) at an L2 address."""
    where = f"dsp hook @ {address:#x}"
    if address % 4 != 0 or not (L2_RAM_BASE <= address < L2_RAM_END):
        raise ValueError(f"{where}: hook address must be 4-byte aligned in L2 RAM")
    if address < DSP_L2_RESERVED_LOW_END:
        raise ValueError(
            f"{where}: hook address overlaps reserved low L2 "
            f"[{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
        )
    if target_address % 4 != 0 or not (L2_RAM_BASE <= target_address < L2_RAM_END):
        raise ValueError(
            f"{where}: target {target_address:#x} must be 4-byte aligned in L2 RAM"
        )
    if target_address < DSP_L2_RESERVED_LOW_END:
        raise ValueError(
            f"{where}: target {target_address:#x} overlaps reserved low L2 "
            f"[{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
        )
    disp = _branch_disp(address, target_address, 21, where)
    pbit = 1 if parallel else 0
    if insn == "b":
        word = (disp << 7) | 0x10 | pbit  # B.S1 disp21
    elif insn == "callp":
        word = 0x10000000 | (disp << 7) | 0x12 | pbit  # CALLP.S2 disp21, B3
    else:
        raise ValueError(
            f"{where}: unsupported DSP hook insn {insn!r} (use 'b' or 'callp')"
        )
    return struct.pack("<I", word)


def _encode_alu_l(
    op_reg: int,
    op_imm: int,
    operands: list[str],
    unit: str | None,
    pred: tuple[int, int] | None,
    pbit: int,
    symbols: Mapping[str, int],
    where: str,
    *,
    unsigned_imm: bool = False,
) -> int:
    if len(operands) != 3:
        raise ValueError(f"{where}: expected 3 operands")
    dst_side, dst = _parse_reg(operands[2], where)
    s2_side, s2 = _parse_reg(operands[1], where)
    if unit is not None:
        if unit not in ("L1", "L2", "L1X", "L2X"):
            raise ValueError(f"{where}: invalid .L unit {unit!r}")
        u_side = 0 if unit.startswith("L1") else 1
        if u_side != dst_side:
            raise ValueError(
                f"{where}: destination {operands[2]} mismatches unit .{unit}"
            )
    else:
        u_side = dst_side
    xbit = 1 if s2_side != u_side else 0
    if unit is not None and unit.endswith("X") and xbit == 0:
        raise ValueError(f"{where}: .{unit} specified but src2 is on the same side")

    if _is_reg(operands[0]):
        s1_side, s1 = _parse_reg(operands[0], where)
        if s1_side != u_side:
            raise ValueError(f"{where}: src1 {operands[0]} must be on unit side")
        base = (op_reg << 5) | 0x18
        return (
            _encode_pred(pred)
            | (dst << 23)
            | (s2 << 18)
            | (s1 << 13)
            | (xbit << 12)
            | base
            | (u_side << 1)
            | pbit
        )
    val = _eval_expr(operands[0], symbols, where)
    cst5 = (
        _check_unsigned(val, 5, where) if unsigned_imm else _check_signed(val, 5, where)
    )
    base = (op_imm << 5) | 0x18
    return (
        _encode_pred(pred)
        | (dst << 23)
        | (s2 << 18)
        | (cst5 << 13)
        | (xbit << 12)
        | base
        | (u_side << 1)
        | pbit
    )


def _encode_shift_s(
    op_reg: int,
    op_imm: int,
    operands: list[str],
    unit: str | None,
    pred: tuple[int, int] | None,
    pbit: int,
    symbols: Mapping[str, int],
    where: str,
) -> int:
    """Encode C674x .S unit 32-bit shift (SHL/SHR/SHRU src2, src1/ucst5, dst)."""
    if len(operands) != 3:
        raise ValueError(f"{where}: expected 3 operands")
    dst_side, dst = _parse_reg(operands[2], where)
    if unit is not None:
        if unit not in ("S1", "S2", "S1X", "S2X"):
            raise ValueError(f"{where}: invalid .S unit {unit!r}")
        u_side = 0 if unit.startswith("S1") else 1
        if dst_side != u_side:
            raise ValueError(
                f"{where}: destination {operands[2]} mismatches unit .{unit}"
            )
    else:
        u_side = dst_side
    s2_side, s2 = _parse_reg(operands[0], where)
    xbit = 1 if s2_side != u_side else 0
    if unit is not None and unit.endswith("X") and xbit == 0:
        raise ValueError(f"{where}: .{unit} specified but src2 is on the same side")
    if _is_reg(operands[1]):
        s1_side, s1 = _parse_reg(operands[1], where)
        if s1_side != u_side:
            raise ValueError(f"{where}: shift count {operands[1]} must be on unit side")
        return (
            _encode_pred(pred)
            | (dst << 23)
            | (s2 << 18)
            | (s1 << 13)
            | (xbit << 12)
            | op_reg
            | (u_side << 1)
            | pbit
        )
    ucst5 = _check_unsigned(_eval_expr(operands[1], symbols, where), 5, where)
    return (
        _encode_pred(pred)
        | (dst << 23)
        | (s2 << 18)
        | (ucst5 << 13)
        | (xbit << 12)
        | op_imm
        | (u_side << 1)
        | pbit
    )


def _encode_alu_s(
    op_reg: int,
    op_imm: int,
    operands: list[str],
    unit: str,
    pred: tuple[int, int] | None,
    pbit: int,
    symbols: Mapping[str, int],
    where: str,
) -> int:
    if len(operands) != 3:
        raise ValueError(f"{where}: expected 3 operands")
    if unit not in ("S1", "S2", "S1X", "S2X"):
        raise ValueError(f"{where}: invalid .S unit {unit!r}")
    u_side = 0 if unit.startswith("S1") else 1
    dst_side, dst = _parse_reg(operands[2], where)
    if dst_side != u_side:
        raise ValueError(f"{where}: destination {operands[2]} mismatches unit .{unit}")
    s2_side, s2 = _parse_reg(operands[1], where)
    xbit = 1 if s2_side != u_side else 0
    if _is_reg(operands[0]):
        s1_side, s1 = _parse_reg(operands[0], where)
        if s1_side != u_side:
            raise ValueError(f"{where}: src1 {operands[0]} must be on unit side")
        base = (op_reg << 6) | 0x20
        return (
            _encode_pred(pred)
            | (dst << 23)
            | (s2 << 18)
            | (s1 << 13)
            | (xbit << 12)
            | base
            | (u_side << 1)
            | pbit
        )
    val = _eval_expr(operands[0], symbols, where)
    scst5 = _check_signed(val, 5, where)
    base = (op_imm << 6) | 0x20
    return (
        _encode_pred(pred)
        | (dst << 23)
        | (s2 << 18)
        | (scst5 << 13)
        | (xbit << 12)
        | base
        | (u_side << 1)
        | pbit
    )


def _encode_alu_d(
    op: str,
    operands: list[str],
    unit: str,
    pred: tuple[int, int] | None,
    pbit: int,
    symbols: Mapping[str, int],
    where: str,
) -> int:
    if len(operands) != 3:
        raise ValueError(f"{where}: expected 3 operands")
    if unit not in ("D1", "D2", "D1X", "D2X"):
        raise ValueError(f"{where}: invalid .D unit {unit!r}")
    u_side = 0 if unit.startswith("D1") else 1
    dst_side, dst = _parse_reg(operands[2], where)
    if dst_side != u_side:
        raise ValueError(f"{where}: destination {operands[2]} mismatches unit .{unit}")

    if op in ("OR", "AND"):
        s2_side, s2 = _parse_reg(operands[1], where)
        xbit = 1 if s2_side != u_side else 0
        op_reg_d = 0x08B0 if op == "OR" else 0x09B0
        op_imm_d = 0x08F0 if op == "OR" else 0x09F0
        if _is_reg(operands[0]):
            s1_side, s1 = _parse_reg(operands[0], where)
            if s1_side != u_side:
                raise ValueError(f"{where}: src1 {operands[0]} must be on unit side")
            return (
                _encode_pred(pred)
                | (dst << 23)
                | (s2 << 18)
                | (s1 << 13)
                | (xbit << 12)
                | op_reg_d
                | (u_side << 1)
                | pbit
            )
        scst5 = _check_signed(_eval_expr(operands[0], symbols, where), 5, where)
        return (
            _encode_pred(pred)
            | (dst << 23)
            | (s2 << 18)
            | (scst5 << 13)
            | (xbit << 12)
            | op_imm_d
            | (u_side << 1)
            | pbit
        )

    # ADD.D / SUB.D: operand order on .D unit is (src2, src1/ucst5, dst)
    s2_side, s2 = _parse_reg(operands[0], where)
    if s2_side != u_side:
        raise ValueError(f"{where}: src2 {operands[0]} must be on .D unit side")
    if _is_reg(operands[1]):
        s1_side, s1 = _parse_reg(operands[1], where)
        if s1_side != u_side:
            raise ValueError(f"{where}: src1 {operands[1]} must be on .D unit side")
        base = 0x0840 if op == "ADD" else 0x08C0
        return (
            _encode_pred(pred)
            | (dst << 23)
            | (s2 << 18)
            | (s1 << 13)
            | base
            | (u_side << 1)
            | pbit
        )
    ucst5 = _check_unsigned(_eval_expr(operands[1], symbols, where), 5, where)
    base = 0x0940 if op == "ADD" else 0x09C0
    return (
        _encode_pred(pred)
        | (dst << 23)
        | (s2 << 18)
        | (ucst5 << 13)
        | base
        | (u_side << 1)
        | pbit
    )


def _encode_mem(
    op: str,
    operands: list[str],
    unit: str | None,
    pred: tuple[int, int] | None,
    pbit: int,
    symbols: Mapping[str, int],
    where: str,
) -> int:
    if len(operands) != 2:
        raise ValueError(f"{where}: {op} expects 2 operands")
    is_store = op in ("STW", "STH", "STB")
    mem_tok, reg_tok = (
        (operands[1], operands[0]) if is_store else (operands[0], operands[1])
    )
    reg_side, reg_num = _parse_reg(reg_tok, where)

    m = _MEM_RE.fullmatch(mem_tok.replace(" ", ""))
    if not m:
        raise ValueError(
            f"{where}: unsupported memory operand {mem_tok!r} (use *Rn or *+Rn[u5])"
        )
    if m.group("base") is not None:
        base_side, base_num = _parse_reg(m.group("base"), where)
        mode = 1
        offset = 0
    else:
        base_side, base_num = _parse_reg(m.group("base_off"), where)
        mode = 1 if m.group("sign") == "+" else 0
        offset = _check_unsigned(_eval_expr(m.group("disp"), symbols, where), 5, where)

    if unit is not None:
        um = re.fullmatch(r"D([12])(?:T([12]))?", unit)
        if not um:
            raise ValueError(f"{where}: invalid .D load/store unit {unit!r}")
        d_side = int(um.group(1)) - 1
        if d_side != base_side:
            raise ValueError(
                f"{where}: base register {mem_tok} mismatches .D{d_side + 1}"
            )
        if um.group(2) is not None and int(um.group(2)) - 1 != reg_side:
            raise ValueError(f"{where}: register {reg_tok} mismatches T{um.group(2)}")

    op_bits = {
        "LDHU": 0x04,
        "LDBU": 0x14,
        "STB": 0x34,
        "LDH": 0x44,
        "STH": 0x54,
        "LDW": 0x64,
        "STW": 0x74,
    }[op]
    return (
        _encode_pred(pred)
        | (reg_num << 23)
        | (base_num << 18)
        | (offset << 13)
        | (mode << 9)
        | (base_side << 7)
        | op_bits
        | (reg_side << 1)
        | pbit
    )


@dataclass
class _C674xStmt:
    lineno: int
    address: int
    kind: str  # "insn" | "word" | "pad"
    text: str
    parallel_prev: bool = False
    parallel_self: bool = False


def _parse_c674x_source(
    source_text: str,
    base_address: int,
    *,
    filename: str = "<asm>",
) -> tuple[list[_C674xStmt], dict[str, int]]:
    """Run Pass 1 over C674x `.s` source to resolve labels, directives, and addresses."""
    if base_address % 4 != 0:
        raise ValueError(
            f"{filename}: base address {base_address:#x} must be 4-byte aligned"
        )

    local_symbols: dict[str, int] = {}
    stmts: list[_C674xStmt] = []
    pc = base_address

    for lineno, raw in enumerate(source_text.splitlines(), start=1):
        where = f"{filename}:{lineno}"
        line = _strip_comment(raw)
        if not line:
            continue

        # Handle labels (may be followed by code on the same line)
        while True:
            lm = _LABEL_RE.match(line)
            if not lm:
                break
            lbl = lm.group(1)
            if lbl in local_symbols:
                raise ValueError(f"{where}: duplicate label {lbl!r}")
            if stmts and stmts[-1].parallel_self:
                raise ValueError(
                    f"{where}: cannot branch to a label inside a parallel execute packet"
                )
            local_symbols[lbl] = pc
            line = lm.group(2).strip()
            if not line:
                break
        if not line:
            continue

        # Directives
        if line.startswith("."):
            parts = line.split(None, 1)
            directive = parts[0].lower()
            arg = parts[1].strip() if len(parts) > 1 else ""
            if directive in (".text", ".global", ".globl"):
                continue
            if directive in (".align", ".word") and stmts and stmts[-1].parallel_self:
                raise ValueError(f"{where}: trailing '||' cannot precede {directive}")
            if directive == ".align":
                if not arg:
                    raise ValueError(
                        f"{where}: .align requires a power-of-2 byte alignment"
                    )
                align = int(arg, 0)
                if align < 4 or (align & (align - 1)) != 0:
                    raise ValueError(
                        f"{where}: .align {align} must be a power of 2 >= 4"
                    )
                rem = pc % align
                if rem:
                    pad_bytes = align - rem
                    for _ in range(pad_bytes // 4):
                        stmts.append(_C674xStmt(lineno, pc, "pad", "NOP"))
                        pc += 4
                continue
            if directive == ".word":
                items = _split_operands(arg)
                if not items:
                    raise ValueError(f"{where}: .word requires at least one expression")
                for item in items:
                    stmts.append(_C674xStmt(lineno, pc, "word", item))
                    pc += 4
                continue
            raise ValueError(f"{where}: unsupported directive {directive!r}")

        parallel_prev = False
        if line.startswith("||"):
            parallel_prev = True
            line = line[2:].strip()
            if not line:
                raise ValueError(f"{where}: stray '||' without instruction")
            if not stmts or stmts[-1].kind != "insn":
                raise ValueError(f"{where}: leading '||' has no preceding instruction")
            if any(addr == pc for addr in local_symbols.values()):
                raise ValueError(
                    f"{where}: cannot branch to a label inside a parallel execute packet"
                )
            stmts[-1].parallel_self = True

        parallel_self = False
        if line.endswith("||"):
            parallel_self = True
            line = line[:-2].strip()
            if not line:
                raise ValueError(f"{where}: stray trailing '||' without instruction")

        stmts.append(_C674xStmt(lineno, pc, "insn", line, parallel_prev, parallel_self))
        pc += 4

    return stmts, local_symbols


def assemble_c674x(
    source_text: str,
    base_address: int,
    *,
    symbols: Mapping[str, int] | None = None,
    filename: str = "<asm>",
) -> AssembledObject:
    """Assemble C674x `.s` source into uncompressed 32-bit LE words at `base_address`."""
    stmts, local_symbols = _parse_c674x_source(
        source_text, base_address, filename=filename
    )

    all_symbols: dict[str, int] = dict(symbols or {})
    for name, addr in local_symbols.items():
        if name in all_symbols and all_symbols[name] != addr:
            raise ValueError(
                f"{filename}: label {name!r} collides with external symbol {all_symbols[name]:#x}"
            )
        all_symbols[name] = addr

    # Pass 2: encode every statement
    out = bytearray()
    assembled: list[AssembledInsn] = []

    for stmt in stmts:
        where = f"{filename}:{stmt.lineno}"
        if stmt.kind == "pad":
            word = 0x00000000
            out.extend(struct.pack("<I", word))
            assembled.append(AssembledInsn(stmt.address, word, stmt.lineno, "NOP"))
            continue
        if stmt.kind == "word":
            val = _eval_expr(stmt.text, all_symbols, where) & 0xFFFFFFFF
            out.extend(struct.pack("<I", val))
            assembled.append(
                AssembledInsn(stmt.address, val, stmt.lineno, ".word", is_data=True)
            )
            continue

        text = stmt.text
        pred: tuple[int, int] | None = None
        pm = _PRED_RE.match(text)
        if pm:
            pred_key = pm.group(1).upper()
            if pred_key not in _PREDICATES:
                raise ValueError(f"{where}: invalid predicate [{pm.group(1)}]")
            pred = _PREDICATES[pred_key]
            text = pm.group(2).strip()

        parts = text.split(None, 1)
        if not parts:
            raise ValueError(f"{where}: missing instruction mnemonic")
        op, unit = _parse_unit(parts[0])
        operands = _split_operands(parts[1]) if len(parts) > 1 else []
        pbit = 1 if stmt.parallel_self else 0

        branch_target: int | None = None
        branch_kind: str | None = None
        nop_cycles = 1

        if op == "NOP":
            if pred is not None or unit is not None:
                raise ValueError(
                    f"{where}: NOP cannot take a predicate or functional unit"
                )
            if not operands:
                count = 1
            elif len(operands) == 1:
                count = _eval_expr(operands[0], all_symbols, where)
            else:
                raise ValueError(f"{where}: NOP expects 0 or 1 operand")
            if not 1 <= count <= 9:
                raise ValueError(f"{where}: NOP count {count} must be in 1..9")
            if count > 1 and pbit:
                raise ValueError(
                    f"{where}: multi-cycle NOP {count} cannot set parallel bit"
                )
            word = ((count - 1) << 13) | pbit
            nop_cycles = count

        elif op == "IDLE":
            if pred is not None or unit is not None or operands or pbit:
                raise ValueError(
                    f"{where}: IDLE takes no predicate, unit, operands, or parallel bit"
                )
            word = 0x0001E000

        elif op in ("MVK", "MVKL"):
            if len(operands) != 2:
                raise ValueError(f"{where}: {op} expects 2 operands")
            val = _eval_expr(operands[0], all_symbols, where)
            dst_side, dst = _parse_reg(operands[1], where)
            if unit is None or unit in ("S1", "S2"):
                u_side = dst_side if unit is None else (0 if unit == "S1" else 1)
                if u_side != dst_side:
                    raise ValueError(f"{where}: {operands[1]} mismatches .{unit}")
                if op == "MVK" and not (-32768 <= val <= 65535):
                    raise ValueError(
                        f"{where}: MVK.S immediate {val} out of 16-bit range"
                    )
                cst16 = val & 0xFFFF
                word = (
                    _encode_pred(pred)
                    | (dst << 23)
                    | (cst16 << 7)
                    | 0x28
                    | (u_side << 1)
                    | pbit
                )
            elif op == "MVK" and unit in ("L1", "L2"):
                u_side = 0 if unit == "L1" else 1
                if u_side != dst_side:
                    raise ValueError(f"{where}: {operands[1]} mismatches .{unit}")
                scst5 = _check_signed(val, 5, where)
                word = (
                    _encode_pred(pred)
                    | (dst << 23)
                    | (scst5 << 18)
                    | 0xA358
                    | (u_side << 1)
                    | pbit
                )
            elif op == "MVK" and unit in ("D1", "D2"):
                u_side = 0 if unit == "D1" else 1
                if u_side != dst_side:
                    raise ValueError(f"{where}: {operands[1]} mismatches .{unit}")
                scst5 = _check_signed(val, 5, where)
                word = (
                    _encode_pred(pred)
                    | (dst << 23)
                    | (scst5 << 13)
                    | 0x0040
                    | (u_side << 1)
                    | pbit
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for {op}")

        elif op == "MVKH":
            if len(operands) != 2:
                raise ValueError(f"{where}: MVKH expects 2 operands")
            val = _eval_expr(operands[0], all_symbols, where)
            dst_side, dst = _parse_reg(operands[1], where)
            if unit is not None:
                if unit not in ("S1", "S2"):
                    raise ValueError(f"{where}: MVKH requires .S1 or .S2, got .{unit}")
                u_side = 0 if unit == "S1" else 1
                if u_side != dst_side:
                    raise ValueError(f"{where}: {operands[1]} mismatches .{unit}")
            else:
                u_side = dst_side
            hi16 = (val >> 16) & 0xFFFF
            word = (
                _encode_pred(pred)
                | (dst << 23)
                | (hi16 << 7)
                | 0x68
                | (u_side << 1)
                | pbit
            )

        elif op in ("LDHU", "LDH", "LDW", "LDBU", "STW", "STH", "STB"):
            word = _encode_mem(op, operands, unit, pred, pbit, all_symbols, where)

        elif op == "AND":
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x7B, 0x7A, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x1F, 0x1E, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d(
                    "AND", operands, unit, pred, pbit, all_symbols, where
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for AND")

        elif op == "SHL":
            word = _encode_shift_s(
                0x0CE0, 0x0CA0, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "SHR":
            word = _encode_shift_s(
                0x0DE0, 0x0DA0, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "SHRU":
            word = _encode_shift_s(
                0x09E0, 0x09A0, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "OR":
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x7F, 0x7E, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x1B, 0x1A, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d(
                    "OR", operands, unit, pred, pbit, all_symbols, where
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for OR")

        elif op == "ADD":
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x03, 0x02, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x07, 0x06, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d(
                    "ADD", operands, unit, pred, pbit, all_symbols, where
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for ADD")

        elif op == "SUB":
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x07, 0x06, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x17, 0x16, operands, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d(
                    "SUB", operands, unit, pred, pbit, all_symbols, where
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for SUB")

        elif op == "CMPEQ":
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: CMPEQ requires .L1 or .L2, got .{unit}")
            word = _encode_alu_l(
                0x53, 0x52, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "CMPGT":
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: CMPGT requires .L1 or .L2, got .{unit}")
            word = _encode_alu_l(
                0x47, 0x46, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "CMPGTU":
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: CMPGTU requires .L1 or .L2, got .{unit}")
            word = _encode_alu_l(
                0x4F,
                0x4E,
                operands,
                unit,
                pred,
                pbit,
                all_symbols,
                where,
                unsigned_imm=True,
            )

        elif op == "CMPLT":
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: CMPLT requires .L1 or .L2, got .{unit}")
            word = _encode_alu_l(
                0x57, 0x56, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "CMPLTU":
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: CMPLTU requires .L1 or .L2, got .{unit}")
            word = _encode_alu_l(
                0x5F,
                0x5E,
                operands,
                unit,
                pred,
                pbit,
                all_symbols,
                where,
                unsigned_imm=True,
            )

        elif op == "MV":
            if len(operands) != 2 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: MV expects 2 register operands")
            mv_ops = ["0", operands[0], operands[1]]
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x7F, 0x7E, mv_ops, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x1B, 0x1A, mv_ops, unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d("OR", mv_ops, unit, pred, pbit, all_symbols, where)
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for MV")

        elif op in ("ADDSP", "SUBSP"):
            if len(operands) != 3 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: {op} expects 3 register operands")
            if unit is not None and not unit.startswith("L"):
                raise ValueError(f"{where}: {op} requires .L1/.L2, got .{unit}")
            op_reg = 0x10 if op == "ADDSP" else 0x11
            word = _encode_alu_l(
                op_reg, op_reg, operands, unit, pred, pbit, all_symbols, where
            )

        elif op in ("RCPSP", "RSQRSP"):
            if len(operands) != 2 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: {op} expects 2 register operands")
            s2_side, s2 = _parse_reg(operands[0], where)
            dst_side, dst = _parse_reg(operands[1], where)
            if unit is not None:
                if unit not in ("S1", "S2", "S1X", "S2X"):
                    raise ValueError(f"{where}: {op} requires .S1/.S2, got .{unit}")
                u_side = 0 if unit.startswith("S1") else 1
                if u_side != dst_side:
                    raise ValueError(
                        f"{where}: destination {operands[1]} mismatches .{unit}"
                    )
            else:
                u_side = dst_side
            xbit = 1 if s2_side != u_side else 0
            if unit is not None and unit.endswith("X") and xbit == 0:
                raise ValueError(
                    f"{where}: .{unit} specified but src2 is on the same side"
                )
            base = 0x0F60 if op == "RCPSP" else 0x0FA0
            word = (
                _encode_pred(pred)
                | (dst << 23)
                | (s2 << 18)
                | (xbit << 12)
                | base
                | (u_side << 1)
                | pbit
            )

        elif op == "INTSP":
            if len(operands) != 2 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: INTSP expects 2 register operands")
            s2_side, s2 = _parse_reg(operands[0], where)
            dst_side, dst = _parse_reg(operands[1], where)
            if unit is not None:
                if unit not in ("L1", "L2", "L1X", "L2X"):
                    raise ValueError(f"{where}: INTSP requires .L1/.L2, got .{unit}")
                u_side = 0 if unit.startswith("L1") else 1
                if u_side != dst_side:
                    raise ValueError(
                        f"{where}: destination {operands[1]} mismatches .{unit}"
                    )
            else:
                u_side = dst_side
            xbit = 1 if s2_side != u_side else 0
            if unit is not None and unit.endswith("X") and xbit == 0:
                raise ValueError(
                    f"{where}: .{unit} specified but src2 is on the same side"
                )
            word = (
                _encode_pred(pred)
                | (dst << 23)
                | (s2 << 18)
                | (xbit << 12)
                | 0x0958
                | (u_side << 1)
                | pbit
            )

        elif op == "MPYSP":
            if len(operands) != 3 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: MPYSP expects 3 register operands")
            s1_side, s1 = _parse_reg(operands[0], where)
            s2_side, s2 = _parse_reg(operands[1], where)
            dst_side, dst = _parse_reg(operands[2], where)
            if unit is not None:
                if unit not in ("M1", "M2", "M1X", "M2X"):
                    raise ValueError(f"{where}: MPYSP requires .M1/.M2, got .{unit}")
                u_side = 0 if unit.startswith("M1") else 1
                if u_side != dst_side:
                    raise ValueError(
                        f"{where}: destination {operands[2]} mismatches .{unit}"
                    )
            else:
                u_side = dst_side
            if s1_side != u_side:
                raise ValueError(f"{where}: src1 {operands[0]} must be on .M unit side")
            xbit = 1 if s2_side != u_side else 0
            if unit is not None and unit.endswith("X") and xbit == 0:
                raise ValueError(
                    f"{where}: .{unit} specified but src2 is on the same side"
                )
            word = (
                _encode_pred(pred)
                | (dst << 23)
                | (s2 << 18)
                | (s1 << 13)
                | (xbit << 12)
                | 0x0E00
                | (u_side << 1)
                | pbit
            )

        elif op in ("CMPGTSP", "CMPLTSP"):
            if len(operands) != 3 or not all(_is_reg(tok) for tok in operands):
                raise ValueError(f"{where}: {op} expects 3 register operands")
            if unit is None:
                dst_side, _ = _parse_reg(operands[2], where)
                unit = "S1" if dst_side == 0 else "S2"
            elif not unit.startswith("S"):
                raise ValueError(f"{where}: {op} requires .S1 or .S2, got .{unit}")
            op_reg = 0x39 if op == "CMPGTSP" else 0x3A
            word = _encode_alu_s(
                op_reg, op_reg, operands, unit, pred, pbit, all_symbols, where
            )

        elif op == "ZERO":
            if len(operands) != 1:
                raise ValueError(f"{where}: ZERO expects 1 register operand")
            reg = operands[0]
            if unit is None or unit.startswith("L"):
                word = _encode_alu_l(
                    0x07, 0x06, [reg, reg, reg], unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("S"):
                word = _encode_alu_s(
                    0x17, 0x16, [reg, reg, reg], unit, pred, pbit, all_symbols, where
                )
            elif unit.startswith("D"):
                word = _encode_alu_d(
                    "SUB", [reg, reg, reg], unit, pred, pbit, all_symbols, where
                )
            else:
                raise ValueError(f"{where}: unsupported unit .{unit} for ZERO")

        elif op == "CALLP":
            if pred is not None:
                raise ValueError(f"{where}: CALLP is unconditional only")
            if len(operands) == 1:
                target_expr = operands[0]
                u_side = 0 if unit == "S1" else 1
            elif len(operands) == 2:
                target_expr = operands[0]
                ret_side, ret_num = _parse_reg(operands[1], where)
                if ret_num != 3:
                    raise ValueError(
                        f"{where}: CALLP return register must be A3 or B3, got {operands[1]!r}"
                    )
                u_side = ret_side
                if unit is not None and unit != ("S1" if u_side == 0 else "S2"):
                    raise ValueError(
                        f"{where}: CALLP.{unit} mismatches return register {operands[1]}"
                    )
            else:
                raise ValueError(f"{where}: CALLP expects target [, A3|B3]")
            if unit is not None and unit not in ("S1", "S2"):
                raise ValueError(f"{where}: CALLP requires .S1 or .S2, got .{unit}")
            target = _eval_expr(target_expr, all_symbols, where)
            disp = _branch_disp(stmt.address, target, 21, where)
            word = 0x10000000 | (disp << 7) | 0x10 | (u_side << 1) | pbit
            branch_target = target
            branch_kind = "callp"

        elif op == "B":
            if len(operands) != 1:
                raise ValueError(f"{where}: B expects 1 operand (target or register)")
            if _is_reg(operands[0]):
                if unit is not None and unit not in ("S2", "S2X"):
                    raise ValueError(f"{where}: register B requires .S2, got .{unit}")
                r_side, r_num = _parse_reg(operands[0], where)
                xbit = 1 if r_side == 0 else 0
                word = _encode_pred(pred) | (r_num << 18) | (xbit << 12) | 0x0362 | pbit
                branch_kind = "b_reg"
            else:
                if unit is not None and unit not in ("S1", "S2"):
                    raise ValueError(f"{where}: B requires .S1 or .S2, got .{unit}")
                u_side = 1 if unit == "S2" else 0
                target = _eval_expr(operands[0], all_symbols, where)
                disp = _branch_disp(stmt.address, target, 21, where)
                word = _encode_pred(pred) | (disp << 7) | 0x10 | (u_side << 1) | pbit
                branch_target = target
                branch_kind = "b"

        elif op == "BNOP":
            if len(operands) != 2:
                raise ValueError(f"{where}: BNOP expects target/reg, count")
            count = _eval_expr(operands[1], all_symbols, where)
            if not 0 <= count <= 5:
                raise ValueError(f"{where}: BNOP count {count} must be in 0..5")
            if _is_reg(operands[0]):
                if unit is not None and unit not in ("S2", "S2X"):
                    raise ValueError(
                        f"{where}: register BNOP requires .S2, got .{unit}"
                    )
                r_side, r_num = _parse_reg(operands[0], where)
                xbit = 1 if r_side == 0 else 0
                word = (
                    _encode_pred(pred)
                    | (1 << 23)
                    | (r_num << 18)
                    | (count << 13)
                    | (xbit << 12)
                    | 0x0362
                    | pbit
                )
                branch_kind = "bnop_reg"
            else:
                if unit is not None and unit not in ("S1", "S2"):
                    raise ValueError(f"{where}: BNOP requires .S1 or .S2, got .{unit}")
                u_side = 1 if unit == "S2" else 0
                target = _eval_expr(operands[0], all_symbols, where)
                disp = _branch_disp(stmt.address, target, 12, where)
                word = (
                    _encode_pred(pred)
                    | (disp << 16)
                    | (count << 13)
                    | 0x0120
                    | (u_side << 1)
                    | pbit
                )
                branch_target = target
                branch_kind = "bnop"
            nop_cycles = 1 + count

        else:
            raise ValueError(f"{where}: unsupported C674x instruction {op!r}")

        out.extend(struct.pack("<I", word))
        assembled.append(
            AssembledInsn(
                address=stmt.address,
                word=word,
                lineno=stmt.lineno,
                mnemonic=op,
                is_data=False,
                branch_target=branch_target,
                branch_kind=branch_kind,
                nop_cycles=nop_cycles,
                parallel=stmt.parallel_self,
            )
        )

    return AssembledObject(
        base_address=base_address,
        data=bytes(out),
        symbols=local_symbols,
        instructions=tuple(assembled),
    )


def parse_dsp_dat(data: bytes) -> DspBootTable:
    """Parse and validate a Yaesu FT-891 TI C674x `.dat` boot table."""
    if len(data) < DAT_HEADER_SIZE + 4:
        raise ValueError("DSP .dat boot table is truncated")
    file_length, checksum, entry_point = struct.unpack_from("<III", data, 0)
    if file_length != len(data):
        raise ValueError(
            f"DSP .dat header length {file_length} does not match file size {len(data)}"
        )
    actual_checksum = sum(data[8:]) & 0xFFFFFFFF
    if actual_checksum != checksum:
        raise ValueError(
            f"DSP .dat checksum mismatch: header {checksum:#010x}, computed {actual_checksum:#010x}"
        )

    offset = DAT_HEADER_SIZE
    sections: list[BootSection] = []
    occupied: list[tuple[int, int]] = []
    terminated = False
    while offset + 4 <= len(data):
        (size,) = struct.unpack_from("<I", data, offset)
        if size == 0:
            if offset + 4 != len(data):
                raise ValueError(
                    f"DSP .dat has {len(data) - offset - 4} trailing bytes after terminator"
                )
            terminated = True
            break
        if offset + 8 > len(data):
            raise ValueError(f"DSP .dat truncated section header at offset {offset:#x}")
        (address,) = struct.unpack_from("<I", data, offset + 4)
        payload_start = offset + 8
        payload_end = payload_start + size
        if payload_end > len(data):
            raise ValueError(
                f"DSP .dat section {len(sections)} extends past end of file"
            )
        if address < L2_RAM_BASE or address + size > L2_RAM_END:
            raise ValueError(
                f"DSP .dat section {len(sections)} [{address:#x}, {address + size:#x}) "
                "lies outside C674x L2 RAM"
            )
        if address % 4 != 0 or size % 4 != 0:
            raise ValueError(
                f"DSP .dat section {len(sections)} at {address:#x} (size {size}) is not 4-byte aligned"
            )
        for prev_start, prev_end in occupied:
            if address < prev_end and prev_start < address + size:
                raise ValueError(
                    f"DSP .dat section {len(sections)} overlaps [{prev_start:#x}, {prev_end:#x})"
                )
        occupied.append((address, address + size))
        sections.append(
            BootSection(
                index=len(sections),
                file_offset=payload_start,
                address=address,
                size=size,
                data=bytes(data[payload_start:payload_end]),
            )
        )
        offset = payload_end

    if not terminated:
        raise ValueError("DSP .dat missing 0x00000000 terminator")
    if not sections:
        raise ValueError("DSP .dat contains no sections")
    if not any(s.address <= entry_point < s.end for s in sections):
        raise ValueError(
            f"DSP .dat entry point {entry_point:#x} does not fall inside any loaded section"
        )
    return DspBootTable(file_length, checksum, entry_point, tuple(sections))


def serialize_dsp_dat(
    entry_point: int,
    sections: Sequence[tuple[int, bytes]],
) -> bytes:
    """Serialize L2 boot sections into a valid `.dat` with fresh length+checksum header."""
    body = bytearray()
    body.extend(struct.pack("<I", entry_point))
    for address, payload in sections:
        if not payload:
            raise ValueError(f"DSP .dat section at {address:#x} is empty")
        if address % 4 != 0 or len(payload) % 4 != 0:
            raise ValueError(
                f"DSP .dat section at {address:#x} (len {len(payload)}) must be 4-byte aligned"
            )
        body.extend(struct.pack("<II", len(payload), address))
        body.extend(payload)
    body.extend(struct.pack("<I", 0))
    file_length = 8 + len(body)
    checksum = sum(body) & 0xFFFFFFFF
    out = struct.pack("<II", file_length, checksum) + bytes(body)
    parse_dsp_dat(out)
    return out


def decode_dsp_l2_image(dat_bytes: bytes) -> tuple[DspBootTable, bytes]:
    """Expand a validated DSP `.dat` into a flat 256 KiB C674x L2 RAM image."""
    table = parse_dsp_dat(dat_bytes)
    image = bytearray(L2_RAM_SIZE)
    for sec in table.sections:
        rel = sec.address - L2_RAM_BASE
        image[rel : rel + sec.size] = sec.data
    return table, bytes(image)


def _parse_hex_addr(raw: Any, where: str) -> int:
    if isinstance(raw, int) and type(raw) is int:
        return raw
    if isinstance(raw, str):
        return int(raw, 0)
    raise ValueError(f"{where}: invalid address {raw!r}")


def _extract_dsp_target(patch_doc: Mapping[str, Any], name: str) -> Mapping[str, Any]:
    if "targets" in patch_doc and isinstance(patch_doc["targets"], Mapping):
        if "dsp" not in patch_doc["targets"]:
            raise ValueError(f"{name}: patch has no 'dsp' target")
        return patch_doc["targets"]["dsp"]
    return patch_doc


def _verify_stock_dat_fingerprint(
    stock_dat: bytes, target: Mapping[str, Any], name: str
) -> None:
    base_size = target.get("base_size")
    base_sha = target.get("base_sha256")
    if base_size is not None and len(stock_dat) != base_size:
        raise ValueError(
            f"{name}: stock DSP .dat size mismatch (got {len(stock_dat)}, expected {base_size})"
        )
    if base_sha is not None:
        actual = hashlib.sha256(stock_dat).hexdigest()
        if actual != base_sha:
            raise ValueError(
                f"{name}: stock DSP .dat SHA-256 mismatch (got {actual[:12]}..., expected {base_sha[:12]}...)"
            )


def lift_legacy_dat_patch(
    stock_dat: bytes,
    patch_doc: Mapping[str, Any],
    *,
    name: str = "<legacy-dat>",
) -> NormalizedDspPatch:
    """Lift a legacy `"format": "dat"` patch (e.g. ft891_scope) into L2 space."""
    target = _extract_dsp_target(patch_doc, name)
    if target.get("format") != "dat":
        raise ValueError(f"{name}: expected format 'dat', got {target.get('format')!r}")
    _verify_stock_dat_fingerprint(stock_dat, target, name)

    stock_table = parse_dsp_dat(stock_dat)
    result_size = target.get("result_size") or len(stock_dat)
    if not isinstance(result_size, int) or result_size < len(stock_dat):
        raise ValueError(f"{name}: invalid result_size {result_size!r}")

    buf = bytearray(stock_dat)
    if result_size > len(buf):
        buf.extend(b"\x00" * (result_size - len(buf)))

    for row in target.get("regions", []):
        off = _parse_hex_addr(row["offset"], f"{name}.region.offset")
        data = bytes.fromhex(row["hex"])
        end = off + len(data)
        if off < 0 or end > len(buf):
            raise ValueError(f"{name}: legacy region {off:#x}..{end:#x} out of bounds")
        expect_hex = row.get("expect")
        if expect_hex is not None:
            expect = bytes.fromhex(expect_hex)
            if off + len(expect) > len(stock_dat):
                raise ValueError(
                    f"{name}: legacy expect at {off:#x} exceeds stock length"
                )
            actual = stock_dat[off : off + len(expect)]
            if actual != expect:
                raise ValueError(
                    f"{name}: legacy expect mismatch at {off:#x}: "
                    f"expected {expect.hex()}, stock has {actual.hex()}"
                )
        buf[off:end] = data

    patched_bytes = bytes(buf)
    expected_result_sha = target.get("result_sha256")
    if expected_result_sha:
        actual_sha = hashlib.sha256(patched_bytes).hexdigest()
        if actual_sha != expected_result_sha:
            raise ValueError(
                f"{name}: lifted legacy .dat result_sha256 mismatch "
                f"(got {actual_sha[:12]}..., expected {expected_result_sha[:12]}...)"
            )

    patched_table = parse_dsp_dat(patched_bytes)
    if patched_table.entry_point != stock_table.entry_point:
        raise ValueError(
            f"{name}: legacy DSP patch changes entry point "
            f"({stock_table.entry_point:#x} -> {patched_table.entry_point:#x})"
        )

    stock_by_addr = {s.address: s for s in stock_table.sections}
    in_place_edits: list[DspInPlaceEdit] = []
    new_sections: list[DspNewSection] = []

    for sec in patched_table.sections:
        orig = stock_by_addr.get(sec.address)
        if orig is not None:
            if orig.size != sec.size:
                raise ValueError(
                    f"{name}: legacy DSP patch resized stock section at {sec.address:#x}"
                )
            # Extract minimal contiguous byte diffs within this stock section
            i = 0
            while i < sec.size:
                if sec.data[i] != orig.data[i]:
                    start = i
                    while i < sec.size and sec.data[i] != orig.data[i]:
                        i += 1
                    in_place_edits.append(
                        DspInPlaceEdit(
                            address=sec.address + start,
                            data=sec.data[start:i],
                            expect=orig.data[start:i],
                        )
                    )
                else:
                    i += 1
        else:
            new_sections.append(DspNewSection(address=sec.address, data=sec.data))

    return NormalizedDspPatch(
        name=name,
        in_place_edits=tuple(in_place_edits),
        new_sections=tuple(new_sections),
    )


def normalize_dsp_patch(
    stock_dat: bytes,
    patch: Mapping[str, Any] | NormalizedDspPatch,
    *,
    name: str | None = None,
) -> NormalizedDspPatch:
    """Normalize either a legacy `"dat"` or clean-room `"dat-l2"` patch into L2 space."""
    if isinstance(patch, NormalizedDspPatch):
        return patch
    label = name or str(patch.get("id") or patch.get("name") or "<dsp-patch>")
    target = _extract_dsp_target(patch, label)
    fmt = target.get("format")
    if fmt == "dat":
        return lift_legacy_dat_patch(stock_dat, target, name=label)
    if fmt != "dat-l2":
        raise ValueError(
            f"{label}: unsupported DSP target format {fmt!r} (expected 'dat' or 'dat-l2')"
        )
    _verify_stock_dat_fingerprint(stock_dat, target, label)

    edits: list[DspInPlaceEdit] = []
    for row in target.get("regions", []):
        addr = _parse_hex_addr(
            row.get("offset", row.get("address")), f"{label}.regions.offset"
        )
        data = bytes.fromhex(row["hex"])
        if not data:
            raise ValueError(f"{label}: empty region at {addr:#x}")
        expect_hex = row.get("expect")
        expect = bytes.fromhex(expect_hex) if expect_hex is not None else None
        if expect is not None and len(expect) != len(data):
            raise ValueError(f"{label}: expect length mismatch at {addr:#x}")
        edits.append(DspInPlaceEdit(address=addr, data=data, expect=expect))

    sections: list[DspNewSection] = []
    for row in target.get("sections", []):
        addr = _parse_hex_addr(row["address"], f"{label}.sections.address")
        data = bytes.fromhex(row["hex"])
        if not data:
            raise ValueError(f"{label}: empty section at {addr:#x}")
        sections.append(DspNewSection(address=addr, data=data))

    return NormalizedDspPatch(
        name=label,
        in_place_edits=tuple(edits),
        new_sections=tuple(sections),
    )


def compose_dsp_dat(
    stock_dat: bytes,
    patches: Sequence[Mapping[str, Any] | NormalizedDspPatch],
    *,
    max_bytes: int = DSP_TWO_SECTOR_CEILING,
) -> bytes:
    """Compose zero or more DSP patches onto pristine stock `.dat` in L2 space."""
    stock_table = parse_dsp_dat(stock_dat)
    section_bufs: list[tuple[int, bytearray]] = [
        (sec.address, bytearray(sec.data)) for sec in stock_table.sections
    ]
    stock_spans = [(sec.address, sec.end) for sec in stock_table.sections]
    written_l2: dict[int, str] = {}
    added_sections: list[tuple[int, bytes, str]] = []

    for patch in patches:
        norm = normalize_dsp_patch(stock_dat, patch)

        for edit in norm.in_place_edits:
            start = edit.address
            end = start + len(edit.data)
            if start < L2_RAM_BASE or end > L2_RAM_END:
                raise ValueError(
                    f"{norm.name}: in-place edit [{start:#x}, {end:#x}) outside L2 RAM"
                )
            if start < DSP_L2_RESERVED_LOW_END:
                raise ValueError(
                    f"{norm.name}: in-place edit [{start:#x}, {end:#x}) overlaps reserved low L2 "
                    f"[{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
                )
            # Find containing stock section
            target_sec = None
            for sec_addr, sec_buf in section_bufs:
                if sec_addr <= start and end <= sec_addr + len(sec_buf):
                    target_sec = (sec_addr, sec_buf)
                    break
            if target_sec is None:
                raise ValueError(
                    f"{norm.name}: in-place edit [{start:#x}, {end:#x}) does not fall inside a stock DSP section"
                )
            for addr in range(start, end):
                if addr in written_l2:
                    raise ValueError(
                        f"{norm.name}: L2 byte collision at {addr:#x} with {written_l2[addr]}"
                    )
            sec_addr, sec_buf = target_sec
            rel = start - sec_addr
            original = bytes(sec_buf[rel : rel + len(edit.data)])
            if edit.expect is not None and original != edit.expect:
                raise ValueError(
                    f"{norm.name}: stock expect mismatch at {start:#x}: "
                    f"expected {edit.expect.hex()}, stock has {original.hex()}"
                )
            sec_buf[rel : rel + len(edit.data)] = edit.data
            for addr in range(start, end):
                written_l2[addr] = norm.name

        for sec in norm.new_sections:
            start = sec.address
            end = start + len(sec.data)
            if start % 4 != 0 or len(sec.data) % 4 != 0:
                raise ValueError(
                    f"{norm.name}: new section at {start:#x} (len {len(sec.data)}) must be 4-byte aligned"
                )
            if start < L2_RAM_BASE or end > L2_RAM_END:
                raise ValueError(
                    f"{norm.name}: new section [{start:#x}, {end:#x}) outside L2 RAM"
                )
            if start < DSP_L2_RESERVED_LOW_END:
                raise ValueError(
                    f"{norm.name}: new section [{start:#x}, {end:#x}) overlaps reserved low L2 "
                    f"[{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
                )
            for s_lo, s_hi in stock_spans:
                if start < s_hi and s_lo < end:
                    raise ValueError(
                        f"{norm.name}: new section [{start:#x}, {end:#x}) overlaps stock section [{s_lo:#x}, {s_hi:#x})"
                    )
            for a_addr, a_data, a_owner in added_sections:
                a_end = a_addr + len(a_data)
                if start < a_end and a_addr < end:
                    raise ValueError(
                        f"{norm.name}: new section [{start:#x}, {end:#x}) overlaps [{a_addr:#x}, {a_end:#x}) ({a_owner})"
                    )
            added_sections.append((start, sec.data, norm.name))

    all_sections: list[tuple[int, bytes]] = [
        (addr, bytes(buf)) for addr, buf in section_bufs
    ] + [(addr, data) for addr, data, _ in added_sections]

    out = serialize_dsp_dat(stock_table.entry_point, all_sections)
    if len(out) > max_bytes:
        raise ValueError(
            f"composed DSP .dat is {len(out)} bytes, exceeding {max_bytes}-byte "
            f"(2-sector NOR) ceiling"
        )
    return out


def find_emifa_references(
    assembled: AssembledObject,
    *,
    allow_dvs_nor_reads: bool = False,
) -> list[tuple[int, int]]:
    """Detect any MVKL+MVKH pair constructing a forbidden EMIFA CS2 NOR flash address.

    When `allow_dvs_nor_reads` is False (default), the entire EMIFA CS2 range
    `[0x60000000, 0x60400000)` is rejected. When True, the SBL region
    `[0x60000000, 0x60180000)` remains unconditionally forbidden while read-only
    references into DVS NOR `[0x60180000, 0x60400000)` are permitted (all EMIFA
    stores and indirect branches remain rejected by `_audit_dsp_cfg`).
    """
    hits: list[tuple[int, int]] = []
    limit = EMIFA_DVS_NOR_START if allow_dvs_nor_reads else EMIFA_CS2_END
    lows: dict[tuple[int, int], tuple[int, int]] = {}  # (side, reg) -> (addr, low16)
    for insn in assembled.instructions:
        if insn.is_data:
            continue
        w = insn.word
        op6_2 = (w >> 2) & 0x1F
        side = (w >> 1) & 1
        dst = (w >> 23) & 0x1F
        if op6_2 == 0x0A:  # MVK / MVKL .S
            lows[(side, dst)] = (insn.address, (w >> 7) & 0xFFFF)
        elif op6_2 == 0x1A:  # MVKH .S
            hi16 = (w >> 7) & 0xFFFF
            lo16 = lows.get((side, dst), (insn.address, 0))[1]
            full = (hi16 << 16) | lo16
            if EMIFA_CS2_START <= full < limit:
                hits.append((insn.address, full))
    return hits


def find_dvs_nor_writer_calls(assembled: AssembledObject) -> list[tuple[int, int]]:
    """Detect direct branches/calls or MVKL+MVKH references targeting DVS NOR writers."""
    hits: list[tuple[int, int]] = []
    lows: dict[tuple[int, int], int] = {}
    for insn in assembled.instructions:
        if insn.is_data:
            continue
        if insn.branch_target is not None and insn.branch_target in DSP_DVS_NOR_WRITERS:
            hits.append((insn.address, insn.branch_target))
        w = insn.word
        op6_2 = (w >> 2) & 0x1F
        side = (w >> 1) & 1
        dst = (w >> 23) & 0x1F
        if op6_2 == 0x0A:  # MVK / MVKL .S
            lows[(side, dst)] = (w >> 7) & 0xFFFF
        elif op6_2 == 0x1A:  # MVKH .S
            hi16 = (w >> 7) & 0xFFFF
            lo16 = lows.get((side, dst), 0)
            full = (hi16 << 16) | lo16
            if full in DSP_DVS_NOR_WRITERS:
                hits.append((insn.address, full))
    return hits


def _sign_extend(value: int, bits: int) -> int:
    sign = 1 << (bits - 1)
    return (value & (sign - 1)) - (value & sign)


_PRED_CREG_TO_REG: dict[int, tuple[int, int]] = {
    1: (1, 0),  # B0
    2: (1, 1),  # B1
    3: (1, 2),  # B2
    4: (0, 1),  # A1
    5: (0, 2),  # A2
    6: (0, 0),  # A0
}

_LOAD_MNEMONICS = ("LDW", "LDHU", "LDH", "LDBU")
_FP4_MNEMONICS = ("INTSP", "MPYSP", "ADDSP", "SUBSP")


def _insn_dst_reg(insn: AssembledInsn) -> tuple[int, int] | None:
    if insn.is_data:
        return None
    w = insn.word
    side = (w >> 1) & 1
    if insn.mnemonic in (
        "MVK",
        "MVKL",
        "MVKH",
        "MV",
        "ZERO",
        "ADD",
        "SUB",
        "OR",
        "AND",
        "SHL",
        "SHR",
        "SHRU",
        "CMPEQ",
        "CMPGT",
        "CMPGTU",
        "CMPLT",
        "CMPLTU",
        "CMPGTSP",
        "CMPLTSP",
        "INTSP",
        "MPYSP",
        "ADDSP",
        "SUBSP",
        "RCPSP",
        "RSQRSP",
        "LDHU",
        "LDH",
        "LDW",
        "LDBU",
    ):
        return (side, (w >> 23) & 0x1F)
    if insn.mnemonic == "CALLP":
        return (side, 3)
    return None


def _insn_src_regs(insn: AssembledInsn) -> set[tuple[int, int]]:
    if insn.is_data:
        return set()
    w = insn.word
    side = (w >> 1) & 1
    regs: set[tuple[int, int]] = set()
    creg = (w >> 29) & 0x7
    if creg in _PRED_CREG_TO_REG:
        regs.add(_PRED_CREG_TO_REG[creg])
    op = insn.mnemonic
    if op == "MVKH":
        regs.add((side, (w >> 23) & 0x1F))
    elif op in ("STW", "STB", "STH"):
        regs.add(((w >> 7) & 1, (w >> 18) & 0x1F))
        regs.add((side, (w >> 23) & 0x1F))
    elif op in _LOAD_MNEMONICS:
        regs.add(((w >> 7) & 1, (w >> 18) & 0x1F))
    elif insn.branch_kind in ("b_reg", "bnop_reg"):
        regs.add((0 if ((w >> 12) & 1) else 1, (w >> 18) & 0x1F))
    elif op in ("INTSP", "RCPSP", "RSQRSP"):
        s2 = (w >> 18) & 0x1F
        xbit = (w >> 12) & 1
        regs.add((side ^ xbit, s2))
    elif op in ("MPYSP", "ADDSP", "SUBSP"):
        s2 = (w >> 18) & 0x1F
        s1 = (w >> 13) & 0x1F
        xbit = (w >> 12) & 1
        regs.add((side ^ xbit, s2))
        regs.add((side, s1))
    elif op in ("SHL", "SHR", "SHRU"):
        s2 = (w >> 18) & 0x1F
        s1 = (w >> 13) & 0x1F
        xbit = (w >> 12) & 1
        regs.add((side ^ xbit, s2))
        if (w & 0x0FFC) in (0x09E0, 0x0CE0, 0x0DE0):  # reg shift count
            regs.add((side, s1))
    elif op in (
        "ADD",
        "SUB",
        "OR",
        "MV",
        "AND",
        "CMPEQ",
        "CMPGT",
        "CMPGTU",
        "CMPLT",
        "CMPLTU",
        "CMPGTSP",
        "CMPLTSP",
    ):
        s2 = (w >> 18) & 0x1F
        s1 = (w >> 13) & 0x1F
        xbit = (w >> 12) & 1
        s2_side = side ^ xbit
        if (w & 0x1FFC) in (0x0940, 0x09C0):  # ADD.D / SUB.D imm
            regs.add((side, s2))
        elif (w & 0x1FFC) in (0x0840, 0x08C0):  # ADD.D / SUB.D reg
            regs.add((side, s2))
            regs.add((side, s1))
        elif (w & 0x0FFC) in (0x08B0, 0x09B0):  # OR.D / AND.D reg
            regs.add((s2_side, s2))
            regs.add((side, s1))
        elif (w & 0x0FFC) in (0x08F0, 0x09F0):  # OR.D / AND.D imm
            regs.add((s2_side, s2))
        elif (w & 0x1C) == 0x18:  # .L unit
            regs.add((s2_side, s2))
            if ((w >> 5) & 0x7F) in (
                0x03,
                0x07,
                0x47,
                0x4F,
                0x53,
                0x57,
                0x5F,
                0x7B,
                0x7F,
            ):  # reg forms
                regs.add((side, s1))
        elif (w & 0x3C) == 0x20:  # .S unit
            regs.add((s2_side, s2))
            if ((w >> 6) & 0x3F) in (0x07, 0x17, 0x1B, 0x1F, 0x39, 0x3A):  # reg forms
                regs.add((side, s1))
    return regs


def _check_load_delay_hazards(
    packets: Sequence[Sequence[AssembledInsn]],
    fallthrough_next: Sequence[int | None],
    *,
    patch_name: str,
) -> list[str]:
    """Verify C674x load (4 delay slots) and 4-cycle FP (3 delay slots) hazards."""
    errors: list[str] = []
    for p_idx, pkt in enumerate(packets):
        for load_pos, insn in enumerate(pkt):
            if insn.mnemonic in _LOAD_MNEMONICS:
                delay_slots = 4
                kind_label = "load"
            elif insn.mnemonic in _FP4_MNEMONICS:
                delay_slots = 3
                kind_label = "4-cycle FP"
            else:
                continue
            dst = _insn_dst_reg(insn)
            if dst is None:
                continue
            reg_label = f"{'A' if dst[0] == 0 else 'B'}{dst[1]}"
            # Reject another write to the same destination in the same execute packet.
            for other_pos, other in enumerate(pkt):
                if other_pos != load_pos and _insn_dst_reg(other) == dst:
                    errors.append(
                        f"{patch_name} @ {insn.address:#x}: {other.mnemonic} writes {kind_label} destination "
                        f"{reg_label} in same execute packet as {insn.mnemonic}"
                    )
            k = fallthrough_next[p_idx]
            cycles = 0
            while k is not None and cycles < delay_slots:
                slot_pkt = packets[k]
                hazard = False
                for slot in slot_pkt:
                    if slot.mnemonic in ("B", "BNOP", "CALLP", "IDLE"):
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: {slot.mnemonic} at {slot.address:#x} "
                            f"inside {insn.mnemonic}'s {delay_slots} {kind_label} delay slots"
                        )
                        hazard = True
                        break
                    if _insn_dst_reg(slot) == dst:
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: {slot.mnemonic} at {slot.address:#x} "
                            f"overwrites {kind_label} destination {reg_label} inside {insn.mnemonic}'s {delay_slots} {kind_label} delay slots"
                        )
                        hazard = True
                        break
                    if dst in _insn_src_regs(slot):
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: {slot.mnemonic} at {slot.address:#x} "
                            f"reads {kind_label} destination {reg_label} inside {insn.mnemonic}'s {delay_slots} {kind_label} delay slots"
                        )
                        hazard = True
                        break
                if hazard:
                    break
                cycles += max(s.nop_cycles for s in slot_pkt)
                k = fallthrough_next[k]
            else:
                if cycles < delay_slots:
                    errors.append(
                        f"{patch_name} @ {insn.address:#x}: {insn.mnemonic} has only {cycles}/{delay_slots} "
                        f"{kind_label} delay-slot cycles before end of cave"
                    )
    return errors


_MAX_TRACKED_REG_VALUES = 64


class _ReturnAddrSentinel:
    def __repr__(self) -> str:
        return "<RETURN_ADDR>"


class _ArgBufSentinel:
    def __repr__(self) -> str:
        return "<ARG_BUF>"


@dataclass(frozen=True)
class _AddrRange:
    """Inclusive unsigned 32-bit interval [lo, hi] for sound bounded-offset store proofs."""

    lo: int
    hi: int


_RETURN_ADDR = _ReturnAddrSentinel()
_ARG_BUF = _ArgBufSentinel()
_RegVal = int | _AddrRange | _ReturnAddrSentinel | _ArgBufSentinel
_ALLOWED_WRITABLE_ARG_REGS: dict[str, tuple[int, int]] = {
    "A4": (0, 4),
    "B4": (1, 4),
    "A6": (0, 6),
    "B6": (1, 6),
    "A8": (0, 8),
    "B8": (1, 8),
}
_MAX_ARG_BUF_STRIDE = 31


def _join_val_sets(
    a: frozenset[_RegVal] | None,
    b: frozenset[_RegVal] | None,
) -> frozenset[_RegVal] | None:
    """Lattice join of two register abstractions (`None` represents TOP / unknown)."""
    if a is None or b is None:
        return None
    merged = a | b
    if any(isinstance(v, _AddrRange) for v in merged):
        lo = min(
            v.lo if isinstance(v, _AddrRange) else v
            for v in merged
            if isinstance(v, (int, _AddrRange))
        )
        hi = max(
            v.hi if isinstance(v, _AddrRange) else v
            for v in merged
            if isinstance(v, (int, _AddrRange))
        )
        others = [v for v in merged if not isinstance(v, (int, _AddrRange))]
        merged = frozenset([*others, _AddrRange(lo, hi)])
    if len(merged) > _MAX_TRACKED_REG_VALUES:
        return None
    return merged


def _bit_cover(hi: int) -> int:
    if hi <= 0:
        return 0
    return (1 << hi.bit_length()) - 1


def _binop_sets(
    lhs: frozenset[_RegVal] | None,
    rhs: frozenset[_RegVal] | None,
    fn: Any,
    *,
    op_kind: str | None = None,
    preserve_identity_zero: bool = False,
    arg_buf_stride_rhs: bool = False,
    arg_buf_stride_lhs: bool = False,
) -> frozenset[_RegVal] | None:
    if preserve_identity_zero:
        if lhs == frozenset({0}) and rhs is not None:
            return rhs
        if rhs == frozenset({0}) and lhs is not None:
            return lhs
    if op_kind == "and":
        if lhs is None and rhs is not None and all(isinstance(b, int) for b in rhs):
            masks = [b for b in rhs if isinstance(b, int)]
            if masks and all(0 <= m <= 0xFFFF for m in masks):
                return frozenset({_AddrRange(0, max(masks))})
            return None
        if rhs is None and lhs is not None and all(isinstance(a, int) for a in lhs):
            masks = [a for a in lhs if isinstance(a, int)]
            if masks and all(0 <= m <= 0xFFFF for m in masks):
                return frozenset({_AddrRange(0, max(masks))})
            return None
    if lhs is None or rhs is None or _RETURN_ADDR in lhs or _RETURN_ADDR in rhs:
        return None
    out: set[_RegVal] = set()
    lhs_has_arg = _ARG_BUF in lhs
    rhs_has_arg = _ARG_BUF in rhs
    if lhs_has_arg and rhs_has_arg:
        return None
    if lhs_has_arg:
        if not arg_buf_stride_rhs or not all(
            isinstance(b, int) and 0 <= b <= _MAX_ARG_BUF_STRIDE for b in rhs
        ):
            return None
        out.add(_ARG_BUF)
    if rhs_has_arg:
        if not arg_buf_stride_lhs or not all(
            isinstance(a, int) and 0 <= a <= _MAX_ARG_BUF_STRIDE for a in lhs
        ):
            return None
        out.add(_ARG_BUF)
    for a in lhs:
        if a is _ARG_BUF:
            continue
        for b in rhs:
            if b is _ARG_BUF:
                continue
            if isinstance(a, int) and isinstance(b, int):
                out.add(fn(a, b) & 0xFFFFFFFF)
            elif isinstance(a, _AddrRange) and isinstance(b, int):
                if op_kind == "add":
                    lo, hi = a.lo + b, a.hi + b
                    if not (0 <= lo <= hi <= 0xFFFFFFFF):
                        return None
                    out.add(_AddrRange(lo, hi))
                elif op_kind == "or":
                    if (b & _bit_cover(a.hi)) == 0:
                        out.add(_AddrRange(b | a.lo, b | a.hi))
                    else:
                        return None
                elif op_kind == "and":
                    if 0 <= b <= 0xFFFF:
                        out.add(_AddrRange(0, min(a.hi, b)))
                    else:
                        return None
                elif op_kind == "shl":
                    if 0 <= b <= 16 and (a.hi << b) <= 0xFFFFFFFF:
                        out.add(_AddrRange(a.lo << b, a.hi << b))
                    else:
                        return None
                elif op_kind == "shru":
                    if 0 <= b <= 31:
                        out.add(_AddrRange(a.lo >> b, a.hi >> b))
                    else:
                        return None
                else:
                    return None
            elif isinstance(a, int) and isinstance(b, _AddrRange):
                if op_kind == "add":
                    lo, hi = a + b.lo, a + b.hi
                    if not (0 <= lo <= hi <= 0xFFFFFFFF):
                        return None
                    out.add(_AddrRange(lo, hi))
                elif op_kind == "or":
                    if (a & _bit_cover(b.hi)) == 0:
                        out.add(_AddrRange(a | b.lo, a | b.hi))
                    else:
                        return None
                elif op_kind == "and":
                    if 0 <= a <= 0xFFFF:
                        out.add(_AddrRange(0, min(b.hi, a)))
                    else:
                        return None
                else:
                    return None
            else:
                return None
            if len(out) > _MAX_TRACKED_REG_VALUES:
                return None
    return frozenset(out)


def _step_dvs_packet(
    packet: Sequence[AssembledInsn],
    pre_state: Mapping[tuple[int, int], frozenset[_RegVal]],
) -> tuple[
    dict[tuple[int, int], frozenset[_RegVal]],
    dict[tuple[int, int], frozenset[_RegVal]],
    list[tuple[int, int | None]],
]:
    """Evaluate one C674x execute packet against pre-packet register abstractions.

    Absent keys in `pre_state` represent TOP (unknown or saturated values).
    """
    hits: list[tuple[int, int | None]] = []
    pending_writes: dict[
        tuple[int, int], list[tuple[frozenset[_RegVal] | None, bool]]
    ] = {}
    clear_caller_saved = False

    for insn in packet:
        w = insn.word
        side = (w >> 1) & 1
        dst = (w >> 23) & 0x1F
        predicated = ((w >> 29) & 0x7) != 0
        op = insn.mnemonic

        if op in ("STW", "STB", "STH"):
            op_bits = w & 0x7C
            scale = {0x34: 1, 0x54: 2, 0x74: 4}.get(op_bits, 4)
            base_side = (w >> 7) & 1
            base_num = (w >> 18) & 0x1F
            offset = (w >> 13) & 0x1F
            mode = (w >> 9) & 0xF
            base_vals = pre_state.get((base_side, base_num))
            if base_vals is None:
                hits.append((insn.address, None))
            else:
                if _RETURN_ADDR in base_vals:
                    hits.append((insn.address, None))
                if _ARG_BUF in base_vals and mode == 0 and offset != 0:
                    hits.append((insn.address, None))
                for base_val in sorted(v for v in base_vals if isinstance(v, int)):
                    if mode in (0xA, 0xB):  # post-dec / post-inc: access at base_val
                        delta = 0
                    else:
                        delta = offset * scale if (mode & 1) else -(offset * scale)
                    eff_start = (base_val + delta) & 0xFFFFFFFF
                    eff_end = eff_start + scale
                    if (
                        eff_start < DSP_DVS_STATE_END and eff_end > DSP_DVS_STATE_START
                    ) or (eff_start < EMIFA_CS2_END and eff_end > EMIFA_CS2_START):
                        hits.append((insn.address, eff_start))
                for rng in (v for v in base_vals if isinstance(v, _AddrRange)):
                    if mode in (0xA, 0xB):
                        delta = 0
                    else:
                        delta = offset * scale if (mode & 1) else -(offset * scale)
                    eff_lo = rng.lo + delta
                    eff_hi = rng.hi + delta + scale
                    if eff_lo < 0 or eff_hi > 0x100000000:
                        hits.append((insn.address, None))
                    elif (
                        eff_lo < DSP_DVS_STATE_END and eff_hi > DSP_DVS_STATE_START
                    ) or (eff_lo < EMIFA_CS2_END and eff_hi > EMIFA_CS2_START):
                        hit_addr = (
                            max(eff_lo, EMIFA_CS2_START)
                            if (eff_lo < EMIFA_CS2_END and eff_hi > EMIFA_CS2_START)
                            else max(eff_lo, DSP_DVS_STATE_START)
                        )
                        hits.append((insn.address, hit_addr))
            continue

        if op in ("MVK", "MVKL"):
            if ((w >> 2) & 0x1F) == 0x0A:  # MVK / MVKL .S
                val = _sign_extend((w >> 7) & 0xFFFF, 16) & 0xFFFFFFFF
                new_val: frozenset[_RegVal] | None = frozenset({val})
            elif (w & 0x3FFFC) == 0xA358:  # MVK .L
                val = _sign_extend((w >> 18) & 0x1F, 5) & 0xFFFFFFFF
                new_val = frozenset({val})
            elif (w & 0x1FFC) == 0x0040:  # MVK .D
                val = _sign_extend((w >> 13) & 0x1F, 5) & 0xFFFFFFFF
                new_val = frozenset({val})
            else:
                new_val = None
            pending_writes.setdefault((side, dst), []).append((new_val, predicated))
            continue

        if op == "MVKH":
            hi16 = (w >> 7) & 0xFFFF
            cur_vals = pre_state.get((side, dst))
            if (
                cur_vals is None
                or _RETURN_ADDR in cur_vals
                or _ARG_BUF in cur_vals
                or any(isinstance(v, _AddrRange) for v in cur_vals)
            ):
                new_val = None
            else:
                new_val = frozenset(
                    (hi16 << 16) | (cur & 0xFFFF)
                    for cur in cur_vals
                    if isinstance(cur, int)
                )
            pending_writes.setdefault((side, dst), []).append((new_val, predicated))
            continue

        if op == "ZERO":
            pending_writes.setdefault((side, dst), []).append(
                (frozenset({0}), predicated)
            )
            continue

        if op in ("SHL", "SHR", "SHRU"):
            s2 = (w >> 18) & 0x1F
            s1 = (w >> 13) & 0x1F
            xbit = (w >> 12) & 1
            s2_side = side ^ xbit
            s2_vals = pre_state.get((s2_side, s2))
            if (w & 0x0FFC) == 0x0CA0:  # SHL imm
                new_val = _binop_sets(
                    s2_vals, frozenset({s1}), lambda a, b: a << b, op_kind="shl"
                )
            elif (w & 0x0FFC) == 0x0CE0:  # SHL reg
                new_val = _binop_sets(
                    s2_vals,
                    pre_state.get((side, s1)),
                    lambda a, b: 0 if (b & 63) >= 32 else (a << (b & 31)),
                    op_kind="shl",
                )
            elif (w & 0x0FFC) == 0x09A0:  # SHRU imm
                new_val = _binop_sets(
                    s2_vals, frozenset({s1}), lambda a, b: a >> b, op_kind="shru"
                )
            elif (w & 0x0FFC) == 0x09E0:  # SHRU reg
                new_val = _binop_sets(
                    s2_vals,
                    pre_state.get((side, s1)),
                    lambda a, b: 0 if (b & 63) >= 32 else (a >> (b & 31)),
                    op_kind="shru",
                )
            elif (w & 0x0FFC) == 0x0DA0:  # SHR imm
                new_val = _binop_sets(
                    s2_vals,
                    frozenset({s1}),
                    lambda a, b: _sign_extend(a, 32) >> b,
                )
            else:
                new_val = None
            pending_writes.setdefault((side, dst), []).append((new_val, predicated))
            continue

        if op in ("ADD", "SUB", "OR", "MV", "AND"):
            s2 = (w >> 18) & 0x1F
            s1 = (w >> 13) & 0x1F
            xbit = (w >> 12) & 1
            s2_side = side ^ xbit
            s1_side = side
            new_val = None

            if (w & 0x1FFC) == 0x0940:  # ADD.D s2, ucst5, dst
                new_val = _binop_sets(
                    pre_state.get((side, s2)),
                    frozenset({s1}),
                    lambda a, b: a + b,
                    op_kind="add",
                    preserve_identity_zero=True,
                    arg_buf_stride_rhs=True,
                )
            elif (w & 0x1FFC) == 0x09C0:  # SUB.D s2, ucst5, dst
                new_val = _binop_sets(
                    pre_state.get((side, s2)), frozenset({s1}), lambda a, b: a - b
                )
            elif (w & 0x1FFC) == 0x0840:  # ADD.D s2, s1, dst
                new_val = _binop_sets(
                    pre_state.get((side, s2)),
                    pre_state.get((side, s1)),
                    lambda a, b: a + b,
                    op_kind="add",
                    preserve_identity_zero=True,
                )
            elif (w & 0x1FFC) == 0x08C0:  # SUB.D s2, s1, dst
                new_val = _binop_sets(
                    pre_state.get((side, s2)),
                    pre_state.get((side, s1)),
                    lambda a, b: a - b,
                )
            elif (w & 0x0FFC) == 0x08B0:  # OR.D s1, s2, dst
                new_val = _binop_sets(
                    pre_state.get((s1_side, s1)),
                    pre_state.get((s2_side, s2)),
                    lambda a, b: a | b,
                    op_kind="or",
                    preserve_identity_zero=True,
                )
            elif (w & 0x0FFC) == 0x08F0:  # OR.D scst5, s2, dst
                imm = _sign_extend(s1, 5) & 0xFFFFFFFF
                new_val = _binop_sets(
                    frozenset({imm}),
                    pre_state.get((s2_side, s2)),
                    lambda a, b: a | b,
                    op_kind="or",
                    preserve_identity_zero=True,
                )
            elif (w & 0x0FFC) == 0x09B0:  # AND.D s1, s2, dst
                new_val = _binop_sets(
                    pre_state.get((s1_side, s1)),
                    pre_state.get((s2_side, s2)),
                    lambda a, b: a & b,
                    op_kind="and",
                )
            elif (w & 0x0FFC) == 0x09F0:  # AND.D scst5, s2, dst
                imm = _sign_extend(s1, 5) & 0xFFFFFFFF
                new_val = _binop_sets(
                    frozenset({imm}),
                    pre_state.get((s2_side, s2)),
                    lambda a, b: a & b,
                    op_kind="and",
                )
            elif (w & 0x1C) == 0x18:  # .L unit
                l_op = (w >> 5) & 0x7F
                scst5 = _sign_extend(s1, 5) & 0xFFFFFFFF
                s2_vals = pre_state.get((s2_side, s2))
                s1_vals = pre_state.get((s1_side, s1))
                if l_op == 0x03:  # ADD.L reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a + b,
                        op_kind="add",
                        preserve_identity_zero=True,
                    )
                elif l_op == 0x02:  # ADD.L imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a + b,
                        op_kind="add",
                        preserve_identity_zero=True,
                        arg_buf_stride_lhs=True,
                    )
                elif l_op == 0x07:  # SUB.L reg
                    if (s1_side, s1) == (s2_side, s2):
                        new_val = frozenset({0})
                    else:
                        new_val = _binop_sets(s1_vals, s2_vals, lambda a, b: a - b)
                elif l_op == 0x06:  # SUB.L imm
                    new_val = _binop_sets(
                        frozenset({scst5}), s2_vals, lambda a, b: a - b
                    )
                elif l_op == 0x7F:  # OR.L reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a | b,
                        op_kind="or",
                        preserve_identity_zero=True,
                    )
                elif l_op == 0x7E:  # OR.L imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a | b,
                        op_kind="or",
                        preserve_identity_zero=True,
                    )
                elif l_op == 0x7B:  # AND.L reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a & b,
                        op_kind="and",
                    )
                elif l_op == 0x7A:  # AND.L imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a & b,
                        op_kind="and",
                    )
            elif (w & 0x3C) == 0x20:  # .S unit
                s_op = (w >> 6) & 0x3F
                scst5 = _sign_extend(s1, 5) & 0xFFFFFFFF
                s2_vals = pre_state.get((s2_side, s2))
                s1_vals = pre_state.get((s1_side, s1))
                if s_op == 0x07:  # ADD.S reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a + b,
                        op_kind="add",
                        preserve_identity_zero=True,
                    )
                elif s_op == 0x06:  # ADD.S imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a + b,
                        op_kind="add",
                        preserve_identity_zero=True,
                        arg_buf_stride_lhs=True,
                    )
                elif s_op == 0x17:  # SUB.S reg
                    if (s1_side, s1) == (s2_side, s2):
                        new_val = frozenset({0})
                    else:
                        new_val = _binop_sets(s1_vals, s2_vals, lambda a, b: a - b)
                elif s_op == 0x16:  # SUB.S imm
                    new_val = _binop_sets(
                        frozenset({scst5}), s2_vals, lambda a, b: a - b
                    )
                elif s_op == 0x1B:  # OR.S reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a | b,
                        op_kind="or",
                        preserve_identity_zero=True,
                    )
                elif s_op == 0x1A:  # OR.S imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a | b,
                        op_kind="or",
                        preserve_identity_zero=True,
                    )
                elif s_op == 0x1F:  # AND.S reg
                    new_val = _binop_sets(
                        s1_vals,
                        s2_vals,
                        lambda a, b: a & b,
                        op_kind="and",
                    )
                elif s_op == 0x1E:  # AND.S imm
                    new_val = _binop_sets(
                        frozenset({scst5}),
                        s2_vals,
                        lambda a, b: a & b,
                        op_kind="and",
                    )
            pending_writes.setdefault((side, dst), []).append((new_val, predicated))
            continue

        if op in (
            "CMPEQ",
            "CMPGT",
            "CMPGTU",
            "CMPLT",
            "CMPLTU",
            "CMPGTSP",
            "CMPLTSP",
        ):
            pending_writes.setdefault((side, dst), []).append(
                (frozenset({0, 1}), predicated)
            )
            continue

        if op in (
            "LDHU",
            "LDH",
            "LDW",
            "LDBU",
            "INTSP",
            "MPYSP",
            "ADDSP",
            "SUBSP",
            "RCPSP",
            "RSQRSP",
        ):
            pending_writes.setdefault((side, dst), []).append((None, predicated))
            continue

        if op == "CALLP":
            clear_caller_saved = True
            continue

    next_state: dict[tuple[int, int], frozenset[_RegVal]] = dict(pre_state)
    for key, writes in pending_writes.items():
        all_predicated = all(pred for _, pred in writes)
        combined: frozenset[_RegVal] | None = (
            pre_state.get(key) if all_predicated else frozenset()
        )
        for vals, _ in writes:
            combined = _join_val_sets(combined, vals)
        if combined is None:
            next_state.pop(key, None)
        else:
            next_state[key] = combined

    call_entry = dict(next_state)

    if clear_caller_saved:
        for reg_side in (0, 1):
            for reg_num in range(10):
                next_state.pop((reg_side, reg_num), None)

    return next_state, call_entry, hits


def _audit_dsp_cfg(
    assembled: AssembledObject | Sequence[AssembledObject],
    *,
    entry_addrs: Sequence[int] | None = None,
    entry_seeds: Sequence[tuple[int, Sequence[tuple[int, int]]]] | None = None,
    allowed_symbols: frozenset[int] | set[int] | None = None,
    patch_name: str = "<dsp>",
) -> tuple[list[tuple[int, int | None]], list[tuple[int, int | None]], list[str]]:
    """Run sound abstract interpretation over the combined C674x cave CFG.

    Returns `(store_hits, reg_branch_hits, load_hazard_errors)`:
    - `store_hits`: `(insn_addr, target_addr)` for stores targeting `dsp_dvs_state`
      or EMIFA CS2 NOR flash, or `target_addr = None` for unprovable/dynamic bases.
    - `reg_branch_hits`: `(insn_addr, target_addr)` for register branches targeting
      `DSP_DVS_NOR_WRITERS`, EMIFA CS2 NOR flash, non-instruction cave boundaries
      (`.word` data / mid-packet / misaligned), undeclared external addresses,
      fall-through into `.word` data, or `target_addr = None` for unprovable/dynamic
      non-return indirect branches.
    - `load_hazard_errors`: 4-cycle C674x load delay-slot hazards across contiguous caves.
    """
    objs = (assembled,) if isinstance(assembled, AssembledObject) else tuple(assembled)
    packets: list[list[AssembledInsn]] = []
    cave_starts: list[int] = []
    place_ranges = [(obj.base_address, obj.end_address) for obj in objs]
    data_addrs = {
        insn.address for obj in objs for insn in obj.instructions if insn.is_data
    }

    for obj in objs:
        start_pkt = len(packets)
        insns = obj.instructions
        idx = 0
        while idx < len(insns):
            if insns[idx].is_data:
                idx += 1
                continue
            packet: list[AssembledInsn] = [insns[idx]]
            while insns[idx].parallel and idx + 1 < len(insns):
                idx += 1
                if not insns[idx].is_data:
                    packet.append(insns[idx])
            idx += 1
            packets.append(packet)
        if len(packets) > start_pkt:
            cave_starts.append(start_pkt)

    if not packets:
        return [], [], []

    addr_to_pkt = {pkt[0].address: i for i, pkt in enumerate(packets)}
    # Connect physically contiguous packets (including adjacent placed caves).
    fallthrough_next = [addr_to_pkt.get(pkt[-1].address + 4) for pkt in packets]
    load_hazard_errors = _check_load_delay_hazards(
        packets, fallthrough_next, patch_name=patch_name
    )
    labeled_pkts = sorted(
        {
            addr_to_pkt[sym_addr]
            for obj in objs
            for sym_addr in obj.symbols.values()
            if sym_addr in addr_to_pkt
        }
    )

    # `None` entry in `in_states` means unreached (bottom); a dict represents a
    # reached state where absent register keys represent TOP (unknown/saturated).
    in_states: list[dict[tuple[int, int], frozenset[_RegVal]] | None] = [None] * len(
        packets
    )
    worklist: list[int] = []

    def enqueue(
        p_idx: int | None, incoming: Mapping[tuple[int, int], frozenset[_RegVal]]
    ) -> None:
        if p_idx is None or not 0 <= p_idx < len(packets):
            return
        cur_state = in_states[p_idx]
        if cur_state is None:
            in_states[p_idx] = dict(incoming)
            if p_idx not in worklist:
                worklist.append(p_idx)
            return
        changed = False
        for key in list(cur_state.keys()):
            joined = _join_val_sets(cur_state[key], incoming.get(key))
            if joined is None:
                del cur_state[key]
                changed = True
            elif joined != cur_state[key]:
                cur_state[key] = joined
                changed = True
        if changed and p_idx not in worklist:
            worklist.append(p_idx)

    # Seed actual entry points with TOP except unmodified incoming return registers A3/B3
    # and any per-hook declared writable C674x ABI buffer argument registers.
    entry_state: dict[tuple[int, int], frozenset[_RegVal]] = {
        (0, 3): frozenset({_RETURN_ADDR}),
        (1, 3): frozenset({_RETURN_ADDR}),
    }
    seeded = False
    if entry_seeds:
        for addr, writable_regs in entry_seeds:
            if addr not in addr_to_pkt:
                continue
            hook_state = dict(entry_state)
            for reg_key in writable_regs:
                hook_state[reg_key] = frozenset({_ARG_BUF})
            enqueue(addr_to_pkt[addr], hook_state)
            seeded = True
    elif entry_addrs:
        for addr in entry_addrs:
            if addr in addr_to_pkt:
                enqueue(addr_to_pkt[addr], entry_state)
                seeded = True
    if not seeded:
        for seed in cave_starts:
            enqueue(seed, entry_state)

    store_hits: set[tuple[int, int | None]] = set()
    reg_branch_hits: set[tuple[int, int | None]] = set()
    while worklist:
        p_idx = worklist.pop(0)
        pkt = packets[p_idx]
        pre_state = in_states[p_idx]
        assert pre_state is not None
        after_p, call_entry, p_hits = _step_dvs_packet(pkt, pre_state)
        store_hits.update(p_hits)

        # Propagate pre-call register state into internal/cross-cave CALLP targets.
        for callp in pkt:
            if (
                callp.branch_kind == "callp"
                and callp.branch_target is not None
                and callp.branch_target in addr_to_pkt
            ):
                ret_side = (callp.word >> 1) & 1
                callee_in = {k: v for k, v in call_entry.items() if k != (ret_side, 3)}
                next_idx = fallthrough_next[p_idx]
                if next_idx is not None:
                    callee_in[(ret_side, 3)] = frozenset({packets[next_idx][0].address})
                enqueue(addr_to_pkt[callp.branch_target], callee_in)

        branches = [
            insn
            for insn in pkt
            if insn.branch_kind in ("b", "b_reg", "bnop", "bnop_reg")
        ]
        next_addr = pkt[-1].address + 4
        if not branches:
            if next_addr in data_addrs:
                reg_branch_hits.add((pkt[-1].address, next_addr))
            else:
                enqueue(fallthrough_next[p_idx], after_p)
            continue

        any_unconditional = False
        for branch in branches:
            is_uncond = ((branch.word >> 29) & 0x7) == 0
            if is_uncond:
                any_unconditional = True
            # Step through branch delay slots along contiguous packets before transferring.
            cur_state = after_p
            k = fallthrough_next[p_idx]
            cycles = max(0, branch.nop_cycles - 1)
            while k is not None and cycles < 5:
                cur_state, _, d_hits = _step_dvs_packet(packets[k], cur_state)
                store_hits.update(d_hits)
                cycles += max(i.nop_cycles for i in packets[k])
                k = fallthrough_next[k]
            if branch.branch_target is not None:
                if branch.branch_target in addr_to_pkt:
                    enqueue(addr_to_pkt[branch.branch_target], cur_state)
            elif branch.branch_kind in ("b_reg", "bnop_reg"):
                r_num = (branch.word >> 18) & 0x1F
                r_side = 0 if ((branch.word >> 12) & 1) else 1
                reg_targets = pre_state.get((r_side, r_num))
                if reg_targets is not None:
                    for tgt in sorted(
                        reg_targets,
                        key=lambda v: (
                            (-3, 0)
                            if v is _RETURN_ADDR
                            else (
                                (-2, 0)
                                if v is _ARG_BUF
                                else (
                                    (-1, v.lo) if isinstance(v, _AddrRange) else (0, v)
                                )
                            )
                        ),
                    ):
                        if tgt is _RETURN_ADDR:
                            continue
                        if tgt is _ARG_BUF or isinstance(tgt, _AddrRange):
                            reg_branch_hits.add((branch.address, None))
                            continue
                        assert isinstance(tgt, int)
                        if tgt in addr_to_pkt:
                            enqueue(addr_to_pkt[tgt], cur_state)
                        elif tgt in DSP_DVS_NOR_WRITERS or (
                            EMIFA_CS2_START <= tgt < EMIFA_CS2_END
                        ):
                            reg_branch_hits.add((branch.address, tgt))
                        elif (
                            tgt % 4 != 0
                            or any(lo <= tgt < hi for lo, hi in place_ranges)
                            or (
                                allowed_symbols is not None
                                and tgt not in allowed_symbols
                            )
                        ):
                            reg_branch_hits.add((branch.address, tgt))
                else:
                    # Unknown/clobbered register branch (even on A3/B3) cannot be proven safe.
                    reg_branch_hits.add((branch.address, None))
                    for lp in labeled_pkts:
                        enqueue(lp, cur_state)

        if not any_unconditional:
            if next_addr in data_addrs:
                reg_branch_hits.add((pkt[-1].address, next_addr))
            else:
                enqueue(fallthrough_next[p_idx], after_p)

    def sort_key(item: tuple[int, int | None]) -> tuple[int, int]:
        return (item[0], -1 if item[1] is None else item[1])

    return (
        sorted(store_hits, key=sort_key),
        sorted(reg_branch_hits, key=sort_key),
        load_hazard_errors,
    )


def find_dvs_state_writes(
    assembled: AssembledObject | Sequence[AssembledObject],
    *,
    entry_addrs: Sequence[int] | None = None,
) -> list[tuple[int, int | None]]:
    """Detect stores writing or potentially writing `dsp_dvs_state` (0x11833300..0x11833327)."""
    store_hits, _, _ = _audit_dsp_cfg(assembled, entry_addrs=entry_addrs)
    return store_hits


def link_dsp_target(
    target: Any,
    root: Path,
) -> tuple[list[Any], list[AssembledObject], dict[str, int]]:
    """Assemble DSP `.s` places and encode DSP hooks without H8SX binutils."""
    from tools.patchbuild import Region

    assembled_objs: list[AssembledObject] = []
    placed_symbols: dict[str, int] = {}
    regions: list[Region] = []
    place_sources: list[tuple[Any, str]] = []

    # Pass 1: collect labels from all placed sources so caves can reference each other.
    for place in target.places:
        if len(place.sources) != 1 or not place.sources[0].endswith(".s"):
            raise ValueError(
                f"dsp place {place.address:#x}: expected a single C674x .s source file"
            )
        src_text = (root / place.sources[0]).read_text(encoding="utf-8")
        _, local_syms = _parse_c674x_source(
            src_text, place.address, filename=place.sources[0]
        )
        for sym, addr in local_syms.items():
            if sym in target.symbols:
                raise ValueError(
                    f"{place.sources[0]}: {sym} also defined as a stock symbol"
                )
            if sym in placed_symbols:
                raise ValueError(f"{place.sources[0]}: duplicate placed symbol {sym!r}")
            placed_symbols[sym] = addr
        place_sources.append((place, src_text))

    combined_symbols = {**target.symbols, **placed_symbols}

    # Pass 2: assemble every place with the combined stock + cross-cave symbol table.
    for place, src_text in place_sources:
        obj = assemble_c674x(
            src_text,
            place.address,
            symbols=combined_symbols,
            filename=place.sources[0],
        )
        assembled_objs.append(obj)
        if place.size is not None and len(obj.data) != place.size:
            raise ValueError(
                f"dsp place {place.address:#x}: expected {place.size} bytes, got {len(obj.data)}"
            )
        regions.append(Region(place.address, obj.data, erased=place.over == "erased"))

    for hook in target.hooks:
        if hook.symbol not in placed_symbols:
            raise ValueError(
                f"dsp hook {hook.address:#x}: symbol {hook.symbol!r} not defined in any placed source"
            )
        target_addr = placed_symbols[hook.symbol]
        expect_parallel = bool(hook.expect[0] & 1) if hook.expect is not None else None
        hook_parallel = getattr(hook, "parallel", None)
        if (
            hook_parallel is not None
            and expect_parallel is not None
            and hook_parallel != expect_parallel
        ):
            raise ValueError(
                f"dsp hook {hook.address:#x}: parallel={hook_parallel} conflicts with expect word parallel bit ({expect_parallel})"
            )
        parallel = (
            hook_parallel
            if hook_parallel is not None
            else (expect_parallel if expect_parallel is not None else False)
        )
        data = encode_dsp_hook(hook.address, hook.insn, target_addr, parallel=parallel)
        regions.append(Region(hook.address, data, erased=False, expect=hook.expect))

    return regions, assembled_objs, placed_symbols


def audit_dsp_target(
    target: Any,
    root: Path,
    *,
    patch_name: str = "<dsp>",
    max_stacked_bytes: int = DSP_TWO_SECTOR_CEILING,
    conflicts_with_scope: bool = False,
) -> int:
    """Statically audit a `[target.dsp]` spec and its assembled C674x code."""
    regions, assembled_objs, placed_symbols = link_dsp_target(target, root)
    errors: list[str] = []

    # 1. Check L2 bounds & alignment on places, hooks, and edits
    all_insn_addrs: set[int] = set()
    place_ranges: list[tuple[int, int]] = []
    for obj in assembled_objs:
        if obj.base_address % 4 != 0 or len(obj.data) % 4 != 0:
            errors.append(
                f"{patch_name}: placed cave at {obj.base_address:#x} (len {len(obj.data)}) is not 4-byte aligned"
            )
        if obj.base_address < L2_RAM_BASE or obj.end_address > L2_RAM_END:
            errors.append(
                f"{patch_name}: placed cave [{obj.base_address:#x}, {obj.end_address:#x}) outside L2 RAM"
            )
        elif obj.base_address < DSP_L2_RESERVED_LOW_END:
            errors.append(
                f"{patch_name}: placed cave [{obj.base_address:#x}, {obj.end_address:#x}) "
                f"overlaps reserved low L2 [{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
            )
        if (
            obj.base_address < DSP_DVS_STATE_END
            and obj.end_address > DSP_DVS_STATE_START
        ):
            errors.append(
                f"{patch_name}: placed cave [{obj.base_address:#x}, {obj.end_address:#x}) "
                f"overlaps dsp_dvs_state [{DSP_DVS_STATE_START:#x}, {DSP_DVS_STATE_END:#x})"
            )
        all_insn_addrs.update(obj.packet_entry_addrs)
        place_ranges.append((obj.base_address, obj.end_address))

    for edit in target.edits:
        if edit.address % 4 != 0 or len(edit.data) % 4 != 0:
            errors.append(
                f"{patch_name}: DSP bytes edit at {edit.address:#x} (len {len(edit.data)}) must be 4-byte aligned"
            )
        if edit.address < L2_RAM_BASE or edit.address + len(edit.data) > L2_RAM_END:
            errors.append(
                f"{patch_name}: DSP bytes edit [{edit.address:#x}, {edit.address + len(edit.data):#x}) outside L2 RAM"
            )
        elif edit.address < DSP_L2_RESERVED_LOW_END:
            errors.append(
                f"{patch_name}: DSP bytes edit [{edit.address:#x}, {edit.address + len(edit.data):#x}) "
                f"overlaps reserved low L2 [{L2_RAM_BASE:#x}, {DSP_L2_RESERVED_LOW_END:#x})"
            )
        if (
            edit.address < DSP_DVS_STATE_END
            and edit.address + len(edit.data) > DSP_DVS_STATE_START
        ):
            errors.append(
                f"{patch_name}: DSP bytes edit [{edit.address:#x}, {edit.address + len(edit.data):#x}) "
                f"writes dsp_dvs_state [{DSP_DVS_STATE_START:#x}, {DSP_DVS_STATE_END:#x})"
            )

    allowed_symbols = set(target.symbols.values())
    total_insns = 0

    for obj in assembled_objs:
        insns = obj.instructions
        total_insns += sum(1 for i in insns if not i.is_data)
        if insns and not insns[-1].is_data and insns[-1].parallel:
            errors.append(
                f"{patch_name} @ {insns[-1].address:#x}: trailing '||' at end of placed cave"
            )

        # 2. Non-compact packet safety: word 7 of every 32-byte fetch packet must NEVER have bits 31:28 == 0xE
        for insn in insns:
            if (insn.address & 0x1F) == 0x1C and (insn.word >> 28) == 0xE:
                errors.append(
                    f"{patch_name} @ {insn.address:#x}: word 7 has top nibble 0xE "
                    "(would be decoded as a C64x+ compact fetch-packet header)"
                )

        # 3. Check no EMIFA CS2 NOR flash address references or DVS NOR writer calls
        allow_dvs_nor_reads = bool(getattr(target, "allow_dvs_nor_reads", False))
        for addr, full in find_emifa_references(
            obj, allow_dvs_nor_reads=allow_dvs_nor_reads
        ):
            errors.append(
                f"{patch_name} @ {addr:#x}: constructs EMIFA NOR flash address {full:#x}"
            )
        for addr, tgt in find_dvs_nor_writer_calls(obj):
            errors.append(
                f"{patch_name} @ {addr:#x}: calls/references forbidden DVS NOR writer {tgt:#x}"
            )

        # 4. Branch / CALLP target bounds & 5-delay-slot safety
        for idx, insn in enumerate(insns):
            if insn.branch_target is not None:
                tgt = insn.branch_target
                if tgt % 4 != 0:
                    errors.append(
                        f"{patch_name} @ {insn.address:#x}: branch target {tgt:#x} is not 4-byte aligned"
                    )
                in_place = any(lo <= tgt < hi for lo, hi in place_ranges)
                if in_place:
                    if tgt not in all_insn_addrs:
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: branch target {tgt:#x} "
                            "is not an instruction boundary inside cave"
                        )
                elif tgt not in allowed_symbols:
                    errors.append(
                        f"{patch_name} @ {insn.address:#x}: {insn.mnemonic} target {tgt:#x} "
                        "is neither in a placed cave nor declared in [target.dsp.symbols]"
                    )

            # Verify 5 delay slots after B/BNOP (disp or reg); BNOP supplies `count` inline; CALLP has 5 implied NOPs
            if insn.branch_kind in ("b", "b_reg", "bnop", "bnop_reg"):
                # Advance past parallel companions in same execute packet
                j = idx
                while j < len(insns) and insns[j].parallel:
                    j += 1
                j += 1
                cycles = max(0, insn.nop_cycles - 1)
                while j < len(insns) and cycles < 5:
                    slot = insns[j]
                    if slot.is_data:
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: {insn.mnemonic} delay slot reaches .word data at {slot.address:#x}"
                        )
                        break
                    if slot.mnemonic in (
                        "B",
                        "BNOP",
                        "CALLP",
                        "IDLE",
                        *_LOAD_MNEMONICS,
                    ):
                        errors.append(
                            f"{patch_name} @ {insn.address:#x}: {slot.mnemonic} at {slot.address:#x} "
                            f"inside {insn.mnemonic}'s 5 delay slots"
                        )
                        break
                    # Walk full execute packet (parallel companions execute in 1 cycle)
                    pkt_cycles = slot.nop_cycles
                    while j < len(insns) and insns[j].parallel:
                        j += 1
                        if j < len(insns):
                            if insns[j].mnemonic in (
                                "B",
                                "BNOP",
                                "CALLP",
                                "IDLE",
                                *_LOAD_MNEMONICS,
                            ):
                                errors.append(
                                    f"{patch_name} @ {insn.address:#x}: {insns[j].mnemonic} at {insns[j].address:#x} "
                                    f"inside {insn.mnemonic}'s 5 delay slots"
                                )
                            pkt_cycles = max(pkt_cycles, insns[j].nop_cycles)
                    cycles += pkt_cycles
                    j += 1
                if cycles < 5:
                    errors.append(
                        f"{patch_name} @ {insn.address:#x}: {insn.mnemonic} has only {cycles}/5 delay-slot cycles before end of cave"
                    )

    # 4b. Check no dsp_dvs_state/EMIFA writes, forbidden indirect branches, or load delay-slot hazards
    hook_entry_seeds: list[tuple[int, tuple[tuple[int, int], ...]]] = []
    for h in target.hooks:
        writable_regs: list[tuple[int, int]] = []
        for reg_name in getattr(h, "writable_args", ()):
            reg_key = _ALLOWED_WRITABLE_ARG_REGS.get(reg_name)
            if reg_key is None:
                errors.append(
                    f"{patch_name} @ {h.address:#x}: invalid writable_args register {reg_name!r}"
                )
            else:
                writable_regs.append(reg_key)
        if h.symbol in placed_symbols:
            hook_entry_seeds.append((placed_symbols[h.symbol], tuple(writable_regs)))
    store_hits, reg_branch_hits, load_hazard_errors = _audit_dsp_cfg(
        assembled_objs,
        entry_seeds=hook_entry_seeds,
        allowed_symbols=allowed_symbols,
        patch_name=patch_name,
    )
    errors.extend(load_hazard_errors)
    for addr, tgt in store_hits:
        if tgt is None:
            errors.append(
                f"{patch_name} @ {addr:#x}: store uses unprovable/dynamic base address "
                f"(cannot prove outside dsp_dvs_state {DSP_DVS_STATE_START:#x}..{DSP_DVS_STATE_END - 1:#x})"
            )
        elif EMIFA_CS2_START <= tgt < EMIFA_CS2_END:
            errors.append(
                f"{patch_name} @ {addr:#x}: writes EMIFA NOR flash at {tgt:#x}"
            )
        else:
            errors.append(
                f"{patch_name} @ {addr:#x}: writes forbidden dsp_dvs_state at {tgt:#x} "
                f"({DSP_DVS_STATE_START:#x}..{DSP_DVS_STATE_END - 1:#x})"
            )
    for addr, tgt in reg_branch_hits:
        if tgt is None:
            errors.append(
                f"{patch_name} @ {addr:#x}: indirect register branch uses unprovable/dynamic target "
                "(cannot prove outside forbidden DVS NOR writers)"
            )
        elif tgt in DSP_DVS_NOR_WRITERS:
            errors.append(
                f"{patch_name} @ {addr:#x}: register branch targets forbidden DVS NOR writer {tgt:#x}"
            )
        elif EMIFA_CS2_START <= tgt < EMIFA_CS2_END:
            errors.append(
                f"{patch_name} @ {addr:#x}: register branch targets EMIFA NOR flash {tgt:#x}"
            )
        else:
            errors.append(
                f"{patch_name} @ {addr:#x}: control flow targets non-instruction or undeclared address {tgt:#x}"
            )

    # 5. Hook targets must land on valid instruction entries in placed caves
    for hook in target.hooks:
        tgt = placed_symbols.get(hook.symbol)
        if tgt is None or tgt not in all_insn_addrs:
            errors.append(
                f"{patch_name} @ {hook.address:#x}: hook symbol {hook.symbol!r} "
                "is not a valid instruction entry inside a placed cave"
            )

    # 6. Check 2-sector NOR budget (stacked with ft891_scope unless scope-conflicting)
    new_section_overhead = sum(
        8 + len(reg.data) for reg in regions[: len(target.places)] if reg.erased
    )
    base_size = STOCK_DSP_DAT_SIZE if conflicts_with_scope else FT891_SCOPE_DAT_SIZE
    stacked_size = base_size + new_section_overhead
    if stacked_size > max_stacked_bytes:
        context = (
            "solo DSP image" if conflicts_with_scope else "stacked with ft891_scope"
        )
        errors.append(
            f"{patch_name}: {context} requires {stacked_size} bytes, "
            f"exceeding {max_stacked_bytes}-byte (2-sector NOR) budget"
        )

    if errors:
        raise ValueError("\n".join(errors))
    return total_insns
