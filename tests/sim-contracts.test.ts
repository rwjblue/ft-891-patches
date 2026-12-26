import assert from "node:assert/strict";
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, type TestContext } from "node:test";
import {
  BORROWER_CODE_ADDR,
  BORROWER_OWNER,
  BORROWER_RAM_END,
  BORROWER_RAM_START,
  BORROWER_SLOT,
  buildSyntheticElf,
  checkRegionCollisions,
  ContractFailure,
  HOOK_ADDR,
  HOOK_CONT_ADDR,
  INITIAL_SP,
  LC_CANCEL_ENTRY,
  LinkedRegion,
  parseEventStream,
  POST_STOCK_CCR,
  POST_STOCK_ER,
  probeObserverSupport,
  SB_ACQUIRE_ENTRY,
  SB_CONFIRM_ENTRY,
  SB_HEADER_END,
  SB_HEADER_START,
  SB_INSPECT_ENTRY,
  SB_PAYLOAD_END,
  SB_PAYLOAD_START,
  SCHED_STUB_ADDR,
  STACK_FLOOR,
  verifyElfMatchesSidecar,
  verifyLifecycleScratchContract,
  type ContractSidecar,
  type ObserverRecord,
} from "../tools/sim-contracts.ts";
import { buildC674xCall, buildNapiAddon, runPacedCat, splitCatCommands } from "../tools/radiosim.ts";
import {
  parseCliArgs,
  resolveRustSimDir,
  selectContractSuites,
  simBinary,
} from "../tools/simrun.ts";

function makeTempDir(t: TestContext, prefix = "ft891-sim-contracts-"): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function assertContractRule(fn: () => unknown, wantRule: string): ContractFailure {
  let caught: unknown = null;
  try {
    fn();
  } catch (err) {
    caught = err;
  }
  assert.ok(
    caught instanceof ContractFailure,
    `expected ContractFailure(${wantRule}), got ${caught}`,
  );
  assert.equal(caught.rule, wantRule);
  return caught;
}

function syntheticSidecar(): ContractSidecar {
  const lcSched = 0x048230;
  const sbCb = 0x048410;
  const tbCb = BORROWER_CODE_ADDR;
  return {
    schema_version: 1,
    observer_protocol_version: 1,
    board: "main",
    release: "01-10",
    scenario: "unit-test",
    patches: ["lifecycle-bus", "scratch-bus", "test-borrower"],
    dependencies: {
      "lifecycle-bus": [],
      "scratch-bus": ["lifecycle-bus"],
      "test-borrower": ["lifecycle-bus", "scratch-bus"],
    },
    abis: { "lifecycle-bus": 1, "scratch-bus": 1 },
    inputs_sha256: {},
    regions: [
      {
        patch: "harness",
        kind: "stub",
        address: 0x001000,
        size: 0x200,
        sha256: "0".repeat(64),
        text_end: 0x001200,
      },
      {
        patch: "harness",
        kind: "stub",
        address: HOOK_CONT_ADDR,
        size: 2,
        sha256: "0".repeat(64),
        text_end: HOOK_CONT_ADDR + 2,
      },
      {
        patch: "harness",
        kind: "stub",
        address: SCHED_STUB_ADDR,
        size: 0x40,
        sha256: "0".repeat(64),
        text_end: SCHED_STUB_ADDR + 0x40,
      },
      {
        patch: "lifecycle-bus",
        kind: "hook",
        address: HOOK_ADDR,
        size: 4,
        sha256: "0".repeat(64),
        text_end: HOOK_ADDR + 4,
      },
    ],
    allocations: {
      "lifecycle-bus": { ram: [[0xff9090, 0xff9092]], slots: [], fram: [] },
      "scratch-bus": { ram: [[SB_HEADER_START, SB_PAYLOAD_END]], slots: [], fram: [] },
      "test-borrower": { ram: [[BORROWER_RAM_START, BORROWER_RAM_END]], slots: [], fram: [] },
    },
    bindings: {
      hook_site: HOOK_ADDR,
      hook_continuation: HOOK_CONT_ADDR,
      scheduler_stub: SCHED_STUB_ADDR,
      lifecycle_cancel: LC_CANCEL_ENTRY,
      lifecycle_slots: {
        "0": {
          patch: "scratch-bus",
          symbol: "_sb_lifecycle",
          entry: sbCb,
          ptr_addr: 0x048200,
        },
        "1": {
          patch: "test-borrower",
          symbol: "_tb_lifecycle",
          entry: tbCb,
          ptr_addr: 0x048204,
        },
      },
      scratch_api: {
        acquire: SB_ACQUIRE_ENTRY,
        inspect: SB_INSPECT_ENTRY,
        finish: 0x048408,
        confirm: SB_CONFIRM_ENTRY,
        header_ram: [SB_HEADER_START, SB_HEADER_END],
        payload_ram: [SB_PAYLOAD_START, SB_PAYLOAD_END],
      },
    },
    workspace_clients: {
      "test-borrower": {
        lifecycle_slot: BORROWER_SLOT,
        owner: BORROWER_OWNER,
        max_size: 4,
      },
    },
    executable_entries: {
      "lifecycle-bus": {
        code_spans: [
          [0x048220, 0x0482be],
          [HOOK_ADDR, HOOK_ADDR + 4],
        ],
        rodata_spans: [],
        insn_addrs: [
          HOOK_ADDR,
          LC_CANCEL_ENTRY,
          lcSched,
          0x048234,
          0x048240,
          0x0482b0,
          0x0482b2,
        ],
      },
      "scratch-bus": {
        code_spans: [[0x048400, 0x048542]],
        rodata_spans: [],
        insn_addrs: [SB_ACQUIRE_ENTRY, SB_INSPECT_ENTRY, SB_CONFIRM_ENTRY, sbCb, 0x048420],
      },
      "test-borrower": {
        code_spans: [[tbCb, tbCb + 0x100]],
        rodata_spans: [],
        insn_addrs: [tbCb, tbCb + 0x10, tbCb + 0x20, tbCb + 0x30],
      },
    },
    symbols: {
      "lifecycle-bus": { _lc_cancel: LC_CANCEL_ENTRY, _lc_scheduler: lcSched },
      "scratch-bus": { _sb_lifecycle: sbCb },
      "test-borrower": { _tb_lifecycle: tbCb },
    },
    limits: {
      max_callback_insns: 256,
      max_callback_stack_bytes: 64,
      max_run_insns: 4096,
      initial_sp: INITIAL_SP,
      stack_floor: STACK_FLOOR,
    },
    expected_passes: [
      {
        pass: 1,
        slow_pulse: false,
        callbacks: [
          { slot: 0, patch: "scratch-bus", event: "INIT", reason: 0 },
          { slot: 1, patch: "test-borrower", event: "INIT", reason: 0 },
        ],
      },
    ],
  };
}

function makeCall(
  seq: number,
  insn: number,
  pc: number,
  toPc: number,
  retPc: number,
  sp: number,
  er: readonly number[] | null = null,
  ccr = 0x80,
): ObserverRecord {
  const regs = er ? [...er] : [0, 0, 0, 0, 0, 0, 0, 0];
  regs[7] = sp;
  return {
    type: "event",
    board: "main",
    seq,
    insn,
    pc,
    kind: "call",
    to_pc: toPc,
    ret_pc: retPc,
    er: regs,
    sp,
    ccr,
    exr: 7,
    delay_slot: false,
  };
}

function makeRet(
  seq: number,
  insn: number,
  pc: number,
  toPc: number,
  sp: number,
  er: readonly number[] | null = null,
  ccr = 0x80,
): ObserverRecord {
  const regs = er ? [...er] : [0, 0, 0, 0, 0, 0, 0, 0];
  regs[7] = sp;
  return {
    type: "event",
    board: "main",
    seq,
    insn,
    pc,
    kind: "return",
    to_pc: toPc,
    er: regs,
    sp,
    ccr,
    exr: 7,
    delay_slot: false,
  };
}

function makeMem(
  seq: number,
  insn: number,
  pc: number,
  kind: string,
  addr: number,
  width: number,
  value: number,
): ObserverRecord {
  return {
    type: "event",
    board: "main",
    seq,
    insn,
    pc,
    kind,
    addr,
    width,
    value,
    delay_slot: false,
  };
}

function singlePassInitEvents(): ObserverRecord[] {
  const lcSched = 0x048230;
  const sbCb = 0x048410;
  const tbCb = BORROWER_CODE_ADDR;
  const postEr = [...POST_STOCK_ER, INITIAL_SP - 8];
  const savedCbEr = [0, 0, 0, 0, 0x4444, 0x5555, 0x6666, INITIAL_SP - 40];
  return [
    makeCall(0, 1, 0x001010, HOOK_ADDR, 0x001014, INITIAL_SP - 4),
    makeCall(1, 2, HOOK_ADDR, lcSched, HOOK_CONT_ADDR, INITIAL_SP - 8),
    makeCall(2, 3, lcSched, SCHED_STUB_ADDR, 0x048234, INITIAL_SP - 12),
    makeRet(3, 10, SCHED_STUB_ADDR + 4, 0x048234, INITIAL_SP - 8, postEr, POST_STOCK_CCR),
    makeCall(4, 20, 0x0482b0, sbCb, 0x0482b2, INITIAL_SP - 40, savedCbEr),
    makeRet(5, 25, 0x048420, 0x0482b2, INITIAL_SP - 36, savedCbEr),
    makeCall(6, 30, 0x0482b0, tbCb, 0x0482b2, INITIAL_SP - 40, savedCbEr),
    makeRet(7, 35, tbCb + 0x10, 0x0482b2, INITIAL_SP - 36, savedCbEr),
    makeRet(8, 45, 0x048240, HOOK_CONT_ADDR, INITIAL_SP - 4, postEr, POST_STOCK_CCR),
    makeRet(9, 46, HOOK_CONT_ADDR, 0x001014, INITIAL_SP),
  ];
}

test("synthetic passing stream reports expected instruction and stack metrics", () => {
  const sidecar = syntheticSidecar();
  const events = singlePassInitEvents();
  const summary = { insns: 50, events_emitted: events.length };
  const metrics = verifyLifecycleScratchContract(sidecar, events, summary);
  assert.equal(metrics.total_insns, 50);
  assert.equal(metrics.max_callback_insns, 5);
  assert.equal(metrics.max_callback_stack_bytes, 4);
});

test("rejects unsupported schema and ABI versions", () => {
  const events = singlePassInitEvents();
  const summary = { insns: 50, events_emitted: events.length };

  const badSchema = syntheticSidecar();
  badSchema.schema_version = 99;
  assertContractRule(
    () => verifyLifecycleScratchContract(badSchema, events, summary),
    "contract.schema",
  );

  const badAbi = syntheticSidecar();
  badAbi.abis["lifecycle-bus"] = 2;
  assertContractRule(
    () => verifyLifecycleScratchContract(badAbi, events, summary),
    "contract.schema",
  );
});

test("rejects unknown attribution, unmatched returns, and non-executable boundaries", () => {
  const sidecar = syntheticSidecar();
  const events = singlePassInitEvents();
  const summary = { insns: 50, events_emitted: events.length };

  // Unknown PC writing to RAM
  const badAttr = [
    ...events.slice(0, 5),
    makeMem(99, 22, 0x039990, "data_write", 0xff9090, 1, 1),
    ...events.slice(5),
  ];
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, badAttr, summary),
    "contract.unknown_attribution",
  );

  // Unmatched return target (valid instruction boundary, wrong return PC)
  const badRet = [...events];
  badRet[5] = makeRet(5, 25, 0x048420, 0x048240, INITIAL_SP - 36);
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, badRet, summary),
    "contract.unmatched_return",
  );

  // Return target inside patch code span but not on a decoded instruction boundary
  const badBoundary = [...events];
  badBoundary[5] = makeRet(5, 25, 0x048420, 0x048241, INITIAL_SP - 36);
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, badBoundary, summary),
    "exec.boundary",
  );

  // Jump from borrower into its own non-executable rodata and back must fail
  const rodataAddr = BORROWER_CODE_ADDR + 0x100;
  const sidecarWithRodata = syntheticSidecar();
  sidecarWithRodata.executable_entries["test-borrower"].rodata_spans = [
    [rodataAddr, rodataAddr + 16],
  ];
  const rodataJump: ObserverRecord[] = [
    ...events.slice(0, 7),
    {
      type: "event",
      board: "main",
      seq: 90,
      insn: 32,
      pc: BORROWER_CODE_ADDR + 0x10,
      kind: "jump",
      to_pc: rodataAddr,
      er: [0, 0, 0, 0, 0, 0, 0, INITIAL_SP - 40],
      sp: INITIAL_SP - 40,
      ccr: 0x80,
      exr: 7,
      delay_slot: false,
    },
    {
      type: "event",
      board: "main",
      seq: 91,
      insn: 33,
      pc: rodataAddr,
      kind: "jump",
      to_pc: BORROWER_CODE_ADDR + 0x10,
      er: [0, 0, 0, 0, 0, 0, 0, INITIAL_SP - 40],
      sp: INITIAL_SP - 40,
      ccr: 0x80,
      exr: 7,
      delay_slot: false,
    },
    ...events.slice(7),
  ];
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecarWithRodata, rodataJump, summary),
    "exec.boundary",
  );
});

test("rejects callee-saved register clobbers and corrupted wrapper restore", () => {
  const sidecar = syntheticSidecar();
  const events = singlePassInitEvents();
  const summary = { insns: 50, events_emitted: events.length };

  // Clobber ER5 in slot 1 callback
  const badCb = [...events];
  const clobberedEr = [...(badCb[7].er as number[])];
  clobberedEr[5] = 0xdeadbeef;
  badCb[7] = { ...badCb[7], er: clobberedEr };
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, badCb, summary),
    "abi.callee_saved",
  );

  // Corrupt post-stock CCR in wrapper return
  const badCcr = [...events];
  badCcr[8] = { ...badCcr[8], ccr: POST_STOCK_CCR ^ 1 };
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, badCcr, summary),
    "lifecycle.restore_ccr",
  );
});

test("rejects budget overruns, scratch header writes, and stack smashing", () => {
  const sidecar = syntheticSidecar();
  const events = singlePassInitEvents();
  const summary = { insns: 50, events_emitted: events.length };

  // Exceed 256 insn callback budget
  const slow = [...events];
  slow[7] = { ...slow[7], insn: Number(slow[6].insn) + 300 };
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, slow, summary),
    "budget.callback_insns",
  );

  // Borrower writes scratch header
  const hdrWrite = [
    ...events.slice(0, 7),
    makeMem(99, 32, BORROWER_CODE_ADDR + 0x10, "data_write", SB_HEADER_START, 1, 9),
    ...events.slice(7),
  ];
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, hdrWrite, summary),
    "scratch.header",
  );

  // Borrower writes above its own callback entry_sp (stack smashing)
  const smash = [
    ...events.slice(0, 7),
    makeMem(
      99,
      32,
      BORROWER_CODE_ADDR + 0x10,
      "data_write",
      Number(events[6].sp),
      4,
      0x11223344,
    ),
    ...events.slice(7),
  ];
  assertContractRule(
    () => verifyLifecycleScratchContract(sidecar, smash, summary),
    "memory.undeclared_write",
  );
});

test("stream parser rejects truncated, overflowed, and incomplete streams", () => {
  const hdr = JSON.stringify({ type: "header", version: 1, board: "main" });
  const ev = JSON.stringify({
    type: "event",
    board: "main",
    seq: 0,
    insn: 1,
    pc: 0x1000,
    kind: "data_write",
    addr: 0xff9090,
    width: 1,
    value: 1,
    delay_slot: false,
  });

  // Truncated (no summary)
  assertContractRule(() => parseEventStream(`${hdr}\n${ev}\n`), "stream.truncated");

  // Overflow
  const ovf = JSON.stringify({
    type: "summary",
    version: 1,
    completed: true,
    overflow: true,
    dropped: 3,
    events_emitted: 1,
  });
  assertContractRule(() => parseEventStream(`${hdr}\n${ev}\n${ovf}\n`), "stream.overflow");

  // Incomplete run
  const inc = JSON.stringify({
    type: "summary",
    version: 1,
    completed: false,
    stop_reason: "strict_write",
    exit_code: 99,
    overflow: false,
    dropped: 0,
    events_emitted: 1,
  });
  assertContractRule(() => parseEventStream(`${hdr}\n${ev}\n${inc}\n`), "stream.incomplete");
});

test("collision detection and synthetic ELF image hash verification", () => {
  const r1 = new LinkedRegion({
    patch: "a",
    kind: "place",
    address: 0x48200,
    data: Buffer.alloc(16, 0x01),
  });
  const r2 = new LinkedRegion({
    patch: "b",
    kind: "place",
    address: 0x48208,
    data: Buffer.alloc(8, 0x02),
  });
  assert.throws(() => checkRegionCollisions([r1, r2], []), /region collision/);

  assert.throws(
    () =>
      checkRegionCollisions(
        [],
        [
          ["a", 0xff9090, 0xff9094],
          ["b", 0xff9092, 0xff9096],
        ],
      ),
    /RAM collision/,
  );

  const elf = buildSyntheticElf(0x48200, [r1]);
  const sidecar = {
    scenario: "hash-check",
    board: "main",
    regions: [
      {
        patch: "a",
        kind: "place",
        address: r1.address,
        size: r1.size,
        sha256: r1.sha256,
      },
    ],
  };
  verifyElfMatchesSidecar(elf, sidecar);

  const tampered = Buffer.from(elf);
  tampered[tampered.length - 1] ^= 0x01;
  assertContractRule(() => verifyElfMatchesSidecar(tampered, sidecar), "image.hash");
});

test("probe rejects simulator without observer support", t => {
  const tmp = makeTempDir(t);
  const fakeSim = join(tmp, "fake_sim");
  writeFileSync(fakeSim, "#!/bin/sh\necho 'unknown option --observe' >&2\nexit 2\n", "utf8");
  chmodSync(fakeSim, 0o755);
  assertContractRule(() => probeObserverSupport(fakeSim), "observer.unsupported");
});

test("simrun contract selection defaults, explicit fail-closed, and opt-out", () => {
  assert.deepEqual(selectContractSuites([], { assertContracts: null }), ["lifecycle-scratch"]);
  assert.deepEqual(selectContractSuites(["lifecycle-bus"], { assertContracts: null }), [
    "lifecycle-scratch",
  ]);
  assert.deepEqual(selectContractSuites(["key-bus"], { assertContracts: null }), []);
  assert.throws(
    () => selectContractSuites(["key-bus"], { assertContracts: true }),
    /no contract suite matches selected patches/,
  );
  assert.deepEqual(selectContractSuites([], { assertContracts: false }), []);
  assert.deepEqual(
    selectContractSuites(["lifecycle-bus", "scratch-bus"], { assertContracts: false }),
    [],
  );
});

test("simrun CLI argument parsing covers flags, equals forms, and positionals", () => {
  assert.deepEqual(parseCliArgs([]), {
    gccImage: null,
    studyDir: null,
    assertContracts: null,
    patches: [],
    help: false,
  });
  assert.deepEqual(
    parseCliArgs([
      "--study-dir",
      "/tmp/study",
      "--gcc-image=h8cc:latest",
      "--no-assert-contracts",
      "lifecycle-bus",
      "scratch-bus",
    ]),
    {
      gccImage: "h8cc:latest",
      studyDir: "/tmp/study",
      assertContracts: false,
      patches: ["lifecycle-bus", "scratch-bus"],
      help: false,
    },
  );
  assert.deepEqual(parseCliArgs(["--assert-contracts", "--study-dir=/opt/study", "key-bus"]), {
    gccImage: null,
    studyDir: "/opt/study",
    assertContracts: true,
    patches: ["key-bus"],
    help: false,
  });
  assert.throws(() => parseCliArgs(["--unknown-flag"]), /unrecognized argument/);
  assert.throws(() => parseCliArgs(["--study-dir"]), /requires a value/);
});

test("resolveRustSimDir honors FT891_SIM_DIR and study data/ft891-sim.toml pins", t => {
  const tmp = makeTempDir(t, "ft891-simdir-");
  const prevSimDir = process.env.FT891_SIM_DIR;
  const prevBackend = process.env.FT891_SIM_BACKEND;
  const prevXdg = process.env.XDG_CACHE_HOME;
  t.after(() => {
    if (prevSimDir === undefined) delete process.env.FT891_SIM_DIR;
    else process.env.FT891_SIM_DIR = prevSimDir;
    if (prevBackend === undefined) delete process.env.FT891_SIM_BACKEND;
    else process.env.FT891_SIM_BACKEND = prevBackend;
    if (prevXdg === undefined) delete process.env.XDG_CACHE_HOME;
    else process.env.XDG_CACHE_HOME = prevXdg;
  });

  // 1) Explicit FT891_SIM_DIR
  const customSim = join(tmp, "custom-sim");
  mkdirSync(customSim, { recursive: true });
  writeFileSync(join(customSim, "Cargo.toml"), "[workspace]\n", "utf8");
  process.env.FT891_SIM_DIR = customSim;
  delete process.env.FT891_SIM_BACKEND;
  assert.equal(resolveRustSimDir(null), realpathSync(customSim));

  // 2) Unsupported backend fails closed
  process.env.FT891_SIM_BACKEND = "c99";
  assert.throws(() => resolveRustSimDir(null), /unsupported FT891_SIM_BACKEND/);
  delete process.env.FT891_SIM_BACKEND;

  // 3) Pinned checkout resolved via study/data/ft891-sim.toml + XDG_CACHE_HOME
  delete process.env.FT891_SIM_DIR;
  const rev = "a".repeat(40);
  const studyDir = join(tmp, "study-root", "ft-891-firmware-study");
  mkdirSync(join(studyDir, "data"), { recursive: true });
  writeFileSync(
    join(studyDir, "data", "ft891-sim.toml"),
    `repo = "https://github.com/rwjblue/ft891-sim.git"\nrev = "${rev}"\n`,
    "utf8",
  );
  const xdg = join(tmp, "xdg");
  const cachedSim = join(xdg, "ft891-sim", rev);
  mkdirSync(cachedSim, { recursive: true });
  writeFileSync(join(cachedSim, "Cargo.toml"), "[workspace]\n", "utf8");
  process.env.XDG_CACHE_HOME = xdg;
  assert.equal(resolveRustSimDir(studyDir), realpathSync(cachedSim));

  // 4) Prebuilt @rwjblue/ft891-sim binaries and N-API addon resolve without FT891_SIM_DIR
  const prevH8Sim = process.env.H8_SIM;
  const prevNapi = process.env.FT891_SIM_NAPI_PATH;
  const prevBinDir = process.env.FT891_SIM_BIN_DIR;
  delete process.env.H8_SIM;
  delete process.env.FT891_SIM_NAPI_PATH;
  delete process.env.FT891_SIM_BIN_DIR;
  try {
    assert.match(simBinary(null), /@rwjblue\/ft891-sim-.*h8sx-elf-run/);
    assert.match(buildNapiAddon(), /@rwjblue\/ft891-sim-.*ft891sim\.node$/);
    assert.match(buildC674xCall(), /@rwjblue\/ft891-sim-.*c674x-call/);
  } finally {
    if (prevH8Sim === undefined) delete process.env.H8_SIM;
    else process.env.H8_SIM = prevH8Sim;
    if (prevNapi === undefined) delete process.env.FT891_SIM_NAPI_PATH;
    else process.env.FT891_SIM_NAPI_PATH = prevNapi;
    if (prevBinDir === undefined) delete process.env.FT891_SIM_BIN_DIR;
    else process.env.FT891_SIM_BIN_DIR = prevBinDir;
  }
});

test("splitCatCommands and runPacedCat pace multi-command CAT strings one slot at a time", () => {
  assert.deepEqual(splitCatCommands(""), []);
  assert.deepEqual(splitCatCommands("FA;"), ["FA;"]);
  assert.deepEqual(splitCatCommands("FA013880000;MD02;"), ["FA013880000;", "MD02;"]);
  assert.deepEqual(splitCatCommands("FA013880000;MD02"), ["FA013880000;", "MD02"]);

  // Single command preserves exact single catWrite + waitMs call.
  const singleEvents: string[] = [];
  const singleReply = runPacedCat(
    {
      catWrite(data) {
        singleEvents.push(`w:${String(data)}`);
        return String(data).length;
      },
      stepMs(ms) {
        singleEvents.push(`s:${ms}`);
      },
      catRead() {
        return Uint8Array.from(Buffer.from("FA014200000;", "ascii"));
      },
    },
    "FA;",
    { waitMs: 120 },
  );
  assert.equal(singleReply, "FA014200000;");
  assert.deepEqual(singleEvents, ["w:FA;", "s:120"]);

  // Multi-command strings step between each `;`-terminated command and
  // concatenate replies in order.
  const multiEvents: string[] = [];
  const replies = ["FA014200000;", "MD02;", "PC050;"];
  let idx = 0;
  const multiReply = runPacedCat(
    {
      catWrite(data) {
        multiEvents.push(`w:${String(data)}`);
        return String(data).length;
      },
      stepMs(ms) {
        multiEvents.push(`s:${ms}`);
      },
      catRead() {
        const next = replies[idx++];
        return next ? Uint8Array.from(Buffer.from(next, "ascii")) : new Uint8Array(0);
      },
    },
    "FA;MD0;PC;",
    { waitMs: 200 },
  );
  assert.equal(multiReply, "FA014200000;MD02;PC050;");
  assert.deepEqual(multiEvents, ["w:FA;", "s:30", "w:MD0;", "s:30", "w:PC;", "s:200"]);
});
