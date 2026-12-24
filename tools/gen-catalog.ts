import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const PATCHES_DIR = join(ROOT, "patches");
export const CATALOG_PATH = join(PATCHES_DIR, "README.md");

const PTR_SIZE = 4;
const MAJOR_MINOR_RE = /^(\d+\.\d+)(?:\.\d+)?$/;

export const TESTING_LABELS: Readonly<Record<string, string>> = {
  bench: "Radio tested",
  cpu: "Simulator tested",
  issue: "Known issue",
  untested: "Untested",
};

interface PlaceInfo {
  over: string;
  size: number | null;
}

interface PtrInfo {
  address: number;
  over: string;
}

interface TargetInfo {
  release: string;
  hardwareGuardCodec: string | null;
  places: PlaceInfo[];
  ptrs: PtrInfo[];
  symbols: Record<string, number>;
}

interface SpanInfo {
  start: number;
  end: number;
}

interface AllocationsInfo {
  mainRam: SpanInfo[];
  dspL2Ram: SpanInfo[];
  fram: SpanInfo[];
  mainSlots: SpanInfo[];
}

interface TestingInfo {
  status: string;
  testedVersion: string | null;
  note: string | null;
}

interface LifecycleInfo {
  abi: number;
  slot: number;
}

interface WorkspaceInfo {
  abi: number;
  ownerId: number;
  size: number;
}

interface MenuOptionInfo {
  value: number;
  label: string;
}

interface MenuItemInfo {
  menu: string;
  cat: string;
  title: string;
  kind: string;
  default: number;
  min: number;
  max: number;
  step: number;
  unit: string | null;
  readOnly: boolean;
  options: MenuOptionInfo[];
}

export interface CatalogSpec {
  version: string;
  requires: string[];
  conflicts: string[];
  testing: TestingInfo | null;
  lifecycle: LifecycleInfo | null;
  workspace: WorkspaceInfo | null;
  allocations: AllocationsInfo;
  targets: Record<string, TargetInfo>;
  menuItems: MenuItemInfo[];
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function asTable(value: unknown, where: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`${where}: expected a table`);
  }
  return value as Record<string, unknown>;
}

function asString(value: unknown, where: string): string {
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

function asStringArray(value: unknown, where: string): string[] {
  if (value === undefined) return [];
  if (!Array.isArray(value) || !value.every((v): v is string => typeof v === "string")) {
    throw new Error(`${where}: expected a string array`);
  }
  return value;
}

function parseSpans(value: unknown, where: string): SpanInfo[] {
  if (value === undefined) return [];
  if (!Array.isArray(value)) throw new Error(`${where}: expected an array`);
  return value.map((item, idx) => {
    const tbl = asTable(item, `${where}[${idx}]`);
    return {
      start: asInt(tbl.start, `${where}[${idx}].start`),
      end: asInt(tbl.end, `${where}[${idx}].end`),
    };
  });
}

function parseTarget(board: string, value: unknown): TargetInfo {
  const where = `target.${board}`;
  const tbl = asTable(value, where);
  const release = asString(tbl.release, `${where}.release`);
  const hardwareGuardCodec =
    board === "dsp" && typeof tbl.hardware_codec === "string" ? tbl.hardware_codec : null;

  const rawPlaces = tbl.place === undefined ? [] : tbl.place;
  if (!Array.isArray(rawPlaces)) throw new Error(`${where}.place: expected an array`);
  const places: PlaceInfo[] = rawPlaces.map((item, idx) => {
    const p = asTable(item, `${where}.place[${idx}]`);
    const over = p.over === undefined ? "erased" : asString(p.over, `${where}.place[${idx}].over`);
    const size = p.size === undefined ? null : asInt(p.size, `${where}.place[${idx}].size`);
    return { over, size };
  });

  const rawPtrs = tbl.ptr === undefined ? [] : tbl.ptr;
  if (!Array.isArray(rawPtrs)) throw new Error(`${where}.ptr: expected an array`);
  const ptrs: PtrInfo[] = rawPtrs.map((item, idx) => {
    const p = asTable(item, `${where}.ptr[${idx}]`);
    const address = asInt(p.address, `${where}.ptr[${idx}].address`);
    const over = p.over === undefined ? "stock" : asString(p.over, `${where}.ptr[${idx}].over`);
    return { address, over };
  });

  const symbols: Record<string, number> = {};
  if (tbl.symbols !== undefined) {
    const symTbl = asTable(tbl.symbols, `${where}.symbols`);
    for (const [k, v] of Object.entries(symTbl)) {
      symbols[k] = asInt(v, `${where}.symbols.${k}`);
    }
  }

  return { release, hardwareGuardCodec, places, ptrs, symbols };
}

function parseMenuItems(value: unknown): MenuItemInfo[] {
  if (value === undefined) return [];
  if (!Array.isArray(value)) throw new Error("menu_items: expected an array");
  return value.map((item, idx) => {
    const where = `menu_items[${idx}]`;
    const tbl = asTable(item, where);
    const menu = asString(tbl.menu, `${where}.menu`);
    const title = asString(tbl.title, `${where}.title`);
    const kind = asString(tbl.kind, `${where}.kind`);
    const def = asInt(tbl.default, `${where}.default`);
    const readOnly = tbl.read_only === undefined ? false : Boolean(tbl.read_only);
    const unit = tbl.unit === undefined ? null : asString(tbl.unit, `${where}.unit`);
    const rawOpts = tbl.options === undefined ? [] : tbl.options;
    if (!Array.isArray(rawOpts)) throw new Error(`${where}.options: expected an array`);
    const options: MenuOptionInfo[] = rawOpts.map((opt, oi) => {
      const o = asTable(opt, `${where}.options[${oi}]`);
      return {
        value: asInt(o.value, `${where}.options[${oi}].value`),
        label: asString(o.label, `${where}.options[${oi}].label`),
      };
    });
    const min =
      kind === "bool" || kind === "enum"
        ? (tbl.min === undefined ? 0 : asInt(tbl.min, `${where}.min`))
        : asInt(tbl.min, `${where}.min`);
    const max =
      kind === "bool"
        ? (tbl.max === undefined ? 1 : asInt(tbl.max, `${where}.max`))
        : kind === "enum"
          ? (tbl.max === undefined ? options.length - 1 : asInt(tbl.max, `${where}.max`))
          : asInt(tbl.max, `${where}.max`);
    const step = tbl.step === undefined ? 1 : asInt(tbl.step, `${where}.step`);
    return {
      menu,
      cat: `EX19${menu.slice(3)}`,
      title,
      kind,
      default: def,
      min,
      max,
      step,
      unit,
      readOnly,
      options,
    };
  });
}

function readCatalogSpec(specPath: string): CatalogSpec {
  const raw = parseToml(readFileSync(specPath, "utf8"));
  const version = asString(raw.version, `${specPath}: version`);
  const requires = asStringArray(raw.requires, `${specPath}: requires`);
  const conflicts = asStringArray(raw.conflicts, `${specPath}: conflicts`);

  let testing: TestingInfo | null = null;
  if (raw.testing !== undefined) {
    const t = asTable(raw.testing, `${specPath}: testing`);
    testing = {
      status: asString(t.status, `${specPath}: testing.status`),
      testedVersion:
        t.tested_version === undefined ? null : asString(t.tested_version, `${specPath}: testing.tested_version`),
      note: t.note === undefined ? null : asString(t.note, `${specPath}: testing.note`),
    };
  }

  let lifecycle: LifecycleInfo | null = null;
  if (raw.lifecycle !== undefined) {
    const l = asTable(raw.lifecycle, `${specPath}: lifecycle`);
    lifecycle = {
      abi: asInt(l.abi, `${specPath}: lifecycle.abi`),
      slot: asInt(l.slot, `${specPath}: lifecycle.slot`),
    };
  }

  let workspace: WorkspaceInfo | null = null;
  if (raw.workspace !== undefined) {
    const w = asTable(raw.workspace, `${specPath}: workspace`);
    workspace = {
      abi: asInt(w.abi, `${specPath}: workspace.abi`),
      ownerId: asInt(w.owner_id, `${specPath}: workspace.owner_id`),
      size: asInt(w.size, `${specPath}: workspace.size`),
    };
  }

  const allocTbl = raw.allocations === undefined ? {} : asTable(raw.allocations, `${specPath}: allocations`);
  const allocations: AllocationsInfo = {
    mainRam: parseSpans(allocTbl.main_ram, `${specPath}: allocations.main_ram`),
    dspL2Ram: parseSpans(allocTbl.dsp_l2_ram, `${specPath}: allocations.dsp_l2_ram`),
    fram: parseSpans(allocTbl.fram, `${specPath}: allocations.fram`),
    mainSlots: parseSpans(allocTbl.main_slots, `${specPath}: allocations.main_slots`),
  };

  const targetsRaw = asTable(raw.target, `${specPath}: target`);
  const targets: Record<string, TargetInfo> = {};
  for (const [board, val] of Object.entries(targetsRaw)) {
    targets[board] = parseTarget(board, val);
  }

  return {
    version,
    requires,
    conflicts,
    testing,
    lifecycle,
    workspace,
    allocations,
    targets,
    menuItems: parseMenuItems(raw.menu_items),
  };
}

export function discoverPatchDirs(patchesDir: string = PATCHES_DIR): string[] {
  if (!existsSync(patchesDir)) return [];
  return readdirSync(patchesDir, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && !entry.name.startsWith("."))
    .map(entry => entry.name)
    .sort(cmpAscii);
}

function majorMinor(version: string): string | null {
  const match = MAJOR_MINOR_RE.exec(version.trim());
  return match ? match[1] : null;
}

function effectiveTesting(spec: CatalogSpec): [string, string | null] {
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

export function stackingTable(specs: ReadonlyMap<string, CatalogSpec>): string {
  const rows = [
    "| Patch | Version | Status | Board: cave bytes | RAM | FRAM | Requires | Conflicts |",
    "| --- | --- | --- | --- | ---: | ---: | --- | --- |",
  ];
  for (const [name, spec] of specs) {
    const [status] = effectiveTesting(spec);
    const boards: string[] = [];
    for (const [board, target] of Object.entries(spec.targets)) {
      const sizes = target.places.filter(p => p.over === "erased").map(p => p.size);
      const size = sizes.includes(null)
        ? "unsized"
        : String(sizes.reduce<number>((acc, s) => acc + (s ?? 0), 0));
      if (board === "dsp" && target.hardwareGuardCodec !== null) {
        boards.push(`DSP (${target.release} ${target.hardwareGuardCodec}): ${size}`);
      } else {
        boards.push(`${board.toUpperCase()}: ${size}`);
      }
    }
    const ram =
      spec.allocations.mainRam.reduce((acc, c) => acc + (c.end - c.start), 0) +
      spec.allocations.dspL2Ram.reduce((acc, c) => acc + (c.end - c.start), 0);
    const fram = spec.allocations.fram.reduce((acc, c) => acc + (c.end - c.start), 0);
    const cells = [
      `[\`${name}\`](${name}/patch.toml) · [test](${name}/bench-card.md)`,
      `\`${spec.version}\``,
      TESTING_LABELS[status] ?? status,
      boards.join(", "),
      String(ram),
      String(fram),
      spec.requires.join(", ") || "—",
      spec.conflicts.join(", ") || "—",
    ];
    rows.push("| " + cells.join(" | ") + " |");
  }
  return rows.join("\n");
}

export function busTable(specs: ReadonlyMap<string, CatalogSpec>): string {
  const rows = [
    "| Consumer | Lifecycle ABI | Slot | Workspace ABI | Owner ID | Max bytes |",
    "| --- | ---: | ---: | ---: | ---: | ---: |",
  ];
  for (const [name, spec] of specs) {
    const { lifecycle: client, workspace: lease } = spec;
    if (client) {
      const allocation = lease ? `${lease.abi} | ${lease.ownerId} | ${lease.size}` : "— | — | —";
      rows.push(`| [\`${name}\`](${name}/patch.toml) | ${client.abi} | ${client.slot} | ${allocation} |`);
    }
  }
  return rows.join("\n");
}

export function keyBusTable(specs: ReadonlyMap<string, CatalogSpec>): string {
  // Derive the tables from the provider, not a second address map.
  const provider = specs.get("key-bus");
  if (!provider) throw new Error("missing key-bus spec");
  const tables: [number, string][] = Object.entries(provider.targets.main.symbols)
    .filter(([name]) => name.startsWith("key_bus_") && name.endsWith("_table"))
    .map(([name, address]): [number, string] => [
      address,
      name.slice("key_bus_".length, -"_table".length),
    ])
    .sort((a, b) => (a[0] !== b[0] ? a[0] - b[0] : cmpAscii(a[1], b[1])));

  const ends = [...tables.slice(1).map(([base]) => base), provider.allocations.mainSlots[0].end];
  const rows = [
    "| Consumer | " + tables.map(([, name]) => `\`${name}\``).join(" | ") + " |",
    "| --- |" + " ---: |".repeat(tables.length),
  ];
  for (const [slug, spec] of specs) {
    if (!spec.requires.includes("key-bus")) continue;
    const cells = [`[\`${slug}\`](${slug}/patch.toml)`];
    for (let i = 0; i < tables.length; i++) {
      const [base] = tables[i];
      const end = ends[i];
      const slots = spec.targets.main.ptrs
        .filter(p => p.over === "erased" && base <= p.address && p.address < end)
        .map(p => Math.trunc((p.address - base) / PTR_SIZE))
        .sort((a, b) => a - b);
      cells.push(slots.map(String).join(", ") || "—");
    }
    rows.push("| " + cells.join(" | ") + " |");
  }
  return rows.join("\n");
}

export function menuBusTable(specs: ReadonlyMap<string, CatalogSpec>): string {
  const entries: [string, string, MenuItemInfo][] = [];
  for (const [slug, spec] of specs) {
    for (const item of spec.menuItems) {
      entries.push([item.menu, slug, item]);
    }
  }
  entries.sort((a, b) => cmpAscii(a[0], b[0]));
  if (entries.length === 0) {
    return "_No shipping patches register Menu 19 items yet._";
  }
  const rows = [
    "| Menu | CAT | Consumer | Title | Kind | Default | Values |",
    "| --- | --- | --- | --- | --- | --- | --- |",
  ];
  for (const [menu, slug, item] of entries) {
    let defaultStr: string;
    let valuesStr: string;
    if (item.kind === "bool") {
      defaultStr = item.default ? "ON" : "OFF";
      valuesStr = "OFF, ON";
    } else if (item.kind === "enum") {
      defaultStr = item.options[item.default].label;
      valuesStr = item.options.map(o => o.label).join(", ");
    } else {
      const suffix = item.unit ? ` ${item.unit}` : "";
      defaultStr = `${item.default}${suffix}`;
      if (item.options.length > 0) {
        valuesStr = item.options.map(o => `${o.value}=${o.label}`).join(", ");
      } else {
        const stepNote = item.step > 1 ? ` (step ${item.step})` : "";
        valuesStr = `${item.min}–${item.max}${suffix}${stepNote}`;
      }
    }
    const kindStr = item.readOnly ? `${item.kind} (ro)` : item.kind;
    rows.push(
      `| \`${menu}\` | \`${item.cat}\` | [\`${slug}\`](${slug}/patch.toml) | \`${item.title}\` | \`${kindStr}\` | \`${defaultStr}\` | ${valuesStr} |`,
    );
  }
  return rows.join("\n");
}

export function renderCatalog(text: string, patchesDir: string = PATCHES_DIR): string {
  const specs = new Map<string, CatalogSpec>();
  for (const name of discoverPatchDirs(patchesDir)) {
    specs.set(name, readCatalogSpec(join(patchesDir, name, "patch.toml")));
  }
  const start = "<!-- catalog:start -->";
  const end = "<!-- catalog:end -->";
  const startParts = text.split(start);
  if (startParts.length !== 2) throw new Error(`expected exactly one ${start} marker`);
  const [before, rest] = startParts;
  const endParts = rest.split(end);
  if (endParts.length !== 2) throw new Error(`expected exactly one ${end} marker`);
  const [, after] = endParts;
  return (
    `${before}${start}\n\n${stackingTable(specs)}\n\n` +
    `### MAIN bus consumers\n\n${busTable(specs)}\n\n` +
    `### Menu bus items\n\n` +
    `Stable Group \`19\` (\`MODS\`) entries and CAT \`EX19XX\` bindings ([spec](../docs/menu-bus.md)).\n\n` +
    `${menuBusTable(specs)}\n\n` +
    `### Key bus consumers\n\n` +
    `Zero-based indexes in each [key table](key-bus/README.md).\n\n` +
    `${keyBusTable(specs)}\n\n${end}${after}`
  );
}

if (import.meta.main) {
  writeFileSync(CATALOG_PATH, renderCatalog(readFileSync(CATALOG_PATH, "utf8")), "utf8");
}
