import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, type TestContext } from "node:test";
import { readFragments, render } from "../tools/changelog.ts";
import { modIds } from "../tools/patch-changelog.ts";

const MODS = new Set(["softkey-pages", "menu-favorites"]);
const EXAMPLE = `audience = "operator"
section = "Changed"
summary = "The screen now shows which soft-key page is active."
mods = ["softkey-pages"]
`;

function makeTempDir(t: TestContext): string {
  const root = mkdtempSync(join(tmpdir(), "ft891-changelog-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

function writeFixture(root: string): void {
  const archive = join(root, "CHANGELOG.md");
  const day = join(root, "changelog/2026-12-12");
  mkdirSync(day, { recursive: true });
  writeFileSync(archive, "## 2026-12-12\n- Flasher duplicate.\n");
  writeFileSync(join(day, "page.toml"), EXAMPLE + 'links = ["https://example.org/pull/1"]\n');
  writeFileSync(
    join(day, "developer.toml"),
    EXAMPLE.replace("operator", "developer").replace("The screen", "The test"),
  );
  writeFileSync(
    join(day, "tools.toml"),
    'audience="developer"\nsection="Fixed"\nsummary="Compiler fix."',
  );
  writeFileSync(
    join(day, "all.toml"),
    'audience="operator"\nsection="Added"\nsummary="All operators."\nmods=["*"]',
  );
  writeFileSync(
    join(day, "kit.toml"),
    'audience="operator"\nsection="Changed"\nsummary="Kit advice."\nmods=[]',
  );
}

test("local operator IDs include local patches, aliases, and upstream pin without excluded internals", () => {
  const ids = modIds();
  for (const id of [
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "idle-multi",
    "voltmeter",
    "bandupdown",
    "quickdial_fine",
    "waitdefer",
    "modekeys",
    "ifshift_preserve",
    "scope",
    "keyhook-chain",
    "eq",
  ]) {
    assert.ok(ids.has(id), `expected modIds() to include ${id}`);
  }
  for (const excluded of ["ft891_bandupdown", "build-version", "panel-relay"]) {
    assert.ok(!ids.has(excluded), `expected modIds() to exclude ${excluded}`);
  }
});

test("render formats operator, developer, and combined views", t => {
  const root = makeTempDir(t);
  writeFixture(root);
  const notes = readFragments(root, MODS);
  assert.equal(
    render(notes),
    `# Changelog

Generated from [dated notes](changelog/). [How to contribute](CONTRIBUTING.md#changelog).

## 2026-12-12

### Added

- All operators.

### Changed

- Kit advice.
- The screen now shows which soft-key page is active. <https://example.org/pull/1>
`,
  );
  const dev = render(notes, "developer");
  assert.ok(dev.includes("The test"));
  assert.ok(dev.includes("Compiler fix."));
  assert.doesNotMatch(dev, /The screen|Kit advice|duplicate/);
  const combined = render(notes, "all");
  assert.equal(combined.split("\n- ").length - 1, 5);
  assert.ok(combined.includes("**developer:** Compiler fix."));
  assert.ok(combined.includes("**operator:** Kit advice."));
});

test("readFragments rejects invalid notes, dates, filenames, and symlinks", t => {
  const root = makeTempDir(t);
  const day = join(root, "changelog/2026-12-12");
  mkdirSync(day, { recursive: true });
  const path = join(day, "example.toml");

  const invalidNotes = [
    EXAMPLE.replace("Changed", "Other"),
    EXAMPLE.split("\n").slice(1).join("\n"),
    EXAMPLE.replace("operator", "private"),
    EXAMPLE.replace("operator", "developer").replace("softkey-pages", "unknown"),
    EXAMPLE.split("summary")[0] + "mods = []",
    'section = "Fixed"\nsummary = "  "\nmods = []',
    EXAMPLE.split("mods")[0],
    EXAMPLE + 'source = "other"',
    EXAMPLE + 'links = "https://example.org/pull/1"',
    EXAMPLE + 'links = ["bad"]',
    ...[
      '"*"',
      "[1]",
      '["unknown"]',
      '["patches/softkey-pages"]',
      '["softkey-pages", "softkey-pages"]',
      '["*", "softkey-pages"]',
    ].map(value => EXAMPLE.replace('["softkey-pages"]', value)),
  ];

  for (const invalid of invalidNotes) {
    writeFileSync(path, invalid);
    assert.throws(() => readFragments(root, MODS), /example\.toml/);
  }

  writeFileSync(path, EXAMPLE);
  for (const name of ["2026-02-29", "20261212", "2026-1-01", "0000-01-01"]) {
    const bad = join(root, "changelog", name);
    renameSync(day, bad);
    assert.throws(() => readFragments(root, MODS), new RegExp(name));
    renameSync(bad, day);
  }

  const saved = join(root, "saved");
  renameSync(path, saved);
  symlinkSync(saved, path);
  assert.throws(() => readFragments(root, MODS), /expected/);
  rmSync(path);
  renameSync(saved, path);
});
