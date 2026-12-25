/** Offline unit tests for tools/cat-pty.ts. */

import assert from "node:assert/strict";
import { createReadStream, createWriteStream } from "node:fs";
import { test } from "node:test";
import { CatPty, POSIX_ONLY } from "../tools/cat-pty.ts";
import type { RadioSimLike } from "../tools/radiosim.ts";

class FakeCatSim {
  steps = 0;
  ram = new Uint8Array(64);
  failOnStep = false;
  #rxBuf = "";
  #txOut: Buffer[] = [];

  stepMs(ms: number): void {
    if (this.failOnStep) throw new Error("synthetic sim fault");
    this.steps += ms;
  }

  catWrite(bytes: Uint8Array | string): number {
    const text = typeof bytes === "string" ? bytes : Buffer.from(bytes).toString("utf8");
    this.#rxBuf += text;
    while (this.#rxBuf.includes(";")) {
      const idx = this.#rxBuf.indexOf(";");
      const cmd = this.#rxBuf.slice(0, idx + 1);
      this.#rxBuf = this.#rxBuf.slice(idx + 1);
      if (cmd === "ID;") {
        this.#txOut.push(Buffer.from("ID0650;", "ascii"));
      } else if (cmd === "FA;") {
        this.#txOut.push(Buffer.from("FA014200000;", "ascii"));
      } else {
        this.#txOut.push(Buffer.from("?;", "ascii"));
      }
    }
    return typeof bytes === "string" ? Buffer.byteLength(bytes) : bytes.length;
  }

  catRead(maxLen = 512): Uint8Array {
    if (this.#txOut.length === 0) return new Uint8Array(0);
    const merged = Buffer.concat(this.#txOut);
    const take = Math.min(maxLen, merged.length);
    const out = Uint8Array.from(merged.subarray(0, take));
    this.#txOut = take < merged.length ? [merged.subarray(take)] : [];
    return out;
  }

  readMainRamBytes(addr: number, length: number): Uint8Array {
    return Uint8Array.from(this.ram.subarray(addr, addr + length));
  }
}

test("CatPty validates stepMs and speed arguments", async () => {
  const sim = new FakeCatSim() as unknown as RadioSimLike;
  await assert.rejects(() => CatPty.open(sim, { stepMs: 0 }), /stepMs must be > 0/);
  await assert.rejects(() => CatPty.open(sim, { stepMs: -5 }), /stepMs must be > 0/);
  await assert.rejects(() => CatPty.open(sim, { speed: 0 }), /speed must be > 0/);
  await assert.rejects(() => CatPty.open(sim, { speed: -1 }), /speed must be > 0/);
});

test("CatPty relays CAT bytes bidirectionally over a POSIX PTY without Python", { skip: !POSIX_ONLY }, async () => {
  const fake = new FakeCatSim();
  fake.ram[4] = 0x5a;
  fake.ram[5] = 0xa5;
  const port = await CatPty.open(fake as unknown as RadioSimLike, { stepMs: 5, speed: 4.0 });
  try {
    assert.ok(port.path.startsWith("/dev/"), `unexpected PTY path: ${port.path}`);
    assert.deepEqual(port.readMainRamBytes(4, 2), new Uint8Array([0x5a, 0xa5]));

    const reply = await new Promise<string>((resolve, reject) => {
      let acc = "";
      const reader = createReadStream(port.path);
      const writer = createWriteStream(port.path);
      const timer = setTimeout(() => {
        reader.destroy();
        writer.destroy();
        reject(new Error(`timed out waiting for PTY reply; got=${JSON.stringify(acc)}`));
      }, 5000);
      reader.on("data", (chunk: Buffer | string) => {
        acc += typeof chunk === "string" ? chunk : chunk.toString("ascii");
        if (acc.includes("ID0650;") && acc.includes("FA014200000;")) {
          clearTimeout(timer);
          reader.destroy();
          writer.end();
          resolve(acc);
        }
      });
      reader.on("error", err => {
        clearTimeout(timer);
        reject(err);
      });
      writer.on("error", err => {
        clearTimeout(timer);
        reject(err);
      });
      writer.write("ID;FA;");
    });

    assert.equal(reply, "ID0650;FA014200000;");
  } finally {
    await port.close();
  }

  assert.equal(port.sent.toString("ascii"), "ID;FA;");
  assert.equal(port.received.toString("ascii"), "ID0650;FA014200000;");
  assert.ok(fake.steps > 0);
});

test("CatPty surfaces simulator tick errors on close()", { skip: !POSIX_ONLY }, async () => {
  const fake = new FakeCatSim();
  fake.failOnStep = true;
  const port = await CatPty.open(fake as unknown as RadioSimLike, { stepMs: 5, speed: 4.0 });
  // Allow at least one tick to run and capture the error.
  await new Promise(resolve => setTimeout(resolve, 30));
  await assert.rejects(() => port.close(), /CAT PTY bridge failed/);
});
