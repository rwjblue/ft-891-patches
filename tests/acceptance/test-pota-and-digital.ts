/**
 * End-user POTA portable hopping and WSJT-X/Hamlib digital CAT journeys.
 *
 * Exercises band/VFO/Split/Memory transitions with band-filters, data-wide-default,
 * mode-select, softkey-pages, bandupdown, and dynamic-power, plus continuous
 * WSJT-X/Hamlib CAT polling (IF;, FA;, MD0;, PC;, SM0;, RM1..RM6;, AC;) during
 * DATA PTT, CAT TX1;, and Quick Tune.
 */

import assert from "node:assert/strict";
import {
  RecommendedDistTestCase,
  RecommendedLayeredTestCase,
} from "../../tools/acceptance.ts";
import { bytesEqual } from "../../tools/c674x/index.ts";

function parseIntCat(reply: string, prefix: string): number {
  if (!reply.startsWith(prefix) || !reply.endsWith(";")) {
    assert.fail(
      `unexpected CAT reply ${JSON.stringify(reply)} for prefix ${JSON.stringify(prefix)}`,
    );
  }
  return Number.parseInt(reply.slice(prefix.length, -1), 10);
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array | string): boolean {
  const buf = Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength);
  if (typeof needle === "string") {
    return buf.includes(Buffer.from(needle, "ascii"));
  }
  return buf.includes(Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength));
}

/** POTA band/VFO/Split/Memory hopping on the latest Recommended stack. */
export class PotaAndDigitalJourneys extends RecommendedDistTestCase {
  test_pota_band_vfo_split_and_memory_hopping(): void {
    // 1. Start on 40m (BS03) CW, set narrow filter / DNR / IF shift; hop to
    // 20m (BS05) USB, configure distinct USB filter/DNR, return to 40m (BS03) CW.
    for (const cmd of ["BS03;", "FA007035000;", "MD03;", "NR01;", "RL004;", "IS01+0100;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }

    // Hop to 20m USB via CAT BS05 (20m) and verify per-band isolation + distinct USB settings.
    for (const cmd of ["BS05;", "MD02;", "NR00;", "IS01-0200;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.assertCat("NR0;", "NR00;");
    this.assertCat("IS0;", "IS01-0200;");

    // Hop back to 40m via BS03 -> 40m CW DNR + IF shift preserved!
    assert.equal(this.cat("BS03;", { waitMs: 200 }), "");
    this.assertCat("MD0;", "MD03;");
    this.assertCat("NR0;", "NR01;");
    this.assertCat("IS0;", "IS01+0100;");

    // 2. Select UP-DN for front-panel stepping ([BAND] up / [FAST]+[BAND] down).
    this.assertCat("EX19051;", "");
    const beforeFa = this.cat("FA;");
    this.tap("BAND");
    const afterUp = this.cat("FA;");
    assert.notEqual(afterUp, beforeFa);
    this.chord("FAST", "BAND");
    assert.equal(this.cat("FA;"), beforeFa);
    this.assertCat("NR0;", "NR01;");

    // 3. Exercise A=B (AB;) and [A/B] swap, then cross-band/cross-mode Split
    // (40m CW RX on VFO-A, 6m USB TX on VFO-B): Shift MULTI TOOL:PWR must target
    // 50M SSB PWR (16-04), NOT HF CW PWR (16-03)!
    assert.equal(this.cat("AB;", { waitMs: 150 }), "");
    this.assertCat("FB;", beforeFa.replace("FA", "FB"));
    // Set VFO-B to 6m USB via SV; FA050125000; MD02; SV;
    for (const cmd of ["SV;", "FA050125000;", "MD02;", "PC050;", "SV;"]) {
      assert.equal(this.cat(cmd, { waitMs: 180 }), "", cmd);
    }
    assert.equal(this.cat("ST1;", { waitMs: 150 }), "");
    this.assertCat("ST;", "ST1;");
    this.hold("F", () => {
      this.assertSubLine("MLT:50M SSB PWR", { board: "panel" });
    });
    const before50mSsb = parseIntCat(this.cat("EX1604;"), "EX1604");
    const beforeHfCw = parseIntCat(this.cat("EX1603;"), "EX1603");
    this.assertMultiFocusLifecycle({
      readTarget: () => parseIntCat(this.cat("EX1604;"), "EX1604"),
      steps: [-1, -1, 1],
      guard: () => parseIntCat(this.cat("EX1603;"), "EX1603"),
      toastSubstr: "AUTO:50M SSB",
      holdModifier: "F",
      dismiss: "f",
    });
    assert.equal(parseIntCat(this.cat("EX1604;"), "EX1604"), before50mSsb - 1);
    assert.equal(parseIntCat(this.cat("EX1603;"), "EX1603"), beforeHfCw);
    assert.equal(this.cat("ST0;", { waitMs: 150 }), "");

    // 4. DATA-U 3000 Hz wide default + NAR toggle + persistence across band hop & power cycle.
    for (const cmd of ["FA014074000;", "MD0C;"]) {
      assert.equal(this.cat(cmd, { waitMs: 180 }), "", cmd);
    }
    this.assertCat("SH0;", "SH0017;");
    assert.equal(this.cat("NA01;", { waitMs: 150 }), "");
    this.assertCat("NA0;", "NA01;");
    assert.equal(this.cat("NA00;", { waitMs: 150 }), "");
    this.assertCat("SH0;", "SH0017;");

    // 5. Memory channel recall (V/M) and QMB toggle return cleanly to VFO without clobbering
    // filters or soft keys.
    this.tap("QMB");
    this.advance(250);
    this.tap("VM");
    this.advance(250);
    this.tap("VM");
    this.assertOnOperatingScreen();
    this.powerCycle();
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD0C;");
    this.assertCat("SH0;", "SH0017;");
    this.assertWdtHealthy();
  }
}

/** WSJT-X/Hamlib CAT polling loop on Recommended + Badges + CAT ATAS stack. */
export class DigitalCatPollingJourneys extends RecommendedLayeredTestCase {
  static override readonly extraPatches = [
    "badge-bus",
    "swr-meter",
    "menu-bus",
    "swr-hold",
    "s-meter-hold",
    "cat-atas-tune",
  ] as const;

  #pollHamlibCycle(): Record<string, string> {
    const replies: Record<string, string> = {};
    for (const cmd of ["IF;", "FA;", "MD0;", "PC;", "SM0;", "RM1;", "RM5;", "RM6;", "AC;"]) {
      const reply = this.cat(cmd, { waitMs: 120 });
      assert.ok(
        reply.startsWith(cmd.slice(0, -1)) && reply.endsWith(";"),
        `CAT poll ${JSON.stringify(cmd)} returned ${JSON.stringify(reply)}`,
      );
      replies[cmd] = reply;
    }
    return replies;
  }

  #setCatPaced(...commands: string[]): void {
    for (const cmd of commands) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
  }

  test_wsjtx_hamlib_cat_polling_during_data_ptt_and_qtune(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0xe3] = 128; // Unity SWR scale so swr-hold is live
    this.sim.loadFram(fram);
    this.powerCycle();
    this.advance(500);

    for (const cmd of ["FA014074000;", "MD0C;", "PC035;"]) {
      assert.equal(this.cat(cmd, { waitMs: 180 }), "", cmd);
    }
    this.assertCat("SH0;", "SH0017;");

    // 1. RX polling loop: RM1..RM6 queries must NEVER trigger a false swr-hold badge on RX!
    this.setMeters({ smeter: 40, fwdPower: 0, revPower: 0, settleMs: 250 });
    const rxPoll = this.#pollHamlibCycle();
    // DATA-U applies the stock 700 Hz display offset in IF; (14.074.700).
    assert.ok(rxPoll["IF;"].includes("014074"), rxPoll["IF;"]);
    // Distribution 10+ includes momentary band-badge (~2 s on 40m->20m);
    // confirm swr-hold never false-triggers and the badge slots clear cleanly.
    assert.equal(
      containsBytes(this.operatingPayload({ board: "panel" }).subarray(60, 68), "SWR"),
      false,
    );
    const zero8 = new Uint8Array(8);
    this.waitUntil(
      () => bytesEqual(this.operatingPayload({ board: "panel" }).subarray(60, 68), zero8),
      { timeoutMs: 2500, description: "momentary band badge to clear" },
    );
    this.#pollHamlibCycle();
    assert.deepEqual(this.operatingPayload({ board: "panel" }).subarray(60, 68), zero8);

    // 2. Key DATA PTT while polling IF;, RM1;, RM6;, AC; continuously.
    this.setMeters({ smeter: 40, fwdPower: 128, revPower: 27, settleMs: 250 });
    this.ptt(true, { data: true, settleMs: 350 });
    assert.equal(this.dsp().txActive, true);
    const txPoll = this.#pollHamlibCycle();
    assert.ok(txPoll["IF;"].startsWith("IF"));
    this.assertDualTxMeter("SWR", { minBar: 1 });
    this.ptt(false, { data: true, settleMs: 450 });
    assert.equal(this.dsp().txActive, false);
    // swr-hold badge appeared from real TX, and post-TX CAT polling remains clean.
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(60, 68),
      Uint8Array.from([
        0xc0,
        ...Buffer.from("SWR", "ascii"),
        0xc0,
        ...Buffer.from("1.5", "ascii"),
      ]),
    );
    this.#pollHamlibCycle();

    // 3. CAT TX1; / TX0; cycle (used by WSJT-X when CAT PTT is selected).
    assert.equal(this.cat("TX1;", { waitMs: 300 }), "");
    assert.equal(this.dsp().txActive, true);
    this.#pollHamlibCycle();
    assert.equal(this.cat("TX0;", { waitMs: 350 }), "");
    assert.equal(this.dsp().txActive, false);

    // 4. Poll IF;/RM6;/AC; during Quick Tune and verify clean restore after abort.
    this.#setCatPaced("FA014200000;", "MD02;", "PC050;", "MS0;");
    this.startQuickTune();
    const qtPoll = this.#pollHamlibCycle();
    assert.ok(qtPoll["RM6;"].startsWith("RM6"));
    this.tap("CLAR", { settleMs: 350 });
    assert.equal(this.dsp().txActive, false);
    this.assertCat("PC;", "PC050;");
    this.assertCat("MD0;", "MD02;");
    this.assertWdtHealthy();
  }
}
