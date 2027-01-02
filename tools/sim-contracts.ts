/**
 * Host-side patch contract sidecar generation, synthetic ELF execution, and checking.
 *
 * Runs unmodified linked provider bytes (`linkH8Target`) inside `h8sx-elf-run` with
 * the opt-in execution observer (`--observe WATCHES --events EVENTS`), enforcing
 * lifecycle-bus and scratch-bus ABI/memory contracts with zero target-side changes.
 */

import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  accessSync,
  constants as fsConstants,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, extname, isAbsolute, join, resolve } from "node:path";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const PROFILE_PATH = join(ROOT, "data", "stock-2022-12.toml");

export const HOOK_SIZE = 4;
export const PTR_SIZE = 4;
export const LIFECYCLE_TABLE_START = 0x48200;
export const LIFECYCLE_TABLE_END = 0x48220;
export const LIFECYCLE_TABLE_EXT_START = 0x58e40;
export const LIFECYCLE_TABLE_EXT_END = 0x58e60;
export const LIFECYCLE_SLOT_COUNT = 16;

export const SCHEMA_VERSION = 1;
export const OBSERVER_PROTOCOL_VERSION = 1;

// Synthetic MAIN address assignments for the stock-free contract lane.
export const HOOK_ADDR = 0x0015ba;
export const HOOK_CONT_ADDR = 0x0015be;
export const SCHED_STUB_ADDR = 0x02a86c;
export const HARNESS_ADDR = 0x001000;
export const HARNESS_MSG_BUF = 0xff9220;
export const STUB_SCHED_COUNT = 0xff9200;
export const HARNESS_PASS_RAM = 0xff9204;

export const DIAL_MOTION_FLAGS = 0xff200d;
export const LC_HANDLERS_BASE = 0x048200;
export const LC_HANDLERS_END = 0x048220;
export const LC_HANDLERS_EXT_BASE = 0x058e40;
export const LC_HANDLERS_EXT_END = 0x058e60;
export const LC_CANCEL_ENTRY = 0x048220;

export const SB_ACQUIRE_ENTRY = 0x048400;
export const SB_INSPECT_ENTRY = 0x048404;
export const SB_FINISH_ENTRY = 0x048408;
export const SB_CONFIRM_ENTRY = 0x04840c;
export const SB_HEADER_START = 0xff9094;
export const SB_HEADER_END = 0xff909c;
export const SB_PAYLOAD_START = 0xff909c;
export const SB_PAYLOAD_SIZE = 96;
export const SB_PAYLOAD_END = SB_PAYLOAD_START + SB_PAYLOAD_SIZE; // 0xFF90FC

export const BORROWER_CODE_ADDR = 0x048600;
export const BORROWER_SLOT = 1;
export const BORROWER_SLOT_PTR_ADDR = LC_HANDLERS_BASE + BORROWER_SLOT * PTR_SIZE; // 0x048204
export const BORROWER_OWNER = 1;
export const BORROWER_MAX_SIZE = 4;
export const BORROWER_RAM_START = 0xff90fc;
export const BORROWER_RAM_END = 0xff9104;
export const BORROWER_TOKEN_RAM = 0xff90fc;
export const BORROWER_SAVED_PTR_RAM = 0xff9100;

export const INITIAL_SP = 0x00ffc000;
export const STACK_FLOOR = 0x00ffbf00;

// Synthetic contract ceilings (not radio timing claims).
export const MAX_CALLBACK_INSNS = 256;
export const MAX_CALLBACK_STACK_BYTES = 64;
export const MAX_RUN_INSNS = 4096;
export const SUBPROCESS_TIMEOUT_MS = 15_000;

// Distinctive post-stock registers & CCR set by scheduler_and_timers_task stub.
export const POST_STOCK_ER: readonly number[] = [
  0x10010001,
  0x11010002,
  0x12010003,
  0x13010004,
  0x14010005,
  0x15010006,
  0x16010007,
];
export const POST_STOCK_CCR = 0x85; // I=1, Z=1, C=1

export const LIFECYCLE_EVENT_NAMES: Readonly<Record<number, string>> = {
  0: "INIT",
  1: "TICK",
  2: "CANCEL",
  3: "CLEANUP",
};

const GCC_FLAGS = [
  "-msx",
  "-std=c99",
  "-Os",
  "-ffreestanding",
  "-fomit-frame-pointer",
  "-fno-jump-tables",
] as const;

const ROM_SECTIONS = [".text", ".rodata"] as const;
const INSN_RE = /^\s*([0-9a-fA-F]+):\s+((?:[0-9a-fA-F]{2}\s+)+)\t(\S+)(?:\s+(.*))?$/;
const HEX_BYTES_RE = /^(?:[0-9a-fA-F]{2})+$/;

export function hex(n: number): string {
  return `0x${(n >>> 0).toString(16)}`;
}

export function hexAddr(n: number): string {
  return `0x${(n >>> 0).toString(16).padStart(6, "0")}`;
}

export function which(command: string): string | null {
  const pathEnv = process.env.PATH ?? "";
  const sep = process.platform === "win32" ? ";" : ":";
  for (const entry of pathEnv.split(sep)) {
    if (!entry) continue;
    const candidate = join(entry, command);
    try {
      const st = statSync(candidate);
      if (!st.isFile()) continue;
      accessSync(candidate, fsConstants.X_OK);
      return candidate;
    } catch {
      continue;
    }
  }
  return null;
}

export function binutilsDir(): string {
  const envDir = process.env.H8_BINUTILS_DIR;
  if (envDir) return envDir;
  const found = which("h8300-elf-as");
  if (found) return dirname(realpathSync(found));
  const miseRoot = execFileSync("mise", ["where", "http:h8300-elf@2.47"], {
    encoding: "utf8",
  }).trim();
  return join(miseRoot, "bin");
}

function runChecked(
  cmd: string,
  args: readonly string[],
  options: { cwd?: string; input?: Buffer } = {},
): Buffer {
  const res = spawnSync(cmd, args, {
    cwd: options.cwd,
    input: options.input,
    maxBuffer: 64 * 1024 * 1024,
  });
  if (res.error) {
    throw new Error(`failed to execute ${cmd}: ${res.error.message}`);
  }
  if (res.status !== 0) {
    const stderr = res.stderr ? res.stderr.toString("utf8") : "";
    const stdout = res.stdout ? res.stdout.toString("utf8") : "";
    throw new Error(
      `command failed (exit=${res.status}): ${cmd} ${args.join(" ")}\n` +
        (stdout ? `stdout:\n${stdout}\n` : "") +
        (stderr ? `stderr:\n${stderr}` : ""),
    );
  }
  return res.stdout ?? Buffer.alloc(0);
}

function createUstarTar(files: readonly { arcname: string; data: Buffer }[]): Buffer {
  const chunks: Buffer[] = [];
  for (const { arcname, data } of files) {
    const header = Buffer.alloc(512, 0);
    const nameBytes = Buffer.from(arcname, "utf8");
    if (nameBytes.length > 100) {
      throw new Error(`tar arcname too long: ${arcname}`);
    }
    nameBytes.copy(header, 0);
    header.write("0000644\0", 100, "ascii");
    header.write("0000000\0", 108, "ascii");
    header.write("0000000\0", 116, "ascii");
    header.write(`${data.length.toString(8).padStart(11, "0")}\0`, 124, "ascii");
    header.write("00000000000\0", 136, "ascii");
    header.fill(0x20, 148, 156); // checksum placeholder
    header.write("0", 156, "ascii");
    header.write("ustar\0", 257, "ascii");
    header.write("00", 263, "ascii");
    let sum = 0;
    for (let i = 0; i < 512; i++) sum += header[i];
    header.write(`${sum.toString(8).padStart(6, "0")}\0 `, 148, "ascii");
    chunks.push(header);
    chunks.push(data);
    const pad = (512 - (data.length % 512)) % 512;
    if (pad > 0) chunks.push(Buffer.alloc(pad, 0));
  }
  chunks.push(Buffer.alloc(1024, 0));
  return Buffer.concat(chunks);
}

export function compileC(
  source: string,
  obj: string,
  bindir: string,
  dockerImage: string | null | undefined,
  options: { root: string; headers?: readonly string[] },
): void {
  const { root, headers = [] } = options;
  const assemblerPath = obj.endsWith(".o") ? `${obj.slice(0, -2)}.s` : `${obj}.s`;
  const gccCmd = ["h8300-linux-gnu-gcc", ...GCC_FLAGS, "-I.", "-S", source, "-o", "-"];
  let asmBytes: Buffer;
  if (dockerImage) {
    const tarFiles = [source, ...headers].map(rel => ({
      arcname: rel,
      data: readFileSync(join(root, rel)),
    }));
    const bundle = createUstarTar(tarFiles);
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
      { cwd: root, input: bundle },
    );
  } else {
    asmBytes = runChecked(gccCmd[0], gccCmd.slice(1), { cwd: root });
  }
  writeFileSync(assemblerPath, asmBytes);
  runChecked(join(bindir, "h8300-elf-as"), ["-o", obj, assemblerPath]);
}

export interface SpanClaim {
  readonly start: number;
  readonly end: number;
  readonly note: string;
}

export interface PatchPlace {
  readonly address: number;
  readonly sources: readonly string[];
  readonly headers: readonly string[];
  readonly over: string;
  readonly size: number | null;
}

export interface PatchHook {
  readonly address: number;
  readonly insn: string;
  readonly symbol: string;
  readonly expect: Buffer | null;
  readonly parallel: boolean | null;
  readonly writableArgs: readonly string[];
}

export interface PatchPtr {
  readonly address: number;
  readonly symbol: string;
  readonly over: string;
  readonly expect: Buffer | null;
}

export interface PatchTarget {
  readonly baseName: string;
  readonly places: readonly PatchPlace[];
  readonly hooks: readonly PatchHook[];
  readonly ptrs: readonly PatchPtr[];
  readonly symbols: Readonly<Record<string, number>>;
  readonly release: string;
  readonly imageFormat: string;
}

export interface PatchAllocations {
  readonly mainRam: readonly SpanClaim[];
  readonly fram: readonly SpanClaim[];
  readonly mainSlots: readonly SpanClaim[];
  readonly panelSlots: readonly SpanClaim[];
}

export interface PatchSpec {
  readonly root: string;
  readonly name: string;
  readonly version: string;
  readonly note: string;
  readonly targets: Readonly<Record<string, PatchTarget>>;
  readonly allocations: PatchAllocations;
  readonly requires: readonly string[];
  readonly lifecycle: { readonly abi: number; readonly slot: number } | null;
  readonly busAbi: number | null;
}

export interface BuildRegion {
  readonly address: number;
  readonly data: Buffer;
  readonly erased: boolean;
  readonly expect: Buffer | null;
}

function asRecord(val: unknown, where: string): Record<string, unknown> {
  if (!val || typeof val !== "object" || Array.isArray(val)) {
    throw new Error(`${where}: expected a table`);
  }
  return val as Record<string, unknown>;
}

function asArray(val: unknown, where: string): unknown[] {
  if (!Array.isArray(val)) {
    throw new Error(`${where}: expected an array`);
  }
  return val;
}

function asNonEmptyText(val: unknown, where: string): string {
  if (typeof val !== "string" || !val.trim()) {
    throw new Error(`${where}: expected a nonempty string`);
  }
  return val;
}

function asInt(val: unknown, where: string): number {
  if (typeof val !== "number" || !Number.isInteger(val)) {
    throw new Error(`${where}: expected an integer`);
  }
  return val;
}

function parseOptionalExpect(val: unknown, where: string, expectedLen?: number): Buffer | null {
  if (val === undefined || val === null) return null;
  if (typeof val !== "string" || !HEX_BYTES_RE.test(val)) {
    throw new Error(`${where}: expect must be nonempty pairs of hex digits`);
  }
  const raw = Buffer.from(val, "hex");
  if (expectedLen !== undefined && raw.length !== expectedLen) {
    throw new Error(`${where}: expect must be ${expectedLen} bytes, got ${raw.length}`);
  }
  return raw;
}

function parseClaims(val: unknown, where: string): SpanClaim[] {
  if (val === undefined) return [];
  return asArray(val, where).map((entry, idx) => {
    const rec = asRecord(entry, `${where}[${idx}]`);
    const start = asInt(rec.start, `${where}[${idx}].start`);
    const end = asInt(rec.end, `${where}[${idx}].end`);
    if (end <= start) throw new Error(`${where}[${idx}]: end must be greater than start`);
    const note = rec.note === undefined ? "" : String(rec.note);
    return { start, end, note };
  });
}

function validateRelativeFiles(
  root: string,
  val: unknown,
  extensions: readonly string[],
  where: string,
): string[] {
  const out: string[] = [];
  for (const item of asArray(val, where)) {
    const rel = asNonEmptyText(item, where);
    if (!extensions.includes(extname(rel))) {
      throw new Error(`${where}: expected a ${extensions.join(" or ")} file`);
    }
    const parts = rel.split("/");
    if (
      isAbsolute(rel) ||
      parts.includes("..") ||
      parts[0].startsWith("-") ||
      parts[0].startsWith("@")
    ) {
      throw new Error(`${where}: use relative paths within the spec directory`);
    }
    const full = join(root, rel);
    if (!existsSync(full) || !statSync(full).isFile()) {
      throw new Error(`${where}: missing file ${rel}`);
    }
    if (realpathSync(full) !== realpathSync(root) + "/" + rel && realpathSync(full) !== full) {
      throw new Error(`${where}: symlink paths are not supported: ${rel}`);
    }
    out.push(rel);
  }
  return out;
}

let cachedProfile: Record<string, unknown> | null = null;
function loadProfile(profilePath: string = PROFILE_PATH): Record<string, unknown> {
  if (profilePath === PROFILE_PATH && cachedProfile !== null) return cachedProfile;
  const parsed = parseToml(readFileSync(profilePath, "utf8"));
  if (profilePath === PROFILE_PATH) cachedProfile = parsed;
  return parsed;
}

export function readPatchSpec(specPath: string): PatchSpec {
  const resolved = realpathSync(specPath);
  const root = dirname(resolved);
  const value = parseToml(readFileSync(resolved, "utf8"));
  const profile = loadProfile();
  const components = asArray(profile.component, "profile.component").map((c, idx) =>
    asRecord(c, `profile.component[${idx}]`),
  );

  const rawTargets = asRecord(value.target, "spec.target");
  const targets: Record<string, PatchTarget> = {};
  for (const [board, rawTarget] of Object.entries(rawTargets)) {
    const where = `target.${board}`;
    const tRec = asRecord(rawTarget, where);
    const release = asNonEmptyText(tRec.release, `${where}.release`);
    const component = components.find(
      c => c.board === board.toUpperCase() && c.version === release,
    );
    if (!component) {
      throw new Error(`${where}: unknown release ${JSON.stringify(release)}`);
    }
    const places: PatchPlace[] = asArray(tRec.place ?? [], `${where}.place`).map((p, idx) => {
      const pWhere = `${where}.place[${idx}]`;
      const pRec = asRecord(p, pWhere);
      const address = asInt(pRec.address, pWhere);
      const over = pRec.over === undefined ? "erased" : asNonEmptyText(pRec.over, `${pWhere}.over`);
      const size = pRec.size === undefined ? null : asInt(pRec.size, `${pWhere}.size`);
      const exts = board === "dsp" ? [".s"] : [".s", ".c"];
      const sources = validateRelativeFiles(root, pRec.sources, exts, `${pWhere}.sources`);
      const headers = validateRelativeFiles(root, pRec.headers ?? [], [".h"], `${pWhere}.headers`);
      return { address, sources, headers, over, size };
    });

    const hooks: PatchHook[] = asArray(tRec.hook ?? [], `${where}.hook`).map((h, idx) => {
      const hWhere = `${where}.hook[${idx}]`;
      const hRec = asRecord(h, hWhere);
      return {
        address: asInt(hRec.address, hWhere),
        insn: asNonEmptyText(hRec.insn, `${hWhere}.insn`),
        symbol: asNonEmptyText(hRec.symbol, `${hWhere}.symbol`),
        expect: parseOptionalExpect(hRec.expect, `${hWhere}.expect`, HOOK_SIZE),
        parallel: typeof hRec.parallel === "boolean" ? hRec.parallel : null,
        writableArgs: Array.isArray(hRec.writable_args)
          ? hRec.writable_args.map(String)
          : [],
      };
    });

    const ptrs: PatchPtr[] =
      board === "dsp"
        ? []
        : asArray(tRec.ptr ?? [], `${where}.ptr`).map((p, idx) => {
            const pWhere = `${where}.ptr[${idx}]`;
            const pRec = asRecord(p, pWhere);
            return {
              address: asInt(pRec.address, pWhere),
              symbol: asNonEmptyText(pRec.symbol, `${pWhere}.symbol`),
              over: pRec.over === undefined ? "stock" : asNonEmptyText(pRec.over, `${pWhere}.over`),
              expect: parseOptionalExpect(pRec.expect, `${pWhere}.expect`, PTR_SIZE),
            };
          });

    const rawSymbols = tRec.symbols === undefined ? {} : asRecord(tRec.symbols, `${where}.symbols`);
    const symbols: Record<string, number> = {};
    for (const [sym, addr] of Object.entries(rawSymbols)) {
      symbols[sym] = asInt(addr, `${where}.symbols.${sym}`);
    }

    const compName = asNonEmptyText(component.name, "component.name");
    const baseName =
      board === "dsp"
        ? compName
        : basename(compName, extname(compName)) + ".bin";

    targets[board] = {
      baseName,
      places,
      hooks,
      ptrs,
      symbols,
      release,
      imageFormat: board === "dsp" ? "dat-l2" : "flat",
    };
  }

  const rawAlloc =
    value.allocations === undefined ? null : asRecord(value.allocations, "allocations");
  const allocations: PatchAllocations = {
    mainRam: rawAlloc ? parseClaims(rawAlloc.main_ram, "allocations.main_ram") : [],
    fram: rawAlloc ? parseClaims(rawAlloc.fram, "allocations.fram") : [],
    mainSlots: rawAlloc ? parseClaims(rawAlloc.main_slots, "allocations.main_slots") : [],
    panelSlots: rawAlloc ? parseClaims(rawAlloc.panel_slots, "allocations.panel_slots") : [],
  };

  let lifecycle: { abi: number; slot: number } | null = null;
  if (value.lifecycle !== undefined) {
    const lc = asRecord(value.lifecycle, "lifecycle");
    lifecycle = {
      abi: asInt(lc.abi, "lifecycle.abi"),
      slot: asInt(lc.slot, "lifecycle.slot"),
    };
  }

  return {
    root,
    name: asNonEmptyText(value.name, "name"),
    version: asNonEmptyText(value.version, "version"),
    note: asNonEmptyText(value.note, "note"),
    targets,
    allocations,
    requires: Array.isArray(value.requires) ? value.requires.map(String) : [],
    lifecycle,
    busAbi: value.bus_abi === undefined ? null : asInt(value.bus_abi, "bus_abi"),
  };
}

export function parseInstructions(
  listing: string,
): Array<{ addr: number; rawHex: string; mnemonic: string; operands: string }> {
  const instructions: Array<{ addr: number; rawHex: string; mnemonic: string; operands: string }> = [];
  for (const line of listing.split(/\r?\n/)) {
    const match = INSN_RE.exec(line);
    if (!match) continue;
    instructions.push({
      addr: Number.parseInt(match[1], 16),
      rawHex: match[2].toLowerCase().trim().split(/\s+/).join(" "),
      mnemonic: match[3].toLowerCase(),
      operands: (match[4] ?? "").trim(),
    });
  }
  return instructions;
}

export function parsePlaceTextEnds(symtabListing: string): Map<number, number> {
  const ends = new Map<number, number>();
  for (const line of symtabListing.split(/\r?\n/)) {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 5) continue;
    const name = fields[fields.length - 1];
    const m = /^__place(\d+)_text_end$/.exec(name);
    if (m) {
      ends.set(Number.parseInt(m[1], 10), Number.parseInt(fields[0], 16));
    }
  }
  return ends;
}

function checkRomSections(source: string, listing: string): void {
  const rowRe =
    /^[ \t]*\d+[ \t]+(.+?)[ \t]+([0-9a-fA-F]+)(?:[ \t]+[0-9a-fA-F]+){3}[ \t]+2\*\*\d+[ \t]*(.*)$/gm;
  let foundAny = false;
  for (const match of listing.matchAll(rowRe)) {
    foundAny = true;
    const name = match[1];
    const size = Number.parseInt(match[2], 16);
    const attributes = match[3];
    if (
      size !== 0 &&
      ROM_SECTIONS.some(kind => name === kind || name.startsWith(`${kind}.`))
    ) {
      const flags = new Set(attributes.split(",").map(s => s.trim()));
      const hasRequired =
        flags.has("CONTENTS") &&
        flags.has("ALLOC") &&
        flags.has("LOAD") &&
        flags.has("READONLY");
      if (!hasRequired || flags.has("THREAD_LOCAL")) {
        throw new Error(`${source}: ${name} must contain read-only, loadable ROM bytes`);
      }
    }
  }
  if (!foundAny) {
    throw new Error(`${source}: could not read input section headers`);
  }
}

function checkHookSymbols(
  items: readonly { symbol: string }[],
  places: readonly BuildRegion[],
  listing: string,
): void {
  const sections = new Map<string, BuildRegion>();
  places.forEach((place, i) => sections.set(`.place${i}`, place));
  const wanted = new Set(items.map(h => h.symbol));
  const found = new Set<string>();
  for (const line of listing.split(/\r?\n/)) {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 5) continue;
    const symName = fields[fields.length - 1];
    if (!wanted.has(symName) || !"gwu".includes(fields[1][0])) continue;
    for (const field of fields.slice(2, -1)) {
      const region = sections.get(field);
      if (!region) continue;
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
  const missing = [...wanted].filter(s => !found.has(s)).sort();
  if (missing.length > 0) {
    throw new Error(`hook target must be an even placed symbol: ${missing.join(", ")}`);
  }
}

function buildPatchLinkerScript(
  target: PatchTarget,
  placeObjects: readonly (readonly string[])[],
  hookObjects: readonly string[],
  ptrObjects: readonly string[],
): string {
  const sections: Array<[number, string, string[]]> = [];
  target.places.forEach((place, i) => {
    const objs = placeObjects[i];
    const textInputs = objs.map(obj => `${obj}(.text .text.*)`);
    const rodataInputs = objs.map(obj => `${obj}(.rodata .rodata.*)`);
    sections.push([
      place.address,
      `.place${i}`,
      [...textInputs, `__place${i}_text_end = .;`, ...rodataInputs],
    ]);
  });
  target.hooks.forEach((hook, i) => {
    sections.push([hook.address, `.hook${i}`, [`${hookObjects[i]}(.text)`]]);
  });
  target.ptrs.forEach((ptr, i) => {
    sections.push([ptr.address, `.ptr${i}`, [`${ptrObjects[i]}(.text)`]]);
  });
  sections.sort((a, b) => a[0] - b[0]);

  const lines: string[] = ['OUTPUT_FORMAT("elf32-h8300")', "OUTPUT_ARCH(h8300sx)"];
  for (const [name, address] of Object.entries(target.symbols)) {
    lines.push(`"${name}" = ${hex(address)};`);
  }
  lines.push("SECTIONS {");
  for (const [address, section, inputs] of sections) {
    lines.push(`  ${section} ${hex(address)} : { ${inputs.join(" ")} }`);
  }
  lines.push("  /DISCARD/ : { *(.comment .note.GNU-stack) }");
  lines.push("  .unsupported (NOLOAD) : { *(COMMON) *(*) }");
  lines.push(
    '  ASSERT(SIZEOF(.unsupported) == 0, "patch cannot contain .data, .bss, common or other unsupported sections")',
  );
  lines.push("}");
  return `${lines.join("\n")}\n`;
}

export function linkH8Target(
  target: PatchTarget,
  root: string,
  bindir: string,
  gccImage: string | null | undefined,
  work: string,
): BuildRegion[] {
  if (target.places.length === 0 && target.hooks.length === 0 && target.ptrs.length === 0) {
    return [];
  }
  for (const hook of target.hooks) {
    if (hook.parallel) {
      throw new Error(`hook ${hex(hook.address)}: parallel is only supported on DSP targets`);
    }
    if (hook.writableArgs.length > 0) {
      throw new Error(`hook ${hex(hook.address)}: writable_args is only supported on DSP targets`);
    }
  }
  mkdirSync(work, { recursive: true });
  const tool = (name: string) => join(bindir, `h8300-elf-${name}`);
  const assemble = (source: string, obj: string) => {
    runChecked(tool("as"), ["-mach=h8300sx", "-I", ROOT, "-o", obj, source], { cwd: root });
  };

  const placeObjects: string[][] = [];
  target.places.forEach((place, i) => {
    const objs: string[] = [];
    place.sources.forEach((source, j) => {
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
        const [name, kind] = trimmed.split(/\s+/);
        if (kind === "C") {
          throw new Error(`${source}: common symbol ${name} requires RAM`);
        }
        if (Object.hasOwn(target.symbols, name)) {
          throw new Error(`${source}: ${name} also defined as a stock symbol`);
        }
      }
      objs.push(basename(obj));
    });
    placeObjects.push(objs);
  });

  const hookObjects: string[] = [];
  target.hooks.forEach((hook, i) => {
    const src = join(work, `hook${i}.s`);
    const obj = join(work, `hook${i}.o`);
    writeFileSync(src, `.h8300sx\n.text\n\t${hook.insn} @${hook.symbol}:24\n`, "ascii");
    assemble(src, obj);
    hookObjects.push(basename(obj));
  });

  const ptrObjects: string[] = [];
  target.ptrs.forEach((ptr, i) => {
    const src = join(work, `ptr${i}.s`);
    const obj = join(work, `ptr${i}.o`);
    writeFileSync(src, `.h8300sx\n.text\n\t.long ${ptr.symbol}\n`, "ascii");
    assemble(src, obj);
    ptrObjects.push(basename(obj));
  });

  writeFileSync(
    join(work, "patch.x"),
    buildPatchLinkerScript(target, placeObjects, hookObjects, ptrObjects),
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

  const extract = (section: string): Buffer => {
    const raw = join(work, `${section.slice(1)}.bin`);
    runChecked(tool("objcopy"), ["-j", section, "-O", "binary", "linked.elf", raw], { cwd: work });
    return readFileSync(raw);
  };

  const placeRegions: BuildRegion[] = target.places.map((place, i) => {
    const data = extract(`.place${i}`);
    if (place.size !== null && data.length !== place.size) {
      throw new Error(
        `place ${hex(place.address)}: expected ${place.size} bytes, got ${data.length}`,
      );
    }
    const erased = place.over === "erased";
    const expect = erased ? Buffer.alloc(data.length, 0xff) : null;
    return { address: place.address, data, erased, expect };
  });

  if (target.hooks.length > 0 || target.ptrs.length > 0) {
    const listing = runChecked(tool("objdump"), ["-t", join(work, "linked.elf")]).toString("utf8");
    checkHookSymbols([...target.hooks, ...target.ptrs], placeRegions, listing);
  }

  const regions: BuildRegion[] = [...placeRegions];
  target.hooks.forEach((hook, i) => {
    const data = extract(`.hook${i}`);
    if (data.length !== HOOK_SIZE) {
      throw new Error(`hook ${hex(hook.address)}: expected ${HOOK_SIZE} bytes, got ${data.length}`);
    }
    regions.push({ address: hook.address, data, erased: false, expect: hook.expect });
  });
  target.ptrs.forEach((ptr, i) => {
    const data = extract(`.ptr${i}`);
    if (data.length !== PTR_SIZE) {
      throw new Error(`ptr ${hex(ptr.address)}: expected ${PTR_SIZE} bytes, got ${data.length}`);
    }
    const expect =
      ptr.expect !== null ? ptr.expect : ptr.over === "erased" ? Buffer.alloc(PTR_SIZE, 0xff) : null;
    regions.push({ address: ptr.address, data, erased: ptr.over === "erased", expect });
  });
  return regions;
}

export interface ContractFailureOptions {
  scenario?: string;
  board?: string;
  passNum?: number | null;
  patch?: string | null;
  entry?: string | null;
  symbol?: string | null;
  pc?: number | null;
  accessKind?: string | null;
  width?: number | null;
  addr?: number | null;
  expected?: string | null;
  actual?: string | null;
  context?: readonly string[];
  cause?: unknown;
}

/** Structured contract assertion failure with actionable diagnostics. */
export class ContractFailure extends Error {
  readonly rule: string;
  readonly scenario: string;
  readonly board: string;
  readonly passNum: number | null;
  readonly patch: string | null;
  readonly entry: string | null;
  readonly symbol: string | null;
  readonly pc: number | null;
  readonly accessKind: string | null;
  readonly width: number | null;
  readonly addr: number | null;
  readonly expected: string | null;
  readonly actual: string | null;
  readonly context: string[];

  constructor(rule: string, message: string, options: ContractFailureOptions = {}) {
    const scenario = options.scenario ?? "";
    const board = options.board ?? "main";
    const passNum = options.passNum ?? null;
    const patch = options.patch ?? null;
    const entry = options.entry ?? null;
    const symbol = options.symbol ?? null;
    const pc = options.pc ?? null;
    const accessKind = options.accessKind ?? null;
    const width = options.width ?? null;
    const addr = options.addr ?? null;
    const expected = options.expected ?? null;
    const actual = options.actual ?? null;
    const context = [...(options.context ?? [])];

    const parts: string[] = [`${rule}:`];
    const loc: string[] = [];
    if (scenario) loc.push(`scenario=${scenario}`);
    if (board) loc.push(`board=${board}`);
    if (passNum !== null) loc.push(`pass=${passNum}`);
    if (patch) loc.push(`patch=${patch}`);
    if (entry) loc.push(`entry=${entry}`);
    if (symbol && pc !== null) {
      loc.push(`at=${symbol} (pc=${hexAddr(pc)})`);
    } else if (pc !== null) {
      loc.push(`pc=${hexAddr(pc)}`);
    }
    if (loc.length > 0) parts.push(`${loc.join(" ")} —`);
    parts.push(message);
    if (expected !== null || actual !== null) {
      parts.push(`(expected=${expected}; actual=${actual})`);
    }
    let text = parts.join(" ");
    if (context.length > 0) {
      text += `\nRecent events:\n  ${context.slice(-8).join("\n  ")}`;
    }

    super(text, options.cause !== undefined ? { cause: options.cause } : undefined);
    this.name = "ContractFailure";
    this.rule = rule;
    this.scenario = scenario;
    this.board = board;
    this.passNum = passNum;
    this.patch = patch;
    this.entry = entry;
    this.symbol = symbol;
    this.pc = pc;
    this.accessKind = accessKind;
    this.width = width;
    this.addr = addr;
    this.expected = expected;
    this.actual = actual;
    this.context = context;
  }
}

export interface LinkedRegionInit {
  patch: string;
  kind: string; // "place", "hook", "ptr", "erased_slots", "stub"
  address: number;
  data: Buffer;
  textEnd?: number | null;
  insnAddrs?: readonly number[];
  targetSymbol?: string | null;
  targetAddr?: number | null;
}

export class LinkedRegion {
  readonly patch: string;
  readonly kind: string;
  readonly address: number;
  readonly data: Buffer;
  readonly textEnd: number | null;
  readonly insnAddrs: readonly number[];
  readonly targetSymbol: string | null;
  readonly targetAddr: number | null;

  constructor(init: LinkedRegionInit) {
    this.patch = init.patch;
    this.kind = init.kind;
    this.address = init.address;
    this.data = init.data;
    this.textEnd = init.textEnd ?? null;
    this.insnAddrs = init.insnAddrs ?? [];
    this.targetSymbol = init.targetSymbol ?? null;
    this.targetAddr = init.targetAddr ?? null;
  }

  get size(): number {
    return this.data.length;
  }

  get end(): number {
    return this.address + this.data.length;
  }

  get sha256(): string {
    return sha256Bytes(this.data);
  }
}

export interface LinkedArtifact {
  readonly patchId: string;
  readonly version: string;
  readonly board: string;
  readonly release: string;
  readonly busAbi: number | null;
  readonly requires: readonly string[];
  readonly lifecycleSlot: number | null;
  readonly inputsSha256: string;
  readonly regions: readonly LinkedRegion[];
  readonly symbols: Readonly<Record<string, number>>;
  readonly ramSpans: readonly (readonly [number, number])[];
  readonly slotSpans: readonly (readonly [number, number])[];
  readonly framSpans: readonly (readonly [number, number])[];
}

export interface SidecarRegion {
  patch: string;
  kind: string;
  address: number;
  size: number;
  sha256: string;
  text_end?: number | null;
}

export interface SidecarAllocation {
  ram: number[][];
  slots: number[][];
  fram: number[][];
}

export interface SidecarExpectedCallback {
  slot: number;
  patch: string;
  event: string;
  reason: number;
}

export interface SidecarExpectedPass {
  pass: number;
  slow_pulse: boolean;
  callbacks: SidecarExpectedCallback[];
}

export interface WorkspaceClientConfig {
  lifecycle_slot: number;
  owner: number;
  max_size: number;
}

export interface ContractSidecar {
  schema_version: number;
  observer_protocol_version: number;
  board: string;
  release: string;
  scenario: string;
  patches: string[];
  dependencies: Record<string, string[]>;
  abis: Record<string, number>;
  inputs_sha256: Record<string, string>;
  regions: SidecarRegion[];
  allocations: Record<string, SidecarAllocation>;
  bindings: {
    hook_site: number;
    hook_continuation: number;
    scheduler_stub: number;
    lifecycle_cancel: number;
    lifecycle_slots: Record<
      string,
      {
        patch: string;
        symbol: string;
        entry: number;
        ptr_addr: number;
      }
    >;
    scratch_api: {
      acquire: number;
      inspect: number;
      finish: number;
      confirm: number;
      header_ram: number[];
      payload_ram: number[];
    };
  };
  workspace_clients: Record<string, WorkspaceClientConfig>;
  executable_entries: Record<
    string,
    {
      code_spans: number[][];
      rodata_spans: number[][];
      insn_addrs: number[];
    }
  >;
  symbols: Record<string, Record<string, number>>;
  limits: {
    max_callback_insns: number;
    max_callback_stack_bytes: number;
    max_run_insns: number;
    initial_sp: number;
    stack_floor: number;
  };
  expected_passes: SidecarExpectedPass[];
}

export type ObserverRecord = Record<string, unknown>;

export interface ContractMetrics {
  total_insns: number;
  run_insn_ceiling: number;
  max_callback_insns: number;
  callback_insn_ceiling: number;
  max_callback_stack_bytes: number;
  callback_stack_ceiling: number;
  events_emitted: number;
  callbacks: Array<{
    pass: number;
    slot: number;
    patch: string;
    event: string;
    insns: number;
    stack_bytes: number;
  }>;
  host_median_off_ms?: number;
  host_median_on_ms?: number;
}

function sha256Bytes(data: Buffer): string {
  return createHash("sha256").update(data).digest("hex");
}

function parseSymtab(symtabListing: string): Record<string, number> {
  const symbols: Record<string, number> = {};
  for (const line of symtabListing.split(/\r?\n/)) {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 5) continue;
    if (!/^[0-9a-fA-F]+$/.test(fields[0])) continue;
    if (fields.slice(1, -1).includes("*ABS*")) continue;
    const name = fields[fields.length - 1];
    if (name.startsWith(".") && !name.startsWith(".L")) continue;
    symbols[name] = Number.parseInt(fields[0], 16);
  }
  return symbols;
}

function hashPatchInputs(spec: PatchSpec, target: PatchTarget): string {
  const h = createHash("sha256");
  const specPath = join(spec.root, "patch.toml");
  if (existsSync(specPath) && statSync(specPath).isFile()) {
    h.update("patch.toml\0", "utf8");
    h.update(readFileSync(specPath));
    h.update("\0", "utf8");
  }
  for (const place of target.places) {
    for (const rel of [...place.sources, ...place.headers]) {
      h.update(rel, "utf8");
      h.update("\0", "utf8");
      h.update(readFileSync(join(spec.root, rel)));
      h.update("\0", "utf8");
    }
  }
  return h.digest("hex");
}

export function collectLinkedPatch(
  patchDir: string,
  bindir: string,
  options: { board?: string; gccImage?: string | null } = {},
): LinkedArtifact {
  const board = options.board ?? "main";
  const gccImage = options.gccImage ?? null;
  const patchName = basename(patchDir);
  const spec = readPatchSpec(join(patchDir, "patch.toml"));
  const target = spec.targets[board];
  if (!target) {
    throw new Error(`patches/${patchName}: missing target.${board}`);
  }
  const objdump = join(bindir, "h8300-elf-objdump");

  const tmp = mkdtempSync(join(tmpdir(), `ft891-contract-${patchName}-`));
  try {
    const work = join(tmp, board);
    const regions = linkH8Target(target, spec.root, bindir, gccImage, work);
    const linkedElf = join(work, "linked.elf");
    const symtab = runChecked(objdump, ["-t", linkedElf]).toString("utf8");
    const symbols = parseSymtab(symtab);
    const textEnds = parsePlaceTextEnds(symtab);

    const collected: LinkedRegion[] = [];
    const nPlaces = target.places.length;
    const nHooks = target.hooks.length;

    for (let i = 0; i < nPlaces; i++) {
      const region = regions[i];
      const textEnd = textEnds.get(i) ?? region.address + region.data.length;
      let insns: number[] = [];
      if (textEnd > region.address) {
        const listing = runChecked(objdump, [
          "-d",
          "-j",
          `.place${i}`,
          `--stop-address=${hex(textEnd)}`,
          linkedElf,
        ]).toString("utf8");
        insns = parseInstructions(listing).map(ins => ins.addr);
      }
      collected.push(
        new LinkedRegion({
          patch: patchName,
          kind: "place",
          address: region.address,
          data: region.data,
          textEnd,
          insnAddrs: insns,
        }),
      );
    }

    for (let i = 0; i < nHooks; i++) {
      const hook = target.hooks[i];
      const region = regions[nPlaces + i];
      const hookListing = runChecked(objdump, ["-d", "-j", `.hook${i}`, linkedElf]).toString("utf8");
      const insns = parseInstructions(hookListing).map(ins => ins.addr);
      collected.push(
        new LinkedRegion({
          patch: patchName,
          kind: "hook",
          address: region.address,
          data: region.data,
          textEnd: region.address + region.data.length,
          insnAddrs: insns,
          targetSymbol: hook.symbol,
          targetAddr: symbols[hook.symbol] ?? null,
        }),
      );
    }

    for (let i = 0; i < target.ptrs.length; i++) {
      const ptr = target.ptrs[i];
      const region = regions[nPlaces + nHooks + i];
      const targetAddr = region.data.readUInt32BE(0);
      collected.push(
        new LinkedRegion({
          patch: patchName,
          kind: "ptr",
          address: region.address,
          data: region.data,
          textEnd: region.address, // pointer table is non-executable data
          insnAddrs: [],
          targetSymbol: ptr.symbol,
          targetAddr,
        }),
      );
    }

    const ramClaims = board === "main" ? spec.allocations.mainRam : [];
    const slotClaims =
      board === "main"
        ? spec.allocations.mainSlots
        : board === "panel"
          ? spec.allocations.panelSlots
          : [];

    return {
      patchId: patchName,
      version: spec.version,
      board,
      release: target.baseName,
      busAbi: spec.busAbi,
      requires: [...spec.requires],
      lifecycleSlot: spec.lifecycle ? spec.lifecycle.slot : null,
      inputsSha256: hashPatchInputs(spec, target),
      regions: collected,
      symbols,
      ramSpans: ramClaims.map(a => [a.start, a.end] as const),
      slotSpans: slotClaims.map(a => [a.start, a.end] as const),
      framSpans: spec.allocations.fram.map(a => [a.start, a.end] as const),
    };
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
}

function borrowerAssembly(fault: string | null): string {
  if (
    fault !== null &&
    fault !== "oob_read" &&
    fault !== "restored_write" &&
    fault !== "use_after_confirm"
  ) {
    throw new Error(`unknown borrower fault mode: ${JSON.stringify(fault)}`);
  }

  let tickFault = "";
  if (fault === "oob_read") {
    tickFault =
      "\t.global _tb_fault_oob_read\n" +
      "_tb_fault_oob_read:\n" +
      "\tmov.b @(4, er1), r2l\t\t; one-change fault: read offset 4 and ignore\n" +
      "\tsub.b r2l, r2l\n";
  } else if (fault === "restored_write") {
    tickFault =
      "\tmov.b #0x5a, r2l\t\t; one-change fault: write offset 4\n" +
      "\t.global _tb_fault_restored_write\n" +
      "_tb_fault_restored_write:\n" +
      "\tmov.b r2l, @(4, er1)\n" +
      "\tsub.b r2l, r2l\t\t\t; restore known post-wipe fixture value (0x00)\n" +
      "\tmov.b r2l, @(4, er1)\n";
  }

  let postConfirmFault = "";
  if (fault === "use_after_confirm") {
    postConfirmFault =
      `\tmov.l @${hex(BORROWER_SAVED_PTR_RAM)}:24, er1\n` +
      "\tsub.b r2l, r2l\n" +
      "\t.global _tb_fault_use_after_confirm\n" +
      "_tb_fault_use_after_confirm:\n" +
      "\tmov.b r2l, @er1\t\t\t; one-change fault: write saved ptr after confirm\n";
  }

  return `\t.h8300sx
\t.text
\t.global _tb_lifecycle
_tb_lifecycle:
\tcmp.b #0, r0l
\tbeq .Ltb_init
\tcmp.b #1, r0l
\tbeq .Ltb_tick
\tcmp.b #2, r0l
\tbeq .Ltb_cancel
\tcmp.b #3, r0l
\tbeq .Ltb_cleanup
\trts

.Ltb_init:
\tsub.l er0, er0
\tmov.l er0, @${hex(BORROWER_TOKEN_RAM)}:24
\tmov.l er0, @${hex(BORROWER_SAVED_PTR_RAM)}:24
\trts

.Ltb_tick:
\tmov.l #${BORROWER_OWNER}, er0
\tmov.l #${BORROWER_MAX_SIZE}, er1
\tmov.l #4, er2
\tjsr @${hex(SB_ACQUIRE_ENTRY)}:24
\tmov.l er0, er0
\tbeq .Ltb_done
\tmov.l er0, @${hex(BORROWER_TOKEN_RAM)}:24
\tjsr @${hex(SB_INSPECT_ENTRY)}:24
\tcmp.l #2, er0
\tbne .Ltb_done
\tmov.l er1, @${hex(BORROWER_SAVED_PTR_RAM)}:24
\tmov.b @(3, er1), r2l
\tadd.b #0x3c, r2l
\tmov.b r2l, @(3, er1)
${tickFault}\tmov.b #7, r0l
\tjsr @${hex(LC_CANCEL_ENTRY)}:24
\trts

.Ltb_cancel:
\trts

.Ltb_cleanup:
\tmov.l @${hex(BORROWER_TOKEN_RAM)}:24, er0
\tbeq .Ltb_done
\tjsr @${hex(SB_INSPECT_ENTRY)}:24
\tcmp.l #3, er0
\tbne .Ltb_done
\tmov.b @(3, er1), r2l
\txor.b #0x0f, r2l
\tmov.b r2l, @(3, er1)
\tmov.l @${hex(BORROWER_TOKEN_RAM)}:24, er0
\tjsr @${hex(SB_CONFIRM_ENTRY)}:24
\tsub.l er0, er0
\tmov.l er0, @${hex(BORROWER_TOKEN_RAM)}:24
${postConfirmFault}.Ltb_done:
\trts
`;
}

export function linkTestBorrower(
  bindir: string,
  options: { fault?: string | null; includeSlotPtr?: boolean } = {},
): LinkedArtifact {
  const fault = options.fault ?? null;
  const includeSlotPtr = options.includeSlotPtr ?? true;
  const asBin = join(bindir, "h8300-elf-as");
  const ldBin = join(bindir, "h8300-elf-ld");
  const objcopy = join(bindir, "h8300-elf-objcopy");
  const objdump = join(bindir, "h8300-elf-objdump");
  const srcText = borrowerAssembly(fault);

  const work = mkdtempSync(join(tmpdir(), "ft891-borrower-"));
  try {
    const src = join(work, "borrower.s");
    const obj = join(work, "borrower.o");
    writeFileSync(src, srcText, "ascii");
    runChecked(asBin, ["-mach=h8300sx", "-o", obj, src]);

    let ptrSection = "";
    let ptrObjArgs: string[] = [];
    if (includeSlotPtr) {
      const ptrSrc = join(work, "ptr0.s");
      const ptrObj = join(work, "ptr0.o");
      writeFileSync(ptrSrc, ".h8300sx\n.text\n\t.long _tb_lifecycle\n", "ascii");
      runChecked(asBin, ["-mach=h8300sx", "-o", ptrObj, ptrSrc]);
      ptrSection = `  .ptr0 ${hex(BORROWER_SLOT_PTR_ADDR)} : { ptr0.o(.text) }\n`;
      ptrObjArgs = ["ptr0.o"];
    }

    const ldScript = `OUTPUT_FORMAT("elf32-h8300")
OUTPUT_ARCH(h8300sx)
SECTIONS {
  .place0 ${hex(BORROWER_CODE_ADDR)} : { borrower.o(.text .text.*) __place0_text_end = .; borrower.o(.rodata .rodata.*) }
${ptrSection}  /DISCARD/ : { *(.comment .note.GNU-stack) }
}
`;
    writeFileSync(join(work, "borrower.x"), ldScript, "ascii");
    runChecked(
      ldBin,
      [
        "-m",
        "h8300sxelf",
        "--no-relax",
        "-T",
        "borrower.x",
        "-o",
        "borrower.elf",
        "borrower.o",
        ...ptrObjArgs,
      ],
      { cwd: work },
    );

    const elfPath = join(work, "borrower.elf");
    const symtab = runChecked(objdump, ["-t", elfPath]).toString("utf8");
    const symbols = parseSymtab(symtab);
    const textEnds = parsePlaceTextEnds(symtab);
    const placeRaw = join(work, "place0.bin");
    runChecked(objcopy, ["-j", ".place0", "-O", "binary", "borrower.elf", placeRaw], { cwd: work });
    const placeBytes = readFileSync(placeRaw);
    const textEnd = textEnds.get(0) ?? BORROWER_CODE_ADDR + placeBytes.length;
    const listing = runChecked(objdump, [
      "-d",
      "-j",
      ".place0",
      `--stop-address=${hex(textEnd)}`,
      elfPath,
    ]).toString("utf8");
    const insns = parseInstructions(listing).map(ins => ins.addr);

    const regions: LinkedRegion[] = [
      new LinkedRegion({
        patch: "test-borrower",
        kind: "place",
        address: BORROWER_CODE_ADDR,
        data: placeBytes,
        textEnd,
        insnAddrs: insns,
      }),
    ];
    if (includeSlotPtr) {
      const ptrRaw = join(work, "ptr0.bin");
      runChecked(objcopy, ["-j", ".ptr0", "-O", "binary", "borrower.elf", ptrRaw], { cwd: work });
      const ptrBytes = readFileSync(ptrRaw);
      regions.push(
        new LinkedRegion({
          patch: "test-borrower",
          kind: "ptr",
          address: BORROWER_SLOT_PTR_ADDR,
          data: ptrBytes,
          textEnd: BORROWER_SLOT_PTR_ADDR,
          insnAddrs: [],
          targetSymbol: "_tb_lifecycle",
          targetAddr: ptrBytes.readUInt32BE(0),
        }),
      );
    }

    return {
      patchId: "test-borrower",
      version: "0.0.0-test",
      board: "main",
      release: "01-10",
      busAbi: null,
      requires: ["lifecycle-bus", "scratch-bus"],
      lifecycleSlot: includeSlotPtr ? BORROWER_SLOT : null,
      inputsSha256: sha256Bytes(Buffer.from(srcText, "ascii")),
      regions,
      symbols,
      ramSpans: [[BORROWER_RAM_START, BORROWER_RAM_END]],
      slotSpans: [],
      framSpans: [],
    };
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

function harnessAndStubsAssembly(): string {
  return `\t.h8300sx
\t.section .harness, "ax"
\t.global _start
_start:
\tmov.l #${hex(INITIAL_SP)}, er7

\t; Pass 1: slow pulse = 0 (INIT)
\tsub.b r0l, r0l
\tmov.b r0l, @${hex(DIAL_MOTION_FLAGS)}:24
\tmov.b #1, r0l
\tmov.b r0l, @${hex(HARNESS_PASS_RAM)}:24
\tjsr @${hex(HOOK_ADDR)}:24
\tbsr .Lcheck_post_stock:16

\t; Pass 2: slow pulse = 0 (no callbacks)
\tsub.b r0l, r0l
\tmov.b r0l, @${hex(DIAL_MOTION_FLAGS)}:24
\tmov.b #2, r0l
\tmov.b r0l, @${hex(HARNESS_PASS_RAM)}:24
\tjsr @${hex(HOOK_ADDR)}:24
\tbsr .Lcheck_post_stock:16

\t; Pass 3: slow pulse = 1 (TICK -> acquire, inspect, R/W offset 3, cancel(7))
\tmov.b #1, r0l
\tmov.b r0l, @${hex(DIAL_MOTION_FLAGS)}:24
\tmov.b #3, r0l
\tmov.b r0l, @${hex(HARNESS_PASS_RAM)}:24
\tjsr @${hex(HOOK_ADDR)}:24
\tbsr .Lcheck_post_stock:16

\t; Pass 4: slow pulse = 0 (CANCEL(7) all, CLEANUP(7) all -> confirm -> FREE)
\tsub.b r0l, r0l
\tmov.b r0l, @${hex(DIAL_MOTION_FLAGS)}:24
\tmov.b #4, r0l
\tmov.b r0l, @${hex(HARNESS_PASS_RAM)}:24
\tjsr @${hex(HOOK_ADDR)}:24
\tbsr .Lcheck_post_stock:16

\t; Copy [sb_phase, sb_reason, sb_data[0..7]] to HARNESS_MSG_BUF and write via 0xc7
\tmov.b @0xff909a:24, r0l
\tmov.b r0l, @${hex(HARNESS_MSG_BUF)}:24
\tmov.b @0xff909b:24, r0l
\tmov.b r0l, @${hex(HARNESS_MSG_BUF + 1)}:24
\tmov.l @${hex(SB_PAYLOAD_START)}:24, er0
\tmov.l er0, @${hex(HARNESS_MSG_BUF + 2)}:24
\tmov.l @${hex(SB_PAYLOAD_START + 4)}:24, er0
\tmov.l er0, @${hex(HARNESS_MSG_BUF + 6)}:24
\tmov.l #1, er0
\tmov.l #${hex(HARNESS_MSG_BUF)}, er1
\tmov.l #10, er2
\t.long 0x5e0000c7\t\t; jsr @0x0000c7:24 (GNU sim magic write syscall)

\t; Clean exit(0)
\tmov.w #0xdead, r1
\tmov.w #0xbeef, r2
\tsub.b r0h, r0h
\tsleep

.Lcheck_post_stock:
\tstc ccr, r0l
\tcmp.b #${hex(POST_STOCK_CCR)}, r0l
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[1])}, er1
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[2])}, er2
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[3])}, er3
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[4])}, er4
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[5])}, er5
\tbne .Lbad_restore
\tcmp.l #${hex(POST_STOCK_ER[6])}, er6
\tbne .Lbad_restore
\trts

.Lbad_restore:
\tmov.w #0xdead, r1
\tmov.w #0xbeef, r2
\tmov.b #42, r0h
\tsleep

\t.section .hook_cont, "ax"
\t.global _hook_continuation
_hook_continuation:
\trts

\t.section .sched_stub, "ax"
\t.global _scheduler_and_timers_task_stub
_scheduler_and_timers_task_stub:
\tmov.b @${hex(STUB_SCHED_COUNT)}:24, r0l
\tadd.b #1, r0l
\tmov.b r0l, @${hex(STUB_SCHED_COUNT)}:24
\tmov.l #${hex(POST_STOCK_ER[0])}, er0
\tmov.l #${hex(POST_STOCK_ER[1])}, er1
\tmov.l #${hex(POST_STOCK_ER[2])}, er2
\tmov.l #${hex(POST_STOCK_ER[3])}, er3
\tmov.l #${hex(POST_STOCK_ER[4])}, er4
\tmov.l #${hex(POST_STOCK_ER[5])}, er5
\tmov.l #${hex(POST_STOCK_ER[6])}, er6
\tldc #${hex(POST_STOCK_CCR)}, ccr
\trts
`;
}

export function linkHarnessStubs(bindir: string): LinkedRegion[] {
  const asBin = join(bindir, "h8300-elf-as");
  const ldBin = join(bindir, "h8300-elf-ld");
  const objcopy = join(bindir, "h8300-elf-objcopy");
  const objdump = join(bindir, "h8300-elf-objdump");

  const work = mkdtempSync(join(tmpdir(), "ft891-stubs-"));
  try {
    const src = join(work, "stubs.s");
    const obj = join(work, "stubs.o");
    writeFileSync(src, harnessAndStubsAssembly(), "ascii");
    runChecked(asBin, ["-mach=h8300sx", "-o", obj, src]);
    const ldScript = `OUTPUT_FORMAT("elf32-h8300")
OUTPUT_ARCH(h8300sx)
ENTRY(_start)
SECTIONS {
  .harness ${hex(HARNESS_ADDR)} : { stubs.o(.harness) }
  .hook_cont ${hex(HOOK_CONT_ADDR)} : { stubs.o(.hook_cont) }
  .sched_stub ${hex(SCHED_STUB_ADDR)} : { stubs.o(.sched_stub) }
  /DISCARD/ : { *(.comment .note.GNU-stack) }
}
`;
    writeFileSync(join(work, "stubs.x"), ldScript, "ascii");
    runChecked(
      ldBin,
      ["-m", "h8300sxelf", "--no-relax", "-T", "stubs.x", "-o", "stubs.elf", "stubs.o"],
      { cwd: work },
    );

    const elfPath = join(work, "stubs.elf");
    const regions: LinkedRegion[] = [];
    const specs: readonly [string, number][] = [
      [".harness", HARNESS_ADDR],
      [".hook_cont", HOOK_CONT_ADDR],
      [".sched_stub", SCHED_STUB_ADDR],
    ];
    for (const [sec, addr] of specs) {
      const raw = join(work, `${sec.slice(1)}.bin`);
      runChecked(objcopy, ["-j", sec, "-O", "binary", "stubs.elf", raw], { cwd: work });
      const data = readFileSync(raw);
      const listing = runChecked(objdump, ["-d", "-j", sec, elfPath]).toString("utf8");
      const insns = parseInstructions(listing).map(ins => ins.addr);
      regions.push(
        new LinkedRegion({
          patch: "harness",
          kind: "stub",
          address: addr,
          data,
          textEnd: addr + data.length,
          insnAddrs: insns,
        }),
      );
    }
    return regions;
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

export function checkRegionCollisions(
  regions: readonly LinkedRegion[],
  ramSpans: readonly (readonly [string, number, number])[],
): void {
  const ordered = [...regions].sort((a, b) => a.address - b.address || a.end - b.end);
  for (let i = 1; i < ordered.length; i++) {
    const prev = ordered[i - 1];
    const curr = ordered[i];
    if (curr.address < prev.end) {
      throw new Error(
        `region collision: ${prev.patch}:${prev.kind} ` +
          `[${hex(prev.address)}, ${hex(prev.end)}) overlaps ` +
          `${curr.patch}:${curr.kind} [${hex(curr.address)}, ${hex(curr.end)})`,
      );
    }
  }
  const orderedRam = [...ramSpans].sort((a, b) => a[1] - b[1] || a[2] - b[2]);
  for (let i = 1; i < orderedRam.length; i++) {
    const prev = orderedRam[i - 1];
    const curr = orderedRam[i];
    if (curr[1] < prev[2]) {
      throw new Error(
        `RAM collision: ${prev[0]} [${hex(prev[1])}, ${hex(prev[2])}) overlaps ` +
          `${curr[0]} [${hex(curr[1])}, ${hex(curr[2])})`,
      );
    }
  }
}

export function buildSyntheticElf(entry: number, regions: readonly LinkedRegion[]): Buffer {
  const segments = [...regions].sort((a, b) => a.address - b.address);
  const ehdrSize = 52;
  const phdrSize = 32;
  const phnum = segments.length;
  const dataOff = ehdrSize + phdrSize * phnum;

  const ehdr = Buffer.alloc(ehdrSize, 0);
  Buffer.from([0x7f, 0x45, 0x4c, 0x46, 0x01, 0x02, 0x01]).copy(ehdr, 0);
  ehdr.writeUInt16BE(2, 16); // ET_EXEC
  ehdr.writeUInt16BE(46, 18); // EM_H8_300
  ehdr.writeUInt32BE(1, 20); // EV_CURRENT
  ehdr.writeUInt32BE((entry & 0x00ffffff) >>> 0, 24);
  ehdr.writeUInt32BE(ehdrSize, 28); // phoff
  ehdr.writeUInt32BE(0, 32); // shoff
  ehdr.writeUInt32BE(0, 36); // flags
  ehdr.writeUInt16BE(ehdrSize, 40);
  ehdr.writeUInt16BE(phdrSize, 42);
  ehdr.writeUInt16BE(phnum, 44);
  ehdr.writeUInt16BE(0, 46);
  ehdr.writeUInt16BE(0, 48);
  ehdr.writeUInt16BE(0, 50);

  const phdrs: Buffer[] = [];
  const payloads: Buffer[] = [];
  let offset = dataOff;
  for (const region of segments) {
    const flags = region.insnAddrs.length > 0 ? 5 : 4; // PF_R|PF_X for code, PF_R for data/ptrs
    const ph = Buffer.alloc(phdrSize, 0);
    ph.writeUInt32BE(1, 0); // PT_LOAD
    ph.writeUInt32BE(offset >>> 0, 4);
    ph.writeUInt32BE(region.address >>> 0, 8);
    ph.writeUInt32BE(region.address >>> 0, 12);
    ph.writeUInt32BE(region.data.length >>> 0, 16);
    ph.writeUInt32BE(region.data.length >>> 0, 20);
    ph.writeUInt32BE(flags >>> 0, 24);
    ph.writeUInt32BE(2, 28);
    phdrs.push(ph);
    payloads.push(region.data);
    offset += region.data.length;
  }
  return Buffer.concat([ehdr, ...phdrs, ...payloads]);
}

const ELF_BE_MAGIC = Buffer.from([0x7f, 0x45, 0x4c, 0x46, 0x01, 0x02]);

export function loadElfSegments(elfBytes: Buffer): Map<number, number> {
  if (elfBytes.length < 52 || !elfBytes.subarray(0, 6).equals(ELF_BE_MAGIC)) {
    throw new ContractFailure("image.hash", "not a valid big-endian ELF32 image");
  }
  const phoff = elfBytes.readUInt32BE(28);
  const phentsize = elfBytes.readUInt16BE(42);
  const phnum = elfBytes.readUInt16BE(44);
  const mem = new Map<number, number>();
  for (let i = 0; i < phnum; i++) {
    const off = phoff + i * phentsize;
    if (off + 32 > elfBytes.length) {
      throw new ContractFailure("image.hash", "truncated ELF program header table");
    }
    const pType = elfBytes.readUInt32BE(off);
    if (pType !== 1) continue;
    const pOffset = elfBytes.readUInt32BE(off + 4);
    const pPaddr = elfBytes.readUInt32BE(off + 12) & 0x00ffffff;
    const pFilesz = elfBytes.readUInt32BE(off + 16);
    const pMemsz = elfBytes.readUInt32BE(off + 20);
    const chunk = elfBytes.subarray(pOffset, pOffset + pFilesz);
    for (let idx = 0; idx < chunk.length; idx++) {
      mem.set((pPaddr + idx) & 0x00ffffff, chunk[idx]);
    }
    for (let idx = pFilesz; idx < pMemsz; idx++) {
      mem.set((pPaddr + idx) & 0x00ffffff, 0);
    }
  }
  return mem;
}

export function buildSidecar(options: {
  scenario: string;
  artifacts: readonly LinkedArtifact[];
  extraRegions: readonly LinkedRegion[];
  workspaceClients: Record<string, WorkspaceClientConfig>;
  expectedPasses: SidecarExpectedPass[];
}): ContractSidecar {
  const { scenario, artifacts, extraRegions, workspaceClients, expectedPasses } = options;
  const allRegions: LinkedRegion[] = [];
  const ramCheck: Array<[string, number, number]> = [];
  const lifecycleSlots: ContractSidecar["bindings"]["lifecycle_slots"] = {};
  const allocations: Record<string, SidecarAllocation> = {};
  const symbols: Record<string, Record<string, number>> = {};
  const executableEntries: ContractSidecar["executable_entries"] = {};
  const inputsSha256: Record<string, string> = {};
  const dependencies: Record<string, string[]> = {};
  const abis: Record<string, number> = {};

  for (const art of artifacts) {
    inputsSha256[art.patchId] = art.inputsSha256;
    dependencies[art.patchId] = [...art.requires];
    if (art.busAbi !== null) {
      abis[art.patchId] = art.busAbi;
    }
    allocations[art.patchId] = {
      ram: art.ramSpans.map(([lo, hi]) => [lo, hi]),
      slots: art.slotSpans.map(([lo, hi]) => [lo, hi]),
      fram: art.framSpans.map(([lo, hi]) => [lo, hi]),
    };
    for (const [lo, hi] of art.ramSpans) {
      ramCheck.push([art.patchId, lo, hi]);
    }
    symbols[art.patchId] = { ...art.symbols };

    const codeSpans: number[][] = [];
    const rodataSpans: number[][] = [];
    const insnAddrs: number[] = [];
    for (const region of art.regions) {
      allRegions.push(region);
      if (region.kind === "place") {
        const textEnd = region.textEnd !== null ? region.textEnd : region.end;
        if (textEnd > region.address) {
          codeSpans.push([region.address, textEnd]);
        }
        if (region.end > textEnd) {
          rodataSpans.push([textEnd, region.end]);
        }
        insnAddrs.push(...region.insnAddrs);
      } else if (region.kind === "hook") {
        codeSpans.push([region.address, region.end]);
        insnAddrs.push(...region.insnAddrs);
      } else if (
        region.kind === "ptr" &&
        ((region.address >= LIFECYCLE_TABLE_START && region.address < LIFECYCLE_TABLE_END) ||
          (region.address >= LIFECYCLE_TABLE_EXT_START && region.address < LIFECYCLE_TABLE_EXT_END))
      ) {
        const slotIdx =
          region.address < LIFECYCLE_TABLE_END
            ? Math.floor((region.address - LC_HANDLERS_BASE) / PTR_SIZE)
            : 8 + Math.floor((region.address - LC_HANDLERS_EXT_BASE) / PTR_SIZE);
        lifecycleSlots[String(slotIdx)] = {
          patch: art.patchId,
          symbol: region.targetSymbol ?? "",
          entry: region.targetAddr ?? 0,
          ptr_addr: region.address,
        };
      }
    }
    executableEntries[art.patchId] = {
      code_spans: codeSpans,
      rodata_spans: rodataSpans,
      insn_addrs: [...new Set(insnAddrs)].sort((a, b) => a - b),
    };
  }

  allRegions.push(...extraRegions);
  checkRegionCollisions(allRegions, ramCheck);

  return {
    schema_version: SCHEMA_VERSION,
    observer_protocol_version: OBSERVER_PROTOCOL_VERSION,
    board: "main",
    release: "01-10",
    scenario,
    patches: artifacts.map(art => art.patchId),
    dependencies,
    abis,
    inputs_sha256: inputsSha256,
    regions: [...allRegions]
      .sort((a, b) => a.address - b.address)
      .map(r => ({
        patch: r.patch,
        kind: r.kind,
        address: r.address,
        size: r.size,
        sha256: r.sha256,
        text_end: r.textEnd,
      })),
    allocations,
    bindings: {
      hook_site: HOOK_ADDR,
      hook_continuation: HOOK_CONT_ADDR,
      scheduler_stub: SCHED_STUB_ADDR,
      lifecycle_cancel: LC_CANCEL_ENTRY,
      lifecycle_slots: lifecycleSlots,
      scratch_api: {
        acquire: SB_ACQUIRE_ENTRY,
        inspect: SB_INSPECT_ENTRY,
        finish: SB_FINISH_ENTRY,
        confirm: SB_CONFIRM_ENTRY,
        header_ram: [SB_HEADER_START, SB_HEADER_END],
        payload_ram: [SB_PAYLOAD_START, SB_PAYLOAD_END],
      },
    },
    workspace_clients: workspaceClients,
    executable_entries: executableEntries,
    symbols,
    limits: {
      max_callback_insns: MAX_CALLBACK_INSNS,
      max_callback_stack_bytes: MAX_CALLBACK_STACK_BYTES,
      max_run_insns: MAX_RUN_INSNS,
      initial_sp: INITIAL_SP,
      stack_floor: STACK_FLOOR,
    },
    expected_passes: expectedPasses,
  };
}

export function verifyElfMatchesSidecar(
  elfBytes: Buffer,
  sidecar: Pick<ContractSidecar, "scenario" | "board" | "regions">,
): void {
  const scenario = sidecar.scenario ?? "";
  const board = sidecar.board ?? "main";
  const mem = loadElfSegments(elfBytes);
  for (const region of sidecar.regions ?? []) {
    const { address: addr, size, sha256: expectedHash } = region;
    const actualBytes = Buffer.alloc(size);
    for (let off = 0; off < size; off++) {
      const a = (addr + off) & 0x00ffffff;
      const b = mem.get(a);
      if (b === undefined) {
        throw new ContractFailure(
          "image.hash",
          `region ${region.patch}:${region.kind} missing loaded byte at ${hex(a)}`,
          {
            scenario,
            board,
            patch: region.patch,
            expected: expectedHash,
            actual: "<unmapped>",
          },
        );
      }
      actualBytes[off] = b;
    }
    const actualHash = sha256Bytes(actualBytes);
    if (actualHash !== expectedHash) {
      throw new ContractFailure(
        "image.hash",
        `loaded bytes for ${region.patch}:${region.kind} ` +
          `[${hex(addr)}, ${hex(addr + size)}) do not match sidecar digest`,
        {
          scenario,
          board,
          patch: region.patch,
          expected: expectedHash,
          actual: actualHash,
        },
      );
    }
  }
}

export function buildWatchSpec(sidecar: ContractSidecar): string {
  const lines = [
    `version ${OBSERVER_PROTOCOL_VERSION}`,
    `board ${sidecar.board}`,
    "max_events 65536",
  ];
  for (const patchId of sidecar.patches) {
    for (const [lo, hi] of sidecar.executable_entries[patchId].code_spans) {
      lines.push(`watch origin rw ${hex(lo)} ${hex(hi)}`);
    }
  }
  for (const patchId of sidecar.patches) {
    for (const [lo, hi] of sidecar.allocations[patchId].ram) {
      lines.push(`watch dest rw ${hex(lo)} ${hex(hi)}`);
    }
  }
  lines.push("watch control all");
  return `${lines.join("\n")}\n`;
}

export function probeObserverSupport(sim: string): void {
  const tmpDir = mkdtempSync(join(tmpdir(), "ft891-obs-probe-"));
  try {
    // Tiny 1-instruction ELF: sleep at 0x1000
    const elfRegion = new LinkedRegion({
      patch: "probe",
      kind: "stub",
      address: 0x1000,
      data: Buffer.from([0x01, 0x80]),
      insnAddrs: [0x1000],
    });
    const elf = join(tmpDir, "probe.elf");
    const watches = join(tmpDir, "watches.txt");
    const events = join(tmpDir, "events.ndjson");
    writeFileSync(elf, buildSyntheticElf(0x1000, [elfRegion]));
    writeFileSync(watches, `version ${OBSERVER_PROTOCOL_VERSION}\n`, "utf8");
    const proc = spawnSync(
      sim,
      ["--h8300sx", "--observe", watches, "--events", events, elf],
      {
        encoding: "utf8",
        timeout: SUBPROCESS_TIMEOUT_MS,
      },
    );
    if (proc.error || proc.status !== 0 || !existsSync(events) || !statSync(events).isFile()) {
      const errDetail = proc.error ? proc.error.message : (proc.stderr ?? "").trim();
      throw new ContractFailure(
        "observer.unsupported",
        `configured simulator ${sim} does not support --observe/--events ` +
          `(exit=${proc.status}, stderr=${JSON.stringify(errDetail)}); ` +
          "refusing silent fallback",
      );
    }
    let lines: ObserverRecord[];
    try {
      lines = readFileSync(events, "utf8")
        .split(/\r?\n/)
        .filter(line => line.trim().length > 0)
        .map(line => JSON.parse(line) as ObserverRecord);
    } catch (exc) {
      throw new ContractFailure(
        "observer.unsupported",
        `simulator ${sim} produced invalid observer stream: ${exc instanceof Error ? exc.message : String(exc)}`,
        { cause: exc },
      );
    }
    if (
      lines.length < 2 ||
      lines[0].type !== "header" ||
      lines[0].version !== OBSERVER_PROTOCOL_VERSION ||
      lines[lines.length - 1].type !== "summary" ||
      lines[lines.length - 1].completed !== true
    ) {
      throw new ContractFailure(
        "observer.unsupported",
        `simulator ${sim} observer stream failed protocol v${OBSERVER_PROTOCOL_VERSION} handshake`,
      );
    }
  } finally {
    rmSync(tmpDir, { recursive: true, force: true });
  }
}

export function parseEventStream(
  rawText: string,
  options: { scenario?: string; board?: string } = {},
): [ObserverRecord, ObserverRecord[], ObserverRecord] {
  const scenario = options.scenario ?? "";
  const board = options.board ?? "main";
  const rawLines = rawText.split(/\r?\n/).filter(line => line.trim().length > 0);
  if (rawLines.length === 0) {
    throw new ContractFailure("stream.truncated", "observer event stream is empty", {
      scenario,
      board,
    });
  }
  const records: ObserverRecord[] = [];
  for (let i = 0; i < rawLines.length; i++) {
    const idx = i + 1;
    let parsed: unknown;
    try {
      parsed = JSON.parse(rawLines[i]);
    } catch (exc) {
      throw new ContractFailure(
        "stream.truncated",
        `malformed or truncated JSON on line ${idx}: ${exc instanceof Error ? exc.message : String(exc)}`,
        { scenario, board, cause: exc },
      );
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new ContractFailure("stream.truncated", `expected JSON object on line ${idx}`, {
        scenario,
        board,
      });
    }
    records.push(parsed as ObserverRecord);
  }

  const header = records[0];
  const summary = records[records.length - 1];
  if (header.type !== "header") {
    throw new ContractFailure(
      "stream.truncated",
      "missing header record at start of event stream",
      { scenario, board },
    );
  }
  if (header.version !== OBSERVER_PROTOCOL_VERSION) {
    throw new ContractFailure(
      "contract.schema",
      `unsupported observer stream version ${JSON.stringify(header.version)}`,
      {
        scenario,
        board,
        expected: String(OBSERVER_PROTOCOL_VERSION),
        actual: String(header.version),
      },
    );
  }
  if (summary.type !== "summary") {
    throw new ContractFailure(
      "stream.truncated",
      "missing summary trailer (stream truncated before completion)",
      { scenario, board },
    );
  }
  if (summary.version !== OBSERVER_PROTOCOL_VERSION) {
    throw new ContractFailure(
      "contract.schema",
      `unsupported summary version ${JSON.stringify(summary.version)}`,
      {
        scenario,
        board,
        expected: String(OBSERVER_PROTOCOL_VERSION),
        actual: String(summary.version),
      },
    );
  }
  const events = records.slice(1, -1);
  for (const ev of events) {
    if (ev.type !== "event") {
      throw new ContractFailure(
        "stream.truncated",
        `unexpected record type ${JSON.stringify(ev.type)} inside event body`,
        { scenario, board },
      );
    }
  }
  const dropped = Number(summary.dropped ?? 0);
  if (summary.overflow || dropped > 0) {
    throw new ContractFailure(
      "stream.overflow",
      `observer dropped ${summary.dropped} events`,
      {
        scenario,
        board,
        expected: "0 dropped",
        actual: `${summary.dropped} dropped`,
      },
    );
  }
  if (summary.completed !== true) {
    throw new ContractFailure(
      "stream.incomplete",
      `run did not complete cleanly (stop_reason=${JSON.stringify(summary.stop_reason)}, ` +
        `exit_code=${summary.exit_code})`,
      {
        scenario,
        board,
        expected: "completed=true",
        actual: `stop_reason=${summary.stop_reason}`,
      },
    );
  }
  const eventsEmitted =
    summary.events_emitted === undefined ? -1 : Number(summary.events_emitted);
  if (eventsEmitted !== events.length) {
    throw new ContractFailure(
      "stream.truncated",
      "event count does not match summary events_emitted",
      {
        scenario,
        board,
        expected: String(summary.events_emitted),
        actual: String(events.length),
      },
    );
  }
  return [header, events, summary];
}

function formatSymbol(sidecar: ContractSidecar, pc: number): string {
  let bestName: string | null = null;
  let bestDelta = 1 << 30;
  for (const symmap of Object.values(sidecar.symbols ?? {})) {
    for (const [name, addr] of Object.entries(symmap)) {
      if (addr <= pc && pc - addr < bestDelta) {
        bestDelta = pc - addr;
        bestName = name;
      }
    }
  }
  if (bestName === null) return hexAddr(pc);
  if (bestDelta === 0) return bestName;
  return `${bestName}+${hex(bestDelta)}`;
}

function resolveActor(sidecar: ContractSidecar, pc: number): string | null {
  for (const [patchId, info] of Object.entries(sidecar.executable_entries)) {
    for (const [lo, hi] of info.code_spans) {
      if (pc >= lo && pc < hi) return patchId;
    }
  }
  for (const region of sidecar.regions) {
    if (
      region.patch === "harness" &&
      pc >= region.address &&
      pc < region.address + region.size
    ) {
      return "harness";
    }
    if (
      region.kind === "hook" &&
      pc >= region.address &&
      pc < region.address + region.size
    ) {
      return region.patch;
    }
  }
  return null;
}

function isInSpans(addr: number, width: number, spans: readonly (readonly number[])[]): boolean {
  for (let b = 0; b < width; b++) {
    const byteAddr = (addr + b) & 0x00ffffff;
    if (!spans.some(([lo, hi]) => byteAddr >= lo && byteAddr < hi)) {
      return false;
    }
  }
  return true;
}

function touchesSpan(addr: number, width: number, lo: number, hi: number): boolean {
  for (let b = 0; b < width; b++) {
    const byteAddr = (addr + b) & 0x00ffffff;
    if (byteAddr >= lo && byteAddr < hi) return true;
  }
  return false;
}

function fmtEvent(ev: ObserverRecord, sidecar: ContractSidecar): string {
  const kind = String(ev.kind);
  const pc = Number(ev.pc);
  const sym = formatSymbol(sidecar, pc);
  if (
    kind === "data_read" ||
    kind === "data_write" ||
    kind === "vector_read" ||
    kind === "exc_read" ||
    kind === "exc_write"
  ) {
    return (
      `seq=${ev.seq} insn=${ev.insn} ${kind}${Number(ev.width) * 8} ` +
      `pc=${hexAddr(pc)}(${sym}) addr=${hexAddr(Number(ev.addr))} val=${hex(Number(ev.value))}`
    );
  }
  return (
    `seq=${ev.seq} insn=${ev.insn} ${kind} ` +
    `pc=${hexAddr(pc)}(${sym}) -> ${hexAddr(Number(ev.to_pc))} sp=${hexAddr(Number(ev.sp))}`
  );
}

function arraysEqual(a: readonly number[] | null, b: readonly number[] | null): boolean {
  if (a === null || b === null || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

interface CallFrame {
  callerPc: number;
  callerActor: string | null;
  targetPc: number;
  targetActor: string | null;
  retPc: number;
  entrySp: number;
  preSp: number;
  entryEr: number[];
  entryCcr: number;
  entryInsn: number;
  scratchCall?: {
    api: number;
    er0: number;
    er1: number;
    er2: number;
    callerPatch: string | null;
  };
}

interface ActiveCallback {
  slot: number;
  patch: string;
  symbol: string;
  event: number;
  eventName: string;
  reason: number;
  callDepth: number;
  entryInsn: number;
  entrySp: number;
  preSp: number;
  entryEr4_6: number[];
  maxStack: number;
  returned: boolean;
  insns?: number;
}

interface PassState {
  passNum: number;
  schedCalls: number;
  callbacks: ActiveCallback[];
  postStockEr: number[] | null;
  postStockCcr: number | null;
  wrapperPreSp: number | null;
  wrapperReturned: boolean;
  cancelRequests: Array<{
    reason: number;
    caller: string | null;
    duringEvent: string | null;
  }>;
}

export function verifyLifecycleScratchContract(
  sidecar: ContractSidecar,
  events: readonly ObserverRecord[],
  summary: ObserverRecord,
): ContractMetrics {
  const scenario = sidecar.scenario ?? "";
  const board = sidecar.board ?? "main";

  if (sidecar.schema_version !== SCHEMA_VERSION) {
    throw new ContractFailure(
      "contract.schema",
      `unsupported sidecar schema_version ${JSON.stringify(sidecar.schema_version)}`,
      {
        scenario,
        board,
        expected: String(SCHEMA_VERSION),
        actual: String(sidecar.schema_version),
      },
    );
  }
  if (sidecar.abis?.["lifecycle-bus"] !== 1) {
    throw new ContractFailure("contract.schema", "unsupported lifecycle-bus ABI", {
      scenario,
      board,
      expected: "1",
      actual: String(sidecar.abis?.["lifecycle-bus"]),
    });
  }
  if (sidecar.abis?.["scratch-bus"] !== 1) {
    throw new ContractFailure("contract.schema", "unsupported scratch-bus ABI", {
      scenario,
      board,
      expected: "1",
      actual: String(sidecar.abis?.["scratch-bus"]),
    });
  }

  const limits = sidecar.limits;
  const maxCbInsns = Number(limits.max_callback_insns);
  const maxCbStack = Number(limits.max_callback_stack_bytes);
  const maxRunInsns = Number(limits.max_run_insns);
  const stackFloor = Number(limits.stack_floor);
  const initialSp = Number(limits.initial_sp);

  if (Number(summary.insns) > maxRunInsns) {
    throw new ContractFailure(
      "budget.run_insns",
      `total instructions ${summary.insns} exceeded run ceiling ${maxRunInsns}`,
      {
        scenario,
        board,
        expected: `<= ${maxRunInsns}`,
        actual: String(summary.insns),
      },
    );
  }

  const bindings = sidecar.bindings;
  const hookSite = Number(bindings.hook_site);
  const hookCont = Number(bindings.hook_continuation);
  const schedStub = Number(bindings.scheduler_stub);
  const lcCancel = Number(bindings.lifecycle_cancel);
  const lcScheduler = Number(sidecar.symbols["lifecycle-bus"]._lc_scheduler);
  const scratchApi = bindings.scratch_api;
  const sbAcquire = Number(scratchApi.acquire);
  const sbInspect = Number(scratchApi.inspect);
  const sbFinish = Number(scratchApi.finish);
  const sbConfirm = Number(scratchApi.confirm);
  const [sbHdrLo, sbHdrHi] = scratchApi.header_ram;
  const [sbPayLo, sbPayHi] = scratchApi.payload_ram;

  // Map callback entry PC -> [slotIdx, patchId, symbol]
  const slotByEntry = new Map<number, [number, string, string]>();
  for (const [slotStr, info] of Object.entries(bindings.lifecycle_slots)) {
    slotByEntry.set(Number(info.entry), [Number.parseInt(slotStr, 10), info.patch, info.symbol]);
  }

  // Instruction boundary sets per patch for executable entry checks
  const insnSets = new Map<string, Set<number>>();
  for (const [pid, info] of Object.entries(sidecar.executable_entries)) {
    insnSets.set(pid, new Set(info.insn_addrs));
  }

  // Dynamic state tracked across the stream
  const recent: string[] = [];
  const callStack: CallFrame[] = [];
  const passes: PassState[] = [];
  let currentPass: PassState | null = null;
  let activeCallback: ActiveCallback | null = null;
  let inLcWrapper = false;

  // Scratch workspace model tracked purely from observed provider API + lifecycle events
  let wsPhase = 0; // 0=uninitialized, 1=FREE, 2=ACTIVE, 3=CLEANUP
  let wsOwner: number | null = null;
  let wsGen = 0;
  let wsToken = 0;
  let wsGrantSize = 0;
  let wsTtl = 0;
  let wsReason = 0;
  // Per-callback inspect grant (revoked on exit, confirm, phase/lease change, or other client)
  let cbInspectedOwner: number | null = null;
  let cbInspectedPhase: number | null = null;
  let cbConfirmedThisCb = false;

  let maxCbInsnsSeen = 0;
  let maxCbStackSeen = 0;
  const cbMetrics: ContractMetrics["callbacks"] = [];

  function fail(
    rule: string,
    msg: string,
    ev: ObserverRecord,
    extra: Omit<ContractFailureOptions, "scenario" | "board" | "passNum" | "symbol" | "pc" | "context"> = {},
  ): never {
    const pc = Number(ev.pc);
    throw new ContractFailure(rule, msg, {
      scenario,
      board,
      passNum: currentPass !== null ? passes.length : null,
      symbol: formatSymbol(sidecar, pc),
      pc,
      context: recent,
      ...extra,
    });
  }

  for (const ev of events) {
    recent.push(fmtEvent(ev, sidecar));
    if (recent.length > 16) recent.shift();

    const kind = String(ev.kind);
    const pc = Number(ev.pc);
    const actor = resolveActor(sidecar, pc);

    if (
      kind === "call" ||
      kind === "return" ||
      kind === "jump" ||
      kind === "bra_s" ||
      kind === "syscall"
    ) {
      const toPc = Number(ev.to_pc);
      const targetActor = resolveActor(sidecar, toPc);

      if (actor === null && !(kind === "syscall" && pc === 0x0000c7)) {
        fail(
          "exec.boundary",
          `control transfer ${kind} originated from non-executable or unattributed PC ${hex(pc)}`,
          ev,
          { expected: "executable patch or harness PC", actual: hex(pc) },
        );
      }

      const isHarnessSyscall = kind === "call" && toPc === 0x0000c7 && actor === "harness";
      if (targetActor !== null && insnSets.has(targetActor)) {
        if (!insnSets.get(targetActor)!.has(toPc)) {
          fail(
            "exec.boundary",
            `transfer to ${hex(toPc)} in ${targetActor} is not a decoded instruction boundary`,
            ev,
            {
              patch: targetActor,
              expected: "decoded instruction boundary in [place, text_end)",
              actual: hex(toPc),
            },
          );
        }
      } else if (targetActor !== "harness" && !isHarnessSyscall) {
        fail(
          "exec.boundary",
          `transfer from ${actor ?? "unknown"} to non-executable or unattributed address ${hex(toPc)}`,
          ev,
          {
            patch: actor,
            expected: "decoded instruction boundary or harness stub",
            actual: hex(toPc),
          },
        );
      }

      if (kind === "call") {
        const er = (ev.er as number[]).map(Number);
        const sp = Number(ev.sp);
        const insn = Number(ev.insn);
        const frame: CallFrame = {
          callerPc: pc,
          callerActor: actor,
          targetPc: toPc,
          targetActor,
          retPc: Number(ev.ret_pc),
          entrySp: sp,
          preSp: (sp + 4) & 0x00ffffff,
          entryEr: er,
          entryCcr: Number(ev.ccr),
          entryInsn: insn,
        };
        callStack.push(frame);

        if (activeCallback !== null) {
          const depth = activeCallback.preSp - sp;
          if (depth > activeCallback.maxStack) {
            activeCallback.maxStack = depth;
          }
        }

        if (toPc === hookSite) {
          currentPass = {
            passNum: passes.length + 1,
            schedCalls: 0,
            callbacks: [],
            postStockEr: null,
            postStockCcr: null,
            wrapperPreSp: null,
            wrapperReturned: false,
            cancelRequests: [],
          };
          passes.push(currentPass);
        } else if (toPc === lcScheduler) {
          if (currentPass === null) {
            fail("lifecycle.entry", "_lc_scheduler called outside a hook pass", ev, {
              patch: "lifecycle-bus",
            });
          }
          if (inLcWrapper) {
            fail("lifecycle.recursion", "recursive entry into _lc_scheduler", ev, {
              patch: "lifecycle-bus",
            });
          }
          inLcWrapper = true;
          currentPass.wrapperPreSp = frame.preSp;
        } else if (toPc === schedStub) {
          if (currentPass === null) {
            fail("lifecycle.scheduler", "stock scheduler called outside pass", ev, {
              patch: "lifecycle-bus",
            });
          }
          if (currentPass.callbacks.length > 0) {
            fail(
              "lifecycle.scheduler_order",
              "stock scheduler called after lifecycle callbacks",
              ev,
              { patch: "lifecycle-bus" },
            );
          }
          currentPass.schedCalls += 1;
        } else if (toPc === lcCancel) {
          const reason = er[0] & 0xff;
          if (currentPass !== null) {
            currentPass.cancelRequests.push({
              reason,
              caller: activeCallback ? activeCallback.patch : actor,
              duringEvent: activeCallback ? activeCallback.eventName : null,
            });
          }
        } else if (slotByEntry.has(toPc)) {
          const [slotIdx, cbPatch, cbSym] = slotByEntry.get(toPc)!;
          if (currentPass === null || !inLcWrapper) {
            fail(
              "lifecycle.dispatch",
              `callback ${cbPatch} slot ${slotIdx} invoked outside _lc_scheduler`,
              ev,
              { patch: cbPatch },
            );
          }
          if (activeCallback !== null) {
            fail(
              "lifecycle.recursion",
              `recursive callback dispatch into ${cbPatch} slot ${slotIdx} ` +
                `while ${activeCallback.patch} slot ${activeCallback.slot} is active`,
              ev,
              { patch: cbPatch },
            );
          }
          if (currentPass.schedCalls !== 1) {
            fail(
              "lifecycle.scheduler_order",
              `callback ${cbPatch} slot ${slotIdx} ran before stock scheduler completed`,
              ev,
              {
                patch: cbPatch,
                expected: "1 stock scheduler call first",
                actual: String(currentPass.schedCalls),
              },
            );
          }
          const r0l = er[0] & 0xff;
          const r0h = (er[0] >>> 8) & 0xff;
          const evName = LIFECYCLE_EVENT_NAMES[r0l] ?? `EVENT(${r0l})`;
          cbInspectedOwner = null;
          cbInspectedPhase = null;
          cbConfirmedThisCb = false;
          activeCallback = {
            slot: slotIdx,
            patch: cbPatch,
            symbol: cbSym,
            event: r0l,
            eventName: evName,
            reason: r0h,
            callDepth: callStack.length,
            entryInsn: insn,
            entrySp: sp,
            preSp: frame.preSp,
            entryEr4_6: er.slice(4, 7),
            maxStack: frame.preSp - sp,
            returned: false,
          };
          currentPass.callbacks.push(activeCallback);
        } else if (
          toPc === sbAcquire ||
          toPc === sbInspect ||
          toPc === sbFinish ||
          toPc === sbConfirm
        ) {
          const callerPatch = activeCallback ? activeCallback.patch : actor;
          frame.scratchCall = {
            api: toPc,
            er0: er[0],
            er1: er[1],
            er2: er[2],
            callerPatch,
          };
          if (toPc === sbAcquire) {
            const clientCfg =
              callerPatch !== null ? sidecar.workspace_clients[callerPatch] : undefined;
            if (clientCfg === undefined) {
              fail(
                "scratch.undeclared_client",
                `${callerPatch} called scratch acquire without declared workspace client config`,
                ev,
                { patch: callerPatch },
              );
            }
            const reqOwner = er[0];
            const reqSize = er[1];
            const reqTtl = er[2];
            if (reqOwner !== clientCfg.owner) {
              fail(
                "scratch.owner",
                `${callerPatch} requested owner ${reqOwner}, declared owner ${clientCfg.owner}`,
                ev,
                {
                  patch: callerPatch,
                  expected: String(clientCfg.owner),
                  actual: String(reqOwner),
                },
              );
            }
            if (!(reqSize >= 1 && reqSize <= clientCfg.max_size)) {
              fail(
                "scratch.size",
                `${callerPatch} requested ${reqSize} bytes, declared max ${clientCfg.max_size}`,
                ev,
                {
                  patch: callerPatch,
                  expected: `1..${clientCfg.max_size}`,
                  actual: String(reqSize),
                },
              );
            }
            if (reqTtl < 1 || reqTtl > 65535) {
              fail("scratch.ttl", `${callerPatch} requested invalid TTL ${reqTtl}`, ev, {
                patch: callerPatch,
              });
            }
          }
        }
      } else if (kind === "return") {
        const er = (ev.er as number[]).map(Number);
        const sp = Number(ev.sp);
        const ccr = Number(ev.ccr);
        const insn = Number(ev.insn);

        if (callStack.length === 0) {
          fail("contract.unmatched_return", `return to ${hex(toPc)} with empty call stack`, ev, {
            patch: actor,
          });
        }
        const frame = callStack.pop()!;
        if (toPc !== frame.retPc) {
          fail(
            "contract.unmatched_return",
            `return target ${hex(toPc)} does not match expected return PC ${hex(frame.retPc)}`,
            ev,
            {
              patch: frame.targetActor,
              expected: hex(frame.retPc),
              actual: hex(toPc),
            },
          );
        }
        if (sp !== frame.preSp) {
          fail("abi.sp_balance", `SP unbalanced across ${frame.targetActor} return`, ev, {
            patch: frame.targetActor,
            expected: hex(frame.preSp),
            actual: hex(sp),
          });
        }

        if (frame.targetPc === schedStub && currentPass !== null) {
          currentPass.postStockEr = er.slice(0, 7);
          currentPass.postStockCcr = ccr;
        } else if (frame.targetPc === lcScheduler && currentPass !== null) {
          inLcWrapper = false;
          if (!arraysEqual(er.slice(0, 7), currentPass.postStockEr)) {
            fail("lifecycle.restore_regs", "_lc_scheduler did not restore post-stock ER0-ER6", ev, {
              patch: "lifecycle-bus",
              expected: JSON.stringify((currentPass.postStockEr ?? []).map(hex)),
              actual: JSON.stringify(er.slice(0, 7).map(hex)),
            });
          }
          if (ccr !== currentPass.postStockCcr) {
            fail("lifecycle.restore_ccr", "_lc_scheduler did not restore post-stock CCR", ev, {
              patch: "lifecycle-bus",
              expected: hex(currentPass.postStockCcr ?? 0),
              actual: hex(ccr),
            });
          }
          if (toPc !== hookCont) {
            fail(
              "lifecycle.continuation",
              `_lc_scheduler returned to ${hex(toPc)} instead of hook continuation ${hex(hookCont)}`,
              ev,
              {
                patch: "lifecycle-bus",
                expected: hex(hookCont),
                actual: hex(toPc),
              },
            );
          }
          currentPass.wrapperReturned = true;
        } else if (frame.scratchCall !== undefined) {
          const sc = frame.scratchCall;
          const api = sc.api;
          if (api === sbAcquire) {
            const tok = er[0];
            if (tok !== 0) {
              wsPhase = 2; // ACTIVE
              wsOwner = tok & 0xff;
              wsGen = (tok >>> 8) & 0xffffff;
              wsToken = tok;
              wsGrantSize = sc.er1;
              wsTtl = sc.er2;
              wsReason = 0;
              cbInspectedOwner = null;
              cbInspectedPhase = null;
            }
          } else if (api === sbInspect) {
            const phaseRet = er[0];
            const ptrRet = er[1] & 0x00ffffff;
            const reasonRet = er[2] & 0xff;
            if (
              (phaseRet === 2 || phaseRet === 3) &&
              ptrRet === sbPayLo &&
              sc.er0 === wsToken &&
              reasonRet === wsReason
            ) {
              cbInspectedOwner = wsOwner;
              cbInspectedPhase = phaseRet;
            } else {
              cbInspectedOwner = null;
              cbInspectedPhase = null;
            }
          } else if (api === sbFinish) {
            if (er[0] === 1) {
              wsPhase = 3; // CLEANUP
              wsReason = sc.er1 & 0xff;
              cbInspectedOwner = null;
              cbInspectedPhase = null;
            }
          } else if (api === sbConfirm) {
            if (er[0] === 1) {
              wsPhase = 1; // FREE
              wsOwner = null;
              wsToken = 0;
              wsGrantSize = 0;
              wsTtl = 0;
              wsReason = 0;
              cbInspectedOwner = null;
              cbInspectedPhase = null;
              cbConfirmedThisCb = true;
            }
          }
        }

        if (activeCallback !== null && callStack.length === activeCallback.callDepth - 1) {
          const cb = activeCallback;
          cb.returned = true;
          const cbInsns = insn - cb.entryInsn;
          cb.insns = cbInsns;
          if (!arraysEqual(er.slice(4, 7), cb.entryEr4_6)) {
            fail(
              "abi.callee_saved",
              `${cb.patch} slot ${cb.slot} ${cb.eventName} clobbered ER4-ER6`,
              ev,
              {
                patch: cb.patch,
                entry: `slot ${cb.slot} ${cb.eventName}`,
                expected: JSON.stringify(cb.entryEr4_6.map(hex)),
                actual: JSON.stringify(er.slice(4, 7).map(hex)),
              },
            );
          }
          if (cbInsns > maxCbInsns) {
            fail(
              "budget.callback_insns",
              `${cb.patch} slot ${cb.slot} ${cb.eventName} used ${cbInsns} insns`,
              ev,
              {
                patch: cb.patch,
                entry: `slot ${cb.slot} ${cb.eventName}`,
                expected: `<= ${maxCbInsns}`,
                actual: String(cbInsns),
              },
            );
          }
          if (cb.maxStack > maxCbStack) {
            fail(
              "budget.callback_stack",
              `${cb.patch} slot ${cb.slot} ${cb.eventName} used ${cb.maxStack} stack bytes`,
              ev,
              {
                patch: cb.patch,
                entry: `slot ${cb.slot} ${cb.eventName}`,
                expected: `<= ${maxCbStack}`,
                actual: String(cb.maxStack),
              },
            );
          }

          if (cb.patch === "scratch-bus") {
            if (cb.event === 0) {
              // INIT
              wsPhase = 1; // FREE
              wsOwner = null;
              wsToken = 0;
              wsGrantSize = 0;
              wsTtl = 0;
              wsReason = 0;
            } else if (cb.event === 2 && wsPhase === 2) {
              // CANCEL
              wsPhase = 3; // CLEANUP
              wsReason = cb.reason;
            } else if (cb.event === 1 && wsPhase === 2) {
              // TICK
              wsTtl -= 1;
              if (wsTtl <= 0) {
                wsPhase = 3;
                wsReason = 255;
              }
            }
          }

          maxCbInsnsSeen = Math.max(maxCbInsnsSeen, cbInsns);
          maxCbStackSeen = Math.max(maxCbStackSeen, cb.maxStack);
          cbMetrics.push({
            pass: passes.length,
            slot: cb.slot,
            patch: cb.patch,
            event: cb.eventName,
            insns: cbInsns,
            stack_bytes: cb.maxStack,
          });
          cbInspectedOwner = null;
          cbInspectedPhase = null;
          cbConfirmedThisCb = false;
          activeCallback = null;
        }
      } else if (kind === "syscall") {
        if (callStack.length === 0) {
          fail("contract.unmatched_return", "syscall return with empty call stack", ev);
        }
        const frame = callStack.pop()!;
        if (toPc !== frame.retPc) {
          fail(
            "contract.unmatched_return",
            `syscall return ${hex(toPc)} != expected ${hex(frame.retPc)}`,
            ev,
          );
        }
      }
    } else if (kind === "data_read" || kind === "data_write") {
      const addr = Number(ev.addr);
      const width = Number(ev.width);
      if (actor === null) {
        fail(
          "contract.unknown_attribution",
          `${kind}${width * 8} at ${hex(addr)} from unattributed PC ${hex(pc)}`,
          ev,
          { accessKind: kind, width, addr },
        );
      }

      if (
        activeCallback !== null &&
        kind === "data_write" &&
        addr >= stackFloor &&
        addr < initialSp
      ) {
        const depth = activeCallback.preSp - addr;
        if (depth > activeCallback.maxStack) {
          activeCallback.maxStack = depth;
        }
      }

      if (actor !== "scratch-bus" && actor !== "harness") {
        if (touchesSpan(addr, width, sbHdrLo, sbHdrHi) && kind === "data_write") {
          fail(
            "scratch.header",
            `${actor} wrote scratch header at ${hex(addr)} (width=${width}); only scratch-bus may write header`,
            ev,
            {
              patch: actor,
              entry: activeCallback
                ? `slot ${activeCallback.slot} ${activeCallback.eventName}`
                : null,
              accessKind: kind,
              width,
              addr,
              expected: "scratch-bus only",
              actual: `${actor} ${kind}${width * 8} @ ${hex(addr)}`,
            },
          );
        }

        if (touchesSpan(addr, width, sbPayLo, sbPayHi)) {
          const entryLabel = activeCallback
            ? `slot ${activeCallback.slot} ${activeCallback.eventName}`
            : "outside-callback";
          const off = addr - sbPayLo;
          const opDesc = `${kind === "data_write" ? "write" : "read"}${width * 8}`;
          const clientCfg = sidecar.workspace_clients[actor];
          if (
            activeCallback === null ||
            clientCfg === undefined ||
            cbInspectedOwner !== clientCfg.owner ||
            (cbInspectedPhase !== 2 && cbInspectedPhase !== 3) ||
            (wsPhase !== 2 && wsPhase !== 3) ||
            wsOwner !== clientCfg.owner
          ) {
            const rule = cbConfirmedThisCb ? "scratch.use_after_confirm" : "scratch.no_lease";
            fail(
              rule,
              `${actor} ${entryLabel}, ${opDesc} at payload+${off} (${hex(addr)}) ` +
                `without an active inspected lease (phase=${wsPhase})`,
              ev,
              {
                patch: actor,
                entry: entryLabel,
                accessKind: kind,
                width,
                addr,
                expected: "active inspected lease in current callback",
                actual: `${opDesc} at payload+${off} after release/without inspect`,
              },
            );
          }
          const allowedHi = sbPayLo + wsGrantSize;
          if (!isInSpans(addr, width, [[sbPayLo, allowedHi]])) {
            fail(
              "scratch.bounds",
              `${actor} ${entryLabel}, ${opDesc} at payload+${off}; ` +
                `allowed [0,${wsGrantSize}), owner ${wsOwner} generation ${wsGen}`,
              ev,
              {
                patch: actor,
                entry: entryLabel,
                accessKind: kind,
                width,
                addr,
                expected: `[0,${wsGrantSize})`,
                actual: `payload+${off}..payload+${off + width}`,
              },
            );
          }
        }
      }

      if (actor !== "harness" && kind === "data_write") {
        const allowedWriteSpans: number[][] = sidecar.allocations[actor].ram.map(([a, b]) => [a, b]);
        const stackHi = activeCallback !== null ? activeCallback.entrySp : initialSp;
        allowedWriteSpans.push([stackFloor, stackHi]);
        const clientCfg = sidecar.workspace_clients[actor];
        if (
          clientCfg !== undefined &&
          cbInspectedOwner === clientCfg.owner &&
          (wsPhase === 2 || wsPhase === 3)
        ) {
          allowedWriteSpans.push([sbPayLo, sbPayLo + wsGrantSize]);
        }
        if (!isInSpans(addr, width, allowedWriteSpans)) {
          fail(
            "memory.undeclared_write",
            `${actor} wrote ${width} byte(s) at ${hex(addr)} outside declared RAM/stack/lease`,
            ev,
            {
              patch: actor,
              accessKind: kind,
              width,
              addr,
              expected: JSON.stringify(allowedWriteSpans.map(([a, b]) => [hex(a), hex(b)])),
              actual: `[${hex(addr)}, ${hex(addr + width)})`,
            },
          );
        }
      }
    }
  }

  if (callStack.length > 0) {
    throw new ContractFailure(
      "contract.unmatched_return",
      `${callStack.length} unclosed call frame(s) remained at end of run`,
      { scenario, board, context: recent },
    );
  }

  const expectedPasses = sidecar.expected_passes ?? [];
  if (passes.length !== expectedPasses.length) {
    throw new ContractFailure(
      "lifecycle.pass_count",
      `expected ${expectedPasses.length} passes, observed ${passes.length}`,
      {
        scenario,
        board,
        expected: String(expectedPasses.length),
        actual: String(passes.length),
        context: recent,
      },
    );
  }

  for (let i = 0; i < passes.length; i++) {
    const pObs = passes[i];
    const pExp = expectedPasses[i];
    const pnum = pObs.passNum;
    if (pObs.schedCalls !== 1) {
      throw new ContractFailure(
        "lifecycle.scheduler_count",
        `pass ${pnum}: expected 1 stock scheduler call, observed ${pObs.schedCalls}`,
        { scenario, board, passNum: pnum, expected: "1", actual: String(pObs.schedCalls) },
      );
    }
    if (!pObs.wrapperReturned) {
      throw new ContractFailure(
        "lifecycle.missing_hit",
        `pass ${pnum}: _lc_scheduler never returned to continuation`,
        { scenario, board, passNum: pnum },
      );
    }
    const gotCbs = pObs.callbacks.map(cb => [
      cb.slot,
      cb.patch,
      cb.eventName,
      cb.reason,
      cb.returned,
    ]);
    const wantCbs = pExp.callbacks.map(c => [c.slot, c.patch, c.event, c.reason, true]);
    if (JSON.stringify(gotCbs) !== JSON.stringify(wantCbs)) {
      throw new ContractFailure(
        "lifecycle.missing_hit",
        `pass ${pnum}: observed callback sequence did not match contract`,
        {
          scenario,
          board,
          passNum: pnum,
          expected: JSON.stringify(wantCbs),
          actual: JSON.stringify(gotCbs),
        },
      );
    }
  }

  if (wsPhase !== 1) {
    throw new ContractFailure(
      "scratch.end_state",
      `expected workspace to end FREE (1), ended in phase ${wsPhase}`,
      { scenario, board, expected: "FREE (1)", actual: String(wsPhase) },
    );
  }

  return {
    total_insns: Number(summary.insns),
    run_insn_ceiling: maxRunInsns,
    max_callback_insns: maxCbInsnsSeen,
    callback_insn_ceiling: maxCbInsns,
    max_callback_stack_bytes: maxCbStackSeen,
    callback_stack_ceiling: maxCbStack,
    events_emitted: Number(summary.events_emitted),
    callbacks: cbMetrics,
  };
}

function defaultExpectedPasses(): SidecarExpectedPass[] {
  return [
    {
      pass: 1,
      slow_pulse: false,
      callbacks: [
        { slot: 0, patch: "scratch-bus", event: "INIT", reason: 0 },
        { slot: 1, patch: "test-borrower", event: "INIT", reason: 0 },
      ],
    },
    { pass: 2, slow_pulse: false, callbacks: [] },
    {
      pass: 3,
      slow_pulse: true,
      callbacks: [
        { slot: 0, patch: "scratch-bus", event: "TICK", reason: 0 },
        { slot: 1, patch: "test-borrower", event: "TICK", reason: 0 },
      ],
    },
    {
      pass: 4,
      slow_pulse: false,
      callbacks: [
        { slot: 0, patch: "scratch-bus", event: "CANCEL", reason: 7 },
        { slot: 1, patch: "test-borrower", event: "CANCEL", reason: 7 },
        { slot: 0, patch: "scratch-bus", event: "CLEANUP", reason: 7 },
        { slot: 1, patch: "test-borrower", event: "CLEANUP", reason: 7 },
      ],
    },
  ];
}

function buildErasedUnusedSlots(occupiedSlots: ReadonlySet<number>): LinkedRegion[] {
  const regions: LinkedRegion[] = [];
  for (let slot = 0; slot < LIFECYCLE_SLOT_COUNT; slot++) {
    if (occupiedSlots.has(slot)) continue;
    const addr =
      slot < 8
        ? LC_HANDLERS_BASE + slot * PTR_SIZE
        : LC_HANDLERS_EXT_BASE + (slot - 8) * PTR_SIZE;
    regions.push(
      new LinkedRegion({
        patch: "lifecycle-bus",
        kind: "erased_slots",
        address: addr,
        data: Buffer.from([0xff, 0xff, 0xff, 0xff]),
        textEnd: addr,
      }),
    );
  }
  return regions;
}

interface ElfRunResult {
  returncode: number | null;
  stdout: Buffer;
  stderr: Buffer;
  error?: Error;
}

function runElf(
  sim: string,
  elfPath: string,
  options: { watchesPath?: string; eventsPath?: string } = {},
): ElfRunResult {
  const args = ["--h8300sx", "--strict", "--stack-floor", hex(STACK_FLOOR)];
  if (options.watchesPath && options.eventsPath) {
    args.push("--observe", options.watchesPath, "--events", options.eventsPath);
  }
  args.push(elfPath);
  const res = spawnSync(sim, args, {
    timeout: SUBPROCESS_TIMEOUT_MS,
    maxBuffer: 64 * 1024 * 1024,
  });
  return {
    returncode: res.status,
    stdout: res.stdout ?? Buffer.alloc(0),
    stderr: res.stderr ?? Buffer.alloc(0),
    error: res.error,
  };
}

function providerRegionFingerprints(artifacts: readonly LinkedArtifact[]): string {
  return JSON.stringify(
    artifacts.map(art => [
      art.patchId,
      art.board,
      art.ramSpans,
      art.slotSpans,
      art.framSpans,
      art.regions.map(r => [r.kind, r.address, r.size, r.sha256]),
    ]),
  );
}

export function runLifecycleScratchSuite(
  root: string,
  bindir: string,
  sim: string,
  options: { gccImage?: string | null } = {},
): ContractMetrics {
  const gccImage = options.gccImage ?? null;
  probeObserverSupport(sim);

  const lcArt = collectLinkedPatch(join(root, "patches", "lifecycle-bus"), bindir, {
    board: "main",
    gccImage,
  });
  const sbArt = collectLinkedPatch(join(root, "patches", "scratch-bus"), bindir, {
    board: "main",
    gccImage,
  });
  const providerFp = providerRegionFingerprints([lcArt, sbArt]);
  const stubRegions = linkHarnessStubs(bindir);
  const expectedPasses = defaultExpectedPasses();

  function buildCase(
    scenario: string,
    caseOpts: { fault?: string | null; includeSlotPtr?: boolean } = {},
  ): [Buffer, ContractSidecar, LinkedArtifact] {
    const includeSlotPtr = caseOpts.includeSlotPtr ?? true;
    const borrower = linkTestBorrower(bindir, {
      fault: caseOpts.fault ?? null,
      includeSlotPtr,
    });
    const occupied = new Set<number>([0]);
    if (includeSlotPtr) occupied.add(BORROWER_SLOT);
    const erased = buildErasedUnusedSlots(occupied);
    const extra = [...stubRegions, ...erased];
    const sidecar = buildSidecar({
      scenario,
      artifacts: [lcArt, sbArt, borrower],
      extraRegions: extra,
      workspaceClients: {
        "test-borrower": {
          lifecycle_slot: BORROWER_SLOT,
          owner: BORROWER_OWNER,
          max_size: BORROWER_MAX_SIZE,
        },
      },
      expectedPasses,
    });
    const allRegions = [...lcArt.regions, ...sbArt.regions, ...borrower.regions, ...extra];
    const elfBytes = buildSyntheticElf(HARNESS_ADDR, allRegions);
    return [elfBytes, sidecar, borrower];
  }

  const work = mkdtempSync(join(tmpdir(), "ft891-contract-run-"));
  try {
    // 1. Passing case: compare observer OFF vs ON + assert all contracts
    const [passElfBytes, passSidecar] = buildCase("lifecycle-scratch:pass");
    const passElf = join(work, "pass.elf");
    const passWatches = join(work, "pass.watches");
    const passEvents = join(work, "pass.ndjson");
    const passSidecarPath = join(work, "pass.sidecar.json");
    writeFileSync(passElf, passElfBytes);
    writeFileSync(passWatches, buildWatchSpec(passSidecar), "utf8");
    writeFileSync(passSidecarPath, JSON.stringify(passSidecar, null, 2), "utf8");

    verifyElfMatchesSidecar(passElfBytes, passSidecar);

    const resOff = runElf(sim, passElf);
    const resOn = runElf(sim, passElf, { watchesPath: passWatches, eventsPath: passEvents });
    if (resOff.error || resOn.error || resOff.returncode !== 0 || resOn.returncode !== 0) {
      throw new ContractFailure(
        "runner.exit",
        `passing case failed (off=${resOff.returncode} stderr=${JSON.stringify(resOff.stderr.toString("utf8"))}, ` +
          `on=${resOn.returncode} stderr=${JSON.stringify(resOn.stderr.toString("utf8"))})`,
        { scenario: "lifecycle-scratch:pass" },
      );
    }
    if (!resOff.stdout.equals(resOn.stdout) || !resOff.stderr.equals(resOn.stderr)) {
      throw new ContractFailure(
        "observer.parity",
        "guest stdout/stderr differed between observer OFF and ON",
        {
          scenario: "lifecycle-scratch:pass",
          expected: `${resOff.stdout.toString("hex")}/${resOff.stderr.toString("hex")}`,
          actual: `${resOn.stdout.toString("hex")}/${resOn.stderr.toString("hex")}`,
        },
      );
    }
    // Verify final guest state reported by harness: phase=FREE(1), reason=7, payload[3]=0x33
    const expectedStdout = Buffer.from([1, 7, 0, 0, 0, 0x33, 0, 0, 0, 0]);
    if (!resOff.stdout.equals(expectedStdout)) {
      throw new ContractFailure(
        "scenario.final_payload",
        "unexpected final guest payload on passing case",
        {
          scenario: "lifecycle-scratch:pass",
          expected: expectedStdout.toString("hex"),
          actual: resOff.stdout.toString("hex"),
        },
      );
    }

    const rawPassStream = readFileSync(passEvents, "utf8");
    const [, passEvList, passSummary] = parseEventStream(rawPassStream, {
      scenario: "lifecycle-scratch:pass",
    });
    const metrics = verifyLifecycleScratchContract(passSidecar, passEvList, passSummary);

    // Measure paired host overhead (median of 5 warm runs, informational only)
    const offTimes: number[] = [];
    const onTimes: number[] = [];
    for (let i = 0; i < 5; i++) {
      const t0 = performance.now();
      const r0 = runElf(sim, passElf);
      offTimes.push(performance.now() - t0);
      const t1 = performance.now();
      const r1 = runElf(sim, passElf, { watchesPath: passWatches, eventsPath: passEvents });
      onTimes.push(performance.now() - t1);
      if (r0.error || r1.error || r0.returncode !== 0 || r1.returncode !== 0) {
        throw new ContractFailure("runner.exit", "warm timing run failed");
      }
    }
    offTimes.sort((a, b) => a - b);
    onTimes.sort((a, b) => a - b);
    metrics.host_median_off_ms = Math.round(offTimes[2] * 100) / 100;
    metrics.host_median_on_ms = Math.round(onTimes[2] * 100) / 100;

    // 2. One-change negative fixtures
    const negativeCases: readonly [string, string, string, string, number, number][] = [
      ["oob_read", "scratch.bounds", "_tb_fault_oob_read", "data_read", 1, SB_PAYLOAD_START + 4],
      [
        "restored_write",
        "scratch.bounds",
        "_tb_fault_restored_write",
        "data_write",
        1,
        SB_PAYLOAD_START + 4,
      ],
      [
        "use_after_confirm",
        "scratch.use_after_confirm",
        "_tb_fault_use_after_confirm",
        "data_write",
        1,
        SB_PAYLOAD_START,
      ],
    ];
    for (const [faultName, wantRule, faultSym, wantKind, wantWidth, wantAddr] of negativeCases) {
      const scenario = `lifecycle-scratch:neg-${faultName}`;
      const [negElfBytes, negSidecar, negBorrower] = buildCase(scenario, { fault: faultName });
      if (providerRegionFingerprints([lcArt, sbArt]) !== providerFp) {
        throw new ContractFailure("provider.drift", "provider bytes changed between runs");
      }
      verifyElfMatchesSidecar(negElfBytes, negSidecar);

      const negElf = join(work, `${faultName}.elf`);
      const negWatches = join(work, `${faultName}.watches`);
      const negEvents = join(work, `${faultName}.ndjson`);
      writeFileSync(negElf, negElfBytes);
      writeFileSync(negWatches, buildWatchSpec(negSidecar), "utf8");

      const unobs = runElf(sim, negElf);
      if (unobs.error || unobs.returncode !== 0 || !unobs.stdout.equals(resOff.stdout)) {
        throw new ContractFailure(
          "negative.unobserved_mismatch",
          `${scenario} failed or changed final payload without observation`,
          {
            scenario,
            expected: `exit=0 stdout=${resOff.stdout.toString("hex")}`,
            actual: `exit=${unobs.returncode} stdout=${unobs.stdout.toString("hex")}`,
          },
        );
      }

      const obsRes = runElf(sim, negElf, { watchesPath: negWatches, eventsPath: negEvents });
      if (obsRes.error || obsRes.returncode !== 0) {
        throw new ContractFailure(
          "runner.exit",
          `${scenario} runner exited ${obsRes.returncode} before contract check`,
          { scenario },
        );
      }
      const [, negEvs, negSum] = parseEventStream(readFileSync(negEvents, "utf8"), { scenario });
      let caught: ContractFailure | null = null;
      try {
        verifyLifecycleScratchContract(negSidecar, negEvs, negSum);
      } catch (exc) {
        if (exc instanceof ContractFailure) {
          caught = exc;
        } else {
          throw exc;
        }
      }
      if (caught === null) {
        throw new ContractFailure(
          "negative.missed",
          `${scenario} unexpectedly passed contract checks!`,
          { scenario, expected: wantRule, actual: "PASS" },
        );
      }
      const faultLabelPc = negBorrower.symbols[faultSym];
      if (caught.rule !== wantRule) {
        throw new ContractFailure("negative.wrong_rule", `${scenario} failed with wrong rule`, {
          scenario,
          expected: wantRule,
          actual: `${caught.rule}: ${caught.message}`,
          cause: caught,
        });
      }
      if (
        caught.patch !== "test-borrower" ||
        caught.accessKind !== wantKind ||
        caught.width !== wantWidth ||
        caught.addr !== wantAddr ||
        caught.pc !== faultLabelPc
      ) {
        throw new ContractFailure(
          "negative.wrong_attribution",
          `${scenario} failure attribution mismatch: ${caught.message}`,
          {
            scenario,
            expected: `patch=test-borrower kind=${wantKind} width=${wantWidth} addr=${hex(wantAddr)} pc=${hex(faultLabelPc)}`,
            actual: `patch=${caught.patch} kind=${caught.accessKind} width=${caught.width} addr=${caught.addr} pc=${caught.pc}`,
            cause: caught,
          },
        );
      }
    }

    // 3. Missing callback negative check (slot 1 erased -> must fail lifecycle.missing_hit)
    const [missElfBytes, missSidecar] = buildCase("lifecycle-scratch:neg-missing-callback", {
      includeSlotPtr: false,
    });
    const missElf = join(work, "missing_cb.elf");
    const missWatches = join(work, "missing_cb.watches");
    const missEvents = join(work, "missing_cb.ndjson");
    writeFileSync(missElf, missElfBytes);
    writeFileSync(missWatches, buildWatchSpec(missSidecar), "utf8");
    const missRes = runElf(sim, missElf, { watchesPath: missWatches, eventsPath: missEvents });
    if (missRes.error || missRes.returncode !== 0) {
      throw new ContractFailure(
        "runner.exit",
        `missing-callback fixture exited ${missRes.returncode}`,
        { scenario: "lifecycle-scratch:neg-missing-callback" },
      );
    }
    const [, missEvs, missSum] = parseEventStream(readFileSync(missEvents, "utf8"), {
      scenario: "lifecycle-scratch:neg-missing-callback",
    });
    let missCaught: ContractFailure | null = null;
    try {
      verifyLifecycleScratchContract(missSidecar, missEvs, missSum);
    } catch (exc) {
      if (exc instanceof ContractFailure) missCaught = exc;
      else throw exc;
    }
    if (missCaught === null) {
      throw new ContractFailure("negative.missed", "missing-callback unexpectedly passed!");
    }
    if (missCaught.rule !== "lifecycle.missing_hit") {
      throw new ContractFailure(
        "negative.wrong_rule",
        `missing-callback failed with ${missCaught.rule} instead of lifecycle.missing_hit`,
        { cause: missCaught },
      );
    }

    // 4. Mismatched image hash negative check
    const tampered = Buffer.from(passElfBytes);
    tampered[tampered.length - 1] ^= 0xff;
    let hashCaught: ContractFailure | null = null;
    try {
      verifyElfMatchesSidecar(tampered, passSidecar);
    } catch (exc) {
      if (exc instanceof ContractFailure) hashCaught = exc;
      else throw exc;
    }
    if (hashCaught === null) {
      throw new ContractFailure(
        "negative.missed",
        "tampered image unexpectedly passed image verification!",
      );
    }
    if (hashCaught.rule !== "image.hash") {
      throw new ContractFailure(
        "negative.wrong_rule",
        `tampered image failed with ${hashCaught.rule} instead of image.hash`,
        { cause: hashCaught },
      );
    }

    // 5. Truncated stream negative check
    const truncatedLines = rawPassStream.split(/\r?\n/).filter(l => l.length > 0).slice(0, -1);
    let truncCaught: ContractFailure | null = null;
    try {
      parseEventStream(`${truncatedLines.join("\n")}\n`, {
        scenario: "lifecycle-scratch:neg-truncated",
      });
    } catch (exc) {
      if (exc instanceof ContractFailure) truncCaught = exc;
      else throw exc;
    }
    if (truncCaught === null) {
      throw new ContractFailure("negative.missed", "truncated stream unexpectedly passed!");
    }
    if (truncCaught.rule !== "stream.truncated") {
      throw new ContractFailure(
        "negative.wrong_rule",
        `truncated stream failed with ${truncCaught.rule} instead of stream.truncated`,
        { cause: truncCaught },
      );
    }

    return metrics;
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}
