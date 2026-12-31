import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { parseArgs } from "node:util";
import {
  menuItemCat,
  parseMenuItem,
  parseStockMenuItem,
  validateMenuItems,
  validateStockMenuItems,
  type MenuItem,
  type StockMenuItem,
} from "./patchbuild.ts";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const PATCHES_DIR = join(ROOT, "patches");
export const CATALOG_PATH = join(PATCHES_DIR, "README.md");

export const MENU_SETTINGS_START = "<!-- menu-settings:start -->";
export const MENU_SETTINGS_END = "<!-- menu-settings:end -->";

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

export interface CatalogSpec {
  version: string;
  requires: string[];
  conflicts: string[];
  testing: TestingInfo | null;
  lifecycle: LifecycleInfo | null;
  workspace: WorkspaceInfo | null;
  allocations: AllocationsInfo;
  targets: Record<string, TargetInfo>;
  menuItems: readonly MenuItem[];
  stockMenuItems: readonly StockMenuItem[];
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function escapeCell(text: string): string {
  return text.replaceAll("|", "\\|");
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

function parseCatalogMenuItems(value: unknown, specPath: string): MenuItem[] {
  if (value === undefined) return [];
  if (!Array.isArray(value)) throw new Error(`${specPath}: menu_items: expected an array`);
  const items = value.map((item, idx) => parseMenuItem(item, `${specPath}: menu_items[${idx}]`));
  validateMenuItems(items);
  return items;
}

function parseCatalogStockMenuItems(value: unknown, specPath: string): StockMenuItem[] {
  if (value === undefined) return [];
  if (!Array.isArray(value)) throw new Error(`${specPath}: stock_menu_items: expected an array`);
  const items = value.map((item, idx) =>
    parseStockMenuItem(item, `${specPath}: stock_menu_items[${idx}]`),
  );
  validateStockMenuItems(items);
  return items;
}

export function readCatalogSpec(specPath: string): CatalogSpec {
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
        t.tested_version === undefined
          ? null
          : asString(t.tested_version, `${specPath}: testing.tested_version`),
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

  const allocTbl =
    raw.allocations === undefined ? {} : asTable(raw.allocations, `${specPath}: allocations`);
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
    menuItems: parseCatalogMenuItems(raw.menu_items, specPath),
    stockMenuItems: parseCatalogStockMenuItems(raw.stock_menu_items, specPath),
  };
}

export function discoverPatchDirs(patchesDir: string = PATCHES_DIR): string[] {
  if (!existsSync(patchesDir)) return [];
  return readdirSync(patchesDir, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && !entry.name.startsWith("."))
    .map(entry => entry.name)
    .sort(cmpAscii);
}

function loadSpecs(patchesDir: string = PATCHES_DIR): Map<string, CatalogSpec> {
  const specs = new Map<string, CatalogSpec>();
  for (const name of discoverPatchDirs(patchesDir)) {
    specs.set(name, readCatalogSpec(join(patchesDir, name, "patch.toml")));
  }
  return specs;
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

  const ends = tables.map(([base], i) => {
    const slotRange = provider.allocations.mainSlots.find(r => r.start <= base && base < r.end);
    const rangeEnd = slotRange ? slotRange.end : provider.allocations.mainSlots[0].end;
    const nextBase = i + 1 < tables.length ? tables[i + 1][0] : rangeEnd;
    return Math.min(nextBase, rangeEnd);
  });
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
  const entries: [string, string, MenuItem][] = [];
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
      valuesStr = item.options.map(o => escapeCell(o.label)).join(", ");
    } else {
      const suffix = item.unit ? ` ${item.unit}` : "";
      defaultStr = `${item.default}${suffix}`;
      if (item.options.length > 0) {
        valuesStr = item.options.map(o => `${o.value}=${escapeCell(o.label)}`).join(", ");
      } else {
        const stepNote = item.step > 1 ? ` (step ${item.step})` : "";
        valuesStr = `${item.min}–${item.max}${suffix}${stepNote}`;
      }
    }
    const kindStr = item.readOnly ? `${item.kind} (ro)` : item.kind;
    rows.push(
      `| \`${menu}\` | \`${menuItemCat(item)}\` | [\`${slug}\`](${slug}/patch.toml) | \`${escapeCell(item.title)}\` | \`${kindStr}\` | \`${escapeCell(defaultStr)}\` | ${valuesStr} |`,
    );
  }
  return rows.join("\n");
}

export function stockMenuTable(specs: ReadonlyMap<string, CatalogSpec>): string {
  const entries: [string, string, StockMenuItem][] = [];
  for (const [slug, spec] of specs) {
    for (const item of spec.stockMenuItems) {
      entries.push([item.menu, slug, item]);
    }
  }
  entries.sort((a, b) => cmpAscii(a[0], b[0]) || cmpAscii(a[1], b[1]));
  if (entries.length === 0) {
    return "_No shipping patches modify stock menu items._";
  }
  const rows = [
    "| Menu | CAT | Patch | Title | Default | Values / Change |",
    "| --- | --- | --- | --- | --- | --- |",
  ];
  for (const [menu, slug, item] of entries) {
    const catStr = item.cat !== null ? `\`${escapeCell(item.cat)}\`` : "—";
    const defaultStr = item.default !== null ? `\`${escapeCell(item.default)}\`` : "—";
    let valuesStr: string;
    if (item.kind === "enum") {
      valuesStr = item.options.map(o => escapeCell(o.label)).join(", ");
    } else if (item.kind === "bool") {
      valuesStr =
        item.options.length > 0
          ? item.options.map(o => escapeCell(o.label)).join(", ")
          : "OFF, ON";
    } else if (item.kind === "int") {
      if (item.range !== null) {
        valuesStr = `\`${escapeCell(item.range)}\` — ${escapeCell(item.summary)}`;
      } else {
        valuesStr = item.options
          .map(o =>
            o.value !== null
              ? `${escapeCell(String(o.value))}=${escapeCell(o.label)}`
              : escapeCell(o.label),
          )
          .join(", ");
      }
    } else {
      valuesStr = escapeCell(item.summary);
    }
    rows.push(
      `| \`${menu}\` | ${catStr} | [\`${slug}\`](${slug}/patch.toml) | \`${escapeCell(item.title)}\` | ${defaultStr} | ${valuesStr} |`,
    );
  }
  return rows.join("\n");
}

function renderMenuBusItemBlock(item: MenuItem): string {
  const lines: string[] = [
    `### Menu \`${item.menu}\` — \`${item.title}\` (CAT \`${menuItemCat(item)}\`)`,
    "",
    item.summary,
    "",
  ];
  const metaParts: string[] = [`**Kind:** \`${item.kind}\``];
  if (item.kind === "bool") {
    const defLabel = item.default ? "ON" : "OFF";
    metaParts.push(`**Default:** \`${defLabel}\` (\`${item.default}\`)`);
  } else if (item.kind === "enum") {
    const defLabel = item.options[item.default].label;
    metaParts.push(`**Default:** \`${defLabel}\` (\`${item.default}\`)`);
  } else {
    const suffix = item.unit ? ` ${item.unit}` : "";
    const stepNote = item.step > 1 ? ` (step ${item.step})` : "";
    metaParts.push(`**Range:** \`${item.min}–${item.max}${suffix}${stepNote}\``);
    metaParts.push(`**Default:** \`${item.default}${suffix}\``);
  }
  if (item.readOnly) {
    metaParts.push("**Read-only**");
  }
  lines.push(`- ${metaParts.join(" · ")}`);

  const opts =
    item.kind === "bool" && item.options.length === 0
      ? [
          { value: 0, label: "OFF", description: "" },
          { value: 1, label: "ON", description: "" },
        ]
      : item.options;

  if (opts.length > 0) {
    lines.push("", "| Value | Label | Description |", "| :---: | --- | --- |");
    for (const opt of opts) {
      const desc = opt.description ? escapeCell(opt.description) : "—";
      lines.push(`| \`${opt.value}\` | \`${escapeCell(opt.label)}\` | ${desc} |`);
    }
  }
  return lines.join("\n");
}

function renderStockMenuItemBlock(item: StockMenuItem): string {
  const catSuffix = item.cat !== null ? ` (CAT \`${item.cat}\`)` : "";
  const lines: string[] = [
    `### Stock Menu \`${item.menu}\` — \`${item.title}\`${catSuffix}`,
    "",
    item.summary,
    "",
  ];
  const metaParts: string[] = [`**Kind:** \`${item.kind}\``];
  if (item.range !== null) {
    metaParts.push(`**Range:** \`${item.range}\``);
  }
  if (item.default !== null) {
    metaParts.push(`**Default:** \`${item.default}\``);
  }
  lines.push(`- ${metaParts.join(" · ")}`);

  if (item.options.length > 0) {
    const hasValues = item.options.some(o => o.value !== null);
    if (hasValues) {
      lines.push("", "| Value | Label | Description |", "| :---: | --- | --- |");
      for (const opt of item.options) {
        const valCell = opt.value !== null ? `\`${escapeCell(String(opt.value))}\`` : "—";
        const desc = opt.description ? escapeCell(opt.description) : "—";
        lines.push(`| ${valCell} | \`${escapeCell(opt.label)}\` | ${desc} |`);
      }
    } else {
      lines.push("", "| Label | Description |", "| --- | --- |");
      for (const opt of item.options) {
        const desc = opt.description ? escapeCell(opt.description) : "—";
        lines.push(`| \`${escapeCell(opt.label)}\` | ${desc} |`);
      }
    }
  }
  return lines.join("\n");
}

export function renderPatchMenuSettings(
  spec: Pick<CatalogSpec, "menuItems" | "stockMenuItems">,
): string {
  const sections: string[] = [];
  const menuItems = [...spec.menuItems].sort((a, b) => cmpAscii(a.menu, b.menu));
  for (const item of menuItems) {
    sections.push(renderMenuBusItemBlock(item));
  }
  const stockItems = [...spec.stockMenuItems].sort((a, b) => cmpAscii(a.menu, b.menu));
  for (const item of stockItems) {
    sections.push(renderStockMenuItemBlock(item));
  }
  if (sections.length === 0) {
    return "";
  }
  return `## Menu Settings\n\n${sections.join("\n\n")}`;
}

export function renderPatchReadme(
  text: string,
  spec: Pick<CatalogSpec, "menuItems" | "stockMenuItems">,
  slug: string,
): string {
  const hasMenus = spec.menuItems.length > 0 || spec.stockMenuItems.length > 0;
  const startParts = text.split(MENU_SETTINGS_START);
  const endParts = text.split(MENU_SETTINGS_END);

  if (!hasMenus) {
    if (startParts.length > 1 || endParts.length > 1) {
      throw new Error(
        `patches/${slug}/README.md: unexpected menu-settings marker (patch declares no menu_items or stock_menu_items)`,
      );
    }
    return text;
  }

  if (startParts.length !== 2) {
    throw new Error(
      `patches/${slug}/README.md: expected exactly one ${MENU_SETTINGS_START} marker`,
    );
  }
  const [before, rest] = startParts;
  const restEndParts = rest.split(MENU_SETTINGS_END);
  if (restEndParts.length !== 2) {
    throw new Error(
      `patches/${slug}/README.md: expected exactly one ${MENU_SETTINGS_END} marker after ${MENU_SETTINGS_START}`,
    );
  }
  const [, after] = restEndParts;
  return `${before}${MENU_SETTINGS_START}\n\n${renderPatchMenuSettings(spec)}\n\n${MENU_SETTINGS_END}${after}`;
}

export function renderCatalog(text: string, patchesDir: string = PATCHES_DIR): string {
  const specs = loadSpecs(patchesDir);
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
    `### Modified stock menu items\n\n` +
    `Stock FT-891 menus (\`01-01\`–\`18-03\`) whose options, ranges, or readouts are extended by a patch.\n\n` +
    `${stockMenuTable(specs)}\n\n` +
    `### Key bus consumers\n\n` +
    `Zero-based indexes in each [key table](key-bus/README.md).\n\n` +
    `${keyBusTable(specs)}\n\n${end}${after}`
  );
}

export interface SyncResult {
  readonly stale: readonly string[];
  readonly patchCount: number;
  readonly menuPatchCount: number;
}

export function syncAllDocs(options?: {
  readonly patchesDir?: string;
  readonly catalogPath?: string;
  readonly check?: boolean;
}): SyncResult {
  const patchesDir = options?.patchesDir ?? PATCHES_DIR;
  const catalogPath = options?.catalogPath ?? join(patchesDir, "README.md");
  const check = options?.check ?? false;
  const specs = loadSpecs(patchesDir);
  const stale: string[] = [];

  const currentCatalog = readFileSync(catalogPath, "utf8");
  const expectedCatalog = renderCatalog(currentCatalog, patchesDir);
  if (currentCatalog !== expectedCatalog) {
    stale.push(catalogPath);
    if (!check) {
      writeFileSync(catalogPath, expectedCatalog, "utf8");
    }
  }

  let menuPatchCount = 0;
  for (const [slug, spec] of specs) {
    if (spec.menuItems.length > 0 || spec.stockMenuItems.length > 0) {
      menuPatchCount++;
    }
    const readmePath = join(patchesDir, slug, "README.md");
    if (!existsSync(readmePath)) continue;
    const currentReadme = readFileSync(readmePath, "utf8");
    const expectedReadme = renderPatchReadme(currentReadme, spec, slug);
    if (currentReadme !== expectedReadme) {
      stale.push(readmePath);
      if (!check) {
        writeFileSync(readmePath, expectedReadme, "utf8");
      }
    }
  }

  return { stale, patchCount: specs.size, menuPatchCount };
}

function displayRel(filePath: string): string {
  return relative(ROOT, filePath).split("\\").join("/");
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let parsed;
  try {
    parsed = parseArgs({
      args: [...argv],
      options: {
        check: { type: "boolean", default: false },
        help: { type: "boolean", short: "h", default: false },
      },
      strict: true,
      allowPositionals: false,
    });
  } catch (err) {
    process.stderr.write(`gen-catalog: ${err instanceof Error ? err.message : String(err)}\n`);
    return 2;
  }

  if (parsed.values.help) {
    process.stdout.write("Usage: node tools/gen-catalog.ts [--check]\n");
    return 0;
  }

  let result: SyncResult;
  try {
    result = syncAllDocs({ check: parsed.values.check });
  } catch (err) {
    process.stderr.write(`gen-catalog: ${err instanceof Error ? err.message : String(err)}\n`);
    return 1;
  }

  if (parsed.values.check) {
    if (result.stale.length > 0) {
      const files = result.stale.map(displayRel).join(", ");
      process.stderr.write(
        `gen-catalog: generated catalog/menu docs out of date (run \`mise exec -- node tools/gen-catalog.ts\`): ${files}\n`,
      );
      return 1;
    }
    process.stdout.write(
      `Catalog & menu docs check passed (${result.patchCount} patches, ${result.menuPatchCount} menu-declaring READMEs in sync)\n`,
    );
    return 0;
  }

  if (result.stale.length === 0) {
    process.stdout.write("Catalog & menu docs already up to date.\n");
  } else {
    for (const file of result.stale) {
      process.stdout.write(`wrote ${displayRel(file)}\n`);
    }
  }
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
