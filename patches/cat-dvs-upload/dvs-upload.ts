/**
 * Host CLI for FT-891 USB CAT DVS Voice-Memory Upload & Readback (DS01).
 *
 * Uploads standard WAV audio clips to DVS channels CH1-CH5 (12 kHz mono, 4-bit
 * IMA-ADPCM over uppercase hex CAT frames) and reads back channel contents for
 * backup or bit-exact SHA-256 verification.
 *
 * Zero external dependencies: uses Node built-ins for WAV I/O, bandlimited
 * resampling, IMA-ADPCM codec, DS01 protocol framing, and POSIX serial CAT I/O.
 */

import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { closeSync, constants, openSync, readFileSync, readSync, writeFileSync, writeSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { parseArgs } from "node:util";

export const DVS_SAMPLE_RATE = 12000;
export const DVS_MAX_GROUPS = 15000; // Stock DSP ceiling: 15,000 x 16 = 240,000 samples (20.0 s)
export const DVS_MAX_SAMPLES = DVS_MAX_GROUPS * 16;
export const DVS_CHANNEL_BYTES = 0x80000; // 512 KiB per channel (8 x 64 KiB NOR sectors)
export const DVS_MAX_READBACK_BYTES = DVS_MAX_SAMPLES * 2; // 480,000 B (0x75300)
export const DS01_WORDS_PER_CHUNK = 10; // 10 x 16-bit ADPCM words = 40 samples = 47 CAT param chars

export const IMA_INDEX_TABLE: readonly number[] = [-1, -1, -1, -1, 2, 4, 6, 8];
export const IMA_STEP_TABLE: readonly number[] = [
  7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73,
  80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494,
  544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499,
  2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
  12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
];

const HEX_RE = /^[0-9A-Fa-f]+$/;

function delayMs(ms: number, signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) {
    return Promise.reject(new Ds01InterruptedError());
  }
  if (ms <= 0) {
    return Promise.resolve();
  }
  return new Promise<void>((resolve, reject) => {
    const onAbort = () => {
      clearTimeout(timer);
      reject(new Ds01InterruptedError());
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, Math.ceil(ms));
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

function yieldToEventLoop(signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) {
    return Promise.reject(new Ds01InterruptedError());
  }
  return new Promise<void>((resolve, reject) => {
    const onAbort = () => {
      clearImmediate(imm);
      reject(new Ds01InterruptedError());
    };
    const imm = setImmediate(() => {
      signal?.removeEventListener("abort", onAbort);
      if (signal?.aborted) {
        reject(new Ds01InterruptedError());
      } else {
        resolve();
      }
    });
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

function roundHalfToEven(x: number): number {
  const floor = Math.floor(x);
  const frac = x - floor;
  if (frac > 0.5) return floor + 1;
  if (frac < 0.5) return floor;
  return floor % 2 === 0 ? floor : floor + 1;
}

function clampInt16(n: number): number {
  const t = Math.trunc(n);
  if (t < -32768) return -32768;
  if (t > 32767) return 32767;
  return t;
}

function hex2(value: number): string {
  return (value & 0xff).toString(16).toUpperCase().padStart(2, "0");
}

function hex4(value: number): string {
  return (value & 0xffff).toString(16).toUpperCase().padStart(4, "0");
}

function hex6(value: number): string {
  return (value >>> 0).toString(16).toUpperCase().padStart(6, "0");
}

function bytesToHexUpper(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("hex").toUpperCase();
}

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

function isWouldBlockError(err: unknown): boolean {
  if (!err || typeof err !== "object") return false;
  const code = (err as NodeJS.ErrnoException).code;
  return code === "EAGAIN" || code === "EWOULDBLOCK";
}

export class Ds01TimeoutError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TimeoutError";
  }
}

export class Ds01InterruptedError extends Error {
  constructor(message = "DS01 upload interrupted by SIGINT") {
    super(message);
    this.name = "InterruptedError";
  }
}

/** Minimal CAT command/reply interface (serial port, RadioSim, or mock). */
export interface CatTransport {
  /** Send one semicolon-terminated CAT command and return its reply. */
  exchange(cmd: string, signal?: AbortSignal): string | Promise<string>;
  /** Wait for radio / simulator time to advance. */
  sleep(seconds: number, signal?: AbortSignal): void | Promise<void>;
  /** Optional resource cleanup hook. */
  close?(): void;
}

/** Hardware CAT transport over POSIX USB serial (`/dev/cu.*`, `/dev/tty*`) via `stty` + `node:fs`. */
export class SerialCatTransport implements CatTransport {
  private fd: number | null;
  private readonly timeoutMs: number;

  constructor(port: string, baud = 38400, timeout = 0.5) {
    if (process.platform === "win32") {
      throw new Error(
        `SerialCatTransport requires a POSIX serial device (/dev/cu.* or /dev/tty*); unsupported platform: ${process.platform}`,
      );
    }
    if (!Number.isInteger(baud) || baud <= 0) {
      throw new RangeError(`baud must be a positive integer, got ${baud}`);
    }
    if (!Number.isFinite(timeout) || timeout <= 0) {
      throw new RangeError(`timeout must be a positive finite number, got ${timeout}`);
    }

    const flags = constants.O_RDWR | constants.O_NOCTTY | constants.O_NONBLOCK;
    const fd = openSync(port, flags);
    try {
      const stty = spawnSync(
        "stty",
        [
          String(baud),
          "cs8",
          "-cstopb",
          "-parenb",
          "clocal",
          "cread",
          "raw",
          "-echo",
          "-ixon",
          "-ixoff",
          "-crtscts",
        ],
        { stdio: [fd, "pipe", "pipe"] },
      );
      if (stty.error) {
        throw new Error(`failed to invoke stty on ${port}: ${stty.error.message}`);
      }
      if (stty.status !== 0) {
        const stderr = stty.stderr ? stty.stderr.toString("utf8").trim() : "";
        throw new Error(
          `stty failed on ${port} (exit ${stty.status})${stderr ? `: ${stderr}` : ""}`,
        );
      }
    } catch (err) {
      closeSync(fd);
      throw err;
    }

    this.fd = fd;
    this.timeoutMs = timeout * 1000;
  }

  close(): void {
    if (this.fd !== null) {
      closeSync(this.fd);
      this.fd = null;
    }
  }

  private drainInput(fd: number): void {
    const scratch = Buffer.allocUnsafe(256);
    for (;;) {
      try {
        const n = readSync(fd, scratch, 0, scratch.length, null);
        if (n <= 0) break;
      } catch (err) {
        if (isWouldBlockError(err)) break;
        throw err;
      }
    }
  }

  async exchange(cmd: string, signal?: AbortSignal): Promise<string> {
    if (this.fd === null) {
      throw new Error("serial transport is closed");
    }
    if (signal?.aborted) {
      throw new Ds01InterruptedError();
    }
    const fd = this.fd;
    this.drainInput(fd);

    const payload = Buffer.from(cmd, "ascii");
    let written = 0;
    const writeDeadline = performance.now() + this.timeoutMs;
    while (written < payload.length) {
      if (signal?.aborted) {
        throw new Ds01InterruptedError();
      }
      try {
        const n = writeSync(fd, payload, written, payload.length - written);
        if (n > 0) {
          written += n;
          continue;
        }
      } catch (err) {
        if (!isWouldBlockError(err)) throw err;
      }
      const rem = writeDeadline - performance.now();
      if (rem <= 0) {
        throw new Ds01TimeoutError(`CAT write timeout sending ${JSON.stringify(cmd)}`);
      }
      await delayMs(Math.min(2, rem), signal);
    }

    const replyBytes: number[] = [];
    const oneByte = Buffer.allocUnsafe(1);
    const readDeadline = performance.now() + this.timeoutMs;
    for (;;) {
      if (signal?.aborted) {
        throw new Ds01InterruptedError();
      }
      try {
        const n = readSync(fd, oneByte, 0, 1, null);
        if (n === 1) {
          const b = oneByte[0];
          replyBytes.push(b);
          if (b === 0x3b) {
            return decodeAsciiReplace(Uint8Array.from(replyBytes));
          }
          continue;
        }
      } catch (err) {
        if (!isWouldBlockError(err)) throw err;
      }
      const rem = readDeadline - performance.now();
      if (rem <= 0) {
        throw new Ds01TimeoutError(`CAT timeout waiting for reply to ${JSON.stringify(cmd)}`);
      }
      await delayMs(Math.min(2, rem), signal);
    }
  }

  async sleep(seconds: number, signal?: AbortSignal): Promise<void> {
    if (seconds > 0) {
      await delayMs(seconds * 1000, signal);
    } else if (signal?.aborted) {
      throw new Ds01InterruptedError();
    }
  }
}

export interface Ds01Status {
  readonly ready: boolean;
  readonly dspStat: number;
  readonly uploadMode: number;
  readonly dvsStage: number;
  readonly ringCount: number;
  readonly qfree: number;
  readonly txActive: boolean;
  readonly rbCount: number;
}

/**
 * Encode signed 16-bit PCM samples into 4-bit IMA-ADPCM (2 nibbles/byte, LE nibble order).
 *
 * Pads to a multiple of 4 samples (16-bit word) with 0 so every word packs
 * exactly 4 nibbles matching `dsp_entry.s`.
 */
export function encodeImaAdpcm(samples: readonly number[]): Uint8Array {
  const padLen = (4 - (samples.length % 4)) % 4;
  const totalSamples = samples.length + padLen;
  const out = new Uint8Array(totalSamples / 2);

  let pred = 0;
  let idx = 0;
  let pendingLow = 0;

  for (let i = 0; i < totalSamples; i++) {
    const s = i < samples.length ? clampInt16(samples[i]) : 0;
    const step = IMA_STEP_TABLE[idx];
    let diff = s - pred;
    let nib = 0;
    if (diff < 0) {
      nib = 8;
      diff = -diff;
    }
    let delta = step >> 3;
    if (diff >= step) {
      nib |= 4;
      diff -= step;
      delta += step;
    }
    if (diff >= step >> 1) {
      nib |= 2;
      diff -= step >> 1;
      delta += step >> 1;
    }
    if (diff >= step >> 2) {
      nib |= 1;
      delta += step >> 2;
    }
    if (nib & 8) {
      pred -= delta;
    } else {
      pred += delta;
    }
    pred = clampInt16(pred);
    idx = Math.max(0, Math.min(88, idx + IMA_INDEX_TABLE[nib & 7]));

    if ((i & 1) === 0) {
      pendingLow = nib & 0x0f;
    } else {
      out[i >> 1] = pendingLow | ((nib & 0x0f) << 4);
    }
  }

  return out;
}

/** Decode packed 4-bit IMA-ADPCM bytes into signed 16-bit PCM (bit-exact with DSP cave). */
export function decodeImaAdpcm(data: Uint8Array): number[] {
  let pred = 0;
  let idx = 0;
  const out = new Array<number>(data.length * 2);

  for (let i = 0; i < data.length; i++) {
    const byte = data[i];
    for (let j = 0; j < 2; j++) {
      const nib = j === 0 ? byte & 0x0f : (byte >> 4) & 0x0f;
      const step = IMA_STEP_TABLE[idx];
      let diff = step >> 3;
      if (nib & 4) diff += step;
      if (nib & 2) diff += step >> 1;
      if (nib & 1) diff += step >> 2;
      if (nib & 8) {
        pred -= diff;
      } else {
        pred += diff;
      }
      pred = clampInt16(pred);
      idx = Math.max(0, Math.min(88, idx + IMA_INDEX_TABLE[nib & 7]));
      out[i * 2 + j] = pred;
    }
  }

  return out;
}

/** Match stock dsp_dvs_record_append: replace 0xFFFF (-1) with 0xFFFE (-2). */
export function applyStockDvsSentinel(samples: readonly number[]): number[] {
  return samples.map(s => (s === -1 ? -2 : s));
}

/** Resample mono float audio using a Blackman-windowed sinc anti-alias filter. */
export function resampleBandlimited(
  mono: readonly number[],
  srcRate: number,
  dstRate: number,
): number[] {
  if (srcRate <= 0 || dstRate <= 0) {
    throw new RangeError(`sample rates must be positive (srcRate=${srcRate}, dstRate=${dstRate})`);
  }
  if (mono.length === 0 || srcRate === dstRate) {
    return [...mono];
  }
  const nIn = mono.length;
  const outLen = Math.max(1, roundHalfToEven((nIn * dstRate) / srcRate));
  const ratio = srcRate / dstRate;
  // Cutoff at 0.42 * min(srcRate, dstRate) keeps 0..3.4 kHz voice flat while
  // rejecting >6 kHz aliases by >55 dB before 12 kHz decimation.
  const fc = ratio > 1.0 ? 0.42 / ratio : 0.42;
  const lobes = 8;
  const radius = Math.max(lobes, Math.ceil(lobes * Math.max(1.0, ratio)));
  const twoPi = 2.0 * Math.PI;
  const fourPi = 4.0 * Math.PI;

  const sincKernel = (delta: number): number => {
    if (Math.abs(delta) >= radius) return 0.0;
    // Normalized window coordinate u in [0, 1] across [-radius, +radius]
    const u = (delta + radius) / (2.0 * radius);
    const win = 0.42 - 0.5 * Math.cos(twoPi * u) + 0.08 * Math.cos(fourPi * u);
    if (Math.abs(delta) < 1e-12) {
      return 2.0 * fc * win;
    }
    const x = twoPi * fc * delta;
    return (Math.sin(x) / (Math.PI * delta)) * win;
  };

  // Fast path for exact integer decimation ratios (e.g. 48 kHz -> 12 kHz)
  if (srcRate % dstRate === 0) {
    const step = Math.trunc(srcRate / dstRate);
    const rawTaps: number[] = [];
    let tapSum = 0.0;
    for (let k = -radius; k <= radius; k++) {
      const t = sincKernel(k);
      rawTaps.push(t);
      tapSum += t;
    }
    const norm = tapSum || 1.0;
    const taps = rawTaps.map(t => t / norm);
    const resampled = new Array<number>(outLen).fill(0.0);
    for (let i = 0; i < outLen; i++) {
      const center = i * step;
      const lo = center - radius;
      const hi = center + radius;
      let acc = 0.0;
      if (lo >= 0 && hi < nIn) {
        for (let k = 0; k < taps.length; k++) {
          acc += mono[lo + k] * taps[k];
        }
      } else {
        for (let k = 0; k < taps.length; k++) {
          let idx = lo + k;
          if (idx < 0) idx = 0;
          else if (idx >= nIn) idx = nIn - 1;
          acc += mono[idx] * taps[k];
        }
      }
      resampled[i] = acc;
    }
    return resampled;
  }

  const resampled = new Array<number>(outLen).fill(0.0);
  for (let i = 0; i < outLen; i++) {
    const src = i * ratio;
    const kMin = Math.floor(src) - radius + 1;
    const kMax = Math.floor(src) + radius;
    let acc = 0.0;
    let wSum = 0.0;
    for (let k = kMin; k <= kMax; k++) {
      const w = sincKernel(src - k);
      if (w === 0.0) continue;
      const idx = k < 0 ? 0 : k >= nIn ? nIn - 1 : k;
      acc += mono[idx] * w;
      wSum += w;
    }
    resampled[i] = wSum !== 0.0 ? acc / wSum : 0.0;
  }
  return resampled;
}

interface ParsedWav {
  readonly channels: number;
  readonly sampleWidth: number;
  readonly sampleRate: number;
  readonly data: Uint8Array;
}

const WAVE_FORMAT_PCM = 0x0001;
const WAVE_FORMAT_EXTENSIBLE = 0xfffe;
const KSDATAFORMAT_SUBTYPE_PCM = Uint8Array.from([
  0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71,
]);

function bytesMatch(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function parsePcmWav(buf: Uint8Array, sourceLabel: string): ParsedWav {
  if (buf.length < 12) {
    throw new Error(`${sourceLabel}: file too small to be a valid WAV`);
  }
  const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
  const riff = Buffer.from(buf.buffer, buf.byteOffset, 4).toString("ascii");
  const wave = Buffer.from(buf.buffer, buf.byteOffset + 8, 4).toString("ascii");
  if (riff !== "RIFF" || wave !== "WAVE") {
    throw new Error(`${sourceLabel}: not a RIFF/WAVE file`);
  }

  let channels = 0;
  let sampleRate = 0;
  let sampleWidth = 0;
  let haveFmt = false;
  let dataSlice: Uint8Array | null = null;

  let off = 12;
  while (off + 8 <= buf.length) {
    const id = Buffer.from(buf.buffer, buf.byteOffset + off, 4).toString("ascii");
    const size = view.getUint32(off + 4, true);
    const bodyStart = off + 8;
    const bodyEnd = bodyStart + size;
    if (bodyEnd > buf.length) {
      throw new Error(`${sourceLabel}: truncated WAV chunk ${JSON.stringify(id)}`);
    }

    if (id === "fmt ") {
      if (size < 16) {
        throw new Error(`${sourceLabel}: invalid fmt chunk size ${size}`);
      }
      const audioFormat = view.getUint16(bodyStart, true);
      if (audioFormat === WAVE_FORMAT_EXTENSIBLE) {
        if (size < 40) {
          throw new Error(`${sourceLabel}: truncated WAVE_FORMAT_EXTENSIBLE fmt chunk (${size} bytes)`);
        }
        const subFormat = buf.subarray(bodyStart + 24, bodyStart + 40);
        if (!bytesMatch(subFormat, KSDATAFORMAT_SUBTYPE_PCM)) {
          throw new Error(
            `${sourceLabel}: unsupported WAVE_FORMAT_EXTENSIBLE subformat (only PCM is supported)`,
          );
        }
      } else if (audioFormat !== WAVE_FORMAT_PCM) {
        throw new Error(
          `${sourceLabel}: unsupported WAV format tag ${audioFormat} (only uncompressed PCM is supported)`,
        );
      }
      channels = view.getUint16(bodyStart + 2, true);
      sampleRate = view.getUint32(bodyStart + 4, true);
      const bitsPerSample = view.getUint16(bodyStart + 14, true);
      if (bitsPerSample === 0 || bitsPerSample % 8 !== 0) {
        throw new Error(`${sourceLabel}: unsupported bits per sample ${bitsPerSample}`);
      }
      sampleWidth = bitsPerSample / 8;
      haveFmt = true;
    } else if (id === "data") {
      dataSlice = buf.subarray(bodyStart, bodyEnd);
    }

    off = bodyEnd + (size & 1);
  }

  if (!haveFmt) {
    throw new Error(`${sourceLabel}: WAV file missing fmt chunk`);
  }
  if (dataSlice === null) {
    throw new Error(`${sourceLabel}: WAV file missing data chunk`);
  }
  if (channels < 1 || sampleRate <= 0) {
    throw new Error(
      `${sourceLabel}: invalid WAV header (channels=${channels}, rate=${sampleRate})`,
    );
  }

  return { channels, sampleWidth, sampleRate, data: dataSlice };
}

/** Load an uncompressed PCM WAV file and resample cleanly to 12 kHz mono int16. */
export function loadWav12kMono(
  filePath: string,
  options?: { readonly targetPeakDb?: number | null },
): number[] {
  const targetPeakDb = options?.targetPeakDb === undefined ? -3.0 : options.targetPeakDb;
  const rawFile = readFileSync(filePath);
  const { channels: nch, sampleWidth: sampwidth, sampleRate: rate, data: raw } = parsePcmWav(
    rawFile,
    filePath,
  );
  if (sampwidth < 1 || sampwidth > 4) {
    throw new Error(`${filePath}: unsupported sample width ${sampwidth} bytes`);
  }

  const view = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const frameBytes = nch * sampwidth;
  const nframes = Math.floor(raw.length / frameBytes);
  let mono: number[] = new Array<number>(nframes);

  for (let frame = 0; frame < nframes; frame++) {
    const off = frame * frameBytes;
    let acc = 0.0;
    for (let ch = 0; ch < nch; ch++) {
      const pos = off + ch * sampwidth;
      if (sampwidth === 1) {
        acc += (raw[pos] - 128) / 128.0;
      } else if (sampwidth === 2) {
        acc += view.getInt16(pos, true) / 32768.0;
      } else if (sampwidth === 3) {
        let v = raw[pos] | (raw[pos + 1] << 8) | (raw[pos + 2] << 16);
        if (v & 0x800000) v -= 0x1000000;
        acc += v / 8388608.0;
      } else {
        acc += view.getInt32(pos, true) / 2147483648.0;
      }
    }
    mono[frame] = acc / nch;
  }

  if (mono.length === 0) {
    return [];
  }

  if (rate !== DVS_SAMPLE_RATE) {
    mono = resampleBandlimited(mono, rate, DVS_SAMPLE_RATE);
  }

  if (mono.length > DVS_MAX_SAMPLES) {
    throw new Error(
      `${filePath}: resampled clip is ${mono.length} samples (${(mono.length / DVS_SAMPLE_RATE).toFixed(2)}s), ` +
        `exceeding stock 20.0s (${DVS_MAX_SAMPLES} sample) DVS limit`,
    );
  }

  if (targetPeakDb !== null) {
    let peak = 0.0;
    for (let i = 0; i < mono.length; i++) {
      const a = Math.abs(mono[i]);
      if (a > peak) peak = a;
    }
    if (peak > 0.0) {
      const targetLin = 10.0 ** (targetPeakDb / 20.0);
      if (peak > targetLin) {
        const gain = targetLin / peak;
        for (let i = 0; i < mono.length; i++) {
          mono[i] *= gain;
        }
      }
    }
  }

  const out = new Array<number>(mono.length);
  for (let i = 0; i < mono.length; i++) {
    out[i] = clampInt16(roundHalfToEven(mono[i] * 32767.0));
  }
  return out;
}

/** Write signed 16-bit 12 kHz mono PCM samples to a standard WAV file. */
export function writeWav12kMono(filePath: string, samples: readonly number[]): void {
  const dataSize = samples.length * 2;
  const buf = Buffer.allocUnsafe(44 + dataSize);
  buf.write("RIFF", 0, "ascii");
  buf.writeUInt32LE(36 + dataSize, 4);
  buf.write("WAVE", 8, "ascii");
  buf.write("fmt ", 12, "ascii");
  buf.writeUInt32LE(16, 16); // PCM fmt chunk size
  buf.writeUInt16LE(1, 20); // PCM format
  buf.writeUInt16LE(1, 22); // mono
  buf.writeUInt32LE(DVS_SAMPLE_RATE, 24);
  buf.writeUInt32LE(DVS_SAMPLE_RATE * 2, 28); // byte rate
  buf.writeUInt16LE(2, 32); // block align
  buf.writeUInt16LE(16, 34); // bits per sample
  buf.write("data", 36, "ascii");
  buf.writeUInt32LE(dataSize, 40);

  for (let i = 0; i < samples.length; i++) {
    buf.writeInt16LE(clampInt16(samples[i]), 44 + i * 2);
  }
  writeFileSync(filePath, buf);
}

/** Parse `DS01I<ready1><stat4><qfree2><txrx1><rb1>;`. */
export function parseDs01Info(reply: string): Ds01Status {
  if (!(reply.startsWith("DS01I") && reply.endsWith(";") && reply.length === 15)) {
    throw new Error(`unexpected DS01I reply: ${JSON.stringify(reply)}`);
  }
  const statHex = reply.slice(6, 10);
  const qfreeHex = reply.slice(10, 12);
  const rbHex = reply.slice(13, 14);
  if (!HEX_RE.test(statHex) || !HEX_RE.test(qfreeHex) || !HEX_RE.test(rbHex)) {
    throw new Error(`unexpected DS01I reply: ${JSON.stringify(reply)}`);
  }
  const ready = reply[5] === "1";
  const dspStat = Number.parseInt(statHex, 16);
  const qfree = Number.parseInt(qfreeHex, 16);
  const txActive = reply[12] !== "0";
  const rbCount = Number.parseInt(rbHex, 16);
  return {
    ready,
    dspStat,
    uploadMode: (dspStat >> 13) & 0x3,
    dvsStage: (dspStat >> 10) & 0x7,
    ringCount: dspStat & 0x3ff,
    qfree,
    txActive,
    rbCount,
  };
}

/** Build `DS01W<seq2><HEX><csum2>;` for 1..10 16-bit ADPCM words (2..20 bytes). */
export function formatDs01WriteCmd(seq: number, adpcmBytes: Uint8Array): string {
  if (adpcmBytes.length === 0 || adpcmBytes.length % 2 !== 0 || adpcmBytes.length > 20) {
    throw new Error(`ADPCM chunk must be 2..20 even bytes, got ${adpcmBytes.length}`);
  }
  const seqByte = seq & 0xff;
  let csum = seqByte;
  for (let i = 0; i < adpcmBytes.length; i++) {
    csum ^= adpcmBytes[i];
  }
  return `DS01W${hex2(seqByte)}${bytesToHexUpper(adpcmBytes)}${hex2(csum)};`;
}

export interface DownloadResult {
  readonly samples: number[];
  readonly rawBytes: Uint8Array;
}

/** High-level DS01 protocol client over any CatTransport. */
export class Ds01Client {
  readonly transport: CatTransport;

  constructor(transport: CatTransport) {
    this.transport = transport;
  }

  /** Query DS01I until the DSP cave signature (bit 15) is confirmed. */
  async probe(options?: {
    readonly attempts?: number;
    readonly pollDelay?: number;
    readonly signal?: AbortSignal;
  }): Promise<Ds01Status> {
    const attempts = options?.attempts ?? 10;
    const pollDelay = options?.pollDelay ?? 0.02;
    const signal = options?.signal;
    let last: Ds01Status | null = null;
    for (let i = 0; i < attempts; i++) {
      if (signal?.aborted) {
        throw new Ds01InterruptedError();
      }
      const reply = await this.transport.exchange("DS01I;", signal);
      if (signal?.aborted) {
        throw new Ds01InterruptedError();
      }
      if (reply === "?;") {
        throw new Error("radio returned ?; to DS01I — cat-dvs-upload MAIN patch is not installed");
      }
      const st = parseDs01Info(reply);
      last = st;
      if (st.ready) {
        return st;
      }
      await this.transport.sleep(pollDelay, signal);
    }
    throw new Error(
      `DSP cave signature not observed in DS01I (last=${JSON.stringify(last)}); ` +
        "verify DSP 02-05 cat-dvs-upload patch is flashed",
    );
  }

  async status(signal?: AbortSignal): Promise<Ds01Status> {
    return parseDs01Info(await this.transport.exchange("DS01I;", signal));
  }

  async erase(
    channel: number,
    options?: {
      readonly timeoutPolls?: number;
      readonly pollDelay?: number;
      readonly signal?: AbortSignal;
    },
  ): Promise<void> {
    const timeoutPolls = options?.timeoutPolls ?? 200;
    const pollDelay = options?.pollDelay ?? 0.05;
    const signal = options?.signal;
    if (!Number.isInteger(channel) || channel < 1 || channel > 5) {
      throw new RangeError(`channel must be 1..5, got ${channel}`);
    }
    if (signal?.aborted) {
      throw new Ds01InterruptedError();
    }
    const reply = await this.transport.exchange(`DS01E${channel};`, signal);
    if (reply !== `DS01E${channel};`) {
      throw new Error(`DS01E${channel} rejected: ${JSON.stringify(reply)}`);
    }
    // Wait for erase to enter & complete (stage returns to 0 and queue empty)
    await this.transport.sleep(pollDelay, signal);
    for (let i = 0; i < timeoutPolls; i++) {
      if (signal?.aborted) {
        throw new Ds01InterruptedError();
      }
      const st = await this.status(signal);
      if (st.dvsStage === 0 && st.qfree >= 95) {
        return;
      }
      await this.transport.sleep(pollDelay, signal);
    }
    throw new Ds01TimeoutError(`timed out waiting for CH${channel} erase to complete`);
  }

  async abort(): Promise<void> {
    const reply = await this.transport.exchange("DS01A;");
    if (reply !== "DS01A0;") {
      throw new Error(`DS01A failed: ${JSON.stringify(reply)}`);
    }
  }

  /**
   * Encode and stream 12 kHz mono int16 samples into DVS channel 1..5.
   *
   * Returns the packed IMA-ADPCM bytes sent to the radio. Installs a scoped
   * SIGINT handler while the upload session is active so Ctrl-C sends `DS01A;`
   * to restore stock recording mode before unwinding.
   */
  async uploadSamples(
    channel: number,
    samples: readonly number[],
    options?: {
      readonly mode?: string;
      readonly eraseFirst?: boolean;
      readonly pollDelay?: number;
      readonly signal?: AbortSignal;
    },
  ): Promise<Uint8Array> {
    const mode = options?.mode ?? "processed";
    const eraseFirst = options?.eraseFirst ?? true;
    const pollDelay = options?.pollDelay ?? 0.015;
    const externalSignal = options?.signal;

    if (!Number.isInteger(channel) || channel < 1 || channel > 5) {
      throw new RangeError(`channel must be 1..5, got ${channel}`);
    }
    const modeLower = mode.toLowerCase();
    const modeCode = modeLower === "processed" ? "P" : modeLower === "raw" ? "R" : null;
    if (modeCode === null) {
      throw new RangeError(`mode must be 'processed' or 'raw', got ${JSON.stringify(mode)}`);
    }
    if (samples.length === 0) {
      throw new RangeError("cannot upload an empty clip");
    }
    if (samples.length > DVS_MAX_SAMPLES) {
      throw new RangeError(`clip has ${samples.length} samples (max ${DVS_MAX_SAMPLES})`);
    }
    if (externalSignal?.aborted) {
      throw new Ds01InterruptedError();
    }

    const ac = new AbortController();
    const onSigint = () => ac.abort();
    const onExternalAbort = () => ac.abort();
    process.once("SIGINT", onSigint);
    externalSignal?.addEventListener("abort", onExternalAbort, { once: true });

    let startDispatched = false;
    let uploadStarted = false;
    let completed = false;
    try {
      await this.probe({ signal: ac.signal });
      if (ac.signal.aborted) {
        throw new Ds01InterruptedError();
      }
      if (eraseFirst) {
        await this.erase(channel, { pollDelay: Math.max(pollDelay, 0.02), signal: ac.signal });
      }
      if (ac.signal.aborted) {
        throw new Ds01InterruptedError();
      }

      const adpcm = encodeImaAdpcm(samples);
      startDispatched = true;
      const startReply = await this.transport.exchange(`DS01S${channel}${modeCode};`, ac.signal);
      if (startReply !== `DS01S${channel}${modeCode};`) {
        startDispatched = false;
        throw new Error(`DS01S${channel}${modeCode} rejected: ${JSON.stringify(startReply)}`);
      }
      uploadStarted = true;

      let seq = 0;
      const chunkBytes = DS01_WORDS_PER_CHUNK * 2;
      for (let off = 0; off < adpcm.length; off += chunkBytes) {
        const chunk = adpcm.subarray(off, Math.min(off + chunkBytes, adpcm.length));
        const cmd = formatDs01WriteCmd(seq, chunk);
        const prefix = `DS01W${hex2(seq)}`;
        let accepted = false;
        for (let attempt = 0; attempt < 200; attempt++) {
          await yieldToEventLoop(ac.signal);
          const reply = await this.transport.exchange(cmd, ac.signal);
          if (ac.signal.aborted) {
            throw new Ds01InterruptedError();
          }
          if (reply.startsWith(`${prefix}O`) && reply.endsWith(";")) {
            accepted = true;
            break;
          }
          if (reply.startsWith(`${prefix}B`) && reply.endsWith(";")) {
            await this.transport.sleep(pollDelay, ac.signal);
            continue;
          }
          if (reply === `${prefix}E;` && attempt < 5) {
            await this.transport.sleep(pollDelay, ac.signal);
            continue;
          }
          throw new Error(`DS01W failed at seq=0x${hex2(seq).toLowerCase()}: ${JSON.stringify(reply)}`);
        }
        if (!accepted) {
          throw new Ds01TimeoutError(
            `DS01W queue remained busy at seq=0x${hex2(seq).toLowerCase()}`,
          );
        }
        seq = (seq + 1) & 0xff;
      }

      // Wait for MAIN->DSP queue and DSP PCM ring to drain before flushing NOR
      let drained = false;
      for (let i = 0; i < 400; i++) {
        await yieldToEventLoop(ac.signal);
        const st = await this.status(ac.signal);
        if (st.ringCount === 0 && st.qfree >= 95) {
          drained = true;
          break;
        }
        await this.transport.sleep(pollDelay, ac.signal);
      }
      if (!drained) {
        throw new Ds01TimeoutError("timed out waiting for DSP ring to drain before DS01F");
      }

      await yieldToEventLoop(ac.signal);
      const finReply = await this.transport.exchange("DS01F;", ac.signal);
      if (finReply !== "DS01F0;") {
        throw new Error(`DS01F failed: ${JSON.stringify(finReply)}`);
      }

      for (let i = 0; i < 200; i++) {
        await yieldToEventLoop(ac.signal);
        const st = await this.status(ac.signal);
        if (st.dvsStage === 0 && st.uploadMode === 0 && st.qfree >= 95) {
          completed = true;
          return adpcm;
        }
        await this.transport.sleep(pollDelay, ac.signal);
      }
      throw new Ds01TimeoutError("timed out waiting for DVS NOR flush to complete");
    } catch (err) {
      if (err instanceof Ds01InterruptedError && startDispatched) {
        uploadStarted = true;
      }
      throw err;
    } finally {
      process.off("SIGINT", onSigint);
      externalSignal?.removeEventListener("abort", onExternalAbort);
      if (uploadStarted && !completed) {
        try {
          await this.abort();
        } catch {
          // Best-effort abort during error unwinding
        }
      }
    }
  }

  /** Read `length` bytes (rounded up to 16 B) from DVS channel 1..5. */
  async readbackBytes(
    channel: number,
    offset: number,
    length: number,
    options?: { readonly pollDelay?: number },
  ): Promise<Uint8Array> {
    const pollDelay = options?.pollDelay ?? 0.01;
    if (!Number.isInteger(channel) || channel < 1 || channel > 5) {
      throw new RangeError(`channel must be 1..5, got ${channel}`);
    }
    if (
      !Number.isInteger(offset) ||
      !Number.isInteger(length) ||
      offset < 0 ||
      length < 0 ||
      offset % 2 !== 0 ||
      offset + length > DVS_CHANNEL_BYTES
    ) {
      throw new RangeError(
        `invalid readback range offset=0x${offset.toString(16)} length=0x${length.toString(16)}`,
      );
    }

    const blocks: Uint8Array[] = [];
    let cur = offset;
    const end = offset + length;
    while (cur < end) {
      const req = `DS01R${channel}${hex6(cur)};`;
      const r = await this.transport.exchange(req);
      if (r !== req) {
        throw new Error(`${req} rejected: ${JSON.stringify(r)}`);
      }
      let gotBlock = false;
      for (let i = 0; i < 200; i++) {
        await this.transport.sleep(pollDelay);
        const g = await this.transport.exchange("DS01G;");
        if (g === "DS01GB;") {
          continue;
        }
        if (g.startsWith("DS01G") && g.endsWith(";") && g.length === 38) {
          const hexPayload = g.slice(5, 37);
          if (!HEX_RE.test(hexPayload)) {
            throw new Error(`unexpected DS01G reply: ${JSON.stringify(g)}`);
          }
          blocks.push(Uint8Array.from(Buffer.from(hexPayload, "hex")));
          gotBlock = true;
          break;
        }
        throw new Error(`unexpected DS01G reply: ${JSON.stringify(g)}`);
      }
      if (!gotBlock) {
        throw new Ds01TimeoutError(
          `timed out waiting for DS01G at 0x${cur.toString(16).padStart(6, "0")}`,
        );
      }
      cur += 16;
    }

    const total = Buffer.concat(blocks);
    return Uint8Array.from(total.subarray(0, length));
  }

  /** Read back a DVS channel until the first 0xFFFF terminator halfword. */
  async downloadSamples(
    channel: number,
    options?: { readonly maxBytes?: number; readonly pollDelay?: number },
  ): Promise<DownloadResult> {
    const maxBytes = options?.maxBytes ?? DVS_MAX_READBACK_BYTES;
    const pollDelay = options?.pollDelay ?? 0.01;
    await this.probe({ pollDelay });

    const samples: number[] = [];
    const rawChunks: Uint8Array[] = [];
    let off = 0;
    while (off < maxBytes) {
      const chunk = await this.readbackBytes(channel, off, 16, { pollDelay });
      const view = new DataView(chunk.buffer, chunk.byteOffset, chunk.byteLength);
      let done = false;
      for (let pos = 0; pos < 16; pos += 2) {
        const hwU = view.getUint16(pos, true);
        if (hwU === 0xffff) {
          done = true;
          break;
        }
        rawChunks.push(chunk.subarray(pos, pos + 2));
        samples.push(view.getInt16(pos, true));
      }
      if (done) break;
      off += 16;
    }

    return {
      samples,
      rawBytes: Uint8Array.from(Buffer.concat(rawChunks)),
    };
  }
}

export type ParsedCliArgs =
  | { readonly help: true }
  | {
      readonly help: false;
      readonly port: string;
      readonly baud: number;
      readonly cmd: "probe";
    }
  | {
      readonly help: false;
      readonly port: string;
      readonly baud: number;
      readonly cmd: "erase";
      readonly channel: number;
    }
  | {
      readonly help: false;
      readonly port: string;
      readonly baud: number;
      readonly cmd: "upload";
      readonly wav: string;
      readonly channel: number;
      readonly mode: "processed" | "raw";
      readonly noErase: boolean;
      readonly noNormalize: boolean;
      readonly verify: boolean;
    }
  | {
      readonly help: false;
      readonly port: string;
      readonly baud: number;
      readonly cmd: "download";
      readonly wav: string;
      readonly channel: number;
    };

const SUBCOMMANDS = new Set(["probe", "erase", "upload", "download"]);

const USAGE = `Usage: node patches/cat-dvs-upload/dvs-upload.ts --port <device> [--baud 38400] <command> [options]

FT-891 USB CAT DVS voice-memory upload & readback (DS01)

Commands:
  probe                                      Check DS01 MAIN + DSP cave status
  erase    --channel <1-5>                   Erase a DVS channel (1-5)
  upload   <wav> --channel <1-5> [options]   Upload a WAV clip to a DVS channel (1-5)
             --mode processed|raw            processed (default) or raw bit-exact bypass
             --no-erase                      Skip DS01E erase (channel must already be empty)
             --no-normalize                  Disable -3 dBFS peak headroom limiter
             --verify                        Read back NOR flash and report/verify SHA-256
  download <wav> --channel <1-5>             Read back a DVS channel (1-5) to a 12 kHz WAV file
`;

function parseIntStrict(raw: string, flag: string): number {
  if (!/^-?\d+$/.test(raw)) {
    throw new Error(`${flag}: expected integer, got ${JSON.stringify(raw)}`);
  }
  return Number.parseInt(raw, 10);
}

function parseChannel(raw: string | undefined): number {
  if (raw === undefined) {
    throw new Error("--channel is required (1..5)");
  }
  const ch = parseIntStrict(raw, "--channel");
  if (ch < 1 || ch > 5) {
    throw new Error(`--channel must be 1..5, got ${ch}`);
  }
  return ch;
}

export function parseCliArgs(argv: readonly string[]): ParsedCliArgs {
  if (argv.includes("-h") || argv.includes("--help")) {
    return { help: true };
  }

  let subIdx = -1;
  for (let i = 0; i < argv.length; i++) {
    const tok = argv[i];
    if (tok === "--port" || tok === "--baud") {
      i++;
      continue;
    }
    if (tok.startsWith("--port=") || tok.startsWith("--baud=")) {
      continue;
    }
    if (!tok.startsWith("-")) {
      subIdx = i;
      break;
    }
  }

  const globalArgv = subIdx >= 0 ? argv.slice(0, subIdx) : [...argv];
  const globalParsed = parseArgs({
    args: globalArgv,
    options: {
      port: { type: "string" },
      baud: { type: "string" },
    },
    allowPositionals: false,
    strict: true,
  });

  if (!globalParsed.values.port) {
    throw new Error("--port is required");
  }
  const port = globalParsed.values.port;
  const baud =
    globalParsed.values.baud !== undefined ? parseIntStrict(globalParsed.values.baud, "--baud") : 38400;
  if (baud <= 0) {
    throw new Error(`--baud must be positive, got ${baud}`);
  }

  if (subIdx < 0) {
    throw new Error("subcommand is required (probe, erase, upload, or download)");
  }
  const cmd = argv[subIdx];
  if (!SUBCOMMANDS.has(cmd)) {
    throw new Error(`unknown command ${JSON.stringify(cmd)} (expected probe, erase, upload, or download)`);
  }
  const subArgv = argv.slice(subIdx + 1);

  if (cmd === "probe") {
    parseArgs({ args: subArgv, options: {}, allowPositionals: false, strict: true });
    return { help: false, port, baud, cmd: "probe" };
  }

  if (cmd === "erase") {
    const parsed = parseArgs({
      args: subArgv,
      options: {
        channel: { type: "string" },
      },
      allowPositionals: false,
      strict: true,
    });
    return {
      help: false,
      port,
      baud,
      cmd: "erase",
      channel: parseChannel(parsed.values.channel),
    };
  }

  if (cmd === "upload") {
    const parsed = parseArgs({
      args: subArgv,
      options: {
        channel: { type: "string" },
        mode: { type: "string" },
        "no-erase": { type: "boolean" },
        "no-normalize": { type: "boolean" },
        verify: { type: "boolean" },
      },
      allowPositionals: true,
      strict: true,
    });
    if (parsed.positionals.length !== 1) {
      throw new Error("upload requires exactly one input WAV path");
    }
    const mode = parsed.values.mode ?? "processed";
    if (mode !== "processed" && mode !== "raw") {
      throw new Error(`--mode must be 'processed' or 'raw', got ${JSON.stringify(mode)}`);
    }
    return {
      help: false,
      port,
      baud,
      cmd: "upload",
      wav: parsed.positionals[0],
      channel: parseChannel(parsed.values.channel),
      mode,
      noErase: Boolean(parsed.values["no-erase"]),
      noNormalize: Boolean(parsed.values["no-normalize"]),
      verify: Boolean(parsed.values.verify),
    };
  }

  const parsed = parseArgs({
    args: subArgv,
    options: {
      channel: { type: "string" },
    },
    allowPositionals: true,
    strict: true,
  });
  if (parsed.positionals.length !== 1) {
    throw new Error("download requires exactly one output WAV path");
  }
  return {
    help: false,
    port,
    baud,
    cmd: "download",
    wav: parsed.positionals[0],
    channel: parseChannel(parsed.values.channel),
  };
}

function samplesEqual(a: readonly number[], b: readonly number[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

export async function main(
  argv: readonly string[] = process.argv.slice(2),
  transportFactory: (port: string, baud: number) => CatTransport = (port, baud) =>
    new SerialCatTransport(port, baud),
): Promise<number> {
  let args: ParsedCliArgs;
  try {
    args = parseCliArgs(argv);
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`dvs-upload: ${msg}\n${USAGE}`);
    return 2;
  }

  if (args.help) {
    process.stdout.write(USAGE);
    return 0;
  }

  const transport = transportFactory(args.port, args.baud);
  try {
    const client = new Ds01Client(transport);
    if (args.cmd === "probe") {
      const st = await client.probe();
      process.stdout.write(
        `DS01 ready: dsp_stat=0x${hex4(st.dspStat)} stage=${st.dvsStage} ` +
          `mode=${st.uploadMode} ring=${st.ringCount} qfree=${st.qfree}\n`,
      );
      return 0;
    }
    if (args.cmd === "erase") {
      await client.probe();
      await client.erase(args.channel);
      process.stdout.write(`CH${args.channel} erased.\n`);
      return 0;
    }
    if (args.cmd === "upload") {
      const samples = loadWav12kMono(args.wav, {
        targetPeakDb: args.noNormalize ? null : -3.0,
      });
      const adpcm = await client.uploadSamples(args.channel, samples, {
        mode: args.mode,
        eraseFirst: !args.noErase,
      });
      process.stdout.write(
        `Uploaded ${samples.length} samples (${(samples.length / DVS_SAMPLE_RATE).toFixed(2)}s) ` +
          `to CH${args.channel} in ${args.mode} mode.\n`,
      );
      if (args.verify) {
        const { samples: rbSamples, rawBytes: rbRaw } = await client.downloadSamples(args.channel);
        const digest = createHash("sha256").update(rbRaw).digest("hex");
        process.stdout.write(
          `Readback CH${args.channel}: ${rbSamples.length} samples, sha256=${digest}\n`,
        );
        if (args.mode === "raw") {
          const expected = applyStockDvsSentinel(decodeImaAdpcm(adpcm));
          if (!samplesEqual(rbSamples, expected)) {
            process.stderr.write(
              `VERIFY MISMATCH: readback ${rbSamples.length} vs expected ${expected.length} samples\n`,
            );
            return 2;
          }
          process.stdout.write("Raw mode bit-exact verification PASSED.\n");
        }
      }
      return 0;
    }
    if (args.cmd === "download") {
      const { samples, rawBytes } = await client.downloadSamples(args.channel);
      writeWav12kMono(args.wav, samples);
      const digest = createHash("sha256").update(rawBytes).digest("hex");
      process.stdout.write(
        `Downloaded CH${args.channel}: ${samples.length} samples ` +
          `(${(samples.length / DVS_SAMPLE_RATE).toFixed(2)}s) -> ${args.wav} (sha256=${digest})\n`,
      );
      return 0;
    }
    return 1;
  } catch (err) {
    if (err instanceof Ds01InterruptedError) {
      process.stderr.write("dvs-upload: interrupted\n");
      return 130;
    }
    throw err;
  } finally {
    transport.close?.();
  }
}

if (import.meta.main) {
  process.exitCode = await main();
}
