/** Dual-MCU RadioSim acceptance tests for FT-891 CAT RX Queue Interrupt-Race Fix. */

import assert from "node:assert/strict";
import { RadioTestCase, RecommendedLayeredTestCase } from "../../tools/acceptance.ts";

function rawCatBurst(t: RadioTestCase, raw: string, waitMs = 200): string {
  t.sim.catWrite(raw);
  t.sim.stepMs(waitMs);
  let out = "";
  while (true) {
    const bytes = t.sim.catRead(512);
    if (bytes.length === 0) break;
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
    }
    if (bytes.length < 512) break;
  }
  return out;
}

export class CatQueueSyncAcceptance extends RadioTestCase {
  static override readonly patches = ["cat-queue-sync"] as const;

  test_unpaced_two_command_burst_never_races_across_45_boot_phases(): void {
    // Stock MAIN 01-10 replies "?;?;" on ~9% of 1 ms boot phases when two
    // ';'-terminated commands arrive in one unpaced SCI4 RX burst because
    // cat_command_poll decrements count before memcpy_bytes and head++.
    // With cat-queue-sync installed, every single 0..44 ms phase must succeed.
    const snap = this.sim.snapshot();
    for (let delayMs = 0; delayMs < 45; delayMs++) {
      this.sim.restore(snap);
      this.session.armWdt(this.sim);
      if (delayMs > 0) this.sim.stepMs(delayMs);

      const reply = rawCatBurst(this, "FA013880000;MD02;", 200);
      assert.equal(reply, "", `unexpected CAT error at phase delay=${delayMs}ms`);
      assert.equal(rawCatBurst(this, "FA;MD0;", 150), "FA013880000;MD02;", `delay=${delayMs}ms`);
    }
    this.assertWdtHealthy();
  }

  test_unpaced_four_command_burst_and_ring_wraparound(): void {
    // 1. 4-command unpaced burst across a full 25 ms poll cycle (0..24 ms).
    const snap = this.sim.snapshot();
    for (let delayMs = 0; delayMs < 25; delayMs++) {
      this.sim.restore(snap);
      this.session.armWdt(this.sim);
      if (delayMs > 0) this.sim.stepMs(delayMs);

      const reply = rawCatBurst(this, "MD04;FA029600000;CT01;CN00019;", 250);
      assert.equal(reply, "", `4-cmd burst failed at delay=${delayMs}ms`);
      assert.equal(
        rawCatBurst(this, "FA;MD0;CT0;CN00;", 200),
        "FA029600000;MD04;CT01;CN00019;",
        `readback mismatch at delay=${delayMs}ms`,
      );
    }

    // 2. Drive >30 commands (36 total) to verify 30-slot ring wraparound 29 -> 0.
    this.sim.restore(snap);
    this.session.armWdt(this.sim);
    for (let i = 0; i < 12; i++) {
      const reply = rawCatBurst(this, "ID;FA;MD0;", 160);
      assert.equal(reply, "ID0650;FA007000000;MD01;", `wraparound iter ${i}`);
    }
    this.assertWdtHealthy();
  }

  test_auto_information_concurrent_with_unpaced_cat_bursts(): void {
    // Enable Auto Information (AI1;), which pushes synthetic commands via
    // stock cat_rx_queue_push_atomic alongside incoming SCI4 RX bursts.
    assert.equal(rawCatBurst(this, "AI1;", 120), "");
    const reply = rawCatBurst(this, "FA014200000;MD02;ID;", 250);
    assert.ok(reply.includes("ID0650;"), `expected ID0650; in AI1 reply, got ${JSON.stringify(reply)}`);
    assert.ok(!reply.includes("?;"), `unexpected CAT error during AI1 burst: ${JSON.stringify(reply)}`);
    assert.equal(rawCatBurst(this, "AI0;", 120), "");
    assert.equal(rawCatBurst(this, "FA;MD0;", 150), "FA014200000;MD02;");
    this.assertWdtHealthy();
  }
}

/** Coexistence of cat-queue-sync with the full Recommended stack (Dist 20+). */
export class CatQueueSyncRecommendedStackAcceptance extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["cat-queue-sync"] as const;

  test_stacks_cleanly_with_recommended_pack_and_fixes_unpaced_dist20_phases(): void {
    this.assertOnOperatingScreen();
    // Directly exercise the exact unpaced Distribution 20 boot phases (0 ms and
    // 20 ms) that previously returned "?;?;" on stock MAIN 01-10.
    const snap = this.sim.snapshot();
    for (const delayMs of [0, 20, 25, 39]) {
      this.sim.restore(snap);
      this.session.armWdt(this.sim);
      if (delayMs > 0) this.sim.stepMs(delayMs);

      assert.equal(
        rawCatBurst(this, "FA013880000;MD02;", 200),
        "",
        `Recommended stack unpaced FA+MD failed at delay=${delayMs}ms`,
      );
      assert.equal(
        rawCatBurst(this, "MD04;FA029600000;CT01;CN00019;", 250),
        "",
        `Recommended stack unpaced 4-cmd burst failed at delay=${delayMs}ms`,
      );
      assert.equal(
        rawCatBurst(this, "FA;MD0;CT0;CN00;", 200),
        "FA029600000;MD04;CT01;CN00019;",
        `Recommended stack readback mismatch at delay=${delayMs}ms`,
      );
    }
    this.assertWdtHealthy();
  }
}
