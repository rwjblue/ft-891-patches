"""Shared H8SX contract constants and ContractFailure exception for Python callers.

The stock-free H8SX contract runner and verifier now live in `tools/sim-contracts.ts`
(invoked by `tools/simrun.ts`). This module retains only the shared address constants
and `ContractFailure` exception imported by `tools/acceptance_contracts.py` and
`tests/test_acceptance_contracts.py` until Tier 3 migrates dual-MCU acceptance.
"""

from __future__ import annotations

# Synthetic / shared MAIN address constants for lifecycle-bus and scratch-bus contracts.
HOOK_ADDR = 0x0015BA
HOOK_CONT_ADDR = 0x0015BE
SCHED_STUB_ADDR = 0x02A86C

DIAL_MOTION_FLAGS = 0xFF200D
LC_HANDLERS_BASE = 0x048200
LC_CANCEL_ENTRY = 0x048220

SB_ACQUIRE_ENTRY = 0x048400
SB_INSPECT_ENTRY = 0x048404
SB_FINISH_ENTRY = 0x048408
SB_CONFIRM_ENTRY = 0x04840C
SB_HEADER_START = 0xFF9094
SB_HEADER_END = 0xFF909C
SB_PAYLOAD_START = 0xFF909C
SB_PAYLOAD_SIZE = 96
SB_PAYLOAD_END = SB_PAYLOAD_START + SB_PAYLOAD_SIZE  # 0xFF90FC

LIFECYCLE_EVENT_NAMES = {0: "INIT", 1: "TICK", 2: "CANCEL", 3: "CLEANUP"}


class ContractFailure(RuntimeError):
    """Structured contract assertion failure with actionable diagnostics."""

    def __init__(
        self,
        rule: str,
        message: str,
        *,
        scenario: str = "",
        board: str = "main",
        pass_num: int | None = None,
        patch: str | None = None,
        entry: str | None = None,
        symbol: str | None = None,
        pc: int | None = None,
        access_kind: str | None = None,
        width: int | None = None,
        addr: int | None = None,
        expected: str | None = None,
        actual: str | None = None,
        context: list[str] | None = None,
    ) -> None:
        self.rule = rule
        self.scenario = scenario
        self.board = board
        self.pass_num = pass_num
        self.patch = patch
        self.entry = entry
        self.symbol = symbol
        self.pc = pc
        self.access_kind = access_kind
        self.width = width
        self.addr = addr
        self.expected = expected
        self.actual = actual
        self.context = list(context or [])

        parts = [f"{rule}:"]
        loc: list[str] = []
        if scenario:
            loc.append(f"scenario={scenario}")
        if board:
            loc.append(f"board={board}")
        if pass_num is not None:
            loc.append(f"pass={pass_num}")
        if patch:
            loc.append(f"patch={patch}")
        if entry:
            loc.append(f"entry={entry}")
        if symbol and pc is not None:
            loc.append(f"at={symbol} (pc={pc:#08x})")
        elif pc is not None:
            loc.append(f"pc={pc:#08x}")
        if loc:
            parts.append(" ".join(loc) + " —")
        parts.append(message)
        if expected is not None or actual is not None:
            parts.append(f"(expected={expected}; actual={actual})")
        text = " ".join(parts)
        if self.context:
            text += "\nRecent events:\n  " + "\n  ".join(self.context[-8:])
        super().__init__(text)
