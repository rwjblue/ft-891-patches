/** Offline unit tests for tools/ci-helpers.ts. */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { main, tomlGet, verifyStockSha256, writeShardMeta } from "../tools/ci-helpers.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-ci-helpers-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("tomlGet reads nested keys and fails closed on missing or non-scalar keys", () => {
  withTempDir(dir => {
    const file = join(dir, "sample.toml");
    writeFileSync(file, 'revision = "abcdef"\n[archive]\nsha256 = "1234"\n', "utf8");
    assert.equal(tomlGet(file, "revision"), "abcdef");
    assert.equal(tomlGet(file, "archive.sha256"), "1234");
    assert.throws(() => tomlGet(file, "archive.missing"), /missing key/);
    assert.throws(() => tomlGet(file, "archive"), /not a scalar/);
  });
});

test("verifyStockSha256 verifies matching archive and rejects mismatch", () => {
  withTempDir(dir => {
    const payload = Buffer.from("synthetic-stock-zip", "utf8");
    const sha = createHash("sha256").update(payload).digest("hex");
    const zip = join(dir, "stock.zip");
    const profile = join(dir, "stock.toml");
    writeFileSync(zip, payload);
    writeFileSync(profile, `[archive]\nsha256 = "${sha}"\n`, "utf8");
    assert.equal(verifyStockSha256(profile, zip), sha);

    writeFileSync(zip, Buffer.from("corrupted", "utf8"));
    assert.throws(() => verifyStockSha256(profile, zip), /SHA-256 mismatch/);
  });
});

test("writeShardMeta and CLI subcommand write expected JSON", () => {
  withTempDir(dir => {
    const out = join(dir, "sub", "meta.json");
    writeShardMeta(out, {
      shard: "1/4",
      exit_code: 0,
      patches_sha: "a".repeat(40),
      study_sha: "b".repeat(40),
      flash_sha: "c".repeat(40),
    });
    assert.deepEqual(JSON.parse(readFileSync(out, "utf8")), {
      shard: "1/4",
      exit_code: 0,
      patches_sha: "a".repeat(40),
      study_sha: "b".repeat(40),
      flash_sha: "c".repeat(40),
    });

    const out2 = join(dir, "meta2.json");
    assert.equal(
      main([
        "write-shard-meta",
        out2,
        "--shard",
        "3/4",
        "--exit-code",
        "1",
        "--patches-sha",
        "111",
        "--study-sha",
        "222",
        "--flash-sha",
        "333",
      ]),
      0,
    );
    assert.deepEqual(JSON.parse(readFileSync(out2, "utf8")), {
      shard: "3/4",
      exit_code: 1,
      patches_sha: "111",
      study_sha: "222",
      flash_sha: "333",
    });
  });
});
