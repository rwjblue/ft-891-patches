/** CW Auto Hang Delay (`cw-hang`, Menu 19-16) dual-MCU RadioSim acceptance tests. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const CH_STATE = 0xff9660;
const CH_FRAM = 0x5ec4;
const TX_SEQ = 0xff23fc;
const HANG_TIMER = 0xff23de;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

class CwHangBase extends RadioTestCase {
  static override readonly patches: readonly string[] = ["cw-hang", "menu-bus"];

  protected readU16Be(addr: number): number {
    const b = this.ram(addr, 2);
    return (b[0] << 8) | b[1];
  }

  protected waitCleanRx(timeoutMs = 3000): void {
    this.waitUntil(
      () =>
        this.ram(TX_SEQ)[0] === 0 &&
        (this.ram(0xff2011)[0] & 0xc0) === 0 &&
        (this.sim.mainIoShadow(0xfffba4) & 0x06) === 0 &&
        this.ram(0xff8974)[0] === 0 &&
        this.ram(0xff895f)[0] === 0 &&
        this.ram(0xff8960)[0] === 0 &&
        (this.ram(0xff201f)[0] & 0xf0) === 0,
      { timeoutMs, pollMs: 10, description: "clean RX idle" },
    );
    // Let tx_poll observer run at least once on clean RX.
    this.advance(20);
  }

  protected setupSimplexCw(
    options: {
      wpm?: number;
      reverse?: boolean;
      bkin?: boolean;
      keyer?: boolean;
      stockDelayMs?: number;
      autoHang?: boolean;
      keyerType?: number;
      pcKeying?: number;
      fullQsk?: boolean;
    } = {},
  ): void {
    const {
      wpm = 20,
      reverse = false,
      bkin = true,
      keyer = true,
      stockDelayMs = 300,
      autoHang = true,
      keyerType = 3, // ELEKEY-B
      pcKeying = 0, // OFF
      fullQsk = false,
    } = options;
    const mode = reverse ? 7 : 3;
    this.cat(`FA014060000;MD0${mode};ST0;`, { waitMs: 200 });
    this.cat(
      `BI${bkin ? 1 : 0};KR${keyer ? 1 : 0};KS${String(wpm).padStart(3, "0")};SD${String(stockDelayMs).padStart(4, "0")};`,
      { waitMs: 200 },
    );
    this.cat(`EX0401${keyerType};EX0708${fullQsk ? 1 : 0};EX0712${pcKeying};`, { waitMs: 200 });
    this.cat(`EX1916${autoHang ? 1 : 0};`, { waitMs: 120 });
    assert.equal(this.cat("EX1916;"), `EX1916${autoHang ? 1 : 0};`);
    this.waitCleanRx();
  }

  /**
   * Tap a physical paddle contact and sample the initial cw_tx_hang_timer value
   * the instant tx_rx_seq_state enters state 5 (CW semi-break-in hang).
   */
  protected tapPaddleAndMeasureHang(
    options: { dot?: boolean; dash?: boolean; holdMs?: number; timeoutMs?: number } = {},
  ): number {
    const { dot = true, dash = false, holdMs = 18, timeoutMs = 2000 } = options;
    this.cwKey({ dot, dash, settleMs: holdMs });
    this.cwKey({ settleMs: 0 });
    let loadedHang = -1;
    let enteredHang = false;
    for (let ms = 0; ms < timeoutMs; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) {
        loadedHang = this.readU16Be(HANG_TIMER);
        enteredHang = true;
        break;
      }
    }
    assert.equal(enteredHang, true, "expected tx_rx_seq_state to enter state 5 (hang)");
    return loadedHang;
  }
}

export class CwHangCore extends CwHangBase {
  test_menu_cat_fram_persistence_and_corrupt_fallback(): void {
    // Default is FIXED (0); out-of-range write returns ?;.
    this.assertCat("EX1916;", "EX19160;");
    this.assertCat("EX19162;", "?;");

    // Seed corrupt FRAM (bad complement) + menu cursor on 18-03, power-cycle -> FIXED.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x156] = 0x9e;
    fram[0x157] = 3;
    fram[CH_FRAM] = 0x48;
    fram[CH_FRAM + 1] = 0x01;
    fram[CH_FRAM + 2] = 0x01;
    fram[CH_FRAM + 3] = 0x00; // bad complement
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1916;", "EX19160;");

    // Open Menu 18-03 -> scroll to 19-16 CW HANG, toggle, CLAR reset, commit AUTO.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("18-03", { editing: false });
    this.turnMulti(1);
    this.assertInMenu(159, { editing: false });
    const row = 0xff2a8c + 50 * this.ram(0xff8cd7)[0];
    assert.deepEqual(this.panelRam(row, 30), asciiBytes("19-16MODS      CW HANG        "));
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("FIXED     "));

    this.tap("MULTI");
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("AUTO      "));
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("FIXED     "));
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("AUTO      "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();

    this.assertFram(CH_FRAM, new Uint8Array([0x48, 0x01, 0x01, 0xfe]));
    this.powerCycle();
    this.assertCat("EX1916;", "EX19161;");
    this.assertWdtHealthy();
  }

  test_fixed_and_auto_scaling_across_speeds_and_cw_modes(): void {
    const cases: readonly (readonly [number, number, boolean])[] = [
      [4, 1500, false],
      [12, 800, false],
      [20, 480, false],
      [20, 480, true], // CW-R
      [30, 320, false],
      [60, 160, true], // CW-R
    ];

    for (const [wpm, wantAuto, reverse] of cases) {
      // FIXED mode must match stock 300 ms exactly.
      this.setupSimplexCw({ wpm, reverse, stockDelayMs: 300, autoHang: false });
      const fixedHang = this.tapPaddleAndMeasureHang();
      assert.ok(
        Math.abs(fixedHang - 300) <= 2,
        `FIXED wpm=${wpm} rev=${reverse}: got ${fixedHang}, want 300`,
      );
      this.waitCleanRx();

      // AUTO mode must load min(1500, 8 * floor(1200 / WPM)) while leaving SD/EX0709 untouched.
      this.cat("EX19161;", { waitMs: 120 });
      const autoHang = this.tapPaddleAndMeasureHang();
      assert.ok(
        Math.abs(autoHang - wantAuto) <= 2,
        `AUTO wpm=${wpm} rev=${reverse}: got ${autoHang}, want ${wantAuto}`,
      );
      this.waitCleanRx();
      assert.equal(this.cat("SD;"), "SD0300;");
      assert.equal(this.cat("EX0709;"), "EX07090300;");
    }
    this.assertWdtHealthy();
  }

  test_rekey_mid_send_and_mid_hang_speed_changes_and_busy_writes(): void {
    this.setupSimplexCw({ wpm: 12, stockDelayMs: 300, autoHang: true });

    // Enter AUTO hang at 12 WPM (~800 ms).
    const firstHang = this.tapPaddleAndMeasureHang();
    assert.ok(Math.abs(firstHang - 800) <= 2, `12 WPM hang=${firstHang}`);

    // Busy write during hang must leave EX1916 unchanged (still AUTO = 1) and FRAM unchanged.
    const framBefore = Uint8Array.from(this.sim.framBytes());
    this.cat("EX19160;", { waitMs: 60 });
    assert.equal(this.cat("EX1916;"), "EX19161;");
    assert.deepEqual(
      this.sim.framBytes().subarray(CH_FRAM, CH_FRAM + 4),
      framBefore.subarray(CH_FRAM, CH_FRAM + 4),
    );

    // Changing speed to 30 WPM while hang is ALREADY armed must NOT resize running countdown.
    this.cat("KS030;", { waitMs: 60 });
    assert.equal(this.ram(TX_SEQ)[0], 5, "should still be in state 5 hang");
    const remainingDuringHang = this.readU16Be(HANG_TIMER);
    assert.ok(
      remainingDuringHang > 450,
      `running hang should not have shrunk to 320 ms (remaining=${remainingDuringHang})`,
    );

    // Rekey before hang expires -> next hang uses the newly synced 30 WPM (320 ms).
    const rekeyHang = this.tapPaddleAndMeasureHang({ holdMs: 18 });
    assert.ok(Math.abs(rekeyHang - 320) <= 2, `rekey at 30 WPM hang=${rekeyHang}`);

    // Let hang expire cleanly to RX, then verify clean-RX write succeeds.
    this.waitCleanRx();
    this.cat("EX19160;", { waitMs: 120 });
    assert.equal(this.cat("EX1916;"), "EX19160;");
    this.assertWdtHealthy();
  }

  test_excluded_sources_and_modes_stay_stock(): void {
    // 1. Straight key (KR0) -> stock 300 ms
    this.setupSimplexCw({ wpm: 12, keyer: false, stockDelayMs: 300, autoHang: true });
    const skHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 80 });
    assert.ok(Math.abs(skHang - 300) <= 2, `straight key KR0 hang=${skHang}`);
    this.waitCleanRx();

    // 2. BUG keyer type (04-01 = 1) -> stock 300 ms even on auto-dot paddle
    this.setupSimplexCw({ wpm: 12, keyerType: 1, stockDelayMs: 300, autoHang: true });
    const bugHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(bugHang - 300) <= 2, `BUG hang=${bugHang}`);
    this.waitCleanRx();

    // 3. 07-12 PC KEYING != OFF (DAKY = 1) -> stock 300 ms even with physical paddle
    this.setupSimplexCw({ wpm: 12, pcKeying: 1, stockDelayMs: 300, autoHang: true });
    const pcHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(pcHang - 300) <= 2, `PC KEYING hang=${pcHang}`);
    this.waitCleanRx();

    // 4. SPLIT ON (VFO-B copied from VFO-A so TX VFO is CW with BI1) -> stock 300 ms
    this.setupSimplexCw({ wpm: 12, stockDelayMs: 300, autoHang: true });
    this.cat("AB;ST1;", { waitMs: 200 });
    const splitHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(splitHang - 300) <= 2, `SPLIT hang=${splitHang}`);
    this.waitCleanRx();
    this.cat("ST0;", { waitMs: 150 });

    // 5. Full QSK (07-08 FULL) -> never enters state 5 hang, returns cleanly to RX
    this.setupSimplexCw({ wpm: 12, fullQsk: true, stockDelayMs: 300, autoHang: true });
    this.cwKey({ dot: true, settleMs: 18 });
    this.cwKey({ settleMs: 0 });
    let sawHang = false;
    for (let ms = 0; ms < 400; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) sawHang = true;
    }
    assert.equal(sawHang, false, "FULL QSK must not enter state 5 semi-break-in hang");
    this.waitCleanRx();

    // 6. Break-In OFF (BI0) -> sidetone practice only, never transmits
    this.setupSimplexCw({ wpm: 12, bkin: false, stockDelayMs: 300, autoHang: true });
    this.cwKey({ dot: true, settleMs: 18 });
    this.cwKey({ settleMs: 0 });
    for (let ms = 0; ms < 250; ms++) {
      this.advance(1);
      assert.equal(this.ram(TX_SEQ)[0], 0);
      assert.equal(this.dsp().txActive, false);
    }
    this.assertWdtHealthy();
  }

  test_memory_playback_and_competing_overlaps_veto_until_clean_rx(): void {
    this.setupSimplexCw({ wpm: 12, stockDelayMs: 300, autoHang: true });

    // 1. CW text memory playback (CAT KY) final element -> stock 300 ms
    this.assertCat("EX04070;", "");
    this.assertCat("KM1E};", "");
    this.assertCat("KY6;", "");
    let memHang = -1;
    for (let ms = 0; ms < 2000; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) {
        memHang = this.readU16Be(HANG_TIMER);
        break;
      }
    }
    assert.ok(Math.abs(memHang - 300) <= 2, `CW memory final hang=${memHang}, want 300`);
    this.waitCleanRx();

    // 2. Paddle interrupts active CW memory playback -> pre-call vetoes to stock 300 ms
    this.assertCat("KM1CQ};", "");
    this.assertCat("KY6;", "");
    this.waitUntil(() => (this.ram(0xff202e)[0] & 0x40) !== 0, {
      timeoutMs: 1000,
      pollMs: 5,
      description: "CW memory playback active",
    });
    const intrHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(intrHang - 300) <= 2, `interrupted memory hang=${intrHang}, want 300`);
    this.waitCleanRx();

    // Clean RX recovered -> next live paddle tap uses AUTO (800 ms at 12 WPM).
    const recoveredHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(recoveredHang - 800) <= 2, `post-memory clean RX hang=${recoveredHang}`);
    this.waitCleanRx();

    // 3. Competing overlaps during live paddle TX (MIC PTT, DATA PTT, TX-REQ, MOX, CAT TX)
    //    even when cleared BEFORE hang entry -> veto persists to hang (300 ms), then recovers.
    const overlaps: readonly (readonly [string, () => void, () => void])[] = [
      ["MIC PTT", () => this.ptt(true, { settleMs: 15 }), () => this.ptt(false, { settleMs: 5 })],
      [
        "DATA PTT",
        () => this.ptt(true, { data: true, settleMs: 15 }),
        () => this.ptt(false, { data: true, settleMs: 5 }),
      ],
      [
        "TX-REQ",
        () => this.cwKey({ dot: true, txReq: true, settleMs: 15 }),
        () => this.cwKey({ dot: true, txReq: false, settleMs: 5 }),
      ],
      ["MOX", () => this.cat("MX1;", { waitMs: 30 }), () => this.cat("MX0;", { waitMs: 20 })],
      ["CAT TX", () => this.cat("TX1;", { waitMs: 30 }), () => this.cat("TX0;", { waitMs: 20 })],
    ];

    for (const [label, assertOverlap, clearOverlap] of overlaps) {
      // Hold paddle long enough to stay in active TX state 3 while overlap pulses and clears.
      this.cwKey({ dot: true, settleMs: 60 });
      assertOverlap();
      clearOverlap();
      this.cwKey({ settleMs: 0 });
      let overlapHang = -1;
      for (let ms = 0; ms < 1500; ms++) {
        this.advance(1);
        if (this.ram(TX_SEQ)[0] === 5) {
          overlapHang = this.readU16Be(HANG_TIMER);
          break;
        }
      }
      assert.ok(
        Math.abs(overlapHang - 300) <= 2,
        `${label} overlap hang=${overlapHang}, want stock 300`,
      );
      this.waitCleanRx();

      // Verify clean-RX recovery back to AUTO (800 ms).
      const afterHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
      assert.ok(
        Math.abs(afterHang - 800) <= 2,
        `${label} clean-RX recovery hang=${afterHang}, want 800`,
      );
      this.waitCleanRx();
    }
    this.assertWdtHealthy();
  }

  test_held_paddle_at_boot_and_standby_wake(): void {
    // Persist AUTO and 12 WPM + 300 ms stock delay first.
    this.setupSimplexCw({ wpm: 12, stockDelayMs: 300, autoHang: true });

    // Hold paddle across cold boot -> stock boot interlock (state 11) must hold until released.
    const savedFram = Uint8Array.from(this.sim.framBytes());
    this.cwKey({ dot: true, settleMs: 0 });
    this.sim.loadFram(savedFram);
    this.sim.reset();
    this.advance(1200);
    assert.notEqual(this.ram(TX_SEQ)[0], 3, "held paddle at boot must not transmit");

    // Release paddle -> recovers to clean RX, loads AUTO from FRAM, and AUTO works.
    this.cwKey({ settleMs: 0 });
    this.waitCleanRx(4000);
    assert.equal(this.cat("EX1916;"), "EX19161;");
    const bootHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(bootHang - 800) <= 2, `post-boot-interlock hang=${bootHang}`);
    this.waitCleanRx();

    // Soft standby via PS0; then reboot/wake preserves FRAM AUTO preference.
    this.sim.catWrite("PS0;");
    this.waitUntil(() => this.sim.mainIoShadow(0xfffdc6) === 0xc8, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "MAIN enters Software Standby on PS0;",
    });
    this.powerCycle();
    this.waitCleanRx();
    assert.equal(this.cat("EX1916;"), "EX19161;");
    const wakeHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(wakeHang - 800) <= 2, `post-standby wake hang=${wakeHang}`);
    this.waitCleanRx();
    this.assertWdtHealthy();
  }
}

export class CwHangStacked extends CwHangBase {
  static override readonly patches: readonly string[] = [
    "cw-hang",
    "cw-decode",
    "menu-bus",
    "display-bus",
    "function-pages",
    "lifecycle-bus",
    "key-bus",
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "profiles",
    "tx-bus",
    "quick-tune",
    "swr-meter",
    "swr-sweep",
    "swr-replay",
  ];

  test_shortcuts_profiles_cw_decode_and_tx_bus_coexistence(): void {
    this.setupSimplexCw({ wpm: 20, stockDelayMs: 300, autoHang: false });

    // 1. Bind Menu 19-16 to F+A (Menu Favorites) and toggle FIXED <-> AUTO on RX.
    this.assertCat("FK01Q,FAV,A,MENU:1916;", "FK01Q,FAV,A,MENU:1916,Y;");
    this.assertCat("FK01W,FAV,A,MENU:1916;", "FK01V,FAV,A,MENU:1916;");
    this.chord("F", "A");
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertCat("EX1916;", "EX19161;");

    // 2. Profiles recall stock 07-09 and KS, leaving 19-16 CW HANG unchanged.
    this.cat("SD0500;", { waitMs: 120 });
    this.openProfiles();
    this.longHold("MULTI"); // save slot 1 with SD=500
    this.assertOnOperatingScreen();
    this.cat("SD0300;EX19160;", { waitMs: 150 });
    this.openProfiles();
    this.tap("MULTI"); // load slot 1 -> restores SD=500, leaves CW HANG = FIXED (0)
    this.assertOnOperatingScreen();
    assert.equal(this.cat("SD;"), "SD0500;");
    assert.equal(this.cat("EX1916;"), "EX19160;");

    // 3. Coexistence with cw-decode: live paddle decodes AND uses AUTO hang (480 ms at 20 WPM).
    this.cat("EX19101;EX19161;KS020;", { waitMs: 150 });
    const hang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(hang - 480) <= 2, `stacked cw-decode AUTO hang=${hang}`);
    this.waitCleanRx();
    assert.equal(this.subLine({ board: "panel" }), "              E");
    this.cat("EX19100;", { waitMs: 120 });

    // 4. Quick Tune (tx-bus) stays on stock path and recovers cleanly to AUTO afterward.
    this.setMeters({ fwdPower: 100, revPower: 0 });
    this.startQuickTune();
    this.advance(200);
    // Cancel Quick Tune cleanly and wait for full clean RX drain.
    this.tap("MULTI");
    this.waitCleanRx(4000);
    const postQtHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(postQtHang - 480) <= 2, `post-Quick-Tune AUTO hang=${postQtHang}`);
    this.waitCleanRx();

    // 5. SWR Sweep (tx-bus) request/cancel drains cleanly and recovers to AUTO.
    this.highlightMod("SWEEP");
    this.tap("MULTI");
    this.advance(200);
    this.tap("MULTI"); // start sweep
    this.advance(250);
    this.tap("MULTI"); // cancel/abort sweep
    this.advance(200);
    this.tap("F"); // exit sweep screen if open
    this.waitCleanRx(5000);
    const postSweepHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(postSweepHang - 480) <= 2, `post-SWR-Sweep AUTO hang=${postSweepHang}`);
    this.waitCleanRx();
    assert.equal(this.ram(CH_STATE + 4)[0], 0xa5);
    this.assertWdtHealthy();
  }
}
