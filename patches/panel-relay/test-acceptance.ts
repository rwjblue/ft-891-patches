/** MAIN-only, CPU-backed relay tests. No serial interface or hardware loader. */

import assert from "node:assert/strict";
import { spawn, spawnSync, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  closeSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface, type Interface as ReadlineInterface } from "node:readline";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  applyRegionChecked,
  EmbeddedMainTestCase,
  getActiveSession,
  patchRegions,
  readUpstreamPatch,
  ReportedMainTestCase,
  SkipTestError,
} from "../../tools/acceptance.ts";
import { validateStack } from "../../tools/bench-kit.ts";
import { bytesEqual, hexToBytes } from "../../tools/c674x/index.ts";
import { buildPatch, type Region } from "../../tools/patchbuild.ts";
import { cargoBuildArtifact, simBackend } from "../../tools/radiosim.ts";

const HERE = resolve(import.meta.dirname);

// Historical inputs are raw files, not the current contents of the same URLs.
const ARCHIVE: Readonly<Record<string, string>> = {
  "key-bus": "a2835f34e5a8e35e44fe95a21e16d8955b5ce9955da316858a47cead4e3602f6",
  "menu-favorites": "8b090ed69976956dc634068aa0728ff8d0b15e383176c5849ce05b22822d6dff",
  "idle-multi": "5e7769b3221f543052f593abd91840af188fb36dd477c065def1c2004c151632",
  "dual-tx-meter": "b2491b803a1636cd72db757fc6860ee97c1d9fe76c15c78e83680c6afdbe7164",
  "band-filters": "ba90458a75b6f377815e90c12e6038431c5a243ab106663884dc663ca963e53f",
  "softkey-pages": "7e9b167fc18bc4ff858590c82f69c3685487a8de03173767ca1a723af88d3f10",
  "data-wide-default": "cc31a1bc1333764c45a2356549e58912b9266f42e7fec732473e905b5bef639d",
};
const INSTALLED = "c6c66ad1516b13a9b504e0d85d30119ba56be286199a485317e0a5217970c7f5";
const INSTALLED_RELAY = "89cc520c62fd40e532e414fb3fa1b65d2fdeadaae611ba3b25c92f9a68044e07";
const STOCK_RELAY = "6989b88b3053e345e7113c0abbada82c03d3e572c0d182a9f1e5eb7b61639153";

function makeSyntheticBytes(seed: number, length: number): Uint8Array {
  const out = new Uint8Array(length);
  let state = seed >>> 0;
  for (let i = 0; i < length; i++) {
    state = (Math.imul(state, 1_664_525) + 1_013_904_223) >>> 0;
    out[i] = (state >>> 24) & 0xff;
  }
  return out;
}

const SYNTHETIC = makeSyntheticBytes(215, 0x60000);

function digest(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function concatBytes(...chunks: readonly Uint8Array[]): Uint8Array {
  let total = 0;
  for (const c of chunks) total += c.length;
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.length;
  }
  return out;
}

function sumBytes(data: Uint8Array): number {
  let total = 0;
  for (let i = 0; i < data.length; i++) total += data[i];
  return total;
}

function be(n: number): Uint8Array {
  const out = new Uint8Array(4);
  new DataView(out.buffer).setUint32(0, n >>> 0, false);
  return out;
}

function packet(data: Uint8Array): Uint8Array {
  const out = new Uint8Array(data.length + 1);
  out.set(data, 0);
  out[data.length] = -sumBytes(data) & 0xff;
  return out;
}

/** Original synthetic PANEL: no ready frame, reply only to received bytes. */
function silentPeer(): Uint8Array {
  const code = hexToBytes(
    "017d483000fffe92" + // enable PANEL SCI4 receive/transmit, no interrupts
      "6a2800fffe94736847f6" + // wait for RDRF
      "6a2800fffe956aa800ff2100" + // save received byte at PANEL_RX
      "0a086aa800fffe93" + // send byte + 1, distinguish from local echo
      "017d480000fffe9440d8", // clear receive/transmit flags and poll again
  );
  const out = new Uint8Array(0x400 + code.length);
  new DataView(out.buffer).setUint32(0, 0x400, false);
  out.set(code, 0x400);
  return out;
}

/** Synthetic 14-range erase map matching H8SX/1653 flash geometry. */
function syntheticMap(): Uint8Array {
  const sizes = [
    4096, 4096, 4096, 4096, 4096, 4096, 4096, 4096, 32768, 65536, 65536, 65536, 65536, 65536,
  ];
  const body = new Uint8Array(1 + sizes.length * 8);
  const dv = new DataView(body.buffer);
  body[0] = 14;
  let start = 0;
  let off = 1;
  for (const size of sizes) {
    dv.setUint32(off, start, false);
    start += size;
    dv.setUint32(off + 4, start - 1, false);
    off += 8;
  }
  const framed = new Uint8Array(3 + body.length);
  framed[0] = 0x36;
  framed[1] = (body.length >> 8) & 0xff;
  framed[2] = body.length & 0xff;
  framed.set(body, 3);
  return packet(framed);
}

function checked(frame: Uint8Array, header: Uint8Array, size: number): Uint8Array {
  if (
    frame.length !== header.length + size + 1 ||
    !bytesEqual(frame.subarray(0, header.length), header) ||
    sumBytes(frame) % 256 !== 0
  ) {
    throw new Error("bad frame");
  }
  return frame.subarray(header.length, frame.length - 1);
}

function checkMap(frame: Uint8Array): void {
  const blocks = checked(frame, new Uint8Array([0x36, 0x00, 0x71, 0x0e]), 112);
  const dv = new DataView(blocks.buffer, blocks.byteOffset, blocks.byteLength);
  let start = 0;
  for (let i = 0; i < 14; i++) {
    const first = dv.getUint32(i * 8, false);
    const last = dv.getUint32(i * 8 + 4, false);
    const size = i < 8 ? 4096 : i === 8 ? 32768 : 65536;
    if (first !== start || last !== start + size - 1) {
      throw new Error("wrong map bounds");
    }
    start += size;
  }
}

function checkTotal(frame: Uint8Array, image: Uint8Array): void {
  if (!bytesEqual(checked(frame, new Uint8Array([0x5b, 0x04]), 4), be(sumBytes(image) + 0x1fe0000))) {
    throw new Error("wrong total");
  }
}

function compare(frame: Uint8Array, expected: Uint8Array): void {
  const header = concatBytes(new Uint8Array([0x52]), be(expected.length));
  if (!bytesEqual(checked(frame, header, expected.length), expected)) {
    throw new Error("readback mismatch");
  }
}

function archivedPair(
  stock: Readonly<Record<string, Uint8Array>>,
  archiveDir: string,
  upstreamDir: string,
  relay: Record<string, unknown>,
): readonly [Uint8Array, Uint8Array] {
  // Rebuild both variants from pristine inputs. Never apply to a patched base.
  const docs: Record<string, Record<string, unknown>> = {};
  for (const [name, expected] of Object.entries(ARCHIVE)) {
    const raw = readFileSync(join(archiveDir, `${name}.patch.json`));
    if (digest(raw) !== expected) {
      throw new Error(`archived ${name} SHA-256 mismatch`);
    }
    docs[name] = JSON.parse(raw.toString("utf8")) as Record<string, unknown>;
  }
  for (const name of ["ft891_voltmeter", "ft891_bandupdown"]) {
    const raw = readUpstreamPatch(join(upstreamDir, `${name}.patch.json`));
    docs[name] = JSON.parse(Buffer.from(raw).toString("utf8")) as Record<string, unknown>;
  }
  docs["panel-relay"] = relay;
  validateStack(docs);

  const buf = Uint8Array.from(stock.main);
  const used = new Uint8Array(buf.length);
  let original: Uint8Array | null = null;
  for (const [name, doc] of Object.entries(docs)) {
    if (name === "panel-relay") {
      original = Uint8Array.from(buf);
      if (digest(original) !== INSTALLED) {
        throw new Error("not the installed MAIN");
      }
    }
    for (const region of patchRegions(doc, stock, name).main) {
      applyRegionChecked(buf, used, region, { board: "main", owner: name });
    }
  }
  if (original === null || digest(buf) !== INSTALLED_RELAY) {
    throw new Error("not the reviewed MAIN candidate");
  }
  return [original, Uint8Array.from(buf)];
}

interface Metrics {
  readonly power: number;
  readonly scheduler: number;
  readonly interrupts: number;
  readonly min_sp: number;
  readonly host_queue: number;
  readonly panel_queue: number;
  readonly errors: number;
  readonly error_sp: number;
  readonly overruns: number;
  readonly poll_gap: number;
  readonly release_wait: number;
  readonly kicks: number;
  readonly wdt_gap: number;
  readonly wdt_faults: number;
  readonly ms: number;
  readonly pc: number;
  readonly loops: number;
  readonly to_host: number;
  readonly to_panel: number;
  readonly p17_seen: number;
  readonly p16: number;
  readonly p16_changed: number;
  readonly pending_at_tail: number;
}

const sleepBuf = new Int32Array(new SharedArrayBuffer(4));

function withWireBuildLock<T>(lockPath: string, fn: () => T): T {
  let fd: number | null = null;
  const deadline = Date.now() + 120_000;
  while (fd === null) {
    try {
      fd = openSync(lockPath, "wx");
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code;
      if (code !== "EEXIST") throw err;
      if (Date.now() > deadline) {
        try {
          unlinkSync(lockPath);
        } catch {
          // ignore stale lock removal race
        }
      } else {
        Atomics.wait(sleepBuf, 0, 0, 25);
      }
    }
  }
  try {
    return fn();
  } finally {
    closeSync(fd);
    try {
      unlinkSync(lockPath);
    } catch {
      // ignore
    }
  }
}

function compileWireBinary(studyDir: string | null): string {
  simBackend();
  const cacheDir = join(tmpdir(), "ft891-sim-cache");
  mkdirSync(cacheDir, { recursive: true });
  return withWireBuildLock(join(cacheDir, "panel-relay-wire.lock"), () => {
    const rlib = cargoBuildArtifact(["--release", "-p", "ft891-sim-core", "--lib"], {
      targetName: "ft891_sim_core",
      kind: "lib",
      suffix: ".rlib",
      studyDir,
    });
    const wireRs = join(HERE, "wire.rs");
    const rustc = (process.env.RUSTC ?? "").trim() || "rustc";
    const st = statSync(rlib, { bigint: true });
    const h = createHash("sha256");
    h.update(readFileSync(wireRs));
    h.update(Buffer.from([0]));
    h.update(Buffer.from(rlib, "utf8"));
    h.update(Buffer.from(`${st.size}:${st.mtimeNs}`, "ascii"));
    h.update(Buffer.from(rustc, "ascii"));

    const ext = process.platform === "win32" ? ".exe" : "";
    const binary = join(cacheDir, `panel-relay-wire-${h.digest("hex").slice(0, 16)}${ext}`);
    if (!existsSync(binary)) {
      const tmpOut = `${binary}.${process.pid}.${randomBytes(4).toString("hex")}${ext}`;
      const args = [
        "--edition=2024",
        "-O",
        "--crate-type",
        "bin",
        "--extern",
        `ft891_sim_core=${rlib}`,
        wireRs,
        "-o",
        tmpOut,
      ];
      const proc = spawnSync(rustc, args, { encoding: "utf8" });
      if (proc.error) {
        if ((proc.error as NodeJS.ErrnoException).code === "ENOENT") {
          throw new Error("compiling Rust wire probe requires 'rustc' on PATH (or RUSTC)");
        }
        throw proc.error;
      }
      if (proc.status !== 0) {
        rmSync(tmpOut, { force: true });
        throw new Error(
          `failed to compile ${wireRs} (${[rustc, ...args].join(" ")}):\nstderr:\n${proc.stderr}`,
        );
      }
      renameSync(tmpOut, binary);
    }
    return binary;
  });
}

function toHexToken(data: Uint8Array): string {
  return data.length === 0 ? "-" : Buffer.from(data).toString("hex");
}

function fromHexToken(tok: string): Uint8Array {
  return tok === "-" ? new Uint8Array(0) : Uint8Array.from(Buffer.from(tok, "hex"));
}

/** Persistent async stdio RPC client for the compiled Rust `wire.rs` binary. */
class WireDriver {
  readonly #child: ChildProcessWithoutNullStreams;
  readonly #rl: ReadlineInterface;
  readonly #lineQueue: string[] = [];
  readonly #waiters: Array<{
    resolve: (line: string) => void;
    reject: (err: Error) => void;
  }> = [];
  #stderr = "";
  #closedError: Error | null = null;

  constructor(binaryPath: string) {
    this.#child = spawn(binaryPath, [], { stdio: ["pipe", "pipe", "pipe"] });
    this.#child.stderr.setEncoding("utf8");
    this.#child.stderr.on("data", (chunk: string) => {
      this.#stderr += chunk;
    });
    this.#rl = createInterface({ input: this.#child.stdout, crlfDelay: Infinity });
    this.#rl.on("line", (line: string) => {
      const waiter = this.#waiters.shift();
      if (waiter) waiter.resolve(line);
      else this.#lineQueue.push(line);
    });
    const failAll = (reason: string) => {
      if (this.#closedError !== null) return;
      const err = new Error(
        `panel-relay wire driver closed (${reason})${this.#stderr ? `\nstderr:\n${this.#stderr}` : ""}`,
      );
      this.#closedError = err;
      while (this.#waiters.length > 0) {
        this.#waiters.shift()!.reject(err);
      }
    };
    this.#child.on("error", err => failAll(err.message));
    this.#child.on("exit", (code, signal) => failAll(`code=${code} signal=${signal}`));
  }

  #readLine(): Promise<string> {
    const queued = this.#lineQueue.shift();
    if (queued !== undefined) return Promise.resolve(queued);
    if (this.#closedError !== null) return Promise.reject(this.#closedError);
    return new Promise((resolveLine, rejectLine) => {
      this.#waiters.push({ resolve: resolveLine, reject: rejectLine });
    });
  }

  async #rpc(command: string): Promise<string> {
    if (this.#closedError !== null) throw this.#closedError;
    this.#child.stdin.write(`${command}\n`);
    const reply = await this.#readLine();
    if (reply.startsWith("ERR ")) {
      throw new Error(`panel-relay wire RPC error: ${reply.slice(4)}`);
    }
    return reply;
  }

  async bridgeBoot(mainImage: Uint8Array, peer: Uint8Array): Promise<number> {
    const reply = await this.#rpc(`BOOT ${toHexToken(mainImage)} ${toHexToken(peer)}`);
    assert.ok(reply.startsWith("OK "), `unexpected BOOT reply: ${reply}`);
    return Number.parseInt(reply.slice(3), 10);
  }

  async restart(relay: boolean | number, speed: number, noise: number): Promise<void> {
    const reply = await this.#rpc(`RESTART ${relay ? 1 : 0} ${speed} ${noise}`);
    assert.equal(reply, "OK");
  }

  async setP17(high: boolean | number): Promise<void> {
    const reply = await this.#rpc(`SET_P17 ${high ? 1 : 0}`);
    assert.equal(reply, "OK");
  }

  async hold(ticks: number, pressed: boolean | number): Promise<number> {
    const reply = await this.#rpc(`HOLD ${ticks} ${pressed ? 1 : 0}`);
    assert.ok(reply.startsWith("OK "), `unexpected HOLD reply: ${reply}`);
    return Number.parseInt(reply.slice(3), 10);
  }

  async wire(
    data: Uint8Array,
    fromHost: boolean,
    spacing: number,
    jitter: number,
    lead: number,
    fault: number,
  ): Promise<{ rc: number; out: Uint8Array }> {
    const reply = await this.#rpc(
      `WIRE ${fromHost ? 1 : 0} ${spacing} ${jitter} ${lead} ${fault} ${toHexToken(data)}`,
    );
    assert.ok(reply.startsWith("WIRE "), `unexpected WIRE reply: ${reply}`);
    const rest = reply.slice(5);
    const space = rest.indexOf(" ");
    assert.ok(space > 0, `malformed WIRE reply: ${reply}`);
    const rc = Number.parseInt(rest.slice(0, space), 10);
    const out = fromHexToken(rest.slice(space + 1));
    return { rc, out };
  }

  async summary(): Promise<Metrics> {
    const reply = await this.#rpc("SUMMARY");
    assert.ok(reply.startsWith("SUMMARY "), `unexpected SUMMARY reply: ${reply}`);
    return JSON.parse(reply.slice(8)) as Metrics;
  }

  async close(): Promise<void> {
    try {
      if (this.#closedError === null && !this.#child.killed) {
        await this.#rpc("QUIT").catch(() => undefined);
      }
    } finally {
      this.#rl.close();
      this.#child.stdin.end();
      if (!this.#child.killed) {
        this.#child.kill();
      }
    }
  }
}

export class PanelRelay extends AcceptanceTestCase {
  static wireDriver: WireDriver | null = null;
  static peer: Uint8Array;
  static geometry: Uint8Array;
  static panel: Uint8Array;
  static pairs: Record<string, readonly [Uint8Array, Uint8Array]>;
  static regions: Region[];

  static override setUpClass(): void {
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        throw new SkipTestError(err.message);
      }
      throw err;
    }

    const tmp = mkdtempSync(join(tmpdir(), "ft891-panel-relay-"));
    try {
      const peer = silentPeer();
      const geometry = syntheticMap();
      const panel = session.stockPanel;
      const base = session.stockMain;
      const source = join(tmp, "main.bin");
      writeFileSync(source, base);
      const outPath = buildPatch(join(HERE, "patch.toml"), join(tmp, "relay.json"), {
        images: [source],
        stackable: true,
      });
      const relay = JSON.parse(readFileSync(outPath, "utf8")) as Record<string, unknown>;
      const stock = { main: base, panel };
      const targets = patchRegions(relay, stock, "panel-relay");
      const targetKeys = Object.keys(targets);
      if (
        targetKeys.length !== 1 ||
        targetKeys[0] !== "main" ||
        targets.main.some(r => r.expect === null)
      ) {
        throw new Error("expected guarded MAIN regions only");
      }

      const pairs: Record<string, readonly [Uint8Array, Uint8Array]> = {};
      const stacks: ReadonlyArray<readonly [string, readonly string[], readonly string[]]> = [
        ["stock", [], []],
        ["current", ReportedMainTestCase.patches, ReportedMainTestCase.upstreamPatches],
        ["same-label", EmbeddedMainTestCase.patches, EmbeddedMainTestCase.upstreamPatches],
      ];
      for (const [name, local, upstream] of stacks) {
        let [control, builtPanel] = session.buildStack(local, upstream);
        let [candidate, after] = session.buildStack([...local, "panel-relay"], upstream);
        if (!bytesEqual(after, builtPanel)) {
          throw new Error("relay changed PANEL");
        }
        if (name === "same-label") {
          // Deliberately identical historical labels on different bytes.
          // Negative control, NOT a browser build or installation record.
          control = EmbeddedMainTestCase.fillSlots(control);
          candidate = EmbeddedMainTestCase.fillSlots(candidate);
        }
        // Discard both meters' PANEL outputs. Normal boot uses stock PANEL.
        pairs[name] = [control, candidate];
      }
      const archive = process.env.FT891_RELAY_ARCHIVE;
      if (archive) {
        if (!session.flashPatchesDir) {
          throw new Error("FT891_RELAY_ARCHIVE requires FT891_FLASH_DIR");
        }
        pairs.installed = archivedPair(stock, archive, session.flashPatchesDir, relay);
      }

      const binary = compileWireBinary(session.studyDir);
      PanelRelay.peer = peer;
      PanelRelay.geometry = geometry;
      PanelRelay.panel = panel;
      PanelRelay.pairs = pairs;
      PanelRelay.regions = targets.main;
      PanelRelay.wireDriver = new WireDriver(binary);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  }

  static override async tearDownClass(): Promise<void> {
    if (PanelRelay.wireDriver !== null) {
      const d = PanelRelay.wireDriver;
      PanelRelay.wireDriver = null;
      await d.close();
    }
  }

  get #driver(): WireDriver {
    assert.ok(PanelRelay.wireDriver !== null, "wire driver not initialized");
    return PanelRelay.wireDriver;
  }

  test_scope_and_normal_boot(): void {
    assert.equal(digest(PanelRelay.pairs.stock[1]), STOCK_RELAY);
    assert.deepEqual(
      PanelRelay.regions.map(r => [r.address, r.data.length]),
      [
        [0x26330, 4],
        [0x48000, 258],
      ],
    );
    assert.deepEqual(
      PanelRelay.regions.map(r => digest(r.data)),
      [
        "ba9be272abb9ce8208653909467a39b0ce3b8c21159eeb3bb74a4226093d7af1",
        "13f34efba6dc084b6b441ca01e0666b63662700f66990f7f5ea3716f92c86af6",
      ],
    );
    const session = getActiveSession();
    for (const [name, [before, after]] of Object.entries(PanelRelay.pairs)) {
      const expected = Uint8Array.from(before);
      for (const r of PanelRelay.regions) {
        assert.deepEqual(expected.subarray(r.address, r.address + r.data.length), r.expect, name);
        expected.set(r.data, r.address);
      }
      assert.deepEqual(after, expected, name);
      for (const image of [before, after]) {
        const sim = new session.radiosim.RadioSim(image, PanelRelay.panel);
        try {
          sim.stepMs(7000);
          assert.equal(sim.readMainRam(0xff204c) & 2, 0, name);
          assert.ok(sim.status().lcdWriteCount > 0, name);
          assert.equal(sim.cat("ID;"), "ID0650;", name);
          if (name === "same-label") {
            assert.equal(sim.cat("VS;"), EmbeddedMainTestCase.vsReply, name);
          }
        } finally {
          sim.close();
        }
      }
    }
  }

  async #boot(image: Uint8Array, patched = true): Promise<void> {
    assert.equal(await this.#driver.bridgeBoot(image, PanelRelay.peer), 0);
    await this.#driver.restart(patched, 36, 215);
  }

  async #send(
    data: Uint8Array,
    host = false,
    options: {
      spacing?: number;
      jitter?: number;
      lead?: number;
      fault?: number;
      partial?: boolean;
    } = {},
  ): Promise<Uint8Array> {
    const { spacing = 160, jitter = 0, lead = 0, fault = 0, partial = false } = options;
    const { rc, out } = await this.#driver.wire(
      data,
      host,
      host ? 176 : spacing,
      jitter,
      lead,
      fault,
    );
    if (rc < 0) {
      const summary = await this.#driver.summary();
      assert.fail(`wire failed with rc=${rc} at pc=0x${summary.pc.toString(16)}`);
    }
    if (!partial) {
      assert.equal(rc, data.length);
    }
    assert.deepEqual(out, data.subarray(0, rc));
    return out;
  }

  async #healthy(): Promise<Metrics> {
    const s = await this.#driver.summary();
    assert.equal(s.errors + s.overruns + s.wdt_faults, 0);
    assert.equal(s.interrupts, s.ms);
    assert.ok(Math.min(s.loops, s.power, s.scheduler, s.kicks) > s.ms);
    assert.ok(s.wdt_gap <= 2);
    assert.ok(s.poll_gap < 152);
    assert.ok(s.min_sp >= 0xffbde6);
    return s;
  }

  async #inquiry(
    client: "vendor" | "upstream" | "short" | "map",
  ): Promise<readonly [Uint8Array[], number, number]> {
    // Synthetic successful prefixes only. Model the two positions of the
    // 100 ms sync pause, not the USB stack or an actual host executable.
    const replies: ReadonlyArray<readonly [number, Uint8Array]> = [
      [0x00, new Uint8Array([0x00])],
      [0x55, new Uint8Array([0xe6])],
      [
        0x20,
        packet(
          concatBytes(
            new Uint8Array([0x30, 0x0f, 0x01, 0x0d]),
            Uint8Array.from(Buffer.from("4C03R5F61653R", "ascii")),
          ),
        ),
      ],
      [0x27, packet(new Uint8Array([0x37, 0x02, 0x00, 0x80]))],
      [0x25, packet(concatBytes(new Uint8Array([0x35, 0x09, 0x01]), be(0), be(0x5ffff)))],
      [0x26, PanelRelay.geometry],
    ];
    const count = { vendor: 4, upstream: 4, short: 5, map: 6 }[client];
    const seen: Uint8Array[] = [];
    for (let i = 0; i < count; i++) {
      const [command, reply] = replies[i];
      await this.#driver.setP17(i % 2);
      if (command === 0x55 && client !== "vendor") {
        assert.equal(await this.#driver.hold(30720, 0), 0);
      }
      if (command >= 0x20) {
        assert.equal(await this.#driver.hold(3072, 0), 0);
      }
      await this.#send(new Uint8Array([command]), true);
      seen.push(await this.#send(reply, false, { spacing: 174 }));
      if (command === 0x55 && client === "vendor") {
        assert.equal(await this.#driver.hold(30720, 0), 0);
      }
    }
    assert.equal(await this.#driver.hold(3072, 0), 0);
    const s = await this.#healthy();
    const totalSeen = seen.reduce((acc, chunk) => acc + chunk.length, 0);
    assert.deepEqual([s.to_panel, s.to_host], [count, totalSeen]);
    assert.equal(s.p17_seen, 3);
    assert.equal(s.p16_changed, 0);
    if (client === "map") {
      checkMap(seen[seen.length - 1]);
      assert.equal(s.pending_at_tail, 2);
    }
    return [seen, s.p16, s.ms];
  }

  async test_preselection_collision(): Promise<void> {
    // Each checkpoint is taken seven simulated seconds after reset.
    // No banner at boot or on late join. Neither the inquiry transcript
    // nor the observed flow-control register state identifies the loop.
    const clients = ["vendor", "upstream", "short", "map"] as const;
    for (const [name, pair] of Object.entries(PanelRelay.pairs)) {
      const controls = new Map<string, readonly [Uint8Array[], number, number]>();
      for (let patched = 0; patched < pair.length; patched++) {
        const image = pair[patched];
        await this.#boot(image, patched !== 0);
        for (const client of clients) {
          await this.#driver.restart(patched, 36, 215);
          await this.#driver.setP17(1);
          assert.equal(await this.#driver.hold(30720, 0), 0);
          const s = await this.#driver.summary();
          assert.deepEqual([s.to_host, s.to_panel], [0, 0], `${name} patched=${patched} ${client}`);
          const observation = await this.#inquiry(client);
          if (!patched) {
            controls.set(client, observation);
          } else {
            assert.deepEqual(
              observation,
              controls.get(client),
              `${name} patched=${patched} ${client}`,
            );
          }
        }

        // Same cadence, separate transport-only experiment. No loader
        // command: the passing map does not predict a long response.
        await this.#driver.restart(patched, 36, 215);
        const reply = packet(
          concatBytes(new Uint8Array([0x52]), be(1024), SYNTHETIC.subarray(0, 1024)),
        );
        const got = await this.#send(reply, false, { spacing: 174, partial: true });
        if (patched) {
          compare(got, SYNTHETIC.subarray(0, 1024));
          await this.#healthy();
        } else {
          assert.equal(got.length, 262);
          assert.equal((await this.#driver.summary()).errors, 1);
        }
      }
    }
  }

  async test_fast_map_exposes_buffering_only_on_both_links(): Promise<void> {
    // Count completed inputs minus output starts at the last arrival.
    // Only the simulator or a synchronized two-link capture sees both.
    await this.#boot(PanelRelay.pairs.stock[1]);
    await this.#send(new Uint8Array([0x26]), true);
    checkMap(await this.#send(PanelRelay.geometry, false, { spacing: 160 }));
    assert.equal((await this.#healthy()).pending_at_tail, 11);
  }

  async test_map_has_no_boot_binding(): Promise<void> {
    // An old prefix retained by a host plus a new suffix can pass every
    // map check, even with different MAINs on either side of the reset.
    const [stock, relay] = PanelRelay.pairs.stock;
    await this.#boot(relay);
    await this.#send(new Uint8Array([0x26]), true);
    const prefix = await this.#send(PanelRelay.geometry.subarray(0, 32));
    await this.#boot(stock, false);
    await this.#send(new Uint8Array([0x26]), true);
    const fresh = await this.#send(PanelRelay.geometry, false, { spacing: 174 });
    checkMap(concatBytes(prefix, fresh.subarray(prefix.length)));

    const badFrames: Uint8Array[] = [
      fresh.subarray(1),
      concatBytes(fresh.subarray(0, 32), fresh.subarray(33)),
      concatBytes(fresh.subarray(0, 32), fresh.subarray(31)),
      concatBytes(
        fresh.subarray(0, 32),
        new Uint8Array([fresh[32] ^ 1]),
        fresh.subarray(33),
      ),
      concatBytes(prefix, fresh),
    ];
    for (const bad of badFrames) {
      await this.#driver.restart(0, 36, 215);
      const sent = await this.#send(bad, false, { spacing: 174 });
      assert.throws(() => checkMap(sent));
    }
  }

  async test_timing_controls(): Promise<void> {
    for (const [name, pair] of Object.entries(PanelRelay.pairs)) {
      for (let patched = 0; patched < pair.length; patched++) {
        await this.#boot(pair[patched], patched !== 0);
        for (const lead of [0, 16, 32]) {
          for (const size of [18, 32, 117, 1030]) {
            await this.#driver.restart(patched, 36, 215);
            const data = size === 117 ? PanelRelay.geometry : SYNTHETIC.subarray(0, size);
            const sent = await this.#send(data, false, { lead, partial: true });
            const want = patched ? size : Math.min(size, 32 + Math.trunc(lead / 16));
            const ctx = `${name} patched=${patched} lead=${lead} size=${size}`;
            assert.equal(sent.length, want, ctx);
            const s = await this.#driver.summary();
            assert.equal(s.errors, want < size ? 1 : 0, ctx);
            assert.equal(Boolean(s.overruns), want < size, ctx);
          }
        }
      }
    }
  }

  async test_wrap_and_jitter(): Promise<void> {
    for (const [name, [, image]] of Object.entries(PanelRelay.pairs)) {
      await this.#boot(image);
      let i = 0;
      for (const speed of [36, 9, 3]) {
        for (const spacing of [152, 160, 174, 176]) {
          for (const lead of [0, 16, 32]) {
            await this.#driver.restart(1, speed, 215 + i);
            i += 1;
            const transfers: ReadonlyArray<readonly [Uint8Array, boolean]> = [
              [PanelRelay.geometry, false],
              [SYNTHETIC.subarray(0, 134), true],
              [new Uint8Array([0x06]), false],
              [SYNTHETIC.subarray(0, 1030), false],
            ];
            for (let rep = 0; rep < 3; rep++) {
              for (const [data, host] of transfers) {
                await this.#send(data, host, { spacing, jitter: 6, lead });
              }
            }
            try {
              await this.#healthy();
            } catch (err) {
              throw new Error(
                `${name} speed=${speed} spacing=${spacing} lead=${lead}: ${err instanceof Error ? err.message : String(err)}`,
                { cause: err },
              );
            }
          }
        }
      }
    }
  }

  async test_terminal_errors_and_power(): Promise<void> {
    for (const [name, pair] of Object.entries(PanelRelay.pairs)) {
      for (let patched = 0; patched < pair.length; patched++) {
        await this.#boot(pair[patched], patched !== 0);
        assert.equal(await this.#driver.hold(30720, 0), 0);
        assert.equal(await this.#driver.hold(614400, 1), 0);
        assert.equal(await this.#driver.hold(307200, 0), 0);
        const s = await this.#driver.summary();
        assert.ok(s.release_wait > 0, `${name} patched=${patched}`);
        assert.ok(s.min_sp >= 0xffbdde, `${name} patched=${patched}`);
        assert.equal(s.wdt_faults, 0, `${name} patched=${patched}`);
      }
      for (const host of [false, true]) {
        for (const fault of [1, 2, 8, 16, 32]) {
          const ctx = `${name} host=${host} fault=${fault}`;
          await this.#driver.restart(1, 36, 215);
          const prefix = await this.#send(SYNTHETIC.subarray(0, 1030), host, {
            fault,
            partial: true,
          });
          // A blocked transmitter sends nothing. For all injected
          // receive faults, not even the fifth byte may get out.
          assert.ok(prefix.length <= (fault === 1 ? 0 : 4), ctx);
          const s = await this.#driver.summary();
          assert.deepEqual([s.errors, s.error_sp], [1, 0xffbffc], ctx);
          const queued = host ? s.host_queue : s.panel_queue;
          assert.equal(queued === 255, fault === 1, ctx);
          assert.equal(Boolean(s.overruns), fault === 2, ctx);
          assert.deepEqual(
            await this.#send(new Uint8Array([0x06]), !host, { partial: true }),
            new Uint8Array(0),
            ctx,
          );
          assert.equal(await this.#driver.hold(30720, 0), 0, ctx);
          const later = await this.#driver.summary();
          assert.ok(later.power > s.power, ctx);
          assert.ok(later.kicks > s.kicks, ctx);
          assert.deepEqual([later.errors, later.wdt_faults], [1, 0], ctx);
        }
      }
    }
  }

  async test_not_a_verifier(): Promise<void> {
    // The bridge transports bad input too. Only the host can reject it.
    await this.#boot(PanelRelay.pairs.stock[1]);
    const badMaps: Uint8Array[] = [
      PanelRelay.geometry.subarray(0, 32),
      PanelRelay.geometry.subarray(0, PanelRelay.geometry.length - 1),
      packet(
        concatBytes(
          PanelRelay.geometry.subarray(0, 4),
          be(1),
          PanelRelay.geometry.subarray(8, PanelRelay.geometry.length - 1),
        ),
      ),
    ];
    for (const bad of badMaps) {
      const sent = await this.#send(bad);
      assert.throws(() => checkMap(sent));
    }

    const data = SYNTHETIC.subarray(0, 128);
    const badTotal = await this.#send(
      packet(concatBytes(new Uint8Array([0x5b, 0x04]), be(sumBytes(data)))),
    );
    assert.throws(() => checkTotal(badTotal, data), /wrong total/);

    const good = packet(concatBytes(new Uint8Array([0x52]), be(128), data));
    const reversedData = Uint8Array.from(data).reverse();
    const badReads: Uint8Array[] = [
      good.subarray(0, good.length - 1),
      concatBytes(
        good.subarray(0, good.length - 1),
        new Uint8Array([good[good.length - 1] ^ 1]),
      ),
      packet(concatBytes(new Uint8Array([0x52]), be(127), data)),
      packet(concatBytes(new Uint8Array([0x52]), be(128), reversedData)),
    ];
    for (const bad of badReads) {
      const sent = await this.#send(bad);
      assert.throws(() => compare(sent, data));
    }
    await this.#healthy();
  }

  async test_protocol(): Promise<void> {
    // Short CI run by default. Full runs never reset at block boundaries.
    const full = process.env.FT891_RELAY_FULL === "1";
    const data = full ? SYNTHETIC : SYNTHETIC.subarray(0, 2048);
    for (const [name, [, image]] of Object.entries(PanelRelay.pairs)) {
      await this.#boot(image);
      for (const size of [1024, 128, 16]) {
        await this.#driver.restart(1, 9, 215);
        await this.#exchange(data, size);
        const s = await this.#healthy();
        if (full) {
          process.stdout.write(
            `${name}: ${Math.trunc(data.length / 128)} writes, ` +
              `${Math.trunc(data.length / size)} x ${size} verified, ` +
              `peak sampled queue ${s.panel_queue}, min SP 0x${s.min_sp.toString(16)}, ` +
              `${s.interrupts} IRQs\n`,
          );
        }
      }
    }
  }

  async #exchange(image: Uint8Array, size: number): Promise<void> {
    // Synthetic sink, not a model of boot state entry, erase or support.
    const transfer = (frame: Uint8Array, host = false) =>
      this.#send(frame, host, { jitter: size < 1024 ? 4 : 0 });

    await transfer(new Uint8Array([0x26]), true);
    checkMap(await transfer(PanelRelay.geometry));
    const stored = new Uint8Array(image.length);
    let storedLen = 0;
    for (let addr = 0; addr < image.length; addr += 128) {
      const msg = packet(
        concatBytes(new Uint8Array([0x50]), be(addr), image.subarray(addr, addr + 128)),
      );
      const chunk = checked(
        await transfer(msg, true),
        concatBytes(new Uint8Array([0x50]), be(storedLen)),
        128,
      );
      stored.set(chunk, storedLen);
      storedLen += chunk.length;
      await transfer(new Uint8Array([0x06]));
    }
    await transfer(packet(concatBytes(new Uint8Array([0x50]), be(0xffffffff))), true);
    await transfer(new Uint8Array([0x06]));
    await transfer(new Uint8Array([0x4b]), true);
    const total = packet(
      concatBytes(new Uint8Array([0x5b, 0x04]), be(sumBytes(stored) + 0x1fe0000)),
    );
    checkTotal(await transfer(total), image);
    let matched = 0;
    while (matched < image.length) {
      const req = packet(
        concatBytes(new Uint8Array([0x52, 0x09, 0x01]), be(matched), be(size)),
      );
      const payload = checked(
        await transfer(req, true),
        new Uint8Array([0x52, 0x09, 0x01]),
        8,
      );
      const dv = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
      const addr = dv.getUint32(0, false);
      const count = dv.getUint32(4, false);
      assert.deepEqual([addr, count], [matched, size]);
      const reply = packet(
        concatBytes(new Uint8Array([0x52]), be(count), stored.subarray(addr, addr + count)),
      );
      compare(await transfer(reply), image.subarray(matched, matched + size));
      matched += count;
    }
    assert.equal(matched, image.length);
  }
}
