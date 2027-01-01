/** Yaesu FT-891 TI C674x `.dat` boot-table parser, serializer, and `dat-l2` composer. */

import { createHash } from "node:crypto";
import {
  type BootSection,
  DAT_HEADER_SIZE,
  DSP_L2_RESERVED_LOW_END,
  DSP_TWO_SECTOR_CEILING,
  type DspBootTable,
  type DspInPlaceEdit,
  type DspNewSection,
  type DspPatchDocumentInput,
  type DspPatchTargetInput,
  type DspTrimSpec,
  L2_RAM_BASE,
  L2_RAM_END,
  L2_RAM_SIZE,
  type NormalizedDspPatch,
  bytesEqual,
  bytesToHex,
  hexAddr,
  hexToBytes,
  hexWord,
  parseIntLiteral,
  readU32Le,
} from "./types.ts";

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function byteSumU32(data: Uint8Array, start = 0): number {
  let sum = 0;
  for (let i = start; i < data.length; i++) sum += data[i];
  return sum >>> 0;
}

/** Parse and validate a Yaesu FT-891 TI C674x `.dat` boot table. */
export function parseDspDat(data: Uint8Array): DspBootTable {
  if (data.length < DAT_HEADER_SIZE + 4) {
    throw new Error("DSP .dat boot table is truncated");
  }
  const fileLength = readU32Le(data, 0);
  const checksum = readU32Le(data, 4);
  const entryPoint = readU32Le(data, 8);
  if (fileLength !== data.length) {
    throw new Error(
      `DSP .dat header length ${fileLength} does not match file size ${data.length}`,
    );
  }
  const actualChecksum = byteSumU32(data, 8);
  if (actualChecksum !== checksum) {
    throw new Error(
      `DSP .dat checksum mismatch: header ${hexWord(checksum)}, computed ${hexWord(actualChecksum)}`,
    );
  }

  let offset = DAT_HEADER_SIZE;
  const sections: BootSection[] = [];
  const occupied: Array<[number, number]> = [];
  let terminated = false;

  while (offset + 4 <= data.length) {
    const size = readU32Le(data, offset);
    if (size === 0) {
      if (offset + 4 !== data.length) {
        throw new Error(
          `DSP .dat has ${data.length - offset - 4} trailing bytes after terminator`,
        );
      }
      terminated = true;
      break;
    }
    if (offset + 8 > data.length) {
      throw new Error(`DSP .dat truncated section header at offset ${hexAddr(offset)}`);
    }
    const address = readU32Le(data, offset + 4);
    const payloadStart = offset + 8;
    const payloadEnd = payloadStart + size;
    if (payloadEnd > data.length) {
      throw new Error(`DSP .dat section ${sections.length} extends past end of file`);
    }
    if (address < L2_RAM_BASE || address + size > L2_RAM_END) {
      throw new Error(
        `DSP .dat section ${sections.length} [${hexAddr(address)}, ${hexAddr(address + size)}) ` +
          "lies outside C674x L2 RAM",
      );
    }
    if (address % 4 !== 0 || size % 4 !== 0) {
      throw new Error(
        `DSP .dat section ${sections.length} at ${hexAddr(address)} (size ${size}) is not 4-byte aligned`,
      );
    }
    for (const [prevStart, prevEnd] of occupied) {
      if (address < prevEnd && prevStart < address + size) {
        throw new Error(
          `DSP .dat section ${sections.length} overlaps [${hexAddr(prevStart)}, ${hexAddr(prevEnd)})`,
        );
      }
    }
    occupied.push([address, address + size]);
    sections.push({
      index: sections.length,
      fileOffset: payloadStart,
      address,
      size,
      end: address + size,
      data: data.slice(payloadStart, payloadEnd),
    });
    offset = payloadEnd;
  }

  if (!terminated) throw new Error("DSP .dat missing 0x00000000 terminator");
  if (sections.length === 0) throw new Error("DSP .dat contains no sections");
  if (!sections.some(s => s.address <= entryPoint && entryPoint < s.end)) {
    throw new Error(
      `DSP .dat entry point ${hexAddr(entryPoint)} does not fall inside any loaded section`,
    );
  }
  const loadedBytes = sections.reduce((acc, s) => acc + s.size, 0);
  return { fileLength, checksum, entryPoint, sections, loadedBytes };
}

/** Serialize L2 boot sections into a valid `.dat` with fresh length+checksum header. */
export function serializeDspDat(
  entryPoint: number,
  sections: readonly (readonly [number, Uint8Array])[],
): Uint8Array {
  let bodyLen = 4 + 4; // entry_point + 0 terminator
  for (const [address, payload] of sections) {
    if (payload.length === 0) {
      throw new Error(`DSP .dat section at ${hexAddr(address)} is empty`);
    }
    if (address % 4 !== 0 || payload.length % 4 !== 0) {
      throw new Error(
        `DSP .dat section at ${hexAddr(address)} (len ${payload.length}) must be 4-byte aligned`,
      );
    }
    bodyLen += 8 + payload.length;
  }

  const out = new Uint8Array(8 + bodyLen);
  const view = new DataView(out.buffer);
  view.setUint32(8, entryPoint >>> 0, true);
  let cursor = 12;
  for (const [address, payload] of sections) {
    view.setUint32(cursor, payload.length >>> 0, true);
    view.setUint32(cursor + 4, address >>> 0, true);
    out.set(payload, cursor + 8);
    cursor += 8 + payload.length;
  }
  view.setUint32(cursor, 0, true);

  const fileLength = out.length;
  const checksum = byteSumU32(out, 8);
  view.setUint32(0, fileLength >>> 0, true);
  view.setUint32(4, checksum >>> 0, true);
  parseDspDat(out);
  return out;
}

/** Expand a validated DSP `.dat` into a flat 256 KiB C674x L2 RAM image. */
export function decodeDspL2Image(datBytes: Uint8Array): [DspBootTable, Uint8Array] {
  const table = parseDspDat(datBytes);
  const image = new Uint8Array(L2_RAM_SIZE);
  for (const sec of table.sections) {
    image.set(sec.data, sec.address - L2_RAM_BASE);
  }
  return [table, image];
}

function parseHexAddr(raw: unknown, where: string): number {
  if (typeof raw === "number" && Number.isInteger(raw)) return raw;
  if (typeof raw === "string") {
    const val = parseIntLiteral(raw);
    if (val !== null) return val;
  }
  throw new Error(`${where}: invalid address ${JSON.stringify(raw)}`);
}

function extractDspTarget(
  patchDoc: DspPatchDocumentInput | DspPatchTargetInput,
  name: string,
): DspPatchTargetInput {
  if ("targets" in patchDoc && patchDoc.targets && typeof patchDoc.targets === "object") {
    if (!Object.hasOwn(patchDoc.targets, "dsp")) {
      throw new Error(`${name}: patch has no 'dsp' target`);
    }
    return patchDoc.targets.dsp;
  }
  return patchDoc as DspPatchTargetInput;
}

function verifyStockDatFingerprint(
  stockDat: Uint8Array,
  target: DspPatchTargetInput,
  name: string,
): void {
  if (target.base_size !== undefined && stockDat.length !== target.base_size) {
    throw new Error(
      `${name}: stock DSP .dat size mismatch (got ${stockDat.length}, expected ${target.base_size})`,
    );
  }
  if (target.base_sha256 !== undefined) {
    const actual = sha256Hex(stockDat);
    if (actual !== target.base_sha256) {
      throw new Error(
        `${name}: stock DSP .dat SHA-256 mismatch (got ${actual.slice(0, 12)}..., expected ${target.base_sha256.slice(0, 12)}...)`,
      );
    }
  }
}

/** Lift a legacy `"format": "dat"` patch (e.g. ft891_scope) into L2 space. */
export function liftLegacyDatPatch(
  stockDat: Uint8Array,
  patchDoc: DspPatchDocumentInput | DspPatchTargetInput,
  options?: { readonly name?: string },
): NormalizedDspPatch {
  const name = options?.name ?? "<legacy-dat>";
  const target = extractDspTarget(patchDoc, name);
  if (target.format !== "dat") {
    throw new Error(
      `${name}: expected format 'dat', got ${JSON.stringify(target.format)}`,
    );
  }
  verifyStockDatFingerprint(stockDat, target, name);

  const stockTable = parseDspDat(stockDat);
  const resultSize = target.result_size ?? stockDat.length;
  if (!Number.isInteger(resultSize) || resultSize < stockDat.length) {
    throw new Error(`${name}: invalid result_size ${JSON.stringify(resultSize)}`);
  }

  const buf = new Uint8Array(resultSize);
  buf.set(stockDat, 0);

  for (const row of target.regions ?? []) {
    const off = parseHexAddr(row.offset, `${name}.region.offset`);
    const data = hexToBytes(row.hex, `${name}.region.hex`);
    const end = off + data.length;
    if (off < 0 || end > buf.length) {
      throw new Error(
        `${name}: legacy region ${hexAddr(off)}..${hexAddr(end)} out of bounds`,
      );
    }
    if (row.expect !== undefined && row.expect !== null) {
      const expect = hexToBytes(row.expect, `${name}.region.expect`);
      if (off + expect.length > stockDat.length) {
        throw new Error(`${name}: legacy expect at ${hexAddr(off)} exceeds stock length`);
      }
      const actual = stockDat.subarray(off, off + expect.length);
      if (!bytesEqual(actual, expect)) {
        throw new Error(
          `${name}: legacy expect mismatch at ${hexAddr(off)}: ` +
            `expected ${bytesToHex(expect)}, stock has ${bytesToHex(actual)}`,
        );
      }
    }
    buf.set(data, off);
  }

  if (target.result_sha256) {
    const actualSha = sha256Hex(buf);
    if (actualSha !== target.result_sha256) {
      throw new Error(
        `${name}: lifted legacy .dat result_sha256 mismatch ` +
          `(got ${actualSha.slice(0, 12)}..., expected ${target.result_sha256.slice(0, 12)}...)`,
      );
    }
  }

  const patchedTable = parseDspDat(buf);
  if (patchedTable.entryPoint !== stockTable.entryPoint) {
    throw new Error(
      `${name}: legacy DSP patch changes entry point ` +
        `(${hexAddr(stockTable.entryPoint)} -> ${hexAddr(patchedTable.entryPoint)})`,
    );
  }

  const stockByAddr = new Map<number, BootSection>(
    stockTable.sections.map(s => [s.address, s]),
  );
  const inPlaceEdits: DspInPlaceEdit[] = [];
  const newSections: DspNewSection[] = [];

  for (const sec of patchedTable.sections) {
    const orig = stockByAddr.get(sec.address);
    if (orig !== undefined) {
      if (orig.size !== sec.size) {
        throw new Error(
          `${name}: legacy DSP patch resized stock section at ${hexAddr(sec.address)}`,
        );
      }
      let i = 0;
      while (i < sec.size) {
        if (sec.data[i] !== orig.data[i]) {
          const start = i;
          while (i < sec.size && sec.data[i] !== orig.data[i]) i++;
          inPlaceEdits.push({
            address: sec.address + start,
            data: sec.data.slice(start, i),
            expect: orig.data.slice(start, i),
          });
        } else {
          i++;
        }
      }
    } else {
      newSections.push({ address: sec.address, data: sec.data });
    }
  }

  return {
    kind: "normalized-dsp-patch",
    name,
    inPlaceEdits,
    newSections,
  };
}

function isNormalizedDspPatch(
  patch: DspPatchDocumentInput | DspPatchTargetInput | NormalizedDspPatch,
): patch is NormalizedDspPatch {
  return "kind" in patch && patch.kind === "normalized-dsp-patch";
}

/** Normalize either a legacy `"dat"` or clean-room `"dat-l2"` patch into L2 space. */
export function normalizeDspPatch(
  stockDat: Uint8Array,
  patch: DspPatchDocumentInput | DspPatchTargetInput | NormalizedDspPatch,
  options?: { readonly name?: string },
): NormalizedDspPatch {
  if (isNormalizedDspPatch(patch)) return patch;
  const doc = patch as DspPatchDocumentInput;
  const label = options?.name ?? String(doc.id ?? doc.name ?? "<dsp-patch>");
  const target = extractDspTarget(patch, label);
  const fmt = target.format;
  if (fmt === "dat") {
    return liftLegacyDatPatch(stockDat, target, { name: label });
  }
  if (fmt !== "dat-l2") {
    throw new Error(
      `${label}: unsupported DSP target format ${JSON.stringify(fmt)} (expected 'dat' or 'dat-l2')`,
    );
  }
  verifyStockDatFingerprint(stockDat, target, label);

  const edits: DspInPlaceEdit[] = [];
  for (const row of target.regions ?? []) {
    const addr = parseHexAddr(row.offset ?? row.address, `${label}.regions.offset`);
    const data = hexToBytes(row.hex, `${label}.regions.hex`);
    if (data.length === 0) {
      throw new Error(`${label}: empty region at ${hexAddr(addr)}`);
    }
    const expect =
      row.expect !== undefined && row.expect !== null
        ? hexToBytes(row.expect, `${label}.regions.expect`)
        : null;
    if (expect !== null && expect.length !== data.length) {
      throw new Error(`${label}: expect length mismatch at ${hexAddr(addr)}`);
    }
    edits.push({ address: addr, data, expect });
  }

  const sections: DspNewSection[] = [];
  for (const row of target.sections ?? []) {
    const addr = parseHexAddr(row.address, `${label}.sections.address`);
    const data = hexToBytes(row.hex, `${label}.sections.hex`);
    if (data.length === 0) {
      throw new Error(`${label}: empty section at ${hexAddr(addr)}`);
    }
    sections.push({ address: addr, data });
  }

  const trimmedSpans: DspTrimSpec[] = [];
  for (const row of target.trim_sections ?? []) {
    const addr = parseHexAddr(row.address, `${label}.trim_sections.address`);
    const size = row.size;
    if (typeof size !== "number" || !Number.isInteger(size) || size <= 0) {
      throw new Error(`${label}: invalid trim_sections size at ${hexAddr(addr)}`);
    }
    if (addr % 4 !== 0 || size % 4 !== 0) {
      throw new Error(
        `${label}: trim_sections at ${hexAddr(addr)} (size ${size}) must be 4-byte aligned`,
      );
    }
    if (addr < DSP_L2_RESERVED_LOW_END || addr + size > L2_RAM_END) {
      throw new Error(
        `${label}: trim_sections [${hexAddr(addr)}, ${hexAddr(addr + size)}) outside writable L2 RAM`,
      );
    }
    trimmedSpans.push({ address: addr, size });
  }

  return {
    kind: "normalized-dsp-patch",
    name: label,
    inPlaceEdits: edits,
    newSections: sections,
    trimmedSpans,
  };
}

/** Compose zero or more DSP patches onto pristine stock `.dat` in L2 space. */
export function composeDspDat(
  stockDat: Uint8Array,
  patches: readonly (DspPatchDocumentInput | DspPatchTargetInput | NormalizedDspPatch)[],
  options?: { readonly maxBytes?: number },
): Uint8Array {
  const maxBytes = options?.maxBytes ?? DSP_TWO_SECTOR_CEILING;
  const stockTable = parseDspDat(stockDat);
  const sectionBufs: Array<[number, Uint8Array]> = stockTable.sections.map(sec => [
    sec.address,
    new Uint8Array(sec.data),
  ]);
  const stockSpans: Array<[number, number]> = stockTable.sections.map(sec => [
    sec.address,
    sec.end,
  ]);
  const writtenL2 = new Map<number, string>();
  const addedSections: Array<[number, Uint8Array, string]> = [];
  const trimmedSpans: Array<{ address: number; size: number; end: number; owner: string }> = [];

  for (const patch of patches) {
    const norm = normalizeDspPatch(stockDat, patch);

    for (const trim of norm.trimmedSpans ?? []) {
      const start = trim.address;
      const end = start + trim.size;
      if (start < DSP_L2_RESERVED_LOW_END || end > L2_RAM_END || start % 4 !== 0 || trim.size % 4 !== 0) {
        throw new Error(
          `${norm.name}: trim_sections [${hexAddr(start)}, ${hexAddr(end)}) invalid bounds or alignment`,
        );
      }
      if (start <= stockTable.entryPoint && stockTable.entryPoint < end) {
        throw new Error(
          `${norm.name}: trim_sections [${hexAddr(start)}, ${hexAddr(end)}) covers entry_point ${hexAddr(stockTable.entryPoint)}`,
        );
      }
      const owningSec = stockSpans.find(([sLo, sHi]) => sLo <= start && end <= sHi);
      if (!owningSec) {
        throw new Error(
          `${norm.name}: trim_sections [${hexAddr(start)}, ${hexAddr(end)}) does not lie inside a single stock DSP section`,
        );
      }
      for (const prev of trimmedSpans) {
        if (start < prev.end && prev.address < end) {
          throw new Error(
            `${norm.name}: trim_sections [${hexAddr(start)}, ${hexAddr(end)}) overlaps [${hexAddr(prev.address)}, ${hexAddr(prev.end)}) (${prev.owner})`,
          );
        }
      }
      trimmedSpans.push({ address: start, size: trim.size, end, owner: norm.name });
    }

    for (const edit of norm.inPlaceEdits) {
      const start = edit.address;
      const end = start + edit.data.length;
      if (start < L2_RAM_BASE || end > L2_RAM_END) {
        throw new Error(
          `${norm.name}: in-place edit [${hexAddr(start)}, ${hexAddr(end)}) outside L2 RAM`,
        );
      }
      if (start < DSP_L2_RESERVED_LOW_END) {
        throw new Error(
          `${norm.name}: in-place edit [${hexAddr(start)}, ${hexAddr(end)}) overlaps reserved low L2 ` +
            `[${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
        );
      }
      let targetSec: [number, Uint8Array] | null = null;
      for (const pair of sectionBufs) {
        const [secAddr, secBuf] = pair;
        if (secAddr <= start && end <= secAddr + secBuf.length) {
          targetSec = pair;
          break;
        }
      }
      if (targetSec === null) {
        throw new Error(
          `${norm.name}: in-place edit [${hexAddr(start)}, ${hexAddr(end)}) does not fall inside a stock DSP section`,
        );
      }
      for (let addr = start; addr < end; addr++) {
        const owner = writtenL2.get(addr);
        if (owner !== undefined) {
          throw new Error(`${norm.name}: L2 byte collision at ${hexAddr(addr)} with ${owner}`);
        }
      }
      const [secAddr, secBuf] = targetSec;
      const rel = start - secAddr;
      const original = secBuf.slice(rel, rel + edit.data.length);
      if (edit.expect !== null && !bytesEqual(original, edit.expect)) {
        throw new Error(
          `${norm.name}: stock expect mismatch at ${hexAddr(start)}: ` +
            `expected ${bytesToHex(edit.expect)}, stock has ${bytesToHex(original)}`,
        );
      }
      secBuf.set(edit.data, rel);
      for (let addr = start; addr < end; addr++) {
        writtenL2.set(addr, norm.name);
      }
    }

    for (const sec of norm.newSections) {
      const start = sec.address;
      const end = start + sec.data.length;
      if (start % 4 !== 0 || sec.data.length % 4 !== 0) {
        throw new Error(
          `${norm.name}: new section at ${hexAddr(start)} (len ${sec.data.length}) must be 4-byte aligned`,
        );
      }
      if (start < L2_RAM_BASE || end > L2_RAM_END) {
        throw new Error(
          `${norm.name}: new section [${hexAddr(start)}, ${hexAddr(end)}) outside L2 RAM`,
        );
      }
      if (start < DSP_L2_RESERVED_LOW_END) {
        throw new Error(
          `${norm.name}: new section [${hexAddr(start)}, ${hexAddr(end)}) overlaps reserved low L2 ` +
            `[${hexAddr(L2_RAM_BASE)}, ${hexAddr(DSP_L2_RESERVED_LOW_END)})`,
        );
      }
      for (const [sLo, sHi] of stockSpans) {
        if (start < sHi && sLo < end) {
          throw new Error(
            `${norm.name}: new section [${hexAddr(start)}, ${hexAddr(end)}) overlaps stock section [${hexAddr(sLo)}, ${hexAddr(sHi)})`,
          );
        }
      }
      for (const [aAddr, aData, aOwner] of addedSections) {
        const aEnd = aAddr + aData.length;
        if (start < aEnd && aAddr < end) {
          throw new Error(
            `${norm.name}: new section [${hexAddr(start)}, ${hexAddr(end)}) overlaps [${hexAddr(aAddr)}, ${hexAddr(aEnd)}) (${aOwner})`,
          );
        }
      }
      addedSections.push([start, sec.data, norm.name]);
    }
  }

  // Reject any overlap between in-place edits and trimmed stock spans.
  for (const trim of trimmedSpans) {
    for (let addr = trim.address; addr < trim.end; addr++) {
      const editOwner = writtenL2.get(addr);
      if (editOwner !== undefined) {
        throw new Error(
          `${trim.owner}: trim_sections [${hexAddr(trim.address)}, ${hexAddr(trim.end)}) overlaps in-place edit at ${hexAddr(addr)} (${editOwner})`,
        );
      }
    }
  }

  // Subtract trimmed sub-spans from their owning stock boot sections.
  const finalStockSections: Array<[number, Uint8Array]> = [];
  for (const [secAddr, secBuf] of sectionBufs) {
    const secEnd = secAddr + secBuf.length;
    const secTrims = trimmedSpans
      .filter(t => t.address >= secAddr && t.end <= secEnd)
      .sort((a, b) => a.address - b.address);
    if (secTrims.length === 0) {
      finalStockSections.push([secAddr, secBuf]);
      continue;
    }
    let cursor = secAddr;
    for (const t of secTrims) {
      if (t.address > cursor) {
        finalStockSections.push([cursor, secBuf.slice(cursor - secAddr, t.address - secAddr)]);
      }
      cursor = t.end;
    }
    if (cursor < secEnd) {
      finalStockSections.push([cursor, secBuf.slice(cursor - secAddr)]);
    }
  }

  const allSections: Array<[number, Uint8Array]> = [
    ...finalStockSections,
    ...addedSections.map(([addr, data]): [number, Uint8Array] => [addr, data]),
  ];

  const out = serializeDspDat(stockTable.entryPoint, allSections);
  if (out.length > maxBytes) {
    throw new Error(
      `composed DSP .dat is ${out.length} bytes, exceeding ${maxBytes}-byte (2-sector NOR) ceiling`,
    );
  }
  return out;
}
