import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { test } from "node:test";
import {
  classifyAcceptanceScope,
  classifyContractScope,
  parseNulPaths,
} from "../tools/ci-acceptance-scope.ts";

const script = join(import.meta.dirname, "../tools/ci-acceptance-scope.ts");

test("ci acceptance scope fails closed on empty, unsafe, or non-exempt paths", () => {
  assert.deepEqual(classifyAcceptanceScope([]), [true, "<empty changed-file list>"]);
  for (const bad of ["../outside.md", "/abs.md", "docs\\win.md", ""]) {
    const [run] = classifyAcceptanceScope([bad]);
    assert.equal(run, true, `expected fail-closed for ${JSON.stringify(bad)}`);
  }

  assert.deepEqual(
    classifyAcceptanceScope([
      "docs/BENCH.md",
      "CHANGELOG.development.md",
      "changelog/2026-12-13/example.toml",
      "README.md",
      "AGENTS.md",
    ]),
    [false, null],
  );

  for (const trigger of [
    "patches/menu-favorites/patch.toml",
    "tools/acceptance.py",
    "tools/ci-acceptance-scope.ts",
    "data/891flash.toml",
    ".github/workflows/check.yml",
    "tests/test_acceptance_harness.py",
  ]) {
    const [run, why] = classifyAcceptanceScope(["docs/BENCH.md", trigger]);
    assert.equal(run, true, `expected trigger for ${trigger}`);
    assert.equal(why, trigger);
  }

  assert.deepEqual(parseNulPaths("docs/a.md\0README.md\0"), ["docs/a.md", "README.md"]);
});

test("ci contract scope targets changed patches, providers, and harness", () => {
  // Harness/observer edits promote all 4 shards to --assert-contracts.
  for (const harness of [
    "tools/acceptance_contracts.py",
    "tools/sim_contracts.py",
    "tools/acceptance.py",
    "tools/acceptance.ts",
    "tools/acceptance-contracts.ts",
    "tools/radiosim.ts",
    "tools/sim-contracts.ts",
  ]) {
    const [full, filters, reason] = classifyContractScope([harness]);
    assert.equal(full, true, `expected full_contracts for ${harness}`);
    assert.deepEqual(filters, []);
    assert.equal(reason, `harness:${harness}`);
  }

  // Single consumer patch PR targets that patch on Shard 2/4.
  {
    const [full, filters] = classifyContractScope(["patches/shift-multi/menubus.s"]);
    assert.equal(full, false);
    assert.deepEqual(filters, ["shift-multi"]);
  }

  // Shared provider PR expands to representative contract consumers.
  {
    const [full, filters] = classifyContractScope(["patches/menu-bus/entry.s"]);
    assert.equal(full, false);
    assert.deepEqual(filters, ["menu-bus", "menu-favorites", "shift-multi", "softkey-pages"]);
  }

  // Provider whose own acceptance suite does not install contract buses
  // only schedules its contract-exercising consumers (never 0-verified).
  {
    const [full, filters] = classifyContractScope(["patches/tx-bus/entry.s"]);
    assert.equal(full, false);
    assert.deepEqual(filters, ["quick-tune", "voice-memory-repeat"]);
  }

  // Standalone non-contract-bus patch stays on baseline-only (never 0-verified).
  {
    const [full, filters] = classifyContractScope(["patches/build-version/entry.s"]);
    assert.equal(full, false);
    assert.deepEqual(filters, []);
  }

  // Non-RadioTestCase custom-driver suites must be excluded so --assert-contracts never hits 0 verified.
  for (const nonObserver of [
    "patches/panel-relay/entry.s",
    "patches/cat-dvs-upload/entry.s",
  ]) {
    const [full, filters] = classifyContractScope([nonObserver]);
    assert.equal(full, false, `expected non-full for ${nonObserver}`);
    assert.deepEqual(filters, [], `expected exclusion for ${nonObserver}`);
  }

  // Standalone patches whose acceptance tests include RecommendedLayeredStack
  // coexistence suites exercise contract buses and must be included.
  for (const layeredSlug of [
    "ctcss-lpf-sync",
    "idle-sleep",
    "scope-band-switch",
    "true-ipo",
  ]) {
    const [full, filters] = classifyContractScope([`patches/${layeredSlug}/entry.s`]);
    assert.equal(full, false, `expected non-full for ${layeredSlug}`);
    assert.deepEqual(filters, [layeredSlug], `expected layered filter for ${layeredSlug}`);
  }

  // Baseline providers are excluded from contract_filters (Shard 3/4 runs them),
  // while still expanding to representative consumers.
  {
    const [full, filters] = classifyContractScope(["patches/key-bus/entry.s"]);
    assert.equal(full, false);
    assert.deepEqual(filters, ["function-pages", "menu-favorites", "shift-multi"]);
  }

  // Broad PR touching > MAX_PR_CONTRACT_FILTERS patches promotes to full_contracts.
  {
    const [full, filters] = classifyContractScope([
      "patches/band-key/entry.s",
      "patches/clar-xit/entry.s",
      "patches/eco-dim/entry.s",
      "patches/menu-favorites/entry.s",
      "patches/mode-select/entry.s",
      "patches/shift-multi/entry.s",
      "patches/softkey-pages/plain.s",
    ]);
    assert.equal(full, true);
    assert.deepEqual(filters, []);
  }

  // Docs-only or non-patch tool changes leave PR contracts on baseline-only.
  assert.deepEqual(classifyContractScope(["docs/menu-bus.md"]), [false, [], null]);
  assert.deepEqual(classifyContractScope(["tools/gen-catalog.ts"]), [false, [], null]);
});

test("CLI reads NUL-delimited stdin and emits GitHub Actions outputs", () => {
  const res = spawnSync(process.execPath, [script], {
    input: "patches/shift-multi/menubus.s\0docs/menu-bus.md\0",
    encoding: "utf8",
  });
  assert.ifError(res.error);
  assert.equal(res.status, 0, res.stderr);
  assert.equal(
    res.stdout,
    "run_acceptance=true\nfull_contracts=false\ncontract_filters=shift-multi\n",
  );
  assert.match(res.stderr, /acceptance-scope: 2 changed file\(s\)/);
});
