import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { readFragments, render, type View } from "./changelog.ts";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function loadUpstreamPatchIds(root: string): string[] {
  const pinPath = join(root, "data", "891flash.toml");
  const raw = parseToml(readFileSync(pinPath, "utf8"));
  const patches = raw.patches;
  if (!patches || typeof patches !== "object" || Array.isArray(patches)) {
    throw new Error(`${pinPath}: [patches] must be a non-empty table`);
  }
  const keys = Object.keys(patches);
  if (keys.length === 0) {
    throw new Error(`${pinPath}: [patches] must be a non-empty table`);
  }
  return keys;
}

function readAliases(specPath: string, slug: string): string[] {
  const raw = parseToml(readFileSync(specPath, "utf8"));
  const aliases = raw.aliases;
  if (aliases === undefined) return [];
  if (!Array.isArray(aliases) || !aliases.every((item): item is string => typeof item === "string")) {
    throw new Error(`${specPath}: spec.aliases must be an array of patch IDs`);
  }
  if (aliases.includes(slug)) {
    throw new Error(`${specPath}: spec.aliases cannot alias itself`);
  }
  return aliases;
}

export function modIds(root: string = ROOT): Set<string> {
  const patchesDir = join(root, "patches");
  const slugs = readdirSync(patchesDir, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && !entry.name.startsWith("."))
    .map(entry => entry.name)
    .filter(name => existsSync(join(patchesDir, name, "patch.toml")))
    .sort(cmpAscii);

  const ids = new Set<string>([...slugs, ...loadUpstreamPatchIds(root)]);
  // Historical notes retain the ID in use at publication time.
  for (const slug of slugs) {
    const specPath = join(patchesDir, slug, "patch.toml");
    for (const alias of readAliases(specPath, slug)) {
      if (ids.has(alias)) {
        throw new Error(`${specPath}: duplicate mod ID or alias ${JSON.stringify(alias)}`);
      }
      ids.add(alias);
    }
  }
  // These ship automatically, not as operator-selectable build-code bits.
  ids.delete("build-version");
  ids.delete("panel-relay");
  return ids;
}

export function main(argv: string[] = process.argv.slice(2)): number {
  const { values, positionals } = parseArgs({
    args: argv,
    options: {
      developer: { type: "boolean", default: false },
      all: { type: "boolean", default: false },
      write: { type: "boolean", default: false },
      help: { type: "boolean", short: "h", default: false },
    },
    strict: true,
    allowPositionals: false,
  });

  if (values.help) {
    console.log("Usage: node tools/patch-changelog.ts [--developer | --all | --write]");
    return 0;
  }

  const chosen = Number(values.developer) + Number(values.all) + Number(values.write);
  if (chosen > 1 || positionals.length > 0) {
    throw new Error("Options --developer, --all, and --write are mutually exclusive.");
  }

  const notes = readFragments(ROOT, modIds(ROOT));
  if (values.write) {
    writeFileSync(join(ROOT, "CHANGELOG.md"), render(notes), "utf8");
    writeFileSync(join(ROOT, "CHANGELOG.development.md"), render(notes, "developer"), "utf8");
  } else {
    const view: View = values.developer ? "developer" : values.all ? "all" : "operator";
    process.stdout.write(render(notes, view));
  }
  return 0;
}

if (import.meta.main) {
  try {
    process.exitCode = main();
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
