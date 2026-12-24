import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test, type TestContext } from "node:test";
import { privatePath } from "../tools/check-public-files.ts";

const script = join(import.meta.dirname, "../tools/check-public-files.ts");

function fixture(t: TestContext) {
  const home = realpathSync(mkdtempSync(join(tmpdir(), "public-files-")));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const cwd = join(home, "repo");
  mkdirSync(cwd);
  const env = {
    PATH: process.env.PATH,
    HOME: home,
    GIT_CEILING_DIRECTORIES: home,
    GIT_CONFIG_NOSYSTEM: "1",
    LC_ALL: "C",
  };
  function git(args: string[], input?: Buffer) {
    return execFileSync("git", args, { cwd, env, input });
  }
  git(["init", "-q"]);
  function file(name: string, content = "") {
    const path = join(cwd, name);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, content);
  }
  function run(directory: string, status: number, path = env.PATH) {
    const result = spawnSync(process.execPath, [script], { cwd: directory, env: { ...env, PATH: path } });
    assert.ifError(result.error);
    assert.equal(result.status, status, result.stderr.toString());
    assert.equal(result.stdout.length, 0);
    return result.stderr;
  }
  function check(names: string[], directory = cwd) {
    const actual = run(directory, names.length ? 1 : 0);
    const expected = names.map(name => `Private research input in public file inventory: ${name}\n`).join("");
    assert.deepEqual(actual, Buffer.from(expected));
  }
  return { home, cwd, env, git, file, run, check };
}

test("rejects vendor and private paths", () => {
  for (const bad of [
    "AH065_M_V0110.bin",
    "AH065_M_V0110.SFL",
    "AH065_V0205.dat",
    "private/notes.txt",
    "build/out.elf",
    "decomp/MAIN-01-10/0x00/0x0007c8.c",
    "foo.rep/project.prp",
  ]) {
    assert.equal(privatePath(bad), true, `expected privatePath(${bad}) to be true`);
  }
});

test("allows original patch sources and docs", () => {
  for (const good of [
    "README.md",
    "patches/README.md",
    "patches/example/patch.toml",
    "patches/example/entry.s",
    "patches/example/feature.c",
    "patches/example/ft891_example.patch.json",
  ]) {
    assert.equal(privatePath(good), false, `expected privatePath(${good}) to be false`);
  }
});

test("empty and public inventories honor Git excludes and exact path boundaries", t => {
  const { check, file } = fixture(t);
  check([]);
  file(".gitignore", "ignored/\nnode_modules/\n*.sfl\n");
  file(".git/info/exclude", "local.bin\n");
  for (const name of [
    "ignored/private.zip",
    "node_modules/pkg/native.bin",
    "notes/stock.sfl",
    "local.bin",
    "docs/private/file",
    "docs/work/file",
    "docs/build/file",
    "decomp",
    "decompile/notes.md",
    "dir.gpr/notes.md",
    "file.rep.md",
    "a.bin.txt",
    ".zip",
    "...PDF",
    "file.zip.",
    "docs/ghidra-decomp.md",
  ]) {
    file(name);
  }
  check([]);
});

test("reports nonignored untracked and force-added paths, including non-UTF-8 bytes", t => {
  const { file, git, check, cwd } = fixture(t);
  file(".gitignore", "*.bin\n/private/\n");
  file("tracked.bin");
  file("private/notes.md");
  git(["add", "-f", "--", "tracked.bin", "private/notes.md"]);
  rmSync(join(cwd, "tracked.bin"));
  const bad = [
    "archive.ZiP",
    "notes/MAIN.SfL",
    "DSP.DAT",
    "run.exe",
    "Notes.PdF",
    "stock.lst",
    "file.ELF",
    "stock.o",
    "file.GpR",
    "x.GZF",
    "file.srec",
    "Work/file",
    "BUILD/readme",
    "x/DecoMP/id.c",
    "root/project.ReP/notes",
    "leaf.rep",
    "..hidden.zip",
  ];
  for (const name of bad) file(name);
  check([...bad.sort(), "private/notes.md", "tracked.bin"]);
});

test("Git failures fail without reporting a partial inventory", t => {
  const { home, cwd, run } = fixture(t);
  const outside = run(home, 1).toString();
  assert.match(outside, /^fatal: not a git repository/);
  assert.match(outside, /returned non-zero exit status 128/);
  writeFileSync(join(home, "git"), "#!/bin/sh\nprintf 'partial.bin\\000'\necho 'failed' >&2\nexit 7\n", {
    mode: 0o755,
  });
  const output = run(cwd, 1, home).toString();
  assert.match(output, /^failed\n/);
  assert.match(output, /returned non-zero exit status 7/);
  assert.doesNotMatch(output, /partial\.bin/);
});
