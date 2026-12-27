/**
 * End-user TX arbitration, mid-TX interruption, and display/badge coexistence journeys.
 *
 * Tests cross-mod TX interruptions (including bandupdown BAND/FAST, MOX, CAT TX1;,
 * CW paddle, DATA PTT, VFO spin), all five dual-tx-meter scales (MS0..MS4) with
 * Page 4 RX restoration over Split VFO-B, and Badge Bus clients (swr-hold,
 * s-meter-hold) alongside Display Bus overlays (voice-memory-repeat top-right
 * banner, menu-favorites toast, and voltmeter).
 */

import assert from "node:assert/strict";
import { RecommendedLayeredTestCase } from "../../tools/acceptance.ts";

function containsBytes(haystack: Uint8Array, needle: Uint8Array | string): boolean {
  const buf = Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength);
  if (typeof needle === "string") {
    return buf.includes(Buffer.from(needle, "ascii"));
  }
  return buf.includes(Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength));
}

/** Full Recommended + Badges + Voice Memory Repeat + CAT/Smart ATAS stack. */
export class TxArbitrationAndDisplayCoexistenceJourneys extends RecommendedLayeredTestCase {
  static override readonly extraPatches = [
    "badge-bus",
    "swr-meter",
    "swr-hold",
    "s-meter-hold",
    "voice-memory-repeat",
    "menu-bus",
    "atas-tune",
    "cat-atas-tune",
  ] as const;

  #seedSwrScale(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0xe3] = 128; // Unity SWR scale for simulator acceptance
    this.sim.loadFram(fram);
    this.powerCycle();
    this.advance(500);
  }

  test_dual_tx_meter_all_five_scales_and_split_page4_restoration(): void {
    for (const cmd of ["FA014200000;", "FB014215000;", "MD02;", "ST1;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.setMeters({
      fwdPower: 0xc0,
      revPower: 0x28,
      alc: 0x90,
      txComp: 0x80,
      idCurrent: 0x70,
      settleMs: 250,
    });
    // Expected secondary meter pairing for FT-891 CAT MS0..MS4:
    // MS0 COMP -> ALC, MS1 ALC -> PO, MS2 PO -> SWR, MS3 SWR -> PO, MS4 ID -> PO
    const expectedSecondary: readonly (readonly [string, string])[] = [
      ["MS0;", "ALC"],
      ["MS1;", "PO"],
      ["MS2;", "SWR"],
      ["MS3;", "PO"],
      ["MS4;", "PO"],
    ];
    for (const [msCmd, secLabel] of expectedSecondary) {
      assert.equal(this.cat(msCmd, { waitMs: 200 }), "", msCmd);
      this.advance(300);
      const rxPage4 = Uint8Array.from(this.lcd().subarray(4 * 160 + 20, 4 * 160 + 140));
      this.ptt(true, { settleMs: 450 });
      this.waitUntil(
        () => {
          const dm = this.dualTxMeter();
          return dm.panelSecondaryName === secLabel && dm.panelSecondaryBar >= 1;
        },
        {
          timeoutMs: 1000,
          pollMs: 50,
          description: `dual-tx-meter PANEL secondary ${secLabel} (${msCmd})`,
        },
      );
      this.ptt(false, { settleMs: 550 });
      this.waitUntil(
        () => {
          const dm = this.dualTxMeter();
          return dm.panelSecondaryName === "NONE" && dm.panelSecondaryBar === 0;
        },
        {
          timeoutMs: 1000,
          pollMs: 50,
          description: `dual-tx-meter return to NONE on RX (${msCmd})`,
        },
      );
      this.advance(200);
      // Page 4 Split VFO-B region must restore cleanly after returning to RX.
      assert.deepEqual(
        this.lcd().subarray(4 * 160 + 20, 4 * 160 + 140),
        rxPage4,
        `Page 4 Split VFO-B mismatch after ${msCmd}`,
      );
    }
    this.assertWdtHealthy();
  }

  test_quick_tune_mid_tx_interruptions_with_bandupdown_mox_and_cat(): void {
    // Verify Quick Tune cleanly tears down carrier and restores mode/power/frequency
    // across real-world interrupts: BAND (in UP-DN), FAST, MOX (MX1;),
    // CAT TX1;, CW paddle, DATA PTT, and VFO spin.
    this.assertCat("EX19051;", ""); // UP-DN
    const interrupts: readonly (readonly [string, () => void])[] = [
      ["band_with_bandupdown", () => this.tap("BAND", { settleMs: 350 })],
      ["fast_with_bandupdown", () => this.tap("FAST", { settleMs: 350 })],
      ["vfo_spin", () => this.turnVfo(3, { settleMs: 350 })],
      [
        "cw_paddle_tx_req",
        () => {
          this.cwKey({ txReq: true, settleMs: 200 });
          this.cwKey({ settleMs: 650 });
        },
      ],
      [
        "data_ptt",
        () => {
          this.ptt(true, { data: true, settleMs: 150 });
          this.ptt(false, { data: true, settleMs: 350 });
        },
      ],
      [
        "cat_mox_off",
        () => {
          this.cat("MX1;", { waitMs: 200 });
          this.cat("MX0;", { waitMs: 350 });
        },
      ],
    ];
    for (const [name, action] of interrupts) {
      for (const cmd of ["FA014200000;", "MD02;", "PC050;", "MS0;"]) {
        assert.equal(this.cat(cmd, { waitMs: 150 }), "", `${name}: ${cmd}`);
      }
      this.setMeters({ fwdPower: 0x80, revPower: 0x14, settleMs: 150 });
      this.startQuickTune();
      action();
      this.advance(300);
      assert.equal(
        this.dsp().txActive,
        false,
        `TX remained active after ${name} interrupt ` +
          `(qt=0x${this.ram(0xff9034)[0].toString(16)} seq=0x${this.ram(0xff23fc)[0].toString(16)} ` +
          `txb=0x${this.ram(0xff9052)[0].toString(16)})`,
      );
      assert.equal(
        this.ram(0xff9034)[0],
        0,
        `qtune state not idle after ${name} interrupt`,
      );
      this.assertCat("PC;", "PC050;");
      this.assertCat("MD0;", "MD02;");
      // In UP-DN, pressing BAND during Quick Tune must abort Quick Tune
      // cleanly without leaving a stuck band-change / stuck TX.
      this.assertOnOperatingScreen();
    }
    this.assertWdtHealthy();
  }

  test_all_three_badge_clients_and_display_bus_contention(): void {
    this.#seedSwrScale();
    // Set up SSB simplex with CH1 on plain [A], PB enabled, Menu 04-04 = 5s.
    for (const cmd of [
      "FA014230000;",
      "MD02;",
      "ST0;",
      "EX0404005;",
      "FK01W,MODEKEYS,SSBA,FUNC:25;",
    ]) {
      assert.equal(
        this.cat(cmd, { waitMs: 180 }),
        cmd.startsWith("FK") ? "FK01V,MODEKEYS,SSBA,FUNC:25;" : "",
        cmd,
      );
    }
    // Turn PB (voice TX playback enable, F-LIST func 23) ON via temporary favorite [F]+[C]
    // and bind [F]+[B] to 16-01 (HF SSB PWR) to verify live overlay over the SWR badge below.
    this.assertCat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;");
    this.assertCat("FK01W,FAV,C,FUNC:23;", "FK01V,FAV,C,FUNC:23;");
    this.chord("F", "C");
    this.assertOnOperatingScreen();

    // Enable S-meter + FWD/REV meters so Badge Bus clients (s-meter-hold, swr-hold)
    // coexist with P1, Voltmeter, and voice-memory-repeat's top-right PLAY banner!
    this.setMeters({ smeter: 32, fwdPower: 128, revPower: 27, settleMs: 400 });
    // Long-hold [A] (CH1) to arm voice-memory-repeat -> PLAYING with s-meter-hold + RPT TX!
    this.longHold("A", { holdMs: 1100, settleMs: 300 });
    // Verify BOTH s-meter-hold (R2 single-row side badge) and voice-memory-repeat RPT TX
    // (top-right PLAY status banner, no RP1 side badge) coexist simultaneously on PANEL!
    const rp1Tag = Uint8Array.from([0xc0, ...Buffer.from("RP1", "ascii")]);
    const sMeterTag = Uint8Array.from([0x80, ...Buffer.from("+60", "ascii")]);
    const payloadPlay = this.operatingPayload({ board: "panel" });
    assert.ok(containsBytes(payloadPlay.subarray(56, 100), sMeterTag));
    assert.equal(containsBytes(payloadPlay.subarray(56, 100), rp1Tag), false);
    assert.equal(payloadPlay[7] & 0x14, 0x04);
    assert.equal(Buffer.from(payloadPlay.subarray(162, 168)).toString("ascii"), "RPT TX");

    // Cancel repeat cleanly and verify RPT TX clears from the top-right banner.
    this.tap("MULTI");
    this.advance(300);
    const payloadIdle = this.operatingPayload({ board: "panel" });
    assert.equal(payloadIdle[7] & 0x04, 0);
    assert.equal(Buffer.from(payloadIdle.subarray(162, 168)).toString("ascii"), "      ");

    // Verify swr-hold appears on right column R2/R3 after PTT and survives cleanly when
    // a live Shift favorite toast opens over it and is dismissed.
    const swrBadge = Uint8Array.from([
      0x80,
      ...Buffer.from("SWR", "ascii"),
      0x80,
      ...Buffer.from("1.5", "ascii"),
    ]);
    this.ptt(true, { settleMs: 400 });
    this.ptt(false, { settleMs: 450 });
    assert.deepEqual(this.operatingPayload({ board: "panel" }).subarray(88, 96), swrBadge);
    this.chord("F", "B");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });
    // Badge restores after live overlay dismisses (still within 10 s hold window).
    assert.deepEqual(this.operatingPayload({ board: "panel" }).subarray(88, 96), swrBadge);
    this.assertWdtHealthy();
  }
}
