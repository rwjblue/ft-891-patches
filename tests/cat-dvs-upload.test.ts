/** Offline unit tests for patches/cat-dvs-upload (codec, WAV, DS01 protocol, static audit, Python parity). */

import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, test } from "node:test";
import { pathToFileURL } from "node:url";
import {
  DVS_MAX_SAMPLES,
  Ds01Client,
  applyStockDvsSentinel,
  decodeImaAdpcm,
  encodeImaAdpcm,
  formatDs01WriteCmd,
  loadWav12kMono,
  main as cliMain,
  parseCliArgs,
  parseDs01Info,
  resampleBandlimited,
  writeWav12kMono,
  type CatTransport,
} from "../patches/cat-dvs-upload/dvs-upload.ts";
import { auditDspTarget, linkDspTarget } from "../tools/c674x/index.ts";
import { ROOT, readSpec, toDspTargetSpec } from "../tools/patchbuild.ts";

/** Write an uncompressed PCM WAV file with arbitrary channel count, sample width, and sample rate. */
function writeCustomPcmWav(
  filePath: string,
  options: {
    readonly channels: number;
    readonly sampleWidth: number;
    readonly sampleRate: number;
    readonly data: Uint8Array;
  },
): void {
  const { channels, sampleWidth, sampleRate, data } = options;
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + data.length, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(channels, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(sampleRate * channels * sampleWidth, 28);
  header.writeUInt16LE(channels * sampleWidth, 32);
  header.writeUInt16LE(sampleWidth * 8, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(data.length, 40);
  writeFileSync(filePath, Buffer.concat([header, data]));
}

/** In-memory DS01 radio simulator for exercising Ds01Client protocol flows. */
class MockRadioTransport implements CatTransport {
  dspReady: boolean;
  txActive: boolean;
  busyOnSeqs: Set<number>;
  busySeen = new Set<number>();
  uploadMode = 0;
  dvsStage = 0;
  expectedSeq = 0;
  activeCh = 0;
  adpcmChunks: Uint8Array[] = [];
  channels = new Map<number, Buffer>();
  readBuf = Buffer.alloc(0);
  readPollsRemaining = 0;
  commands: string[] = [];

  constructor(options?: {
    readonly dspReady?: boolean;
    readonly txActive?: boolean;
    readonly busyOnSeqs?: Iterable<number>;
  }) {
    this.dspReady = options?.dspReady ?? true;
    this.txActive = options?.txActive ?? false;
    this.busyOnSeqs = new Set(options?.busyOnSeqs ?? []);
    for (let ch = 1; ch <= 5; ch++) {
      this.channels.set(ch, Buffer.alloc(4096, 0xff));
    }
  }

  sleep(_seconds: number): void {
    // Immediate in unit tests
  }

  exchange(cmd: string): string {
    this.commands.push(cmd);
    if (!(cmd.startsWith("DS01") && cmd.endsWith(";"))) {
      return "?;";
    }
    const op = cmd[4];
    if (op === "I") {
      const stat = this.dspReady
        ? 0x8000 | ((this.uploadMode & 3) << 13) | ((this.dvsStage & 7) << 10)
        : 0x0000;
      const rdy = this.dspReady ? "1" : "0";
      const tx = this.txActive ? "1" : "0";
      const rb = this.readBuf.length > 0 && this.readPollsRemaining === 0 ? "8" : "0";
      return `DS01I${rdy}${stat.toString(16).toUpperCase().padStart(4, "0")}5F${tx}${rb};`;
    }

    if (op === "E") {
      if (!this.dspReady || this.txActive) return "?;";
      const ch = Number.parseInt(cmd[5], 10);
      this.channels.set(ch, Buffer.alloc(4096, 0xff));
      return `DS01E${ch};`;
    }

    if (op === "S") {
      if (!this.dspReady || this.txActive) return "?;";
      const ch = Number.parseInt(cmd[5], 10);
      const mode = cmd[6];
      this.activeCh = ch;
      this.uploadMode = mode === "P" ? 1 : 2;
      this.dvsStage = 0;
      this.expectedSeq = 0;
      this.adpcmChunks = [];
      return `DS01S${ch}${mode};`;
    }

    if (op === "W") {
      if (this.uploadMode === 0 || this.txActive) return "?;";
      const seq = Number.parseInt(cmd.slice(5, 7), 16);
      const payloadHex = cmd.slice(7, -3);
      const csum = Number.parseInt(cmd.slice(-3, -1), 16);
      const raw = Buffer.from(payloadHex, "hex");
      let calc = seq;
      for (const b of raw) calc ^= b;
      const seqHex = seq.toString(16).toUpperCase().padStart(2, "0");
      if (calc !== csum) return `DS01W${seqHex}E;`;
      if (seq === ((this.expectedSeq - 1) & 0xff)) return `DS01W${seqHex}O5F;`;
      if (seq !== this.expectedSeq) return `DS01W${seqHex}Q;`;
      if (this.busyOnSeqs.has(seq) && !this.busySeen.has(seq)) {
        this.busySeen.add(seq);
        return `DS01W${seqHex}B04;`;
      }
      this.adpcmChunks.push(Uint8Array.from(raw));
      this.expectedSeq = (this.expectedSeq + 1) & 0xff;
      return `DS01W${seqHex}O5F;`;
    }

    if (op === "F") {
      if (this.uploadMode === 0) return "?;";
      const combined = Uint8Array.from(Buffer.concat(this.adpcmChunks));
      let decoded = applyStockDvsSentinel(decodeImaAdpcm(combined));
      if (this.uploadMode === 1) {
        // Distinct transform for Processed mode in mock transport (match Python floor div // 2)
        decoded = decoded.map(s => Math.max(-32768, Math.min(32767, Math.floor(s / 2))));
        decoded = applyStockDvsSentinel(decoded);
      }
      const packed = Buffer.allocUnsafe(decoded.length * 2);
      for (let i = 0; i < decoded.length; i++) {
        packed.writeInt16LE(decoded[i], i * 2);
      }
      const buf = Buffer.alloc(Math.max(4096, packed.length + 32), 0xff);
      packed.copy(buf, 0);
      this.channels.set(this.activeCh, buf);
      this.uploadMode = 0;
      this.dvsStage = 0;
      return "DS01F0;";
    }

    if (op === "A") {
      this.uploadMode = 0;
      this.dvsStage = 0;
      this.readBuf = Buffer.alloc(0);
      return "DS01A0;";
    }

    if (op === "R") {
      if (!this.dspReady) return "?;";
      const ch = Number.parseInt(cmd[5], 10);
      const off = Number.parseInt(cmd.slice(6, 12), 16);
      const mem = this.channels.get(ch)!;
      const slice = mem.subarray(off, off + 16);
      const chunk = Buffer.alloc(16, 0xff);
      slice.copy(chunk, 0);
      this.readBuf = chunk;
      this.readPollsRemaining = 1; // exercise DS01GB; retry once
      return cmd;
    }

    if (op === "G") {
      if (this.readPollsRemaining > 0) {
        this.readPollsRemaining -= 1;
        return "DS01GB;";
      }
      return `DS01G${this.readBuf.toString("hex").toUpperCase()};`;
    }

    return "?;";
  }
}

describe("IMA-ADPCM and WAV helpers", () => {
  test("adpcm roundtrip sine SNR and alignment", () => {
    const samples: number[] = [];
    for (let i = 0; i < 483; i++) {
      samples.push(Math.round(14000 * Math.sin((2.0 * Math.PI * 800.0 * i) / 12000.0)));
    }
    const adpcm = encodeImaAdpcm(samples);
    // Padded to multiple of 4 samples -> 484 nibbles = 242 bytes (121 16-bit words)
    assert.equal(adpcm.length, 242);
    const decoded = decodeImaAdpcm(adpcm);
    assert.equal(decoded.length, 484);

    // Verify steady-state fidelity after initial step-index ramp-up
    let sigPow = 0;
    let errPow = 0;
    for (let i = 24; i < samples.length; i++) {
      sigPow += samples[i] * samples[i];
      const diff = samples[i] - decoded[i];
      errPow += diff * diff;
    }
    const snrDb = 10.0 * Math.log10(sigPow / Math.max(1, errPow));
    assert.ok(snrDb > 20.0, `expected SNR > 20 dB, got ${snrDb.toFixed(2)} dB`);
  });

  test("stock DVS sentinel replaces minus one", () => {
    assert.deepEqual(
      applyStockDvsSentinel([-32768, -2, -1, 0, 1, 32767]),
      [-32768, -2, -2, 0, 1, 32767],
    );
  });

  test("WAV load, resample stereo, and roundtrip", () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-wav-"));
    try {
      const src = join(td, "in_48k_stereo.wav");
      const frames = Buffer.allocUnsafe(4800 * 4);
      for (let i = 0; i < 4800; i++) {
        // 100 ms @ 48 kHz -> 1200 samples @ 12 kHz
        const v = Math.round(10000 * Math.sin((2.0 * Math.PI * 600.0 * i) / 48000.0));
        frames.writeInt16LE(v, i * 4);
        frames.writeInt16LE(v, i * 4 + 2);
      }
      writeCustomPcmWav(src, { channels: 2, sampleWidth: 2, sampleRate: 48000, data: frames });

      const loaded = loadWav12kMono(src, { targetPeakDb: -3.0 });
      assert.equal(loaded.length, 1200);
      let peak = 0;
      for (const s of loaded) {
        if (Math.abs(s) > peak) peak = Math.abs(s);
      }
      assert.ok(peak > 9000, `expected peak > 9000, got ${peak}`);

      const dst = join(td, "out_12k.wav");
      writeWav12kMono(dst, loaded);
      const reloaded = loadWav12kMono(dst, { targetPeakDb: null });
      assert.deepEqual(reloaded, loaded);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });

  test("WAV rejects clips longer than 20 seconds", () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-long-"));
    try {
      const src = join(td, "too_long.wav");
      const data = Buffer.alloc((DVS_MAX_SAMPLES + 16) * 2);
      writeCustomPcmWav(src, { channels: 1, sampleWidth: 2, sampleRate: 12000, data });
      assert.throws(() => loadWav12kMono(src), /exceeding stock 20\.0s/);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });

  test("bandlimited resampling rejects above-Nyquist aliases", () => {
    // 48 kHz -> 12 kHz: 9 kHz tone would alias to 3 kHz without low-pass filtering
    const n = 4800; // 100 ms @ 48 kHz
    const tone9k = Array.from({ length: n }, (_, i) =>
      Math.sin((2.0 * Math.PI * 9000.0 * i) / 48000.0),
    );
    const down9k = resampleBandlimited(tone9k, 48000, 12000);
    const steady9k = down9k.slice(32, -32);
    const rms9k = Math.sqrt(steady9k.reduce((acc, x) => acc + x * x, 0) / steady9k.length);
    assert.ok(rms9k < 0.002, `expected 9 kHz alias RMS < 0.002, got ${rms9k}`);

    // In-band 1 kHz tone must pass with near-unity gain
    const tone1k = Array.from({ length: n }, (_, i) =>
      Math.sin((2.0 * Math.PI * 1000.0 * i) / 48000.0),
    );
    const down1k = resampleBandlimited(tone1k, 48000, 12000);
    const steady1k = down1k.slice(32, -32);
    const rms1k = Math.sqrt(steady1k.reduce((acc, x) => acc + x * x, 0) / steady1k.length);
    assert.ok(rms1k > 0.68, `expected 1 kHz passband RMS > 0.68, got ${rms1k}`);

    // Non-integer 44.1 kHz -> 12 kHz also rejects 9 kHz alias
    const n44 = 4410;
    const tone9k44 = Array.from({ length: n44 }, (_, i) =>
      Math.sin((2.0 * Math.PI * 9000.0 * i) / 44100.0),
    );
    const down9k44 = resampleBandlimited(tone9k44, 44100, 12000);
    const steady9k44 = down9k44.slice(32, -32);
    const rms9k44 = Math.sqrt(steady9k44.reduce((acc, x) => acc + x * x, 0) / steady9k44.length);
    assert.ok(rms9k44 < 0.002, `expected 44.1 kHz 9 kHz alias RMS < 0.002, got ${rms9k44}`);
  });

  test("documented CLI commands parse and invalid flags reject cleanly", () => {
    const cases: readonly (readonly [readonly string[], string])[] = [
      [["--port", "/dev/cu.SLAB_USBtoUART", "probe"], "probe"],
      [
        ["--port", "/dev/cu.SLAB_USBtoUART", "download", "--channel", "1", "backup_ch1.wav"],
        "download",
      ],
      [
        ["--port", "/dev/cu.SLAB_USBtoUART", "upload", "--channel", "1", "cq_pota.wav", "--verify"],
        "upload",
      ],
      [
        [
          "--port",
          "/dev/cu.SLAB_USBtoUART",
          "upload",
          "--channel",
          "1",
          "cq_pota.wav",
          "--mode",
          "raw",
          "--verify",
        ],
        "upload",
      ],
      [["--port", "/dev/cu.SLAB_USBtoUART", "erase", "--channel", "1"], "erase"],
    ];
    for (const [argv, expectedCmd] of cases) {
      const parsed = parseCliArgs(argv);
      assert.equal(parsed.help, false);
      if (!parsed.help) {
        assert.equal(parsed.cmd, expectedCmd);
      }
    }

    assert.throws(() => parseCliArgs(["probe"]), /--port is required/);
    assert.throws(
      () => parseCliArgs(["--port", "/dev/cu.test", "erase", "--channel", "6"]),
      /--channel must be 1\.\.5/,
    );
    assert.throws(
      () =>
        parseCliArgs([
          "--port",
          "/dev/cu.test",
          "upload",
          "--channel",
          "1",
          "clip.wav",
          "--mode",
          "bogus",
        ]),
      /--mode must be 'processed' or 'raw'/,
    );
  });

  test("TypeScript codec, resampler, WAV loader, and framing match Python dvs_upload.py bit-for-bit", () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-parity-"));
    try {
      const wavPath = join(td, "parity_48k_stereo.wav");
      const frames = Buffer.allocUnsafe(2400 * 4);
      for (let i = 0; i < 2400; i++) {
        const l = Math.round(18000 * Math.sin((2.0 * Math.PI * 550.0 * i) / 48000.0));
        const r = Math.round(12000 * Math.cos((2.0 * Math.PI * 1100.0 * i) / 48000.0));
        frames.writeInt16LE(l, i * 4);
        frames.writeInt16LE(r, i * 4 + 2);
      }
      writeCustomPcmWav(wavPath, { channels: 2, sampleWidth: 2, sampleRate: 48000, data: frames });

      const sampleVec = [
        -32768, -12345, -2, -1, 0, 1, 2, 12345, 32767, 16000, -16000, 4200, -4200, 500, -500, 17,
        -17,
      ]; // non-multiple of 4 length (17)
      const resampleIn = Array.from({ length: 220 }, (_, i) =>
        Math.sin((2.0 * Math.PI * 750.0 * i) / 44100.0),
      );
      const chunkBytes = Uint8Array.from([0x12, 0x34, 0xab, 0xcd, 0x00, 0xff]);

      const pyScript = `
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("dvs_py", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)
payload = json.loads(sys.stdin.read())
adpcm = mod.encode_ima_adpcm(payload["samples"])
dec = mod.decode_ima_adpcm(adpcm)
sent = mod.apply_stock_dvs_sentinel(payload["samples"])
rs = mod.resample_bandlimited(payload["resample_in"], 44100, 12000)
wav_samples = mod.load_wav_12k_mono(Path(payload["wav_path"]), target_peak_db=-3.0)
cmd = mod.format_ds01_write_cmd(0x5A, bytes(payload["chunk"]))
print(json.dumps({
    "adpcm": list(adpcm),
    "decoded": dec,
    "sentinel": sent,
    "resampled": rs,
    "wav_samples": wav_samples,
    "cmd": cmd,
}))
`;
      const pyPath = join(ROOT, "patches", "cat-dvs-upload", "dvs_upload.py");
      const rawOut = execFileSync("python3", ["-c", pyScript, pyPath], {
        input: JSON.stringify({
          samples: sampleVec,
          resample_in: resampleIn,
          wav_path: wavPath,
          chunk: Array.from(chunkBytes),
        }),
        encoding: "utf8",
      });
      const py = JSON.parse(rawOut) as {
        adpcm: number[];
        decoded: number[];
        sentinel: number[];
        resampled: number[];
        wav_samples: number[];
        cmd: string;
      };

      const tsAdpcm = encodeImaAdpcm(sampleVec);
      assert.deepEqual(Array.from(tsAdpcm), py.adpcm);
      assert.deepEqual(decodeImaAdpcm(tsAdpcm), py.decoded);
      assert.deepEqual(applyStockDvsSentinel(sampleVec), py.sentinel);
      assert.equal(formatDs01WriteCmd(0x5a, chunkBytes), py.cmd);

      const tsResampled = resampleBandlimited(resampleIn, 44100, 12000);
      assert.equal(tsResampled.length, py.resampled.length);
      for (let i = 0; i < tsResampled.length; i++) {
        assert.ok(
          Math.abs(tsResampled[i] - py.resampled[i]) < 1e-12,
          `resample parity mismatch at ${i}: ts=${tsResampled[i]} py=${py.resampled[i]}`,
        );
      }

      const tsWav = loadWav12kMono(wavPath, { targetPeakDb: -3.0 });
      assert.deepEqual(tsWav, py.wav_samples);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });

  test("WAVE_FORMAT_EXTENSIBLE PCM WAV matches Python loader and rejects non-PCM subtypes", () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-ext-wav-"));
    try {
      const writeExtensibleWav = (filePath: string, subFormat: Uint8Array, samples: readonly number[]) => {
        const data = Buffer.allocUnsafe(samples.length * 2);
        for (let i = 0; i < samples.length; i++) {
          data.writeInt16LE(samples[i], i * 2);
        }
        const fmt = Buffer.alloc(40);
        fmt.writeUInt16LE(0xfffe, 0); // WAVE_FORMAT_EXTENSIBLE
        fmt.writeUInt16LE(1, 2); // mono
        fmt.writeUInt32LE(12000, 4); // sample rate
        fmt.writeUInt32LE(24000, 8); // byte rate
        fmt.writeUInt16LE(2, 12); // block align
        fmt.writeUInt16LE(16, 14); // bits per sample
        fmt.writeUInt16LE(22, 16); // cbSize
        fmt.writeUInt16LE(16, 18); // wValidBitsPerSample
        fmt.writeUInt32LE(4, 20); // dwChannelMask (mono front center)
        Buffer.from(subFormat).copy(fmt, 24);

        const riff = Buffer.alloc(12 + 8 + fmt.length + 8 + data.length);
        riff.write("RIFF", 0, "ascii");
        riff.writeUInt32LE(riff.length - 8, 4);
        riff.write("WAVE", 8, "ascii");
        riff.write("fmt ", 12, "ascii");
        riff.writeUInt32LE(fmt.length, 16);
        fmt.copy(riff, 20);
        const dataOff = 20 + fmt.length;
        riff.write("data", dataOff, "ascii");
        riff.writeUInt32LE(data.length, dataOff + 4);
        data.copy(riff, dataOff + 8);
        writeFileSync(filePath, riff);
      };

      const pcmGuid = Uint8Array.from([
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b,
        0x71,
      ]);
      const floatGuid = Uint8Array.from([
        0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b,
        0x71,
      ]);
      const expectedSamples = [0, 4096, -4096, 12000];
      const pcmPath = join(td, "ext_pcm.wav");
      const badPath = join(td, "ext_float.wav");
      writeExtensibleWav(pcmPath, pcmGuid, expectedSamples);
      writeExtensibleWav(badPath, floatGuid, expectedSamples);

      const tsLoaded = loadWav12kMono(pcmPath, { targetPeakDb: null });
      const pyPath = join(ROOT, "patches", "cat-dvs-upload", "dvs_upload.py");
      const pyOut = execFileSync(
        "python3",
        [
          "-c",
          `import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("dvs_py", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)
print(json.dumps(mod.load_wav_12k_mono(Path(sys.argv[2]), target_peak_db=None)))`,
          pyPath,
          pcmPath,
        ],
        { encoding: "utf8" },
      );
      const pyLoaded = JSON.parse(pyOut) as number[];
      assert.deepEqual(tsLoaded, pyLoaded);
      assert.deepEqual(tsLoaded, expectedSamples);

      assert.throws(() => loadWav12kMono(badPath), /unsupported WAVE_FORMAT_EXTENSIBLE subformat/);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });
});

describe("DS01 protocol client", () => {
  test("parseDs01Info and formatDs01WriteCmd framing", () => {
    const st = parseDs01Info("DS01I1A4125F08;");
    assert.equal(st.ready, true);
    assert.equal(st.dspStat, 0xa412);
    assert.equal(st.uploadMode, 1);
    assert.equal(st.dvsStage, 1);
    assert.equal(st.ringCount, 0x12);
    assert.equal(st.qfree, 0x5f);
    assert.equal(st.txActive, false);
    assert.equal(st.rbCount, 8);

    const cmd = formatDs01WriteCmd(0x05, Uint8Array.from([0x12, 0x34, 0xab, 0xcd]));
    const expectedCsum = 0x05 ^ 0x12 ^ 0x34 ^ 0xab ^ 0xcd;
    assert.equal(cmd, `DS01W051234ABCD${expectedCsum.toString(16).toUpperCase().padStart(2, "0")};`);
    assert.ok(cmd.length - 3 <= 51); // fits inside stock 51-byte CAT cap

    assert.throws(() => parseDs01Info("DS01I1ZZZZ5F08;"), /unexpected DS01I reply/);
    assert.throws(() => formatDs01WriteCmd(0, new Uint8Array(0)), /2\.\.20 even bytes/);
    assert.throws(() => formatDs01WriteCmd(0, new Uint8Array(3)), /2\.\.20 even bytes/);
  });

  test("raw upload with busy retry and readback verify", async () => {
    const tr = new MockRadioTransport({ busyOnSeqs: [0, 2] });
    const client = new Ds01Client(tr);
    const samples = Array.from({ length: 160 }, (_, i) =>
      Math.round(9000 * Math.sin((2.0 * Math.PI * 700.0 * i) / 12000.0)),
    );
    const adpcm = await client.uploadSamples(3, samples, { mode: "raw", pollDelay: 0.0 });
    assert.deepEqual(tr.busySeen, new Set([0, 2]));

    const expected = applyStockDvsSentinel(decodeImaAdpcm(adpcm));
    const { samples: got, rawBytes } = await client.downloadSamples(3, { pollDelay: 0.0 });
    assert.deepEqual(got, expected);
    assert.equal(rawBytes.length, expected.length * 2);
  });

  test("processed upload distinct from raw", async () => {
    const tr = new MockRadioTransport();
    const client = new Ds01Client(tr);
    const samples = Array.from({ length: 80 }, (_, i) =>
      Math.round(10000 * Math.sin((2.0 * Math.PI * 700.0 * i) / 12000.0)),
    );
    const adpcm = await client.uploadSamples(1, samples, { mode: "processed", pollDelay: 0.0 });
    const rawExpected = applyStockDvsSentinel(decodeImaAdpcm(adpcm));
    const { samples: got } = await client.downloadSamples(1, { pollDelay: 0.0 });
    assert.equal(got.length, rawExpected.length);
    assert.notDeepEqual(got, rawExpected);
  });

  test("probe fails cleanly when DSP cave missing", async () => {
    const tr = new MockRadioTransport({ dspReady: false });
    const client = new Ds01Client(tr);
    await assert.rejects(
      () => client.probe({ attempts: 2, pollDelay: 0.0 }),
      /DSP cave signature not observed/,
    );
  });

  test("start refused during TX", async () => {
    const tr = new MockRadioTransport({ txActive: true });
    const client = new Ds01Client(tr);
    await assert.rejects(
      () => client.uploadSamples(1, [0, 100, -100, 0], { mode: "raw", pollDelay: 0.0 }),
      /rejected/,
    );
  });

  test("aborted signal skips probe and erase without modifying destination channel", async () => {
    const tr = new MockRadioTransport();
    const client = new Ds01Client(tr);
    const existing = Buffer.alloc(4096, 0x55);
    tr.channels.set(1, existing);

    const preAborted = new AbortController();
    preAborted.abort();
    await assert.rejects(
      () =>
        client.uploadSamples(1, [0, 100, -100, 0], {
          mode: "raw",
          pollDelay: 0,
          signal: preAborted.signal,
        }),
      /interrupted/i,
    );
    assert.deepEqual(tr.commands, []);
    assert.deepEqual(tr.channels.get(1), existing);

    // Abort during async probe must also stop before issuing DS01E erase
    const midAbort = new AbortController();
    class AbortDuringProbeTransport extends MockRadioTransport {
      override exchange(cmd: string): string {
        const reply = super.exchange(cmd);
        if (cmd === "DS01I;") {
          midAbort.abort();
        }
        return reply;
      }
    }
    const tr2 = new AbortDuringProbeTransport();
    tr2.channels.set(1, Buffer.from(existing));
    const client2 = new Ds01Client(tr2);
    await assert.rejects(
      () =>
        client2.uploadSamples(1, [0, 100, -100, 0], {
          mode: "raw",
          pollDelay: 0,
          signal: midAbort.signal,
        }),
      /interrupted/i,
    );
    assert.deepEqual(tr2.commands, ["DS01I;"]);
    assert.deepEqual(tr2.channels.get(1), existing);
  });

  test("interrupted upload sends abort to restore stock mode", async () => {
    class InterruptingTransport extends MockRadioTransport {
      private writes = 0;

      override exchange(cmd: string): string {
        if (cmd.startsWith("DS01W")) {
          this.writes += 1;
          if (this.writes === 2) {
            throw new Error("simulated write failure");
          }
        }
        return super.exchange(cmd);
      }
    }

    const tr = new InterruptingTransport();
    const client = new Ds01Client(tr);
    await assert.rejects(
      () => client.uploadSamples(1, new Array<number>(120).fill(100), { mode: "raw", pollDelay: 0 }),
      /simulated write failure/,
    );
    assert.ok(tr.commands.includes("DS01A;"));
    assert.equal(tr.uploadMode, 0);
  });

  test("real SIGINT during upload sends DS01A abort and exits 130", async () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-sigint-"));
    try {
      const wavPath = join(td, "sigint.wav");
      writeWav12kMono(wavPath, new Array<number>(400).fill(500));
      const modUrl = pathToFileURL(join(ROOT, "patches", "cat-dvs-upload", "dvs-upload.ts")).href;
      const childScript = `
        import { main } from ${JSON.stringify(modUrl)};
        let uploadMode = 0;
        let writes = 0;
        const commands = [];
        const transport = {
          exchange(cmd) {
            commands.push(cmd);
            if (cmd === "DS01I;") return "DS01I1" + (0x8000 | (uploadMode << 13)).toString(16).toUpperCase().padStart(4, "0") + "5F00;";
            if (cmd.startsWith("DS01E")) return cmd;
            if (cmd.startsWith("DS01S")) { uploadMode = 2; return cmd; }
            if (cmd.startsWith("DS01W")) {
              writes += 1;
              const seq = cmd.slice(5, 7);
              if (writes >= 2) {
                if (writes === 2) process.stdout.write("READY_FOR_SIGINT\\n");
                return "DS01W" + seq + "B04;";
              }
              return "DS01W" + seq + "O5F;";
            }
            if (cmd === "DS01A;") { uploadMode = 0; return "DS01A0;"; }
            return "?;";
          },
          sleep(seconds, signal) {
            return new Promise((resolve, reject) => {
              if (signal?.aborted) { reject(new Error("aborted")); return; }
              const onAbort = () => { clearTimeout(t); resolve(); };
              const t = setTimeout(() => { signal?.removeEventListener("abort", onAbort); resolve(); }, Math.max(10, Math.ceil(seconds * 1000)));
              signal?.addEventListener("abort", onAbort, { once: true });
            });
          },
        };
        const code = await main(
          ["--port", "/dev/cu.mock", "upload", "--channel", "1", "--mode", "raw", "--no-erase", ${JSON.stringify(wavPath)}],
          () => transport,
        );
        process.stdout.write("RESULT:" + JSON.stringify({ code, uploadMode, aborted: commands.includes("DS01A;") }) + "\\n");
        process.exit(code);
      `;

      const child = spawn(process.execPath, ["--input-type=module", "-e", childScript], {
        stdio: ["ignore", "pipe", "pipe"],
      });

      let stdout = "";
      let stderr = "";
      let sigintSent = false;

      const exitInfo = await new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
        (resolve, reject) => {
          child.stdout.setEncoding("utf8");
          child.stderr.setEncoding("utf8");
          child.stdout.on("data", chunk => {
            stdout += chunk;
            if (!sigintSent && stdout.includes("READY_FOR_SIGINT")) {
              sigintSent = true;
              child.kill("SIGINT");
            }
          });
          child.stderr.on("data", chunk => {
            stderr += chunk;
          });
          child.on("error", reject);
          child.on("close", (code, signal) => resolve({ code, signal }));
        },
      );

      assert.equal(sigintSent, true, `child never reached DS01W; stdout=${stdout} stderr=${stderr}`);
      assert.equal(exitInfo.signal, null, `child died by raw signal ${exitInfo.signal} instead of graceful cleanup`);
      assert.equal(exitInfo.code, 130, `expected exit 130, got ${exitInfo.code}; stderr=${stderr}`);
      const match = stdout.match(/RESULT:(\{.*\})/);
      assert.ok(match, `missing RESULT line in stdout=${stdout} stderr=${stderr}`);
      const result = JSON.parse(match[1]) as { code: number; uploadMode: number; aborted: boolean };
      assert.equal(result.code, 130);
      assert.equal(result.aborted, true);
      assert.equal(result.uploadMode, 0);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });

  test("CLI main probe, upload --verify, and download work over injected transport", async () => {
    const td = mkdtempSync(join(tmpdir(), "dvs-upload-cli-"));
    try {
      const tr = new MockRadioTransport();
      const inWav = join(td, "in.wav");
      const outWav = join(td, "out.wav");
      writeWav12kMono(
        inWav,
        Array.from({ length: 80 }, (_, i) =>
          Math.round(8000 * Math.sin((2.0 * Math.PI * 600.0 * i) / 12000.0)),
        ),
      );
      const factory = () => tr;
      assert.equal(await cliMain(["--port", "/dev/cu.mock", "probe"], factory), 0);
      assert.equal(
        await cliMain(
          ["--port", "/dev/cu.mock", "upload", "--channel", "2", "--mode", "raw", "--verify", inWav],
          factory,
        ),
        0,
      );
      assert.equal(
        await cliMain(["--port", "/dev/cu.mock", "download", "--channel", "2", outWav], factory),
        0,
      );
      assert.equal(await cliMain(["--port", "/dev/cu.mock", "erase", "--channel", "2"], factory), 0);
      const dl = loadWav12kMono(outWav, { targetPeakDb: null });
      assert.equal(dl.length, 80);
    } finally {
      rmSync(td, { recursive: true, force: true });
    }
  });
});

describe("cat-dvs-upload DSP static audit", () => {
  test("DSP target assembles and passes static audit", () => {
    const spec = readSpec(join(ROOT, "patches", "cat-dvs-upload", "patch.toml"));
    const dspTarget = spec.targets.dsp;
    assert.ok(dspTarget);
    assert.equal(dspTarget.allowDvsNorReads, true);
    const dspSpec = toDspTargetSpec(dspTarget);
    const { regions } = linkDspTarget(dspSpec, spec.root);
    assert.equal(regions.length, 4); // 1 cave + 3 CALLP hooks
    assert.ok(auditDspTarget(dspSpec, spec.root) > 200);
  });
});
