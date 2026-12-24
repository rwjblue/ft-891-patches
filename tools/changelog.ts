import { lstatSync, readFileSync, readdirSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { parseToml } from "./toml.ts";

export const SECTIONS = ["Added", "Changed", "Fixed"] as const;
export type Section = (typeof SECTIONS)[number];
export type Audience = "operator" | "developer";
export type View = "operator" | "developer" | "all";

export interface Fragment {
  date: string;
  audience: Audience;
  section: Section;
  summary: string;
  mods?: string[];
  links?: string[];
}

function readUtf8(path: string): string {
  const bytes = readFileSync(path);
  try {
    const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
    return text.replace(/\r\n?/g, "\n");
  } catch {
    throw new Error(`${path}: invalid UTF-8`);
  }
}

// Match Python str.strip(): ASCII whitespace and control separators, not BOM.
function strip(text: string): string {
  return text.replace(/^[\p{White_Space}\x1c-\x1f]+|[\p{White_Space}\x1c-\x1f]+$/gu, "");
}

// Match Python str.splitlines(): a single trailing line break does not add a blank line.
function splitLines(text: string): string[] {
  const result = text.split(/\r\n|[\n-\r\x1c-\x1e\x85\u2028\u2029]/);
  if (result.at(-1) === "") result.pop();
  return result;
}

function isStringArray(value: unknown): value is string[] {
  return Array.isArray(value) && value.every(item => typeof item === "string");
}

function isHttpsLink(url: string): boolean {
  return /^https:\/\/[^/<>]+\/[^<>]+$/.test(url) && !/[\p{White_Space}\x1c-\x1f]/u.test(url);
}

function validateDate(day: string): string {
  const date = basename(day);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
    throw new Error(`${day}: expected a YYYY-MM-DD directory`);
  }
  const parsed = new Date(`${date}T00:00:00Z`);
  if (date.startsWith("0000") || Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== date) {
    throw new Error(`${day}: invalid calendar date`);
  }
  return date;
}

const ALLOWED_KEYS = new Set(["audience", "section", "summary", "mods", "links"]);

function validateNote(
  note: Record<string, unknown>,
  modIds: ReadonlySet<string>,
): asserts note is Omit<Fragment, "date"> {
  const extra = Object.keys(note).filter(key => !ALLOWED_KEYS.has(key));
  if (extra.length > 0) {
    throw new Error(`unknown fields: ['${extra.sort().join("', '")}']`);
  }
  const section = note.section;
  if (typeof section !== "string" || !(SECTIONS as readonly string[]).includes(section)) {
    throw new Error(`section must be one of ('${SECTIONS.join("', '")}')`);
  }
  const summary = note.summary;
  if (typeof summary !== "string" || !strip(summary) || splitLines(summary).length !== 1) {
    throw new Error("summary must be a nonempty line");
  }
  const audience = note.audience;
  if (audience !== "operator" && audience !== "developer") {
    throw new Error('audience must be "operator" or "developer"');
  }
  const mods = note.mods !== undefined ? note.mods : (audience === "developer" ? [] : undefined);
  if (!isStringArray(mods)) {
    throw new Error('mods must be an array of IDs, ["*"] or []');
  }
  if (new Set(mods).size !== mods.length || (mods.includes("*") && mods.length !== 1)) {
    throw new Error('mods must be distinct and "*" must stand alone');
  }
  const unknown = mods.filter(id => id !== "*" && !modIds.has(id));
  if (unknown.length > 0) {
    throw new Error(`unknown mod IDs: ['${unknown.sort().join("', '")}']`);
  }
  const links = note.links !== undefined ? note.links : [];
  if (!isStringArray(links) || !links.every(isHttpsLink)) {
    throw new Error("links must be an array of HTTPS links");
  }
}

function readNote(path: string, modIds: ReadonlySet<string>): Omit<Fragment, "date"> {
  const stat = lstatSync(path);
  if (!stat.isFile() || stat.isSymbolicLink() || !/^[a-z0-9]+(?:-[a-z0-9]+)*\.toml$/.test(basename(path))) {
    throw new Error("expected a lowercase descriptive-slug.toml file");
  }
  const note = parseToml(readUtf8(path));
  validateNote(note, modIds);
  return note;
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

export function readFragments(root: string, modIds: ReadonlySet<string>): Fragment[] {
  const directory = join(root, "changelog");
  const stat = lstatSync(directory, { throwIfNoEntry: false });
  if (!stat || stat.isSymbolicLink() || !stat.isDirectory()) {
    throw new Error(`${directory}: expected a real directory`);
  }
  const notes: Fragment[] = [];
  const days = readdirSync(directory).sort(cmpAscii).reverse();
  for (const name of days) {
    const day = join(directory, name);
    const dayStat = lstatSync(day);
    if (dayStat.isSymbolicLink() || !dayStat.isDirectory() || !/^\d{4}-\d{2}-\d{2}$/.test(name)) {
      throw new Error(`${day}: expected a YYYY-MM-DD directory`);
    }
    validateDate(day);
    for (const filename of readdirSync(day).sort(cmpAscii)) {
      const filePath = join(day, filename);
      try {
        notes.push({ date: name, ...readNote(filePath, modIds) });
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        const prefix = `${filePath}: `;
        throw new Error(message.startsWith(prefix) ? message : `${prefix}${message}`);
      }
    }
  }
  return notes;
}

function reference(url: string): string {
  const match = /^https:\/\/github\.com\/[^/]+\/([^/]+)\/(?:issues|pull)\/(\d+)$/.exec(url);
  if (!match) return `<${url}>`;
  const repo = match[1] === "ft-891-patches" ? "" : match[1];
  return `[${repo}#${match[2]}](${url})`;
}

export function render(notes: readonly Fragment[], view: View = "operator"): string {
  const title = view === "developer" ? "Development changelog" : "Changelog";
  const blocks = [
    `# ${title}`,
    "Generated from [dated notes](changelog/). [How to contribute](CONTRIBUTING.md#changelog).",
  ];
  const visible = notes.filter(note => view === "all" || note.audience === view);
  for (const date of new Set(visible.map(note => note.date))) {
    blocks.push(`## ${date}`);
    for (const section of SECTIONS) {
      const group = visible.filter(note => note.date === date && note.section === section);
      if (group.length === 0) continue;
      const bullets = group.map(note => {
        const label = view === "all" ? `**${note.audience}:** ` : "";
        const links = (note.links ?? []).map(url => ` ${reference(url)}`).join("");
        return `- ${label}${note.summary}${links}`;
      });
      blocks.push(`### ${section}`, bullets.join("\n"));
    }
  }
  return blocks.join("\n\n") + "\n";
}

export { dirname };
