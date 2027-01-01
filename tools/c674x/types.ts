/** Shared constants, types, and low-level byte/hex helpers for TMS320C674x DSP tooling. */

export const L2_RAM_BASE = 0x11800000;
export const L2_RAM_SIZE = 0x40000; // 256 KiB internal L2 SRAM on TMS320C6746
export const L2_RAM_END = L2_RAM_BASE + L2_RAM_SIZE;
export const DSP_L2_RESERVED_LOW_END = 0x11802000; // Low 8 KiB reserved (vectors/boot/SBL, matching 891flash)
export const DAT_HEADER_SIZE = 12; // <III: [file_length, byte_sum(data[8:]), entry_point]
export const DSP_TWO_SECTOR_CEILING = 0x20000; // 131,072 B (2 x 64 KiB NOR sectors)
export const STOCK_DSP_DAT_SIZE = 124260; // Stock AH065_V0205.dat length (data/stock-2022-12.toml)
export const FT891_SCOPE_DAT_SIZE = 127988; // Hardware-proven ft891_scope AH065_V0205.dat length
export const EMIFA_CS2_START = 0x60000000;
export const EMIFA_DVS_NOR_START = 0x60180000; // SBL boot flash occupies [0x60000000, 0x60180000)
export const EMIFA_CS2_END = 0x60400000;
export const DSP_DVS_NOR_WRITERS: ReadonlySet<number> = new Set([
  0x1180ac34,
  0x1180ab28,
  0x1180aa78,
]);
export const DSP_DVS_STATE_START = 0x11833300;
export const DSP_DVS_STATE_END = 0x11833328; // Half-open [0x11833300, 0x11833328) == 0x11833300..0x11833327

export const DISP21_MIN = -(1 << 20);
export const DISP21_MAX = (1 << 20) - 1;
export const DISP12_MIN = -(1 << 11);
export const DISP12_MAX = (1 << 11) - 1;

export const DSP_WRITABLE_ARG_REGS = ["A4", "B4", "A6", "B6", "A8", "B8", "A13"] as const;

export interface BootSection {
  readonly index: number;
  readonly fileOffset: number;
  readonly address: number;
  readonly size: number;
  readonly end: number;
  readonly data: Uint8Array;
}

export interface DspBootTable {
  readonly fileLength: number;
  readonly checksum: number;
  readonly entryPoint: number;
  readonly sections: readonly BootSection[];
  readonly loadedBytes: number;
}

export interface DspInPlaceEdit {
  readonly address: number;
  readonly data: Uint8Array;
  readonly expect: Uint8Array | null;
}

export interface DspNewSection {
  readonly address: number;
  readonly data: Uint8Array;
}

export interface DspTrimSpec {
  readonly address: number;
  readonly size: number;
  readonly note?: string;
}

export interface NormalizedDspPatch {
  readonly kind: "normalized-dsp-patch";
  readonly name: string;
  readonly inPlaceEdits: readonly DspInPlaceEdit[];
  readonly newSections: readonly DspNewSection[];
  readonly trimmedSpans?: readonly DspTrimSpec[];
}

export type DspBranchKind = "b" | "callp" | "bnop" | "b_reg" | "bnop_reg";

export interface AssembledInsn {
  readonly address: number;
  readonly word: number;
  readonly lineno: number;
  readonly mnemonic: string;
  readonly isData: boolean;
  readonly branchTarget: number | null;
  readonly branchKind: DspBranchKind | null;
  readonly nopCycles: number;
  readonly parallel: boolean;
}

export interface AssembledObject {
  readonly baseAddress: number;
  readonly endAddress: number;
  readonly data: Uint8Array;
  readonly symbols: Readonly<Record<string, number>>;
  readonly instructions: readonly AssembledInsn[];
  readonly insnAddrs: ReadonlySet<number>;
  readonly packetEntryAddrs: ReadonlySet<number>;
}

export interface Region {
  readonly address: number;
  readonly data: Uint8Array;
  readonly erased: boolean;
  readonly expect: Uint8Array | null;
}

export interface HardwareGuard {
  readonly codec: string;
  readonly compatibleVersions: readonly string[];
  readonly incompatibleVersions: readonly string[];
}

export interface SpanClaim {
  readonly start: number;
  readonly end: number;
  readonly note: string;
}

export interface DspPlaceSpec {
  readonly address: number;
  readonly sources: readonly string[];
  readonly over: string;
  readonly size: number | null;
}

export interface DspHookSpec {
  readonly address: number;
  readonly insn: string;
  readonly symbol: string;
  readonly expect: Uint8Array | null;
  readonly parallel: boolean | null;
  readonly writableArgs: readonly string[];
}

export interface DspTargetSpec {
  readonly release: string;
  readonly imageFormat: "dat-l2";
  readonly hardwareGuard: HardwareGuard;
  readonly allowDvsNorReads: boolean;
  readonly places: readonly DspPlaceSpec[];
  readonly hooks: readonly DspHookSpec[];
  readonly edits: readonly Region[];
  readonly trims?: readonly DspTrimSpec[];
  readonly symbols: Readonly<Record<string, number>>;
  readonly baseName?: string;
  readonly baseSize?: number;
  readonly baseSha256?: string;
}

export interface DspPatchRegionInput {
  readonly offset?: number | string;
  readonly address?: number | string;
  readonly hex: string;
  readonly expect?: string | null;
}

export interface DspPatchSectionInput {
  readonly address: number | string;
  readonly hex: string;
}

export interface DspPatchTrimInput {
  readonly address: number | string;
  readonly size: number;
}

export interface DspPatchTargetInput {
  readonly base_name?: string;
  readonly base_size?: number;
  readonly base_sha256?: string;
  readonly result_size?: number;
  readonly result_sha256?: string;
  readonly format?: string;
  readonly dsp_release?: string;
  readonly hardware_guard?: {
    readonly codec: string;
    readonly compatible_versions: readonly string[];
    readonly incompatible_versions: readonly string[];
  };
  readonly regions?: readonly DspPatchRegionInput[];
  readonly sections?: readonly DspPatchSectionInput[];
  readonly trim_sections?: readonly DspPatchTrimInput[];
}

export interface DspPatchDocumentInput {
  readonly id?: string;
  readonly name?: string;
  readonly version?: string;
  readonly note?: string;
  readonly targets?: Readonly<Record<string, DspPatchTargetInput>>;
  readonly format?: string;
  readonly base_size?: number;
  readonly base_sha256?: string;
  readonly result_size?: number;
  readonly result_sha256?: string;
  readonly regions?: readonly DspPatchRegionInput[];
  readonly sections?: readonly DspPatchSectionInput[];
  readonly trim_sections?: readonly DspPatchTrimInput[];
}

export interface DspLinkResult {
  readonly regions: readonly Region[];
  readonly assembledObjs: readonly AssembledObject[];
  readonly placedSymbols: Readonly<Record<string, number>>;
}

export interface DspAuditCfgResult {
  readonly storeHits: readonly (readonly [number, number | null])[];
  readonly regBranchHits: readonly (readonly [number, number | null])[];
  readonly loadHazardErrors: readonly string[];
  readonly writePortHazardErrors: readonly string[];
}

export function hexAddr(value: number): string {
  if (value < 0) return `-0x${(-value).toString(16)}`;
  return `0x${value.toString(16)}`;
}

export function hexWord(value: number): string {
  return `0x${(value >>> 0).toString(16).padStart(8, "0")}`;
}

export function u32(value: number): number {
  return value >>> 0;
}

export function packU32Le(word: number): Uint8Array {
  const out = new Uint8Array(4);
  const view = new DataView(out.buffer);
  view.setUint32(0, word >>> 0, true);
  return out;
}

export function readU32Le(data: Uint8Array, offset = 0): number {
  const view = new DataView(data.buffer, data.byteOffset + offset, 4);
  return view.getUint32(0, true);
}

export function bytesToHex(data: Uint8Array): string {
  return Buffer.from(data.buffer, data.byteOffset, data.byteLength).toString("hex");
}

export function hexToBytes(hex: string, where = "hex"): Uint8Array {
  const compact = hex.replace(/\s+/g, "");
  if (compact.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(compact)) {
    throw new Error(`${where}: invalid hex string ${JSON.stringify(hex)}`);
  }
  return new Uint8Array(Buffer.from(compact, "hex"));
}

export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

const INT_LITERAL_RE = /^([+-])?(?:0[xX]([0-9a-fA-F]+)|0[bB]([01]+)|0[oO]([0-7]+)|(0+|([1-9][0-9]*)))$/;

/** Parse an integer literal strictly matching Python `int(text, 0)` (no trailing garbage). */
export function parseIntLiteral(text: string): number | null {
  const trimmed = text.trim();
  const match = INT_LITERAL_RE.exec(trimmed);
  if (!match) return null;
  const sign = match[1] === "-" ? -1 : 1;
  let value: number;
  if (match[2] !== undefined) {
    value = Number.parseInt(match[2], 16);
  } else if (match[3] !== undefined) {
    value = Number.parseInt(match[3], 2);
  } else if (match[4] !== undefined) {
    value = Number.parseInt(match[4], 8);
  } else {
    value = Number.parseInt(match[5], 10);
  }
  if (!Number.isSafeInteger(value)) return null;
  const signed = sign * value;
  return signed === 0 ? 0 : signed;
}
