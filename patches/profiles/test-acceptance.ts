/** Profile picker actions against MAIN, PANEL, stock FRAM and the DSP queue. */

import assert from "node:assert/strict";
import { RadioTestCase, type RadioSimLike } from "../../tools/acceptance.ts";
import type { DspCmd } from "../../tools/radiosim.ts";

const SLOT = 0x5810;
const PROTECTED = [0, 1, 2, 3, 4, 24, 30, 36, 39, 53, 91, 144] as const;
const PANEL_OP_BYTE4 = 0xff295f;
const PANEL_OP_BYTE5 = 0xff2960;
const PANEL_PWM_CH3_CACHE = 0xff2d22;
const PANEL_PWM_TMR1_CACHE = 0xff2d23;
const PANEL_PWM_TMR0_CACHE = 0xff2d24;

type DspLogSim = RadioSimLike & {
  dspLog(maxEntries?: number): DspCmd[];
};

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

/** CRC-16-CCITT (polynomial 0x1021, MSB-first) matching Python binascii.crc_hqx. */
function crcHqxBytes(data: Uint8Array, init = 0xffff): Uint8Array {
  let crc = init & 0xffff;
  for (let i = 0; i < data.length; i++) {
    crc ^= data[i] << 8;
    for (let bit = 0; bit < 8; bit++) {
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
    }
  }
  return new Uint8Array([(crc >> 8) & 0xff, crc & 0xff]);
}

export class ProfilesAcceptanceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "profiles",
  ] as const;

  test_grid_wrap_and_back_without_changes(): void {
    this.openProfiles();
    const before = this.sim.framBytes();
    const writes = this.sim.status().framWriteCount;
    const frames = new Set<string>();
    const labels = ["SSB", "CW", "FT8", "USR"] as const;
    for (const cursor of [0, 3, 2, 1]) {
      const grid = this.panelRam(0xff2a19, 43);
      assert.deepEqual(grid.subarray(0, 3), new Uint8Array([cursor, 9, 0]));
      assert.deepEqual(grid.subarray(3, 19), asciiBytes(`PROFILE ${cursor + 1}: EMPTY`));
      for (let i = 0; i < labels.length; i++) {
        const label = labels[i];
        const cell = grid.subarray(19 + i * 6, 25 + i * 6);
        assert.equal(cell[0], label.length | (i === cursor ? 0x80 : 0));
        assert.deepEqual(cell.subarray(1), asciiBytes(label.padEnd(5, " ")));
      }
      frames.add(Buffer.from(this.lcd()).toString("hex"));
      this.turnMulti(-1);
    }
    assert.equal(frames.size, 4);
    this.turnMulti(1);
    this.tap("F");
    assert.deepEqual(this.panelRam(0xff2a1c, 4), asciiBytes("MODS"));
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 2: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    assert.deepEqual(this.sim.framBytes(), before);
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  testDocScreenshot(): void {
    this.openProfiles();
    this.turnMulti(1); // CW (slot 2)
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P2:CW", { board: "panel" });
    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 2: SAVED"));
    this.captureScreenshot("profiles");
  }

  test_opening_hold_and_chords_cannot_save(): void {
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    const before = this.sim.framBytes();
    const live = this.live();
    this.longHold("MULTI", { holdMs: 1800 });
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
    // Exercise each hold independently of the six-second inactivity timer.
    const opened = this.sim.snapshot();
    for (const key of ["A", "B", "C"] as const) {
      this.sim.restore(opened);
      this.longHold(key);
      assert.deepEqual(this.sim.framBytes(), before);
      assert.deepEqual(this.live(), live);
    }
    this.sim.restore(opened);
    this.chord("MULTI", "QMB");
    this.assertRam(0xff9050, new Uint8Array([0x02]));
    assert.deepEqual(this.sim.framBytes(), before);
    assert.deepEqual(this.live(), live);
    this.turnMulti(-1);
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P4:USR", { board: "panel" });
    this.assertFram(SLOT + 3 * 212, new Uint8Array([0xa2]));
    this.assertFram(SLOT, before.subarray(SLOT, SLOT + 3 * 212));
  }

  test_held_open_on_saved_slot_cannot_load_or_overwrite(): void {
    this.save();
    assert.equal(this.cat("PC037;"), "");
    this.assertCat("PC;", "PC037;");
    this.tap("F"); // last real page
    this.tap("F"); // MODS
    const before = this.sim.framBytes();
    const live = this.live();
    this.longHold("MULTI", { holdMs: 1800 });
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: SAVED"));
    assert.deepEqual(this.sim.framBytes(), before);
    assert.deepEqual(this.live(), live);
  }

  test_old_chord_no_longer_opens_picker(): void {
    this.chord("F", "QMB");
    this.assertRam(0xff9050, new Uint8Array([0]));
    this.assertRam(0xff901a, new Uint8Array([0]));
    assert.equal((this.subLine({ board: "panel" }) ?? "").includes("P1:SSB"), false);
    const observed = [this.lcd(), this.sim.framBytes()] as const;
    const cls = this.constructor as typeof RadioTestCase;
    this.restoreBaseline(this.session.bootSnapshot(cls.patches.slice(0, -1))[0]);
    this.chord("F", "QMB");
    assert.deepEqual([this.lcd(), this.sim.framBytes()], observed);
  }

  test_timeout_and_restart_discard_selection(): void {
    this.openProfiles();
    const before = this.sim.framBytes();
    this.turnMulti(1);
    this.advance(6500);
    this.assertOnOperatingScreen();
    this.assertRam(0xff9050, new Uint8Array([0]));
    assert.deepEqual(this.sim.framBytes(), before);
    this.openProfiles();
    this.powerCycle();
    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
  }

  save(): void {
    this.openProfiles();
    this.longHold("MULTI");
    // MAIN rebuilds its scratch payload while PANEL displays the last frame.
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    const slot = this.fram(SLOT, 212);
    assert.equal(slot[0], 0xa2);
    assert.deepEqual(slot.subarray(210), crcHqxBytes(slot.subarray(0, 210), 0xffff));
  }

  recall(): void {
    this.openProfiles();
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
  }

  overwrite(offset: number, data: Uint8Array): void {
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(data, SLOT + offset);
    this.sim.loadFram(image);
  }

  seedValid(offset: number, data: Uint8Array): void {
    const slot = Uint8Array.from(this.fram(SLOT, 212));
    slot.set(data, offset);
    slot.set(crcHqxBytes(slot.subarray(0, 210), 0xffff), 210);
    this.overwrite(0, slot);
  }

  test_save_load_persistence_and_protected_menus(): void {
    // Back-to-back CAT replies can collide even on the original picker.
    // Pace the reads as well as the writes across mode changes.
    const settings = (): string =>
      ["MD0;", "PC;", "KS;", "MS;"].map(q => this.cat(q)).join("");

    for (const command of ["MD02;", "PC037;", "KS025;", "MS3;"]) {
      assert.equal(this.cat(command, { waitMs: 150 }), "", command);
    }
    this.save();
    this.powerCycle();
    for (const command of ["MD01;", "PC050;", "KS031;", "MS0;"]) {
      assert.equal(this.cat(command, { waitMs: 150 }), "", command);
    }
    assert.equal(settings(), "MD01;PC050;KS031;MS0;");
    const live = this.ram(0xff8d66, 200);
    // Make every saved protected byte (and 02-01 contrast high nibble at 38)
    // differ, without changing live calibration.
    const saved = Uint8Array.from(this.fram(SLOT + 10, 200));
    for (const i of PROTECTED) {
      saved[i] = live[i] ^ 1;
    }
    saved[38] = ((live[38] ^ 0x10) & 0xf0) | (live[38] & 0x0f);
    this.seedValid(10, saved);
    const before = this.sim.framBytes();
    const alignment = this.ram(0xff8ba2, 302);
    this.recall();
    for (const reboot of [false, true]) {
      if (reboot) {
        this.powerCycle();
      }
      assert.equal(settings(), "MD02;PC037;KS025;MS3;", `reboot=${reboot}`);
      for (const i of PROTECTED) {
        assert.equal(this.ram(0xff8d66 + i)[0], live[i], `reboot=${reboot} protected ram ${i}`);
        assert.equal(this.fram(0x01e6 + i)[0], live[i], `reboot=${reboot} protected fram ${i}`);
      }
      assert.equal(this.ram(0xff8d66 + 38)[0], live[38], `reboot=${reboot}`);
      assert.equal(this.fram(0x01e6 + 38)[0], live[38], `reboot=${reboot}`);
      this.assertRam(0xff8ba2, alignment);
      this.assertFram(0, before.subarray(0, 0x138)); // signatures and factory alignment
      const after = this.sim.framBytes();
      // Only speed, TX meter, HF SSB power and RX band mode differ.
      const diffOffsets = new Set<number>();
      for (let i = 0; i < before.length; i++) {
        if (before[i] !== after[i]) diffOffsets.add(i);
      }
      assert.deepEqual(diffOffsets, new Set([0x198, 0x19f, 0x24c, 0x9ac]), `reboot=${reboot}`);
    }
  }

  live(): readonly Uint8Array[] {
    return [
      this.ram(0xff2070),
      this.ram(0xff8cd3, 2),
      this.ram(0xff8ce6, 3),
      this.ram(0xff8d18, 8),
      this.ram(0xff8d66, 200),
    ];
  }

  test_recheck_slot_after_picker_opens(): void {
    this.save();
    this.cat("PC037;KS025;");
    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: SAVED"));
    const opened = this.sim.snapshot();
    const slot = this.fram(SLOT, 212);
    const cases: readonly (readonly [string, number | null])[] = [
      ["commit", 0],
      ["mode", 1],
      ["speed", 7],
      ["power", 10 + 102],
      ["last menu byte", 209],
      ["CRC", 211],
      ["invalid mode with valid CRC", null],
      ["legacy", null],
      ["uncommitted", null],
      ["truncated", null],
    ];
    for (const [caseName, offset] of cases) {
      this.sim.restore(opened);
      const damaged = Uint8Array.from(slot);
      if (offset !== null) {
        damaged[offset] ^= 1;
      } else if (caseName === "invalid mode with valid CRC") {
        damaged[1] = 11;
        damaged.set(crcHqxBytes(damaged.subarray(0, 210), 0xffff), 210);
      } else if (caseName === "legacy") {
        damaged.set(new Uint8Array([0x50, 0x01]), 0);
      } else if (caseName === "truncated") {
        damaged.fill(0xff, 120, 212);
      } else {
        damaged[0] = 0;
      }
      this.overwrite(0, damaged);
      const before = this.sim.framBytes();
      const live = this.live();
      this.tap("MULTI");
      assert.deepEqual(this.live(), live, `case=${caseName}`);
      assert.deepEqual(this.sim.framBytes(), before, `case=${caseName}`);
      this.assertSubLine("EMPTY", { contains: true, board: "panel" });
    }
  }

  test_ptt_edge_during_multi_hold_and_release(): void {
    this.save();
    this.cat("PC037;");
    this.openProfiles();
    this.press("MULTI", { settleMs: 100 });
    const pressed = this.sim.snapshot();
    const cases: readonly (readonly [boolean, number])[] = [
      [false, 30],
      [true, 925],
    ];
    for (const [save, delay] of cases) {
      this.sim.restore(pressed);
      this.advance(delay);
      this.assertRam(0xff9050, new Uint8Array([0x03])); // fresh MULTI still held
      const before = this.sim.framBytes();
      const live = this.live();
      this.sim.setPtt({ mic: true });
      if (!save) {
        this.release("MULTI", { settleMs: 0 });
      }
      this.advance(120);
      assert.ok(Boolean(this.ram(0xff2011)[0] & 0x80), `save=${save}`);
      assert.deepEqual(this.live(), live, `save=${save}`);
      assert.deepEqual(this.sim.framBytes(), before, `save=${save}`);
      if (save) {
        this.release("MULTI");
      }
      this.ptt(false);
      assert.equal(this.cat("PC;"), "PC037;", `save=${save}`);
    }
  }

  test_memory_one_enters_memory_tune_without_rewriting_channel(): void {
    this.cat("MD02;");
    this.save();
    this.cat("MC001;");
    this.assertRam(0xff8cd0, new Uint8Array([0x40]));
    const record = this.fram(0x275c, 90);
    assert.equal(record[0] & 15, 0);
    this.recall();
    this.assertFram(0x275c, record);
    assert.notEqual(this.ram(0xff8cd0)[0], 0x40);
    assert.equal(this.cat("MD0;"), "MD02;");
  }

  test_split_save_and_load_only_rx_mode(): void {
    this.cat("MD02;FB007100000;ST1;");
    const tx = this.ram(0xff2124, 90);
    assert.notEqual(tx[0] & 15, 1);
    this.save();
    this.assertFram(SLOT + 1, new Uint8Array([0x01]));
    this.cat("MD03;");
    this.recall();
    assert.equal(this.cat("MD0;ST;"), "MD02;ST1;");
    this.assertRam(0xff2124, tx);
  }

  test_data_fm_header_round_trip(): void {
    this.save();
    // CAT MD doesn't select this mode; seed the stored mode directly.
    this.seedValid(1, new Uint8Array([0x0a]));
    this.recall();
    assert.equal(this.ram(0xff20ca)[0] & 15, 10);
    this.save();
    this.assertFram(SLOT + 1, new Uint8Array([0x0a]));
  }

  test_invalid_runtime_values_are_bounded(): void {
    this.save();
    this.seedValid(4, new Uint8Array(6).fill(0xff));
    this.recall();
    this.assertRam(0xff8ce6, new Uint8Array([100, 100, 75]));
    this.assertRam(0xff8d18, new Uint8Array([60]));
    this.assertRam(0xff8d1a, new Uint8Array([100]));
    assert.equal(this.ram(0xff8d1f)[0] & 15, 4);
  }

  test_same_mode_load_requeues_dsp_parameters(): void {
    this.save();
    this.openProfiles();
    const simWithLog = this.sim as DspLogSim;
    const start = simWithLog.dspLog(512).length;
    this.tap("MULTI", { settleMs: 500 });
    const ops = new Set(simWithLog.dspLog(512).slice(start).map(cmd => cmd.op));
    // Contour is off: expect its disable command, TX passband and NB config.
    for (const requiredOp of [0x4a, 0x55, 0x71]) {
      assert.ok(
        ops.has(requiredOp),
        `expected DSP op 0x${requiredOp.toString(16)} in ${JSON.stringify([...ops])}`,
      );
    }
  }

  test_day_night_dimmers_switch_live_on_panel_while_contrast_stays_global(): void {
    // Day profile in P1: 02-01 contrast=8, 02-02 key=2, 02-03 LCD=12, 02-04 LED=10
    for (const cmd of ["EX020108;", "EX020202;", "EX020312;", "EX020410;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.save();

    // Night profile in P2 with updated global 02-01 contrast=11, key=1, LCD=3, LED=2
    for (const cmd of ["EX020111;", "EX020201;", "EX020303;", "EX020402;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.openProfiles();
    this.turnMulti(1);
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P2:CW", { board: "panel" });

    // Recall Day (P1): 02-02/02-03/02-04 switch live on PANEL; 02-01 stays 11!
    this.openProfiles();
    this.turnMulti(-1);
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
    for (const reboot of [false, true]) {
      if (reboot) {
        this.powerCycle();
      }
      this.assertCat("EX0201;", "EX020111;");
      this.assertCat("EX0202;", "EX020202;");
      this.assertCat("EX0203;", "EX020312;");
      this.assertCat("EX0204;", "EX020410;");
      assert.equal(this.panelRam(PANEL_OP_BYTE4)[0], 0xbc, `day reboot=${reboot}`);
      assert.equal(this.panelRam(PANEL_OP_BYTE5)[0], 0xa2, `day reboot=${reboot}`);
      assert.equal(this.panelRam(PANEL_PWM_CH3_CACHE)[0], 12, `day reboot=${reboot}`);
      assert.equal(this.panelRam(PANEL_PWM_TMR1_CACHE)[0], 2, `day reboot=${reboot}`);
      assert.equal(this.panelRam(PANEL_PWM_TMR0_CACHE)[0], 10, `day reboot=${reboot}`);
    }

    // Recall Night (P2): 02-02/02-03/02-04 switch back to Night live on PANEL; 02-01 stays 11!
    this.openProfiles();
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertSubLine("LOADED P2:CW", { board: "panel" });
    this.assertCat("EX0201;", "EX020111;");
    this.assertCat("EX0202;", "EX020201;");
    this.assertCat("EX0203;", "EX020303;");
    this.assertCat("EX0204;", "EX020402;");
    assert.equal(this.panelRam(PANEL_OP_BYTE4)[0], 0xb3);
    assert.equal(this.panelRam(PANEL_OP_BYTE5)[0], 0x21);
    assert.equal(this.panelRam(PANEL_PWM_CH3_CACHE)[0], 3);
    assert.equal(this.panelRam(PANEL_PWM_TMR1_CACHE)[0], 1);
    assert.equal(this.panelRam(PANEL_PWM_TMR0_CACHE)[0], 2);
  }

  test_menu_edit_leaves_profiles_working(): void {
    this.editMenuSettingAndExit();
    this.openProfiles();
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    this.assertFram(SLOT, new Uint8Array([0xa2]));
    this.assertWdtHealthy();
  }
}
