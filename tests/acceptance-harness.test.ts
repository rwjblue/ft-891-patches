/** Offline unit tests for tools/acceptance.ts and tools/radiosim.ts (zero Yaesu firmware required). */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { deflateRawSync } from "node:zlib";
import {
  AcceptanceSession,
  applyRegionChecked,
  buildWorkItems,
  decodeSfl,
  decodeSoftkeys,
  decodeSubLine,
  decodeToastText,
  defineSuite,
  discoverAcceptanceModules,
  discoverPythonAcceptanceModules,
  EmbeddedMainTestCase,
  fillBuildVersionSlots,
  FLASH_PIN,
  FLASH_REVISION,
  LCD_FB_SIZE,
  lcdRegionDiffCount,
  loadFlashPin,
  loadLatestDistribution,
  loadMenuIdTables,
  MAIN_MENU_SELECTED_INDEX,
  MAIN_OP_PAYLOAD_BASE,
  MAIN_PANEL_POPUP_FLAGS,
  MAIN_RADIO_MODE_FLAGS,
  MAIN_SOFTKEY_FOCUS_TIMER,
  OP_OFF_DUAL_TX_BAR,
  OP_OFF_DUAL_TX_MODE,
  OP_OFF_OVERLAY_FLAGS,
  OP_OFF_SOFTKEY_0,
  OP_OFF_SUB_FREQ_FLAGS,
  OP_OFF_SUB_TEXT_LINE,
  OP_OFF_TOAST_CENTER,
  PANEL_OP_PAYLOAD_BASE,
  parseCliArgs,
  parseJobs,
  parseShard,
  patchRegions,
  RadioTestCase,
  readUpstreamPatch,
  readZipEntries,
  resolveDistributionPreset,
  runWorkItemInProcess,
  selectShard,
  setActiveSession,
  SFL_CIPHER_TABLE,
  UPSTREAM_PATCHES,
  UPSTREAM_RECOMMENDED,
  verifyFlashPinDir,
  type DspSummary,
  type RadioSimLike,
  type RadioSimModule,
  type WorkItem,
} from "../tools/acceptance.ts";
import {
  Key,
  type KeyId,
  lcdPixel,
  lcdRegionPopcount,
  OBS_ABI_VERSION,
  OBS_BOARD_FRAM,
  OBS_BOARD_MAIN,
  OBS_BOARD_PANEL,
  OBS_WATCH_CONTROL,
  OBS_WATCH_CONTROL_ALL,
  OBS_WATCH_DEST,
  OBS_WATCH_EXC,
  OBS_WATCH_ORIGIN,
  OBS_WATCH_READ,
  OBS_WATCH_VECTOR,
  OBS_WATCH_WRITE,
  pokeMainRam,
  renderLcdBraille,
  renderLcdHalfblocks,
  resolveKey,
  SimObserverError,
  type SimStatus,
} from "../tools/radiosim.ts";

function withTempDir<T>(fn: (dir: string) => T): T {
  const dir = mkdtempSync(join(tmpdir(), "ft891-accept-test-"));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function makeSrec(rtype: string, addr: number, addrLen: number, data: Uint8Array): string {
  const payload = new Uint8Array(addrLen + data.length);
  for (let i = 0; i < addrLen; i++) {
    payload[i] = (addr >>> ((addrLen - 1 - i) * 8)) & 0xff;
  }
  payload.set(data, addrLen);
  const count = payload.length + 1;
  let sum = count;
  for (const b of payload) sum += b;
  const chk = ~sum & 0xff;
  const hex = Buffer.from(payload).toString("hex").toUpperCase();
  return `S${rtype}${count.toString(16).toUpperCase().padStart(2, "0")}${hex}${chk.toString(16).toUpperCase().padStart(2, "0")}`;
}

function encodeSfl(records: readonly string[]): Uint8Array {
  const lines: Uint8Array[] = [Buffer.from("; synthetic SFL test fixture", "ascii")];
  let ctr = 0;
  for (let idx = 0; idx < records.length; idx++) {
    const rec = records[idx];
    const isVs = idx === 0 && rec.startsWith("S0");
    const prefix = isVs ? Buffer.from("VS", "ascii") : Buffer.alloc(0);
    const body = Buffer.from(isVs ? rec.slice(2) : rec, "ascii");
    const enc = new Uint8Array(prefix.length + body.length);
    enc.set(prefix, 0);
    for (let i = 0; i < body.length; i++) {
      enc[prefix.length + i] = (body[i] + SFL_CIPHER_TABLE[ctr]) & 0xff;
      ctr = (ctr + 1) % SFL_CIPHER_TABLE.length;
    }
    lines.push(enc);
  }
  return Buffer.concat(lines.flatMap(l => [l, Buffer.from("\r\n", "ascii")]));
}

function makeSyntheticZip(entries: readonly (readonly [string, Uint8Array, boolean])[]): Uint8Array {
  const localParts: Buffer[] = [];
  const cdParts: Buffer[] = [];
  let offset = 0;

  for (const [name, data, compress] of entries) {
    const nameBuf = Buffer.from(name, "utf8");
    const compData = compress ? deflateRawSync(data) : Buffer.from(data);
    const method = compress ? 8 : 0;

    const lfh = Buffer.alloc(30);
    lfh.writeUInt32LE(0x04034b50, 0);
    lfh.writeUInt16LE(20, 4);
    lfh.writeUInt16LE(method, 8);
    lfh.writeUInt32LE(compData.length, 18);
    lfh.writeUInt32LE(data.length, 22);
    lfh.writeUInt16LE(nameBuf.length, 26);
    localParts.push(lfh, nameBuf, compData);

    const cdh = Buffer.alloc(46);
    cdh.writeUInt32LE(0x02014b50, 0);
    cdh.writeUInt16LE(20, 4);
    cdh.writeUInt16LE(20, 6);
    cdh.writeUInt16LE(method, 10);
    cdh.writeUInt32LE(compData.length, 20);
    cdh.writeUInt32LE(data.length, 24);
    cdh.writeUInt16LE(nameBuf.length, 28);
    cdh.writeUInt32LE(offset, 42);
    cdParts.push(cdh, nameBuf);

    offset += lfh.length + nameBuf.length + compData.length;
  }

  const cdBuf = Buffer.concat(cdParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);

  return Buffer.concat([...localParts, cdBuf, eocd]);
}

class FakeRadioSim implements RadioSimLike {
  readonly mainImg: Uint8Array;
  readonly panelImg: Uint8Array;
  readonly mainRam = new Uint8Array(0xc000);
  readonly panelRam = new Uint8Array(0xc000);
  readonly fram = new Uint8Array(0x8000);
  readonly lcd = new Uint8Array(LCD_FB_SIZE);
  readonly keys = new Map<string, boolean>();
  simMs = 0;
  closed = false;
  wdtTimeouts: [number, number] = [0, 0];
  cwState: [boolean, boolean, boolean] = [false, false, false];
  fc50State: [boolean, number] = [false, 0];
  afPot = 0x80;
  enc3Steps = 0;

  constructor(mainImg?: Uint8Array | null, panelImg?: Uint8Array | null) {
    this.mainImg = mainImg ?? new Uint8Array(0);
    this.panelImg = panelImg ?? new Uint8Array(0);
    // Unique signature inside MAIN RAM 0xff2000..0xff2600 so pokeMainRam finds it uniquely.
    for (let i = 0; i < 16; i++) {
      this.mainRam[0x2000 + i] = (0xa0 + i) & 0xff;
    }
  }

  close(): void {
    this.closed = true;
  }
  bootToOperating(): number {
    this.simMs = 500;
    return 500;
  }
  stepMs(ms: number): void {
    this.simMs += ms;
  }
  reset(): void {
    this.simMs = 0;
  }
  powerCycle(): void {
    this.simMs = 0;
  }
  status(): SimStatus {
    return {
      simMs: this.simMs,
      mainPc: 0x1000,
      panelPc: 0x1000,
      mainFaultPc: 0,
      panelFaultPc: 0,
      mainFaultWord: 0,
      panelFaultWord: 0,
      mainStatus: 0,
      panelStatus: 0,
      panelLeds: 0,
      txLed: false,
      rxLed: true,
      vddDecivolts: 138,
      lcdWriteCount: 1,
      framReadCount: 0,
      framWriteCount: 0,
      sci5TxTotal: 0,
      sci4PanelTxTotal: 0,
      mainInsns: 1000,
      panelInsns: 1000,
      mainWdtKicks: 500,
      panelWdtKicks: 500,
      mainWdtMaxGapMs: 12,
      panelWdtMaxGapMs: 3,
      mainWdtOverflows: 0,
      panelWdtOverflows: 0,
      fc50CmdCount: 0,
      mainWdtEnabled: true,
      panelWdtEnabled: true,
      fc50Attached: this.fc50State[0],
      fc50WaitActive: false,
      sidetoneHz: 0,
      rfScopeEnabled: false,
      fc50Matched: false,
      fc50Bypassed: false,
      fc50Swr10: 10,
      fc50MemCount: 0,
      fc50TuneCount: 0,
      atasAttached: false,
      atasMotorDir: 0,
      atasPosUm: 0,
      atasTargetUm: 0,
      atasSwr10: 10,
      atasOvercurrent: false,
      atasMoveMs: 0,
    };
  }
  dspSummary(): DspSummary {
    return {
      versionMajor: 2,
      versionMinor: 5,
      linkReady: true,
      txActive: false,
      rxMode: 0,
      txMode: 0,
      agcEnable: true,
      agcMode: 1,
      widthCode: [0],
      rxIfShift: 0,
      txIfShift: 0,
      cwPitch10hz: 70,
      dnrLevel: 0,
      autoNotch: 0,
      manualNotch: 0,
      contourFreq: 0,
      contourLevel: 0,
      contourWidth: 0,
      apf: 0,
      nbCfg: 0,
      nbLevel: 0,
      txProcLevel: 0,
      cmdCount: 0,
      pollCount: 1,
      rxWidthOp: null,
      rxWidthCode: null,
      rxRebuildCount: 0,
      rxModeName: "USB",
      txModeName: "USB",
      rxIfShiftHz: 0,
    };
  }
  snapshot(): Uint8Array {
    const out = new Uint8Array(this.mainRam.length + this.panelRam.length + this.lcd.length);
    out.set(this.mainRam, 0);
    out.set(this.panelRam, this.mainRam.length);
    out.set(this.lcd, this.mainRam.length + this.panelRam.length);
    return out;
  }
  restore(state: Uint8Array): void {
    const n = this.mainRam.length;
    this.mainRam.set(state.subarray(0, n));
    this.panelRam.set(state.subarray(n, 2 * n));
    this.lcd.set(state.subarray(2 * n, 2 * n + LCD_FB_SIZE));
  }
  keyDown(key: KeyId | number | string): void {
    this.keys.set(String(key), true);
  }
  keyUp(key: KeyId | number | string): void {
    this.keys.set(String(key), false);
  }
  turnMainDial(): void {}
  turnMulti(): void {}
  turnEnc3(steps: number): void {
    this.enc3Steps += steps;
  }
  setAfPot(value: number): void {
    this.afPot = value;
  }
  setPtt(): void {}
  setCwKey(opts: { dot?: boolean; dash?: boolean; txReq?: boolean } = {}): void {
    this.cwState = [Boolean(opts.dot), Boolean(opts.dash), Boolean(opts.txReq)];
  }
  setFc50(opts: { attached?: boolean; waitMs?: number } = {}): void {
    this.fc50State = [opts.attached ?? true, opts.waitMs ?? 250];
  }
  setFc50Load(): void {}
  setAtas(): void {}
  setRfScope(): void {}
  setWdtTimeout(opts: { mainMs?: number; panelMs?: number } = {}): void {
    this.wdtTimeouts = [opts.mainMs ?? 0, opts.panelMs ?? 0];
  }
  setMeters(): void {}
  setDvsPlayback(): void {}
  catWrite(): number {
    return 0;
  }
  catRead(): Uint8Array {
    return new Uint8Array(0);
  }
  cat(cmd: string): string {
    return `OK:${cmd}`;
  }
  lcdBytes(): Uint8Array {
    return Uint8Array.from(this.lcd);
  }
  framBytes(): Uint8Array {
    return Uint8Array.from(this.fram);
  }
  loadFram(data: Uint8Array): void {
    this.fram.set(data.subarray(0, this.fram.length));
  }
  readMainRam(addr: number): number {
    return this.mainRam[addr - 0xff0000];
  }
  readMainRamBytes(addr: number, length: number): Uint8Array {
    const off = addr - 0xff0000;
    return Uint8Array.from(this.mainRam.subarray(off, off + length));
  }
  mainIoShadow(): number {
    return 0;
  }
  readPanelRam(addr: number): number {
    return this.panelRam[addr - 0xff0000];
  }
  readPanelRamBytes(addr: number, length: number): Uint8Array {
    const off = addr - 0xff0000;
    return Uint8Array.from(this.panelRam.subarray(off, off + length));
  }
}

const FakeRadioSimMod: RadioSimModule = {
  RadioSim: FakeRadioSim,
  SimObserverError,
  OBS_ABI_VERSION,
  OBS_BOARD_MAIN,
  OBS_BOARD_PANEL,
  OBS_BOARD_FRAM,
  OBS_WATCH_READ,
  OBS_WATCH_WRITE,
  OBS_WATCH_VECTOR,
  OBS_WATCH_EXC,
  OBS_WATCH_CONTROL,
  OBS_WATCH_ORIGIN,
  OBS_WATCH_DEST,
  OBS_WATCH_CONTROL_ALL,
  renderLcdBraille: () => ["(synthetic lcd)"],
};

test("decodeSfl decodes synthetic SFL records and rejects bad inputs", () => {
  const payload = new Uint8Array([0x12, 0x34, 0x56, 0x78]);
  const sfl = encodeSfl([
    makeSrec("0", 0, 2, Buffer.from("HDR", "ascii")),
    makeSrec("2", 0x001000, 3, payload),
    makeSrec("8", 0, 3, new Uint8Array(0)),
  ]);
  const decoded = decodeSfl(sfl, { flashSize: 0x2000 });
  assert.equal(decoded.length, 0x2000);
  assert.deepEqual(decoded.subarray(0x1000, 0x1004), payload);
  assert.equal(decoded[0], 0xff);

  assert.throws(() => decodeSfl(Buffer.from("; empty\n")), /no VS record/);
});

test("readZipEntries reads stored and deflated entries", () => {
  const a = Buffer.from("hello stored", "utf8");
  const b = Buffer.from("hello deflated ".repeat(20), "utf8");
  const zip = makeSyntheticZip([
    ["dir/a.txt", a, false],
    ["b.txt", b, true],
  ]);
  const entries = readZipEntries(zip);
  assert.equal(entries.length, 2);
  assert.equal(entries[0].name, "dir/a.txt");
  assert.deepEqual(entries[0].data, new Uint8Array(a));
  assert.equal(entries[1].name, "b.txt");
  assert.deepEqual(entries[1].data, new Uint8Array(b));
});

test("data/891flash.toml pin loads cleanly and verifyFlashPinDir fails closed", () => {
  assert.match(FLASH_REVISION, /^[0-9a-f]{40}$/);
  assert.ok(Object.keys(UPSTREAM_PATCHES).length > 0);
  assert.ok(UPSTREAM_RECOMMENDED.length > 0);

  withTempDir(dir => {
    const body = Buffer.from(JSON.stringify({ version: "1.0" }), "utf8");
    const sha = createHash("sha256").update(body).digest("hex");
    const pinFile = join(dir, "891flash.toml");
    writeFileSync(
      pinFile,
      `repo = "rwjblue/891flash"
revision = "${"a".repeat(40)}"
recommended = ["demo"]

[patches.demo]
file = "ft891_demo.patch.json"
version = "1.0"
sha256 = "${sha}"
`,
      "utf8",
    );
    const pin = loadFlashPin(pinFile);
    const patchDir = join(dir, "patches");
    mkdirSync(patchDir);
    const p = join(patchDir, "ft891_demo.patch.json");
    writeFileSync(p, body);
    assert.deepEqual(verifyFlashPinDir(dir, pin), ["ft891_demo.patch.json"]);
    assert.deepEqual(new Uint8Array(readUpstreamPatch(p, pin)), new Uint8Array(body));

    // Mutate content -> SHA-256 mismatch
    writeFileSync(p, Buffer.from(JSON.stringify({ version: "1.0", extra: 1 }), "utf8"));
    assert.throws(() => verifyFlashPinDir(dir, pin), /SHA-256 mismatch/);
  });
});

test("EmbeddedMainTestCase.fillSlots only fills exact build-version templates", () => {
  const image = new Uint8Array(0x43100).fill(0xff);
  assert.throws(() => EmbeddedMainTestCase.fillSlots(image), /slot at 0x43000/);

  image.set(Buffer.from("000-000000", "ascii"), 0x43000);
  image.set(Buffer.from("MAIN:000-000000+0000", "ascii"), 0x4300c);
  const vsTmpl = new Uint8Array(128);
  vsTmpl.set(Buffer.from("VS000-000000,0000,stock;", "ascii"), 0);
  image.set(vsTmpl, 0x43020);

  const out = EmbeddedMainTestCase.fillSlots(image);
  assert.equal(out.length, image.length);
  assert.equal(out[0x4300a], 0xff);
  assert.equal(out[0x4309f], 0);
  assert.ok(EmbeddedMainTestCase.patches.includes("build-version"));

  const custom = fillBuildVersionSlots(image, {
    menuCode: Buffer.from("001GG00000", "ascii"),
    verCode: Buffer.from("MAIN:001GG00000     ", "ascii"),
    vsReply: "VS2026-12-18,dist001,001GG00000;",
  });
  assert.equal(Buffer.from(custom.subarray(0x43000, 0x4300a)).toString("ascii"), "001GG00000");
});

test("loadLatestDistribution and resolveDistributionPreset resolve local + upstream stacks", () => {
  withTempDir(studyDir => {
    const distDir = join(studyDir, "data", "firmware-distributions");
    mkdirSync(distDir, { recursive: true });
    const volt = UPSTREAM_PATCHES.voltmeter;
    const distDoc = {
      revision: 12,
      firmware: {
        automaticMain: ["build-version"],
        catalog: [
          { id: "voltmeter", bitIndex: 0, requires: [] },
          { id: "key-bus", bitIndex: 7, requires: [] },
          { id: "eco-dim", bitIndex: 20, requires: ["key-bus", "lifecycle-bus"] },
        ],
        presets: {
          recommended: ["voltmeter", "eco-dim"],
        },
        patches: {
          voltmeter: { requires: [] },
          "key-bus": { requires: [] },
          "lifecycle-bus": { requires: [] },
          "eco-dim": { requires: ["key-bus", "lifecycle-bus"] },
          "build-version": { requires: [] },
        },
      },
      provenance: {
        voltmeter: { url: `https://example.invalid/${volt.file}` },
        "key-bus": { url: "./patches/key-bus.patch.json" },
        "lifecycle-bus": { url: "./patches/lifecycle-bus.patch.json" },
        "eco-dim": { url: "./patches/eco-dim.patch.json" },
        "build-version": { url: "./patches/build-version.patch.json" },
      },
    };
    writeFileSync(join(distDir, "12.json"), JSON.stringify(distDoc), "utf8");
    const loaded = loadLatestDistribution(studyDir);
    assert.equal(loaded.revision, 12);

    const spec = resolveDistributionPreset(loaded, "recommended", {
      includeAutomaticMain: true,
      extraPatches: ["idle-sleep"],
    });
    assert.equal(spec.revision, 12);
    assert.deepEqual(spec.localPatches, [
      "lifecycle-bus",
      "key-bus",
      "eco-dim",
      "build-version",
      "idle-sleep",
    ]);
    assert.deepEqual(spec.upstreamPatches, [volt.file.replace(/\.patch\.json$/, "")]);
    assert.ok(spec.vsReply.startsWith("VS2026-12-18,dist012,012GG00000,"));
  });
});

test("display payload decoders, LCD helpers, and key lookup work offline", () => {
  const payload = new Uint8Array(184);
  payload[OP_OFF_SOFTKEY_0] = 0x80 | 3; // inverted, len 3
  payload.set(Buffer.from("PG2", "ascii"), OP_OFF_SOFTKEY_0 + 1);
  payload[OP_OFF_SUB_FREQ_FLAGS] = 0x01;
  payload.set(Buffer.from("MLT:HF SSB PWR ", "ascii"), OP_OFF_SUB_TEXT_LINE);
  payload[OP_OFF_OVERLAY_FLAGS] = 0x01;
  payload.set(Buffer.from("HI SWR", "ascii"), OP_OFF_TOAST_CENTER);
  payload[OP_OFF_DUAL_TX_MODE] = 0x82;
  payload[OP_OFF_DUAL_TX_BAR] = 64;

  const sk = decodeSoftkeys(payload);
  assert.equal(sk[0].label, "PG2");
  assert.equal(sk[0].inverted, true);
  assert.equal(decodeSubLine(payload), "MLT:HF SSB PWR");
  assert.equal(decodeToastText(payload), "HI SWR");

  const fbA = new Uint8Array(LCD_FB_SIZE);
  const fbB = new Uint8Array(LCD_FB_SIZE);
  fbB[0] = 0x01; // pixel (0, 0)
  assert.equal(lcdPixel(fbB, 0, 0), true);
  assert.equal(lcdRegionPopcount(fbB, 0, 0, 4, 4), 1);
  assert.equal(lcdRegionDiffCount(fbA, fbB), 1);
  assert.equal(lcdRegionDiffCount(fbA, fbB, { region: [10, 10, 10, 10] }), 0);
  assert.equal(renderLcdBraille(fbB).length, 12);
  assert.equal(renderLcdHalfblocks(fbB).length, 24);

  assert.equal(resolveKey("F"), Key.F);
  assert.equal(resolveKey("band/mode"), Key.BAND);
  assert.equal(resolveKey(Key.MULTI), Key.MULTI);
  assert.throws(() => resolveKey("nonexistent"), /unknown FT-891 key/);

  const [idToIdx, idxToId] = loadMenuIdTables();
  assert.ok(idToIdx.size > 100);
  assert.equal(idxToId.get(idToIdx.get("02-01")!), "02-01");
});

test("applyRegionChecked and patchRegions enforce bounds, collisions, and stock SHA-256", () => {
  const buf = new Uint8Array(16).fill(0xff);
  const written = new Uint8Array(16);
  applyRegionChecked(
    buf,
    written,
    { address: 4, data: new Uint8Array([1, 2]), erased: true, expect: null },
    { board: "main", owner: "a" },
  );
  assert.deepEqual(buf.subarray(4, 6), new Uint8Array([1, 2]));
  assert.throws(
    () =>
      applyRegionChecked(
        buf,
        written,
        { address: 5, data: new Uint8Array([3]), erased: false, expect: null },
        { board: "main", owner: "b" },
      ),
    /byte collision/,
  );

  const stock = new Uint8Array([0x10, 0x20, 0x30, 0x40]);
  const stockSha = createHash("sha256").update(stock).digest("hex");
  const regs = patchRegions(
    {
      targets: {
        main: {
          base_size: 4,
          base_sha256: stockSha,
          regions: [{ offset: "0x01", hex: "aa", expect: "20" }],
        },
      },
    },
    { main: stock },
    "demo",
  );
  assert.equal(regs.main.length, 1);
  assert.equal(regs.main[0].address, 1);
  assert.deepEqual(regs.main[0].data, new Uint8Array([0xaa]));
});

test("parseJobs, parseShard, selectShard, and parseCliArgs validate inputs", () => {
  assert.equal(parseJobs("4"), 4);
  assert.ok(parseJobs("auto") >= 1);
  assert.throws(() => parseJobs("0"), />= 1/);
  assert.throws(() => parseJobs("abc"), /positive integer/);

  assert.deepEqual(parseShard(null), [1, 1]);
  assert.deepEqual(parseShard("2/4"), [2, 4]);
  assert.throws(() => parseShard("5/4"), /1 <= K <= N/);
  assert.throws(() => parseShard("bad"), /K\/N/);

  const items: WorkItem[] = [
    { modPath: "a", rel: "a", className: "A", methodNames: ["t1"], weight: 6, label: "a::A" },
    { modPath: "b", rel: "b", className: "B", methodNames: ["t1"], weight: 5, label: "b::B" },
    { modPath: "c", rel: "c", className: "C", methodNames: ["t1"], weight: 4, label: "c::C" },
    { modPath: "d", rel: "d", className: "D", methodNames: ["t1"], weight: 3, label: "d::D" },
  ];
  const s1 = selectShard(items, 1, 2);
  const s2 = selectShard(items, 2, 2);
  assert.equal(s1.reduce((a, x) => a + x.weight, 0), 9);
  assert.equal(s2.reduce((a, x) => a + x.weight, 0), 9);

  const parsed = parseCliArgs([
    "--stock-zip",
    "/tmp/stock.zip",
    "--shard",
    "1/4",
    "-j",
    "2",
    "--assert-contracts",
    "--suite",
    "eco-dim",
    "--",
    "idle-sleep",
  ]);
  assert.equal(parsed.zip, "/tmp/stock.zip");
  assert.equal(parsed.shard, "1/4");
  assert.equal(parsed.jobs, "2");
  assert.equal(parsed.assertContracts, true);
  assert.deepEqual(parsed.filters, ["eco-dim", "idle-sleep"]);
});

test("discoverAcceptanceModules finds pilot TS suites and buildWorkItems loads them", async () => {
  const tsMods = discoverAcceptanceModules();
  assert.ok(tsMods.some(p => p.endsWith("patches/eco-dim/test-acceptance.ts")));
  assert.ok(tsMods.some(p => p.endsWith("patches/idle-sleep/test-acceptance.ts")));

  const pyMods = discoverPythonAcceptanceModules();
  assert.ok(pyMods.length > 0);
  assert.ok(!pyMods.some(p => p.endsWith("patches/eco-dim/test_acceptance.py")));
  assert.ok(!pyMods.some(p => p.endsWith("patches/idle-sleep/test_acceptance.py")));

  const items = await buildWorkItems(discoverAcceptanceModules(["eco-dim"]));
  assert.ok(items.length >= 3);
  assert.ok(items.some(i => i.className === "EcoDimAcceptanceTests"));
  assert.ok(items.some(i => i.className === "EcoDimMainOnlyMixedFlashTests"));
  assert.ok(items.some(i => i.className === "EcoDimPanelOnlyMixedFlashTests"));
});

test("RadioTestCase, defineSuite, pokeMainRam, and AcceptanceSession run offline with FakeRadioSim", async () => {
  const session = new AcceptanceSession({
    stockMain: new Uint8Array(64).fill(0xff),
    stockPanel: new Uint8Array(64).fill(0xff),
    radiosimMod: FakeRadioSimMod,
  });
  setActiveSession(session);
  try {
    const SuiteCls = defineSuite("SyntheticSuite", {
      tests: {
        test_controls_and_poke(t) {
          t.assertOnOperatingScreen();
          t.assertWdtHealthy();
          t.assertCat("ID;", "OK:ID;");

          // Poke MAIN RAM and verify readback.
          pokeMainRam(t.sim, 0xff2500, new Uint8Array([0x5a, 0xa5]));
          t.assertRam(0xff2500, new Uint8Array([0x5a, 0xa5]));

          // Menu and popup flag helpers.
          t.pokeMainRam(MAIN_RADIO_MODE_FLAGS, new Uint8Array([0x0c]));
          t.pokeMainRam(MAIN_MENU_SELECTED_INDEX, new Uint8Array([0x00]));
          t.assertInMenu("01-01", { editing: true });

          t.pokeMainRam(MAIN_PANEL_POPUP_FLAGS, new Uint8Array([0x80]));
          t.assertInFlist();

          // Softkey / toast timer helpers.
          t.pokeMainRam(MAIN_SOFTKEY_FOCUS_TIMER, new Uint8Array([0x01, 0x02]));
          assert.equal(t.toastTimer(), 0x0102);

          t.pokeMainRam(MAIN_OP_PAYLOAD_BASE + OP_OFF_SOFTKEY_0, new Uint8Array([0x82, 0x41, 0x42]));
          t.assertSoftkey(0, "AB", { inverted: true });

          // Panel RAM helper.
          t.pokeMainRam(MAIN_OP_PAYLOAD_BASE + OP_OFF_DUAL_TX_MODE, new Uint8Array([0x82, 50]));
          (t.sim as FakeRadioSim).panelRam[PANEL_OP_PAYLOAD_BASE - 0xff0000 + OP_OFF_DUAL_TX_MODE] =
            0x82;
          (t.sim as FakeRadioSim).panelRam[PANEL_OP_PAYLOAD_BASE - 0xff0000 + OP_OFF_DUAL_TX_BAR] =
            50;
          t.assertDualTxMeter("SWR", { minBar: 40, maxBar: 60 });
        },
      },
    });

    // Execute via class lifecycle directly.
    SuiteCls.setUpClass();
    const inst = new SuiteCls();
    inst._setTestId("synthetic.SyntheticSuite.test_controls_and_poke");
    inst.setUp();
    try {
      await (inst as unknown as Record<string, () => void>).test_controls_and_poke();
    } finally {
      inst.tearDown();
    }
    SuiteCls.tearDownClass();

    // Also verify runWorkItemInProcess returns clean result on an empty/missing class.
    const emptyRes = await runWorkItemInProcess(
      {
        modPath: discoverAcceptanceModules(["eco-dim"])[0],
        rel: "patches/eco-dim/test-acceptance.ts",
        className: "NonExistentClass",
        methodNames: [],
        weight: 1,
        label: "missing",
      },
      1,
    );
    assert.equal(emptyRes.ok, true);
    assert.equal(emptyRes.testsRun, 0);
  } finally {
    setActiveSession(null);
    session.close();
  }
});

test("RadioTestCase subclass inherits base helpers cleanly", () => {
  class SubTest extends RadioTestCase {
    test_dummy(): void {
      assert.ok(this instanceof RadioTestCase);
    }
  }
  const inst = new SubTest();
  inst.test_dummy();
});
