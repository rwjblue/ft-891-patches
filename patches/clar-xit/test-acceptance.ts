/** Dual-MCU acceptance tests for patches/clar-xit. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MENU_CLAR_SELECT_RAM = 0xff8d80;
const MENU_CLAR_SELECT_FRAM = 0x0200; // 0x01E6 + (0xFF8D80 - 0xFF8D66)
const CLAR_XIT_STATE_RAM = 0xff8f4e;
const DDS_1ST_LO_LAST = 0xff2340;

const BADGE_60M_9W = Buffer.from([0xc0, 0x36, 0x30, 0x4d, 0xe0, 0x39, 0x57, 0x20]); // b"\xc060M\xe09W "
const ASCII_60M = Buffer.from("60M", "ascii");

export class ClarXitTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "clar-xit"] as const;

  #setOffset(hz: number): void {
    this.cat("RC;");
    if (hz > 0) {
      this.cat(`RU${String(hz).padStart(4, "0")};`);
    } else if (hz < 0) {
      this.cat(`RD${String(-hz).padStart(4, "0")};`);
    }
    this.advance(120);
  }

  #assertSaved0518(expected: number): void {
    this.assertCat("EX0518;", `EX0518${expected};`);
    assert.equal(this.ram(MENU_CLAR_SELECT_RAM)[0] & 0x03, expected);
    assert.equal(this.fram(MENU_CLAR_SELECT_FRAM)[0] & 0x03, expected);
  }

  #assertClarLine(mode: string, offset: string): void {
    // Stock formats 14 ASCII chars ("CLAR RX  +0250") + 1 custom PANEL Hz glyph.
    const expected = `CLAR ${mode.padEnd(3, " ")} ${offset}`;
    assert.equal(expected.length, 14);
    const actual = this.subLine({ board: "panel" });
    assert.notEqual(actual, null, this.formatScreenDebug());
    assert.equal(actual!.slice(0, 14), expected, this.formatScreenDebug());
  }

  test_off_short_and_long_press_preserves_offset_and_saved_0518(): void {
    this.#assertSaved0518(0);
    this.#setOffset(250);
    const loOff = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));

    // OFF -> short press -> ON in saved RX, offset preserved, RX LO shifted.
    this.tap("CLAR");
    this.#assertClarLine("RX", "+0250");
    this.#assertSaved0518(0);
    const loRx = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));
    assert.notDeepEqual(loRx, loOff);

    // ON -> short press -> OFF, offset preserved, RX LO back to carrier.
    this.tap("CLAR");
    this.assertSubLine(null);
    assert.deepEqual(this.ram(DDS_1ST_LO_LAST, 4), loOff);

    // OFF -> long press (1 s) -> ON directly in temporary TX (XIT),
    // saved 05-18 stays RX (0), offset preserved, RX LO unshifted, TX LO shifted.
    this.longHold("CLAR");
    this.#assertClarLine("TX", "+0250");
    this.#assertSaved0518(0);
    assert.deepEqual(this.ram(DDS_1ST_LO_LAST, 4), loOff);

    this.ptt(true);
    const loTxXit = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));
    this.ptt(false);

    // Compare TX LO with XIT vs TX LO with Clarifier OFF.
    this.tap("CLAR");
    this.assertSubLine(null);
    this.#assertSaved0518(0);
    assert.equal(this.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0);

    this.ptt(true);
    const loTxOff = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));
    this.ptt(false);
    assert.notDeepEqual(loTxXit, loTxOff);

    // Next short press turns ON in saved RX with the same +0250 offset.
    this.tap("CLAR");
    this.#assertClarLine("RX", "+0250");
    this.assertWdtHealthy();
  }

  test_on_long_press_toggles_rx_and_tx_and_preserves_zeroing(): void {
    this.#setOffset(500);
    const loCarrier = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));

    this.tap("CLAR");
    this.#assertClarLine("RX", "+0500");
    const loRit = Uint8Array.from(this.ram(DDS_1ST_LO_LAST, 4));
    assert.notDeepEqual(loRit, loCarrier);

    // ON (RX) -> long press -> TX while keeping Clarifier ON & offset intact,
    // and immediately removing RX offset from synth.
    this.longHold("CLAR");
    this.#assertClarLine("TX", "+0500");
    this.#assertSaved0518(0);
    assert.deepEqual(this.ram(DDS_1ST_LO_LAST, 4), loCarrier);

    // ON (TX) -> long press -> RX while keeping Clarifier ON & offset intact,
    // and immediately re-applying RX offset to synth.
    this.longHold("CLAR");
    this.#assertClarLine("RX", "+0500");
    assert.equal(this.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0);
    assert.deepEqual(this.ram(DDS_1ST_LO_LAST, 4), loRit);

    // Stock MULTI long-hold still clears offset to 0 Hz when CLAR is focused.
    this.longHold("MULTI");
    this.#assertClarLine("RX", " 0000");

    // Stock CAT RC; still clears offset to 0 Hz in XIT mode too.
    this.longHold("CLAR");
    this.#setOffset(-300);
    this.#assertClarLine("TX", "-0300");
    this.cat("RC;");
    this.advance(120);
    this.#assertClarLine("TX", " 0000");
    this.assertWdtHealthy();
  }

  test_power_cycle_and_menu_save_never_persist_temp_xit(): void {
    this.#assertSaved0518(0);
    this.#setOffset(150);

    this.longHold("CLAR");
    this.#assertClarLine("TX", "+0150");

    // Trigger a stock menu FRAM save (200-byte menu block) while temp XIT is active.
    this.cat("EX05011;");
    this.advance(120);
    this.#assertSaved0518(0);
    this.#assertClarLine("TX", "+0150");

    // Power cycle must never leave XIT unexpectedly armed.
    this.powerCycle();
    this.#assertSaved0518(0);
    assert.equal(this.ram(CLAR_XIT_STATE_RAM)[0], 0);
    this.#assertClarLine("RX", " 0000");
    this.assertWdtHealthy();
  }

  test_saved_tx_and_trx_menu_0518_modes(): void {
    // Saved Menu 05-18 = TX (1)
    this.cat("EX05181;");
    this.advance(120);
    this.#assertSaved0518(1);
    this.#setOffset(100);

    this.longHold("CLAR");
    this.#assertClarLine("TX", "+0100");
    this.longHold("CLAR");
    this.#assertClarLine("RX", "+0100");
    this.#assertSaved0518(1);
    this.tap("CLAR");
    this.assertSubLine(null);
    this.tap("CLAR");
    this.#assertClarLine("TX", "+0100");
    this.tap("CLAR");

    // Saved Menu 05-18 = TRX (2)
    this.cat("EX05182;");
    this.advance(120);
    this.#assertSaved0518(2);

    this.tap("CLAR");
    this.#assertClarLine("TRX", "+0100");
    this.longHold("CLAR");
    this.#assertClarLine("TX", "+0100");
    this.longHold("CLAR");
    this.#assertClarLine("RX", "+0100");
    this.#assertSaved0518(2);
    this.tap("CLAR");
    this.assertSubLine(null);
    this.tap("CLAR");
    this.#assertClarLine("TRX", "+0100");
    this.assertWdtHealthy();
  }

  test_popups_menus_tx_block_and_external_off_autoclear(): void {
    // F-LIST popup: pressing [CLAR] dismisses F-LIST immediately without toggling Clarifier.
    this.tap("F");
    this.assertInFlist();
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    this.assertSubLine(null);

    // Long-press [CLAR] focuses CLAR so turning MULTI immediately adjusts XIT offset.
    this.longHold("CLAR");
    this.#assertClarLine("TX", " 0000");
    this.turnMulti(3);
    const actual = this.subLine({ board: "panel" });
    assert.notEqual(actual, null, this.formatScreenDebug());
    assert.ok(actual!.startsWith("CLAR TX  +"), this.formatScreenDebug());
    this.cat("RC;");
    this.advance(120);

    // External Clarifier OFF via CAT CF000; auto-clears temporary XIT override.
    this.#assertClarLine("TX", " 0000");
    this.cat("CF000;");
    this.advance(160);
    this.assertSubLine(null);
    assert.equal(this.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0);
    this.cat("CF010;");
    this.advance(160);
    this.#assertClarLine("RX", " 0000");

    // TX blocks both short-press and long-hold [CLAR] changes.
    this.ptt(true);
    this.tap("CLAR");
    this.longHold("CLAR");
    this.ptt(false);
    this.#assertClarLine("RX", " 0000");
    this.assertWdtHealthy();
  }
}

export class ClarXitStackingTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "softkey-pages",
    "menu-bus",
    "band-filters",
    "clar-xit",
  ] as const;

  test_stacks_with_softkey_pages_and_band_filters(): void {
    // [F]+[CLAR] still toggles softkey-pages P1/P2 without activating Clarifier.
    this.chord("F", "CLAR");
    this.assertOnOperatingScreen();
    this.assertSubLine(null);

    // Long-press [CLAR] still activates temporary XIT cleanly.
    this.longHold("CLAR");
    const txLine = this.subLine({ board: "panel" });
    assert.notEqual(txLine, null, this.formatScreenDebug());
    assert.equal(txLine!.slice(0, 14), "CLAR TX   0000", this.formatScreenDebug());

    // Long-press toggles to RX; short-press turns OFF.
    this.longHold("CLAR");
    const rxLine = this.subLine({ board: "panel" });
    assert.notEqual(rxLine, null, this.formatScreenDebug());
    assert.equal(rxLine!.slice(0, 14), "CLAR RX   0000", this.formatScreenDebug());
    this.tap("CLAR");
    this.assertSubLine(null);
    this.assertWdtHealthy();
  }
}

export class ClarXitUs60mTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "badge-bus",
    "us-60m-vfo",
    "clar-xit",
  ] as const;

  #phdr(): number {
    return this.sim.mainIoShadow(0xfffba4);
  }

  #bandOk(): boolean {
    return Boolean(this.ram(0xff2017, 1)[0] & 0x20);
  }

  test_us_60m_tx_guard_blocks_temporary_xit(): void {
    // USB at 5,351.5 kHz lower edge with saved 05-18=RX and -1000 Hz offset:
    // RIT (RX Clarifier) keeps TX on 5,351.5 kHz so 60 m TX is allowed;
    // temporary XIT shifts TX below 5,351.5 kHz so us-60m-vfo must inhibit TX.
    this.cat("MD02;FA005351500;EX05180;RC;RD1000;", { waitMs: 120 });
    this.tap("CLAR");
    const ritLine = this.subLine({ board: "panel" });
    assert.notEqual(ritLine, null, this.formatScreenDebug());
    assert.equal(ritLine!.slice(0, 14), "CLAR RX  -1000", this.formatScreenDebug());
    assert.ok(
      Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(
        BADGE_60M_9W,
      ),
    );

    this.ptt(true, { settleMs: 160 });
    try {
      assert.ok(this.#bandOk(), "RIT should still allow 60 m TX");
      assert.notEqual(this.#phdr() & 0x04, 0, "RIT should assert RF gate (PH2)");
    } finally {
      this.ptt(false, { settleMs: 160 });
    }

    // Toggle to temporary XIT via 1 s [CLAR] long-press -> must inhibit TX & drop 60M badge.
    this.longHold("CLAR");
    const xitLine = this.subLine({ board: "panel" });
    assert.notEqual(xitLine, null, this.formatScreenDebug());
    assert.equal(xitLine!.slice(0, 14), "CLAR TX  -1000", this.formatScreenDebug());
    assert.equal(
      Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(ASCII_60M),
      false,
    );

    this.ptt(true, { settleMs: 0 });
    try {
      for (let i = 0; i < 40; i++) {
        this.advance(5);
        assert.equal(
          this.#phdr() & 0x06,
          0,
          "Temporary XIT must NOT assert PA/RF gate under us-60m-vfo",
        );
      }
      assert.equal(
        this.#bandOk(),
        false,
        "Temporary XIT must keep band_ok clear under us-60m-vfo",
      );
    } finally {
      this.ptt(false, { settleMs: 160 });
    }

    // Toggling back to RX Clarifier restores 60 m TX eligibility.
    this.longHold("CLAR");
    assert.ok(
      Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(
        BADGE_60M_9W,
      ),
    );
    this.ptt(true, { settleMs: 160 });
    try {
      assert.ok(this.#bandOk(), "Returning to RIT should restore 60 m TX");
      assert.notEqual(this.#phdr() & 0x04, 0, "Returning to RIT should assert RF gate");
    } finally {
      this.ptt(false, { settleMs: 160 });
    }
    this.assertWdtHealthy();
  }
}
