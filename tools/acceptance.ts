/**
 * Ember-QUnit-style dual-MCU acceptance test harness for FT-891 firmware patches.
 *
 * Runs real compiled H8SX patches on the full dual-MCU simulator (`ft891-sim-napi`)
 * with sub-millisecond snapshot/restore isolation between tests.
 *
 * No Yaesu firmware is bundled or committed in this repository; operators pass
 * their own official `FT-891_Firmware_Update_2022_12.zip` (or pre-decoded
 * `AH065_M_V0110.bin` + `AH065_P_V0101.bin`) via CLI flags or environment variables:
 *
 *   mise -E h8 run test-acceptance --zip /path/to/FT-891_Firmware_Update_2022_12.zip
 *   FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance eco-dim
 */

import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  closeSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { availableParallelism, homedir, tmpdir } from "node:os";
import { basename, dirname, join, relative, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { inflateRawSync } from "node:zlib";
import {
  AcceptanceContractMonitor,
  buildComposedContractPlan,
  ContractFailure,
  createObservedSim,
  parseAssertContracts,
  verifyRadioSimObserverSupport,
  type AcceptanceContractName,
  type ContractOverlaySpec,
  type ObservedRadioSim,
} from "./acceptance-contracts.ts";
import {
  bytesEqual,
  bytesToHex,
  composeDspDat,
  decodeDspL2Image,
  DSP_TWO_SECTOR_CEILING,
  hexToBytes,
  linkDspTarget,
  parseDspDat,
  type DspPatchDocumentInput,
} from "./c674x/index.ts";
import {
  binutilsDir,
  linkTarget,
  loadProfile,
  patchDocument,
  PROFILE_PATH,
  readSpec,
  ROOT,
  toDspTargetSpec,
  type Region,
} from "./patchbuild.ts";
import {
  createRadioSimModule,
  FLASH_SIZE,
  LCD_FB_SIZE,
  LCD_HEIGHT,
  LCD_WIDTH,
  pokeMainRam as pokeMainRamHelper,
  type DspSummary,
  type KeyId,
  type MetersOptions,
  type RadioSimLike,
  type RadioSimModule,
} from "./radiosim.ts";
import {
  countLitPixels,
  diffLcd,
  renderLcdPng,
  renderLcdStripPng,
  writeLcdPng,
  writeLcdStripPng,
  type JsLcdPngOptions,
  type JsLcdStripFrame,
  type JsLcdStripOptions,
  type LcdStripLayout,
  type LcdTheme,
} from "@rwjblue/ft891-sim/testing";
import { parseToml } from "./toml.ts";

export {
  ContractFailure,
  countLitPixels,
  diffLcd,
  FLASH_SIZE,
  LCD_FB_SIZE,
  LCD_HEIGHT as LCD_H,
  LCD_WIDTH as LCD_W,
  renderLcdPng,
  renderLcdStripPng,
  writeLcdPng,
  writeLcdStripPng,
};
export type {
  ContractOverlaySpec,
  DspSummary,
  JsLcdPngOptions,
  JsLcdStripFrame,
  JsLcdStripOptions,
  KeyId,
  LcdStripLayout,
  LcdTheme,
  MetersOptions,
  RadioSimLike,
  RadioSimModule,
};

export const SCREENSHOTS_DIR = join(ROOT, "docs", "screenshots");
const SCREENSHOT_NAME_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

export interface CaptureScreenshotOptions {
  readonly fb?: Uint8Array;
  readonly theme?: LcdTheme;
  readonly scale?: number;
  readonly bezel?: boolean;
  readonly label?: string;
  readonly outDir?: string;
  readonly forceWrite?: boolean;
}

export interface ScreenshotStripFrame {
  readonly fb: Uint8Array;
  readonly label?: string;
  readonly theme?: LcdTheme;
}

export interface CaptureScreenshotStripOptions {
  readonly theme?: LcdTheme;
  readonly scale?: number;
  readonly bezel?: boolean;
  readonly layout?: LcdStripLayout;
  readonly gap?: number;
  readonly outDir?: string;
  readonly forceWrite?: boolean;
}

function resolveScreenshotPath(name: string, outDir: string): string {
  const trimmed = name.trim();
  const stem = trimmed.endsWith(".png") ? trimmed.slice(0, -4) : trimmed;
  if (!stem || !SCREENSHOT_NAME_RE.test(stem) || stem.includes("..")) {
    throw new Error(`invalid screenshot name ${JSON.stringify(name)}`);
  }
  return join(outDir, `${stem}.png`);
}

function assertValidScreenshotFramebuffer(fb: Uint8Array, context: string): void {
  assert.ok(
    fb instanceof Uint8Array && fb.length === LCD_FB_SIZE,
    `${context}: expected ${LCD_FB_SIZE}-byte LCD framebuffer, got ${fb instanceof Uint8Array ? fb.length : typeof fb}`,
  );
  const lit = countLitPixels(fb);
  assert.ok(lit > 0, `${context}: expected non-empty LCD framebuffer (0 lit pixels)`);
}

export const FLASH_PIN_PATH = join(ROOT, "data", "891flash.toml");
const FLASH_PIN_REPO = "rwjblue/891flash";
const FLASH_PIN_TOP_KEYS = new Set(["repo", "revision", "recommended", "patches"]);
const FLASH_PIN_PATCH_KEYS = new Set(["file", "version", "sha256"]);
const FLASH_PIN_REV_RE = /^[0-9a-f]{40}$/;
const FLASH_PIN_ID_RE = /^[a-z0-9_-]+$/;
const FLASH_PIN_FILE_RE = /^ft891_[a-z0-9_-]+\.patch\.json$/;
const FLASH_PIN_VERSION_RE = /^\d+\.\d+(?:\.\d+)?$/;
const FLASH_PIN_SHA256_RE = /^[0-9a-f]{64}$/;

export interface FlashPinPatchEntry {
  readonly file: string;
  readonly version: string;
  readonly sha256: string;
}

export interface FlashPinData {
  readonly repo: string;
  readonly revision: string;
  readonly recommended: readonly string[];
  readonly patches: Readonly<Record<string, FlashPinPatchEntry>>;
}

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

function expandHome(raw: string): string {
  if (raw === "~") return homedir();
  if (raw.startsWith("~/") || raw.startsWith("~\\")) return join(homedir(), raw.slice(2));
  return raw;
}

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** Load and validate `data/891flash.toml`. */
export function loadFlashPin(path: string = FLASH_PIN_PATH): FlashPinData {
  const raw = parseToml(readFileSync(path, "utf8"));
  if (!isPlainObject(raw)) {
    throw new Error(`${path}: expected TOML table`);
  }
  const keys = Object.keys(raw);
  const missingTop = [...FLASH_PIN_TOP_KEYS].filter(k => !Object.hasOwn(raw, k)).sort(cmpAscii);
  const extraTop = keys.filter(k => !FLASH_PIN_TOP_KEYS.has(k)).sort(cmpAscii);
  if (missingTop.length > 0) {
    throw new Error(`${path}: missing required keys: ${missingTop.join(", ")}`);
  }
  if (extraTop.length > 0) {
    throw new Error(`${path}: unexpected keys: ${extraTop.join(", ")}`);
  }

  const repo = raw.repo;
  if (repo !== FLASH_PIN_REPO) {
    throw new Error(`${path}: repo must be ${JSON.stringify(FLASH_PIN_REPO)}, got ${JSON.stringify(repo)}`);
  }

  const revision = raw.revision;
  if (typeof revision !== "string" || !FLASH_PIN_REV_RE.test(revision)) {
    throw new Error(
      `${path}: revision must be a 40-char lowercase hex commit SHA, got ${JSON.stringify(revision)}`,
    );
  }

  const patchesRaw = raw.patches;
  if (!isPlainObject(patchesRaw) || Object.keys(patchesRaw).length === 0) {
    throw new Error(`${path}: [patches] must be a non-empty table`);
  }

  const patches: Record<string, FlashPinPatchEntry> = {};
  const seenFiles = new Set<string>();
  for (const [patchId, entry] of Object.entries(patchesRaw)) {
    if (!FLASH_PIN_ID_RE.test(patchId) || patchId.startsWith("ft891_")) {
      throw new Error(
        `${path}: invalid patch ID ${JSON.stringify(patchId)} (expected catalog ID without 'ft891_' prefix)`,
      );
    }
    if (!isPlainObject(entry)) {
      throw new Error(`${path}: [patches.${patchId}] must be a table`);
    }
    const missingKeys = [...FLASH_PIN_PATCH_KEYS]
      .filter(k => !Object.hasOwn(entry, k))
      .sort(cmpAscii);
    const extraKeys = Object.keys(entry)
      .filter(k => !FLASH_PIN_PATCH_KEYS.has(k))
      .sort(cmpAscii);
    if (missingKeys.length > 0) {
      throw new Error(`${path}: [patches.${patchId}] missing keys: ${missingKeys.join(", ")}`);
    }
    if (extraKeys.length > 0) {
      throw new Error(`${path}: [patches.${patchId}] unexpected keys: ${extraKeys.join(", ")}`);
    }

    const filename = entry.file;
    if (typeof filename !== "string" || !FLASH_PIN_FILE_RE.test(filename)) {
      throw new Error(
        `${path}: [patches.${patchId}].file must match ^ft891_[a-z0-9_-]+\\.patch\\.json$, got ${JSON.stringify(filename)}`,
      );
    }
    if (seenFiles.has(filename)) {
      throw new Error(`${path}: duplicate patch file ${JSON.stringify(filename)} in [patches.${patchId}]`);
    }
    seenFiles.add(filename);

    const version = entry.version;
    if (typeof version !== "string" || !FLASH_PIN_VERSION_RE.test(version)) {
      throw new Error(
        `${path}: [patches.${patchId}].version must match ^\\d+\\.\\d+(?:\\.\\d+)?$, got ${JSON.stringify(version)}`,
      );
    }

    const sha256 = entry.sha256;
    if (typeof sha256 !== "string" || !FLASH_PIN_SHA256_RE.test(sha256)) {
      throw new Error(
        `${path}: [patches.${patchId}].sha256 must be 64 lowercase hex chars, got ${JSON.stringify(sha256)}`,
      );
    }

    patches[patchId] = { file: filename, version, sha256 };
  }

  const recommendedRaw = raw.recommended;
  if (!Array.isArray(recommendedRaw) || recommendedRaw.length === 0) {
    throw new Error(`${path}: recommended must be a non-empty array of patch IDs`);
  }
  const seenRec = new Set<string>();
  const recommended: string[] = [];
  for (const item of recommendedRaw) {
    if (typeof item !== "string" || !Object.hasOwn(patches, item)) {
      throw new Error(
        `${path}: recommended entry ${JSON.stringify(item)} must reference a key in [patches]`,
      );
    }
    if (seenRec.has(item)) {
      throw new Error(`${path}: duplicate recommended entry ${JSON.stringify(item)}`);
    }
    seenRec.add(item);
    recommended.push(item);
  }

  return { repo, revision, recommended, patches };
}

export const FLASH_PIN: FlashPinData = loadFlashPin();
export const FLASH_REVISION = FLASH_PIN.revision;
export const UPSTREAM_PATCHES = FLASH_PIN.patches;
export const UPSTREAM_PATCHES_BY_FILE: Readonly<
  Record<string, FlashPinPatchEntry & { readonly id: string }>
> = Object.fromEntries(
  Object.entries(UPSTREAM_PATCHES).map(([id, entry]) => [entry.file, { id, ...entry }]),
);
export const UPSTREAM_RECOMMENDED: readonly string[] = FLASH_PIN.recommended.map(id =>
  UPSTREAM_PATCHES[id].file.replace(/\.patch\.json$/, ""),
);

// Clean-room 43-byte additive cipher table for Yaesu FT-891 .SFL files.
export const SFL_CIPHER_TABLE: readonly number[] = [
  0x1e, 0x27, 0x1b, 0x12, 0x11, 0x16, 0x19, 0x17, 0x24, 0x25, 0x29, 0x1c, 0x0d, 0x0b, 0x06,
  0x04, 0x03, 0x01, 0x02, 0x05, 0x07, 0x0c, 0x0e, 0x0f, 0x18, 0x1d, 0x20, 0x22, 0x2a, 0x2b,
  0x08, 0x09, 0x0a, 0x10, 0x13, 0x14, 0x15, 0x1a, 0x1f, 0x21, 0x28, 0x23, 0x26,
];

// Stock MAIN 01-10 RAM addresses.
export const MAIN_RADIO_MODE_FLAGS = 0xff2023;
export const MAIN_CW_EDIT_LIST_FLAGS = 0xff2024;
export const MAIN_PANEL_POPUP_FLAGS = 0xff2031;
export const MAIN_PANEL_LIST_FLAGS = 0xff2032;
export const MAIN_PANEL_SPECIAL_FLAGS = 0xff2045;
export const MAIN_TX_RX_SEQ_STATE = 0xff23fc;
export const MAIN_SOFTKEY_FOCUS_TIMER = 0xff247a;
export const MAIN_OP_PAYLOAD_BASE = 0xff2494;
export const MAIN_MENU_SELECTED_INDEX = 0xff8cd6;
export const MAIN_SOFT_KEY_ASSIGNMENTS = 0xff8cee;

// Operating-screen 0x20 payload field offsets (identical on MAIN 0xFF2494 and PANEL 0xFF295B).
export const PANEL_OP_PAYLOAD_BASE = 0xff295b;
export const OP_OFF_VFO_MEM_KIND = 0;
export const OP_OFF_OVERLAY_FLAGS = 7;
export const OP_OFF_METER_MODE = 12;
export const OP_OFF_METER_VALUE = 13;
export const OP_OFF_SUB_FREQ_FLAGS = 36;
export const OP_OFF_SUB_TEXT_LINE = 41; // 15 ASCII bytes
export const OP_OFF_SOFTKEY_0 = 100; // 4 x 6 bytes (100..123)
export const OP_OFF_TOAST_CENTER = 124; // 28 ASCII bytes (14 + 14)
export const OP_OFF_DUAL_TX_MODE = 168; // dual-tx-meter wire byte 0
export const OP_OFF_DUAL_TX_BAR = 169; // dual-tx-meter wire byte 1

export const METER_NAMES: Readonly<Record<number, string>> = {
  0x00: "NONE",
  0x80: "PO",
  0x81: "ALC",
  0x82: "SWR",
  0x83: "COMP",
  0x84: "ID",
};
export const METER_IDS: Readonly<Record<string, number>> = Object.fromEntries(
  Object.entries(METER_NAMES).map(([k, v]) => [v, Number(k)]),
);

export const SHIFT_LABELS_PATH = join(ROOT, "patches", "menu-favorites", "shift-labels.toml");

export class AcceptanceConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AcceptanceConfigError";
  }
}

export class SkipTestError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SkipTestError";
  }
}

export interface SoftKey {
  readonly label: string;
  readonly inverted: boolean;
  readonly blinking: boolean;
  readonly rawAttr: number;
}

export interface MenuState {
  readonly open: boolean;
  readonly editing: boolean;
  readonly index: number;
  readonly menuId: string | null;
}

export interface DualTxMeterState {
  readonly primaryModeByte: number;
  readonly primaryBar: number;
  readonly mainSecondaryMode: number;
  readonly mainSecondaryBar: number;
  readonly panelSecondaryMode: number;
  readonly panelSecondaryBar: number;
  readonly mainSecondaryName: string;
  readonly panelSecondaryName: string;
}

// --- Pure-TS ZIP reader (zero external dependencies) ---

export interface ZipEntry {
  readonly name: string;
  readonly isDir: boolean;
  readonly data: Uint8Array;
}

export function readZipEntries(raw: Uint8Array): ZipEntry[] {
  const buf = Buffer.from(raw.buffer, raw.byteOffset, raw.byteLength);
  // Locate End of Central Directory (EOCD) signature 0x06054b50 from the end.
  const minEocd = Math.max(0, buf.length - 65557);
  let eocdPos = -1;
  for (let i = buf.length - 22; i >= minEocd; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocdPos = i;
      break;
    }
  }
  if (eocdPos < 0) {
    throw new Error("invalid ZIP archive: End of Central Directory not found");
  }
  const cdCount = buf.readUInt16LE(eocdPos + 10);
  const cdSize = buf.readUInt32LE(eocdPos + 12);
  const cdOffset = buf.readUInt32LE(eocdPos + 16);
  if (cdOffset + cdSize > buf.length) {
    throw new Error("invalid ZIP archive: central directory out of bounds");
  }

  const entries: ZipEntry[] = [];
  let pos = cdOffset;
  for (let idx = 0; idx < cdCount; idx++) {
    if (pos + 46 > buf.length || buf.readUInt32LE(pos) !== 0x02014b50) {
      throw new Error(`invalid ZIP central directory header at entry ${idx}`);
    }
    const method = buf.readUInt16LE(pos + 10);
    const compSize = buf.readUInt32LE(pos + 20);
    const uncompSize = buf.readUInt32LE(pos + 24);
    const nameLen = buf.readUInt16LE(pos + 28);
    const extraLen = buf.readUInt16LE(pos + 30);
    const commentLen = buf.readUInt16LE(pos + 32);
    const localHeaderOff = buf.readUInt32LE(pos + 42);
    const name = buf.subarray(pos + 46, pos + 46 + nameLen).toString("utf8");
    pos += 46 + nameLen + extraLen + commentLen;

    const entryIsDir = name.endsWith("/");
    if (entryIsDir) {
      entries.push({ name, isDir: true, data: new Uint8Array(0) });
      continue;
    }

    if (localHeaderOff + 30 > buf.length || buf.readUInt32LE(localHeaderOff) !== 0x04034b50) {
      throw new Error(`invalid ZIP local file header for ${name}`);
    }
    const localNameLen = buf.readUInt16LE(localHeaderOff + 26);
    const localExtraLen = buf.readUInt16LE(localHeaderOff + 28);
    const dataStart = localHeaderOff + 30 + localNameLen + localExtraLen;
    if (dataStart + compSize > buf.length) {
      throw new Error(`truncated ZIP entry data for ${name}`);
    }
    const compressed = buf.subarray(dataStart, dataStart + compSize);
    let data: Uint8Array;
    if (method === 0) {
      data = Uint8Array.from(compressed);
    } else if (method === 8) {
      const inflated = inflateRawSync(compressed);
      data = new Uint8Array(inflated.buffer, inflated.byteOffset, inflated.byteLength);
    } else {
      throw new Error(`unsupported ZIP compression method ${method} for ${name}`);
    }
    if (data.length !== uncompSize) {
      throw new Error(
        `ZIP entry ${name}: uncompressed size mismatch (${data.length} != ${uncompSize})`,
      );
    }
    entries.push({ name, isDir: false, data });
  }
  return entries;
}

// --- S-Record & .SFL decoding ---

function parseSrec(rec: string): readonly ["skip" | "end" | "data", number, Uint8Array] {
  if (rec.length < 4 || rec[0] !== "S") {
    throw new Error("invalid S-record header");
  }
  const rtype = rec[1];
  const countHex = rec.slice(2, 4);
  if (!/^[0-9a-fA-F]{2}$/.test(countHex)) {
    throw new Error(`invalid S${rtype} byte count`);
  }
  const count = Number.parseInt(countHex, 16);
  if (count < 2 || rec.length < 4 + count * 2) {
    throw new Error(`truncated S${rtype} record`);
  }
  const hexBody = rec.slice(4, 4 + count * 2);
  if (!/^[0-9a-fA-F]+$/.test(hexBody)) {
    throw new Error(`invalid hex in S${rtype} record`);
  }
  const raw = hexToBytes(hexBody);
  let sum = count;
  for (let i = 0; i < raw.length; i++) sum += raw[i];
  if ((sum & 0xff) !== 0xff) {
    throw new Error(`bad checksum in S${rtype} record`);
  }
  if (rtype === "0") return ["skip", 0, new Uint8Array(0)];
  if (rtype === "7" || rtype === "8" || rtype === "9") return ["end", 0, new Uint8Array(0)];
  const addrLen = rtype === "1" ? 2 : rtype === "2" ? 3 : rtype === "3" ? 4 : null;
  if (addrLen === null) return ["skip", 0, new Uint8Array(0)];
  const dataLen = count - addrLen - 1;
  if (dataLen < 0) throw new Error(`invalid S${rtype} data length`);
  let addr = 0;
  for (let i = 0; i < addrLen; i++) {
    addr = addr * 256 + raw[i];
  }
  return ["data", addr, raw.subarray(addrLen, addrLen + dataLen)];
}

/** Decode a Yaesu FT-891 `.SFL` stream into a raw 384 KiB flash image. */
export function decodeSfl(raw: Uint8Array, options: { flashSize?: number } = {}): Uint8Array {
  const flashSize = options.flashSize ?? FLASH_SIZE;
  const image = new Uint8Array(flashSize).fill(0xff);
  let ctr = 0;
  let vsSeen = false;
  let dataRecords = 0;
  const tableLen = SFL_CIPHER_TABLE.length;

  // Split raw bytes on \r\n, \n, or \r (matching Python bytes.splitlines()).
  let pos = 0;
  while (pos < raw.length) {
    let lineEnd = pos;
    while (lineEnd < raw.length && raw[lineEnd] !== 0x0a && raw[lineEnd] !== 0x0d) {
      lineEnd++;
    }
    const line = raw.subarray(pos, lineEnd);
    pos = lineEnd;
    if (pos < raw.length) {
      if (raw[pos] === 0x0d && pos + 1 < raw.length && raw[pos + 1] === 0x0a) pos += 2;
      else pos += 1;
    }

    if (line.length === 0 || line[0] === 0x3b /* ';' */) continue;
    let prefix: string;
    let enc: Uint8Array;
    if (line.length >= 2 && line[0] === 0x56 /* 'V' */ && line[1] === 0x53 /* 'S' */) {
      vsSeen = true;
      prefix = "S0";
      enc = line.subarray(2);
    } else if (!vsSeen) {
      continue;
    } else {
      prefix = "";
      enc = line;
    }

    let decoded = prefix;
    for (let i = 0; i < enc.length; i++) {
      const plain = (enc[i] - SFL_CIPHER_TABLE[ctr]) & 0xff;
      ctr = (ctr + 1) % tableLen;
      decoded += String.fromCharCode(plain);
    }
    const [kind, addr, data] = parseSrec(decoded);
    if (kind === "end") {
      if (dataRecords === 0) throw new Error("SFL ended before any firmware data records");
      return image;
    }
    if (kind === "data") {
      dataRecords += 1;
      if (addr < flashSize) {
        const end = Math.min(addr + data.length, flashSize);
        image.set(data.subarray(0, end - addr), addr);
      }
    }
  }

  if (!vsSeen) throw new Error("no VS record found — not a valid Yaesu .SFL file");
  if (dataRecords === 0) throw new Error("SFL contained no firmware data records");
  return image;
}

function decodeFirmwareBytes(raw: Uint8Array, filename = ""): Uint8Array {
  if (raw.length === FLASH_SIZE && !filename.toLowerCase().endsWith(".sfl")) {
    return raw;
  }
  return decodeSfl(raw);
}

function verifyBoardImage(
  data: Uint8Array,
  expectedSize: number,
  expectedSha256: string,
  label: string,
): Uint8Array {
  if (data.length !== expectedSize) {
    throw new Error(`${label}: expected ${expectedSize} bytes, got ${data.length} bytes`);
  }
  const digest = sha256Hex(data);
  if (digest !== expectedSha256) {
    throw new Error(
      `${label}: SHA-256 mismatch (got ${digest.slice(0, 12)}..., expected ${expectedSha256.slice(0, 12)}...)`,
    );
  }
  return data;
}

/** Load and SHA-256-verify stock MAIN 01-10 and PANEL 01-01 flash images. */
export function loadStockImages(options: {
  zipPath?: string | null;
  mainPath?: string | null;
  panelPath?: string | null;
  profilePath?: string;
} = {}): readonly [Uint8Array, Uint8Array] {
  const { zipPath = null, mainPath = null, panelPath = null, profilePath = PROFILE_PATH } = options;
  const profile = loadProfile(profilePath);
  const byBoard = Object.fromEntries(profile.component.map(c => [c.board.toLowerCase(), c]));
  const mainMeta = byBoard.main;
  const panelMeta = byBoard.panel;

  if (zipPath !== null) {
    if (!isFile(zipPath)) {
      throw new AcceptanceConfigError(`stock firmware zip not found: ${zipPath}`);
    }
    let mainRaw: Uint8Array | null = null;
    let panelRaw: Uint8Array | null = null;
    for (const entry of readZipEntries(readFileSync(zipPath))) {
      if (entry.isDir) continue;
      const base = basename(entry.name).toUpperCase();
      if (base === "AH065_M_V0110.SFL") mainRaw = entry.data;
      else if (base === "AH065_P_V0101.SFL") panelRaw = entry.data;
    }
    if (mainRaw === null || panelRaw === null) {
      throw new Error(
        `${zipPath}: archive must contain AH065_M_V0110.SFL and AH065_P_V0101.SFL`,
      );
    }
    const mainImg = verifyBoardImage(
      decodeSfl(mainRaw),
      mainMeta.decoded_bytes!,
      mainMeta.decoded_sha256!,
      "MAIN 01-10 (from zip)",
    );
    const panelImg = verifyBoardImage(
      decodeSfl(panelRaw),
      panelMeta.decoded_bytes!,
      panelMeta.decoded_sha256!,
      "PANEL 01-01 (from zip)",
    );
    return [mainImg, panelImg];
  }

  if (mainPath !== null && panelPath !== null) {
    if (!isFile(mainPath)) {
      throw new AcceptanceConfigError(`MAIN firmware file not found: ${mainPath}`);
    }
    if (!isFile(panelPath)) {
      throw new AcceptanceConfigError(`PANEL firmware file not found: ${panelPath}`);
    }
    const mainImg = verifyBoardImage(
      decodeFirmwareBytes(readFileSync(mainPath), basename(mainPath)),
      mainMeta.decoded_bytes!,
      mainMeta.decoded_sha256!,
      mainPath,
    );
    const panelImg = verifyBoardImage(
      decodeFirmwareBytes(readFileSync(panelPath), basename(panelPath)),
      panelMeta.decoded_bytes!,
      panelMeta.decoded_sha256!,
      panelPath,
    );
    return [mainImg, panelImg];
  }

  throw new AcceptanceConfigError(
    "No stock FT-891 firmware configured. Pass --zip /path/to/FT-891_Firmware_Update_2022_12.zip " +
      "(or --main ... --panel ...), or set FT891_STOCK_ZIP (or FT891_MAIN_BIN + FT891_PANEL_BIN).",
  );
}

/** Load and SHA-256-verify stock DSP 02-05 (`AH065_V0205.dat`) if available. */
export function loadStockDspDat(options: {
  zipPath?: string | null;
  dspPath?: string | null;
  profilePath?: string;
} = {}): Uint8Array | null {
  const { zipPath = null, dspPath = null, profilePath = PROFILE_PATH } = options;
  const profile = loadProfile(profilePath);
  const byBoard = Object.fromEntries(profile.component.map(c => [c.board.toLowerCase(), c]));
  const dspMeta = byBoard.dsp;

  if (dspPath !== null) {
    if (!isFile(dspPath)) {
      throw new AcceptanceConfigError(`DSP firmware file not found: ${dspPath}`);
    }
    return verifyBoardImage(readFileSync(dspPath), dspMeta.bytes, dspMeta.sha256, dspPath);
  }

  if (zipPath !== null) {
    if (!isFile(zipPath)) {
      throw new AcceptanceConfigError(`stock firmware zip not found: ${zipPath}`);
    }
    let dspRaw: Uint8Array | null = null;
    for (const entry of readZipEntries(readFileSync(zipPath))) {
      if (entry.isDir) continue;
      if (basename(entry.name).toUpperCase() === dspMeta.name.toUpperCase()) {
        dspRaw = entry.data;
        break;
      }
    }
    if (dspRaw === null) {
      throw new Error(`${zipPath}: archive missing ${dspMeta.name}`);
    }
    return verifyBoardImage(dspRaw, dspMeta.bytes, dspMeta.sha256, "DSP 02-05 (from zip)");
  }

  return null;
}

/** Verify solo and ft891_scope-stacked `.dat` composition for a local DSP patch. */
export function verifyDspPatchComposition(
  patchName: string,
  stockDat: Uint8Array,
  options: {
    scopePatchPath?: string | null;
    rootDir?: string;
    profile?: ReturnType<typeof loadProfile>;
  } = {},
): Record<string, unknown> {
  const rootDir = options.rootDir ?? ROOT;
  const specPath = join(rootDir, "patches", patchName, "patch.toml");
  const spec = readSpec(specPath, { profile: options.profile });
  if (!Object.hasOwn(spec.targets, "dsp")) {
    throw new Error(`${patchName}: patch has no [target.dsp]`);
  }
  const dspSpec = { ...spec, targets: { dsp: spec.targets.dsp } };
  const linked = linkDspTarget(toDspTargetSpec(dspSpec.targets.dsp), dspSpec.root);
  const soloDoc = patchDocument(
    dspSpec,
    { dsp: linked.regions },
    { dsp: stockDat },
    { stackable: false },
  );
  const stackDoc = patchDocument(
    dspSpec,
    { dsp: linked.regions },
    { dsp: stockDat },
    { stackable: true },
  );
  const soloDat = composeDspDat(stockDat, [stackDoc as unknown as DspPatchDocumentInput]);
  const soloTable = parseDspDat(soloDat);
  const soloSha = sha256Hex(soloDat);
  if (soloSha !== soloDoc.targets.dsp.result_sha256) {
    throw new Error(`${patchName}: solo composed .dat SHA-256 mismatch`);
  }

  const conflictsWithScope = spec.conflicts.includes("scope");
  const summary: Record<string, unknown> = {
    patch: patchName,
    solo_bytes: soloDat.length,
    solo_sections: soloTable.sections.length,
    solo_sha256: soloSha,
    conflicts_with_scope: conflictsWithScope,
  };

  if (options.scopePatchPath && !conflictsWithScope) {
    const scopeDoc = JSON.parse(
      readFileSync(options.scopePatchPath, "utf8"),
    ) as DspPatchDocumentInput & { targets: { dsp: { result_sha256?: string } } };
    const scopeSolo = composeDspDat(stockDat, [scopeDoc]);
    const expectedScopeSha = scopeDoc.targets?.dsp?.result_sha256;
    if (expectedScopeSha && sha256Hex(scopeSolo) !== expectedScopeSha) {
      throw new Error("ft891_scope solo lift SHA-256 mismatch");
    }

    const abDat = composeDspDat(stockDat, [scopeDoc, stackDoc as unknown as DspPatchDocumentInput]);
    const baDat = composeDspDat(stockDat, [stackDoc as unknown as DspPatchDocumentInput, scopeDoc]);
    if (abDat.length > DSP_TWO_SECTOR_CEILING || baDat.length > DSP_TWO_SECTOR_CEILING) {
      throw new Error(
        `${patchName}: stacked .dat exceeds ${DSP_TWO_SECTOR_CEILING}-byte 2-sector ceiling`,
      );
    }
    const [, abL2] = decodeDspL2Image(abDat);
    const [, baL2] = decodeDspL2Image(baDat);
    if (!bytesEqual(abL2, baL2)) {
      throw new Error(
        `${patchName}: ft891_scope + ${patchName} and ${patchName} + ft891_scope produced different L2 images`,
      );
    }
    summary.stacked_scope_first_bytes = abDat.length;
    summary.stacked_patch_first_bytes = baDat.length;
    summary.stacked_l2_sha256 = sha256Hex(abL2);
  }

  return summary;
}

// --- Display & payload decoders ---

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

/** Decode the 4 bottom soft-key boxes from a 0x20 operating payload buffer. */
export function decodeSoftkeys(payload: Uint8Array): SoftKey[] {
  const out: SoftKey[] = [];
  for (let slot = 0; slot < 4; slot++) {
    const off = OP_OFF_SOFTKEY_0 + slot * 6;
    const attr = payload[off];
    const length = Math.min(attr & 0x07, 5);
    const label = decodeAsciiReplace(payload.subarray(off + 1, off + 1 + length)).trim();
    out.push({
      label,
      inverted: Boolean(attr & 0x80),
      blinking: Boolean(attr & 0x40),
      rawAttr: attr,
    });
  }
  return out;
}

/** Decode the 15-char Page 4 sub-display text line if enabled. */
export function decodeSubLine(payload: Uint8Array): string | null {
  if ((payload[OP_OFF_SUB_FREQ_FLAGS] & 0x01) === 0) return null;
  return decodeAsciiReplace(
    payload.subarray(OP_OFF_SUB_TEXT_LINE, OP_OFF_SUB_TEXT_LINE + 15),
  ).trimEnd();
}

/** Decode the 28-character center toast buffer (lines 1 + 2). */
export function decodeToastText(payload: Uint8Array): string {
  const raw = payload.subarray(OP_OFF_TOAST_CENTER, OP_OFF_TOAST_CENTER + 28);
  let out = "";
  for (let i = 0; i < raw.length; i++) {
    const b = raw[i];
    out += b === 0 ? " " : b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out.trim();
}

/** Return `[menuId -> index, index -> menuId]` from `shift-labels.toml`. */
export function loadMenuIdTables(
  path: string = SHIFT_LABELS_PATH,
): readonly [Map<string, number>, Map<number, string>] {
  const data = parseToml(readFileSync(path, "utf8"));
  const menus = data.menu as Array<{ id: string }>;
  const idToIndex = new Map<string, number>();
  const indexToId = new Map<number, string>();
  for (let idx = 0; idx < menus.length; idx++) {
    const mid = String(menus[idx].id);
    idToIndex.set(mid, idx);
    indexToId.set(idx, mid);
  }
  return [idToIndex, indexToId];
}

/** Count differing pixels between two 160x48 framebuffers (optional `[x, y, w, h]` box). */
export function lcdRegionDiffCount(
  fbA: Uint8Array,
  fbB: Uint8Array,
  options: { region?: readonly [number, number, number, number] | null } = {},
): number {
  if (fbA.length !== LCD_FB_SIZE || fbB.length !== LCD_FB_SIZE) {
    throw new Error(`expected ${LCD_FB_SIZE}-byte LCD framebuffers`);
  }
  return diffLcd(fbA, fbB, options.region ?? null);
}

// --- Companion repo discovery & upstream patch verification ---

/** Locate the sibling `rwjblue/ft-891-firmware-study` checkout. */
export function discoverStudyDir(explicit?: string | null): string {
  const candidates: string[] = [];
  if (explicit) candidates.push(expandHome(explicit));
  if (process.env.FT891_STUDY_DIR) candidates.push(expandHome(process.env.FT891_STUDY_DIR));
  candidates.push(join(dirname(ROOT), "ft-891-firmware-study"));
  candidates.push(join(homedir(), "src", "github", "rwjblue", "ft-891-firmware-study"));
  for (const cand of candidates) {
    if (
      isFile(join(cand, "data", "ft891-sim.toml")) ||
      isFile(join(cand, "tools", "radiosim.ts")) ||
      isFile(join(cand, "ft891study", "radiosim.py"))
    ) {
      return realpathSync(cand);
    }
  }
  throw new AcceptanceConfigError(
    "Could not locate ft-891-firmware-study (needed for RadioSim / firmware distributions). " +
      "Pass --study-dir /path/to/ft-891-firmware-study or set FT891_STUDY_DIR.",
  );
}

/** Locate the `891flash` patches directory (never falls back when explicitly configured). */
export function discoverFlashPatchesDir(explicit?: string | null): string | null {
  const configured = explicit || process.env.FT891_FLASH_DIR || null;
  const roots = configured
    ? [resolve(expandHome(configured))]
    : [join(dirname(ROOT), "891flash"), join(homedir(), "src", "github", "rwjblue", "891flash")];
  for (const root of roots) {
    for (const cand of [join(root, "patches"), root]) {
      if (isDir(cand) && readdirSync(cand).some(f => f.endsWith(".patch.json"))) {
        return realpathSync(cand);
      }
    }
  }
  if (configured) {
    throw new AcceptanceConfigError(
      `No 891flash patches in ${configured}; use rwjblue/891flash at ${FLASH_REVISION}`,
    );
  }
  return null;
}

/** Verify exact bytes and JSON version of a pinned upstream patch (fail closed). */
export function readUpstreamPatch(path: string, pin: FlashPinData = FLASH_PIN): Uint8Array {
  const revision = pin.revision;
  const byFile = new Map(Object.values(pin.patches).map(e => [e.file, e]));
  const name = basename(path);
  const entry = byFile.get(name);
  if (!entry) {
    throw new Error(
      `${path}: unpinned upstream patch ${JSON.stringify(name)}; pin it in data/891flash.toml at ${revision}`,
    );
  }
  const raw = readFileSync(path);
  if (sha256Hex(raw) !== entry.sha256) {
    throw new Error(`${path}: patch SHA-256 mismatch; use rwjblue/891flash at ${revision}`);
  }
  let doc: unknown;
  try {
    doc = JSON.parse(raw.toString("utf8"));
  } catch {
    throw new Error(`${path}: invalid upstream patch JSON`);
  }
  if (!isPlainObject(doc) || doc.version !== entry.version) {
    const gotVersion = isPlainObject(doc) ? doc.version : undefined;
    throw new Error(
      `${path}: patch version mismatch (got ${JSON.stringify(gotVersion)}, expected ${JSON.stringify(entry.version)}); use rwjblue/891flash at ${revision}`,
    );
  }
  return raw;
}

/** Verify every pinned upstream patch exists with matching SHA-256 and JSON version. */
export function verifyFlashPinDir(
  flashPatchesDir: string,
  pin: FlashPinData = FLASH_PIN,
): string[] {
  if (!isDir(flashPatchesDir)) {
    throw new Error(`891flash patches directory not found: ${flashPatchesDir}`);
  }
  const patchesDir = isDir(join(flashPatchesDir, "patches"))
    ? join(flashPatchesDir, "patches")
    : flashPatchesDir;
  const verified: string[] = [];
  for (const entry of Object.values(pin.patches)) {
    const patchPath = join(patchesDir, entry.file);
    if (!isFile(patchPath)) {
      throw new Error(
        `missing pinned upstream patch ${JSON.stringify(entry.file)} in ${patchesDir}; use rwjblue/891flash at ${pin.revision}`,
      );
    }
    readUpstreamPatch(patchPath, pin);
    verified.push(entry.file);
  }
  return verified;
}

// --- Patch image composition ---

export function applyRegionChecked(
  buf: Uint8Array,
  written: Uint8Array,
  region: Region,
  options: { board: string; owner: string },
): void {
  const { board, owner } = options;
  const start = region.address;
  const end = start + region.data.length;
  if (start < 0 || end > buf.length) {
    throw new Error(
      `${owner} (${board}): region 0x${start.toString(16)}..0x${end.toString(16)} out of range (0x${buf.length.toString(16)})`,
    );
  }
  for (let i = start; i < end; i++) {
    if (written[i] !== 0) {
      throw new Error(
        `${owner} (${board}): byte collision at 0x${i.toString(16)} with an earlier patch in stack`,
      );
    }
  }
  const original = buf.subarray(start, end);
  if (region.erased) {
    for (let i = 0; i < original.length; i++) {
      if (original[i] !== 0xff) {
        throw new Error(`${owner} (${board}): region 0x${start.toString(16)} is not erased (0xff)`);
      }
    }
  }
  if (region.expect !== null && !bytesEqual(original, region.expect)) {
    throw new Error(
      `${owner} (${board}): expect mismatch at 0x${start.toString(16)}: ` +
        `expected ${bytesToHex(region.expect)}, stock has ${bytesToHex(original)}`,
    );
  }
  buf.set(region.data, start);
  written.fill(1, start, end);
}

/** Bind every target in a JSON patch document to pristine stock bytes. */
export function patchRegions(
  doc: Record<string, unknown>,
  stock: Readonly<Record<string, Uint8Array>>,
  name: string,
): Record<string, Region[]> {
  const targets = doc.targets;
  if (!isPlainObject(targets) || Object.keys(targets).length === 0) {
    throw new Error(`${name}: missing patch targets`);
  }
  const out: Record<string, Region[]> = {};
  for (const [board, target] of Object.entries(targets)) {
    if (!Object.hasOwn(stock, board)) {
      throw new Error(`${name}: unexpected board ${JSON.stringify(board)}`);
    }
    if (
      !isPlainObject(target) ||
      !Array.isArray(target.regions) ||
      target.regions.length === 0 ||
      typeof target.base_size !== "number" ||
      !Number.isInteger(target.base_size) ||
      typeof target.base_sha256 !== "string"
    ) {
      throw new Error(`${name}: missing ${board} regions or stock fingerprint`);
    }
    verifyBoardImage(stock[board], target.base_size, target.base_sha256, `${name} (${board})`);
    const regions: Region[] = [];
    for (const row of target.regions as Array<Record<string, unknown>>) {
      const offRaw = row.offset;
      const addr =
        typeof offRaw === "string"
          ? Number.parseInt(offRaw, offRaw.startsWith("0x") || offRaw.startsWith("0X") ? 16 : 10)
          : Number(offRaw);
      const data = hexToBytes(String(row.hex ?? ""));
      if (data.length === 0) {
        throw new Error(`${name}: empty ${board} region at 0x${addr.toString(16)}`);
      }
      const expectHex = row.expect;
      const expect = typeof expectHex === "string" && expectHex.length > 0 ? hexToBytes(expectHex) : null;
      regions.push({ address: addr, data, erased: false, expect });
    }
    out[board] = regions;
  }
  return out;
}

function loadUpstreamPatchRegions(
  patchName: string,
  flashPatchesDir: string,
  stock: Readonly<Record<string, Uint8Array>>,
): Record<string, Region[]> {
  const filename = patchName.endsWith(".patch.json") ? patchName : `${patchName}.patch.json`;
  const path = join(flashPatchesDir, filename);
  if (!isFile(path)) {
    throw new Error(`upstream patch JSON not found: ${path}`);
  }
  const raw = readUpstreamPatch(path);
  const doc = JSON.parse(Buffer.from(raw).toString("utf8")) as Record<string, unknown>;
  return patchRegions(doc, stock, patchName);
}

// --- Portable cross-process file lock & atomic write ---

const sleepBuf = new Int32Array(new SharedArrayBuffer(4));

function sleepMsSync(ms: number): void {
  Atomics.wait(sleepBuf, 0, 0, ms);
}

function withCacheLock<T>(lockPath: string, fn: () => T): T {
  mkdirSync(dirname(lockPath), { recursive: true });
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
          // ignore
        }
      } else {
        sleepMsSync(20);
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

function atomicWriteBytes(path: string, data: Uint8Array): void {
  mkdirSync(dirname(path), { recursive: true });
  const tmp = join(dirname(path), `.${basename(path)}.${process.pid}.${randomBytes(4).toString("hex")}.tmp`);
  writeFileSync(tmp, data);
  renameSync(tmp, path);
}

// --- Firmware distribution snapshots ---

const DIST_FILE_RE = /^([1-9][0-9]*)\.json$/;

export interface DistributionStackSpec {
  readonly revision: number;
  readonly preset: string;
  readonly baselineLocalPatches: readonly string[];
  readonly localPatches: readonly string[];
  readonly upstreamPatches: readonly string[];
  readonly menuCode: Uint8Array;
  readonly verCode: Uint8Array;
  readonly vsReply: string;
}

/** Splice Distribution build-code templates inside a linked build-version image. */
export function fillBuildVersionSlots(
  main: Uint8Array,
  options: {
    menuCode: Uint8Array;
    verCode: Uint8Array;
    vsReply: string;
  },
): Uint8Array {
  const image = Uint8Array.from(main);
  const ascii = (s: string) => Uint8Array.from(Buffer.from(s, "ascii"));
  const padNull = (s: string, len: number) => {
    const out = new Uint8Array(len);
    const bytes = Buffer.from(s, "utf8");
    if (bytes.length > len) return bytes;
    out.set(bytes, 0);
    return out;
  };
  const slots: readonly (readonly [number, Uint8Array, Uint8Array])[] = [
    [0x43000, ascii("000-000000"), options.menuCode],
    [0x4300c, ascii("MAIN:000-000000+0000"), options.verCode],
    [0x43020, padNull("VS000-000000,0000,stock;", 128), padNull(options.vsReply, 128)],
  ];
  for (const [addr, template, value] of slots) {
    const slice = image.subarray(addr, addr + template.length);
    if (!bytesEqual(slice, template) || value.length !== template.length) {
      throw new Error(`unexpected build-version slot at 0x${addr.toString(16)}`);
    }
    image.set(value, addr);
  }
  return image;
}

function formatDistributionVsReply(
  revision: number,
  code: string,
  patchIds: readonly string[],
): string {
  const prefix = `VS2026-12-18,dist${String(revision).padStart(3, "0")},${code}`;
  if (patchIds.length === 0) return `${prefix};`;
  const full = `${prefix},${patchIds.join(",")};`;
  if (full.length <= 127) return full;
  const parts: string[] = [];
  for (const pid of patchIds) {
    const candidate = `${prefix},${[...parts, pid].join(",")},...;`;
    if (candidate.length > 127) break;
    parts.push(pid);
  }
  if (parts.length > 0) return `${prefix},${parts.join(",")},...;`;
  return `${prefix},...;`;
}

function dedupePreserve(items: readonly string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of items) {
    if (!seen.has(item)) {
      seen.add(item);
      out.push(item);
    }
  }
  return out;
}

/** Load the highest-revision JSON snapshot from `<studyDir>/data/firmware-distributions`. */
export function loadLatestDistribution(studyDir: string): Record<string, unknown> {
  const distDir = join(studyDir, "data", "firmware-distributions");
  if (!isDir(distDir)) {
    throw new AcceptanceConfigError(`missing firmware distributions directory: ${distDir}`);
  }
  const candidates: Array<[number, string]> = [];
  for (const name of readdirSync(distDir)) {
    const m = DIST_FILE_RE.exec(name);
    const full = join(distDir, name);
    if (m && isFile(full)) {
      candidates.push([Number.parseInt(m[1], 10), full]);
    }
  }
  if (candidates.length === 0) {
    throw new AcceptanceConfigError(
      `no numbered firmware distribution JSON files found in ${distDir}`,
    );
  }
  candidates.sort((a, b) => a[0] - b[0]);
  const [expectedRev, latestPath] = candidates[candidates.length - 1];
  const doc = JSON.parse(readFileSync(latestPath, "utf8")) as unknown;
  if (!isPlainObject(doc)) {
    throw new Error(`${latestPath}: distribution snapshot must be a JSON object`);
  }
  if (doc.revision !== expectedRev) {
    throw new Error(
      `${latestPath}: revision ${JSON.stringify(doc.revision)} does not match filename ${expectedRev}`,
    );
  }
  if (
    !isPlainObject(doc.firmware) ||
    !isPlainObject(doc.firmware.patches) ||
    !isPlainObject(doc.provenance)
  ) {
    throw new Error(
      `${latestPath}: distribution snapshot missing 'firmware.patches' or 'provenance' object`,
    );
  }
  return doc;
}

/** Resolve a distribution preset into local + upstream patch lists and build-version slots. */
export function resolveDistributionPreset(
  dist: Record<string, unknown>,
  preset = "recommended",
  options: {
    includeAutomaticMain?: boolean;
    extraPatches?: readonly string[];
    extraUpstreamPatches?: readonly string[];
  } = {},
): DistributionStackSpec {
  const {
    includeAutomaticMain = true,
    extraPatches = [],
    extraUpstreamPatches = [],
  } = options;
  const revision = dist.revision;
  if (typeof revision !== "number" || !Number.isInteger(revision) || revision < 1 || revision > 999) {
    throw new Error(`distribution revision must be an int in 1..999, got ${JSON.stringify(revision)}`);
  }
  const firmware = dist.firmware;
  const provenance = dist.provenance;
  if (!isPlainObject(firmware) || !isPlainObject(provenance)) {
    throw new Error("distribution snapshot missing 'firmware' or 'provenance'");
  }
  const patchesMeta = firmware.patches;
  if (!isPlainObject(patchesMeta)) {
    throw new Error("distribution snapshot missing 'firmware.patches'");
  }
  const catalogRaw = firmware.catalog;
  const presetsRaw = firmware.presets;
  const automaticRaw = firmware.automaticMain ?? [];
  if (!Array.isArray(catalogRaw) || !isPlainObject(presetsRaw)) {
    throw new Error("distribution firmware section missing 'catalog' or 'presets'");
  }
  const presetList = presetsRaw[preset];
  if (!Array.isArray(presetList)) {
    throw new Error(`unknown distribution preset ${JSON.stringify(preset)}`);
  }
  if (!Array.isArray(automaticRaw)) {
    throw new Error("distribution firmware.automaticMain must be a list");
  }

  const catalogById = new Map<string, Record<string, unknown>>();
  for (const entry of catalogRaw) {
    if (
      !isPlainObject(entry) ||
      typeof entry.id !== "string" ||
      typeof entry.bitIndex !== "number" ||
      !Number.isInteger(entry.bitIndex)
    ) {
      throw new Error(`invalid catalog entry: ${JSON.stringify(entry)}`);
    }
    catalogById.set(entry.id, entry);
  }

  const expandedCatalog = new Set<string>();
  const expandedProviders: string[] = [];
  const seenProviders = new Set<string>();
  const visiting = new Set<string>();

  const visit = (pid: string): void => {
    if (expandedCatalog.has(pid) || seenProviders.has(pid)) return;
    if (visiting.has(pid)) {
      throw new Error(`cyclic patch dependency involving ${JSON.stringify(pid)}`);
    }
    const entry = catalogById.get(pid);
    const patchMeta = patchesMeta[pid];
    const provMeta = provenance[pid];
    if (!isPlainObject(patchMeta)) {
      throw new Error(
        `distribution preset ${JSON.stringify(preset)} references unknown patch ${JSON.stringify(pid)}`,
      );
    }
    if (!isPlainObject(provMeta) || typeof provMeta.url !== "string") {
      throw new Error(`distribution snapshot missing provenance.${pid}.url`);
    }
    visiting.add(pid);
    const reqsSources: unknown[] = [];
    if (entry !== undefined) reqsSources.push(entry.requires ?? []);
    reqsSources.push(patchMeta.requires ?? []);
    for (const reqs of reqsSources) {
      if (!Array.isArray(reqs)) {
        throw new Error(`patch ${JSON.stringify(pid)}: requires must be a list`);
      }
      for (const req of reqs) {
        if (typeof req !== "string") {
          throw new Error(`patch ${JSON.stringify(pid)}: non-string requirement ${JSON.stringify(req)}`);
        }
        visit(req);
      }
    }
    visiting.delete(pid);
    if (entry !== undefined) {
      expandedCatalog.add(pid);
    } else {
      seenProviders.add(pid);
      expandedProviders.push(pid);
    }
  };

  for (const pid of presetList) {
    if (typeof pid !== "string") {
      throw new Error(`distribution preset ${JSON.stringify(preset)} has non-string id ${JSON.stringify(pid)}`);
    }
    visit(pid);
  }

  const expandedOrdered = [...expandedCatalog].sort((a, b) => {
    const ba = catalogById.get(a)!.bitIndex as number;
    const bb = catalogById.get(b)!.bitIndex as number;
    return ba - bb || cmpAscii(a, b);
  });

  const baselineLocal: string[] = [];
  const baselineUpstream: string[] = [];

  const classifyPatch = (pid: string): void => {
    const provMeta = provenance[pid];
    if (!isPlainObject(provMeta) || typeof provMeta.url !== "string") {
      throw new Error(`distribution snapshot missing provenance.${pid}.url`);
    }
    const url = provMeta.url;
    if (url.startsWith("./patches/")) {
      baselineLocal.push(pid);
    } else {
      const pinEntry = UPSTREAM_PATCHES[pid];
      if (!pinEntry) {
        throw new Error(
          `distribution preset ${JSON.stringify(preset)} requires upstream mod ${JSON.stringify(pid)} missing from data/891flash.toml`,
        );
      }
      const expectedFile = pinEntry.file;
      const urlFile = url.slice(url.lastIndexOf("/") + 1);
      if (urlFile !== expectedFile) {
        throw new Error(
          `distribution provenance.${pid}.url file ${JSON.stringify(urlFile)} does not match data/891flash.toml (${JSON.stringify(expectedFile)})`,
        );
      }
      baselineUpstream.push(expectedFile.replace(/\.patch\.json$/, ""));
    }
  };

  for (const pid of expandedProviders) classifyPatch(pid);
  for (const pid of expandedOrdered) classifyPatch(pid);

  const localList = [...baselineLocal];
  if (includeAutomaticMain) {
    for (const autoId of automaticRaw) {
      if (typeof autoId !== "string") {
        throw new Error(`non-string automaticMain entry ${JSON.stringify(autoId)}`);
      }
      const provMeta = provenance[autoId];
      if (
        !isPlainObject(provMeta) ||
        typeof provMeta.url !== "string" ||
        !provMeta.url.startsWith("./patches/")
      ) {
        throw new Error(`distribution automaticMain entry ${JSON.stringify(autoId)} must be a local patch`);
      }
      localList.push(autoId);
    }
  }

  localList.push(...extraPatches);
  const upstreamList = [...baselineUpstream, ...extraUpstreamPatches];

  const tag = preset === "recommended-modekeys" ? "GM" : "GG";
  const code = `${String(revision).padStart(3, "0")}${tag}00000`;
  const menuCode = Uint8Array.from(Buffer.from(code, "ascii"));
  const verCode = Uint8Array.from(Buffer.from(`MAIN:${code}     `, "ascii"));
  const vsReply = formatDistributionVsReply(revision, code, expandedOrdered);

  return {
    revision,
    preset,
    baselineLocalPatches: dedupePreserve(baselineLocal),
    localPatches: dedupePreserve(localList),
    upstreamPatches: dedupePreserve(upstreamList),
    menuCode,
    verCode,
    vsReply,
  };
}

// --- AcceptanceSession ---

export interface AcceptanceSessionOptions {
  stockMain: Uint8Array;
  stockPanel: Uint8Array;
  radiosimMod: RadioSimModule;
  studyDir?: string | null;
  gccImage?: string | null;
  flashPatchesDir?: string | null;
  bootSettleMs?: number;
  wdtTimeoutMs?: number;
  snapshotCacheDir?: string | null;
  compiledPatches?: Record<string, Record<string, Region[]>> | null;
  assertContracts?: readonly string[];
  stockDsp?: Uint8Array | null;
  captureScreenshots?: boolean;
  screenshotOutDir?: string | null;
}

export class AcceptanceSession {
  readonly stockMain: Uint8Array;
  readonly stockPanel: Uint8Array;
  readonly stockDsp: Uint8Array | null;
  readonly radiosim: RadioSimModule;
  readonly studyDir: string | null;
  readonly gccImage: string | null;
  readonly flashPatchesDir: string | null;
  readonly bootSettleMs: number;
  readonly wdtTimeoutMs: number;
  readonly snapshotCacheDir: string | null;
  readonly assertContracts: readonly AcceptanceContractName[];
  readonly captureScreenshots: boolean;
  readonly screenshotOutDir: string | null;
  contractsVerifiedCount = 0;

  readonly menuIdToIndex: Map<string, number>;
  readonly menuIndexToId: Map<number, string>;

  #latestDistribution: Record<string, unknown> | null = null;
  #bindir: string | null = null;
  readonly #compiledPatches: Record<string, Record<string, Region[]>>;
  readonly #bootSnapshots = new Map<string, readonly [Uint8Array, Uint8Array]>();
  readonly #imageSnapshots = new Map<string, readonly [Uint8Array, Uint8Array]>();
  readonly #namedSnapshots = new Map<string, Uint8Array>();
  #sim: RadioSimLike | null = null;

  constructor(options: AcceptanceSessionOptions) {
    this.stockMain = options.stockMain;
    this.stockPanel = options.stockPanel;
    this.stockDsp = options.stockDsp ?? null;
    this.radiosim = options.radiosimMod;
    this.studyDir = options.studyDir ?? null;
    this.gccImage = options.gccImage ?? null;
    this.flashPatchesDir = options.flashPatchesDir ?? null;
    this.bootSettleMs = options.bootSettleMs ?? 6200;
    const wdtTimeoutMs = options.wdtTimeoutMs ?? 350;
    if (wdtTimeoutMs < 1 || wdtTimeoutMs > 350) {
      throw new Error("wdtTimeoutMs must be between 1 and 350");
    }
    this.wdtTimeoutMs = wdtTimeoutMs;
    this.snapshotCacheDir = options.snapshotCacheDir ?? null;
    this.captureScreenshots =
      options.captureScreenshots ?? process.env.FT891_CAPTURE_SCREENSHOTS === "1";
    this.screenshotOutDir = options.screenshotOutDir ?? null;
    this.assertContracts =
      options.assertContracts && options.assertContracts.length > 0
        ? parseAssertContracts(options.assertContracts)
        : [];
    if (this.assertContracts.length > 0) {
      verifyRadioSimObserverSupport(this.radiosim);
    }
    this.#compiledPatches = options.compiledPatches ? { ...options.compiledPatches } : {};
    const [idToIndex, indexToId] = loadMenuIdTables();
    this.menuIdToIndex = idToIndex;
    this.menuIndexToId = indexToId;
  }

  close(): void {
    if (this.#sim !== null) {
      this.#sim.close();
      this.#sim = null;
    }
  }

  sharedSim(): RadioSimLike {
    if (this.#sim === null) {
      this.#sim = new this.radiosim.RadioSim();
    }
    return this.#sim;
  }

  latestDistribution(): Record<string, unknown> {
    if (this.#latestDistribution === null) {
      if (this.studyDir === null) {
        throw new AcceptanceConfigError(
          "AcceptanceSession.studyDir is not configured; cannot load " +
            "data/firmware-distributions/<latest>.json from ft-891-firmware-study.",
        );
      }
      this.#latestDistribution = loadLatestDistribution(this.studyDir);
    }
    return this.#latestDistribution;
  }

  compileLocalPatch(name: string): Record<string, Region[]> {
    if (Object.hasOwn(this.#compiledPatches, name)) {
      return this.#compiledPatches[name];
    }
    const specPath = join(ROOT, "patches", name, "patch.toml");
    if (!isFile(specPath)) {
      throw new Error(`unknown local patch ${JSON.stringify(name)} (missing ${specPath})`);
    }
    const spec = readSpec(specPath);
    const compiled: Record<string, Region[]> = {};
    const h8Targets = Object.entries(spec.targets).filter(([b]) => b !== "dsp");
    if (h8Targets.length === 0) {
      this.#compiledPatches[name] = compiled;
      return compiled;
    }
    if (this.#bindir === null) {
      this.#bindir = binutilsDir();
    }
    const tmp = mkdtempSync(join(tmpdir(), `ft891-accept-${name}-`));
    try {
      for (const [board, target] of h8Targets) {
        const work = join(tmp, board);
        const linked = linkTarget(target, spec.root, this.#bindir, this.gccImage, work);
        compiled[board] = [...linked, ...target.edits].sort((a, b) => a.address - b.address);
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    this.#compiledPatches[name] = compiled;
    return compiled;
  }

  buildStack(
    patches: readonly string[] = [],
    upstreamPatches: readonly string[] = [],
  ): readonly [Uint8Array, Uint8Array] {
    const mainBuf = Uint8Array.from(this.stockMain);
    const panelBuf = Uint8Array.from(this.stockPanel);
    const mainWritten = new Uint8Array(mainBuf.length);
    const panelWritten = new Uint8Array(panelBuf.length);

    const applyMap = (owner: string, boardRegions: Readonly<Record<string, readonly Region[]>>) => {
      for (const [board, regions] of Object.entries(boardRegions)) {
        if (board === "main") {
          for (const reg of regions) {
            applyRegionChecked(mainBuf, mainWritten, reg, { board: "main", owner });
          }
        } else if (board === "panel") {
          for (const reg of regions) {
            applyRegionChecked(panelBuf, panelWritten, reg, { board: "panel", owner });
          }
        } else if (board === "dsp") {
          continue;
        } else {
          throw new Error(`${owner}: unsupported board target ${JSON.stringify(board)}`);
        }
      }
    };

    for (const patchName of patches) {
      applyMap(`patches/${patchName}`, this.compileLocalPatch(patchName));
    }
    for (const upName of upstreamPatches) {
      if (this.flashPatchesDir === null) {
        throw new AcceptanceConfigError(
          `upstream patch ${JSON.stringify(upName)} requires FT891_FLASH_DIR (rwjblue/891flash at ${FLASH_REVISION})`,
        );
      }
      applyMap(
        `891flash/${upName}`,
        loadUpstreamPatchRegions(upName, this.flashPatchesDir, {
          main: this.stockMain,
          panel: this.stockPanel,
        }),
      );
    }

    return [mainBuf, panelBuf];
  }

  bootSnapshot(
    patches: readonly string[] = [],
    upstreamPatches: readonly string[] = [],
    options: {
      stockPanel?: boolean;
      mainTransform?: ((main: Uint8Array) => Uint8Array) | null;
      framTransform?: ((fram: Uint8Array) => void) | null;
      cacheTag?: string;
    } = {},
  ): readonly [Uint8Array, Uint8Array] {
    const {
      stockPanel = false,
      mainTransform = null,
      framTransform = null,
      cacheTag = "",
    } = options;
    if (framTransform !== null && !cacheTag) {
      throw new Error("framTransform requires a non-empty cacheTag");
    }
    const key = JSON.stringify([patches, upstreamPatches, stockPanel, cacheTag]);
    const cached = this.#bootSnapshots.get(key);
    if (cached !== undefined) return cached;

    let [mainImg, panelImg] = this.buildStack(patches, upstreamPatches);
    if (mainTransform !== null) mainImg = mainTransform(mainImg);
    if (stockPanel) panelImg = this.stockPanel;
    const result = this.snapshotImages(mainImg, panelImg, {
      framTransform,
      cacheTag: framTransform !== null ? cacheTag : "",
    });
    this.#bootSnapshots.set(key, result);
    return result;
  }

  #imageCacheDigest(main: Uint8Array, panel: Uint8Array, cacheTag: string): string {
    const h = createHash("sha256");
    const lenBuf = Buffer.alloc(4);
    lenBuf.writeUInt32BE(main.length, 0);
    h.update(lenBuf);
    h.update(main);
    lenBuf.writeUInt32BE(panel.length, 0);
    h.update(lenBuf);
    h.update(panel);
    h.update(`:${this.bootSettleMs}:${this.wdtTimeoutMs}:${cacheTag}`);
    return h.digest("hex");
  }

  #bootPair(
    main: Uint8Array,
    panel: Uint8Array,
    framTransform: ((fram: Uint8Array) => void) | null = null,
  ): readonly [Uint8Array, Uint8Array] {
    if (framTransform === null) {
      const sim = new this.radiosim.RadioSim(main, panel);
      try {
        this.armWdt(sim);
        this.bootToSettledOperating(sim);
        return [sim.snapshot(), sim.lcdBytes()];
      } finally {
        sim.close();
      }
    }

    const [baseSnap] = this.snapshotImages(main, panel);
    const sim = new this.radiosim.RadioSim();
    try {
      sim.restore(baseSnap);
      const fram = Uint8Array.from(sim.framBytes());
      framTransform(fram);
      sim.loadFram(fram);
      sim.powerCycle();
      this.armWdt(sim);
      this.bootToSettledOperating(sim);
      return [sim.snapshot(), sim.lcdBytes()];
    } finally {
      sim.close();
    }
  }

  snapshotImages(
    main: Uint8Array,
    panel: Uint8Array,
    options: {
      framTransform?: ((fram: Uint8Array) => void) | null;
      cacheTag?: string;
    } = {},
  ): readonly [Uint8Array, Uint8Array] {
    const { framTransform = null, cacheTag = "" } = options;
    if (framTransform !== null && !cacheTag) {
      return this.#bootPair(main, panel, framTransform);
    }
    const digest = this.#imageCacheDigest(main, panel, cacheTag);
    const cached = this.#imageSnapshots.get(digest);
    if (cached !== undefined) return cached;

    if (this.snapshotCacheDir !== null) {
      const snapPath = join(this.snapshotCacheDir, `img-${digest}.snap`);
      const lcdPath = join(this.snapshotCacheDir, `img-${digest}.lcd`);
      if (isFile(snapPath) && isFile(lcdPath)) {
        const pair: readonly [Uint8Array, Uint8Array] = [
          readFileSync(snapPath),
          readFileSync(lcdPath),
        ];
        this.#imageSnapshots.set(digest, pair);
        return pair;
      }
      return withCacheLock(join(this.snapshotCacheDir, `img-${digest}.lock`), () => {
        if (isFile(snapPath) && isFile(lcdPath)) {
          const pair: readonly [Uint8Array, Uint8Array] = [
            readFileSync(snapPath),
            readFileSync(lcdPath),
          ];
          this.#imageSnapshots.set(digest, pair);
          return pair;
        }
        const pair = this.#bootPair(main, panel, framTransform);
        atomicWriteBytes(snapPath, pair[0]);
        atomicWriteBytes(lcdPath, pair[1]);
        this.#imageSnapshots.set(digest, pair);
        return pair;
      });
    }

    const pair = this.#bootPair(main, panel, framTransform);
    this.#imageSnapshots.set(digest, pair);
    return pair;
  }

  cachedSnapshot(tag: string, producer: () => Uint8Array): Uint8Array {
    if (!tag) throw new Error("tag must be non-empty");
    if (this.assertContracts.length > 0) return producer();
    const cached = this.#namedSnapshots.get(tag);
    if (cached !== undefined) return cached;

    if (this.snapshotCacheDir !== null) {
      const digest = sha256Hex(
        Buffer.from(`named:${this.bootSettleMs}:${this.wdtTimeoutMs}:${tag}`, "utf8"),
      );
      const snapPath = join(this.snapshotCacheDir, `named-${digest}.snap`);
      if (isFile(snapPath)) {
        const snap = readFileSync(snapPath);
        this.#namedSnapshots.set(tag, snap);
        return snap;
      }
      return withCacheLock(join(this.snapshotCacheDir, `named-${digest}.lock`), () => {
        if (isFile(snapPath)) {
          const snap = readFileSync(snapPath);
          this.#namedSnapshots.set(tag, snap);
          return snap;
        }
        const snap = producer();
        atomicWriteBytes(snapPath, snap);
        this.#namedSnapshots.set(tag, snap);
        return snap;
      });
    }

    const snap = producer();
    this.#namedSnapshots.set(tag, snap);
    return snap;
  }

  armWdt(sim: RadioSimLike): void {
    if (this.wdtTimeoutMs > 0 && typeof sim.setWdtTimeout === "function") {
      sim.setWdtTimeout({ mainMs: this.wdtTimeoutMs, panelMs: this.wdtTimeoutMs });
    }
  }

  bootToSettledOperating(sim: RadioSimLike): void {
    sim.bootToOperating({ timeoutMs: 4500, pollMs: 100 });
    const elapsed = sim.status().simMs;
    if (elapsed < this.bootSettleMs) {
      sim.stepMs(this.bootSettleMs - elapsed);
    }
  }
}

let activeSession: AcceptanceSession | null = null;

export function setActiveSession(session: AcceptanceSession | null): void {
  activeSession = session;
}

export function getActiveSession(): AcceptanceSession {
  if (activeSession !== null) return activeSession;
  const zipPath = process.env.FT891_STOCK_ZIP ? expandHome(process.env.FT891_STOCK_ZIP) : null;
  const mainPath = process.env.FT891_MAIN_BIN ? expandHome(process.env.FT891_MAIN_BIN) : null;
  const panelPath = process.env.FT891_PANEL_BIN ? expandHome(process.env.FT891_PANEL_BIN) : null;
  const dspPath = process.env.FT891_DSP_DAT ? expandHome(process.env.FT891_DSP_DAT) : null;
  const [stockMain, stockPanel] = loadStockImages({ zipPath, mainPath, panelPath });
  const stockDsp = loadStockDspDat({ zipPath, dspPath });
  const resolvedStudyDir = discoverStudyDir();
  const radiosimMod = createRadioSimModule(resolvedStudyDir);
  activeSession = new AcceptanceSession({
    stockMain,
    stockPanel,
    radiosimMod,
    studyDir: resolvedStudyDir,
    gccImage: process.env.FT891_GCC_IMAGE || null,
    flashPatchesDir: discoverFlashPatchesDir(),
    stockDsp,
  });
  return activeSession;
}

// --- Test case base classes & ergonomic defineSuite() API ---

export interface FramSetupSpec {
  readonly transform: (fram: Uint8Array) => void;
  readonly tag: string;
}

/** Lightweight base class for custom-driver (non-RadioTestCase) acceptance suites. */
export class AcceptanceTestCase {
  static setUpClass(): void | Promise<void> {}
  static tearDownClass(): void | Promise<void> {}

  #testId = "";

  get testId(): string {
    return this.#testId;
  }

  /** @internal */
  _setTestId(id: string): void {
    this.#testId = id;
  }

  setUp(): void | Promise<void> {}
  tearDown(): void | Promise<void> {}

  skip(reason: string): never {
    throw new SkipTestError(reason);
  }
}

type RadioTestCaseClass = typeof RadioTestCase;

/**
 * Ember-QUnit-inspired base class for FT-891 dual-MCU acceptance tests.
 *
 * Subclasses declare the patch stack under test:
 *
 *   export class MyPatchTests extends RadioTestCase {
 *     static override readonly patches = ["key-bus", "display-bus", "menu-favorites"];
 *     test_something(): void { ... }
 *   }
 */
export class RadioTestCase extends AcceptanceTestCase {
  static patches: readonly string[] = [];
  static upstreamPatches: readonly string[] = [];
  static resolvedPatches: readonly string[] = [];
  static resolvedUpstreamPatches: readonly string[] = [];
  static contractOverlays: readonly ContractOverlaySpec[] = [];
  static contractIgnoredByteSpans: readonly (readonly [number, number])[] = [];
  static stockPanel = false;

  static _session: AcceptanceSession | null = null;
  static _bootSnapshot: Uint8Array | null = null;
  static _stackImages: readonly [Uint8Array, Uint8Array] | null = null;

  sim!: RadioSimLike;
  #observedSim: ObservedRadioSim | null = null;

  protected get session(): AcceptanceSession {
    const cls = this.constructor as RadioTestCaseClass;
    if (!cls._session) throw new Error("AcceptanceSession not initialized");
    return cls._session;
  }

  static _prepareStack(
    this: RadioTestCaseClass,
    _session: AcceptanceSession,
  ): readonly [readonly string[], readonly string[]] {
    this.resolvedPatches = this.patches;
    this.resolvedUpstreamPatches = this.upstreamPatches;
    return [this.patches, this.upstreamPatches];
  }

  static stackImages(
    this: RadioTestCaseClass,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.resolvedPatches, this.resolvedUpstreamPatches);
    return [main, this.stockPanel ? session.stockPanel : panel];
  }

  static stackFramSetup(): FramSetupSpec | null {
    return null;
  }

  static stackSnapshot(this: RadioTestCaseClass, session: AcceptanceSession): Uint8Array {
    const framSetup = this.stackFramSetup();
    const framTransform = framSetup ? framSetup.transform : null;
    const cacheTag = framSetup ? framSetup.tag : "";
    if (this.stackImages !== RadioTestCase.stackImages) {
      const [main, panel] = this.stackImages(session);
      return session.snapshotImages(main, panel, { framTransform, cacheTag })[0];
    }
    return session.bootSnapshot(this.resolvedPatches, this.resolvedUpstreamPatches, {
      stockPanel: this.stockPanel,
      framTransform,
      cacheTag,
    })[0];
  }

  static override setUpClass(this: RadioTestCaseClass): void {
    let session: AcceptanceSession;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        throw new SkipTestError(err.message);
      }
      throw err;
    }

    const [, upstreamPatches] = this._prepareStack(session);
    if (upstreamPatches.length > 0 && session.flashPatchesDir === null) {
      throw new SkipTestError(
        `upstream 891flash patches directory not found (set FT891_FLASH_DIR to rwjblue/891flash at ${FLASH_REVISION})`,
      );
    }

    this._session = session;
    if (session.assertContracts.length > 0) {
      if (
        this.stackSnapshot !== RadioTestCase.stackSnapshot &&
        this.stackImages === RadioTestCase.stackImages
      ) {
        throw new Error(
          `image.custom_snapshot_unsupported: ${this.name} overrides stackSnapshot() without overriding ` +
            "stackImages(); migrate custom image/FRAM setup to stackImages() or stackFramSetup() before running --assert-contracts",
        );
      }
      this._stackImages = this.stackImages(session);
      this._bootSnapshot = null;
    } else {
      this._stackImages = null;
      this._bootSnapshot = this.stackSnapshot(session);
    }
  }

  override setUp(): void {
    const cls = this.constructor as RadioTestCaseClass;
    const session = this.session;
    this.#observedSim = null;

    if (session.assertContracts.length > 0) {
      assert.ok(cls._stackImages !== null);
      const [mainImg, panelImg] = cls._stackImages;
      const compiled: Record<string, Record<string, Region[]>> = {};
      for (const name of cls.resolvedPatches) {
        compiled[name] = session.compileLocalPatch(name);
      }
      const plan = buildComposedContractPlan({
        scenario: this.testId,
        selectedContracts: session.assertContracts,
        patches: cls.resolvedPatches,
        mainImage: mainImg,
        panelImage: panelImg,
        compiledByPatch: compiled,
        overlays: cls.contractOverlays,
        ignoredByteSpans: cls.contractIgnoredByteSpans,
        stockPanel: cls.stockPanel,
      });
      if (plan !== null) {
        const monitor = new AcceptanceContractMonitor(plan);
        const obsSim = createObservedSim(session.radiosim, mainImg, panelImg, plan, monitor);
        this.#observedSim = obsSim;
        this.sim = obsSim;
        try {
          session.armWdt(this.sim);
          session.bootToSettledOperating(this.sim);
          const framSetup = cls.stackFramSetup();
          if (framSetup !== null) {
            const fram = Uint8Array.from(this.sim.framBytes());
            framSetup.transform(fram);
            this.sim.loadFram(fram);
            this.sim.powerCycle();
            session.armWdt(this.sim);
            session.bootToSettledOperating(this.sim);
          }
          cls._bootSnapshot = this.sim.snapshot();
        } catch (err) {
          obsSim.close();
          this.#observedSim = null;
          throw err;
        }
        return;
      }
    }

    if (cls._bootSnapshot === null) {
      cls._bootSnapshot = cls.stackSnapshot(session);
    }
    this.sim = session.sharedSim();
    this.sim.restore(cls._bootSnapshot);
    session.armWdt(this.sim);
  }

  restoreBaseline(snapshot: Uint8Array): void {
    if (typeof this.sim.finishObservationAndRestoreBaseline === "function") {
      this.sim.finishObservationAndRestoreBaseline(snapshot);
    } else {
      this.sim.restore(snapshot);
    }
    this.session.armWdt(this.sim);
  }

  override tearDown(): void {
    const obsSim = this.#observedSim;
    this.#observedSim = null;
    try {
      if (obsSim !== null) {
        obsSim.finalizeContracts();
        this.session.contractsVerifiedCount += 1;
      }
    } finally {
      if (obsSim !== null) {
        obsSim.close();
      }
    }
  }

  // --- Actions ---

  advance(ms: number): void {
    this.sim.stepMs(ms);
  }

  waitUntil(
    predicate: () => boolean,
    options: { timeoutMs?: number; pollMs?: number; description?: string } = {},
  ): number {
    const timeoutMs = options.timeoutMs ?? 5000;
    const pollMs = options.pollMs ?? 50;
    const description = options.description ?? "condition";
    if (pollMs <= 0) throw new Error("pollMs must be > 0");
    if (timeoutMs < 0) throw new Error("timeoutMs must be >= 0");
    let elapsed = 0;
    while (!predicate()) {
      if (elapsed >= timeoutMs) {
        assert.fail(
          `timed out after ${timeoutMs} ms waiting for ${description}\n${this.formatScreenDebug()}`,
        );
      }
      const chunk = Math.min(pollMs, timeoutMs - elapsed);
      this.sim.stepMs(chunk);
      elapsed += chunk;
    }
    return elapsed;
  }

  press(key: KeyId | number | string, options: { settleMs?: number } = {}): void {
    const settleMs = options.settleMs ?? 60;
    this.sim.keyDown(key);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  release(key: KeyId | number | string, options: { settleMs?: number } = {}): void {
    const settleMs = options.settleMs ?? 120;
    this.sim.keyUp(key);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  tap(
    key: KeyId | number | string,
    options: { holdMs?: number; settleMs?: number } = {},
  ): void {
    const holdMs = options.holdMs ?? 100;
    const settleMs = options.settleMs ?? 260;
    this.sim.keyDown(key);
    this.sim.stepMs(holdMs);
    this.sim.keyUp(key);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  longHold(
    key: KeyId | number | string,
    options: { holdMs?: number; settleMs?: number } = {},
  ): void {
    const holdMs = options.holdMs ?? 1250;
    const settleMs = options.settleMs ?? 260;
    this.sim.keyDown(key);
    this.sim.stepMs(holdMs);
    this.sim.keyUp(key);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  /** Hold `key` for `holdMs`, invoke `fn()` while held, then release and settle. */
  hold<T>(
    key: KeyId | number | string,
    fn: () => T,
    options: { holdMs?: number; releaseSettleMs?: number } = {},
  ): T {
    const holdMs = options.holdMs ?? 550;
    const releaseSettleMs = options.releaseSettleMs ?? 260;
    this.sim.keyDown(key);
    try {
      if (holdMs > 0) this.sim.stepMs(holdMs);
      return fn();
    } finally {
      this.sim.keyUp(key);
      if (releaseSettleMs > 0) this.sim.stepMs(releaseSettleMs);
    }
  }

  chord(
    modifier: KeyId | number | string,
    key: KeyId | number | string,
    options: { preMs?: number; keyMs?: number; settleMs?: number } = {},
  ): void {
    const preMs = options.preMs ?? 400;
    const keyMs = options.keyMs ?? 150;
    const settleMs = options.settleMs ?? 260;
    this.hold(
      modifier,
      () => {
        this.sim.keyDown(key);
        this.sim.stepMs(keyMs);
        this.sim.keyUp(key);
        this.sim.stepMs(80);
      },
      { holdMs: preMs, releaseSettleMs: settleMs },
    );
  }

  chordRolloff(
    modifier: KeyId | number | string,
    key: KeyId | number | string,
    options: {
      preMs?: number;
      overlapMs?: number;
      releaseGapMs?: number;
      settleMs?: number;
    } = {},
  ): void {
    const preMs = options.preMs ?? 400;
    const overlapMs = options.overlapMs ?? 120;
    const releaseGapMs = options.releaseGapMs ?? 80;
    const settleMs = options.settleMs ?? 260;
    this.sim.keyDown(modifier);
    this.sim.stepMs(preMs);
    this.sim.keyDown(key);
    this.sim.stepMs(overlapMs);
    this.sim.keyUp(modifier);
    this.sim.stepMs(releaseGapMs);
    this.sim.keyUp(key);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  fastChord(
    modifier: KeyId | number | string,
    key: KeyId | number | string,
    options: { preMs?: number; keyMs?: number; settleMs?: number } = {},
  ): void {
    this.chord(modifier, key, {
      preMs: options.preMs ?? 120,
      keyMs: options.keyMs ?? 80,
      settleMs: options.settleMs ?? 260,
    });
  }

  modsSelectedLabel(): string {
    const cursor = this.panelRam(0xff2a19, 1)[0];
    const slots = [0, 1, 2, 5, 6, 7];
    if (cursor >= slots.length) return "";
    const raw = this.panelRam(0xff2a19 + 20 + 6 * slots[cursor], 5);
    return decodeAsciiReplace(raw).replace(/^[\x00 ]+|[\x00 ]+$/g, "");
  }

  flistSelectedLabel(): string {
    const raw = this.panelRam(0xff2a1c, 16);
    return decodeAsciiReplace(raw).replace(/^[\x00 ]+|[\x00 ]+$/g, "");
  }

  focusedSoftkey(options: { board?: "main" | "panel" } = {}): readonly [number, SoftKey] | null {
    const sks = this.softkeys(options).slice(0, 3);
    for (let idx = 0; idx < sks.length; idx++) {
      if (sks[idx].inverted) return [idx, sks[idx]];
    }
    return null;
  }

  highlightMod(label: Uint8Array | string): void {
    const target = typeof label === "string" ? Uint8Array.from(Buffer.from(label, "ascii")) : label;
    const modsTag = Uint8Array.from(Buffer.from("MODS", "ascii"));
    this.assertOnOperatingScreen();
    for (let i = 0; i < 7; i++) {
      this.tap("F", { settleMs: 180 });
      if (bytesEqual(this.panelRam(0xff2a1c, 4), modsTag)) break;
    }
    assert.deepEqual(this.panelRam(0xff2a1c, 4), modsTag);
    const slots = [0, 1, 2, 5, 6, 7];
    for (let i = 0; i < 12; i++) {
      const cursor = this.panelRam(0xff2a19, 1)[0];
      const slot = slots[cursor];
      if (bytesEqual(this.panelRam(0xff2a19 + 20 + 6 * slot, 5), target)) return;
      this.turnMulti(1);
    }
    assert.fail(`MODS entry ${JSON.stringify(Buffer.from(target).toString("ascii"))} not found`);
  }

  startQuickTune(): void {
    this.highlightMod("QTUNE");
    this.tap("MULTI", { settleMs: 350 });
    this.assertOnOperatingScreen();
    this.assertRam(0xff9034, new Uint8Array([0x03]));
    assert.equal(this.dsp().txActive, true);
  }

  openProfiles(): void {
    this.highlightMod("PROFL");
    this.tap("MULTI");
    assert.deepEqual(
      this.panelRam(0xff2a1a, 10),
      Uint8Array.from([0x09, 0x00, ...Buffer.from("PROFILE ", "ascii")]),
    );
  }

  turnMulti(steps: number, options: { stepMs?: number; settleMs?: number } = {}): void {
    const stepMs = options.stepMs ?? 50;
    const settleMs = options.settleMs ?? 200;
    this.sim.turnMulti(steps, { stepMs });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  turnVfo(steps: number, options: { stepMs?: number; settleMs?: number } = {}): void {
    const stepMs = options.stepMs ?? 40;
    const settleMs = options.settleMs ?? 120;
    this.sim.turnMainDial(steps, { stepMs });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  ptt(on = true, options: { data?: boolean; settleMs?: number } = {}): void {
    const data = options.data ?? false;
    const settleMs = options.settleMs ?? 200;
    this.sim.setPtt({ mic: on && !data, data: on && data });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  cwKey(options: { dot?: boolean; dash?: boolean; txReq?: boolean; settleMs?: number } = {}): void {
    const settleMs = options.settleMs ?? 200;
    this.sim.setCwKey({
      dot: options.dot ?? false,
      dash: options.dash ?? false,
      txReq: options.txReq ?? false,
    });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  setFc50(options: { attached?: boolean; waitMs?: number; settleMs?: number } = {}): void {
    const settleMs = options.settleMs ?? 100;
    this.sim.setFc50({
      attached: options.attached ?? true,
      waitMs: options.waitMs ?? 250,
    });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  turnEnc3(steps: number, options: { stepMs?: number; settleMs?: number } = {}): void {
    const stepMs = options.stepMs ?? 35;
    const settleMs = options.settleMs ?? 150;
    this.sim.turnEnc3(steps, { stepMs });
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  setAfPot(value: number, options: { settleMs?: number } = {}): void {
    const settleMs = options.settleMs ?? 100;
    this.sim.setAfPot(value);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  setMeters(options: MetersOptions & { settleMs?: number } = {}): void {
    const { settleMs = 150, ...meters } = options;
    this.sim.setMeters(meters);
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  cat(command: string, options: { waitMs?: number } = {}): string {
    const cmd = command.endsWith(";") ? command : `${command};`;
    return this.sim.cat(cmd, { waitMs: options.waitMs ?? 100 });
  }

  coldBootErasedFram(): void {
    const erased = new Uint8Array(this.sim.framBytes().length).fill(0xff);
    this.sim.loadFram(erased);
    assert.deepEqual(this.sim.framBytes(), erased);
    this.sim.powerCycle();
    assert.deepEqual(this.fram(0x5800, 0x800), erased.subarray(0x5800, 0x6000));
    this.session.armWdt(this.sim);
    this.session.bootToSettledOperating(this.sim);
  }

  powerCycle(): void {
    this.sim.powerCycle();
    this.session.bootToSettledOperating(this.sim);
  }

  // --- State & display readers ---

  operatingPayload(options: { board?: "main" | "panel" } = {}): Uint8Array {
    const board = options.board ?? "main";
    if (board === "main") return this.sim.readMainRamBytes(MAIN_OP_PAYLOAD_BASE, 184);
    if (board === "panel") return this.sim.readPanelRamBytes(PANEL_OP_PAYLOAD_BASE, 184);
    throw new Error(`unknown board ${JSON.stringify(board)}`);
  }

  softkeys(options: { board?: "main" | "panel" } = {}): SoftKey[] {
    return decodeSoftkeys(this.operatingPayload(options));
  }

  subLine(options: { board?: "main" | "panel" } = {}): string | null {
    return decodeSubLine(this.operatingPayload(options));
  }

  toastTimer(): number {
    const raw = this.sim.readMainRamBytes(MAIN_SOFTKEY_FOCUS_TIMER, 2);
    return (raw[0] << 8) | raw[1];
  }

  toast(options: { board?: "main" | "panel" } = {}): string | null {
    const payload = this.operatingPayload(options);
    if ((payload[OP_OFF_OVERLAY_FLAGS] & 1) === 0) return null;
    const text = decodeToastText(payload);
    return text.length > 0 ? text : null;
  }

  menuState(): MenuState {
    const flags = this.sim.readMainRam(MAIN_RADIO_MODE_FLAGS);
    const idx = this.sim.readMainRam(MAIN_MENU_SELECTED_INDEX);
    return {
      open: Boolean(flags & 0x08),
      editing: (flags & 0x0c) === 0x0c,
      index: idx,
      menuId: this.session.menuIndexToId.get(idx) ?? null,
    };
  }

  inFlist(): boolean {
    return (this.sim.readMainRam(MAIN_PANEL_POPUP_FLAGS) & 0xf0) === 0x80;
  }

  onOperatingScreen(): boolean {
    const special = this.sim.readMainRam(MAIN_PANEL_SPECIAL_FLAGS);
    const mode = this.sim.readMainRam(MAIN_RADIO_MODE_FLAGS);
    const popup = this.sim.readMainRam(MAIN_PANEL_POPUP_FLAGS);
    const cw = this.sim.readMainRam(MAIN_CW_EDIT_LIST_FLAGS);
    const lst = this.sim.readMainRam(MAIN_PANEL_LIST_FLAGS);
    return (
      (special & 0x80) === 0 &&
      (mode & 0x88) === 0 &&
      (popup & 0xf0) === 0 &&
      (cw & 0x80) === 0 &&
      (lst & 0x90) === 0
    );
  }

  dualTxMeter(): DualTxMeterState {
    const mp = this.operatingPayload({ board: "main" });
    const pp = this.operatingPayload({ board: "panel" });
    const mainSec = mp[OP_OFF_DUAL_TX_MODE];
    const panelSec = pp[OP_OFF_DUAL_TX_MODE];
    return {
      primaryModeByte: mp[OP_OFF_METER_MODE],
      primaryBar: mp[OP_OFF_METER_VALUE],
      mainSecondaryMode: mainSec,
      mainSecondaryBar: mp[OP_OFF_DUAL_TX_BAR],
      panelSecondaryMode: panelSec,
      panelSecondaryBar: pp[OP_OFF_DUAL_TX_BAR],
      mainSecondaryName: METER_NAMES[mainSec] ?? `0x${mainSec.toString(16).padStart(2, "0")}`,
      panelSecondaryName: METER_NAMES[panelSec] ?? `0x${panelSec.toString(16).padStart(2, "0")}`,
    };
  }

  fram(addr: number, length = 1): Uint8Array {
    return this.sim.framBytes().subarray(addr, addr + length);
  }

  ram(addr: number, length = 1): Uint8Array {
    return this.sim.readMainRamBytes(addr, length);
  }

  pokeMainRam(addr: number, data: Uint8Array): void {
    pokeMainRamHelper(this.sim, addr, data);
  }

  panelRam(addr: number, length = 1): Uint8Array {
    return this.sim.readPanelRamBytes(addr, length);
  }

  lcd(): Uint8Array {
    return this.sim.lcdBytes();
  }

  dsp(): DspSummary {
    return this.sim.dspSummary();
  }

  menuIndex(menuId: string | number): number {
    if (typeof menuId === "number") return menuId;
    const idx = this.session.menuIdToIndex.get(menuId);
    if (idx === undefined) throw new Error(`unknown FT-891 menu ID ${JSON.stringify(menuId)}`);
    return idx;
  }

  formatScreenDebug(): string {
    const sk = this.softkeys();
    const skStr = sk.map(k => `[${k.inverted ? "*" : ""}${k.label || "---"}]`).join(" ");
    const ms = this.menuState();
    const st = this.sim.status();
    const lines = [
      `t=${st.simMs}ms tx=${st.txLed} rx=${st.rxLed} ` +
        `op=${this.onOperatingScreen()} flist=${this.inFlist()} ` +
        `menu=(${ms.open}, edit=${ms.editing}, idx=0x${ms.index.toString(16)}/${ms.menuId})`,
      `softkeys: ${skStr}`,
      `sub_line: ${JSON.stringify(this.subLine())}  toast: ${JSON.stringify(this.toast())} (timer=${this.toastTimer()})`,
      ...this.session.radiosim.renderLcdBraille(this.lcd()),
    ];
    return lines.join("\n");
  }

  // --- Ember-QUnit-style assertions ---

  assertSoftkeys(
    expected: readonly string[],
    options: {
      inverted?: readonly (boolean | null)[] | boolean | null;
      board?: "main" | "panel";
    } = {},
  ): void {
    const board = options.board ?? "main";
    const actual = this.softkeys({ board });
    const labels = actual.slice(0, expected.length).map(k => k.label);
    assert.deepEqual(
      labels,
      [...expected],
      `softkeys mismatch on ${board}: got ${JSON.stringify(labels)}, expected ${JSON.stringify(expected)}\n${this.formatScreenDebug()}`,
    );
    if (options.inverted !== undefined && options.inverted !== null) {
      const invList =
        typeof options.inverted === "boolean"
          ? expected.map(() => options.inverted as boolean)
          : options.inverted;
      for (let idx = 0; idx < invList.length; idx++) {
        const want = invList[idx];
        if (want !== null && want !== undefined) {
          assert.equal(
            actual[idx].inverted,
            want,
            `softkey slot ${idx} (${JSON.stringify(actual[idx].label)}) inverted=${actual[idx].inverted}, expected ${want}\n${this.formatScreenDebug()}`,
          );
        }
      }
    }
  }

  assertSoftkey(
    slot: number,
    label: string,
    options: { inverted?: boolean | null; board?: "main" | "panel" } = {},
  ): void {
    const sk = this.softkeys({ board: options.board ?? "main" })[slot];
    assert.equal(
      sk.label,
      label,
      `softkey[${slot}]=${JSON.stringify(sk.label)}, expected ${JSON.stringify(label)}\n${this.formatScreenDebug()}`,
    );
    if (options.inverted !== undefined && options.inverted !== null) {
      assert.equal(
        sk.inverted,
        options.inverted,
        `softkey[${slot}] (${JSON.stringify(sk.label)}) inverted=${sk.inverted}, expected ${options.inverted}\n${this.formatScreenDebug()}`,
      );
    }
  }

  assertSubLine(
    expected: string | null,
    options: { contains?: boolean; board?: "main" | "panel" } = {},
  ): void {
    const actual = this.subLine({ board: options.board ?? "main" });
    if (expected === null) {
      assert.equal(
        actual,
        null,
        `expected no sub_line, got ${JSON.stringify(actual)}\n${this.formatScreenDebug()}`,
      );
    } else if (options.contains) {
      assert.notEqual(
        actual,
        null,
        `expected sub_line containing ${JSON.stringify(expected)}, got null\n${this.formatScreenDebug()}`,
      );
      assert.ok(
        actual!.includes(expected),
        `sub_line ${JSON.stringify(actual)} does not contain ${JSON.stringify(expected)}\n${this.formatScreenDebug()}`,
      );
    } else {
      assert.equal(
        actual,
        expected,
        `sub_line mismatch: got ${JSON.stringify(actual)}, expected ${JSON.stringify(expected)}\n${this.formatScreenDebug()}`,
      );
    }
  }

  assertToast(expectedSubstring: string, options: { board?: "main" | "panel" } = {}): void {
    const actual = this.toast({ board: options.board ?? "main" });
    assert.notEqual(
      actual,
      null,
      `expected active toast containing ${JSON.stringify(expectedSubstring)}, got null\n${this.formatScreenDebug()}`,
    );
    assert.ok(
      actual!.includes(expectedSubstring),
      `toast ${JSON.stringify(actual)} does not contain ${JSON.stringify(expectedSubstring)}\n${this.formatScreenDebug()}`,
    );
  }

  assertNoToast(options: { board?: "main" | "panel" } = {}): void {
    const board = options.board ?? "main";
    const actual = this.toast({ board });
    assert.equal(
      actual,
      null,
      `expected no toast overlay on ${board}, got ${JSON.stringify(actual)}\n${this.formatScreenDebug()}`,
    );
  }

  assertMultiFocusLifecycle<T>(options: {
    readTarget: () => T;
    steps?: readonly number[];
    guard?: (() => unknown) | null;
    toastSubstr?: string | null;
    dismiss?: "multi" | "f" | "release" | "timeout" | (() => void) | null;
    afterDismissCheck?: (() => void) | null;
    holdModifier?: KeyId | number | string | null;
    stepMs?: number;
    settleMs?: number;
    expectTempFocusClear?: boolean;
  }): T[] {
    const {
      readTarget,
      steps = [1, 1, 1, -1],
      guard = null,
      toastSubstr = null,
      dismiss = "multi",
      afterDismissCheck = null,
      holdModifier = null,
      stepMs = 50,
      settleMs = 180,
      expectTempFocusClear = true,
    } = options;

    const guardBefore = guard !== null ? guard() : undefined;
    const values: T[] = [readTarget()];

    const runTurns = () => {
      for (let idx = 0; idx < steps.length; idx++) {
        const delta = steps[idx];
        const prev = values[values.length - 1];
        this.turnMulti(delta, { stepMs, settleMs });
        const cur = readTarget();
        if (typeof prev === "number" && typeof cur === "number") {
          if (delta > 0) {
            assert.ok(
              cur > prev,
              `turn ${idx + 1} (delta=+${delta}): target did not increase (${prev} -> ${cur})\n${this.formatScreenDebug()}`,
            );
          } else if (delta < 0) {
            assert.ok(
              cur < prev,
              `turn ${idx + 1} (delta=${delta}): target did not decrease (${prev} -> ${cur})\n${this.formatScreenDebug()}`,
            );
          }
        } else {
          assert.notDeepEqual(
            cur,
            prev,
            `turn ${idx + 1} (delta=${delta}): target unchanged (${JSON.stringify(cur)})\n${this.formatScreenDebug()}`,
          );
        }
        values.push(cur);
        if (toastSubstr !== null) this.assertToast(toastSubstr, { board: "panel" });
        if (guard !== null) {
          assert.deepEqual(
            guard(),
            guardBefore,
            `turn ${idx + 1} (delta=${delta}): guarded plain control drifted from ${JSON.stringify(guardBefore)}\n${this.formatScreenDebug()}`,
          );
        }
      }
    };

    if (holdModifier !== null) {
      this.hold(holdModifier, runTurns);
    } else {
      runTurns();
    }

    if (dismiss === "multi") {
      this.tap("MULTI");
    } else if (dismiss === "f") {
      this.tap("F");
    } else if (dismiss === "release") {
      if (holdModifier === null) throw new Error("dismiss='release' requires holdModifier");
      this.waitUntil(
        () => {
          const timer = this.ram(0xff247e, 2);
          return (
            this.toast({ board: "panel" }) === null &&
            (this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & 0x18) === 0 &&
            ((timer[0] << 8) | timer[1]) === 0
          );
        },
        { timeoutMs: 500, pollMs: 50, description: "Shift MULTI popup dismissal on modifier release" },
      );
    } else if (dismiss === "timeout") {
      this.waitUntil(
        () => {
          const timer = this.ram(0xff247e, 2);
          return (
            this.toast({ board: "panel" }) === null &&
            (this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & 0x08) === 0 &&
            ((timer[0] << 8) | timer[1]) === 0
          );
        },
        { timeoutMs: 6500, pollMs: 100, description: "toast/DSP-bar overlay timeout" },
      );
    } else if (typeof dismiss === "function") {
      dismiss();
    } else if (dismiss !== null) {
      throw new Error(`unknown dismiss mode ${JSON.stringify(dismiss)}`);
    }

    if (dismiss !== null) {
      this.assertNoToast({ board: "panel" });
      if (expectTempFocusClear) {
        assert.equal(
          this.ram(MAIN_CW_EDIT_LIST_FLAGS, 1)[0] & 0x02,
          0,
          `temp-focus bit remained set after dismiss=${JSON.stringify(dismiss)}\n${this.formatScreenDebug()}`,
        );
      }
    }
    if (guard !== null) assert.deepEqual(guard(), guardBefore);
    if (afterDismissCheck !== null) afterDismissCheck();
    return values;
  }

  assertInMenu(
    menuId: string | number | null = null,
    options: { editing?: boolean | null } = {},
  ): void {
    const ms = this.menuState();
    assert.ok(ms.open, `expected numbered Menu to be open\n${this.formatScreenDebug()}`);
    if (menuId !== null) {
      const wantIdx = this.menuIndex(menuId);
      assert.equal(
        ms.index,
        wantIdx,
        `expected Menu ${menuId} (idx 0x${wantIdx.toString(16)}), got ${ms.menuId} (idx 0x${ms.index.toString(16)})\n${this.formatScreenDebug()}`,
      );
    }
    if (options.editing !== undefined && options.editing !== null) {
      assert.equal(
        ms.editing,
        options.editing,
        `expected menu editing=${options.editing}, got ${ms.editing}\n${this.formatScreenDebug()}`,
      );
    }
  }

  assertInFlist(): void {
    assert.ok(this.inFlist(), `expected F-LIST screen to be open\n${this.formatScreenDebug()}`);
  }

  assertOnOperatingScreen(): void {
    assert.ok(
      this.onOperatingScreen(),
      `expected normal operating screen\n${this.formatScreenDebug()}`,
    );
  }

  editMenuSettingAndExit(options: { step?: number } = {}): void {
    const step = options.step ?? 1;
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS, 1)[0] & 0x0c, 0x08);
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS, 1)[0] & 0x0c, 0x0c);
    this.turnMulti(step);
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS, 1)[0] & 0x0e, 0x0e);
    this.tap("MULTI");
    this.assertInMenu(null, { editing: false });
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS, 1)[0] & 0x0e, 0x0a);
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS, 1)[0], 0x02);
  }

  assertDualTxMeter(
    expectedMode: string | number,
    options: { minBar?: number | null; maxBar?: number | null } = {},
  ): void {
    const want =
      typeof expectedMode === "string"
        ? METER_IDS[expectedMode.toUpperCase()]
        : Math.trunc(expectedMode);
    let dm = this.dualTxMeter();
    // MAIN zeroes its 0x20 staging buffer at the start of panel_build_operating_payload;
    // if advance() stopped mid-frame while PANEL already shows the expected secondary meter,
    // step 1 ms so MAIN finishes populating the current frame.
    if (dm.mainSecondaryMode === 0 && dm.panelSecondaryMode === want && want !== 0) {
      this.advance(1);
      dm = this.dualTxMeter();
    }
    assert.equal(
      dm.mainSecondaryMode,
      want,
      `MAIN dual-TX secondary mode=${dm.mainSecondaryName}, expected ${METER_NAMES[want] ?? want}\n${this.formatScreenDebug()}`,
    );
    assert.equal(
      dm.panelSecondaryMode,
      want,
      `PANEL dual-TX secondary mode=${dm.panelSecondaryName}, expected ${METER_NAMES[want] ?? want}\n${this.formatScreenDebug()}`,
    );
    if (options.minBar !== undefined && options.minBar !== null) {
      assert.ok(dm.mainSecondaryBar >= options.minBar);
      assert.ok(dm.panelSecondaryBar >= options.minBar);
    }
    if (options.maxBar !== undefined && options.maxBar !== null) {
      assert.ok(dm.mainSecondaryBar <= options.maxBar);
      assert.ok(dm.panelSecondaryBar <= options.maxBar);
    }
  }

  assertCat(
    command: string,
    expected: string,
    options: { prefix?: boolean; waitMs?: number } = {},
  ): string {
    const reply = this.cat(command, { waitMs: options.waitMs ?? 100 });
    if (options.prefix) {
      assert.ok(
        reply.startsWith(expected),
        `CAT ${JSON.stringify(command)} replied ${JSON.stringify(reply)}, expected prefix ${JSON.stringify(expected)}`,
      );
    } else {
      assert.equal(
        reply,
        expected,
        `CAT ${JSON.stringify(command)} replied ${JSON.stringify(reply)}, expected ${JSON.stringify(expected)}`,
      );
    }
    return reply;
  }

  assertWdtHealthy(
    options: {
      maxMainGapMs?: number;
      maxPanelGapMs?: number;
      minMainKicks?: number;
      minPanelKicks?: number;
    } = {},
  ): void {
    const maxMainGapMs = options.maxMainGapMs ?? 200;
    const maxPanelGapMs = options.maxPanelGapMs ?? 50;
    const minMainKicks = options.minMainKicks ?? 100;
    const minPanelKicks = options.minPanelKicks ?? 100;
    const st = this.sim.status();
    assert.ok(st.mainWdtEnabled, "MAIN WDT expected enabled");
    assert.ok(st.panelWdtEnabled, "PANEL WDT expected enabled");
    assert.equal(st.mainWdtOverflows, 0, "MAIN WDT overflowed");
    assert.equal(st.panelWdtOverflows, 0, "PANEL WDT overflowed");
    assert.ok(st.mainWdtKicks >= minMainKicks);
    assert.ok(st.panelWdtKicks >= minPanelKicks);
    assert.ok(
      st.mainWdtMaxGapMs <= maxMainGapMs,
      `MAIN WDT peak gap ${st.mainWdtMaxGapMs} ms > ${maxMainGapMs} ms`,
    );
    assert.ok(
      st.panelWdtMaxGapMs <= maxPanelGapMs,
      `PANEL WDT peak gap ${st.panelWdtMaxGapMs} ms > ${maxPanelGapMs} ms`,
    );
  }

  assertFram(addr: number, expected: Uint8Array): void {
    const actual = this.fram(addr, expected.length);
    assert.deepEqual(
      actual,
      expected,
      `FRAM[0x${addr.toString(16)}..0x${(addr + expected.length).toString(16)}]=${bytesToHex(actual)}, expected ${bytesToHex(expected)}`,
    );
  }

  assertRam(addr: number, expected: Uint8Array): void {
    const actual = this.ram(addr, expected.length);
    assert.deepEqual(
      actual,
      expected,
      `MAIN RAM[0x${addr.toString(16)}..0x${(addr + expected.length).toString(16)}]=${bytesToHex(actual)}, expected ${bytesToHex(expected)}`,
    );
  }

  assertLcdChanged(
    before: Uint8Array,
    options: { region?: readonly [number, number, number, number] | null; minDiffPixels?: number } = {},
  ): number {
    const minDiffPixels = options.minDiffPixels ?? 1;
    const diff = lcdRegionDiffCount(before, this.lcd(), { region: options.region });
    assert.ok(
      diff >= minDiffPixels,
      `expected >= ${minDiffPixels} changed LCD pixels in region ${JSON.stringify(options.region ?? null)}, got ${diff}\n${this.formatScreenDebug()}`,
    );
    return diff;
  }

  assertLcdUnchanged(
    before: Uint8Array,
    options: { region?: readonly [number, number, number, number] | null } = {},
  ): void {
    const diff = lcdRegionDiffCount(before, this.lcd(), { region: options.region });
    assert.equal(
      diff,
      0,
      `expected 0 changed LCD pixels in region ${JSON.stringify(options.region ?? null)}, got ${diff}\n${this.formatScreenDebug()}`,
    );
  }

  assertLcdDiffAgainstStock(
    options: { region?: readonly [number, number, number, number] | null; minDiffPixels?: number } = {},
  ): number {
    const minDiffPixels = options.minDiffPixels ?? 1;
    const [, stockLcd] = this.session.bootSnapshot([], []);
    const diff = lcdRegionDiffCount(stockLcd, this.lcd(), { region: options.region });
    assert.ok(
      diff >= minDiffPixels,
      `expected >= ${minDiffPixels} pixels differing from stock in region ${JSON.stringify(options.region ?? null)}, got ${diff}\n${this.formatScreenDebug()}`,
    );
    return diff;
  }

  // --- Documentation screenshot capture ---

  #shouldCaptureScreenshots(forceWrite = false): boolean {
    if (forceWrite) return true;
    return this.session.captureScreenshots || process.env.FT891_CAPTURE_SCREENSHOTS === "1";
  }

  /**
   * Capture the current (or provided) 160x48 FT-891 LCD framebuffer as a crisp monochrome PNG.
   *
   * During normal acceptance tests (`test-acceptance`, CI), validates that the framebuffer
   * is 960 bytes and non-empty without writing to disk. When `FT891_CAPTURE_SCREENSHOTS=1`
   * or `--screenshots` is active, writes `docs/screenshots/<name>.png`.
   */
  captureScreenshot(name: string, options: CaptureScreenshotOptions = {}): string | null {
    const fb = options.fb ?? this.lcd();
    assertValidScreenshotFramebuffer(fb, `captureScreenshot(${JSON.stringify(name)})`);
    const outDir = options.outDir ?? this.session.screenshotOutDir ?? SCREENSHOTS_DIR;
    const outPath = resolveScreenshotPath(name, outDir);
    if (!this.#shouldCaptureScreenshots(options.forceWrite)) {
      return null;
    }
    const pngOptions: JsLcdPngOptions = {
      theme: options.theme ?? "monochrome",
      scale: options.scale ?? 4,
      bezel: options.bezel ?? true,
      ...(options.label !== undefined ? { label: options.label } : {}),
    };
    writeLcdPng(outPath, fb, pngOptions);
    return outPath;
  }

  /**
   * Capture a multi-frame comparison strip of 160x48 FT-891 LCD framebuffers as a monochrome PNG.
   *
   * During normal acceptance tests (`test-acceptance`, CI), validates that every frame has a
   * non-empty 960-byte framebuffer without writing to disk. When `FT891_CAPTURE_SCREENSHOTS=1`
   * or `--screenshots` is active, writes `docs/screenshots/<name>.png`.
   */
  captureScreenshotStrip(
    name: string,
    frames: readonly ScreenshotStripFrame[],
    options: CaptureScreenshotStripOptions = {},
  ): string | null {
    assert.ok(
      frames.length > 0,
      `captureScreenshotStrip(${JSON.stringify(name)}): requires at least one frame`,
    );
    for (let idx = 0; idx < frames.length; idx++) {
      assertValidScreenshotFramebuffer(
        frames[idx].fb,
        `captureScreenshotStrip(${JSON.stringify(name)})[${idx}]`,
      );
    }
    const outDir = options.outDir ?? this.session.screenshotOutDir ?? SCREENSHOTS_DIR;
    const outPath = resolveScreenshotPath(name, outDir);
    if (!this.#shouldCaptureScreenshots(options.forceWrite)) {
      return null;
    }
    const stripFrames: JsLcdStripFrame[] = frames.map(frame => ({
      fb: frame.fb,
      ...(frame.label !== undefined ? { label: frame.label } : {}),
      ...(frame.theme !== undefined ? { theme: frame.theme } : {}),
    }));
    const stripOptions: JsLcdStripOptions = {
      theme: options.theme ?? "monochrome",
      scale: options.scale ?? 4,
      bezel: options.bezel ?? true,
      ...(options.layout !== undefined ? { layout: options.layout } : {}),
      ...(options.gap !== undefined ? { gap: options.gap } : {}),
    };
    writeLcdStripPng(outPath, stripFrames, stripOptions);
    return outPath;
  }
}

/** Base class resolving its patch stack from the latest firmware distribution snapshot. */
export class DistributionPresetTestCase extends RadioTestCase {
  static distributionPreset = "recommended";
  static includeAutomaticMain = true;
  static fillBuildVersion = true;
  static extraPatches: readonly string[] = [];
  static extraUpstreamPatches: readonly string[] = [];

  static _distributionSpec: DistributionStackSpec | null = null;
  static baselinePatches: readonly string[] = [];
  static distributionRevision = 0;
  static vsReply = "";

  static resolveDistributionSpec(
    this: typeof DistributionPresetTestCase,
    session: AcceptanceSession,
  ): DistributionStackSpec {
    return resolveDistributionPreset(session.latestDistribution(), this.distributionPreset, {
      includeAutomaticMain: this.includeAutomaticMain,
      extraPatches: this.extraPatches,
      extraUpstreamPatches: this.extraUpstreamPatches,
    });
  }

  static override _prepareStack(
    this: typeof DistributionPresetTestCase,
    session: AcceptanceSession,
  ): readonly [readonly string[], readonly string[]] {
    const spec = this.resolveDistributionSpec(session);
    this._distributionSpec = spec;
    this.baselinePatches = spec.baselineLocalPatches;
    this.resolvedPatches = spec.localPatches;
    this.resolvedUpstreamPatches = spec.upstreamPatches;
    this.distributionRevision = spec.revision;
    this.vsReply = spec.vsReply;
    return [spec.localPatches, spec.upstreamPatches];
  }

  static fillSlots(
    this: typeof DistributionPresetTestCase,
    main: Uint8Array,
    spec?: DistributionStackSpec | null,
  ): Uint8Array {
    const active = spec ?? this._distributionSpec;
    if (!active) throw new Error("distribution spec not resolved");
    return fillBuildVersionSlots(main, {
      menuCode: active.menuCode,
      verCode: active.verCode,
      vsReply: active.vsReply,
    });
  }

  static override stackImages(
    this: typeof DistributionPresetTestCase,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const spec = this._distributionSpec;
    if (!spec) throw new Error("distribution spec not resolved");
    let [main, panel] = session.buildStack(spec.localPatches, spec.upstreamPatches);
    if (this.fillBuildVersion) main = this.fillSlots(main, spec);
    if (this.stockPanel) panel = session.stockPanel;
    return [main, panel];
  }
}

export class RecommendedDistTestCase extends DistributionPresetTestCase {
  static override distributionPreset = "recommended";
  static override includeAutomaticMain = true;
  static override fillBuildVersion = true;
}

export class RecommendedModeKeysTestCase extends DistributionPresetTestCase {
  static override distributionPreset = "recommended-modekeys";
  static override includeAutomaticMain = true;
  static override fillBuildVersion = true;
}

export class RecommendedLayeredTestCase extends DistributionPresetTestCase {
  static override distributionPreset = "recommended";
  static override includeAutomaticMain = false;
  static override fillBuildVersion = false;
}

export class ReportedMainTestCase extends RadioTestCase {
  static override patches: readonly string[] = [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "shift-multi",
    "dual-tx-meter",
    "menu-bus",
    "band-filters",
    "softkey-pages",
    "data-wide-default",
  ];
  static override upstreamPatches: readonly string[] = [
    "ft891_voltmeter",
    "ft891_keyhook_chain",
    "ft891_bandupdown",
  ];
  static override stockPanel = true;
}

export class EmbeddedMainTestCase extends ReportedMainTestCase {
  static override patches: readonly string[] = [...ReportedMainTestCase.patches, "build-version"];
  static readonly vsReply =
    "VS2026-12-12,81cf2d0,0CC-000QW3,voltmeter,bandupdown,key-bus," +
    "menu-favorites,idle-multi,dual-tx-meter,band-filters,...;";

  static fillSlots(main: Uint8Array): Uint8Array {
    return fillBuildVersionSlots(main, {
      menuCode: Uint8Array.from(Buffer.from("0CC-000QW3", "ascii")),
      verCode: Uint8Array.from(Buffer.from("MAIN:0CC-000QW3+81CF", "ascii")),
      vsReply: EmbeddedMainTestCase.vsReply,
    });
  }

  static override stackImages(
    this: typeof EmbeddedMainTestCase,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main] = session.buildStack(this.patches, this.upstreamPatches);
    return [this.fillSlots(main), session.stockPanel];
  }
}

export interface DefineSuiteConfig {
  readonly patches?: readonly string[];
  readonly upstreamPatches?: readonly string[];
  readonly stockPanel?: boolean;
  readonly contractOverlays?: readonly ContractOverlaySpec[];
  readonly contractIgnoredByteSpans?: readonly (readonly [number, number])[];
  readonly stackFramSetup?: () => FramSetupSpec | null;
  readonly stackImages?: (session: AcceptanceSession) => readonly [Uint8Array, Uint8Array];
  readonly tests: Readonly<Record<string, (t: RadioTestCase) => void | Promise<void>>>;
}

/** Ergonomic functional helper for authoring a TypeScript acceptance suite. */
export function defineSuite(name: string, config: DefineSuiteConfig): typeof RadioTestCase {
  class DefinedSuite extends RadioTestCase {}
  Object.defineProperty(DefinedSuite, "name", { value: name });
  DefinedSuite.patches = config.patches ?? [];
  DefinedSuite.upstreamPatches = config.upstreamPatches ?? [];
  DefinedSuite.stockPanel = config.stockPanel ?? false;
  DefinedSuite.contractOverlays = config.contractOverlays ?? [];
  DefinedSuite.contractIgnoredByteSpans = config.contractIgnoredByteSpans ?? [];
  if (config.stackFramSetup) {
    DefinedSuite.stackFramSetup = config.stackFramSetup;
  }
  if (config.stackImages) {
    DefinedSuite.stackImages = config.stackImages;
  }
  for (const [testName, fn] of Object.entries(config.tests)) {
    const methodName = testName.startsWith("test") ? testName : `test_${testName}`;
    (DefinedSuite.prototype as unknown as Record<string, unknown>)[methodName] = function (
      this: RadioTestCase,
    ) {
      return fn(this);
    };
  }
  return DefinedSuite;
}

// --- Discovery, work items, sharding & execution ---

function matchesAnyFilter(path: string, patchesDir: string, filters: readonly string[]): boolean {
  const rel = relative(ROOT, path).split("\\").join("/");
  const parent = dirname(path);
  const patchName =
    dirname(parent) === patchesDir ? basename(parent) : basename(path).replace(/\.(?:ts|py)$/, "");
  return filters.some(f => f === patchName || rel.includes(f));
}

const SCREENSHOT_FILTER_ALIASES: Readonly<Record<string, readonly string[]>> = {
  "swr-replay": ["test-swr-session"],
};

/** Find per-patch `patches/<slug>/test-acceptance.ts` and `tests/acceptance/test-*.ts`. */
export function discoverAcceptanceModules(
  filters: readonly string[] = [],
  options: { allowEmpty?: boolean; screenshotsOnly?: boolean } = {},
): string[] {
  const found: string[] = [];
  const patchesDir = join(ROOT, "patches");
  if (isDir(patchesDir)) {
    const entries = readdirSync(patchesDir, { withFileTypes: true })
      .filter(e => e.isDirectory())
      .map(e => e.name)
      .sort(cmpAscii);
    for (const name of entries) {
      const cand = join(patchesDir, name, "test-acceptance.ts");
      if (isFile(cand)) found.push(cand);
    }
  }
  const accDir = join(ROOT, "tests", "acceptance");
  if (isDir(accDir)) {
    const files = readdirSync(accDir)
      .filter(f => f.startsWith("test-") && f.endsWith(".ts") && !f.endsWith(".test.ts"))
      .sort(cmpAscii);
    for (const f of files) {
      const cand = join(accDir, f);
      if (isFile(cand)) found.push(cand);
    }
  }

  if (filters.length === 0) return found;
  const effectiveFilters = options.screenshotsOnly
    ? filters.flatMap(f =>
        Object.hasOwn(SCREENSHOT_FILTER_ALIASES, f) ? [f, ...SCREENSHOT_FILTER_ALIASES[f]] : [f],
      )
    : filters;
  const selected = found.filter(p => matchesAnyFilter(p, patchesDir, effectiveFilters));
  if (selected.length === 0 && !options.allowEmpty) {
    throw new Error(`no acceptance test modules matched filter(s): ${filters.join(", ")}`);
  }
  return selected;
}

export function parseJobs(raw: string | number | null | undefined): number {
  const defaultJobs = Math.max(1, availableParallelism());
  if (raw === null || raw === undefined) return defaultJobs;
  if (typeof raw === "number") {
    if (!Number.isInteger(raw) || raw < 1) {
      throw new Error(`--jobs must be a positive integer or 'auto', got ${JSON.stringify(raw)}`);
    }
    return raw;
  }
  const text = raw.trim().toLowerCase();
  if (!text || text === "auto") return defaultJobs;
  if (!/^-?\d+$/.test(text)) {
    throw new Error(`--jobs must be a positive integer or 'auto', got ${JSON.stringify(raw)}`);
  }
  const val = Number.parseInt(text, 10);
  if (val < 1) throw new Error(`--jobs must be >= 1, got ${val}`);
  return val;
}

export function parseShard(raw: string | null | undefined): readonly [number, number] {
  if (raw === null || raw === undefined || !raw.trim()) return [1, 1];
  const text = raw.trim();
  const parts = text.split("/");
  if (parts.length !== 2) {
    throw new Error(`--shard must have the form K/N (e.g. 1/2), got ${JSON.stringify(raw)}`);
  }
  if (!/^-?\d+$/.test(parts[0]) || !/^-?\d+$/.test(parts[1])) {
    throw new Error(`--shard must have integer K/N values, got ${JSON.stringify(raw)}`);
  }
  const idx = Number.parseInt(parts[0], 10);
  const total = Number.parseInt(parts[1], 10);
  if (total < 1 || idx < 1 || idx > total) {
    throw new Error(`--shard requires 1 <= K <= N and N >= 1, got ${JSON.stringify(raw)}`);
  }
  return [idx, total];
}

export interface WorkItem {
  readonly modPath: string;
  readonly rel: string;
  readonly className: string;
  readonly methodNames: readonly string[];
  readonly weight: number;
  readonly label: string;
}

const PER_TEST_WEIGHT_OVERRIDES: Readonly<Record<string, number>> = {
  "patches/panel-relay/test-acceptance.ts": 6,
  "patches/atas-tune/test-acceptance.ts": 6,
  "patches/cat-atas-tune/test-acceptance.ts": 6,
  "patches/swr-sweep/test-acceptance.ts": 4,
  "patches/function-pages/test-acceptance.ts": 4,
  "patches/dynamic-power/test-acceptance.ts": 4,
  "patches/voice-memory-repeat/test-acceptance.ts": 4,
  "tests/acceptance/test-bench-kit.ts": 4,
  "tests/acceptance/test-pota-and-digital.ts": 4,
  "patches/menu-favorites/test-acceptance.ts": 3,
  "patches/mode-select/test-acceptance.ts": 3,
  "patches/shift-multi/test-acceptance.ts": 3,
  "patches/softkey-pages/test-acceptance.ts": 3,
  "patches/swr-plot/test-acceptance.ts": 3,
  "tests/acceptance/test-operator-controls.ts": 3,
  "tests/acceptance/test-tx-and-display-coexistence.ts": 3,
  "patches/quick-tune/test-acceptance.ts": 2,
};

const MAX_CLASS_CHUNK_OVERRIDES: Readonly<Record<string, number>> = {
  "patches/cat-atas-tune/test-acceptance.ts": 1,
  "patches/atas-tune/test-acceptance.ts": 1,
  "patches/menu-favorites/test-acceptance.ts": 2,
  "patches/panel-relay/test-acceptance.ts": 2,
  "patches/swr-sweep/test-acceptance.ts": 2,
  "patches/function-pages/test-acceptance.ts": 2,
  "patches/dynamic-power/test-acceptance.ts": 2,
  "patches/voice-memory-repeat/test-acceptance.ts": 2,
  "patches/shift-multi/test-acceptance.ts": 2,
  "patches/softkey-pages/test-acceptance.ts": 2,
  "patches/mode-select/test-acceptance.ts": 2,
  "tests/acceptance/test-bench-kit.ts": 2,
  "tests/acceptance/test-pota-and-digital.ts": 1,
  "tests/acceptance/test-operator-controls.ts": 2,
  "tests/acceptance/test-tx-and-display-coexistence.ts": 2,
};

function isTestCaseClass(val: unknown): val is typeof AcceptanceTestCase {
  if (typeof val !== "function") return false;
  let proto: unknown = val.prototype;
  while (proto !== null && proto !== undefined) {
    if (proto === AcceptanceTestCase.prototype) return true;
    proto = Object.getPrototypeOf(proto);
  }
  return false;
}

function collectTestMethods(cls: typeof AcceptanceTestCase): string[] {
  const names = new Set<string>();
  let proto: object | null = cls.prototype;
  while (proto !== null && proto !== AcceptanceTestCase.prototype && proto !== RadioTestCase.prototype) {
    for (const key of Object.getOwnPropertyNames(proto)) {
      if (key === "constructor") continue;
      if (!/^test(?:_|[A-Z])/.test(key)) continue;
      const desc = Object.getOwnPropertyDescriptor(proto, key);
      if (desc && typeof desc.value === "function") {
        names.add(key);
      }
    }
    proto = Object.getPrototypeOf(proto);
  }
  return [...names].sort(cmpAscii);
}

const loadedModuleCache = new Map<string, Record<string, typeof AcceptanceTestCase>>();

async function loadTestClassesFromModule(
  modPath: string,
): Promise<Record<string, typeof AcceptanceTestCase>> {
  const resolvedPath = resolve(modPath);
  const cached = loadedModuleCache.get(resolvedPath);
  if (cached !== undefined) return cached;
  const mod = (await import(pathToFileURL(resolvedPath).href)) as Record<string, unknown>;
  const classes: Record<string, typeof AcceptanceTestCase> = {};
  for (const [exportName, val] of Object.entries(mod)) {
    if (!isTestCaseClass(val)) continue;
    if (val === AcceptanceTestCase || val === RadioTestCase) continue;
    const methods = collectTestMethods(val);
    if (methods.length === 0) continue;
    const clsName = val.name || exportName;
    classes[clsName] = val;
  }
  loadedModuleCache.set(resolvedPath, classes);
  return classes;
}

/** Split acceptance modules into balanced class/method chunks for parallel execution. */
export async function buildWorkItems(
  modules: readonly string[],
  options: { pattern?: string | null; maxClassChunk?: number; screenshotsOnly?: boolean } = {},
): Promise<WorkItem[]> {
  const { pattern = null, maxClassChunk = 4, screenshotsOnly = false } = options;
  if (maxClassChunk < 1) {
    throw new Error(`maxClassChunk must be >= 1, got ${maxClassChunk}`);
  }
  const items: WorkItem[] = [];
  for (const modPath of modules) {
    const absPath = resolve(modPath);
    const rel = absPath.startsWith(ROOT + "/")
      ? relative(ROOT, absPath).split("\\").join("/")
      : absPath;
    const classes = await loadTestClassesFromModule(absPath);
    const perTestWeight = PER_TEST_WEIGHT_OVERRIDES[rel] ?? 1;
    const chunkLimit = Math.min(maxClassChunk, MAX_CLASS_CHUNK_OVERRIDES[rel] ?? maxClassChunk);

    for (const clsName of Object.keys(classes).sort(cmpAscii)) {
      const cls = classes[clsName];
      const allMethods = collectTestMethods(cls);
      const screenshotFiltered = screenshotsOnly
        ? allMethods.filter(m => m.startsWith("testDocScreenshot"))
        : allMethods;
      const methods = pattern
        ? screenshotFiltered.filter(m => `${rel}.${clsName}.${m}`.includes(pattern))
        : screenshotFiltered;
      if (methods.length === 0) continue;
      const totalChunks = Math.ceil(methods.length / chunkLimit);
      for (let chunkIdx = 0; chunkIdx < totalChunks; chunkIdx++) {
        const chunk = methods.slice(chunkIdx * chunkLimit, (chunkIdx + 1) * chunkLimit);
        const suffix = totalChunks > 1 ? ` [${chunkIdx + 1}/${totalChunks}]` : "";
        const label = `${rel}::${clsName}${suffix}`;
        const weight = chunk.length * perTestWeight;
        items.push({
          modPath: absPath,
          rel,
          className: clsName,
          methodNames: chunk,
          weight,
          label,
        });
      }
    }
  }
  items.sort((a, b) => b.weight - a.weight || cmpAscii(a.label, b.label));
  return items;
}

/** Deterministically partition work items into `shardTotal` balanced buckets (LPT). */
export function selectShard(
  items: readonly WorkItem[],
  shardIndex: number,
  shardTotal: number,
): WorkItem[] {
  if (shardTotal < 1 || shardIndex < 1 || shardIndex > shardTotal) {
    throw new Error(`invalid shard ${shardIndex}/${shardTotal}`);
  }
  if (shardTotal === 1) return [...items];
  const ordered = [...items].sort((a, b) => b.weight - a.weight || cmpAscii(a.label, b.label));
  const buckets: WorkItem[][] = Array.from({ length: shardTotal }, () => []);
  const loads = new Array<number>(shardTotal).fill(0);
  for (const item of ordered) {
    let target = 0;
    for (let i = 1; i < shardTotal; i++) {
      if (
        loads[i] < loads[target] ||
        (loads[i] === loads[target] && buckets[i].length < buckets[target].length)
      ) {
        target = i;
      }
    }
    buckets[target].push(item);
    loads[target] += item.weight;
  }
  return buckets[shardIndex - 1];
}

export interface WorkItemResult {
  readonly module: string;
  readonly testsRun: number;
  readonly ok: boolean;
  readonly failures: number;
  readonly errors: number;
  readonly skipped: number;
  readonly contractsVerified: number;
  readonly elapsed: number;
  readonly output: string;
}

function formatErrorForLog(err: unknown): string {
  if (err instanceof ContractFailure) {
    return `${err.name}: ${err.message}`;
  }
  if (err instanceof Error) {
    return err.stack ?? `${err.name}: ${err.message}`;
  }
  return String(err);
}

/** Execute one work item (one class chunk) inside the current process's active session. */
export async function runWorkItemInProcess(
  item: WorkItem,
  verbosity: number,
): Promise<WorkItemResult> {
  const classes = await loadTestClassesFromModule(item.modPath);
  const cls = classes[item.className];
  if (!cls) {
    return {
      module: item.label,
      testsRun: 0,
      ok: true,
      failures: 0,
      errors: 0,
      skipped: 0,
      contractsVerified: 0,
      elapsed: 0,
      output: "",
    };
  }

  const t0 = performance.now();
  const verifiedBefore = activeSession ? activeSession.contractsVerifiedCount : 0;
  const outLines: string[] = [];
  let testsRun = 0;
  let failures = 0;
  let errors = 0;
  let skipped = 0;

  let setUpClassOk = false;
  try {
    await cls.setUpClass();
    setUpClassOk = true;
  } catch (err) {
    if (err instanceof SkipTestError) {
      skipped += item.methodNames.length;
      if (verbosity >= 2) {
        outLines.push(`SKIP: ${item.className} (${err.message})`);
      }
    } else {
      errors += 1;
      outLines.push(`ERROR: setUpClass (${item.rel}.${item.className})`);
      outLines.push(formatErrorForLog(err));
    }
  }

  if (setUpClassOk) {
    try {
      for (const methodName of item.methodNames) {
        const scenario = `${item.rel.replace(/\.ts$/, "").replaceAll("/", ".")}.${item.className}.${methodName}`;
        const inst = new cls();
        inst._setTestId(scenario);
        testsRun += 1;

        let testErr: unknown = null;
        let isSkip = false;
        let setUpDone = false;

        try {
          await inst.setUp();
          setUpDone = true;
          const fn = (inst as unknown as Record<string, () => unknown>)[methodName];
          await fn.call(inst);
        } catch (err) {
          if (err instanceof SkipTestError) {
            isSkip = true;
            skipped += 1;
            if (verbosity >= 2) outLines.push(`${methodName} (${item.className}) ... skipped ${JSON.stringify(err.message)}`);
          } else {
            testErr = err;
          }
        } finally {
          if (setUpDone) {
            try {
              await inst.tearDown();
            } catch (tdErr) {
              if (testErr === null && !isSkip) {
                testErr = tdErr;
              }
            }
          }
        }

        if (testErr !== null) {
          const isAssertion =
            testErr instanceof assert.AssertionError ||
            (testErr instanceof Error && testErr.name === "AssertionError");
          if (isAssertion) {
            failures += 1;
            if (verbosity >= 2) outLines.push(`${methodName} (${item.className}) ... FAIL`);
            outLines.push(`FAIL: ${methodName} (${scenario})`);
          } else {
            errors += 1;
            if (verbosity >= 2) outLines.push(`${methodName} (${item.className}) ... ERROR`);
            outLines.push(`ERROR: ${methodName} (${scenario})`);
          }
          outLines.push(formatErrorForLog(testErr));
        } else if (!isSkip && verbosity >= 2) {
          outLines.push(`${methodName} (${item.className}) ... ok`);
        }
      }
    } finally {
      try {
        await cls.tearDownClass();
      } catch (err) {
        errors += 1;
        outLines.push(`ERROR: tearDownClass (${item.rel}.${item.className})`);
        outLines.push(formatErrorForLog(err));
      }
    }
  }

  const elapsed = (performance.now() - t0) / 1000;
  const verifiedAfter = activeSession ? activeSession.contractsVerifiedCount : 0;
  const ok = failures === 0 && errors === 0;
  return {
    module: item.label,
    testsRun,
    ok,
    failures,
    errors,
    skipped,
    contractsVerified: verifiedAfter - verifiedBefore,
    elapsed,
    output: outLines.join("\n"),
  };
}

// --- Precompiling patches & parallel child worker pool ---

interface SerializedRegion {
  address: number;
  hex: string;
  erased: boolean;
  expectHex: string | null;
}

type SerializedCompiledMap = Record<string, Record<string, SerializedRegion[]>>;

function serializeCompiledPatches(
  compiled: Readonly<Record<string, Readonly<Record<string, readonly Region[]>>>>,
): SerializedCompiledMap {
  const out: SerializedCompiledMap = {};
  for (const [patchName, boards] of Object.entries(compiled)) {
    const bOut: Record<string, SerializedRegion[]> = {};
    for (const [board, regs] of Object.entries(boards)) {
      bOut[board] = regs.map(r => ({
        address: r.address,
        hex: bytesToHex(r.data),
        erased: r.erased,
        expectHex: r.expect ? bytesToHex(r.expect) : null,
      }));
    }
    out[patchName] = bOut;
  }
  return out;
}

function deserializeCompiledPatches(
  raw: SerializedCompiledMap,
): Record<string, Record<string, Region[]>> {
  const out: Record<string, Record<string, Region[]>> = {};
  for (const [patchName, boards] of Object.entries(raw)) {
    const bOut: Record<string, Region[]> = {};
    for (const [board, regs] of Object.entries(boards)) {
      bOut[board] = regs.map(r => ({
        address: r.address,
        data: hexToBytes(r.hex),
        erased: r.erased,
        expect: r.expectHex ? hexToBytes(r.expectHex) : null,
      }));
    }
    out[patchName] = bOut;
  }
  return out;
}

/** Compile local patches once in the parent so sibling workers skip linking. */
export function precompileLocalPatches(
  gccImage: string | null,
): Record<string, Record<string, Region[]>> {
  const patchesDir = join(ROOT, "patches");
  if (!isDir(patchesDir)) return {};
  let bindir: string;
  try {
    bindir = binutilsDir();
  } catch {
    return {};
  }
  const compiled: Record<string, Record<string, Region[]>> = {};
  const tmp = mkdtempSync(join(tmpdir(), "ft891-accept-precompile-"));
  try {
    const dirs = readdirSync(patchesDir, { withFileTypes: true })
      .filter(e => e.isDirectory())
      .map(e => e.name)
      .sort(cmpAscii);
    for (const name of dirs) {
      const specPath = join(patchesDir, name, "patch.toml");
      if (!isFile(specPath)) continue;
      const spec = readSpec(specPath);
      const h8Targets = Object.entries(spec.targets).filter(([b]) => b !== "dsp");
      if (h8Targets.length === 0) continue;
      const hasCSrc = h8Targets.some(([, target]) =>
        target.places.some(p => p.sources.some(s => s.endsWith(".c"))),
      );
      if (hasCSrc && !gccImage) continue;
      const boardMap: Record<string, Region[]> = {};
      for (const [board, target] of h8Targets) {
        const work = join(tmp, `${name}-${board}`);
        const linked = linkTarget(target, spec.root, bindir, gccImage, work);
        boardMap[board] = [...linked, ...target.edits].sort((a, b) => a.address - b.address);
      }
      compiled[name] = boardMap;
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
  return compiled;
}

interface WorkerInitPayload {
  readonly stockMainPath: string;
  readonly stockPanelPath: string;
  readonly stockDspPath: string | null;
  readonly studyDir: string;
  readonly flashPatchesDir: string | null;
  readonly gccImage: string | null;
  readonly snapshotCacheDir: string;
  readonly compiledPath: string;
  readonly assertContracts: readonly string[];
  readonly verbosity: number;
  readonly captureScreenshots: boolean;
}

type WorkerInboundMsg =
  | { type: "run"; item: WorkItem }
  | { type: "shutdown" };

type WorkerOutboundMsg =
  | { type: "ready" }
  | { type: "result"; result: WorkItemResult }
  | { type: "fatal"; message: string };

async function runWorkerMain(initFile: string): Promise<number> {
  const cfg = JSON.parse(readFileSync(initFile, "utf8")) as WorkerInitPayload;
  const stockMain = readFileSync(cfg.stockMainPath);
  const stockPanel = readFileSync(cfg.stockPanelPath);
  const stockDsp = cfg.stockDspPath ? readFileSync(cfg.stockDspPath) : null;
  const compiledPatches = deserializeCompiledPatches(
    JSON.parse(readFileSync(cfg.compiledPath, "utf8")) as SerializedCompiledMap,
  );
  const radiosimMod = createRadioSimModule(cfg.studyDir);
  const session = new AcceptanceSession({
    stockMain,
    stockPanel,
    radiosimMod,
    studyDir: cfg.studyDir,
    gccImage: cfg.gccImage,
    flashPatchesDir: cfg.flashPatchesDir,
    snapshotCacheDir: cfg.snapshotCacheDir,
    compiledPatches,
    assertContracts: cfg.assertContracts,
    stockDsp,
    captureScreenshots: cfg.captureScreenshots,
  });
  setActiveSession(session);

  return await new Promise<number>(resolveExit => {
    const send = (msg: WorkerOutboundMsg) => {
      if (typeof process.send === "function") process.send(msg);
    };

    const onMessage = async (msg: WorkerInboundMsg) => {
      if (msg.type === "shutdown") {
        process.off("message", onMessage);
        setActiveSession(null);
        session.close();
        if (process.connected) process.disconnect();
        resolveExit(0);
        return;
      }
      if (msg.type === "run") {
        try {
          const result = await runWorkItemInProcess(msg.item, cfg.verbosity);
          send({ type: "result", result });
        } catch (err) {
          send({
            type: "fatal",
            message: err instanceof Error ? (err.stack ?? err.message) : String(err),
          });
        }
      }
    };

    process.on("message", onMessage);

    send({ type: "ready" });
  });
}

export interface SuiteRunSummary {
  readonly exitCode: number;
  readonly testsRun: number;
  readonly contractsVerified: number;
  readonly failures: number;
  readonly errors: number;
  readonly skipped: number;
  readonly chunksExecuted: number;
  readonly elapsedS: number;
  readonly results: readonly WorkItemResult[];
}

function logWorkItemResult(res: WorkItemResult): void {
  const status = !res.ok ? "FAIL" : res.testsRun === 0 && res.skipped > 0 ? "SKIP" : "PASS";
  const detail =
    res.skipped > 0 ? `${res.testsRun} tests, ${res.skipped} skipped` : `${res.testsRun} tests`;
  process.stderr.write(`=== [${status}] ${res.module} (${detail}, ${res.elapsed.toFixed(1)}s) ===\n`);
  if (res.output) {
    process.stderr.write(`${res.output.trimEnd()}\n`);
  }
}

async function runWorkItemsParallel(
  items: readonly WorkItem[],
  options: {
    jobs: number;
    stockMain: Uint8Array;
    stockPanel: Uint8Array;
    studyDir: string;
    flashPatchesDir: string | null;
    gccImage: string | null;
    verbosity: number;
    assertContracts: readonly AcceptanceContractName[];
    stockDsp: Uint8Array | null;
    allowZeroContracts?: boolean;
    captureScreenshots?: boolean;
  },
): Promise<SuiteRunSummary> {
  const {
    jobs,
    stockMain,
    stockPanel,
    studyDir,
    flashPatchesDir,
    gccImage,
    verbosity,
    assertContracts,
    stockDsp,
    allowZeroContracts = false,
    captureScreenshots = false,
  } = options;

  if (items.length === 0) {
    if (assertContracts.length > 0 && !allowZeroContracts) {
      process.stderr.write(
        "test-acceptance: --assert-contracts matched 0 tests (unselected/skipped != passed)\n",
      );
      return {
        exitCode: 1,
        testsRun: 0,
        contractsVerified: 0,
        failures: 0,
        errors: 0,
        skipped: 0,
        chunksExecuted: 0,
        elapsedS: 0,
        results: [],
      };
    }
    process.stderr.write(
      "\nAcceptance summary (0 tests) across 0 chunks (0 workers) in 0.0s — OK\n",
    );
    return {
      exitCode: 0,
      testsRun: 0,
      contractsVerified: 0,
      failures: 0,
      errors: 0,
      skipped: 0,
      chunksExecuted: 0,
      elapsedS: 0,
      results: [],
    };
  }

  const workerCount = Math.min(jobs, items.length);
  const tAll = performance.now();
  const compiledPatches = precompileLocalPatches(gccImage);
  const runTmp = mkdtempSync(join(tmpdir(), "ft891-accept-run-"));
  const snapDir = join(runTmp, "snaps");
  mkdirSync(snapDir, { recursive: true });

  const stockMainPath = join(runTmp, "stock-main.bin");
  const stockPanelPath = join(runTmp, "stock-panel.bin");
  const stockDspPath = stockDsp ? join(runTmp, "stock-dsp.dat") : null;
  const compiledPath = join(runTmp, "compiled.json");
  const initPath = join(runTmp, "worker-init.json");

  writeFileSync(stockMainPath, stockMain);
  writeFileSync(stockPanelPath, stockPanel);
  if (stockDsp && stockDspPath) writeFileSync(stockDspPath, stockDsp);
  writeFileSync(compiledPath, JSON.stringify(serializeCompiledPatches(compiledPatches)), "utf8");
  const initPayload: WorkerInitPayload = {
    stockMainPath,
    stockPanelPath,
    stockDspPath,
    studyDir,
    flashPatchesDir,
    gccImage,
    snapshotCacheDir: snapDir,
    compiledPath,
    assertContracts,
    verbosity,
    captureScreenshots,
  };
  writeFileSync(initPath, JSON.stringify(initPayload), "utf8");

  let totalTests = 0;
  let totalFailures = 0;
  let totalErrors = 0;
  let totalSkipped = 0;
  let totalContractsVerified = 0;
  let chunksExecuted = 0;
  let allOk = true;
  const results: WorkItemResult[] = [];
  const queue = [...items];
  const scriptPath = resolve(import.meta.filename);

  try {
    await new Promise<void>((resolvePool, rejectPool) => {
      let activeWorkers = workerCount;
      let settled = false;

      const finish = (err?: Error) => {
        if (settled) return;
        settled = true;
        if (err) rejectPool(err);
        else resolvePool();
      };

      for (let w = 0; w < workerCount; w++) {
        const child = fork(scriptPath, ["--_worker", initPath], {
          stdio: ["ignore", "inherit", "inherit", "ipc"],
        });
        let currentItem: WorkItem | null = null;
        let shuttingDown = false;

        const dispatchNext = () => {
          const next = queue.shift();
          if (next) {
            currentItem = next;
            child.send({ type: "run", item: next } satisfies WorkerInboundMsg);
          } else {
            currentItem = null;
            shuttingDown = true;
            child.send({ type: "shutdown" } satisfies WorkerInboundMsg);
          }
        };

        child.on("message", (msg: WorkerOutboundMsg) => {
          if (msg.type === "ready") {
            dispatchNext();
            return;
          }
          if (msg.type === "result") {
            const res = msg.result;
            results.push(res);
            if (!(res.testsRun === 0 && res.ok && res.skipped === 0)) {
              chunksExecuted += 1;
              totalTests += res.testsRun;
              totalFailures += res.failures;
              totalErrors += res.errors;
              totalSkipped += res.skipped;
              totalContractsVerified += res.contractsVerified;
              if (!res.ok) allOk = false;
              logWorkItemResult(res);
            }
            dispatchNext();
            return;
          }
          if (msg.type === "fatal") {
            allOk = false;
            totalErrors += 1;
            process.stderr.write(
              `=== [FAIL] ${currentItem?.label ?? "worker"} (worker fatal error) ===\n${msg.message}\n`,
            );
            dispatchNext();
          }
        });

        child.on("error", err => {
          finish(err);
        });

        child.on("exit", (code, signal) => {
          if (!shuttingDown || code !== 0 || signal !== null) {
            allOk = false;
            totalErrors += 1;
            const reason = !shuttingDown
              ? `worker exited prematurely before shutdown (code=${code} signal=${signal})`
              : `worker exited code=${code} signal=${signal}`;
            process.stderr.write(`=== [FAIL] ${currentItem?.label ?? "worker"} (${reason}) ===\n`);
          }
          activeWorkers -= 1;
          if (activeWorkers === 0) finish();
        });
      }
    });
    if (queue.length > 0) {
      allOk = false;
      totalErrors += queue.length;
      process.stderr.write(
        `=== [FAIL] acceptance worker pool exited with ${queue.length} unfinished work item(s): ` +
          `${queue.map(item => item.label).join(", ")} ===\n`,
      );
    }
  } finally {
    rmSync(runTmp, { recursive: true, force: true });
  }

  const wallS = (performance.now() - tAll) / 1000;
  if (assertContracts.length > 0 && totalContractsVerified === 0 && !allowZeroContracts) {
    allOk = false;
    process.stderr.write(
      "test-acceptance: --assert-contracts verified 0 tests (unselected/skipped != passed)\n",
    );
  }
  const summaryParts = [`${totalTests} tests`];
  if (assertContracts.length > 0) summaryParts.push(`contracts_verified=${totalContractsVerified}`);
  if (totalFailures > 0) summaryParts.push(`failures=${totalFailures}`);
  if (totalErrors > 0) summaryParts.push(`errors=${totalErrors}`);
  if (totalSkipped > 0) summaryParts.push(`skipped=${totalSkipped}`);
  const verdict = allOk ? "OK" : "FAILED";
  process.stderr.write(
    `\nAcceptance summary (${summaryParts.join(", ")}) across ` +
      `${chunksExecuted} chunks (${workerCount} workers) in ${wallS.toFixed(1)}s — ${verdict}\n`,
  );

  return {
    exitCode: allOk ? 0 : 1,
    testsRun: totalTests,
    contractsVerified: totalContractsVerified,
    failures: totalFailures,
    errors: totalErrors,
    skipped: totalSkipped,
    chunksExecuted,
    elapsedS: wallS,
    results,
  };
}

// --- CLI parsing & entrypoint ---

export interface ParsedAcceptanceCliArgs {
  zip: string | null;
  main: string | null;
  panel: string | null;
  dsp: string | null;
  studyDir: string | null;
  flashDir: string | null;
  verifyFlashPin: boolean;
  gccImage: string | null;
  jobs: string;
  shard: string | null;
  quiet: boolean;
  pattern: string | null;
  assertContracts: boolean;
  contracts: string[] | null;
  screenshots: boolean;
  jsonReport: string | null;
  workerInit: string | null;
  filters: string[];
  help: boolean;
}

const USAGE = `usage: test-acceptance [-h] [--zip ZIP] [--main MAIN] [--panel PANEL] [--dsp DSP]
                       [--study-dir STUDY_DIR] [--flash-dir FLASH_DIR] [--verify-flash-pin]
                       [--gcc-image GCC_IMAGE] [-j JOBS] [--shard K/N] [-q] [-k PATTERN]
                       [--assert-contracts] [--contract NAME] [--screenshots] [--suite FILTER]
                       [--json-report PATH]
                       [filters ...]

Run dual-MCU acceptance tests for FT-891 patches using RadioSim (ft891-sim-napi).
`;

export function parseCliArgs(argv: readonly string[]): ParsedAcceptanceCliArgs {
  let zip: string | null = null;
  let mainPath: string | null = null;
  let panel: string | null = null;
  let dsp: string | null = null;
  let studyDir: string | null = null;
  let flashDir: string | null = null;
  let verifyFlashPin = false;
  let gccImage: string | null = process.env.FT891_GCC_IMAGE || null;
  let jobs = process.env.FT891_ACCEPTANCE_JOBS || "auto";
  let shard: string | null = process.env.FT891_ACCEPTANCE_SHARD || null;
  let quiet = false;
  let pattern: string | null = null;
  let assertContracts = false;
  let contracts: string[] | null = null;
  let screenshots = false;
  let jsonReport: string | null = null;
  let workerInit: string | null = null;
  const filters: string[] = [];
  let positionalOnly = false;

  const takeValue = (flag: string, i: number): [string, number] => {
    if (i + 1 >= argv.length) throw new Error(`${flag} requires a value`);
    return [argv[i + 1], i + 1];
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (positionalOnly) {
      filters.push(arg);
      continue;
    }
    if (arg === "--") {
      positionalOnly = true;
      continue;
    }
    if (arg === "-h" || arg === "--help") {
      return {
        zip,
        main: mainPath,
        panel,
        dsp,
        studyDir,
        flashDir,
        verifyFlashPin,
        gccImage,
        jobs,
        shard,
        quiet,
        pattern,
        assertContracts,
        contracts,
        screenshots,
        jsonReport,
        workerInit,
        filters,
        help: true,
      };
    }
    if (arg === "--verify-flash-pin") {
      verifyFlashPin = true;
      continue;
    }
    if (arg === "-q" || arg === "--quiet") {
      quiet = true;
      continue;
    }
    if (arg === "--assert-contracts") {
      assertContracts = true;
      continue;
    }
    if (arg === "--screenshots") {
      screenshots = true;
      continue;
    }

    const eqIdx = arg.indexOf("=");
    const flag = eqIdx >= 0 ? arg.slice(0, eqIdx) : arg;
    const inlineVal = eqIdx >= 0 ? arg.slice(eqIdx + 1) : null;
    const nextVal = (): string => {
      if (inlineVal !== null) return inlineVal;
      const [v, nextI] = takeValue(flag, i);
      i = nextI;
      return v;
    };

    if (flag === "--zip" || flag === "--stock-zip") {
      zip = nextVal();
    } else if (flag === "--main") {
      mainPath = nextVal();
    } else if (flag === "--panel") {
      panel = nextVal();
    } else if (flag === "--dsp") {
      dsp = nextVal();
    } else if (flag === "--study-dir") {
      studyDir = nextVal();
    } else if (flag === "--flash-dir") {
      flashDir = nextVal();
    } else if (flag === "--gcc-image") {
      gccImage = nextVal();
    } else if (flag === "-j" || flag === "--jobs") {
      jobs = nextVal();
    } else if (flag === "--shard") {
      shard = nextVal();
    } else if (flag === "-k") {
      pattern = nextVal();
    } else if (flag === "--contract") {
      if (contracts === null) contracts = [];
      contracts.push(nextVal());
    } else if (flag === "--suite") {
      filters.push(nextVal());
    } else if (flag === "--json-report") {
      jsonReport = nextVal();
    } else if (flag === "--_worker") {
      workerInit = nextVal();
    } else if (arg.startsWith("-")) {
      throw new Error(`unrecognized argument: ${arg}`);
    } else {
      filters.push(arg);
    }
  }

  return {
    zip,
    main: mainPath,
    panel,
    dsp,
    studyDir,
    flashDir,
    verifyFlashPin,
    gccImage,
    jobs,
    shard,
    quiet,
    pattern,
    assertContracts,
    contracts,
    screenshots,
    jsonReport,
    workerInit,
    filters,
    help: false,
  };
}

export async function main(argv: readonly string[] = process.argv.slice(2)): Promise<number> {
  let args: ParsedAcceptanceCliArgs;
  try {
    args = parseCliArgs(argv);
  } catch (err) {
    process.stderr.write(
      `test-acceptance: ${err instanceof Error ? err.message : String(err)}\n${USAGE}`,
    );
    return 2;
  }

  if (args.workerInit !== null) {
    return await runWorkerMain(args.workerInit);
  }

  if (args.help) {
    process.stdout.write(USAGE);
    return 0;
  }

  if (args.verifyFlashPin) {
    try {
      const flashPatchesDir = discoverFlashPatchesDir(args.flashDir);
      if (flashPatchesDir === null) {
        throw new AcceptanceConfigError(
          `No 891flash patches directory configured. Pass --flash-dir /path/to/891flash (at ${FLASH_REVISION}) or set FT891_FLASH_DIR.`,
        );
      }
      const verified = verifyFlashPinDir(flashPatchesDir);
      process.stdout.write(
        `Verified ${verified.length} pinned upstream patches in ${flashPatchesDir} ` +
          `(rwjblue/891flash@${FLASH_PIN.revision.slice(0, 12)})\n`,
      );
      return 0;
    } catch (err) {
      process.stderr.write(`test-acceptance: ${err instanceof Error ? err.message : String(err)}\n`);
      return 2;
    }
  }

  const zipPath = args.zip
    ? expandHome(args.zip)
    : process.env.FT891_STOCK_ZIP
      ? expandHome(process.env.FT891_STOCK_ZIP)
      : null;
  const mainPath = args.main
    ? expandHome(args.main)
    : process.env.FT891_MAIN_BIN
      ? expandHome(process.env.FT891_MAIN_BIN)
      : null;
  const panelPath = args.panel
    ? expandHome(args.panel)
    : process.env.FT891_PANEL_BIN
      ? expandHome(process.env.FT891_PANEL_BIN)
      : null;
  const dspPath = args.dsp
    ? expandHome(args.dsp)
    : process.env.FT891_DSP_DAT
      ? expandHome(process.env.FT891_DSP_DAT)
      : null;

  let assertContracts: AcceptanceContractName[];
  let jobs: number;
  let shardIndex: number;
  let shardTotal: number;
  let tsModules: string[];

  try {
    if (args.contracts !== null) {
      assertContracts = parseAssertContracts(args.contracts);
    } else if (args.assertContracts) {
      assertContracts = parseAssertContracts([]);
    } else {
      assertContracts = [];
    }
    jobs = parseJobs(args.jobs);
    [shardIndex, shardTotal] = parseShard(args.shard);
    tsModules = discoverAcceptanceModules(args.filters, { screenshotsOnly: args.screenshots });
  } catch (err) {
    process.stderr.write(`test-acceptance: ${err instanceof Error ? err.message : String(err)}\n`);
    return 2;
  }

  let tsSummary: SuiteRunSummary;
  const verbosity = args.quiet ? 1 : 2;

  let stockMain: Uint8Array;
  let stockPanel: Uint8Array;
  let stockDsp: Uint8Array | null;
  let resolvedStudyDir: string;
  let radiosimMod: RadioSimModule;
  let flashPatchesDir: string | null;
  let workItems: WorkItem[];

  try {
    [stockMain, stockPanel] = loadStockImages({ zipPath, mainPath, panelPath });
    stockDsp = loadStockDspDat({ zipPath, dspPath });
    resolvedStudyDir = discoverStudyDir(args.studyDir);
    radiosimMod = createRadioSimModule(resolvedStudyDir);
    if (assertContracts.length > 0) {
      verifyRadioSimObserverSupport(radiosimMod);
    }
    flashPatchesDir = discoverFlashPatchesDir(args.flashDir);
    const allItems = await buildWorkItems(tsModules, {
      pattern: args.pattern,
      screenshotsOnly: args.screenshots,
    });
    workItems = selectShard(allItems, shardIndex, shardTotal);
  } catch (err) {
    process.stderr.write(
      `test-acceptance: ${err instanceof Error ? err.message : String(err)}\n`,
    );
    return 2;
  }

  // Build ft891sim.node once before spawning workers so all processes reuse it.
  if (typeof radiosimMod.buildNapiAddon === "function") {
    radiosimMod.buildNapiAddon();
  }

  const captureScreenshots = args.screenshots || process.env.FT891_CAPTURE_SCREENSHOTS === "1";

  if (jobs > 1 && workItems.length > 1) {
    tsSummary = await runWorkItemsParallel(workItems, {
      jobs,
      stockMain,
      stockPanel,
      studyDir: resolvedStudyDir,
      flashPatchesDir,
      gccImage: args.gccImage,
      verbosity,
      assertContracts,
      stockDsp,
      captureScreenshots,
    });
  } else {
    const tAll = performance.now();
    const session = new AcceptanceSession({
      stockMain,
      stockPanel,
      radiosimMod,
      studyDir: resolvedStudyDir,
      gccImage: args.gccImage,
      flashPatchesDir,
      assertContracts,
      stockDsp,
      captureScreenshots,
    });
    setActiveSession(session);
    const results: WorkItemResult[] = [];
    let totalTests = 0;
    let totalFailures = 0;
    let totalErrors = 0;
    let totalSkipped = 0;
    let chunksExecuted = 0;
    let allOk = true;
    try {
      for (const item of workItems) {
        const res = await runWorkItemInProcess(item, verbosity);
        results.push(res);
        if (!(res.testsRun === 0 && res.ok && res.skipped === 0)) {
          chunksExecuted += 1;
          totalTests += res.testsRun;
          totalFailures += res.failures;
          totalErrors += res.errors;
          totalSkipped += res.skipped;
          if (!res.ok) allOk = false;
          logWorkItemResult(res);
        }
      }
      const totalContractsVerified = session.contractsVerifiedCount;
      const wallS = (performance.now() - tAll) / 1000;
      if (assertContracts.length > 0 && totalContractsVerified === 0) {
        allOk = false;
        process.stderr.write(
          "test-acceptance: --assert-contracts verified 0 tests (unselected/skipped != passed)\n",
        );
      }
      const summaryParts = [`${totalTests} tests`];
      if (assertContracts.length > 0) summaryParts.push(`contracts_verified=${totalContractsVerified}`);
      if (totalFailures > 0) summaryParts.push(`failures=${totalFailures}`);
      if (totalErrors > 0) summaryParts.push(`errors=${totalErrors}`);
      if (totalSkipped > 0) summaryParts.push(`skipped=${totalSkipped}`);
      const verdict = allOk ? "OK" : "FAILED";
      process.stderr.write(
        `\nAcceptance summary (${summaryParts.join(", ")}) across ` +
          `${chunksExecuted} chunks (1 workers) in ${wallS.toFixed(1)}s — ${verdict}\n`,
      );
      tsSummary = {
        exitCode: allOk ? 0 : 1,
        testsRun: totalTests,
        contractsVerified: totalContractsVerified,
        failures: totalFailures,
        errors: totalErrors,
        skipped: totalSkipped,
        chunksExecuted,
        elapsedS: wallS,
        results,
      };
    } finally {
      setActiveSession(null);
      session.close();
    }
  }

  if (args.jsonReport) {
    const report = {
      shard: `${shardIndex}/${shardTotal}`,
      exit_code: tsSummary.exitCode,
      tests_run: tsSummary.testsRun,
      contracts_verified: tsSummary.contractsVerified,
      failures: tsSummary.failures,
      errors: tsSummary.errors,
      skipped: tsSummary.skipped,
      chunks: tsSummary.chunksExecuted,
      elapsed_s: Number(tsSummary.elapsedS.toFixed(3)),
      results: tsSummary.results.map(r => ({
        module: r.module,
        tests_run: r.testsRun,
        ok: r.ok,
        failures: r.failures,
        errors: r.errors,
        skipped: r.skipped,
        contracts_verified: r.contractsVerified,
        elapsed_s: Number(r.elapsed.toFixed(3)),
      })),
    };
    mkdirSync(dirname(resolve(args.jsonReport)), { recursive: true });
    writeFileSync(args.jsonReport, JSON.stringify(report, null, 2) + "\n", "utf8");
  }

  return tsSummary.exitCode;
}

if (import.meta.main) {
  void main().then(
    code => {
      process.exitCode = code;
    },
    err => {
      process.stderr.write(
        `test-acceptance: ${err instanceof Error ? (err.stack ?? err.message) : String(err)}\n`,
      );
      process.exitCode = 2;
    },
  );
}
