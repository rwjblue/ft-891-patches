"""Idempotent GitHub issue reporter for the nightly dual-MCU contract sweep.

Parses per-shard acceptance logs from `--assert-contracts` runs and reconciles
a single tracking issue in the target repository:
  - Opens one issue when a nightly run fails and no tracking issue is open.
  - Updates the existing open issue body in place (without growing unboundedly)
    when subsequent runs keep failing; only posts a comment if the failure
    fingerprint changed.
  - Posts one recovery comment and closes the open tracking issue when all
    shards pass again.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Sequence

TRACKING_MARKER = "<!-- nightly-contracts-failure:v1 -->"
ISSUE_TITLE = "Nightly dual-MCU contract assertions failed"
EXPECTED_SHARDS = ("1/4", "2/4", "3/4", "4/4")

_FINGERPRINT_RE = re.compile(
    r"<!--\s*nightly-contracts-fingerprint:([0-9a-f]{16,64})\s*-->"
)
_CONSECUTIVE_RE = re.compile(
    r"<!--\s*nightly-contracts-consecutive-failures:(\d+)\s*-->"
)
_FIRST_SEEN_RE = re.compile(r"<!--\s*nightly-contracts-first-seen:([^>\s]+)\s*-->")

_CONTRACT_FAILURE_RE = re.compile(r"ContractFailure:\s*([A-Za-z0-9_.-]+):\s*(.+)")
_FIELD_RE = re.compile(r"\b(scenario|patch|entry)=([^\s—]+)")
_SUMMARY_RE = re.compile(
    r"Acceptance summary \((\d+) tests,\s*contracts_verified=(\d+)(?:,\s*([^)]+))?\)"
)
_UNITTEST_ERR_RE = re.compile(r"^(?:ERROR|FAIL):\s+(\S+)\s+\(([^)]+)\)")
_CHUNK_FAIL_RE = re.compile(r"^=== \[FAIL\]\s+(.+?)\s+===$")

MAX_TABLE_FAILURES = 25
MAX_EXCERPT_LINES = 40
MAX_EXCERPT_CHARS = 3500


@dataclass(frozen=True)
class FailureEntry:
    shard: str
    kind: str  # "contract" | "test" | "infra"
    rule: str
    scenario: str
    patch: str
    entry: str
    summary: str

    def fingerprint_key(self) -> tuple[str, str, str, str, str]:
        return (self.kind, self.rule, self.scenario, self.patch, self.entry)


@dataclass(frozen=True)
class ShardReport:
    shard: str
    exit_code: int
    tests_run: int
    contracts_verified: int
    patches_sha: str
    study_sha: str
    flash_sha: str
    failures: tuple[FailureEntry, ...]
    excerpt: str

    @property
    def passed(self) -> bool:
        return self.exit_code == 0 and not self.failures


def _normalize_scenario(raw: str) -> str:
    """Strip dynamic worker chunk prefix (_ft891_acceptance_<n>_) for stable fingerprints."""
    return re.sub(r"^_ft891_acceptance_\d+_", "", raw.strip())


def parse_shard_log(
    *,
    shard: str,
    exit_code: int,
    log_text: str,
    patches_sha: str = "",
    study_sha: str = "",
    flash_sha: str = "",
) -> ShardReport:
    """Extract contract failures, non-contract test errors, and summary counts from a shard log."""
    tests_run = 0
    contracts_verified = 0
    summary_match = None
    for m in _SUMMARY_RE.finditer(log_text):
        summary_match = m
    if summary_match is not None:
        tests_run = int(summary_match.group(1))
        contracts_verified = int(summary_match.group(2))

    failures: list[FailureEntry] = []
    seen_keys: set[tuple[str, str, str, str, str]] = set()
    contract_scenarios: set[str] = set()

    for line in log_text.splitlines():
        cm = _CONTRACT_FAILURE_RE.search(line)
        if cm is None:
            continue
        rule = cm.group(1).strip()
        rest = cm.group(2).strip()
        fields = dict(_FIELD_RE.findall(rest))
        scenario = _normalize_scenario(fields.get("scenario", "unknown"))
        patch = fields.get("patch", "")
        entry = fields.get("entry", "")
        dash = rest.find("—")
        summary = rest[dash + 1 :].strip() if dash != -1 else rest
        fe = FailureEntry(
            shard=shard,
            kind="contract",
            rule=rule,
            scenario=scenario,
            patch=patch,
            entry=entry,
            summary=summary[:240],
        )
        key = fe.fingerprint_key()
        if key not in seen_keys:
            seen_keys.add(key)
            failures.append(fe)
        contract_scenarios.add(scenario)

    # Also capture non-contract unittest ERROR/FAIL lines not already covered by ContractFailure.
    for line in log_text.splitlines():
        um = _UNITTEST_ERR_RE.match(line.strip())
        if um is None:
            continue
        test_method = um.group(1).strip()
        test_qual = _normalize_scenario(um.group(2).strip())
        if test_qual in contract_scenarios:
            continue
        fe = FailureEntry(
            shard=shard,
            kind="test",
            rule="unittest.error",
            scenario=test_qual,
            patch="",
            entry=test_method,
            summary=line.strip()[:240],
        )
        key = fe.fingerprint_key()
        if key not in seen_keys:
            seen_keys.add(key)
            failures.append(fe)

    # If the shard exited non-zero without a parsed test failure, record an infra/crash entry.
    if exit_code != 0 and not failures:
        chunk_fails = [
            m.group(1).strip()
            for line in log_text.splitlines()
            if (m := _CHUNK_FAIL_RE.match(line.strip())) is not None
        ]
        summary = (
            f"Failed chunks: {', '.join(chunk_fails[:3])}"
            if chunk_fails
            else f"Shard {shard} exited with code {exit_code} (no parsed test failure)"
        )
        failures.append(
            FailureEntry(
                shard=shard,
                kind="infra",
                rule="shard.exit_nonzero",
                scenario=f"shard:{shard}",
                patch="",
                entry="",
                summary=summary[:240],
            )
        )

    excerpt_lines: list[str] = []
    if exit_code != 0 or failures:
        non_empty = [ln for ln in log_text.splitlines() if ln.strip()]
        tail = non_empty[-MAX_EXCERPT_LINES:]
        excerpt = "\n".join(tail)
        if len(excerpt) > MAX_EXCERPT_CHARS:
            excerpt = "...(truncated)\n" + excerpt[-MAX_EXCERPT_CHARS:]
        excerpt_lines.append(excerpt)

    return ShardReport(
        shard=shard,
        exit_code=exit_code,
        tests_run=tests_run,
        contracts_verified=contracts_verified,
        patches_sha=patches_sha,
        study_sha=study_sha,
        flash_sha=flash_sha,
        failures=tuple(failures),
        excerpt="\n".join(excerpt_lines).strip(),
    )


def load_shard_reports(
    artifacts_dir: Path,
    *,
    expected_shards: Sequence[str] = EXPECTED_SHARDS,
    overall_shard_result: str = "",
) -> list[ShardReport]:
    """Load uploaded per-shard metadata + logs, synthesizing infra failures for missing shards."""
    by_shard: dict[str, ShardReport] = {}
    if artifacts_dir.is_dir():
        for meta_path in sorted(artifacts_dir.rglob("meta.json")):
            meta = json.loads(meta_path.read_text("utf-8"))
            shard = str(meta.get("shard", "")).strip()
            if not shard:
                continue
            log_path = meta_path.with_name("output.log")
            log_text = (
                log_path.read_text("utf-8", errors="replace")
                if log_path.is_file()
                else ""
            )
            by_shard[shard] = parse_shard_log(
                shard=shard,
                exit_code=int(meta.get("exit_code", 1)),
                log_text=log_text,
                patches_sha=str(meta.get("patches_sha", "")),
                study_sha=str(meta.get("study_sha", "")),
                flash_sha=str(meta.get("flash_sha", "")),
            )

    reports: list[ShardReport] = []
    for shard in expected_shards:
        if shard in by_shard:
            reports.append(by_shard[shard])
        else:
            reason = f"Shard {shard} produced no report artifact" + (
                f" (job result: {overall_shard_result})" if overall_shard_result else ""
            )
            reports.append(
                ShardReport(
                    shard=shard,
                    exit_code=1,
                    tests_run=0,
                    contracts_verified=0,
                    patches_sha="",
                    study_sha="",
                    flash_sha="",
                    failures=(
                        FailureEntry(
                            shard=shard,
                            kind="infra",
                            rule="shard.missing_artifact",
                            scenario=f"shard:{shard}",
                            patch="",
                            entry="",
                            summary=reason,
                        ),
                    ),
                    excerpt=reason,
                )
            )
    if (
        overall_shard_result
        and overall_shard_result != "success"
        and all(rep.passed for rep in reports)
    ):
        reason = (
            f"contracts-shard job finished with result={overall_shard_result} "
            "despite all uploaded shard logs reporting exit 0"
        )
        reports.append(
            ShardReport(
                shard="job",
                exit_code=1,
                tests_run=0,
                contracts_verified=0,
                patches_sha="",
                study_sha="",
                flash_sha="",
                failures=(
                    FailureEntry(
                        shard="job",
                        kind="infra",
                        rule="shard.job_failed",
                        scenario="job:contracts-shard",
                        patch="",
                        entry="",
                        summary=reason,
                    ),
                ),
                excerpt=reason,
            )
        )
    return reports


def compute_failure_fingerprint(reports: Sequence[ShardReport]) -> str:
    """Compute a deterministic fingerprint over all failing shards and failure keys."""
    items: list[tuple[str, ...]] = []
    for rep in reports:
        if rep.passed:
            continue
        if rep.failures:
            for fe in rep.failures:
                items.append((rep.shard, *fe.fingerprint_key()))
        else:
            items.append((rep.shard, "infra", "shard.exit_nonzero", "", "", ""))
    items.sort()
    payload = json.dumps(items, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()[:32]


def parse_existing_tracking_metadata(body: str) -> tuple[str | None, int, str | None]:
    """Extract (fingerprint, consecutive_failures, first_seen) from an existing tracking issue body."""
    fp_m = _FINGERPRINT_RE.search(body)
    cnt_m = _CONSECUTIVE_RE.search(body)
    first_m = _FIRST_SEEN_RE.search(body)
    return (
        fp_m.group(1) if fp_m else None,
        int(cnt_m.group(1)) if cnt_m else 1,
        first_m.group(1) if first_m else None,
    )


def _short_sha(sha: str) -> str:
    return sha[:12] if sha else "unknown"


def render_issue_body(
    *,
    reports: Sequence[ShardReport],
    fingerprint: str,
    consecutive_failures: int,
    first_seen: str,
    last_seen: str,
    run_url: str,
    patches_sha: str,
    study_sha: str,
    flash_sha: str,
) -> str:
    """Render a bounded, in-place-updatable issue body (never grows across days)."""
    all_failures = [fe for rep in reports for fe in rep.failures]
    failed_shards = [rep.shard for rep in reports if not rep.passed]
    total_tests = sum(rep.tests_run for rep in reports)
    total_verified = sum(rep.contracts_verified for rep in reports)

    lines = [
        TRACKING_MARKER,
        f"<!-- nightly-contracts-fingerprint:{fingerprint} -->",
        f"<!-- nightly-contracts-consecutive-failures:{consecutive_failures} -->",
        f"<!-- nightly-contracts-first-seen:{first_seen} -->",
        "",
        "The scheduled full-suite dual-MCU `--assert-contracts` sweep failed.",
        "",
        f"- **Consecutive failing runs:** {consecutive_failures} (first seen `{first_seen}`, last seen `{last_seen}`)",
        f"- **Latest run:** {run_url}",
        f"- **Revisions:** `ft-891-patches` `{_short_sha(patches_sha)}` · "
        f"`ft-891-firmware-study` `{_short_sha(study_sha)}` · "
        f"`891flash` `{_short_sha(flash_sha)}`",
        f"- **Failed shards:** {', '.join(f'`{s}`' for s in failed_shards) or 'none'} "
        f"({total_tests} tests ran, {total_verified} contracts verified across reported shards)",
        f"- **Failure fingerprint:** `{fingerprint}`",
        "",
        "### Shard status",
        "",
        "| Shard | Status | Tests | Contracts verified | Failures |",
        "| --- | --- | ---: | ---: | ---: |",
    ]
    for rep in reports:
        status = "PASS" if rep.passed else f"FAIL (exit {rep.exit_code})"
        lines.append(
            f"| `{rep.shard}` | {status} | {rep.tests_run} | "
            f"{rep.contracts_verified} | {len(rep.failures)} |"
        )

    lines.extend(["", "### Failure summary", ""])
    if all_failures:
        lines.extend(
            [
                "| Shard | Rule | Patch / Entry | Scenario | Detail |",
                "| --- | --- | --- | --- | --- |",
            ]
        )
        for fe in all_failures[:MAX_TABLE_FAILURES]:
            target = (
                f"`{fe.patch}` / `{fe.entry}`"
                if fe.patch and fe.entry
                else (
                    f"`{fe.patch}`"
                    if fe.patch
                    else (f"`{fe.entry}`" if fe.entry else "—")
                )
            )
            detail = fe.summary.replace("|", "\\|").replace("\n", " ")
            scenario = fe.scenario.replace("|", "\\|")
            lines.append(
                f"| `{fe.shard}` | `{fe.rule}` | {target} | `{scenario}` | {detail} |"
            )
        if len(all_failures) > MAX_TABLE_FAILURES:
            extra = len(all_failures) - MAX_TABLE_FAILURES
            lines.append(
                f"\n*…and {extra} additional failure(s); see the workflow run artifacts.*"
            )
    else:
        lines.append(
            "_No individual failure lines were parsed; inspect the workflow run logs._"
        )

    first_excerpt_rep = next(
        (rep for rep in reports if not rep.passed and rep.excerpt), None
    )
    if first_excerpt_rep is not None:
        lines.extend(
            [
                "",
                f"<details><summary>Log tail from shard {first_excerpt_rep.shard}</summary>",
                "",
                "```text",
                first_excerpt_rep.excerpt,
                "```",
                "",
                "</details>",
            ]
        )

    lines.extend(
        [
            "",
            "_This issue is updated in place by `.github/workflows/nightly-contracts.yml` "
            "and closed automatically once all shards pass._",
        ]
    )
    return "\n".join(lines) + "\n"


def render_fingerprint_change_comment(
    *,
    reports: Sequence[ShardReport],
    prev_fingerprint: str | None,
    new_fingerprint: str,
    consecutive_failures: int,
    last_seen: str,
    run_url: str,
    patches_sha: str,
    study_sha: str,
) -> str:
    failed_shards = [rep.shard for rep in reports if not rep.passed]
    failure_count = sum(len(rep.failures) for rep in reports)
    return (
        f"Nightly contract failure set changed on run #{consecutive_failures} (`{last_seen}`): "
        f"`{prev_fingerprint or 'unknown'}` → `{new_fingerprint}` "
        f"({failure_count} failure(s) across shards {', '.join(f'`{s}`' for s in failed_shards)}).\n\n"
        f"- **Run:** {run_url}\n"
        f"- **Revisions:** `ft-891-patches` `{_short_sha(patches_sha)}`, "
        f"`ft-891-firmware-study` `{_short_sha(study_sha)}`\n\n"
        "The issue body above has been updated in place with the current failure table.\n"
    )


def render_recovery_comment(
    *,
    reports: Sequence[ShardReport],
    last_seen: str,
    run_url: str,
    patches_sha: str,
    study_sha: str,
    flash_sha: str,
) -> str:
    total_tests = sum(rep.tests_run for rep in reports)
    total_verified = sum(rep.contracts_verified for rep in reports)
    return (
        f"Nightly full-suite dual-MCU `--assert-contracts` sweep recovered on `{last_seen}` "
        f"(all {len(reports)} shards passed: {total_tests} tests, {total_verified} contracts verified).\n\n"
        f"- **Run:** {run_url}\n"
        f"- **Revisions:** `ft-891-patches` `{_short_sha(patches_sha)}`, "
        f"`ft-891-firmware-study` `{_short_sha(study_sha)}`, "
        f"`891flash` `{_short_sha(flash_sha)}`\n\n"
        "Closing this tracking issue automatically.\n"
    )


class GitHubIssueClient:
    """Thin `gh api` wrapper so reconcile logic stays unit-testable offline."""

    def __init__(
        self,
        repo: str,
        *,
        runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
    ) -> None:
        self.repo = repo
        self._run = runner

    def _gh_api(
        self,
        endpoint: str,
        *,
        method: str = "GET",
        payload: dict[str, Any] | None = None,
    ) -> Any:
        cmd = [
            "gh",
            "api",
            "-X",
            method,
            endpoint,
            "-H",
            "Accept: application/vnd.github+json",
        ]
        stdin_text: str | None = None
        if payload is not None:
            cmd.extend(["--input", "-"])
            stdin_text = json.dumps(payload)
        proc = self._run(
            cmd,
            input=stdin_text,
            text=True,
            capture_output=True,
            check=True,
        )
        return json.loads(proc.stdout) if proc.stdout.strip() else None

    def list_open_issues(self) -> list[dict[str, Any]]:
        issues: list[dict[str, Any]] = []
        page = 1
        while True:
            batch = self._gh_api(
                f"repos/{self.repo}/issues?state=open&per_page=100&page={page}"
            )
            if not isinstance(batch, list) or not batch:
                break
            for item in batch:
                if "pull_request" not in item:
                    issues.append(item)
            if len(batch) < 100:
                break
            page += 1
        return issues

    def create_issue(self, *, title: str, body: str) -> dict[str, Any]:
        return self._gh_api(
            f"repos/{self.repo}/issues",
            method="POST",
            payload={"title": title, "body": body},
        )

    def update_issue(
        self,
        number: int,
        *,
        body: str | None = None,
        state: str | None = None,
        state_reason: str | None = None,
    ) -> dict[str, Any]:
        payload: dict[str, Any] = {}
        if body is not None:
            payload["body"] = body
        if state is not None:
            payload["state"] = state
        if state_reason is not None:
            payload["state_reason"] = state_reason
        return self._gh_api(
            f"repos/{self.repo}/issues/{number}",
            method="PATCH",
            payload=payload,
        )

    def create_comment(self, number: int, *, body: str) -> dict[str, Any]:
        return self._gh_api(
            f"repos/{self.repo}/issues/{number}/comments",
            method="POST",
            payload={"body": body},
        )


def find_open_tracking_issue(issues: Sequence[dict[str, Any]]) -> dict[str, Any] | None:
    """Return the oldest open issue carrying TRACKING_MARKER, if any."""
    matches = [
        issue for issue in issues if TRACKING_MARKER in str(issue.get("body") or "")
    ]
    if not matches:
        return None
    matches.sort(key=lambda item: int(item["number"]))
    return matches[0]


def reconcile_nightly_issue(
    *,
    client: Any,
    reports: Sequence[ShardReport],
    run_url: str,
    run_date: str,
    patches_sha: str,
    study_sha: str,
    flash_sha: str,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Reconcile the single open nightly tracking issue idempotently."""
    overall_ok = bool(reports) and all(rep.passed for rep in reports)
    existing = find_open_tracking_issue(client.list_open_issues())

    # Prefer SHAs captured inside shard reports when CLI flags were omitted.
    patches_sha = patches_sha or next(
        (r.patches_sha for r in reports if r.patches_sha), ""
    )
    study_sha = study_sha or next((r.study_sha for r in reports if r.study_sha), "")
    flash_sha = flash_sha or next((r.flash_sha for r in reports if r.flash_sha), "")

    if overall_ok:
        if existing is None:
            return {"action": "noop_green", "issue_number": None, "fingerprint": None}
        number = int(existing["number"])
        comment = render_recovery_comment(
            reports=reports,
            last_seen=run_date,
            run_url=run_url,
            patches_sha=patches_sha,
            study_sha=study_sha,
            flash_sha=flash_sha,
        )
        if not dry_run:
            client.create_comment(number, body=comment)
            client.update_issue(number, state="closed", state_reason="completed")
        return {
            "action": "close_recovered",
            "issue_number": number,
            "fingerprint": None,
            "dry_run": dry_run,
        }

    fingerprint = compute_failure_fingerprint(reports)
    if existing is None:
        body = render_issue_body(
            reports=reports,
            fingerprint=fingerprint,
            consecutive_failures=1,
            first_seen=run_date,
            last_seen=run_date,
            run_url=run_url,
            patches_sha=patches_sha,
            study_sha=study_sha,
            flash_sha=flash_sha,
        )
        created_number: int | None = None
        if not dry_run:
            created = client.create_issue(title=ISSUE_TITLE, body=body)
            created_number = int(created["number"])
        return {
            "action": "create",
            "issue_number": created_number,
            "fingerprint": fingerprint,
            "consecutive_failures": 1,
            "dry_run": dry_run,
        }

    number = int(existing["number"])
    prev_fp, prev_count, prev_first = parse_existing_tracking_metadata(
        str(existing.get("body") or "")
    )
    consecutive = prev_count + 1
    first_seen = prev_first or run_date
    body = render_issue_body(
        reports=reports,
        fingerprint=fingerprint,
        consecutive_failures=consecutive,
        first_seen=first_seen,
        last_seen=run_date,
        run_url=run_url,
        patches_sha=patches_sha,
        study_sha=study_sha,
        flash_sha=flash_sha,
    )
    changed = prev_fp != fingerprint
    if not dry_run:
        client.update_issue(number, body=body)
        if changed:
            comment = render_fingerprint_change_comment(
                reports=reports,
                prev_fingerprint=prev_fp,
                new_fingerprint=fingerprint,
                consecutive_failures=consecutive,
                last_seen=run_date,
                run_url=run_url,
                patches_sha=patches_sha,
                study_sha=study_sha,
            )
            client.create_comment(number, body=comment)
    return {
        "action": "update_changed" if changed else "update_unchanged",
        "issue_number": number,
        "fingerprint": fingerprint,
        "previous_fingerprint": prev_fp,
        "consecutive_failures": consecutive,
        "dry_run": dry_run,
    }


def _parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Reconcile the nightly dual-MCU contract failure issue idempotently."
    )
    parser.add_argument("--repo", required=True, help="GitHub repository (owner/name).")
    parser.add_argument(
        "--artifacts-dir",
        type=Path,
        required=True,
        help="Directory containing downloaded per-shard artifact subdirectories.",
    )
    parser.add_argument("--run-url", required=True, help="GitHub Actions run URL.")
    parser.add_argument(
        "--run-date",
        default=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        help="UTC timestamp for this run.",
    )
    parser.add_argument("--patches-sha", default="", help="Tested ft-891-patches SHA.")
    parser.add_argument(
        "--study-sha", default="", help="Tested ft-891-firmware-study SHA."
    )
    parser.add_argument("--flash-sha", default="", help="Tested 891flash SHA.")
    parser.add_argument(
        "--shard-result",
        default="",
        help="GitHub Actions needs.contracts-shard.result value.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Plan the issue action without creating, updating, or closing issues.",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parse_args(argv)
    reports = load_shard_reports(
        args.artifacts_dir,
        overall_shard_result=args.shard_result,
    )
    client = GitHubIssueClient(args.repo)
    result = reconcile_nightly_issue(
        client=client,
        reports=reports,
        run_url=args.run_url,
        run_date=args.run_date,
        patches_sha=args.patches_sha,
        study_sha=args.study_sha,
        flash_sha=args.flash_sha,
        dry_run=args.dry_run,
    )
    print(json.dumps(result, indent=2))

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        total_tests = sum(r.tests_run for r in reports)
        total_verified = sum(r.contracts_verified for r in reports)
        failed = [r.shard for r in reports if not r.passed]
        lines = [
            "## Nightly Dual-MCU Contract Assertions",
            "",
            f"- **Outcome:** {'PASS' if not failed else 'FAIL'}",
            f"- **Shards:** {len(reports) - len(failed)}/{len(reports)} passed "
            f"({total_tests} tests, {total_verified} contracts verified)",
            f"- **Issue action:** `{result['action']}`"
            + (
                f" (#{result['issue_number']})"
                if result.get("issue_number") is not None
                else ""
            ),
            "",
        ]
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines))

    return 0


if __name__ == "__main__":
    sys.exit(main())
