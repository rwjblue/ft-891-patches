/** Manifest-to-firmware contracts for MODS and the v1 preset registry. */

import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, test } from "node:test";
import {
  MODS_DESCRIPTORS,
  MODS_DESCRIPTORS_EXT,
  ROOT,
  actionDescriptor,
  discoverPatchSpecPaths,
  readSpec,
  validateActions,
  type Ptr,
} from "../tools/patchbuild.ts";
import { verifyPatchStructure } from "../tools/verify-patches.ts";

const PATCHES = join(ROOT, "patches");

describe("MODS action contracts", () => {
  test("frozen v1 IDs and storage codes", () => {
    // Never recycle a code, including after retiring an action.
    const actions = discoverPatchSpecPaths(PATCHES).flatMap(p => readSpec(p).actions);
    validateActions(actions);
    const codes = new Map<string, number>();
    for (const a of actions) {
      codes.set(`${a.type.toUpperCase()}:${a.id}`, a.code);
    }
    assert.equal(codes.get("PAGE:MODS"), 0xa0);
    assert.equal(codes.get("TOOL:QTUNE"), 0xa1);
    assert.equal(codes.get("TOOL:SWEEP"), 0xa2);
    assert.equal(codes.get("TOOL:PROFL"), 0xa3);
    assert.equal(codes.get("TOOL:PLOT"), 0xa4);
    assert.equal(codes.get("TOOL:PWR"), 0xa5);
    // 0xA6 (TOOL:ECO) retired in eco-dim 0.3.0; never recycle.
    assert.equal(codes.has("TOOL:ECO"), false);
    assert.equal([...codes.values()].includes(0xa6), false);
    assert.equal(codes.get("TOOL:CWDEC"), 0xa7);
    assert.equal(codes.get("TOOL:MODE"), 0xa8);
    assert.equal(codes.get("TOOL:WSPR"), 0xa9);
    assert.equal(codes.get("TOOL:SMAT"), 0xaa);
    assert.equal(codes.get("TOOL:EQ"), 0xab);
    assert.equal(codes.get("TOOL:PARK"), 0xac);
  });

  test("duplicate ID or code across providers", () => {
    const action = readSpec(join(PATCHES, "profiles", "patch.toml")).actions[0];
    for (const other of [
      { ...action, code: 0xfe },
      { ...action, id: "OTHER" },
    ]) {
      assert.throws(() => validateActions([action, other]), /duplicate MODS/);
    }
  });

  test("policy and label come from owner not slot or callback", () => {
    const spec = readSpec(join(PATCHES, "quick-tune", "patch.toml"));
    const action = spec.actions[0];
    const target = spec.targets.main;
    const lastEdit = target.edits[target.edits.length - 1];
    assert.deepEqual(lastEdit, actionDescriptor(action, target.ptrs));
    assert.deepEqual(
      lastEdit.data,
      Uint8Array.from([0xa1, 0x01, 0x05, 0x51, 0x54, 0x55, 0x4e, 0x45]), // \xa1\x01\x05QTUNE
    );

    const moved = { ...action, label: "NEW", assignable: false, callback: "_moved" };
    const ptr = (address: number): Ptr => ({
      address,
      symbol: "_moved",
      over: "erased",
      expect: null,
    });

    const row = actionDescriptor(moved, [ptr(0x49014)]);
    assert.equal(row.address, MODS_DESCRIPTORS + 5 * 8);
    assert.deepEqual(
      row.data,
      Uint8Array.from([0xa1, 0x00, 0x03, 0x4e, 0x45, 0x57, 0x20, 0x20]), // \xa1\x00\x03NEW  
    );
    assert.deepEqual(row.expect, new Uint8Array(8).fill(0xff));

    const extRow = actionDescriptor(moved, [ptr(0x49e80)]);
    assert.equal(extRow.address, MODS_DESCRIPTORS_EXT);

    const extLast = actionDescriptor(moved, [ptr(0x49e94)]);
    assert.equal(extLast.address, MODS_DESCRIPTORS_EXT + 5 * 8);

    assert.throws(() => actionDescriptor(moved, target.ptrs), /matching MODS/);
  });

  test("legacy grid only, but new entries require explicit policy", () => {
    const original = readFileSync(join(PATCHES, "profiles", "patch.toml"), "utf8");
    const tmp = mkdtempSync(join(tmpdir(), "mods-actions-"));
    try {
      const root = join(tmp, "profiles");
      mkdirSync(root);
      writeFileSync(join(root, "entry.s"), "");
      const path = join(root, "patch.toml");

      for (const invalid of ["", "assignable = 1", 'assignable = "true"']) {
        writeFileSync(path, original.replace("assignable = true", invalid));
        assert.throws(() => readSpec(path), /explicit boolean/);
      }

      for (const invalid of ['id = "bad"', 'id = "012"', 'id = "A123456789012345678"']) {
        writeFileSync(path, original.replace('id = "PROFL"', invalid));
        assert.throws(() => readSpec(path), /invalid v1 ID/);
      }

      writeFileSync(
        path,
        original.split("[[actions]]")[0] + original.slice(original.indexOf("[testing]")),
      );
      const legacy = readSpec(path);
      assert.equal(legacy.actions.length, 0);
      assert.equal(legacy.targets.main.edits.length, 0);
      assert.throws(
        () => verifyPatchStructure(tmp, join(root, "README.md")),
        /explicit action policy/,
      );
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  });
});
