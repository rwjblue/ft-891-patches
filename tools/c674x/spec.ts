/** Declarative `[target.dsp]` patch.toml reader and clean-room `dat-l2` document builder. */

import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { parseToml } from "../toml.ts";
import { parseDspDat } from "./dat.ts";
import {
  DSP_L2_RESERVED_LOW_END,
  DSP_WRITABLE_ARG_REGS,
  type DspHookSpec,
  type DspPatchTargetInput,
  type DspPlaceSpec,
  type DspTargetSpec,
  type DspTrimSpec,
  type HardwareGuard,
  L2_RAM_BASE,
  L2_RAM_END,
  type Region,
  type SpanClaim,
  bytesEqual,
  bytesToHex,
  hexAddr,
  hexToBytes,
} from "./types.ts";

const ROOT = resolve(import.meta.dirname, "../..");
const PROFILE_PATH = join(ROOT, "data/stock-2022-12.toml");
const WRITABLE_ARG_SET = new Set<string>(DSP_WRITABLE_ARG_REGS);

export interface DspPatchSpec {
  readonly name: string;
  readonly version: string;
  readonly note: string;
  readonly root: string;
  readonly targetNames: readonly string[];
  readonly requires: readonly string[];
  readonly conflicts: readonly string[];
  readonly menuNumbers: readonly string[];
  readonly allocations: {
    readonly dspL2Cave: readonly SpanClaim[];
    readonly dspL2Ram: readonly SpanClaim[];
  };
  readonly dsp: DspTargetSpec;
}

export interface StockComponent {
  readonly board: string;
  readonly version: string;
  readonly name: string;
  readonly bytes: number;
  readonly sha256: string;
}

function asTable(value: unknown, where: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`${where}: expected a table`);
  }
  return value as Record<string, unknown>;
}

function asArray(value: unknown, where: string): unknown[] {
  if (!Array.isArray(value)) throw new Error(`${where}: expected an array`);
  return value;
}

function asNonEmptyString(value: unknown, where: string): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new Error(`${where}: expected a non-empty string`);
  }
  return value;
}

function asInt(value: unknown, where: string): number {
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new Error(`${where}: expected an integer`);
  }
  return value;
}

function parseDspVersionList(value: unknown, where: string): string[] {
  const entries = asArray(value, where);
  if (entries.length === 0) {
    throw new Error(`${where}: expected a nonempty array of DSP version strings`);
  }
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of entries) {
    const ver = asNonEmptyString(item, where).trim();
    if (seen.has(ver)) {
      throw new Error(`${where}: duplicate DSP version ${JSON.stringify(ver)}`);
    }
    seen.add(ver);
    out.push(ver);
  }
  return out;
}

function parseSpanClaims(value: unknown, where: string): SpanClaim[] {
  if (value === undefined) return [];
  return asArray(value, where).map((entry, idx) => {
    const tbl = asTable(entry, `${where}[${idx}]`);
    const start = asInt(tbl.start, `${where}[${idx}].start`);
    const end = asInt(tbl.end, `${where}[${idx}].end`);
    const note = typeof tbl.note === "string" ? tbl.note : "";
    return { start, end, note };
  });
}

function loadDefaultProfile(): StockComponent[] {
  const parsed = parseToml(readFileSync(PROFILE_PATH, "utf8"));
  const components = asArray(parsed.component, "stock profile component");
  return components.map((item, idx) => {
    const tbl = asTable(item, `stock profile component[${idx}]`);
    return {
      board: asNonEmptyString(tbl.board, `component[${idx}].board`),
      version: asNonEmptyString(tbl.version, `component[${idx}].version`),
      name: asNonEmptyString(tbl.name, `component[${idx}].name`),
      bytes: asInt(tbl.bytes, `component[${idx}].bytes`),
      sha256: asNonEmptyString(tbl.sha256, `component[${idx}].sha256`),
    };
  });
}

/** Read and validate `[target.dsp]` and top-level metadata from a `patch.toml` file. */
export function readDspPatchSpec(
  specPath: string,
  options?: { readonly profile?: readonly StockComponent[] },
): DspPatchSpec {
  const raw = parseToml(readFileSync(specPath, "utf8"));
  const name = asNonEmptyString(raw.name, "name");
  const version = asNonEmptyString(raw.version, "version");
  const note = asNonEmptyString(raw.note, "note");
  const requires = raw.requires !== undefined
    ? asArray(raw.requires, "requires").map((v, i) => asNonEmptyString(v, `requires[${i}]`))
    : [];
  const conflicts = raw.conflicts !== undefined
    ? asArray(raw.conflicts, "conflicts").map((v, i) => asNonEmptyString(v, `conflicts[${i}]`))
    : [];
  const menuNumbers = raw.menu_items !== undefined
    ? asArray(raw.menu_items, "menu_items").map((v, i) =>
      asNonEmptyString(asTable(v, `menu_items[${i}]`).menu, `menu_items[${i}].menu`),
    )
    : [];

  const allocTable = raw.allocations !== undefined ? asTable(raw.allocations, "allocations") : {};
  const dspL2Cave = parseSpanClaims(allocTable.dsp_l2_cave, "allocations.dsp_l2_cave");
  const dspL2Ram = parseSpanClaims(allocTable.dsp_l2_ram, "allocations.dsp_l2_ram");

  const targetsTable = asTable(raw.target, "target");
  const targetNames = Object.keys(targetsTable);
  if (!Object.hasOwn(targetsTable, "dsp")) {
    throw new Error(`${specPath}: missing [target.dsp] table`);
  }

  const dspRaw = asTable(targetsTable.dsp, "target.dsp");
  const allowedKeys = new Set([
    "release",
    "hardware_codec",
    "compatible_dsp_versions",
    "incompatible_dsp_versions",
    "allow_dvs_nor_reads",
    "place",
    "hook",
    "bytes",
    "trim",
    "symbols",
  ]);
  for (const key of Object.keys(dspRaw)) {
    if (!allowedKeys.has(key)) {
      throw new Error(`target.dsp: unexpected key ${JSON.stringify(key)}`);
    }
  }

  const release = asNonEmptyString(dspRaw.release, "target.dsp.release");
  const profile = options?.profile ?? loadDefaultProfile();
  const component = profile.find(c => c.board === "DSP" && c.version === release);
  if (!component) {
    throw new Error(`target.dsp: unknown release ${JSON.stringify(release)}`);
  }

  const codec = asNonEmptyString(dspRaw.hardware_codec, "target.dsp.hardware_codec");
  const compatibleVersions = parseDspVersionList(
    dspRaw.compatible_dsp_versions,
    "target.dsp.compatible_dsp_versions",
  );
  const incompatibleVersions = parseDspVersionList(
    dspRaw.incompatible_dsp_versions,
    "target.dsp.incompatible_dsp_versions",
  );
  if (!compatibleVersions.includes(release)) {
    throw new Error(
      `target.dsp.compatible_dsp_versions: must include release ${JSON.stringify(release)}`,
    );
  }
  const overlap = compatibleVersions.filter(v => incompatibleVersions.includes(v)).sort();
  if (overlap.length > 0) {
    throw new Error(
      `target.dsp: DSP versions cannot be both compatible and incompatible: ${overlap.join(", ")}`,
    );
  }
  const hardwareGuard: HardwareGuard = {
    codec,
    compatibleVersions,
    incompatibleVersions,
  };

  const allowDvsNorReadsRaw = dspRaw.allow_dvs_nor_reads ?? false;
  if (typeof allowDvsNorReadsRaw !== "boolean") {
    throw new Error("target.dsp.allow_dvs_nor_reads: expected a boolean");
  }

  const places: DspPlaceSpec[] = (dspRaw.place !== undefined
    ? asArray(dspRaw.place, "target.dsp.place")
    : []
  ).map((entry, idx) => {
    const where = `target.dsp.place[${idx}]`;
    const tbl = asTable(entry, where);
    const address = asInt(tbl.address, `${where}.address`);
    const sources = asArray(tbl.sources, `${where}.sources`).map((s, si) =>
      asNonEmptyString(s, `${where}.sources[${si}]`),
    );
    const over = tbl.over !== undefined ? asNonEmptyString(tbl.over, `${where}.over`) : "stock";
    const size = tbl.size !== undefined ? asInt(tbl.size, `${where}.size`) : null;
    return { address, sources, over, size };
  });

  const hooks: DspHookSpec[] = (dspRaw.hook !== undefined
    ? asArray(dspRaw.hook, "target.dsp.hook")
    : []
  ).map((entry, idx) => {
    const where = `target.dsp.hook[${idx}]`;
    const tbl = asTable(entry, where);
    const address = asInt(tbl.address, `${where}.address`);
    const insn = asNonEmptyString(tbl.insn, `${where}.insn`);
    const symbol = asNonEmptyString(tbl.symbol, `${where}.symbol`);
    const expect =
      tbl.expect !== undefined
        ? hexToBytes(asNonEmptyString(tbl.expect, `${where}.expect`), `${where}.expect`)
        : null;
    let parallel: boolean | null = null;
    if (tbl.parallel !== undefined) {
      if (typeof tbl.parallel !== "boolean") {
        throw new Error(`${where}.parallel: expected a boolean`);
      }
      parallel = tbl.parallel;
    }
    if (parallel !== null && expect !== null && parallel !== Boolean(expect[0] & 1)) {
      throw new Error(
        `${where}: parallel=${parallel} conflicts with expect word parallel bit (${Boolean(expect[0] & 1)})`,
      );
    }
    const writableArgs: string[] = [];
    if (tbl.writable_args !== undefined) {
      for (const item of asArray(tbl.writable_args, `${where}.writable_args`)) {
        const reg = asNonEmptyString(item, `${where}.writable_args`);
        if (!WRITABLE_ARG_SET.has(reg)) {
          throw new Error(`${where}.writable_args: unsupported register ${JSON.stringify(reg)}`);
        }
        writableArgs.push(reg);
      }
    }
    return { address, insn, symbol, expect, parallel, writableArgs };
  });

  const edits: Region[] = (dspRaw.bytes !== undefined
    ? asArray(dspRaw.bytes, "target.dsp.bytes")
    : []
  ).map((entry, idx) => {
    const where = `target.dsp.bytes[${idx}]`;
    const tbl = asTable(entry, where);
    const address = asInt(tbl.address, `${where}.address`);
    const data = hexToBytes(asNonEmptyString(tbl.hex, `${where}.hex`), `${where}.hex`);
    const expect =
      tbl.expect !== undefined
        ? hexToBytes(asNonEmptyString(tbl.expect, `${where}.expect`), `${where}.expect`)
        : null;
    return { address, data, erased: false, expect };
  });

  const trims: DspTrimSpec[] = (dspRaw.trim !== undefined
    ? asArray(dspRaw.trim, "target.dsp.trim")
    : []
  ).map((entry, idx) => {
    const where = `target.dsp.trim[${idx}]`;
    const tbl = asTable(entry, where);
    const address = asInt(tbl.address, `${where}.address`);
    const size = asInt(tbl.size, `${where}.size`);
    const note = tbl.note !== undefined ? asNonEmptyString(tbl.note, `${where}.note`) : undefined;
    if (size <= 0 || address % 4 !== 0 || size % 4 !== 0) {
      throw new Error(`${where}: address and size must be positive 4-byte aligned integers`);
    }
    if (address < DSP_L2_RESERVED_LOW_END || address + size > L2_RAM_END) {
      throw new Error(
        `${where}: span [${hexAddr(address)}, ${hexAddr(address + size)}) lies outside writable L2 RAM`,
      );
    }
    return note !== undefined ? { address, size, note } : { address, size };
  });

  const symbols: Record<string, number> = {};
  if (dspRaw.symbols !== undefined) {
    const symTbl = asTable(dspRaw.symbols, "target.dsp.symbols");
    for (const [sym, addr] of Object.entries(symTbl)) {
      symbols[sym] = asInt(addr, `target.dsp.symbols.${sym}`);
    }
  }

  return {
    name,
    version,
    note,
    root: dirname(resolve(specPath)),
    targetNames,
    requires,
    conflicts,
    menuNumbers,
    allocations: { dspL2Cave, dspL2Ram },
    dsp: {
      release,
      imageFormat: "dat-l2",
      hardwareGuard,
      allowDvsNorReads: allowDvsNorReadsRaw,
      places,
      hooks,
      edits,
      trims,
      symbols,
      baseName: component.name,
      baseSize: component.bytes,
      baseSha256: component.sha256,
    },
  };
}

/** Build a `dat-l2` target JSON object from linked DSP regions (and optional stock `.dat`). */
export function buildDspDatL2Target(
  target: DspTargetSpec,
  linkedRegions: readonly Region[],
  options?: { readonly stockDat?: Uint8Array | null },
): DspPatchTargetInput {
  const allRegions = [...linkedRegions, ...target.edits].sort((a, b) => a.address - b.address);
  let prevEnd = 0;
  for (const region of allRegions) {
    const end = region.address + region.data.length;
    if (region.address < L2_RAM_BASE || end > L2_RAM_END) {
      throw new Error(
        `dsp: region [${hexAddr(region.address)}, ${hexAddr(end)}) outside L2 RAM`,
      );
    }
    if (region.address < DSP_L2_RESERVED_LOW_END) {
      throw new Error(
        `dsp: region [${hexAddr(region.address)}, ${hexAddr(end)}) ` +
          `overlaps reserved low L2 [${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
      );
    }
    if (region.address < prevEnd) {
      throw new Error(`dsp: overlapping regions at ${hexAddr(region.address)}`);
    }
    prevEnd = end;
  }

  const stockTable = options?.stockDat ? parseDspDat(options.stockDat) : null;
  const hookByAddr = new Map<number, DspHookSpec>(target.hooks.map(h => [h.address, h]));

  const sections: Array<{ address: string; hex: string }> = [];
  const regions: Array<{ offset: string; hex: string; expect?: string }> = [];

  for (const region of allRegions) {
    if (region.erased) {
      sections.push({ address: hexAddr(region.address), hex: bytesToHex(region.data) });
      continue;
    }
    let regionData = region.data;
    const row: { offset: string; hex: string; expect?: string } = {
      offset: hexAddr(region.address),
      hex: bytesToHex(regionData),
    };
    if (stockTable !== null) {
      const sec = stockTable.sections.find(
        s => s.address <= region.address && region.address + regionData.length <= s.end,
      );
      if (!sec) {
        throw new Error(
          `dsp: region ${hexAddr(region.address)} is outside all stock DSP sections`,
        );
      }
      const rel = region.address - sec.address;
      const original = sec.data.subarray(rel, rel + regionData.length);
      if (region.expect !== null && !bytesEqual(region.expect, original)) {
        throw new Error(
          `dsp: expect mismatch at ${hexAddr(region.address)}: ` +
            `spec has ${bytesToHex(region.expect)}, image has ${bytesToHex(original)}`,
        );
      }
      const hook = hookByAddr.get(region.address);
      if (
        hook !== undefined &&
        hook.parallel === null &&
        hook.expect === null &&
        regionData.length === 4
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
    }
    regions.push(row);
  }

  const trimSections = (target.trims ?? []).map(t => ({
    address: hexAddr(t.address),
    size: t.size,
  }));

  return {
    base_name: target.baseName,
    base_size: target.baseSize,
    base_sha256: target.baseSha256,
    format: "dat-l2",
    dsp_release: target.release,
    hardware_guard: {
      codec: target.hardwareGuard.codec,
      compatible_versions: [...target.hardwareGuard.compatibleVersions],
      incompatible_versions: [...target.hardwareGuard.incompatibleVersions],
    },
    sections,
    regions,
    ...(trimSections.length > 0 ? { trim_sections: trimSections } : {}),
  };
}
