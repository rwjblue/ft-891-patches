/** Offline unit tests for tools/bench-kit.ts (zero Yaesu firmware required). */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { crc32, deflateRawSync } from "node:zlib";
import {
  BENCH_STAGES,
  FLASH_REVISION,
  FLASH_SIZE,
  cleanManagedOutputs,
  composeStageImages,
  decodeSfl,
  ensureOutsideVcs,
  ensureSafeOutputPath,
  extractStockSfls,
  flashSum,
  formatBenchCommands,
  makeBenchStage,
  readZipEntries,
  stageMainPatches,
} from "../tools/bench-kit.ts";
import { ROOT, type StockProfile } from "../tools/patchbuild.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-bk-test-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** Build a minimal standard ZIP archive (stored or deflate) for offline tests. */
function writeTestZip(
  zipPath: string,
  members: readonly { name: string; data: Uint8Array; deflate?: boolean }[],
): void {
  const localParts: Buffer[] = [];
  const cdParts: Buffer[] = [];
  let offset = 0;

  for (const member of members) {
    const nameBuf = Buffer.from(member.name, "utf8");
    const raw = Buffer.from(member.data);
    const method = member.deflate ? 8 : 0;
    const payload = member.deflate ? deflateRawSync(raw) : raw;
    const checksum = crc32(raw) >>> 0;

    const lfh = Buffer.alloc(30);
    lfh.writeUInt32LE(0x04034b50, 0);
    lfh.writeUInt16LE(20, 4);
    lfh.writeUInt16LE(0, 6);
    lfh.writeUInt16LE(method, 8);
    lfh.writeUInt16LE(0, 10);
    lfh.writeUInt16LE(0, 12);
    lfh.writeUInt32LE(checksum, 14);
    lfh.writeUInt32LE(payload.length, 18);
    lfh.writeUInt32LE(raw.length, 22);
    lfh.writeUInt16LE(nameBuf.length, 26);
    lfh.writeUInt16LE(0, 28);

    localParts.push(lfh, nameBuf, payload);

    const cdh = Buffer.alloc(46);
    cdh.writeUInt32LE(0x02014b50, 0);
    cdh.writeUInt16LE(20, 4);
    cdh.writeUInt16LE(20, 6);
    cdh.writeUInt16LE(0, 8);
    cdh.writeUInt16LE(method, 10);
    cdh.writeUInt16LE(0, 12);
    cdh.writeUInt16LE(0, 14);
    cdh.writeUInt32LE(checksum, 16);
    cdh.writeUInt32LE(payload.length, 20);
    cdh.writeUInt32LE(raw.length, 24);
    cdh.writeUInt16LE(nameBuf.length, 28);
    cdh.writeUInt16LE(0, 30);
    cdh.writeUInt16LE(0, 32);
    cdh.writeUInt16LE(0, 34);
    cdh.writeUInt16LE(0, 36);
    cdh.writeUInt32LE(0, 38);
    cdh.writeUInt32LE(offset, 42);
    cdParts.push(cdh, nameBuf);

    offset += lfh.length + nameBuf.length + payload.length;
  }

  const cdBuf = Buffer.concat(cdParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(members.length, 8);
  eocd.writeUInt16LE(members.length, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  writeFileSync(zipPath, Buffer.concat([...localParts, cdBuf, eocd]));
}

test("ensureOutsideVcs rejects repo, symlinks, and nested VCS dirs", () => {
  assert.throws(() => ensureOutsideVcs(join(ROOT, "out-inside-repo")));

  withTempDir(td => {
    const ok = ensureOutsideVcs(join(td, "bench-kit"));
    assert.equal(ok, join(realpathSync(td), "bench-kit"));

    const link = join(td, "sneaky-link");
    symlinkSync(ROOT, link);
    assert.throws(() => ensureOutsideVcs(join(link, "kit")));

    const fakeRepo = join(td, "fake-repo");
    mkdirSync(join(fakeRepo, ".jj"), { recursive: true });
    assert.throws(() => ensureOutsideVcs(join(fakeRepo, "sub", "kit")));
  });
});

test("composeStageImages applies local and upstream without collision", () => {
  const stockMain = new Uint8Array(64).fill(0xff);
  const stockPanel = new Uint8Array(64).fill(0xff);
  stockMain[0x04] = 0xaa;
  stockPanel[0x08] = 0xbb;

  const doc = (
    board: string,
    image: Uint8Array,
    offset: number,
    value: string,
  ): Record<string, unknown> => ({
    targets: {
      [board]: {
        base_size: image.length,
        base_sha256: createHash("sha256").update(image).digest("hex"),
        regions: [
          {
            offset: `0x${offset.toString(16)}`,
            hex: value,
            expect: Buffer.from(image.subarray(offset, offset + 1)).toString("hex"),
          },
        ],
      },
    },
  });

  const docs: Record<string, Record<string, unknown>> = {
    p1: doc("main", stockMain, 4, "11"),
    p2: doc("main", stockMain, 8, "22"),
    ft891_up1: doc("main", stockMain, 16, "33"),
  };
  Object.assign(
    docs.p2.targets as Record<string, unknown>,
    doc("panel", stockPanel, 8, "22").targets,
  );
  const stage = makeBenchStage("test", "Test Stage", ["p1", "p2"], ["ft891_up1"], ["p2"]);
  docs.p1.requires = ["up1"];
  const [outM, outP] = composeStageImages(stockMain, stockPanel, docs, stage);
  assert.equal(outM[4], 0x11);
  assert.equal(outM[16], 0x33);
  assert.equal(outP[8], 0x22);

  assert.throws(
    () => composeStageImages(stockMain, stockPanel, docs, makeBenchStage("test", "Test", ["p2"])),
    /unexpected board/,
  );

  const upMain = (docs.ft891_up1.targets as Record<string, Record<string, unknown>>).main;
  upMain.base_size = 63;
  assert.throws(() => composeStageImages(stockMain, stockPanel, docs, stage), /expected 63 bytes/);
  upMain.base_size = 64;
  upMain.base_sha256 = "0".repeat(64);
  assert.throws(() => composeStageImages(stockMain, stockPanel, docs, stage), /SHA-256 mismatch/);

  docs.ft891_up1 = doc("main", stockMain, 4, "99");
  assert.throws(() => composeStageImages(stockMain, stockPanel, docs, stage), /collision/);
});

test("stage metadata is checked before any writes", () => {
  const stage = makeBenchStage("test", "Test", ["band-filters"], ["ft891_ifshift_preserve"]);
  const local: Record<string, unknown> = {};
  const upstream: Record<string, unknown> = {};
  const docs: Record<string, Record<string, unknown>> = {
    "band-filters": local,
    ft891_ifshift_preserve: upstream,
    "key-bus": {},
  };

  local.requires = ["key-bus"];
  assert.throws(
    () => composeStageImages(new Uint8Array(0), new Uint8Array(0), docs, stage),
    /requires key-bus/,
  );

  delete local.requires;
  local.conflicts = ["ifshift_preserve"];
  assert.throws(
    () => composeStageImages(new Uint8Array(0), new Uint8Array(0), docs, stage),
    /conflicts with ft891_ifshift_preserve/,
  );

  delete local.conflicts;
  upstream.conflicts = ["band-filters"];
  assert.throws(
    () => composeStageImages(new Uint8Array(0), new Uint8Array(0), docs, stage),
    /conflicts with band-filters/,
  );

  delete upstream.conflicts;
  for (const bucket of ["main_ram", "fram", "main_slots", "panel_slots"]) {
    local.allocations = { [bucket]: [{ start: 1, end: 3 }] };
    upstream.allocations = { [bucket]: [{ start: 2, end: 4 }] };
    assert.throws(
      () => composeStageImages(new Uint8Array(0), new Uint8Array(0), docs, stage),
      new RegExp(`${bucket}: overlap`),
    );
  }
});

test("raw SFL integrity, deflate ZIP reading, and duplicate basenames", () => {
  const rawBytes = Buffer.from("raw");
  const badBytes = Buffer.from("bad");
  const profile: StockProfile = {
    component: (["MAIN", "PANEL"] as const).map(board => ({
      name: `${board}.SFL`,
      board,
      bytes: 3,
      sha256: createHash("sha256").update(rawBytes).digest("hex"),
    })),
  };

  withTempDir(tmp => {
    const zipPath = join(tmp, "fixture.zip");
    writeTestZip(zipPath, [
      { name: "MAIN.SFL", data: rawBytes, deflate: true },
      { name: "folder/panel.sfl", data: rawBytes, deflate: false },
    ]);
    const extracted = extractStockSfls(zipPath, { profile });
    assert.equal(extracted.panel[0], "PANEL.SFL");
    assert.deepEqual(extracted.panel[1], new Uint8Array(rawBytes));
    assert.equal(readZipEntries(zipPath).length, 2);

    writeTestZip(zipPath, [
      { name: "MAIN.SFL", data: rawBytes },
      { name: "folder/panel.sfl", data: rawBytes },
      { name: "PANEL.SFL", data: rawBytes },
    ]);
    assert.throws(() => extractStockSfls(zipPath, { profile }), /duplicate/);

    writeTestZip(zipPath, [
      { name: "MAIN.SFL", data: rawBytes },
      { name: "folder/panel.sfl", data: badBytes },
    ]);
    assert.throws(() => extractStockSfls(zipPath, { profile }), /SHA-256 mismatch/);
  });
});

test("decodeSfl decodes valid encrypted SFL stream and rejects malformed streams", () => {
  const table = [
    0x1e, 0x27, 0x1b, 0x12, 0x11, 0x16, 0x19, 0x17, 0x24, 0x25, 0x29, 0x1c, 0x0d, 0x0b, 0x06,
    0x04, 0x03, 0x01, 0x02, 0x05, 0x07, 0x0c, 0x0e, 0x0f, 0x18, 0x1d, 0x20, 0x22, 0x2a, 0x2b,
    0x08, 0x09, 0x0a, 0x10, 0x13, 0x14, 0x15, 0x1a, 0x1f, 0x21, 0x28, 0x23, 0x26,
  ];
  const srec = (type: string, bytes: number[]) => {
    const count = bytes.length + 1;
    const sum = (count + bytes.reduce((a, b) => a + b, 0)) & 0xff;
    const csum = (0xff - sum) & 0xff;
    const body = [...bytes, csum].map(b => b.toString(16).toUpperCase().padStart(2, "0")).join("");
    return `S${type}${count.toString(16).toUpperCase().padStart(2, "0")}${body}`;
  };
  let ctr = 0;
  const encodeLine = (plain: string, isFirst: boolean): Buffer => {
    const toEnc = isFirst ? plain.slice(2) : plain;
    const out: number[] = isFirst ? [0x56, 0x53] : [];
    for (let i = 0; i < toEnc.length; i++) {
      out.push((toEnc.charCodeAt(i) + table[ctr]) & 0xff);
      ctr = (ctr + 1) % table.length;
    }
    out.push(0x0d, 0x0a);
    return Buffer.from(out);
  };
  const sfl = Buffer.concat([
    Buffer.from("; comment\r\n"),
    encodeLine(srec("0", [0x00, 0x00]), true),
    encodeLine(srec("1", [0x00, 0x10, 0xde, 0xad, 0xbe, 0xef]), false),
    encodeLine(srec("9", [0x00, 0x00]), false),
  ]);
  const decoded = decodeSfl(new Uint8Array(sfl), 64);
  assert.equal(decoded.length, 64);
  assert.deepEqual([...decoded.subarray(0x10, 0x14)], [0xde, 0xad, 0xbe, 0xef]);
  assert.equal(decoded[0], 0xff);

  assert.throws(() => decodeSfl(Buffer.from("not an sfl\n"), 64), /no VS record/);
});

test("MCU total requires a complete decoded image", () => {
  const count = Math.floor(0x03f60950 / 255);
  const remainder = 0x03f60950 % 255;
  const image = new Uint8Array(FLASH_SIZE);
  image.fill(0xff, 0, count);
  image[count] = remainder;
  assert.equal(flashSum(image), "0x05F40950");

  assert.throws(() => flashSum(image.subarray(0, FLASH_SIZE - 1)), /decoded MCU bytes/);
  const tooLong = new Uint8Array(FLASH_SIZE + 1);
  tooLong.set(image, 0);
  tooLong[FLASH_SIZE] = 0xff;
  assert.throws(() => flashSum(tooLong), /decoded MCU bytes/);
});

test("formatBenchCommands covers stages, safety rules, and revert", () => {
  const md = formatBenchCommands("/tmp/ft891-bench-kit", BENCH_STAGES, {
    hasUpstream: true,
    flashSums: { "example.bin": flashSum(new Uint8Array(FLASH_SIZE)) },
  });
  assert.ok(md.includes("shasum -a 256 -c SHA256SUMS.txt"));
  assert.ok(md.includes("891flash -patches"));
  assert.ok(md.includes(`rwjblue/891flash@${FLASH_REVISION}`));
  for (const expected of [
    "PGM LEFT",
    "PSU OFF",
    "PANEL writes are blocked in the kit",
    "hosted study's experimental checksum path is separate",
    "Neither a complete map nor a checksum qualifies PANEL readback",
    "0CC-000QC7",
    "not a kit stage",
    "checksum only, not full readback",
    "Do not start a paired install",
    "0x4B",
    "| `example.bin` | `0x01FE0000` |",
    "keep power on and USB connected",
    "Do not retry or power-cycle",
  ]) {
    assert.ok(md.includes(expected), `missing ${expected}`);
  }

  const commands = md.split("\n").filter(s => s.startsWith("ft891flash "));
  assert.ok(commands[0].startsWith("ft891flash --dry-run --main "));
  assert.ok(!commands[0].includes("--readback"));
  const writes = commands.slice(1).filter(s => !s.includes("--preflight"));
  assert.ok(writes.some(s => s.includes("/stages/")));
  assert.ok(writes.some(s => s.includes("/stock/")));
  for (const command of writes) {
    assert.ok(command.includes('--main --readback "$PORT"'));
    assert.ok(!command.includes("--panel"));
  }

  assert.deepEqual(BENCH_STAGES[BENCH_STAGES.length - 1].upstreamPatches, [
    "ft891_voltmeter",
    "ft891_keyhook_chain",
    "ft891_bandupdown",
  ]);
  assert.deepEqual(
    BENCH_STAGES.slice(0, -1).map(s => stageMainPatches(s)),
    [
      ["menu-bus", "band-filters"],
      ["menu-bus", "data-wide-default"],
      ["key-bus", "display-bus", "menu-favorites", "shift-multi", "softkey-pages"],
      ["key-bus", "lifecycle-bus", "function-pages", "profiles"],
      [
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "tx-bus",
        "display-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
      ],
      ["key-bus", "menu-bus", "atas-tune"],
      ["menu-bus", "dual-tx-meter"],
    ],
  );
  assert.deepEqual(
    BENCH_STAGES.map(s => s.panelPatches),
    [[], [], [], [], [], [], ["dual-tx-meter"], ["dual-tx-meter", "ft891_voltmeter"]],
  );

  for (const stage of BENCH_STAGES) {
    const section = md.split(`### ${stage.title}\n`)[1].split("\n#")[0];
    assert.ok(section.includes(`- MAIN: ${stageMainPatches(stage).join(", ")}\n`));
    assert.ok(section.includes(`${stage.slug}/AH065_M_V0110.bin`));
    if (stage.panelPatches.length > 0) {
      assert.ok(section.includes(`- PANEL: ${stage.panelPatches.join(", ")}\n`));
      assert.ok(section.includes(`${stage.slug}/AH065_P_V0101.bin`));
      assert.ok(section.includes("Offline only"));
      assert.ok(!section.includes("$PORT"));
      assert.equal(section.split("--preflight").length - 1, 2);
    } else {
      assert.ok(section.includes("restore stock MAIN only"));
      assert.ok(!section.includes("--panel"));
    }
  }

  assert.ok(md.includes("mixed pair of complete images is not an interrupted-write test"));
  assert.ok(md.includes("stage-2a-band-filters/AH065_M_V0110.bin"));
  assert.ok(md.includes("stage-2d-recommended-16mod/AH065_P_V0101.bin"));
  assert.ok(md.includes("stock/AH065_M_V0110.bin"));
  assert.ok(!md.includes("Stage 2D (16-mod Recommended Pack) was omitted"));

  const mdNoUp = formatBenchCommands("/tmp/ft891-bench-kit", BENCH_STAGES.slice(0, 3), {
    hasUpstream: false,
    flashSums: {},
  });
  assert.ok(mdNoUp.includes(`rwjblue/891flash@${FLASH_REVISION}`));
  assert.ok(!mdNoUp.includes("--panel"));
  assert.ok(mdNoUp.includes("Stage 2D (16-mod Recommended Pack) was omitted"));
  assert.ok(!mdNoUp.includes("Optional DSP 02-05"));

  const mdDsp = formatBenchCommands("/tmp/ft891-bench-kit", BENCH_STAGES.slice(0, 1), {
    hasUpstream: false,
    flashSums: {},
    dsp0205Patches: ["dsp-idle"],
    dspSha256s: { stock: "a".repeat(64), "dsp-idle": "b".repeat(64) },
  });
  assert.ok(mdDsp.includes("Optional DSP 02-05 (CS4270-only) stages"));
  assert.ok(mdDsp.includes("Menu 18-02 == 02-05"));
  assert.ok(mdDsp.includes('ft891flash --check-versions "$PORT"'));
  assert.ok(mdDsp.includes(`--dsp --installed-version 02-05 --expect-sha256 "dsp:${"b".repeat(64)}"`));
  assert.ok(mdDsp.includes(`--dsp --installed-version 02-05 --expect-sha256 "dsp:${"a".repeat(64)}"`));
  assert.ok(mdDsp.includes("stages/dsp-0205-dsp-idle/AH065_V0205.dat"));
  assert.ok(mdDsp.includes("stock/AH065_V0205.dat"));
});

test("cleanManagedOutputs and ensureSafeOutputPath reject descendant symlinks and nested VCS", () => {
  withTempDir(tmp => {
    const root = join(realpathSync(tmp), "kit");
    const stale = join(root, "stages", "stage-2d-recommended-14mod", "AH065_M_V0110.bin");
    mkdirSync(join(root, "stages", "stage-2d-recommended-14mod"), { recursive: true });
    writeFileSync(stale, Buffer.from("stale"));
    const stalePatch = join(root, "patches", "ft891_voltmeter.patch.json");
    mkdirSync(join(root, "patches"), { recursive: true });
    writeFileSync(stalePatch, "{}", "utf8");
    const keepMe = join(root, "notes.txt");
    writeFileSync(keepMe, "keep", "utf8");

    cleanManagedOutputs(root);
    assert.equal(existsSync(stale), false);
    assert.equal(existsSync(stalePatch), false);
    assert.equal(existsSync(keepMe), true);

    symlinkSync(ROOT, join(root, "stock"));
    assert.throws(() => cleanManagedOutputs(root));
    assert.throws(() => ensureSafeOutputPath(root, join(root, "stock", "AH065_M_V0110.bin")));
    unlinkSync(join(root, "stock"));

    mkdirSync(join(root, "stock"));
    symlinkSync(join(ROOT, "README.md"), join(root, "stock", "AH065_M_V0110.bin"));
    assert.throws(() => ensureSafeOutputPath(root, join(root, "stock", "AH065_M_V0110.bin")));
    unlinkSync(join(root, "stock", "AH065_M_V0110.bin"));

    writeFileSync(join(root, "stock", "keep.bin"), Buffer.from("ok"));
    const nestedGit = join(root, "stages", "my-repo", ".git");
    mkdirSync(nestedGit, { recursive: true });
    assert.throws(() => cleanManagedOutputs(root));
    assert.equal(existsSync(join(root, "stock", "keep.bin")), true);
    assert.equal(existsSync(nestedGit), true);
  });
});
