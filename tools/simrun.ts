/** Run H8SX CPU simulator gate checks and per-patch test_sim.s harnesses. */

import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { resolvePrebuiltBinary } from "./radiosim.ts";
import {
  binutilsDir,
  compileC,
  readPatchSpec,
  ROOT,
  runLifecycleScratchSuite,
  which,
} from "./sim-contracts.ts";
import { parseToml } from "./toml.ts";

export const START_S = join(ROOT, "tests", "h8", "start.s");

const SIM_LINKER = `OUTPUT_FORMAT("elf32-h8300")
OUTPUT_ARCH(h8300sx)
ENTRY(_start)
SECTIONS {
  .text 0x001000 : { *(.text .text.*) *(.rodata .rodata.*) }
  .data 0x040000 : { *(.data .data.*) }
  .bss  0x048000 : { *(.bss .bss.*) *(COMMON) }
  /DISCARD/ : { *(.comment .note.GNU-stack) }
}
`;

const GATE_EXIT37_S = `\t.h8300sx
\t.text
\t.global _main
_main:
\tmov.b #37, r0l
\trts
`;

const GATE_BTST_AND_STACK_S = `\t.h8300sx
\t.text
\t.global _main
_main:
\tmov.b #0x04, r0l
\tmov.b r0l, @0x048000:32
\tbtst #2, @0x048000:32
\tbeq .fail
\tmov.l #0x12345678, er3
\tmov.l er3, @-er7
\tmov.l #0x00000000, er3
\tmov.l @er7+, er3
\tcmp.l #0x12345678, er3
\tbne .fail
\tsub.b r0l, r0l
\trts
.fail:
\tmov.b #1, r0l
\trts
`;

export const CONTRACT_SUITES: Readonly<Record<string, ReadonlySet<string>>> = {
  "lifecycle-scratch": new Set(["lifecycle-bus", "scratch-bus"]),
};

function isFile(p: string): boolean {
  return existsSync(p) && statSync(p).isFile();
}

function expandHome(p: string): string {
  if (p === "~") return homedir();
  if (p.startsWith("~/")) return join(homedir(), p.slice(2));
  return p;
}

function hasRustSimPin(studyDir: string): boolean {
  return isFile(join(studyDir, "data", "ft891-sim.toml"));
}

function hasElfsimModule(studyDir: string): boolean {
  return isFile(join(studyDir, "ft891study", "elfsim.py"));
}

function hasLegacyCElfsim(studyDir: string): boolean {
  return (
    isFile(join(studyDir, "sim", "core", "h8sx.c")) &&
    isFile(join(studyDir, "sim", "tools", "h8sx_elf_run.c"))
  );
}

export function findStudyDir(explicit?: string | null): string | null {
  const candidates: string[] = [];
  if (explicit) candidates.push(explicit);
  const envDir = process.env.FT891_STUDY_DIR;
  if (envDir) candidates.push(envDir);
  candidates.push(join(dirname(ROOT), "ft-891-firmware-study"));
  candidates.push(join(homedir(), "src", "github", "rwjblue", "ft-891-firmware-study"));
  for (const cand of candidates) {
    if (hasRustSimPin(cand) || hasElfsimModule(cand) || hasLegacyCElfsim(cand)) {
      return realpathSync(cand);
    }
  }
  return null;
}

function checkSimBackend(): void {
  const raw = (process.env.FT891_SIM_BACKEND ?? "rust").trim().toLowerCase();
  if (raw !== "rust") {
    throw new Error(
      `unsupported FT891_SIM_BACKEND=${JSON.stringify(raw)} ` +
        "(only 'rust' is supported; the simulator lives in rwjblue/ft891-sim)",
    );
  }
}

function loadSimPin(studyDir: string): { repo: string; rev: string } {
  const pinPath = join(studyDir, "data", "ft891-sim.toml");
  const doc = parseToml(readFileSync(pinPath, "utf8"));
  const repo = typeof doc.repo === "string" ? doc.repo.trim() : "";
  const rev = typeof doc.rev === "string" ? doc.rev.trim() : "";
  if (!repo || !/^[0-9a-f]{40}$/.test(rev)) {
    throw new Error(`invalid ft891-sim pin in ${pinPath}: repo=${JSON.stringify(repo)}, rev=${JSON.stringify(rev)}`);
  }
  return { repo, rev };
}

function simCacheRoot(): string {
  const xdg = (process.env.XDG_CACHE_HOME ?? "").trim();
  const base = xdg ? expandHome(xdg) : join(homedir(), ".cache");
  return join(base, "ft891-sim");
}

export function resolveRustSimDir(studyDir?: string | null): string | null {
  checkSimBackend();
  const rawEnv = (process.env.FT891_SIM_DIR ?? "").trim();
  if (rawEnv) {
    const simDir = resolve(expandHome(rawEnv));
    if (!isFile(join(simDir, "Cargo.toml"))) {
      throw new Error(
        `FT891_SIM_BACKEND=rust requires an ft891-sim checkout at ${simDir} ` +
          "(set FT891_SIM_DIR=/path/to/ft891-sim)",
      );
    }
    return realpathSync(simDir);
  }

  if (studyDir) {
    const sibling = resolve(dirname(studyDir), "ft891-sim");
    if (isFile(join(sibling, "Cargo.toml"))) {
      return realpathSync(sibling);
    }
    if (hasRustSimPin(studyDir)) {
      const { rev } = loadSimPin(studyDir);
      const cached = join(simCacheRoot(), rev);
      if (isFile(join(cached, "Cargo.toml"))) {
        return realpathSync(cached);
      }
      throw new Error(
        `pinned ft891-sim checkout (${rev.slice(0, 12)}) not found at ${cached}; ` +
          "run prepare-rust-sim.sh (or set FT891_SIM_DIR=/path/to/ft891-sim)",
      );
    }
  }

  const localSibling = resolve(dirname(ROOT), "ft891-sim");
  if (isFile(join(localSibling, "Cargo.toml"))) {
    return realpathSync(localSibling);
  }
  return null;
}

export function buildRustElfSim(simDir: string): string {
  checkSimBackend();
  const cargo = process.env.CARGO || which("cargo");
  if (!cargo) {
    throw new Error("FT891_SIM_BACKEND=rust requires 'cargo' on PATH (or CARGO)");
  }
  const args = ["build", "--quiet", "--message-format=json"];
  const rawTargetDir = (process.env.CARGO_TARGET_DIR ?? "").trim();
  if (rawTargetDir) {
    args.push("--target-dir", resolve(expandHome(rawTargetDir)));
  }
  args.push("--release", "-p", "ft891-sim-cli", "--bin", "h8sx-elf-run");

  const proc = spawnSync(cargo, args, {
    cwd: simDir,
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  if (proc.error) {
    throw new Error(`failed to invoke cargo (${cargo}): ${proc.error.message}`);
  }
  if (proc.status !== 0) {
    throw new Error(
      `failed to build Rust artifact 'h8sx-elf-run' (${cargo} ${args.join(" ")}):\n` +
        `stderr:\n${proc.stderr ?? ""}`,
    );
  }
  let resolvedExe: string | null = null;
  for (const line of (proc.stdout ?? "").split(/\r?\n/)) {
    if (!line.startsWith("{")) continue;
    const msg = JSON.parse(line) as {
      reason?: string;
      target?: { name?: string; kind?: string[] };
      executable?: unknown;
    };
    if (msg.reason !== "compiler-artifact") continue;
    if (msg.target?.name !== "h8sx-elf-run" || !msg.target?.kind?.includes("bin")) continue;
    if (typeof msg.executable === "string" && msg.executable) {
      resolvedExe = msg.executable;
    }
  }
  if (!resolvedExe || !isFile(resolvedExe)) {
    throw new Error("cargo build succeeded but did not emit expected bin artifact 'h8sx-elf-run'");
  }
  return realpathSync(resolvedExe);
}

function buildLegacyCElfSim(studyDir: string): string {
  const coreDir = join(studyDir, "sim", "core");
  const runnerSrc = join(studyDir, "sim", "tools", "h8sx_elf_run.c");
  const inputs = [join(coreDir, "h8sx.h"), join(coreDir, "h8sx.c"), runnerSrc];
  const boardH = join(coreDir, "ft891_board.h");
  if (isFile(boardH)) {
    inputs.splice(1, 0, boardH);
  }
  const h = createHash("sha256");
  for (const p of inputs) {
    h.update(basename(p), "utf8");
    h.update("\0", "utf8");
    h.update(readFileSync(p));
    h.update("\0", "utf8");
  }
  const cacheDir = join(tmpdir(), `ft891-elfsim-${h.digest("hex").slice(0, 16)}`);
  const exe = join(cacheDir, "h8sx_elf_run");
  if (isFile(exe)) return exe;

  mkdirSync(cacheDir, { recursive: true });
  const tmpExe = join(cacheDir, `.h8sx_elf_run.${process.pid}.tmp`);
  const compiler = process.env.CC || "cc";
  const proc = spawnSync(
    compiler,
    [
      "-std=c99",
      "-Wall",
      "-Wextra",
      "-Werror",
      "-pedantic",
      "-O2",
      `-I${coreDir}`,
      join(coreDir, "h8sx.c"),
      runnerSrc,
      "-o",
      tmpExe,
    ],
    { encoding: "utf8" },
  );
  if (proc.error || proc.status !== 0) {
    try {
      unlinkSync(tmpExe);
    } catch {
      // ignore
    }
    throw new Error(
      `failed to compile MIT h8sx_elf_run (${compiler}):\n` +
        `stdout:\n${proc.stdout ?? ""}\nstderr:\n${proc.stderr ?? proc.error?.message ?? ""}`,
    );
  }
  renameSync(tmpExe, exe);
  return exe;
}

export function simBinary(studyDir?: string | null): string {
  const envSim = process.env.H8_SIM;
  if (envSim) {
    if (!envSim.includes("/") && !envSim.includes("\\")) {
      const foundEnv = which(envSim);
      if (foundEnv) return realpathSync(foundEnv);
      return envSim;
    }
    return resolve(envSim);
  }

  if ((process.env.FT891_SIM_DIR ?? "").trim()) {
    const rustDir = resolveRustSimDir(null);
    if (rustDir) return buildRustElfSim(rustDir);
  }

  checkSimBackend();
  const prebuilt = resolvePrebuiltBinary("h8sx-elf-run");
  if (prebuilt !== null) {
    return realpathSync(prebuilt);
  }

  const foundStudy = findStudyDir(studyDir);
  if (foundStudy !== null) {
    const rustDir = resolveRustSimDir(foundStudy);
    if (rustDir !== null) {
      return buildRustElfSim(rustDir);
    }
    if (hasLegacyCElfsim(foundStudy)) {
      return buildLegacyCElfSim(foundStudy);
    }
  }

  const fallbackRustDir = resolveRustSimDir(null);
  if (fallbackRustDir !== null) {
    return buildRustElfSim(fallbackRustDir);
  }

  const found = which("h8300-elf-run");
  if (found) return realpathSync(found);

  throw new Error(
    "Could not locate ft891-sim or ft-891-firmware-study to build h8sx-elf-run " +
      "(pass --study-dir, set FT891_SIM_DIR, set FT891_STUDY_DIR, or set H8_SIM).",
  );
}

function runTool(cmd: string, args: readonly string[]): void {
  const res = spawnSync(cmd, args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  if (res.error) {
    throw new Error(`failed to execute ${cmd}: ${res.error.message}`);
  }
  if (res.status !== 0) {
    throw new Error(
      `command failed (exit=${res.status}): ${cmd} ${args.join(" ")}\n` +
        (res.stdout ? `stdout:\n${res.stdout}\n` : "") +
        (res.stderr ? `stderr:\n${res.stderr}` : ""),
    );
  }
}

export function runSimElf(
  sim: string,
  elf: string,
  options: { expectedExit?: number } = {},
): void {
  const expectedExit = options.expectedExit ?? 0;
  const res = spawnSync(sim, ["--h8300sx", elf], { encoding: "utf8" });
  if (res.error) {
    throw new Error(`simulator ${basename(elf)}: failed to execute ${sim}: ${res.error.message}`);
  }
  if (res.status !== expectedExit) {
    throw new Error(
      `simulator ${basename(elf)}: expected exit ${expectedExit}, got ${res.status}\n` +
        `stdout: ${res.stdout ?? ""}\nstderr: ${res.stderr ?? ""}`,
    );
  }
}

export function runGate(bindir: string, sim: string): void {
  const asBin = join(bindir, "h8300-elf-as");
  const ldBin = join(bindir, "h8300-elf-ld");
  const work = mkdtempSync(join(tmpdir(), "ft891-simgate-"));
  try {
    writeFileSync(join(work, "sim.x"), SIM_LINKER, "ascii");
    const startO = join(work, "start.o");
    runTool(asBin, ["-mach=h8300sx", "-o", startO, START_S]);
    const gates: readonly [string, string, number][] = [
      ["exit37", GATE_EXIT37_S, 37],
      ["btst_stack", GATE_BTST_AND_STACK_S, 0],
    ];
    for (const [name, asm, code] of gates) {
      const src = join(work, `${name}.s`);
      const obj = join(work, `${name}.o`);
      const elf = join(work, `${name}.elf`);
      writeFileSync(src, asm, "ascii");
      runTool(asBin, ["-mach=h8300sx", "-o", obj, src]);
      runTool(ldBin, [
        "-m",
        "h8300sxelf",
        "--no-relax",
        "-T",
        join(work, "sim.x"),
        "-o",
        elf,
        startO,
        obj,
      ]);
      runSimElf(sim, elf, { expectedExit: code });
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
  console.log("H8SX simulator gate passed (exit-37, btst, single-register stack round-trip)");
}

export function runPatchSim(
  patchDir: string,
  bindir: string,
  sim: string,
  options: { gccImage?: string | null } = {},
): void {
  const patchName = basename(patchDir);
  const testS = join(patchDir, "test_sim.s");
  const spec = readPatchSpec(join(patchDir, "patch.toml"));
  const targetBoards = Object.keys(spec.targets);
  if (targetBoards.length === 1 && targetBoards[0] === "dsp") {
    console.log(
      `SKIP H8SX sim: patches/${patchName} (DSP-only target; verified via C674x audit)`,
    );
    return;
  }

  const asBin = join(bindir, "h8300-elf-as");
  const ldBin = join(bindir, "h8300-elf-ld");
  const work = mkdtempSync(join(tmpdir(), `ft891-sim-${patchName}-`));
  try {
    writeFileSync(join(work, "sim.x"), SIM_LINKER, "ascii");
    const objs: string[] = [];
    const startO = join(work, "start.o");
    runTool(asBin, ["-mach=h8300sx", "-o", startO, START_S]);
    objs.push(startO);

    const testO = join(work, "test_sim.o");
    runTool(asBin, ["-mach=h8300sx", "-I", ROOT, "-o", testO, testS]);
    objs.push(testO);

    for (const [board, target] of Object.entries(spec.targets)) {
      if (board === "dsp") continue;
      target.places.forEach((place, i) => {
        place.sources.forEach((src, j) => {
          const obj = join(work, `${board}_${i}_${j}.o`);
          if (src.endsWith(".c")) {
            compileC(src, obj, bindir, options.gccImage ?? null, {
              root: spec.root,
              headers: place.headers,
            });
          } else {
            runTool(asBin, ["-mach=h8300sx", "-I", ROOT, "-o", obj, join(spec.root, src)]);
          }
          objs.push(obj);
        });
      });
    }

    const elf = join(work, `${patchName}.elf`);
    runTool(ldBin, [
      "-m",
      "h8300sxelf",
      "--no-relax",
      "-T",
      join(work, "sim.x"),
      "-o",
      elf,
      ...objs,
    ]);
    runSimElf(sim, elf, { expectedExit: 0 });
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
  console.log(`PASS H8SX sim: patches/${patchName}/test_sim.s`);
}

/**
 * Return H8SX contract suites to run for the given CLI patch selection.
 *
 * Contracts run by default (`assertContracts === null`) for unfiltered runs
 * and for any filtered run touching a suite's provider patch. Passing
 * `--assert-contracts` (`true`) fails closed if no suite matches; passing
 * `--no-assert-contracts` (`false`) disables contract assertions.
 */
export function selectContractSuites(
  patches: readonly string[],
  options: { assertContracts: boolean | null },
): string[] {
  const { assertContracts } = options;
  if (assertContracts === false) return [];
  let matched: string[];
  if (patches.length === 0) {
    matched = Object.keys(CONTRACT_SUITES);
  } else {
    const selected = new Set(patches);
    matched = Object.entries(CONTRACT_SUITES)
      .filter(([, required]) => [...required].some(p => selected.has(p)))
      .map(([name]) => name);
  }
  if (matched.length === 0 && (assertContracts === true || patches.length === 0)) {
    const sortedPatches = [...new Set(patches)].sort();
    throw new Error(
      `--assert-contracts: no contract suite matches selected patches ` +
        `${JSON.stringify(sortedPatches)} (need lifecycle-bus or scratch-bus); unselected != passed`,
    );
  }
  return matched;
}

export interface ParsedCliArgs {
  gccImage: string | null;
  studyDir: string | null;
  assertContracts: boolean | null;
  patches: string[];
  help: boolean;
}

const USAGE = `usage: mise -E h8 run test-sim [-h] [--gcc-image GCC_IMAGE] [--study-dir STUDY_DIR]
                               [--assert-contracts | --no-assert-contracts]
                               [patch ...]

positional arguments:
  patch                 optional patch names under patches/

options:
  -h, --help            show this help message and exit
  --gcc-image GCC_IMAGE local H8 GCC Docker image; otherwise GCC on PATH
  --study-dir STUDY_DIR path to rwjblue/ft-891-firmware-study checkout (or set FT891_STUDY_DIR)
  --assert-contracts, --no-assert-contracts
                        run stock-free observer-backed contract assertions on unmodified provider bytes (default: enabled)
`;

export function parseCliArgs(argv: readonly string[]): ParsedCliArgs {
  let gccImage: string | null = null;
  let studyDir: string | null = null;
  let assertContracts: boolean | null = null;
  const patches: string[] = [];
  let positionalOnly = false;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (positionalOnly) {
      patches.push(arg);
      continue;
    }
    if (arg === "--") {
      positionalOnly = true;
      continue;
    }
    if (arg === "-h" || arg === "--help") {
      return { gccImage, studyDir, assertContracts, patches, help: true };
    }
    if (arg === "--assert-contracts") {
      assertContracts = true;
      continue;
    }
    if (arg === "--no-assert-contracts") {
      assertContracts = false;
      continue;
    }
    if (arg === "--gcc-image") {
      if (i + 1 >= argv.length) throw new Error("--gcc-image requires a value");
      gccImage = argv[++i];
      continue;
    }
    if (arg.startsWith("--gcc-image=")) {
      gccImage = arg.slice("--gcc-image=".length);
      continue;
    }
    if (arg === "--study-dir") {
      if (i + 1 >= argv.length) throw new Error("--study-dir requires a value");
      studyDir = argv[++i];
      continue;
    }
    if (arg.startsWith("--study-dir=")) {
      studyDir = arg.slice("--study-dir=".length);
      continue;
    }
    if (arg.startsWith("-")) {
      throw new Error(`unrecognized argument: ${arg}`);
    }
    patches.push(arg);
  }
  return { gccImage, studyDir, assertContracts, patches, help: false };
}

function discoverTestSimDirs(): string[] {
  const patchesRoot = join(ROOT, "patches");
  return readdirSync(patchesRoot, { withFileTypes: true })
    .filter(e => e.isDirectory())
    .map(e => join(patchesRoot, e.name))
    .filter(dir => isFile(join(dir, "test_sim.s")))
    .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let args: ParsedCliArgs;
  try {
    args = parseCliArgs(argv);
  } catch (exc) {
    process.stderr.write(`test-sim: ${exc instanceof Error ? exc.message : String(exc)}\n${USAGE}`);
    return 2;
  }
  if (args.help) {
    process.stdout.write(USAGE);
    return 0;
  }

  const bindir = binutilsDir();
  const sim = simBinary(args.studyDir);
  runGate(bindir, sim);

  const dirs =
    args.patches.length > 0
      ? args.patches.map(name => join(ROOT, "patches", name))
      : discoverTestSimDirs();
  for (const patchDir of dirs) {
    runPatchSim(patchDir, bindir, sim, { gccImage: args.gccImage });
  }
  if (dirs.length === 0) {
    console.log("No patches/*/test_sim.s harnesses yet; simulator gate verified.");
  }

  for (const suiteName of selectContractSuites(args.patches, {
    assertContracts: args.assertContracts,
  })) {
    if (suiteName === "lifecycle-scratch") {
      const metrics = runLifecycleScratchSuite(ROOT, bindir, sim, {
        gccImage: args.gccImage,
      });
      console.log(
        `PASS H8SX contracts (${suiteName}): ` +
          `run=${metrics.total_insns}/${metrics.run_insn_ceiling} insns, ` +
          `max_cb=${metrics.max_callback_insns}/${metrics.callback_insn_ceiling} insns, ` +
          `max_stack=${metrics.max_callback_stack_bytes}/${metrics.callback_stack_ceiling} B, ` +
          `events=${metrics.events_emitted}, ` +
          `host_median_off=${metrics.host_median_off_ms}ms ` +
          `on=${metrics.host_median_on_ms}ms`,
      );
    }
  }
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
