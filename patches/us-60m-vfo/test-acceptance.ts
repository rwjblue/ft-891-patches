/** Dual-MCU RadioSim acceptance tests for US 60 m VFO operation (us-60m-vfo). */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["display-bus", "badge-bus", "us-60m-vfo"] as const;

const PHDR = 0xfffba4;
const RX_BUSY_FLAGS = 0xff2017;
const JUMPER_LO = 0xff200b;
const REGION_FLAGS = 0xff200c;
const TX_POWER_BIAS_B = 0xff2401;
const TX_POWER_ALC = 0xff2403;

function latin1Bytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "latin1"));
}

function bytesContains(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

function u32beAt(bytes: Uint8Array): number {
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0;
}

const BADGE_60M = latin1Bytes("60M");
const BADGE_9W = latin1Bytes("\xc060M\xe09W ");
const BADGE_CH1 = latin1Bytes("\xc060M\xc0CH1");
const BADGE_CH2 = latin1Bytes("\xc060M\xc0CH2");
const BADGE_CH4 = latin1Bytes("\xc060M\xc0CH4");
const BADGE_CH5 = latin1Bytes("\xc060M\xc0CH5");

function seedPowerCalibration(testCase: RadioTestCase): void {
  // Seed distinct synthetic 5-point TX power curves (100/50/20/10/5 W) into FRAM
  // (0x005A + band * 15 -> 0xFF8BD4+) so 5 W, 9 W, 10 W, and 50 W produce distinct
  // hardware bias-B (0xFF2401) and ALC (0xFF2403) DAC targets.
  const fram = Uint8Array.from(testCase.sim.framBytes());
  const curve = new Uint8Array([
    0xc0, 0xc0, 0xc0, // 100 W
    0x90, 0x90, 0x90, // 50 W
    0x60, 0x60, 0x60, // 20 W
    0x40, 0x40, 0x40, // 10 W
    0x20, 0x20, 0x20, // 5 W
  ]);
  for (let band = 0; band < 11; band++) {
    fram.set(curve, 0x005a + band * 15);
  }
  testCase.sim.loadFram(fram);
  testCase.powerCycle();
}

export class Us60mVfoAcceptance extends RadioTestCase {
  static override readonly patches = BASE;

  badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  phdr(): number {
    return this.sim.mainIoShadow(PHDR);
  }

  bandOk(): boolean {
    return Boolean(this.ram(RX_BUSY_FLAGS, 1)[0] & 0x20);
  }

  assertTxAllowed(options: { cw: boolean; label: string }): void {
    const { cw, label } = options;
    if (cw) {
      // DATA PTT (rear key/tune line) keys a steady CW carrier in CW mode
      this.ptt(true, { data: true, settleMs: 160 });
    } else {
      this.ptt(true, { settleMs: 160 });
    }
    try {
      assert.equal(this.bandOk(), true, `${label}: band_ok bit 5 clear`);
      const ph = this.phdr();
      assert.notEqual(ph & 0x02, 0, `${label}: PA relay (PH1) low (phdr=0x${ph.toString(16)})`);
      assert.notEqual(ph & 0x04, 0, `${label}: RF gate (PH2) low (phdr=0x${ph.toString(16)})`);
    } finally {
      this.ptt(false, { settleMs: 160 });
    }
    assert.equal(this.phdr() & 0x06, 0, `${label}: PH1/PH2 stuck high after release`);
  }

  assertTxDeniedZeroTransient(options: { cw?: boolean; viaCat?: boolean; label: string }): void {
    const cw = options.cw ?? false;
    const viaCat = options.viaCat ?? false;
    const { label } = options;
    if (viaCat) {
      this.cat("TX1;", { waitMs: 10 });
    } else if (cw) {
      this.ptt(true, { data: true, settleMs: 0 });
    } else {
      this.ptt(true, { settleMs: 0 });
    }
    try {
      for (let step = 0; step < 40; step++) {
        // 40 * 5 ms = 200 ms across full sequencer startup
        this.advance(5);
        const ph = this.phdr();
        assert.equal(
          ph & 0x06,
          0,
          `${label}: transient PA/RF gate at ${(step + 1) * 5} ms (phdr=0x${ph.toString(16)})`,
        );
      }
      assert.equal(this.bandOk(), false, `${label}: band_ok unexpectedly set`);
    } finally {
      if (viaCat) {
        this.cat("TX0;", { waitMs: 120 });
      } else {
        this.ptt(false, { settleMs: 120 });
      }
    }
  }

  test_cw_channels_subband_edges_and_badges(): void {
    this.cat("PC050;BI1;");
    // All 4 discrete 100 W channels in CW-U (MD03) and CW-L (MD07)
    const discrete: readonly (readonly [string, Uint8Array, string])[] = [
      ["005332000", BADGE_CH1, "CH1"],
      ["005348000", BADGE_CH2, "CH2"],
      ["005373000", BADGE_CH4, "CH4"],
      ["005405000", BADGE_CH5, "CH5"],
    ];
    for (const modeCmd of ["MD03;", "MD07;"]) {
      this.cat(modeCmd, { waitMs: 100 });
      for (const [freq, badge, tag] of discrete) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(this.cat("PC;"), "PC050;", `${modeCmd} ${tag}`);
        assert.ok(bytesContains(this.badges(), badge), `${modeCmd} ${tag} badge missing`);
        this.assertTxAllowed({ cw: true, label: `${modeCmd} ${tag}` });
      }

      // Off-by-10-Hz from discrete channel denied with no badge
      this.cat("FA005332010;", { waitMs: 120 });
      assert.equal(bytesContains(this.badges(), BADGE_60M), false);
      this.assertTxDeniedZeroTransient({ cw: true, label: `${modeCmd} Ch1+10Hz` });

      // Contiguous sub-band guarded edges [5351.8, 5366.2] kHz
      for (const freq of ["005351800", "005358500", "005366200"]) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(this.cat("PC;"), "PC009;", `${modeCmd} ${freq}`);
        assert.ok(bytesContains(this.badges(), BADGE_9W), `${modeCmd} ${freq}`);
        this.assertTxAllowed({ cw: true, label: `${modeCmd} ${freq}` });
      }

      // Guard zone and gaps denied with zero transient RF
      for (const freq of ["005351790", "005366210", "005340000", "005390000"]) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(bytesContains(this.badges(), BADGE_60M), false, `${modeCmd} ${freq}`);
        this.assertTxDeniedZeroTransient({ cw: true, label: `${modeCmd} ${freq}` });
      }
    }

    // Physical CW keyer paddle (dot) also transmits cleanly in sub-band
    this.cat("MD03;FA005358500;BI1;", { waitMs: 120 });
    this.cwKey({ dot: true, settleMs: 160 });
    try {
      assert.notEqual(this.phdr() & 0x04, 0, "CW paddle did not key RF gate");
    } finally {
      this.cwKey({ dot: false, settleMs: 260 });
    }
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.cat("PC050;MD03;", { waitMs: 150 });
    this.cat("FA005358500;", { waitMs: 150 });
    this.setMeters({ smeter: 12, settleMs: 800 });
    assert.ok(bytesContains(this.badges(), BADGE_9W));
    const subbandFb = Uint8Array.from(this.lcd());

    this.cat("FA005332000;", { waitMs: 150 });
    this.advance(180);
    assert.ok(bytesContains(this.badges(), BADGE_CH1));
    const ch1Fb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("us-60m-vfo", [
      { fb: subbandFb, label: "Contiguous sub-band (60M / 9W)" },
      { fb: ch1Fb, label: "Discrete channel 1 (60M / CH1)" },
    ]);
  }

  test_usb_and_data_u_channels_edges_and_badges(): void {
    this.cat("PC050;");
    const discrete: readonly (readonly [string, Uint8Array, string])[] = [
      ["005330500", BADGE_CH1, "CH1"],
      ["005346500", BADGE_CH2, "CH2"],
      ["005371500", BADGE_CH4, "CH4"],
      ["005403500", BADGE_CH5, "CH5"],
    ];
    for (const modeCmd of ["MD02;", "MD0C;"]) {
      // USB, DATA-U
      this.cat(modeCmd, { waitMs: 100 });
      for (const [freq, badge, tag] of discrete) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(this.cat("PC;"), "PC050;", `${modeCmd} ${tag}`);
        assert.ok(bytesContains(this.badges(), badge), `${modeCmd} ${tag}`);
        this.assertTxAllowed({ cw: false, label: `${modeCmd} ${tag}` });
      }

      // Center frequency (1.5 kHz high) denied in USB/DATA-U
      this.cat("FA005332000;", { waitMs: 120 });
      assert.equal(bytesContains(this.badges(), BADGE_60M), false);
      this.assertTxDeniedZeroTransient({ label: `${modeCmd} center 5332` });

      // Contiguous sub-band [5351.5, 5363.5] kHz allowed + 9 W cap + badge
      for (const freq of ["005351500", "005357000", "005363500"]) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(this.cat("PC;"), "PC009;", `${modeCmd} ${freq}`);
        assert.ok(bytesContains(this.badges(), BADGE_9W), `${modeCmd} ${freq}`);
        this.assertTxAllowed({ cw: false, label: `${modeCmd} ${freq}` });
      }

      // Above 5363.5 (upper sideband would spill past 5366.5) & below 5351.5 denied
      for (const freq of ["005351490", "005363510", "005365000"]) {
        this.cat(`FA${freq};`, { waitMs: 120 });
        assert.equal(bytesContains(this.badges(), BADGE_60M), false, `${modeCmd} ${freq}`);
        this.assertTxDeniedZeroTransient({ label: `${modeCmd} ${freq}` });
      }
    }

    this.assertWdtHealthy();
  }

  test_disallowed_modes_split_clarifier_cw_auto_and_non_us(): void {
    // Disallowed modes: LSB(01), FM(04), AM(05), RTTY-L(06), DATA-L(08), RTTY-U(09)
    for (const modeCmd of ["MD01;", "MD04;", "MD05;", "MD06;", "MD08;", "MD09;"]) {
      this.cat(`${modeCmd}FA005357000;`, { waitMs: 120 });
      assert.equal(
        bytesContains(this.badges(), BADGE_60M),
        false,
        `${modeCmd} should not show badge`,
      );
      this.assertTxDeniedZeroTransient({ label: `disallowed ${modeCmd}` });
      // Rear DATA PTT also stays inhibited in disallowed modes
      this.assertTxDeniedZeroTransient({ cw: true, label: `data-ptt ${modeCmd}` });
    }

    // CW AUTO MODE (07-12 = ON) from USB at 5365.0 (outside USB, inside CW) stays denied
    this.cat("EX07121;MD02;FA005365000;BI1;", { waitMs: 120 });
    this.cwKey({ dot: true, settleMs: 0 });
    try {
      for (let i = 0; i < 40; i++) {
        this.advance(5);
        assert.equal(this.phdr() & 0x06, 0, "CW AUTO MODE bypassed USB bound");
      }
    } finally {
      this.cwKey({ dot: false, settleMs: 150 });
      this.cat("EX07120;", { waitMs: 80 });
    }

    // SPLIT denied even when both VFOs are inside the CW sub-band
    this.cat("MD03;FA005358500;FB005360000;ST1;", { waitMs: 120 });
    assert.equal(bytesContains(this.badges(), BADGE_60M), false);
    this.assertTxDeniedZeroTransient({ cw: true, label: "SPLIT" });
    this.cat("ST0;", { waitMs: 100 });

    // RIT (05-18 = RX CLAR) allowed; XIT (TX CLAR) and TRX CLAR denied
    this.cat("MD03;FA005358500;EX05180;CF010;RU0200;", { waitMs: 120 });
    assert.ok(bytesContains(this.badges(), BADGE_9W));
    this.assertTxAllowed({ cw: true, label: "RIT allowed" });

    const clarModes: readonly (readonly [string, string])[] = [
      ["EX05181;", "XIT"],
      ["EX05182;", "TRX"],
    ];
    for (const [clarMode, tag] of clarModes) {
      this.cat(clarMode, { waitMs: 120 });
      assert.equal(bytesContains(this.badges(), BADGE_60M), false, `${tag} badge`);
      this.assertTxDeniedZeroTransient({ cw: true, label: tag });
    }
    this.cat("CF000;EX05180;", { waitMs: 100 });

    // CAT TX1; denied on gap
    this.cat("MD02;FA005340000;", { waitMs: 120 });
    this.assertTxDeniedZeroTransient({ viaCat: true, label: "CAT TX1 gap" });

    // Real Japan boot via FRAM jumper_config_lo = 0x01 -> patch is a complete no-op
    this.cat("MD03;FA005358500;PC050;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC009;");
    const fr = Uint8Array.from(this.sim.framBytes());
    fr[7] = 0x01; // Japan region
    this.sim.loadFram(fr);
    this.powerCycle();
    assert.equal(this.ram(JUMPER_LO, 1)[0], 0x01);
    assert.equal(this.ram(REGION_FLAGS, 1)[0] & 0xe0, 0xc0);
    this.cat("MD03;FA005358500;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(bytesContains(this.badges(), BADGE_60M), false);
    this.assertTxDeniedZeroTransient({ cw: true, label: "Japan unit" });

    // Real MARS-unlocked US boot via FRAM jumper_config_lo = 0x40 -> patch stays no-op
    fr[7] = 0x40; // US region 0 + MARS bit 6
    this.sim.loadFram(fr);
    this.powerCycle();
    assert.equal(this.ram(JUMPER_LO, 1)[0], 0x40);
    this.cat("MD03;FA005358500;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(bytesContains(this.badges(), BADGE_60M), false);
    this.assertWdtHealthy();
  }

  #measureDacTargets(options: { cw?: boolean } = {}): readonly [number, number] {
    const cw = options.cw ?? true;
    if (cw) {
      this.ptt(true, { data: true, settleMs: 180 });
    } else {
      this.ptt(true, { settleMs: 180 });
    }
    try {
      const bias = this.ram(TX_POWER_BIAS_B, 1)[0];
      const alc = this.ram(TX_POWER_ALC, 1)[0];
      return [bias, alc];
    } finally {
      this.ptt(false, { settleMs: 180 });
    }
  }

  test_power_cap_cat_ai_fram_and_factory_memories(): void {
    seedPowerCalibration(this);
    // Configure 50 W on HF SSB and CW, verify FRAM bytes before/after
    this.cat("MD03;FA014060000;PC050;MD02;PC050;MD03;", { waitMs: 150 });
    assert.equal(this.cat("PC;"), "PC050;");
    const framBefore = Uint8Array.from(this.fram(0x0250, 0x30));

    // Capture reference DAC targets on 60 m Ch 1 at explicit 9 W vs 50 W
    this.cat("MD03;FA005332000;PC009;", { waitMs: 150 });
    const dac9w = this.#measureDacTargets({ cw: true });
    this.cat("PC050;", { waitMs: 150 });
    const dac50w = this.#measureDacTargets({ cw: true });
    assert.notDeepEqual(dac9w, dac50w);

    // Enable CAT Auto Information (AI1;) and tune into 5358.5 kHz -> emits PC009;
    this.cat("AI1;", { waitMs: 120 });
    const replyIn = this.cat("FA005358500;", { waitMs: 250 });
    assert.ok(
      replyIn.includes("PC009;"),
      `expected AI PC009; on entry, got ${JSON.stringify(replyIn)}`,
    );
    assert.equal(this.cat("PC;"), "PC009;");
    assert.deepEqual(this.#measureDacTargets({ cw: true }), dac9w);

    // Lower setting (6 W) stays 6 W inside sub-band, then restore 50 W
    this.cat("PC006;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC006;");
    this.cat("PC050;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC009;");

    // Tune out to Ch 1 (5332.0 kHz) -> emits PC050; and restores 50 W DAC target
    const replyOut = this.cat("FA005332000;", { waitMs: 250 });
    assert.ok(
      replyOut.includes("PC050;"),
      `expected AI PC050; on exit, got ${JSON.stringify(replyOut)}`,
    );
    assert.equal(this.cat("PC;"), "PC050;");
    assert.deepEqual(this.#measureDacTargets({ cw: true }), dac50w);
    this.cat("AI0;", { waitMs: 100 });

    // Factory memories: M-503 & M-508 capped to 9 W + 60M/9W badge; M-501 stays 50 W, no badge
    this.cat("MC503;", { waitMs: 150 });
    assert.equal(this.cat("PC;"), "PC009;");
    assert.ok(bytesContains(this.badges(), BADGE_9W));
    assert.deepEqual(this.#measureDacTargets({ cw: false }), dac9w);

    this.cat("MC508;", { waitMs: 150 });
    assert.equal(this.cat("PC;"), "PC009;");
    assert.ok(bytesContains(this.badges(), BADGE_9W));
    assert.deepEqual(this.#measureDacTargets({ cw: true }), dac9w);

    this.cat("MC501;", { waitMs: 150 });
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(bytesContains(this.badges(), BADGE_60M), false);
    assert.deepEqual(this.#measureDacTargets({ cw: false }), dac50w);

    // Return to VFO 20 m: FRAM power preferences untouched even across power cycle
    this.cat("VM;MD03;FA014060000;", { waitMs: 150 });
    assert.equal(this.cat("PC;"), "PC050;");
    assert.deepEqual(this.fram(0x0250, 0x30), framBefore);
    this.powerCycle();
    assert.equal(this.cat("PC;"), "PC050;");
    this.assertWdtHealthy();
  }

  test_live_tx_dial_clamp_on_edges_and_discrete_channels(): void {
    // At CW lower guard edge 5351.8 kHz, stepping down while keyed cannot cross edge
    this.cat("MD03;FA005351800;", { waitMs: 120 });
    this.ptt(true, { data: true, settleMs: 160 });
    try {
      assert.notEqual(this.phdr() & 0x04, 0);
      this.turnVfo(-3, { settleMs: 160 });
      const freqAfterDown = u32beAt(this.ram(0xff20ba, 4));
      assert.equal(freqAfterDown, 5351800);

      // Stepping up inside sub-band moves smoothly
      this.turnVfo(3, { settleMs: 160 });
      const freqAfterUp = u32beAt(this.ram(0xff20ba, 4));
      assert.ok(freqAfterUp > 5351800, `freqAfterUp=${freqAfterUp}`);
      assert.ok(freqAfterUp <= 5366200, `freqAfterUp=${freqAfterUp}`);
    } finally {
      this.ptt(false, { settleMs: 160 });
    }

    // At USB upper edge 5363.5 kHz, stepping up while keyed cannot cross edge
    this.cat("MD02;FA005363500;", { waitMs: 120 });
    this.ptt(true, { settleMs: 160 });
    try {
      assert.notEqual(this.phdr() & 0x04, 0);
      this.turnVfo(3, { settleMs: 160 });
      assert.equal(u32beAt(this.ram(0xff20ba, 4)), 5363500);
      // Stock rejects CAT FA out-of-band change during TX
      assert.equal(this.cat("FA005340000;", { waitMs: 100 }), "?;");
      assert.equal(u32beAt(this.ram(0xff20ba, 4)), 5363500);
    } finally {
      this.ptt(false, { settleMs: 160 });
    }

    // On discrete Ch 1 (5332.0 CW), turning dial while keyed refuses to step off-channel
    this.cat("MD03;FA005332000;", { waitMs: 120 });
    this.ptt(true, { data: true, settleMs: 160 });
    try {
      assert.notEqual(this.phdr() & 0x04, 0);
      this.turnVfo(2, { settleMs: 160 });
      assert.equal(u32beAt(this.ram(0xff20ba, 4)), 5332000);
      this.turnVfo(-2, { settleMs: 160 });
      assert.equal(u32beAt(this.ram(0xff20ba, 4)), 5332000);
    } finally {
      this.ptt(false, { settleMs: 160 });
    }
    this.assertWdtHealthy();
  }
}

export class StackedUs60mWithTxBus extends RadioTestCase {
  static override readonly patches = [
    ...BASE,
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_quick_tune_composes_with_60m_and_5w_cap(): void {
    seedPowerCalibration(this);
    // Eligible 60 m CW sub-band: Quick Tune keys at 5 W (not 9 W!) and badge stays clean
    this.cat("MD03;FA005358500;PC050;", { waitMs: 120 });
    assert.equal(this.cat("PC;"), "PC009;");
    assert.ok(bytesContains(this.badges(), BADGE_9W));
    this.startQuickTune();
    assert.notEqual(
      this.sim.mainIoShadow(PHDR) & 0x04,
      0,
      "Quick Tune did not key on 60 m CW",
    );
    assert.equal(this.ram(TX_POWER_BIAS_B, 1)[0], 0x20);
    assert.equal(this.ram(TX_POWER_ALC, 1)[0], 0x20);
    this.tap("MULTI", { settleMs: 200 });
    assert.equal(this.sim.mainIoShadow(PHDR) & 0x04, 0);

    // Raising the tune ceiling cannot bypass the earlier 9 W clamp.
    this.assertCat("EX191109;", "");
    this.startQuickTune();
    const reference = [
      Uint8Array.from(this.ram(TX_POWER_BIAS_B)),
      Uint8Array.from(this.ram(TX_POWER_ALC)),
    ] as const;
    this.tap("MULTI", { settleMs: 200 });
    this.assertCat("EX191110;", "");
    this.startQuickTune();
    assert.deepEqual([this.ram(TX_POWER_BIAS_B), this.ram(TX_POWER_ALC)], [...reference]);
    assert.notDeepEqual([...reference], [new Uint8Array([0x20]), new Uint8Array([0x20])]);
    this.tap("MULTI", { settleMs: 200 });

    // Disallowed mode (LSB) on 60 m: Quick Tune is rejected with zero RF gate
    this.cat("MD01;FA005358500;", { waitMs: 120 });
    this.highlightMod("QTUNE");
    this.press("MULTI", { settleMs: 0 });
    for (let i = 0; i < 30; i++) {
      this.advance(5);
      assert.equal(this.sim.mainIoShadow(PHDR) & 0x06, 0);
    }
    this.release("MULTI", { settleMs: 150 });
    this.assertWdtHealthy();
  }
}
