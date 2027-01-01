/** Static safety auditor, CFG abstract interpreter, and linker for C674x DSP patches. */

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { assembleC674x, encodeDspHook, parseC674xSource } from "./asm.ts";
import {
  type AssembledInsn,
  type AssembledObject,
  DSP_DVS_NOR_WRITERS,
  DSP_DVS_STATE_END,
  DSP_DVS_STATE_START,
  DSP_L2_RESERVED_LOW_END,
  DSP_TWO_SECTOR_CEILING,
  type DspAuditCfgResult,
  type DspLinkResult,
  type DspTargetSpec,
  EMIFA_CS2_END,
  EMIFA_CS2_START,
  EMIFA_DVS_NOR_START,
  FT891_SCOPE_DAT_SIZE,
  L2_RAM_BASE,
  L2_RAM_END,
  type Region,
  STOCK_DSP_DAT_SIZE,
  hexAddr,
} from "./types.ts";

/** Pack register `(side, regNum)` into 0..63 for value-equal Map/Set keys. */
function regKey(side: number, regNum: number): number {
  return (side << 5) | (regNum & 0x1f);
}

function regLabel(key: number): string {
  const side = (key >>> 5) & 1;
  const num = key & 0x1f;
  return `${side === 0 ? "A" : "B"}${num}`;
}

function signExtend(value: number, bits: number): number {
  if (bits === 32) return value | 0;
  const sign = 1 << (bits - 1);
  return (value & (sign - 1)) - (value & sign);
}

/** Detect any MVKL+MVKH pair constructing a forbidden EMIFA CS2 NOR flash address. */
export function findEmifaReferences(
  assembled: AssembledObject,
  options?: { readonly allowDvsNorReads?: boolean },
): Array<[number, number]> {
  const allowDvsNorReads = options?.allowDvsNorReads ?? false;
  const hits: Array<[number, number]> = [];
  const limit = allowDvsNorReads ? EMIFA_DVS_NOR_START : EMIFA_CS2_END;
  const lows = new Map<number, [number, number]>();

  for (const insn of assembled.instructions) {
    if (insn.isData) continue;
    const w = insn.word;
    const op62 = (w >>> 2) & 0x1f;
    const side = (w >>> 1) & 1;
    const dst = (w >>> 23) & 0x1f;
    const key = regKey(side, dst);
    if (op62 === 0x0a) {
      // MVK / MVKL .S
      lows.set(key, [insn.address, (w >>> 7) & 0xffff]);
    } else if (op62 === 0x1a) {
      // MVKH .S
      const hi16 = (w >>> 7) & 0xffff;
      const lo16 = lows.get(key)?.[1] ?? 0;
      const full = ((hi16 << 16) | lo16) >>> 0;
      if (full >= EMIFA_CS2_START && full < limit) {
        hits.push([insn.address, full]);
      }
    }
  }
  return hits;
}

/** Detect direct branches/calls or MVKL+MVKH references targeting DVS NOR writers. */
export function findDvsNorWriterCalls(assembled: AssembledObject): Array<[number, number]> {
  const hits: Array<[number, number]> = [];
  const lows = new Map<number, number>();

  for (const insn of assembled.instructions) {
    if (insn.isData) continue;
    if (insn.branchTarget !== null && DSP_DVS_NOR_WRITERS.has(insn.branchTarget)) {
      hits.push([insn.address, insn.branchTarget]);
    }
    const w = insn.word;
    const op62 = (w >>> 2) & 0x1f;
    const side = (w >>> 1) & 1;
    const dst = (w >>> 23) & 0x1f;
    const key = regKey(side, dst);
    if (op62 === 0x0a) {
      // MVK / MVKL .S
      lows.set(key, (w >>> 7) & 0xffff);
    } else if (op62 === 0x1a) {
      // MVKH .S
      const hi16 = (w >>> 7) & 0xffff;
      const lo16 = lows.get(key) ?? 0;
      const full = ((hi16 << 16) | lo16) >>> 0;
      if (DSP_DVS_NOR_WRITERS.has(full)) {
        hits.push([insn.address, full]);
      }
    }
  }
  return hits;
}

const PRED_CREG_TO_REG: ReadonlyMap<number, number> = new Map([
  [1, regKey(1, 0)], // B0
  [2, regKey(1, 1)], // B1
  [3, regKey(1, 2)], // B2
  [4, regKey(0, 1)], // A1
  [5, regKey(0, 2)], // A2
  [6, regKey(0, 0)], // A0
]);

const LOAD_MNEMONICS: ReadonlySet<string> = new Set(["LDW", "LDHU", "LDH", "LDBU"]);
const FP4_MNEMONICS: ReadonlySet<string> = new Set(["INTSP", "MPYSP", "ADDSP", "SUBSP"]);

type WritePort = "L1" | "L2" | "S1" | "S2" | "M1" | "M2" | "D1" | "D2" | "T1" | "T2";

interface WritePortUse {
  readonly port: WritePort;
  readonly writeOffset: number;
}

function writePortLabel(port: WritePort): string {
  return port.startsWith("T") ? `${port} load` : `.${port}`;
}

/**
 * Return the C674x register-file write port and retirement cycle offset (TI SPRUFE8B)
 * for an instruction that writes a general-purpose register, or `null` if it writes none.
 *
 * Note: Load instructions (`LD*`) write through the dedicated `T1`/`T2` load data path
 * at E5 (`writeOffset = 4`), NOT the `.D1`/`.D2` ALU write port (`writeOffset = 0`).
 */
function insnWritePort(insn: AssembledInsn): WritePortUse | null {
  if (insn.isData) return null;
  const op = insn.mnemonic;
  if (
    op === "NOP" ||
    op === "IDLE" ||
    op === "B" ||
    op === "BNOP" ||
    op === "STW" ||
    op === "STH" ||
    op === "STB"
  ) {
    return null;
  }
  const w = insn.word;
  const side = (w >>> 1) & 1;
  const unitNum = side === 0 ? "1" : "2";

  if (LOAD_MNEMONICS.has(op)) {
    return { port: `T${unitNum}` as WritePort, writeOffset: 4 };
  }
  if (op === "MPYSP") {
    return { port: `M${unitNum}` as WritePort, writeOffset: 3 };
  }
  if (op === "INTSP" || op === "ADDSP" || op === "SUBSP") {
    return { port: `L${unitNum}` as WritePort, writeOffset: 3 };
  }
  if (
    op === "CMPEQ" ||
    op === "CMPGT" ||
    op === "CMPGTU" ||
    op === "CMPLT" ||
    op === "CMPLTU"
  ) {
    return { port: `L${unitNum}` as WritePort, writeOffset: 0 };
  }
  if (
    op === "CALLP" ||
    op === "MVKL" ||
    op === "MVKH" ||
    op === "SHL" ||
    op === "SHR" ||
    op === "SHRU" ||
    op === "CMPGTSP" ||
    op === "CMPLTSP" ||
    op === "RCPSP" ||
    op === "RSQRSP"
  ) {
    return { port: `S${unitNum}` as WritePort, writeOffset: 0 };
  }
  if (op === "MVK") {
    if (((w >>> 2) & 0x1f) === 0x0a) return { port: `S${unitNum}` as WritePort, writeOffset: 0 };
    if ((w & 0x3fffc) === 0xa358) return { port: `L${unitNum}` as WritePort, writeOffset: 0 };
    if ((w & 0x1ffc) === 0x0040) return { port: `D${unitNum}` as WritePort, writeOffset: 0 };
    return null;
  }
  if (
    op === "ADD" ||
    op === "SUB" ||
    op === "AND" ||
    op === "OR" ||
    op === "MV" ||
    op === "ZERO"
  ) {
    const dMask13 = w & 0x1ffc;
    const dMask12 = w & 0x0ffc;
    if (
      dMask13 === 0x0840 ||
      dMask13 === 0x08c0 ||
      dMask13 === 0x0940 ||
      dMask13 === 0x09c0 ||
      dMask12 === 0x08b0 ||
      dMask12 === 0x08f0 ||
      dMask12 === 0x09b0 ||
      dMask12 === 0x09f0
    ) {
      return { port: `D${unitNum}` as WritePort, writeOffset: 0 };
    }
    if ((w & 0x1c) === 0x18) return { port: `L${unitNum}` as WritePort, writeOffset: 0 };
    if ((w & 0x3c) === 0x20) return { port: `S${unitNum}` as WritePort, writeOffset: 0 };
    return null;
  }
  return null;
}

interface WriteReservation {
  readonly insn: AssembledInsn;
  readonly predReg: number | null;
  readonly predZ: number;
  readonly predIntact: boolean;
}

type WritePipeState = Map<string, WriteReservation[]>;

function makeWriteReservation(insn: AssembledInsn): WriteReservation {
  const creg = (insn.word >>> 29) & 0x7;
  const predZ = (insn.word >>> 28) & 1;
  const predReg = PRED_CREG_TO_REG.get(creg) ?? null;
  return {
    insn,
    predReg,
    predZ,
    predIntact: predReg !== null,
  };
}

function areMutuallyExclusiveWrites(a: WriteReservation, b: WriteReservation): boolean {
  return (
    a.predIntact &&
    b.predIntact &&
    a.predReg !== null &&
    a.predReg === b.predReg &&
    a.predZ !== b.predZ
  );
}

function mergeReservation(list: WriteReservation[], item: WriteReservation): boolean {
  for (let i = 0; i < list.length; i++) {
    if (list[i].insn.address === item.insn.address) {
      if (list[i].predIntact && !item.predIntact) {
        list[i] = { ...list[i], predIntact: false };
        return true;
      }
      return false;
    }
  }
  list.push(item);
  return true;
}

function cloneWritePipe(state: ReadonlyMap<string, readonly WriteReservation[]>): WritePipeState {
  const out: WritePipeState = new Map();
  for (const [k, list] of state) {
    out.set(k, list.slice());
  }
  return out;
}

function stepWritePortPacket(
  pkt: readonly AssembledInsn[],
  incoming: ReadonlyMap<string, readonly WriteReservation[]>,
  advanceCycles: number,
  patchName: string,
  errorMap: Map<string, string>,
): WritePipeState {
  const combined = cloneWritePipe(incoming);
  for (const insn of pkt) {
    const use = insnWritePort(insn);
    if (use === null) continue;
    const key = `${use.port}:${use.writeOffset}`;
    const cur = makeWriteReservation(insn);
    const existing = combined.get(key);
    if (existing !== undefined) {
      for (const prev of existing) {
        if (areMutuallyExclusiveWrites(prev, cur)) continue;
        const errKey = `${prev.insn.address}:${insn.address}:${use.port}`;
        if (!errorMap.has(errKey)) {
          errorMap.set(
            errKey,
            `${patchName} @ ${hexAddr(insn.address)}: ${insn.mnemonic} collides on ${writePortLabel(use.port)} write port ` +
              `with ${prev.insn.mnemonic} at ${hexAddr(prev.insn.address)} (both retire on the same cycle)`,
          );
        }
      }
      mergeReservation(existing, cur);
    } else {
      combined.set(key, [cur]);
    }
  }

  // Track any register written during [0, advanceCycles) so in-flight predicated
  // reservations lose mutual-exclusion guarantees if their predicate register changes.
  const clobberedRegs = new Set<number>();
  for (const [key, list] of combined) {
    const rem = Number.parseInt(key.slice(key.indexOf(":") + 1), 10);
    if (rem < advanceCycles) {
      for (const res of list) {
        const dst = insnDstReg(res.insn);
        if (dst !== null) clobberedRegs.add(dst);
      }
    }
  }

  const next: WritePipeState = new Map();
  for (const [key, list] of combined) {
    const sep = key.indexOf(":");
    const port = key.slice(0, sep);
    const rem = Number.parseInt(key.slice(sep + 1), 10) - advanceCycles;
    if (rem < 0) continue;
    const nextKey = `${port}:${rem}`;
    let bucket = next.get(nextKey);
    if (!bucket) {
      bucket = [];
      next.set(nextKey, bucket);
    }
    for (const res of list) {
      const predIntact = res.predIntact && res.predReg !== null && !clobberedRegs.has(res.predReg);
      mergeReservation(bucket, predIntact === res.predIntact ? res : { ...res, predIntact });
    }
  }
  return next;
}

function checkWritePortHazards(
  packets: readonly (readonly AssembledInsn[])[],
  fallthroughNext: readonly (number | null)[],
  addrToPkt: ReadonlyMap<number, number>,
  inStates: readonly (RegState | null)[],
  seedPkts: readonly number[],
  patchName: string,
): string[] {
  const pipeIn: Array<WritePipeState | null> = Array.from({ length: packets.length }, () => null);
  const visitedDelaySlots = new Set<number>();
  const worklist: number[] = [];
  const inWorklist = new Set<number>();
  const errorMap = new Map<string, string>();

  const enqueuePipe = (
    pIdx: number | null,
    incoming: ReadonlyMap<string, readonly WriteReservation[]>,
  ): void => {
    if (pIdx === null || pIdx < 0 || pIdx >= packets.length) return;
    const cur = pipeIn[pIdx];
    if (cur === null) {
      pipeIn[pIdx] = cloneWritePipe(incoming);
      if (!inWorklist.has(pIdx)) {
        worklist.push(pIdx);
        inWorklist.add(pIdx);
      }
      return;
    }
    let changed = false;
    for (const [k, list] of incoming) {
      let bucket = cur.get(k);
      if (!bucket) {
        cur.set(k, list.slice());
        changed = true;
      } else {
        for (const item of list) {
          if (mergeReservation(bucket, item)) changed = true;
        }
      }
    }
    if (changed && !inWorklist.has(pIdx)) {
      worklist.push(pIdx);
      inWorklist.add(pIdx);
    }
  };

  const drainWorklist = (): void => {
    while (worklist.length > 0) {
      const pIdx = worklist.shift()!;
      inWorklist.delete(pIdx);
      const pkt = packets[pIdx];
      const prePipe = pipeIn[pIdx]!;

      const hasCallp = pkt.some(insn => insn.branchKind === "callp");
      const hasIdle = pkt.some(insn => insn.mnemonic === "IDLE");
      const branches = pkt.filter(
        insn =>
          insn.branchKind === "b" ||
          insn.branchKind === "b_reg" ||
          insn.branchKind === "bnop" ||
          insn.branchKind === "bnop_reg",
      );

      if (hasCallp || hasIdle) {
        // Check same-cycle collision on CALLP/parallel writes; CALLP (5 internal delay
        // slots + callee return) and IDLE drain all in-flight write-port reservations.
        const drained = stepWritePortPacket(pkt, prePipe, 6, patchName, errorMap);
        for (const callp of pkt) {
          if (callp.branchKind === "callp" && callp.branchTarget !== null) {
            const calleePkt = addrToPkt.get(callp.branchTarget);
            if (calleePkt !== undefined) enqueuePipe(calleePkt, drained);
          }
        }
        enqueuePipe(fallthroughNext[pIdx], drained);
        continue;
      }

      if (branches.length === 0) {
        let pktCycles = 1;
        for (const insn of pkt) {
          if (insn.nopCycles > pktCycles) pktCycles = insn.nopCycles;
        }
        const afterP = stepWritePortPacket(pkt, prePipe, pktCycles, patchName, errorMap);
        enqueuePipe(fallthroughNext[pIdx], afterP);
        continue;
      }

      let anyUnconditional = false;
      for (const branch of branches) {
        const isUncond = ((branch.word >>> 29) & 0x7) === 0;
        if (isUncond) anyUnconditional = true;

        let curPipe = stepWritePortPacket(pkt, prePipe, branch.nopCycles, patchName, errorMap);
        let k = fallthroughNext[pIdx];
        let cycles = Math.max(0, branch.nopCycles - 1);
        while (k !== null && cycles < 5) {
          visitedDelaySlots.add(k);
          const slotPkt = packets[k];
          let slotCycles = 1;
          for (const i of slotPkt) {
            if (i.nopCycles > slotCycles) slotCycles = i.nopCycles;
          }
          curPipe = stepWritePortPacket(slotPkt, curPipe, slotCycles, patchName, errorMap);
          cycles += slotCycles;
          k = fallthroughNext[k];
        }

        if (branch.branchTarget !== null) {
          const targetPkt = addrToPkt.get(branch.branchTarget);
          if (targetPkt !== undefined) enqueuePipe(targetPkt, curPipe);
        } else if (branch.branchKind === "b_reg" || branch.branchKind === "bnop_reg") {
          const preRegState = inStates[pIdx];
          if (preRegState !== null) {
            const rNum = (branch.word >>> 18) & 0x1f;
            const rSide = ((branch.word >>> 12) & 1) ? 0 : 1;
            const regTargets = preRegState.get(regKey(rSide, rNum)) ?? null;
            if (regTargets !== null) {
              for (const tgt of regTargets.ints) {
                const tgtPkt = addrToPkt.get(tgt);
                if (tgtPkt !== undefined) enqueuePipe(tgtPkt, curPipe);
              }
            }
          }
        }
      }

      if (!anyUnconditional) {
        // Per TI SPRUFE8B (BNOP), a predicated BNOP still executes its specified NOP
        // cycles even when the branch is not taken; only the branch itself is conditional.
        let fallthroughCycles = 1;
        for (const insn of pkt) {
          if (insn.nopCycles > fallthroughCycles) fallthroughCycles = insn.nopCycles;
        }
        const afterFallthrough = stepWritePortPacket(
          pkt,
          prePipe,
          fallthroughCycles,
          patchName,
          errorMap,
        );
        enqueuePipe(fallthroughNext[pIdx], afterFallthrough);
      }
    }
  };

  for (const seed of seedPkts) enqueuePipe(seed, new Map());
  drainWorklist();

  // Also sweep any unvisited packets (e.g., standalone helper snippets in unit tests),
  // excluding delay-slot packets already executed by a branch walker so we do not invent
  // spurious fall-through past an unconditional branch.
  for (let i = 0; i < packets.length; i++) {
    if (pipeIn[i] === null && !visitedDelaySlots.has(i)) {
      enqueuePipe(i, new Map());
      drainWorklist();
    }
  }

  return [...errorMap.values()];
}

const DST_REG_MNEMONICS: ReadonlySet<string> = new Set([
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
]);

const ALU_SRC_MNEMONICS: ReadonlySet<string> = new Set([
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
]);

const L_UNIT_REG_OPS: ReadonlySet<number> = new Set([
  0x03, 0x07, 0x47, 0x4f, 0x53, 0x57, 0x5f, 0x7b, 0x7f,
]);

const S_UNIT_REG_OPS: ReadonlySet<number> = new Set([0x07, 0x17, 0x1b, 0x1f, 0x39, 0x3a]);

function insnDstReg(insn: AssembledInsn): number | null {
  if (insn.isData) return null;
  const w = insn.word;
  const side = (w >>> 1) & 1;
  if (DST_REG_MNEMONICS.has(insn.mnemonic)) {
    return regKey(side, (w >>> 23) & 0x1f);
  }
  if (insn.mnemonic === "CALLP") {
    return regKey(side, 3);
  }
  return null;
}

function insnSrcRegs(insn: AssembledInsn): Set<number> {
  const regs = new Set<number>();
  if (insn.isData) return regs;
  const w = insn.word;
  const side = (w >>> 1) & 1;
  const creg = (w >>> 29) & 0x7;
  const predReg = PRED_CREG_TO_REG.get(creg);
  if (predReg !== undefined) regs.add(predReg);

  const op = insn.mnemonic;
  if (op === "MVKH") {
    regs.add(regKey(side, (w >>> 23) & 0x1f));
  } else if (op === "STW" || op === "STB" || op === "STH") {
    regs.add(regKey((w >>> 7) & 1, (w >>> 18) & 0x1f));
    regs.add(regKey(side, (w >>> 23) & 0x1f));
  } else if (LOAD_MNEMONICS.has(op)) {
    regs.add(regKey((w >>> 7) & 1, (w >>> 18) & 0x1f));
  } else if (insn.branchKind === "b_reg" || insn.branchKind === "bnop_reg") {
    regs.add(regKey(((w >>> 12) & 1) ? 0 : 1, (w >>> 18) & 0x1f));
  } else if (op === "INTSP" || op === "RCPSP" || op === "RSQRSP") {
    const s2 = (w >>> 18) & 0x1f;
    const xbit = (w >>> 12) & 1;
    regs.add(regKey(side ^ xbit, s2));
  } else if (op === "MPYSP" || op === "ADDSP" || op === "SUBSP") {
    const s2 = (w >>> 18) & 0x1f;
    const s1 = (w >>> 13) & 0x1f;
    const xbit = (w >>> 12) & 1;
    regs.add(regKey(side ^ xbit, s2));
    regs.add(regKey(side, s1));
  } else if (op === "SHL" || op === "SHR" || op === "SHRU") {
    const s2 = (w >>> 18) & 0x1f;
    const s1 = (w >>> 13) & 0x1f;
    const xbit = (w >>> 12) & 1;
    regs.add(regKey(side ^ xbit, s2));
    const opMask = w & 0x0ffc;
    if (opMask === 0x09e0 || opMask === 0x0ce0 || opMask === 0x0de0) {
      regs.add(regKey(side, s1));
    }
  } else if (ALU_SRC_MNEMONICS.has(op)) {
    const s2 = (w >>> 18) & 0x1f;
    const s1 = (w >>> 13) & 0x1f;
    const xbit = (w >>> 12) & 1;
    const s2Side = side ^ xbit;
    const dMask13 = w & 0x1ffc;
    const dMask12 = w & 0x0ffc;
    if (dMask13 === 0x0940 || dMask13 === 0x09c0) {
      regs.add(regKey(side, s2));
    } else if (dMask13 === 0x0840 || dMask13 === 0x08c0) {
      regs.add(regKey(side, s2));
      regs.add(regKey(side, s1));
    } else if (dMask12 === 0x08b0 || dMask12 === 0x09b0) {
      regs.add(regKey(s2Side, s2));
      regs.add(regKey(side, s1));
    } else if (dMask12 === 0x08f0 || dMask12 === 0x09f0) {
      regs.add(regKey(s2Side, s2));
    } else if ((w & 0x1c) === 0x18) {
      regs.add(regKey(s2Side, s2));
      if (L_UNIT_REG_OPS.has((w >>> 5) & 0x7f)) regs.add(regKey(side, s1));
    } else if ((w & 0x3c) === 0x20) {
      regs.add(regKey(s2Side, s2));
      if (S_UNIT_REG_OPS.has((w >>> 6) & 0x3f)) regs.add(regKey(side, s1));
    }
  }
  return regs;
}

function checkLoadDelayHazards(
  packets: readonly (readonly AssembledInsn[])[],
  fallthroughNext: readonly (number | null)[],
  patchName: string,
): string[] {
  const errors: string[] = [];
  for (let pIdx = 0; pIdx < packets.length; pIdx++) {
    const pkt = packets[pIdx];
    for (let loadPos = 0; loadPos < pkt.length; loadPos++) {
      const insn = pkt[loadPos];
      let delaySlots: number;
      let kindLabel: string;
      if (LOAD_MNEMONICS.has(insn.mnemonic)) {
        delaySlots = 4;
        kindLabel = "load";
      } else if (FP4_MNEMONICS.has(insn.mnemonic)) {
        delaySlots = 3;
        kindLabel = "4-cycle FP";
      } else {
        continue;
      }
      const dst = insnDstReg(insn);
      if (dst === null) continue;
      const label = regLabel(dst);

      for (let otherPos = 0; otherPos < pkt.length; otherPos++) {
        if (otherPos !== loadPos && insnDstReg(pkt[otherPos]) === dst) {
          errors.push(
            `${patchName} @ ${hexAddr(insn.address)}: ${pkt[otherPos].mnemonic} writes ${kindLabel} destination ` +
              `${label} in same execute packet as ${insn.mnemonic}`,
          );
        }
      }

      let k = fallthroughNext[pIdx];
      let cycles = 0;
      let hitHazard = false;
      while (k !== null && cycles < delaySlots) {
        const slotPkt = packets[k];
        for (const slot of slotPkt) {
          if (
            slot.mnemonic === "B" ||
            slot.mnemonic === "BNOP" ||
            slot.mnemonic === "CALLP" ||
            slot.mnemonic === "IDLE"
          ) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: ${slot.mnemonic} at ${hexAddr(slot.address)} ` +
                `inside ${insn.mnemonic}'s ${delaySlots} ${kindLabel} delay slots`,
            );
            hitHazard = true;
            break;
          }
          if (insnDstReg(slot) === dst) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: ${slot.mnemonic} at ${hexAddr(slot.address)} ` +
                `overwrites ${kindLabel} destination ${label} inside ${insn.mnemonic}'s ${delaySlots} ${kindLabel} delay slots`,
            );
            hitHazard = true;
            break;
          }
          if (insnSrcRegs(slot).has(dst)) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: ${slot.mnemonic} at ${hexAddr(slot.address)} ` +
                `reads ${kindLabel} destination ${label} inside ${insn.mnemonic}'s ${delaySlots} ${kindLabel} delay slots`,
            );
            hitHazard = true;
            break;
          }
        }
        if (hitHazard) break;
        let pktCycles = 1;
        for (const s of slotPkt) {
          if (s.nopCycles > pktCycles) pktCycles = s.nopCycles;
        }
        cycles += pktCycles;
        k = fallthroughNext[k];
      }
      if (!hitHazard && cycles < delaySlots) {
        errors.push(
          `${patchName} @ ${hexAddr(insn.address)}: ${insn.mnemonic} has only ${cycles}/${delaySlots} ` +
            `${kindLabel} delay-slot cycles before end of cave`,
        );
      }
    }
  }
  return errors;
}

const MAX_TRACKED_REG_VALUES = 64;
const MAX_ARG_BUF_STRIDE = 31;

const ALLOWED_WRITABLE_ARG_REGS: Readonly<Record<string, number>> = {
  A4: regKey(0, 4),
  B4: regKey(1, 4),
  A6: regKey(0, 6),
  B6: regKey(1, 6),
  A8: regKey(0, 8),
  B8: regKey(1, 8),
  A13: regKey(0, 13),
};

interface AddrRange {
  readonly lo: number;
  readonly hi: number;
}

/**
 * Value-equal register abstraction set mirroring `frozenset[_RegVal]` in Python.
 * `null` represents TOP (unknown / saturated).
 */
interface RegValSet {
  readonly ints: ReadonlySet<number>;
  readonly ranges: readonly AddrRange[]; // deduplicated by (lo, hi); collapsed to 1 on join
  readonly hasReturnAddr: boolean;
  readonly hasArgBuf: boolean;
}

const EMPTY_VAL_SET: RegValSet = {
  ints: new Set<number>(),
  ranges: [],
  hasReturnAddr: false,
  hasArgBuf: false,
};

function singletonInt(val: number): RegValSet {
  return {
    ints: new Set([val >>> 0]),
    ranges: [],
    hasReturnAddr: false,
    hasArgBuf: false,
  };
}

function singletonRange(lo: number, hi: number): RegValSet {
  return {
    ints: new Set(),
    ranges: [{ lo, hi }],
    hasReturnAddr: false,
    hasArgBuf: false,
  };
}

const VAL_ZERO: RegValSet = singletonInt(0);
const VAL_BOOL: RegValSet = {
  ints: new Set([0, 1]),
  ranges: [],
  hasReturnAddr: false,
  hasArgBuf: false,
};
const VAL_RETURN_ADDR: RegValSet = {
  ints: new Set(),
  ranges: [],
  hasReturnAddr: true,
  hasArgBuf: false,
};
const VAL_ARG_BUF: RegValSet = {
  ints: new Set(),
  ranges: [],
  hasReturnAddr: false,
  hasArgBuf: true,
};

function valSetSize(s: RegValSet): number {
  return s.ints.size + s.ranges.length + (s.hasReturnAddr ? 1 : 0) + (s.hasArgBuf ? 1 : 0);
}

function isExactZeroSet(s: RegValSet | null): boolean {
  return (
    s !== null &&
    !s.hasReturnAddr &&
    !s.hasArgBuf &&
    s.ranges.length === 0 &&
    s.ints.size === 1 &&
    s.ints.has(0)
  );
}

function isPureInts(s: RegValSet): boolean {
  return !s.hasReturnAddr && !s.hasArgBuf && s.ranges.length === 0;
}

function valSetEqual(a: RegValSet, b: RegValSet): boolean {
  if (
    a.hasReturnAddr !== b.hasReturnAddr ||
    a.hasArgBuf !== b.hasArgBuf ||
    a.ints.size !== b.ints.size ||
    a.ranges.length !== b.ranges.length
  ) {
    return false;
  }
  for (const v of a.ints) {
    if (!b.ints.has(v)) return false;
  }
  for (let i = 0; i < a.ranges.length; i++) {
    if (a.ranges[i].lo !== b.ranges[i].lo || a.ranges[i].hi !== b.ranges[i].hi) {
      return false;
    }
  }
  return true;
}

function joinValSets(a: RegValSet | null, b: RegValSet | null): RegValSet | null {
  if (a === null || b === null) return null;
  const hasReturnAddr = a.hasReturnAddr || b.hasReturnAddr;
  const hasArgBuf = a.hasArgBuf || b.hasArgBuf;

  if (a.ranges.length > 0 || b.ranges.length > 0) {
    let lo = Infinity;
    let hi = -Infinity;
    for (const v of a.ints) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    for (const v of b.ints) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    for (const r of a.ranges) {
      if (r.lo < lo) lo = r.lo;
      if (r.hi > hi) hi = r.hi;
    }
    for (const r of b.ranges) {
      if (r.lo < lo) lo = r.lo;
      if (r.hi > hi) hi = r.hi;
    }
    const merged: RegValSet = {
      ints: new Set(),
      ranges: [{ lo, hi }],
      hasReturnAddr,
      hasArgBuf,
    };
    return valSetSize(merged) > MAX_TRACKED_REG_VALUES ? null : merged;
  }

  const ints = new Set<number>(a.ints);
  for (const v of b.ints) ints.add(v);
  const merged: RegValSet = { ints, ranges: [], hasReturnAddr, hasArgBuf };
  return valSetSize(merged) > MAX_TRACKED_REG_VALUES ? null : merged;
}

function bitCover(hi: number): number {
  if (hi <= 0) return 0;
  return 2 ** (32 - Math.clz32(hi >>> 0)) - 1;
}

interface BinopOptions {
  readonly opKind?: "add" | "or" | "and" | "shl" | "shru";
  readonly preserveIdentityZero?: boolean;
  readonly argBufStrideRhs?: boolean;
  readonly argBufStrideLhs?: boolean;
}

function binopSets(
  lhs: RegValSet | null,
  rhs: RegValSet | null,
  fn: (a: number, b: number) => number,
  options: BinopOptions = {},
): RegValSet | null {
  const { opKind, preserveIdentityZero, argBufStrideRhs, argBufStrideLhs } = options;

  if (preserveIdentityZero) {
    if (isExactZeroSet(lhs) && rhs !== null) return rhs;
    if (isExactZeroSet(rhs) && lhs !== null) return lhs;
  }

  if (opKind === "and") {
    if (lhs === null && rhs !== null && isPureInts(rhs) && rhs.ints.size > 0) {
      let maxMask = 0;
      for (const m of rhs.ints) {
        if (m < 0 || m > 0xffff) return null;
        if (m > maxMask) maxMask = m;
      }
      return singletonRange(0, maxMask);
    }
    if (rhs === null && lhs !== null && isPureInts(lhs) && lhs.ints.size > 0) {
      let maxMask = 0;
      for (const m of lhs.ints) {
        if (m < 0 || m > 0xffff) return null;
        if (m > maxMask) maxMask = m;
      }
      return singletonRange(0, maxMask);
    }
  }

  if (lhs === null || rhs === null || lhs.hasReturnAddr || rhs.hasReturnAddr) {
    return null;
  }

  const lhsHasArg = lhs.hasArgBuf;
  const rhsHasArg = rhs.hasArgBuf;
  if (lhsHasArg && rhsHasArg) return null;

  let outHasArgBuf = false;
  if (lhsHasArg) {
    if (
      !argBufStrideRhs ||
      !isPureInts(rhs) ||
      ![...rhs.ints].every(b => b >= 0 && b <= MAX_ARG_BUF_STRIDE)
    ) {
      return null;
    }
    outHasArgBuf = true;
  }
  if (rhsHasArg) {
    if (
      !argBufStrideLhs ||
      !isPureInts(lhs) ||
      ![...lhs.ints].every(a => a >= 0 && a <= MAX_ARG_BUF_STRIDE)
    ) {
      return null;
    }
    outHasArgBuf = true;
  }

  const outInts = new Set<number>();
  const outRanges = new Map<string, AddrRange>();
  const totalCount = (): number => outInts.size + outRanges.size + (outHasArgBuf ? 1 : 0);

  const addRange = (lo: number, hi: number): boolean => {
    outRanges.set(`${lo}:${hi}`, { lo, hi });
    return totalCount() <= MAX_TRACKED_REG_VALUES;
  };

  for (const a of lhs.ints) {
    for (const b of rhs.ints) {
      outInts.add(fn(a, b) >>> 0);
      if (totalCount() > MAX_TRACKED_REG_VALUES) return null;
    }
    for (const b of rhs.ranges) {
      if (opKind === "add") {
        const lo = a + b.lo;
        const hi = a + b.hi;
        if (lo < 0 || lo > hi || hi > 0xffffffff) return null;
        if (!addRange(lo, hi)) return null;
      } else if (opKind === "or") {
        if (((a & bitCover(b.hi)) >>> 0) === 0) {
          if (!addRange((a | b.lo) >>> 0, (a | b.hi) >>> 0)) return null;
        } else {
          return null;
        }
      } else if (opKind === "and") {
        if (a >= 0 && a <= 0xffff) {
          if (!addRange(0, Math.min(b.hi, a))) return null;
        } else {
          return null;
        }
      } else {
        return null;
      }
    }
  }

  for (const a of lhs.ranges) {
    if (rhs.ranges.length > 0) return null;
    for (const b of rhs.ints) {
      if (opKind === "add") {
        const lo = a.lo + b;
        const hi = a.hi + b;
        if (lo < 0 || lo > hi || hi > 0xffffffff) return null;
        if (!addRange(lo, hi)) return null;
      } else if (opKind === "or") {
        if (((b & bitCover(a.hi)) >>> 0) === 0) {
          if (!addRange((b | a.lo) >>> 0, (b | a.hi) >>> 0)) return null;
        } else {
          return null;
        }
      } else if (opKind === "and") {
        if (b >= 0 && b <= 0xffff) {
          if (!addRange(0, Math.min(a.hi, b))) return null;
        } else {
          return null;
        }
      } else if (opKind === "shl") {
        if (b >= 0 && b <= 16) {
          const factor = 2 ** b;
          const lo = a.lo * factor;
          const hi = a.hi * factor;
          if (hi <= 0xffffffff) {
            if (!addRange(lo, hi)) return null;
          } else {
            return null;
          }
        } else {
          return null;
        }
      } else if (opKind === "shru") {
        if (b >= 0 && b <= 31) {
          if (!addRange(a.lo >>> b, a.hi >>> b)) return null;
        } else {
          return null;
        }
      } else {
        return null;
      }
    }
  }

  const ranges = [...outRanges.values()].sort((x, y) => x.lo - y.lo || x.hi - y.hi);
  return {
    ints: outInts,
    ranges,
    hasReturnAddr: false,
    hasArgBuf: outHasArgBuf,
  };
}

type RegState = Map<number, RegValSet>;

function stepDvsPacket(
  packet: readonly AssembledInsn[],
  preState: ReadonlyMap<number, RegValSet>,
): {
  readonly nextState: RegState;
  readonly callEntry: RegState;
  readonly hits: Array<[number, number | null]>;
} {
  const hits: Array<[number, number | null]> = [];
  const pendingWrites = new Map<number, Array<[RegValSet | null, boolean]>>();
  let clearCallerSaved = false;

  const queueWrite = (key: number, val: RegValSet | null, predicated: boolean): void => {
    let list = pendingWrites.get(key);
    if (!list) {
      list = [];
      pendingWrites.set(key, list);
    }
    list.push([val, predicated]);
  };

  for (const insn of packet) {
    const w = insn.word;
    const side = (w >>> 1) & 1;
    const dst = (w >>> 23) & 0x1f;
    const dstKey = regKey(side, dst);
    const predicated = ((w >>> 29) & 0x7) !== 0;
    const op = insn.mnemonic;

    if (op === "STW" || op === "STB" || op === "STH") {
      const opBits = w & 0x7c;
      const scale = opBits === 0x34 ? 1 : opBits === 0x54 ? 2 : 4;
      const baseSide = (w >>> 7) & 1;
      const baseNum = (w >>> 18) & 0x1f;
      const offset = (w >>> 13) & 0x1f;
      const mode = (w >>> 9) & 0xf;
      const baseVals = preState.get(regKey(baseSide, baseNum)) ?? null;
      if (baseVals === null) {
        hits.push([insn.address, null]);
      } else {
        if (baseVals.hasReturnAddr) hits.push([insn.address, null]);
        if (baseVals.hasArgBuf && mode === 0 && offset !== 0) {
          hits.push([insn.address, null]);
        }
        const delta =
          mode === 0xa || mode === 0xb ? 0 : (mode & 1) ? offset * scale : -(offset * scale);
        const sortedInts = [...baseVals.ints].sort((a, b) => a - b);
        for (const baseVal of sortedInts) {
          const effStart = (baseVal + delta) >>> 0;
          const effEnd = effStart + scale;
          if (
            (effStart < DSP_DVS_STATE_END && effEnd > DSP_DVS_STATE_START) ||
            (effStart < EMIFA_CS2_END && effEnd > EMIFA_CS2_START)
          ) {
            hits.push([insn.address, effStart]);
          }
        }
        for (const rng of baseVals.ranges) {
          const effLo = rng.lo + delta;
          const effHi = rng.hi + delta + scale;
          if (effLo < 0 || effHi > 0x100000000) {
            hits.push([insn.address, null]);
          } else if (
            (effLo < DSP_DVS_STATE_END && effHi > DSP_DVS_STATE_START) ||
            (effLo < EMIFA_CS2_END && effHi > EMIFA_CS2_START)
          ) {
            const hitAddr =
              effLo < EMIFA_CS2_END && effHi > EMIFA_CS2_START
                ? Math.max(effLo, EMIFA_CS2_START)
                : Math.max(effLo, DSP_DVS_STATE_START);
            hits.push([insn.address, hitAddr]);
          }
        }
      }
      continue;
    }

    if (op === "MVK" || op === "MVKL") {
      let newVal: RegValSet | null;
      if (((w >>> 2) & 0x1f) === 0x0a) {
        newVal = singletonInt(signExtend((w >>> 7) & 0xffff, 16) >>> 0);
      } else if ((w & 0x3fffc) === 0xa358) {
        newVal = singletonInt(signExtend((w >>> 18) & 0x1f, 5) >>> 0);
      } else if ((w & 0x1ffc) === 0x0040) {
        newVal = singletonInt(signExtend((w >>> 13) & 0x1f, 5) >>> 0);
      } else {
        newVal = null;
      }
      queueWrite(dstKey, newVal, predicated);
      continue;
    }

    if (op === "MVKH") {
      const hi16 = (w >>> 7) & 0xffff;
      const curVals = preState.get(dstKey) ?? null;
      let newVal: RegValSet | null;
      if (
        curVals === null ||
        curVals.hasReturnAddr ||
        curVals.hasArgBuf ||
        curVals.ranges.length > 0
      ) {
        newVal = null;
      } else {
        const ints = new Set<number>();
        for (const cur of curVals.ints) {
          ints.add(((hi16 << 16) | (cur & 0xffff)) >>> 0);
        }
        newVal = { ints, ranges: [], hasReturnAddr: false, hasArgBuf: false };
      }
      queueWrite(dstKey, newVal, predicated);
      continue;
    }

    if (op === "ZERO") {
      queueWrite(dstKey, VAL_ZERO, predicated);
      continue;
    }

    if (op === "SHL" || op === "SHR" || op === "SHRU") {
      const s2 = (w >>> 18) & 0x1f;
      const s1 = (w >>> 13) & 0x1f;
      const xbit = (w >>> 12) & 1;
      const s2Side = side ^ xbit;
      const s2Vals = preState.get(regKey(s2Side, s2)) ?? null;
      const opMask = w & 0x0ffc;
      let newVal: RegValSet | null = null;
      if (opMask === 0x0ca0) {
        newVal = binopSets(s2Vals, singletonInt(s1), (a, b) => (a << b) >>> 0, {
          opKind: "shl",
        });
      } else if (opMask === 0x0ce0) {
        newVal = binopSets(
          s2Vals,
          preState.get(regKey(side, s1)) ?? null,
          (a, b) => ((b & 63) >= 32 ? 0 : (a << (b & 31)) >>> 0),
          { opKind: "shl" },
        );
      } else if (opMask === 0x09a0) {
        newVal = binopSets(s2Vals, singletonInt(s1), (a, b) => a >>> b, { opKind: "shru" });
      } else if (opMask === 0x09e0) {
        newVal = binopSets(
          s2Vals,
          preState.get(regKey(side, s1)) ?? null,
          (a, b) => ((b & 63) >= 32 ? 0 : a >>> (b & 31)),
          { opKind: "shru" },
        );
      } else if (opMask === 0x0da0) {
        newVal = binopSets(s2Vals, singletonInt(s1), (a, b) => ((a | 0) >> b) >>> 0);
      }
      queueWrite(dstKey, newVal, predicated);
      continue;
    }

    if (op === "ADD" || op === "SUB" || op === "OR" || op === "MV" || op === "AND") {
      const s2 = (w >>> 18) & 0x1f;
      const s1 = (w >>> 13) & 0x1f;
      const xbit = (w >>> 12) & 1;
      const s2Side = side ^ xbit;
      const s1Side = side;
      let newVal: RegValSet | null = null;

      const dMask13 = w & 0x1ffc;
      const dMask12 = w & 0x0ffc;
      if (dMask13 === 0x0940) {
        newVal = binopSets(
          preState.get(regKey(side, s2)) ?? null,
          singletonInt(s1),
          (a, b) => (a + b) >>> 0,
          { opKind: "add", preserveIdentityZero: true, argBufStrideRhs: true },
        );
      } else if (dMask13 === 0x09c0) {
        newVal = binopSets(
          preState.get(regKey(side, s2)) ?? null,
          singletonInt(s1),
          (a, b) => (a - b) >>> 0,
        );
      } else if (dMask13 === 0x0840) {
        newVal = binopSets(
          preState.get(regKey(side, s2)) ?? null,
          preState.get(regKey(side, s1)) ?? null,
          (a, b) => (a + b) >>> 0,
          { opKind: "add", preserveIdentityZero: true },
        );
      } else if (dMask13 === 0x08c0) {
        newVal = binopSets(
          preState.get(regKey(side, s2)) ?? null,
          preState.get(regKey(side, s1)) ?? null,
          (a, b) => (a - b) >>> 0,
        );
      } else if (dMask12 === 0x08b0) {
        newVal = binopSets(
          preState.get(regKey(s1Side, s1)) ?? null,
          preState.get(regKey(s2Side, s2)) ?? null,
          (a, b) => (a | b) >>> 0,
          { opKind: "or", preserveIdentityZero: true },
        );
      } else if (dMask12 === 0x08f0) {
        const imm = signExtend(s1, 5) >>> 0;
        newVal = binopSets(
          singletonInt(imm),
          preState.get(regKey(s2Side, s2)) ?? null,
          (a, b) => (a | b) >>> 0,
          { opKind: "or", preserveIdentityZero: true },
        );
      } else if (dMask12 === 0x09b0) {
        newVal = binopSets(
          preState.get(regKey(s1Side, s1)) ?? null,
          preState.get(regKey(s2Side, s2)) ?? null,
          (a, b) => (a & b) >>> 0,
          { opKind: "and" },
        );
      } else if (dMask12 === 0x09f0) {
        const imm = signExtend(s1, 5) >>> 0;
        newVal = binopSets(
          singletonInt(imm),
          preState.get(regKey(s2Side, s2)) ?? null,
          (a, b) => (a & b) >>> 0,
          { opKind: "and" },
        );
      } else if ((w & 0x1c) === 0x18) {
        const lOp = (w >>> 5) & 0x7f;
        const scst5 = signExtend(s1, 5) >>> 0;
        const s2Vals = preState.get(regKey(s2Side, s2)) ?? null;
        const s1Vals = preState.get(regKey(s1Side, s1)) ?? null;
        if (lOp === 0x03) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a + b) >>> 0, {
            opKind: "add",
            preserveIdentityZero: true,
          });
        } else if (lOp === 0x02) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a + b) >>> 0, {
            opKind: "add",
            preserveIdentityZero: true,
            argBufStrideLhs: true,
          });
        } else if (lOp === 0x07) {
          newVal =
            s1Side === s2Side && s1 === s2
              ? VAL_ZERO
              : binopSets(s1Vals, s2Vals, (a, b) => (a - b) >>> 0);
        } else if (lOp === 0x06) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a - b) >>> 0);
        } else if (lOp === 0x7f) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a | b) >>> 0, {
            opKind: "or",
            preserveIdentityZero: true,
          });
        } else if (lOp === 0x7e) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a | b) >>> 0, {
            opKind: "or",
            preserveIdentityZero: true,
          });
        } else if (lOp === 0x7b) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a & b) >>> 0, { opKind: "and" });
        } else if (lOp === 0x7a) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a & b) >>> 0, {
            opKind: "and",
          });
        }
      } else if ((w & 0x3c) === 0x20) {
        const sOp = (w >>> 6) & 0x3f;
        const scst5 = signExtend(s1, 5) >>> 0;
        const s2Vals = preState.get(regKey(s2Side, s2)) ?? null;
        const s1Vals = preState.get(regKey(s1Side, s1)) ?? null;
        if (sOp === 0x07) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a + b) >>> 0, {
            opKind: "add",
            preserveIdentityZero: true,
          });
        } else if (sOp === 0x06) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a + b) >>> 0, {
            opKind: "add",
            preserveIdentityZero: true,
            argBufStrideLhs: true,
          });
        } else if (sOp === 0x17) {
          newVal =
            s1Side === s2Side && s1 === s2
              ? VAL_ZERO
              : binopSets(s1Vals, s2Vals, (a, b) => (a - b) >>> 0);
        } else if (sOp === 0x16) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a - b) >>> 0);
        } else if (sOp === 0x1b) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a | b) >>> 0, {
            opKind: "or",
            preserveIdentityZero: true,
          });
        } else if (sOp === 0x1a) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a | b) >>> 0, {
            opKind: "or",
            preserveIdentityZero: true,
          });
        } else if (sOp === 0x1f) {
          newVal = binopSets(s1Vals, s2Vals, (a, b) => (a & b) >>> 0, { opKind: "and" });
        } else if (sOp === 0x1e) {
          newVal = binopSets(singletonInt(scst5), s2Vals, (a, b) => (a & b) >>> 0, {
            opKind: "and",
          });
        }
      }
      queueWrite(dstKey, newVal, predicated);
      continue;
    }

    if (
      op === "CMPEQ" ||
      op === "CMPGT" ||
      op === "CMPGTU" ||
      op === "CMPLT" ||
      op === "CMPLTU" ||
      op === "CMPGTSP" ||
      op === "CMPLTSP"
    ) {
      queueWrite(dstKey, VAL_BOOL, predicated);
      continue;
    }

    if (
      LOAD_MNEMONICS.has(op) ||
      FP4_MNEMONICS.has(op) ||
      op === "RCPSP" ||
      op === "RSQRSP"
    ) {
      queueWrite(dstKey, null, predicated);
      continue;
    }

    if (op === "CALLP") {
      clearCallerSaved = true;
      continue;
    }
  }

  const nextState: RegState = new Map(preState);
  for (const [key, writes] of pendingWrites) {
    const allPredicated = writes.every(([, pred]) => pred);
    let combined: RegValSet | null = allPredicated
      ? (preState.get(key) ?? null)
      : EMPTY_VAL_SET;
    for (const [vals] of writes) {
      combined = joinValSets(combined, vals);
    }
    if (combined === null) {
      nextState.delete(key);
    } else {
      nextState.set(key, combined);
    }
  }

  const callEntry: RegState = new Map(nextState);

  if (clearCallerSaved) {
    for (const regSide of [0, 1]) {
      for (let regNum = 0; regNum < 10; regNum++) {
        nextState.delete(regKey(regSide, regNum));
      }
    }
  }

  return { nextState, callEntry, hits };
}

function addHit(
  map: Map<string, readonly [number, number | null]>,
  addr: number,
  target: number | null,
): void {
  map.set(`${addr}:${target === null ? "null" : target}`, [addr, target]);
}

function sortHits(
  map: Map<string, readonly [number, number | null]>,
): Array<readonly [number, number | null]> {
  return [...map.values()].sort(
    (a, b) => a[0] - b[0] || (a[1] === null ? -1 : a[1]) - (b[1] === null ? -1 : b[1]),
  );
}

export interface AuditDspCfgOptions {
  readonly entryAddrs?: readonly number[] | null;
  readonly entrySeeds?: readonly (readonly [number, readonly number[]])[] | null;
  readonly allowedSymbols?: ReadonlySet<number> | null;
  readonly patchName?: string;
}

/** Run sound abstract interpretation over the combined C674x cave CFG. */
export function auditDspCfg(
  assembled: AssembledObject | readonly AssembledObject[],
  options: AuditDspCfgOptions = {},
): DspAuditCfgResult {
  const patchName = options.patchName ?? "<dsp>";
  const objs: readonly AssembledObject[] = Array.isArray(assembled)
    ? assembled
    : [assembled as AssembledObject];

  const packets: AssembledInsn[][] = [];
  const caveStarts: number[] = [];
  const placeRanges: Array<[number, number]> = objs.map(obj => [
    obj.baseAddress,
    obj.endAddress,
  ]);
  const dataAddrs = new Set<number>();
  for (const obj of objs) {
    for (const insn of obj.instructions) {
      if (insn.isData) dataAddrs.add(insn.address);
    }
  }

  for (const obj of objs) {
    const startPkt = packets.length;
    const insns = obj.instructions;
    let idx = 0;
    while (idx < insns.length) {
      if (insns[idx].isData) {
        idx++;
        continue;
      }
      const packet: AssembledInsn[] = [insns[idx]];
      while (insns[idx].parallel && idx + 1 < insns.length) {
        idx++;
        if (!insns[idx].isData) packet.push(insns[idx]);
      }
      idx++;
      packets.push(packet);
    }
    if (packets.length > startPkt) caveStarts.push(startPkt);
  }

  if (packets.length === 0) {
    return { storeHits: [], regBranchHits: [], loadHazardErrors: [], writePortHazardErrors: [] };
  }

  const addrToPkt = new Map<number, number>();
  for (let i = 0; i < packets.length; i++) {
    addrToPkt.set(packets[i][0].address, i);
  }
  const fallthroughNext: Array<number | null> = packets.map(
    pkt => addrToPkt.get(pkt[pkt.length - 1].address + 4) ?? null,
  );
  const loadHazardErrors = checkLoadDelayHazards(packets, fallthroughNext, patchName);

  const labeledSet = new Set<number>();
  for (const obj of objs) {
    for (const symAddr of Object.values(obj.symbols)) {
      const p = addrToPkt.get(symAddr);
      if (p !== undefined) labeledSet.add(p);
    }
  }
  const labeledPkts = [...labeledSet].sort((a, b) => a - b);

  const inStates: Array<RegState | null> = Array.from({ length: packets.length }, () => null);
  const worklist: number[] = [];
  const inWorklist = new Set<number>();

  const enqueue = (pIdx: number | null, incoming: ReadonlyMap<number, RegValSet>): void => {
    if (pIdx === null || pIdx < 0 || pIdx >= packets.length) return;
    const curState = inStates[pIdx];
    if (curState === null) {
      inStates[pIdx] = new Map(incoming);
      if (!inWorklist.has(pIdx)) {
        worklist.push(pIdx);
        inWorklist.add(pIdx);
      }
      return;
    }
    let changed = false;
    for (const key of [...curState.keys()]) {
      const joined = joinValSets(curState.get(key)!, incoming.get(key) ?? null);
      if (joined === null) {
        curState.delete(key);
        changed = true;
      } else if (!valSetEqual(joined, curState.get(key)!)) {
        curState.set(key, joined);
        changed = true;
      }
    }
    if (changed && !inWorklist.has(pIdx)) {
      worklist.push(pIdx);
      inWorklist.add(pIdx);
    }
  };

  const entryState: RegState = new Map([
    [regKey(0, 3), VAL_RETURN_ADDR],
    [regKey(1, 3), VAL_RETURN_ADDR],
  ]);

  let seeded = false;
  const seedPkts: number[] = [];
  if (options.entrySeeds && options.entrySeeds.length > 0) {
    for (const [addr, writableRegs] of options.entrySeeds) {
      const pIdx = addrToPkt.get(addr);
      if (pIdx === undefined) continue;
      const hookState: RegState = new Map(entryState);
      for (const rk of writableRegs) hookState.set(rk, VAL_ARG_BUF);
      enqueue(pIdx, hookState);
      seedPkts.push(pIdx);
      seeded = true;
    }
  } else if (options.entryAddrs && options.entryAddrs.length > 0) {
    for (const addr of options.entryAddrs) {
      const pIdx = addrToPkt.get(addr);
      if (pIdx !== undefined) {
        enqueue(pIdx, entryState);
        seedPkts.push(pIdx);
        seeded = true;
      }
    }
  }
  if (!seeded) {
    for (const seed of caveStarts) {
      enqueue(seed, entryState);
      seedPkts.push(seed);
    }
  }

  const storeHits = new Map<string, readonly [number, number | null]>();
  const regBranchHits = new Map<string, readonly [number, number | null]>();
  const allowedSymbols = options.allowedSymbols ?? null;

  while (worklist.length > 0) {
    const pIdx = worklist.shift()!;
    inWorklist.delete(pIdx);
    const pkt = packets[pIdx];
    const preState = inStates[pIdx]!;
    const { nextState: afterP, callEntry, hits: pHits } = stepDvsPacket(pkt, preState);
    for (const [a, t] of pHits) addHit(storeHits, a, t);

    for (const callp of pkt) {
      if (callp.branchKind === "callp" && callp.branchTarget !== null) {
        const calleePkt = addrToPkt.get(callp.branchTarget);
        if (calleePkt !== undefined) {
          const retSide = (callp.word >>> 1) & 1;
          const retKey = regKey(retSide, 3);
          const calleeIn: RegState = new Map(callEntry);
          calleeIn.delete(retKey);
          const nextIdx = fallthroughNext[pIdx];
          if (nextIdx !== null) {
            calleeIn.set(retKey, singletonInt(packets[nextIdx][0].address));
          }
          enqueue(calleePkt, calleeIn);
        }
      }
    }

    const branches = pkt.filter(
      insn =>
        insn.branchKind === "b" ||
        insn.branchKind === "b_reg" ||
        insn.branchKind === "bnop" ||
        insn.branchKind === "bnop_reg",
    );
    const nextAddr = pkt[pkt.length - 1].address + 4;
    if (branches.length === 0) {
      if (dataAddrs.has(nextAddr)) {
        addHit(regBranchHits, pkt[pkt.length - 1].address, nextAddr);
      } else {
        enqueue(fallthroughNext[pIdx], afterP);
      }
      continue;
    }

    let anyUnconditional = false;
    for (const branch of branches) {
      const isUncond = ((branch.word >>> 29) & 0x7) === 0;
      if (isUncond) anyUnconditional = true;

      let curState = afterP;
      let k = fallthroughNext[pIdx];
      let cycles = Math.max(0, branch.nopCycles - 1);
      while (k !== null && cycles < 5) {
        const stepped = stepDvsPacket(packets[k], curState);
        curState = stepped.nextState;
        for (const [a, t] of stepped.hits) addHit(storeHits, a, t);
        let pktCycles = 1;
        for (const i of packets[k]) {
          if (i.nopCycles > pktCycles) pktCycles = i.nopCycles;
        }
        cycles += pktCycles;
        k = fallthroughNext[k];
      }

      if (branch.branchTarget !== null) {
        const targetPkt = addrToPkt.get(branch.branchTarget);
        if (targetPkt !== undefined) enqueue(targetPkt, curState);
      } else if (branch.branchKind === "b_reg" || branch.branchKind === "bnop_reg") {
        const rNum = (branch.word >>> 18) & 0x1f;
        const rSide = ((branch.word >>> 12) & 1) ? 0 : 1;
        const regTargets = preState.get(regKey(rSide, rNum)) ?? null;
        if (regTargets !== null) {
          if (regTargets.hasArgBuf || regTargets.ranges.length > 0) {
            addHit(regBranchHits, branch.address, null);
          }
          const sortedInts = [...regTargets.ints].sort((a, b) => a - b);
          for (const tgt of sortedInts) {
            const tgtPkt = addrToPkt.get(tgt);
            if (tgtPkt !== undefined) {
              enqueue(tgtPkt, curState);
            } else if (
              DSP_DVS_NOR_WRITERS.has(tgt) ||
              (tgt >= EMIFA_CS2_START && tgt < EMIFA_CS2_END)
            ) {
              addHit(regBranchHits, branch.address, tgt);
            } else if (
              tgt % 4 !== 0 ||
              placeRanges.some(([lo, hi]) => lo <= tgt && tgt < hi) ||
              (allowedSymbols !== null && !allowedSymbols.has(tgt))
            ) {
              addHit(regBranchHits, branch.address, tgt);
            }
          }
        } else {
          addHit(regBranchHits, branch.address, null);
          for (const lp of labeledPkts) enqueue(lp, curState);
        }
      }
    }

    if (!anyUnconditional) {
      if (dataAddrs.has(nextAddr)) {
        addHit(regBranchHits, pkt[pkt.length - 1].address, nextAddr);
      } else {
        enqueue(fallthroughNext[pIdx], afterP);
      }
    }
  }

  const writePortHazardErrors = checkWritePortHazards(
    packets,
    fallthroughNext,
    addrToPkt,
    inStates,
    seedPkts,
    patchName,
  );

  return {
    storeHits: sortHits(storeHits),
    regBranchHits: sortHits(regBranchHits),
    loadHazardErrors,
    writePortHazardErrors,
  };
}

/** Detect stores writing or potentially writing `dsp_dvs_state` (0x11833300..0x11833327). */
export function findDvsStateWrites(
  assembled: AssembledObject | readonly AssembledObject[],
  options?: { readonly entryAddrs?: readonly number[] | null },
): readonly (readonly [number, number | null])[] {
  return auditDspCfg(assembled, { entryAddrs: options?.entryAddrs }).storeHits;
}

/** Assemble DSP `.s` places and encode DSP hooks without H8SX binutils. */
export function linkDspTarget(target: DspTargetSpec, rootDir: string): DspLinkResult {
  const assembledObjs: AssembledObject[] = [];
  const placedSymbols: Record<string, number> = {};
  const regions: Region[] = [];
  const placeSources: Array<readonly [DspTargetSpec["places"][number], string]> = [];

  for (const place of target.places) {
    if (place.sources.length !== 1 || !place.sources[0].endsWith(".s")) {
      throw new Error(
        `dsp place ${hexAddr(place.address)}: expected a single C674x .s source file`,
      );
    }
    const srcText = readFileSync(join(rootDir, place.sources[0]), "utf8");
    const { localSymbols } = parseC674xSource(srcText, place.address, {
      filename: place.sources[0],
    });
    for (const [sym, addr] of Object.entries(localSymbols)) {
      if (Object.hasOwn(target.symbols, sym)) {
        throw new Error(`${place.sources[0]}: ${sym} also defined as a stock symbol`);
      }
      if (Object.hasOwn(placedSymbols, sym)) {
        throw new Error(
          `${place.sources[0]}: duplicate placed symbol ${JSON.stringify(sym)}`,
        );
      }
      placedSymbols[sym] = addr;
    }
    placeSources.push([place, srcText]);
  }

  const combinedSymbols: Record<string, number> = { ...target.symbols, ...placedSymbols };

  for (const [place, srcText] of placeSources) {
    const obj = assembleC674x(srcText, place.address, {
      symbols: combinedSymbols,
      filename: place.sources[0],
    });
    assembledObjs.push(obj);
    if (place.size !== null && obj.data.length !== place.size) {
      throw new Error(
        `dsp place ${hexAddr(place.address)}: expected ${place.size} bytes, got ${obj.data.length}`,
      );
    }
    regions.push({
      address: place.address,
      data: obj.data,
      erased: place.over === "erased",
      expect: null,
    });
  }

  for (const hook of target.hooks) {
    if (!Object.hasOwn(placedSymbols, hook.symbol)) {
      throw new Error(
        `dsp hook ${hexAddr(hook.address)}: symbol ${JSON.stringify(hook.symbol)} not defined in any placed source`,
      );
    }
    const targetAddr = placedSymbols[hook.symbol];
    const expectParallel = hook.expect !== null ? Boolean(hook.expect[0] & 1) : null;
    const hookParallel = hook.parallel;
    if (
      hookParallel !== null &&
      expectParallel !== null &&
      hookParallel !== expectParallel
    ) {
      throw new Error(
        `dsp hook ${hexAddr(hook.address)}: parallel=${hookParallel} conflicts with expect word parallel bit (${expectParallel})`,
      );
    }
    const parallel =
      hookParallel !== null ? hookParallel : expectParallel !== null ? expectParallel : false;
    const data = encodeDspHook(hook.address, hook.insn, targetAddr, { parallel });
    regions.push({
      address: hook.address,
      data,
      erased: false,
      expect: hook.expect,
    });
  }

  return { regions, assembledObjs, placedSymbols };
}

export interface AuditDspTargetOptions {
  readonly patchName?: string;
  readonly maxStackedBytes?: number;
  readonly conflictsWithScope?: boolean;
}

/** Statically audit a `[target.dsp]` spec and its assembled C674x code. */
export function auditDspTarget(
  target: DspTargetSpec,
  rootDir: string,
  options: AuditDspTargetOptions = {},
): number {
  const patchName = options.patchName ?? "<dsp>";
  const maxStackedBytes = options.maxStackedBytes ?? DSP_TWO_SECTOR_CEILING;
  const conflictsWithScope = options.conflictsWithScope ?? false;

  const { regions, assembledObjs, placedSymbols } = linkDspTarget(target, rootDir);
  const errors: string[] = [];

  // 1. Check L2 bounds & alignment on places, hooks, and edits
  const allInsnAddrs = new Set<number>();
  const placeRanges: Array<[number, number]> = [];
  for (const obj of assembledObjs) {
    if (obj.baseAddress % 4 !== 0 || obj.data.length % 4 !== 0) {
      errors.push(
        `${patchName}: placed cave at ${hexAddr(obj.baseAddress)} (len ${obj.data.length}) is not 4-byte aligned`,
      );
    }
    if (obj.baseAddress < L2_RAM_BASE || obj.endAddress > L2_RAM_END) {
      errors.push(
        `${patchName}: placed cave [${hexAddr(obj.baseAddress)}, ${hexAddr(obj.endAddress)}) outside L2 RAM`,
      );
    } else if (obj.baseAddress < DSP_L2_RESERVED_LOW_END) {
      errors.push(
        `${patchName}: placed cave [${hexAddr(obj.baseAddress)}, ${hexAddr(obj.endAddress)}) ` +
          `overlaps reserved low L2 [${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
      );
    }
    if (obj.baseAddress < DSP_DVS_STATE_END && obj.endAddress > DSP_DVS_STATE_START) {
      errors.push(
        `${patchName}: placed cave [${hexAddr(obj.baseAddress)}, ${hexAddr(obj.endAddress)}) ` +
          `overlaps dsp_dvs_state [${hexAddr(DSP_DVS_STATE_START)}, ${hexAddr(DSP_DVS_STATE_END)})`,
      );
    }
    for (const addr of obj.packetEntryAddrs) allInsnAddrs.add(addr);
    placeRanges.push([obj.baseAddress, obj.endAddress]);
  }

  for (const edit of target.edits) {
    const end = edit.address + edit.data.length;
    if (edit.address % 4 !== 0 || edit.data.length % 4 !== 0) {
      errors.push(
        `${patchName}: DSP bytes edit at ${hexAddr(edit.address)} (len ${edit.data.length}) must be 4-byte aligned`,
      );
    }
    if (edit.address < L2_RAM_BASE || end > L2_RAM_END) {
      errors.push(
        `${patchName}: DSP bytes edit [${hexAddr(edit.address)}, ${hexAddr(end)}) outside L2 RAM`,
      );
    } else if (edit.address < DSP_L2_RESERVED_LOW_END) {
      errors.push(
        `${patchName}: DSP bytes edit [${hexAddr(edit.address)}, ${hexAddr(end)}) ` +
          `overlaps reserved low L2 [${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
      );
    }
    if (edit.address < DSP_DVS_STATE_END && end > DSP_DVS_STATE_START) {
      errors.push(
        `${patchName}: DSP bytes edit [${hexAddr(edit.address)}, ${hexAddr(end)}) ` +
          `writes dsp_dvs_state [${hexAddr(DSP_DVS_STATE_START)}, ${hexAddr(DSP_DVS_STATE_END)})`,
      );
    }
  }

  const allowedSymbols = new Set<number>(Object.values(target.symbols));
  let totalInsns = 0;
  const allowDvsNorReads = Boolean(target.allowDvsNorReads);

  const isDelayHazardInsn = (mnemonic: string): boolean =>
    mnemonic === "B" ||
    mnemonic === "BNOP" ||
    mnemonic === "CALLP" ||
    mnemonic === "IDLE" ||
    LOAD_MNEMONICS.has(mnemonic);

  for (const obj of assembledObjs) {
    const insns = obj.instructions;
    for (const i of insns) {
      if (!i.isData) totalInsns++;
    }
    if (insns.length > 0 && !insns[insns.length - 1].isData && insns[insns.length - 1].parallel) {
      errors.push(
        `${patchName} @ ${hexAddr(insns[insns.length - 1].address)}: trailing '||' at end of placed cave`,
      );
    }

    // 2. Non-compact packet safety: word 7 of every 32-byte fetch packet must NEVER have bits 31:28 == 0xE
    for (const insn of insns) {
      if ((insn.address & 0x1f) === 0x1c && (insn.word >>> 28) === 0xe) {
        errors.push(
          `${patchName} @ ${hexAddr(insn.address)}: word 7 has top nibble 0xE ` +
            "(would be decoded as a C64x+ compact fetch-packet header)",
        );
      }
    }

    // 3. Check no EMIFA CS2 NOR flash address references or DVS NOR writer calls
    for (const [addr, full] of findEmifaReferences(obj, { allowDvsNorReads })) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: constructs EMIFA NOR flash address ${hexAddr(full)}`,
      );
    }
    for (const [addr, tgt] of findDvsNorWriterCalls(obj)) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: calls/references forbidden DVS NOR writer ${hexAddr(tgt)}`,
      );
    }

    // 4. Branch / CALLP target bounds & 5-delay-slot safety
    for (let idx = 0; idx < insns.length; idx++) {
      const insn = insns[idx];
      if (insn.branchTarget !== null) {
        const tgt = insn.branchTarget;
        if (tgt % 4 !== 0) {
          errors.push(
            `${patchName} @ ${hexAddr(insn.address)}: branch target ${hexAddr(tgt)} is not 4-byte aligned`,
          );
        }
        const inPlace = placeRanges.some(([lo, hi]) => lo <= tgt && tgt < hi);
        if (inPlace) {
          if (!allInsnAddrs.has(tgt)) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: branch target ${hexAddr(tgt)} ` +
                "is not an instruction boundary inside cave",
            );
          }
        } else if (!allowedSymbols.has(tgt)) {
          errors.push(
            `${patchName} @ ${hexAddr(insn.address)}: ${insn.mnemonic} target ${hexAddr(tgt)} ` +
              "is neither in a placed cave nor declared in [target.dsp.symbols]",
          );
        }
      }

      if (
        insn.branchKind === "b" ||
        insn.branchKind === "b_reg" ||
        insn.branchKind === "bnop" ||
        insn.branchKind === "bnop_reg"
      ) {
        let j = idx;
        while (j < insns.length && insns[j].parallel) j++;
        j++;
        let cycles = Math.max(0, insn.nopCycles - 1);
        while (j < insns.length && cycles < 5) {
          const slot = insns[j];
          if (slot.isData) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: ${insn.mnemonic} delay slot reaches .word data at ${hexAddr(slot.address)}`,
            );
            break;
          }
          if (isDelayHazardInsn(slot.mnemonic)) {
            errors.push(
              `${patchName} @ ${hexAddr(insn.address)}: ${slot.mnemonic} at ${hexAddr(slot.address)} ` +
                `inside ${insn.mnemonic}'s 5 delay slots`,
            );
            break;
          }
          let pktCycles = slot.nopCycles;
          while (j < insns.length && insns[j].parallel) {
            j++;
            if (j < insns.length) {
              if (isDelayHazardInsn(insns[j].mnemonic)) {
                errors.push(
                  `${patchName} @ ${hexAddr(insn.address)}: ${insns[j].mnemonic} at ${hexAddr(insns[j].address)} ` +
                    `inside ${insn.mnemonic}'s 5 delay slots`,
                );
              }
              if (insns[j].nopCycles > pktCycles) pktCycles = insns[j].nopCycles;
            }
          }
          cycles += pktCycles;
          j++;
        }
        if (cycles < 5) {
          errors.push(
            `${patchName} @ ${hexAddr(insn.address)}: ${insn.mnemonic} has only ${cycles}/5 delay-slot cycles before end of cave`,
          );
        }
      }
    }
  }

  // 4b. Check no dsp_dvs_state/EMIFA writes, forbidden indirect branches, or load delay-slot hazards
  const hookEntrySeeds: Array<readonly [number, readonly number[]]> = [];
  for (const h of target.hooks) {
    const writableRegs: number[] = [];
    for (const regName of h.writableArgs) {
      if (!Object.hasOwn(ALLOWED_WRITABLE_ARG_REGS, regName)) {
        errors.push(
          `${patchName} @ ${hexAddr(h.address)}: invalid writable_args register ${JSON.stringify(regName)}`,
        );
      } else {
        writableRegs.push(ALLOWED_WRITABLE_ARG_REGS[regName]);
      }
    }
    if (Object.hasOwn(placedSymbols, h.symbol)) {
      hookEntrySeeds.push([placedSymbols[h.symbol], writableRegs]);
    }
  }

  const { storeHits, regBranchHits, loadHazardErrors, writePortHazardErrors } = auditDspCfg(
    assembledObjs,
    {
      entrySeeds: hookEntrySeeds,
      allowedSymbols,
      patchName,
    },
  );
  errors.push(...loadHazardErrors, ...writePortHazardErrors);

  for (const [addr, tgt] of storeHits) {
    if (tgt === null) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: store uses unprovable/dynamic base address ` +
          `(cannot prove outside dsp_dvs_state ${hexAddr(DSP_DVS_STATE_START)}..${hexAddr(DSP_DVS_STATE_END - 1)})`,
      );
    } else if (tgt >= EMIFA_CS2_START && tgt < EMIFA_CS2_END) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: writes EMIFA NOR flash at ${hexAddr(tgt)}`,
      );
    } else {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: writes forbidden dsp_dvs_state at ${hexAddr(tgt)} ` +
          `(${hexAddr(DSP_DVS_STATE_START)}..${hexAddr(DSP_DVS_STATE_END - 1)})`,
      );
    }
  }

  for (const [addr, tgt] of regBranchHits) {
    if (tgt === null) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: indirect register branch uses unprovable/dynamic target ` +
          "(cannot prove outside forbidden DVS NOR writers)",
      );
    } else if (DSP_DVS_NOR_WRITERS.has(tgt)) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: register branch targets forbidden DVS NOR writer ${hexAddr(tgt)}`,
      );
    } else if (tgt >= EMIFA_CS2_START && tgt < EMIFA_CS2_END) {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: register branch targets EMIFA NOR flash ${hexAddr(tgt)}`,
      );
    } else {
      errors.push(
        `${patchName} @ ${hexAddr(addr)}: control flow targets non-instruction or undeclared address ${hexAddr(tgt)}`,
      );
    }
  }

  // 5. Hook targets must land on valid instruction entries in placed caves
  for (const hook of target.hooks) {
    const tgt = Object.hasOwn(placedSymbols, hook.symbol) ? placedSymbols[hook.symbol] : null;
    if (tgt === null || !allInsnAddrs.has(tgt)) {
      errors.push(
        `${patchName} @ ${hexAddr(hook.address)}: hook symbol ${JSON.stringify(hook.symbol)} ` +
          "is not a valid instruction entry inside a placed cave",
      );
    }
  }

  // 6. Check 2-sector NOR budget (stacked with ft891_scope unless scope-conflicting)
  let newSectionOverhead = 0;
  for (let i = 0; i < target.places.length; i++) {
    if (regions[i].erased) newSectionOverhead += 8 + regions[i].data.length;
  }
  let trimmedSavings = 0;
  for (const trim of target.trims ?? []) {
    // Conservative lower bound (interior split adds an 8 B section header; prefix/suffix/full saves >= trim.size).
    trimmedSavings += Math.max(0, trim.size - 8);
  }
  const baseSize = conflictsWithScope ? STOCK_DSP_DAT_SIZE : FT891_SCOPE_DAT_SIZE;
  const stackedSize = baseSize + newSectionOverhead - trimmedSavings;
  if (stackedSize > maxStackedBytes) {
    const context = conflictsWithScope ? "solo DSP image" : "stacked with ft891_scope";
    errors.push(
      `${patchName}: ${context} requires ${stackedSize} bytes, ` +
        `exceeding ${maxStackedBytes}-byte (2-sector NOR) budget`,
    );
  }

  if (errors.length > 0) {
    throw new Error(errors.join("\n"));
  }
  return totalInsns;
}
