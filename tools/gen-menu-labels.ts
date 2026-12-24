import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { parseArgs } from "node:util";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const INCLUDE_DIR = join(ROOT, "include");
export const MENU_FAV_DIR = join(ROOT, "patches", "menu-favorites");
export const SPEC_PATH = join(MENU_FAV_DIR, "shift-labels.toml");

export const EXPECTED_MENU_COUNT = 159;
export const EXPECTED_FLIST_COUNT = 44;
export const EXPECTED_GROUP_COUNTS: ReadonlyMap<string, number> = new Map<string, number>([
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

export interface FlistEntry {
  id: number;
  label: string;
  description: string;
}

export interface MenuEntry {
  id: string;
  abbr: string;
  description: string;
}

export interface ParsedShiftLabels {
  groupNames: Record<string, string>;
  flist: FlistEntry[];
  menus: MenuEntry[];
  reserved: string[];
}

function asRecord(value: unknown, where: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`invalid ${where}: ${JSON.stringify(value)}`);
  }
  return value as Record<string, unknown>;
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function formatPyRepr(value: unknown): string {
  return typeof value === "string" ? `'${value}'` : JSON.stringify(value);
}

export function loadAndValidate(specPath: string = SPEC_PATH): ParsedShiftLabels {
  const data = parseToml(readFileSync(specPath, "utf8"));
  const groups = Array.isArray(data.group) ? data.group : [];
  const flistRaw = Array.isArray(data.flist) ? data.flist : [];
  const menusRaw = Array.isArray(data.menu) ? data.menu : [];
  const reservedRaw = Array.isArray(data.reserved) ? data.reserved : [];

  const groupNames: Record<string, string> = {};
  for (const item of groups) {
    const entry = asRecord(item, "group entry");
    const code = entry.code;
    const name = entry.name;
    if (typeof code !== "string" || typeof name !== "string" || !name.trim()) {
      throw new Error(`invalid group entry: ${JSON.stringify(entry)}`);
    }
    if (Object.hasOwn(groupNames, code)) {
      throw new Error(`duplicate group code ${formatPyRepr(code)}`);
    }
    groupNames[code] = name;
  }
  const actualGroupKeys = Object.keys(groupNames);
  if (
    actualGroupKeys.length !== EXPECTED_GROUP_COUNTS.size ||
    ![...EXPECTED_GROUP_COUNTS.keys()].every(code => Object.hasOwn(groupNames, code))
  ) {
    throw new Error("group codes must match stock FT-891 groups 01..18");
  }

  if (flistRaw.length !== EXPECTED_FLIST_COUNT) {
    throw new Error(`expected ${EXPECTED_FLIST_COUNT} [[flist]] entries, got ${flistRaw.length}`);
  }
  const flistLabels = new Set<string>();
  const flist: FlistEntry[] = [];
  for (let expectedId = 0; expectedId < flistRaw.length; expectedId++) {
    const entry = asRecord(flistRaw[expectedId], `flist[${expectedId}]`);
    const fid = entry.id;
    const label = entry.label;
    const description = entry.description;
    if (fid !== expectedId) {
      throw new Error(`flist[${expectedId}]: expected id ${expectedId}, got ${formatPyRepr(fid)}`);
    }
    if (typeof label !== "string" || !label.trim()) {
      throw new Error(`flist[${expectedId}]: empty label`);
    }
    if (typeof description !== "string" || !description.trim()) {
      throw new Error(`flist[${expectedId}]: empty description`);
    }
    if (flistLabels.has(label)) {
      throw new Error(`duplicate flist label ${formatPyRepr(label)}`);
    }
    flistLabels.add(label);
    flist.push({ id: fid, label, description });
  }

  const reservedSet = new Set<string>();
  for (const label of reservedRaw) {
    if (typeof label !== "string" || !label.trim()) {
      throw new Error(`invalid reserved label ${formatPyRepr(label)}`);
    }
    reservedSet.add(label);
  }

  if (menusRaw.length !== EXPECTED_MENU_COUNT) {
    throw new Error(`expected ${EXPECTED_MENU_COUNT} [[menu]] entries, got ${menusRaw.length}`);
  }

  const expectedIds: string[] = [];
  for (const [code, count] of EXPECTED_GROUP_COUNTS) {
    for (let idx = 1; idx <= count; idx++) {
      expectedIds.push(`${code}-${String(idx).padStart(2, "0")}`);
    }
  }

  const seenAbbrs = new Map<string, string>();
  const disallowed = new Set<string>([...flistLabels, ...reservedSet]);
  const menus: MenuEntry[] = [];

  for (let i = 0; i < menusRaw.length; i++) {
    const entry = asRecord(menusRaw[i], `menu[${i}]`);
    const expectedId = expectedIds[i];
    const mid = entry.id;
    const abbr = entry.abbr;
    const description = entry.description;
    if (mid !== expectedId) {
      throw new Error(`menu[${i}]: expected id ${formatPyRepr(expectedId)}, got ${formatPyRepr(mid)}`);
    }
    if (
      typeof abbr !== "string" ||
      abbr.length !== 3 ||
      [...abbr].some(ch => {
        const code = ch.charCodeAt(0);
        return code < 0x20 || code > 0x7e || ch === '"' || ch === "\\";
      })
    ) {
      throw new Error(`menu ${mid}: abbr must be 3 safe printable ASCII chars, got ${formatPyRepr(abbr)}`);
    }
    if (typeof description !== "string" || !description.trim()) {
      throw new Error(`menu ${mid}: empty description`);
    }
    const prior = seenAbbrs.get(abbr);
    if (prior !== undefined) {
      throw new Error(`duplicate menu abbr ${formatPyRepr(abbr)}: used by both ${prior} and ${mid}`);
    }
    if (disallowed.has(abbr)) {
      throw new Error(`menu ${mid}: abbr ${formatPyRepr(abbr)} collides with F-LIST or reserved label`);
    }
    seenAbbrs.set(abbr, mid);
    menus.push({ id: mid, abbr, description });
  }

  return {
    groupNames,
    flist,
    menus,
    reserved: [...reservedSet].sort(cmpAscii),
  };
}

function menusByGroup(menus: readonly MenuEntry[]): Map<string, MenuEntry[]> {
  const grouped = new Map<string, MenuEntry[]>();
  for (const entry of menus) {
    const code = entry.id.split("-", 1)[0];
    let list = grouped.get(code);
    if (!list) {
      list = [];
      grouped.set(code, list);
    }
    list.push(entry);
  }
  return grouped;
}

export function renderAsm(parsed: ParsedShiftLabels): string {
  const grouped = menusByGroup(parsed.menus);
  const lines = [
    "; AUTO-GENERATED from patches/menu-favorites/shift-labels.toml.",
    "; Do not edit by hand — run `mise run gen-menu-labels`.",
    ";",
    "; 159 x 3-char original Shift-preview mnemonics for FT-891 menus 01-01..18-03",
    "; (477 bytes + 1 pad byte = 478 bytes even-aligned in .rodata), plus a shared",
    "; 6-byte soft-key label formatter macro.",
    "",
    "; Write [hdr, c0, c1, c2, ' ', ' '] to @er2 for menu index r0l (0..158).",
    "; Clobbers: er0, r1h. Preserves: r1l, er2..er6, sp.",
    ".macro MENU_ABBR_WRITE_SOFTKEY hdr",
    "\tmov.b\t#3, r0h",
    "\tmulxu.b\tr0h, r0",
    "\textu.l\ter0",
    "\tadd.l\t#fav_menu_abbr_table, er0",
    "\tmov.b\t#\\hdr, r1h",
    "\tmov.b\tr1h, @er2",
    "\tmov.b\t@er0+, r1h",
    "\tmov.b\tr1h, @(1:16, er2)",
    "\tmov.b\t@er0+, r1h",
    "\tmov.b\tr1h, @(2:16, er2)",
    "\tmov.b\t@er0, r1h",
    "\tmov.b\tr1h, @(3:16, er2)",
    "\tmov.w\t#0x2020, r0",
    "\tmov.w\tr0, @(4:16, er2)",
    ".endm",
    "",
    "\t.section .rodata",
    "\t.align 2",
    "",
    "\t.global fav_menu_abbr_table",
    "fav_menu_abbr_table:",
  ];
  for (const code of EXPECTED_GROUP_COUNTS.keys()) {
    const items = grouped.get(code)!;
    const first = items[0].id;
    const last = items.at(-1)!.id;
    const span = first === last ? first : `${first}..${last}`;
    lines.push(`\t; ${span} (${items.length})`);
    for (let start = 0; start < items.length; start += 10) {
      const chunk = items.slice(start, start + 10).map(item => item.abbr).join("");
      lines.push(`\t.ascii "${chunk}"`);
    }
  }
  lines.push("\t.byte 0x00\t\t\t; pad to even length (478 B)");
  lines.push("\t.text");
  return lines.join("\n") + "\n";
}

export function renderCHeader(parsed: ParsedShiftLabels): string {
  const grouped = menusByGroup(parsed.menus);
  const lines = [
    "/*",
    " * AUTO-GENERATED from patches/menu-favorites/shift-labels.toml.",
    " * Do not edit by hand — run `mise run gen-menu-labels`.",
    " */",
    "",
    "#ifndef FT891_MENU_ABBR_TABLE_H",
    "#define FT891_MENU_ABBR_TABLE_H",
    "",
    `static const char FAV_MENU_ABBR_TABLE[${EXPECTED_MENU_COUNT} * 3 + 1] =`,
  ];
  const chunks: string[] = [];
  for (const code of EXPECTED_GROUP_COUNTS.keys()) {
    const items = grouped.get(code)!;
    for (let start = 0; start < items.length; start += 10) {
      chunks.push(items.slice(start, start + 10).map(item => item.abbr).join(""));
    }
  }
  for (let i = 0; i < chunks.length; i++) {
    const suffix = i === chunks.length - 1 ? ";" : "";
    lines.push(`    "${chunks[i]}"${suffix}`);
  }
  lines.push("", "#endif /* FT891_MENU_ABBR_TABLE_H */");
  return lines.join("\n") + "\n";
}

export function renderMarkdown(parsed: ParsedShiftLabels): string {
  const grouped = menusByGroup(parsed.menus);
  const { groupNames } = parsed;
  const lines = [
    "<!-- AUTO-GENERATED from patches/menu-favorites/shift-labels.toml. -->",
    "<!-- Do not edit by hand — run `mise run gen-menu-labels`. -->",
    "",
    "# Shift-Preview Labels (Menu Abbreviations & `F-LIST` Reference)",
    "",
    "When you hold **`[F]`** for ~250 ms on the normal operating screen, `key-bus` activates the live Shift-layer preview and `menu-favorites` displays an inverted **3-character** label inside each of the three bottom soft-key boxes (`[A]`, `[B]`, `[C]`).",
    "",
    "- **Numbered Menu favorites (`01-01`–`18-03`):** rendered from the 159-entry mnemonic table below (`include/menu_abbr_table.inc`, 478 B in `.rodata`, generated from [`shift-labels.toml`](shift-labels.toml)). Every menu code is globally unique and guaranteed not to collide with any `F-LIST` label or reserved soft-key label (`"
      + parsed.reserved.join("`, `")
      + "`).",
    "- **`F-LIST` favorites (`0`–`42`):** rendered directly from stock MAIN `function_labels` (`0x005b38`) with the box inverted — never copied into our table. Listed below for one-stop reference.",
    "",
    "## Numbered Menu Abbreviations (`01-01`–`18-03`)",
  ];
  for (const code of EXPECTED_GROUP_COUNTS.keys()) {
    lines.push(
      "",
      `### ${code} — ${groupNames[code]}`,
      "",
      "| Menu | Label | Meaning |",
      "| --- | :---: | --- |",
    );
    for (const item of grouped.get(code)!) {
      lines.push(`| \`${item.id}\` | \`${item.abbr}\` | ${item.description} |`);
    }
  }

  lines.push(
    "",
    "## Stock `F-LIST` Labels (`0`–`43`)",
    "",
    "These native stock labels appear inverted when bound as an `F-LIST` favorite (or in slot 43 as the stock `[CLAR]` box label before `softkey-pages` replaces it with `PG1`/`PG2`):",
    "",
    "| ID | Label | Meaning |",
    "| ---: | :---: | --- |",
  );
  for (const item of parsed.flist) {
    lines.push(`| \`${item.id}\` | \`${item.label}\` | ${item.description} |`);
  }

  return lines.join("\n") + "\n";
}

export function outputsFor(parsed: ParsedShiftLabels, outDir: string = MENU_FAV_DIR): Map<string, string> {
  const resolvedOut = resolve(outDir);
  const includeDir = resolvedOut === resolve(MENU_FAV_DIR) ? INCLUDE_DIR : resolvedOut;
  return new Map<string, string>([
    [join(includeDir, "menu_abbr_table.inc"), renderAsm(parsed)],
    [join(includeDir, "menu_abbr_table.h"), renderCHeader(parsed)],
    [join(resolvedOut, "menu-abbreviations.md"), renderMarkdown(parsed)],
  ]);
}

function displayRel(filePath: string): string {
  return relative(ROOT, filePath).split("\\").join("/");
}

export function main(argv: string[] = process.argv.slice(2)): number {
  const { values } = parseArgs({
    args: argv,
    options: {
      check: { type: "boolean", default: false },
      spec: { type: "string", default: SPEC_PATH },
      help: { type: "boolean", short: "h", default: false },
    },
    strict: true,
    allowPositionals: false,
  });

  if (values.help) {
    console.log("Usage: node tools/gen-menu-labels.ts [--check] [--spec <path>]");
    return 0;
  }

  let parsed: ParsedShiftLabels;
  try {
    parsed = loadAndValidate(values.spec);
  } catch (error) {
    console.error(`gen-menu-labels: ${error instanceof Error ? error.message : String(error)}`);
    return 1;
  }

  const expected = outputsFor(parsed, dirname(values.spec));
  if (values.check) {
    const stale: string[] = [];
    for (const [filePath, content] of expected) {
      if (!existsSync(filePath) || readFileSync(filePath, "utf8") !== content) {
        stale.push(displayRel(filePath));
      }
    }
    if (stale.length > 0) {
      console.error(
        `gen-menu-labels: generated files out of date (run \`mise run gen-menu-labels\`): ${stale.join(", ")}`,
      );
      return 1;
    }
    console.log(
      `Shift-label check passed (${parsed.menus.length} unique menu codes, ` +
        `${parsed.flist.length} F-LIST labels, 0 collisions, ${expected.size} generated files in sync)`,
    );
    return 0;
  }

  for (const [filePath, content] of expected) {
    mkdirSync(dirname(filePath), { recursive: true });
    writeFileSync(filePath, content, "utf8");
    console.log(`wrote ${displayRel(filePath)}`);
  }
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
