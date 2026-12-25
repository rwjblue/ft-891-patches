import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { test, type TestContext } from "node:test";
import {
  computeFailureFingerprint,
  EXPECTED_SHARDS,
  ISSUE_TITLE,
  loadShardReports,
  parseExistingTrackingMetadata,
  parseShardLog,
  reconcileNightlyIssue,
  TRACKING_MARKER,
  type IssueClient,
  type IssueRecord,
  type ShardReport,
} from "../tools/nightly-contracts-issue.ts";

const REPO_ROOT = resolve(import.meta.dirname, "..");

class FakeIssueClient implements IssueClient {
  issues: IssueRecord[];
  comments: [number, string][] = [];
  updates: [number, Record<string, unknown>][] = [];
  #nextNumber: number;

  constructor(initialIssues: IssueRecord[] = []) {
    this.issues = [...initialIssues];
    const maxNum = this.issues.reduce((acc, i) => Math.max(acc, Number(i.number)), 100);
    this.#nextNumber = maxNum + 1;
  }

  listOpenIssues(): IssueRecord[] {
    return this.issues.filter(i => (i.state ?? "open") === "open");
  }

  createIssue(params: { title: string; body: string }): IssueRecord {
    const issue: IssueRecord = {
      number: this.#nextNumber++,
      title: params.title,
      body: params.body,
      state: "open",
    };
    this.issues.push(issue);
    return issue;
  }

  updateIssue(
    number: number,
    params: { body?: string; state?: string; stateReason?: string },
  ): IssueRecord {
    const patch: Record<string, unknown> = {};
    for (const issue of this.issues) {
      if (Number(issue.number) === number) {
        if (params.body !== undefined) {
          issue.body = params.body;
          patch.body = params.body;
        }
        if (params.state !== undefined) {
          issue.state = params.state;
          patch.state = params.state;
        }
        if (params.stateReason !== undefined) {
          issue.state_reason = params.stateReason;
          patch.state_reason = params.stateReason;
        }
        this.updates.push([number, patch]);
        return issue;
      }
    }
    throw new Error(`issue #${number} not found`);
  }

  createComment(number: number, params: { body: string }): Record<string, unknown> {
    this.comments.push([number, params.body]);
    return { id: this.comments.length, body: params.body };
  }
}

function passingReports(): ShardReport[] {
  return EXPECTED_SHARDS.map(s =>
    parseShardLog({
      shard: s,
      exitCode: 0,
      logText:
        "Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
      patchesSha: "a".repeat(40),
      studySha: "b".repeat(40),
      flashSha: "c".repeat(40),
    }),
  );
}

function failingReports(options: {
  rule?: string;
  scenario?: string;
  patch?: string;
  entry?: string;
  extraFailure?: boolean;
} = {}): ShardReport[] {
  const {
    rule = "keybus.abi_regs",
    scenario = "_ft891_acceptance_25_swr-sweep_test_acceptance.FrontPanelScan.test_active_b",
    patch = "function-pages",
    entry = "modal_key[4]",
    extraFailure = false,
  } = options;
  const reports = passingReports();
  let failLog =
    "=== [FAIL] patches/swr-sweep/test_acceptance.py::FrontPanelScan [1/5] (2 tests, 120.0s) ===\n" +
    `tools.sim_contracts.ContractFailure: ${rule}: scenario=${scenario} board=main pass=1234 ` +
    `patch=${patch} entry=${entry} at=0x0493ec — clobbered ER4\n`;
  if (extraFailure) {
    failLog +=
      "tools.sim_contracts.ContractFailure: fram.unauthorized: " +
      "scenario=_ft891_acceptance_9_profiles_test_acceptance.Profiles.test_save " +
      "board=fram pass=999 patch=profiles at=0x003946 — unauthorized FRAM write at 0x0164\n";
  }
  failLog +=
    "Acceptance summary (100 tests, contracts_verified=79, errors=1) across 40 chunks (4 workers) in 910.0s — FAILED\n";
  reports[1] = parseShardLog({
    shard: "2/4",
    exitCode: 1,
    logText: failLog,
    patchesSha: "1".repeat(40),
    studySha: "2".repeat(40),
    flashSha: "3".repeat(40),
  });
  return reports;
}

function makeTempDir(t: TestContext): string {
  const dir = mkdtempSync(join(tmpdir(), "ft891-nightly-contracts-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test("fingerprint ignores chunk numbers and pass counts", () => {
  const r1 = failingReports({
    scenario: "_ft891_acceptance_7_swr-sweep_test_acceptance.FrontPanelScan.test_active_b",
  });
  const r2 = failingReports({
    scenario: "_ft891_acceptance_99_swr-sweep_test_acceptance.FrontPanelScan.test_active_b",
  });
  const r3 = failingReports({ extraFailure: true });
  assert.equal(computeFailureFingerprint(r1), computeFailureFingerprint(r2));
  assert.notEqual(computeFailureFingerprint(r1), computeFailureFingerprint(r3));
});

test("idempotent lifecycle: create, update in place, fingerprint change, and recover", () => {
  const client = new FakeIssueClient();

  // 1) Green with no open issue -> no-op
  const res0 = reconcileNightlyIssue({
    client,
    reports: passingReports(),
    runUrl: "https://example.invalid/runs/0",
    runDate: "2026-12-19T07:17:00Z",
    patchesSha: "a".repeat(40),
    studySha: "b".repeat(40),
    flashSha: "c".repeat(40),
  });
  assert.equal(res0.action, "noop_green");
  assert.equal(client.issues.length, 0);
  assert.equal(client.comments.length, 0);

  // 2) First failure -> creates exactly one tracking issue
  const res1 = reconcileNightlyIssue({
    client,
    reports: failingReports(),
    runUrl: "https://example.invalid/runs/1",
    runDate: "2026-12-20T07:17:00Z",
    patchesSha: "1".repeat(40),
    studySha: "2".repeat(40),
    flashSha: "3".repeat(40),
  });
  assert.equal(res1.action, "create");
  assert.equal(res1.issue_number, 101);
  assert.equal(client.issues.length, 1);
  assert.equal(client.issues[0].title, ISSUE_TITLE);
  assert.ok((client.issues[0].body ?? "").includes(TRACKING_MARKER));
  assert.equal(client.comments.length, 0);
  const bodyDay1Len = (client.issues[0].body ?? "").length;

  // 3) Same failure on day 2 & day 3 -> updates in place, zero new issues, zero comments, bounded body
  for (const [day, runId] of [
    ["2026-12-21T07:17:00Z", 2],
    ["2026-12-22T07:17:00Z", 3],
  ] as const) {
    const res = reconcileNightlyIssue({
      client,
      reports: failingReports({
        scenario: "_ft891_acceptance_42_swr-sweep_test_acceptance.FrontPanelScan.test_active_b",
      }),
      runUrl: `https://example.invalid/runs/${runId}`,
      runDate: day,
      patchesSha: "4".repeat(40),
      studySha: "5".repeat(40),
      flashSha: "6".repeat(40),
    });
    assert.equal(res.action, "update_unchanged");
    assert.equal(res.issue_number, 101);
    assert.equal(client.issues.length, 1);
    assert.equal(client.comments.length, 0);
  }

  const [fp, count, firstSeen] = parseExistingTrackingMetadata(client.issues[0].body ?? "");
  assert.equal(fp, res1.fingerprint);
  assert.equal(count, 3);
  assert.equal(firstSeen, "2026-12-20T07:17:00Z");
  assert.ok(Math.abs((client.issues[0].body ?? "").length - bodyDay1Len) < 64);

  // 4) Failure set changes on day 4 -> updates body AND posts exactly one change comment
  const res4 = reconcileNightlyIssue({
    client,
    reports: failingReports({ extraFailure: true }),
    runUrl: "https://example.invalid/runs/4",
    runDate: "2026-12-23T07:17:00Z",
    patchesSha: "7".repeat(40),
    studySha: "8".repeat(40),
    flashSha: "9".repeat(40),
  });
  assert.equal(res4.action, "update_changed");
  assert.equal(res4.consecutive_failures, 4);
  assert.equal(client.issues.length, 1);
  assert.equal(client.comments.length, 1);
  assert.ok(client.comments[0][1].includes(res4.fingerprint!));

  // 5) Recovery on day 5 -> posts one recovery comment and closes issue as completed
  const res5 = reconcileNightlyIssue({
    client,
    reports: passingReports(),
    runUrl: "https://example.invalid/runs/5",
    runDate: "2026-12-24T07:17:00Z",
    patchesSha: "d".repeat(40),
    studySha: "e".repeat(40),
    flashSha: "f".repeat(40),
  });
  assert.equal(res5.action, "close_recovered");
  assert.equal(res5.issue_number, 101);
  assert.equal(client.issues[0].state, "closed");
  assert.equal(client.issues[0].state_reason, "completed");
  assert.equal(client.comments.length, 2);
  assert.ok(client.comments[1][1].toLowerCase().includes("recovered"));
});

test("dry-run makes zero mutations and missing shards fail closed", t => {
  const root = makeTempDir(t);
  const shard1 = join(root, "nightly-contracts-shard-1-of-4");
  mkdirSync(shard1);
  writeFileSync(
    join(shard1, "meta.json"),
    JSON.stringify({
      shard: "1/4",
      exit_code: 0,
      patches_sha: "a".repeat(40),
      study_sha: "b".repeat(40),
      flash_sha: "c".repeat(40),
    }),
    "utf8",
  );
  writeFileSync(
    join(shard1, "output.log"),
    "Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
    "utf8",
  );

  const reports = loadShardReports(root, { overallShardResult: "failure" });
  assert.equal(reports.length, 4);
  assert.equal(reports[0].passed, true);
  assert.ok(reports.slice(1).every(r => !r.passed));
  assert.equal(reports[1].failures[0].rule, "shard.missing_artifact");

  const client = new FakeIssueClient();
  const res = reconcileNightlyIssue({
    client,
    reports,
    runUrl: "https://example.invalid/runs/9",
    runDate: "2026-12-25T07:17:00Z",
    patchesSha: "a".repeat(40),
    studySha: "b".repeat(40),
    flashSha: "c".repeat(40),
    dryRun: true,
  });
  assert.equal(res.action, "create");
  assert.equal(res.dry_run, true);
  assert.equal(client.issues.length, 0);

  // Even if all 4 shard artifacts report exit 0, a failed job result must fail closed
  for (let i = 1; i < EXPECTED_SHARDS.length; i++) {
    const idx = i + 1;
    const shardName = EXPECTED_SHARDS[i];
    const d = join(root, `nightly-contracts-shard-${idx}-of-4`);
    mkdirSync(d);
    writeFileSync(join(d, "meta.json"), JSON.stringify({ shard: shardName, exit_code: 0 }), "utf8");
    writeFileSync(
      join(d, "output.log"),
      "Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
      "utf8",
    );
  }
  const failedJobReports = loadShardReports(root, { overallShardResult: "failure" });
  assert.ok(failedJobReports.some(r => !r.passed));
  assert.equal(failedJobReports.at(-1)!.failures[0].rule, "shard.job_failed");
});

test("parseShardLog aggregates multiple Acceptance summary lines in dual-mode shards", () => {
  const rep = parseShardLog({
    shard: "1/4",
    exitCode: 0,
    logText:
      "Acceptance summary (10 tests, contracts_verified=6) across 2 chunks (2 workers) in 12.0s — OK\n" +
      "Acceptance summary (90 tests, contracts_verified=74) across 38 chunks (4 workers) in 880.0s — OK\n",
  });
  assert.equal(rep.passed, true);
  assert.equal(rep.testsRun, 100);
  assert.equal(rep.contractsVerified, 80);
});

test("nightly workflow invariants hold", () => {
  const wfPath = join(REPO_ROOT, ".github/workflows/nightly-contracts.yml");
  const text = readFileSync(wfPath, "utf8");
  assert.ok(text.includes("schedule:"));
  assert.ok(text.includes("workflow_dispatch:"));
  assert.ok(text.includes("--assert-contracts"));
  assert.ok(text.includes("tools/nightly-contracts-issue.ts"));
  assert.ok(text.includes('rm -f "$RUNNER_TEMP/ft891-stock.zip"'));
  assert.ok(text.includes("FT891_APP_CLIENT_ID"));
  assert.ok(text.includes("FT891_APP_PRIVATE_KEY"));
  // Every third-party/GitHub action reference must be pinned to a full 40-hex commit SHA.
  for (const m of text.matchAll(/uses:\s*([^\s#]+)/g)) {
    const ref = m[1];
    assert.match(
      ref,
      /@[0-9a-f]{40}$/,
      `workflow action ${JSON.stringify(ref)} must be pinned to a 40-char commit SHA`,
    );
  }
});
