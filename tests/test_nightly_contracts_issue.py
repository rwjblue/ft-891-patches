"""Offline unit tests for tools/nightly_contracts_issue.py and nightly-contracts.yml."""

from __future__ import annotations

import json
import re
import tempfile
import unittest
from pathlib import Path
from typing import Any

from tools.nightly_contracts_issue import (
    EXPECTED_SHARDS,
    ISSUE_TITLE,
    TRACKING_MARKER,
    compute_failure_fingerprint,
    load_shard_reports,
    parse_existing_tracking_metadata,
    parse_shard_log,
    reconcile_nightly_issue,
)

REPO_ROOT = Path(__file__).resolve().parents[1]


class _FakeIssueClient:
    def __init__(self, initial_issues: list[dict[str, Any]] | None = None) -> None:
        self.issues: list[dict[str, Any]] = list(initial_issues or [])
        self.comments: list[tuple[int, str]] = []
        self.updates: list[tuple[int, dict[str, Any]]] = []
        self._next_number = (
            max((int(i["number"]) for i in self.issues), default=100) + 1
        )

    def list_open_issues(self) -> list[dict[str, Any]]:
        return [i for i in self.issues if i.get("state", "open") == "open"]

    def create_issue(self, *, title: str, body: str) -> dict[str, Any]:
        issue = {
            "number": self._next_number,
            "title": title,
            "body": body,
            "state": "open",
        }
        self._next_number += 1
        self.issues.append(issue)
        return issue

    def update_issue(
        self,
        number: int,
        *,
        body: str | None = None,
        state: str | None = None,
        state_reason: str | None = None,
    ) -> dict[str, Any]:
        patch: dict[str, Any] = {}
        for issue in self.issues:
            if int(issue["number"]) == number:
                if body is not None:
                    issue["body"] = body
                    patch["body"] = body
                if state is not None:
                    issue["state"] = state
                    patch["state"] = state
                if state_reason is not None:
                    issue["state_reason"] = state_reason
                    patch["state_reason"] = state_reason
                self.updates.append((number, patch))
                return issue
        raise AssertionError(f"issue #{number} not found")

    def create_comment(self, number: int, *, body: str) -> dict[str, Any]:
        self.comments.append((number, body))
        return {"id": len(self.comments), "body": body}


def _passing_reports() -> list[Any]:
    return [
        parse_shard_log(
            shard=s,
            exit_code=0,
            log_text="Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
            patches_sha="a" * 40,
            study_sha="b" * 40,
            flash_sha="c" * 40,
        )
        for s in EXPECTED_SHARDS
    ]


def _failing_reports(
    *,
    rule: str = "keybus.abi_regs",
    scenario: str = "_ft891_acceptance_25_swr-sweep_test_acceptance.FrontPanelScan.test_active_b",
    patch: str = "function-pages",
    entry: str = "modal_key[4]",
    extra_failure: bool = False,
) -> list[Any]:
    reports = _passing_reports()
    fail_log = (
        "=== [FAIL] patches/swr-sweep/test_acceptance.py::FrontPanelScan [1/5] (2 tests, 120.0s) ===\n"
        f"tools.sim_contracts.ContractFailure: {rule}: scenario={scenario} board=main pass=1234 "
        f"patch={patch} entry={entry} at=0x0493ec — clobbered ER4\n"
    )
    if extra_failure:
        fail_log += (
            "tools.sim_contracts.ContractFailure: fram.unauthorized: "
            "scenario=_ft891_acceptance_9_profiles_test_acceptance.Profiles.test_save "
            "board=fram pass=999 patch=profiles at=0x003946 — unauthorized FRAM write at 0x0164\n"
        )
    fail_log += "Acceptance summary (100 tests, contracts_verified=79, errors=1) across 40 chunks (4 workers) in 910.0s — FAILED\n"
    reports[1] = parse_shard_log(
        shard="2/4",
        exit_code=1,
        log_text=fail_log,
        patches_sha="1" * 40,
        study_sha="2" * 40,
        flash_sha="3" * 40,
    )
    return reports


class NightlyContractsIssueTests(unittest.TestCase):
    def test_fingerprint_ignores_chunk_numbers_and_pass_counts(self) -> None:
        r1 = _failing_reports(
            scenario="_ft891_acceptance_7_swr-sweep_test_acceptance.FrontPanelScan.test_active_b"
        )
        r2 = _failing_reports(
            scenario="_ft891_acceptance_99_swr-sweep_test_acceptance.FrontPanelScan.test_active_b"
        )
        r3 = _failing_reports(extra_failure=True)
        self.assertEqual(
            compute_failure_fingerprint(r1),
            compute_failure_fingerprint(r2),
        )
        self.assertNotEqual(
            compute_failure_fingerprint(r1),
            compute_failure_fingerprint(r3),
        )

    def test_idempotent_lifecycle_create_update_change_and_recover(self) -> None:
        client = _FakeIssueClient()

        # 1) Green with no open issue -> no-op
        res0 = reconcile_nightly_issue(
            client=client,
            reports=_passing_reports(),
            run_url="https://example.invalid/runs/0",
            run_date="2026-12-19T07:17:00Z",
            patches_sha="a" * 40,
            study_sha="b" * 40,
            flash_sha="c" * 40,
        )
        self.assertEqual(res0["action"], "noop_green")
        self.assertEqual(len(client.issues), 0)
        self.assertEqual(len(client.comments), 0)

        # 2) First failure -> creates exactly one tracking issue
        res1 = reconcile_nightly_issue(
            client=client,
            reports=_failing_reports(),
            run_url="https://example.invalid/runs/1",
            run_date="2026-12-20T07:17:00Z",
            patches_sha="1" * 40,
            study_sha="2" * 40,
            flash_sha="3" * 40,
        )
        self.assertEqual(res1["action"], "create")
        self.assertEqual(res1["issue_number"], 101)
        self.assertEqual(len(client.issues), 1)
        self.assertEqual(client.issues[0]["title"], ISSUE_TITLE)
        self.assertIn(TRACKING_MARKER, client.issues[0]["body"])
        self.assertEqual(len(client.comments), 0)
        body_day1_len = len(client.issues[0]["body"])

        # 3) Same failure on day 2 & day 3 -> updates in place, zero new issues, zero comments, bounded body
        for day, run_id in (("2026-12-21T07:17:00Z", 2), ("2026-12-22T07:17:00Z", 3)):
            res = reconcile_nightly_issue(
                client=client,
                reports=_failing_reports(
                    scenario="_ft891_acceptance_42_swr-sweep_test_acceptance.FrontPanelScan.test_active_b"
                ),
                run_url=f"https://example.invalid/runs/{run_id}",
                run_date=day,
                patches_sha="4" * 40,
                study_sha="5" * 40,
                flash_sha="6" * 40,
            )
            self.assertEqual(res["action"], "update_unchanged")
            self.assertEqual(res["issue_number"], 101)
            self.assertEqual(len(client.issues), 1)
            self.assertEqual(len(client.comments), 0)

        fp, count, first_seen = parse_existing_tracking_metadata(
            client.issues[0]["body"]
        )
        self.assertEqual(fp, res1["fingerprint"])
        self.assertEqual(count, 3)
        self.assertEqual(first_seen, "2026-12-20T07:17:00Z")
        # Body does not grow day after day
        self.assertLess(abs(len(client.issues[0]["body"]) - body_day1_len), 64)

        # 4) Failure set changes on day 4 -> updates body AND posts exactly one change comment
        res4 = reconcile_nightly_issue(
            client=client,
            reports=_failing_reports(extra_failure=True),
            run_url="https://example.invalid/runs/4",
            run_date="2026-12-23T07:17:00Z",
            patches_sha="7" * 40,
            study_sha="8" * 40,
            flash_sha="9" * 40,
        )
        self.assertEqual(res4["action"], "update_changed")
        self.assertEqual(res4["consecutive_failures"], 4)
        self.assertEqual(len(client.issues), 1)
        self.assertEqual(len(client.comments), 1)
        self.assertIn(res4["fingerprint"], client.comments[0][1])

        # 5) Recovery on day 5 -> posts one recovery comment and closes issue as completed
        res5 = reconcile_nightly_issue(
            client=client,
            reports=_passing_reports(),
            run_url="https://example.invalid/runs/5",
            run_date="2026-12-24T07:17:00Z",
            patches_sha="d" * 40,
            study_sha="e" * 40,
            flash_sha="f" * 40,
        )
        self.assertEqual(res5["action"], "close_recovered")
        self.assertEqual(res5["issue_number"], 101)
        self.assertEqual(client.issues[0]["state"], "closed")
        self.assertEqual(client.issues[0]["state_reason"], "completed")
        self.assertEqual(len(client.comments), 2)
        self.assertIn("recovered", client.comments[1][1].lower())

    def test_dry_run_makes_zero_mutations_and_missing_shards_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shard1 = root / "nightly-contracts-shard-1-of-4"
            shard1.mkdir()
            (shard1 / "meta.json").write_text(
                json.dumps(
                    {
                        "shard": "1/4",
                        "exit_code": 0,
                        "patches_sha": "a" * 40,
                        "study_sha": "b" * 40,
                        "flash_sha": "c" * 40,
                    }
                ),
                encoding="utf-8",
            )
            (shard1 / "output.log").write_text(
                "Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
                encoding="utf-8",
            )
            reports = load_shard_reports(root, overall_shard_result="failure")
            self.assertEqual(len(reports), 4)
            self.assertTrue(reports[0].passed)
            self.assertTrue(all(not r.passed for r in reports[1:]))
            self.assertEqual(reports[1].failures[0].rule, "shard.missing_artifact")

            client = _FakeIssueClient()
            res = reconcile_nightly_issue(
                client=client,
                reports=reports,
                run_url="https://example.invalid/runs/9",
                run_date="2026-12-25T07:17:00Z",
                patches_sha="a" * 40,
                study_sha="b" * 40,
                flash_sha="c" * 40,
                dry_run=True,
            )
            self.assertEqual(res["action"], "create")
            self.assertTrue(res["dry_run"])
            self.assertEqual(len(client.issues), 0)

            # Even if all 4 shard artifacts report exit 0, a failed job result must fail closed
            for idx, shard_name in enumerate(EXPECTED_SHARDS[1:], start=2):
                d = root / f"nightly-contracts-shard-{idx}-of-4"
                d.mkdir()
                (d / "meta.json").write_text(
                    json.dumps({"shard": shard_name, "exit_code": 0}),
                    encoding="utf-8",
                )
                (d / "output.log").write_text(
                    "Acceptance summary (100 tests, contracts_verified=80) across 40 chunks (4 workers) in 900.0s — OK\n",
                    encoding="utf-8",
                )
            failed_job_reports = load_shard_reports(
                root, overall_shard_result="failure"
            )
            self.assertTrue(any(not r.passed for r in failed_job_reports))
            self.assertEqual(
                failed_job_reports[-1].failures[0].rule, "shard.job_failed"
            )

    def test_nightly_workflow_invariants(self) -> None:
        wf_path = REPO_ROOT / ".github" / "workflows" / "nightly-contracts.yml"
        text = wf_path.read_text("utf-8")
        self.assertIn("schedule:", text)
        self.assertIn("workflow_dispatch:", text)
        self.assertIn("--assert-contracts", text)
        self.assertIn("tools.nightly_contracts_issue", text)
        self.assertIn('rm -f "$RUNNER_TEMP/ft891-stock.zip"', text)
        self.assertIn("FT891_APP_CLIENT_ID", text)
        self.assertIn("FT891_APP_PRIVATE_KEY", text)
        # Every third-party/GitHub action reference must be pinned to a full 40-hex commit SHA.
        for m in re.finditer(r"uses:\s*([^\s#]+)", text):
            ref = m.group(1)
            self.assertRegex(
                ref,
                r"@[0-9a-f]{40}$",
                f"workflow action {ref!r} must be pinned to a 40-char commit SHA",
            )


if __name__ == "__main__":
    unittest.main()
