import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, type TestContext } from "node:test";
import { dispatch, finish, start, type ApiDeps } from "../tools/pr-acceptance.ts";

const SHA = "a".repeat(40);
const OPEN = { state: "open", head: { sha: SHA } };

function makeTempDir(t: TestContext): string {
  const dir = mkdtempSync(join(tmpdir(), "ft891-pr-acceptance-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function makeDeps(overrides?: Partial<ApiDeps>) {
  const apiCalls: [string, ...string[]][] = [];
  const workflowCalls: string[][] = [];
  let apiImpl: (path: string, ...args: string[]) => Record<string, unknown> = () => OPEN;
  const deps: ApiDeps = {
    api: (path, ...args) => {
      apiCalls.push([path, ...args]);
      return apiImpl(path, ...args);
    },
    runWorkflow: args => {
      workflowCalls.push(args);
    },
    readLine: () => "",
    writeStdout: () => {},
    env: { GITHUB_RUN_ID: "42", GITHUB_ACTOR: "maintainer" },
    ...overrides,
  };
  return {
    deps,
    apiCalls,
    workflowCalls,
    setApiImpl(fn: typeof apiImpl) {
      apiImpl = fn;
    },
  };
}

test("dispatch pins one head on main", () => {
  const { deps, apiCalls, workflowCalls } = makeDeps({ readLine: () => "y\n" });
  dispatch("172", deps);
  assert.deepEqual(apiCalls, [["pulls/172"]]);
  assert.deepEqual(workflowCalls, [
    [
      "workflow",
      "run",
      "test-pr.yml",
      "--repo",
      "github.com/rwjblue/ft-891-patches",
      "--ref",
      "main",
      "-f",
      "pr=172",
      "-f",
      `sha=${SHA}`,
    ],
  ]);
});

test("no implicit authorization when user declines or sends empty line", () => {
  for (const answer of ["", "\n", "n\n"]) {
    const { deps, workflowCalls } = makeDeps({ readLine: () => answer });
    assert.throws(() => dispatch("172", deps), /Not dispatched/);
    assert.equal(workflowCalls.length, 0);
  }
});

test("invalid PR numbers never reach GitHub", () => {
  const { deps, apiCalls } = makeDeps();
  for (const number of ["", "0", "-1", "1/commits", "1\n"]) {
    assert.throws(() => start(number, SHA, deps));
  }
  assert.equal(apiCalls.length, 0);
});

test("stale or closed PR stops before commenting", () => {
  for (const pull of [OPEN, { ...OPEN, state: "closed" }]) {
    const { deps, apiCalls, setApiImpl } = makeDeps();
    setApiImpl(() => pull);
    assert.throws(() => start("172", pull === OPEN ? "b".repeat(40) : SHA, deps));
    assert.deepEqual(apiCalls, [["pulls/172"]]);
  }
});

test("report updates only this run's comment and flags new head", t => {
  const responses: Record<string, unknown>[] = [
    OPEN,
    { id: 123 },
    { head: { sha: "b".repeat(40) } },
    {},
  ];
  let idx = 0;
  const { deps, apiCalls, setApiImpl } = makeDeps();
  setApiImpl(() => responses[idx++]);

  const tmp = makeTempDir(t);
  const output = join(tmp, "output");
  deps.env = { ...deps.env, GITHUB_OUTPUT: output };
  start("172", SHA, deps);
  assert.equal(readFileSync(output, "utf8"), "comment_id=123\n");

  deps.env = { ...deps.env, COMMENT_ID: "123", RESULT: "success" };
  finish("172", SHA, deps);

  const post = apiCalls[1];
  const update = apiCalls[3];
  assert.equal(post[0], "issues/172/comments");
  assert.ok(post.at(-1)!.includes("Running"));
  assert.deepEqual(update.slice(0, -1), ["issues/comments/123", "-X", "PATCH", "-f"]);
  for (const text of ["Passed", "head changed", SHA, "@maintainer", "/actions/runs/42"]) {
    assert.ok(update.at(-1)!.includes(text), `expected update body to include ${text}`);
  }
});

test("non-success results never report Passed", () => {
  for (const result of ["failure", "cancelled", "skipped", ""]) {
    const { deps, apiCalls } = makeDeps();
    deps.env = { ...deps.env, COMMENT_ID: "123", RESULT: result };
    finish("172", SHA, deps);
    const body = apiCalls.at(-1)!.at(-1)!;
    assert.ok(!body.includes("Passed"));
    assert.ok(!body.includes("head changed"));
  }
});
