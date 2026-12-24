/**
 * Build a checksum-verified staged bench-testing kit outside any Git/jj repo.
 *
 * Prepares decoded stock images, stackable `.patch.json` files (with real stock
 * `expect` bytes), independent candidate `.bin` images, a `SHA256SUMS.txt` manifest,
 * and a `BENCH_COMMANDS.md` cheat sheet for `891flash` / `ft891flash`.
 *
 * Never touches a serial port or flashes a radio, and refuses any `--out-dir`
 * inside a Git or Jujutsu repository.
 */

import { createHash } from "node:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, extname, join, relative, resolve } from "node:path";
import { parseArgs } from "node:util";
import { crc32, inflateRawSync } from "node:zlib";
import {
  bytesEqual,
  bytesToHex,
  composeDspDat,
  hexAddr,
  linkDspTarget,
  parseIntLiteral,
  type DspPatchDocumentInput,
} from "./c674x/index.ts";
import { checkNoOverlaps, validateAllocations } from "./check-allocations.ts";
import {
  PATCH_ID,
  PROFILE_PATH,
  ROOT,
  binutilsDir,
  discoverPatchSpecPaths,
  ensureOutsideVcs,
  linkTarget,
  loadProfile,
  parseAllocations,
  parsePatchIds,
  patchDocument,
  readSpec,
  stringifyJsonAscii,
  toDspTargetSpec,
  type Allocations,
  type PatchDocument,
  type Region,
  type Spec,
  type StockProfile,
} from "./patchbuild.ts";
import { parseToml } from "./toml.ts";

export { ensureOutsideVcs };

export const FLASH_PIN_PATH = join(ROOT, "data", "891flash.toml");
const FLASH_PIN_REPO = "rwjblue/891flash";
const FLASH_PIN_TOP_KEYS = new Set(["repo", "revision", "recommended", "patches"]);
const FLASH_PIN_PATCH_KEYS = new Set(["file", "version", "sha256"]);
const FLASH_PIN_REV_RE = /^[0-9a-f]{40}$/;
const FLASH_PIN_ID_RE = /^[a-z0-9_-]+$/;
const FLASH_PIN_FILE_RE = /^ft891_[a-z0-9_-]+\.patch\.json$/;
const FLASH_PIN_VERSION_RE = /^\d+\.\d+(?:\.\d+)?$/;
const FLASH_PIN_SHA256_RE = /^[0-9a-f]{64}$/;

export const FLASH_SIZE = 393216; // 384 KiB H8SX/1653 flash

// Clean-room 43-byte additive cipher table for Yaesu FT-891 .SFL files
// (documented in MIT-licensed fventuri/ft891-internals and fventuri/891flash).
const SFL_CIPHER_TABLE: readonly number[] = [
  0x1e, 0x27, 0x1b, 0x12, 0x11, 0x16, 0x19, 0x17, 0x24, 0x25, 0x29, 0x1c, 0x0d, 0x0b, 0x06,
  0x04, 0x03, 0x01, 0x02, 0x05, 0x07, 0x0c, 0x0e, 0x0f, 0x18, 0x1d, 0x20, 0x22, 0x2a, 0x2b,
  0x08, 0x09, 0x0a, 0x10, 0x13, 0x14, 0x15, 0x1a, 0x1f, 0x21, 0x28, 0x23, 0x26,
];

export interface FlashPinPatch {
  readonly file: string;
  readonly version: string;
  readonly sha256: string;
}

export interface FlashPin {
  readonly repo: string;
  readonly revision: string;
  readonly recommended: readonly string[];
  readonly patches: Readonly<Record<string, FlashPinPatch>>;
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function sha256Bytes(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function expandHome(inputPath: string): string {
  if (inputPath === "~") return homedir();
  if (inputPath.startsWith("~/")) return join(homedir(), inputPath.slice(2));
  return inputPath;
}

/** Load and validate data/891flash.toml. */
export function loadFlashPin(path: string = FLASH_PIN_PATH): FlashPin {
  const raw = parseToml(readFileSync(path, "utf8"));
  const keys = new Set(Object.keys(raw));
  const missingTop = [...FLASH_PIN_TOP_KEYS].filter(k => !keys.has(k)).sort(cmpAscii);
  const extraTop = [...keys].filter(k => !FLASH_PIN_TOP_KEYS.has(k)).sort(cmpAscii);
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
  if (
    !patchesRaw ||
    typeof patchesRaw !== "object" ||
    Array.isArray(patchesRaw) ||
    Object.keys(patchesRaw).length === 0
  ) {
    throw new Error(`${path}: [patches] must be a non-empty table`);
  }

  const patches: Record<string, FlashPinPatch> = {};
  const seenFiles = new Set<string>();
  for (const [patchId, entry] of Object.entries(patchesRaw as Record<string, unknown>)) {
    if (!FLASH_PIN_ID_RE.test(patchId) || patchId.startsWith("ft891_")) {
      throw new Error(
        `${path}: invalid patch ID ${JSON.stringify(patchId)} (expected catalog ID without 'ft891_' prefix)`,
      );
    }
    if (!entry || typeof entry !== "object" || Array.isArray(entry)) {
      throw new Error(`${path}: [patches.${patchId}] must be a table`);
    }
    const entryObj = entry as Record<string, unknown>;
    const eKeys = new Set(Object.keys(entryObj));
    const missingKeys = [...FLASH_PIN_PATCH_KEYS].filter(k => !eKeys.has(k)).sort(cmpAscii);
    const extraKeys = [...eKeys].filter(k => !FLASH_PIN_PATCH_KEYS.has(k)).sort(cmpAscii);
    if (missingKeys.length > 0) {
      throw new Error(`${path}: [patches.${patchId}] missing keys: ${missingKeys.join(", ")}`);
    }
    if (extraKeys.length > 0) {
      throw new Error(`${path}: [patches.${patchId}] unexpected keys: ${extraKeys.join(", ")}`);
    }
    const filename = entryObj.file;
    if (typeof filename !== "string" || !FLASH_PIN_FILE_RE.test(filename)) {
      throw new Error(
        `${path}: [patches.${patchId}].file must match ^ft891_[a-z0-9_-]+\\.patch\\.json$, got ${JSON.stringify(filename)}`,
      );
    }
    if (seenFiles.has(filename)) {
      throw new Error(
        `${path}: duplicate patch file ${JSON.stringify(filename)} in [patches.${patchId}]`,
      );
    }
    seenFiles.add(filename);

    const version = entryObj.version;
    if (typeof version !== "string" || !FLASH_PIN_VERSION_RE.test(version)) {
      throw new Error(
        `${path}: [patches.${patchId}].version must match ^\\d+\\.\\d+(?:\\.\\d+)?$, got ${JSON.stringify(version)}`,
      );
    }
    const sha256 = entryObj.sha256;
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

export const FLASH_PIN: FlashPin = loadFlashPin();
export const FLASH_REVISION: string = FLASH_PIN.revision;
export const UPSTREAM_RECOMMENDED: readonly string[] = FLASH_PIN.recommended.map(id =>
  FLASH_PIN.patches[id].file.replace(/\.patch\.json$/, ""),
);

export const LOCAL_PATCH_ORDER: readonly string[] = [
  "band-filters",
  "data-wide-default",
  "key-bus",
  "display-bus",
  "menu-favorites",
  "shift-multi",
  "softkey-pages",
  "lifecycle-bus",
  "function-pages",
  "profiles",
  "tx-bus",
  "swr-meter",
  "quick-tune",
  "menu-bus",
  "atas-tune",
  "dual-tx-meter",
];

export interface BenchStage {
  readonly slug: string;
  readonly title: string;
  readonly localPatches: readonly string[];
  readonly upstreamPatches: readonly string[];
  readonly panelPatches: readonly string[];
}

export function stageMainPatches(stage: BenchStage): readonly string[] {
  return [...stage.localPatches, ...stage.upstreamPatches];
}

export function makeBenchStage(
  slug: string,
  title: string,
  localPatches: readonly string[],
  upstreamPatches: readonly string[] = [],
  panelPatches: readonly string[] = [],
): BenchStage {
  return { slug, title, localPatches, upstreamPatches, panelPatches };
}

// Each candidate starts from stock, not from the preceding stage.
export const BENCH_STAGES: readonly BenchStage[] = [
  makeBenchStage("stage-2a-band-filters", "Stage 2A — band-filters", ["menu-bus", "band-filters"]),
  makeBenchStage("stage-2a-data-wide-default", "Stage 2A — DATA width", [
    "menu-bus",
    "data-wide-default",
  ]),
  makeBenchStage("stage-2b-ui", "Stage 2B — UI", [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "shift-multi",
    "softkey-pages",
  ]),
  makeBenchStage("stage-2b-profiles", "Stage 2B — Profiles", [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "profiles",
  ]),
  makeBenchStage("stage-2b-quick-tune", "Stage 2B — Quick Tune", [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "display-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
  ]),
  makeBenchStage("stage-2b-atas-tune", "Stage 2B — ATAS", ["key-bus", "menu-bus", "atas-tune"]),
  makeBenchStage(
    "stage-2c-dual-tx-meter",
    "Stage 2C — Dual TX meter",
    ["menu-bus", "dual-tx-meter"],
    [],
    ["dual-tx-meter"],
  ),
  makeBenchStage(
    "stage-2d-recommended-16mod",
    "Stage 2D — Full 16-mod Recommended Pack with Display Bus",
    LOCAL_PATCH_ORDER,
    UPSTREAM_RECOMMENDED,
    ["dual-tx-meter", "ft891_voltmeter"],
  ),
];

export interface ZipEntry {
  readonly filename: string;
  readonly isDir: boolean;
  readonly method: number;
  readonly crc: number;
  readonly compressedSize: number;
  readonly uncompressedSize: number;
  readonly localHeaderOffset: number;
  readonly read: () => Uint8Array;
}

/** Read entries from a standard ZIP archive (stored or deflate) with CRC-32 verification. */
export function readZipEntries(zipPath: string): ZipEntry[] {
  const buf = readFileSync(zipPath);
  const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);

  // Locate End of Central Directory (EOCD) signature 0x06054b50
  const minOffset = Math.max(0, buf.length - 65557);
  let eocdOffset = -1;
  for (let i = buf.length - 22; i >= minOffset; i--) {
    if (view.getUint32(i, true) === 0x06054b50) {
      const commentLen = view.getUint16(i + 20, true);
      if (i + 22 + commentLen === buf.length) {
        eocdOffset = i;
        break;
      }
    }
  }
  if (eocdOffset < 0) {
    throw new Error(`${zipPath}: invalid ZIP archive (missing EOCD record)`);
  }

  const totalEntries = view.getUint16(eocdOffset + 10, true);
  const cdSize = view.getUint32(eocdOffset + 12, true);
  const cdOffset = view.getUint32(eocdOffset + 16, true);
  if (cdOffset + cdSize > eocdOffset) {
    throw new Error(`${zipPath}: central directory out of bounds`);
  }

  const entries: ZipEntry[] = [];
  let cursor = cdOffset;
  for (let idx = 0; idx < totalEntries; idx++) {
    if (cursor + 46 > buf.length || view.getUint32(cursor, true) !== 0x02014b50) {
      throw new Error(`${zipPath}: invalid ZIP central directory header`);
    }
    const method = view.getUint16(cursor + 10, true);
    const expectedCrc = view.getUint32(cursor + 16, true);
    const compressedSize = view.getUint32(cursor + 20, true);
    const uncompressedSize = view.getUint32(cursor + 24, true);
    const nameLen = view.getUint16(cursor + 28, true);
    const extraLen = view.getUint16(cursor + 30, true);
    const commentLen = view.getUint16(cursor + 32, true);
    const localHeaderOffset = view.getUint32(cursor + 42, true);
    const filename = buf.subarray(cursor + 46, cursor + 46 + nameLen).toString("utf8");
    const isDir = filename.endsWith("/");
    cursor += 46 + nameLen + extraLen + commentLen;

    entries.push({
      filename,
      isDir,
      method,
      crc: expectedCrc,
      compressedSize,
      uncompressedSize,
      localHeaderOffset,
      read: () => {
        if (
          localHeaderOffset + 30 > buf.length ||
          view.getUint32(localHeaderOffset, true) !== 0x04034b50
        ) {
          throw new Error(`${zipPath}: invalid local file header for ${filename}`);
        }
        const lNameLen = view.getUint16(localHeaderOffset + 26, true);
        const lExtraLen = view.getUint16(localHeaderOffset + 28, true);
        const dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen;
        const dataEnd = dataStart + compressedSize;
        if (dataEnd > buf.length) {
          throw new Error(`${zipPath}: truncated member ${filename}`);
        }
        const rawSlice = buf.subarray(dataStart, dataEnd);
        let out: Uint8Array;
        if (method === 0) {
          out = new Uint8Array(rawSlice);
        } else if (method === 8) {
          out = new Uint8Array(inflateRawSync(rawSlice));
        } else {
          throw new Error(`${zipPath}: unsupported ZIP compression method ${method} for ${filename}`);
        }
        if (out.length !== uncompressedSize) {
          throw new Error(
            `${zipPath}: member ${filename} size mismatch (${out.length} != ${uncompressedSize})`,
          );
        }
        const actualCrc = crc32(out) >>> 0;
        if (actualCrc !== expectedCrc) {
          throw new Error(`${zipPath}: CRC-32 mismatch for ${filename}`);
        }
        return out;
      },
    });
  }
  return entries;
}

function parseSrec(rec: string): ["skip" | "end" | "data", number, Uint8Array] {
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
  const bodyHex = rec.slice(4, 4 + count * 2);
  if (!/^[0-9a-fA-F]+$/.test(bodyHex)) {
    throw new Error(`invalid hex in S${rtype} record`);
  }
  const raw = new Uint8Array(Buffer.from(bodyHex, "hex"));
  let sum = count;
  for (let i = 0; i < raw.length; i++) sum += raw[i];
  if ((sum & 0xff) !== 0xff) {
    throw new Error(`bad checksum in S${rtype} record`);
  }
  if (rtype === "0") return ["skip", 0, new Uint8Array(0)];
  if (rtype === "7" || rtype === "8" || rtype === "9") return ["end", 0, new Uint8Array(0)];
  const addrLens: Record<string, number> = { "1": 2, "2": 3, "3": 4 };
  const addrLen = addrLens[rtype];
  if (addrLen === undefined) return ["skip", 0, new Uint8Array(0)];
  const dataLen = count - addrLen - 1;
  if (dataLen < 0) throw new Error(`invalid S${rtype} data length`);
  let addr = 0;
  for (let i = 0; i < addrLen; i++) {
    addr = addr * 256 + raw[i];
  }
  return ["data", addr, raw.subarray(addrLen, addrLen + dataLen)];
}

/** Decode a Yaesu FT-891 `.SFL` stream into a raw 384 KiB flash image. */
export function decodeSfl(raw: Uint8Array, flashSize: number = FLASH_SIZE): Uint8Array {
  const image = new Uint8Array(flashSize).fill(0xff);
  let ctr = 0;
  let vsSeen = false;
  let dataRecords = 0;
  const tableLen = SFL_CIPHER_TABLE.length;

  // Split bytes on \r\n, \n, or \r (matching Python bytes.splitlines())
  const lines: Uint8Array[] = [];
  let lineStart = 0;
  for (let i = 0; i < raw.length; i++) {
    const b = raw[i];
    if (b === 0x0a || b === 0x0d) {
      lines.push(raw.subarray(lineStart, i));
      if (b === 0x0d && i + 1 < raw.length && raw[i + 1] === 0x0a) i++;
      lineStart = i + 1;
    }
  }
  if (lineStart < raw.length) {
    lines.push(raw.subarray(lineStart));
  }

  for (const line of lines) {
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

    const chars = new Array<string>(enc.length + 1);
    chars[0] = prefix;
    for (let i = 0; i < enc.length; i++) {
      const plain = (enc[i] - SFL_CIPHER_TABLE[ctr]) & 0xff;
      ctr = (ctr + 1) % tableLen;
      chars[i + 1] = String.fromCharCode(plain);
    }
    const [kind, addr, data] = parseSrec(chars.join(""));
    if (kind === "end") {
      if (dataRecords === 0) {
        throw new Error("SFL ended before any firmware data records");
      }
      return image;
    }
    if (kind === "data") {
      dataRecords++;
      if (addr < flashSize) {
        const end = Math.min(addr + data.length, flashSize);
        image.set(data.subarray(0, end - addr), addr);
      }
    }
  }

  if (!vsSeen) {
    throw new Error("no VS record found — not a valid Yaesu .SFL file");
  }
  if (dataRecords === 0) {
    throw new Error("SFL contained no firmware data records");
  }
  return image;
}

function decodeFirmwareBytes(raw: Uint8Array, filename = ""): Uint8Array {
  if (raw.length === FLASH_SIZE && !filename.toLowerCase().endsWith(".sfl")) {
    return raw;
  }
  return decodeSfl(raw);
}

export function verifyBoardImage(
  data: Uint8Array,
  expectedSize: number,
  expectedSha256: string,
  label: string,
): Uint8Array {
  if (data.length !== expectedSize) {
    throw new Error(`${label}: expected ${expectedSize} bytes, got ${data.length} bytes`);
  }
  const digest = sha256Bytes(data);
  if (digest !== expectedSha256) {
    throw new Error(
      `${label}: SHA-256 mismatch (got ${digest.slice(0, 12)}..., expected ${expectedSha256.slice(0, 12)}...)`,
    );
  }
  return data;
}

export function loadStockImages(options: {
  readonly zipPath?: string | null;
  readonly mainPath?: string | null;
  readonly panelPath?: string | null;
  readonly profilePath?: string;
}): [Uint8Array, Uint8Array] {
  const profile = loadProfile(options.profilePath ?? PROFILE_PATH);
  const byBoard = new Map(profile.component.map(c => [c.board.toLowerCase(), c]));
  const mainMeta = byBoard.get("main")!;
  const panelMeta = byBoard.get("panel")!;

  if (options.zipPath) {
    if (!existsSync(options.zipPath) || !statSync(options.zipPath).isFile()) {
      throw new Error(`stock firmware zip not found: ${options.zipPath}`);
    }
    let mainRaw: Uint8Array | null = null;
    let panelRaw: Uint8Array | null = null;
    for (const entry of readZipEntries(options.zipPath)) {
      if (entry.isDir) continue;
      const base = basename(entry.filename).toUpperCase();
      if (base === "AH065_M_V0110.SFL") mainRaw = entry.read();
      else if (base === "AH065_P_V0101.SFL") panelRaw = entry.read();
    }
    if (mainRaw === null || panelRaw === null) {
      throw new Error(
        `${options.zipPath}: archive must contain AH065_M_V0110.SFL and AH065_P_V0101.SFL`,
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

  if (options.mainPath && options.panelPath) {
    if (!existsSync(options.mainPath) || !statSync(options.mainPath).isFile()) {
      throw new Error(`MAIN firmware file not found: ${options.mainPath}`);
    }
    if (!existsSync(options.panelPath) || !statSync(options.panelPath).isFile()) {
      throw new Error(`PANEL firmware file not found: ${options.panelPath}`);
    }
    const mainImg = verifyBoardImage(
      decodeFirmwareBytes(new Uint8Array(readFileSync(options.mainPath)), basename(options.mainPath)),
      mainMeta.decoded_bytes!,
      mainMeta.decoded_sha256!,
      options.mainPath,
    );
    const panelImg = verifyBoardImage(
      decodeFirmwareBytes(
        new Uint8Array(readFileSync(options.panelPath)),
        basename(options.panelPath),
      ),
      panelMeta.decoded_bytes!,
      panelMeta.decoded_sha256!,
      options.panelPath,
    );
    return [mainImg, panelImg];
  }

  throw new Error(
    "No stock FT-891 firmware configured. Pass --zip /path/to/FT-891_Firmware_Update_2022_12.zip " +
      "(or --main ... --panel ...), or set FT891_STOCK_ZIP (or FT891_MAIN_BIN + FT891_PANEL_BIN).",
  );
}

export function loadStockDspDat(options: {
  readonly zipPath?: string | null;
  readonly dspPath?: string | null;
  readonly profilePath?: string;
}): Uint8Array | null {
  const profile = loadProfile(options.profilePath ?? PROFILE_PATH);
  const dspMeta = profile.component.find(c => c.board.toLowerCase() === "dsp")!;

  if (options.dspPath) {
    if (!existsSync(options.dspPath) || !statSync(options.dspPath).isFile()) {
      throw new Error(`DSP firmware file not found: ${options.dspPath}`);
    }
    return verifyBoardImage(
      new Uint8Array(readFileSync(options.dspPath)),
      dspMeta.bytes,
      dspMeta.sha256,
      options.dspPath,
    );
  }

  if (options.zipPath) {
    if (!existsSync(options.zipPath) || !statSync(options.zipPath).isFile()) {
      throw new Error(`stock firmware zip not found: ${options.zipPath}`);
    }
    let dspRaw: Uint8Array | null = null;
    for (const entry of readZipEntries(options.zipPath)) {
      if (entry.isDir) continue;
      if (basename(entry.filename).toUpperCase() === dspMeta.name.toUpperCase()) {
        dspRaw = entry.read();
        break;
      }
    }
    if (dspRaw === null) {
      throw new Error(`${options.zipPath}: archive missing ${dspMeta.name}`);
    }
    return verifyBoardImage(dspRaw, dspMeta.bytes, dspMeta.sha256, "DSP 02-05 (from zip)");
  }

  return null;
}

export function discoverFlashPatchesDir(explicit?: string | null): string | null {
  const configured = explicit ?? process.env.FT891_FLASH_DIR ?? null;
  const roots = configured
    ? [expandHome(configured)]
    : [join(dirname(ROOT), "891flash"), join(homedir(), "src", "github", "rwjblue", "891flash")];
  for (const root of roots) {
    for (const candidate of [join(root, "patches"), root]) {
      if (
        existsSync(candidate) &&
        statSync(candidate).isDirectory() &&
        readdirSync(candidate).some(f => f.endsWith(".patch.json"))
      ) {
        return realpathSync(candidate);
      }
    }
  }
  if (configured) {
    throw new Error(
      `No 891flash patches in ${configured}; use rwjblue/891flash at ${FLASH_REVISION}`,
    );
  }
  return null;
}

export function readUpstreamPatch(path: string, pin: FlashPin = FLASH_PIN): Uint8Array {
  const byFile = new Map<string, FlashPinPatch>(
    Object.values(pin.patches).map(entry => [entry.file, entry]),
  );
  const name = basename(path);
  const entry = byFile.get(name);
  if (!entry) {
    throw new Error(
      `${path}: unpinned upstream patch ${JSON.stringify(name)}; pin it in data/891flash.toml at ${pin.revision}`,
    );
  }
  const raw = new Uint8Array(readFileSync(path));
  if (sha256Bytes(raw) !== entry.sha256) {
    throw new Error(
      `${path}: patch SHA-256 mismatch; use rwjblue/891flash at ${pin.revision}`,
    );
  }
  let doc: unknown;
  try {
    doc = JSON.parse(Buffer.from(raw).toString("utf8"));
  } catch {
    throw new Error(`${path}: invalid upstream patch JSON`);
  }
  const gotVersion =
    doc && typeof doc === "object" && !Array.isArray(doc)
      ? (doc as Record<string, unknown>).version
      : null;
  if (!doc || typeof doc !== "object" || Array.isArray(doc) || gotVersion !== entry.version) {
    throw new Error(
      `${path}: patch version mismatch (got ${JSON.stringify(gotVersion)}, expected ${JSON.stringify(entry.version)}); use rwjblue/891flash at ${pin.revision}`,
    );
  }
  return raw;
}

export function applyRegionChecked(
  buf: Uint8Array,
  written: Uint8Array,
  region: Region,
  options: { readonly board: string; readonly owner: string },
): void {
  const start = region.address;
  const end = start + region.data.length;
  if (start < 0 || end > buf.length) {
    throw new Error(
      `${options.owner} (${options.board}): region ${hexAddr(start)}..${hexAddr(end)} out of range (${hexAddr(buf.length)})`,
    );
  }
  for (let i = start; i < end; i++) {
    if (written[i] !== 0) {
      throw new Error(
        `${options.owner} (${options.board}): byte collision at ${hexAddr(i)} with an earlier patch in stack`,
      );
    }
  }
  const original = buf.subarray(start, end);
  if (region.erased && !original.every(b => b === 0xff)) {
    throw new Error(
      `${options.owner} (${options.board}): region ${hexAddr(start)} is not erased (0xff)`,
    );
  }
  if (region.expect !== null && !bytesEqual(original, region.expect)) {
    throw new Error(
      `${options.owner} (${options.board}): expect mismatch at ${hexAddr(start)}: ` +
        `expected ${bytesToHex(region.expect)}, stock has ${bytesToHex(original)}`,
    );
  }
  buf.set(region.data, start);
  written.fill(1, start, end);
}

export function patchRegions(
  doc: Record<string, unknown>,
  stock: Readonly<Record<string, Uint8Array>>,
  name: string,
): Record<string, Region[]> {
  const targets = doc.targets;
  if (
    !targets ||
    typeof targets !== "object" ||
    Array.isArray(targets) ||
    Object.keys(targets).length === 0
  ) {
    throw new Error(`${name}: missing patch targets`);
  }
  const out: Record<string, Region[]> = {};
  for (const [board, rawTarget] of Object.entries(targets as Record<string, unknown>)) {
    if (!Object.hasOwn(stock, board)) {
      throw new Error(`${name}: unexpected board ${JSON.stringify(board)}`);
    }
    if (!rawTarget || typeof rawTarget !== "object" || Array.isArray(rawTarget)) {
      throw new Error(`${name}: missing ${board} regions or stock fingerprint`);
    }
    const target = rawTarget as Record<string, unknown>;
    if (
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
    for (const rowRaw of target.regions) {
      const row = rowRaw as Record<string, unknown>;
      const offRaw = row.offset;
      let addr: number | null;
      if (typeof offRaw === "string") {
        addr = parseIntLiteral(offRaw);
      } else if (typeof offRaw === "number" && Number.isInteger(offRaw)) {
        addr = offRaw;
      } else {
        addr = null;
      }
      if (addr === null) {
        throw new Error(`${name}: invalid ${board} region offset ${JSON.stringify(offRaw)}`);
      }
      const data = new Uint8Array(Buffer.from(String(row.hex), "hex"));
      if (data.length === 0) {
        throw new Error(`${name}: empty ${board} region at ${hexAddr(addr)}`);
      }
      const expectHex = row.expect;
      const expect =
        typeof expectHex === "string" && expectHex.length > 0
          ? new Uint8Array(Buffer.from(expectHex, "hex"))
          : null;
      regions.push({ address: addr, data, erased: false, expect });
    }
    out[board] = regions;
  }
  return out;
}

function isSymlink(path: string): boolean {
  try {
    return lstatSync(path).isSymbolicLink();
  } catch {
    return false;
  }
}

/** Reject symlinked descendants and verify resolved destination stays under `root` and outside VCS. */
export function ensureSafeOutputPath(root: string, targetPath: string): void {
  const rel = relative(root, targetPath);
  if (rel.startsWith("..") || rel.includes("/../")) {
    throw new Error(`resolved path escapes output directory: ${targetPath}`);
  }
  let cur = root;
  for (const part of rel.split(/[\\/]+/).filter(p => p.length > 0 && p !== ".")) {
    cur = join(cur, part);
    if (isSymlink(cur)) {
      throw new Error(`refusing to follow symlink inside output directory: ${cur}`);
    }
  }
  const resolved = ensureOutsideVcs(targetPath);
  const relResolved = relative(root, resolved);
  if (relResolved.startsWith("..") || relResolved.startsWith("/")) {
    throw new Error(`resolved path escapes output directory: ${resolved}`);
  }
}

function walkValidateNoSymlinkOrVcs(dir: string): void {
  for (const entry of readdirSync(dir)) {
    const child = join(dir, entry);
    if (entry === ".git" || entry === ".jj") {
      throw new Error(`refusing to delete nested VCS checkout inside output directory: ${child}`);
    }
    const st = lstatSync(child);
    if (st.isSymbolicLink()) {
      throw new Error(`refusing to delete symlink inside output directory: ${child}`);
    }
    if (st.isDirectory()) {
      walkValidateNoSymlinkOrVcs(child);
    }
  }
}

/** Remove previously managed bench-kit subtrees/files so stale artifacts cannot survive --overwrite. */
export function cleanManagedOutputs(resolvedOut: string): void {
  const managed = ["stock", "patches", "stages", "BENCH_COMMANDS.md", "SHA256SUMS.txt"].map(
    name => join(resolvedOut, name),
  );
  // Validate every managed entry before deleting anything: refuse symlinks or nested VCS checkouts.
  for (const target of managed) {
    if (isSymlink(target)) {
      throw new Error(`refusing to overwrite symlink inside output directory: ${target}`);
    }
    if (existsSync(target) && lstatSync(target).isDirectory()) {
      walkValidateNoSymlinkOrVcs(target);
    }
  }
  for (const target of managed) {
    if (!existsSync(target)) continue;
    if (lstatSync(target).isDirectory()) {
      rmSync(target, { recursive: true, force: true });
    } else {
      unlinkSync(target);
    }
  }
}

/** Extract raw AH065_M_V0110.SFL and AH065_P_V0101.SFL members from Yaesu's zip. */
export function extractStockSfls(
  zipPath: string,
  options?: { readonly profile?: StockProfile },
): Record<string, [string, Uint8Array]> {
  const profile = options?.profile ?? loadProfile(PROFILE_PATH);
  const wanted = new Map(
    profile.component
      .filter(comp => ["main", "panel"].includes(comp.board.toLowerCase()))
      .map(comp => [comp.name.toUpperCase(), comp]),
  );
  const found: Record<string, [string, Uint8Array]> = {};
  for (const entry of readZipEntries(zipPath)) {
    if (entry.isDir) continue;
    const comp = wanted.get(basename(entry.filename).toUpperCase());
    if (!comp) continue;
    const board = comp.board.toLowerCase();
    if (Object.hasOwn(found, board)) {
      throw new Error(`duplicate stock SFL for ${board}`);
    }
    const data = verifyBoardImage(entry.read(), comp.bytes, comp.sha256, comp.name);
    found[board] = [comp.name, data];
  }
  if (!Object.hasOwn(found, "main") || !Object.hasOwn(found, "panel")) {
    throw new Error("archive must include both MAIN and PANEL SFL files");
  }
  return found;
}

function stripFt891Prefix(id: string): string {
  return id.startsWith("ft891_") ? id.slice("ft891_".length) : id;
}

export function validateStack(docs: Readonly<Record<string, Record<string, unknown>>>): void {
  // Upstream files historically had no id. Accept ft891_ filenames and
  // canonical IDs (e.g. ifshift_preserve) on either side of a dependency.
  const ids = new Map<string, string>();
  const claims = new Map<string, Array<[number, number, string]>>();

  for (const [name, doc] of Object.entries(docs)) {
    const aliases = [name, Object.hasOwn(doc, "id") ? doc.id : name];
    for (const alias of aliases) {
      if (typeof alias !== "string" || !PATCH_ID.test(alias)) {
        throw new Error(`${name}: invalid patch id ${JSON.stringify(alias)}`);
      }
      const key = stripFt891Prefix(alias);
      if (ids.has(key) && ids.get(key) !== name) {
        throw new Error(`duplicate patch id: ${key}`);
      }
      ids.set(key, name);
    }
    for (const field of ["allocations", "conflicts", "requires"] as const) {
      if (Object.hasOwn(doc, field) && doc[field] === null) {
        throw new Error(`${name}: invalid null ${field}`);
      }
    }
    const allocations = parseAllocations(doc.allocations);
    for (const bucket of Object.keys(allocations) as (keyof Allocations)[]) {
      for (const span of allocations[bucket]) {
        const list = claims.get(bucket) ?? [];
        list.push([span.start, span.end, name]);
        claims.set(bucket, list);
      }
    }
  }

  for (const [name, doc] of Object.entries(docs)) {
    for (const field of ["requires", "conflicts"] as const) {
      for (const ref of parsePatchIds(doc[field], `${name}.${field}`)) {
        const other = ids.get(stripFt891Prefix(ref));
        if (field === "requires" && (!other || other === name)) {
          throw new Error(`${name} requires ${ref}`);
        }
        if (field === "conflicts" && other) {
          throw new Error(`${name} conflicts with ${other}`);
        }
      }
    }
  }

  for (const [bucket, entries] of claims.entries()) {
    checkNoOverlaps(entries, bucket);
  }
}

/** Validate and apply exactly the documents that will ship with the kit. */
export function composeStageImages(
  stockMain: Uint8Array,
  stockPanel: Uint8Array,
  patchDocs: Readonly<Record<string, Record<string, unknown>>>,
  stage: BenchStage,
): [Uint8Array, Uint8Array] {
  const names = stageMainPatches(stage);
  if (names.length !== new Set(names).size) {
    throw new Error(`${stage.slug}: duplicate patch`);
  }
  const missing = names.filter(n => !Object.hasOwn(patchDocs, n)).sort(cmpAscii);
  if (missing.length > 0) {
    throw new Error(`${stage.slug}: missing patch documents: ${JSON.stringify(missing)}`);
  }
  const nameSet = new Set(names);
  if (!stage.panelPatches.every(p => nameSet.has(p))) {
    throw new Error(`${stage.slug}: unidentified PANEL patch`);
  }

  const docs: Record<string, Record<string, unknown>> = {};
  for (const name of names) docs[name] = patchDocs[name];
  validateStack(docs);

  const stock: Record<string, Uint8Array> = { main: stockMain, panel: stockPanel };
  const buffers: Record<string, Uint8Array> = {
    main: new Uint8Array(stockMain),
    panel: new Uint8Array(stockPanel),
  };
  const written: Record<string, Uint8Array> = {
    main: new Uint8Array(stockMain.length),
    panel: new Uint8Array(stockPanel.length),
  };

  for (const [name, doc] of Object.entries(docs)) {
    const targets = patchRegions(doc, stock, name);
    const expected = stage.panelPatches.includes(name) ? ["main", "panel"] : ["main"];
    const actual = Object.keys(targets).sort(cmpAscii);
    if (actual.length !== expected.length || !actual.every((b, i) => b === expected[i])) {
      throw new Error(
        `${stage.slug}: unexpected board targets for ${name}: ${JSON.stringify(actual)}`,
      );
    }
    for (const [board, regions] of Object.entries(targets)) {
      for (const region of regions) {
        applyRegionChecked(buffers[board], written[board], region, { board, owner: name });
      }
    }
  }
  return [buffers.main, buffers.panel];
}

/** Expected 0x4B reply for a decoded MAIN or PANEL image, not a file hash. */
export function flashSum(data: Uint8Array): string {
  if (data.length !== FLASH_SIZE) {
    throw new Error(`expected ${FLASH_SIZE} decoded MCU bytes, got ${data.length}`);
  }
  let total = 0x01fe0000;
  for (let i = 0; i < data.length; i++) total += data[i];
  return `0x${(total >>> 0).toString(16).toUpperCase().padStart(8, "0")}`;
}

/** Return local DSP patch slugs targeting DSP 02-05 (CS4270). */
export function discoverDsp0205Patches(profile: StockProfile): string[] {
  const patchesDir = join(ROOT, "patches");
  if (!existsSync(patchesDir) || !statSync(patchesDir).isDirectory()) return [];
  const found: string[] = [];
  for (const specPath of discoverPatchSpecPaths(patchesDir)) {
    const spec = readSpec(specPath, { profile });
    const dsp = spec.targets.dsp;
    if (
      dsp &&
      dsp.hardwareGuard &&
      dsp.release === "02-05" &&
      dsp.hardwareGuard.codec === "CS4270" &&
      dsp.hardwareGuard.compatibleVersions.includes("02-05")
    ) {
      found.push(basename(dirname(specPath)));
    }
  }
  return found;
}

export function formatBenchCommands(
  outDir: string,
  builtStages: readonly BenchStage[],
  options: {
    readonly hasUpstream: boolean;
    readonly flashSums: Readonly<Record<string, string>>;
    readonly dsp0205Patches?: readonly string[];
    readonly dspSha256s?: Readonly<Record<string, string>>;
  },
): string {
  const dsp0205Patches = options.dsp0205Patches ?? [];
  const dspSha256s = options.dspSha256s ?? {};

  const lines: string[] = [
    "# FT-891 Weekend Bench Flash Kit",
    "",
    `Generated locally into \`${outDir}\` (outside Git/jj).`,
    "",
    "> **These are independent builds, not a test sequence.** Follow the [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md), including two verified FRAM captures. The full pack includes Quick Tune and ATAS; it is not the restricted Step 2D trial. Use a rated 50 ohm dummy load for transmitter checks. Live ATAS tuning requires a separate antenna setup, never the dummy load.",
    "",
    "## 1. Verify integrity before flashing",
    "",
    "```sh",
    `cd "${outDir}"`,
    "shasum -a 256 -c SHA256SUMS.txt",
    "```",
    "",
    "## Before each board update (including stock recovery)",
    "",
    `Use the tools built from \`rwjblue/891flash@${FLASH_REVISION}\`, even for stock. A dry run checks the bootloader, not the contents of flash. Verify the physical radio and target board separately.`,
    "",
    "Back up settings. Turn off the radio and DC supply, unplug DC and disconnect the antenna, microphone, key, accessories and other cables. Use only stable DC and the update USB cable. Close CAT software and confirm the target board and image before writing.",
    "",
    "- **MAIN:** With the PSU OFF, slide rear PGM LEFT. Reconnect DC and USB, then switch on the supply. Leave the screen blank; never press [PWR/LOCK] with PGM LEFT. After the update, switch the PSU OFF before returning PGM RIGHT.",
    "- **PANEL writes are blocked in the kit**, including stock rollback. Keep both halves of paired stages offline, including in the GUI. The hosted study's experimental checksum path is separate. Neither a complete map nor a checksum qualifies PANEL readback through MAIN.",
    "- Do not interrupt power or USB during programming or verification. Require both the expected 0x4B total below and a full same-session byte comparison. Missing or mismatched results mean stop: do not retry, transmit or advance to another board.",
    "- These are [Yaesu updater predictions](https://github.com/rwjblue/ft-891-firmware-study/issues/190), not SHA-256: sum the 393,216 decoded bytes and add 0x01FE0000. These totals do not authorize a write.",
    "- The [paired Web Flasher report](https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-12.md#paired-main-and-panel) " +
      "for `0CC-000QC7` describes one radio, not a kit stage. The hosted PANEL check is checksum only, " +
      "not full readback. The installed files and running relay are unknown.",
    "- For candidates with band-filters, restore stock MAIN before Service Alignment Mode. Check XIT before transmitting.",
    "",
    "| Image | Expected 0x4B sum |",
    "| --- | --- |",
    ...Object.entries(options.flashSums)
      .sort(([a], [b]) => cmpAscii(a, b))
      .map(([path, value]) => `| \`${path}\` | \`${value}\` |`),
    "",
    "## 2. Option A — WebSerial GUI (`891flash`)",
    "",
    "Point `891flash` at this kit's `patches/` folder so all compiled stackable `.patch.json` files appear directly in the browser checklist:",
    "",
    "```sh",
    `891flash -patches "${outDir}/patches"`,
    "```",
    "",
    `Select \`${join(outDir, "stock")}\` as the firmware folder, select only a MAIN-only stage below. Do not start a paired install. The names below are patch file stems. Each candidate starts from stock; the lists are not cumulative.`,
    "",
    "## 3. Option B — Headless CLI (`ft891flash`)",
    "",
    "Replace `$PORT` with your CP210x Enhanced CAT serial device (run `ft891flash --list` first, and verify with `--dry-run` before writing):",
    "",
    "```sh",
    "# MAIN file and handshake check only: follow the PSU and PGM procedure above",
    `ft891flash --dry-run --main "$PORT" "${outDir}/stock/AH065_M_V0110.bin"`,
    "```",
    "",
  ];

  for (const stage of builtStages) {
    lines.push(`### ${stage.title}`, "", `- MAIN: ${stageMainPatches(stage).join(", ")}`);
    if (stage.panelPatches.length > 0) {
      lines.push(
        `- PANEL: ${stage.panelPatches.join(", ")}`,
        "",
        "**Offline only.** Do not install either half. Verify the files without a port:",
        "",
        "```sh",
        `ft891flash --main --preflight "${outDir}/stages/${stage.slug}/AH065_M_V0110.bin"`,
        `ft891flash --panel --preflight "${outDir}/stages/${stage.slug}/AH065_P_V0101.bin"`,
        "```",
        "",
      );
      continue;
    }
    lines.push(
      "- PANEL: stock (no write). Rollback: restore stock MAIN only; leave PANEL untouched.",
      "",
      "```sh",
      `ft891flash --main --readback "$PORT" "${outDir}/stages/${stage.slug}/AH065_M_V0110.bin"`,
      "```",
      "",
    );
  }

  if (options.hasUpstream) {
    lines.push("Recommended patch files verified against the pinned revision above.", "");
  } else {
    lines.push(
      `> **Note:** Stage 2D (16-mod Recommended Pack) was omitted. Re-run with \`--flash-dir /path/to/891flash\` at \`rwjblue/891flash@${FLASH_REVISION}\`.`,
      "",
    );
  }

  if (dsp0205Patches.length > 0) {
    lines.push(
      "## Optional DSP 02-05 (CS4270-only) stages",
      "",
      "> **WARNING — HARDWARE CHECK REQUIRED (`Menu 18-02 == 02-05` ONLY):** " +
        "These opt-in DSP stages target **CS4270** hardware (`Menu 18-02 DSP VERSION == 02-05`) only. " +
        "Do **NOT** flash them to `V02-06` or rev-5 `V02-08` (`TLV320AIC3204`) radios — confirm `Menu 18-02` reads `02-05` before entering `DSP WRITE MODE` (`[PWR/LOCK]+[F]+[C]`). " +
        "DSP stages are excluded from universal Stage 2D.",
      "",
    );
    const stockDspSha = dspSha256s.stock ?? "<sha256>";
    for (const name of dsp0205Patches) {
      const stageDspSha = dspSha256s[name] ?? "<sha256>";
      lines.push(
        `### DSP 02-05 — \`${name}\` (opt-in, CS4270-only)`,
        "",
        `- DSP (\`02-05\` / \`CS4270\` only): \`${name}\``,
        "- Stock recovery: flash `stock/AH065_V0205.dat` via `ft891flash --dsp --installed-version 02-05`.",
        "",
        "```sh",
        "# 1. Normal mode (read-only CAT version check — confirms installed DSP == 02-05):",
        'ft891flash --check-versions "$PORT"',
        "# 2. Enter DSP WRITE MODE ([PWR/LOCK]+[F]+[C]), then flash with version and SHA-256 guards:",
        `ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:${stageDspSha}" "$PORT" "${outDir}/stages/dsp-0205-${name}/AH065_V0205.dat"`,
        "# Stock DSP 02-05 rollback:",
        `ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:${stockDspSha}" "$PORT" "${outDir}/stock/AH065_V0205.dat"`,
        "```",
        "",
      );
    }
  }

  lines.push(
    "## 4. Stock MAIN rollback",
    "",
    "For a MAIN-only trial, stop after restoring MAIN. Never write PANEL to undo a MAIN-only change.",
    "",
    "```sh",
    `ft891flash --main --readback "$PORT" "${outDir}/stock/AH065_M_V0110.bin"`,
    "```",
    "",
    "## Interrupted write or failed verification",
    "",
    "If erase completion is unknown (including an erase timeout), keep power on and USB connected. Do not retry or power-cycle while erase may still be active. If unsure, contact Yaesu service. Proceed with recovery only once idle.",
    "",
    "A mixed pair of complete images is not an interrupted-write test. Do not boot normally or transmit with an incomplete image. For MAIN only, follow the stock procedure above. For PANEL consult Yaesu service; do not bypass the write block. If update mode is unavailable, consult Yaesu service. After successful recovery, power down, confirm PGM RIGHT, restart and verify versions in 18-01 and 18-03.",
    "",
    "Record physical trials separately in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).",
    "",
  );
  return lines.join("\n");
}

export interface BenchKitSummary {
  readonly out_dir: string;
  readonly local_patches: string[];
  readonly dsp_0205_patches: string[];
  readonly upstream_patches: string[];
  readonly stages: string[];
  readonly files_hashed: number;
}

/** Compile all patches and assemble a checksum-verified staged bench kit. */
export function buildBenchKit(options: {
  readonly outDir: string;
  readonly zipPath?: string | null;
  readonly mainPath?: string | null;
  readonly panelPath?: string | null;
  readonly dspPath?: string | null;
  readonly flashDir?: string | null;
  readonly gccImage?: string | null;
  readonly overwrite?: boolean;
  readonly includeDsp0205?: boolean;
}): BenchKitSummary {
  const overwrite = options.overwrite ?? false;
  const includeDsp0205 = options.includeDsp0205 ?? false;

  const resolvedOut = ensureOutsideVcs(options.outDir);
  if (existsSync(resolvedOut) && readdirSync(resolvedOut).length > 0 && !overwrite) {
    throw new Error(
      `output directory is not empty: ${resolvedOut} (pass --overwrite to replace)`,
    );
  }

  const [stockMain, stockPanel] = loadStockImages({
    zipPath: options.zipPath,
    mainPath: options.mainPath,
    panelPath: options.panelPath,
  });
  const flashPatchesDir = discoverFlashPatchesDir(options.flashDir);
  const bindir = binutilsDir();
  const profile = loadProfile(PROFILE_PATH);

  const stockSfls = options.zipPath ? extractStockSfls(options.zipPath) : {};
  validateAllocations(LOCAL_PATCH_ORDER.map(name => join(ROOT, "patches", name, "patch.toml")));

  const patchDocs: Record<string, Record<string, unknown>> = {};
  const stockImages = { main: stockMain, panel: stockPanel };

  const tmpPath = mkdtempSync(join(tmpdir(), "ft891-bench-kit-"));
  try {
    for (const name of LOCAL_PATCH_ORDER) {
      const spec = readSpec(join(ROOT, "patches", name, "patch.toml"), { profile });
      const linkedByBoard: Record<string, Region[]> = {};
      for (const [board, target] of Object.entries(spec.targets)) {
        const work = join(tmpPath, name, board);
        mkdirSync(dirname(work), { recursive: true });
        linkedByBoard[board] = linkTarget(
          target,
          spec.root,
          bindir,
          options.gccImage ?? null,
          work,
        );
      }
      patchDocs[name] = patchDocument(spec, linkedByBoard, stockImages, {
        stackable: true,
      }) as unknown as Record<string, unknown>;
    }
  } finally {
    rmSync(tmpPath, { recursive: true, force: true });
  }

  const upstreamSources: Record<string, Uint8Array> = {};
  if (flashPatchesDir !== null) {
    for (const name of UPSTREAM_RECOMMENDED) {
      const src = join(flashPatchesDir, `${name}.patch.json`);
      const raw = readUpstreamPatch(src);
      upstreamSources[name] = raw;
      patchDocs[name] = JSON.parse(Buffer.from(raw).toString("utf8")) as Record<string, unknown>;
    }
  }

  // Compose and collision-check all applicable stages before writing anything
  const stageOutputs: Array<[BenchStage, Uint8Array, Uint8Array]> = [];
  for (const stage of BENCH_STAGES) {
    if (stage.upstreamPatches.length > 0 && flashPatchesDir === null) continue;
    const [mImg, pImg] = composeStageImages(stockMain, stockPanel, patchDocs, stage);
    stageOutputs.push([stage, mImg, pImg]);
  }

  // Opt-in DSP 02-05 (CS4270-only) stages — never part of universal Stage 2D
  let stockDsp: Uint8Array | null = null;
  const dspPatchDocs: Record<string, PatchDocument> = {};
  const dspStageOutputs: Array<[string, Uint8Array]> = [];
  if (includeDsp0205) {
    stockDsp = loadStockDspDat({ zipPath: options.zipPath, dspPath: options.dspPath });
    if (stockDsp === null) {
      throw new Error("--include-dsp-0205 requires --zip (containing AH065_V0205.dat) or --dsp");
    }
    const dspNames = discoverDsp0205Patches(profile);
    for (const name of dspNames) {
      const spec = readSpec(join(ROOT, "patches", name, "patch.toml"), { profile });
      const dspSpec: Spec = { ...spec, targets: { dsp: spec.targets.dsp } };
      const { regions: linkedDsp } = linkDspTarget(
        toDspTargetSpec(dspSpec.targets.dsp),
        dspSpec.root,
      );
      const doc = patchDocument(dspSpec, { dsp: linkedDsp }, { dsp: stockDsp }, { stackable: true });
      dspPatchDocs[name] = doc;
      dspStageOutputs.push([name, composeDspDat(stockDsp, [doc as DspPatchDocumentInput])]);
    }
  }

  // Clean previously managed artifacts before recreating directories
  if (existsSync(resolvedOut)) {
    cleanManagedOutputs(resolvedOut);
  } else {
    mkdirSync(resolvedOut, { recursive: true });
  }

  const stockDir = join(resolvedOut, "stock");
  const patchesDir = join(resolvedOut, "patches");
  const stagesDir = join(resolvedOut, "stages");
  mkdirSync(stockDir, { recursive: true });
  mkdirSync(patchesDir, { recursive: true });
  mkdirSync(stagesDir, { recursive: true });

  const manifestFiles: string[] = [];
  const flashSums: Record<string, string> = {};

  const writeTracked = (filePath: string, data: Uint8Array): void => {
    ensureSafeOutputPath(resolvedOut, filePath);
    mkdirSync(dirname(filePath), { recursive: true });
    writeFileSync(filePath, data);
    manifestFiles.push(filePath);
    if (extname(filePath) === ".bin") {
      flashSums[relative(resolvedOut, filePath).replaceAll("\\", "/")] = flashSum(data);
    }
  };

  writeTracked(join(stockDir, "AH065_M_V0110.bin"), stockMain);
  writeTracked(join(stockDir, "AH065_P_V0101.bin"), stockPanel);
  for (const [sflName, sflBytes] of Object.values(stockSfls)) {
    writeTracked(join(stockDir, sflName), sflBytes);
  }
  if (stockDsp !== null) {
    writeTracked(join(stockDir, "AH065_V0205.dat"), stockDsp);
  }

  for (const name of LOCAL_PATCH_ORDER) {
    const payload = Buffer.from(stringifyJsonAscii(patchDocs[name]), "utf8");
    writeTracked(join(patchesDir, `${name}.patch.json`), payload);
  }
  for (const [name, doc] of Object.entries(dspPatchDocs)) {
    const payload = Buffer.from(stringifyJsonAscii(doc), "utf8");
    writeTracked(join(patchesDir, `${name}.patch.json`), payload);
  }
  for (const [name, raw] of Object.entries(upstreamSources)) {
    writeTracked(join(patchesDir, `${name}.patch.json`), raw);
  }

  const builtStages: BenchStage[] = [];
  for (const [stage, mImg, pImg] of stageOutputs) {
    const sdir = join(stagesDir, stage.slug);
    writeTracked(join(sdir, "AH065_M_V0110.bin"), mImg);
    if (stage.panelPatches.length > 0) {
      writeTracked(join(sdir, "AH065_P_V0101.bin"), pImg);
    }
    builtStages.push(stage);
  }

  const dspSha256s: Record<string, string> = {};
  if (stockDsp !== null) {
    dspSha256s.stock = sha256Bytes(stockDsp);
  }
  for (const [name, datBytes] of dspStageOutputs) {
    const sdir = join(stagesDir, `dsp-0205-${name}`);
    writeTracked(join(sdir, "AH065_V0205.dat"), datBytes);
    dspSha256s[name] = sha256Bytes(datBytes);
  }

  const commandsMd = formatBenchCommands(resolvedOut, builtStages, {
    hasUpstream: flashPatchesDir !== null,
    flashSums,
    dsp0205Patches: Object.keys(dspPatchDocs),
    dspSha256s,
  });
  writeTracked(join(resolvedOut, "BENCH_COMMANDS.md"), Buffer.from(commandsMd, "utf8"));

  const checksumLines = [...manifestFiles]
    .sort(cmpAscii)
    .map(p => `${sha256Bytes(readFileSync(p))}  ${relative(resolvedOut, p).replaceAll("\\", "/")}`);
  const sumsPath = join(resolvedOut, "SHA256SUMS.txt");
  ensureSafeOutputPath(resolvedOut, sumsPath);
  const sumComments = Object.entries(flashSums)
    .sort(([a], [b]) => cmpAscii(a, b))
    .map(([path, value]) => `# Expected 0x4B User MAT ${value}  ${path}`);
  writeFileSync(sumsPath, [...checksumLines, ...sumComments].join("\n") + "\n", "utf8");

  return {
    out_dir: resolvedOut,
    local_patches: [...LOCAL_PATCH_ORDER],
    dsp_0205_patches: Object.keys(dspPatchDocs),
    upstream_patches: Object.keys(upstreamSources),
    stages: [
      ...builtStages.map(s => s.slug),
      ...Object.keys(dspPatchDocs).map(name => `dsp-0205-${name}`),
    ],
    files_hashed: checksumLines.length,
  };
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let parsed;
  try {
    parsed = parseArgs({
      args: [...argv],
      allowPositionals: false,
      options: {
        "out-dir": { type: "string" },
        zip: { type: "string" },
        main: { type: "string" },
        panel: { type: "string" },
        dsp: { type: "string" },
        "include-dsp-0205": { type: "boolean", default: false },
        "flash-dir": { type: "string" },
        "gcc-image": { type: "string" },
        overwrite: { type: "boolean", default: false },
        help: { type: "boolean", short: "h", default: false },
      },
    });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`error: ${msg}\n`);
    return 2;
  }

  if (parsed.values.help) {
    process.stdout.write(
      [
        "usage: bench-kit [-h] --out-dir OUT_DIR [--zip ZIP_PATH] [--main MAIN_PATH] [--panel PANEL_PATH] [--dsp DSP_PATH] [--include-dsp-0205] [--flash-dir FLASH_DIR] [--gcc-image GCC_IMAGE] [--overwrite]",
        "",
        "Build a staged, checksum-verified FT-891 weekend bench flash kit strictly outside any Git/jj repository.",
      ].join("\n") + "\n",
    );
    return 0;
  }

  if (!parsed.values["out-dir"]) {
    process.stderr.write("error: --out-dir is required\n");
    return 2;
  }

  try {
    const summary = buildBenchKit({
      outDir: parsed.values["out-dir"],
      zipPath: parsed.values.zip ?? null,
      mainPath: parsed.values.main ?? null,
      panelPath: parsed.values.panel ?? null,
      dspPath: parsed.values.dsp ?? null,
      flashDir: parsed.values["flash-dir"] ?? null,
      gccImage: parsed.values["gcc-image"] ?? null,
      overwrite: parsed.values.overwrite,
      includeDsp0205: parsed.values["include-dsp-0205"],
    });
    process.stdout.write(
      `Bench kit ready at ${summary.out_dir} (${summary.stages.length} stages, ${summary.files_hashed} checksummed files)\n`,
    );
    process.stdout.write(
      `  Verify:  cd ${JSON.stringify(summary.out_dir)} && shasum -a 256 -c SHA256SUMS.txt\n`,
    );
    process.stdout.write(`  Guide:   ${join(summary.out_dir, "BENCH_COMMANDS.md")}\n`);
    return 0;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`error: ${msg}\n`);
    return 1;
  }
}

if (import.meta.main) {
  process.exitCode = main();
}
