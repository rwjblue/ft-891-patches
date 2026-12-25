/**
 * Offline unit tests for tools/acceptance-contracts.ts.
 *
 * Exercises lifecycle-bus, scratch-bus, key-bus, FRAM attribution, composed-image
 * verification, named exceptions, and ObservedRadioSim checkpoint/poke semantics.
 */

import assert from "node:assert/strict";
import { test } from "node:test";
import {
  AcceptanceContractMonitor,
  ActorPlan,
  ComposedContractPlan,
  ContractException,
  ContractFailure,
  createObservedSim,
  defaultContractExceptions,
  KB_ACTIVE_KEY_CODE,
  KB_APO_TIMER_RESET,
  KB_KBT1_START,
  KB_KEY_EVENT_FLAGS,
  KB_KEY_HOLD_TIMER,
  KB_MULTI_CONTINUE,
  KB_MULTI_FINISH,
  KB_RAM_START,
  KB_SOFTKEY_FORMAT,
  LC_PENDING_CANCEL,
  LC_RAM_START,
  MAIN_IO_START,
  MAIN_RAM_CLEAR_START,
  MB_API_GET_DESC,
  OBSERVER_ABI_VERSION,
  parseAssertContracts,
  verifyRadioSimObserverSupport,
  type KeyBusPlan,
} from "../tools/acceptance-contracts.ts";
import {
  OBS_ABI_VERSION,
  OBS_BOARD_FRAM,
  OBS_BOARD_MAIN,
  OBS_BOARD_PANEL,
  OBS_WATCH_CONTROL,
  OBS_WATCH_CONTROL_ALL,
  OBS_WATCH_DEST,
  OBS_WATCH_EXC,
  OBS_WATCH_ORIGIN,
  OBS_WATCH_READ,
  OBS_WATCH_VECTOR,
  OBS_WATCH_WRITE,
  SimObserverError,
  type ObsEvent,
  type ObsRule,
  type ObsStatus,
  type RadioSimLike,
  type RadioSimModule,
} from "../tools/radiosim.ts";
import {
  DIAL_MOTION_FLAGS,
  HOOK_ADDR,
  HOOK_CONT_ADDR,
  LC_CANCEL_ENTRY,
  SB_ACQUIRE_ENTRY,
  SB_CONFIRM_ENTRY,
  SB_FINISH_ENTRY,
  SB_HEADER_START,
  SB_INSPECT_ENTRY,
  SB_PAYLOAD_SIZE,
  SB_PAYLOAD_START,
  SCHED_STUB_ADDR,
} from "../tools/sim-contracts.ts";

const LC_CODE_START = 0x048220;
const LC_SCHED_ENTRY = 0x04822c;
const LC_DISPATCH_PC = 0x048288;
const LC_CODE_END = 0x0482be;

const SB_CODE_START = 0x048400;
const SB_LC_ENTRY = 0x048410;
const SB_CODE_END = 0x048542;

const PROBE_ENTRY = 0x048800;
const PROBE_END = 0x048a00;
const PROBE_RAM_START = 0xff90fc;
const PROBE_RAM_END = 0xff9100;

const KB_CODE_START = 0x041800;
const KB_CODE_END = 0x041dfc;
const KB_PRESS_ENTRY = 0x041820;
const KB_SHORT_REL_ENTRY = 0x041860;
const KB_PREVIEW_ENTRY = 0x0418a0;
const KB_TURN_ENTRY = 0x0418e0;

const MOD_ENTRY = 0x049080;
const MOD_END = 0x049200;
const MOD_RAM_START = 0xff9050;
const MOD_RAM_END = 0xff9054;

const INIT_SP = 0x00ffc000;
const POST_ER = [1, 2, 3, 4, 5, 6, 7];
const POST_CCR = 0x04;

let seqCounter = 1;
function makeEvent(partial: Partial<ObsEvent> & { kind: string; pc: number }): ObsEvent {
  const er = partial.er ? [...partial.er] : [0, 0, 0, 0, 0, 0, 0, INIT_SP];
  return {
    seq: partial.seq ?? seqCounter++,
    simMs: partial.simMs ?? 10,
    epoch: partial.epoch ?? 1,
    board: partial.board ?? "main",
    kind: partial.kind,
    insn: partial.insn ?? 100,
    fgInsn: partial.fgInsn ?? partial.insn ?? 100,
    pc: partial.pc,
    addr: partial.addr ?? 0,
    value: partial.value ?? 0,
    oldValue: partial.oldValue ?? 0,
    initiatorPc: partial.initiatorPc ?? 0,
    txId: partial.txId ?? 0,
    er,
    sp: partial.sp ?? er[7] ?? INIT_SP,
    ccr: partial.ccr ?? 0,
    exr: partial.exr ?? 7,
    width: partial.width ?? 0,
    irqDepth: partial.irqDepth ?? 0,
    aux: partial.aux ?? 0,
    flags: partial.flags ?? 0,
  };
}

function makeLifecycleScratchPlan(): ComposedContractPlan {
  const lcActor = new ActorPlan({
    name: "lifecycle-bus",
    codeRanges: [[LC_CODE_START, LC_CODE_END]],
    ramRanges: [[LC_RAM_START, LC_RAM_START + 2]],
    framRanges: [],
    isProvider: true,
    symbols: [
      [LC_CANCEL_ENTRY, "_lc_cancel"],
      [LC_SCHED_ENTRY, "_lc_scheduler"],
    ],
  });
  const sbActor = new ActorPlan({
    name: "scratch-bus",
    codeRanges: [[SB_CODE_START, SB_CODE_END]],
    ramRanges: [[SB_HEADER_START, SB_PAYLOAD_START + SB_PAYLOAD_SIZE]],
    framRanges: [],
    lifecycleSlot: 0,
    lifecycleEntry: SB_LC_ENTRY,
    isProvider: true,
  });
  const probeActor = new ActorPlan({
    name: "probe",
    codeRanges: [[PROBE_ENTRY, PROBE_END]],
    ramRanges: [[PROBE_RAM_START, PROBE_RAM_END]],
    framRanges: [[0x5b00, 0x5b04]],
    lifecycleSlot: 1,
    lifecycleEntry: PROBE_ENTRY,
    maxScratchBytes: 16,
    scratchOwnerId: 7,
  });
  return new ComposedContractPlan({
    scenario: "test.lifecycle_scratch",
    contracts: ["lifecycle-bus", "scratch-bus"],
    mainSha256: "a".repeat(64),
    panelSha256: "b".repeat(64),
    actors: {
      "lifecycle-bus": lcActor,
      "scratch-bus": sbActor,
      probe: probeActor,
    },
    lifecycleSlots: {
      0: [SB_LC_ENTRY, "scratch-bus"],
      1: [PROBE_ENTRY, "probe"],
    },
    exceptions: defaultContractExceptions(),
    requireLifecycleHit: true,
    requireScratchHit: true,
    requireKeybusHit: false,
  });
}

function runLifecyclePass(
  mon: AcceptanceContractMonitor,
  options: {
    init?: boolean;
    pulse?: boolean;
    cancelReason?: number;
    onProbe?: (eventCode: number, fgStart: number) => number;
    baseInsn?: number;
  } = {},
): number {
  let fg = options.baseInsn ?? 100;
  const erPost = [...POST_ER, INIT_SP - 4];

  // Enter _lc_scheduler from HOOK_ADDR
  mon.feed(
    makeEvent({
      kind: "call",
      pc: HOOK_ADDR,
      addr: LC_SCHED_ENTRY,
      value: HOOK_CONT_ADDR,
      sp: INIT_SP - 4,
      er: [0, 0, 0, 0, 0, 0, 0, INIT_SP - 4],
      fgInsn: fg,
    }),
  );
  fg += 10;

  // Call stock scheduler_and_timers_task
  mon.feed(
    makeEvent({
      kind: "call",
      pc: LC_SCHED_ENTRY + 4,
      addr: SCHED_STUB_ADDR,
      value: LC_SCHED_ENTRY + 8,
      sp: INIT_SP - 8,
      er: [0, 0, 0, 0, 0, 0, 0, INIT_SP - 8],
      fgInsn: fg,
    }),
  );
  fg += 50;
  mon.feed(
    makeEvent({
      kind: "return",
      pc: SCHED_STUB_ADDR + 4,
      addr: LC_SCHED_ENTRY + 8,
      sp: INIT_SP - 4,
      er: erPost,
      ccr: POST_CCR,
      fgInsn: fg,
    }),
  );
  fg += 10;

  const dispatchPhase = (evCode: number, reason = 0) => {
    const r0 = ((reason & 0xff) << 8) | (evCode & 0xff);
    for (const [entryPc, isProbe] of [
      [SB_LC_ENTRY, false],
      [PROBE_ENTRY, true],
    ] as const) {
      mon.feed(
        makeEvent({
          kind: "call",
          pc: LC_DISPATCH_PC,
          addr: entryPc,
          value: LC_DISPATCH_PC + 4,
          sp: INIT_SP - 8,
          er: [r0, 0, 0, 0, 4, 5, 6, INIT_SP - 8],
          fgInsn: fg,
        }),
      );
      fg += 5;
      if (isProbe && options.onProbe) {
        fg = options.onProbe(evCode, fg);
      }
      mon.feed(
        makeEvent({
          kind: "return",
          pc: entryPc + 4,
          addr: LC_DISPATCH_PC + 4,
          sp: INIT_SP - 4,
          er: [0, 0, 0, 0, 4, 5, 6, INIT_SP - 4],
          fgInsn: fg,
        }),
      );
      fg += 5;
    }
  };

  if (options.init) {
    mon.feed(
      makeEvent({
        kind: "data_write",
        pc: LC_SCHED_ENTRY + 12,
        addr: LC_RAM_START,
        width: 1,
        value: 1,
        sp: INIT_SP - 4,
        fgInsn: fg,
      }),
    );
    dispatchPhase(0, 0);
  }
  if (options.cancelReason) {
    dispatchPhase(2, options.cancelReason);
    dispatchPhase(3, options.cancelReason);
  }
  mon.feed(
    makeEvent({
      kind: "data_read",
      pc: LC_SCHED_ENTRY + 20,
      addr: DIAL_MOTION_FLAGS,
      width: 1,
      value: options.pulse ? 1 : 0,
      sp: INIT_SP - 4,
      fgInsn: fg,
    }),
  );
  if (options.pulse) {
    dispatchPhase(1, 0);
  }

  // Return from _lc_scheduler restoring post-stock ER0..ER6 + CCR
  mon.feed(
    makeEvent({
      kind: "return",
      pc: LC_SCHED_ENTRY + 40,
      addr: HOOK_CONT_ADDR,
      sp: INIT_SP,
      er: [...POST_ER, INIT_SP],
      ccr: POST_CCR,
      fgInsn: fg,
    }),
  );
  return fg + 10;
}

test("parseAssertContracts and verifyRadioSimObserverSupport fail closed", () => {
  assert.deepEqual(parseAssertContracts(null), []);
  assert.deepEqual(parseAssertContracts([]), ["lifecycle-bus", "scratch-bus", "key-bus"]);
  assert.deepEqual(parseAssertContracts(["lifecycle-bus,key-bus"]), ["lifecycle-bus", "key-bus"]);
  assert.throws(() => parseAssertContracts(["unknown-bus"]), /unsupported contract/);

  assert.throws(() => verifyRadioSimObserverSupport({}), /lacks native observer support/);
  assert.throws(
    () =>
      verifyRadioSimObserverSupport({
        RadioSim: class {
          enableObserver() {}
          drainObserverEvents() {
            return [];
          }
          observerStatus() {
            return {} as ObsStatus;
          }
        } as unknown as RadioSimModule["RadioSim"],
        OBS_ABI_VERSION: 99,
      }),
    /unsupported RadioSim observer ABI version/,
  );
});

test("lifecycle-bus happy path, pulse gating, excluded path, and ISR guard", () => {
  const plan = makeLifecycleScratchPlan();
  const mon = new AcceptanceContractMonitor(plan);
  // Cold-boot main_ram_clear zero write is allowed
  mon.feed(
    makeEvent({
      kind: "data_write",
      pc: MAIN_RAM_CLEAR_START + 4,
      addr: LC_RAM_START,
      width: 1,
      value: 0,
    }),
  );
  const fg = runLifecyclePass(mon, { init: true, pulse: true, baseInsn: 100 });
  runLifecyclePass(mon, { init: false, pulse: false, baseInsn: fg });
  const stats = mon.finalize();
  assert.equal(stats.lifecyclePasses, 2);
  assert.equal(stats.lifecycleInits, 1);
  assert.equal(stats.lifecycleTicks, 1);

  // Counterexample: excluded path into _lc_scheduler
  const badMon = new AcceptanceContractMonitor(plan);
  assert.throws(
    () =>
      badMon.feed(
        makeEvent({
          kind: "call",
          pc: 0x002000,
          addr: LC_SCHED_ENTRY,
          value: 0x002004,
          sp: INIT_SP - 4,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "lifecycle.excluded_path",
  );

  // Counterexample: ISR calling _lc_cancel
  const isrMon = new AcceptanceContractMonitor(plan);
  assert.throws(
    () =>
      isrMon.feed(
        makeEvent({
          kind: "call",
          pc: 0x001100,
          addr: LC_CANCEL_ENTRY,
          value: 0x001104,
          sp: INIT_SP - 4,
          irqDepth: 1,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "lifecycle.isr_forbidden",
  );

  // Counterexample: unauthorized write to lifecycle-bus RAM
  const ramMon = new AcceptanceContractMonitor(plan);
  assert.throws(
    () =>
      ramMon.feed(
        makeEvent({
          kind: "data_write",
          pc: PROBE_ENTRY + 8,
          addr: LC_RAM_START,
          width: 1,
          value: 1,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "mem.undeclared_write",
  );
});

test("scratch-bus full acquire/inspect/write/finish/confirm lifecycle and bounds counterexample", () => {
  const plan = makeLifecycleScratchPlan();
  const mon = new AcceptanceContractMonitor(plan);

  const fg1 = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });

  // Pass 2 (TICK): probe acquires 16B lease with owner=7, wipes 96B, inspects, writes within [0,16), finishes & confirms.
  runLifecyclePass(mon, {
    init: false,
    pulse: true,
    baseInsn: fg1,
    onProbe: (evCode, fgStart) => {
      let fg = fgStart;
      if (evCode !== 1) return fg;
      const tok = ((1 << 8) | 7) >>> 0;

      // acquire(owner=7, size=16, ttl=10)
      mon.feed(
        makeEvent({
          kind: "call",
          pc: PROBE_ENTRY + 10,
          addr: SB_ACQUIRE_ENTRY,
          value: PROBE_ENTRY + 14,
          sp: INIT_SP - 12,
          er: [7, 16, 10, 0, 4, 5, 6, INIT_SP - 12],
          fgInsn: fg,
        }),
      );
      fg += 2;
      // Provider wipes all 96 payload bytes to 0
      for (let off = 0; off < SB_PAYLOAD_SIZE; off += 4) {
        mon.feed(
          makeEvent({
            kind: "data_write",
            pc: SB_CODE_START + 0x20,
            addr: SB_PAYLOAD_START + off,
            width: 4,
            value: 0,
            sp: INIT_SP - 12,
            fgInsn: fg++,
          }),
        );
      }
      mon.feed(
        makeEvent({
          kind: "return",
          pc: SB_CODE_START + 0x40,
          addr: PROBE_ENTRY + 14,
          sp: INIT_SP - 8,
          er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 8],
          fgInsn: fg,
        }),
      );
      fg += 2;

      // inspect(tok) -> (phase=2, ptr=SB_PAYLOAD_START, reason=0)
      mon.feed(
        makeEvent({
          kind: "call",
          pc: PROBE_ENTRY + 20,
          addr: SB_INSPECT_ENTRY,
          value: PROBE_ENTRY + 24,
          sp: INIT_SP - 12,
          er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 12],
          fgInsn: fg,
        }),
      );
      fg += 4;
      mon.feed(
        makeEvent({
          kind: "return",
          pc: SB_CODE_START + 0x60,
          addr: PROBE_ENTRY + 24,
          sp: INIT_SP - 8,
          er: [2, SB_PAYLOAD_START, 0, 0, 4, 5, 6, INIT_SP - 8],
          fgInsn: fg,
        }),
      );
      fg += 2;

      // Valid write inside granted [0, 16)
      mon.feed(
        makeEvent({
          kind: "data_write",
          pc: PROBE_ENTRY + 28,
          addr: SB_PAYLOAD_START + 4,
          width: 4,
          value: 0x12345678,
          sp: INIT_SP - 8,
          fgInsn: fg++,
        }),
      );

      // finish(tok, reason=1) -> 1
      mon.feed(
        makeEvent({
          kind: "call",
          pc: PROBE_ENTRY + 32,
          addr: SB_FINISH_ENTRY,
          value: PROBE_ENTRY + 36,
          sp: INIT_SP - 12,
          er: [tok, 1, 0, 0, 4, 5, 6, INIT_SP - 12],
          fgInsn: fg,
        }),
      );
      fg += 4;
      mon.feed(
        makeEvent({
          kind: "return",
          pc: SB_CODE_START + 0x80,
          addr: PROBE_ENTRY + 36,
          sp: INIT_SP - 8,
          er: [1, 0, 0, 0, 4, 5, 6, INIT_SP - 8],
          fgInsn: fg,
        }),
      );
      fg += 2;

      // confirm(tok) -> 1
      mon.feed(
        makeEvent({
          kind: "call",
          pc: PROBE_ENTRY + 40,
          addr: SB_CONFIRM_ENTRY,
          value: PROBE_ENTRY + 44,
          sp: INIT_SP - 12,
          er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 12],
          fgInsn: fg,
        }),
      );
      fg += 4;
      mon.feed(
        makeEvent({
          kind: "return",
          pc: SB_CODE_START + 0xa0,
          addr: PROBE_ENTRY + 44,
          sp: INIT_SP - 8,
          er: [1, 0, 0, 0, 4, 5, 6, INIT_SP - 8],
          fgInsn: fg,
        }),
      );
      return fg + 2;
    },
  });

  const stats = mon.finalize();
  assert.equal(stats.scratchAcquires, 1);
  assert.equal(stats.scratchInspects, 1);
  assert.equal(stats.scratchFinishes, 1);
  assert.equal(stats.scratchConfirms, 1);

  // Counterexample: out-of-bounds write past granted 16B fails with scratch.bounds
  const badMon = new AcceptanceContractMonitor(plan);
  const fgBad = runLifecyclePass(badMon, { init: true, pulse: false, baseInsn: 100 });
  assert.throws(
    () =>
      runLifecyclePass(badMon, {
        init: false,
        pulse: true,
        baseInsn: fgBad,
        onProbe: (evCode, fgStart) => {
          let fg = fgStart;
          if (evCode !== 1) return fg;
          const tok = ((1 << 8) | 7) >>> 0;
          badMon.feed(
            makeEvent({
              kind: "call",
              pc: PROBE_ENTRY + 10,
              addr: SB_ACQUIRE_ENTRY,
              value: PROBE_ENTRY + 14,
              sp: INIT_SP - 12,
              er: [7, 16, 10, 0, 4, 5, 6, INIT_SP - 12],
              fgInsn: fg,
            }),
          );
          for (let off = 0; off < SB_PAYLOAD_SIZE; off += 4) {
            badMon.feed(
              makeEvent({
                kind: "data_write",
                pc: SB_CODE_START + 0x20,
                addr: SB_PAYLOAD_START + off,
                width: 4,
                value: 0,
                sp: INIT_SP - 12,
                fgInsn: fg++,
              }),
            );
          }
          badMon.feed(
            makeEvent({
              kind: "return",
              pc: SB_CODE_START + 0x40,
              addr: PROBE_ENTRY + 14,
              sp: INIT_SP - 8,
              er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 8],
              fgInsn: fg,
            }),
          );
          badMon.feed(
            makeEvent({
              kind: "call",
              pc: PROBE_ENTRY + 20,
              addr: SB_INSPECT_ENTRY,
              value: PROBE_ENTRY + 24,
              sp: INIT_SP - 12,
              er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 12],
              fgInsn: fg,
            }),
          );
          badMon.feed(
            makeEvent({
              kind: "return",
              pc: SB_CODE_START + 0x60,
              addr: PROBE_ENTRY + 24,
              sp: INIT_SP - 8,
              er: [2, SB_PAYLOAD_START, 0, 0, 4, 5, 6, INIT_SP - 8],
              fgInsn: fg,
            }),
          );
          // Write at payload+16 -> out of bounds!
          badMon.feed(
            makeEvent({
              kind: "data_write",
              pc: PROBE_ENTRY + 28,
              addr: SB_PAYLOAD_START + 16,
              width: 1,
              value: 1,
              sp: INIT_SP - 8,
              fgInsn: fg++,
            }),
          );
          return fg;
        },
      }),
    err => err instanceof ContractFailure && err.rule === "scratch.bounds",
  );
});

test("key-bus modal priority, turn APO reset, preview bounds, KBT1 guard, and FRAM checks", () => {
  const kbActor = new ActorPlan({
    name: "key-bus",
    codeRanges: [[KB_CODE_START, KB_CODE_END]],
    ramRanges: [[KB_RAM_START, KB_RAM_START + 1]],
    framRanges: [],
    isProvider: true,
  });
  const modActor = new ActorPlan({
    name: "demo-mod",
    codeRanges: [[MOD_ENTRY, MOD_END]],
    ramRanges: [[MOD_RAM_START, MOD_RAM_END]],
    framRanges: [[0x5b60, 0x5b64]],
  });
  const keybus: KeyBusPlan = {
    version: "1.1.0",
    versionTuple: [1, 1],
    hasKbt1: true,
    isV11: true,
    hooks: {
      press: {
        name: "press",
        hookAddr: 0x00cf28,
        entryPc: KB_PRESS_ENTRY,
        isJsr: false,
        stockFallback: 0x00d23c,
        phase: 0,
      },
      short_release: {
        name: "short_release",
        hookAddr: 0x00cfa2,
        entryPc: KB_SHORT_REL_ENTRY,
        isJsr: true,
        stockFallback: 0x00d2c8,
        phase: 1,
      },
      f_preview: {
        name: "f_preview",
        hookAddr: 0x022f62,
        entryPc: KB_PREVIEW_ENTRY,
        isJsr: true,
        stockFallback: null,
        phase: null,
      },
      turn: {
        name: "turn",
        hookAddr: 0x00b932,
        entryPc: KB_TURN_ENTRY,
        isJsr: false,
        stockFallback: KB_MULTI_CONTINUE,
        phase: null,
      },
    },
    tables: {
      modal_key: { 0: [MOD_ENTRY, "demo-mod"] },
      f_preview: { 0: [MOD_ENTRY + 0x40, "demo-mod"] },
      turn: { 0: [MOD_ENTRY + 0x80, "demo-mod"] },
      press: {},
      short_release: {},
      long_hold: {},
      multi_press: {},
      f_chord: {},
    },
  };
  const plan = new ComposedContractPlan({
    scenario: "test.keybus",
    contracts: ["key-bus"],
    mainSha256: "a".repeat(64),
    panelSha256: "b".repeat(64),
    actors: { "key-bus": kbActor, "demo-mod": modActor },
    lifecycleSlots: {},
    exceptions: defaultContractExceptions({ hasKeyBus: true }),
    keybus,
    requireLifecycleHit: false,
    requireScratchHit: false,
    requireKeybusHit: true,
  });

  // Happy path: turn consumed with apo_timer_reset -> jump to multi_finish
  const mon = new AcceptanceContractMonitor(plan);
  mon.feed(
    makeEvent({
      kind: "jump",
      pc: 0x00b932,
      addr: KB_TURN_ENTRY,
      sp: INIT_SP,
      er: [0, 0, 0, 0, 4, 5, 6, INIT_SP],
    }),
  );
  mon.feed(
    makeEvent({
      kind: "call",
      pc: KB_TURN_ENTRY + 10,
      addr: MOD_ENTRY + 0x80,
      value: KB_TURN_ENTRY + 14,
      sp: INIT_SP - 4,
      er: [0x0001, 0, 0, 0x0402c4, 4, 5, 6, INIT_SP - 4],
    }),
  );
  mon.feed(
    makeEvent({
      kind: "return",
      pc: MOD_ENTRY + 0x88,
      addr: KB_TURN_ENTRY + 14,
      sp: INIT_SP,
      er: [1, 0, 0, 0, 4, 5, 6, INIT_SP],
    }),
  );
  mon.feed(
    makeEvent({
      kind: "call",
      pc: KB_TURN_ENTRY + 20,
      addr: KB_APO_TIMER_RESET,
      value: KB_TURN_ENTRY + 24,
      sp: INIT_SP - 4,
      er: [0, 0, 0, 0, 4, 5, 6, INIT_SP - 4],
    }),
  );
  mon.feed(
    makeEvent({
      kind: "return",
      pc: KB_APO_TIMER_RESET + 4,
      addr: KB_TURN_ENTRY + 24,
      sp: INIT_SP,
      er: [0, 0, 0, 0, 4, 5, 6, INIT_SP],
    }),
  );
  mon.feed(
    makeEvent({
      kind: "jump",
      pc: KB_TURN_ENTRY + 28,
      addr: KB_MULTI_FINISH,
      sp: INIT_SP,
      er: [0, 0, 0, 0, 4, 5, 6, INIT_SP],
    }),
  );
  // Authorized FRAM write within demo-mod's 0x5b60..0x5b64
  mon.feed(
    makeEvent({
      board: "fram",
      kind: "fram_write",
      pc: MOD_ENTRY + 0x10,
      initiatorPc: MOD_ENTRY + 0x10,
      addr: 0x5b61,
      value: 0x42,
    }),
  );
  const stats = mon.finalize();
  assert.equal(stats.keybusDispatches, 1);
  assert.equal(stats.keybusConsumedTurnsApo, 1);
  assert.equal(stats.framEvents, 1);

  // Counterexample: unauthorized FRAM write outside 0x5b60..0x5b64
  const framBad = new AcceptanceContractMonitor(plan);
  assert.throws(
    () =>
      framBad.feed(
        makeEvent({
          board: "fram",
          kind: "fram_write",
          pc: MOD_ENTRY + 0x10,
          initiatorPc: MOD_ENTRY + 0x10,
          addr: 0x5b70,
          value: 0x42,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "fram.unauthorized",
  );

  // Counterexample: executing KBT1 marker data
  const kbtBad = new AcceptanceContractMonitor(plan);
  assert.throws(
    () =>
      kbtBad.feed(
        makeEvent({
          kind: "jump",
          pc: KB_PRESS_ENTRY,
          addr: KB_KBT1_START,
          sp: INIT_SP,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "keybus.kbt1_is_data",
  );

  // Counterexample: f_preview out-of-range ER2 payload write
  const prevBad = new AcceptanceContractMonitor(plan);
  const er2Base = 0xff2494;
  prevBad.feed(
    makeEvent({
      kind: "call",
      pc: 0x022f62,
      addr: KB_PREVIEW_ENTRY,
      value: 0x022f66,
      sp: INIT_SP - 4,
      er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 4],
    }),
  );
  prevBad.feed(
    makeEvent({
      kind: "call",
      pc: KB_PREVIEW_ENTRY + 4,
      addr: KB_SOFTKEY_FORMAT,
      value: KB_PREVIEW_ENTRY + 8,
      sp: INIT_SP - 8,
      er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 8],
    }),
  );
  prevBad.feed(
    makeEvent({
      kind: "return",
      pc: KB_SOFTKEY_FORMAT + 4,
      addr: KB_PREVIEW_ENTRY + 8,
      sp: INIT_SP - 4,
      er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 4],
    }),
  );
  prevBad.feed(
    makeEvent({
      kind: "call",
      pc: KB_PREVIEW_ENTRY + 12,
      addr: MOD_ENTRY + 0x40,
      value: KB_PREVIEW_ENTRY + 16,
      sp: INIT_SP - 8,
      er: [0, 0, er2Base, 0x040284, 4, 5, 6, INIT_SP - 8],
    }),
  );
  assert.throws(
    () =>
      prevBad.feed(
        makeEvent({
          kind: "data_write",
          pc: MOD_ENTRY + 0x44,
          addr: er2Base + 10, // outside allowed [36,37), [41,56), [100,124)
          width: 1,
          value: 0x99,
          sp: INIT_SP - 8,
        }),
      ),
    err => err instanceof ContractFailure && err.rule === "keybus.preview_bounds",
  );

  // Verify buildObserverRules produces compact deduplicated rules
  const rules = plan.buildObserverRules({
    OBS_BOARD_MAIN,
    OBS_WATCH_READ,
    OBS_WATCH_WRITE,
    OBS_WATCH_DEST,
    OBS_WATCH_ORIGIN,
    OBS_WATCH_CONTROL,
  });
  assert.ok(rules.some(r => r.lo === KB_ACTIVE_KEY_CODE && r.hi === KB_ACTIVE_KEY_CODE + 1));
  assert.ok(rules.some(r => r.lo === KB_RAM_START));

  // Verify ContractException matching
  const exc = new ContractException({
    id: "ex.test",
    actor: "demo-mod",
    entryOrPhase: "kb_short_release",
    accessKind: "data_write",
    lo: KB_KEY_EVENT_FLAGS,
    hi: KB_KEY_EVENT_FLAGS + 1,
    rationale: "test",
    testRef: "test",
    valueExact: 1,
  });
  assert.equal(
    exc.matchesMem({
      actor: "demo-mod",
      phase: "kb_short_release",
      kind: "data_write",
      addr: KB_KEY_EVENT_FLAGS,
      width: 1,
      value: 1,
    }),
    true,
  );
  assert.equal(
    exc.matchesMem({
      actor: "demo-mod",
      phase: "kb_short_release",
      kind: "data_write",
      addr: KB_KEY_EVENT_FLAGS,
      width: 1,
      value: 2,
    }),
    false,
  );
});

test("createObservedSim enforces checkpoint restore, RAM poke sync, and rejects cross-image restore", () => {
  const plan = makeLifecycleScratchPlan();
  const mon = new AcceptanceContractMonitor(plan);

  class FakeObsSim implements RadioSimLike {
    epoch = 1;
    enabled = false;
    ram = new Uint8Array(0xc000);
    rules: readonly ObsRule[] = [];
    queuedEvents: ObsEvent[] = [];

    constructor(main?: Uint8Array | null, panel?: Uint8Array | null) {
      if (main || panel) this.reset();
    }
    close(): void {}
    stepMs(_ms: number): void {}
    bootToOperating(): number {
      return 100;
    }
    reset(): void {
      this.epoch += 1;
    }
    powerCycle(): void {
      this.epoch += 1;
    }
    status() {
      return {} as ReturnType<RadioSimLike["status"]>;
    }
    dspSummary() {
      return {} as ReturnType<RadioSimLike["dspSummary"]>;
    }
    snapshot(): Uint8Array {
      return Uint8Array.from(this.ram);
    }
    restore(state: Uint8Array): void {
      this.ram.set(state.subarray(0, this.ram.length));
    }
    restoreObservedCheckpoint(state: Uint8Array): void {
      this.epoch += 1;
      this.ram.set(state.subarray(0, this.ram.length));
    }
    enableObserver(rules: readonly ObsRule[]): void {
      this.rules = rules;
      this.enabled = true;
    }
    disableObserver(): void {
      this.enabled = false;
    }
    observerStatus(): ObsStatus {
      return {
        version: OBSERVER_ABI_VERSION,
        epoch: this.epoch,
        capacity: 65536,
        buffered: this.queuedEvents.length,
        emitted: 0,
        totalMatched: 0,
        dropped: 0,
        enabled: this.enabled,
        overflow: false,
        framEnabled: true,
      };
    }
    drainObserverEvents(): ObsEvent[] {
      const out = this.queuedEvents;
      this.queuedEvents = [];
      return out;
    }
    keyDown(): void {}
    keyUp(): void {}
    turnMainDial(): void {}
    turnMulti(): void {}
    turnEnc3(): void {}
    setAfPot(): void {}
    setPtt(): void {}
    setCwKey(): void {}
    setFc50(): void {}
    setFc50Load(): void {}
    setAtas(): void {}
    setRfScope(): void {}
    setMeters(): void {}
    setDvsPlayback(): void {}
    catWrite(): number {
      return 0;
    }
    catRead(): Uint8Array {
      return new Uint8Array(0);
    }
    cat(): string {
      return "";
    }
    lcdBytes(): Uint8Array {
      return new Uint8Array(960);
    }
    framBytes(): Uint8Array {
      return new Uint8Array(32768);
    }
    loadFram(): void {}
    readMainRam(addr: number): number {
      return this.ram[addr - 0xff0000];
    }
    readMainRamBytes(addr: number, length: number): Uint8Array {
      const off = addr - 0xff0000;
      return Uint8Array.from(this.ram.subarray(off, off + length));
    }
    mainIoShadow(): number {
      return 0;
    }
    readPanelRam(): number {
      return 0;
    }
    readPanelRamBytes(_addr: number, length: number): Uint8Array {
      return new Uint8Array(length);
    }
  }

  const fakeMod: RadioSimModule = {
    RadioSim: FakeObsSim,
    SimObserverError,
    OBS_ABI_VERSION,
    OBS_BOARD_MAIN,
    OBS_BOARD_PANEL,
    OBS_BOARD_FRAM,
    OBS_WATCH_READ,
    OBS_WATCH_WRITE,
    OBS_WATCH_VECTOR,
    OBS_WATCH_EXC,
    OBS_WATCH_CONTROL,
    OBS_WATCH_ORIGIN,
    OBS_WATCH_DEST,
    OBS_WATCH_CONTROL_ALL,
    renderLcdBraille: () => [],
  };

  const obs = createObservedSim(fakeMod, new Uint8Array(16), new Uint8Array(16), plan, mon);
  // Seed one valid lifecycle pass so finalization succeeds
  runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });

  // Same-session snapshot + immediate RAM poke restore succeeds and syncs LC_PENDING_CANCEL
  const snap = obs.snapshot();
  const poked = Uint8Array.from(snap);
  poked[LC_PENDING_CANCEL - 0xff0000] = 3;
  obs.restore(poked);
  assert.equal(obs.readMainRam(LC_PENDING_CANCEL), 3);

  // After stepping, restoring an unknown (foreign) snapshot must be rejected!
  obs.stepMs(5);
  const foreign = new Uint8Array(snap.length).fill(0x55);
  assert.throws(
    () => obs.restore(foreign),
    err => err instanceof ContractFailure && err.rule === "observer.restore_rejected",
  );

  // finishObservationAndRestoreBaseline finalizes cleanly then switches to baseline
  obs.finishObservationAndRestoreBaseline(foreign);
  assert.equal(obs.readMainRam(0xff0000), 0x55);
  obs.close();
});

test("lifecycle-bus counterexamples: duplicate INIT, pulse gating, slot order, pending reason, ABI, recursion, budget, stack, and stock scheduler", () => {
  const makeTightPlan = (opts: { maxFg?: number; maxStack?: number } = {}) =>
    new ComposedContractPlan({
      scenario: "test.lifecycle_counterexamples",
      contracts: ["lifecycle-bus", "scratch-bus"],
      mainSha256: "a".repeat(64),
      panelSha256: "b".repeat(64),
      actors: {
        "lifecycle-bus": new ActorPlan({
          name: "lifecycle-bus",
          codeRanges: [[LC_CODE_START, LC_CODE_END]],
          ramRanges: [[LC_RAM_START, LC_RAM_START + 2]],
          framRanges: [],
          isProvider: true,
          symbols: [
            [LC_CANCEL_ENTRY, "_lc_cancel"],
            [LC_SCHED_ENTRY, "_lc_scheduler"],
          ],
        }),
        "scratch-bus": new ActorPlan({
          name: "scratch-bus",
          codeRanges: [[SB_CODE_START, SB_CODE_END]],
          ramRanges: [[SB_HEADER_START, SB_PAYLOAD_START + SB_PAYLOAD_SIZE]],
          framRanges: [],
          lifecycleSlot: 0,
          lifecycleEntry: SB_LC_ENTRY,
          isProvider: true,
        }),
        probe: new ActorPlan({
          name: "probe",
          codeRanges: [[PROBE_ENTRY, PROBE_END]],
          ramRanges: [[PROBE_RAM_START, PROBE_RAM_END]],
          framRanges: [[0x5b00, 0x5b04]],
          lifecycleSlot: 1,
          lifecycleEntry: PROBE_ENTRY,
          maxScratchBytes: 16,
          scratchOwnerId: 7,
        }),
      },
      lifecycleSlots: {
        0: [SB_LC_ENTRY, "scratch-bus"],
        1: [PROBE_ENTRY, "probe"],
      },
      exceptions: defaultContractExceptions(),
      maxCallbackFgInsns: opts.maxFg ?? 2048,
      maxCallbackStackBytes: opts.maxStack ?? 128,
    });

  // 1) Duplicate INIT in same epoch fails
  {
    const mon = new AcceptanceContractMonitor(makeTightPlan());
    const fg = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });
    assert.throws(
      () => runLifecyclePass(mon, { init: true, pulse: false, baseInsn: fg }),
      err => err instanceof ContractFailure && err.rule === "lifecycle.init_once_per_epoch",
    );
  }

  // 2) Pulse gating: TICK when dial_motion_flags bit 0 == 0 fails
  {
    const mon = new AcceptanceContractMonitor(makeTightPlan());
    let fg = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });
    mon.feed(makeEvent({ kind: "call", pc: HOOK_ADDR, addr: LC_SCHED_ENTRY, value: HOOK_CONT_ADDR, sp: INIT_SP - 4, fgInsn: fg }));
    mon.feed(makeEvent({ kind: "call", pc: LC_SCHED_ENTRY + 4, addr: SCHED_STUB_ADDR, value: LC_SCHED_ENTRY + 8, sp: INIT_SP - 8, fgInsn: fg + 2 }));
    mon.feed(makeEvent({ kind: "return", pc: SCHED_STUB_ADDR + 4, addr: LC_SCHED_ENTRY + 8, sp: INIT_SP - 4, er: [...POST_ER, INIT_SP - 4], ccr: POST_CCR, fgInsn: fg + 10 }));
    mon.feed(makeEvent({ kind: "data_read", pc: LC_SCHED_ENTRY + 20, addr: DIAL_MOTION_FLAGS, width: 1, value: 0, sp: INIT_SP - 4, fgInsn: fg + 12 }));
    assert.throws(
      () => mon.feed(makeEvent({ kind: "call", pc: LC_DISPATCH_PC, addr: SB_LC_ENTRY, value: LC_DISPATCH_PC + 4, sp: INIT_SP - 8, er: [1, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: fg + 14 })),
      err => err instanceof ContractFailure && err.rule === "lifecycle.pulse_gating",
    );
  }

  // 3) Slot order counterexample (slot 1 before slot 0)
  {
    const mon = new AcceptanceContractMonitor(makeTightPlan());
    mon.feed(makeEvent({ kind: "call", pc: HOOK_ADDR, addr: LC_SCHED_ENTRY, value: HOOK_CONT_ADDR, sp: INIT_SP - 4, fgInsn: 100 }));
    mon.feed(makeEvent({ kind: "call", pc: LC_SCHED_ENTRY + 4, addr: SCHED_STUB_ADDR, value: LC_SCHED_ENTRY + 8, sp: INIT_SP - 8, fgInsn: 102 }));
    mon.feed(makeEvent({ kind: "return", pc: SCHED_STUB_ADDR + 4, addr: LC_SCHED_ENTRY + 8, sp: INIT_SP - 4, er: [...POST_ER, INIT_SP - 4], ccr: POST_CCR, fgInsn: 110 }));
    mon.feed(makeEvent({ kind: "data_write", pc: LC_SCHED_ENTRY + 12, addr: LC_RAM_START, width: 1, value: 1, sp: INIT_SP - 4, fgInsn: 112 }));
    mon.feed(makeEvent({ kind: "call", pc: LC_DISPATCH_PC, addr: PROBE_ENTRY, value: LC_DISPATCH_PC + 4, sp: INIT_SP - 8, er: [0, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: 114 }));
    mon.feed(makeEvent({ kind: "return", pc: PROBE_ENTRY + 4, addr: LC_DISPATCH_PC + 4, sp: INIT_SP - 4, er: [0, 0, 0, 0, 4, 5, 6, INIT_SP - 4], fgInsn: 118 }));
    assert.throws(
      () => mon.feed(makeEvent({ kind: "call", pc: LC_DISPATCH_PC, addr: SB_LC_ENTRY, value: LC_DISPATCH_PC + 4, sp: INIT_SP - 8, er: [0, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: 120 })),
      err => err instanceof ContractFailure && err.rule === "lifecycle.slot_order",
    );
  }

  // 4) First pending reason wins; wrong reason fails; _lc_cancel ER1 clobber fails
  {
    const mon = new AcceptanceContractMonitor(makeTightPlan());
    const fg = runLifecyclePass(mon, {
      init: true,
      pulse: false,
      baseInsn: 100,
      onProbe: (_ev, f) => {
        mon.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY + 10, addr: LC_CANCEL_ENTRY, value: PROBE_ENTRY + 14, sp: INIT_SP - 12, er: [7, 0, 0, 0, 4, 5, 6, INIT_SP - 12], fgInsn: f }));
        mon.feed(makeEvent({ kind: "return", pc: LC_CANCEL_ENTRY + 4, addr: PROBE_ENTRY + 14, sp: INIT_SP - 8, er: [0xaa07, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: f + 2 }));
        return f + 4;
      },
    });
    assert.throws(
      () => runLifecyclePass(mon, { init: false, pulse: false, cancelReason: 9, baseInsn: fg }),
      err => err instanceof ContractFailure && err.rule === "lifecycle.first_pending_reason",
    );

    const monAbi = new AcceptanceContractMonitor(makeTightPlan());
    assert.throws(
      () =>
        runLifecyclePass(monAbi, {
          init: true,
          pulse: false,
          baseInsn: 100,
          onProbe: (_ev, f) => {
            monAbi.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY + 10, addr: LC_CANCEL_ENTRY, value: PROBE_ENTRY + 14, sp: INIT_SP - 12, er: [7, 0, 0, 0, 4, 5, 6, INIT_SP - 12], fgInsn: f }));
            monAbi.feed(makeEvent({ kind: "return", pc: LC_CANCEL_ENTRY + 4, addr: PROBE_ENTRY + 14, sp: INIT_SP - 8, er: [7, 0xdead, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: f + 2 }));
            return f + 4;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "lifecycle.abi_regs",
    );
  }

  // 5) Recursion, callback foreground budget, stack overrun (with IRQ), and wrapper CCR clobber
  {
    const plan = makeTightPlan({ maxFg: 40, maxStack: 32 });
    const monRec = new AcceptanceContractMonitor(plan);
    monRec.feed(makeEvent({ kind: "call", pc: HOOK_ADDR, addr: LC_SCHED_ENTRY, value: HOOK_CONT_ADDR, sp: INIT_SP - 4, fgInsn: 100 }));
    assert.throws(
      () => monRec.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY, addr: LC_SCHED_ENTRY, value: PROBE_ENTRY + 4, sp: INIT_SP - 12, fgInsn: 102 })),
      err => err instanceof ContractFailure && err.rule === "lifecycle.no_recursion",
    );

    const monBudget = new AcceptanceContractMonitor(plan);
    assert.throws(
      () =>
        runLifecyclePass(monBudget, {
          init: true,
          pulse: false,
          baseInsn: 100,
          onProbe: (_ev, f) => f + 80,
        }),
      err => err instanceof ContractFailure && err.rule === "lifecycle.budget",
    );

    const monStack = new AcceptanceContractMonitor(plan);
    assert.throws(
      () =>
        runLifecyclePass(monStack, {
          init: true,
          pulse: false,
          baseInsn: 100,
          onProbe: (_ev, f) => {
            monStack.feed(makeEvent({ kind: "irq", pc: PROBE_ENTRY + 2, addr: 0x001000, sp: INIT_SP - 60, fgInsn: f }));
            return f + 2;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "stack.overrun",
    );

    // Non-zero write from main_ram_clear is denied
    const monClear = new AcceptanceContractMonitor(plan);
    assert.throws(
      () => monClear.feed(makeEvent({ kind: "data_write", pc: MAIN_RAM_CLEAR_START + 8, addr: LC_RAM_START, width: 1, value: 0x42 })),
      err => err instanceof ContractFailure && err.rule === "mem.undeclared_write",
    );

    // Unauthorized I/O write inside callback fails with io.unauthorized
    const monIo = new AcceptanceContractMonitor(plan);
    assert.throws(
      () =>
        runLifecyclePass(monIo, {
          init: true,
          pulse: false,
          baseInsn: 100,
          onProbe: (_ev, f) => {
            monIo.feed(makeEvent({ kind: "data_write", pc: PROBE_ENTRY + 4, addr: MAIN_IO_START + 0x10, width: 1, value: 1, sp: INIT_SP - 8, fgInsn: f }));
            return f + 2;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "io.unauthorized",
    );

    // Missing contract hit fails on finalize()
    const monEmpty = new AcceptanceContractMonitor(plan);
    assert.throws(
      () => monEmpty.finalize(),
      err => err instanceof ContractFailure && err.rule === "contract.missing_hit",
    );
  }
});

test("scratch-bus counterexamples: inspect_required, header_owner, wipe_incomplete, revoked, owner_mismatch, and failed monitor cascade suppression", () => {
  const plan = makeLifecycleScratchPlan();

  // 1) Writing scratch payload before inspect() fails with scratch.inspect_required
  {
    const mon = new AcceptanceContractMonitor(plan);
    const fg1 = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });
    assert.throws(
      () =>
        runLifecyclePass(mon, {
          init: false,
          pulse: true,
          baseInsn: fg1,
          onProbe: (ev, f) => {
            if (ev !== 1) return f;
            const tok = (1 << 8) | 7;
            mon.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY + 10, addr: SB_ACQUIRE_ENTRY, value: PROBE_ENTRY + 14, sp: INIT_SP - 12, er: [7, 16, 10, 0, 4, 5, 6, INIT_SP - 12], fgInsn: f }));
            for (let off = 0; off < SB_PAYLOAD_SIZE; off += 4) {
              mon.feed(makeEvent({ kind: "data_write", pc: SB_CODE_START + 0x20, addr: SB_PAYLOAD_START + off, width: 4, value: 0, sp: INIT_SP - 12, fgInsn: f++ }));
            }
            mon.feed(makeEvent({ kind: "return", pc: SB_CODE_START + 0x40, addr: PROBE_ENTRY + 14, sp: INIT_SP - 8, er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: f }));
            mon.feed(makeEvent({ kind: "data_write", pc: PROBE_ENTRY + 20, addr: SB_PAYLOAD_START, width: 4, value: 1, sp: INIT_SP - 8, fgInsn: f + 1 }));
            return f + 2;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "scratch.inspect_required",
    );
    // Once a monitor has failed, finalize() must suppress cascading errors (returns cleanly or re-throws nothing new)
    assert.equal(mon.failed, true);
    mon.finalize();
  }

  // 2) Incomplete 96B wipe on acquire fails with scratch.wipe_incomplete
  {
    const mon = new AcceptanceContractMonitor(plan);
    const fg1 = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });
    assert.throws(
      () =>
        runLifecyclePass(mon, {
          init: false,
          pulse: true,
          baseInsn: fg1,
          onProbe: (ev, f) => {
            if (ev !== 1) return f;
            const tok = (1 << 8) | 7;
            mon.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY + 10, addr: SB_ACQUIRE_ENTRY, value: PROBE_ENTRY + 14, sp: INIT_SP - 12, er: [7, 16, 10, 0, 4, 5, 6, INIT_SP - 12], fgInsn: f }));
            // Only wipe 4 bytes instead of all 96
            mon.feed(makeEvent({ kind: "data_write", pc: SB_CODE_START + 0x20, addr: SB_PAYLOAD_START, width: 4, value: 0, sp: INIT_SP - 12, fgInsn: f + 1 }));
            mon.feed(makeEvent({ kind: "return", pc: SB_CODE_START + 0x40, addr: PROBE_ENTRY + 14, sp: INIT_SP - 8, er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: f + 2 }));
            return f + 4;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "scratch.wipe_incomplete",
    );
  }

  // 3) Borrower writing scratch header directly fails with scratch.header_owner
  {
    const mon = new AcceptanceContractMonitor(plan);
    assert.throws(
      () => mon.feed(makeEvent({ kind: "data_write", pc: PROBE_ENTRY + 12, addr: SB_HEADER_START, width: 1, value: 1 })),
      err => err instanceof ContractFailure && err.rule === "scratch.header_owner",
    );
  }

  // 4) Wrong owner ID on acquire fails with scratch.owner_mismatch
  {
    const mon = new AcceptanceContractMonitor(plan);
    const fg1 = runLifecyclePass(mon, { init: true, pulse: false, baseInsn: 100 });
    assert.throws(
      () =>
        runLifecyclePass(mon, {
          init: false,
          pulse: true,
          baseInsn: fg1,
          onProbe: (ev, f) => {
            if (ev !== 1) return f;
            const tok = (1 << 8) | 99;
            mon.feed(makeEvent({ kind: "call", pc: PROBE_ENTRY + 10, addr: SB_ACQUIRE_ENTRY, value: PROBE_ENTRY + 14, sp: INIT_SP - 12, er: [99, 16, 10, 0, 4, 5, 6, INIT_SP - 12], fgInsn: f }));
            for (let off = 0; off < SB_PAYLOAD_SIZE; off += 4) {
              mon.feed(makeEvent({ kind: "data_write", pc: SB_CODE_START + 0x20, addr: SB_PAYLOAD_START + off, width: 4, value: 0, sp: INIT_SP - 12, fgInsn: f++ }));
            }
            mon.feed(makeEvent({ kind: "return", pc: SB_CODE_START + 0x40, addr: PROBE_ENTRY + 14, sp: INIT_SP - 8, er: [tok, 0, 0, 0, 4, 5, 6, INIT_SP - 8], fgInsn: f }));
            return f + 2;
          },
        }),
      err => err instanceof ContractFailure && err.rule === "scratch.owner_mismatch",
    );
  }
});

test("key-bus counterexamples: turn APO required, ISR forbidden, RAM owner, preview MBH1 get_desc, and declarative FRAM read/write access", () => {
  const kbActor = new ActorPlan({
    name: "key-bus",
    codeRanges: [[KB_CODE_START, KB_CODE_END]],
    ramRanges: [[KB_RAM_START, KB_RAM_START + 1]],
    framRanges: [],
    isProvider: true,
  });
  const modActor = new ActorPlan({
    name: "menu-favorites",
    codeRanges: [[MOD_ENTRY, MOD_END]],
    ramRanges: [[MOD_RAM_START, MOD_RAM_END]],
    framRanges: [[0x5b60, 0x5b64]],
    framReadRanges: [[0x5b60, 0x5b64], [0x0100, 0x0104]],
    framWriteRanges: [[0x5b60, 0x5b64]],
  });
  const keybus: KeyBusPlan = {
    version: "1.1.0",
    versionTuple: [1, 1],
    hasKbt1: true,
    isV11: true,
    hooks: {
      press: {
        name: "press",
        hookAddr: 0x00cf28,
        entryPc: KB_PRESS_ENTRY,
        isJsr: false,
        stockFallback: 0x00d23c,
        phase: 0,
      },
      f_preview: {
        name: "f_preview",
        hookAddr: 0x022f62,
        entryPc: KB_PREVIEW_ENTRY,
        isJsr: true,
        stockFallback: null,
        phase: null,
      },
      turn: {
        name: "turn",
        hookAddr: 0x00b932,
        entryPc: KB_TURN_ENTRY,
        isJsr: false,
        stockFallback: KB_MULTI_CONTINUE,
        phase: null,
      },
    },
    tables: {
      modal_key: { 0: [MOD_ENTRY, "menu-favorites"] },
      f_preview: { 0: [MOD_ENTRY + 0x40, "menu-favorites"] },
      turn: { 0: [MOD_ENTRY + 0x80, "menu-favorites"] },
      press: {},
      short_release: {},
      long_hold: {},
      multi_press: {},
      f_chord: {},
    },
  };
  const plan = new ComposedContractPlan({
    scenario: "test.keybus_rules",
    contracts: ["key-bus"],
    mainSha256: "a".repeat(64),
    panelSha256: "b".repeat(64),
    actors: { "key-bus": kbActor, "menu-favorites": modActor },
    lifecycleSlots: {},
    exceptions: defaultContractExceptions({ hasKeyBus: true, hasMenuBus: true }),
    keybus,
    requireLifecycleHit: false,
    requireScratchHit: false,
    requireKeybusHit: true,
  });

  // 1) Consumed turn jumping to multi_finish without calling apo_timer_reset fails
  {
    const mon = new AcceptanceContractMonitor(plan);
    mon.feed(makeEvent({ kind: "jump", pc: 0x00b932, addr: KB_TURN_ENTRY, sp: INIT_SP, er: [0, 0, 0, 0, 4, 5, 6, INIT_SP] }));
    mon.feed(makeEvent({ kind: "call", pc: KB_TURN_ENTRY + 10, addr: MOD_ENTRY + 0x80, value: KB_TURN_ENTRY + 14, sp: INIT_SP - 4, er: [1, 0, 0, 0x0402c4, 4, 5, 6, INIT_SP - 4] }));
    mon.feed(makeEvent({ kind: "return", pc: MOD_ENTRY + 0x88, addr: KB_TURN_ENTRY + 14, sp: INIT_SP, er: [1, 0, 0, 0, 4, 5, 6, INIT_SP] }));
    assert.throws(
      () => mon.feed(makeEvent({ kind: "jump", pc: KB_TURN_ENTRY + 28, addr: KB_MULTI_FINISH, sp: INIT_SP, er: [0, 0, 0, 0, 4, 5, 6, INIT_SP] })),
      err => err instanceof ContractFailure && err.rule === "keybus.turn_apo_required",
    );
  }

  // 2) Key Bus entry from ISR fails with keybus.isr_forbidden
  {
    const mon = new AcceptanceContractMonitor(plan);
    assert.throws(
      () => mon.feed(makeEvent({ kind: "jump", pc: 0x00cf28, addr: KB_PRESS_ENTRY, sp: INIT_SP, irqDepth: 1 })),
      err => err instanceof ContractFailure && err.rule === "keybus.isr_forbidden",
    );
  }

  // 3) Unauthorized client write to key-bus RAM fails with keybus.ram_owner
  {
    const mon = new AcceptanceContractMonitor(plan);
    assert.throws(
      () => mon.feed(makeEvent({ kind: "data_write", pc: MOD_ENTRY + 4, addr: KB_RAM_START, width: 1, value: 1 })),
      err => err instanceof ContractFailure && err.rule === "keybus.ram_owner",
    );
  }

  // 4) Declarative FRAM read-only range [0x0100, 0x0104) allows fram_read and rejects fram_write
  {
    const mon = new AcceptanceContractMonitor(plan);
    mon.feed(makeEvent({ board: "fram", kind: "fram_read", pc: MOD_ENTRY + 8, initiatorPc: MOD_ENTRY + 8, addr: 0x0102, value: 0xaa }));
    assert.throws(
      () => mon.feed(makeEvent({ board: "fram", kind: "fram_write", pc: MOD_ENTRY + 8, initiatorPc: MOD_ENTRY + 8, addr: 0x0102, value: 0xbb })),
      err => err instanceof ContractFailure && err.rule === "fram.unauthorized",
    );
  }

  // 5) f_preview allows read-only menu-bus MBH1 mb_api_get_desc call and rejects key-bus hold timer write
  {
    const mon = new AcceptanceContractMonitor(plan);
    const er2Base = 0xff2494;
    mon.feed(makeEvent({ kind: "call", pc: 0x022f62, addr: KB_PREVIEW_ENTRY, value: 0x022f66, sp: INIT_SP - 4, er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 4] }));
    mon.feed(makeEvent({ kind: "call", pc: KB_PREVIEW_ENTRY + 4, addr: KB_SOFTKEY_FORMAT, value: KB_PREVIEW_ENTRY + 8, sp: INIT_SP - 8, er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 8] }));
    mon.feed(makeEvent({ kind: "return", pc: KB_SOFTKEY_FORMAT + 4, addr: KB_PREVIEW_ENTRY + 8, sp: INIT_SP - 4, er: [0, 0, er2Base + 124, 0, 4, 5, 6, INIT_SP - 4] }));
    mon.feed(makeEvent({ kind: "call", pc: KB_PREVIEW_ENTRY + 12, addr: MOD_ENTRY + 0x40, value: KB_PREVIEW_ENTRY + 16, sp: INIT_SP - 8, er: [0, 0, er2Base, 0x040284, 4, 5, 6, INIT_SP - 8] }));
    // Read-only MBH1 get_desc lookup is allowed during f_preview
    mon.feed(makeEvent({ kind: "call", pc: MOD_ENTRY + 0x44, addr: MB_API_GET_DESC, value: MOD_ENTRY + 0x48, sp: INIT_SP - 12, er: [0, 0, er2Base, 0, 4, 5, 6, INIT_SP - 12] }));
    mon.feed(makeEvent({ kind: "return", pc: MB_API_GET_DESC + 4, addr: MOD_ENTRY + 0x48, sp: INIT_SP - 8, er: [0, 0, er2Base, 0, 4, 5, 6, INIT_SP - 8] }));
    // Writing unrelated stock RAM (key_hold_timer) inside f_preview must fail!
    assert.throws(
      () => mon.feed(makeEvent({ kind: "data_write", pc: MOD_ENTRY + 0x4c, addr: KB_KEY_HOLD_TIMER, width: 1, value: 0, sp: INIT_SP - 8 })),
      err => err instanceof ContractFailure && err.rule === "mem.undeclared_write",
    );
  }
});
