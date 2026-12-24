import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test, type TestContext } from "node:test";
import { loadAndValidate, outputsFor, SPEC_PATH } from "../tools/gen-menu-labels.ts";

function makeTempDir(t: TestContext): string {
  const dir = mkdtempSync(join(tmpdir(), "ft891-menu-labels-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test("checked-in shift-labels spec is valid, unique, disjoint, and in sync", () => {
  const parsed = loadAndValidate(SPEC_PATH);
  assert.equal(parsed.menus.length, 159);
  assert.equal(parsed.flist.length, 44);
  for (const [filePath, expected] of outputsFor(parsed, dirname(SPEC_PATH))) {
    assert.ok(existsSync(filePath), `missing generated file ${filePath}`);
    assert.equal(readFileSync(filePath, "utf8"), expected, `stale generated file ${filePath}`);
  }
});

test("rejects duplicate menu abbreviation", t => {
  const text = readFileSync(SPEC_PATH, "utf8").replace('abbr = "AGM"', 'abbr = "AGF"');
  const tmp = makeTempDir(t);
  const bad = join(tmp, "shift-labels.toml");
  writeFileSync(bad, text, "utf8");
  assert.throws(() => loadAndValidate(bad), /duplicate menu abbr 'AGF'/);
});

test("rejects F-LIST or reserved label collisions", t => {
  const base = readFileSync(SPEC_PATH, "utf8");
  const tmp = makeTempDir(t);

  const badFlist = join(tmp, "flist.toml");
  writeFileSync(badFlist, base.replace('abbr = "KEY"', 'abbr = "KYR"'), "utf8");
  assert.throws(() => loadAndValidate(badFlist), /collides with F-LIST or reserved label/);

  const badRes = join(tmp, "reserved.toml");
  writeFileSync(badRes, base.replace('abbr = "AGF"', 'abbr = "PG2"'), "utf8");
  assert.throws(() => loadAndValidate(badRes), /collides with F-LIST or reserved label/);
});

test("rejects wrong length or bad ASCII characters", t => {
  const base = readFileSync(SPEC_PATH, "utf8");
  const tmp = makeTempDir(t);
  const bad = join(tmp, "short.toml");
  writeFileSync(bad, base.replace('abbr = "AGF"', 'abbr = "AG"'), "utf8");
  assert.throws(() => loadAndValidate(bad), /3 safe printable ASCII/);
});
