/**
 * Full Recommended Pack integration acceptance tests.
 *
 * Resolves the latest published Recommended distribution from
 * `ft-891-firmware-study/data/firmware-distributions` and verifies all local
 * and pinned upstream `rwjblue/891flash` patches compose with zero byte
 * collisions, pass strict WDT watchdog timing guards, and coexist cleanly on the
 * same booted virtual FT-891.
 */

import assert from "node:assert/strict";
import { statSync } from "node:fs";
import { join } from "node:path";
import {
  RecommendedDistTestCase,
  RecommendedLayeredTestCase,
  lcdRegionDiffCount,
} from "../../tools/acceptance.ts";
import { ROOT } from "../../tools/patchbuild.ts";

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array | string): boolean {
  const buf = Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength);
  if (typeof needle === "string") {
    return buf.includes(Buffer.from(needle, "ascii"));
  }
  return buf.includes(Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength));
}

function concatBytes(a: Uint8Array, b: Uint8Array, c?: Uint8Array): Uint8Array {
  const total = a.length + b.length + (c ? c.length : 0);
  const out = new Uint8Array(total);
  out.set(a, 0);
  out.set(b, a.length);
  if (c) out.set(c, a.length + b.length);
  return out;
}

/** Latest published Recommended distribution stack (MAIN + PANEL). */
export class RecommendedPackAcceptanceTests extends RecommendedDistTestCase {
  get #vsReply(): string {
    return (this.constructor as typeof RecommendedDistTestCase).vsReply;
  }

  test_build_version_cat_identity(): void {
    this.assertOnOperatingScreen();
    this.assertCat("VS;", this.#vsReply);
    this.assertWdtHealthy();
  }

  test_mode_picker_and_global_bfo_favorite(): void {
    this.longHold("BAND");
    this.tap("MULTI");
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(0xff2a19, 3), new Uint8Array([0x02, 0x0a, 0x00]));
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    this.assertCat("EX1905;", "EX19050;"); // PICKER by default
    this.assertCat("EX19051;", ""); // UP-DN for the round trip
    this.tap("BAND");
    this.assertCat("FA;", "FA010100000;");
    this.chord("FAST", "BAND");
    this.assertCat("FA;", "FA007000000;");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FK01W,FAV,C,MENU:1107;", "FK01V,FAV,C,MENU:1107;");
    this.chord("F", "C");
    this.assertToast("SSB BFO", { board: "panel" });
    assert.ok(containsBytes(this.operatingPayload({ board: "panel" }), "AUTO"));
    this.turnMulti(-1);
    assert.equal(this.ram(0xff8d6c)[0] & 3, 1);
    this.tap("MULTI");
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    this.assertCat("MD0;", "MD02;");
    this.assertWdtHealthy();
  }

  test_erased_fram_cold_boot(): void {
    this.coldBootErasedFram();
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
    this.assertCat("VS;", this.#vsReply);
    this.hold("F", () => {
      this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });
  }

  test_all_shift_preview_plugins_render_simultaneously(): void {
    this.assertOnOperatingScreen();

    // Voltmeter renders live supply voltage into Page 0 without touching stock Page 4.
    this.assertLcdDiffAgainstStock({ region: [0, 0, 160, 8], minDiffPixels: 10 });

    // Holding [F] activates menu-favorites + softkey-pages + shift-multi previews at once!
    this.hold(
      "F",
      () => {
        this.assertSoftkeys(["DNR", "IPO", "WDH", "PG2"], {
          inverted: [true, true, true, true],
        });
        this.assertSubLine("MLT:HF SSB PWR");
        this.assertSoftkeys(["DNR", "IPO", "WDH", "PG2"], {
          inverted: [true, true, true, true],
          board: "panel",
        });
        this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      },
      { holdMs: 560 },
    );

    this.assertOnOperatingScreen();
  }

  test_voltmeter_yields_to_dvs_play_box(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.panelRam(0xff2962)[0] & 0x04, 0);
    this.assertLcdDiffAgainstStock({ region: [140, 0, 20, 8], minDiffPixels: 20 });

    // Start DVS voice playback (PB01;): voltmeter v1.1 must yield to the
    // top-right PLAY status box across initial draw and subsequent flushes.
    assert.equal(this.cat("PB01;", { waitMs: 350 }), "");
    assert.notEqual(this.panelRam(0xff2962)[0] & 0x04, 0);
    const patchedPlayLcd = Uint8Array.from(this.lcd());
    this.advance(300);
    const patchedPlayFlushedLcd = Uint8Array.from(this.lcd());

    // Stop playback (PB00;) and confirm NN.NV restores cleanly.
    assert.equal(this.cat("PB00;", { waitMs: 350 }), "");
    assert.equal(this.panelRam(0xff2962)[0] & 0x04, 0);
    this.assertLcdDiffAgainstStock({ region: [140, 0, 20, 8], minDiffPixels: 20 });
    this.assertWdtHealthy();

    // Capture stock LCD under the exact same PB01; sequence and confirm zero
    // pixel corruption inside the top-right PLAY box (cols 108..160, pages 0..1).
    this.restoreBaseline(this.session.bootSnapshot([], [])[0]);
    const stockIdleLcd = Uint8Array.from(this.lcd());
    assert.equal(this.cat("PB01;", { waitMs: 350 }), "");
    const stockPlayLcd = Uint8Array.from(this.lcd());
    this.advance(300);
    const stockPlayFlushedLcd = Uint8Array.from(this.lcd());

    assert.ok(
      lcdRegionDiffCount(stockIdleLcd, stockPlayLcd, { region: [108, 0, 52, 16] }) >= 30,
    );
    assert.equal(
      lcdRegionDiffCount(stockPlayLcd, patchedPlayLcd, { region: [108, 0, 52, 16] }),
      0,
    );
    assert.equal(
      lcdRegionDiffCount(stockPlayFlushedLcd, patchedPlayFlushedLcd, {
        region: [108, 0, 52, 16],
      }),
      0,
    );
  }

  test_profile_round_trip_with_shift_multi_and_band_filters(): void {
    this.#setCat("MD02;", "PC037;", "KS025;");
    this.#assertProfile("MD02;", "PC037;", "KS025;");
    this.openProfiles();
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    this.#setCat("PC050;", "KS031;", "MD01;");
    this.#assertProfile("MD01;", "PC050;", "KS031;");
    this.openProfiles();
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
    this.#assertProfile("MD02;", "PC037;", "KS025;");
  }

  #assertProfile(mode: string, power: string, speed: string): void {
    // Wait for each reply. With either version of softkey-pages, a burst
    // can lose PC and return ?; depending on when the display refreshes.
    this.assertCat("MD0;", mode);
    this.assertCat("PC;", power);
    this.assertCat("KS;", speed);
  }

  #setCat(...commands: string[]): void {
    // Pace writes across mode changes. A burst can return ?; and leave
    // the previous mode selected going into the Quick Tune check.
    for (const command of commands) {
      assert.equal(this.cat(command, { waitMs: 150 }), "", command);
    }
  }

  test_all_mods_operate_together_without_interference(): void {
    // 1. Fresh SSB Page 1 defaults, then flip softkey-pages to universal Page 2
    this.assertSoftkeys(["WDH", "SFT", "DNF"]);
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "MODS"]);

    // 2. Step TX power via Shift MULTI ([F] + turn MULTI)
    const beforeWatts = Number.parseInt(this.cat("PC;").slice(2, 5), 10);
    this.hold("F", () => {
      this.turnMulti(-2, { stepMs: 50, settleMs: 100 });
      // MAIN may be rebuilding the next frame; read the displayed one.
      this.assertToast("AUTO:HF SSB", { board: "panel" });
    });
    assert.ok(Number.parseInt(this.cat("PC;").slice(2, 5), 10) < beforeWatts);
    // Releasing [F] immediately dismisses Shift MULTI's live toast cleanly.
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });

    // 3. Recall default favorite via menu-favorites ([F] + [A] -> DNR) and restore
    assert.equal(this.cat("NR0;"), "NR00;");
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("NR0;"), "NR01;");
    this.tap("F");
    this.chord("F", "A");
    assert.equal(this.cat("NR0;"), "NR00;");
    this.assertOnOperatingScreen();

    // 4. Preserve per-band DSP settings via band-filters across band switch
    this.cat("BS02;");
    this.cat("NR01;");
    this.cat("BS05;");
    assert.equal(this.cat("NR0;"), "NR00;");
    this.cat("BS02;");
    assert.equal(this.cat("NR0;"), "NR01;");

    // 5. Key PTT and verify dual-tx-meter (Page 4) coexists with voltmeter (Page 0)
    this.cat("FA014200000;");
    const rxLcd = Uint8Array.from(this.lcd());
    this.setMeters({ fwdPower: 0xc0, revPower: 0x10 });
    this.ptt(true, { settleMs: 350 });
    this.assertDualTxMeter("SWR", { minBar: 50 });
    this.assertLcdChanged(rxLcd, { region: [20, 32, 120, 8], minDiffPixels: 20 });
    this.ptt(false, { settleMs: 350 });
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });

    // 6. Open the four-slot picker through MODS and cancel cleanly.
    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();

    // 7. Switch to CW with break-in and verify live CW paddle keying (IO_PORT2 bit 3)
    this.#setCat("FA014060000;", "MD03;", "BI1;");
    this.cwKey({ dot: true, settleMs: 250 });
    assert.equal(this.dsp().txActive, true);
    assert.equal(this.sim.status().txLed, true);
    this.cwKey({ dot: false, settleMs: 600 });
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.sim.status().txLed, false);

    // 8. Verify DATA-U defaults to 3000 Hz via data-wide-default alongside band-filters
    this.#setCat("FA014074000;", "MD0C;");
    assert.equal(this.cat("SH0;"), "SH0017;");
    assert.equal(this.dsp().widthCode[4], 16);

    // 9. Start Quick Tune from MODS, verify SWR+PO dual meter, and abort on key
    this.#setCat("FA014200000;", "MD02;", "PC050;", "MS0;");
    this.setMeters({ fwdPower: 0x80, revPower: 0x18 });
    const popup = Uint8Array.from(this.panelRam(0xff2965));
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.waitUntil(() => (this.sim.readMainRamBytes(0xff2c2e, 1)[0] & 0x0f) === 2, {
      timeoutMs: 200,
      pollMs: 5,
      description: "Quick Tune SWR meter mode on completed operating frame",
    });
    assert.equal(this.sim.readMainRamBytes(0xff2c2e, 1)[0] & 0x0f, 2);
    assert.equal(this.panelRam(0xff2967)[0] & 15, 2);
    assert.deepEqual(this.panelRam(0xff2965), popup);
    this.assertDualTxMeter("PO", { minBar: 1 });
    this.tap("CLAR", { settleMs: 350 });
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(this.cat("MD0;"), "MD02;");

    // 10. Confirm MAIN + PANEL watchdogs remained armed and within tight kick bounds
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  /** Editing Menu (saved exit 0x02 or direct BAND exit 0x06) keeps all Recommended mods working. */
  test_post_menu_edit_recommended_journey(): void {
    this.assertCat("EX19051;", ""); // UP-DN for the band badge checks
    // A. Normal Menu edit -> MULTI save -> F exit leaves radio_mode_flags == 0x02.
    this.editMenuSettingAndExit();
    assert.equal(this.menuState().open, false);
    assert.equal(this.menuState().editing, false);

    // Band Up/Down + Momentary Band Badge
    this.tap("BAND");
    this.advance(150);
    this.assertCat("FA;", "FA010100000;");
    assert.ok(
      containsBytes(
        this.operatingPayload({ board: "panel" }).subarray(56, 100),
        Uint8Array.from([0xc0, ...Buffer.from("30M", "ascii")]),
      ),
    );

    // Mode & Sideband Select
    this.cat("BS03;", { waitMs: 150 });
    this.longHold("BAND");
    assert.deepEqual(this.panelRam(0xff2a1c, 11), asciiBytes("MODE SELECT"));
    this.tap("MULTI");
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD02;");

    // Menu Favorites live RX overlay (11-07 SSB BFO) + Shift MULTI dynamic power
    this.assertCat("FK01W,FAV,C,MENU:1107;", "FK01V,FAV,C,MENU:1107;");
    this.chord("F", "C");
    this.assertToast("SSB BFO", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    const beforeWatts = Number.parseInt(this.cat("PC;").slice(2, 5), 10);
    this.hold("F", () => {
      this.turnMulti(-1, { stepMs: 50, settleMs: 100 });
      this.assertToast("AUTO:HF SSB", { board: "panel" });
    });
    assert.equal(Number.parseInt(this.cat("PC;").slice(2, 5), 10), beforeWatts - 1);
    this.assertNoToast({ board: "panel" });

    // MODS -> PWR (dynamic-power) and MODS -> PROFL (profiles)
    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.assertToast("AUTO:HF SSB", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();

    // Quick Tune starts and cancels cleanly
    this.#setCat("FA014200000;", "MD02;", "PC050;", "MS0;");
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.tap("CLAR", { settleMs: 350 });
    assert.equal(this.dsp().txActive, false);

    // B. Direct Menu-edit exit via BAND without turning MULTI leaves stale bit 2 (0x04);
    //    turning MULTI then exiting via BAND leaves stale bit 2 + sticky bit 1 (0x06).
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.tap("BAND");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x04);
    assert.equal(this.menuState().open, false);
    assert.equal(this.menuState().editing, false);

    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.turnMulti(1);
    this.tap("BAND");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x06);
    assert.equal(this.menuState().open, false);
    assert.equal(this.menuState().editing, false);

    // Recommended mods still work cleanly with radio_mode_flags == 0x06.
    this.tap("BAND");
    this.advance(150);
    assert.ok(
      containsBytes(
        this.operatingPayload({ board: "panel" }).subarray(56, 100),
        Uint8Array.from([0xc0, ...Buffer.from("GEN", "ascii")]),
      ),
    );

    this.cat("BS03;", { waitMs: 150 });
    this.longHold("BAND");
    assert.deepEqual(this.panelRam(0xff2a1c, 11), asciiBytes("MODE SELECT"));
    this.tap("MULTI");
    this.turnMulti(0);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD01;");

    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();

    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.assertToast("AUTO:HF SSB", { board: "panel" });
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }
}

/** Latest Recommended stack plus optional Smart ATAS Tune. */
export class RecommendedWithAtasTests extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["menu-bus", "atas-tune"] as const;

  test_atas_menu_1901_coexists_with_recommended_stack(): void {
    this.coldBootErasedFram();
    this.assertOnOperatingScreen();
    this.assertRam(0xff9038, new Uint8Array([0]));
    this.assertFram(0x5b60, new Uint8Array([0xff, 0xff]));
    this.cat("EX16152;");
    this.assertCat("EX1901;", "EX19010;");
    this.cat("EX19011;", { waitMs: 150 });
    this.assertCat("EX1901;", "EX19011;");
    assert.deepEqual(this.fram(0x5b60, 2), new Uint8Array([0xa7, 1]));
    this.assertWdtHealthy();
  }
}

function buildBadgeExtras(): readonly string[] {
  // The two badge clients can land independently. Exercise whichever are
  // present together on top of the latest Recommended stack.
  const extras: string[] = ["badge-bus", "menu-bus"];
  if (isFile(join(ROOT, "patches", "swr-hold", "patch.toml"))) {
    extras.push("swr-meter", "swr-hold");
  }
  if (isFile(join(ROOT, "patches", "s-meter-hold", "patch.toml"))) {
    extras.push("s-meter-hold");
  }
  return extras;
}

export class RecommendedWithBadges extends RecommendedLayeredTestCase {
  static override readonly extraPatches = buildBadgeExtras();

  test_only_requested_badges_change_on_split(): void {
    const cls = this.constructor as typeof RecommendedWithBadges;
    const exercise = (mods: readonly string[]): unknown[] => {
      const out: unknown[] = [];
      const fram = Uint8Array.from(this.sim.framBytes());
      fram[0xe3] = 128; // Synthetic unity scale for the simulator only.
      this.sim.loadFram(fram);
      this.powerCycle();
      this.advance(600);
      for (const cmd of ["FA014200000;", "MD02;", "FB014210000;", "ST1;"]) {
        assert.equal(this.cat(cmd, { waitMs: 250 }), "", cmd);
      }
      this.setMeters({ smeter: 32, fwdPower: 128, revPower: 27, settleMs: 450 });
      const steps: readonly (readonly [boolean, string, Uint8Array])[] = [
        [true, "s-meter-hold", Uint8Array.from([0xe0, ...Buffer.from("S9 ", "ascii"), 0xc0, ...Buffer.from("+60", "ascii")])],
        [false, "swr-hold", Uint8Array.from([0xc0, ...Buffer.from("SWR", "ascii"), 0xc0, ...Buffer.from("1.5", "ascii")])],
      ];
      for (const [tx, client, badge] of steps) {
        this.ptt(tx, { settleMs: 500 });
        const frame = this.operatingPayload({ board: "panel" });
        assert.deepEqual(
          frame.subarray(60, 68),
          mods.includes(client) ? badge : new Uint8Array(8),
        );
        assert.deepEqual(
          frame.subarray(72, 76),
          Uint8Array.from([0xc0, ...Buffer.from("SPL", "ascii")]),
        );
        assert.equal(Boolean(frame[168] & 0x80), tx);
        assert.equal(Boolean(this.sim.mainIoShadow(0xfffba4) & 4), tx);
        const lcd = this.lcd();
        // Exclude L1/L2 only: 19 columns at the start of pages 1/2.
        out.push([
          concatBytes(frame.subarray(0, 60), frame.subarray(68, 182)),
          concatBytes(lcd.subarray(0, 160), lcd.subarray(179, 320), lcd.subarray(339)),
        ]);
        for (const query of ["TX;", "MS;", "ST;", "SM0;", "RM6;"]) {
          const reply = this.cat(query, { waitMs: 150 });
          assert.ok(reply.startsWith(query.slice(0, -1)), reply);
          out.push(reply);
        }
      }
      this.assertWdtHealthy();
      out.push([Uint8Array.from(this.sim.framBytes()), this.sim.status().framWriteCount]);
      return out;
    };

    const actual = exercise(cls.resolvedPatches);
    const baseline = cls.baselinePatches.filter(
      p => p !== "swr-meter" && p !== "swr-hold" && p !== "s-meter-hold",
    );
    this.restoreBaseline(
      this.session.bootSnapshot(baseline, cls.resolvedUpstreamPatches)[0],
    );
    assert.deepEqual(actual, exercise(baseline));
  }
}
