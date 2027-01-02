/** Dual-MCU acceptance tests for patches/beacon-bus (boot, shared UTC sync, & WSPR/SOTAmāt coexistence). */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_BB_ACTIVE = 0xff9802;
const MAIN_BB_SYNCED = 0xff9803;
const MAIN_BB_UTC_H = 0xff9804;
const MAIN_BB_UTC_M = 0xff9805;
const MAIN_BB_UTC_S = 0xff9806;
const MAIN_BB_TONES = 0xff9832;

export class BeaconBusSmokeTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "beacon-bus",
  ] as const;

  test_boot_quiet_rx(): void {
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
    assert.equal(this.sim.readMainRamBytes(MAIN_BB_ACTIVE, 1)[0], 0);
  }
}

export class BeaconBusCoexistenceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "function-pages",
    "tx-bus",
    "display-bus",
    "menu-bus",
    "swr-meter",
    "beacon-bus",
    "wspr-beacon",
    "sotamat",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  test_shared_utc_sync_wspr_to_sotamat_and_back(): void {
    // 1. Sync UTC via WSPR DT1; verify SOTAmāt SFT; & SF; immediately see the synced UTC clock!
    assert.equal(this.cat("DT1143015;", { waitMs: 60 }), "");
    assert.equal(this.#u8(MAIN_BB_SYNCED), 1);
    const sft = this.cat("SFT;", { waitMs: 60 });
    assert.match(sft, /^SFT14301[56];$/, `SFT must reflect WSPR DT1 sync, got ${sft}`);
    const sfStatus = this.cat("SF;", { waitMs: 60 });
    assert.equal(sfStatus[3], "1", `SF synced flag must be 1 after DT1, got ${sfStatus}`);

    // 2. Sync UTC via SOTAmāt SFT; verify WSPR DT1; & BM; immediately see the updated UTC clock!
    assert.equal(this.cat("SFT221045;", { waitMs: 60 }), "");
    const dt = this.cat("DT1;", { waitMs: 60 });
    assert.match(dt, /^DT122104[56];$/, `DT1 must reflect SOTAmāt SFT sync, got ${dt}`);
    const bmStatus = this.cat("BM;", { waitMs: 60 });
    assert.equal(bmStatus[3], "1", `BM synced flag must be 1 after SFT, got ${bmStatus}`);
    assert.equal(this.#u8(MAIN_BB_UTC_H), 22);
    assert.equal(this.#u8(MAIN_BB_UTC_M), 10);
    assert.ok(this.#u8(MAIN_BB_UTC_S) >= 45);
  }

  test_mutual_exclusion_zero_interference(): void {
    // Configure both callsigns/identities & sync shared UTC once
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 80 }), "");
    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 80 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 80 }), "");
    assert.equal(this.cat("DT1120110;", { waitMs: 60 }), "");
    this.cat("FA014074000;MD02;", { waitMs: 80 });

    // Arm WSPR via BM1;
    assert.equal(this.cat("BM1;", { waitMs: 120 }), "");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 1, "beacon-bus must report WSPR active (1)");

    // Launching SOTAmāt while WSPR is armed must fail cleanly without disrupting WSPR!
    assert.equal(this.cat("SF1;", { waitMs: 80 }), "?;");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 1, "WSPR must remain active after refused SF1");
    assert.equal(this.cat("BM;", { waitMs: 60 })[2], "1", "WSPR must remain ARMED");

    // Idle SOTAmāt CAT config (SFC/SFM/SFX) while WSPR owns beacon-bus must NOT clobber
    // the shared 41-byte WSPR tone buffer in beacon-bus RAM!
    const wsprTonesBefore = Uint8Array.from(this.sim.readMainRamBytes(MAIN_BB_TONES, 41));
    assert.equal(this.cat("SFC AB6D;", { waitMs: 60 }), "");
    assert.equal(this.cat("SFM 14CL;", { waitMs: 60 }), "");
    this.advance(100);
    assert.deepEqual(
      this.sim.readMainRamBytes(MAIN_BB_TONES, 41),
      wsprTonesBefore,
      "Idle SFC/SFM re-encode must not overwrite active WSPR tones",
    );
    assert.equal(this.cat("SFX CQ POTA;", { waitMs: 60 }), "");
    assert.equal(this.cat("SFX;", { waitMs: 60 }), "SFXCQ POTA      ;");
    assert.deepEqual(
      this.sim.readMainRamBytes(MAIN_BB_TONES, 41),
      wsprTonesBefore,
      "Idle SFX custom message must not overwrite active WSPR tones",
    );

    // Stop WSPR -> releases beacon-bus session cleanly
    assert.equal(this.cat("BM0;", { waitMs: 120 }), "");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 0, "beacon-bus must be idle after BM0");
    assert.equal(this.cat("FA;", { waitMs: 60 }), "FA014074000;");

    // Now arm SOTAmāt via SF1;
    assert.equal(this.cat("SF1;", { waitMs: 120 }), "");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 2, "beacon-bus must report SOTAmāt active (2)");

    // Launching WSPR while SOTAmāt is active must fail cleanly without disrupting SOTAmāt!
    assert.equal(this.cat("BM1;", { waitMs: 80 }), "?;");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 2, "SOTAmāt must remain active after refused BM1");
    assert.equal(this.cat("SF;", { waitMs: 60 })[2], "1", "SOTAmāt must remain ARMED");

    // Stop SOTAmāt -> restores QSO VFO and releases beacon-bus session cleanly
    assert.equal(this.cat("SF0;", { waitMs: 120 }), "");
    assert.equal(this.#u8(MAIN_BB_ACTIVE), 0, "beacon-bus must be idle after SF0");
    assert.equal(this.cat("FA;", { waitMs: 60 }), "FA014074000;");
    this.assertWdtHealthy();
  }
}
