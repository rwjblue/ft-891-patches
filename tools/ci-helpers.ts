/**
 * Small offline CI helper CLI for GitHub Actions workflows (zero Python).
 *
 * Subcommands:
 *   toml-get <path> <key.path>
 *   verify-stock-sha256 <profile.toml> <zip-path>
 *   write-shard-meta <out-path> --shard S --exit-code N --patches-sha H --study-sha H --flash-sha H
 */

import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { parseArgs } from "node:util";
import { parseToml } from "./toml.ts";

export function tomlGet(tomlPath: string, dottedKey: string): string {
  const doc = parseToml(readFileSync(tomlPath, "utf8"));
  let cur: unknown = doc;
  for (const part of dottedKey.split(".")) {
    if (typeof cur !== "object" || cur === null || Array.isArray(cur) || !Object.hasOwn(cur, part)) {
      throw new Error(`${tomlPath}: missing key ${JSON.stringify(dottedKey)}`);
    }
    cur = (cur as Record<string, unknown>)[part];
  }
  if (typeof cur !== "string" && typeof cur !== "number" && typeof cur !== "boolean") {
    throw new Error(`${tomlPath}: key ${JSON.stringify(dottedKey)} is not a scalar`);
  }
  return String(cur);
}

export function verifyStockSha256(profilePath: string, zipPath: string): string {
  const want = tomlGet(profilePath, "archive.sha256");
  const got = createHash("sha256").update(readFileSync(zipPath)).digest("hex");
  if (got !== want) {
    throw new Error(`stock archive SHA-256 mismatch: got ${got}, expected ${want}`);
  }
  return got;
}

export interface ShardMeta {
  readonly shard: string;
  readonly exit_code: number;
  readonly patches_sha: string;
  readonly study_sha: string;
  readonly flash_sha: string;
}

export function writeShardMeta(outPath: string, meta: ShardMeta): void {
  const target = resolve(outPath);
  mkdirSync(dirname(target), { recursive: true });
  writeFileSync(target, JSON.stringify(meta, null, 2) + "\n", "utf8");
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  const [cmd, ...rest] = argv;
  if (!cmd || cmd === "-h" || cmd === "--help") {
    process.stdout.write(
      [
        "usage: node tools/ci-helpers.ts <command> [args...]",
        "commands:",
        "  toml-get <path> <key.path>",
        "  verify-stock-sha256 <profile.toml> <zip-path>",
        "  write-shard-meta <out-path> --shard S --exit-code N --patches-sha H --study-sha H --flash-sha H",
      ].join("\n") + "\n",
    );
    return cmd ? 0 : 2;
  }

  if (cmd === "toml-get") {
    if (rest.length !== 2) {
      throw new Error("toml-get requires <path> <key.path>");
    }
    process.stdout.write(tomlGet(rest[0], rest[1]) + "\n");
    return 0;
  }

  if (cmd === "verify-stock-sha256") {
    if (rest.length !== 2) {
      throw new Error("verify-stock-sha256 requires <profile.toml> <zip-path>");
    }
    const got = verifyStockSha256(rest[0], rest[1]);
    process.stdout.write(`Verified stock archive SHA-256 (${got.slice(0, 12)}...)\n`);
    return 0;
  }

  if (cmd === "write-shard-meta") {
    const parsed = parseArgs({
      args: rest,
      allowPositionals: true,
      options: {
        shard: { type: "string" },
        "exit-code": { type: "string" },
        "patches-sha": { type: "string" },
        "study-sha": { type: "string" },
        "flash-sha": { type: "string" },
      },
    });
    if (parsed.positionals.length !== 1) {
      throw new Error("write-shard-meta requires exactly one <out-path> positional argument");
    }
    const shard = parsed.values.shard;
    const exitCodeRaw = parsed.values["exit-code"];
    const patchesSha = parsed.values["patches-sha"];
    const studySha = parsed.values["study-sha"];
    const flashSha = parsed.values["flash-sha"];
    if (!shard || exitCodeRaw === undefined || !patchesSha || !studySha || !flashSha) {
      throw new Error(
        "write-shard-meta requires --shard, --exit-code, --patches-sha, --study-sha, and --flash-sha",
      );
    }
    if (!/^-?\d+$/.test(exitCodeRaw)) {
      throw new Error(`write-shard-meta: invalid --exit-code ${JSON.stringify(exitCodeRaw)}`);
    }
    writeShardMeta(parsed.positionals[0], {
      shard,
      exit_code: Number.parseInt(exitCodeRaw, 10),
      patches_sha: patchesSha,
      study_sha: studySha,
      flash_sha: flashSha,
    });
    return 0;
  }

  throw new Error(`unknown ci-helpers command: ${cmd}`);
}

if (import.meta.main) {
  try {
    process.exitCode = main();
  } catch (err) {
    process.stderr.write(`ci-helpers: ${err instanceof Error ? err.message : String(err)}\n`);
    process.exitCode = 1;
  }
}
