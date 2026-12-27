/** Dual-MCU RadioSim acceptance tests for FT-891 Band Scope Auto Level (scope-auto-level). */

import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { join } from "node:path";
import {
  applyRegionChecked,
  patchRegions,
  RadioTestCase,
  readUpstreamPatch,
  SkipTestError,
  UPSTREAM_RECOMMENDED,
  type AcceptanceSession,
} from "../../tools/acceptance.ts";

// MAIN 01-10 RAM & FRAM addresses
const MAIN_TUNER_ACTIVE_FLAGS = 0xff202b; // bit 1 = band scope screen active
const MAIN_STARTUP_SCOPE_BLOCK = 0xff2ae8; // 184-byte scope block inside 0x70 frame
const MAIN_SCOPE_WINDOW_OFFSET = 0xff8a58; // window offset into scope_bins_buf (+20)
const MAIN_SCOPE_BINS_BUF = 0xff8a59; // 191-byte raw sweep buffer
const MAIN_SAL_RAM_MAGIC = 0xff8ff0; // 0x5341 ('SA')
const MAIN_SAL_ENABLED = 0xff8ff2; // 1 = AUT, 0 = manual LV1..LV3

const FRAM_SCOPE_FLAGS = 0x0184;
const FRAM_SAL_BASE = 0x5b62;
const SAL_FRAM_MAGIC = 0xa9;

// PANEL 01-01 RAM addresses
const PANEL_LCD_FB = 0xff24f6; // 6 pages x 160 columns = 960 B
const PANEL_SCOPE_LEVEL = 0xff2b8f;
const PANEL_SCOPE_BINS = 0xff2b9e; // 151 received scope bins
const PANEL_SCOPE_SOFTKEY_C = 0xff2c41; // 6-byte [C] softkey

const SAL_PX_LUT: readonly number[] = [
  0, 52, 57, 65, 73, 81, 89, 97, 105, 113, 121, 129, 137, 147, 157, 165, 173, 181, 189, 197, 205,
  213, 221, 229, 237, 250,
];

function latin1Bytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "latin1"));
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function popcount8(byte: number): number {
  let v = byte & 0xff;
  let c = 0;
  while (v !== 0) {
    v &= v - 1;
    c += 1;
  }
  return c;
}

function panelBarHeight(binVal: number, levelOffset = 0): number {
  let h: number;
  if (binVal >= 0xfa) {
    h = 25;
  } else if (binVal >= 0x96) {
    const d = binVal - 0x96;
    h = Math.trunc(d / 8) + (d % 8 > 3 ? 1 : 0) + 13;
  } else if (binVal >= 0x33) {
    const d = binVal - 0x32;
    h = Math.trunc(d / 8) + (d % 8 > 3 ? 1 : 0) + 1;
  } else {
    h = 0;
  }
  if (levelOffset === 1) return Math.max(0, h - 8);
  if (levelOffset >= 2) return Math.max(0, h - 16);
  return h;
}

const VALID_SCOPE_C_LABELS = ["AUT", "LV1", "LV2", "LV3"].map(latin1Bytes);
const SOFTKEY_AUT = latin1Bytes("\x83AUT  ");
const SOFTKEY_LV1 = latin1Bytes("\x03LV1  ");
const SOFTKEY_LV2 = latin1Bytes("\x03LV2  ");
const SOFTKEY_LV3 = latin1Bytes("\x03LV3  ");

export class ScopeAutoLevelAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "scope-auto-level"] as const;

  #setMainRam(addr: number, data: Uint8Array): void {
    this.pokeMainRam(addr, data);
    this.assertRam(addr, data);
  }

  #enterScope(): void {
    if ((this.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02) === 0) {
      this.assertSoftkey(1, "SCP");
      this.tap("B", { settleMs: 400 });
    }
    this.waitUntil(() => Boolean(this.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02), {
      timeoutMs: 1000,
      pollMs: 20,
      description: "band scope screen active",
    });
    // Wait for PANEL to receive and render the 0x21 scope frame.
    this.waitUntil(
      () => {
        const label = this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6).subarray(1, 4);
        return VALID_SCOPE_C_LABELS.some(cand => bytesEqual(label, cand));
      },
      {
        timeoutMs: 1000,
        pollMs: 20,
        description: "PANEL scope softkey [C] received",
      },
    );
  }

  #injectFrozenSweep(bins151: Uint8Array): void {
    // Write 151 synthetic bins into the visible window of MAIN scope_bins_buf.
    assert.equal(bins151.length, 151);
    const winOff = this.ram(MAIN_SCOPE_WINDOW_OFFSET, 1)[0];
    const dst = MAIN_SCOPE_BINS_BUF + ((winOff + 20) & 0xff);
    this.#setMainRam(dst, bins151);
    // Allow MAIN to build/diff/send 0x21 and PANEL to render it.
    this.advance(350);
  }

  #lcdColLitCount(colX: number, pages: readonly number[] = [1, 2, 3, 4]): number {
    const fb = this.panelRam(PANEL_LCD_FB, 960);
    let total = 0;
    for (const p of pages) {
      total += popcount8(fb[p * 160 + colX]);
    }
    return total;
  }

  #softkeyCLitPixels(): number {
    // Count lit pixels inside softkey [C] box (page 5, x = 103..129).
    const fb = this.panelRam(PANEL_LCD_FB, 960);
    const page5 = fb.subarray(5 * 160, 6 * 160);
    let total = 0;
    for (let x = 103; x < 130; x++) {
      total += popcount8(page5[x]);
    }
    return total;
  }

  test_fresh_boot_defaults_to_aut_and_startup_0x70_hook(): void {
    // On fresh boot (blank FRAM), startup 0x70 message already ran _sal_startup_scope
    // and initialized RAM cache to ON (AUT) without touching FRAM yet.
    this.assertRam(MAIN_SAL_RAM_MAGIC, new Uint8Array([0x53, 0x41]));
    this.assertRam(MAIN_SAL_ENABLED, new Uint8Array([0x01]));
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([0xff, 0xff]));

    // Verify startup 0x70 scope block had offset=0 and inverted AUT softkey [C].
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK, new Uint8Array([0x00]));
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK + 178, SOFTKEY_AUT);

    // Enter Band Scope: PANEL receives inverted AUT (attr 0x83, non-blinking).
    this.#enterScope();
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x00]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    // All-zero pre-sweep buffer stays 0 (0 px) in AUT mode.
    this.#injectFrozenSweep(new Uint8Array(151));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_BINS, 151), new Uint8Array(151));
    this.assertWdtHealthy();
  }

  test_four_way_cycle_ab_toggle_inverted_lcd_and_rollback_invariants(): void {
    this.#enterScope();
    // Inject a noisy band with weak + medium signals + 3 strong 255 spikes + 10 out-of-band zeros
    const raw = new Uint8Array(151);
    raw.fill(0, 0, 10);
    raw.fill(110, 10, 130);
    raw.fill(135, 130, 140);
    raw.fill(174, 140, 148);
    raw.fill(255, 148, 151);
    this.#injectFrozenSweep(raw);

    // In AUT: outgoing bins rescaled, raw scope_bins_buf completely untouched!
    const winOff = this.ram(MAIN_SCOPE_WINDOW_OFFSET, 1)[0];
    const rawAddr = MAIN_SCOPE_BINS_BUF + ((winOff + 20) & 0xff);
    this.assertRam(rawAddr, raw);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x00]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    const autBins = Uint8Array.from(this.panelRam(PANEL_SCOPE_BINS, 151));
    assert.equal(autBins[0], 0); // out-of-band zero -> 0 px
    assert.equal(autBins[10], SAL_PX_LUT[1]); // noise floor -> 1 px
    assert.equal(autBins[130], SAL_PX_LUT[10]); // weak signal 135 -> 10 px
    assert.equal(autBins[140], SAL_PX_LUT[25]); // medium 174 -> 25 px
    assert.equal(autBins[148], SAL_PX_LUT[25]); // strong adjacent 255 -> 25 px
    const autSoftkeyLit = this.#softkeyCLitPixels();

    // Verify actual PANEL LCD pixels reflect the rescaled signal height above noise grass.
    // Pick non-grid-line columns inside each region (x = 4 + i):
    const noiseColLit = this.#lcdColLitCount(4 + 12);
    const weakColLit = this.#lcdColLitCount(4 + 132);
    const strongColLit = this.#lcdColLitCount(4 + 149);
    assert.ok(weakColLit > noiseColLit + 5, `weak=${weakColLit} noise=${noiseColLit}`);
    assert.ok(strongColLit > weakColLit + 10, `strong=${strongColLit} weak=${weakColLit}`);

    // Tap [C] -> LV1: instant A/B toggle on frozen trace, raw bins sent unmodified!
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV1);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x02]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_BINS, 151), raw);
    this.assertRam(rawAddr, raw);
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([SAL_FRAM_MAGIC, 0]));
    assert.equal(this.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 2);
    // Inverted AUT box has substantially more lit LCD pixels than uninverted LV1 box.
    const lv1SoftkeyLit = this.#softkeyCLitPixels();
    assert.ok(autSoftkeyLit > lv1SoftkeyLit + 40, `aut=${autSoftkeyLit} lv1=${lv1SoftkeyLit}`);

    // Tap [C] -> LV2
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV2);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x01]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_BINS, 151), raw);
    assert.equal(this.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 1);

    // Tap [C] -> LV3
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV3);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x00]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_BINS, 151), raw);
    assert.equal(this.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 0);

    // Tap [C] -> AUT: back to auto-scaled trace instantly, stock FRAM stays 0 (LV3 fallback)!
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x00]));
    assert.deepEqual(this.panelRam(PANEL_SCOPE_BINS, 151), autBins);
    this.assertRam(rawAddr, raw);
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([SAL_FRAM_MAGIC, 1]));
    assert.equal(this.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 0);
    this.assertWdtHealthy();
  }

  test_quiet_band_min_span_clamp_and_exact_26_level_lcd_staircase(): void {
    this.#enterScope();

    // Quiet band (10 m / 6 m): noise 25..30, weak pip 45 -> clamped to MIN_SPAN = 64
    const quiet = new Uint8Array(151);
    quiet.fill(25, 0, 120);
    quiet.fill(30, 120, 140);
    quiet.fill(45, 140, 151);
    this.#injectFrozenSweep(quiet);
    const out = this.panelRam(PANEL_SCOPE_BINS, 151);
    assert.equal(panelBarHeight(out[0]), 1);
    assert.equal(panelBarHeight(out[125]), 3);
    assert.equal(panelBarHeight(out[145]), 9);
    assert.ok(panelBarHeight(out[125]) < 6);

    // Verify every single LUT entry 0..25 renders strictly monotonically on PANEL LCD!
    // Construct a 151-bin sweep hitting floor=100, span=24*4=96 -> delta = 4*k gives px = 1+k
    const staircase = new Uint8Array(151).fill(100);
    staircase[0] = 0; // 0 px
    for (let px = 1; px < 26; px++) {
      // delta = (px - 1) * 4 with span = 96 -> exact integer 1 + (px-1)*4*24/96 = px
      staircase[px] = 100 + (px - 1) * 4;
    }
    // Ensure p98 (rank 148) is 196 so span = 96: put 4 bins at 196 at indices 147..150
    for (let idx = 147; idx < 151; idx++) {
      staircase[idx] = 196;
    }
    this.#injectFrozenSweep(staircase);
    const outStair = this.panelRam(PANEL_SCOPE_BINS, 151);
    for (let px = 0; px < 26; px++) {
      assert.equal(
        outStair[px],
        SAL_PX_LUT[px],
        `px=${px}: expected LUT ${SAL_PX_LUT[px]}, got ${outStair[px]}`,
      );
      assert.equal(panelBarHeight(outStair[px]), px);
    }
    this.assertWdtHealthy();
  }

  test_fram_persistence_across_power_cycle(): void {
    this.#enterScope();
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);

    // Switch to LV2 (AUT -> LV1 -> LV2) and power-cycle: must restore LV2 (manual)!
    this.tap("C", { settleMs: 300 }); // LV1
    this.tap("C", { settleMs: 300 }); // LV2
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV2);
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([SAL_FRAM_MAGIC, 0]));

    this.powerCycle();
    // Startup 0x70 scope block must respect persisted manual LV2!
    this.assertRam(MAIN_SAL_ENABLED, new Uint8Array([0x00]));
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK, new Uint8Array([0x01]));
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK + 178, SOFTKEY_LV2);

    this.#enterScope();
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV2);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_LEVEL, 1), new Uint8Array([0x01]));

    // Advance LV2 -> LV3 -> AUT and power-cycle again: must restore AUT!
    this.tap("C", { settleMs: 300 }); // LV3
    this.tap("C", { settleMs: 300 }); // AUT
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([SAL_FRAM_MAGIC, 1]));

    this.powerCycle();
    this.assertRam(MAIN_SAL_ENABLED, new Uint8Array([0x01]));
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK, new Uint8Array([0x00]));
    this.assertRam(MAIN_STARTUP_SCOPE_BLOCK + 178, SOFTKEY_AUT);

    this.#enterScope();
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    this.assertWdtHealthy();
  }

  test_menu_1903_and_cat_ex1903_sync_with_scope_softkey_and_persist(): void {
    // Cold boot default: 1 (ON / AUT)
    assert.equal(this.cat("EX1903;"), "EX19031;");
    assert.equal(this.cat("EX19032;"), "?;");

    // Turn OFF via CAT EX19030; -> Band Scope opens in manual mode, persists across reboot
    assert.equal(this.cat("EX19030;"), "");
    assert.equal(this.cat("EX1903;"), "EX19030;");
    this.assertRam(MAIN_SAL_ENABLED, new Uint8Array([0x00]));
    this.assertFram(FRAM_SAL_BASE, new Uint8Array([SAL_FRAM_MAGIC, 0]));
    this.#enterScope();
    assert.notDeepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);

    // Cycle [C] back to AUT -> CAT EX1903; reports 1
    for (let i = 0; i < 4; i++) {
      if (bytesEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT)) break;
      this.tap("C", { settleMs: 300 });
    }
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    assert.equal(this.cat("EX1903;"), "EX19031;");

    // Exit Scope, open Menu 19-03, toggle OFF via Menu UI, commit, and verify persistence
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 1250 });
    this.turnMulti(1); // 19-03
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), latin1Bytes("19-03"));
    assert.deepEqual(raw.subarray(5, 15), latin1Bytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), latin1Bytes("SCOPE AUTO LVL "));
    assert.deepEqual(raw.subarray(35, 45), latin1Bytes("ON        "));
    this.tap("MULTI");
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), latin1Bytes("OFF       "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1903;"), "EX19030;");
    this.assertRam(MAIN_SAL_ENABLED, new Uint8Array([0x00]));
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.cat("FA014200000;MD02;", { waitMs: 150 });
    this.#enterScope();
    // Narrow span via [A] (SPN) so all 151 visible bins stay in-band without band-edge blanking.
    this.tap("A", { settleMs: 300 });
    // Synthetic noisy band with a realistic noise floor (~100) and weak/medium/strong signals.
    const raw = new Uint8Array(151);
    for (let i = 0; i < 151; i++) {
      raw[i] = 96 + ((i * 13) % 9);
    }
    const peaks: readonly (readonly [number, number, number])[] = [
      [24, 134, 3],
      [52, 162, 4],
      [75, 126, 3],
      [104, 184, 4],
      [130, 146, 3],
    ];
    for (const [center, peak, halfW] of peaks) {
      for (let d = -halfW; d <= halfW; d++) {
        const idx = center + d;
        if (idx >= 0 && idx < 151) {
          const val = Math.round(100 + ((peak - 100) * (halfW + 1 - Math.abs(d))) / (halfW + 1));
          if (val > raw[idx]) raw[idx] = val;
        }
      }
    }
    this.#injectFrozenSweep(raw);
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT);
    const autFb = Uint8Array.from(this.lcd());

    // Step AUT -> LV1 -> LV2 on the exact same frozen trace.
    this.tap("C", { settleMs: 300 });
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV2);
    const lv2Fb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("scope-auto-level", [
      { fb: lv2Fb, label: "Stock manual LV2" },
      { fb: autFb, label: "Auto Level (AUT)" },
    ]);
  }
}

export class ScopeAutoLevelStackingAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "scope-auto-level"] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    // Stack scope-auto-level with UPSTREAM_RECOMMENDED + ft891_scope's MAIN target
    // (ft891_scope also patches DSP, which RadioSim does not execute).
    if (session.flashPatchesDir === null) {
      throw new SkipTestError("needs ft891_scope from the pinned 891flash revision");
    }
    const path = join(session.flashPatchesDir, "ft891_scope.patch.json");
    if (!existsSync(path)) {
      throw new SkipTestError("needs ft891_scope from the pinned 891flash revision");
    }
    const raw = readUpstreamPatch(path);
    const parsed = JSON.parse(Buffer.from(raw).toString("utf8")) as {
      targets: { main: Record<string, unknown> };
    };
    const scope = { targets: { main: parsed.targets.main } };
    const regions = patchRegions(scope, { main: session.stockMain }, "scope").main;
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(image.length);
    for (let i = 0; i < image.length; i++) {
      if (image[i] !== session.stockMain[i]) written[i] = 1;
    }
    for (const region of regions) {
      applyRegionChecked(image, written, region, { board: "main", owner: "scope" });
    }
    return [image, panel];
  }

  test_stacks_cleanly_with_recommended_pack_and_ft891_scope(): void {
    // Both ft891_scope CAT ZS and scope-auto-level LCD scope work cleanly together.
    assert.equal(this.cat("ID;"), "ID0650;");
    assert.equal(this.cat("ZS300;"), "ZS00;");

    // Enter Band Scope and verify AUT softkey + [C] toggle work cleanly in the full stack.
    this.assertSoftkey(1, "SCP");
    this.tap("B", { settleMs: 400 });
    this.waitUntil(() => bytesEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_AUT), {
      timeoutMs: 1000,
      pollMs: 20,
      description: "AUT softkey active under Recommended Pack + ft891_scope",
    });
    this.tap("C", { settleMs: 350 });
    assert.deepEqual(this.panelRam(PANEL_SCOPE_SOFTKEY_C, 6), SOFTKEY_LV1);
    this.assertWdtHealthy();
  }
}
