/** CW Send Decoder with real MAIN keying and stock PANEL in RadioSim. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const STATE = 0xff955c;
const CONFIG = 0x5b74;
const KEY = 0xff2020;
const TX_SEQ = 0xff23fc;
const CALL = "-.-. --.-/-. .---- .-. .-- .---";

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

class SendDecoderStack extends RadioTestCase {
  static override readonly patches: readonly string[] = [
    "cw-decode",
    "menu-bus",
    "display-bus",
    "function-pages",
    "lifecycle-bus",
    "key-bus",
  ];

  protected setupCw(
    options: { paddle?: boolean; wpm?: number; reverse?: boolean; bkin?: boolean } = {},
  ): void {
    const { paddle = false, wpm = 20, reverse = false, bkin = false } = options;
    const mode = reverse ? 7 : 3;
    const bkinFlag = bkin ? 1 : 0;
    const paddleFlag = paddle ? 1 : 0;
    this.cat(`FA014060000;MD0${mode};`, { waitMs: 200 });
    this.cat(`BI${bkinFlag};KR${paddleFlag};KS${String(wpm).padStart(3, "0")};`, { waitMs: 180 });
    assert.equal(this.cat("BI;"), `BI${bkinFlag};`);
    assert.equal(this.cat("KR;"), `KR${paddleFlag};`);
    assert.equal(this.cat("EX19101;"), "");
    assert.equal(this.cat("EX1910;"), "EX19101;");
  }

  protected send(
    codes: string,
    options: { dit?: number; paddle?: boolean; jitter?: readonly number[] } = {},
  ): void {
    const { dit = 60, paddle = false, jitter = [] } = options;
    // Drive IO_PORT2, not keyer RAM. Straight key uses only the tip;
    // a paddle tap is short regardless of which element we request.
    let n = 0;
    for (const symbol of codes) {
      if (symbol === " ") {
        this.sim.stepMs(2 * dit);
        continue;
      }
      if (symbol === "/") {
        this.sim.stepMs(6 * dit);
        continue;
      }
      const mark = symbol === "." ? dit : 3 * dit;
      const delta = jitter.length > 0 ? jitter[n % jitter.length] : 0;
      n += 1;
      const hold = paddle ? Math.min(20, dit) : mark + delta;
      this.cwKey({
        dot: !paddle || symbol === ".",
        dash: paddle && symbol === "-",
        settleMs: hold,
      });
      this.cwKey({ settleMs: mark + dit - hold });
    }
    this.sim.stepMs(2 * dit + 140);
  }

  protected assertSent(text: string): void {
    const expected = text.padStart(15, " ");
    assert.equal(
      this.subLine({ board: "panel" }),
      expected,
      `STATE=${Buffer.from(this.ram(STATE, 28)).toString("hex")}`,
    );
    // The outgoing staging area is transient. Inspect the last completed
    // MAIN 0x20 frame, as well as the stock PANEL's operating buffer.
    assert.deepEqual(this.ram(0xff2a25 + 41, 15), asciiBytes(expected));
  }
}

export class SendDecode extends SendDecoderStack {
  test_menu_and_restart(): void {
    this.assertCat("EX1910;", "EX19100;");
    this.assertCat("EX19104;", "?;");
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x156] = 0x9e; // last stock menu, bottom row
    fram[0x157] = 3;
    fram[CONFIG] = 0xd3; // invalid option
    fram[CONFIG + 1] = 4;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1910;", "EX19100;");
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("18-03", { editing: false });
    this.turnMulti(1);
    this.assertInMenu(159, { editing: false });
    const row = 0xff2a8c + 50 * this.ram(0xff8cd7)[0];
    assert.deepEqual(this.panelRam(row, 30), asciiBytes("19-10MODS      CW DECODE      "));
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("OFF       "));
    this.tap("MULTI");
    for (const label of ["SEND", "RECEIVE", "BOTH"]) {
      this.turnMulti(1);
      assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes(label.padEnd(10, " ")));
    }
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("OFF       "));
    this.turnMulti(1);
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertFram(CONFIG, new Uint8Array([0xd3, 1]));
    this.powerCycle();
    this.assertCat("EX1910;", "EX19101;");
    this.cat("MD03;BI0;KR0;", { waitMs: 200 });
    this.send(".-");
    this.assertSent("A");
    this.assertWdtHealthy();
  }

  test_receive_preference_is_saved_but_does_not_enable_sending(): void {
    this.setupCw();
    this.send(".");
    this.assertSent("E");
    this.assertCat("EX19102;", "");
    this.assertCat("EX1910;", "EX19102;");
    this.assertSubLine("RX UNAVAILABLE", { board: "panel" });
    this.advance(1600);
    this.send(".-");
    this.assertSubLine(null, { board: "panel" });
    this.highlightMod("CWDEC");
    this.tap("MULTI");
    this.assertCat("EX1910;", "EX19103;");
    this.assertSubLine("BOTH: SEND ONLY", { board: "panel" });
    this.send(".-");
    this.assertSent("A");
    this.powerCycle();
    this.assertCat("EX1910;", "EX19103;");
    this.highlightMod("CWDEC");
    this.tap("MULTI");
    this.assertCat("EX1910;", "EX19102;");
    this.assertSubLine("RX UNAVAILABLE", { board: "panel" });
    this.assertWdtHealthy();
  }

  test_off_mode_exit_spot_and_idle(): void {
    this.cat("MD03;BI0;KR0;", { waitMs: 200 });
    this.send(".-");
    this.assertSubLine(null, { board: "panel" });
    this.assertCat("EX19101;", "");
    this.cat("CS1;", { waitMs: 400 });
    this.assertCat("CS;", "CS1;");
    this.cat("CS0;", { waitMs: 400 });
    this.assertSubLine(null, { board: "panel" });
    this.send(".-");
    this.assertSent("A");
    this.cat("MD02;", { waitMs: 300 });
    this.assertSubLine(null, { board: "panel" });
    this.cat("MD03;", { waitMs: 300 });
    this.assertSubLine(null, { board: "panel" });
    this.send(".");
    this.assertSent("E");
    this.advance(8100);
    this.assertSubLine(null, { board: "panel" });
    this.send("-");
    this.assertSent("T");
    this.assertCat("EX19100;", "");
    this.advance(200);
    this.assertSubLine(null, { board: "panel" });
  }

  test_straight_key_tracks_hand_speed_not_ks(): void {
    const cases: readonly (readonly [number, number])[] = [
      [12, 45],
      [16, 10],
      [20, 35],
      [25, 8],
      [28, 15],
    ];
    for (const [wpm, ks] of cases) {
      this.setupCw({ wpm: ks, reverse: wpm === 16 });
      const saved = Uint8Array.from(this.sim.framBytes());
      this.send(CALL, { dit: Math.trunc(1200 / wpm), jitter: [3, -6, 7, -4, 2, -2] });
      this.assertSent("CQ N1RWJ");
      assert.deepEqual(this.sim.framBytes(), saved, `FRAM changed for wpm=${wpm} ks=${ks}`);
      this.assertWdtHealthy();
    }
  }

  test_straight_key_change_of_pace_with_break_in(): void {
    this.setupCw({ bkin: true, wpm: 45 });
    // Hand-sent SOS: shorten both marks and spaces, without touching KS.
    const pulses: readonly (readonly [number, number])[] = [
      [88, 79],
      [85, 90],
      [81, 240],
      [223, 72],
      [214, 64],
      [205, 196],
      [65, 59],
      [62, 55],
      [57, 360],
    ];
    for (const [held, rest] of pulses) {
      this.cwKey({ dot: true, settleMs: held });
      assert.equal(this.dsp().txActive, true);
      this.cwKey({ settleMs: rest });
    }
    this.assertSent("SOS");
    this.advance(1300);
    assert.equal(this.dsp().txActive, false);
  }

  test_memory_playback_is_not_live_sending(): void {
    this.setupCw({ paddle: true });
    this.assertCat("EX04070;", "");
    this.assertCat("KM1CQ};", "");
    this.assertCat("KY6;", "");
    this.waitUntil(() => this.sim.status().sidetoneHz > 0);
    assert.notEqual(this.ram(0xff202e)[0] & 0x40, 0);
    this.advance(2200);
    this.assertSubLine(null, { board: "panel" });
    this.send(".-", { paddle: true });
    this.assertSent("A");
  }

  test_keyer_type_off_contact_bounce_and_invalid_code(): void {
    this.setupCw({ paddle: true, wpm: 50 });
    this.assertCat("EX04010;", "");
    this.assertCat("EX0401;", "EX04010;");
    // One straight-key dah with a 3 ms dropout. Not two dits.
    this.cwKey({ dot: true, settleMs: 87 });
    this.cwKey({ settleMs: 3 });
    this.cwKey({ dot: true, settleMs: 90 });
    this.cwKey({ settleMs: 240 });
    this.assertSent("T");
    this.send("....... .");
    this.assertSent("T?E");
  }

  test_paddles_generate_timed_elements_and_spaces(): void {
    for (const speed of [15, 20, 25]) {
      this.setupCw({ paddle: true, wpm: speed, reverse: speed === 25 });
      this.send(CALL, { dit: Math.trunc(1200 / speed), paddle: true });
      this.assertSent("CQ N1RWJ");
    }
    this.assertWdtHealthy();
  }

  test_paddle_repeat_and_break_in(): void {
    this.setupCw({ paddle: true, bkin: true });
    this.cwKey({ dot: true, settleMs: 280 }); // three dits, one press
    assert.equal(this.dsp().txActive, true);
    this.cwKey({ settleMs: 320 });
    this.assertSent("S");
    this.advance(1300);
    assert.equal(this.dsp().txActive, false);
    this.assertSent("S");
  }

  test_practice_stays_in_receive_with_sidetone(): void {
    for (const paddle of [false, true]) {
      this.setupCw({ paddle });
      let down = 0;
      let heard = false;
      for (let ms = 0; ms < 500; ms++) {
        if (ms === 0) {
          this.cwKey({ dot: !paddle, dash: paddle, settleMs: 0 });
        }
        if (ms === (paddle ? 12 : 170)) {
          this.cwKey({ settleMs: 0 });
        }
        this.advance(1);
        down += this.ram(KEY)[0] & 1;
        heard = heard || this.sim.status().sidetoneHz > 0;
        assert.equal(this.ram(TX_SEQ)[0], 0, `paddle=${paddle} ms=${ms}`);
        assert.equal(this.dsp().txActive, false, `paddle=${paddle} ms=${ms}`);
        assert.equal(this.sim.mainIoShadow(0xfffba4) & 4, 0, `paddle=${paddle} ms=${ms}`);
      }
      const wantDown = paddle ? 180 : 170;
      assert.ok(
        Math.abs(down - wantDown) <= 2,
        `paddle=${paddle}: key-down duration ${down} != ${wantDown} +- 2`,
      );
      assert.equal(heard, true, `paddle=${paddle}: expected sidetone`);
      this.assertSent("T");
    }
  }

  test_scroll_and_punctuation(): void {
    this.setupCw({ paddle: true, wpm: 40 });
    this.send(`${CALL}/${CALL} -..-. ..--..`, { dit: 30, paddle: true });
    this.assertSent("1RWJ CQ N1RWJ/?");
  }

  testDocScreenshot(): void {
    this.setupCw({ paddle: true, wpm: 20 });
    this.send(CALL, { dit: 60, paddle: true });
    this.assertSent("CQ N1RWJ");
    this.captureScreenshot("cw-decode");
  }
}

export class StackedSendDecode extends SendDecoderStack {
  static override readonly patches: readonly string[] = [
    ...SendDecoderStack.patches,
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "tx-bus",
    "quick-tune",
    "badge-bus",
    "band-badge",
    "swr-meter",
    "swr-tone",
    "dynamic-power",
    "data-wide-default",
  ];

  test_grid_toggle_and_shift_preview(): void {
    // Send commands separately across the mode change: a multi-command CAT
    // burst can return ?; depending on stock CAT task phase alignment.
    for (const command of ["MD03;", "KR0;", "BI0;"]) {
      assert.equal(this.cat(command, { waitMs: 200 }), "", command);
    }
    for (const dest of ["PAGES,P2B", "FAV,A", "MULTI,SHIFT"]) {
      this.assertCat(`FK01Q,${dest},TOOL:CWDEC;`, `FK01Q,${dest},TOOL:CWDEC,Y;`);
      this.assertCat(`FK01W,${dest},TOOL:CWDEC;`, `FK01V,${dest},TOOL:CWDEC;`);
    }
    this.assertCat("EX1910;", "EX19100;");
    // Toggle ON via FAV [F]+[A]
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    this.assertCat("EX1910;", "EX19101;");
    this.assertSubLine("CW DECODE SEND", { board: "panel" });
    this.advance(1600);
    this.send(".-");
    this.assertSent("A");
    this.hold("F", () => {
      this.assertSoftkey(0, "CWDEC", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:CWDEC", { board: "panel" });
      this.turnMulti(1); // non-rotary Shift MULTI turn is a safe no-op
    });
    this.assertCat("EX1910;", "EX19101;");
    this.assertSent("A");
    // Toggle OFF via Shift MULTI [F]+push MULTI
    this.chord("F", "MULTI");
    this.assertCat("EX1910;", "EX19100;");
    this.assertSubLine("CW DECODE OFF", { board: "panel" });
    this.advance(1600);
    this.assertSubLine(null, { board: "panel" });
    // Also verify MODS -> CWDEC direct grid toggle still works.
    this.highlightMod("CWDEC");
    this.tap("MULTI");
    this.assertCat("EX1910;", "EX19101;");
    this.highlightMod("CWDEC");
    this.tap("MULTI");
    this.assertCat("EX1910;", "EX19100;");
    this.assertWdtHealthy();
  }
}
