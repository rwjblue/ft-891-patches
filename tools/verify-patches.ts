/** Verify patch directory completeness, H8SX linking, and static disassembly safety. */

import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { auditDspTarget, bytesEqual, hexAddr, parseIntLiteral } from "./c674x/index.ts";
import {
  MODS_TOOLS,
  PTR_SIZE,
  SEMVER,
  binutilsDir,
  effectiveTesting,
  inLifecycleTable,
  inMenuBusTable,
  linkTarget,
  menuItemKindFlagsByte,
  menuItemPtrAddress,
  readSpec,
  toDspTargetSpec,
  type MenuItem,
  type Region,
  type Target,
} from "./patchbuild.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const PATCHES_DIR = join(ROOT, "patches");
export const CATALOG_PATH = join(PATCHES_DIR, "README.md");

export const REQUIRED_FILES = [
  "patch.toml",
  "README.md",
  "bench-card.md",
  "test_host.c",
  "test_sim.s",
] as const;

export const ACCEPTANCE_SUITE_FILES = ["test-acceptance.ts", "test_acceptance.py"] as const;

export const DSP_REQUIRED_FILES = [
  "patch.toml",
  "README.md",
  "bench-card.md",
  "test-dsp.test.ts",
] as const;

export const INSN_RE = /^\s*([0-9a-fA-F]+):\s+((?:[0-9a-fA-F]{2}\s+)+)\t(\S+)(?:\s+(.*))?$/;
export const REL_BRANCH_MNEMONICS: ReadonlySet<string> = new Set([
  "bra",
  "bsr",
  "brn",
  "bhi",
  "bls",
  "bcc",
  "bhs",
  "bcs",
  "blo",
  "bne",
  "beq",
  "bvc",
  "bvs",
  "bpl",
  "bmi",
  "bge",
  "blt",
  "bgt",
  "ble",
]);
export const REL_TARGET_RE = /\(0x([0-9a-fA-F]+)\)/;
export const ABS_TARGET_RE = /@0x([0-9a-fA-F]+):(?:16|24|32)/;
export const HAZARD_PATTERNS: readonly (readonly [RegExp, string])[] = [
  [
    /^01\s+40\s+6d\s+(?:f0|70)\b/,
    "stc/ldc ccr stack op (known broken in GNU h8300-elf-run simulator)",
  ],
  [
    /^01\s+0a\s+48\b/,
    "H8SX memory-operand cmp.l (raises SIGILL in GNU h8300-elf-run simulator)",
  ],
];

export const RADIO_MODE_FLAGS_ADDR = 0xff2023;
export const WAIT_TUNER_FLAGS_ADDR = 0xff2027;
const RX_GUARD_ENTRY_RE =
  /^\s*RX_GUARD_ENTRY\s+([A-Za-z_][A-Za-z0-9_]*)\s*,\s*(0x[0-9a-fA-F]+|[0-9]+)\b/;
const MOV_BYTE_SYM_RE = /^\s*mov\.b\s+@([A-Za-z_][A-Za-z0-9_]*):24\s*,\s*([a-z0-9]+)\b/i;
const BNE_BEQ_RE = /^\s*b(?:ne|eq)(?::\d+)?\b/i;

export type ParsedInstruction = readonly [
  addr: number,
  rawHex: string,
  mnemonic: string,
  operands: string,
];

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function readU32Be(data: Uint8Array, offset = 0): number {
  const view = new DataView(data.buffer, data.byteOffset + offset, 4);
  return view.getUint32(0, false);
}

function isEvenInRange(addr: number, lo: number, hi: number): boolean {
  return addr >= lo && addr < hi && addr % 2 === 0;
}

function runStdout(cmd: string, args: readonly string[]): string {
  const res = spawnSync(cmd, args, { stdio: ["inherit", "pipe", "pipe"] });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    const stderr = res.stderr ? res.stderr.toString("utf8").trim() : "";
    throw new Error(
      `${cmd} ${args.join(" ")} exited with status ${res.status}${stderr ? `: ${stderr}` : ""}`,
    );
  }
  return (res.stdout ?? Buffer.alloc(0)).toString("utf8");
}

/** Reject RX guards on 0xff2023 bits 1..2 or 0xff2027 bit 6 that can stick set. */
export function auditRadioModeGuardSources(patchDir: string, mainTarget: Target): string[] {
  const radioSyms = new Set<string>();
  const tunerSyms = new Set<string>();
  for (const [name, addr] of Object.entries(mainTarget.symbols)) {
    if (addr === RADIO_MODE_FLAGS_ADDR) radioSyms.add(name);
    if (addr === WAIT_TUNER_FLAGS_ADDR) tunerSyms.add(name);
  }
  if (radioSyms.size === 0 && tunerSyms.size === 0) return [];

  const errors: string[] = [];
  const seenSources = new Set<string>();
  const patchName = basename(patchDir);
  for (const place of mainTarget.places) {
    for (const src of place.sources) {
      if (!src.endsWith(".s") || seenSources.has(src)) continue;
      seenSources.add(src);
      const srcPath = join(patchDir, src);
      if (!existsSync(srcPath) || !statSync(srcPath).isFile()) continue;
      const lines = readFileSync(srcPath, "utf8").split(/\r?\n/);
      let prevUnmaskedSym: string | null = null;
      for (let i = 0; i < lines.length; i++) {
        const lineno = i + 1;
        const raw = lines[i];
        const semi = raw.indexOf(";");
        const code = (semi >= 0 ? raw.slice(0, semi) : raw).trim();
        if (!code) continue;

        const m = RX_GUARD_ENTRY_RE.exec(code);
        if (m && radioSyms.has(m[1])) {
          const mask = parseIntLiteral(m[2]);
          if (mask !== null && (mask & 0x06) !== 0) {
            errors.push(
              `patches/${patchName}/${src}:${lineno}: RX_GUARD_ENTRY ${m[1]}, ${m[2]} ` +
                "tests sticky/stale 0xff2023 bits 1..2 (use 0x89 or 0x80; active Menu edit has bit 3 set)",
            );
          }
        }
        if (m && tunerSyms.has(m[1])) {
          const mask = parseIntLiteral(m[2]);
          if (mask !== null && (mask & 0x40) !== 0) {
            errors.push(
              `patches/${patchName}/${src}:${lineno}: RX_GUARD_ENTRY ${m[1]}, ${m[2]} ` +
                "tests sticky 0xff2027 bit 6 (use 0x80; bit 7 is always set during active FC-50 tuning)",
            );
          }
        }
        if (prevUnmaskedSym !== null && BNE_BEQ_RE.test(code)) {
          errors.push(
            `patches/${patchName}/${src}:${lineno}: unmasked branch on 0xff2023 (${prevUnmaskedSym}) ` +
              "tests sticky/stale bits 1..2 (mask with #0x89 before branching)",
          );
        }
        const movM = MOV_BYTE_SYM_RE.exec(code);
        prevUnmaskedSym = movM && radioSyms.has(movM[1]) ? movM[1] : null;
      }
    }
  }
  return errors;
}

export function discoverPatchDirs(patchesDir: string = PATCHES_DIR): string[] {
  if (!existsSync(patchesDir) || !statSync(patchesDir).isDirectory()) return [];
  return readdirSync(patchesDir, { withFileTypes: true })
    .filter(e => e.isDirectory() && !e.name.startsWith("."))
    .map(e => join(patchesDir, e.name))
    .sort(cmpAscii);
}

export function verifyPatchStructure(
  patchesDir: string = PATCHES_DIR,
  catalogPath: string = CATALOG_PATH,
  options?: { readonly names?: readonly string[] | null },
): string[] {
  let dirs = discoverPatchDirs(patchesDir);
  const names = options?.names;
  if (names && names.length > 0) {
    const wanted = new Set(names);
    const present = new Set(dirs.map(d => basename(d)));
    const missingDirs = [...wanted].filter(n => !present.has(n)).sort(cmpAscii);
    if (missingDirs.length > 0) {
      throw new Error(`unknown patch directories: ${missingDirs.join(", ")}`);
    }
    dirs = dirs.filter(d => wanted.has(basename(d)));
  }

  const catalogExists = existsSync(catalogPath) && statSync(catalogPath).isFile();
  const catalogText = catalogExists ? readFileSync(catalogPath, "utf8") : "";
  const errors: string[] = [];

  for (const patchDir of dirs) {
    const patchName = basename(patchDir);
    const specPath = join(patchDir, "patch.toml");
    let spec = null;
    if (existsSync(specPath) && statSync(specPath).isFile()) {
      try {
        spec = readSpec(specPath);
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        errors.push(`patches/${patchName}/patch.toml: ${msg}`);
      }
    }

    let required: readonly string[];
    let requireAcceptanceSuite = true;
    if (spec !== null) {
      const targetKeys = Object.keys(spec.targets);
      if (targetKeys.length === 1 && targetKeys[0] === "dsp") {
        required = DSP_REQUIRED_FILES;
        requireAcceptanceSuite = false;
      } else if (Object.hasOwn(spec.targets, "dsp")) {
        required = [...REQUIRED_FILES, "test-dsp.test.ts"];
      } else {
        required = REQUIRED_FILES;
      }
    } else {
      required = REQUIRED_FILES;
    }

    for (const req of required) {
      const reqPath = join(patchDir, req);
      if (!existsSync(reqPath) || !statSync(reqPath).isFile()) {
        errors.push(`patches/${patchName}: missing required file ${req}`);
      }
    }

    if (requireAcceptanceSuite) {
      const hasTs =
        existsSync(join(patchDir, "test-acceptance.ts")) &&
        statSync(join(patchDir, "test-acceptance.ts")).isFile();
      const hasPy =
        existsSync(join(patchDir, "test_acceptance.py")) &&
        statSync(join(patchDir, "test_acceptance.py")).isFile();
      if (hasTs && hasPy) {
        errors.push(
          `patches/${patchName}: found both test-acceptance.ts and test_acceptance.py; keep only one`,
        );
      } else if (!hasTs && !hasPy) {
        errors.push(
          `patches/${patchName}: missing required acceptance suite (test-acceptance.ts or test_acceptance.py)`,
        );
      }
    }

    if (spec !== null) {
      const main = spec.targets.main;
      if (main) {
        const callbacks = new Set(
          main.ptrs.filter(p => MODS_TOOLS.includes(p.address)).map(p => p.symbol),
        );
        const declared = new Set(
          spec.actions
            .filter(a => a.type === "tool" && a.callback !== null)
            .map(a => a.callback!),
        );
        const sameCallbacks =
          callbacks.size === declared.size && [...callbacks].every(c => declared.has(c));
        if (
          !sameCallbacks ||
          (patchName === "function-pages" && !spec.actions.some(a => a.type === "page"))
        ) {
          errors.push(`${patchName}: every MODS registration needs an explicit action policy`);
        }
        errors.push(...auditRadioModeGuardSources(patchDir, main));
      }

      const dsp = spec.targets.dsp;
      if (dsp) {
        try {
          auditDspTarget(toDspTargetSpec(dsp), patchDir, {
            patchName,
            conflictsWithScope: spec.conflicts.includes("scope"),
          });
        } catch (err) {
          const msg = err instanceof Error ? err.message : String(err);
          errors.push(`patches/${patchName}: ${msg}`);
        }
      }

      if (!SEMVER.test(spec.version)) {
        errors.push(
          `patches/${patchName}/patch.toml: version must be SemVer MAJOR.MINOR.PATCH, got ${JSON.stringify(spec.version)}`,
        );
      }

      if (spec.testing === null) {
        errors.push(`patches/${patchName}/patch.toml: missing required [testing] table`);
      } else {
        const [effStatus] = effectiveTesting(spec);
        const major = SEMVER.test(spec.version)
          ? Number.parseInt(spec.version.split(".")[0], 10)
          : 0;
        if (effStatus === "bench" && major < 1) {
          errors.push(
            `patches/${patchName}/patch.toml: radio-tested patches must be >= 1.0.0, got ${JSON.stringify(spec.version)}`,
          );
        }
        if (
          spec.testing.status === "bench" &&
          spec.testing.testedVersion !== null &&
          Number.parseInt(spec.testing.testedVersion.split(".")[0], 10) < 1
        ) {
          errors.push(
            `patches/${patchName}/patch.toml: testing.tested_version for bench must be >= 1.0, got ${JSON.stringify(spec.testing.testedVersion)}`,
          );
        }
      }
    }

    if (catalogExists && !catalogText.includes(`${patchName}/README.md`)) {
      errors.push(`patches/README.md: missing catalog entry for ${patchName}`);
    }
  }

  if (errors.length > 0) {
    throw new Error(errors.join("\n"));
  }
  return dirs;
}

export function parseInstructions(listing: string): ParsedInstruction[] {
  const instructions: ParsedInstruction[] = [];
  for (const line of listing.split(/\r?\n/)) {
    const match = INSN_RE.exec(line);
    if (!match) continue;
    const addr = Number.parseInt(match[1], 16);
    const rawHex = match[2].toLowerCase().trim().split(/\s+/).join(" ");
    const mnemonic = match[3].toLowerCase();
    const operands = (match[4] ?? "").trim();
    instructions.push([addr, rawHex, mnemonic, operands]);
  }
  return instructions;
}

/** Audit objdump -d output for branch bounds, jump targets, and known hazards. */
export function auditDisassembly(
  listing: string,
  options: {
    readonly placeRange: readonly [number, number];
    readonly placeRanges?: readonly (readonly [number, number])[];
    readonly allInsnAddrs?: ReadonlySet<number>;
    readonly allowedSymbols: ReadonlySet<number>;
    readonly label?: string;
  },
): number {
  const label = options.label ?? "<disassembly>";
  const instructions = parseInstructions(listing);
  if (instructions.length === 0) {
    throw new Error(`${label}: objdump produced no instructions`);
  }

  const placeRanges = options.placeRanges ?? [options.placeRange];
  const [localLo, localHi] = options.placeRange;
  const localAddrs = new Set(instructions.map(([addr]) => addr));
  const knownAddrs = options.allInsnAddrs ?? localAddrs;

  const inAnyPlace = (address: number): boolean =>
    placeRanges.some(([lo, hi]) => address >= lo && address < hi);

  const errors: string[] = [];
  for (const [addr, rawHex, mnemonic, operands] of instructions) {
    for (const [pattern, reason] of HAZARD_PATTERNS) {
      if (pattern.test(rawHex)) {
        errors.push(`${label} @ ${hexAddr(addr)}: ${mnemonic} ${operands} — ${reason}`);
      }
    }

    if (REL_BRANCH_MNEMONICS.has(mnemonic)) {
      const targetMatch = REL_TARGET_RE.exec(operands);
      if (!targetMatch) {
        errors.push(
          `${label} @ ${hexAddr(addr)}: could not parse branch target in ${mnemonic} ${JSON.stringify(operands)}`,
        );
        continue;
      }
      const target = Number.parseInt(targetMatch[1], 16);
      if (target < localLo || target >= localHi) {
        errors.push(
          `${label} @ ${hexAddr(addr)}: ${mnemonic} target ${hexAddr(target)} escapes cave ` +
            `[${hexAddr(localLo)}, ${hexAddr(localHi)}) (likely signed 8-bit branch wrap; use :16)`,
        );
      } else if (!localAddrs.has(target)) {
        errors.push(
          `${label} @ ${hexAddr(addr)}: ${mnemonic} target ${hexAddr(target)} does not land ` +
            "on an instruction boundary",
        );
      }
    } else if (mnemonic === "jmp" || mnemonic === "jsr") {
      const targetMatch = ABS_TARGET_RE.exec(operands);
      if (targetMatch) {
        const target = Number.parseInt(targetMatch[1], 16);
        if (inAnyPlace(target)) {
          if (!knownAddrs.has(target)) {
            errors.push(
              `${label} @ ${hexAddr(addr)}: ${mnemonic} target ${hexAddr(target)} inside ` +
                "cave is not on an instruction boundary",
            );
          }
        } else if (!options.allowedSymbols.has(target)) {
          errors.push(
            `${label} @ ${hexAddr(addr)}: ${mnemonic} target ${hexAddr(target)} is neither ` +
              "in a placed cave nor declared in [target.*.symbols]",
          );
        }
      }
    }
  }

  if (errors.length > 0) {
    throw new Error(errors.join("\n"));
  }
  return instructions.length;
}

export function auditHookDisassembly(
  listing: string,
  options: {
    readonly expectedInsn: string;
    readonly knownAddrs: ReadonlySet<number>;
    readonly label?: string;
  },
): void {
  const label = options.label ?? "<hook>";
  const instructions = parseInstructions(listing);
  if (instructions.length !== 1) {
    throw new Error(`${label}: expected 1 hook instruction, decoded ${instructions.length}`);
  }
  const [addr, _rawHex, mnemonic, operands] = instructions[0];
  if (mnemonic !== options.expectedInsn) {
    throw new Error(
      `${label} @ ${hexAddr(addr)}: expected ${options.expectedInsn}, decoded ${mnemonic}`,
    );
  }
  const targetMatch = ABS_TARGET_RE.exec(operands);
  if (!targetMatch) {
    throw new Error(
      `${label} @ ${hexAddr(addr)}: could not parse hook target in ${JSON.stringify(operands)}`,
    );
  }
  const target = Number.parseInt(targetMatch[1], 16);
  if (!options.knownAddrs.has(target)) {
    throw new Error(
      `${label} @ ${hexAddr(addr)}: hook target ${hexAddr(target)} is not an instruction ` +
        "entry inside a placed cave",
    );
  }
}

function readPlacedBytes(
  placeRegions: readonly Region[],
  address: number,
  length: number,
): Uint8Array | null {
  for (const region of placeRegions) {
    const lo = region.address;
    const hi = lo + region.data.length;
    if (lo <= address && address + length <= hi) {
      const off = address - lo;
      return region.data.subarray(off, off + length);
    }
  }
  return null;
}

/** Cross-check linked 32-byte MENU_BUS_DESC (and enum labels) against [[menu_items]]. */
export function auditMenuItemDescriptors(
  menuItems: readonly MenuItem[],
  options: {
    readonly ptrRegions: readonly Region[];
    readonly placeRegions: readonly Region[];
    readonly knownAddrs: ReadonlySet<number>;
    readonly label?: string;
  },
): void {
  if (menuItems.length === 0) return;
  const label = options.label ?? "<menu_items>";
  const ptrsByAddr = new Map<number, number>(
    options.ptrRegions.map(r => [r.address, readU32Be(r.data, 0)]),
  );
  for (const item of menuItems) {
    const ptrAddr = menuItemPtrAddress(item);
    const descAddr = ptrsByAddr.get(ptrAddr);
    if (descAddr === undefined) {
      throw new Error(
        `${label}: ${item.menu} (${item.descriptor}) missing linked ptr at ${hexAddr(ptrAddr)}`,
      );
    }
    const raw = readPlacedBytes(options.placeRegions, descAddr, 32);
    if (raw === null) {
      throw new Error(
        `${label}: ${item.menu} descriptor at ${hexAddr(descAddr)} does not fit inside a placed cave`,
      );
    }
    const [abi, kindFlags, defaultVal, minVal, maxVal, stepVal, groupId, reserved] = raw;
    const optionsPtr = readU32Be(raw, 8);
    const opsPtr = readU32Be(raw, 12);
    const titleBytes = raw.subarray(16, 31);

    if (abi !== 1) {
      throw new Error(`${label}: ${item.menu} descriptor ABI ${abi} != 1`);
    }
    const expectedFlags = menuItemKindFlagsByte(item);
    if (kindFlags !== expectedFlags) {
      throw new Error(
        `${label}: ${item.menu} kind_flags ${hexAddr(kindFlags)} != declared ${hexAddr(expectedFlags)}`,
      );
    }
    if (
      defaultVal !== item.default ||
      minVal !== item.min ||
      maxVal !== item.max ||
      stepVal !== item.step
    ) {
      throw new Error(
        `${label}: ${item.menu} descriptor (default,min,max,step) ` +
          `(${defaultVal}, ${minVal}, ${maxVal}, ${stepVal}) != declared ` +
          `(${item.default}, ${item.min}, ${item.max}, ${item.step})`,
      );
    }
    if (groupId !== 0 || reserved !== 0) {
      throw new Error(`${label}: ${item.menu} descriptor group_id/reserved must be (0, 0)`);
    }
    if (!isEvenInRange(opsPtr, 0x40000, 0x60000) || !options.knownAddrs.has(opsPtr)) {
      throw new Error(
        `${label}: ${item.menu} ops_ptr ${hexAddr(opsPtr)} must be an even instruction entry in [0x40000, 0x60000)`,
      );
    }
    const expectedTitle = new Uint8Array(Buffer.from(item.title.padEnd(15, " "), "ascii"));
    if (!bytesEqual(titleBytes, expectedTitle)) {
      throw new Error(
        `${label}: ${item.menu} descriptor title ${JSON.stringify(Buffer.from(titleBytes).toString("latin1"))} != declared ${JSON.stringify(item.title.padEnd(15, " "))}`,
      );
    }
    if (item.kind === "enum") {
      if (!isEvenInRange(optionsPtr, 0x40000, 0x60000)) {
        throw new Error(
          `${label}: ${item.menu} options_ptr ${hexAddr(optionsPtr)} must be even in [0x40000, 0x60000)`,
        );
      }
      const expectedOptsStr = item.options.map(opt => opt.label.padEnd(10, " ")).join("");
      const expectedOpts = new Uint8Array(Buffer.from(expectedOptsStr, "ascii"));
      const actualOpts = readPlacedBytes(options.placeRegions, optionsPtr, expectedOpts.length);
      if (actualOpts === null || !bytesEqual(actualOpts, expectedOpts)) {
        throw new Error(
          `${label}: ${item.menu} enum labels at ${hexAddr(optionsPtr)} do not match [[menu_items]] options`,
        );
      }
    }
  }
}

export function auditPtrRegion(
  region: Region,
  options: {
    readonly board: string;
    readonly knownAddrs: ReadonlySet<number>;
    readonly placeBounds?: readonly (readonly [number, number])[] | null;
    readonly label?: string;
  },
): void {
  const label = options.label ?? "<ptr>";
  if (region.data.length !== PTR_SIZE) {
    throw new Error(`${label}: expected ${PTR_SIZE}-byte pointer, got ${region.data.length}`);
  }
  const target = readU32Be(region.data, 0);
  if (options.board === "main" && inMenuBusTable(region.address)) {
    if (!isEvenInRange(target, 0x40000, 0x60000)) {
      throw new Error(
        `${label} @ ${hexAddr(region.address)}: menu-bus descriptor ${hexAddr(target)} ` +
          "must be an even address in [0x40000, 0x60000)",
      );
    }
    if (options.placeBounds !== undefined && options.placeBounds !== null) {
      if (!options.placeBounds.some(([lo, hi]) => target >= lo && target < hi)) {
        throw new Error(
          `${label} @ ${hexAddr(region.address)}: menu-bus descriptor ${hexAddr(target)} ` +
            "does not lie inside a placed cave",
        );
      }
    } else if (!options.knownAddrs.has(target)) {
      throw new Error(
        `${label} @ ${hexAddr(region.address)}: pointer target ${hexAddr(target)} is not an ` +
          "instruction entry inside a placed cave",
      );
    }
    return;
  }

  // Match the runtime checks before indirect calls through these MAIN tables.
  const mainTables: Array<[string, (addr: number) => boolean]> = [
    ["lifecycle", inLifecycleTable],
    ["MODS", addr => MODS_TOOLS.includes(addr)],
    ["display", addr => addr >= 0x44300 && addr < 0x44310],
    ["badge", addr => addr >= 0x4d000 && addr < 0x4d020],
  ];
  for (const [name, inSlots] of mainTables) {
    if (
      options.board === "main" &&
      inSlots(region.address) &&
      !isEvenInRange(target, 0x40000, 0x60000)
    ) {
      throw new Error(
        `${label} @ ${hexAddr(region.address)}: ${name} callback ${hexAddr(target)} ` +
          "must be an even address in [0x40000, 0x60000)",
      );
    }
  }
  if (!options.knownAddrs.has(target)) {
    throw new Error(
      `${label} @ ${hexAddr(region.address)}: pointer target ${hexAddr(target)} is not an ` +
        "instruction entry inside a placed cave",
    );
  }
}

export function parsePlaceTextEnds(symtabListing: string): Record<number, number> {
  const ends: Record<number, number> = {};
  for (const line of symtabListing.split(/\r?\n/)) {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 5) continue;
    const sym = fields[fields.length - 1];
    const match = /^__place(\d+)_text_end$/.exec(sym);
    if (match) {
      ends[Number.parseInt(match[1], 10)] = Number.parseInt(fields[0], 16);
    }
  }
  return ends;
}

export function verifyPatchBuildAndAudit(
  patchDir: string,
  bindir: string | null,
  options?: { readonly gccImage?: string | null },
): number {
  const spec = readSpec(join(patchDir, "patch.toml"));
  const objdump = bindir !== null ? join(bindir, "h8300-elf-objdump") : null;
  const patchName = basename(patchDir);
  let totalInsns = 0;

  const tmpPath = mkdtempSync(join(tmpdir(), `ft891-verify-${patchName}-`));
  try {
    for (const [board, target] of Object.entries(spec.targets)) {
      if (board === "dsp") {
        totalInsns += auditDspTarget(toDspTargetSpec(target), spec.root, {
          patchName: `patches/${patchName} (dsp)`,
          conflictsWithScope: spec.conflicts.includes("scope"),
        });
        continue;
      }
      const work = join(tmpPath, board);
      const regions = linkTarget(target, spec.root, bindir, options?.gccImage ?? null, work);
      if (target.places.length === 0 && target.hooks.length === 0 && target.ptrs.length === 0) {
        continue;
      }
      if (!objdump) {
        throw new Error("H8 binutils directory is required to audit H8SX targets");
      }
      const placeRegions = regions.slice(0, target.places.length);
      const symtab = runStdout(objdump, ["-t", join(work, "linked.elf")]);
      const textEnds = parsePlaceTextEnds(symtab);
      const placeRanges: Array<[number, number]> = placeRegions.map((r, i) => [
        r.address,
        Object.hasOwn(textEnds, i) ? textEnds[i] : r.address + r.data.length,
      ]);
      const allowedSymbols = new Set(Object.values(target.symbols));
      const listings: Array<string | null> = [];
      const allInsnAddrs = new Set<number>();

      for (let i = 0; i < placeRanges.length; i++) {
        const [lo, hi] = placeRanges[i];
        if (hi <= lo) {
          listings.push(null);
          continue;
        }
        const listing = runStdout(objdump, [
          "-d",
          "-j",
          `.place${i}`,
          `--stop-address=${hexAddr(hi)}`,
          join(work, "linked.elf"),
        ]);
        listings.push(listing);
        for (const [addr] of parseInstructions(listing)) {
          allInsnAddrs.add(addr);
        }
      }

      for (let i = 0; i < listings.length; i++) {
        const listing = listings[i];
        if (listing === null) continue;
        totalInsns += auditDisassembly(listing, {
          placeRange: placeRanges[i],
          placeRanges,
          allInsnAddrs,
          allowedSymbols,
          label: `patches/${patchName} (${board} .place${i})`,
        });
      }

      for (let i = 0; i < target.hooks.length; i++) {
        const hook = target.hooks[i];
        const hookListing = runStdout(objdump, [
          "-d",
          "-j",
          `.hook${i}`,
          join(work, "linked.elf"),
        ]);
        auditHookDisassembly(hookListing, {
          expectedInsn: hook.insn,
          knownAddrs: allInsnAddrs,
          label: `patches/${patchName} (${board} .hook${i})`,
        });
      }

      const ptrRegions = regions.slice(target.places.length + target.hooks.length);
      const placeBounds: Array<[number, number]> = placeRegions.map(r => [
        r.address,
        r.address + r.data.length,
      ]);
      for (let i = 0; i < ptrRegions.length; i++) {
        auditPtrRegion(ptrRegions[i], {
          board,
          knownAddrs: allInsnAddrs,
          placeBounds,
          label: `patches/${patchName} (${board} .ptr${i})`,
        });
      }

      if (board === "main" && spec.menuItems.length > 0) {
        auditMenuItemDescriptors(spec.menuItems, {
          ptrRegions,
          placeRegions,
          knownAddrs: allInsnAddrs,
          label: `patches/${patchName} (main menu_items)`,
        });
      }
    }
  } finally {
    rmSync(tmpPath, { recursive: true, force: true });
  }
  return totalInsns;
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let parsed;
  try {
    parsed = parseArgs({
      args: [...argv],
      allowPositionals: true,
      options: {
        "structure-only": { type: "boolean", default: false },
        "gcc-image": { type: "string" },
        help: { type: "boolean", short: "h", default: false },
      },
    });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`verify-patches: ${msg}\n`);
    return 2;
  }

  if (parsed.values.help) {
    process.stdout.write(
      [
        "usage: verify-patches [-h] [--structure-only] [--gcc-image GCC_IMAGE] [patch ...]",
        "",
        "Verify patch structure, H8SX linking, and static disassembly safety.",
      ].join("\n") + "\n",
    );
    return 0;
  }

  try {
    const dirs = verifyPatchStructure(PATCHES_DIR, CATALOG_PATH, {
      names: parsed.positionals.length > 0 ? parsed.positionals : null,
    });
    if (parsed.values["structure-only"]) {
      process.stdout.write(`Patch structure check passed (${dirs.length} patch dirs)\n`);
      return 0;
    }
    const needsH8 = dirs.some(d =>
      Object.keys(readSpec(join(d, "patch.toml")).targets).some(b => b !== "dsp"),
    );
    const bindir = needsH8 ? binutilsDir() : null;
    for (const patchDir of dirs) {
      const spec = readSpec(join(patchDir, "patch.toml"));
      const insns = verifyPatchBuildAndAudit(patchDir, bindir, {
        gccImage: parsed.values["gcc-image"] ?? null,
      });
      const targetKeys = Object.keys(spec.targets);
      const arch = targetKeys.length === 1 && targetKeys[0] === "dsp" ? "C674x" : "H8SX";
      process.stdout.write(
        `PASS ${arch} build & static audit: patches/${basename(patchDir)} (${insns} instructions verified)\n`,
      );
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`verify-patches: ${msg}\n`);
    return 1;
  }
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
