/**
 * Dual-MCU acceptance contract planner, observer bridge, and runtime verifier.
 *
 * Enforces patch-specific ABI, memory, lifecycle, scratch-bus, key-bus, I/O,
 * and FRAM contracts on real composed MAIN/PANEL images inside `ft891-sim-napi`'s
 * native observer without modifying shipped firmware bytes.
 */

import { createHash } from "node:crypto";
import { existsSync, statSync } from "node:fs";
import { join } from "node:path";
import { bytesEqual, bytesToHex } from "./c674x/index.ts";
import {
  LIFECYCLE_SLOT_COUNT,
  PTR_SIZE,
  ROOT,
  lifecycleSlotAddress,
  readSpec,
  type Region,
} from "./patchbuild.ts";
import type { ObsEvent, ObsRule, RadioSimLike, RadioSimModule } from "./radiosim.ts";
import {
  ContractFailure,
  DIAL_MOTION_FLAGS,
  HOOK_ADDR,
  HOOK_CONT_ADDR,
  LC_CANCEL_ENTRY,
  LC_HANDLERS_BASE,
  LIFECYCLE_EVENT_NAMES,
  SB_ACQUIRE_ENTRY,
  SB_CONFIRM_ENTRY,
  SB_FINISH_ENTRY,
  SB_HEADER_END,
  SB_HEADER_START,
  SB_INSPECT_ENTRY,
  SB_PAYLOAD_END,
  SB_PAYLOAD_SIZE,
  SB_PAYLOAD_START,
  SCHED_STUB_ADDR,
} from "./sim-contracts.ts";

export { ContractFailure };

export const SUPPORTED_ACCEPTANCE_CONTRACTS = [
  "lifecycle-bus",
  "scratch-bus",
  "key-bus",
] as const;

export type AcceptanceContractName = (typeof SUPPORTED_ACCEPTANCE_CONTRACTS)[number];

export const OBSERVER_ABI_VERSION = 1;

// Stock MAIN 01-10 addresses from ft-891-firmware-study data/map/MAIN-01-10/.
export const MAIN_RAM_CLEAR_START = 0x0009e4;
export const MAIN_RAM_CLEAR_END = 0x000b86;
export const MAIN_IO_START = 0xfff000;
export const MAIN_IO_END = 0x1000000;
export const MAIN_STACK_LO = 0xffb000;
export const MAIN_STACK_HI = 0xffc000;

// Lifecycle-bus RAM (0xFF9090..0xFF9092).
export const LC_RAM_START = 0xff9090;
export const LC_PENDING_CANCEL = 0xff9091;
export const LC_RAM_END = 0xff9092;

// Key-bus addresses, tables, hooks, and preview bounds (MAIN 01-10).
export const KB_RAM_START = 0xff9016;
export const KB_RAM_END = 0xff9017;
export const KB_KBT1_START = 0x041dfc;
export const KB_KBT1_END = 0x041e00;
export const KB_KBT1_MAGIC = new Uint8Array([0x4b, 0x42, 0x54, 0x31]); // "KBT1"
export const KB_SLOTS_START = 0x040000;
export const KB_SLOTS_END = 0x0402e0;
export const KB_KEY_EVENT_FLAGS = 0xff200f;
export const KB_ACTIVE_KEY_CODE = 0xff2409;
export const KB_KEY_HOLD_TIMER = 0xff240b;
export const KB_MULTI_STEPS = 0xff2420;
export const KB_FRAM_READ_BYTE = 0x003762;
export const KB_FRAM_READ_BLOCK = 0x00379c;
export const KB_FRAM_WRITE_BYTE = 0x0037e2;
export const KB_FRAM_WRITE_BLOCK = 0x00387c;
export const KB_FRAM_PRIMITIVE_ENTRIES: readonly number[] = [
  KB_FRAM_READ_BYTE,
  KB_FRAM_READ_BLOCK,
  KB_FRAM_WRITE_BYTE,
  KB_FRAM_WRITE_BLOCK,
];
export const KB_FRAM_PRIMITIVE_RANGE: readonly [number, number] = [0x003762, 0x00391c];
export const KB_APO_TIMER_RESET = 0x02afd8;
export const KB_SOFTKEY_FORMAT = 0x0230fe;
export const KB_MULTI_CONTINUE = 0x00b938;
export const KB_MULTI_FINISH = 0x00b990;
export const KB_PREVIEW_ALLOWED_OFFSETS: readonly (readonly [number, number])[] = [
  [36, 37], // op_sub_freq_flags
  [41, 56], // op_sub_text_line (15 B)
  [100, 124], // op_softkey_0..3 (4 x 6 B)
];
export const KB_PREVIEW_PAYLOAD_WINDOW = 256;

export const KB_MODAL_KEY_EXT_BASE = 0x058e00;
export const KB_MODAL_KEY_EXT_COUNT = 8;

// tableName -> [baseAddr, slotCount, v11Only]
export const KB_TABLES: Readonly<Record<string, readonly [number, number, boolean]>> = {
  press: [0x040000, 32, false],
  short_release: [0x040080, 32, false],
  long_hold: [0x040100, 32, false],
  multi_press: [0x040180, 32, false],
  f_chord: [0x040200, 32, false],
  f_preview: [0x040280, 8, false],
  modal_key: [0x0402a0, 8, false],
  turn: [0x0402c0, 8, true],
};

// hookName -> [hookAddr, isJsr, stockFallback, modalPhase, v11Only]
export const KB_HOOK_SPECS: Readonly<
  Record<string, readonly [number, boolean, number | null, number | null, boolean]>
> = {
  press: [0x00cf28, false, 0x00d23c, 0, false],
  short_release: [0x00cfa2, true, 0x00d2c8, 1, false],
  long_hold: [0x00cf72, false, 0x00d354, 2, false],
  multi_press: [0x00cf8c, false, 0x00d46c, 3, false],
  f_preview: [0x022f62, true, null, null, false],
  turn: [0x00b932, false, KB_MULTI_CONTINUE, null, true],
  repeat: [0x00cf76, false, 0x00d3e0, 4, true],
  final: [0x00cfce, true, 0x00d4f8, 5, true],
};

export const KB_HOOK_SYMBOL_NAMES: Readonly<Record<string, string>> = {
  press: "_kb_key_press",
  short_release: "_kb_short_release",
  long_hold: "_kb_long_hold",
  multi_press: "_kb_multi_press",
  f_preview: "_kb_softkey_preview",
  turn: "_kb_turn",
  repeat: "_kb_repeat",
  final: "_kb_final",
};

// Function-pages known stock flag exceptions during _fp_event (.Lcancel).
export const FP_KEY_FLAGS_ADDR = 0xff200f;
export const FP_POPUP_FLAGS_ADDR = 0xff2031;
export const FP_TOOLS_TABLE_START = 0x049000;
export const FP_TOOLS_TABLE_END = 0x049018;
export const FP_TOOLS_EXT_START = 0x049e80;
export const FP_TOOLS_EXT_END = 0x049e98;

// Menu-bus optional MBH1 helper ABI (MAIN 01-10, 0x051184..0x05119b).
export const MB_HELPER_ABI_ADDR = 0x051184;
export const MB_HELPER_MAGIC = new Uint8Array([0x4d, 0x42, 0x48, 0x31]); // "MBH1"
export const MB_API_GET_DESC = 0x051190;

// Default per-callback foreground budgets for dual-MCU acceptance runs.
export const DEFAULT_MAX_CALLBACK_FG_INSNS = 2048;
export const DEFAULT_MAX_CALLBACK_STACK_BYTES = 128;
export const DEFAULT_MAX_WRAPPER_FG_INSNS = 512;
export const DEFAULT_MAX_WRAPPER_STACK_BYTES = 160;
export const DEFAULT_STEP_CHUNK_MS = 100;
export const DEFAULT_MAX_EVENTS = 65536;

function hex2(n: number): string {
  return `0x${(n >>> 0).toString(16).padStart(2, "0")}`;
}

function hex4(n: number): string {
  return `0x${(n >>> 0).toString(16).padStart(4, "0")}`;
}

function hex6(n: number): string {
  return `0x${(n >>> 0).toString(16).padStart(6, "0")}`;
}

function hex8(n: number): string {
  return `0x${(n >>> 0).toString(16).padStart(8, "0")}`;
}

function hexPlain(n: number): string {
  return `0x${(n >>> 0).toString(16)}`;
}

function readU32Be(buf: Uint8Array, offset: number): number {
  return (
    ((buf[offset] << 24) |
      (buf[offset + 1] << 16) |
      (buf[offset + 2] << 8) |
      buf[offset + 3]) >>>
    0
  );
}

function readU24Be(buf: Uint8Array, offset: number): number {
  return ((buf[offset] << 16) | (buf[offset + 1] << 8) | buf[offset + 2]) >>> 0;
}

function readU16Be(buf: Uint8Array, offset: number): number {
  return ((buf[offset] << 8) | buf[offset + 1]) >>> 0;
}

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function arrayEqual<T>(a: readonly T[], b: readonly T[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function formatHexTuple(nums: readonly number[]): string {
  return `(${nums.map(x => hex8(x)).join(", ")})`;
}

export interface ContractExceptionInit {
  readonly id: string;
  readonly actor: string;
  readonly entryOrPhase: string;
  readonly accessKind: string; // "data_read" | "data_write" | "call" | "jump" | "fram_read" | "fram_write"
  readonly lo: number;
  readonly hi: number;
  readonly rationale: string;
  readonly testRef: string;
  readonly valueExact?: number | null;
}

/** Explicit named exception to a general deny rule (no blanket exemptions). */
export class ContractException {
  readonly id: string;
  readonly actor: string;
  readonly entryOrPhase: string;
  readonly accessKind: string;
  readonly lo: number;
  readonly hi: number;
  readonly rationale: string;
  readonly testRef: string;
  readonly valueExact: number | null;

  constructor(init: ContractExceptionInit) {
    this.id = init.id;
    this.actor = init.actor;
    this.entryOrPhase = init.entryOrPhase;
    this.accessKind = init.accessKind;
    this.lo = init.lo;
    this.hi = init.hi;
    this.rationale = init.rationale;
    this.testRef = init.testRef;
    this.valueExact = init.valueExact ?? null;
  }

  matchesMem(params: {
    actor: string;
    phase: string;
    kind: string;
    addr: number;
    width: number;
    value: number;
  }): boolean {
    if (this.actor !== params.actor || this.accessKind !== params.kind) return false;
    if (this.entryOrPhase !== "*" && this.entryOrPhase !== params.phase) return false;
    if (params.addr < this.lo || params.addr + params.width > this.hi) return false;
    if (this.valueExact !== null && params.value !== this.valueExact) return false;
    return true;
  }

  matchesEdge(params: { actor: string; phase: string; kind: string; target: number }): boolean {
    if (this.actor !== params.actor || this.accessKind !== params.kind) return false;
    if (this.entryOrPhase !== "*" && this.entryOrPhase !== params.phase) return false;
    return this.lo <= params.target && params.target < this.hi;
  }
}

export interface ContractOverlaySpec {
  readonly name: string;
  readonly codeRanges: readonly (readonly [number, number])[];
  readonly ramRanges?: readonly (readonly [number, number])[];
  readonly framRanges?: readonly (readonly [number, number])[];
  readonly lifecycleSlot?: number | null;
  readonly lifecycleEntry?: number | null;
  readonly maxScratchBytes?: number;
  readonly scratchOwnerId?: number | null;
  readonly maxCallbackFgInsns?: number | null;
  readonly symbols?: readonly (readonly [number, string])[];
  readonly exceptions?: readonly ContractException[];
}

export interface ActorPlanInit {
  readonly name: string;
  readonly codeRanges: readonly (readonly [number, number])[];
  readonly ramRanges: readonly (readonly [number, number])[];
  readonly framRanges: readonly (readonly [number, number])[];
  readonly framReadRanges?: readonly (readonly [number, number])[];
  readonly framWriteRanges?: readonly (readonly [number, number])[];
  readonly lifecycleSlot?: number | null;
  readonly lifecycleEntry?: number | null;
  readonly maxScratchBytes?: number;
  readonly scratchOwnerId?: number | null;
  readonly maxCallbackFgInsns?: number | null;
  readonly isProvider?: boolean;
  readonly symbols?: readonly (readonly [number, string])[];
}

/** Attributed code actor (patch or test overlay) on MAIN. */
export class ActorPlan {
  readonly name: string;
  readonly codeRanges: readonly (readonly [number, number])[];
  readonly ramRanges: readonly (readonly [number, number])[];
  readonly framRanges: readonly (readonly [number, number])[];
  readonly framReadRanges: readonly (readonly [number, number])[];
  readonly framWriteRanges: readonly (readonly [number, number])[];
  readonly lifecycleSlot: number | null;
  readonly lifecycleEntry: number | null;
  readonly maxScratchBytes: number;
  readonly scratchOwnerId: number | null;
  readonly maxCallbackFgInsns: number | null;
  readonly isProvider: boolean;
  readonly symbols: readonly (readonly [number, string])[];

  constructor(init: ActorPlanInit) {
    this.name = init.name;
    this.codeRanges = init.codeRanges;
    this.ramRanges = init.ramRanges;
    this.framRanges = init.framRanges;
    this.framReadRanges = init.framReadRanges ?? [];
    this.framWriteRanges = init.framWriteRanges ?? [];
    this.lifecycleSlot = init.lifecycleSlot ?? null;
    this.lifecycleEntry = init.lifecycleEntry ?? null;
    this.maxScratchBytes = init.maxScratchBytes ?? 0;
    this.scratchOwnerId = init.scratchOwnerId ?? null;
    this.maxCallbackFgInsns = init.maxCallbackFgInsns ?? null;
    this.isProvider = init.isProvider ?? false;
    this.symbols = init.symbols ?? [];
  }

  containsPc(pc: number): boolean {
    return this.codeRanges.some(([lo, hi]) => lo <= pc && pc < hi);
  }

  ownsRam(addr: number, width: number): boolean {
    const end = addr + width;
    return this.ramRanges.some(([lo, hi]) => lo <= addr && end <= hi);
  }

  ownsFram(addr: number, width = 1): boolean {
    const end = addr + width;
    return this.framRanges.some(([lo, hi]) => lo <= addr && end <= hi);
  }

  allowsFram(kind: string, addr: number, width = 1): boolean {
    if (this.ownsFram(addr, width)) return true;
    const end = addr + width;
    if (kind === "fram_read") {
      return this.framReadRanges.some(([lo, hi]) => lo <= addr && end <= hi);
    }
    if (kind === "fram_write") {
      return this.framWriteRanges.some(([lo, hi]) => lo <= addr && end <= hi);
    }
    return false;
  }

  hasFramAccess(): boolean {
    return (
      this.framRanges.length > 0 ||
      this.framReadRanges.length > 0 ||
      this.framWriteRanges.length > 0
    );
  }

  hasFramWrite(): boolean {
    return this.framRanges.length > 0 || this.framWriteRanges.length > 0;
  }

  symbolFor(pc: number): string {
    let best: readonly [number, string] | null = null;
    for (const pair of this.symbols) {
      if (pair[0] <= pc && (best === null || pair[0] > best[0])) {
        best = pair;
      }
    }
    if (best !== null) {
      const off = pc - best[0];
      return off ? `${best[1]}+0x${off.toString(16)}` : best[1];
    }
    return `${this.name}@${hex6(pc)}`;
  }
}

export interface KeyBusHookBinding {
  readonly name: string;
  readonly hookAddr: number;
  readonly entryPc: number;
  readonly isJsr: boolean;
  readonly stockFallback: number | null;
  readonly phase: number | null;
}

export interface KeyBusPlan {
  readonly version: string;
  readonly versionTuple: readonly [number, number];
  readonly hasKbt1: boolean;
  readonly hooks: Readonly<Record<string, KeyBusHookBinding>>;
  readonly tables: Readonly<Record<string, Readonly<Record<number, readonly [number, string]>>>>;
  readonly isV11: boolean;
}

export interface ComposedContractPlanInit {
  readonly scenario: string;
  readonly contracts: readonly string[];
  readonly mainSha256: string;
  readonly panelSha256: string;
  readonly actors: Readonly<Record<string, ActorPlan>>;
  readonly lifecycleSlots: Readonly<Record<number, readonly [number, string]>>;
  readonly exceptions: readonly ContractException[];
  readonly keybus?: KeyBusPlan | null;
  readonly auxiliaryActors?: Readonly<Record<string, ActorPlan>>;
  readonly maxCallbackFgInsns?: number;
  readonly maxCallbackStackBytes?: number;
  readonly maxWrapperFgInsns?: number;
  readonly maxWrapperStackBytes?: number;
  readonly requireLifecycleHit?: boolean;
  readonly requireScratchHit?: boolean;
  readonly requireKeybusHit?: boolean;
}

/** Verified contract plan derived directly from the composed MAIN/PANEL images. */
export class ComposedContractPlan {
  readonly scenario: string;
  readonly contracts: readonly string[];
  readonly mainSha256: string;
  readonly panelSha256: string;
  readonly actors: Readonly<Record<string, ActorPlan>>;
  readonly lifecycleSlots: Readonly<Record<number, readonly [number, string]>>;
  readonly exceptions: readonly ContractException[];
  readonly keybus: KeyBusPlan | null;
  readonly auxiliaryActors: Readonly<Record<string, ActorPlan>>;
  readonly maxCallbackFgInsns: number;
  readonly maxCallbackStackBytes: number;
  readonly maxWrapperFgInsns: number;
  readonly maxWrapperStackBytes: number;
  readonly requireLifecycleHit: boolean;
  readonly requireScratchHit: boolean;
  readonly requireKeybusHit: boolean;

  constructor(init: ComposedContractPlanInit) {
    this.scenario = init.scenario;
    this.contracts = init.contracts;
    this.mainSha256 = init.mainSha256;
    this.panelSha256 = init.panelSha256;
    this.actors = init.actors;
    this.lifecycleSlots = init.lifecycleSlots;
    this.exceptions = init.exceptions;
    this.keybus = init.keybus ?? null;
    this.auxiliaryActors = init.auxiliaryActors ?? {};
    this.maxCallbackFgInsns = init.maxCallbackFgInsns ?? DEFAULT_MAX_CALLBACK_FG_INSNS;
    this.maxCallbackStackBytes = init.maxCallbackStackBytes ?? DEFAULT_MAX_CALLBACK_STACK_BYTES;
    this.maxWrapperFgInsns = init.maxWrapperFgInsns ?? DEFAULT_MAX_WRAPPER_FG_INSNS;
    this.maxWrapperStackBytes = init.maxWrapperStackBytes ?? DEFAULT_MAX_WRAPPER_STACK_BYTES;
    this.requireLifecycleHit = init.requireLifecycleHit ?? true;
    this.requireScratchHit = init.requireScratchHit ?? false;
    this.requireKeybusHit = init.requireKeybusHit ?? false;
  }

  resolveActor(pc: number): ActorPlan | null {
    for (const actor of Object.values(this.actors)) {
      if (actor.containsPc(pc)) return actor;
    }
    return null;
  }

  resolveAnyActor(pc: number): ActorPlan | null {
    const actor = this.resolveActor(pc);
    if (actor !== null) return actor;
    for (const aux of Object.values(this.auxiliaryActors)) {
      if (aux.containsPc(pc)) return aux;
    }
    return null;
  }

  resolveActorName(pc: number): string | null {
    if (MAIN_RAM_CLEAR_START <= pc && pc < MAIN_RAM_CLEAR_END) return "stock:main_ram_clear";
    if (pc === SCHED_STUB_ADDR) return "stock:scheduler_and_timers_task";
    const actor = this.resolveActor(pc);
    return actor !== null ? actor.name : null;
  }

  formatSymbol(pc: number): string {
    if (pc === HOOK_ADDR) return "stock:main_loop_sched_hook";
    if (pc === HOOK_CONT_ADDR) return "stock:main_loop_sched_return";
    if (pc === SCHED_STUB_ADDR) return "stock:scheduler_and_timers_task";
    if (MAIN_RAM_CLEAR_START <= pc && pc < MAIN_RAM_CLEAR_END) {
      return `stock:main_ram_clear+0x${(pc - MAIN_RAM_CLEAR_START).toString(16)}`;
    }
    if (pc === LC_CANCEL_ENTRY) return "_lc_cancel";
    if (pc === SB_ACQUIRE_ENTRY) return "_sb_acquire";
    if (pc === SB_INSPECT_ENTRY) return "_sb_inspect";
    if (pc === SB_FINISH_ENTRY) return "_sb_finish";
    if (pc === SB_CONFIRM_ENTRY) return "_sb_confirm";
    const actor = this.resolveActor(pc);
    if (actor !== null) return actor.symbolFor(pc);
    return hex6(pc);
  }

  /** Build compact C/Rust-side ObsRule entries for RadioSim.enableObserver(). */
  buildObserverRules(radiosimMod: Pick<
    RadioSimModule,
    | "OBS_BOARD_MAIN"
    | "OBS_WATCH_READ"
    | "OBS_WATCH_WRITE"
    | "OBS_WATCH_DEST"
    | "OBS_WATCH_ORIGIN"
    | "OBS_WATCH_CONTROL"
  >): ObsRule[] {
    const BOARD_MAIN = radiosimMod.OBS_BOARD_MAIN;
    const W_READ = radiosimMod.OBS_WATCH_READ;
    const W_WRITE = radiosimMod.OBS_WATCH_WRITE;
    const W_DEST = radiosimMod.OBS_WATCH_DEST;
    const W_ORIGIN = radiosimMod.OBS_WATCH_ORIGIN;
    const W_CTRL = radiosimMod.OBS_WATCH_CONTROL;

    const rules: ObsRule[] = [];
    const seen = new Set<string>();

    const add = (board: number, flags: number, lo: number, hi: number): void => {
      const key = `${board}:${flags}:${lo}:${hi}`;
      if (!seen.has(key)) {
        seen.add(key);
        rules.push({ board, flags, lo, hi });
      }
    };

    if (this.contracts.includes("lifecycle-bus")) {
      add(BOARD_MAIN, W_CTRL, HOOK_ADDR, HOOK_CONT_ADDR);
      add(BOARD_MAIN, W_DEST | W_WRITE, LC_RAM_START, LC_RAM_END);
      add(BOARD_MAIN, W_DEST | W_READ, DIAL_MOTION_FLAGS, DIAL_MOTION_FLAGS + 1);
    }

    if (this.contracts.includes("scratch-bus")) {
      add(BOARD_MAIN, W_DEST | W_WRITE, SB_HEADER_START, SB_PAYLOAD_END);
      add(BOARD_MAIN, W_DEST | W_READ, SB_PAYLOAD_START, SB_PAYLOAD_END);
    }

    if (this.contracts.includes("key-bus") && this.keybus !== null) {
      for (const binding of Object.values(this.keybus.hooks)) {
        add(BOARD_MAIN, W_CTRL, binding.hookAddr, binding.hookAddr + 4);
      }
      if (this.keybus.hasKbt1 || this.keybus.isV11) {
        add(BOARD_MAIN, W_CTRL, KB_KBT1_START, KB_KBT1_END);
      }
      add(BOARD_MAIN, W_DEST | W_WRITE, KB_RAM_START, KB_RAM_END);
      add(BOARD_MAIN, W_DEST | W_READ, KB_ACTIVE_KEY_CODE, KB_ACTIVE_KEY_CODE + 1);
    }

    for (const actor of Object.values(this.actors)) {
      for (const [lo, hi] of actor.codeRanges) {
        add(BOARD_MAIN, W_CTRL, lo, hi);
        add(BOARD_MAIN, W_ORIGIN | W_WRITE, lo, hi);
      }
    }

    for (const aux of Object.values(this.auxiliaryActors)) {
      for (const [lo, hi] of aux.codeRanges) {
        add(BOARD_MAIN, W_CTRL, lo, hi);
      }
    }

    add(BOARD_MAIN, W_CTRL, KB_FRAM_PRIMITIVE_RANGE[0], KB_FRAM_PRIMITIVE_RANGE[1]);

    return rules;
  }
}

/** Validate `--assert-contracts` arguments (null/undefined = disabled, [] = all supported). */
export function parseAssertContracts(
  raw: readonly string[] | null | undefined,
): AcceptanceContractName[] {
  if (raw === null || raw === undefined) return [];
  if (raw.length === 0) return [...SUPPORTED_ACCEPTANCE_CONTRACTS];
  const selected: AcceptanceContractName[] = [];
  const seen = new Set<string>();
  const supportedSet = new Set<string>(SUPPORTED_ACCEPTANCE_CONTRACTS);
  for (const item of raw) {
    for (const part of item.split(",")) {
      const name = part.trim();
      if (!name) continue;
      if (!supportedSet.has(name)) {
        throw new Error(
          `unsupported contract ${JSON.stringify(name)}; supported contracts: ${SUPPORTED_ACCEPTANCE_CONTRACTS.join(", ")}`,
        );
      }
      if (!seen.has(name)) {
        seen.add(name);
        selected.push(name as AcceptanceContractName);
      }
    }
  }
  if (selected.length === 0) return [...SUPPORTED_ACCEPTANCE_CONTRACTS];
  return selected;
}

export interface DefaultExceptionsOptions {
  mainImage?: Uint8Array | null;
  hasKeyBus?: boolean;
  hasFunctionPages?: boolean;
  hasMenuBus?: boolean;
  hasCwDecode?: boolean;
  hasSwrPlot?: boolean;
  hasSwrSweep?: boolean;
  hasVoiceMemoryRepeat?: boolean;
  hasAtasPark?: boolean;
}

/** Build explicit, documented exceptions (never blanket stock/RAM exemptions). */
export function defaultContractExceptions(
  options: DefaultExceptionsOptions = {},
): ContractException[] {
  const {
    mainImage = null,
    hasKeyBus = false,
    hasFunctionPages = false,
    hasMenuBus = false,
    hasCwDecode = false,
    hasSwrPlot = false,
    hasSwrSweep = false,
    hasVoiceMemoryRepeat = false,
    hasAtasPark = false,
  } = options;

  const excs: ContractException[] = [
    new ContractException({
      id: "stock.main_ram_clear",
      actor: "stock:main_ram_clear",
      entryOrPhase: "*",
      accessKind: "data_write",
      lo: LC_RAM_START,
      hi: SB_PAYLOAD_END,
      valueExact: 0,
      rationale:
        "Stock MAIN 01-10 main_ram_clear (0x0009e4..0x000b86) zeroes RAM 0xff2008..0xffbfdf at cold boot, defining a RAM-clear epoch.",
      testRef: "tests/acceptance-contracts.test.ts",
    }),
    new ContractException({
      id: "lifecycle.scheduler_call",
      actor: "lifecycle-bus",
      entryOrPhase: "*",
      accessKind: "call",
      lo: SCHED_STUB_ADDR,
      hi: SCHED_STUB_ADDR + 2,
      rationale:
        "lifecycle-bus wraps the displaced JSR at 0x0015ba by calling stock scheduler_and_timers_task (0x02a86c) first.",
      testRef: "tests/acceptance-contracts.test.ts",
    }),
    new ContractException({
      id: "lifecycle.dial_motion_read",
      actor: "lifecycle-bus",
      entryOrPhase: "*",
      accessKind: "data_read",
      lo: DIAL_MOTION_FLAGS,
      hi: DIAL_MOTION_FLAGS + 1,
      rationale:
        "lifecycle-bus reads stock dial_motion_flags (0xff200d) bit 0 to gate slow TICK pulses.",
      testRef: "tests/acceptance-contracts.test.ts",
    }),
  ];

  if (hasCwDecode) {
    excs.push(
      new ContractException({
        id: "cw_decode.load_setting",
        actor: "cw-decode",
        entryOrPhase: "INIT",
        accessKind: "call",
        lo: 0x00379c,
        hi: 0x00379e,
        rationale: "Restore the two-byte direction once via stock fram_read_block.",
        testRef: "patches/cw-decode/test-acceptance.ts::SendDecode.test_menu_and_restart",
      }),
    );
  }

  if (hasKeyBus) {
    excs.push(
      new ContractException({
        id: "stock.main_ram_clear_keybus",
        actor: "stock:main_ram_clear",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: KB_RAM_START,
        hi: KB_RAM_END,
        valueExact: 0,
        rationale:
          "Stock MAIN 01-10 main_ram_clear zeroes kb_f_hold_flags (0xff9016) at cold boot.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "key-bus.turn_multi_steps",
        actor: "key-bus",
        entryOrPhase: "kb_turn",
        accessKind: "data_write",
        lo: KB_MULTI_STEPS,
        hi: KB_MULTI_STEPS + 1,
        rationale:
          "key-bus _kb_turn executes the displaced stock store `mov.b r0l, @multi_steps:24` (0xff2420) from 0x00b932.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "key-bus.short_release_suppress_flag",
        actor: "key-bus",
        entryOrPhase: "kb_short_release",
        accessKind: "data_write",
        lo: KB_KEY_EVENT_FLAGS,
        hi: KB_KEY_EVENT_FLAGS + 1,
        rationale:
          "key-bus _kb_short_release sets key_event_flags (0xff200f) bit 0 on consumed short release to suppress stock final release.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "key-bus.long_hold_f_timer",
        actor: "key-bus",
        entryOrPhase: "kb_long_hold",
        accessKind: "data_write",
        lo: KB_KEY_HOLD_TIMER,
        hi: KB_KEY_HOLD_TIMER + 1,
        valueExact: 200,
        rationale:
          "key-bus _kb_long_hold reloads key_hold_timer (0xff240b) with 200 (1.0 s) on the first [F] hold expiry to extend Menu hold to 2.0 s.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "key-bus.stock_softkey_format",
        actor: "key-bus",
        entryOrPhase: "kb_f_preview",
        accessKind: "call",
        lo: KB_SOFTKEY_FORMAT,
        hi: KB_SOFTKEY_FORMAT + 2,
        rationale:
          "key-bus _kb_softkey_preview calls the displaced stock panel_format_function_label (0x0230fe) before f_preview slots.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "key-bus.stock_apo_reset",
        actor: "key-bus",
        entryOrPhase: "kb_turn",
        accessKind: "call",
        lo: KB_APO_TIMER_RESET,
        hi: KB_APO_TIMER_RESET + 2,
        rationale:
          "key-bus _kb_turn calls stock apo_timer_reset (0x02afd8) before jumping to multi_finish (0x00b990) when a turn handler consumes rotation.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
    );

    if (hasFunctionPages) {
      excs.push(
        new ContractException({
          id: "menu-favorites.f_preview_fpa1_lookup",
          actor: "menu-favorites",
          entryOrPhase: "kb_f_preview",
          accessKind: "call",
          lo: 0x049020,
          hi: 0x049022,
          rationale:
            "menu-favorites _fav_f_preview calls function-pages FPA1 (0x049020) for read-only MODS action label lookup.",
          testRef: "tests/acceptance-contracts.test.ts",
        }),
        new ContractException({
          id: "shift-multi.f_preview_fpa1_lookup",
          actor: "shift-multi",
          entryOrPhase: "kb_f_preview",
          accessKind: "call",
          lo: 0x049020,
          hi: 0x049022,
          rationale:
            "shift-multi _sm_f_preview calls function-pages FPA1 (0x049020) for read-only MODS action label lookup.",
          testRef: "tests/acceptance-contracts.test.ts",
        }),
      );
    }

    const hasMbh1 =
      hasMenuBus &&
      (mainImage === null ||
        (mainImage.length >= MB_HELPER_ABI_ADDR + MB_HELPER_MAGIC.length &&
          bytesEqual(
            mainImage.subarray(MB_HELPER_ABI_ADDR, MB_HELPER_ABI_ADDR + MB_HELPER_MAGIC.length),
            MB_HELPER_MAGIC,
          )));
    if (hasMbh1) {
      excs.push(
        new ContractException({
          id: "menu-favorites.f_preview_mbh1_get_desc",
          actor: "menu-favorites",
          entryOrPhase: "kb_f_preview",
          accessKind: "call",
          lo: MB_API_GET_DESC,
          hi: MB_API_GET_DESC + 2,
          rationale:
            "menu-favorites fav_preview_mb calls menu-bus MBH1 mb_api_get_desc (0x051190) for read-only Menu 19-xx descriptor validation.",
          testRef: "tests/acceptance-contracts.test.ts",
        }),
        new ContractException({
          id: "shift-multi.f_preview_mbh1_get_desc",
          actor: "shift-multi",
          entryOrPhase: "kb_f_preview",
          accessKind: "call",
          lo: MB_API_GET_DESC,
          hi: MB_API_GET_DESC + 2,
          rationale:
            "shift-multi sm_preview_mb calls menu-bus MBH1 mb_api_get_desc (0x051190) for read-only Menu 19-xx title lookup.",
          testRef: "tests/acceptance-contracts.test.ts",
        }),
      );
    }
  }

  if (hasFunctionPages) {
    excs.push(
      new ContractException({
        id: "function-pages.cancel_key_flags",
        actor: "function-pages",
        entryOrPhase: "CANCEL",
        accessKind: "data_write",
        lo: FP_KEY_FLAGS_ADDR,
        hi: FP_KEY_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lcancel) sets key_flags bit 0 when dismissing with a held key so release does not re-open F-LIST.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "function-pages.cancel_key_flags_tick",
        actor: "function-pages",
        entryOrPhase: "TICK",
        accessKind: "data_write",
        lo: FP_KEY_FLAGS_ADDR,
        hi: FP_KEY_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lcancel from TICK timeout/guard loss) sets key_flags bit 0 when dismissing with a held key.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "function-pages.cancel_key_flags_cleanup",
        actor: "function-pages",
        entryOrPhase: "CLEANUP",
        accessKind: "data_write",
        lo: FP_KEY_FLAGS_ADDR,
        hi: FP_KEY_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lcancel from CLEANUP) sets key_flags bit 0 when dismissing with a held key.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "function-pages.cancel_popup_cancel",
        actor: "function-pages",
        entryOrPhase: "CANCEL",
        accessKind: "data_write",
        lo: FP_POPUP_FLAGS_ADDR,
        hi: FP_POPUP_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lclose) clears popup bit 7 when closing the MODS grid on CANCEL.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "function-pages.cancel_popup_tick",
        actor: "function-pages",
        entryOrPhase: "TICK",
        accessKind: "data_write",
        lo: FP_POPUP_FLAGS_ADDR,
        hi: FP_POPUP_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lclose) clears popup bit 7 when closing the MODS grid on TICK timeout/guard loss.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "function-pages.cancel_popup_cleanup",
        actor: "function-pages",
        entryOrPhase: "CLEANUP",
        accessKind: "data_write",
        lo: FP_POPUP_FLAGS_ADDR,
        hi: FP_POPUP_FLAGS_ADDR + 1,
        rationale:
          "function-pages _fp_event (.Lclose) clears popup bit 7 when closing the MODS grid on CLEANUP.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
    );

    if (mainImage !== null) {
      for (const [tblStart, tblEnd] of [
        [FP_TOOLS_TABLE_START, FP_TOOLS_TABLE_END],
        [FP_TOOLS_EXT_START, FP_TOOLS_EXT_END],
      ] as const) {
        if (mainImage.length < tblEnd) continue;
        for (let slotOff = tblStart; slotOff < tblEnd; slotOff += PTR_SIZE) {
          const ptr = readU32Be(mainImage, slotOff);
          if (0x040000 <= ptr && ptr < 0x060000 && (ptr & 1) === 0) {
            for (const phase of ["CANCEL", "TICK", "CLEANUP"] as const) {
              excs.push(
                new ContractException({
                  id: `function-pages.dismiss_tool_${hex6(ptr)}_${phase.toLowerCase()}`,
                  actor: "function-pages",
                  entryOrPhase: phase,
                  accessKind: "jump",
                  lo: ptr,
                  hi: ptr + 2,
                  rationale: `function-pages _fp_event (${phase}) dismiss_view tail-jumps to an installed MODS tool handler with DISMISS.`,
                  testRef: "tests/acceptance-contracts.test.ts",
                }),
              );
            }
          }
        }
      }
    }
  }

  if (hasSwrPlot) {
    excs.push(
      new ContractException({
        id: "swr-plot.swr_sample_call",
        actor: "swr-plot",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x048600,
        hi: 0x048602,
        rationale:
          "swr-plot _plot_event calls swr-meter swr_sample (0x048600) to convert forward/reflected ADC bytes during TICK.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
    );
  }

  if (hasSwrSweep) {
    excs.push(
      new ContractException({
        id: "swr-sweep.swr_sample_call",
        actor: "swr-sweep",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x048600,
        hi: 0x048602,
        rationale:
          "swr-sweep _scan_event calls swr-meter swr_sample (0x048600) to convert forward/reflected ADC bytes during TICK.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.tx_ranges",
        actor: "swr-sweep",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x026c8a,
        hi: 0x026c8c,
        rationale:
          "Recheck the selected stock TX range table before each temporary VFO move; this selector does not request TX.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.tx_bus_call",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x042504,
        hi: 0x042506,
        rationale:
          "swr-sweep _scan_event calls tx-bus tx_call (0x042504) for TX ownership/release during sweep TICK/CANCEL/CLEANUP.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.vfo_mark_dirty",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x003b7e,
        hi: 0x003b80,
        rationale:
          "swr-sweep _scan_event calls stock mark_dirty (0x003B7E) after stepping or restoring the VFO frequency.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.vfo_load_rx",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x003a52,
        hi: 0x003a54,
        rationale: "swr-sweep _scan_event calls stock load_rx (0x003A52) to retune/restore RX frequency.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.vfo_flush",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x002c2c,
        hi: 0x002c2e,
        rationale: "swr-sweep _scan_event calls stock flush_vfo (0x002C2C) after retuning/restoring VFO.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.vfo_a_freq_write",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: 0xff2114,
        hi: 0xff2118,
        rationale:
          "swr-sweep _scan_event updates VFO A frequency field (0xFF2114..0xFF2118) while stepping or restoring sweep points.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.vfo_b_freq_write",
        actor: "swr-sweep",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: 0xff216e,
        hi: 0xff2172,
        rationale:
          "swr-sweep _scan_event updates VFO B frequency field (0xFF216E..0xFF2172) while stepping or restoring sweep points.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.cleanup_restore_freq_cursor",
        actor: "swr-sweep",
        entryOrPhase: "CLEANUP",
        accessKind: "data_write",
        lo: SB_PAYLOAD_START + 52,
        hi: SB_PAYLOAD_START + 56,
        rationale:
          "swr-sweep _scan_event (.Lrecover) records the restored original frequency at payload+52..55 while recovering VFO state during phase-3 CLEANUP teardown.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.fp_active_write",
        actor: "swr-sweep",
        entryOrPhase: "TICK",
        accessKind: "data_write",
        lo: 0xff9050,
        hi: 0xff9051,
        rationale: "swr-sweep _scan_event opens MODS review view via fp_active (0xFF9050) on pass completion.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.popup_write",
        actor: "swr-sweep",
        entryOrPhase: "TICK",
        accessKind: "data_write",
        lo: FP_POPUP_FLAGS_ADDR,
        hi: FP_POPUP_FLAGS_ADDR + 1,
        rationale: "swr-sweep _scan_event sets popup bit 7 (0xFF2031) when entering MODS review view.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "swr-sweep.beep_error_call",
        actor: "swr-sweep",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x01e86c,
        hi: 0x01e86e,
        rationale:
          "swr-sweep _scan_event (.Lcheck_fault_notice -> .Lreason) calls stock beep_error (0x01E86C) after releasing its lease to alert on a mid-pass hardware/safety fault notice.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
    );
  }

  if (hasVoiceMemoryRepeat) {
    excs.push(
      new ContractException({
        id: "vmr.dvs_stop_call",
        actor: "voice-memory-repeat",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x0293d0,
        hi: 0x0293d2,
        rationale:
          "voice-memory-repeat _vmr_lifecycle calls stock dvs_stop_and_clear (0x0293D0) on abort/cancel.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "vmr.dvs_play_call",
        actor: "voice-memory-repeat",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x02950c,
        hi: 0x02950e,
        rationale:
          "voice-memory-repeat _vmr_lifecycle calls stock dvs_channel_play_or_toggle (0x02950C) to start repeat playback.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "vmr.tx_band_check_call",
        actor: "voice-memory-repeat",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x02eed2,
        hi: 0x02eed4,
        rationale:
          "voice-memory-repeat _vmr_lifecycle calls stock tx_band_check_update (0x02EED2) before repeating playback.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "vmr.vfo_load_rx_call",
        actor: "voice-memory-repeat",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x003a52,
        hi: 0x003a54,
        rationale:
          "voice-memory-repeat _vmr_lifecycle calls stock vfo_load_rx (0x003A52) after TX band check.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "vmr.dvs_sel_ch_write",
        actor: "voice-memory-repeat",
        entryOrPhase: "TICK",
        accessKind: "data_write",
        lo: 0xff242f,
        hi: 0xff2430,
        rationale:
          "voice-memory-repeat _vmr_lifecycle writes keyer_or_dvs_sel_ch (0xFF242F) before calling dvs_channel_play_or_toggle.",
        testRef: "tests/acceptance-contracts.test.ts",
      }),
      new ContractException({
        id: "vmr.tx_bus_query_call",
        actor: "voice-memory-repeat",
        entryOrPhase: "TICK",
        accessKind: "call",
        lo: 0x042504,
        hi: 0x042506,
        rationale:
          "voice-memory-repeat _vmr_lifecycle queries TX Bus status via tx_call (0x042504) during TICK.",
        testRef: "patches/voice-memory-repeat/test-acceptance.ts",
      }),
    );
  }

  if (hasAtasPark) {
    excs.push(
      new ContractException({
        id: "atas_park.tuner_select_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01df98,
        hi: 0x01df9a,
        rationale:
          "atas-park checks Menu 16-15 TUNER SELECT == ATAS via stock atas_get_tuner_select (0x01DF98).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.motor_start_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e372,
        hi: 0x01e374,
        rationale:
          "atas-park starts DC-only DOWN retract via stock atas_motor_start (0x01E372).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.motor_brake_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e38a,
        hi: 0x01e38c,
        rationale:
          "atas-park drives 100 ms brake voltage (0x60) via stock atas_motor_stop_voltage (0x01E38A).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.motor_stop_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e396,
        hi: 0x01e398,
        rationale:
          "atas-park cuts motor drive (0x00) after 100 ms brake via stock atas_motor_stop (0x01E396).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.save_freq_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e3c6,
        hi: 0x01e3c8,
        rationale:
          "atas-park persists 60 MHz bottom-park anchor via stock atas_save_tuned_freq (0x01E3C6).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.save_17c_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x002798,
        hi: 0x00279a,
        rationale:
          "atas-park persists atas_persisted_flags via stock fram_save_setting_17c (0x002798).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.beep_click_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e7f4,
        hi: 0x01e7f6,
        rationale:
          "atas-park confirms park start via stock beep_key_click (0x01E7F4).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.beep_error_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e86c,
        hi: 0x01e86e,
        rationale:
          "atas-park signals refusal or abort via stock beep_error_tone (0x01E86C).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.beep_complete_call",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "call",
        lo: 0x01e894,
        hi: 0x01e896,
        rationale:
          "atas-park signals clean park completion via stock beep_atas_complete_tone (0x01E894).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.active_flags_write",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: 0xff2054,
        hi: 0xff2055,
        rationale:
          "atas-park toggles ATAS busy bit 5 and clears stale overcurrent bit 1 in atas_active_and_tx_flags (0xFF2054).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.persisted_flags_write",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: 0xff8cfd,
        hi: 0xff8cfe,
        rationale:
          "atas-park updates direction/known bits (bits 7..6) in atas_persisted_flags (0xFF8CFD).",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
      new ContractException({
        id: "atas_park.target_freq_write",
        actor: "atas-park",
        entryOrPhase: "*",
        accessKind: "data_write",
        lo: 0xff8b82,
        hi: 0xff8b86,
        rationale:
          "atas-park writes 60,000,000 Hz into atas_target_freq_hz (0xFF8B82..0xFF8B85) before atas_save_tuned_freq.",
        testRef: "patches/atas-park/test-acceptance.ts",
      }),
    );
  }

  return excs;
}

function verifyRegionsInImage(
  image: Uint8Array,
  regions: readonly Region[],
  options: {
    board: string;
    owner: string;
    scenario: string;
    ignoredSpans?: readonly (readonly [number, number])[];
  },
): void {
  const { board, owner, scenario, ignoredSpans = [] } = options;
  for (const reg of regions) {
    const start = reg.address;
    const end = start + reg.data.length;
    if (start < 0 || end > image.length) {
      throw new ContractFailure(
        "image.stale_or_mismatch",
        `${owner} (${board}) region ${hex6(start)}..${hex6(end)} out of composed image bounds`,
        { scenario, board, patch: owner },
      );
    }
    const actual = image.subarray(start, end);
    if (!bytesEqual(actual, reg.data)) {
      if (ignoredSpans.length > 0) {
        let mismatch = false;
        for (let off = 0; off < actual.length; off++) {
          if (actual[off] === reg.data[off]) continue;
          const addr = start + off;
          if (!ignoredSpans.some(([lo, hi]) => lo <= addr && addr < hi)) {
            mismatch = true;
            break;
          }
        }
        if (!mismatch) continue;
      }
      throw new ContractFailure(
        "image.stale_or_mismatch",
        `composed ${board} image bytes at ${hex6(start)}..${hex6(end)} do not match compiled ${owner} output`,
        {
          scenario,
          board,
          patch: owner,
          addr: start,
          expected: bytesToHex(reg.data.subarray(0, 16)),
          actual: bytesToHex(actual.subarray(0, 16)),
        },
      );
    }
  }
}

function codeRangesFromRegions(regions: readonly Region[]): Array<[number, number]> {
  const out: Array<[number, number]> = [];
  for (const reg of regions) {
    if (reg.address >= 0x040000 && reg.data.length > 4) {
      out.push([reg.address, reg.address + reg.data.length]);
    }
  }
  out.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  return out;
}

function stripSpan(
  ranges: readonly (readonly [number, number])[],
  cutLo: number,
  cutHi: number,
): Array<[number, number]> {
  const out: Array<[number, number]> = [];
  for (const [lo, hi] of ranges) {
    if (hi <= cutLo || lo >= cutHi) {
      out.push([lo, hi]);
    } else {
      if (lo < cutLo) out.push([lo, cutLo]);
      if (hi > cutHi) out.push([cutHi, hi]);
    }
  }
  return out;
}

function parseMajorMinor(version: string): [number, number] {
  const parts = version.trim().split(".");
  if (parts.length === 0 || !/^\d+$/.test(parts[0])) {
    throw new Error(`invalid semver version ${JSON.stringify(version)}`);
  }
  const major = Number.parseInt(parts[0], 10);
  let minor = 0;
  if (parts.length > 1) {
    if (!/^\d+$/.test(parts[1])) {
      throw new Error(`invalid semver version ${JSON.stringify(version)}`);
    }
    minor = Number.parseInt(parts[1], 10);
  }
  return [major, minor];
}

function decodeH8sxHookTarget(
  mainImage: Uint8Array,
  hookAddr: number,
  options: { isJsr: boolean; scenario: string; hookName: string },
): number {
  const { isJsr, scenario, hookName } = options;
  if (hookAddr < 0 || hookAddr + 4 > mainImage.length) {
    throw new ContractFailure(
      "image.stale_or_mismatch",
      `key-bus ${hookName} hook ${hex6(hookAddr)} out of composed MAIN image bounds`,
      { scenario, board: "main", patch: "key-bus", addr: hookAddr },
    );
  }
  const expectedOp = isJsr ? 0x5e : 0x5a;
  const actualOp = mainImage[hookAddr];
  if (actualOp !== expectedOp) {
    throw new ContractFailure(
      "image.stale_or_mismatch",
      `key-bus ${hookName} hook at ${hex6(hookAddr)} has opcode ${hex2(actualOp)}, expected ${hex2(expectedOp)}`,
      {
        scenario,
        board: "main",
        patch: "key-bus",
        addr: hookAddr,
        expected: hex2(expectedOp),
        actual: hex2(actualOp),
      },
    );
  }
  return readU24Be(mainImage, hookAddr + 1);
}

function dedupeSortSymbols(
  syms: readonly (readonly [number, string])[],
): Array<[number, string]> {
  const seen = new Set<string>();
  const out: Array<[number, string]> = [];
  for (const [addr, name] of syms) {
    const key = `${addr}:${name}`;
    if (!seen.has(key)) {
      seen.add(key);
      out.push([addr, name]);
    }
  }
  out.sort((a, b) => a[0] - b[0] || (a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0));
  return out;
}

export interface BuildComposedContractPlanOptions {
  scenario: string;
  selectedContracts: readonly string[];
  patches: readonly string[];
  mainImage: Uint8Array;
  panelImage: Uint8Array;
  compiledByPatch: Readonly<Record<string, Readonly<Record<string, readonly Region[]>>>>;
  overlays?: readonly ContractOverlaySpec[];
  ignoredByteSpans?: readonly (readonly [number, number])[];
  keybusVersionOverride?: string | null;
  stockPanel?: boolean;
}

/**
 * Derive a verified contract plan from the actual composed images.
 * Returns null only if none of `selectedContracts` are installed in `patches`.
 */
export function buildComposedContractPlan(
  options: BuildComposedContractPlanOptions,
): ComposedContractPlan | null {
  const {
    scenario,
    selectedContracts,
    patches,
    mainImage,
    panelImage,
    compiledByPatch,
    overlays = [],
    ignoredByteSpans = [],
    keybusVersionOverride = null,
    stockPanel = false,
  } = options;

  let active = selectedContracts.filter(c => patches.includes(c));
  if (active.length === 0) return null;
  if (
    active.includes("scratch-bus") &&
    !active.includes("lifecycle-bus") &&
    patches.includes("lifecycle-bus")
  ) {
    active = ["lifecycle-bus", ...active];
  }

  const mainSha = sha256Hex(mainImage);
  const panelSha = sha256Hex(panelImage);

  const actors: Record<string, ActorPlan> = {};
  const auxiliaryActors: Record<string, ActorPlan> = {};
  const exceptions: ContractException[] = [];
  let kbVersion: string | null = null;

  for (const patchName of patches) {
    const specPath = join(ROOT, "patches", patchName, "patch.toml");
    if (!existsSync(specPath) || !statSync(specPath).isFile()) continue;
    const spec = readSpec(specPath);
    if (patchName === "key-bus") {
      kbVersion = keybusVersionOverride ?? spec.version;
    }
    const isSelectedProvider = active.includes(patchName);
    const isLcSubscriber = spec.lifecycle !== null;
    const isWsClient = spec.workspace !== null;
    const mainTarget = spec.targets.main;
    const isKbConsumer =
      active.includes("key-bus") &&
      mainTarget !== undefined &&
      mainTarget.ptrs.some(p => KB_SLOTS_START <= p.address && p.address < KB_SLOTS_END);

    const compiled = compiledByPatch[patchName] ?? {};
    const mainRegions = compiled.main ?? [];
    const panelRegions = compiled.panel ?? [];

    const framReadRanges: Array<[number, number]> = spec.allocations.fram_access
      .filter(a => a.access === "read" || a.access === "rw")
      .map(a => [a.start, a.end]);
    const framWriteRanges: Array<[number, number]> = spec.allocations.fram_access
      .filter(a => a.access === "write" || a.access === "rw")
      .map(a => [a.start, a.end]);

    if (!(isSelectedProvider || isLcSubscriber || isWsClient || isKbConsumer)) {
      const auxCode = codeRangesFromRegions(mainRegions);
      const auxRam: Array<[number, number]> = spec.allocations.main_ram.map(a => [a.start, a.end]);
      const auxFram: Array<[number, number]> = spec.allocations.fram.map(a => [a.start, a.end]);
      if (
        auxCode.length > 0 ||
        auxFram.length > 0 ||
        framReadRanges.length > 0 ||
        framWriteRanges.length > 0
      ) {
        auxiliaryActors[patchName] = new ActorPlan({
          name: patchName,
          codeRanges: auxCode,
          ramRanges: auxRam,
          framRanges: auxFram,
          framReadRanges,
          framWriteRanges,
          isProvider: false,
        });
      }
      continue;
    }

    if (mainRegions.length > 0) {
      verifyRegionsInImage(mainImage, mainRegions, {
        board: "main",
        owner: patchName,
        scenario,
        ignoredSpans: ignoredByteSpans,
      });
    }
    if (panelRegions.length > 0 && !stockPanel) {
      verifyRegionsInImage(panelImage, panelRegions, {
        board: "panel",
        owner: patchName,
        scenario,
      });
    }

    let codeRanges = codeRangesFromRegions(mainRegions);
    if (patchName === "key-bus") {
      codeRanges = stripSpan(codeRanges, KB_KBT1_START, KB_KBT1_END);
    }
    const ramRanges: Array<[number, number]> = spec.allocations.main_ram.map(a => [a.start, a.end]);
    const framRanges: Array<[number, number]> = spec.allocations.fram.map(a => [a.start, a.end]);

    let lcSlot: number | null = null;
    let lcEntry: number | null = null;
    if (spec.lifecycle !== null) {
      lcSlot = spec.lifecycle.slot;
      const slotAddr = lifecycleSlotAddress(lcSlot);
      lcEntry = readU32Be(mainImage, slotAddr);
    }

    const symbols: Array<[number, string]> = [];
    if (patchName === "lifecycle-bus") {
      symbols.push([LC_CANCEL_ENTRY, "_lc_cancel"], [LC_CANCEL_ENTRY + 12, "_lc_scheduler"]);
    } else if (patchName === "scratch-bus") {
      symbols.push(
        [SB_ACQUIRE_ENTRY, "_sb_acquire"],
        [SB_INSPECT_ENTRY, "_sb_inspect"],
        [SB_FINISH_ENTRY, "_sb_finish"],
        [SB_CONFIRM_ENTRY, "_sb_confirm"],
      );
      if (lcEntry !== null) symbols.push([lcEntry, "_sb_lifecycle"]);
    } else if (lcEntry !== null) {
      symbols.push([lcEntry, `${patchName}:lifecycle`]);
    }

    const maxScratchBytes = spec.workspace !== null ? spec.workspace.size : 0;
    const scratchOwnerId = spec.workspace !== null ? spec.workspace.owner_id : null;

    actors[patchName] = new ActorPlan({
      name: patchName,
      codeRanges,
      ramRanges,
      framRanges,
      framReadRanges,
      framWriteRanges,
      lifecycleSlot: lcSlot,
      lifecycleEntry: lcEntry,
      maxScratchBytes,
      scratchOwnerId,
      isProvider: isSelectedProvider,
      symbols: dedupeSortSymbols(symbols),
    });
  }

  for (const ov of overlays) {
    if (Object.hasOwn(actors, ov.name)) {
      throw new ContractFailure(
        "contract.duplicate_actor",
        `overlay ${JSON.stringify(ov.name)} collides with installed patch actor`,
        { scenario, patch: ov.name },
      );
    }
    actors[ov.name] = new ActorPlan({
      name: ov.name,
      codeRanges: [...ov.codeRanges],
      ramRanges: [...(ov.ramRanges ?? [])],
      framRanges: [...(ov.framRanges ?? [])],
      lifecycleSlot: ov.lifecycleSlot ?? null,
      lifecycleEntry: ov.lifecycleEntry ?? null,
      maxScratchBytes: ov.maxScratchBytes ?? 0,
      scratchOwnerId: ov.scratchOwnerId ?? null,
      maxCallbackFgInsns: ov.maxCallbackFgInsns ?? null,
      isProvider: false,
      symbols: [...(ov.symbols ?? [])],
    });
    if (ov.exceptions) exceptions.push(...ov.exceptions);
  }

  const lifecycleSlots: Record<number, readonly [number, string]> = {};
  if (active.includes("lifecycle-bus")) {
    for (let slot = 0; slot < LIFECYCLE_SLOT_COUNT; slot++) {
      const addr = lifecycleSlotAddress(slot);
      const ptr = readU32Be(mainImage, addr);
      if (ptr === 0 || ptr === 0xffffffff || !(0x040000 <= ptr && ptr < 0x060000) || (ptr & 1) !== 0) {
        continue;
      }
      const matched = Object.values(actors).filter(a => a.containsPc(ptr));
      if (matched.length === 0) {
        throw new ContractFailure(
          "exec.unknown_actor",
          `lifecycle slot ${slot} in composed image points to unattributed address ${hex6(ptr)}`,
          { scenario, board: "main", entry: `slot ${slot}`, pc: ptr },
        );
      }
      lifecycleSlots[slot] = [ptr, matched[0].name];
    }
  }

  let keybusPlan: KeyBusPlan | null = null;
  if (active.includes("key-bus")) {
    const kbActor = actors["key-bus"];
    if (!kbActor || kbVersion === null) {
      throw new ContractFailure(
        "image.stale_or_mismatch",
        "key-bus contract selected but key-bus actor could not be derived",
        { scenario, board: "main", patch: "key-bus" },
      );
    }
    const verTuple = parseMajorMinor(kbVersion);
    const isV11 = verTuple[0] > 1 || (verTuple[0] === 1 && verTuple[1] >= 1);
    const isV12 = verTuple[0] > 1 || (verTuple[0] === 1 && verTuple[1] >= 2);
    const hasKbt1 =
      mainImage.length >= KB_KBT1_END &&
      bytesEqual(mainImage.subarray(KB_KBT1_START, KB_KBT1_END), KB_KBT1_MAGIC);
    if (isV11 && !hasKbt1) {
      throw new ContractFailure(
        "image.stale_or_mismatch",
        `key-bus ${kbVersion} requires KBT1 marker at ${hex6(KB_KBT1_START)}..${hex6(KB_KBT1_END)}`,
        {
          scenario,
          board: "main",
          patch: "key-bus",
          addr: KB_KBT1_START,
          expected: bytesToHex(KB_KBT1_MAGIC),
          actual: bytesToHex(mainImage.subarray(KB_KBT1_START, KB_KBT1_END)),
        },
      );
    }

    const kbHooks: Record<string, KeyBusHookBinding> = {};
    const kbSyms: Array<[number, string]> = kbActor.symbols.map(([a, n]) => [a, n]);
    for (const [hookName, [hookAddr, isJsr, stockFallback, phase, v11Only]] of Object.entries(
      KB_HOOK_SPECS,
    )) {
      if (v11Only && !isV11) continue;
      const entryPc = decodeH8sxHookTarget(mainImage, hookAddr, {
        isJsr,
        scenario,
        hookName,
      });
      if (KB_KBT1_START <= entryPc && entryPc < KB_KBT1_END) {
        throw new ContractFailure(
          "keybus.kbt1_is_data",
          `key-bus ${hookName} hook at ${hex6(hookAddr)} targets KBT1 data ${hex6(entryPc)}`,
          { scenario, board: "main", patch: "key-bus", pc: entryPc },
        );
      }
      if (!kbActor.containsPc(entryPc)) {
        throw new ContractFailure(
          "image.stale_or_mismatch",
          `key-bus ${hookName} hook at ${hex6(hookAddr)} points outside key-bus code (${hex6(entryPc)})`,
          { scenario, board: "main", patch: "key-bus", addr: hookAddr, pc: entryPc },
        );
      }
      kbHooks[hookName] = {
        name: hookName,
        hookAddr,
        entryPc,
        isJsr,
        stockFallback,
        phase,
      };
      kbSyms.push([entryPc, KB_HOOK_SYMBOL_NAMES[hookName]]);
    }

    actors["key-bus"] = new ActorPlan({
      name: kbActor.name,
      codeRanges: kbActor.codeRanges,
      ramRanges: kbActor.ramRanges,
      framRanges: kbActor.framRanges,
      framReadRanges: kbActor.framReadRanges,
      framWriteRanges: kbActor.framWriteRanges,
      lifecycleSlot: kbActor.lifecycleSlot,
      lifecycleEntry: kbActor.lifecycleEntry,
      maxScratchBytes: kbActor.maxScratchBytes,
      scratchOwnerId: kbActor.scratchOwnerId,
      isProvider: kbActor.isProvider,
      symbols: dedupeSortSymbols(kbSyms),
    });

    const kbTables: Record<string, Record<number, readonly [number, string]>> = {};
    for (const [tableName, [baseAddr, count, v11Only]] of Object.entries(KB_TABLES)) {
      if (v11Only && !isV11) continue;
      const slots: Record<number, readonly [number, string]> = {};
      for (let slot = 0; slot < count; slot++) {
        const slotAddr = baseAddr + slot * PTR_SIZE;
        const ptr = readU32Be(mainImage, slotAddr);
        if (ptr === 0 || ptr === 0xffffffff) continue;
        if (KB_KBT1_START <= ptr && ptr < KB_KBT1_END) {
          throw new ContractFailure(
            "keybus.kbt1_is_data",
            `key-bus ${tableName}[${slot}] points into KBT1 data ${hex6(ptr)}`,
            { scenario, board: "main", entry: `${tableName}[${slot}]`, pc: ptr },
          );
        }
        if (!(0x040000 <= ptr && ptr < 0x060000) || (ptr & 1) !== 0) {
          throw new ContractFailure(
            "exec.unknown_actor",
            `key-bus ${tableName}[${slot}] has invalid handler pointer ${hex8(ptr)}`,
            { scenario, board: "main", entry: `${tableName}[${slot}]`, pc: ptr },
          );
        }
        const matched = Object.values(actors).filter(a => a.containsPc(ptr));
        if (matched.length === 0) {
          throw new ContractFailure(
            "exec.unknown_actor",
            `key-bus ${tableName}[${slot}] points to unattributed address ${hex6(ptr)}`,
            { scenario, board: "main", entry: `${tableName}[${slot}]`, pc: ptr },
          );
        }
        slots[slot] = [ptr, matched[0].name];
      }
      kbTables[tableName] = slots;
    }

    if (isV12) {
      const modalSlots = kbTables.modal_key ?? {};
      for (let ext = 0; ext < KB_MODAL_KEY_EXT_COUNT; ext++) {
        const slotAddr = KB_MODAL_KEY_EXT_BASE + ext * PTR_SIZE;
        const ptr = readU32Be(mainImage, slotAddr);
        if (ptr === 0 || ptr === 0xffffffff) continue;
        const slot = 8 + ext;
        if (KB_KBT1_START <= ptr && ptr < KB_KBT1_END) {
          throw new ContractFailure(
            "keybus.kbt1_is_data",
            `key-bus modal_key[${slot}] points into KBT1 data ${hex6(ptr)}`,
            { scenario, board: "main", entry: `modal_key[${slot}]`, pc: ptr },
          );
        }
        if (!(0x040000 <= ptr && ptr < 0x060000) || (ptr & 1) !== 0) {
          throw new ContractFailure(
            "exec.unknown_actor",
            `key-bus modal_key[${slot}] has invalid handler pointer ${hex8(ptr)}`,
            { scenario, board: "main", entry: `modal_key[${slot}]`, pc: ptr },
          );
        }
        const matched = Object.values(actors).filter(a => a.containsPc(ptr));
        if (matched.length === 0) {
          throw new ContractFailure(
            "exec.unknown_actor",
            `key-bus modal_key[${slot}] points to unattributed address ${hex6(ptr)}`,
            { scenario, board: "main", entry: `modal_key[${slot}]`, pc: ptr },
          );
        }
        modalSlots[slot] = [ptr, matched[0].name];
      }
      kbTables.modal_key = modalSlots;
    }

    keybusPlan = {
      version: kbVersion,
      versionTuple: verTuple,
      hasKbt1,
      hooks: kbHooks,
      tables: kbTables,
      isV11,
    };
  }

  exceptions.push(
    ...defaultContractExceptions({
      mainImage,
      hasKeyBus: active.includes("key-bus"),
      hasFunctionPages: Object.hasOwn(actors, "function-pages"),
      hasMenuBus: Object.hasOwn(actors, "menu-bus") || Object.hasOwn(auxiliaryActors, "menu-bus"),
      hasCwDecode: Object.hasOwn(actors, "cw-decode"),
      hasSwrPlot: Object.hasOwn(actors, "swr-plot"),
      hasSwrSweep: Object.hasOwn(actors, "swr-sweep"),
      hasVoiceMemoryRepeat: Object.hasOwn(actors, "voice-memory-repeat"),
      hasAtasPark: Object.hasOwn(actors, "atas-park"),
    }),
  );

  return new ComposedContractPlan({
    scenario,
    contracts: active,
    mainSha256: mainSha,
    panelSha256: panelSha,
    actors,
    lifecycleSlots,
    exceptions,
    keybus: keybusPlan,
    auxiliaryActors,
    requireLifecycleHit: active.includes("lifecycle-bus"),
    requireScratchHit: active.includes("scratch-bus") && Object.keys(lifecycleSlots).length > 0,
    requireKeybusHit: active.includes("key-bus"),
  });
}

interface CallFrame {
  kind: string;
  actor: string;
  entryPc: number;
  callerPc: number;
  expectedRetPc: number;
  preCallSp: number;
  entrySp: number;
  minSp: number;
  entryFgInsn: number;
  entryTotalInsn: number;
  irqDepth: number;
  savedEr46: [number, number, number];
  savedEr06: number[];
  postStockEr: number[] | null;
  postStockCcr: number | null;
  stockSchedFgInsns: number;
  subFgInsns: number;
  extFgInsns: number;
  stockSchedCalls: number;
  slot: number | null;
  lcEvent: number | null;
  lcReason: number;
  sbApiName: string | null;
  sbCallerActor: string | null;
  sbLcEvent: number | null;
  sbArgEr0: number;
  sbArgEr1: number;
  sbArgEr2: number;
  sbWipedBytes: Set<number>;
  tailFrom: CallFrame | null;
  inspectedToken: number | null;
  inspectedPhase: number | null;
  inspectedSize: number;
  inspectedGeneration: number;
  inspectedOwner: number;
  kbHook: string | null;
  kbIsJsr: boolean;
  kbStockFallback: number | null;
  kbPhase: number | null;
  kbTable: string | null;
  kbPreviewEr2: number | null;
  kbModalSlotsCalled: number[];
  kbModalConsumed: boolean;
  kbPerkeyCalled: boolean;
  kbPerkeyConsumed: boolean;
  kbFChordCalled: boolean;
  kbFChordConsumed: boolean;
  kbTurnSlotsCalled: number[];
  kbTurnConsumed: boolean;
  kbApoResetCalled: boolean;
  kbPreviewSlotsCalled: number[];
  kbPreviewStockCalled: boolean;
  kbShortReleaseSuppressed: boolean;
  kbFHoldCleared: boolean;
  kbFHoldExtended: boolean;
  kbActiveKey: number | null;
}

function makeCallFrame(
  partial: Pick<
    CallFrame,
    | "kind"
    | "actor"
    | "entryPc"
    | "callerPc"
    | "expectedRetPc"
    | "preCallSp"
    | "entrySp"
    | "minSp"
    | "entryFgInsn"
    | "entryTotalInsn"
    | "irqDepth"
  > &
    Partial<CallFrame>,
): CallFrame {
  return {
    savedEr46: [0, 0, 0],
    savedEr06: [],
    postStockEr: null,
    postStockCcr: null,
    stockSchedFgInsns: 0,
    subFgInsns: 0,
    extFgInsns: 0,
    stockSchedCalls: 0,
    slot: null,
    lcEvent: null,
    lcReason: 0,
    sbApiName: null,
    sbCallerActor: null,
    sbLcEvent: null,
    sbArgEr0: 0,
    sbArgEr1: 0,
    sbArgEr2: 0,
    sbWipedBytes: new Set<number>(),
    tailFrom: null,
    inspectedToken: null,
    inspectedPhase: null,
    inspectedSize: 0,
    inspectedGeneration: 0,
    inspectedOwner: 0,
    kbHook: null,
    kbIsJsr: false,
    kbStockFallback: null,
    kbPhase: null,
    kbTable: null,
    kbPreviewEr2: null,
    kbModalSlotsCalled: [],
    kbModalConsumed: false,
    kbPerkeyCalled: false,
    kbPerkeyConsumed: false,
    kbFChordCalled: false,
    kbFChordConsumed: false,
    kbTurnSlotsCalled: [],
    kbTurnConsumed: false,
    kbApoResetCalled: false,
    kbPreviewSlotsCalled: [],
    kbPreviewStockCalled: false,
    kbShortReleaseSuppressed: false,
    kbFHoldCleared: false,
    kbFHoldExtended: false,
    kbActiveKey: null,
    ...partial,
  };
}

function cloneCallFrame(frame: CallFrame): CallFrame {
  return {
    ...frame,
    savedEr46: [frame.savedEr46[0], frame.savedEr46[1], frame.savedEr46[2]],
    savedEr06: [...frame.savedEr06],
    postStockEr: frame.postStockEr ? [...frame.postStockEr] : null,
    sbWipedBytes: new Set(frame.sbWipedBytes),
    tailFrom: frame.tailFrom ? cloneCallFrame(frame.tailFrom) : null,
    kbModalSlotsCalled: [...frame.kbModalSlotsCalled],
    kbTurnSlotsCalled: [...frame.kbTurnSlotsCalled],
    kbPreviewSlotsCalled: [...frame.kbPreviewSlotsCalled],
  };
}

interface ScratchLeaseState {
  phase: number; // 0=RESET/UNINIT, 1=FREE, 2=ACTIVE, 3=CLEANUP
  owner: number;
  generation: number;
  token: number;
  grantSize: number;
  ttl: number;
  reason: number;
  holderActor: string | null;
}

function makeScratchLeaseState(phase = 0): ScratchLeaseState {
  return {
    phase,
    owner: 0,
    generation: 0,
    token: 0,
    grantSize: 0,
    ttl: 0,
    reason: 0,
    holderActor: null,
  };
}

export interface ContractStats {
  eventsSeen: number;
  lifecyclePasses: number;
  lifecycleInits: number;
  lifecycleTicks: number;
  lifecycleCancels: number;
  lifecycleCleanups: number;
  scratchAcquires: number;
  scratchInspects: number;
  scratchFinishes: number;
  scratchConfirms: number;
  keybusDispatches: number;
  keybusModalCalls: number;
  keybusPerkeyCalls: number;
  keybusFChordCalls: number;
  keybusTurnCalls: number;
  keybusPreviewCalls: number;
  keybusShortReleaseSuppressed: number;
  keybusConsumedTurnsApo: number;
  framEvents: number;
  maxCallbackFgInsns: number;
  maxCallbackStackBytes: number;
  maxWrapperFgInsns: number;
  maxWrapperStackBytes: number;
  epochsSeen: number;
}

export interface MonitorCheckpointState {
  frames: CallFrame[];
  irqDepth: number;
  ramClearEpoch: number;
  lcInitWrittenInEpoch: boolean;
  lcInitCompletedInEpoch: boolean;
  lcPendingQueued: number;
  lcPassPendingReason: number;
  lcPassPulseSeen: boolean | null;
  lcPassPhase: number | null;
  lcPassLastSlot: number;
  lcPassPhaseSlots: number[];
  lcPassPhasesSeen: number[];
  lcInitStartedThisPass: boolean;
  sb: ScratchLeaseState;
}

const PHASE_RANK: Readonly<Record<number, number>> = { 0: 0, 2: 1, 3: 2, 1: 3 };

/** Stateful dual-MCU contract verifier consuming chronological `ObsEvent` batches. */
export class AcceptanceContractMonitor {
  readonly plan: ComposedContractPlan;
  readonly stats: ContractStats;

  #frames: CallFrame[] = [];
  #recent: string[] = [];
  #epoch: number | null = null;
  #ramClearEpoch = 0;
  #irqDepth = 0;
  #finalized = false;
  #failed = false;

  #lcInitWrittenInEpoch = false;
  #lcInitCompletedInEpoch = false;
  #lcPendingQueued = 0;
  #lcPassPendingReason = 0;
  #lcPassPulseSeen: boolean | null = null;
  #lcPassPhase: number | null = null;
  #lcPassLastSlot = -1;
  #lcPassPhaseSlots: number[] = [];
  #lcPassPhasesSeen: number[] = [];
  #lcInitStartedThisPass = false;
  readonly #expectedSlots: readonly number[];

  #sb: ScratchLeaseState = makeScratchLeaseState();

  readonly #slotByEntry = new Map<number, readonly [number, string]>();
  readonly #lcActor: ActorPlan | undefined;
  readonly #sbActor: ActorPlan | undefined;
  readonly #kbActor: ActorPlan | undefined;
  readonly #kbHooksByAddr = new Map<number, KeyBusHookBinding>();
  readonly #kbHooksByEntry = new Map<number, KeyBusHookBinding>();

  constructor(plan: ComposedContractPlan) {
    this.plan = plan;
    this.stats = {
      eventsSeen: 0,
      lifecyclePasses: 0,
      lifecycleInits: 0,
      lifecycleTicks: 0,
      lifecycleCancels: 0,
      lifecycleCleanups: 0,
      scratchAcquires: 0,
      scratchInspects: 0,
      scratchFinishes: 0,
      scratchConfirms: 0,
      keybusDispatches: 0,
      keybusModalCalls: 0,
      keybusPerkeyCalls: 0,
      keybusFChordCalls: 0,
      keybusTurnCalls: 0,
      keybusPreviewCalls: 0,
      keybusShortReleaseSuppressed: 0,
      keybusConsumedTurnsApo: 0,
      framEvents: 0,
      maxCallbackFgInsns: 0,
      maxCallbackStackBytes: 0,
      maxWrapperFgInsns: 0,
      maxWrapperStackBytes: 0,
      epochsSeen: 0,
    };

    this.#expectedSlots = Object.keys(plan.lifecycleSlots)
      .map(Number)
      .sort((a, b) => a - b);
    for (const [slotStr, [entryPc, name]] of Object.entries(plan.lifecycleSlots)) {
      this.#slotByEntry.set(entryPc, [Number(slotStr), name]);
    }
    this.#lcActor = plan.actors["lifecycle-bus"];
    this.#sbActor = plan.actors["scratch-bus"];
    this.#kbActor = plan.actors["key-bus"];
    if (plan.keybus !== null) {
      for (const b of Object.values(plan.keybus.hooks)) {
        this.#kbHooksByAddr.set(b.hookAddr, b);
        this.#kbHooksByEntry.set(b.entryPc, b);
      }
    }
  }

  get failed(): boolean {
    return this.#failed;
  }

  #fail(
    rule: string,
    message: string,
    options: {
      ev?: ObsEvent | null;
      patch?: string | null;
      entry?: string | null;
      addr?: number | null;
      width?: number | null;
      accessKind?: string | null;
      expected?: string | null;
      actual?: string | null;
    } = {},
  ): never {
    const ev = options.ev ?? null;
    const pc = ev !== null ? ev.pc : null;
    const board = ev !== null ? ev.board : "main";
    const symbol = pc !== null ? this.plan.formatSymbol(pc) : null;
    this.#failed = true;
    throw new ContractFailure(rule, message, {
      scenario: this.plan.scenario,
      board,
      passNum: this.stats.lifecyclePasses || this.#epoch,
      patch: options.patch ?? (pc !== null ? this.plan.resolveActorName(pc) : null),
      entry: options.entry ?? null,
      symbol,
      pc,
      accessKind: options.accessKind ?? null,
      width: options.width ?? null,
      addr: options.addr ?? null,
      expected: options.expected ?? null,
      actual: options.actual ?? null,
      context: [...this.#recent],
    });
  }

  #formatEventShort(ev: ObsEvent): string {
    const pcSym = this.plan.formatSymbol(ev.pc);
    return (
      `seq=${ev.seq} ep=${ev.epoch} ms=${ev.simMs} ${ev.board}:${ev.kind} ` +
      `pc=${pcSym}(${hex6(ev.pc)}) addr=${hex6(ev.addr)} val=${hexPlain(ev.value)} ` +
      `w=${ev.width} irq=${ev.irqDepth}`
    );
  }

  #resetBootLocalState(clearRamEpoch: boolean): void {
    this.#frames.length = 0;
    this.#irqDepth = 0;
    if (clearRamEpoch) {
      this.#ramClearEpoch += 1;
      this.#lcInitWrittenInEpoch = false;
      this.#lcInitCompletedInEpoch = false;
      this.#lcPendingQueued = 0;
      this.#lcPassPendingReason = 0;
      this.#lcPassPulseSeen = null;
      this.#lcPassPhase = null;
      this.#lcPassLastSlot = -1;
      this.#lcPassPhaseSlots.length = 0;
      this.#lcPassPhasesSeen.length = 0;
      this.#lcInitStartedThisPass = false;
      this.#sb = makeScratchLeaseState();
    }
  }

  #syncEpoch(ev: ObsEvent): void {
    if (this.#epoch === null) {
      this.#epoch = ev.epoch;
      this.stats.epochsSeen = 1;
      return;
    }
    if (ev.epoch === this.#epoch) return;
    if (ev.epoch < this.#epoch) {
      this.#fail(
        "observer.epoch_regression",
        `observer epoch regressed from ${this.#epoch} to ${ev.epoch}`,
        { ev, expected: `>= ${this.#epoch}`, actual: String(ev.epoch) },
      );
    }
    this.#epoch = ev.epoch;
    this.stats.epochsSeen += 1;
    this.#resetBootLocalState(true);
  }

  snapshotState(): MonitorCheckpointState {
    return {
      frames: this.#frames.map(cloneCallFrame),
      irqDepth: this.#irqDepth,
      ramClearEpoch: this.#ramClearEpoch,
      lcInitWrittenInEpoch: this.#lcInitWrittenInEpoch,
      lcInitCompletedInEpoch: this.#lcInitCompletedInEpoch,
      lcPendingQueued: this.#lcPendingQueued,
      lcPassPendingReason: this.#lcPassPendingReason,
      lcPassPulseSeen: this.#lcPassPulseSeen,
      lcPassPhase: this.#lcPassPhase,
      lcPassLastSlot: this.#lcPassLastSlot,
      lcPassPhaseSlots: [...this.#lcPassPhaseSlots],
      lcPassPhasesSeen: [...this.#lcPassPhasesSeen],
      lcInitStartedThisPass: this.#lcInitStartedThisPass,
      sb: { ...this.#sb },
    };
  }

  restoreCheckpointState(state: MonitorCheckpointState, options: { newEpoch: number }): void {
    this.#frames = state.frames.map(cloneCallFrame);
    this.#irqDepth = state.irqDepth;
    this.#ramClearEpoch = state.ramClearEpoch;
    this.#lcInitWrittenInEpoch = state.lcInitWrittenInEpoch;
    this.#lcInitCompletedInEpoch = state.lcInitCompletedInEpoch;
    this.#lcPendingQueued = state.lcPendingQueued;
    this.#lcPassPendingReason = state.lcPassPendingReason;
    this.#lcPassPulseSeen = state.lcPassPulseSeen;
    this.#lcPassPhase = state.lcPassPhase;
    this.#lcPassLastSlot = state.lcPassLastSlot;
    this.#lcPassPhaseSlots = [...state.lcPassPhaseSlots];
    this.#lcPassPhasesSeen = [...state.lcPassPhasesSeen];
    this.#lcInitStartedThisPass = state.lcInitStartedThisPass;
    this.#sb = { ...state.sb };
    this.#epoch = options.newEpoch;
    this.stats.epochsSeen += 1;
  }

  syncPokedHeaderState(options: {
    lcPendingCancel?: number | null;
    sbHeader?: Uint8Array | null;
  }): void {
    if (options.lcPendingCancel !== undefined && options.lcPendingCancel !== null) {
      this.#lcPendingQueued = options.lcPendingCancel & 0xff;
    }
    if (options.sbHeader !== undefined && options.sbHeader !== null && options.sbHeader.length === 8) {
      const hdr = options.sbHeader;
      const token = readU32Be(hdr, 0);
      const ttl = readU16Be(hdr, 4);
      const phase = hdr[6];
      const reason = hdr[7];
      this.#sb.token = token;
      this.#sb.generation = (token >>> 8) & 0xffffff;
      this.#sb.owner = token & 0xff;
      this.#sb.ttl = ttl;
      this.#sb.phase = phase;
      this.#sb.reason = reason;
      if (phase === 1) {
        this.#sb.holderActor = null;
        this.#sb.grantSize = 0;
        this.#revokeAllInspections();
      }
    }
  }

  #actorStackTopSp(active: CallFrame): number {
    let topSp = active.preCallSp;
    if (
      active.kind === "sub_internal" ||
      active.kind === "kb_handler_internal" ||
      active.kind === "lc_internal" ||
      active.kind === "kb_internal"
    ) {
      for (let i = this.#frames.length - 1; i >= 0; i--) {
        const frame = this.#frames[i];
        if (frame.irqDepth !== active.irqDepth || frame.actor !== active.actor) break;
        if (frame.preCallSp > topSp) topSp = frame.preCallSp;
        if (
          frame.kind !== "sub_internal" &&
          frame.kind !== "kb_handler_internal" &&
          frame.kind !== "lc_internal" &&
          frame.kind !== "kb_internal"
        ) {
          break;
        }
      }
    }
    return topSp;
  }

  #activeFrame(): CallFrame | null {
    if (this.#frames.length === 0) return null;
    const top = this.#frames[this.#frames.length - 1];
    if (top.irqDepth !== this.#irqDepth) return null;
    return top;
  }

  #activeInspectionFrame(actorName: string): CallFrame | null {
    if (this.#irqDepth !== 0 || this.#frames.length === 0) return null;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      const frame = this.#frames[i];
      if (frame.irqDepth !== this.#irqDepth) break;
      if (frame.actor !== actorName) break;
      if (
        frame.kind !== "lc_subscriber" &&
        frame.kind !== "sub_internal" &&
        frame.kind !== "ws_client" &&
        frame.kind !== "ws_internal" &&
        frame.kind !== "kb_handler" &&
        frame.kind !== "kb_handler_internal"
      ) {
        break;
      }
      if (
        (frame.kind === "kb_handler" || frame.kind === "kb_handler_internal") &&
        frame.kbTable === "f_preview"
      ) {
        break;
      }
      if (frame.inspectedToken !== null) return frame;
    }
    return null;
  }

  #activeSubscriberFrame(): CallFrame | null {
    if (this.#irqDepth !== 0) return null;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      if (this.#frames[i].kind === "lc_subscriber") return this.#frames[i];
    }
    return null;
  }

  #activeWrapperFrame(): CallFrame | null {
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      if (this.#frames[i].kind === "lc_wrapper") return this.#frames[i];
    }
    return null;
  }

  #recordSp(sp: number): void {
    if (sp < MAIN_STACK_LO || sp > MAIN_STACK_HI) return;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      const frame = this.#frames[i];
      if (sp < frame.minSp) frame.minSp = sp;
      if (
        frame.kind === "stock_sched" ||
        frame.kind === "ws_external" ||
        frame.kind === "ext_service" ||
        frame.kind === "kb_stock_call" ||
        frame.kind === "kb_handler_ext"
      ) {
        break;
      }
    }
  }

  #revokeAllInspections(): void {
    for (const frame of this.#frames) {
      frame.inspectedToken = null;
      frame.inspectedPhase = null;
      frame.inspectedSize = 0;
      frame.inspectedGeneration = 0;
      frame.inspectedOwner = 0;
    }
  }

  #isLifecyclePc(pc: number): boolean {
    return this.#lcActor !== undefined && this.#lcActor.containsPc(pc);
  }

  #isScratchPc(pc: number): boolean {
    return this.#sbActor !== undefined && this.#sbActor.containsPc(pc);
  }

  #isKeybusPc(pc: number): boolean {
    return this.#kbActor !== undefined && this.#kbActor.containsPc(pc);
  }

  #activeKbHandler(): CallFrame | null {
    if (this.#irqDepth !== 0) return null;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      const frame = this.#frames[i];
      if (frame.kind === "kb_handler") return frame;
      if (
        frame.kind !== "kb_handler_internal" &&
        frame.kind !== "kb_handler_ext" &&
        frame.kind !== "ws_client"
      ) {
        break;
      }
    }
    return null;
  }

  #enclosingKbPreviewFrame(): CallFrame | null {
    if (this.#irqDepth !== 0) return null;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      const frame = this.#frames[i];
      if (frame.kind === "kb_handler" && frame.kbTable === "f_preview") return frame;
      if (frame.kind !== "kb_handler_internal" && frame.kind !== "kb_handler_ext") break;
    }
    return null;
  }

  #activeKbDispatch(): CallFrame | null {
    if (this.#irqDepth !== 0) return null;
    for (let i = this.#frames.length - 1; i >= 0; i--) {
      const frame = this.#frames[i];
      if (frame.kind === "kb_dispatch") return frame;
      if (frame.kind !== "kb_internal" && frame.kind !== "kb_stock_call") break;
    }
    return null;
  }

  #checkKbt1NotExecuted(addr: number, ev: ObsEvent, kind: string): void {
    if (
      this.plan.contracts.includes("key-bus") &&
      this.plan.keybus !== null &&
      (this.plan.keybus.hasKbt1 || this.plan.keybus.isV11) &&
      KB_KBT1_START <= addr &&
      addr < KB_KBT1_END
    ) {
      this.#fail(
        "keybus.kbt1_is_data",
        `attempted to execute KBT1 ABI marker data at ${hex6(addr)} (${kind})`,
        {
          ev,
          patch: "key-bus",
          entry: "KBT1",
          addr,
          accessKind: kind,
          expected: "KBT1 (0x041dfc..0x041e00) is read-only data, never code",
          actual: `${kind} ${hex6(addr)}`,
        },
      );
    }
  }

  #matchesMemException(params: {
    actor: string;
    phase: string;
    kind: string;
    addr: number;
    width: number;
    value: number;
  }): boolean {
    return this.plan.exceptions.some(exc => exc.matchesMem(params));
  }

  #matchesEdgeException(params: {
    actor: string;
    phase: string;
    kind: string;
    target: number;
  }): boolean {
    return this.plan.exceptions.some(exc => exc.matchesEdge(params));
  }

  #phaseLabel(frame: CallFrame | null): string {
    if (frame === null) return "GLOBAL";
    if (frame.lcEvent !== null) {
      return LIFECYCLE_EVENT_NAMES[frame.lcEvent] ?? `EVENT_${frame.lcEvent}`;
    }
    if (frame.kbHook !== null) return `kb_${frame.kbHook}`;
    if (frame.kind === "kb_internal") {
      const disp = this.#activeKbDispatch();
      if (disp !== null && disp.kbHook !== null) return `kb_${disp.kbHook}`;
    }
    if (frame.kbTable !== null) return `kb_${frame.kbTable}`;
    return frame.kind;
  }

  feedAll(events: Iterable<ObsEvent>): void {
    for (const ev of events) {
      this.feed(ev);
    }
  }

  feedUntilQuiesced(events: Iterable<ObsEvent>): boolean {
    if (this.#frames.length === 0) return true;
    for (const ev of events) {
      this.feed(ev);
      if (this.#frames.length === 0) return true;
    }
    return false;
  }

  feed(ev: ObsEvent): void {
    this.stats.eventsSeen += 1;
    this.#syncEpoch(ev);
    this.#recent.push(this.#formatEventShort(ev));
    if (this.#recent.length > 8) this.#recent.shift();

    if (ev.board === "fram") {
      this.#handleFramEvent(ev);
      return;
    }
    if (ev.board !== "main") return;

    this.#irqDepth = ev.irqDepth;
    this.#checkKbt1NotExecuted(ev.pc, ev, ev.kind);
    const kind = ev.kind;

    if (kind === "irq" || kind === "trap" || kind === "rte") {
      this.#recordSp(ev.sp);
      return;
    }
    if (
      kind === "data_read" ||
      kind === "data_write" ||
      kind === "exc_read" ||
      kind === "exc_write"
    ) {
      this.#recordSp(ev.sp);
      if (kind === "data_read") this.#handleDataRead(ev);
      else if (kind === "data_write") this.#handleDataWrite(ev);
      return;
    }
    if (kind === "call") {
      this.#recordSp(ev.sp);
      this.#handleCall(ev);
      return;
    }
    if (kind === "return") {
      this.#recordSp(ev.sp);
      this.#handleReturn(ev);
      return;
    }
    if (kind === "jump" || kind === "bra_s") {
      this.#recordSp(ev.sp);
      this.#handleJump(ev);
    }
  }

  #handleFramEvent(ev: ObsEvent): void {
    this.stats.framEvents += 1;
    const initActor = this.plan.resolveAnyActor(ev.initiatorPc);
    const curActor = this.plan.resolveAnyActor(ev.pc);
    let offender = initActor ?? curActor;
    if (offender === null) {
      for (let i = this.#frames.length - 1; i >= 0; i--) {
        const frame = this.#frames[i];
        if (frame.kind === "stock_sched") break;
        if (
          (frame.kind === "kb_handler_ext" ||
            frame.kind === "ws_external" ||
            frame.kind === "ext_service") &&
          frame.actor === "stock" &&
          !KB_FRAM_PRIMITIVE_ENTRIES.includes(frame.entryPc)
        ) {
          break;
        }
        const cand =
          this.plan.actors[frame.actor] ?? this.plan.auxiliaryActors[frame.actor] ?? null;
        if (cand !== null) {
          offender = cand;
          break;
        }
      }
    }
    if (offender === null) return;

    if (ev.kind === "fram_incomplete" || ev.kind === "fram_unknown_cmd") {
      this.#fail(
        "fram.incomplete",
        `${offender.name} caused incomplete/ambiguous FRAM transaction (${ev.kind})`,
        { ev, patch: offender.name, addr: ev.addr, accessKind: ev.kind },
      );
    }
    if (ev.kind === "fram_read" || ev.kind === "fram_write") {
      if (
        !offender.allowsFram(ev.kind, ev.addr, 1) &&
        !this.#matchesMemException({
          actor: offender.name,
          phase: "GLOBAL",
          kind: ev.kind,
          addr: ev.addr,
          width: 1,
          value: ev.value,
        })
      ) {
        this.#fail(
          "fram.unauthorized",
          `${offender.name} initiated unauthorized FRAM ${ev.kind} at ${hex4(ev.addr)}`,
          {
            ev,
            patch: offender.name,
            addr: ev.addr,
            width: 1,
            accessKind: ev.kind,
            expected: "declared allocations.fram or allocations.fram_access",
            actual: `FRAM ${hex4(ev.addr)}`,
          },
        );
      }
    } else if (ev.kind === "fram_wren") {
      if (
        !offender.hasFramWrite() &&
        !this.plan.exceptions.some(
          exc => exc.actor === offender.name && exc.accessKind === "fram_write",
        )
      ) {
        this.#fail(
          "fram.unauthorized",
          `${offender.name} issued unauthorized FRAM SPI command ${ev.kind}`,
          {
            ev,
            patch: offender.name,
            addr: ev.addr,
            width: 1,
            accessKind: ev.kind,
            expected: "declared allocations.fram or write allocations.fram_access",
            actual: ev.kind,
          },
        );
      }
    } else if (
      !offender.hasFramAccess() &&
      !this.plan.exceptions.some(
        exc =>
          exc.actor === offender.name &&
          (exc.accessKind === "fram_read" || exc.accessKind === "fram_write"),
      )
    ) {
      this.#fail(
        "fram.unauthorized",
        `${offender.name} issued unauthorized FRAM SPI command ${ev.kind}`,
        {
          ev,
          patch: offender.name,
          addr: ev.addr,
          width: 1,
          accessKind: ev.kind,
          expected: "declared allocations.fram or allocations.fram_access",
          actual: ev.kind,
        },
      );
    }
  }

  #enterKbDispatch(binding: KeyBusHookBinding, ev: ObsEvent, isCall: boolean): void {
    if (ev.irqDepth > 0) {
      this.#fail(
        "keybus.isr_forbidden",
        `ISR (irq_depth=${ev.irqDepth}) entered key-bus ${binding.name} hook ${hex6(binding.entryPc)}`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${binding.name}`,
          addr: binding.entryPc,
          expected: "irq_depth == 0",
          actual: `irq_depth=${ev.irqDepth}`,
        },
      );
    }
    if (this.#frames.some(f => f.kind === "kb_dispatch" && f.kbHook === binding.name)) {
      this.#fail(
        "keybus.no_recursion",
        `re-entrant key-bus dispatch into ${binding.name} (${hex6(binding.entryPc)})`,
        { ev, patch: "key-bus", entry: `kb_${binding.name}`, addr: binding.entryPc },
      );
    }
    this.stats.keybusDispatches += 1;
    const preSp = isCall || binding.name !== "turn" ? (ev.sp + 4) & 0x00ffffff : ev.sp;
    this.#frames.push(
      makeCallFrame({
        kind: "kb_dispatch",
        actor: "key-bus",
        entryPc: binding.entryPc,
        callerPc: ev.pc,
        expectedRetPc: isCall ? ev.value : -1,
        preCallSp: preSp,
        entrySp: ev.sp,
        minSp: ev.sp,
        entryFgInsn: ev.fgInsn,
        entryTotalInsn: ev.insn,
        irqDepth: ev.irqDepth,
        savedEr46: [ev.er[4], ev.er[5], ev.er[6]],
        savedEr06: ev.er.slice(0, 7),
        kbHook: binding.name,
        kbIsJsr: binding.isJsr,
        kbStockFallback: binding.stockFallback,
        kbPhase: binding.phase,
      }),
    );
  }

  #expectedKbModalSlots(hookName: string): number[] {
    const kb = this.plan.keybus;
    if (kb === null) return [];
    const modal = kb.tables.modal_key ?? {};
    const keys = Object.keys(modal)
      .map(Number)
      .sort((a, b) => a - b);
    if (hookName === "repeat" || hookName === "final") {
      return keys.filter(s => s >= 4);
    }
    return keys;
  }

  #resolveKbHandlerCall(
    disp: CallFrame,
    target: number,
    ev: ObsEvent,
  ): readonly [string, number, string] | null {
    const kb = this.plan.keybus;
    if (kb === null || disp.kbHook === null) return null;
    const hook = disp.kbHook;
    const er0 = ev.er[0] >>> 0;
    const r0l = er0 & 0xff;
    const r0h = (er0 >>> 8) & 0xff;
    const er3 = ev.er[3] >>> 0;

    const match8SlotTable = (
      tableName: string,
      baseAddr: number,
      called: readonly number[],
    ): readonly [string, number, string] | null => {
      const slots = kb.tables[tableName] ?? {};
      if (baseAddr + 4 <= er3 && er3 <= baseAddr + 32 && (er3 - baseAddr) % 4 === 0) {
        const slot = Math.trunc((er3 - baseAddr) / 4) - 1;
        const info = slots[slot];
        if (info !== undefined && info[0] === target) {
          return [tableName, slot, info[1]];
        }
      }
      const last = called.length > 0 ? called[called.length - 1] : -1;
      const cands = Object.keys(slots)
        .map(Number)
        .sort((a, b) => a - b)
        .filter(s => slots[s][0] === target);
      if (cands.length === 0) return null;
      for (const s of cands) {
        if (s > last) return [tableName, s, slots[s][1]];
      }
      return [tableName, cands[0], slots[cands[0]][1]];
    };

    if (hook === "turn") return match8SlotTable("turn", 0x0402c0, disp.kbTurnSlotsCalled);
    if (hook === "f_preview") {
      return match8SlotTable("f_preview", 0x040280, disp.kbPreviewSlotsCalled);
    }
    if (hook === "repeat" || hook === "final") {
      const modalHit = match8SlotTable("modal_key", 0x0402a0, disp.kbModalSlotsCalled);
      if (modalHit !== null) return modalHit;
      for (const tbl of ["press", "short_release", "long_hold", "multi_press", "f_chord"]) {
        const info = kb.tables[tbl]?.[r0l];
        if (info !== undefined && info[0] === target) return [tbl, r0l, info[1]];
      }
      return null;
    }

    if (0x0402a4 <= er3 && er3 <= 0x0402c0 && (er3 - 0x0402a0) % 4 === 0) {
      const slot = Math.trunc((er3 - 0x0402a0) / 4) - 1;
      const info = kb.tables.modal_key?.[slot];
      if (info !== undefined && info[0] === target) return ["modal_key", slot, info[1]];
    }
    if (
      KB_MODAL_KEY_EXT_BASE + 4 <= er3 &&
      er3 <= KB_MODAL_KEY_EXT_BASE + KB_MODAL_KEY_EXT_COUNT * PTR_SIZE &&
      (er3 - KB_MODAL_KEY_EXT_BASE) % 4 === 0
    ) {
      const slot = 8 + Math.trunc((er3 - KB_MODAL_KEY_EXT_BASE) / 4) - 1;
      const info = kb.tables.modal_key?.[slot];
      if (info !== undefined && info[0] === target) return ["modal_key", slot, info[1]];
    }

    const modalHit = match8SlotTable("modal_key", 0x0402a0, disp.kbModalSlotsCalled);
    const fChordInfo = hook === "multi_press" ? kb.tables.f_chord?.[r0l] : undefined;
    const fChordHit: readonly [string, number, string] | null =
      fChordInfo !== undefined && fChordInfo[0] === target ? ["f_chord", r0l, fChordInfo[1]] : null;
    const perkeyInfo = kb.tables[hook]?.[r0l];
    const perkeyHit: readonly [string, number, string] | null =
      perkeyInfo !== undefined && perkeyInfo[0] === target ? [hook, r0l, perkeyInfo[1]] : null;

    if (modalHit !== null) {
      if (
        (fChordHit === null && perkeyHit === null) ||
        (!disp.kbPerkeyCalled &&
          !disp.kbFChordCalled &&
          r0h === disp.kbPhase &&
          !disp.kbModalSlotsCalled.includes(modalHit[1]))
      ) {
        return modalHit;
      }
    }
    if (fChordHit !== null && (perkeyHit === null || !disp.kbFChordCalled)) return fChordHit;
    if (perkeyHit !== null) return perkeyHit;
    return modalHit;
  }

  #validateAndPushKbHandler(
    disp: CallFrame,
    table: string,
    slot: number,
    actorName: string,
    target: number,
    ev: ObsEvent,
  ): void {
    const hook = disp.kbHook ?? "";
    const r0l = ev.er[0] & 0xff;
    const r0h = (ev.er[0] >>> 8) & 0xff;

    if (hook === "repeat" || hook === "final") {
      if (table !== "modal_key" || slot < 4) {
        this.#fail(
          "keybus.extended_phase_slot",
          `key-bus ${hook} (phase ${disp.kbPhase}) dispatched to ${table}[${slot}] (${actorName}); only modal_key[4..7] may receive extended phases`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: "modal_key[4..7]",
            actual: `${table}[${slot}]`,
          },
        );
      }
    }

    if (table === "modal_key") {
      if (disp.kbPerkeyCalled || disp.kbFChordCalled) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} called modal_key[${slot}] (${actorName}) after per-key/f_chord handler`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: "modal_key before per-key/f_chord",
            actual: `modal_key[${slot}] after per-key`,
          },
        );
      }
      if (disp.kbModalConsumed) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} continued calling modal_key[${slot}] (${actorName}) after earlier modal handler consumed event`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: "stop scan on first nonzero modal return",
            actual: `modal_key[${slot}]`,
          },
        );
      }
      const expectedModal = this.#expectedKbModalSlots(hook);
      const nextIdx = disp.kbModalSlotsCalled.length;
      if (nextIdx >= expectedModal.length || slot !== expectedModal[nextIdx]) {
        const expectedSlot = nextIdx < expectedModal.length ? expectedModal[nextIdx] : null;
        this.#fail(
          "keybus.slot_order",
          `key-bus ${hook} called modal_key[${slot}], expected next populated slot ${expectedSlot}`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: `modal_key[${expectedSlot}]`,
            actual: `modal_key[${slot}]`,
          },
        );
      }
      if (disp.kbPhase !== null && r0h !== disp.kbPhase) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} passed phase r0h=${r0h} to modal_key[${slot}], expected ${disp.kbPhase}`,
          {
            ev,
            patch: "key-bus",
            entry: `modal_key[${slot}]`,
            addr: target,
            expected: String(disp.kbPhase),
            actual: String(r0h),
          },
        );
      }
      if (disp.kbActiveKey === null) {
        disp.kbActiveKey = r0l;
      } else if (r0l !== disp.kbActiveKey) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} passed key r0l=${r0l} to modal_key[${slot}] for dispatched active_key_code=${disp.kbActiveKey}`,
          {
            ev,
            patch: "key-bus",
            entry: `modal_key[${slot}]`,
            addr: target,
            expected: String(disp.kbActiveKey),
            actual: String(r0l),
          },
        );
      }
      disp.kbModalSlotsCalled.push(slot);
      this.stats.keybusModalCalls += 1;
    } else if (table === "f_chord") {
      const expectedModal = this.#expectedKbModalSlots(hook);
      if (disp.kbModalConsumed) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} called f_chord[${slot}] (${actorName}) after modal handler consumed event`,
          { ev, patch: "key-bus", entry: `kb_${hook}`, addr: target },
        );
      }
      if (!arrayEqual(disp.kbModalSlotsCalled, expectedModal)) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} called f_chord[${slot}] before checking all modal_key slots [${expectedModal.join(", ")}] (called [${disp.kbModalSlotsCalled.join(", ")}])`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: JSON.stringify(expectedModal),
            actual: JSON.stringify(disp.kbModalSlotsCalled),
          },
        );
      }
      if (disp.kbFChordCalled || disp.kbFChordConsumed) {
        this.#fail(
          "keybus.consumption_fallback",
          `key-bus ${hook} called f_chord[${slot}] (${actorName}) more than once in the same dispatch`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: "at most one f_chord call per dispatch",
            actual: `repeated f_chord[${slot}]`,
          },
        );
      }
      if (disp.kbPerkeyCalled) {
        this.#fail(
          "keybus.slot_order",
          `key-bus ${hook} called f_chord[${slot}] after multi_press per-key handler`,
          { ev, patch: "key-bus", entry: `kb_${hook}`, addr: target },
        );
      }
      if (disp.kbActiveKey !== 1) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} called f_chord[${slot}] (${actorName}) with active_key_code=${disp.kbActiveKey}, expected 1 ([F])`,
          {
            ev,
            patch: "key-bus",
            entry: `f_chord[${slot}]`,
            addr: target,
            expected: "active_key_code=1 ([F])",
            actual: String(disp.kbActiveKey),
          },
        );
      }
      if (slot === 1 || r0l !== slot) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} passed key r0l=${r0l} to f_chord[${slot}]`,
          {
            ev,
            patch: "key-bus",
            entry: `f_chord[${slot}]`,
            addr: target,
            expected: `slot != 1 and r0l == ${slot}`,
            actual: `slot=${slot}, r0l=${r0l}`,
          },
        );
      }
      disp.kbFChordCalled = true;
      this.stats.keybusFChordCalls += 1;
    } else if (
      table === "press" ||
      table === "short_release" ||
      table === "long_hold" ||
      table === "multi_press"
    ) {
      const expectedModal = this.#expectedKbModalSlots(hook);
      if (disp.kbModalConsumed || disp.kbFChordConsumed) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} called ${table}[${slot}] (${actorName}) after higher-priority handler consumed event`,
          { ev, patch: "key-bus", entry: `kb_${hook}`, addr: target },
        );
      }
      if (disp.kbPerkeyCalled || disp.kbPerkeyConsumed) {
        this.#fail(
          "keybus.consumption_fallback",
          `key-bus ${hook} called ${table}[${slot}] (${actorName}) more than once in the same dispatch`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: "at most one per-key handler call per dispatch",
            actual: `repeated ${table}[${slot}]`,
          },
        );
      }
      if (!arrayEqual(disp.kbModalSlotsCalled, expectedModal)) {
        this.#fail(
          "keybus.modal_priority",
          `key-bus ${hook} called ${table}[${slot}] before checking all modal_key slots [${expectedModal.join(", ")}] (called [${disp.kbModalSlotsCalled.join(", ")}])`,
          {
            ev,
            patch: "key-bus",
            entry: `kb_${hook}`,
            addr: target,
            expected: JSON.stringify(expectedModal),
            actual: JSON.stringify(disp.kbModalSlotsCalled),
          },
        );
      }
      if (r0l !== slot) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} passed key r0l=${r0l} to ${table}[${slot}]`,
          {
            ev,
            patch: "key-bus",
            entry: `${table}[${slot}]`,
            addr: target,
            expected: String(slot),
            actual: String(r0l),
          },
        );
      }
      if (disp.kbActiveKey !== null && slot !== disp.kbActiveKey) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus ${hook} called ${table}[${slot}] for dispatched active_key_code=${disp.kbActiveKey}`,
          {
            ev,
            patch: "key-bus",
            entry: `${table}[${slot}]`,
            addr: target,
            expected: `${table}[${disp.kbActiveKey}]`,
            actual: `${table}[${slot}]`,
          },
        );
      }
      disp.kbPerkeyCalled = true;
      this.stats.keybusPerkeyCalls += 1;
    } else if (table === "turn") {
      if (disp.kbTurnConsumed) {
        this.#fail(
          "keybus.consumption_fallback",
          `key-bus turn continued calling turn[${slot}] (${actorName}) after earlier turn handler consumed rotation`,
          { ev, patch: "key-bus", entry: "kb_turn", addr: target },
        );
      }
      const expectedTurns =
        this.plan.keybus !== null
          ? Object.keys(this.plan.keybus.tables.turn ?? {})
              .map(Number)
              .sort((a, b) => a - b)
          : [];
      const nextIdx = disp.kbTurnSlotsCalled.length;
      if (nextIdx >= expectedTurns.length || slot !== expectedTurns[nextIdx]) {
        const expectedSlot = nextIdx < expectedTurns.length ? expectedTurns[nextIdx] : null;
        this.#fail(
          "keybus.slot_order",
          `key-bus turn called turn[${slot}], expected next populated slot ${expectedSlot}`,
          {
            ev,
            patch: "key-bus",
            entry: "kb_turn",
            addr: target,
            expected: `turn[${expectedSlot}]`,
            actual: `turn[${slot}]`,
          },
        );
      }
      if (r0h !== 0 && r0h !== 4) {
        this.#fail(
          "keybus.phase_mismatch",
          `key-bus turn passed invalid direction r0h=${r0h} to turn[${slot}] (expected 0 forward or 4 reverse)`,
          {
            ev,
            patch: "key-bus",
            entry: `turn[${slot}]`,
            addr: target,
            expected: "0 or 4",
            actual: String(r0h),
          },
        );
      }
      disp.kbTurnSlotsCalled.push(slot);
      this.stats.keybusTurnCalls += 1;
    } else if (table === "f_preview") {
      if (!disp.kbPreviewStockCalled) {
        this.#fail(
          "keybus.preview_order",
          `key-bus _kb_softkey_preview called f_preview[${slot}] (${actorName}) before stock panel_format_function_label`,
          { ev, patch: "key-bus", entry: "kb_f_preview", addr: target },
        );
      }
      const expectedPrev =
        this.plan.keybus !== null
          ? Object.keys(this.plan.keybus.tables.f_preview ?? {})
              .map(Number)
              .sort((a, b) => a - b)
          : [];
      const nextIdx = disp.kbPreviewSlotsCalled.length;
      if (nextIdx >= expectedPrev.length || slot !== expectedPrev[nextIdx]) {
        const expectedSlot = nextIdx < expectedPrev.length ? expectedPrev[nextIdx] : null;
        this.#fail(
          "keybus.slot_order",
          `key-bus f_preview called slot ${slot}, expected next populated slot ${expectedSlot}`,
          {
            ev,
            patch: "key-bus",
            entry: "kb_f_preview",
            addr: target,
            expected: `f_preview[${expectedSlot}]`,
            actual: `f_preview[${slot}]`,
          },
        );
      }
      if (disp.postStockEr !== null) {
        const expectedEr2 = (disp.postStockEr[2] - 124) & 0x00ffffff;
        const actualEr2 = ev.er[2] & 0x00ffffff;
        if (actualEr2 !== expectedEr2) {
          this.#fail(
            "keybus.preview_bounds",
            `key-bus passed ER2=${hex6(actualEr2)} to f_preview[${slot}] (${actorName}), expected payload base ${hex6(expectedEr2)}`,
            {
              ev,
              patch: "key-bus",
              entry: `f_preview[${slot}]`,
              addr: target,
              expected: hex6(expectedEr2),
              actual: hex6(actualEr2),
            },
          );
        }
      }
      disp.kbPreviewSlotsCalled.push(slot);
      this.stats.keybusPreviewCalls += 1;
    }

    this.#revokeAllInspections();
    this.#frames.push(
      makeCallFrame({
        kind: "kb_handler",
        actor: actorName,
        entryPc: target,
        callerPc: ev.pc,
        expectedRetPc: ev.value,
        preCallSp: (ev.sp + 4) & 0x00ffffff,
        entrySp: ev.sp,
        minSp: ev.sp,
        entryFgInsn: ev.fgInsn,
        entryTotalInsn: ev.insn,
        irqDepth: ev.irqDepth,
        savedEr46: [ev.er[4], ev.er[5], ev.er[6]],
        slot,
        kbTable: table,
        kbPhase: disp.kbPhase,
        kbPreviewEr2: table === "f_preview" ? ev.er[2] : null,
      }),
    );
  }

  #finishKbDispatchFallbackJump(disp: CallFrame, target: number, ev: ObsEvent): void {
    const hook = disp.kbHook ?? "";
    if (ev.sp !== disp.entrySp) {
      this.#fail(
        "keybus.abi_regs",
        `key-bus ${hook} jumped to ${hex6(target)} with unbalanced SP ${hex6(ev.sp)} != entry SP ${hex6(disp.entrySp)}`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          addr: target,
          expected: hex6(disp.entrySp),
          actual: hex6(ev.sp),
        },
      );
    }

    if (hook === "turn") {
      if (target === KB_MULTI_CONTINUE) {
        if (disp.kbTurnConsumed) {
          this.#fail(
            "keybus.consumption_fallback",
            "key-bus _kb_turn fell through to stock multi_continue (0x00b938) after a turn handler consumed rotation",
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              addr: target,
              expected: "jmp multi_finish (0x00b990)",
              actual: "jmp multi_continue (0x00b938)",
            },
          );
        }
        const expectedTurns =
          this.plan.keybus !== null
            ? Object.keys(this.plan.keybus.tables.turn ?? {})
                .map(Number)
                .sort((a, b) => a - b)
            : [];
        if (!arrayEqual(disp.kbTurnSlotsCalled, expectedTurns)) {
          this.#fail(
            "keybus.slot_order",
            `key-bus _kb_turn fell through after checking slots [${disp.kbTurnSlotsCalled.join(", ")}], expected [${expectedTurns.join(", ")}]`,
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              addr: target,
              expected: JSON.stringify(expectedTurns),
              actual: JSON.stringify(disp.kbTurnSlotsCalled),
            },
          );
        }
        if (disp.savedEr06.length > 0 && !arrayEqual(ev.er.slice(0, 7), disp.savedEr06)) {
          this.#fail(
            "keybus.abi_regs",
            "key-bus _kb_turn clobbered ER0..ER6 before stock fallback",
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              expected: formatHexTuple(disp.savedEr06),
              actual: formatHexTuple(ev.er.slice(0, 7)),
            },
          );
        }
        this.#frames.pop();
        return;
      }
      if (target === KB_MULTI_FINISH) {
        if (!disp.kbTurnConsumed) {
          this.#fail(
            "keybus.consumption_fallback",
            "key-bus _kb_turn jumped to multi_finish (0x00b990) without any turn handler consuming rotation",
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              addr: target,
              expected: "jmp multi_continue (0x00b938)",
              actual: "jmp multi_finish (0x00b990)",
            },
          );
        }
        if (!disp.kbApoResetCalled) {
          this.#fail(
            "keybus.turn_apo_required",
            "key-bus _kb_turn consumed rotation and jumped to multi_finish (0x00b990) without calling apo_timer_reset (0x02afd8)",
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              addr: target,
              expected: "jsr apo_timer_reset (0x02afd8) before multi_finish",
              actual: "no apo_timer_reset call",
            },
          );
        }
        if (!arrayEqual([ev.er[4], ev.er[5], ev.er[6]], disp.savedEr46)) {
          this.#fail(
            "keybus.abi_regs",
            "key-bus _kb_turn clobbered ER4..ER6 before multi_finish",
            {
              ev,
              patch: "key-bus",
              entry: "kb_turn",
              expected: formatHexTuple(disp.savedEr46),
              actual: formatHexTuple(ev.er.slice(4, 7)),
            },
          );
        }
        this.stats.keybusConsumedTurnsApo += 1;
        this.#frames.pop();
        return;
      }
      this.#fail(
        "exec.unexpected_call",
        `key-bus _kb_turn jumped to unexpected target ${hex6(target)}`,
        { ev, patch: "key-bus", entry: "kb_turn", addr: target, accessKind: "jump" },
      );
    }

    if (disp.kbStockFallback === null || target !== disp.kbStockFallback) {
      this.#fail(
        "exec.unexpected_call",
        `key-bus ${hook} jumped to unexpected target ${hex6(target)} (expected stock fallback ${hex6(disp.kbStockFallback ?? 0)})`,
        { ev, patch: "key-bus", entry: `kb_${hook}`, addr: target, accessKind: "jump" },
      );
    }
    if (disp.kbModalConsumed || disp.kbFChordConsumed || disp.kbPerkeyConsumed) {
      this.#fail(
        "keybus.consumption_fallback",
        `key-bus ${hook} fell through to stock ${hex6(target)} after a handler consumed the event`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          addr: target,
          expected: "return without stock fallback",
          actual: `jmp ${hex6(target)}`,
        },
      );
    }
    const expectedModal = this.#expectedKbModalSlots(hook);
    if (!arrayEqual(disp.kbModalSlotsCalled, expectedModal)) {
      this.#fail(
        "keybus.modal_priority",
        `key-bus ${hook} fell through to stock after checking modal_key slots [${disp.kbModalSlotsCalled.join(", ")}], expected [${expectedModal.join(", ")}]`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          addr: target,
          expected: JSON.stringify(expectedModal),
          actual: JSON.stringify(disp.kbModalSlotsCalled),
        },
      );
    }
    if (
      (hook === "press" ||
        hook === "short_release" ||
        hook === "long_hold" ||
        hook === "multi_press") &&
      disp.kbActiveKey !== null &&
      this.plan.keybus !== null &&
      Object.hasOwn(this.plan.keybus.tables[hook] ?? {}, disp.kbActiveKey) &&
      !disp.kbPerkeyCalled
    ) {
      this.#fail(
        "keybus.slot_order",
        `key-bus ${hook} fell through to stock ${hex6(target)} without calling populated ${hook}[${disp.kbActiveKey}]`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          addr: target,
          expected: `${hook}[${disp.kbActiveKey}] called before stock fallback`,
          actual: "skipped per-key slot",
        },
      );
    }
    if (disp.savedEr06.length > 0 && !arrayEqual(ev.er.slice(0, 7), disp.savedEr06)) {
      this.#fail(
        "keybus.abi_regs",
        `key-bus ${hook} clobbered ER0..ER6 before stock fallback`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          expected: formatHexTuple(disp.savedEr06),
          actual: formatHexTuple(ev.er.slice(0, 7)),
        },
      );
    }
    this.#frames.pop();
  }

  #finishKbDispatchReturn(disp: CallFrame, ev: ObsEvent): void {
    const hook = disp.kbHook ?? "";
    if (hook === "turn") {
      this.#fail(
        "keybus.consumption_fallback",
        "key-bus _kb_turn returned via RTS instead of jumping to multi_continue or multi_finish",
        { ev, patch: "key-bus", entry: "kb_turn" },
      );
    }
    if (hook === "f_preview") {
      if (!disp.kbPreviewStockCalled) {
        this.#fail(
          "keybus.preview_order",
          "key-bus _kb_softkey_preview returned without calling stock panel_format_function_label",
          { ev, patch: "key-bus", entry: "kb_f_preview" },
        );
      }
      if (disp.kbPreviewSlotsCalled.length > 0) {
        const expectedPrev =
          this.plan.keybus !== null
            ? Object.keys(this.plan.keybus.tables.f_preview ?? {})
                .map(Number)
                .sort((a, b) => a - b)
            : [];
        if (!arrayEqual(disp.kbPreviewSlotsCalled, expectedPrev)) {
          this.#fail(
            "keybus.slot_order",
            `key-bus _kb_softkey_preview called slots [${disp.kbPreviewSlotsCalled.join(", ")}], expected [${expectedPrev.join(", ")}]`,
            {
              ev,
              patch: "key-bus",
              entry: "kb_f_preview",
              expected: JSON.stringify(expectedPrev),
              actual: JSON.stringify(disp.kbPreviewSlotsCalled),
            },
          );
        }
      }
      if (disp.postStockEr !== null && !arrayEqual(ev.er.slice(0, 7), disp.postStockEr)) {
        this.#fail(
          "keybus.abi_regs",
          "key-bus _kb_softkey_preview clobbered post-stock ER0..ER6",
          {
            ev,
            patch: "key-bus",
            entry: "kb_f_preview",
            expected: formatHexTuple(disp.postStockEr),
            actual: formatHexTuple(ev.er.slice(0, 7)),
          },
        );
      }
      return;
    }

    const handlerConsumed =
      disp.kbModalConsumed || disp.kbFChordConsumed || disp.kbPerkeyConsumed;
    const expectedModal = this.#expectedKbModalSlots(hook);
    const modalComplete = arrayEqual(disp.kbModalSlotsCalled, expectedModal);
    const builtinConsumed =
      disp.kbActiveKey === 1 &&
      modalComplete &&
      ((hook === "long_hold" && disp.kbFHoldExtended) ||
        (hook === "short_release" && disp.kbFHoldCleared && disp.kbShortReleaseSuppressed));

    if (!(handlerConsumed || builtinConsumed)) {
      this.#fail(
        "keybus.consumption_fallback",
        `key-bus ${hook} returned without falling through to stock ${hex6(disp.kbStockFallback ?? 0)} even though no handler consumed the event`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          expected: `jmp ${hex6(disp.kbStockFallback ?? 0)}`,
          actual: "rts (dropped)",
        },
      );
    }
    if (hook === "short_release") {
      if (!disp.kbShortReleaseSuppressed) {
        this.#fail(
          "keybus.short_release_suppression",
          "key-bus _kb_short_release consumed release without setting key_event_flags (0xff200f) bit 0 to suppress stock final release",
          {
            ev,
            patch: "key-bus",
            entry: "kb_short_release",
            expected: "key_event_flags bit 0 set",
            actual: "bit 0 not written",
          },
        );
      }
      this.stats.keybusShortReleaseSuppressed += 1;
    }
    if (disp.savedEr06.length > 0 && !arrayEqual(ev.er.slice(0, 7), disp.savedEr06)) {
      this.#fail(
        "keybus.abi_regs",
        `key-bus ${hook} clobbered ER0..ER6 on consumed return`,
        {
          ev,
          patch: "key-bus",
          entry: `kb_${hook}`,
          expected: formatHexTuple(disp.savedEr06),
          actual: formatHexTuple(ev.er.slice(0, 7)),
        },
      );
    }
  }

  #finishKbHandlerReturn(frame: CallFrame, ev: ObsEvent): void {
    const curEr46: [number, number, number] = [ev.er[4], ev.er[5], ev.er[6]];
    if (!arrayEqual(curEr46, frame.savedEr46)) {
      this.#fail(
        "keybus.abi_regs",
        `${frame.actor} (${frame.kbTable}[${frame.slot}]) clobbered callee-saved ER4..ER6`,
        {
          ev,
          patch: frame.actor,
          entry: `${frame.kbTable}[${frame.slot}]`,
          expected: formatHexTuple(frame.savedEr46),
          actual: formatHexTuple(curEr46),
        },
      );
    }
    const maxStack = Math.max(0, frame.preCallSp - frame.minSp);
    const ownFgInsns = Math.max(0, ev.fgInsn - frame.entryFgInsn - frame.extFgInsns);
    if (ownFgInsns > this.stats.maxCallbackFgInsns) this.stats.maxCallbackFgInsns = ownFgInsns;
    if (maxStack > this.stats.maxCallbackStackBytes) this.stats.maxCallbackStackBytes = maxStack;
    if (ownFgInsns > this.plan.maxCallbackFgInsns) {
      this.#fail(
        "keybus.budget",
        `${frame.actor} (${frame.kbTable}[${frame.slot}]) ran ${ownFgInsns} fg insns > limit ${this.plan.maxCallbackFgInsns}`,
        {
          ev,
          patch: frame.actor,
          entry: `${frame.kbTable}[${frame.slot}]`,
          expected: `<= ${this.plan.maxCallbackFgInsns} fg insns`,
          actual: `${ownFgInsns} fg insns`,
        },
      );
    }
    if (maxStack > this.plan.maxCallbackStackBytes) {
      this.#fail(
        "stack.overrun",
        `${frame.actor} (${frame.kbTable}[${frame.slot}]) stack ${maxStack} B > limit ${this.plan.maxCallbackStackBytes} B`,
        {
          ev,
          patch: frame.actor,
          entry: `${frame.kbTable}[${frame.slot}]`,
          expected: `<= ${this.plan.maxCallbackStackBytes} B`,
          actual: `${maxStack} B`,
        },
      );
    }
    const disp = this.#activeKbDispatch();
    if (disp === null) return;
    const consumed = (ev.er[0] & 0xff) !== 0;
    if (!consumed) return;
    if (frame.kbTable === "modal_key") disp.kbModalConsumed = true;
    else if (frame.kbTable === "f_chord") disp.kbFChordConsumed = true;
    else if (
      frame.kbTable === "press" ||
      frame.kbTable === "short_release" ||
      frame.kbTable === "long_hold" ||
      frame.kbTable === "multi_press"
    ) {
      disp.kbPerkeyConsumed = true;
    } else if (frame.kbTable === "turn") {
      disp.kbTurnConsumed = true;
    }
  }

  #handleCall(ev: ObsEvent): void {
    const callerPc = ev.pc;
    const target = ev.addr;
    const retPc = ev.value;
    const preCallSp = (ev.sp + 4) & 0x00ffffff;
    const er0 = ev.er[0] >>> 0;
    const er46: [number, number, number] = [ev.er[4], ev.er[5], ev.er[6]];

    this.#checkKbt1NotExecuted(target, ev, "call");

    // 1) ISR guard
    if (ev.irqDepth > 0) {
      if (
        target === LC_CANCEL_ENTRY ||
        this.#isLifecyclePc(target) ||
        this.#isScratchPc(target) ||
        this.#isKeybusPc(target) ||
        this.#slotByEntry.has(target)
      ) {
        const rule = this.#isScratchPc(target)
          ? "scratch.isr_forbidden"
          : this.#isKeybusPc(target)
            ? "keybus.isr_forbidden"
            : "lifecycle.isr_forbidden";
        this.#fail(
          rule,
          `ISR (irq_depth=${ev.irqDepth}) called foreground-only entry ${hex6(target)}`,
          {
            ev,
            addr: target,
            accessKind: "call",
            expected: "irq_depth == 0",
            actual: `irq_depth=${ev.irqDepth}`,
          },
        );
      }
    }

    // 1b) JSR hook entry into key-bus
    if (this.plan.contracts.includes("key-bus") && this.plan.keybus !== null) {
      const kbBinding = this.#kbHooksByAddr.get(callerPc);
      if (kbBinding !== undefined && kbBinding.isJsr && target === kbBinding.entryPc) {
        this.#enterKbDispatch(kbBinding, ev, true);
        return;
      }
    }

    // 1c) Calls made directly by key-bus during an active kb_dispatch / kb_internal frame
    const kbDisp = this.#activeKbDispatch();
    if (
      kbDisp !== null &&
      this.plan.contracts.includes("key-bus") &&
      this.#isKeybusPc(callerPc)
    ) {
      if (this.#isKeybusPc(target)) {
        this.#frames.push(
          makeCallFrame({
            kind: "kb_internal",
            actor: "key-bus",
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
      if (kbDisp.kbHook === "f_preview" && target === KB_SOFTKEY_FORMAT) {
        kbDisp.kbPreviewStockCalled = true;
        this.#frames.push(
          makeCallFrame({
            kind: "kb_stock_call",
            actor: "stock",
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
      if (kbDisp.kbHook === "turn" && target === KB_APO_TIMER_RESET) {
        kbDisp.kbApoResetCalled = true;
        this.#frames.push(
          makeCallFrame({
            kind: "kb_stock_call",
            actor: "stock",
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
      const resolved = this.#resolveKbHandlerCall(kbDisp, target, ev);
      if (resolved !== null) {
        const [tblName, slotIdx, actorName] = resolved;
        this.#validateAndPushKbHandler(kbDisp, tblName, slotIdx, actorName, target, ev);
        return;
      }
      this.#fail(
        "exec.unexpected_call",
        `key-bus (${this.#phaseLabel(kbDisp)}) called unexpected target ${hex6(target)}`,
        {
          ev,
          patch: "key-bus",
          entry: this.#phaseLabel(kbDisp),
          addr: target,
          accessKind: "call",
        },
      );
    }

    // 2) Entry into _lc_cancel (0x48220)
    if (this.plan.contracts.includes("lifecycle-bus") && target === LC_CANCEL_ENTRY) {
      const reqReason = er0 & 0xff;
      if (reqReason !== 0 && this.#lcPendingQueued === 0) {
        this.#lcPendingQueued = reqReason;
      }
      this.#frames.push(
        makeCallFrame({
          kind: "lc_cancel",
          actor: "lifecycle-bus",
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
          savedEr06: ev.er.slice(0, 7),
        }),
      );
      return;
    }

    // 3) Entry into _lc_scheduler
    if (this.plan.contracts.includes("lifecycle-bus") && this.#isLifecyclePc(target)) {
      if (this.#isLifecyclePc(callerPc)) {
        this.#frames.push(
          makeCallFrame({
            kind: "lc_internal",
            actor: "lifecycle-bus",
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }

      if (this.#activeWrapperFrame() !== null) {
        this.#fail(
          "lifecycle.no_recursion",
          `re-entrant call into _lc_scheduler (${hex6(target)}) while already active`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            addr: target,
            accessKind: "call",
          },
        );
      }
      if (callerPc !== HOOK_ADDR || retPc !== HOOK_CONT_ADDR) {
        this.#fail(
          "lifecycle.excluded_path",
          `_lc_scheduler called from excluded path ${hex6(callerPc)} (ret=${hex6(retPc)}); only normal-loop hook ${hex6(HOOK_ADDR)} -> ${hex6(HOOK_CONT_ADDR)} is allowed`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            addr: target,
            accessKind: "call",
            expected: `caller=${hex6(HOOK_ADDR)}, ret=${hex6(HOOK_CONT_ADDR)}`,
            actual: `caller=${hex6(callerPc)}, ret=${hex6(retPc)}`,
          },
        );
      }

      this.stats.lifecyclePasses += 1;
      this.#lcPassPendingReason = this.#lcPendingQueued;
      this.#lcPendingQueued = 0;
      this.#lcPassPulseSeen = null;
      this.#lcPassPhase = null;
      this.#lcPassLastSlot = -1;
      this.#lcPassPhaseSlots.length = 0;
      this.#lcPassPhasesSeen.length = 0;
      this.#lcInitStartedThisPass = false;
      this.#frames.push(
        makeCallFrame({
          kind: "lc_wrapper",
          actor: "lifecycle-bus",
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
          savedEr06: ev.er.slice(0, 7),
        }),
      );
      return;
    }

    // 4) Call from _lc_scheduler to stock scheduler_and_timers_task (0x02A86C)
    if (this.#isLifecyclePc(callerPc) && target === SCHED_STUB_ADDR) {
      this.#frames.push(
        makeCallFrame({
          kind: "stock_sched",
          actor: "stock:scheduler_and_timers_task",
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
        }),
      );
      return;
    }

    // 5) Subscriber dispatch from lifecycle-bus (.Ldispatch -> slot[i])
    if (this.#isLifecyclePc(callerPc)) {
      const wrap = this.#activeWrapperFrame();
      if (wrap === null || wrap.stockSchedCalls < 1) {
        this.#fail(
          "lifecycle.stock_scheduler",
          `lifecycle-bus dispatched target ${hex6(target)} before stock scheduler completed`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            addr: target,
            expected: "stock scheduler completed before subscriber dispatch",
            actual: `stock_sched_calls=${wrap !== null ? wrap.stockSchedCalls : 0}`,
          },
        );
      }
      const slotInfo = this.#slotByEntry.get(target);
      if (slotInfo === undefined) {
        this.#fail(
          "exec.unexpected_call",
          `lifecycle-bus called unattributed target ${hex6(target)}`,
          { ev, patch: "lifecycle-bus", addr: target, accessKind: "call" },
        );
      }
      const [slot, subName] = slotInfo;
      const lcEvent = er0 & 0xff;
      const lcReason = (er0 >>> 8) & 0xff;
      const evName = LIFECYCLE_EVENT_NAMES[lcEvent] ?? `EVENT_${lcEvent}`;

      if (this.#frames.some(f => f.kind === "lc_subscriber" && f.actor === subName)) {
        this.#fail(
          "lifecycle.no_recursion",
          `re-entrant lifecycle callback into ${subName} (slot ${slot}) during ${evName}`,
          { ev, patch: subName, entry: `slot ${slot} ${evName}`, addr: target },
        );
      }

      if ((lcEvent === 0 || lcEvent === 1) && lcReason !== 0) {
        this.#fail(
          "lifecycle.first_pending_reason",
          `${evName} on slot ${slot} received nonzero reason ${lcReason}, expected 0`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: `slot ${slot} ${evName}`,
            expected: "0",
            actual: String(lcReason),
          },
        );
      } else if ((lcEvent === 2 || lcEvent === 3) && lcReason !== this.#lcPassPendingReason) {
        this.#fail(
          "lifecycle.first_pending_reason",
          `${evName} on slot ${slot} received reason ${lcReason}, expected first pending reason ${this.#lcPassPendingReason}`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: `slot ${slot} ${evName}`,
            expected: String(this.#lcPassPendingReason),
            actual: String(lcReason),
          },
        );
      }

      if (!Object.hasOwn(PHASE_RANK, lcEvent)) {
        this.#fail("lifecycle.unknown_event", `unknown lifecycle event code ${lcEvent}`, {
          ev,
          patch: "lifecycle-bus",
        });
      }

      if (this.#lcPassPhase !== lcEvent) {
        if (this.#lcPassPhase !== null) {
          const prevName =
            LIFECYCLE_EVENT_NAMES[this.#lcPassPhase] ?? `EVENT_${this.#lcPassPhase}`;
          if (!arrayEqual(this.#lcPassPhaseSlots, this.#expectedSlots)) {
            this.#fail(
              "lifecycle.slot_order",
              `lifecycle ${prevName} visited slots [${this.#lcPassPhaseSlots.join(", ")}], expected [${this.#expectedSlots.join(", ")}]`,
              {
                ev,
                patch: "lifecycle-bus",
                entry: prevName,
                expected: JSON.stringify(this.#expectedSlots),
                actual: JSON.stringify(this.#lcPassPhaseSlots),
              },
            );
          }
          if (PHASE_RANK[lcEvent] <= PHASE_RANK[this.#lcPassPhase]) {
            this.#fail(
              "lifecycle.slot_order",
              `lifecycle phase ${evName} dispatched out of order after ${prevName} (expected INIT -> CANCEL -> CLEANUP -> TICK)`,
              {
                ev,
                patch: "lifecycle-bus",
                entry: `slot ${slot} ${evName}`,
                expected: "INIT -> CANCEL -> CLEANUP -> TICK",
                actual: `${prevName} -> ${evName}`,
              },
            );
          }
        }
        if (lcEvent === 0) {
          if (this.#lcInitCompletedInEpoch) {
            this.#fail(
              "lifecycle.init_once_per_epoch",
              `duplicate INIT dispatched in RAM-clear epoch ${this.#ramClearEpoch}`,
              { ev, patch: "lifecycle-bus", entry: `slot ${slot} INIT` },
            );
          }
          if (!this.#lcInitStartedThisPass) {
            this.#lcInitStartedThisPass = true;
            this.stats.lifecycleInits += 1;
          }
        } else if (lcEvent === 1) {
          if (
            !(
              this.#lcInitWrittenInEpoch ||
              this.#lcInitCompletedInEpoch ||
              this.#lcInitStartedThisPass
            )
          ) {
            this.#fail(
              "lifecycle.init_once_per_epoch",
              "TICK dispatched before INIT completed in this epoch",
              { ev, patch: "lifecycle-bus", entry: `slot ${slot} TICK` },
            );
          }
          if (this.#lcPassPulseSeen === false) {
            this.#fail(
              "lifecycle.pulse_gating",
              "TICK dispatched when dial_motion_flags bit 0 was clear",
              {
                ev,
                patch: "lifecycle-bus",
                entry: `slot ${slot} TICK`,
                expected: "dial_motion_flags & 0x01 != 0",
                actual: "0",
              },
            );
          }
          this.stats.lifecycleTicks += 1;
        } else if (lcEvent === 2) {
          if (this.#lcPassPendingReason === 0) {
            this.#fail(
              "lifecycle.deferred_cancel",
              `CANCEL(${lcReason}) dispatched with no prior deferred cancel request`,
              {
                ev,
                patch: "lifecycle-bus",
                entry: `slot ${slot} CANCEL`,
                expected: "deferred cancel from prior pass",
                actual: `reason=${lcReason}`,
              },
            );
          }
          this.stats.lifecycleCancels += 1;
        } else if (lcEvent === 3) {
          if (!this.#lcPassPhasesSeen.includes(2)) {
            this.#fail(
              "lifecycle.slot_order",
              "CLEANUP dispatched without preceding CANCEL phase in same pass",
              { ev, patch: "lifecycle-bus", entry: `slot ${slot} CLEANUP` },
            );
          }
          this.stats.lifecycleCleanups += 1;
        }

        this.#revokeAllInspections();
        this.#lcPassPhase = lcEvent;
        this.#lcPassLastSlot = -1;
        this.#lcPassPhaseSlots.length = 0;
        this.#lcPassPhasesSeen.push(lcEvent);
      }

      if (slot <= this.#lcPassLastSlot) {
        this.#fail(
          "lifecycle.slot_order",
          `lifecycle ${evName} called slot ${slot} after slot ${this.#lcPassLastSlot}`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: `slot ${slot} ${evName}`,
            expected: `slot > ${this.#lcPassLastSlot}`,
            actual: `slot ${slot}`,
          },
        );
      }
      this.#lcPassLastSlot = slot;
      this.#lcPassPhaseSlots.push(slot);

      this.#revokeAllInspections();
      this.#frames.push(
        makeCallFrame({
          kind: "lc_subscriber",
          actor: subName,
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
          slot,
          lcEvent,
          lcReason,
        }),
      );
      return;
    }

    // 6) Calls into installed scratch-bus public API
    if (
      this.#sbActor !== undefined &&
      (target === SB_ACQUIRE_ENTRY ||
        target === SB_INSPECT_ENTRY ||
        target === SB_FINISH_ENTRY ||
        target === SB_CONFIRM_ENTRY)
    ) {
      const apiName =
        target === SB_ACQUIRE_ENTRY
          ? "acquire"
          : target === SB_INSPECT_ENTRY
            ? "inspect"
            : target === SB_FINISH_ENTRY
              ? "finish"
              : "confirm";
      if (apiName === "acquire") this.stats.scratchAcquires += 1;
      else if (apiName === "inspect") this.stats.scratchInspects += 1;
      else if (apiName === "finish") this.stats.scratchFinishes += 1;
      else this.stats.scratchConfirms += 1;

      const activeCaller = this.#activeFrame();
      if (
        activeCaller !== null &&
        (activeCaller.kind === "kb_handler" || activeCaller.kind === "kb_handler_internal") &&
        activeCaller.kbTable === "f_preview"
      ) {
        this.#fail(
          "exec.unexpected_call",
          `${activeCaller.actor} (kb_f_preview) called unexpected external target ${hex6(target)}`,
          {
            ev,
            patch: activeCaller.actor,
            entry: "kb_f_preview",
            addr: target,
            accessKind: "call",
          },
        );
      }
      this.#frames.push(
        makeCallFrame({
          kind: "sb_api",
          actor: "scratch-bus",
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
          sbApiName: apiName,
          sbLcEvent: activeCaller !== null ? activeCaller.lcEvent : null,
          sbArgEr0: ev.er[0] >>> 0,
          sbArgEr1: ev.er[1] >>> 0,
          sbArgEr2: ev.er[2] >>> 0,
        }),
      );
      return;
    }

    // 7) Calls originating inside an active opted-in frame
    const active = this.#activeFrame();
    if (
      active !== null &&
      (active.kind === "lc_subscriber" ||
        active.kind === "sub_internal" ||
        active.kind === "sb_api")
    ) {
      const actorPlan = this.plan.actors[active.actor];
      if (actorPlan !== undefined && actorPlan.containsPc(target)) {
        this.#frames.push(
          makeCallFrame({
            kind: "sub_internal",
            actor: active.actor,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
            slot: active.slot,
            lcEvent: active.lcEvent,
            lcReason: active.lcReason,
          }),
        );
        return;
      }
      if (
        this.#matchesEdgeException({
          actor: active.actor,
          phase: this.#phaseLabel(active),
          kind: "call",
          target,
        })
      ) {
        const extActor = this.plan.resolveActorName(target) ?? "stock";
        this.#frames.push(
          makeCallFrame({
            kind: "ext_service",
            actor: extActor,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
      this.#fail(
        "exec.unexpected_call",
        `${active.actor} (${this.#phaseLabel(active)}) called unexpected target ${hex6(target)}`,
        {
          ev,
          patch: active.actor,
          entry: this.#phaseLabel(active),
          addr: target,
          accessKind: "call",
        },
      );
    }

    // 7b) Calls originating inside a key-bus handler invocation
    if (
      active !== null &&
      (active.kind === "kb_handler" || active.kind === "kb_handler_internal")
    ) {
      const actorPlan = this.plan.actors[active.actor];
      if (actorPlan !== undefined && actorPlan.containsPc(target)) {
        this.#frames.push(
          makeCallFrame({
            kind: "kb_handler_internal",
            actor: active.actor,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
            slot: active.slot,
            kbTable: active.kbTable,
            kbPhase: active.kbPhase,
            kbPreviewEr2: active.kbPreviewEr2,
          }),
        );
        return;
      }
      if (
        ev.irqDepth === 0 &&
        active.kbTable !== "f_preview" &&
        this.plan.contracts.includes("scratch-bus")
      ) {
        const targetActor = this.plan.resolveActor(target);
        if (
          targetActor !== null &&
          targetActor.maxScratchBytes > 0 &&
          !targetActor.containsPc(callerPc)
        ) {
          this.#revokeAllInspections();
          this.#frames.push(
            makeCallFrame({
              kind: "ws_client",
              actor: targetActor.name,
              entryPc: target,
              callerPc,
              expectedRetPc: retPc,
              preCallSp,
              entrySp: ev.sp,
              minSp: ev.sp,
              entryFgInsn: ev.fgInsn,
              entryTotalInsn: ev.insn,
              irqDepth: ev.irqDepth,
              savedEr46: er46,
            }),
          );
          return;
        }
      }
      if (active.kbTable === "f_preview") {
        if (
          target !== KB_FRAM_READ_BLOCK &&
          !this.#matchesEdgeException({
            actor: active.actor,
            phase: "kb_f_preview",
            kind: "call",
            target,
          })
        ) {
          this.#fail(
            "exec.unexpected_call",
            `${active.actor} (kb_f_preview) called unexpected external target ${hex6(target)}`,
            {
              ev,
              patch: active.actor,
              entry: "kb_f_preview",
              addr: target,
              accessKind: "call",
            },
          );
        }
      }
      this.#revokeAllInspections();
      const anyTarget = this.plan.resolveAnyActor(target);
      const extActor = anyTarget !== null ? anyTarget.name : "stock";
      this.#frames.push(
        makeCallFrame({
          kind: "kb_handler_ext",
          actor: extActor,
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
        }),
      );
      return;
    }

    // 7c) Calls originating inside a foreground workspace-client invocation
    if (active !== null && (active.kind === "ws_client" || active.kind === "ws_internal")) {
      const actorPlan = this.plan.actors[active.actor];
      if (actorPlan !== undefined && actorPlan.containsPc(target)) {
        this.#frames.push(
          makeCallFrame({
            kind: "ws_internal",
            actor: active.actor,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
      this.#revokeAllInspections();
      const extActor = this.plan.resolveActorName(target) ?? "stock";
      this.#frames.push(
        makeCallFrame({
          kind: "ws_external",
          actor: extActor,
          entryPc: target,
          callerPc,
          expectedRetPc: retPc,
          preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: er46,
        }),
      );
      return;
    }

    // 7d) Foreground calls into a workspace-capable client outside lifecycle dispatch
    if (ev.irqDepth === 0 && this.plan.contracts.includes("scratch-bus")) {
      const targetActor = this.plan.resolveActor(target);
      if (
        targetActor !== null &&
        targetActor.maxScratchBytes > 0 &&
        !targetActor.containsPc(callerPc)
      ) {
        this.#revokeAllInspections();
        this.#frames.push(
          makeCallFrame({
            kind: "ws_client",
            actor: targetActor.name,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
        return;
      }
    }

    // 8) Calls from any patch actor (primary or auxiliary) inside kb_handler_ext
    if (active !== null && active.kind === "kb_handler_ext") {
      const extPlan =
        this.plan.actors[active.actor] ?? this.plan.auxiliaryActors[active.actor] ?? null;
      if (extPlan !== null && extPlan.containsPc(callerPc)) {
        let extActor: string;
        if (extPlan.containsPc(target)) {
          extActor = active.actor;
        } else {
          const anyTarget = this.plan.resolveAnyActor(target);
          extActor = anyTarget !== null ? anyTarget.name : "stock";
        }
        this.#frames.push(
          makeCallFrame({
            kind: "kb_handler_ext",
            actor: extActor,
            entryPc: target,
            callerPc,
            expectedRetPc: retPc,
            preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: er46,
          }),
        );
      }
    }
  }

  #handleJump(ev: ObsEvent): void {
    const target = ev.addr;
    this.#checkKbt1NotExecuted(target, ev, "jump");

    if (ev.irqDepth > 0) {
      if (
        target === LC_CANCEL_ENTRY ||
        this.#isLifecyclePc(target) ||
        this.#isScratchPc(target) ||
        this.#isKeybusPc(target) ||
        this.#slotByEntry.has(target)
      ) {
        const rule = this.#isScratchPc(target)
          ? "scratch.isr_forbidden"
          : this.#isKeybusPc(target)
            ? "keybus.isr_forbidden"
            : "lifecycle.isr_forbidden";
        this.#fail(
          rule,
          `ISR (irq_depth=${ev.irqDepth}) jumped to foreground-only entry ${hex6(target)}`,
          { ev, addr: target, accessKind: "jump" },
        );
      }
    }

    // JMP hook entry into key-bus
    if (this.plan.contracts.includes("key-bus") && this.plan.keybus !== null) {
      const kbBinding = this.#kbHooksByAddr.get(ev.pc);
      if (kbBinding !== undefined && !kbBinding.isJsr && target === kbBinding.entryPc) {
        this.#enterKbDispatch(kbBinding, ev, false);
        return;
      }
    }

    const active = this.#activeFrame();

    // Key-bus internal jumps vs stock fallback / multi_finish jumps
    if (
      active !== null &&
      (active.kind === "kb_dispatch" || active.kind === "kb_internal") &&
      this.#isKeybusPc(ev.pc)
    ) {
      if (this.#isKeybusPc(target)) return;
      if (active.kind === "kb_dispatch") {
        this.#finishKbDispatchFallbackJump(active, target, ev);
        return;
      }
      this.#fail(
        "exec.unexpected_call",
        `key-bus (${this.#phaseLabel(active)}) jumped out of bounds to ${hex6(target)}`,
        {
          ev,
          patch: "key-bus",
          entry: this.#phaseLabel(active),
          addr: target,
          accessKind: "jump",
        },
      );
    }

    // Permitted tail-call into installed scratch-bus public API
    if (
      this.#sbActor !== undefined &&
      (target === SB_ACQUIRE_ENTRY ||
        target === SB_INSPECT_ENTRY ||
        target === SB_FINISH_ENTRY ||
        target === SB_CONFIRM_ENTRY)
    ) {
      const apiName =
        target === SB_ACQUIRE_ENTRY
          ? "acquire"
          : target === SB_INSPECT_ENTRY
            ? "inspect"
            : target === SB_FINISH_ENTRY
              ? "finish"
              : "confirm";
      if (apiName === "acquire") this.stats.scratchAcquires += 1;
      else if (apiName === "inspect") this.stats.scratchInspects += 1;
      else if (apiName === "finish") this.stats.scratchFinishes += 1;
      else this.stats.scratchConfirms += 1;

      if (
        active !== null &&
        (active.kind === "kb_handler" || active.kind === "kb_handler_internal") &&
        active.kbTable === "f_preview"
      ) {
        this.#fail(
          "exec.unexpected_call",
          `${active.actor} (kb_f_preview) jumped out of bounds to ${hex6(target)}`,
          {
            ev,
            patch: active.actor,
            entry: "kb_f_preview",
            addr: target,
            accessKind: "jump",
          },
        );
      }

      const tailFrame =
        active !== null &&
        (active.kind === "sub_internal" ||
          active.kind === "ws_internal" ||
          active.kind === "ws_client" ||
          active.kind === "lc_subscriber" ||
          active.kind === "kb_handler" ||
          active.kind === "kb_handler_internal")
          ? (this.#frames.pop() ?? null)
          : null;
      const callerActor =
        tailFrame !== null ? tailFrame.actor : (this.plan.resolveActorName(ev.pc) ?? "unknown");
      const expectedRet = tailFrame !== null ? tailFrame.expectedRetPc : -1;
      const preSp = tailFrame !== null ? tailFrame.preCallSp : (ev.sp + 4) & 0x00ffffff;
      this.#frames.push(
        makeCallFrame({
          kind: "sb_api",
          actor: "scratch-bus",
          entryPc: target,
          callerPc: ev.pc,
          expectedRetPc: expectedRet,
          preCallSp: preSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: [ev.er[4], ev.er[5], ev.er[6]],
          sbApiName: apiName,
          sbCallerActor: callerActor,
          sbLcEvent:
            tailFrame !== null ? tailFrame.lcEvent : active !== null ? active.lcEvent : null,
          sbArgEr0: ev.er[0] >>> 0,
          sbArgEr1: ev.er[1] >>> 0,
          sbArgEr2: ev.er[2] >>> 0,
          tailFrom:
            tailFrame !== null &&
            (tailFrame.kind === "lc_subscriber" || tailFrame.kind === "kb_handler")
              ? tailFrame
              : null,
        }),
      );
      return;
    }

    // Tail-call into a foreground workspace-capable client
    if (ev.irqDepth === 0 && this.plan.contracts.includes("scratch-bus")) {
      const targetActor = this.plan.resolveActor(target);
      if (
        targetActor !== null &&
        targetActor.maxScratchBytes > 0 &&
        !targetActor.containsPc(ev.pc)
      ) {
        if (active === null) {
          this.#revokeAllInspections();
          this.#frames.push(
            makeCallFrame({
              kind: "ws_client",
              actor: targetActor.name,
              entryPc: target,
              callerPc: ev.pc,
              expectedRetPc: -1,
              preCallSp: (ev.sp + 4) & 0x00ffffff,
              entrySp: ev.sp,
              minSp: ev.sp,
              entryFgInsn: ev.fgInsn,
              entryTotalInsn: ev.insn,
              irqDepth: ev.irqDepth,
              savedEr46: [ev.er[4], ev.er[5], ev.er[6]],
            }),
          );
          return;
        }
        if (
          this.#matchesEdgeException({
            actor: active.actor,
            phase: this.#phaseLabel(active),
            kind: "jump",
            target,
          })
        ) {
          this.#revokeAllInspections();
          const prev = this.#frames.pop()!;
          this.#frames.push(
            makeCallFrame({
              kind: "ws_client",
              actor: targetActor.name,
              entryPc: target,
              callerPc: ev.pc,
              expectedRetPc: prev.expectedRetPc,
              preCallSp: prev.preCallSp,
              entrySp: ev.sp,
              minSp: ev.sp,
              entryFgInsn: ev.fgInsn,
              entryTotalInsn: ev.insn,
              irqDepth: ev.irqDepth,
              savedEr46: [ev.er[4], ev.er[5], ev.er[6]],
            }),
          );
          return;
        }
      }
    }

    if (active === null) return;
    const actorPlan = this.plan.actors[active.actor];
    if (actorPlan !== undefined && actorPlan.containsPc(target)) return;

    if (
      active.kind !== "kb_handler" &&
      active.kind !== "kb_handler_internal" &&
      active.kind !== "kb_handler_ext" &&
      this.#matchesEdgeException({
        actor: active.actor,
        phase: this.#phaseLabel(active),
        kind: "jump",
        target,
      })
    ) {
      this.#revokeAllInspections();
      const prev = this.#frames.pop()!;
      const anyTarget = this.plan.resolveAnyActor(target);
      const extActor =
        anyTarget !== null
          ? anyTarget.name
          : KB_FRAM_PRIMITIVE_ENTRIES.includes(target)
            ? prev.actor
            : "stock";
      this.#frames.push(
        makeCallFrame({
          kind: "ext_service",
          actor: extActor,
          entryPc: target,
          callerPc: ev.pc,
          expectedRetPc: prev.expectedRetPc,
          preCallSp: prev.preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: [...prev.savedEr46],
          tailFrom: prev.kind === "lc_subscriber" ? prev : prev.tailFrom,
        }),
      );
      return;
    }

    if (active.kind === "kb_handler" || active.kind === "kb_handler_internal") {
      if (active.kbTable === "f_preview") {
        this.#fail(
          "exec.unexpected_call",
          `${active.actor} (kb_f_preview) jumped out of bounds to ${hex6(target)}`,
          { ev, patch: active.actor, entry: "kb_f_preview", addr: target, accessKind: "jump" },
        );
      }
      this.#revokeAllInspections();
      const prev = this.#frames.pop()!;
      if (ev.irqDepth === 0 && this.plan.contracts.includes("scratch-bus")) {
        const wsTarget = this.plan.resolveActor(target);
        if (
          wsTarget !== null &&
          wsTarget.maxScratchBytes > 0 &&
          !wsTarget.containsPc(ev.pc)
        ) {
          this.#frames.push(
            makeCallFrame({
              kind: "ws_client",
              actor: wsTarget.name,
              entryPc: target,
              callerPc: ev.pc,
              expectedRetPc: prev.expectedRetPc,
              preCallSp: prev.preCallSp,
              entrySp: ev.sp,
              minSp: ev.sp,
              entryFgInsn: ev.fgInsn,
              entryTotalInsn: ev.insn,
              irqDepth: ev.irqDepth,
              savedEr46: [...prev.savedEr46],
              tailFrom: prev.kind === "kb_handler" ? prev : null,
            }),
          );
          return;
        }
      }
      const anyTarget = this.plan.resolveAnyActor(target);
      const extActor = anyTarget !== null ? anyTarget.name : "stock";
      this.#frames.push(
        makeCallFrame({
          kind: "kb_handler_ext",
          actor: extActor,
          entryPc: target,
          callerPc: ev.pc,
          expectedRetPc: prev.expectedRetPc,
          preCallSp: prev.preCallSp,
          entrySp: ev.sp,
          minSp: ev.sp,
          entryFgInsn: ev.fgInsn,
          entryTotalInsn: ev.insn,
          irqDepth: ev.irqDepth,
          savedEr46: [...prev.savedEr46],
          tailFrom: prev.kind === "kb_handler" ? prev : null,
        }),
      );
      return;
    }

    if (active.kind === "kb_handler_ext") {
      const extPlan =
        this.plan.actors[active.actor] ?? this.plan.auxiliaryActors[active.actor] ?? null;
      if (extPlan !== null && extPlan.containsPc(ev.pc)) {
        if (extPlan.containsPc(target)) return;
        if (ev.irqDepth === 0 && this.plan.contracts.includes("scratch-bus")) {
          const wsTarget = this.plan.resolveActor(target);
          if (
            wsTarget !== null &&
            wsTarget.maxScratchBytes > 0 &&
            !wsTarget.containsPc(ev.pc)
          ) {
            this.#revokeAllInspections();
            const prev = this.#frames.pop()!;
            this.#frames.push(
              makeCallFrame({
                kind: "ws_client",
                actor: wsTarget.name,
                entryPc: target,
                callerPc: ev.pc,
                expectedRetPc: prev.expectedRetPc,
                preCallSp: prev.preCallSp,
                entrySp: ev.sp,
                minSp: ev.sp,
                entryFgInsn: ev.fgInsn,
                entryTotalInsn: ev.insn,
                irqDepth: ev.irqDepth,
                savedEr46: [...prev.savedEr46],
                tailFrom: prev.tailFrom,
              }),
            );
            return;
          }
        }
        const anyTarget = this.plan.resolveAnyActor(target);
        if (anyTarget !== null) {
          active.actor = anyTarget.name;
        } else if (!KB_FRAM_PRIMITIVE_ENTRIES.includes(target)) {
          active.actor = "stock";
        }
        active.entryPc = target;
      }
      return;
    }

    if (active.kind === "ws_client" || active.kind === "ws_internal") {
      this.#revokeAllInspections();
      const prev = this.#frames.pop()!;
      if (prev.tailFrom !== null && prev.tailFrom.kind === "kb_handler") {
        const anyTarget = this.plan.resolveAnyActor(target);
        const extActor = anyTarget !== null ? anyTarget.name : "stock";
        this.#frames.push(
          makeCallFrame({
            kind: "kb_handler_ext",
            actor: extActor,
            entryPc: target,
            callerPc: ev.pc,
            expectedRetPc: prev.expectedRetPc,
            preCallSp: prev.preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: [...prev.savedEr46],
            tailFrom: prev.tailFrom,
          }),
        );
      } else if (
        prev.expectedRetPc !== -1 &&
        (KB_FRAM_PRIMITIVE_ENTRIES.includes(target) ||
          this.plan.resolveActor(prev.expectedRetPc) !== null)
      ) {
        let extActor: string;
        if (KB_FRAM_PRIMITIVE_ENTRIES.includes(target)) {
          extActor = prev.actor;
        } else {
          const anyTarget = this.plan.resolveAnyActor(target);
          extActor = anyTarget !== null ? anyTarget.name : "stock";
        }
        this.#frames.push(
          makeCallFrame({
            kind: "ws_external",
            actor: extActor,
            entryPc: target,
            callerPc: ev.pc,
            expectedRetPc: prev.expectedRetPc,
            preCallSp: prev.preCallSp,
            entrySp: ev.sp,
            minSp: ev.sp,
            entryFgInsn: ev.fgInsn,
            entryTotalInsn: ev.insn,
            irqDepth: ev.irqDepth,
            savedEr46: [...prev.savedEr46],
          }),
        );
      }
      return;
    }

    if (
      active.kind === "lc_wrapper" ||
      active.kind === "lc_internal" ||
      active.kind === "lc_subscriber" ||
      active.kind === "sub_internal" ||
      active.kind === "sb_api" ||
      active.kind === "lc_cancel"
    ) {
      this.#fail(
        "exec.unexpected_call",
        `${active.actor} (${this.#phaseLabel(active)}) jumped out of bounds to ${hex6(target)}`,
        {
          ev,
          patch: active.actor,
          entry: this.#phaseLabel(active),
          addr: target,
          accessKind: "jump",
        },
      );
    }
  }

  #handleReturn(ev: ObsEvent): void {
    if (this.#frames.length === 0) return;
    const top = this.#frames[this.#frames.length - 1];
    if (top.irqDepth !== ev.irqDepth) return;

    if (
      top.kind === "stock_sched" ||
      top.kind === "ws_external" ||
      top.kind === "ext_service" ||
      top.kind === "kb_stock_call" ||
      top.kind === "kb_handler_ext"
    ) {
      if (ev.addr !== top.expectedRetPc) return;
    } else if (top.expectedRetPc === -1) {
      const actorAtPc = this.plan.resolveActor(ev.pc);
      if (actorAtPc === null || actorAtPc.name !== top.actor) return;
      if (top.kind === "kb_dispatch") {
        if (ev.sp !== top.preCallSp) {
          this.#fail(
            "keybus.abi_regs",
            `key-bus ${top.kbHook} returned with unbalanced SP ${hex6(ev.sp)} != expected ${hex6(top.preCallSp)}`,
            {
              ev,
              patch: "key-bus",
              entry: `kb_${top.kbHook}`,
              expected: hex6(top.preCallSp),
              actual: hex6(ev.sp),
            },
          );
        }
      } else if (ev.sp !== top.preCallSp) {
        return;
      }
    } else if (ev.addr !== top.expectedRetPc) {
      const actorAtPc = this.plan.resolveActor(ev.pc);
      if (
        (actorAtPc !== null && actorAtPc.name === top.actor) ||
        top.kind === "lc_wrapper" ||
        top.kind === "lc_subscriber" ||
        top.kind === "sb_api" ||
        top.kind === "lc_cancel" ||
        top.kind === "lc_internal" ||
        top.kind === "sub_internal" ||
        top.kind === "kb_dispatch" ||
        top.kind === "kb_internal" ||
        top.kind === "kb_handler" ||
        top.kind === "kb_handler_internal"
      ) {
        this.#fail(
          "exec.unmatched_return",
          `return from ${top.actor} to ${hex6(ev.addr)} != expected ${hex6(top.expectedRetPc)}`,
          {
            ev,
            patch: top.actor,
            entry: this.#phaseLabel(top),
            addr: ev.addr,
            expected: hex6(top.expectedRetPc),
            actual: hex6(ev.addr),
          },
        );
      }
      return;
    }

    const frame = this.#frames.pop()!;
    if (
      frame.kind !== "ws_external" &&
      frame.kind !== "ext_service" &&
      frame.kind !== "kb_stock_call" &&
      frame.kind !== "kb_handler_ext" &&
      ev.sp !== frame.preCallSp
    ) {
      const rule =
        frame.kind === "kb_dispatch" ||
        frame.kind === "kb_internal" ||
        frame.kind === "kb_handler" ||
        frame.kind === "kb_handler_internal"
          ? "keybus.abi_regs"
          : "lifecycle.abi_regs";
      this.#fail(
        rule,
        `${frame.actor} returned with unbalanced SP ${hex6(ev.sp)} != pre-call SP ${hex6(frame.preCallSp)}`,
        {
          ev,
          patch: frame.actor,
          entry: this.#phaseLabel(frame),
          expected: hex6(frame.preCallSp),
          actual: hex6(ev.sp),
        },
      );
    }

    const fgInsns = ev.fgInsn - frame.entryFgInsn;
    const maxStack = Math.max(0, frame.preCallSp - frame.minSp);

    if (frame.kind === "ext_service") {
      const sub = this.#activeSubscriberFrame();
      if (sub !== null) sub.extFgInsns += fgInsns;
      if (frame.tailFrom !== null && frame.tailFrom.kind === "lc_subscriber") {
        frame.tailFrom.minSp = Math.min(frame.tailFrom.minSp, frame.minSp);
        frame.tailFrom.extFgInsns += fgInsns;
        this.#finishLcSubscriberReturn(frame.tailFrom, ev);
      }
      return;
    }

    if (frame.kind === "kb_stock_call") {
      const disp = this.#activeKbDispatch();
      if (disp !== null && frame.entryPc === KB_SOFTKEY_FORMAT) {
        disp.postStockEr = ev.er.slice(0, 7);
      }
      return;
    }

    if (frame.kind === "kb_internal" || frame.kind === "kb_handler_internal") return;

    if (frame.kind === "kb_handler_ext") {
      if (
        this.#frames.length === 0 ||
        this.#frames[this.#frames.length - 1].kind !== "kb_handler_ext"
      ) {
        const enclosingKb = this.#activeKbHandler();
        if (enclosingKb !== null) enclosingKb.extFgInsns += fgInsns;
      }
      if (frame.tailFrom !== null && frame.tailFrom.kind === "kb_handler") {
        frame.tailFrom.extFgInsns += fgInsns;
        this.#finishKbHandlerReturn(frame.tailFrom, ev);
      }
      return;
    }

    if (frame.kind === "ws_client") {
      const enclosingKb = this.#activeKbHandler();
      if (enclosingKb !== null) enclosingKb.extFgInsns += fgInsns;
      if (frame.tailFrom !== null && frame.tailFrom.kind === "kb_handler") {
        frame.tailFrom.minSp = Math.min(frame.tailFrom.minSp, frame.minSp);
        frame.tailFrom.extFgInsns += fgInsns;
        this.#finishKbHandlerReturn(frame.tailFrom, ev);
      }
      return;
    }

    if (frame.kind === "kb_handler") {
      this.#finishKbHandlerReturn(frame, ev);
      return;
    }

    if (frame.kind === "kb_dispatch") {
      this.#finishKbDispatchReturn(frame, ev);
      return;
    }

    if (frame.kind === "stock_sched") {
      const wrap = this.#activeWrapperFrame();
      if (wrap !== null) {
        wrap.stockSchedCalls += 1;
        wrap.postStockEr = ev.er.slice(0, 7);
        wrap.postStockCcr = ev.ccr;
        wrap.stockSchedFgInsns += fgInsns;
      }
      return;
    }

    if (frame.kind === "lc_internal") {
      if (this.#lcPassPhase === 0 || this.#lcInitStartedThisPass) {
        this.#lcInitCompletedInEpoch = true;
      }
      return;
    }

    if (frame.kind === "lc_wrapper") {
      if (frame.stockSchedCalls !== 1) {
        this.#fail(
          "lifecycle.stock_scheduler",
          `lifecycle-bus wrapper completed ${frame.stockSchedCalls} stock scheduler calls, expected exactly 1`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            expected: "1",
            actual: String(frame.stockSchedCalls),
          },
        );
      }
      if (
        this.#lcPassPhase !== null &&
        !arrayEqual(this.#lcPassPhaseSlots, this.#expectedSlots)
      ) {
        const lastName = LIFECYCLE_EVENT_NAMES[this.#lcPassPhase] ?? `EVENT_${this.#lcPassPhase}`;
        this.#fail(
          "lifecycle.slot_order",
          `lifecycle ${lastName} visited slots [${this.#lcPassPhaseSlots.join(", ")}], expected [${this.#expectedSlots.join(", ")}]`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: lastName,
            expected: JSON.stringify(this.#expectedSlots),
            actual: JSON.stringify(this.#lcPassPhaseSlots),
          },
        );
      }
      if (this.#expectedSlots.length > 0) {
        const expectedPhases: number[] = [];
        if (this.#lcInitStartedThisPass) expectedPhases.push(0);
        if (this.#lcPassPendingReason !== 0) expectedPhases.push(2, 3);
        if (this.#lcPassPulseSeen === true) expectedPhases.push(1);
        if (!arrayEqual(this.#lcPassPhasesSeen, expectedPhases)) {
          this.#fail(
            "lifecycle.slot_order",
            `lifecycle pass dispatched phases [${this.#lcPassPhasesSeen.join(", ")}], expected ordered phases [${expectedPhases.join(", ")}]`,
            {
              ev,
              patch: "lifecycle-bus",
              entry: "_lc_scheduler",
              expected: JSON.stringify(expectedPhases),
              actual: JSON.stringify(this.#lcPassPhasesSeen),
            },
          );
        }
      }
      if (this.#lcInitWrittenInEpoch || this.#lcInitStartedThisPass) {
        this.#lcInitCompletedInEpoch = true;
      }
      const ownFgInsns = Math.max(0, fgInsns - frame.stockSchedFgInsns - frame.subFgInsns);
      if (ownFgInsns > this.stats.maxWrapperFgInsns) this.stats.maxWrapperFgInsns = ownFgInsns;
      if (maxStack > this.stats.maxWrapperStackBytes) this.stats.maxWrapperStackBytes = maxStack;
      if (ownFgInsns > this.plan.maxWrapperFgInsns) {
        this.#fail(
          "lifecycle.budget",
          `lifecycle-bus wrapper own work ${ownFgInsns} fg insns > limit ${this.plan.maxWrapperFgInsns}`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            expected: `<= ${this.plan.maxWrapperFgInsns} fg insns`,
            actual: `${ownFgInsns} fg insns`,
          },
        );
      }
      if (frame.postStockEr !== null && !arrayEqual(ev.er.slice(0, 7), frame.postStockEr)) {
        this.#fail(
          "lifecycle.abi_regs",
          "lifecycle-bus wrapper clobbered post-stock ER0..ER6",
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            expected: formatHexTuple(frame.postStockEr),
            actual: formatHexTuple(ev.er.slice(0, 7)),
          },
        );
      }
      if (frame.postStockCcr !== null && ev.ccr !== frame.postStockCcr) {
        this.#fail(
          "lifecycle.abi_regs",
          `lifecycle-bus wrapper clobbered post-stock CCR (${hex2(ev.ccr)} != ${hex2(frame.postStockCcr)})`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            expected: hex2(frame.postStockCcr),
            actual: hex2(ev.ccr),
          },
        );
      }
      if (maxStack > this.plan.maxWrapperStackBytes) {
        this.#fail(
          "stack.overrun",
          `lifecycle-bus wrapper stack ${maxStack} B exceeded limit ${this.plan.maxWrapperStackBytes} B`,
          {
            ev,
            patch: "lifecycle-bus",
            entry: "_lc_scheduler",
            expected: `<= ${this.plan.maxWrapperStackBytes} B`,
            actual: `${maxStack} B`,
          },
        );
      }
      return;
    }

    if (frame.kind === "lc_subscriber") {
      this.#finishLcSubscriberReturn(frame, ev);
      return;
    }

    if (frame.kind === "lc_cancel") {
      if (frame.savedEr06.length > 0) {
        const r0Mask = ~0xff00 >>> 0;
        if (
          ((ev.er[0] & r0Mask) >>> 0) !== ((frame.savedEr06[0] & r0Mask) >>> 0) ||
          !arrayEqual(ev.er.slice(1, 7), frame.savedEr06.slice(1, 7))
        ) {
          this.#fail(
            "lifecycle.abi_regs",
            "lifecycle-bus _lc_cancel clobbered preserved registers (only R0H and CCR are scratch)",
            {
              ev,
              patch: "lifecycle-bus",
              entry: "_lc_cancel",
              expected: formatHexTuple(frame.savedEr06),
              actual: formatHexTuple(ev.er.slice(0, 7)),
            },
          );
        }
      }
      return;
    }

    if (frame.kind === "sb_api") {
      const curEr46: [number, number, number] = [ev.er[4], ev.er[5], ev.er[6]];
      if (!arrayEqual(curEr46, frame.savedEr46)) {
        this.#fail(
          "scratch.abi_regs",
          `scratch-bus _sb_${frame.sbApiName} clobbered callee-saved ER4..ER6`,
          {
            ev,
            patch: "scratch-bus",
            entry: `_sb_${frame.sbApiName}`,
            expected: formatHexTuple(frame.savedEr46),
            actual: formatHexTuple(curEr46),
          },
        );
      }
      this.#updateScratchAfterApi(frame, ev);
      if (frame.tailFrom !== null) {
        frame.tailFrom.minSp = Math.min(frame.tailFrom.minSp, frame.minSp);
        if (frame.tailFrom.kind === "lc_subscriber") {
          this.#finishLcSubscriberReturn(frame.tailFrom, ev);
        } else if (frame.tailFrom.kind === "kb_handler") {
          this.#finishKbHandlerReturn(frame.tailFrom, ev);
        }
      }
    }
  }

  #finishLcSubscriberReturn(frame: CallFrame, ev: ObsEvent): void {
    const fgInsns = ev.fgInsn - frame.entryFgInsn;
    const ownFgInsns = Math.max(0, fgInsns - frame.extFgInsns);
    const maxStack = Math.max(0, frame.preCallSp - frame.minSp);
    const wrap = this.#activeWrapperFrame();
    if (wrap !== null) wrap.subFgInsns += fgInsns;
    const curEr46: [number, number, number] = [ev.er[4], ev.er[5], ev.er[6]];
    if (!arrayEqual(curEr46, frame.savedEr46)) {
      this.#fail(
        "lifecycle.abi_regs",
        `${frame.actor} (slot ${frame.slot} ${this.#phaseLabel(frame)}) clobbered callee-saved ER4..ER6`,
        {
          ev,
          patch: frame.actor,
          entry: `slot ${frame.slot} ${this.#phaseLabel(frame)}`,
          expected: formatHexTuple(frame.savedEr46),
          actual: formatHexTuple(curEr46),
        },
      );
    }
    const actorPlan = this.plan.actors[frame.actor];
    const budgetLimit =
      actorPlan !== undefined && actorPlan.maxCallbackFgInsns !== null
        ? actorPlan.maxCallbackFgInsns
        : this.plan.maxCallbackFgInsns;
    if (ownFgInsns > this.stats.maxCallbackFgInsns) this.stats.maxCallbackFgInsns = ownFgInsns;
    if (maxStack > this.stats.maxCallbackStackBytes) this.stats.maxCallbackStackBytes = maxStack;
    if (ownFgInsns > budgetLimit) {
      this.#fail(
        "lifecycle.budget",
        `${frame.actor} (slot ${frame.slot} ${this.#phaseLabel(frame)}) ran ${ownFgInsns} fg insns > limit ${budgetLimit}`,
        {
          ev,
          patch: frame.actor,
          entry: `slot ${frame.slot} ${this.#phaseLabel(frame)}`,
          expected: `<= ${budgetLimit} fg insns`,
          actual: `${ownFgInsns} fg insns`,
        },
      );
    }
    if (maxStack > this.plan.maxCallbackStackBytes) {
      this.#fail(
        "stack.overrun",
        `${frame.actor} (slot ${frame.slot} ${this.#phaseLabel(frame)}) stack ${maxStack} B > limit ${this.plan.maxCallbackStackBytes} B`,
        {
          ev,
          patch: frame.actor,
          entry: `slot ${frame.slot} ${this.#phaseLabel(frame)}`,
          expected: `<= ${this.plan.maxCallbackStackBytes} B`,
          actual: `${maxStack} B`,
        },
      );
    }
    if (frame.actor === "scratch-bus") {
      this.#updateScratchAfterLifecycle(frame);
    }
  }

  #updateScratchAfterLifecycle(frame: CallFrame): void {
    if (!this.plan.contracts.includes("scratch-bus")) return;
    const lcEvent = frame.lcEvent;
    if (lcEvent === 0) {
      this.#sb = makeScratchLeaseState(1);
      this.#revokeAllInspections();
    } else if (lcEvent === 1) {
      if (this.#sb.phase === 2) {
        this.#sb.ttl -= 1;
        if (this.#sb.ttl <= 0) {
          this.#sb.ttl = 0;
          this.#sb.phase = 3;
          this.#sb.reason = 255;
          this.#revokeAllInspections();
        }
      }
    } else if (lcEvent === 2) {
      if (this.#sb.phase === 2) {
        this.#sb.phase = 3;
        this.#sb.reason = frame.lcReason;
        this.#revokeAllInspections();
      }
    }
  }

  #updateScratchAfterApi(frame: CallFrame, ev: ObsEvent): void {
    if (!this.plan.contracts.includes("scratch-bus")) return;
    const api = frame.sbApiName;
    const callerFrame = this.#activeFrame();
    const callerActor =
      frame.sbCallerActor ??
      (callerFrame !== null &&
      (callerFrame.kind === "lc_subscriber" ||
        callerFrame.kind === "sub_internal" ||
        callerFrame.kind === "ws_client" ||
        callerFrame.kind === "ws_internal" ||
        callerFrame.kind === "kb_handler" ||
        callerFrame.kind === "kb_handler_internal")
        ? callerFrame.actor
        : (this.plan.resolveActorName(frame.callerPc) ?? "unknown"));
    const callerPlan = this.plan.actors[callerActor];
    const retEr0 = ev.er[0] >>> 0;
    const retEr1 = ev.er[1] >>> 0;
    const retEr2 = ev.er[2] >>> 0;

    if (api === "acquire") {
      const teardownEvent =
        frame.sbLcEvent !== null
          ? frame.sbLcEvent
          : callerFrame !== null
            ? callerFrame.lcEvent
            : null;
      if (teardownEvent === 2 || teardownEvent === 3) {
        const phaseName = LIFECYCLE_EVENT_NAMES[teardownEvent] ?? `EVENT_${teardownEvent}`;
        this.#fail(
          "scratch.teardown_limit",
          `${callerActor} called _sb_acquire during ${phaseName} teardown`,
          {
            ev,
            patch: callerActor,
            entry: phaseName,
            expected: "no new lease acquisition during CANCEL/CLEANUP",
            actual: "_sb_acquire",
          },
        );
      }
      const owner = frame.sbArgEr0;
      const size = frame.sbArgEr1;
      const ttl = frame.sbArgEr2;
      const validArgs =
        1 <= owner && owner <= 254 && 1 <= size && size <= SB_PAYLOAD_SIZE && 1 <= ttl && ttl <= 65535;
      const shouldSucceed =
        this.#sb.phase === 1 && validArgs && this.#sb.generation < 0xffffff;
      if (shouldSucceed) {
        const expectedGen = this.#sb.generation + 1;
        const expectedTok = ((expectedGen << 8) | owner) >>> 0;
        if (retEr0 !== expectedTok) {
          this.#fail(
            "scratch.lease_state",
            `_sb_acquire returned ${hexPlain(retEr0)}, expected token ${hexPlain(expectedTok)}`,
            {
              ev,
              patch: "scratch-bus",
              entry: "_sb_acquire",
              expected: hexPlain(expectedTok),
              actual: hexPlain(retEr0),
            },
          );
        }
        if (frame.sbWipedBytes.size !== SB_PAYLOAD_SIZE) {
          this.#fail(
            "scratch.wipe_incomplete",
            `_sb_acquire wiped ${frame.sbWipedBytes.size}/${SB_PAYLOAD_SIZE} payload bytes before returning token ${hexPlain(retEr0)}`,
            {
              ev,
              patch: "scratch-bus",
              entry: "_sb_acquire",
              expected: `${SB_PAYLOAD_SIZE} zeroed bytes`,
              actual: `${frame.sbWipedBytes.size} bytes`,
            },
          );
        }
        if (
          callerPlan !== undefined &&
          callerPlan.scratchOwnerId !== null &&
          owner !== callerPlan.scratchOwnerId
        ) {
          this.#fail(
            "scratch.owner_mismatch",
            `${callerActor} acquired with owner_id ${owner} != declared owner_id ${callerPlan.scratchOwnerId}`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_acquire",
              expected: String(callerPlan.scratchOwnerId),
              actual: String(owner),
            },
          );
        }
        if (callerPlan !== undefined && size > callerPlan.maxScratchBytes) {
          this.#fail(
            "scratch.bounds",
            `${callerActor} acquired ${size} B > declared max ${callerPlan.maxScratchBytes} B`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_acquire",
              expected: `<= ${callerPlan.maxScratchBytes}`,
              actual: String(size),
            },
          );
        }
        this.#sb.phase = 2;
        this.#sb.owner = owner;
        this.#sb.generation = expectedGen;
        this.#sb.token = expectedTok;
        this.#sb.grantSize = size;
        this.#sb.ttl = ttl;
        this.#sb.reason = 0;
        this.#sb.holderActor = callerActor;
        this.#revokeAllInspections();
      } else if (retEr0 !== 0) {
        this.#fail(
          "scratch.lease_state",
          `_sb_acquire succeeded (${hexPlain(retEr0)}) when phase=${this.#sb.phase} owner=${owner} size=${size} ttl=${ttl}`,
          {
            ev,
            patch: "scratch-bus",
            entry: "_sb_acquire",
            expected: "0 (denied)",
            actual: hexPlain(retEr0),
          },
        );
      }
      return;
    }

    if (api === "inspect") {
      const token = frame.sbArgEr0;
      const shouldSucceed = token === this.#sb.token && (this.#sb.phase === 2 || this.#sb.phase === 3);
      if (shouldSucceed) {
        if (
          retEr0 !== this.#sb.phase ||
          retEr1 !== SB_PAYLOAD_START ||
          retEr2 !== this.#sb.reason
        ) {
          this.#fail(
            "scratch.lease_state",
            `_sb_inspect returned (phase=${retEr0}, ptr=${hex6(retEr1)}, reason=${retEr2}), expected (phase=${this.#sb.phase}, ptr=${hex6(SB_PAYLOAD_START)}, reason=${this.#sb.reason})`,
            {
              ev,
              patch: "scratch-bus",
              entry: "_sb_inspect",
              expected: `(${this.#sb.phase}, ${hex6(SB_PAYLOAD_START)}, ${this.#sb.reason})`,
              actual: `(${retEr0}, ${hex6(retEr1)}, ${retEr2})`,
            },
          );
        }
        if (this.#sb.holderActor !== null && callerActor !== this.#sb.holderActor) {
          this.#fail(
            "scratch.owner_mismatch",
            `${callerActor} inspected lease token ${hexPlain(token)} owned by ${this.#sb.holderActor}`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_inspect",
              expected: this.#sb.holderActor,
              actual: callerActor,
            },
          );
        }
        if (callerPlan !== undefined && this.#sb.grantSize > callerPlan.maxScratchBytes) {
          this.#fail(
            "scratch.bounds",
            `${callerActor} inspected ${this.#sb.grantSize} B lease > declared max ${callerPlan.maxScratchBytes} B`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_inspect",
              expected: `<= ${callerPlan.maxScratchBytes}`,
              actual: String(this.#sb.grantSize),
            },
          );
        }
        if (
          callerFrame !== null &&
          callerFrame.actor === callerActor &&
          (callerFrame.kind === "lc_subscriber" ||
            callerFrame.kind === "sub_internal" ||
            callerFrame.kind === "ws_client" ||
            callerFrame.kind === "ws_internal" ||
            ((callerFrame.kind === "kb_handler" || callerFrame.kind === "kb_handler_internal") &&
              callerFrame.kbTable !== "f_preview"))
        ) {
          callerFrame.inspectedToken = token;
          callerFrame.inspectedPhase = this.#sb.phase;
          callerFrame.inspectedSize = this.#sb.grantSize;
          callerFrame.inspectedGeneration = this.#sb.generation;
          callerFrame.inspectedOwner = this.#sb.owner;
        }
      } else if (retEr0 !== 0 || retEr1 !== 0 || retEr2 !== 0) {
        this.#fail(
          "scratch.lease_state",
          `_sb_inspect succeeded on invalid/stale token ${hexPlain(token)} (active token ${hexPlain(this.#sb.token)}, phase=${this.#sb.phase})`,
          {
            ev,
            patch: "scratch-bus",
            entry: "_sb_inspect",
            expected: "(0, 0, 0)",
            actual: `(${retEr0}, ${hex6(retEr1)}, ${retEr2})`,
          },
        );
      }
      return;
    }

    if (api === "finish") {
      const token = frame.sbArgEr0;
      const reason = frame.sbArgEr1 & 0xff;
      const shouldSucceed = token === this.#sb.token && this.#sb.phase === 2;
      if (shouldSucceed) {
        if (retEr0 !== 1) {
          this.#fail("scratch.lease_state", `_sb_finish returned ${retEr0}, expected 1`, {
            ev,
            patch: "scratch-bus",
            entry: "_sb_finish",
            expected: "1",
            actual: String(retEr0),
          });
        }
        if (this.#sb.holderActor !== null && callerActor !== this.#sb.holderActor) {
          this.#fail(
            "scratch.owner_mismatch",
            `${callerActor} called _sb_finish on lease token ${hexPlain(token)} owned by ${this.#sb.holderActor}`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_finish",
              expected: this.#sb.holderActor,
              actual: callerActor,
            },
          );
        }
        this.#sb.phase = 3;
        this.#sb.reason = reason;
        this.#revokeAllInspections();
      } else if (retEr0 !== 0) {
        this.#fail(
          "scratch.lease_state",
          `_sb_finish succeeded on invalid token/phase (tok=${hexPlain(token)}, phase=${this.#sb.phase})`,
          {
            ev,
            patch: "scratch-bus",
            entry: "_sb_finish",
            expected: "0",
            actual: String(retEr0),
          },
        );
      }
      return;
    }

    if (api === "confirm") {
      const token = frame.sbArgEr0;
      const shouldSucceed = token === this.#sb.token && this.#sb.phase === 3;
      if (shouldSucceed) {
        if (retEr0 !== 1) {
          this.#fail("scratch.lease_state", `_sb_confirm returned ${retEr0}, expected 1`, {
            ev,
            patch: "scratch-bus",
            entry: "_sb_confirm",
            expected: "1",
            actual: String(retEr0),
          });
        }
        if (this.#sb.holderActor !== null && callerActor !== this.#sb.holderActor) {
          this.#fail(
            "scratch.owner_mismatch",
            `${callerActor} called _sb_confirm on lease token ${hexPlain(token)} owned by ${this.#sb.holderActor}`,
            {
              ev,
              patch: callerActor,
              entry: "_sb_confirm",
              expected: this.#sb.holderActor,
              actual: callerActor,
            },
          );
        }
        this.#sb.phase = 1;
        this.#sb.holderActor = null;
        this.#sb.grantSize = 0;
        this.#revokeAllInspections();
      } else if (retEr0 !== 0) {
        this.#fail(
          "scratch.lease_state",
          `_sb_confirm succeeded on invalid token/phase (tok=${hexPlain(token)}, phase=${this.#sb.phase})`,
          {
            ev,
            patch: "scratch-bus",
            entry: "_sb_confirm",
            expected: "0",
            actual: String(retEr0),
          },
        );
      }
    }
  }

  #checkScratchPayloadAccess(ev: ObsEvent, isWrite: boolean): void {
    const addr = ev.addr;
    const width = ev.width;
    const end = addr + width;
    const kindStr = `${isWrite ? "write" : "read"}${width * 8}`;

    if (this.#isScratchPc(ev.pc)) {
      if (isWrite && ev.irqDepth === 0) {
        const top = this.#activeFrame();
        if (
          top !== null &&
          top.kind === "sb_api" &&
          top.sbApiName === "acquire" &&
          ev.value === 0
        ) {
          const loOff = Math.max(0, addr - SB_PAYLOAD_START);
          const hiOff = Math.min(SB_PAYLOAD_SIZE, end - SB_PAYLOAD_START);
          for (let off = loOff; off < hiOff; off++) {
            top.sbWipedBytes.add(off);
          }
        }
        return;
      }
      if (!isWrite) return;
    }

    if (
      isWrite &&
      this.#matchesMemException({
        actor: this.plan.resolveActorName(ev.pc) ?? "unknown",
        phase: "GLOBAL",
        kind: "data_write",
        addr,
        width,
        value: ev.value,
      })
    ) {
      return;
    }

    const active = this.#activeFrame();
    const pcActorName = this.plan.resolveActorName(ev.pc);
    const actorName = pcActorName ?? (active !== null ? active.actor : null) ?? "unknown";
    const grantFrame = this.#activeInspectionFrame(actorName);
    const entryLabel =
      active !== null && active.actor === actorName && active.slot !== null
        ? `${actorName} slot ${active.slot} ${this.#phaseLabel(active)}`
        : actorName;

    if (ev.irqDepth > 0) {
      this.#fail(
        "scratch.revoked",
        `${entryLabel}: ${kindStr} at payload+${addr - SB_PAYLOAD_START} while suspended in IRQ (irq_depth=${ev.irqDepth})`,
        {
          ev,
          patch: actorName,
          entry: entryLabel,
          addr,
          width,
          accessKind: ev.kind,
          expected: "no scratch access during IRQ",
          actual: `irq_depth=${ev.irqDepth}`,
        },
      );
    }

    if (grantFrame === null || grantFrame.inspectedToken === null) {
      const rule =
        this.#sb.phase === 1 || this.#sb.phase === 3 || this.#sb.holderActor !== actorName
          ? "scratch.revoked"
          : "scratch.inspect_required";
      this.#fail(
        rule,
        `${entryLabel}: ${kindStr} at payload+${addr - SB_PAYLOAD_START} without active inspect in this callback`,
        {
          ev,
          patch: actorName,
          entry: entryLabel,
          addr,
          width,
          accessKind: ev.kind,
          expected: "active inspect(token) in current callback",
          actual: `phase=${this.#sb.phase}, holder=${this.#sb.holderActor}`,
        },
      );
    }

    if (
      grantFrame.inspectedToken !== this.#sb.token ||
      (this.#sb.phase !== 2 && this.#sb.phase !== 3)
    ) {
      this.#fail(
        "scratch.revoked",
        `${entryLabel}: ${kindStr} at payload+${addr - SB_PAYLOAD_START} using stale/revoked lease`,
        {
          ev,
          patch: actorName,
          entry: entryLabel,
          addr,
          width,
          accessKind: ev.kind,
          expected: `active token ${hexPlain(this.#sb.token)}`,
          actual: `inspected ${hexPlain(grantFrame.inspectedToken)}, phase=${this.#sb.phase}`,
        },
      );
    }

    if (
      isWrite &&
      grantFrame.inspectedPhase === 3 &&
      ev.value !== 0 &&
      !this.#matchesMemException({
        actor: actorName,
        phase: "CLEANUP",
        kind: "data_write",
        addr,
        width,
        value: ev.value,
      })
    ) {
      this.#fail(
        "scratch.teardown_limit",
        `${entryLabel}, non-zero ${kindStr} (${hexPlain(ev.value)}) at payload+${addr - SB_PAYLOAD_START} during CLEANUP teardown`,
        {
          ev,
          patch: actorName,
          entry: entryLabel,
          addr,
          width,
          accessKind: ev.kind,
          expected: "read or zero-clear teardown only during CLEANUP",
          actual: hexPlain(ev.value),
        },
      );
    }

    const grantEnd = SB_PAYLOAD_START + grantFrame.inspectedSize;
    if (addr < SB_PAYLOAD_START || end > grantEnd) {
      this.#fail(
        "scratch.bounds",
        `${entryLabel}, ${kindStr} at payload+${addr - SB_PAYLOAD_START}; ` +
          `allowed [0,${grantFrame.inspectedSize}), owner ${grantFrame.inspectedOwner} generation ${grantFrame.inspectedGeneration}`,
        {
          ev,
          patch: actorName,
          entry: entryLabel,
          addr,
          width,
          accessKind: ev.kind,
          expected: `[0,${grantFrame.inspectedSize})`,
          actual: `[${addr - SB_PAYLOAD_START},${end - SB_PAYLOAD_START})`,
        },
      );
    }
  }

  #handleDataRead(ev: ObsEvent): void {
    const addr = ev.addr;
    const width = ev.width;
    const end = addr + width;

    if (
      addr <= DIAL_MOTION_FLAGS &&
      DIAL_MOTION_FLAGS < end &&
      this.#isLifecyclePc(ev.pc) &&
      this.#activeWrapperFrame() !== null
    ) {
      this.#lcPassPulseSeen = (ev.value & 0x01) !== 0;
      return;
    }

    if (
      this.plan.contracts.includes("key-bus") &&
      addr <= KB_ACTIVE_KEY_CODE &&
      KB_ACTIVE_KEY_CODE < end &&
      this.#isKeybusPc(ev.pc)
    ) {
      const disp = this.#activeKbDispatch();
      if (disp !== null) disp.kbActiveKey = ev.value & 0xff;
      return;
    }

    if (
      this.plan.contracts.includes("scratch-bus") &&
      end > SB_PAYLOAD_START &&
      addr < SB_PAYLOAD_END
    ) {
      this.#checkScratchPayloadAccess(ev, false);
    }
  }

  #handleDataWrite(ev: ObsEvent): void {
    const addr = ev.addr;
    const width = ev.width;
    const end = addr + width;
    const pcActorName = this.plan.resolveActorName(ev.pc) ?? "unknown";

    // 1) Stock main_ram_clear zeroing lifecycle/scratch/key-bus RAM starts a fresh RAM-clear epoch.
    if (MAIN_RAM_CLEAR_START <= ev.pc && ev.pc < MAIN_RAM_CLEAR_END && ev.value === 0) {
      if (addr >= LC_RAM_START && end <= SB_PAYLOAD_END) {
        if (addr <= LC_RAM_START && LC_RAM_START < end && this.#lcInitCompletedInEpoch) {
          this.#resetBootLocalState(true);
        }
        return;
      }
      if (addr >= KB_RAM_START && end <= KB_RAM_END) return;
    }

    // 2b) Global destination protection on key-bus RAM (0xFF9016..0xFF9017)
    if (this.plan.contracts.includes("key-bus") && end > KB_RAM_START && addr < KB_RAM_END) {
      if (!this.#isKeybusPc(ev.pc)) {
        this.#fail(
          "keybus.ram_owner",
          `${pcActorName} wrote protected key-bus RAM ${hex6(addr)} (width=${width})`,
          {
            ev,
            patch: pcActorName,
            addr,
            width,
            accessKind: "data_write",
            expected: "key-bus only",
            actual: pcActorName,
          },
        );
      }
      const disp = this.#activeKbDispatch();
      if (
        disp !== null &&
        disp.kbHook === "short_release" &&
        addr === KB_RAM_START &&
        (ev.value & 0xff) === 0
      ) {
        disp.kbFHoldCleared = true;
      }
      return;
    }

    // 2) Global destination protection on lifecycle-bus RAM (0xFF9090..0xFF9092)
    if (
      this.plan.contracts.includes("lifecycle-bus") &&
      end > LC_RAM_START &&
      addr < LC_RAM_END
    ) {
      if (!this.#isLifecyclePc(ev.pc)) {
        this.#fail(
          "mem.undeclared_write",
          `${pcActorName} wrote protected lifecycle-bus RAM ${hex6(addr)} (width=${width})`,
          {
            ev,
            patch: pcActorName,
            addr,
            width,
            accessKind: "data_write",
            expected: "lifecycle-bus only",
            actual: pcActorName,
          },
        );
      }
      if (addr === LC_RAM_START && ev.value === 1) {
        if (this.#lcInitCompletedInEpoch) {
          this.#fail(
            "lifecycle.init_once_per_epoch",
            `lifecycle-bus re-wrote lc_initialized=1 in RAM-clear epoch ${this.#ramClearEpoch}`,
            { ev, patch: "lifecycle-bus", addr, width, accessKind: "data_write" },
          );
        }
        this.#lcInitWrittenInEpoch = true;
        if (!this.#lcInitStartedThisPass) {
          this.#lcInitStartedThisPass = true;
          this.stats.lifecycleInits += 1;
        }
      }
      return;
    }

    // 3) Global destination protection on scratch-bus header (0xFF9094..0xFF909C)
    if (
      this.plan.contracts.includes("scratch-bus") &&
      end > SB_HEADER_START &&
      addr < SB_HEADER_END
    ) {
      if (!this.#isScratchPc(ev.pc)) {
        this.#fail(
          "scratch.header_owner",
          `${pcActorName} wrote scratch-bus header ${hex6(addr)} (width=${width})`,
          {
            ev,
            patch: pcActorName,
            addr,
            width,
            accessKind: "data_write",
            expected: "scratch-bus only",
            actual: pcActorName,
          },
        );
      }
      return;
    }

    // 4) Global destination protection on scratch-bus payload (0xFF909C..0xFF90FC)
    if (end > SB_PAYLOAD_START && addr < SB_PAYLOAD_END) {
      if (this.plan.contracts.includes("scratch-bus")) {
        this.#checkScratchPayloadAccess(ev, true);
        return;
      }
      if (this.#sbActor !== undefined) return;
    }

    // 5) Scoped origin-write enforcement
    const originActor = this.plan.resolveActor(ev.pc);
    if (originActor === null) return;

    if (originActor.name === "key-bus" && this.plan.contracts.includes("key-bus")) {
      const disp = this.#activeKbDispatch();
      if (disp !== null) {
        if (
          disp.kbHook === "short_release" &&
          addr <= KB_KEY_EVENT_FLAGS &&
          KB_KEY_EVENT_FLAGS < end
        ) {
          disp.kbShortReleaseSuppressed = (ev.value & 0x01) !== 0;
        } else if (
          disp.kbHook === "long_hold" &&
          addr <= KB_KEY_HOLD_TIMER &&
          KB_KEY_HOLD_TIMER < end &&
          (ev.value & 0xff) === 200
        ) {
          disp.kbFHoldExtended = true;
        }
      }
    }

    const active = this.#activeFrame();
    const enclosingPreview = this.#enclosingKbPreviewFrame();
    if (
      enclosingPreview !== null &&
      active !== null &&
      active.kind === "kb_handler_ext" &&
      originActor.name !== enclosingPreview.actor
    ) {
      if (ev.sp >= MAIN_STACK_LO && ev.sp <= addr && end <= active.preCallSp) return;
      const er2 = enclosingPreview.kbPreviewEr2;
      if (er2 !== null && end > er2 && addr < er2 + KB_PREVIEW_PAYLOAD_WINDOW) {
        this.#fail(
          "keybus.preview_bounds",
          `${originActor.name} called from ${enclosingPreview.actor} f_preview[${enclosingPreview.slot}] ` +
            `wrote preview payload er2+${addr - er2}..+${end - er2} (callees do not inherit preview write rights)`,
          {
            ev,
            patch: originActor.name,
            entry: `f_preview[${enclosingPreview.slot}]`,
            addr,
            width,
            accessKind: "data_write",
            expected: "no preview payload writes from external helper",
            actual: `er2 + [${addr - er2},${end - er2})`,
          },
        );
      }
      if (!originActor.ownsRam(addr, width)) {
        if (end > MAIN_IO_START && addr < MAIN_IO_END) {
          this.#fail(
            "io.unauthorized",
            `${originActor.name} (inside f_preview) wrote unauthorized I/O ${hex6(addr)}`,
            {
              ev,
              patch: originActor.name,
              entry: "kb_f_preview",
              addr,
              width,
              accessKind: "data_write",
            },
          );
        }
        this.#fail(
          "mem.undeclared_write",
          `${originActor.name} (inside f_preview) wrote undeclared address ${hex6(addr)}`,
          {
            ev,
            patch: originActor.name,
            entry: "kb_f_preview",
            addr,
            width,
            accessKind: "data_write",
          },
        );
      }
      return;
    }

    const inKbPreview =
      active !== null &&
      active.actor === originActor.name &&
      (active.kind === "kb_handler" || active.kind === "kb_handler_internal") &&
      active.kbTable === "f_preview";
    const inKbNonpreview =
      active !== null &&
      active.actor === originActor.name &&
      (active.kind === "kb_handler" || active.kind === "kb_handler_internal") &&
      active.kbTable !== "f_preview";

    if (!originActor.isProvider) {
      if (inKbNonpreview && active !== null) {
        const frameTopSp = this.#actorStackTopSp(active);
        if (ev.sp >= MAIN_STACK_LO && ev.sp <= addr && end <= frameTopSp) {
          const stackUsed = frameTopSp - ev.sp;
          if (stackUsed > this.plan.maxCallbackStackBytes) {
            this.#fail(
              "stack.overrun",
              `${originActor.name} stack write at ${hex6(addr)} uses ${stackUsed} B > limit ${this.plan.maxCallbackStackBytes} B`,
              {
                ev,
                patch: originActor.name,
                entry: this.#phaseLabel(active),
                addr,
                width,
                accessKind: "data_write",
                expected: `<= ${this.plan.maxCallbackStackBytes} B`,
                actual: `${stackUsed} B`,
              },
            );
          }
          return;
        }
        if (end > MAIN_IO_START && addr < MAIN_IO_END) {
          const phaseName = this.#phaseLabel(active);
          if (
            !this.#matchesMemException({
              actor: originActor.name,
              phase: phaseName,
              kind: "data_write",
              addr,
              width,
              value: ev.value,
            })
          ) {
            this.#fail(
              "io.unauthorized",
              `${originActor.name} (${phaseName}) wrote unauthorized I/O ${hex6(addr)} (width=${width}, val=${hexPlain(ev.value)})`,
              {
                ev,
                patch: originActor.name,
                entry: phaseName,
                addr,
                width,
                accessKind: "data_write",
                expected: "declared RAM or named I/O exception",
                actual: `I/O ${hex6(addr)}`,
              },
            );
          }
        }
        return;
      }
      if (
        !inKbPreview &&
        (active === null ||
          active.actor !== originActor.name ||
          (active.kind !== "lc_subscriber" && active.kind !== "sub_internal"))
      ) {
        return;
      }
    }

    // 5a) Allow writes strictly within the active actor's stack frame
    if (active !== null && ev.sp >= MAIN_STACK_LO) {
      const frameTopSp = this.#actorStackTopSp(active);
      if (ev.sp <= addr && end <= frameTopSp) {
        const stackUsed = frameTopSp - ev.sp;
        const limit =
          active.kind === "lc_wrapper" ||
          active.kind === "kb_dispatch" ||
          active.kind === "kb_internal"
            ? this.plan.maxWrapperStackBytes
            : this.plan.maxCallbackStackBytes;
        if (stackUsed > limit) {
          this.#fail(
            "stack.overrun",
            `${originActor.name} stack write at ${hex6(addr)} uses ${stackUsed} B > limit ${limit} B`,
            {
              ev,
              patch: originActor.name,
              entry: this.#phaseLabel(active),
              addr,
              width,
              accessKind: "data_write",
              expected: `<= ${limit} B`,
              actual: `${stackUsed} B`,
            },
          );
        }
        return;
      }
    }

    // 5b) Allow writes to actor's own declared RAM allocations
    if (originActor.ownsRam(addr, width)) return;

    // 5b-ii) Key-bus f_preview ER2-relative operating payload write enforcement
    if (inKbPreview && active !== null && active.kbPreviewEr2 !== null) {
      const er2 = active.kbPreviewEr2;
      for (const [loOff, hiOff] of KB_PREVIEW_ALLOWED_OFFSETS) {
        if (er2 + loOff <= addr && end <= er2 + hiOff) return;
      }
      if (end > er2 && addr < er2 + KB_PREVIEW_PAYLOAD_WINDOW) {
        this.#fail(
          "keybus.preview_bounds",
          `${originActor.name} (f_preview[${active.slot}]) wrote out-of-range preview payload ` +
            `er2+${addr - er2}..+${end - er2} (${hex6(addr)}, width=${width}, val=${hexPlain(ev.value)})`,
          {
            ev,
            patch: originActor.name,
            entry: `f_preview[${active.slot}]`,
            addr,
            width,
            accessKind: "data_write",
            expected: "er2 + [36,37), [41,56), or [100,124)",
            actual: `er2 + [${addr - er2},${end - er2})`,
          },
        );
      }
    }

    // 5c) Allow explicit named exceptions
    const phaseName = this.#phaseLabel(active);
    if (
      this.#matchesMemException({
        actor: originActor.name,
        phase: phaseName,
        kind: "data_write",
        addr,
        width,
        value: ev.value,
      })
    ) {
      return;
    }

    // 5d) Distinguish unauthorized I/O writes from general undeclared RAM writes
    if (end > MAIN_IO_START && addr < MAIN_IO_END) {
      this.#fail(
        "io.unauthorized",
        `${originActor.name} (${phaseName}) wrote unauthorized I/O ${hex6(addr)} (width=${width}, val=${hexPlain(ev.value)})`,
        {
          ev,
          patch: originActor.name,
          entry: phaseName,
          addr,
          width,
          accessKind: "data_write",
          expected: "declared RAM or named I/O exception",
          actual: `I/O ${hex6(addr)}`,
        },
      );
    }

    this.#fail(
      "mem.undeclared_write",
      `${originActor.name} (${phaseName}) wrote undeclared address ${hex6(addr)} (width=${width}, val=${hexPlain(ev.value)})`,
      {
        ev,
        patch: originActor.name,
        entry: phaseName,
        addr,
        width,
        accessKind: "data_write",
        expected: `(${originActor.ramRanges.map(([lo, hi]) => `${hex6(lo)}..${hex6(hi)}`).join(", ")})`,
        actual: `${hex6(addr)}..${hex6(end)}`,
      },
    );
  }

  hasActiveFrames(): boolean {
    return this.#frames.length > 0;
  }

  finalize(): ContractStats {
    if (this.#finalized || this.#failed) return this.stats;
    this.#finalized = true;

    if (this.#frames.length > 0) {
      const top = this.#frames[this.#frames.length - 1];
      this.#fail(
        "exec.incomplete_run",
        `run ended with ${this.#frames.length} unreturned frame(s) (top: ${top.actor} ${this.#phaseLabel(top)})`,
        {
          patch: top.actor,
          entry: this.#phaseLabel(top),
          expected: "0 active frames",
          actual: `${this.#frames.length} active frames`,
        },
      );
    }
    if (this.plan.requireLifecycleHit && this.stats.lifecyclePasses === 0) {
      this.#fail(
        "contract.missing_hit",
        "lifecycle-bus contract asserted, but _lc_scheduler never executed",
        { patch: "lifecycle-bus", expected: ">= 1 lifecycle pass", actual: "0" },
      );
    }
    if (this.plan.requireLifecycleHit && this.stats.lifecycleInits === 0) {
      this.#fail(
        "contract.missing_hit",
        "lifecycle-bus contract asserted, but INIT was never dispatched",
        { patch: "lifecycle-bus", expected: ">= 1 INIT dispatch", actual: "0" },
      );
    }
    if (this.plan.requireKeybusHit && this.stats.keybusDispatches === 0) {
      this.#fail(
        "contract.missing_hit",
        "key-bus contract asserted, but no key-bus hook ever executed",
        { patch: "key-bus", expected: ">= 1 key-bus dispatch", actual: "0" },
      );
    }
    return this.stats;
  }
}

/** Fail closed if the configured RadioSim module lacks native observer ABI v1. */
export function verifyRadioSimObserverSupport(radiosimMod: Partial<RadioSimModule>): void {
  const simCls = radiosimMod.RadioSim;
  const proto = simCls?.prototype as Partial<RadioSimLike> | undefined;
  if (
    !simCls ||
    !proto ||
    typeof proto.enableObserver !== "function" ||
    typeof proto.drainObserverEvents !== "function" ||
    typeof proto.observerStatus !== "function"
  ) {
    throw new ContractFailure(
      "observer.unsupported",
      "RadioSim lacks native observer support (enableObserver / drainObserverEvents); update rwjblue/ft891-sim",
    );
  }
  const abi = radiosimMod.OBS_ABI_VERSION;
  if (abi !== OBSERVER_ABI_VERSION) {
    throw new ContractFailure(
      "observer.unsupported",
      `unsupported RadioSim observer ABI version ${String(abi)} (expected ${OBSERVER_ABI_VERSION})`,
      { expected: String(OBSERVER_ABI_VERSION), actual: String(abi) },
    );
  }
}

export interface ObservedRadioSim extends RadioSimLike {
  finishObservationAndRestoreBaseline(snapshot: Uint8Array): void;
  finalizeContracts(): ContractStats;
}

/** Create a cold-boot RadioSim subclass with native observation enabled before execution. */
export function createObservedSim(
  radiosimMod: RadioSimModule,
  mainImage: Uint8Array,
  panelImage: Uint8Array,
  plan: ComposedContractPlan,
  monitor: AcceptanceContractMonitor,
  options: { maxEvents?: number; stepChunkMs?: number } = {},
): ObservedRadioSim {
  verifyRadioSimObserverSupport(radiosimMod);
  const maxEvents = options.maxEvents ?? DEFAULT_MAX_EVENTS;
  const stepChunkMs = options.stepChunkMs ?? DEFAULT_STEP_CHUNK_MS;
  const BaseCls = radiosimMod.RadioSim;
  const ObsErrCls = radiosimMod.SimObserverError;

  const observedReady = new WeakSet<object>();

  class ObservedSimImpl extends BaseCls implements ObservedRadioSim {
    readonly #contractMonitor: AcceptanceContractMonitor;
    #contractObserving = false;
    readonly #contractChunkMs: number;
    readonly #checkpoints = new Map<string, MonitorCheckpointState>();
    #lastSnapshotState: MonitorCheckpointState | null = null;
    #steppedSinceSnapshot = true;

    constructor() {
      super(mainImage, panelImage);
      this.#contractMonitor = monitor;
      this.#contractChunkMs = stepChunkMs;
      observedReady.add(this);
      const rules = plan.buildObserverRules(radiosimMod);
      this.enableObserver!(rules, { maxEvents, observeFram: true });
      this.#contractObserving = true;
    }

    #drainAndCheck(): void {
      if (!this.#contractObserving || this.#contractMonitor.failed) return;
      const events = this.drainObserverEvents!();
      if (events.length > 0) {
        try {
          this.#contractMonitor.feedAll(events);
        } catch (err) {
          if (err instanceof ContractFailure) {
            this.disableObserver!();
            this.#contractObserving = false;
          }
          throw err;
        }
      }
    }

    #quiesceActiveInvocations(opts: { maxMs?: number; stopWhenQuiesced?: boolean } = {}): void {
      const maxMs = opts.maxMs ?? 20;
      const stopWhenQuiesced = opts.stopWhenQuiesced ?? false;
      this.#drainAndCheck();
      let elapsed = 0;
      while (
        this.#contractObserving &&
        !this.#contractMonitor.failed &&
        this.#contractMonitor.hasActiveFrames() &&
        elapsed < maxMs
      ) {
        if (stopWhenQuiesced) {
          this.#steppedSinceSnapshot = true;
          try {
            super.stepMs(1);
          } catch (exc) {
            if (exc instanceof ObsErrCls) {
              this.#drainAndCheck();
              const st = this.observerStatus!();
              throw new ContractFailure(
                "observer.overflow",
                `native observer overflow during stepMs(1): ` +
                  `dropped=${st.dropped}, capacity=${st.capacity}, matched=${st.totalMatched} (${exc.message})`,
                {
                  scenario: plan.scenario,
                  expected: "0 dropped events",
                  actual: `${st.dropped} dropped`,
                  cause: exc,
                },
              );
            }
            throw exc;
          }
          const events = this.drainObserverEvents!();
          elapsed += 1;
          if (events.length > 0 && this.#contractMonitor.feedUntilQuiesced(events)) {
            break;
          }
        } else {
          this.stepMs(1);
          elapsed += 1;
        }
      }
    }

    override stepMs(ms: number): void {
      if (ms <= 0) return;
      if (!observedReady.has(this)) {
        super.stepMs(ms);
        return;
      }
      this.#steppedSinceSnapshot = true;
      if (!this.#contractObserving || this.#contractMonitor.failed) {
        super.stepMs(ms);
        return;
      }
      let remaining = Math.trunc(ms);
      while (remaining > 0) {
        const chunk = Math.min(remaining, this.#contractChunkMs);
        try {
          super.stepMs(chunk);
        } catch (exc) {
          if (exc instanceof ObsErrCls) {
            this.#drainAndCheck();
            const st = this.observerStatus!();
            throw new ContractFailure(
              "observer.overflow",
              `native observer overflow during stepMs(${chunk}): ` +
                `dropped=${st.dropped}, capacity=${st.capacity}, matched=${st.totalMatched} (${exc.message})`,
              {
                scenario: plan.scenario,
                expected: "0 dropped events",
                actual: `${st.dropped} dropped`,
                cause: exc,
              },
            );
          }
          throw exc;
        }
        this.#drainAndCheck();
        remaining -= chunk;
      }
    }

    override reset(): void {
      if (!observedReady.has(this)) {
        super.reset();
        return;
      }
      this.#drainAndCheck();
      this.#steppedSinceSnapshot = true;
      super.reset();
    }

    override powerCycle(opts?: { seedPowerOn?: boolean }): void {
      if (!observedReady.has(this)) {
        super.powerCycle(opts);
        return;
      }
      this.#drainAndCheck();
      this.#steppedSinceSnapshot = true;
      super.powerCycle(opts);
    }

    override snapshot(): Uint8Array {
      if (observedReady.has(this) && this.#contractObserving) {
        this.#quiesceActiveInvocations();
        const raw = super.snapshot();
        const state = this.#contractMonitor.snapshotState();
        this.#checkpoints.set(sha256Hex(raw), state);
        this.#lastSnapshotState = state;
        this.#steppedSinceSnapshot = false;
        return raw;
      }
      return super.snapshot();
    }

    override restore(state: Uint8Array): void {
      if (observedReady.has(this) && this.#contractObserving) {
        if (typeof super.restoreObservedCheckpoint === "function") {
          const digest = sha256Hex(state);
          let savedState = this.#checkpoints.get(digest) ?? null;
          let isRamPoke = false;
          if (
            savedState === null &&
            this.#lastSnapshotState !== null &&
            !this.#steppedSinceSnapshot
          ) {
            savedState = this.#lastSnapshotState;
            isRamPoke = true;
          }
          if (savedState !== null) {
            this.#drainAndCheck();
            let beforeLc: number | null = null;
            let beforeSb: Uint8Array | null = null;
            if (isRamPoke && typeof this.readMainRam === "function") {
              beforeLc = this.readMainRam(LC_PENDING_CANCEL);
              beforeSb = new Uint8Array(8);
              for (let i = 0; i < 8; i++) beforeSb[i] = this.readMainRam(SB_HEADER_START + i);
            }
            try {
              super.restoreObservedCheckpoint!(state);
            } catch (exc) {
              if (exc instanceof ObsErrCls) {
                throw new ContractFailure(
                  "observer.restore_rejected",
                  `observed contract sessions reject cross-image restore(): ${exc.message}`,
                  { scenario: plan.scenario, cause: exc },
                );
              }
              throw exc;
            }
            this.#contractMonitor.restoreCheckpointState(savedState, {
              newEpoch: this.observerStatus!().epoch,
            });
            if (isRamPoke && typeof this.readMainRam === "function") {
              const afterLc = this.readMainRam(LC_PENDING_CANCEL);
              const afterSb = new Uint8Array(8);
              for (let i = 0; i < 8; i++) afterSb[i] = this.readMainRam(SB_HEADER_START + i);
              this.#contractMonitor.syncPokedHeaderState({
                lcPendingCancel: afterLc !== beforeLc ? afterLc : null,
                sbHeader:
                  beforeSb !== null && !bytesEqual(afterSb, beforeSb) ? afterSb : null,
              });
            }
            this.#lastSnapshotState = this.#contractMonitor.snapshotState();
            this.#steppedSinceSnapshot = false;
            return;
          }
        }
        throw new ContractFailure(
          "observer.restore_rejected",
          "observed contract sessions reject restore(); run from cold boot or use " +
            "restoreBaseline() only for post-observation baseline parity checks",
          { scenario: plan.scenario },
        );
      }
      super.restore(state);
    }

    finishObservationAndRestoreBaseline(snapshot: Uint8Array): void {
      if (this.#contractObserving) {
        if (!this.#contractMonitor.failed) {
          this.#quiesceActiveInvocations({ stopWhenQuiesced: true });
          this.#contractMonitor.finalize();
        }
        this.disableObserver!();
        this.#contractObserving = false;
      }
      super.restore(snapshot);
    }

    finalizeContracts(): ContractStats {
      if (this.#contractObserving && !this.#contractMonitor.failed) {
        this.#quiesceActiveInvocations({ stopWhenQuiesced: true });
        const stats = this.#contractMonitor.finalize();
        this.disableObserver!();
        this.#contractObserving = false;
        return stats;
      }
      return this.#contractMonitor.stats;
    }
  }

  return new ObservedSimImpl();
}
