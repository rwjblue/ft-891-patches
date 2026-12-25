/**
 * End-user front-panel control journeys on the latest published distribution stacks.
 *
 * Exercises multi-turn focus lifecycles, direct overlay transitions, human chord
 * timing, front-panel Hybrid Soft Keys + Quick Dial, multi-slot Profiles, live
 * CAT FK rebinding without reboot, and the frozen Per-Mode (modekeys) stack.
 */

import assert from "node:assert/strict";
import {
  RecommendedDistTestCase,
  RecommendedModeKeysTestCase,
} from "../../tools/acceptance.ts";

function parseIntCat(reply: string, prefix: string): number {
  if (!reply.startsWith(prefix) || !reply.endsWith(";")) {
    assert.fail(
      `unexpected CAT reply ${JSON.stringify(reply)} for prefix ${JSON.stringify(prefix)}`,
    );
  }
  return Number.parseInt(reply.slice(prefix.length, -1), 10);
}

/** Realistic multi-step operator control flows on the latest Recommended stack. */
export class RecommendedOperatorControlJourneys extends RecommendedDistTestCase {
  test_flist_favorite_multi_turn_timeout_and_plain_handback(): void {
    // Operate on 20m CW with plain [A] = SFT (IF shift) focused.
    assert.equal(this.cat("FA014060000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD03;", { waitMs: 200 }), "");
    assert.equal(this.cat("KS020;", { waitMs: 150 }), "");
    assert.equal(this.cat("IS00+0000;", { waitMs: 150 }), "");

    // 0. Bound [F]+[B] (16-01 HF SSB PWR) live overlay: multi-turn + 3-second
    // live_ticks auto-dismiss timeout, guarding plain SFT untouched!
    this.assertCat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;");
    this.assertCat("FK01W,MODEKEYS,CWA,FUNC:09;", "FK01V,MODEKEYS,CWA,FUNC:09;");
    this.tap("A");
    this.tap("F"); // dismiss SFT bar if opened while keeping [A]=SFT focused
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1601050;", { waitMs: 150 }), "");
    this.chord("F", "B");
    this.assertToast("HF SSB PWR", { board: "panel" });
    const pwrVals = this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("EX1601;"), "EX1601"),
      steps: [-1, -1, 1],
      guard: () => this.cat("IS0;"),
      toastSubstr: "HF SSB PWR",
      dismiss: "timeout",
    });
    assert.deepEqual(pwrVals, [50, 49, 48, 49]);

    // Bind [F]+[A] = SPD (toast F-LIST), [F]+[B] = SPL (toggle), [F]+[C] = DNR (DSP bar)
    // via CAT FK v1, then immediately exercise them from the front panel.
    this.assertCat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;");
    this.assertCat("FK01W,FAV,B,FUNC:04;", "FK01V,FAV,B,FUNC:04;");
    this.assertCat("FK01W,FAV,C,FUNC:15;", "FK01V,FAV,C,FUNC:15;");

    // 1. Recall [F]+[A] (SPD — stock F-LIST toast stays open until MULTI/F),
    // turn MULTI +1,+1,+1,-1, guard IS0; unchanged, dismiss with MULTI, and
    // verify plain MULTI returns cleanly to SFT.
    this.chord("F", "A");
    this.assertToast("SPEED", { board: "panel" });

    const verifyPlainMultiDrivesSft = (): void => {
      const beforeIs = this.cat("IS0;");
      this.turnMulti(2, { stepMs: 50, settleMs: 200 });
      const afterIs = this.cat("IS0;");
      assert.notEqual(afterIs, beforeIs, "plain MULTI should resume SFT");
      // Stock long-hold MULTI resets SFT offset back to +0000 (leaving IF shift active).
      this.longHold("MULTI", { holdMs: 1200, settleMs: 260 });
      assert.equal(this.cat("IS0;"), "IS01+0000;");
      this.tap("F");
      this.assertOnOperatingScreen();
    };

    const speeds = this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("KS;"), "KS"),
      steps: [1, 1, 1, -1],
      guard: () => this.cat("IS0;"),
      toastSubstr: "SPEED",
      dismiss: "multi",
      afterDismissCheck: verifyPlainMultiDrivesSft,
    });
    assert.deepEqual(speeds, [20, 21, 22, 23, 22]);

    // 2. Toggle favorite [F]+[B] (SPL) toggles Split ON and OFF without disturbing plain [A/B/C].
    const beforeKeys = this.softkeys({ board: "panel" })
      .slice(0, 3)
      .map(k => k.label);
    assert.equal(this.cat("ST;"), "ST0;");
    this.chord("F", "B");
    assert.equal(this.cat("ST;"), "ST1;");
    this.chord("F", "B");
    assert.equal(this.cat("ST;"), "ST0;");
    assert.deepEqual(
      this.softkeys({ board: "panel" })
        .slice(0, 3)
        .map(k => k.label),
      beforeKeys,
    );

    // 3. Recall DSP-bar favorite [F]+[C] (DNR, starting OFF so recall toggles DNR ON
    // and opens the DSP bar), turn multiple clicks, dismiss via F, and confirm
    // plain MULTI still adjusts SFT cleanly.
    assert.equal(this.cat("NR00;", { waitMs: 150 }), "");
    assert.equal(this.cat("RL005;", { waitMs: 150 }), "");
    this.chord("F", "C");
    this.assertCat("NR0;", "NR01;");
    const dnrVals = this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("RL0;"), "RL0"),
      steps: [1, 1, -1],
      guard: () => this.cat("IS0;"),
      dismiss: "f",
      afterDismissCheck: () => {
        this.turnMulti(1, { settleMs: 200 });
        assert.notEqual(this.cat("IS0;"), "IS01+0000;");
      },
    });
    assert.deepEqual(dnrVals, [5, 6, 7, 6]);
    this.assertWdtHealthy();
  }

  test_direct_overlay_transitions_human_chord_timing_and_popup_guards(): void {
    assert.equal(this.cat("FA014200000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 200 }), "");
    assert.equal(this.cat("PC050;", { waitMs: 150 }), "");

    // 1. Roll-off chord ([F] released BEFORE [CLAR]) flips P1 <-> P2 cleanly.
    this.chordRolloff("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
    this.fastChord("F", "CLAR");
    this.assertOnOperatingScreen();
    assert.notDeepEqual(
      this.softkeys({ board: "panel" })
        .slice(0, 3)
        .map(k => k.label),
      ["SPL", "SCP", "MODS"],
    );

    // 2. Fast human chord (< 250 ms before Shift preview renders) still recalls [F]+[B] (16-01).
    this.assertCat("FK01W,FAV,A,MENU:0401;", "FK01V,FAV,A,MENU:0401;");
    this.assertCat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;");
    this.fastChord("F", "B");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.turnMulti(-2, { stepMs: 50, settleMs: 180 });
    assert.ok(parseIntCat(this.cat("PC;"), "PC") < 50);

    // 3. Direct overlay transition WITHOUT manual [F] pre-dismiss:
    // While HF SSB PWR live overlay is open, directly press [F]+[A] (KEYER TYPE) or [F]+[CLAR].
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    // Either the active overlay dismissed cleanly or switched to KEYER TYPE — never stuck in F-LIST/Menu.
    assert.equal(this.inFlist(), false);
    assert.equal(this.menuState().open, false);
    if (this.toast({ board: "panel" }) !== null) {
      this.tap("F");
    }
    this.assertOnOperatingScreen();

    // 4. Popup guard: while MODE SELECT is open, [F]+[CLAR] must NOT flip page to P2.
    this.longHold("BAND");
    assert.equal(this.onOperatingScreen(), false);
    this.chord("F", "CLAR");
    if (!this.onOperatingScreen()) {
      this.tap("F");
    }
    this.assertOnOperatingScreen();
    // Still on Page 1 (not flipped to P2 SPL/SCP/MODS).
    assert.notDeepEqual(
      this.softkeys({ board: "panel" })
        .slice(0, 3)
        .map(k => k.label),
      ["SPL", "SCP", "MODS"],
    );
    this.assertWdtHealthy();
  }

  test_front_panel_hybrid_softkeys_band_hopping_and_quickdial(): void {
    const cls = this.constructor as typeof RecommendedOperatorControlJourneys;
    // Start on 40m USB; switch to CW via front-panel MODE SELECT (hold BAND) and bind CW P1 [C] via F-LIST.
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 200 }), "");

    // Verify P2 stays universal across mode-select and [A/B] VFO swap.
    assert.equal(this.cat("FB014060000;", { waitMs: 150 }), "");
    // Put VFO-B on CW via SV; MD03; SV;
    assert.equal(this.cat("SV;", { waitMs: 200 }), "");
    assert.equal(this.cat("MD03;", { waitMs: 200 }), "");
    assert.equal(this.cat("SV;", { waitMs: 200 }), "");
    this.assertCat("MD0;", "MD02;");

    // Bind distinct P1 [A] keys for SSB (MON=3) and CW (SPD=30) so mode switches are unmistakable.
    this.assertCat("FK01W,MODEKEYS,SSBA,FUNC:03;", "FK01V,MODEKEYS,SSBA,FUNC:03;");
    this.assertCat("FK01W,MODEKEYS,CWA,FUNC:30;", "FK01V,MODEKEYS,CWA,FUNC:30;");
    this.assertSoftkey(0, "MON", { board: "panel" });

    // Front-panel [A/B] swap from 40m USB -> 20m CW updates BOTH P1 bank AND Shift MULTI TOOL:PWR preview.
    this.tap("AB");
    this.assertCat("MD0;", "MD03;");
    this.assertSoftkey(0, "SPD", { board: "panel" });
    this.hold("F", () => {
      this.assertSubLine("MLT:HF PWR", { board: "panel" });
    });

    // Flip to P2, swap back to 40m USB via [A/B] -> P2 stays active; flip back to P1 -> loads SSB bank!
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
    this.tap("AB");
    this.assertCat("MD0;", "MD02;");
    this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
    this.chord("F", "CLAR");
    this.assertSoftkey(0, "MON", { board: "panel" });
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });

    // Exercise Quick Dial, interrupt with Shift MULTI (TOOL:PWR), and verify clean recovery.
    assert.equal(this.cat("FA014200000;", { waitMs: 150 }), "");
    assert.equal(this.cat("PC050;", { waitMs: 150 }), "");
    this.tap("MULTI"); // enable Quick Dial
    this.turnMulti(1, { stepMs: 50, settleMs: 200 });
    let freqAfterQd = parseIntCat(this.cat("FA;"), "FA");
    assert.equal(
      freqAfterQd,
      14210000,
      "default Menu 14-01 value (10 kHz) step on Quick Dial",
    );
    if (cls.resolvedPatches.includes("smart-quick-dial")) {
      // Smart Quick Dial adds AUTO (EX14016; = 1 kHz on SSB) and stays sticky across Main VFO fine-tuning.
      assert.equal(this.cat("EX14016;", { waitMs: 150 }), "");
      this.turnVfo(1, { stepMs: 50, settleMs: 200 });
      const freqAfterVfo = parseIntCat(this.cat("FA;"), "FA");
      assert.notEqual(freqAfterVfo, freqAfterQd);
      this.turnMulti(1, { stepMs: 50, settleMs: 200 });
      freqAfterQd = parseIntCat(this.cat("FA;"), "FA");
      assert.equal(
        freqAfterQd,
        (Math.floor(freqAfterVfo / 1000) + 1) * 1000,
        "smart-quick-dial AUTO 1 kHz SSB step stays sticky and snaps to 1 kHz grid after Main VFO fine-tuning",
      );
    }
    // Shift MULTI while Quick Dial is active must adjust TX power (not frequency),
    // and releasing [F] immediately dismisses the Shift MULTI toast.
    this.hold("F", () => {
      this.turnMulti(-2, { stepMs: 50, settleMs: 180 });
    });
    assert.ok(parseIntCat(this.cat("PC;"), "PC") < 50);
    assert.equal(parseIntCat(this.cat("FA;"), "FA"), freqAfterQd);
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });
    this.assertWdtHealthy();
  }

  test_multi_slot_profiles_and_live_cat_fk_without_reboot(): void {
    // Leave VFO-B on 6m FM and custom favorite [F]+[A]=SPD to verify profiles never clobber them.
    assert.equal(this.cat("FB050125000;", { waitMs: 150 }), "");
    this.assertCat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;");

    // Save P1: 20m USB 45W
    for (const cmd of ["FA014230000;", "MD02;", "PC045;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.openProfiles();
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    this.assertOnOperatingScreen();

    // Save P2: 40m CW 25W 24wpm
    for (const cmd of ["FA007030000;", "MD03;", "PC025;", "KS024;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.openProfiles();
    this.turnMulti(1);
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P2:CW", { board: "panel" });
    this.assertOnOperatingScreen();

    // Save P3: 20m DATA-U 30W (3000 Hz wide via data-wide-default)
    // Note: openProfiles() remembers last cursor (slot 1 = P2), so +1 moves to P3.
    for (const cmd of ["FA014074000;", "MD0C;", "PC030;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.openProfiles();
    this.turnMulti(1);
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P3:FT8", { board: "panel" });
    this.assertOnOperatingScreen();

    // Power-cycle and recall P2 (CW), then P1 (SSB): verify mode, power, CW speed,
    // TOOL:PWR preview, untouched VFO-B, and untouched custom favorite [F]+[A]=SPD.
    this.powerCycle();
    this.openProfiles();
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertSubLine("LOADED P2:CW", { board: "panel" });
    this.assertCat("MD0;", "MD03;");
    this.assertCat("PC;", "PC025;");
    this.assertCat("KS;", "KS024;");
    this.assertCat("FB;", "FB050125000;");
    // Wait for the 2-second LOADED P2:CW confirmation banner to expire before previewing MLT:.
    this.advance(2500);
    this.hold("F", () => {
      this.assertSubLine("MLT:HF PWR", { board: "panel" });
    });

    this.openProfiles();
    this.turnMulti(-1);
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
    this.assertCat("MD0;", "MD02;");
    this.assertCat("PC;", "PC045;");
    this.advance(2500);
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });

    // Live CAT FK01W without reboot: write FAV,B=TOOL:PWR, MODEKEYS,SSBC=MENU:1601,
    // PAGES,P2A=FUNC:30, MULTI,SHIFT=FUNC:03 (MON), then immediately press/turn them!
    this.assertCat("FK01W,FAV,B,TOOL:PWR;", "FK01V,FAV,B,TOOL:PWR;");
    this.assertCat("FK01W,MODEKEYS,SSBC,MENU:1601;", "FK01V,MODEKEYS,SSBC,MENU:1601;");
    this.assertCat("FK01W,PAGES,P2A,FUNC:30;", "FK01V,PAGES,P2A,FUNC:30;");
    this.assertCat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;");

    // Immediately tap plain [C] (newly written MENU:1601) -> live HF SSB PWR overlay.
    this.tap("C");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    // Enable Monitor (ML0001; ML1050;) and immediately use Shift MULTI (newly written
    // via CAT FK01W WITHOUT reboot) across multiple turns!
    assert.equal(this.cat("ML0001;", { waitMs: 150 }), "");
    assert.equal(this.cat("ML1050;", { waitMs: 150 }), "");
    this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("ML1;"), "ML1"),
      steps: [1, 1, -1],
      toastSubstr: "MONI",
      holdModifier: "F",
      dismiss: "release",
    });
    this.assertWdtHealthy();
  }
}

/** End-user front-panel workflow on the latest Recommended (Per-Mode) stack. */
export class RecommendedModeKeysJourneys extends RecommendedModeKeysTestCase {
  test_modekeys_panel_workflow_persistence_and_live_cat_fk(): void {
    const cls = this.constructor as typeof RecommendedModeKeysJourneys;
    this.assertOnOperatingScreen();
    this.assertCat("VS;", cls.vsReply);

    // Assign a custom SSB soft key [A] = MON (3) via CAT FK01W, immediately verify live label,
    // and verify modekeys 1.1 persists an in-mode edit across power-cycle WITHOUT mode change!
    assert.equal(this.cat("FA014200000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 200 }), "");
    this.assertCat("FK01W,MODEKEYS,SSBA,FUNC:03;", "FK01V,MODEKEYS,SSBA,FUNC:03;");
    this.assertCat("FK01W,MODEKEYS,CWA,FUNC:30;", "FK01V,MODEKEYS,CWA,FUNC:30;");
    this.assertSoftkey(0, "MON", { board: "panel" });

    // Power-cycle without switching modes -> SSB [A] stays MON (modekeys 1.1 fix).
    this.powerCycle();
    this.assertSoftkey(0, "MON", { board: "panel" });

    // Switch to CW via CAT/VFO swap and verify CW bank loads SPD + Shift MULTI TOOL:PWR works across multi-turn.
    assert.equal(this.cat("MD03;", { waitMs: 200 }), "");
    assert.equal(this.cat("PC050;", { waitMs: 150 }), "");
    this.assertSoftkey(0, "SPD", { board: "panel" });
    this.hold("F", () => {
      this.assertSubLine("MLT:HF PWR", { board: "panel" });
    });
    this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("PC;"), "PC"),
      steps: [-1, -1, 1],
      toastSubstr: "AUTO:HF OTHER",
      holdModifier: "F",
      dismiss: "release",
    });

    // Favorite [F]+[A] = SPD multi-turn on modekeys stack while plain [A] is NOT SPD (switch back to SSB).
    assert.equal(this.cat("MD02;", { waitMs: 200 }), "");
    assert.equal(this.cat("KS020;", { waitMs: 150 }), "");
    this.assertCat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;");
    this.chord("F", "A");
    this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("KS;"), "KS"),
      steps: [1, 1, -1],
      toastSubstr: "SPEED",
      dismiss: "multi",
    });
    this.assertWdtHealthy();
  }
}
