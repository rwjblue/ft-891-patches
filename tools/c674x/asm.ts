/** Pure-TypeScript TMS320C674x two-pass micro-assembler (TI SPRUFE8B). */

import {
  type AssembledInsn,
  type AssembledObject,
  type DspBranchKind,
  DSP_L2_RESERVED_LOW_END,
  L2_RAM_BASE,
  L2_RAM_END,
  hexAddr,
  packU32Le,
  parseIntLiteral,
} from "./types.ts";

const PREDICATES: Readonly<Record<string, readonly [number, number]>> = {
  B0: [1, 0],
  "!B0": [1, 1],
  B1: [2, 0],
  "!B1": [2, 1],
  B2: [3, 0],
  "!B2": [3, 1],
  A1: [4, 0],
  "!A1": [4, 1],
  A2: [5, 0],
  "!A2": [5, 1],
  A0: [6, 0],
  "!A0": [6, 1],
};

const REG_RE = /^([ABab])([0-9]|[12][0-9]|3[01])$/;
const LABEL_RE = /^([A-Za-z_.][A-Za-z0-9_.$]*):(.*)$/;
const PRED_RE = /^\[\s*(!?[ABab][012])\s*\]\s*(.*)$/;
const MEM_RE =
  /^\*(?:(?<sign>[+-])(?<baseOff>[ABab]\d+)\[(?<disp>[^\]]+)\]|(?<base>[ABab]\d+))$/;
const IDENT_RE = /^[A-Za-z_.][A-Za-z0-9_.$]*$/;
const SYM_OFF_RE = /^([A-Za-z_.][A-Za-z0-9_.$]*)\s*([+-])\s*(0x[0-9a-fA-F]+|\d+)$/;
const D_UNIT_RE = /^D([12])(?:T([12]))?$/;

export interface ParsedC674xStmt {
  readonly lineno: number;
  readonly address: number;
  readonly kind: "insn" | "word" | "pad";
  readonly text: string;
  readonly parallelPrev: boolean;
  parallelSelf: boolean;
}

function stripComment(line: string): string {
  let out = line;
  for (const marker of [";", "//"]) {
    const idx = out.indexOf(marker);
    if (idx !== -1) out = out.slice(0, idx);
  }
  return out.trim();
}

function splitFirstWhitespace(text: string): [string, string] {
  const match = /\s/.exec(text);
  if (!match || match.index === undefined) return [text, ""];
  return [text.slice(0, match.index), text.slice(match.index).trimStart()];
}

function parseReg(token: string, where: string): [number, number] {
  const match = REG_RE.exec(token.trim());
  if (!match) {
    throw new Error(
      `${where}: expected C674x register A0..A31 or B0..B31, got ${JSON.stringify(token)}`,
    );
  }
  const side = match[1].toUpperCase() === "A" ? 0 : 1;
  return [side, Number.parseInt(match[2], 10)];
}

function isReg(token: string): boolean {
  return REG_RE.test(token.trim());
}

function evalExpr(
  token: string,
  symbols: Readonly<Record<string, number>>,
  where: string,
): number {
  const text = token.trim();
  if (!text) throw new Error(`${where}: empty expression`);
  const symOff = SYM_OFF_RE.exec(text);
  if (symOff) {
    const [, symName, op, offStr] = symOff;
    if (!Object.hasOwn(symbols, symName)) {
      throw new Error(`${where}: undefined symbol ${JSON.stringify(symName)}`);
    }
    const val = symbols[symName];
    const off = parseIntLiteral(offStr);
    if (off === null) {
      throw new Error(`${where}: invalid integer or symbol ${JSON.stringify(text)}`);
    }
    return op === "+" ? val + off : val - off;
  }
  if (IDENT_RE.test(text)) {
    if (!Object.hasOwn(symbols, text)) {
      throw new Error(`${where}: undefined symbol ${JSON.stringify(text)}`);
    }
    return symbols[text];
  }
  const parsed = parseIntLiteral(text);
  if (parsed === null) {
    throw new Error(`${where}: invalid integer or symbol ${JSON.stringify(text)}`);
  }
  return parsed;
}

function checkSigned(val: number, bits: number, where: string): number {
  const lo = -(1 << (bits - 1));
  const hi = (1 << (bits - 1)) - 1;
  if (val < lo || val > hi) {
    throw new Error(`${where}: signed ${bits}-bit immediate ${val} out of [${lo}, ${hi}]`);
  }
  return val & ((1 << bits) - 1);
}

function checkUnsigned(val: number, bits: number, where: string): number {
  const hi = (1 << bits) - 1;
  if (val < 0 || val > hi) {
    throw new Error(`${where}: unsigned ${bits}-bit immediate ${val} out of [0, ${hi}]`);
  }
  return val;
}

function encodePred(pred: readonly [number, number] | null): number {
  if (pred === null) return 0;
  const [creg, z] = pred;
  return ((creg << 29) | (z << 28)) >>> 0;
}

function splitOperands(text: string): string[] {
  if (!text.trim()) return [];
  return text.split(",").map(part => part.trim());
}

function parseUnit(mnemonicRaw: string): [string, string | null] {
  const dot = mnemonicRaw.indexOf(".");
  if (dot !== -1) {
    return [mnemonicRaw.slice(0, dot).toUpperCase(), mnemonicRaw.slice(dot + 1).toUpperCase()];
  }
  return [mnemonicRaw.toUpperCase(), null];
}

function branchDisp(pc: number, target: number, bits: number, where: string): number {
  if (target % 4 !== 0) {
    throw new Error(`${where}: branch target ${hexAddr(target)} is not 4-byte aligned`);
  }
  const fp = (pc & ~0x1f) >>> 0;
  const deltaBytes = target - fp;
  if (deltaBytes % 4 !== 0) {
    throw new Error(
      `${where}: branch displacement ${hexAddr(deltaBytes)} is not word-aligned`,
    );
  }
  const disp = deltaBytes / 4;
  const lo = -(1 << (bits - 1));
  const hi = (1 << (bits - 1)) - 1;
  if (disp < lo || disp > hi) {
    throw new Error(
      `${where}: branch target ${hexAddr(target)} from FP ${hexAddr(fp)} ` +
        `(word disp ${disp}) exceeds ${bits}-bit signed range [${lo}, ${hi}]`,
    );
  }
  return disp & ((1 << bits) - 1);
}

/** Encode a 32-bit C674x hook instruction (`b` or `callp`) at an L2 address. */
export function encodeDspHook(
  address: number,
  insn: string,
  targetAddress: number,
  options?: { readonly parallel?: boolean },
): Uint8Array {
  const parallel = options?.parallel ?? false;
  const where = `dsp hook @ ${hexAddr(address)}`;
  if (address % 4 !== 0 || address < L2_RAM_BASE || address >= L2_RAM_END) {
    throw new Error(`${where}: hook address must be 4-byte aligned in L2 RAM`);
  }
  if (address < DSP_L2_RESERVED_LOW_END) {
    throw new Error(
      `${where}: hook address overlaps reserved low L2 ` +
        `[${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
    );
  }
  if (targetAddress % 4 !== 0 || targetAddress < L2_RAM_BASE || targetAddress >= L2_RAM_END) {
    throw new Error(
      `${where}: target ${hexAddr(targetAddress)} must be 4-byte aligned in L2 RAM`,
    );
  }
  if (targetAddress < DSP_L2_RESERVED_LOW_END) {
    throw new Error(
      `${where}: target ${hexAddr(targetAddress)} overlaps reserved low L2 ` +
        `[${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
    );
  }
  const disp = branchDisp(address, targetAddress, 21, where);
  const pbit = parallel ? 1 : 0;
  let word: number;
  if (insn === "b") {
    word = ((disp << 7) | 0x10 | pbit) >>> 0; // B.S1 disp21
  } else if (insn === "callp") {
    word = (0x10000000 | (disp << 7) | 0x12 | pbit) >>> 0; // CALLP.S2 disp21, B3
  } else {
    throw new Error(
      `${where}: unsupported DSP hook insn ${JSON.stringify(insn)} (use 'b' or 'callp')`,
    );
  }
  return packU32Le(word);
}

function encodeAluL(
  opReg: number,
  opImm: number,
  operands: readonly string[],
  unit: string | null,
  pred: readonly [number, number] | null,
  pbit: number,
  symbols: Readonly<Record<string, number>>,
  where: string,
  unsignedImm = false,
): number {
  if (operands.length !== 3) throw new Error(`${where}: expected 3 operands`);
  const [dstSide, dst] = parseReg(operands[2], where);
  const [s2Side, s2] = parseReg(operands[1], where);
  let uSide: number;
  if (unit !== null) {
    if (unit !== "L1" && unit !== "L2" && unit !== "L1X" && unit !== "L2X") {
      throw new Error(`${where}: invalid .L unit ${JSON.stringify(unit)}`);
    }
    uSide = unit.startsWith("L1") ? 0 : 1;
    if (uSide !== dstSide) {
      throw new Error(`${where}: destination ${operands[2]} mismatches unit .${unit}`);
    }
  } else {
    uSide = dstSide;
  }
  const xbit = s2Side !== uSide ? 1 : 0;
  if (unit !== null && unit.endsWith("X") && xbit === 0) {
    throw new Error(`${where}: .${unit} specified but src2 is on the same side`);
  }

  if (isReg(operands[0])) {
    const [s1Side, s1] = parseReg(operands[0], where);
    if (s1Side !== uSide) {
      throw new Error(`${where}: src1 ${operands[0]} must be on unit side`);
    }
    const base = (opReg << 5) | 0x18;
    return (
      (encodePred(pred) |
        (dst << 23) |
        (s2 << 18) |
        (s1 << 13) |
        (xbit << 12) |
        base |
        (uSide << 1) |
        pbit) >>>
      0
    );
  }
  const val = evalExpr(operands[0], symbols, where);
  const cst5 = unsignedImm ? checkUnsigned(val, 5, where) : checkSigned(val, 5, where);
  const base = (opImm << 5) | 0x18;
  return (
    (encodePred(pred) |
      (dst << 23) |
      (s2 << 18) |
      (cst5 << 13) |
      (xbit << 12) |
      base |
      (uSide << 1) |
      pbit) >>>
    0
  );
}

function encodeShiftS(
  opReg: number,
  opImm: number,
  operands: readonly string[],
  unit: string | null,
  pred: readonly [number, number] | null,
  pbit: number,
  symbols: Readonly<Record<string, number>>,
  where: string,
): number {
  if (operands.length !== 3) throw new Error(`${where}: expected 3 operands`);
  const [dstSide, dst] = parseReg(operands[2], where);
  let uSide: number;
  if (unit !== null) {
    if (unit !== "S1" && unit !== "S2" && unit !== "S1X" && unit !== "S2X") {
      throw new Error(`${where}: invalid .S unit ${JSON.stringify(unit)}`);
    }
    uSide = unit.startsWith("S1") ? 0 : 1;
    if (dstSide !== uSide) {
      throw new Error(`${where}: destination ${operands[2]} mismatches unit .${unit}`);
    }
  } else {
    uSide = dstSide;
  }
  const [s2Side, s2] = parseReg(operands[0], where);
  const xbit = s2Side !== uSide ? 1 : 0;
  if (unit !== null && unit.endsWith("X") && xbit === 0) {
    throw new Error(`${where}: .${unit} specified but src2 is on the same side`);
  }
  if (isReg(operands[1])) {
    const [s1Side, s1] = parseReg(operands[1], where);
    if (s1Side !== uSide) {
      throw new Error(`${where}: shift count ${operands[1]} must be on unit side`);
    }
    return (
      (encodePred(pred) |
        (dst << 23) |
        (s2 << 18) |
        (s1 << 13) |
        (xbit << 12) |
        opReg |
        (uSide << 1) |
        pbit) >>>
      0
    );
  }
  const ucst5 = checkUnsigned(evalExpr(operands[1], symbols, where), 5, where);
  return (
    (encodePred(pred) |
      (dst << 23) |
      (s2 << 18) |
      (ucst5 << 13) |
      (xbit << 12) |
      opImm |
      (uSide << 1) |
      pbit) >>>
    0
  );
}

function encodeAluS(
  opReg: number,
  opImm: number,
  operands: readonly string[],
  unit: string,
  pred: readonly [number, number] | null,
  pbit: number,
  symbols: Readonly<Record<string, number>>,
  where: string,
): number {
  if (operands.length !== 3) throw new Error(`${where}: expected 3 operands`);
  if (unit !== "S1" && unit !== "S2" && unit !== "S1X" && unit !== "S2X") {
    throw new Error(`${where}: invalid .S unit ${JSON.stringify(unit)}`);
  }
  const uSide = unit.startsWith("S1") ? 0 : 1;
  const [dstSide, dst] = parseReg(operands[2], where);
  if (dstSide !== uSide) {
    throw new Error(`${where}: destination ${operands[2]} mismatches unit .${unit}`);
  }
  const [s2Side, s2] = parseReg(operands[1], where);
  const xbit = s2Side !== uSide ? 1 : 0;
  if (isReg(operands[0])) {
    const [s1Side, s1] = parseReg(operands[0], where);
    if (s1Side !== uSide) {
      throw new Error(`${where}: src1 ${operands[0]} must be on unit side`);
    }
    const base = (opReg << 6) | 0x20;
    return (
      (encodePred(pred) |
        (dst << 23) |
        (s2 << 18) |
        (s1 << 13) |
        (xbit << 12) |
        base |
        (uSide << 1) |
        pbit) >>>
      0
    );
  }
  const val = evalExpr(operands[0], symbols, where);
  const scst5 = checkSigned(val, 5, where);
  const base = (opImm << 6) | 0x20;
  return (
    (encodePred(pred) |
      (dst << 23) |
      (s2 << 18) |
      (scst5 << 13) |
      (xbit << 12) |
      base |
      (uSide << 1) |
      pbit) >>>
    0
  );
}

function encodeAluD(
  op: "OR" | "AND" | "ADD" | "SUB",
  operands: readonly string[],
  unit: string,
  pred: readonly [number, number] | null,
  pbit: number,
  symbols: Readonly<Record<string, number>>,
  where: string,
): number {
  if (operands.length !== 3) throw new Error(`${where}: expected 3 operands`);
  if (unit !== "D1" && unit !== "D2" && unit !== "D1X" && unit !== "D2X") {
    throw new Error(`${where}: invalid .D unit ${JSON.stringify(unit)}`);
  }
  const uSide = unit.startsWith("D1") ? 0 : 1;
  const [dstSide, dst] = parseReg(operands[2], where);
  if (dstSide !== uSide) {
    throw new Error(`${where}: destination ${operands[2]} mismatches unit .${unit}`);
  }

  if (op === "OR" || op === "AND") {
    const [s2Side, s2] = parseReg(operands[1], where);
    const xbit = s2Side !== uSide ? 1 : 0;
    const opRegD = op === "OR" ? 0x08b0 : 0x09b0;
    const opImmD = op === "OR" ? 0x08f0 : 0x09f0;
    if (isReg(operands[0])) {
      const [s1Side, s1] = parseReg(operands[0], where);
      if (s1Side !== uSide) {
        throw new Error(`${where}: src1 ${operands[0]} must be on unit side`);
      }
      return (
        (encodePred(pred) |
          (dst << 23) |
          (s2 << 18) |
          (s1 << 13) |
          (xbit << 12) |
          opRegD |
          (uSide << 1) |
          pbit) >>>
        0
      );
    }
    const scst5 = checkSigned(evalExpr(operands[0], symbols, where), 5, where);
    return (
      (encodePred(pred) |
        (dst << 23) |
        (s2 << 18) |
        (scst5 << 13) |
        (xbit << 12) |
        opImmD |
        (uSide << 1) |
        pbit) >>>
      0
    );
  }

  // ADD.D / SUB.D: operand order on .D unit is (src2, src1/ucst5, dst)
  const [s2Side, s2] = parseReg(operands[0], where);
  if (s2Side !== uSide) {
    throw new Error(`${where}: src2 ${operands[0]} must be on .D unit side`);
  }
  if (isReg(operands[1])) {
    const [s1Side, s1] = parseReg(operands[1], where);
    if (s1Side !== uSide) {
      throw new Error(`${where}: src1 ${operands[1]} must be on .D unit side`);
    }
    const base = op === "ADD" ? 0x0840 : 0x08c0;
    return (
      (encodePred(pred) |
        (dst << 23) |
        (s2 << 18) |
        (s1 << 13) |
        base |
        (uSide << 1) |
        pbit) >>>
      0
    );
  }
  const ucst5 = checkUnsigned(evalExpr(operands[1], symbols, where), 5, where);
  const base = op === "ADD" ? 0x0940 : 0x09c0;
  return (
    (encodePred(pred) |
      (dst << 23) |
      (s2 << 18) |
      (ucst5 << 13) |
      base |
      (uSide << 1) |
      pbit) >>>
    0
  );
}

const MEM_OP_BITS: Readonly<Record<string, number>> = {
  LDHU: 0x04,
  LDBU: 0x14,
  STB: 0x34,
  LDH: 0x44,
  STH: 0x54,
  LDW: 0x64,
  STW: 0x74,
};

function encodeMem(
  op: string,
  operands: readonly string[],
  unit: string | null,
  pred: readonly [number, number] | null,
  pbit: number,
  symbols: Readonly<Record<string, number>>,
  where: string,
): number {
  if (operands.length !== 2) throw new Error(`${where}: ${op} expects 2 operands`);
  const isStore = op === "STW" || op === "STH" || op === "STB";
  const [memTok, regTok] = isStore ? [operands[1], operands[0]] : [operands[0], operands[1]];
  const [regSide, regNum] = parseReg(regTok, where);

  const match = MEM_RE.exec(memTok.replace(/ /g, ""));
  if (!match || !match.groups) {
    throw new Error(
      `${where}: unsupported memory operand ${JSON.stringify(memTok)} (use *Rn or *+Rn[u5])`,
    );
  }
  let baseSide: number;
  let baseNum: number;
  let mode: number;
  let offset: number;
  if (match.groups.base !== undefined) {
    [baseSide, baseNum] = parseReg(match.groups.base, where);
    mode = 1;
    offset = 0;
  } else {
    [baseSide, baseNum] = parseReg(match.groups.baseOff, where);
    mode = match.groups.sign === "+" ? 1 : 0;
    offset = checkUnsigned(evalExpr(match.groups.disp, symbols, where), 5, where);
  }

  if (unit !== null) {
    const um = D_UNIT_RE.exec(unit);
    if (!um) throw new Error(`${where}: invalid .D load/store unit ${JSON.stringify(unit)}`);
    const dSide = Number.parseInt(um[1], 10) - 1;
    if (dSide !== baseSide) {
      throw new Error(`${where}: base register ${memTok} mismatches .D${dSide + 1}`);
    }
    if (um[2] !== undefined && Number.parseInt(um[2], 10) - 1 !== regSide) {
      throw new Error(`${where}: register ${regTok} mismatches T${um[2]}`);
    }
  }

  const opBits = MEM_OP_BITS[op];
  return (
    (encodePred(pred) |
      (regNum << 23) |
      (baseNum << 18) |
      (offset << 13) |
      (mode << 9) |
      (baseSide << 7) |
      opBits |
      (regSide << 1) |
      pbit) >>>
    0
  );
}

/** Run Pass 1 over C674x `.s` source to resolve labels, directives, and addresses. */
export function parseC674xSource(
  sourceText: string,
  baseAddress: number,
  options?: { readonly filename?: string },
): { readonly stmts: ParsedC674xStmt[]; readonly localSymbols: Record<string, number> } {
  const filename = options?.filename ?? "<asm>";
  if (baseAddress % 4 !== 0) {
    throw new Error(`${filename}: base address ${hexAddr(baseAddress)} must be 4-byte aligned`);
  }

  const localSymbols: Record<string, number> = {};
  const stmts: ParsedC674xStmt[] = [];
  let pc = baseAddress;

  const lines = sourceText.split(/\r?\n/);
  for (let idx = 0; idx < lines.length; idx++) {
    const lineno = idx + 1;
    const where = `${filename}:${lineno}`;
    let line = stripComment(lines[idx]);
    if (!line) continue;

    // Handle labels (may be followed by code on the same line)
    while (true) {
      const lm = LABEL_RE.exec(line);
      if (!lm) break;
      const lbl = lm[1];
      if (Object.hasOwn(localSymbols, lbl)) {
        throw new Error(`${where}: duplicate label ${JSON.stringify(lbl)}`);
      }
      if (stmts.length > 0 && stmts[stmts.length - 1].parallelSelf) {
        throw new Error(
          `${where}: cannot branch to a label inside a parallel execute packet`,
        );
      }
      localSymbols[lbl] = pc;
      line = lm[2].trim();
      if (!line) break;
    }
    if (!line) continue;

    // Directives
    if (line.startsWith(".")) {
      const [rawDirective, arg] = splitFirstWhitespace(line);
      const directive = rawDirective.toLowerCase();
      if (directive === ".text" || directive === ".global" || directive === ".globl") {
        continue;
      }
      if (
        (directive === ".align" || directive === ".word") &&
        stmts.length > 0 &&
        stmts[stmts.length - 1].parallelSelf
      ) {
        throw new Error(`${where}: trailing '||' cannot precede ${directive}`);
      }
      if (directive === ".align") {
        if (!arg) {
          throw new Error(`${where}: .align requires a power-of-2 byte alignment`);
        }
        const align = parseIntLiteral(arg);
        if (align === null || align < 4 || (align & (align - 1)) !== 0) {
          throw new Error(`${where}: .align ${arg} must be a power of 2 >= 4`);
        }
        const rem = pc % align;
        if (rem !== 0) {
          const padBytes = align - rem;
          for (let i = 0; i < padBytes / 4; i++) {
            stmts.push({
              lineno,
              address: pc,
              kind: "pad",
              text: "NOP",
              parallelPrev: false,
              parallelSelf: false,
            });
            pc += 4;
          }
        }
        continue;
      }
      if (directive === ".word") {
        const items = splitOperands(arg);
        if (items.length === 0) {
          throw new Error(`${where}: .word requires at least one expression`);
        }
        for (const item of items) {
          stmts.push({
            lineno,
            address: pc,
            kind: "word",
            text: item,
            parallelPrev: false,
            parallelSelf: false,
          });
          pc += 4;
        }
        continue;
      }
      throw new Error(`${where}: unsupported directive ${JSON.stringify(directive)}`);
    }

    let parallelPrev = false;
    if (line.startsWith("||")) {
      parallelPrev = true;
      line = line.slice(2).trim();
      if (!line) throw new Error(`${where}: stray '||' without instruction`);
      if (stmts.length === 0 || stmts[stmts.length - 1].kind !== "insn") {
        throw new Error(`${where}: leading '||' has no preceding instruction`);
      }
      if (Object.values(localSymbols).some(addr => addr === pc)) {
        throw new Error(
          `${where}: cannot branch to a label inside a parallel execute packet`,
        );
      }
      stmts[stmts.length - 1].parallelSelf = true;
    }

    let parallelSelf = false;
    if (line.endsWith("||")) {
      parallelSelf = true;
      line = line.slice(0, -2).trim();
      if (!line) throw new Error(`${where}: stray trailing '||' without instruction`);
    }

    stmts.push({
      lineno,
      address: pc,
      kind: "insn",
      text: line,
      parallelPrev,
      parallelSelf,
    });
    pc += 4;
  }

  return { stmts, localSymbols };
}

/** Assemble C674x `.s` source into uncompressed 32-bit LE words at `baseAddress`. */
export function assembleC674x(
  sourceText: string,
  baseAddress: number,
  options?: {
    readonly symbols?: Readonly<Record<string, number>> | null;
    readonly filename?: string;
  },
): AssembledObject {
  const filename = options?.filename ?? "<asm>";
  const { stmts, localSymbols } = parseC674xSource(sourceText, baseAddress, { filename });

  const allSymbols: Record<string, number> = { ...(options?.symbols ?? {}) };
  for (const [name, addr] of Object.entries(localSymbols)) {
    if (Object.hasOwn(allSymbols, name) && allSymbols[name] !== addr) {
      throw new Error(
        `${filename}: label ${JSON.stringify(name)} collides with external symbol ${hexAddr(allSymbols[name])}`,
      );
    }
    allSymbols[name] = addr;
  }

  const out = new Uint8Array(stmts.length * 4);
  const view = new DataView(out.buffer);
  const assembled: AssembledInsn[] = [];

  for (let sIdx = 0; sIdx < stmts.length; sIdx++) {
    const stmt = stmts[sIdx];
    const where = `${filename}:${stmt.lineno}`;

    if (stmt.kind === "pad") {
      view.setUint32(sIdx * 4, 0, true);
      assembled.push({
        address: stmt.address,
        word: 0,
        lineno: stmt.lineno,
        mnemonic: "NOP",
        isData: false,
        branchTarget: null,
        branchKind: null,
        nopCycles: 1,
        parallel: false,
      });
      continue;
    }

    if (stmt.kind === "word") {
      const val = evalExpr(stmt.text, allSymbols, where) >>> 0;
      view.setUint32(sIdx * 4, val, true);
      assembled.push({
        address: stmt.address,
        word: val,
        lineno: stmt.lineno,
        mnemonic: ".word",
        isData: true,
        branchTarget: null,
        branchKind: null,
        nopCycles: 1,
        parallel: false,
      });
      continue;
    }

    let text = stmt.text;
    let pred: readonly [number, number] | null = null;
    const pm = PRED_RE.exec(text);
    if (pm) {
      const predKey = pm[1].toUpperCase();
      if (!Object.hasOwn(PREDICATES, predKey)) {
        throw new Error(`${where}: invalid predicate [${pm[1]}]`);
      }
      pred = PREDICATES[predKey];
      text = pm[2].trim();
    }

    const [mnemonicRaw, rest] = splitFirstWhitespace(text);
    if (!mnemonicRaw) throw new Error(`${where}: missing instruction mnemonic`);
    const [op, rawUnit] = parseUnit(mnemonicRaw);
    let unit = rawUnit;
    const operands = rest ? splitOperands(rest) : [];
    const pbit = stmt.parallelSelf ? 1 : 0;

    let branchTarget: number | null = null;
    let branchKind: DspBranchKind | null = null;
    let nopCycles = 1;
    let word: number;

    if (op === "NOP") {
      if (pred !== null || unit !== null) {
        throw new Error(`${where}: NOP cannot take a predicate or functional unit`);
      }
      let count: number;
      if (operands.length === 0) {
        count = 1;
      } else if (operands.length === 1) {
        count = evalExpr(operands[0], allSymbols, where);
      } else {
        throw new Error(`${where}: NOP expects 0 or 1 operand`);
      }
      if (count < 1 || count > 9) {
        throw new Error(`${where}: NOP count ${count} must be in 1..9`);
      }
      if (count > 1 && pbit) {
        throw new Error(`${where}: multi-cycle NOP ${count} cannot set parallel bit`);
      }
      word = (((count - 1) << 13) | pbit) >>> 0;
      nopCycles = count;
    } else if (op === "IDLE") {
      if (pred !== null || unit !== null || operands.length > 0 || pbit) {
        throw new Error(
          `${where}: IDLE takes no predicate, unit, operands, or parallel bit`,
        );
      }
      word = 0x0001e000;
    } else if (op === "MVK" || op === "MVKL") {
      if (operands.length !== 2) throw new Error(`${where}: ${op} expects 2 operands`);
      const val = evalExpr(operands[0], allSymbols, where);
      const [dstSide, dst] = parseReg(operands[1], where);
      if (unit === null || unit === "S1" || unit === "S2") {
        const uSide = unit === null ? dstSide : unit === "S1" ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: ${operands[1]} mismatches .${unit}`);
        }
        if (op === "MVK" && (val < -32768 || val > 65535)) {
          throw new Error(`${where}: MVK.S immediate ${val} out of 16-bit range`);
        }
        const cst16 = val & 0xffff;
        word =
          (encodePred(pred) | (dst << 23) | (cst16 << 7) | 0x28 | (uSide << 1) | pbit) >>>
          0;
      } else if (op === "MVK" && (unit === "L1" || unit === "L2")) {
        const uSide = unit === "L1" ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: ${operands[1]} mismatches .${unit}`);
        }
        const scst5 = checkSigned(val, 5, where);
        word =
          (encodePred(pred) | (dst << 23) | (scst5 << 18) | 0xa358 | (uSide << 1) | pbit) >>>
          0;
      } else if (op === "MVK" && (unit === "D1" || unit === "D2")) {
        const uSide = unit === "D1" ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: ${operands[1]} mismatches .${unit}`);
        }
        const scst5 = checkSigned(val, 5, where);
        word =
          (encodePred(pred) | (dst << 23) | (scst5 << 13) | 0x0040 | (uSide << 1) | pbit) >>>
          0;
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for ${op}`);
      }
    } else if (op === "MVKH") {
      if (operands.length !== 2) throw new Error(`${where}: MVKH expects 2 operands`);
      const val = evalExpr(operands[0], allSymbols, where);
      const [dstSide, dst] = parseReg(operands[1], where);
      let uSide: number;
      if (unit !== null) {
        if (unit !== "S1" && unit !== "S2") {
          throw new Error(`${where}: MVKH requires .S1 or .S2, got .${unit}`);
        }
        uSide = unit === "S1" ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: ${operands[1]} mismatches .${unit}`);
        }
      } else {
        uSide = dstSide;
      }
      const hi16 = ((val >>> 0) >>> 16) & 0xffff;
      word =
        (encodePred(pred) | (dst << 23) | (hi16 << 7) | 0x68 | (uSide << 1) | pbit) >>> 0;
    } else if (
      op === "LDHU" ||
      op === "LDH" ||
      op === "LDW" ||
      op === "LDBU" ||
      op === "STW" ||
      op === "STH" ||
      op === "STB"
    ) {
      word = encodeMem(op, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "AND") {
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x7b, 0x7a, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x1f, 0x1e, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("AND", operands, unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for AND`);
      }
    } else if (op === "SHL") {
      word = encodeShiftS(0x0ce0, 0x0ca0, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "SHR") {
      word = encodeShiftS(0x0de0, 0x0da0, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "SHRU") {
      word = encodeShiftS(0x09e0, 0x09a0, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "OR") {
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x7f, 0x7e, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x1b, 0x1a, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("OR", operands, unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for OR`);
      }
    } else if (op === "ADD") {
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x03, 0x02, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x07, 0x06, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("ADD", operands, unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for ADD`);
      }
    } else if (op === "SUB") {
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x07, 0x06, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x17, 0x16, operands, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("SUB", operands, unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for SUB`);
      }
    } else if (op === "CMPEQ") {
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: CMPEQ requires .L1 or .L2, got .${unit}`);
      }
      word = encodeAluL(0x53, 0x52, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "CMPGT") {
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: CMPGT requires .L1 or .L2, got .${unit}`);
      }
      word = encodeAluL(0x47, 0x46, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "CMPGTU") {
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: CMPGTU requires .L1 or .L2, got .${unit}`);
      }
      word = encodeAluL(0x4f, 0x4e, operands, unit, pred, pbit, allSymbols, where, true);
    } else if (op === "CMPLT") {
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: CMPLT requires .L1 or .L2, got .${unit}`);
      }
      word = encodeAluL(0x57, 0x56, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "CMPLTU") {
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: CMPLTU requires .L1 or .L2, got .${unit}`);
      }
      word = encodeAluL(0x5f, 0x5e, operands, unit, pred, pbit, allSymbols, where, true);
    } else if (op === "MV") {
      if (operands.length !== 2 || !operands.every(isReg)) {
        throw new Error(`${where}: MV expects 2 register operands`);
      }
      const mvOps = ["0", operands[0], operands[1]];
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x7f, 0x7e, mvOps, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x1b, 0x1a, mvOps, unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("OR", mvOps, unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for MV`);
      }
    } else if (op === "ADDSP" || op === "SUBSP") {
      if (operands.length !== 3 || !operands.every(isReg)) {
        throw new Error(`${where}: ${op} expects 3 register operands`);
      }
      if (unit !== null && !unit.startsWith("L")) {
        throw new Error(`${where}: ${op} requires .L1/.L2, got .${unit}`);
      }
      const opReg = op === "ADDSP" ? 0x10 : 0x11;
      word = encodeAluL(opReg, opReg, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "RCPSP" || op === "RSQRSP") {
      if (operands.length !== 2 || !operands.every(isReg)) {
        throw new Error(`${where}: ${op} expects 2 register operands`);
      }
      const [s2Side, s2] = parseReg(operands[0], where);
      const [dstSide, dst] = parseReg(operands[1], where);
      let uSide: number;
      if (unit !== null) {
        if (unit !== "S1" && unit !== "S2" && unit !== "S1X" && unit !== "S2X") {
          throw new Error(`${where}: ${op} requires .S1/.S2, got .${unit}`);
        }
        uSide = unit.startsWith("S1") ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: destination ${operands[1]} mismatches .${unit}`);
        }
      } else {
        uSide = dstSide;
      }
      const xbit = s2Side !== uSide ? 1 : 0;
      if (unit !== null && unit.endsWith("X") && xbit === 0) {
        throw new Error(`${where}: .${unit} specified but src2 is on the same side`);
      }
      const base = op === "RCPSP" ? 0x0f60 : 0x0fa0;
      word =
        (encodePred(pred) |
          (dst << 23) |
          (s2 << 18) |
          (xbit << 12) |
          base |
          (uSide << 1) |
          pbit) >>>
        0;
    } else if (op === "INTSP") {
      if (operands.length !== 2 || !operands.every(isReg)) {
        throw new Error(`${where}: INTSP expects 2 register operands`);
      }
      const [s2Side, s2] = parseReg(operands[0], where);
      const [dstSide, dst] = parseReg(operands[1], where);
      let uSide: number;
      if (unit !== null) {
        if (unit !== "L1" && unit !== "L2" && unit !== "L1X" && unit !== "L2X") {
          throw new Error(`${where}: INTSP requires .L1/.L2, got .${unit}`);
        }
        uSide = unit.startsWith("L1") ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: destination ${operands[1]} mismatches .${unit}`);
        }
      } else {
        uSide = dstSide;
      }
      const xbit = s2Side !== uSide ? 1 : 0;
      if (unit !== null && unit.endsWith("X") && xbit === 0) {
        throw new Error(`${where}: .${unit} specified but src2 is on the same side`);
      }
      word =
        (encodePred(pred) |
          (dst << 23) |
          (s2 << 18) |
          (xbit << 12) |
          0x0958 |
          (uSide << 1) |
          pbit) >>>
        0;
    } else if (op === "MPYSP") {
      if (operands.length !== 3 || !operands.every(isReg)) {
        throw new Error(`${where}: MPYSP expects 3 register operands`);
      }
      const [s1Side, s1] = parseReg(operands[0], where);
      const [s2Side, s2] = parseReg(operands[1], where);
      const [dstSide, dst] = parseReg(operands[2], where);
      let uSide: number;
      if (unit !== null) {
        if (unit !== "M1" && unit !== "M2" && unit !== "M1X" && unit !== "M2X") {
          throw new Error(`${where}: MPYSP requires .M1/.M2, got .${unit}`);
        }
        uSide = unit.startsWith("M1") ? 0 : 1;
        if (uSide !== dstSide) {
          throw new Error(`${where}: destination ${operands[2]} mismatches .${unit}`);
        }
      } else {
        uSide = dstSide;
      }
      if (s1Side !== uSide) {
        throw new Error(`${where}: src1 ${operands[0]} must be on .M unit side`);
      }
      const xbit = s2Side !== uSide ? 1 : 0;
      if (unit !== null && unit.endsWith("X") && xbit === 0) {
        throw new Error(`${where}: .${unit} specified but src2 is on the same side`);
      }
      word =
        (encodePred(pred) |
          (dst << 23) |
          (s2 << 18) |
          (s1 << 13) |
          (xbit << 12) |
          0x0e00 |
          (uSide << 1) |
          pbit) >>>
        0;
    } else if (op === "CMPGTSP" || op === "CMPLTSP") {
      if (operands.length !== 3 || !operands.every(isReg)) {
        throw new Error(`${where}: ${op} expects 3 register operands`);
      }
      if (unit === null) {
        const [dstSide] = parseReg(operands[2], where);
        unit = dstSide === 0 ? "S1" : "S2";
      } else if (!unit.startsWith("S")) {
        throw new Error(`${where}: ${op} requires .S1 or .S2, got .${unit}`);
      }
      const opReg = op === "CMPGTSP" ? 0x39 : 0x3a;
      word = encodeAluS(opReg, opReg, operands, unit, pred, pbit, allSymbols, where);
    } else if (op === "ZERO") {
      if (operands.length !== 1) throw new Error(`${where}: ZERO expects 1 register operand`);
      const reg = operands[0];
      if (unit === null || unit.startsWith("L")) {
        word = encodeAluL(0x07, 0x06, [reg, reg, reg], unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("S")) {
        word = encodeAluS(0x17, 0x16, [reg, reg, reg], unit, pred, pbit, allSymbols, where);
      } else if (unit.startsWith("D")) {
        word = encodeAluD("SUB", [reg, reg, reg], unit, pred, pbit, allSymbols, where);
      } else {
        throw new Error(`${where}: unsupported unit .${unit} for ZERO`);
      }
    } else if (op === "CALLP") {
      if (pred !== null) throw new Error(`${where}: CALLP is unconditional only`);
      let targetExpr: string;
      let uSide: number;
      if (operands.length === 1) {
        targetExpr = operands[0];
        uSide = unit === "S1" ? 0 : 1;
      } else if (operands.length === 2) {
        targetExpr = operands[0];
        const [retSide, retNum] = parseReg(operands[1], where);
        if (retNum !== 3) {
          throw new Error(
            `${where}: CALLP return register must be A3 or B3, got ${JSON.stringify(operands[1])}`,
          );
        }
        uSide = retSide;
        if (unit !== null && unit !== (uSide === 0 ? "S1" : "S2")) {
          throw new Error(
            `${where}: CALLP.${unit} mismatches return register ${operands[1]}`,
          );
        }
      } else {
        throw new Error(`${where}: CALLP expects target [, A3|B3]`);
      }
      if (unit !== null && unit !== "S1" && unit !== "S2") {
        throw new Error(`${where}: CALLP requires .S1 or .S2, got .${unit}`);
      }
      const target = evalExpr(targetExpr, allSymbols, where);
      const disp = branchDisp(stmt.address, target, 21, where);
      word = (0x10000000 | (disp << 7) | 0x10 | (uSide << 1) | pbit) >>> 0;
      branchTarget = target;
      branchKind = "callp";
    } else if (op === "B") {
      if (operands.length !== 1) {
        throw new Error(`${where}: B expects 1 operand (target or register)`);
      }
      if (isReg(operands[0])) {
        if (unit !== null && unit !== "S2" && unit !== "S2X") {
          throw new Error(`${where}: register B requires .S2, got .${unit}`);
        }
        const [rSide, rNum] = parseReg(operands[0], where);
        const xbit = rSide === 0 ? 1 : 0;
        word = (encodePred(pred) | (rNum << 18) | (xbit << 12) | 0x0362 | pbit) >>> 0;
        branchKind = "b_reg";
      } else {
        if (unit !== null && unit !== "S1" && unit !== "S2") {
          throw new Error(`${where}: B requires .S1 or .S2, got .${unit}`);
        }
        const uSide = unit === "S2" ? 1 : 0;
        const target = evalExpr(operands[0], allSymbols, where);
        const disp = branchDisp(stmt.address, target, 21, where);
        word = (encodePred(pred) | (disp << 7) | 0x10 | (uSide << 1) | pbit) >>> 0;
        branchTarget = target;
        branchKind = "b";
      }
    } else if (op === "BNOP") {
      if (operands.length !== 2) throw new Error(`${where}: BNOP expects target/reg, count`);
      const count = evalExpr(operands[1], allSymbols, where);
      if (count < 0 || count > 5) {
        throw new Error(`${where}: BNOP count ${count} must be in 0..5`);
      }
      if (isReg(operands[0])) {
        if (unit !== null && unit !== "S2" && unit !== "S2X") {
          throw new Error(`${where}: register BNOP requires .S2, got .${unit}`);
        }
        const [rSide, rNum] = parseReg(operands[0], where);
        const xbit = rSide === 0 ? 1 : 0;
        word =
          (encodePred(pred) |
            (1 << 23) |
            (rNum << 18) |
            (count << 13) |
            (xbit << 12) |
            0x0362 |
            pbit) >>>
          0;
        branchKind = "bnop_reg";
      } else {
        if (unit !== null && unit !== "S1" && unit !== "S2") {
          throw new Error(`${where}: BNOP requires .S1 or .S2, got .${unit}`);
        }
        const uSide = unit === "S2" ? 1 : 0;
        const target = evalExpr(operands[0], allSymbols, where);
        const disp = branchDisp(stmt.address, target, 12, where);
        word =
          (encodePred(pred) |
            (disp << 16) |
            (count << 13) |
            0x0120 |
            (uSide << 1) |
            pbit) >>>
          0;
        branchTarget = target;
        branchKind = "bnop";
      }
      nopCycles = 1 + count;
    } else {
      throw new Error(`${where}: unsupported C674x instruction ${JSON.stringify(op)}`);
    }

    view.setUint32(sIdx * 4, word, true);
    assembled.push({
      address: stmt.address,
      word,
      lineno: stmt.lineno,
      mnemonic: op,
      isData: false,
      branchTarget,
      branchKind,
      nopCycles,
      parallel: stmt.parallelSelf,
    });
  }

  const insnAddrs = new Set<number>();
  const packetEntryAddrs = new Set<number>();
  let inParallel = false;
  for (const insn of assembled) {
    if (insn.isData) {
      inParallel = false;
      continue;
    }
    insnAddrs.add(insn.address);
    if (!inParallel) packetEntryAddrs.add(insn.address);
    inParallel = insn.parallel;
  }

  return {
    baseAddress,
    endAddress: baseAddress + out.length,
    data: out,
    symbols: localSymbols,
    instructions: assembled,
    insnAddrs,
    packetEntryAddrs,
  };
}
