/** Dual-MCU RadioSim acceptance tests for FT-891 True IPO (true-ipo). */

import assert from "node:assert/strict";
import { RadioTestCase, RecommendedLayeredTestCase } from "../../tools/acceptance.ts";

const MAIN_IO_PDDR = 0xffff5c;
const MAIN_IO_PDDDR = 0xfffb8c;
const MAIN_IO_PMDR = 0xffee51;
const MAIN_SYNTH_CHANGE_FLAGS = 0xff2014;
const MAIN_BAND_CHANGE_PULSE_TIMER = 0xff23d3;
const MAIN_FLIST_SELECTED_INDEX = 0xff8cf2;

const FLIST_FUNCTION_IDS = {
  IPO: 5,
  ATT: 6,
} as const;

const ATT_IPO_MASK = 0xc0;
const AM_FM_MASK = 0x30;

// [label, raCmd, paCmd, expectedPddr67, expectedCache10]
const ALL_STATES: readonly (readonly [string, string, string, number, number])[] = [
  ["normal-rx", "RA00;", "PA01;", 0x80, 1],
  ["true-ipo", "RA00;", "PA00;", 0x00, 0],
  ["att-only", "RA01;", "PA01;", 0xc0, 3],
  ["att-and-ipo", "RA01;", "PA00;", 0x40, 2],
];

function pd67(t: RadioTestCase): number {
  return t.sim.mainIoShadow(MAIN_IO_PDDR) & ATT_IPO_MASK;
}

function cache10(t: RadioTestCase): number {
  return t.ram(MAIN_SYNTH_CHANGE_FLAGS, 1)[0] & 0x03;
}

function setCatState(t: RadioTestCase, raCmd: string, paCmd: string): void {
  assert.equal(t.cat(raCmd, { waitMs: 140 }), "");
  assert.equal(t.cat(paCmd, { waitMs: 140 }), "");
}

function assertState(
  t: RadioTestCase,
  raCmd: string,
  paCmd: string,
  expectedPd: number,
  expectedCache: number,
  label?: string,
): void {
  t.assertCat("RA0;", raCmd);
  t.assertCat("PA0;", paCmd);
  assert.equal(t.sim.mainIoShadow(MAIN_IO_PDDDR) & ATT_IPO_MASK, ATT_IPO_MASK, label);
  assert.equal(pd67(t), expectedPd, label);
  assert.equal(cache10(t), expectedCache, label);
}

function toggleFlistItem(t: RadioTestCase, label: keyof typeof FLIST_FUNCTION_IDS): void {
  const targetId = FLIST_FUNCTION_IDS[label];
  t.assertOnOperatingScreen();
  t.tap("F");
  t.assertInFlist();
  for (let i = 0; i < 8; i++) {
    if (t.flistSelectedLabel() === "FUNCTION-1") break;
    t.tap("F", { settleMs: 180 });
  }
  assert.equal(
    t.flistSelectedLabel(),
    "FUNCTION-1",
    "Could not reach FUNCTION-1 F-LIST page",
  );
  const cur = t.ram(MAIN_FLIST_SELECTED_INDEX, 1)[0];
  const delta = targetId - cur;
  if (delta !== 0) {
    t.turnMulti(delta, { stepMs: 40, settleMs: 160 });
  }
  assert.equal(
    t.ram(MAIN_FLIST_SELECTED_INDEX, 1)[0],
    targetId,
    `Could not highlight F-LIST item ${JSON.stringify(label)} (index ${targetId})`,
  );
  t.tap("MULTI");
  t.advance(200);
  if (!t.onOperatingScreen()) {
    t.longHold("F");
  }
  t.assertOnOperatingScreen();
}

export class TrueIpoAcceptance extends RadioTestCase {
  static override readonly patches = ["true-ipo"] as const;

  test_cat_all_four_states_and_mode_pins_intact(): void {
    // Exercise all 4 (ATT, IPO) combinations over CAT and verify exact
    // (PD6, PD7) truth table and synth_change_flags cache.
    for (const [name, raCmd, paCmd, expectedPd, expectedCache] of ALL_STATES) {
      setCatState(this, raCmd, paCmd);
      assertState(this, raCmd, paCmd, expectedPd, expectedCache, `state=${name}`);
    }

    // Verify AM (PD4 = 0x10) and FM (PD5 = 0x20) Port D pins stay untouched
    // while True IPO (PD6 = 0, PD7 = 0) is active.
    setCatState(this, "RA00;", "PA00;");
    const modeChecks: readonly (readonly [string, number])[] = [
      ["MD02;", 0x00],
      ["MD05;", 0x10],
      ["MD04;", 0x20],
    ];
    for (const [mdCmd, expectedAmFm] of modeChecks) {
      assert.equal(this.cat(mdCmd, { waitMs: 160 }), "", `mode=${mdCmd}`);
      assert.equal(pd67(this), 0x00, `mode=${mdCmd}`);
      assert.equal(
        this.sim.mainIoShadow(MAIN_IO_PDDR) & AM_FM_MASK,
        expectedAmFm,
        `mode=${mdCmd}`,
      );
    }
    this.assertWdtHealthy();
  }

  test_flist_ipo_and_att_toggles_all_four_states(): void {
    // Start from known Normal RX (ATT=OFF, IPO=OFF -> 0x80).
    setCatState(this, "RA00;", "PA01;");
    assertState(this, "RA00;", "PA01;", 0x80, 1);

    // F-LIST IPO ON -> True IPO (PD6=0, PD7=0 -> 0x00).
    toggleFlistItem(this, "IPO");
    assertState(this, "RA00;", "PA00;", 0x00, 0);

    // F-LIST ATT ON -> ATT + IPO (PD6=1, PD7=0 -> 0x40).
    toggleFlistItem(this, "ATT");
    assertState(this, "RA01;", "PA00;", 0x40, 2);

    // F-LIST IPO OFF -> ATT-only (PD6=1, PD7=1 -> 0xc0).
    toggleFlistItem(this, "IPO");
    assertState(this, "RA01;", "PA01;", 0xc0, 3);

    // F-LIST ATT OFF -> Normal RX (PD6=0, PD7=1 -> 0x80).
    toggleFlistItem(this, "ATT");
    assertState(this, "RA00;", "PA01;", 0x80, 1);
    this.assertWdtHealthy();
  }

  test_all_4x4_transitions_cache_and_pm2_blanking_pulse(): void {
    // Program VFO-A and VFO-B to the same frequency and mode so VFO A/B
    // swaps (SV;) atomically switch (ATT, IPO) without any band change or
    // intermediate CAT state.
    for (const [srcName, srcRa, srcPa, srcPd, srcCache] of ALL_STATES) {
      for (const [dstName, dstRa, dstPa, dstPd, dstCache] of ALL_STATES) {
        const transition = `${srcName}->${dstName}`;
        // Program destination state into VFO-A, then swap to VFO-B
        // and program source state into VFO-A (now active).
        for (const cmd of ["FA014200000;", "MD02;", dstRa, dstPa, "SV;"]) {
          assert.equal(this.cat(cmd, { waitMs: 140 }), "", transition);
        }
        for (const cmd of ["FA014200000;", "MD02;", srcRa, srcPa]) {
          assert.equal(this.cat(cmd, { waitMs: 140 }), "", transition);
        }
        // Let any setup PM2 pulse expire completely.
        this.advance(50);
        assertState(this, srcRa, srcPa, srcPd, srcCache, transition);
        assert.equal(this.ram(MAIN_BAND_CHANGE_PULSE_TIMER, 1)[0], 0, transition);
        assert.equal(this.sim.mainIoShadow(MAIN_IO_PMDR) & 0x04, 0, transition);

        // Trigger atomic VFO swap and sample PM2 / timer every 1 ms.
        assert.equal(this.cat("SV;", { waitMs: 5 }), "", transition);
        let sawPm2 = false;
        let maxTimer = 0;
        for (let i = 0; i < 30; i++) {
          this.advance(1);
          if (this.sim.mainIoShadow(MAIN_IO_PMDR) & 0x04) {
            sawPm2 = true;
          }
          const t = this.ram(MAIN_BAND_CHANGE_PULSE_TIMER, 1)[0];
          if (t > maxTimer) {
            maxTimer = t;
          }
        }

        assertState(this, dstRa, dstPa, dstPd, dstCache, transition);
        if (srcName !== dstName) {
          assert.equal(
            sawPm2,
            true,
            `${transition} must assert PM2 blanking pulse`,
          );
          assert.ok(
            maxTimer > 0,
            `${transition} must reload band_change_pulse_timer`,
          );
          assert.ok(maxTimer <= 14, `${transition} maxTimer=${maxTimer} > 14`);
        } else {
          assert.equal(
            sawPm2,
            false,
            `${transition} self-transition must not fire PM2`,
          );
          assert.equal(maxTimer, 0, transition);
        }
      }
    }
    this.assertWdtHealthy();
  }

  test_power_cycle_persistence_and_tx_rx_round_trip(): void {
    // Save True IPO (ATT=OFF, IPO=ON) and verify cold-boot restores 0x00.
    setCatState(this, "RA00;", "PA00;");
    assertState(this, "RA00;", "PA00;", 0x00, 0);
    this.powerCycle();
    assertState(this, "RA00;", "PA00;", 0x00, 0);

    // Verify PTT TX/RX round-trip keeps True IPO intact on RX return.
    this.ptt(true, { settleMs: 220 });
    assert.equal(this.sim.status().txLed, true);
    this.ptt(false, { settleMs: 220 });
    assert.equal(this.sim.status().txLed, false);
    assertState(this, "RA00;", "PA00;", 0x00, 0);
    this.assertWdtHealthy();
  }
}

/** Coexistence of true-ipo with the full Recommended stack. */
export class TrueIpoRecommendedStackAcceptance extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["true-ipo"] as const;

  test_stacks_cleanly_with_recommended_pack(): void {
    this.assertOnOperatingScreen();
    this.assertCat("ID;", "ID0650;");

    // All four (ATT, IPO) states work under the full Recommended stack.
    for (const [name, raCmd, paCmd, expectedPd, expectedCache] of ALL_STATES) {
      setCatState(this, raCmd, paCmd);
      assertState(this, raCmd, paCmd, expectedPd, expectedCache, `state=${name}`);
    }

    // Toggle back to True IPO via F-LIST and verify Recommended Shift
    // preview still works alongside true-ipo.
    setCatState(this, "RA00;", "PA01;");
    toggleFlistItem(this, "IPO");
    assertState(this, "RA00;", "PA00;", 0x00, 0);

    this.hold(
      "F",
      () => {
        this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
      },
      { holdMs: 560 },
    );
    this.assertWdtHealthy();
  }
}
