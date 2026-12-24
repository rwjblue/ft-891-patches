import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { appendFileSync, existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { parseArgs } from "node:util";

export const TRACKING_MARKER = "<!-- nightly-contracts-failure:v1 -->";
export const ISSUE_TITLE = "Nightly dual-MCU contract assertions failed";
export const EXPECTED_SHARDS = ["1/4", "2/4", "3/4", "4/4"] as const;

const FINGERPRINT_RE = /<!--\s*nightly-contracts-fingerprint:([0-9a-f]{16,64})\s*-->/;
const CONSECUTIVE_RE = /<!--\s*nightly-contracts-consecutive-failures:(\d+)\s*-->/;
const FIRST_SEEN_RE = /<!--\s*nightly-contracts-first-seen:([^>\s]+)\s*-->/;

const CONTRACT_FAILURE_RE = /ContractFailure:\s*([A-Za-z0-9_.-]+):\s*(.+)/;
const FIELD_RE = /\b(scenario|patch|entry)=([^\s—]+)/g;
const SUMMARY_RE = /Acceptance summary \((\d+) tests,\s*contracts_verified=(\d+)(?:,\s*([^)]+))?\)/g;
const UNITTEST_ERR_RE = /^(?:ERROR|FAIL):\s+(\S+)\s+\(([^)]+)\)/;
const CHUNK_FAIL_RE = /^=== \[FAIL\]\s+(.+?)\s+===$/;

export const MAX_TABLE_FAILURES = 25;
export const MAX_EXCERPT_LINES = 40;
export const MAX_EXCERPT_CHARS = 3500;

export type FailureKind = "contract" | "test" | "infra";

export interface FailureEntry {
  shard: string;
  kind: FailureKind;
  rule: string;
  scenario: string;
  patch: string;
  entry: string;
  summary: string;
}

export interface ShardReport {
  shard: string;
  exitCode: number;
  testsRun: number;
  contractsVerified: number;
  patchesSha: string;
  studySha: string;
  flashSha: string;
  failures: readonly FailureEntry[];
  excerpt: string;
  passed: boolean;
}

export interface IssueRecord {
  number: number;
  title?: string;
  body?: string | null;
  state?: string;
  state_reason?: string;
  pull_request?: unknown;
}

export interface IssueClient {
  listOpenIssues(): IssueRecord[];
  createIssue(params: { title: string; body: string }): IssueRecord;
  updateIssue(
    number: number,
    params: { body?: string; state?: string; stateReason?: string },
  ): IssueRecord;
  createComment(number: number, params: { body: string }): Record<string, unknown>;
}

export interface ReconcileResult {
  action: "noop_green" | "close_recovered" | "create" | "update_changed" | "update_unchanged";
  issue_number: number | null;
  fingerprint: string | null;
  previous_fingerprint?: string | null;
  consecutive_failures?: number;
  dry_run?: boolean;
}

export function fingerprintKey(fe: FailureEntry): [string, string, string, string, string] {
  return [fe.kind, fe.rule, fe.scenario, fe.patch, fe.entry];
}

function normalizeScenario(raw: string): string {
  // Strip dynamic worker chunk prefix (_ft891_acceptance_<n>_) for stable fingerprints.
  return raw.trim().replace(/^_ft891_acceptance_\d+_/, "");
}

function splitLines(text: string): string[] {
  if (!text) return [];
  const lines = text.split(/\r\n|\r|\n/);
  if (lines.at(-1) === "") lines.pop();
  return lines;
}

export function parseShardLog(params: {
  shard: string;
  exitCode: number;
  logText: string;
  patchesSha?: string;
  studySha?: string;
  flashSha?: string;
}): ShardReport {
  const {
    shard,
    exitCode,
    logText,
    patchesSha = "",
    studySha = "",
    flashSha = "",
  } = params;

  let testsRun = 0;
  let contractsVerified = 0;
  let lastSummary: RegExpExecArray | null = null;
  for (const m of logText.matchAll(SUMMARY_RE)) {
    lastSummary = m;
  }
  if (lastSummary !== null) {
    testsRun = Number.parseInt(lastSummary[1], 10);
    contractsVerified = Number.parseInt(lastSummary[2], 10);
  }

  const lines = splitLines(logText);
  const failures: FailureEntry[] = [];
  const seenKeys = new Set<string>();
  const contractScenarios = new Set<string>();

  for (const line of lines) {
    const cm = CONTRACT_FAILURE_RE.exec(line);
    if (cm === null) continue;
    const rule = cm[1].trim();
    const rest = cm[2].trim();
    const fields: Record<string, string> = {};
    for (const fm of rest.matchAll(FIELD_RE)) {
      fields[fm[1]] = fm[2];
    }
    const scenario = normalizeScenario(fields.scenario ?? "unknown");
    const patch = fields.patch ?? "";
    const entry = fields.entry ?? "";
    const dash = rest.indexOf("—");
    const summary = (dash !== -1 ? rest.slice(dash + 1).trim() : rest).slice(0, 240);
    const fe: FailureEntry = {
      shard,
      kind: "contract",
      rule,
      scenario,
      patch,
      entry,
      summary,
    };
    const key = JSON.stringify(fingerprintKey(fe));
    if (!seenKeys.has(key)) {
      seenKeys.add(key);
      failures.push(fe);
    }
    contractScenarios.add(scenario);
  }

  // Also capture non-contract unittest ERROR/FAIL lines not already covered by ContractFailure.
  for (const line of lines) {
    const trimmed = line.trim();
    const um = UNITTEST_ERR_RE.exec(trimmed);
    if (um === null) continue;
    const testMethod = um[1].trim();
    const testQual = normalizeScenario(um[2].trim());
    if (contractScenarios.has(testQual)) continue;
    const fe: FailureEntry = {
      shard,
      kind: "test",
      rule: "unittest.error",
      scenario: testQual,
      patch: "",
      entry: testMethod,
      summary: trimmed.slice(0, 240),
    };
    const key = JSON.stringify(fingerprintKey(fe));
    if (!seenKeys.has(key)) {
      seenKeys.add(key);
      failures.push(fe);
    }
  }

  // If the shard exited non-zero without a parsed test failure, record an infra/crash entry.
  if (exitCode !== 0 && failures.length === 0) {
    const chunkFails: string[] = [];
    for (const line of lines) {
      const m = CHUNK_FAIL_RE.exec(line.trim());
      if (m !== null) chunkFails.push(m[1].trim());
    }
    const summary =
      chunkFails.length > 0
        ? `Failed chunks: ${chunkFails.slice(0, 3).join(", ")}`
        : `Shard ${shard} exited with code ${exitCode} (no parsed test failure)`;
    failures.push({
      shard,
      kind: "infra",
      rule: "shard.exit_nonzero",
      scenario: `shard:${shard}`,
      patch: "",
      entry: "",
      summary: summary.slice(0, 240),
    });
  }

  let excerpt = "";
  if (exitCode !== 0 || failures.length > 0) {
    const nonEmpty = lines.filter(ln => ln.trim().length > 0);
    const tail = nonEmpty.slice(-MAX_EXCERPT_LINES);
    excerpt = tail.join("\n");
    if (excerpt.length > MAX_EXCERPT_CHARS) {
      excerpt = "...(truncated)\n" + excerpt.slice(-MAX_EXCERPT_CHARS);
    }
    excerpt = excerpt.trim();
  }

  return {
    shard,
    exitCode,
    testsRun,
    contractsVerified,
    patchesSha,
    studySha,
    flashSha,
    failures,
    excerpt,
    passed: exitCode === 0 && failures.length === 0,
  };
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function findMetaFiles(dir: string): string[] {
  const results: string[] = [];
  if (!existsSync(dir) || !statSync(dir).isDirectory()) return results;
  function walk(current: string) {
    const entries = readdirSync(current, { withFileTypes: true }).sort((a, b) =>
      cmpAscii(a.name, b.name),
    );
    for (const entry of entries) {
      const full = join(current, entry.name);
      if (entry.isDirectory()) {
        walk(full);
      } else if (entry.isFile() && entry.name === "meta.json") {
        results.push(full);
      }
    }
  }
  walk(dir);
  return results.sort(cmpAscii);
}

export function loadShardReports(
  artifactsDir: string,
  options: { expectedShards?: readonly string[]; overallShardResult?: string } = {},
): ShardReport[] {
  const expectedShards = options.expectedShards ?? EXPECTED_SHARDS;
  const overallShardResult = options.overallShardResult ?? "";
  const byShard = new Map<string, ShardReport>();

  for (const metaPath of findMetaFiles(artifactsDir)) {
    const meta = JSON.parse(readFileSync(metaPath, "utf8")) as Record<string, unknown>;
    const shard = String(meta.shard ?? "").trim();
    if (!shard) continue;
    const logPath = join(dirname(metaPath), "output.log");
    const logText = existsSync(logPath) && statSync(logPath).isFile()
      ? readFileSync(logPath, "utf8")
      : "";
    byShard.set(
      shard,
      parseShardLog({
        shard,
        exitCode: Number(meta.exit_code ?? 1),
        logText,
        patchesSha: String(meta.patches_sha ?? ""),
        studySha: String(meta.study_sha ?? ""),
        flashSha: String(meta.flash_sha ?? ""),
      }),
    );
  }

  const reports: ShardReport[] = [];
  for (const shard of expectedShards) {
    const existing = byShard.get(shard);
    if (existing) {
      reports.push(existing);
    } else {
      const reason =
        `Shard ${shard} produced no report artifact` +
        (overallShardResult ? ` (job result: ${overallShardResult})` : "");
      reports.push({
        shard,
        exitCode: 1,
        testsRun: 0,
        contractsVerified: 0,
        patchesSha: "",
        studySha: "",
        flashSha: "",
        failures: [
          {
            shard,
            kind: "infra",
            rule: "shard.missing_artifact",
            scenario: `shard:${shard}`,
            patch: "",
            entry: "",
            summary: reason,
          },
        ],
        excerpt: reason,
        passed: false,
      });
    }
  }

  if (overallShardResult && overallShardResult !== "success" && reports.every(rep => rep.passed)) {
    const reason =
      `contracts-shard job finished with result=${overallShardResult} ` +
      "despite all uploaded shard logs reporting exit 0";
    reports.push({
      shard: "job",
      exitCode: 1,
      testsRun: 0,
      contractsVerified: 0,
      patchesSha: "",
      studySha: "",
      flashSha: "",
      failures: [
        {
          shard: "job",
          kind: "infra",
          rule: "shard.job_failed",
          scenario: "job:contracts-shard",
          patch: "",
          entry: "",
          summary: reason,
        },
      ],
      excerpt: reason,
      passed: false,
    });
  }

  return reports;
}

function cmpTuple(a: readonly string[], b: readonly string[]): number {
  const len = Math.min(a.length, b.length);
  for (let i = 0; i < len; i++) {
    if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1;
  }
  return a.length - b.length;
}

export function computeFailureFingerprint(reports: readonly ShardReport[]): string {
  const items: string[][] = [];
  for (const rep of reports) {
    if (rep.passed) continue;
    if (rep.failures.length > 0) {
      for (const fe of rep.failures) {
        items.push([rep.shard, ...fingerprintKey(fe)]);
      }
    } else {
      items.push([rep.shard, "infra", "shard.exit_nonzero", "", "", ""]);
    }
  }
  items.sort(cmpTuple);
  // Match Python json.dumps(items, separators=(",", ":")) with ASCII-escaped non-ASCII.
  const payload = JSON.stringify(items);
  return createHash("sha256").update(payload, "utf8").digest("hex").slice(0, 32);
}

export function parseExistingTrackingMetadata(body: string): [string | null, number, string | null] {
  const fpM = FINGERPRINT_RE.exec(body);
  const cntM = CONSECUTIVE_RE.exec(body);
  const firstM = FIRST_SEEN_RE.exec(body);
  return [
    fpM ? fpM[1] : null,
    cntM ? Number.parseInt(cntM[1], 10) : 1,
    firstM ? firstM[1] : null,
  ];
}

function shortSha(sha: string): string {
  return sha ? sha.slice(0, 12) : "unknown";
}

export function renderIssueBody(params: {
  reports: readonly ShardReport[];
  fingerprint: string;
  consecutiveFailures: number;
  firstSeen: string;
  lastSeen: string;
  runUrl: string;
  patchesSha: string;
  studySha: string;
  flashSha: string;
}): string {
  const {
    reports,
    fingerprint,
    consecutiveFailures,
    firstSeen,
    lastSeen,
    runUrl,
    patchesSha,
    studySha,
    flashSha,
  } = params;
  const allFailures = reports.flatMap(rep => rep.failures);
  const failedShards = reports.filter(rep => !rep.passed).map(rep => rep.shard);
  const totalTests = reports.reduce((acc, rep) => acc + rep.testsRun, 0);
  const totalVerified = reports.reduce((acc, rep) => acc + rep.contractsVerified, 0);

  const lines = [
    TRACKING_MARKER,
    `<!-- nightly-contracts-fingerprint:${fingerprint} -->`,
    `<!-- nightly-contracts-consecutive-failures:${consecutiveFailures} -->`,
    `<!-- nightly-contracts-first-seen:${firstSeen} -->`,
    "",
    "The scheduled full-suite dual-MCU `--assert-contracts` sweep failed.",
    "",
    `- **Consecutive failing runs:** ${consecutiveFailures} (first seen \`${firstSeen}\`, last seen \`${lastSeen}\`)`,
    `- **Latest run:** ${runUrl}`,
    `- **Revisions:** \`ft-891-patches\` \`${shortSha(patchesSha)}\` · ` +
      `\`ft-891-firmware-study\` \`${shortSha(studySha)}\` · ` +
      `\`891flash\` \`${shortSha(flashSha)}\``,
    `- **Failed shards:** ${failedShards.map(s => `\`${s}\``).join(", ") || "none"} ` +
      `(${totalTests} tests ran, ${totalVerified} contracts verified across reported shards)`,
    `- **Failure fingerprint:** \`${fingerprint}\``,
    "",
    "### Shard status",
    "",
    "| Shard | Status | Tests | Contracts verified | Failures |",
    "| --- | --- | ---: | ---: | ---: |",
  ];
  for (const rep of reports) {
    const status = rep.passed ? "PASS" : `FAIL (exit ${rep.exitCode})`;
    lines.push(
      `| \`${rep.shard}\` | ${status} | ${rep.testsRun} | ${rep.contractsVerified} | ${rep.failures.length} |`,
    );
  }

  lines.push("", "### Failure summary", "");
  if (allFailures.length > 0) {
    lines.push(
      "| Shard | Rule | Patch / Entry | Scenario | Detail |",
      "| --- | --- | --- | --- | --- |",
    );
    for (const fe of allFailures.slice(0, MAX_TABLE_FAILURES)) {
      const target =
        fe.patch && fe.entry
          ? `\`${fe.patch}\` / \`${fe.entry}\``
          : fe.patch
            ? `\`${fe.patch}\``
            : fe.entry
              ? `\`${fe.entry}\``
              : "—";
      const detail = fe.summary.replaceAll("|", "\\|").replaceAll("\n", " ");
      const scenario = fe.scenario.replaceAll("|", "\\|");
      lines.push(`| \`${fe.shard}\` | \`${fe.rule}\` | ${target} | \`${scenario}\` | ${detail} |`);
    }
    if (allFailures.length > MAX_TABLE_FAILURES) {
      const extra = allFailures.length - MAX_TABLE_FAILURES;
      lines.push(`\n*…and ${extra} additional failure(s); see the workflow run artifacts.*`);
    }
  } else {
    lines.push("_No individual failure lines were parsed; inspect the workflow run logs._");
  }

  const firstExcerptRep = reports.find(rep => !rep.passed && rep.excerpt.length > 0);
  if (firstExcerptRep !== undefined) {
    lines.push(
      "",
      `<details><summary>Log tail from shard ${firstExcerptRep.shard}</summary>`,
      "",
      "```text",
      firstExcerptRep.excerpt,
      "```",
      "",
      "</details>",
    );
  }

  lines.push(
    "",
    "_This issue is updated in place by `.github/workflows/nightly-contracts.yml` " +
      "and closed automatically once all shards pass._",
  );
  return lines.join("\n") + "\n";
}

export function renderFingerprintChangeComment(params: {
  reports: readonly ShardReport[];
  prevFingerprint: string | null;
  newFingerprint: string;
  consecutiveFailures: number;
  lastSeen: string;
  runUrl: string;
  patchesSha: string;
  studySha: string;
}): string {
  const failedShards = params.reports.filter(rep => !rep.passed).map(rep => rep.shard);
  const failureCount = params.reports.reduce((acc, rep) => acc + rep.failures.length, 0);
  return (
    `Nightly contract failure set changed on run #${params.consecutiveFailures} (\`${params.lastSeen}\`): ` +
    `\`${params.prevFingerprint ?? "unknown"}\` → \`${params.newFingerprint}\` ` +
    `(${failureCount} failure(s) across shards ${failedShards.map(s => `\`${s}\``).join(", ")}).\n\n` +
    `- **Run:** ${params.runUrl}\n` +
    `- **Revisions:** \`ft-891-patches\` \`${shortSha(params.patchesSha)}\`, ` +
    `\`ft-891-firmware-study\` \`${shortSha(params.studySha)}\`\n\n` +
    "The issue body above has been updated in place with the current failure table.\n"
  );
}

export function renderRecoveryComment(params: {
  reports: readonly ShardReport[];
  lastSeen: string;
  runUrl: string;
  patchesSha: string;
  studySha: string;
  flashSha: string;
}): string {
  const totalTests = params.reports.reduce((acc, rep) => acc + rep.testsRun, 0);
  const totalVerified = params.reports.reduce((acc, rep) => acc + rep.contractsVerified, 0);
  return (
    `Nightly full-suite dual-MCU \`--assert-contracts\` sweep recovered on \`${params.lastSeen}\` ` +
    `(all ${params.reports.length} shards passed: ${totalTests} tests, ${totalVerified} contracts verified).\n\n` +
    `- **Run:** ${params.runUrl}\n` +
    `- **Revisions:** \`ft-891-patches\` \`${shortSha(params.patchesSha)}\`, ` +
    `\`ft-891-firmware-study\` \`${shortSha(params.studySha)}\`, ` +
    `\`891flash\` \`${shortSha(params.flashSha)}\`\n\n` +
    "Closing this tracking issue automatically.\n"
  );
}

export type GhRunner = (args: string[], stdinText?: string) => string;

function defaultGhRunner(args: string[], stdinText?: string): string {
  return execFileSync("gh", args, {
    input: stdinText,
    encoding: "utf8",
  });
}

export class GitHubIssueClient implements IssueClient {
  readonly repo: string;
  readonly #run: GhRunner;

  constructor(repo: string, runner: GhRunner = defaultGhRunner) {
    this.repo = repo;
    this.#run = runner;
  }

  #ghApi(endpoint: string, method = "GET", payload?: Record<string, unknown>): unknown {
    const args = ["api", "-X", method, endpoint, "-H", "Accept: application/vnd.github+json"];
    let stdinText: string | undefined;
    if (payload !== undefined) {
      args.push("--input", "-");
      stdinText = JSON.stringify(payload);
    }
    const stdout = this.#run(args, stdinText);
    return stdout.trim() ? JSON.parse(stdout) : null;
  }

  listOpenIssues(): IssueRecord[] {
    const issues: IssueRecord[] = [];
    let page = 1;
    while (true) {
      const batch = this.#ghApi(`repos/${this.repo}/issues?state=open&per_page=100&page=${page}`);
      if (!Array.isArray(batch) || batch.length === 0) break;
      for (const item of batch as IssueRecord[]) {
        if (!Object.hasOwn(item, "pull_request")) {
          issues.push(item);
        }
      }
      if (batch.length < 100) break;
      page++;
    }
    return issues;
  }

  createIssue(params: { title: string; body: string }): IssueRecord {
    return this.#ghApi(`repos/${this.repo}/issues`, "POST", {
      title: params.title,
      body: params.body,
    }) as IssueRecord;
  }

  updateIssue(
    number: number,
    params: { body?: string; state?: string; stateReason?: string },
  ): IssueRecord {
    const payload: Record<string, unknown> = {};
    if (params.body !== undefined) payload.body = params.body;
    if (params.state !== undefined) payload.state = params.state;
    if (params.stateReason !== undefined) payload.state_reason = params.stateReason;
    return this.#ghApi(`repos/${this.repo}/issues/${number}`, "PATCH", payload) as IssueRecord;
  }

  createComment(number: number, params: { body: string }): Record<string, unknown> {
    return this.#ghApi(`repos/${this.repo}/issues/${number}/comments`, "POST", {
      body: params.body,
    }) as Record<string, unknown>;
  }
}

export function findOpenTrackingIssue(issues: readonly IssueRecord[]): IssueRecord | null {
  const matches = issues.filter(issue => String(issue.body ?? "").includes(TRACKING_MARKER));
  if (matches.length === 0) return null;
  matches.sort((a, b) => Number(a.number) - Number(b.number));
  return matches[0];
}

export function reconcileNightlyIssue(params: {
  client: IssueClient;
  reports: readonly ShardReport[];
  runUrl: string;
  runDate: string;
  patchesSha: string;
  studySha: string;
  flashSha: string;
  dryRun?: boolean;
}): ReconcileResult {
  const { client, reports, runUrl, runDate, dryRun = false } = params;
  const overallOk = reports.length > 0 && reports.every(rep => rep.passed);
  const existing = findOpenTrackingIssue(client.listOpenIssues());

  // Prefer SHAs captured inside shard reports when CLI flags were omitted.
  const patchesSha = params.patchesSha || (reports.find(r => r.patchesSha)?.patchesSha ?? "");
  const studySha = params.studySha || (reports.find(r => r.studySha)?.studySha ?? "");
  const flashSha = params.flashSha || (reports.find(r => r.flashSha)?.flashSha ?? "");

  if (overallOk) {
    if (existing === null) {
      return { action: "noop_green", issue_number: null, fingerprint: null };
    }
    const number = Number(existing.number);
    const comment = renderRecoveryComment({
      reports,
      lastSeen: runDate,
      runUrl,
      patchesSha,
      studySha,
      flashSha,
    });
    if (!dryRun) {
      client.createComment(number, { body: comment });
      client.updateIssue(number, { state: "closed", stateReason: "completed" });
    }
    return {
      action: "close_recovered",
      issue_number: number,
      fingerprint: null,
      dry_run: dryRun,
    };
  }

  const fingerprint = computeFailureFingerprint(reports);
  if (existing === null) {
    const body = renderIssueBody({
      reports,
      fingerprint,
      consecutiveFailures: 1,
      firstSeen: runDate,
      lastSeen: runDate,
      runUrl,
      patchesSha,
      studySha,
      flashSha,
    });
    let createdNumber: number | null = null;
    if (!dryRun) {
      const created = client.createIssue({ title: ISSUE_TITLE, body });
      createdNumber = Number(created.number);
    }
    return {
      action: "create",
      issue_number: createdNumber,
      fingerprint,
      consecutive_failures: 1,
      dry_run: dryRun,
    };
  }

  const number = Number(existing.number);
  const [prevFp, prevCount, prevFirst] = parseExistingTrackingMetadata(String(existing.body ?? ""));
  const consecutive = prevCount + 1;
  const firstSeen = prevFirst ?? runDate;
  const body = renderIssueBody({
    reports,
    fingerprint,
    consecutiveFailures: consecutive,
    firstSeen,
    lastSeen: runDate,
    runUrl,
    patchesSha,
    studySha,
    flashSha,
  });
  const changed = prevFp !== fingerprint;
  if (!dryRun) {
    client.updateIssue(number, { body });
    if (changed) {
      const comment = renderFingerprintChangeComment({
        reports,
        prevFingerprint: prevFp,
        newFingerprint: fingerprint,
        consecutiveFailures: consecutive,
        lastSeen: runDate,
        runUrl,
        patchesSha,
        studySha,
      });
      client.createComment(number, { body: comment });
    }
  }
  return {
    action: changed ? "update_changed" : "update_unchanged",
    issue_number: number,
    fingerprint,
    previous_fingerprint: prevFp,
    consecutive_failures: consecutive,
    dry_run: dryRun,
  };
}

function defaultRunDate(): string {
  return new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
}

export function main(argv: string[] = process.argv.slice(2)): number {
  const { values } = parseArgs({
    args: argv,
    options: {
      repo: { type: "string" },
      "artifacts-dir": { type: "string" },
      "run-url": { type: "string" },
      "run-date": { type: "string", default: defaultRunDate() },
      "patches-sha": { type: "string", default: "" },
      "study-sha": { type: "string", default: "" },
      "flash-sha": { type: "string", default: "" },
      "shard-result": { type: "string", default: "" },
      "dry-run": { type: "boolean", default: false },
      help: { type: "boolean", short: "h", default: false },
    },
    strict: true,
    allowPositionals: false,
  });

  if (values.help) {
    console.log(
      "Usage: node tools/nightly-contracts-issue.ts --repo <owner/name> --artifacts-dir <dir> --run-url <url> [--run-date <iso>] [--patches-sha <sha>] [--study-sha <sha>] [--flash-sha <sha>] [--shard-result <result>] [--dry-run]",
    );
    return 0;
  }

  if (!values.repo || !values["artifacts-dir"] || !values["run-url"]) {
    throw new Error("--repo, --artifacts-dir, and --run-url are required.");
  }

  const reports = loadShardReports(values["artifacts-dir"], {
    overallShardResult: values["shard-result"],
  });
  const client = new GitHubIssueClient(values.repo);
  const result = reconcileNightlyIssue({
    client,
    reports,
    runUrl: values["run-url"],
    runDate: values["run-date"],
    patchesSha: values["patches-sha"],
    studySha: values["study-sha"],
    flashSha: values["flash-sha"],
    dryRun: values["dry-run"],
  });
  console.log(JSON.stringify(result, null, 2));

  const summaryPath = process.env.GITHUB_STEP_SUMMARY;
  if (summaryPath) {
    const totalTests = reports.reduce((acc, r) => acc + r.testsRun, 0);
    const totalVerified = reports.reduce((acc, r) => acc + r.contractsVerified, 0);
    const failed = reports.filter(r => !r.passed).map(r => r.shard);
    const lines = [
      "## Nightly Dual-MCU Contract Assertions",
      "",
      `- **Outcome:** ${failed.length === 0 ? "PASS" : "FAIL"}`,
      `- **Shards:** ${reports.length - failed.length}/${reports.length} passed (${totalTests} tests, ${totalVerified} contracts verified)`,
      `- **Issue action:** \`${result.action}\`${result.issue_number !== null ? ` (#${result.issue_number})` : ""}`,
      "",
    ];
    appendFileSync(summaryPath, lines.join("\n"), "utf8");
  }

  return 0;
}

if (import.meta.main) {
  try {
    process.exitCode = main();
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
