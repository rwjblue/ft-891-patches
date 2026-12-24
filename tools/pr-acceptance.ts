import { execFileSync } from "node:child_process";
import { appendFileSync, readSync } from "node:fs";

export const REPO = "rwjblue/ft-891-patches";

export interface PullInfo {
  state?: string;
  head: { sha: string };
}

export interface ApiDeps {
  api: (path: string, ...args: string[]) => Record<string, unknown>;
  runWorkflow: (args: string[]) => void;
  readLine: () => string;
  writeStdout: (text: string) => void;
  env: NodeJS.ProcessEnv;
}

export function defaultApi(path: string, ...args: string[]): Record<string, unknown> {
  const out = execFileSync(
    "gh",
    ["api", "--hostname", "github.com", `repos/${REPO}/${path}`, ...args],
    { encoding: "utf8" },
  );
  return JSON.parse(out) as Record<string, unknown>;
}

function defaultRunWorkflow(args: string[]): void {
  execFileSync("gh", args, { stdio: "inherit" });
}

function defaultReadLine(): string {
  const buf = Buffer.alloc(1);
  const chunks: number[] = [];
  while (true) {
    let n: number;
    try {
      n = readSync(0, buf, 0, 1, null);
    } catch {
      break;
    }
    if (n === 0) break;
    chunks.push(buf[0]);
    if (buf[0] === 0x0a) break;
  }
  return Buffer.from(chunks).toString("utf8");
}

function defaultDeps(overrides?: Partial<ApiDeps>): ApiDeps {
  return {
    api: overrides?.api ?? defaultApi,
    runWorkflow: overrides?.runWorkflow ?? defaultRunWorkflow,
    readLine: overrides?.readLine ?? defaultReadLine,
    writeStdout: overrides?.writeStdout ?? (text => { process.stdout.write(text); }),
    env: overrides?.env ?? process.env,
  };
}

export function openHead(pr: string, deps?: Partial<ApiDeps>): string {
  if (!/^[1-9][0-9]*$/.test(pr)) {
    throw new Error("Expected a positive PR number.");
  }
  const { api } = defaultDeps(deps);
  const pull = api(`pulls/${pr}`) as unknown as PullInfo;
  if (pull.state !== "open") {
    throw new Error(`PR #${pr} is not open.`);
  }
  const sha = pull.head?.sha;
  if (typeof sha !== "string" || !/^[0-9a-f]{40}$/.test(sha)) {
    throw new Error("Expected a full head commit SHA.");
  }
  return sha;
}

export function dispatch(pr: string, deps?: Partial<ApiDeps>): void {
  const d = defaultDeps(deps);
  const sha = openHead(pr, d);
  d.writeStdout(`PR #${pr}: https://github.com/${REPO}/pull/${pr}/commits/${sha}\n`);
  d.writeStdout("Run this revision with private firmware? [y/N] ");
  const answer = d.readLine().trim().toLowerCase();
  if (answer !== "y" && answer !== "yes") {
    throw new Error("Not dispatched.");
  }
  d.runWorkflow([
    "workflow",
    "run",
    "test-pr.yml",
    "--repo",
    `github.com/${REPO}`,
    "--ref",
    "main",
    "-f",
    `pr=${pr}`,
    "-f",
    `sha=${sha}`,
  ]);
}

export function comment(pr: string, sha: string, status: string, env: NodeJS.ProcessEnv = process.env): string {
  const runId = env.GITHUB_RUN_ID;
  const actor = env.GITHUB_ACTOR;
  if (!runId) throw new Error("Missing GITHUB_RUN_ID");
  if (!actor) throw new Error("Missing GITHUB_ACTOR");
  const run = `https://github.com/${REPO}/actions/runs/${runId}`;
  return (
    `**Dual-MCU Acceptance — ${status}**\n\n` +
    `PR #${pr} at \`${sha}\` · Requested by @${actor} · ` +
    `[Workflow run](${run})`
  );
}

export function start(pr: string, sha: string, deps?: Partial<ApiDeps>): void {
  const d = defaultDeps(deps);
  if (openHead(pr, d) !== sha) {
    throw new Error(`PR #${pr} changed. Review its new head and run mise run test-pr again.`);
  }
  const response = d.api(`issues/${pr}/comments`, "-f", `body=${comment(pr, sha, "Running", d.env)}`);
  const outputPath = d.env.GITHUB_OUTPUT;
  if (!outputPath) throw new Error("Missing GITHUB_OUTPUT");
  appendFileSync(outputPath, `comment_id=${String(response.id)}\n`, "utf8");
}

const STATUS_MAP: Readonly<Record<string, string>> = {
  success: "Passed",
  cancelled: "Cancelled",
  skipped: "Skipped",
};

export function finish(pr: string, sha: string, deps?: Partial<ApiDeps>): void {
  const d = defaultDeps(deps);
  const result = d.env.RESULT ?? "";
  const status = Object.hasOwn(STATUS_MAP, result) ? STATUS_MAP[result] : "Failed";
  let body = comment(pr, sha, status, d.env);
  const pull = d.api(`pulls/${pr}`) as unknown as PullInfo;
  if (pull.head?.sha !== sha) {
    body += "\n\nThe PR head changed. This result does not cover the new revision.";
  }
  const commentId = d.env.COMMENT_ID;
  if (!commentId) throw new Error("Missing COMMENT_ID");
  d.api(`issues/comments/${commentId}`, "-X", "PATCH", "-f", `body=${body}`);
}

export function main(argv: string[] = process.argv.slice(2), deps?: Partial<ApiDeps>): number {
  const d = defaultDeps(deps);
  if (argv.length === 2 && argv[0] === "dispatch") {
    dispatch(argv[1], d);
    return 0;
  }
  if (argv.length === 1 && (argv[0] === "start" || argv[0] === "finish")) {
    const pr = d.env.PR;
    const sha = d.env.SHA;
    if (!pr || !sha) throw new Error("Missing PR or SHA environment variable.");
    if (argv[0] === "start") start(pr, sha, d);
    else finish(pr, sha, d);
    return 0;
  }
  throw new Error("Expected dispatch <pr>, start, or finish.");
}

if (import.meta.main) {
  try {
    process.exitCode = main();
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
