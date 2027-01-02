/** Compile declarative patch.toml specs into 891flash JSON; never writes to a radio. */

import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  closeSync,
  existsSync,
  linkSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import {
  basename,
  delimiter,
  dirname,
  extname,
  isAbsolute,
  join,
  posix,
  resolve,
} from "node:path";
import { parseArgs } from "node:util";
import {
  DSP_L2_RESERVED_LOW_END,
  DSP_WRITABLE_ARG_REGS,
  L2_RAM_BASE,
  L2_RAM_END,
  L2_RAM_SIZE,
  bytesEqual,
  bytesToHex,
  composeDspDat,
  hexAddr,
  linkDspTarget,
  parseDspDat,
  type DspPatchTargetInput,
  type DspTargetSpec,
  type DspTrimSpec,
  type HardwareGuard,
  type Region,
  type SpanClaim,
} from "./c674x/index.ts";
import { parseToml } from "./toml.ts";

export type { HardwareGuard, Region, SpanClaim };
export { DSP_WRITABLE_ARG_REGS };

export const ROOT = resolve(import.meta.dirname, "..");
export const PROFILE_PATH = join(ROOT, "data", "stock-2022-12.toml");
export const HOOK_SIZE = 4;
export const PTR_SIZE = 4;
export const LIFECYCLE_TABLE_START = 0x48200;
export const LIFECYCLE_TABLE_END = 0x48220; // MAIN ABI 1 base slots 0..7, [start, end)
export const LIFECYCLE_TABLE_EXT_START = 0x58e40;
export const LIFECYCLE_TABLE_EXT_END = 0x58e60; // MAIN ABI 1 (1.2.0+) extended slots 8..15
export const LIFECYCLE_SLOT_COUNT = 16;
export const MODS_TOOLS_BASE: readonly number[] = [
  0x49000, 0x49004, 0x49008, 0x4900c, 0x49010, 0x49014,
];
export const MODS_TOOLS_EXT: readonly number[] = [
  0x49e80, 0x49e84, 0x49e88, 0x49e8c, 0x49e90, 0x49e94,
];
export const MODS_TOOLS: readonly number[] = [...MODS_TOOLS_BASE, ...MODS_TOOLS_EXT];
export const MODS_DESCRIPTORS = 0x49e00;
export const MODS_PAGE_DESCRIPTOR = 0x49e30;
export const MODS_DESCRIPTORS_EXT = 0x49e38;
export const MENU_BUS_SLOTS_START = 0x51000;
export const MENU_BUS_MAX_SLOTS = 96;
export const MENU_BUS_SLOTS_END = MENU_BUS_SLOTS_START + MENU_BUS_MAX_SLOTS * PTR_SIZE;
export const MENU_BUS_KINDS = ["bool", "enum", "int", "callback"] as const;
export const MENU_NUMBER = /^19-(0[1-9]|[1-8][0-9]|9[0-6])$/;
export const STOCK_MENU_KINDS = ["bool", "enum", "int", "display"] as const;
export const STOCK_MENU_NUMBER = /^(\d{2})-(\d{2})$/;
export const STOCK_MENU_GROUP_COUNTS: ReadonlyMap<string, number> = new Map<string, number>([
  ["01", 3],
  ["02", 7],
  ["03", 2],
  ["04", 11],
  ["05", 20],
  ["06", 7],
  ["07", 13],
  ["08", 12],
  ["09", 6],
  ["10", 11],
  ["11", 9],
  ["12", 4],
  ["13", 2],
  ["14", 7],
  ["15", 18],
  ["16", 23],
  ["17", 1],
  ["18", 3],
]);
export const PRINTABLE_ASCII = /^[\x20-\x7e]+$/;
export const ROM_SECTIONS = [".text", ".rodata"] as const;
export const SYMBOL = /^[A-Za-z_][A-Za-z_0-9]*$/;
export const PATCH_ID = /^[a-z][a-z0-9_-]{1,39}$/;
export const HEX_BYTES = /^(?:[0-9a-fA-F]{2})+$/;
export const SEMVER = /^\d+\.\d+\.\d+$/;
export const MAJOR_MINOR = /^(\d+\.\d+)(?:\.\d+)?$/;
export const FRAM_LIMIT = 0x8000;
export const FRAM_ACCESS_MODES = ["read", "write", "rw"] as const;
export const TESTING_STATUSES = ["bench", "cpu", "issue", "untested"] as const;
export const TESTING_LABELS: Readonly<Record<string, string>> = {
  bench: "Radio tested",
  cpu: "Simulator tested",
  issue: "Known issue",
  untested: "Untested",
};
export const GCC_FLAGS: readonly string[] = [
  "-msx",
  "-std=c99",
  "-Os",
  "-ffreestanding",
  "-fomit-frame-pointer",
  "-fno-jump-tables",
];

const WRITABLE_ARG_SET = new Set<string>(DSP_WRITABLE_ARG_REGS);
const FRAM_ACCESS_SET = new Set<string>(FRAM_ACCESS_MODES);
const TESTING_STATUS_SET = new Set<string>(TESTING_STATUSES);
const MENU_BUS_KIND_SET = new Set<string>(MENU_BUS_KINDS);
const STOCK_MENU_KIND_SET = new Set<string>(STOCK_MENU_KINDS);

export function inLifecycleTable(address: number): boolean {
  return (
    (address >= LIFECYCLE_TABLE_START && address < LIFECYCLE_TABLE_END) ||
    (address >= LIFECYCLE_TABLE_EXT_START && address < LIFECYCLE_TABLE_EXT_END)
  );
}

export function lifecycleSlotAddress(slot: number): number {
  if (slot >= 0 && slot < 8) return LIFECYCLE_TABLE_START + PTR_SIZE * slot;
  if (slot >= 8 && slot < LIFECYCLE_SLOT_COUNT) {
    return LIFECYCLE_TABLE_EXT_START + PTR_SIZE * (slot - 8);
  }
  throw new Error(`lifecycle slot out of range: ${slot}`);
}

export function lifecycleSlotIndex(address: number): number | null {
  if (
    address >= LIFECYCLE_TABLE_START &&
    address < LIFECYCLE_TABLE_END &&
    (address - LIFECYCLE_TABLE_START) % PTR_SIZE === 0
  ) {
    return (address - LIFECYCLE_TABLE_START) / PTR_SIZE;
  }
  if (
    address >= LIFECYCLE_TABLE_EXT_START &&
    address < LIFECYCLE_TABLE_EXT_END &&
    (address - LIFECYCLE_TABLE_EXT_START) % PTR_SIZE === 0
  ) {
    return 8 + (address - LIFECYCLE_TABLE_EXT_START) / PTR_SIZE;
  }
  return null;
}

export function inMenuBusTable(address: number): boolean {
  return (
    address >= MENU_BUS_SLOTS_START &&
    address < MENU_BUS_SLOTS_END &&
    (address - MENU_BUS_SLOTS_START) % PTR_SIZE === 0
  );
}

export interface Place {
  readonly address: number;
  readonly sources: readonly string[];
  readonly headers: readonly string[];
  readonly over: "erased" | "stock";
  readonly size: number | null;
}

export interface Hook {
  readonly address: number;
  readonly insn: string;
  readonly symbol: string;
  readonly expect: Uint8Array | null;
  readonly parallel: boolean | null;
  readonly writableArgs: readonly string[];
}

export interface Ptr {
  readonly address: number;
  readonly symbol: string;
  readonly over: "erased" | "stock";
  readonly expect: Uint8Array | null;
}

export interface FramAccessClaim {
  readonly start: number;
  readonly end: number;
  readonly access: "read" | "write" | "rw";
  readonly note: string;
}

export interface Allocations {
  readonly main_ram: readonly SpanClaim[];
  readonly fram: readonly SpanClaim[];
  readonly fram_access: readonly FramAccessClaim[];
  readonly main_slots: readonly SpanClaim[];
  readonly panel_slots: readonly SpanClaim[];
  readonly dsp_l2_cave: readonly SpanClaim[];
  readonly dsp_l2_ram: readonly SpanClaim[];
}

export interface Target {
  readonly baseName: string;
  readonly baseSize: number;
  readonly baseSha256: string;
  readonly places: readonly Place[];
  readonly hooks: readonly Hook[];
  readonly ptrs: readonly Ptr[];
  readonly edits: readonly Region[];
  readonly trims?: readonly DspTrimSpec[];
  readonly symbols: Readonly<Record<string, number>>;
  readonly release: string;
  readonly imageFormat: "flat" | "dat-l2";
  readonly hardwareGuard: HardwareGuard | null;
  readonly allowDvsNorReads: boolean;
}

export interface Testing {
  readonly status: "bench" | "cpu" | "issue" | "untested";
  readonly testedVersion: string | null;
  readonly note: string | null;
}

export interface Lifecycle {
  readonly abi: number;
  readonly slot: number;
}

export interface Workspace {
  readonly abi: number;
  readonly owner_id: number;
  readonly size: number;
}

export interface Action {
  readonly type: "page" | "tool";
  readonly id: string;
  readonly label: string;
  readonly assignable: boolean;
  readonly code: number;
  readonly callback: string | null;
}

export interface MenuOption {
  readonly value: number;
  readonly label: string;
  readonly description: string;
}

export interface MenuItem {
  readonly menu: string;
  readonly descriptor: string;
  readonly title: string;
  readonly kind: "bool" | "enum" | "int" | "callback";
  readonly default: number;
  readonly min: number;
  readonly max: number;
  readonly step: number;
  readonly summary: string;
  readonly options: readonly MenuOption[];
  readonly unit: string | null;
  readonly readOnly: boolean;
  readonly vfoRefresh: boolean;
  readonly subscreen: boolean;
}

export interface StockMenuOption {
  readonly value: number | string | null;
  readonly label: string;
  readonly description: string;
}

export interface StockMenuItem {
  readonly menu: string;
  readonly title: string;
  readonly cat: string | null;
  readonly kind: "bool" | "enum" | "int" | "display";
  readonly default: string | null;
  readonly range: string | null;
  readonly summary: string;
  readonly options: readonly StockMenuOption[];
}

export interface Spec {
  readonly root: string;
  readonly name: string;
  readonly version: string;
  readonly note: string;
  readonly targets: Readonly<Record<string, Target>>;
  readonly allocations: Allocations;
  readonly requires: readonly string[];
  readonly conflicts: readonly string[];
  readonly testing: Testing | null;
  readonly lifecycle: Lifecycle | null;
  readonly workspace: Workspace | null;
  readonly busAbi: number | null;
  readonly actions: readonly Action[];
  readonly aliases: readonly string[];
  readonly menuItems: readonly MenuItem[];
  readonly stockMenuItems: readonly StockMenuItem[];
}

export interface StockProfileComponent {
  readonly board: string;
  readonly version?: string;
  readonly menu?: string;
  readonly name: string;
  readonly bytes: number;
  readonly sha256: string;
  readonly image_base?: number;
  readonly image_writable?: boolean;
  readonly decoded_bytes?: number;
  readonly decoded_sha256?: string;
}

export interface StockProfile {
  readonly archive?: Readonly<Record<string, unknown>>;
  readonly component: readonly StockProfileComponent[];
}

export interface PatchRegionRow {
  offset: string;
  hex: string;
  expect?: string;
}

export interface PatchSectionRow {
  address: string;
  hex: string;
}

export interface PatchTargetDocument {
  base_name: string;
  base_size: number;
  base_sha256: string;
  format?: "dat-l2";
  dsp_release?: string;
  hardware_guard?: {
    codec: string;
    compatible_versions: string[];
    incompatible_versions: string[];
  };
  requires?: string[];
  sections?: PatchSectionRow[];
  regions: PatchRegionRow[];
  trim_sections?: Array<{ address: string; size: number }>;
  result_sha256?: string;
}

export interface PatchDocument {
  id?: string;
  name: string;
  version: string;
  note: string;
  aliases?: string[];
  requires?: string[];
  conflicts?: string[];
  testing?: {
    status: string;
    tested_version?: string;
    note?: string;
  };
  allocations: Record<string, readonly (SpanClaim | FramAccessClaim)[]>;
  targets: Record<string, PatchTargetDocument>;
}

export function emptyAllocations(): Allocations {
  return {
    main_ram: [],
    fram: [],
    fram_access: [],
    main_slots: [],
    panel_slots: [],
    dsp_l2_cave: [],
    dsp_l2_ram: [],
  };
}

export function placeRegion(place: Place, data: Uint8Array): Region {
  if (place.size !== null && data.length !== place.size) {
    throw new Error(
      `place ${hexAddr(place.address)}: expected ${place.size} bytes, got ${data.length}`,
    );
  }
  const erased = place.over === "erased";
  const expect = erased ? new Uint8Array(data.length).fill(0xff) : null;
  return { address: place.address, data, erased, expect };
}

export function ptrResolvedExpect(ptr: Ptr): Uint8Array | null {
  if (ptr.expect !== null) return ptr.expect;
  return ptr.over === "erased" ? new Uint8Array(PTR_SIZE).fill(0xff) : null;
}

export function actionDescriptor(action: Action, ptrs: readonly Ptr[]): Region {
  let address: number;
  if (action.type === "page") {
    address = MODS_PAGE_DESCRIPTOR;
  } else {
    const matches = ptrs
      .filter(
        p =>
          p.symbol === action.callback &&
          MODS_TOOLS.includes(p.address) &&
          p.over === "erased",
      )
      .map(p => p.address);
    if (matches.length !== 1) {
      throw new Error(`${action.id}: expected one matching MODS registration`);
    }
    const slot = MODS_TOOLS.indexOf(matches[0]);
    if (slot < MODS_TOOLS_BASE.length) {
      address = MODS_DESCRIPTORS + 8 * slot;
    } else {
      address = MODS_DESCRIPTORS_EXT + 8 * (slot - MODS_TOOLS_BASE.length);
    }
  }
  const data = new Uint8Array(8);
  data[0] = action.code;
  data[1] = action.assignable ? 1 : 0;
  data[2] = action.label.length;
  const padded = action.label.padEnd(5, " ");
  for (let i = 0; i < 5; i++) {
    data[3 + i] = padded.charCodeAt(i);
  }
  return {
    address,
    data,
    erased: true,
    expect: new Uint8Array(8).fill(0xff),
  };
}

export function menuItemSlot(item: MenuItem): number {
  return Number.parseInt(item.menu.slice(3), 10) - 1;
}

export function menuItemPtrAddress(item: MenuItem): number {
  return MENU_BUS_SLOTS_START + PTR_SIZE * menuItemSlot(item);
}

export function menuItemCat(item: MenuItem): string {
  return `EX19${item.menu.slice(3)}`;
}

export function menuItemCatDigits(item: MenuItem): number {
  if (item.max <= 9) return 1;
  if (item.max <= 99) return 2;
  return 3;
}

export function menuItemKindFlagsByte(item: MenuItem): number {
  let code = MENU_BUS_KINDS.indexOf(item.kind);
  if (item.readOnly) code |= 0x10;
  if (item.vfoRefresh) code |= 0x20;
  if (item.subscreen) code |= 0x40;
  return code;
}

export function majorMinor(version: unknown): string | null {
  if (typeof version !== "string") return null;
  const match = MAJOR_MINOR.exec(version.trim());
  return match ? match[1] : null;
}

/** Resolve effective [status, note] using SemVer major.minor carryover. */
export function effectiveTesting(spec: Spec): [string, string | null] {
  const testing = spec.testing;
  if (testing === null) return ["untested", null];
  if (testing.status === "bench") {
    if (majorMinor(spec.version) === testing.testedVersion) {
      return ["bench", testing.note];
    }
    return ["cpu", null];
  }
  return [testing.status, testing.note];
}

export function loadProfile(path: string = PROFILE_PATH): StockProfile {
  return parseToml(readFileSync(path, "utf8")) as unknown as StockProfile;
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function asTable(value: unknown, keys: string, where: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`${where}: expected a table`);
  }
  const obj = value as Record<string, unknown>;
  const allowed = new Set(keys.split(" "));
  const unknown = Object.keys(obj)
    .filter(k => !allowed.has(k))
    .sort(cmpAscii);
  if (unknown.length > 0) {
    throw new Error(`${where}: unknown fields: ${unknown.join(", ")}`);
  }
  return obj;
}

function asText(value: unknown, where: string): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new Error(`${where}: expected a nonempty string`);
  }
  return value;
}

function asArray(value: unknown, where: string): unknown[] {
  if (!Array.isArray(value)) {
    throw new Error(`${where}: expected an array`);
  }
  return value;
}

function asAddress(value: unknown, where: string, even = false): number {
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new Error(`${where}: address must be an integer`);
  }
  if (even && value % 2 !== 0) {
    throw new Error(`${where}: address must be even`);
  }
  return value;
}

function optionalExpect(
  value: unknown,
  where: string,
  expectedLen: number | null = null,
): Uint8Array | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string" || !HEX_BYTES.test(value)) {
    throw new Error(`${where}: expect must be nonempty pairs of hex digits`);
  }
  const raw = new Uint8Array(Buffer.from(value, "hex"));
  if (expectedLen !== null && raw.length !== expectedLen) {
    throw new Error(`${where}: expect must be ${expectedLen} bytes, got ${raw.length}`);
  }
  return raw;
}

function checkSpans(spans: Iterable<readonly [number, number]>, limit: number, where: string): void {
  const ordered = [...spans].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  let end = 0;
  for (const [start, length] of ordered) {
    if (length <= 0) {
      throw new Error(`${where}: empty region at ${hexAddr(start)}`);
    }
    if (start < 0 || start + length > limit) {
      throw new Error(`${where}: region at ${hexAddr(start)} is outside the image`);
    }
    if (start < end) {
      throw new Error(`${where}: overlapping regions at ${hexAddr(start)}`);
    }
    end = start + length;
  }
}

function parseFiles(
  root: string,
  values: unknown,
  extensions: readonly string[],
  where: string,
): string[] {
  const paths: string[] = [];
  for (const value of asArray(values, where)) {
    const raw = asText(value, where);
    const suffix = extname(raw);
    if (!extensions.includes(suffix)) {
      throw new Error(`${where}: expected a ${extensions.join(" or ")} file`);
    }
    const parts = raw.split(/[\\/]+/).filter(p => p.length > 0 && p !== ".");
    if (
      isAbsolute(raw) ||
      parts.length === 0 ||
      parts.includes("..") ||
      parts[0].startsWith("-") ||
      parts[0].startsWith("@")
    ) {
      throw new Error(`${where}: use relative paths within the spec directory`);
    }
    const full = resolve(root, raw);
    const normalizedPosix = posix.normalize(raw.replaceAll("\\", "/"));
    let st;
    try {
      st = lstatSync(full);
    } catch {
      // Check if an intermediate path component is a symlink before reporting missing file
      const resolvedFull = resolvePathFollowingSymlinks(full);
      if (resolvedFull !== full) {
        throw new Error(`${where}: symlink paths are not supported: ${normalizedPosix}`);
      }
      throw new Error(`${where}: missing file ${normalizedPosix}`);
    }
    if (st.isSymbolicLink() || realpathSync(full) !== full) {
      throw new Error(`${where}: symlink paths are not supported: ${normalizedPosix}`);
    }
    if (!st.isFile()) {
      throw new Error(`${where}: missing file ${normalizedPosix}`);
    }
    paths.push(normalizedPosix);
  }
  return paths;
}

function parsePlace(root: string, value: unknown, where: string, board = "main"): Place {
  const tbl = asTable(value, "address sources headers over size", where);
  const address = asAddress(tbl.address, where, true);
  if (board === "dsp" && address % 4 !== 0) {
    throw new Error(`${where}: DSP address must be 4-byte aligned`);
  }
  const over = tbl.over === undefined ? "erased" : tbl.over;
  if (over !== "erased" && over !== "stock") {
    throw new Error(`${where}: over must be "erased" or "stock"`);
  }
  const size = tbl.size === undefined ? null : tbl.size;
  if (size !== null && (typeof size !== "number" || !Number.isInteger(size) || size <= 0)) {
    throw new Error(`${where}: size must be a positive integer`);
  }
  if (board === "dsp" && size !== null && size % 4 !== 0) {
    throw new Error(`${where}: DSP place size must be a multiple of 4`);
  }
  const extensions = board === "dsp" ? [".s"] : [".s", ".c"];
  const sources = parseFiles(root, tbl.sources, extensions, `${where}.sources`);
  if (sources.length === 0) {
    throw new Error(`${where}: sources must not be empty`);
  }
  const headers = parseFiles(root, tbl.headers ?? [], [".h"], `${where}.headers`);
  if (board === "dsp" && headers.length > 0) {
    throw new Error(`${where}: DSP places do not accept C headers`);
  }
  return { address, sources, headers, over, size };
}

function parseSymbol(value: unknown, where: string): string {
  if (typeof value !== "string" || !SYMBOL.test(value)) {
    throw new Error(`${where}: expected a symbol identifier`);
  }
  return value;
}

function parseHook(value: unknown, where: string, board = "main"): Hook {
  const tbl = asTable(value, "address insn symbol expect parallel writable_args", where);
  if (board !== "dsp" && Object.hasOwn(tbl, "parallel")) {
    throw new Error(`${where}.parallel: only supported on DSP targets`);
  }
  if (board !== "dsp" && Object.hasOwn(tbl, "writable_args")) {
    throw new Error(`${where}.writable_args: only supported on DSP targets`);
  }
  const address = asAddress(tbl.address, where, true);
  if (board === "dsp" && address % 4 !== 0) {
    throw new Error(`${where}: DSP hook address must be 4-byte aligned`);
  }
  const insn = tbl.insn;
  const allowed = board === "dsp" ? ["b", "callp"] : ["jsr", "jmp"];
  if (typeof insn !== "string" || !allowed.includes(insn)) {
    throw new Error(`${where}: insn must be ${allowed.join(" or ")}`);
  }
  const expect = optionalExpect(tbl.expect, `${where}.expect`, HOOK_SIZE);
  let parallel: boolean | null = null;
  if (tbl.parallel !== undefined) {
    if (typeof tbl.parallel !== "boolean") {
      throw new Error(`${where}.parallel: expected a boolean`);
    }
    parallel = tbl.parallel;
    if (expect !== null && Boolean(expect[0] & 1) !== parallel) {
      throw new Error(
        `${where}: parallel=${parallel} conflicts with expect word parallel bit (${Boolean(expect[0] & 1)})`,
      );
    }
  }
  const writableArgs: string[] = [];
  if (tbl.writable_args !== undefined) {
    if (!Array.isArray(tbl.writable_args) || tbl.writable_args.length === 0) {
      throw new Error(
        `${where}.writable_args: expected a non-empty list of DSP argument registers`,
      );
    }
    const seenRegs = new Set<string>();
    for (const reg of tbl.writable_args) {
      if (typeof reg !== "string" || !WRITABLE_ARG_SET.has(reg)) {
        throw new Error(
          `${where}.writable_args: expected one of ${DSP_WRITABLE_ARG_REGS.join(", ")}, got ${JSON.stringify(reg)}`,
        );
      }
      if (seenRegs.has(reg)) {
        throw new Error(`${where}.writable_args: duplicate register ${JSON.stringify(reg)}`);
      }
      seenRegs.add(reg);
      writableArgs.push(reg);
    }
  }
  return {
    address,
    insn,
    symbol: parseSymbol(tbl.symbol, where),
    expect,
    parallel,
    writableArgs,
  };
}

function parsePtr(value: unknown, where: string): Ptr {
  const tbl = asTable(value, "address symbol over expect", where);
  const address = asAddress(tbl.address, where, true);
  const over = tbl.over === undefined ? "stock" : tbl.over;
  if (over !== "erased" && over !== "stock") {
    throw new Error(`${where}: over must be "erased" or "stock"`);
  }
  const expect = optionalExpect(tbl.expect, `${where}.expect`, PTR_SIZE);
  if (over === "erased" && expect !== null && !bytesEqual(expect, new Uint8Array(PTR_SIZE).fill(0xff))) {
    throw new Error(`${where}: over = "erased" conflicts with non-ff expect`);
  }
  return { address, symbol: parseSymbol(tbl.symbol, where), over, expect };
}

export function parsePatchIds(value: unknown, where: string): string[] {
  if (value === undefined || value === null) return [];
  const seen = new Set<string>();
  const items: string[] = [];
  for (const entry of asArray(value, where)) {
    if (typeof entry !== "string" || !PATCH_ID.test(entry)) {
      throw new Error(
        `${where}: expected lowercase patch id (e.g. key-bus), got ${JSON.stringify(entry)}`,
      );
    }
    if (seen.has(entry)) {
      throw new Error(`${where}: duplicate patch id ${JSON.stringify(entry)}`);
    }
    seen.add(entry);
    items.push(entry);
  }
  return items;
}

function parseEdit(value: unknown, where: string, board = "main"): Region {
  const tbl = asTable(value, "address hex expect", where);
  const address = asAddress(tbl.address, where);
  const raw = tbl.hex;
  if (typeof raw !== "string" || !HEX_BYTES.test(raw)) {
    throw new Error(`${where}: hex must be nonempty pairs of hex digits`);
  }
  const data = new Uint8Array(Buffer.from(raw, "hex"));
  if (board === "dsp") {
    if (address % 4 !== 0) {
      throw new Error(`${where}: DSP bytes address must be 4-byte aligned`);
    }
    if (data.length % 4 !== 0) {
      throw new Error(`${where}: DSP bytes length must be a multiple of 4`);
    }
  }
  const expect = optionalExpect(tbl.expect, `${where}.expect`, data.length);
  return { address, data, erased: false, expect };
}

function parseClaims(value: unknown, where: string): SpanClaim[] {
  const claims: SpanClaim[] = [];
  for (const [i, entry] of asArray(value, where).entries()) {
    const itemWhere = `${where}[${i}]`;
    const tbl = asTable(entry, "start end note", itemWhere);
    const start = asAddress(tbl.start, `${itemWhere}.start`);
    const end = asAddress(tbl.end, `${itemWhere}.end`);
    if (end <= start) {
      throw new Error(`${itemWhere}: end must be greater than start`);
    }
    const note = tbl.note === undefined ? "" : tbl.note;
    if (typeof note !== "string") {
      throw new Error(`${itemWhere}.note: expected a string`);
    }
    claims.push({ start, end, note });
  }
  return claims;
}

function parseFramAccessClaims(value: unknown, where: string): FramAccessClaim[] {
  const claims: FramAccessClaim[] = [];
  for (const [i, entry] of asArray(value, where).entries()) {
    const itemWhere = `${where}[${i}]`;
    const tbl = asTable(entry, "start end access note", itemWhere);
    const start = asAddress(tbl.start, `${itemWhere}.start`);
    const end = asAddress(tbl.end, `${itemWhere}.end`);
    if (end <= start) {
      throw new Error(`${itemWhere}: end must be greater than start`);
    }
    if (end > FRAM_LIMIT) {
      throw new Error(
        `${itemWhere}: [${hexAddr(start)}, ${hexAddr(end)}) exceeds 32 KiB FRAM limit (${hexAddr(FRAM_LIMIT)})`,
      );
    }
    const access = asText(tbl.access, `${itemWhere}.access`);
    if (!FRAM_ACCESS_SET.has(access)) {
      throw new Error(
        `${itemWhere}.access: expected one of ${FRAM_ACCESS_MODES.join(", ")}, got ${JSON.stringify(access)}`,
      );
    }
    const note = asText(tbl.note, `${itemWhere}.note`);
    claims.push({ start, end, access: access as "read" | "write" | "rw", note });
  }
  return claims;
}

export function parseAllocations(value: unknown): Allocations {
  if (value === undefined || value === null) return emptyAllocations();
  const tbl = asTable(
    value,
    "main_ram fram fram_access main_slots panel_slots dsp_l2_cave dsp_l2_ram",
    "allocations",
  );
  return {
    main_ram: parseClaims(tbl.main_ram ?? [], "allocations.main_ram"),
    fram: parseClaims(tbl.fram ?? [], "allocations.fram"),
    fram_access: parseFramAccessClaims(tbl.fram_access ?? [], "allocations.fram_access"),
    main_slots: parseClaims(tbl.main_slots ?? [], "allocations.main_slots"),
    panel_slots: parseClaims(tbl.panel_slots ?? [], "allocations.panel_slots"),
    dsp_l2_cave: parseClaims(tbl.dsp_l2_cave ?? [], "allocations.dsp_l2_cave"),
    dsp_l2_ram: parseClaims(tbl.dsp_l2_ram ?? [], "allocations.dsp_l2_ram"),
  };
}

function parseAction(entry: unknown): Action {
  const tbl = asTable(entry, "type id label assignable code callback", "actions");
  const kind = tbl.type;
  if (kind !== "page" && kind !== "tool") {
    throw new Error("actions: expected page or tool");
  }
  const key = asText(tbl.id, "actions.id");
  const label = asText(tbl.label, "actions.label");
  if (!/^[A-Z][A-Z0-9]{0,17}$/.test(key) || !/^[A-Z0-9]{1,5}$/.test(label)) {
    throw new Error("actions: invalid v1 ID or LCD label");
  }
  if (typeof tbl.assignable !== "boolean") {
    throw new Error("actions.assignable: explicit boolean required");
  }
  const code = tbl.code;
  if (typeof code !== "number" || !Number.isInteger(code) || code < 0xa0 || code >= 0xff) {
    throw new Error("actions.code: expected stable byte 0xa0..0xfe");
  }
  const callback = tbl.callback === undefined ? null : tbl.callback;
  let resolvedCallback: string | null = null;
  if (kind === "tool") {
    resolvedCallback = parseSymbol(callback, "actions.callback");
  } else if (callback !== null) {
    throw new Error("actions: page cannot have a callback");
  }
  return { type: kind, id: key, label, assignable: tbl.assignable, code, callback: resolvedCallback };
}

export function validateActions(actions: Iterable<Action>): void {
  const ids = new Set<string>();
  const codes = new Set<number>();
  for (const action of actions) {
    const idKey = `${action.type}:${action.id}`;
    if (ids.has(idKey) || codes.has(action.code)) {
      throw new Error(
        `duplicate MODS action ID or code: ${action.type}:${action.id} (${hexAddr(action.code)})`,
      );
    }
    ids.add(idKey);
    codes.add(action.code);
  }
}

function u8Field(value: unknown, where: string): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < 0 || value > 255) {
    throw new Error(`${where}: expected integer 0..255`);
  }
  return value;
}

function parseMenuOption(entry: unknown, where: string): MenuOption {
  const tbl = asTable(entry, "value label description", where);
  const val = u8Field(tbl.value, `${where}.value`);
  const label = asText(tbl.label, `${where}.label`);
  if (label.length > 10 || !PRINTABLE_ASCII.test(label)) {
    throw new Error(`${where}.label: expected 1..10 printable ASCII chars`);
  }
  let desc = tbl.description === undefined ? "" : tbl.description;
  if (desc !== "") {
    desc = asText(desc, `${where}.description`);
  }
  return { value: val, label, description: desc as string };
}

export function parseMenuItem(entry: unknown, where: string): MenuItem {
  const tbl = asTable(
    entry,
    "menu descriptor title kind default min max step unit read_only vfo_refresh subscreen summary options",
    where,
  );
  const menu = asText(tbl.menu, `${where}.menu`);
  if (!MENU_NUMBER.test(menu)) {
    throw new Error(`${where}.menu: expected '19-01'..'19-96', got ${JSON.stringify(menu)}`);
  }
  const descriptor = parseSymbol(tbl.descriptor, `${where}.descriptor`);
  const title = asText(tbl.title, `${where}.title`);
  if (title.length > 15 || !PRINTABLE_ASCII.test(title)) {
    throw new Error(`${where}.title: expected 1..15 printable ASCII chars`);
  }
  const kind = tbl.kind;
  if (typeof kind !== "string" || !MENU_BUS_KIND_SET.has(kind)) {
    throw new Error(
      `${where}.kind: expected one of ${MENU_BUS_KINDS.join(", ")}, got ${JSON.stringify(kind)}`,
    );
  }
  const summary = asText(tbl.summary, `${where}.summary`);
  const defaultVal = u8Field(tbl.default, `${where}.default`);
  const readOnly = tbl.read_only === undefined ? false : tbl.read_only;
  if (typeof readOnly !== "boolean") {
    throw new Error(`${where}.read_only: expected boolean`);
  }
  const vfoRefresh = tbl.vfo_refresh === undefined ? false : tbl.vfo_refresh;
  if (typeof vfoRefresh !== "boolean") {
    throw new Error(`${where}.vfo_refresh: expected boolean`);
  }
  const subscreen = tbl.subscreen === undefined ? false : tbl.subscreen;
  if (typeof subscreen !== "boolean") {
    throw new Error(`${where}.subscreen: expected boolean`);
  }
  const unit = tbl.unit === undefined ? null : asText(tbl.unit, `${where}.unit`);
  const rawOpts = asArray(tbl.options ?? [], `${where}.options`);
  const options = rawOpts.map((opt, i) => parseMenuOption(opt, `${where}.options[${i}]`));

  let lo: number;
  let hi: number;
  let step: number;

  if (kind === "bool") {
    lo = u8Field(tbl.min ?? 0, `${where}.min`);
    hi = u8Field(tbl.max ?? 1, `${where}.max`);
    step = u8Field(tbl.step ?? 1, `${where}.step`);
    if (lo !== 0 || hi !== 1 || step !== 1) {
      throw new Error(`${where}: bool items must have min=0, max=1, step=1`);
    }
    if (defaultVal !== 0 && defaultVal !== 1) {
      throw new Error(`${where}.default: bool default must be 0 or 1`);
    }
    if (options.length > 0) {
      if (
        options.length !== 2 ||
        options[0].value !== 0 ||
        options[1].value !== 1 ||
        options[0].label !== "OFF" ||
        options[1].label !== "ON"
      ) {
        throw new Error(
          `${where}.options: bool options must be values [0, 1] with labels ['OFF', 'ON']`,
        );
      }
    }
  } else if (kind === "enum") {
    if (options.length < 2) {
      throw new Error(`${where}.options: enum items require at least 2 options`);
    }
    if (!options.every((o, i) => o.value === i)) {
      throw new Error(
        `${where}.options: enum option values must be contiguous 0..${options.length - 1}`,
      );
    }
    lo = u8Field(tbl.min ?? 0, `${where}.min`);
    hi = u8Field(tbl.max ?? options.length - 1, `${where}.max`);
    step = u8Field(tbl.step ?? 1, `${where}.step`);
    if (lo !== 0 || hi !== options.length - 1 || step !== 1) {
      throw new Error(
        `${where}: enum items must have min=0, max=${options.length - 1}, step=1`,
      );
    }
    if (defaultVal < lo || defaultVal > hi) {
      throw new Error(`${where}.default: ${defaultVal} outside [${lo}, ${hi}]`);
    }
  } else {
    if (!Object.hasOwn(tbl, "min") || !Object.hasOwn(tbl, "max")) {
      throw new Error(`${where}: ${kind} items require explicit min and max`);
    }
    lo = u8Field(tbl.min, `${where}.min`);
    hi = u8Field(tbl.max, `${where}.max`);
    step = u8Field(tbl.step ?? 1, `${where}.step`);
    if (step < 1) {
      throw new Error(`${where}.step: must be >= 1`);
    }
    if (defaultVal < lo || defaultVal > hi) {
      throw new Error(`${where}.default: ${defaultVal} outside [${lo}, ${hi}]`);
    }
    if (kind === "int" && options.length > 0) {
      throw new Error(`${where}.options: int items cannot declare options`);
    }
    if (kind === "callback" && options.length > 0) {
      const seen = new Set<number>();
      for (const opt of options) {
        if (opt.value < lo || opt.value > hi) {
          throw new Error(`${where}.options: value ${opt.value} outside [${lo}, ${hi}]`);
        }
        if (seen.has(opt.value)) {
          throw new Error(`${where}.options: duplicate option value ${opt.value}`);
        }
        seen.add(opt.value);
      }
    }
  }

  return {
    menu,
    descriptor,
    title,
    kind: kind as MenuItem["kind"],
    default: defaultVal,
    min: lo,
    max: hi,
    step,
    summary,
    options,
    unit,
    readOnly,
    vfoRefresh,
    subscreen,
  };
}

export function validateMenuItems(items: Iterable<MenuItem>): void {
  const seen = new Set<string>();
  for (const item of items) {
    if (seen.has(item.menu)) {
      throw new Error(`duplicate Menu Bus item number: ${item.menu}`);
    }
    seen.add(item.menu);
  }
}

function parseStockMenuOption(entry: unknown, where: string): StockMenuOption {
  const tbl = asTable(entry, "value label description", where);
  let value: number | string | null = null;
  if (tbl.value !== undefined) {
    if (typeof tbl.value === "number") {
      if (!Number.isInteger(tbl.value) || tbl.value < 0) {
        throw new Error(`${where}.value: expected non-negative integer or string`);
      }
      value = tbl.value;
    } else if (typeof tbl.value === "string") {
      const text = asText(tbl.value, `${where}.value`);
      if (!PRINTABLE_ASCII.test(text)) {
        throw new Error(`${where}.value: expected printable ASCII`);
      }
      value = text;
    } else {
      throw new Error(`${where}.value: expected non-negative integer or string`);
    }
  }
  const label = asText(tbl.label, `${where}.label`);
  if (!PRINTABLE_ASCII.test(label)) {
    throw new Error(`${where}.label: expected printable ASCII`);
  }
  let desc = tbl.description === undefined ? "" : tbl.description;
  if (desc !== "") {
    desc = asText(desc, `${where}.description`);
  }
  return { value, label, description: desc as string };
}

export function parseStockMenuItem(entry: unknown, where: string): StockMenuItem {
  const tbl = asTable(entry, "menu title cat kind default range summary options", where);
  const menu = asText(tbl.menu, `${where}.menu`);
  const match = STOCK_MENU_NUMBER.exec(menu);
  if (!match) {
    throw new Error(
      `${where}.menu: expected stock menu '01-01'..'18-03', got ${JSON.stringify(menu)}`,
    );
  }
  const [, group, itemStr] = match;
  if (group === "19") {
    throw new Error(
      `${where}.menu: Group 19 Menu Bus items belong in [[menu_items]], not [[stock_menu_items]]`,
    );
  }
  const maxItem = STOCK_MENU_GROUP_COUNTS.get(group);
  const itemNum = Number.parseInt(itemStr, 10);
  if (maxItem === undefined || itemNum < 1 || itemNum > maxItem) {
    throw new Error(
      `${where}.menu: ${JSON.stringify(menu)} is not a valid stock FT-891 menu ('01-01'..'18-03')`,
    );
  }

  const title = asText(tbl.title, `${where}.title`);
  if (!PRINTABLE_ASCII.test(title)) {
    throw new Error(`${where}.title: expected printable ASCII`);
  }

  let cat: string | null;
  if (tbl.cat === undefined) {
    cat = `EX${group}${itemStr}`;
  } else if (tbl.cat === "") {
    cat = null;
  } else {
    const catText = asText(tbl.cat, `${where}.cat`);
    if (!PRINTABLE_ASCII.test(catText)) {
      throw new Error(`${where}.cat: expected printable ASCII`);
    }
    cat = catText;
  }

  const kind = tbl.kind;
  if (typeof kind !== "string" || !STOCK_MENU_KIND_SET.has(kind)) {
    throw new Error(
      `${where}.kind: expected one of ${STOCK_MENU_KINDS.join(", ")}, got ${JSON.stringify(kind)}`,
    );
  }

  let defaultVal: string | null = null;
  if (tbl.default !== undefined) {
    const defText = asText(tbl.default, `${where}.default`);
    if (!PRINTABLE_ASCII.test(defText)) {
      throw new Error(`${where}.default: expected printable ASCII`);
    }
    defaultVal = defText;
  }

  let range: string | null = null;
  if (tbl.range !== undefined) {
    const rangeText = asText(tbl.range, `${where}.range`);
    if (!PRINTABLE_ASCII.test(rangeText)) {
      throw new Error(`${where}.range: expected printable ASCII`);
    }
    range = rangeText;
  }

  const summary = asText(tbl.summary, `${where}.summary`);
  const rawOpts = asArray(tbl.options ?? [], `${where}.options`);
  const options = rawOpts.map((opt, i) => parseStockMenuOption(opt, `${where}.options[${i}]`));

  if (kind === "enum" && options.length < 2) {
    throw new Error(`${where}.options: enum stock_menu_items require at least 2 options`);
  }
  if (kind === "bool" && options.length > 0 && options.length !== 2) {
    throw new Error(`${where}.options: bool stock_menu_items must declare 0 or 2 options`);
  }
  if (kind === "int" && range === null && options.length === 0) {
    throw new Error(`${where}: int stock_menu_items require range or options`);
  }

  return {
    menu,
    title,
    cat,
    kind: kind as StockMenuItem["kind"],
    default: defaultVal,
    range,
    summary,
    options,
  };
}

export function validateStockMenuItems(items: Iterable<StockMenuItem>): void {
  const seen = new Set<string>();
  for (const item of items) {
    if (seen.has(item.menu)) {
      throw new Error(`duplicate stock_menu_items entry for menu: ${item.menu}`);
    }
    seen.add(item.menu);
  }
}

function parseDspVersionList(value: unknown, where: string): string[] {
  const entries = asArray(value, where);
  if (entries.length === 0) {
    throw new Error(`${where}: expected a nonempty array of DSP version strings`);
  }
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of entries) {
    const ver = asText(item, where).trim();
    if (seen.has(ver)) {
      throw new Error(`${where}: duplicate DSP version ${JSON.stringify(ver)}`);
    }
    seen.add(ver);
    out.push(ver);
  }
  return out;
}

function parseTarget(
  root: string,
  board: string,
  value: unknown,
  profile: StockProfile,
  actions: readonly Action[],
): Target {
  const where = `target.${board}`;
  if (board !== "main" && board !== "panel" && board !== "dsp") {
    throw new Error(`${where}: unsupported target; use main, panel, or dsp`);
  }
  const tbl =
    board === "dsp"
      ? asTable(
          value,
          "release hardware_codec compatible_dsp_versions incompatible_dsp_versions allow_dvs_nor_reads place hook bytes trim symbols",
          where,
        )
      : asTable(value, "release place hook ptr bytes symbols", where);

  const release = asText(tbl.release, `${where}.release`);
  const component = profile.component.find(
    c => c.board === board.toUpperCase() && c.version === release,
  );
  if (!component) {
    throw new Error(`${where}: unknown release ${JSON.stringify(release)}`);
  }

  let hardwareGuard: HardwareGuard | null = null;
  let allowDvsNorReads = false;
  if (board === "dsp") {
    const codec = asText(tbl.hardware_codec, `${where}.hardware_codec`);
    const compatible = parseDspVersionList(
      tbl.compatible_dsp_versions,
      `${where}.compatible_dsp_versions`,
    );
    const incompatible = parseDspVersionList(
      tbl.incompatible_dsp_versions,
      `${where}.incompatible_dsp_versions`,
    );
    if (!compatible.includes(release)) {
      throw new Error(
        `${where}.compatible_dsp_versions: must include release ${JSON.stringify(release)}`,
      );
    }
    const overlap = compatible.filter(v => incompatible.includes(v)).sort(cmpAscii);
    if (overlap.length > 0) {
      throw new Error(
        `${where}: DSP versions cannot be both compatible and incompatible: ${overlap.join(", ")}`,
      );
    }
    hardwareGuard = {
      codec,
      compatibleVersions: compatible,
      incompatibleVersions: incompatible,
    };
    const allowRaw = tbl.allow_dvs_nor_reads ?? false;
    if (typeof allowRaw !== "boolean") {
      throw new Error(`${where}.allow_dvs_nor_reads: expected a boolean`);
    }
    allowDvsNorReads = allowRaw;
  }

  const entries = (key: string) => asArray(tbl[key] ?? [], `${where}.${key}`);
  const places = entries("place").map((v, i) => parsePlace(root, v, `${where}.place[${i}]`, board));
  const hooks = entries("hook").map((v, i) => parseHook(v, `${where}.hook[${i}]`, board));
  const ptrs =
    board === "dsp" ? [] : entries("ptr").map((v, i) => parsePtr(v, `${where}.ptr[${i}]`));
  const edits = entries("bytes").map((v, i) => parseEdit(v, `${where}.bytes[${i}]`, board));
  const trims: DspTrimSpec[] =
    board === "dsp"
      ? entries("trim").map((v, i) => {
          const tw = `${where}.trim[${i}]`;
          const t = asTable(v, "address size note", tw);
          const address = asAddress(t.address, `${tw}.address`);
          const size = asAddress(t.size, `${tw}.size`);
          const note = t.note !== undefined ? asText(t.note, `${tw}.note`) : undefined;
          if (size <= 0 || address % 4 !== 0 || size % 4 !== 0) {
            throw new Error(`${tw}: address and size must be positive 4-byte aligned integers`);
          }
          if (address < DSP_L2_RESERVED_LOW_END || address + size > L2_RAM_END) {
            throw new Error(`${tw}: span lies outside writable DSP L2 RAM`);
          }
          return note !== undefined ? { address, size, note } : { address, size };
        })
      : [];
  if (board === "main") {
    for (const a of actions) {
      edits.push(actionDescriptor(a, ptrs));
    }
  }
  if (places.length === 0 && hooks.length === 0 && ptrs.length === 0 && edits.length === 0) {
    throw new Error(`${where}: no regions`);
  }

  const rawSymbols = tbl.symbols ?? {};
  if (!rawSymbols || typeof rawSymbols !== "object" || Array.isArray(rawSymbols)) {
    throw new Error(`${where}.symbols: expected a table`);
  }
  const symbols: Record<string, number> = {};
  const addrMax = board === "dsp" ? 0xffffffff : 0xffffff;
  const addrBits = board === "dsp" ? "32-bit" : "24-bit";
  for (const [name, address] of Object.entries(rawSymbols as Record<string, unknown>)) {
    parseSymbol(name, `${where}.symbols`);
    const parsedAddr = asAddress(address, `${where}.symbols.${name}`);
    if (parsedAddr < 0 || parsedAddr > addrMax) {
      throw new Error(`${where}.symbols.${name}: expected a ${addrBits} address`);
    }
    symbols[name] = parsedAddr;
  }
  for (const hook of hooks) {
    if (places.length === 0 || Object.hasOwn(symbols, hook.symbol)) {
      throw new Error(`${where}.hook: ${hook.symbol} must be a placed symbol`);
    }
  }
  for (const ptr of ptrs) {
    if (places.length === 0 || Object.hasOwn(symbols, ptr.symbol)) {
      throw new Error(`${where}.ptr: ${ptr.symbol} must be a placed symbol`);
    }
  }

  if (board === "dsp") {
    const baseAddr = component.image_base!;
    const limit = component.decoded_bytes!;
    checkSpans(
      [
        ...places.map((p): [number, number] => [p.address - baseAddr, p.size ?? 4]),
        ...hooks.map((h): [number, number] => [h.address - baseAddr, HOOK_SIZE]),
        ...edits.map((e): [number, number] => [e.address - baseAddr, e.data.length]),
      ],
      limit,
      where,
    );
    return {
      baseName: component.name,
      baseSize: component.bytes,
      baseSha256: component.sha256,
      places,
      hooks,
      ptrs: [],
      edits,
      trims,
      symbols,
      release,
      imageFormat: "dat-l2",
      hardwareGuard,
      allowDvsNorReads,
    };
  }

  const limit = component.decoded_bytes!;
  checkSpans(
    [
      ...places.map((p): [number, number] => [p.address, p.size ?? 1]),
      ...hooks.map((h): [number, number] => [h.address, HOOK_SIZE]),
      ...ptrs.map((p): [number, number] => [p.address, PTR_SIZE]),
      ...edits.map((e): [number, number] => [e.address, e.data.length]),
    ],
    limit,
    where,
  );
  const baseName = basename(component.name, extname(component.name)) + ".bin";
  return {
    baseName,
    baseSize: limit,
    baseSha256: component.decoded_sha256!,
    places,
    hooks,
    ptrs,
    edits,
    symbols,
    release,
    imageFormat: "flat",
    hardwareGuard: null,
    allowDvsNorReads: false,
  };
}

function parseTesting(value: unknown): Testing | null {
  if (value === undefined || value === null) return null;
  const tbl = asTable(value, "status tested_version note", "testing");
  const status = asText(tbl.status, "testing.status");
  if (!TESTING_STATUS_SET.has(status)) {
    throw new Error(
      `testing.status: expected one of ${TESTING_STATUSES.join(", ")}, got ${JSON.stringify(status)}`,
    );
  }
  let testedVersion: string | null = null;
  if (tbl.tested_version !== undefined) {
    testedVersion = asText(tbl.tested_version, "testing.tested_version");
    if (!/^\d+\.\d+$/.test(testedVersion)) {
      throw new Error(
        `testing.tested_version: expected MAJOR.MINOR (e.g. '1.0'), got ${JSON.stringify(testedVersion)}`,
      );
    }
  }
  if (status === "bench" && testedVersion === null) {
    throw new Error("testing.tested_version: required when status is 'bench'");
  }
  const note = tbl.note === undefined ? null : asText(tbl.note, "testing.note");
  return {
    status: status as Testing["status"],
    testedVersion,
    note,
  };
}

function parseLifecycle(value: Record<string, unknown>): Lifecycle | null {
  if (!Object.hasOwn(value, "lifecycle")) return null;
  const tbl = asTable(value.lifecycle, "abi slot", "lifecycle");
  return {
    abi: asAddress(tbl.abi, "lifecycle.abi"),
    slot: asAddress(tbl.slot, "lifecycle.slot"),
  };
}

function parseWorkspace(value: Record<string, unknown>): Workspace | null {
  if (!Object.hasOwn(value, "workspace")) return null;
  const tbl = asTable(value.workspace, "abi owner_id size", "workspace");
  return {
    abi: asAddress(tbl.abi, "workspace.abi"),
    owner_id: asAddress(tbl.owner_id, "workspace.owner_id"),
    size: asAddress(tbl.size, "workspace.size"),
  };
}

export function readSpec(
  specPath: string,
  options?: { readonly profile?: StockProfile },
): Spec {
  const resolvedPath = realpathSync(specPath);
  const value = parseToml(readFileSync(resolvedPath, "utf8"));
  asTable(
    value,
    "name version note target allocations requires conflicts aliases testing lifecycle workspace bus_abi actions menu_items stock_menu_items",
    "spec",
  );
  const targetsRaw = value.target;
  if (
    !targetsRaw ||
    typeof targetsRaw !== "object" ||
    Array.isArray(targetsRaw) ||
    Object.keys(targetsRaw).length === 0
  ) {
    throw new Error("spec: expected at least one target table");
  }
  const requires = parsePatchIds(value.requires, "spec.requires");
  const conflicts = parsePatchIds(value.conflicts, "spec.conflicts");
  const root = dirname(resolvedPath);
  const slug = basename(root);
  const aliases = parsePatchIds(value.aliases, "spec.aliases");
  if (aliases.includes(slug)) {
    throw new Error("spec.aliases: cannot alias itself");
  }
  if (requires.includes(slug)) {
    throw new Error(`spec.requires: patch ${JSON.stringify(slug)} cannot require itself`);
  }
  if (conflicts.includes(slug)) {
    throw new Error(`spec.conflicts: patch ${JSON.stringify(slug)} cannot conflict with itself`);
  }
  const reqSet = new Set(requires);
  const overlap = conflicts.filter(c => reqSet.has(c)).sort(cmpAscii);
  if (overlap.length > 0) {
    throw new Error(
      `spec: patches cannot be in both requires and conflicts: ${overlap.join(", ")}`,
    );
  }

  const actions = asArray(value.actions ?? [], "actions").map(parseAction);
  validateActions(actions);
  const targetsRecord = targetsRaw as Record<string, unknown>;
  if (actions.length > 0 && !Object.hasOwn(targetsRecord, "main")) {
    throw new Error("actions: require MAIN");
  }
  if (actions.some(a => a.type === "page") && slug !== "function-pages") {
    throw new Error("actions: only function-pages owns the MODS page");
  }

  const menuItems = asArray(value.menu_items ?? [], "menu_items").map((m, i) =>
    parseMenuItem(m, `menu_items[${i}]`),
  );
  validateMenuItems(menuItems);
  if (menuItems.length > 0 && !Object.hasOwn(targetsRecord, "main")) {
    throw new Error("menu_items: require MAIN");
  }

  const stockMenuItems = asArray(value.stock_menu_items ?? [], "stock_menu_items").map((m, i) =>
    parseStockMenuItem(m, `stock_menu_items[${i}]`),
  );
  validateStockMenuItems(stockMenuItems);
  if (stockMenuItems.length > 0 && !Object.hasOwn(targetsRecord, "main")) {
    throw new Error("stock_menu_items: require MAIN");
  }

  const profile = options?.profile ?? loadProfile();
  const targets: Record<string, Target> = {};
  for (const [board, rawTarget] of Object.entries(targetsRecord)) {
    targets[board] = parseTarget(root, board, rawTarget, profile, actions);
  }

  return {
    root,
    name: asText(value.name, "name"),
    version: asText(value.version, "version"),
    note: asText(value.note, "note"),
    targets,
    allocations: parseAllocations(value.allocations),
    requires,
    conflicts,
    testing: parseTesting(value.testing),
    lifecycle: parseLifecycle(value),
    workspace: parseWorkspace(value),
    busAbi: Object.hasOwn(value, "bus_abi") ? asAddress(value.bus_abi, "bus_abi") : null,
    actions,
    aliases,
    menuItems,
    stockMenuItems,
  };
}

function findExecutableOnPath(name: string): string | null {
  const pathEnv = process.env.PATH ?? "";
  for (const dir of pathEnv.split(delimiter)) {
    if (!dir) continue;
    const candidate = join(dir, name);
    try {
      const st = statSync(candidate);
      if (st.isFile() && (st.mode & 0o111) !== 0) {
        return realpathSync(candidate);
      }
    } catch {
      // ignore missing/unreadable entries
    }
  }
  return null;
}

export function binutilsDir(): string {
  const envDir = process.env.H8_BINUTILS_DIR;
  if (envDir) return envDir;
  const found = findExecutableOnPath("h8300-elf-as");
  if (found) {
    const dir = dirname(found);
    // Ignore shims (e.g. mise shims symlinked to the `mise` binary itself).
    if (existsSync(join(dir, "h8300-elf-as"))) {
      return dir;
    }
  }
  const miseDir = execFileSync("mise", ["where", "http:h8300-elf@2.47"], {
    encoding: "utf8",
  }).trim();
  return join(miseDir, "bin");
}

/** Create an in-memory POSIX USTAR tar archive of files relative to `root`. */
function createUstarTar(root: string, relPaths: readonly string[]): Buffer {
  const blocks: Buffer[] = [];
  for (const relPath of relPaths) {
    const data = readFileSync(join(root, relPath));
    const header = Buffer.alloc(512, 0);
    const nameBytes = Buffer.from(relPath, "utf8");
    if (nameBytes.length > 100) {
      throw new Error(`tar entry path exceeds 100 bytes: ${relPath}`);
    }
    nameBytes.copy(header, 0);
    header.write("0000644\0", 100, "ascii");
    header.write("0000000\0", 108, "ascii");
    header.write("0000000\0", 116, "ascii");
    header.write(`${data.length.toString(8).padStart(11, "0")}\0`, 124, "ascii");
    header.write("00000000000\0", 136, "ascii");
    header.fill(0x20, 148, 156); // checksum placeholder spaces
    header[156] = 0x30; // '0' regular file
    header.write("ustar\0", 257, "ascii");
    header.write("00", 263, "ascii");
    let sum = 0;
    for (let i = 0; i < 512; i++) sum += header[i];
    header.write(`${sum.toString(8).padStart(6, "0")}\0 `, 148, "ascii");
    blocks.push(header);
    if (data.length > 0) {
      blocks.push(data);
      const rem = data.length % 512;
      if (rem !== 0) {
        blocks.push(Buffer.alloc(512 - rem, 0));
      }
    }
  }
  blocks.push(Buffer.alloc(1024, 0)); // two zero end-of-archive blocks
  return Buffer.concat(blocks);
}

function runChecked(
  cmd: string,
  args: readonly string[],
  options: { cwd?: string; input?: Buffer } = {},
): Buffer {
  const res = spawnSync(cmd, args, {
    cwd: options.cwd,
    input: options.input,
    stdio: [options.input !== undefined ? "pipe" : "inherit", "pipe", "pipe"],
  });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    const stderr = res.stderr ? res.stderr.toString("utf8").trim() : "";
    throw new Error(
      `${cmd} ${args.join(" ")} exited with status ${res.status}${stderr ? `: ${stderr}` : ""}`,
    );
  }
  return res.stdout ?? Buffer.alloc(0);
}

export function compileC(
  source: string,
  obj: string,
  bindir: string,
  dockerImage: string | null,
  options: { readonly root: string; readonly headers?: readonly string[] },
): void {
  const assembler = obj.replace(/\.[^.]+$/, "") + ".s";
  const gccCmd = ["h8300-linux-gnu-gcc", ...GCC_FLAGS, "-I.", "-S", source, "-o", "-"];
  let asmBytes: Buffer;
  if (dockerImage) {
    const bundle = createUstarTar(options.root, [source, ...(options.headers ?? [])]);
    asmBytes = runChecked(
      "docker",
      [
        "run",
        "--pull=never",
        "--rm",
        "-i",
        "--network",
        "none",
        "--read-only",
        "--tmpfs",
        "/tmp",
        dockerImage,
        "sh",
        "-ec",
        'cd /tmp; tar xf -; exec "$@"',
        "sh",
        ...gccCmd,
      ],
      { cwd: options.root, input: bundle },
    );
  } else {
    asmBytes = runChecked(gccCmd[0], gccCmd.slice(1), { cwd: options.root });
  }
  writeFileSync(assembler, asmBytes);
  runChecked(join(bindir, "h8300-elf-as"), ["-o", obj, assembler]);
}

export function linkerScript(
  target: Target,
  placeObjects: readonly (readonly string[])[],
  hookObjects: readonly string[],
  ptrObjects: readonly string[] = [],
): string {
  if (target.places.length !== placeObjects.length) {
    throw new Error("placeObjects length mismatch");
  }
  if (target.hooks.length !== hookObjects.length) {
    throw new Error("hookObjects length mismatch");
  }
  if (target.ptrs.length !== ptrObjects.length) {
    throw new Error("ptrObjects length mismatch");
  }

  const sections: Array<[number, string, string[]]> = [];
  for (let i = 0; i < target.places.length; i++) {
    const place = target.places[i];
    const objects = placeObjects[i];
    const textInputs = objects.map(obj => `${obj}(.text .text.*)`);
    const rodataInputs = objects.map(obj => `${obj}(.rodata .rodata.*)`);
    sections.push([
      place.address,
      `.place${i}`,
      [...textInputs, `__place${i}_text_end = .;`, ...rodataInputs],
    ]);
  }
  for (let i = 0; i < target.hooks.length; i++) {
    sections.push([target.hooks[i].address, `.hook${i}`, [`${hookObjects[i]}(.text)`]]);
  }
  for (let i = 0; i < target.ptrs.length; i++) {
    sections.push([target.ptrs[i].address, `.ptr${i}`, [`${ptrObjects[i]}(.text)`]]);
  }

  sections.sort((a, b) => a[0] - b[0] || cmpAscii(a[1], b[1]));

  const lines = ['OUTPUT_FORMAT("elf32-h8300")', "OUTPUT_ARCH(h8300sx)"];
  for (const [name, address] of Object.entries(target.symbols)) {
    lines.push(`"${name}" = ${hexAddr(address)};`);
  }
  lines.push("SECTIONS {");
  for (const [address, section, inputs] of sections) {
    lines.push(`  ${section} ${hexAddr(address)} : { ${inputs.join(" ")} }`);
  }
  lines.push(
    "  /DISCARD/ : { *(.comment .note.GNU-stack) }",
    "  .unsupported (NOLOAD) : { *(COMMON) *(*) }",
    '  ASSERT(SIZEOF(.unsupported) == 0, "patch cannot contain .data, .bss, common or other unsupported sections")',
    "}",
  );
  return lines.join("\n") + "\n";
}

export function checkRomSections(source: string, listing: string): void {
  const rowRe =
    /^[ \t]*\d+[ \t]+(.+?)[ \t]+([0-9a-fA-F]+)(?:[ \t]+[0-9a-fA-F]+){3}[ \t]+2\*\*\d+[ \t]*(.*)$/gm;
  const rows: Array<[string, string, string]> = [];
  for (const match of listing.matchAll(rowRe)) {
    rows.push([match[1], match[2], match[3]]);
  }
  if (rows.length === 0) {
    throw new Error(`${source}: could not read input section headers`);
  }
  for (const [name, sizeHex, attributes] of rows) {
    if (
      Number.parseInt(sizeHex, 16) !== 0 &&
      ROM_SECTIONS.some(kind => name === kind || name.startsWith(kind + "."))
    ) {
      const flags = new Set(attributes.split(",").map(f => f.trim()));
      const required = ["CONTENTS", "ALLOC", "LOAD", "READONLY"];
      if (!required.every(f => flags.has(f)) || flags.has("THREAD_LOCAL")) {
        throw new Error(`${source}: ${name} must contain read-only, loadable ROM bytes`);
      }
    }
  }
}

export function checkHookSymbols(
  hooks: readonly (Pick<Hook, "symbol"> | Pick<Ptr, "symbol">)[],
  places: readonly Region[],
  listing: string,
): void {
  const sections = new Map<string, Region>(places.map((place, i) => [`.place${i}`, place]));
  const wanted = new Set(hooks.map(h => h.symbol));
  const found = new Set<string>();
  for (const line of listing.split(/\r?\n/)) {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 5) continue;
    const symName = fields[fields.length - 1];
    if (!wanted.has(symName) || !"gwu".includes(fields[1][0])) continue;
    for (const field of fields.slice(2, -1)) {
      const region = sections.get(field);
      if (region) {
        const address = Number.parseInt(fields[0], 16);
        if (
          address % 2 === 0 &&
          address >= region.address &&
          address < region.address + region.data.length
        ) {
          found.add(symName);
        }
      }
    }
  }
  const missing = [...wanted].filter(s => !found.has(s)).sort(cmpAscii);
  if (missing.length > 0) {
    throw new Error(`hook target must be an even placed symbol: ${missing.join(", ")}`);
  }
}

export function toDspTargetSpec(target: Target): DspTargetSpec {
  if (target.imageFormat !== "dat-l2" || target.hardwareGuard === null) {
    throw new Error("expected a dat-l2 DSP target with hardwareGuard");
  }
  return {
    release: target.release,
    imageFormat: "dat-l2",
    hardwareGuard: target.hardwareGuard,
    allowDvsNorReads: target.allowDvsNorReads,
    places: target.places,
    hooks: target.hooks,
    edits: target.edits,
    trims: target.trims ?? [],
    symbols: target.symbols,
    baseName: target.baseName,
    baseSize: target.baseSize,
    baseSha256: target.baseSha256,
  };
}

export function linkTarget(
  target: Target,
  root: string,
  bindir: string | null,
  gccImage: string | null,
  work: string,
): Region[] {
  if (target.imageFormat === "dat-l2") {
    const { regions } = linkDspTarget(toDspTargetSpec(target), root);
    return [...regions];
  }
  if (target.places.length === 0 && target.hooks.length === 0 && target.ptrs.length === 0) {
    return [];
  }
  for (const hook of target.hooks) {
    if (hook.parallel) {
      throw new Error(
        `hook ${hexAddr(hook.address)}: parallel is only supported on DSP targets`,
      );
    }
    if (hook.writableArgs.length > 0) {
      throw new Error(
        `hook ${hexAddr(hook.address)}: writable_args is only supported on DSP targets`,
      );
    }
  }
  if (!bindir) {
    throw new Error("H8 binutils directory is required to link H8SX targets");
  }
  mkdirSync(work);

  const tool = (name: string) => join(bindir, `h8300-elf-${name}`);
  const assemble = (source: string, obj: string) => {
    runChecked(tool("as"), ["-mach=h8300sx", "-I", ROOT, "-o", obj, source], { cwd: root });
  };

  const placeObjects: string[][] = [];
  for (let i = 0; i < target.places.length; i++) {
    const place = target.places[i];
    const objects: string[] = [];
    for (let j = 0; j < place.sources.length; j++) {
      const source = place.sources[j];
      const obj = join(work, `place${i}_${j}.o`);
      if (source.endsWith(".c")) {
        compileC(source, obj, bindir, gccImage, { root, headers: place.headers });
      } else {
        assemble(join(root, source), obj);
      }
      const headers = runChecked(tool("objdump"), ["-hw", obj]).toString("utf8");
      checkRomSections(source, headers);
      const defined = runChecked(tool("nm"), ["-P", "--defined-only", obj]).toString("utf8");
      for (const line of defined.split(/\r?\n/)) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        const parts = trimmed.split(/\s+/);
        const symName = parts[0];
        const kind = parts[1];
        if (kind === "C") {
          throw new Error(`${source}: common symbol ${symName} requires RAM`);
        }
        if (Object.hasOwn(target.symbols, symName)) {
          throw new Error(`${source}: ${symName} also defined as a stock symbol`);
        }
      }
      objects.push(basename(obj));
    }
    placeObjects.push(objects);
  }

  const hookObjects: string[] = [];
  for (let i = 0; i < target.hooks.length; i++) {
    const hook = target.hooks[i];
    const source = join(work, `hook${i}.s`);
    const obj = join(work, `hook${i}.o`);
    writeFileSync(source, `.h8300sx\n.text\n\t${hook.insn} @${hook.symbol}:24\n`, "ascii");
    assemble(source, obj);
    hookObjects.push(basename(obj));
  }

  const ptrObjects: string[] = [];
  for (let i = 0; i < target.ptrs.length; i++) {
    const ptr = target.ptrs[i];
    const source = join(work, `ptr${i}.s`);
    const obj = join(work, `ptr${i}.o`);
    writeFileSync(source, `.h8300sx\n.text\n\t.long ${ptr.symbol}\n`, "ascii");
    assemble(source, obj);
    ptrObjects.push(basename(obj));
  }

  writeFileSync(
    join(work, "patch.x"),
    linkerScript(target, placeObjects, hookObjects, ptrObjects),
    "ascii",
  );
  runChecked(
    tool("ld"),
    [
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
      ...placeObjects.flat(),
      ...hookObjects,
      ...ptrObjects,
    ],
    { cwd: work },
  );

  const extract = (section: string): Uint8Array => {
    const raw = join(work, `${section.slice(1)}.bin`);
    runChecked(tool("objcopy"), ["-j", section, "-O", "binary", "linked.elf", raw], {
      cwd: work,
    });
    return new Uint8Array(readFileSync(raw));
  };

  const regions: Region[] = target.places.map((p, i) => placeRegion(p, extract(`.place${i}`)));
  if (target.hooks.length > 0 || target.ptrs.length > 0) {
    const listing = runChecked(tool("objdump"), ["-t", join(work, "linked.elf")]).toString(
      "utf8",
    );
    checkHookSymbols([...target.hooks, ...target.ptrs], regions, listing);
  }
  for (let i = 0; i < target.hooks.length; i++) {
    const hook = target.hooks[i];
    const data = extract(`.hook${i}`);
    if (data.length !== HOOK_SIZE) {
      throw new Error(
        `hook ${hexAddr(hook.address)}: expected ${HOOK_SIZE} bytes, got ${data.length}`,
      );
    }
    regions.push({ address: hook.address, data, erased: false, expect: hook.expect });
  }
  for (let i = 0; i < target.ptrs.length; i++) {
    const ptr = target.ptrs[i];
    const data = extract(`.ptr${i}`);
    if (data.length !== PTR_SIZE) {
      throw new Error(
        `ptr ${hexAddr(ptr.address)}: expected ${PTR_SIZE} bytes, got ${data.length}`,
      );
    }
    regions.push({
      address: ptr.address,
      data,
      erased: ptr.over === "erased",
      expect: ptrResolvedExpect(ptr),
    });
  }
  return regions;
}

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function readUpTo(filePath: string, maxBytes: number): Uint8Array {
  const fd = openSync(filePath, "r");
  try {
    const buf = Buffer.allocUnsafe(maxBytes);
    let total = 0;
    while (total < maxBytes) {
      const n = readSync(fd, buf, total, maxBytes - total, null);
      if (n === 0) break;
      total += n;
    }
    return new Uint8Array(buf.subarray(0, total));
  } finally {
    closeSync(fd);
  }
}

export function readImages(paths: readonly string[], spec: Spec): Record<string, Uint8Array> {
  if (paths.length === 0) return {};
  const limit = Math.max(...Object.values(spec.targets).map(t => t.baseSize));
  const images: Record<string, Uint8Array> = {};
  for (const path of paths) {
    const image = readUpTo(path, limit + 1);
    const digest = sha256Hex(image);
    const matches = Object.entries(spec.targets)
      .filter(([, t]) => image.length === t.baseSize && digest === t.baseSha256)
      .map(([board]) => board);
    if (matches.length !== 1) {
      throw new Error(
        `${path}: size and SHA-256 must match exactly one decoded stock target`,
      );
    }
    const [board] = matches;
    if (Object.hasOwn(images, board)) {
      throw new Error(`${path}: duplicate image for ${board}`);
    }
    images[board] = image;
  }
  const missing = Object.keys(spec.targets)
    .filter(b => !Object.hasOwn(images, b))
    .sort(cmpAscii);
  if (missing.length > 0) {
    throw new Error(`missing decoded image for ${missing.join(", ")}`);
  }
  return images;
}

function depTargetBoards(spec: Spec, dep: string): Set<string> {
  const candidates = [join(dirname(spec.root), dep, "patch.toml")];
  const repoCandidate = join(ROOT, "patches", dep, "patch.toml");
  if (!candidates.includes(repoCandidate)) {
    candidates.push(repoCandidate);
  }
  for (const path of candidates) {
    if (existsSync(path) && statSync(path).isFile()) {
      const data = parseToml(readFileSync(path, "utf8"));
      const targets = data.target;
      if (
        targets &&
        typeof targets === "object" &&
        !Array.isArray(targets) &&
        Object.keys(targets).length > 0
      ) {
        return new Set(Object.keys(targets));
      }
      throw new Error(`${path}: expected nonempty target table`);
    }
  }
  throw new Error(
    `${basename(spec.root)}: cannot resolve target boards for required patch ${JSON.stringify(dep)}`,
  );
}

export function patchDocument(
  spec: Spec,
  linked: Readonly<Record<string, readonly Region[]>>,
  images: Readonly<Record<string, Uint8Array>>,
  options?: {
    readonly stackable?: boolean;
    readonly depTargets?: Readonly<Record<string, Iterable<string>>>;
  },
): PatchDocument {
  const stackable = options?.stackable ?? false;
  const depTargets = options?.depTargets;
  const hasImages = Object.keys(images).length > 0;

  let perTargetRequires: Record<string, string[]> | null = null;
  if (Object.keys(spec.targets).length > 1 && spec.requires.length > 0) {
    const resolved: Record<string, Set<string>> = {};
    for (const dep of spec.requires) {
      resolved[dep] =
        depTargets && Object.hasOwn(depTargets, dep)
          ? new Set(depTargets[dep])
          : depTargetBoards(spec, dep);
    }
    perTargetRequires = {};
    for (const board of Object.keys(spec.targets)) {
      perTargetRequires[board] = spec.requires.filter(dep => resolved[dep].has(board));
    }
  }

  const targets: Record<string, PatchTargetDocument> = {};
  const derivedDspCaves: SpanClaim[] = [];

  for (const [board, target] of Object.entries(spec.targets)) {
    if (target.imageFormat === "dat-l2") {
      const allRegions = [...(linked[board] ?? []), ...target.edits].sort(
        (a, b) => a.address - b.address,
      );
      checkSpans(
        allRegions.map((r): [number, number] => [r.address - L2_RAM_BASE, r.data.length]),
        L2_RAM_SIZE,
        board,
      );
      for (const region of allRegions) {
        if (region.address < DSP_L2_RESERVED_LOW_END) {
          throw new Error(
            `${board}: region [${hexAddr(region.address)}, ${hexAddr(region.address + region.data.length)}) ` +
              `overlaps reserved low L2 [${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
          );
        }
      }
      const guard = target.hardwareGuard;
      if (guard === null) {
        throw new Error(`${board}: missing required hardware_guard metadata`);
      }
      const sectionRows: PatchSectionRow[] = [];
      const regionRows: PatchRegionRow[] = [];
      const trimRows = (target.trims ?? []).map(t => ({
        address: hexAddr(t.address),
        size: t.size,
      }));
      const out: PatchTargetDocument = {
        base_name: target.baseName,
        base_size: target.baseSize,
        base_sha256: target.baseSha256,
        format: "dat-l2",
        dsp_release: target.release,
        hardware_guard: {
          codec: guard.codec,
          compatible_versions: [...guard.compatibleVersions],
          incompatible_versions: [...guard.incompatibleVersions],
        },
        ...(perTargetRequires !== null ? { requires: perTargetRequires[board] } : {}),
        sections: sectionRows,
        regions: regionRows,
        ...(trimRows.length > 0 ? { trim_sections: trimRows } : {}),
      };
      targets[board] = out;

      const stockTable = hasImages ? parseDspDat(images[board]) : null;
      const hookByAddr = new Map<number, Hook>(target.hooks.map(h => [h.address, h]));

      for (const region of allRegions) {
        if (region.erased) {
          sectionRows.push({
            address: hexAddr(region.address),
            hex: bytesToHex(region.data),
          });
          derivedDspCaves.push({
            start: region.address,
            end: region.address + region.data.length,
            note: "dsp L2 cave",
          });
          continue;
        }
        let regionData = region.data;
        const row: PatchRegionRow = {
          offset: hexAddr(region.address),
          hex: bytesToHex(regionData),
        };
        if (stockTable !== null) {
          const sec = stockTable.sections.find(
            s => s.address <= region.address && region.address + regionData.length <= s.end,
          );
          if (!sec) {
            throw new Error(
              `${board}: region ${hexAddr(region.address)} is outside all stock DSP sections`,
            );
          }
          const rel = region.address - sec.address;
          const original = sec.data.subarray(rel, rel + regionData.length);
          if (region.expect !== null && !bytesEqual(region.expect, original)) {
            throw new Error(
              `${board}: expect mismatch at ${hexAddr(region.address)}: ` +
                `spec has ${bytesToHex(region.expect)}, image has ${bytesToHex(original)}`,
            );
          }
          const hook = hookByAddr.get(region.address);
          if (
            hook !== undefined &&
            hook.parallel === null &&
            hook.expect === null &&
            regionData.length === HOOK_SIZE
          ) {
            const stockPbit = original[0] & 1;
            if ((regionData[0] & 1) !== stockPbit) {
              const patched = new Uint8Array(regionData);
              patched[0] = (patched[0] & ~1) | stockPbit;
              regionData = patched;
              row.hex = bytesToHex(regionData);
            }
          }
          row.expect = bytesToHex(original);
        } else if (stackable) {
          if (region.expect === null) {
            throw new Error(
              `${board}: region ${hexAddr(region.address)} needs expect bytes for --stackable`,
            );
          }
          row.expect = bytesToHex(region.expect);
        }
        regionRows.push(row);
      }

      if (hasImages) {
        const composed = composeDspDat(images[board], [out as DspPatchTargetInput]);
        if (!stackable) {
          out.result_sha256 = sha256Hex(composed);
        }
      }
      continue;
    }

    const regions = [...(linked[board] ?? []), ...target.edits].sort(
      (a, b) => a.address - b.address,
    );
    checkSpans(
      regions.map((r): [number, number] => [r.address, r.data.length]),
      target.baseSize,
      board,
    );
    const rows: PatchRegionRow[] = [];
    const out: PatchTargetDocument = {
      base_name: target.baseName,
      base_size: target.baseSize,
      base_sha256: target.baseSha256,
      ...(perTargetRequires !== null ? { requires: perTargetRequires[board] } : {}),
      regions: rows,
    };
    targets[board] = out;

    const image = hasImages ? images[board] : null;
    const result = image ? new Uint8Array(image) : null;

    for (const region of regions) {
      const row: PatchRegionRow = {
        offset: hexAddr(region.address),
        hex: bytesToHex(region.data),
      };
      if (image && result) {
        const original = image.subarray(region.address, region.address + region.data.length);
        if (region.erased && !original.every(b => b === 0xff)) {
          throw new Error(`${board}: region ${hexAddr(region.address)} is not erased (0xff)`);
        }
        if (region.expect !== null && !bytesEqual(region.expect, original)) {
          throw new Error(
            `${board}: expect mismatch at ${hexAddr(region.address)}: ` +
              `spec has ${bytesToHex(region.expect)}, image has ${bytesToHex(original)}`,
          );
        }
        row.expect = bytesToHex(original);
        result.set(region.data, region.address);
      } else if (stackable) {
        if (region.expect === null) {
          throw new Error(
            `${board}: region ${hexAddr(region.address)} needs expect bytes for --stackable`,
          );
        }
        row.expect = bytesToHex(region.expect);
      }
      rows.push(row);
    }
    if (result && !stackable) {
      out.result_sha256 = sha256Hex(result);
    }
  }

  const doc: PatchDocument = {} as PatchDocument;
  const rootName = basename(spec.root);
  if (PATCH_ID.test(rootName)) {
    doc.id = rootName;
  }
  doc.name = spec.name;
  doc.version = spec.version;
  doc.note = spec.note;
  if (spec.aliases.length > 0) {
    doc.aliases = [...spec.aliases];
  }
  if (spec.requires.length > 0) {
    doc.requires = [...spec.requires];
  }
  if (spec.conflicts.length > 0) {
    doc.conflicts = [...spec.conflicts];
  }
  if (spec.testing !== null) {
    const [status, note] = effectiveTesting(spec);
    const testingDoc: { status: string; tested_version?: string; note?: string } = { status };
    if (spec.testing.testedVersion !== null) {
      testingDoc.tested_version = spec.testing.testedVersion;
    }
    if (note !== null) {
      testingDoc.note = note;
    }
    doc.testing = testingDoc;
  }

  const hasDsp = Object.hasOwn(spec.targets, "dsp");
  const allocDict: Record<string, readonly (SpanClaim | FramAccessClaim)[]> = {};
  const buckets: readonly (keyof Allocations)[] = [
    "main_ram",
    "fram",
    "fram_access",
    "main_slots",
    "panel_slots",
    "dsp_l2_cave",
    "dsp_l2_ram",
  ];
  for (const bucket of buckets) {
    const claims = spec.allocations[bucket];
    if (bucket === "fram_access" && claims.length === 0) continue;
    if (bucket === "dsp_l2_cave" || bucket === "dsp_l2_ram") {
      if (!hasDsp && claims.length === 0) continue;
      if (bucket === "dsp_l2_cave" && claims.length === 0 && derivedDspCaves.length > 0) {
        allocDict[bucket] = derivedDspCaves;
        continue;
      }
    }
    allocDict[bucket] = claims.map(c => ({ ...c }));
  }
  doc.allocations = allocDict;
  doc.targets = targets;
  return doc;
}

function expandHome(inputPath: string): string {
  if (inputPath === "~") return homedir();
  if (inputPath.startsWith("~/")) return join(homedir(), inputPath.slice(2));
  return inputPath;
}

/** Resolve a path following symlinks even when trailing components do not yet exist. */
export function resolvePathFollowingSymlinks(inputPath: string, depth = 0): string {
  if (depth > 40) {
    throw new Error(`symlink loop resolving path: ${inputPath}`);
  }
  let cur = resolve(expandHome(inputPath));
  const suffix: string[] = [];
  while (true) {
    try {
      const st = lstatSync(cur);
      if (st.isSymbolicLink()) {
        const target = readlinkSync(cur);
        const next = isAbsolute(target) ? target : resolve(dirname(cur), target);
        return resolvePathFollowingSymlinks(
          suffix.length > 0 ? join(next, ...suffix.reverse()) : next,
          depth + 1,
        );
      }
      const real = realpathSync(cur);
      return suffix.length > 0 ? join(real, ...suffix.reverse()) : real;
    } catch {
      const parent = dirname(cur);
      if (parent === cur) {
        return suffix.length > 0 ? join(cur, ...suffix.reverse()) : cur;
      }
      suffix.push(basename(cur));
      cur = parent;
    }
  }
}

/** Resolve `targetPath` and refuse any path inside a Git or Jujutsu repository. */
export function ensureOutsideVcs(targetPath: string): string {
  const resolved = resolvePathFollowingSymlinks(targetPath);
  let cur = resolved;
  while (true) {
    if (existsSync(join(cur, ".git")) || existsSync(join(cur, ".jj"))) {
      throw new Error(
        `refusing to write firmware artifacts inside VCS repo ${cur}: ${resolved}`,
      );
    }
    const parent = dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return resolved;
}

function pathLexExists(path: string): boolean {
  try {
    lstatSync(path);
    return true;
  } catch {
    return false;
  }
}

function isSymlink(path: string): boolean {
  try {
    return lstatSync(path).isSymbolicLink();
  } catch {
    return false;
  }
}

export function stringifyJsonAscii(value: unknown): string {
  return (
    JSON.stringify(value, null, 2).replace(/[^\x00-\x7f]/g, ch => {
      const code = ch.charCodeAt(0);
      return `\\u${code.toString(16).padStart(4, "0")}`;
    }) + "\n"
  );
}

export function buildPatch(
  specPath: string,
  outPath: string,
  options?: {
    readonly images?: readonly string[];
    readonly gccImage?: string | null;
    readonly stackable?: boolean;
    readonly overwrite?: boolean;
  },
): string {
  const images = options?.images ?? [];
  const gccImage = options?.gccImage ?? null;
  const stackable = options?.stackable ?? false;
  const overwrite = options?.overwrite ?? false;

  if (isSymlink(outPath)) {
    throw new Error("refusing to write through an output symlink");
  }
  let resolvedOut = outPath;
  if (images.length > 0 || stackable) {
    resolvedOut = ensureOutsideVcs(outPath);
  }
  if (!overwrite && pathLexExists(resolvedOut)) {
    throw new Error("choose a new output file or pass --overwrite");
  }

  const spec = readSpec(specPath);
  const matched = readImages(images, spec);
  const linked: Record<string, Region[]> = {};
  for (const board of Object.keys(spec.targets)) {
    linked[board] = [];
  }
  const needsH8 = Object.values(spec.targets).some(
    t =>
      t.imageFormat !== "dat-l2" &&
      (t.places.length > 0 || t.hooks.length > 0 || t.ptrs.length > 0),
  );
  const bindir = needsH8 ? binutilsDir() : null;

  const tempWork = mkdtempSync(join(tmpdir(), "ft891-patch-"));
  try {
    for (const [board, target] of Object.entries(spec.targets)) {
      if (
        target.imageFormat === "dat-l2" ||
        target.places.length > 0 ||
        target.hooks.length > 0 ||
        target.ptrs.length > 0
      ) {
        linked[board] = linkTarget(target, spec.root, bindir, gccImage, join(tempWork, board));
      }
    }
  } finally {
    rmSync(tempWork, { recursive: true, force: true });
  }

  const document = patchDocument(spec, linked, matched, { stackable });
  const parentDir = dirname(resolve(resolvedOut));
  mkdirSync(parentDir, { recursive: true });
  // Never truncate a hard-linked destination, even with --overwrite.
  const stageDir = mkdtempSync(join(parentDir, ".ft891-stage-"));
  try {
    const staged = join(stageDir, "patch.json");
    writeFileSync(staged, stringifyJsonAscii(document), "utf8");
    if (overwrite) {
      renameSync(staged, resolvedOut);
    } else {
      linkSync(staged, resolvedOut);
    }
  } finally {
    rmSync(stageDir, { recursive: true, force: true });
  }
  return resolvedOut;
}

export function discoverPatchSpecPaths(patchesDir: string): string[] {
  if (!existsSync(patchesDir)) return [];
  const specs: string[] = [];
  for (const entry of readdirSync(patchesDir, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const specPath = join(patchesDir, entry.name, "patch.toml");
    if (existsSync(specPath) && statSync(specPath).isFile()) {
      specs.push(specPath);
    }
  }
  return specs.sort(cmpAscii);
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let parsed;
  try {
    parsed = parseArgs({
      args: [...argv],
      allowPositionals: true,
      options: {
        out: { type: "string" },
        image: { type: "string", multiple: true, default: [] },
        "gcc-image": { type: "string" },
        stackable: { type: "boolean", default: false },
        overwrite: { type: "boolean", default: false },
        help: { type: "boolean", short: "h", default: false },
      },
    });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`build-patch: ${msg}\n`);
    return 2;
  }

  if (parsed.values.help) {
    process.stdout.write(
      [
        "usage: mise run build-patch [-h] --out OUT [--image IMAGE] [--gcc-image GCC_IMAGE] [--stackable] [--overwrite] spec",
        "",
        "Compile declarative patch.toml specs into 891flash JSON; never writes to a radio.",
      ].join("\n") + "\n",
    );
    return 0;
  }

  if (parsed.positionals.length !== 1 || !parsed.values.out) {
    process.stderr.write(
      "build-patch: expected <spec> and --out <path> (pass -h for help)\n",
    );
    return 2;
  }

  try {
    const out = buildPatch(parsed.positionals[0], parsed.values.out, {
      images: parsed.values.image,
      gccImage: parsed.values["gcc-image"] ?? null,
      stackable: parsed.values.stackable,
      overwrite: parsed.values.overwrite,
    });
    process.stdout.write(`${out}\n`);
    return 0;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`build-patch: ${msg}\n`);
    return 1;
  }
}

if (import.meta.main) {
  process.exitCode = main();
}
