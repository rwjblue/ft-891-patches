"""Offline unit tests for dual-MCU lifecycle-bus, scratch-bus, and key-bus acceptance contracts.

Exercises every contract rule in `tools/acceptance_contracts.py` with both a
passing case and a counterexample that fails for the intended rule, plus
composed-image verification, named exceptions, and CLI fail-closed behavior.
"""

from __future__ import annotations

import ast
import types
import unittest
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from tools.acceptance_contracts import (
    FP_KEY_FLAGS_ADDR,
    FP_POPUP_FLAGS_ADDR,
    FP_TOOLS_TABLE_START,
    KB_ACTIVE_KEY_CODE,
    KB_APO_TIMER_RESET,
    KB_FRAM_READ_BLOCK,
    KB_FRAM_WRITE_BLOCK,
    KB_HOOK_SPECS,
    KB_KBT1_MAGIC,
    KB_KBT1_START,
    KB_KEY_EVENT_FLAGS,
    KB_KEY_HOLD_TIMER,
    KB_MULTI_CONTINUE,
    KB_MULTI_FINISH,
    KB_MULTI_STEPS,
    KB_RAM_START,
    KB_SOFTKEY_FORMAT,
    LC_PENDING_CANCEL,
    LC_RAM_START,
    MAIN_RAM_CLEAR_START,
    MB_API_GET_DESC,
    MB_HELPER_ABI_ADDR,
    MB_HELPER_MAGIC,
    OBSERVER_ABI_VERSION,
    AcceptanceContractMonitor,
    ActorPlan,
    ComposedContractPlan,
    ContractException,
    ContractOverlaySpec,
    build_composed_contract_plan,
    create_observed_sim,
    default_contract_exceptions,
    parse_assert_contracts,
    verify_radiosim_observer_support,
)
from tools.patchbuild import ROOT, Region
from tools.sim_contracts import (
    DIAL_MOTION_FLAGS,
    HOOK_ADDR,
    HOOK_CONT_ADDR,
    LC_CANCEL_ENTRY,
    LC_HANDLERS_BASE,
    SB_ACQUIRE_ENTRY,
    SB_CONFIRM_ENTRY,
    SB_FINISH_ENTRY,
    SB_HEADER_START,
    SB_INSPECT_ENTRY,
    SB_PAYLOAD_START,
    SCHED_STUB_ADDR,
    ContractFailure,
)

# Synthetic code addresses matching real provider/overlay layout
LC_CODE_START = 0x048220
LC_SCHED_ENTRY = 0x04822C
LC_DISPATCH_PC = 0x048288
LC_CODE_END = 0x0482BE

SB_CODE_START = 0x048400
SB_LC_ENTRY = 0x048410
SB_CODE_END = 0x048542

PROBE_ENTRY = 0x048800
PROBE_END = 0x048A00
PROBE_RAM_START = 0xFF90FC
PROBE_RAM_END = 0xFF9100

FP_ENTRY = 0x049020
FP_END = 0x049742
FP_EVENT_ENTRY = 0x049080
FP_RAM_START = 0xFF9050
FP_RAM_END = 0xFF9054

POST_ER = (1, 2, 3, 4, 5, 6, 7)
POST_CCR = 0x04
INIT_SP = 0x00FFC000


@dataclass(frozen=True)
class FakeObsEvent:
    seq: int
    sim_ms: int
    epoch: int
    board: str
    kind: str
    insn: int
    fg_insn: int
    pc: int
    addr: int
    value: int = 0
    old_value: int = 0
    initiator_pc: int = 0
    tx_id: int = 0
    er: tuple[int, ...] = (0, 0, 0, 0, 0, 0, 0, INIT_SP)
    ccr: int = 0
    exr: int = 7
    width: int = 0
    irq_depth: int = 0
    aux: int = 0
    flags: int = 0

    @property
    def sp(self) -> int:
        return self.er[7]


class _StreamBuilder:
    """Helper to emit realistic chronological H8SX/FRAM ObsEvent streams."""

    def __init__(self, *, epoch: int = 1) -> None:
        self.seq = 0
        self.sim_ms = 10
        self.epoch = epoch
        self.insn = 100
        self.fg_insn = 100
        self.events: list[FakeObsEvent] = []

    def emit(
        self,
        kind: str,
        *,
        pc: int,
        addr: int = 0,
        value: int = 0,
        width: int = 0,
        er: tuple[int, ...] | None = None,
        sp: int = INIT_SP,
        ccr: int = 0,
        irq_depth: int = 0,
        board: str = "main",
        initiator_pc: int = 0,
        fg_delta: int = 1,
        insn_delta: int | None = None,
    ) -> None:
        self.fg_insn += fg_delta
        self.insn += fg_delta if insn_delta is None else insn_delta
        if er is None:
            regs = (0, 0, 0, 0, 0x44, 0x55, 0x66, sp)
        elif len(er) == 7:
            regs = (*er, sp)
        else:
            regs = er
        self.events.append(
            FakeObsEvent(
                seq=self.seq,
                sim_ms=self.sim_ms,
                epoch=self.epoch,
                board=board,
                kind=kind,
                insn=self.insn,
                fg_insn=self.fg_insn,
                pc=pc,
                addr=addr,
                value=value,
                initiator_pc=initiator_pc,
                er=regs,
                ccr=ccr,
                width=width,
                irq_depth=irq_depth,
            )
        )
        self.seq += 1

    def wrapper_enter_and_stock_sched(
        self,
        *,
        stock_fg_insns: int = 5000,
        pulse_val: int = 1,
        write_init: bool = False,
    ) -> None:
        self.emit(
            "call",
            pc=HOOK_ADDR,
            addr=LC_SCHED_ENTRY,
            value=HOOK_CONT_ADDR,
            sp=INIT_SP - 4,
            er=POST_ER,
        )
        self.emit(
            "call",
            pc=LC_SCHED_ENTRY,
            addr=SCHED_STUB_ADDR,
            value=LC_SCHED_ENTRY + 4,
            sp=INIT_SP - 8,
            er=POST_ER,
        )
        self.emit(
            "return",
            pc=SCHED_STUB_ADDR + 0x20,
            addr=LC_SCHED_ENTRY + 4,
            sp=INIT_SP - 4,
            er=POST_ER,
            ccr=POST_CCR,
            fg_delta=stock_fg_insns,
        )
        if write_init:
            self.emit(
                "data_write",
                pc=LC_SCHED_ENTRY + 0x18,
                addr=LC_RAM_START,
                value=1,
                width=1,
                sp=INIT_SP - 34,
            )
        self.emit(
            "data_read",
            pc=LC_SCHED_ENTRY + 0x38,
            addr=DIAL_MOTION_FLAGS,
            value=pulse_val,
            width=1,
            sp=INIT_SP - 34,
        )

    def wrapper_exit(
        self,
        *,
        er: tuple[int, ...] = POST_ER,
        ccr: int = POST_CCR,
        sp: int = INIT_SP,
    ) -> None:
        self.emit(
            "return",
            pc=LC_SCHED_ENTRY + 0x58,
            addr=HOOK_CONT_ADDR,
            sp=sp,
            er=er,
            ccr=ccr,
        )

    def call_sub(
        self,
        entry: int,
        *,
        lc_event: int,
        lc_reason: int = 0,
        sp: int = INIT_SP - 42,
        er4_6: tuple[int, int, int] = (0x44, 0x55, 0x66),
        ret_pc: int = LC_DISPATCH_PC + 4,
    ) -> None:
        r0 = (lc_reason << 8) | (lc_event & 0xFF)
        self.emit(
            "call",
            pc=LC_DISPATCH_PC,
            addr=entry,
            value=ret_pc,
            sp=sp,
            er=(r0, 0, 0, 0, er4_6[0], er4_6[1], er4_6[2]),
        )

    def ret_sub(
        self,
        pc: int,
        *,
        ret_pc: int = LC_DISPATCH_PC + 4,
        sp: int = INIT_SP - 38,
        er4_6: tuple[int, int, int] = (0x44, 0x55, 0x66),
        fg_delta: int = 5,
        insn_delta: int | None = None,
    ) -> None:
        self.emit(
            "return",
            pc=pc,
            addr=ret_pc,
            sp=sp,
            er=(0, 0, 0, 0, er4_6[0], er4_6[1], er4_6[2]),
            fg_delta=fg_delta,
            insn_delta=insn_delta,
        )

    def lc_cancel(
        self,
        caller_pc: int,
        *,
        reason: int,
        sp: int = INIT_SP - 46,
        ret_er: tuple[int, ...] | None = None,
    ) -> None:
        ret_pc = caller_pc + 4
        self.emit(
            "call",
            pc=caller_pc,
            addr=LC_CANCEL_ENTRY,
            value=ret_pc,
            sp=sp,
            er=(reason, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # Only R0H (bits 8..15) and CCR are scratch; R0L and ER1..ER6 must be preserved!
        regs = (
            ret_er
            if ret_er is not None
            else (0xAA00 | (reason & 0xFF), 0, 0, 0, 0x44, 0x55, 0x66)
        )
        self.emit(
            "return",
            pc=LC_CANCEL_ENTRY + 10,
            addr=ret_pc,
            sp=sp + 4,
            er=regs,
        )

    def sb_acquire(
        self,
        caller_pc: int,
        *,
        owner: int,
        size: int,
        ttl: int,
        ret_token: int,
        sp: int = INIT_SP - 46,
    ) -> None:
        ret_pc = caller_pc + 4
        self.emit(
            "call",
            pc=caller_pc,
            addr=SB_ACQUIRE_ENTRY,
            value=ret_pc,
            sp=sp,
            er=(owner, size, ttl, 0, 0x44, 0x55, 0x66),
        )
        if ret_token != 0:
            # Provider wipes header + all 96B payload (24 x 4-byte zero writes)
            self.emit(
                "data_write",
                pc=SB_CODE_START + 0x60,
                addr=SB_HEADER_START,
                value=ret_token,
                width=4,
                sp=sp,
            )
            for off in range(0, 96, 4):
                self.emit(
                    "data_write",
                    pc=SB_CODE_START + 0x70,
                    addr=SB_PAYLOAD_START + off,
                    value=0,
                    width=4,
                    sp=sp,
                )
        self.emit(
            "return",
            pc=SB_CODE_START + 0x90,
            addr=ret_pc,
            sp=sp + 4,
            er=(ret_token, 0, 0, 0, 0x44, 0x55, 0x66),
        )

    def sb_inspect(
        self,
        caller_pc: int,
        *,
        token: int,
        ret_phase: int,
        ret_ptr: int,
        ret_reason: int,
        sp: int = INIT_SP - 46,
    ) -> None:
        ret_pc = caller_pc + 4
        self.emit(
            "call",
            pc=caller_pc,
            addr=SB_INSPECT_ENTRY,
            value=ret_pc,
            sp=sp,
            er=(token, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        self.emit(
            "return",
            pc=SB_CODE_START + 0xB0,
            addr=ret_pc,
            sp=sp + 4,
            er=(ret_phase, ret_ptr, ret_reason, 0, 0x44, 0x55, 0x66),
        )

    def sb_finish(
        self,
        caller_pc: int,
        *,
        token: int,
        reason: int,
        ret_ok: int,
        sp: int = INIT_SP - 46,
    ) -> None:
        ret_pc = caller_pc + 4
        self.emit(
            "call",
            pc=caller_pc,
            addr=SB_FINISH_ENTRY,
            value=ret_pc,
            sp=sp,
            er=(token, reason, 0, 0, 0x44, 0x55, 0x66),
        )
        self.emit(
            "return",
            pc=SB_CODE_START + 0xD0,
            addr=ret_pc,
            sp=sp + 4,
            er=(ret_ok, 0, 0, 0, 0x44, 0x55, 0x66),
        )

    def sb_confirm(
        self,
        caller_pc: int,
        *,
        token: int,
        ret_ok: int,
        sp: int = INIT_SP - 46,
    ) -> None:
        ret_pc = caller_pc + 4
        self.emit(
            "call",
            pc=caller_pc,
            addr=SB_CONFIRM_ENTRY,
            value=ret_pc,
            sp=sp,
            er=(token, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        self.emit(
            "return",
            pc=SB_CODE_START + 0xF0,
            addr=ret_pc,
            sp=sp + 4,
            er=(ret_ok, 0, 0, 0, 0x44, 0x55, 0x66),
        )


def _make_plan(
    *,
    include_fp: bool = True,
    probe_max_scratch: int = 8,
    max_callback_fg_insns: int = 2048,
    max_callback_stack_bytes: int = 128,
) -> ComposedContractPlan:
    actors = {
        "lifecycle-bus": ActorPlan(
            name="lifecycle-bus",
            code_ranges=((LC_CODE_START, LC_CODE_END),),
            ram_ranges=((0xFF9090, 0xFF9092),),
            fram_ranges=(),
            is_provider=True,
            symbols=(
                (LC_CANCEL_ENTRY, "_lc_cancel"),
                (LC_SCHED_ENTRY, "_lc_scheduler"),
            ),
        ),
        "scratch-bus": ActorPlan(
            name="scratch-bus",
            code_ranges=((SB_CODE_START, SB_CODE_END),),
            ram_ranges=((0xFF9094, 0xFF90FC),),
            fram_ranges=(),
            lifecycle_slot=0,
            lifecycle_entry=SB_LC_ENTRY,
            is_provider=True,
            symbols=((SB_ACQUIRE_ENTRY, "_sb_acquire"), (SB_LC_ENTRY, "_sb_lifecycle")),
        ),
        "probe": ActorPlan(
            name="probe",
            code_ranges=((PROBE_ENTRY, PROBE_END),),
            ram_ranges=((PROBE_RAM_START, PROBE_RAM_END),),
            fram_ranges=(),
            lifecycle_slot=1,
            lifecycle_entry=PROBE_ENTRY,
            max_scratch_bytes=probe_max_scratch,
            is_provider=False,
            symbols=((PROBE_ENTRY, "_probe"),),
        ),
    }
    slots = {0: (SB_LC_ENTRY, "scratch-bus"), 1: (PROBE_ENTRY, "probe")}
    if include_fp:
        actors["function-pages"] = ActorPlan(
            name="function-pages",
            code_ranges=((FP_ENTRY, FP_END),),
            ram_ranges=((FP_RAM_START, FP_RAM_END), (0xFF8F90, 0xFF8F94)),
            fram_ranges=(),
            lifecycle_slot=2,
            lifecycle_entry=FP_EVENT_ENTRY,
            max_scratch_bytes=0,
            is_provider=False,
            symbols=((FP_EVENT_ENTRY, "_fp_event"),),
        )
        slots[2] = (FP_EVENT_ENTRY, "function-pages")
    return ComposedContractPlan(
        scenario="test_scenario",
        contracts=("lifecycle-bus", "scratch-bus"),
        main_sha256="0" * 64,
        panel_sha256="0" * 64,
        actors=actors,
        lifecycle_slots=slots,
        exceptions=tuple(default_contract_exceptions(has_function_pages=include_fp)),
        max_callback_fg_insns=max_callback_fg_insns,
        max_callback_stack_bytes=max_callback_stack_bytes,
    )


class AcceptanceContractsTests(unittest.TestCase):
    # ------------------------------------------------------------------
    # Lifecycle rules (passing + counterexamples)
    # ------------------------------------------------------------------

    def test_lifecycle_happy_path_and_stock_accounting(self) -> None:
        """INIT once per epoch, ascending slots, stock scheduler excluded from budget, power-cycle epoch 2."""
        plan = _make_plan(max_callback_fg_insns=100)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder(epoch=1)

        # Cold-boot main_ram_clear zeroes lifecycle/scratch RAM
        b.emit(
            "data_write",
            pc=MAIN_RAM_CLEAR_START + 0x20,
            addr=LC_RAM_START,
            value=0,
            width=4,
        )
        # Pass 1: INIT (stock scheduler runs 5000 insns, excluded from wrapper/callback budgets!)
        b.wrapper_enter_and_stock_sched(
            stock_fg_insns=5000, pulse_val=0, write_init=True
        )
        for entry, end_pc in (
            (SB_LC_ENTRY, SB_LC_ENTRY + 0x10),
            (PROBE_ENTRY, PROBE_ENTRY + 0x10),
            (FP_EVENT_ENTRY, FP_EVENT_ENTRY + 0x10),
        ):
            b.call_sub(entry, lc_event=0)
            b.ret_sub(end_pc, fg_delta=12)
        b.wrapper_exit()

        # Pass 2: TICK with pulse=1
        b.wrapper_enter_and_stock_sched(stock_fg_insns=4000, pulse_val=1)
        for entry, end_pc in (
            (SB_LC_ENTRY, SB_LC_ENTRY + 0x10),
            (PROBE_ENTRY, PROBE_ENTRY + 0x10),
            (FP_EVENT_ENTRY, FP_EVENT_ENTRY + 0x10),
        ):
            b.call_sub(entry, lc_event=1)
            b.ret_sub(end_pc, fg_delta=8)
        b.wrapper_exit()

        # Epoch 2 (power_cycle): fresh INIT allowed once in new epoch!
        b.epoch = 2
        b.wrapper_enter_and_stock_sched(
            stock_fg_insns=3000, pulse_val=0, write_init=True
        )
        for entry, end_pc in (
            (SB_LC_ENTRY, SB_LC_ENTRY + 0x10),
            (PROBE_ENTRY, PROBE_ENTRY + 0x10),
            (FP_EVENT_ENTRY, FP_EVENT_ENTRY + 0x10),
        ):
            b.call_sub(entry, lc_event=0)
            b.ret_sub(end_pc, fg_delta=6)
        b.wrapper_exit()

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.lifecycle_passes, 3)
        self.assertEqual(stats.lifecycle_inits, 2)
        self.assertEqual(stats.lifecycle_ticks, 1)
        self.assertEqual(stats.epochs_seen, 2)
        self.assertLessEqual(stats.max_callback_fg_insns, 20)

    def test_lifecycle_duplicate_init_in_same_epoch_fails(self) -> None:
        plan = _make_plan(include_fp=False)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit()
        # Second INIT without RAM clear or epoch reset MUST fail!
        b.wrapper_enter_and_stock_sched(write_init=False, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.init_once_per_epoch")

    def test_lifecycle_pulse_gating(self) -> None:
        plan = _make_plan(include_fp=False)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit()
        # TICK dispatched when dial_motion_flags bit 0 == 0 MUST fail!
        b.wrapper_enter_and_stock_sched(pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=1)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.pulse_gating")

    def test_lifecycle_slot_order_counterexample(self) -> None:
        plan = _make_plan()
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)  # slot 1 before slot 0!
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.call_sub(SB_LC_ENTRY, lc_event=0)  # slot 0 after slot 1 -> fail!
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.slot_order")

    def test_lifecycle_first_pending_reason_and_deferred_cancel(self) -> None:
        """First nonzero reason wins; cancel during CANCEL/CLEANUP defers to next pass."""
        plan = _make_plan(include_fp=False)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        # Pass 1: INIT; probe queues reason 7 then reason 9 (7 must win!)
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.lc_cancel(PROBE_ENTRY + 0x20, reason=7)
        b.lc_cancel(PROBE_ENTRY + 0x28, reason=9)
        b.ret_sub(PROBE_ENTRY + 0x30)
        b.wrapper_exit()

        # Pass 2: CANCEL(7) -> probe queues deferred reason 11 during CANCEL -> CLEANUP(7)
        b.wrapper_enter_and_stock_sched(pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=7)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=2, lc_reason=7)
        b.lc_cancel(PROBE_ENTRY + 0x40, reason=11)
        b.ret_sub(PROBE_ENTRY + 0x50)
        b.call_sub(SB_LC_ENTRY, lc_event=3, lc_reason=7)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=3, lc_reason=7)
        b.ret_sub(PROBE_ENTRY + 0x50)
        b.wrapper_exit()

        # Pass 3: deferred reason 11 delivered now to all installed slots!
        b.wrapper_enter_and_stock_sched(pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=11)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=2, lc_reason=11)
        b.ret_sub(PROBE_ENTRY + 0x50)
        b.call_sub(SB_LC_ENTRY, lc_event=3, lc_reason=11)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=3, lc_reason=11)
        b.ret_sub(PROBE_ENTRY + 0x50)
        b.wrapper_exit()

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.lifecycle_cancels, 2)
        self.assertEqual(stats.lifecycle_cleanups, 2)

        # Counterexample: delivering second reason 9 instead of first reason 7 MUST fail!
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb.call_sub(SB_LC_ENTRY, lc_event=0)
        bb.ret_sub(SB_LC_ENTRY + 0x10)
        bb.call_sub(PROBE_ENTRY, lc_event=0)
        bb.lc_cancel(PROBE_ENTRY + 0x20, reason=7)
        bb.ret_sub(PROBE_ENTRY + 0x30)
        bb.wrapper_exit()
        bb.wrapper_enter_and_stock_sched(pulse_val=0)
        bb.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=9)  # wrong reason!
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.first_pending_reason")

        # Counterexample: correct reason 7 on slot 0, corrupted reason 9 on slot 1 MUST fail!
        mon_bad2 = AcceptanceContractMonitor(plan)
        bb2 = _StreamBuilder()
        bb2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb2.call_sub(SB_LC_ENTRY, lc_event=0)
        bb2.ret_sub(SB_LC_ENTRY + 0x10)
        bb2.call_sub(PROBE_ENTRY, lc_event=0)
        bb2.lc_cancel(PROBE_ENTRY + 0x20, reason=7)
        bb2.ret_sub(PROBE_ENTRY + 0x30)
        bb2.wrapper_exit()
        bb2.wrapper_enter_and_stock_sched(pulse_val=0)
        bb2.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=7)
        bb2.ret_sub(SB_LC_ENTRY + 0x10)
        bb2.call_sub(
            PROBE_ENTRY, lc_event=2, lc_reason=9
        )  # corrupted reason on slot 1!
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad2.feed_all(bb2.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.first_pending_reason")

        # Counterexample: TICK before CANCEL/CLEANUP when both pulse and pending cancel are due MUST fail!
        mon_bad3 = AcceptanceContractMonitor(plan)
        bb3 = _StreamBuilder()
        bb3.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb3.call_sub(SB_LC_ENTRY, lc_event=0)
        bb3.ret_sub(SB_LC_ENTRY + 0x10)
        bb3.call_sub(PROBE_ENTRY, lc_event=0)
        bb3.lc_cancel(PROBE_ENTRY + 0x20, reason=7)
        bb3.ret_sub(PROBE_ENTRY + 0x30)
        bb3.wrapper_exit()
        bb3.wrapper_enter_and_stock_sched(pulse_val=1)
        bb3.call_sub(SB_LC_ENTRY, lc_event=1)
        bb3.ret_sub(SB_LC_ENTRY + 0x10)
        bb3.call_sub(PROBE_ENTRY, lc_event=1)
        bb3.ret_sub(PROBE_ENTRY + 0x10)
        bb3.call_sub(
            SB_LC_ENTRY, lc_event=2, lc_reason=7
        )  # CANCEL after TICK -> out of order!
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad3.feed_all(bb3.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.slot_order")

        # Counterexample: _lc_cancel clobbering R0L or ER1 MUST fail lifecycle.abi_regs!
        mon_bad4 = AcceptanceContractMonitor(plan)
        bb4 = _StreamBuilder()
        bb4.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb4.call_sub(SB_LC_ENTRY, lc_event=0)
        bb4.ret_sub(SB_LC_ENTRY + 0x10)
        bb4.call_sub(PROBE_ENTRY, lc_event=0)
        bb4.lc_cancel(
            PROBE_ENTRY + 0x20,
            reason=7,
            ret_er=(7, 0xDEAD, 0, 0, 0x44, 0x55, 0x66),  # clobbered ER1!
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad4.feed_all(bb4.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.abi_regs")

    def test_lifecycle_no_recursion_abi_regs_and_budgets(self) -> None:
        # 1) Recursion counterexample
        plan = _make_plan(max_callback_fg_insns=50, max_callback_stack_bytes=32)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.emit(
            "call",
            pc=PROBE_ENTRY,
            addr=LC_SCHED_ENTRY,
            value=PROBE_ENTRY + 4,
            sp=INIT_SP - 46,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.no_recursion")

        # 2) Callee-saved ER4 clobber counterexample
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0, er4_6=(0x44, 0x55, 0x66))
        b.ret_sub(PROBE_ENTRY + 0x10, er4_6=(0x99, 0x55, 0x66))
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.abi_regs")

        # 3) Post-stock wrapper CCR clobber counterexample
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit(ccr=0xFF)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.abi_regs")

        # 4) Runaway foreground handler counterexample (budget=50, ran 80 fg_insns)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10, fg_delta=80)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.budget")

        # 5) Stack high-water overrun (including IRQ push inside callback!)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0, sp=INIT_SP - 42)
        b.emit(
            "irq",
            pc=PROBE_ENTRY + 4,
            addr=0x001000,
            sp=INIT_SP - 80,  # 42B > 32B callback stack limit!
            irq_depth=1,
            fg_delta=0,
            insn_delta=10,
        )
        b.emit(
            "rte",
            pc=0x001020,
            addr=PROBE_ENTRY + 4,
            sp=INIT_SP - 42,
            irq_depth=0,
            fg_delta=0,
            insn_delta=10,
        )
        b.ret_sub(PROBE_ENTRY + 0x10, fg_delta=5)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "stack.overrun")

        # 6) ISR calling foreground-only _lc_cancel counterexample
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.emit(
            "call",
            pc=0x001010,
            addr=LC_CANCEL_ENTRY,
            value=0x001014,
            sp=INIT_SP - 8,
            irq_depth=1,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.isr_forbidden")

        # 7) Wrapper omitting stock scheduler call MUST fail with lifecycle.stock_scheduler
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.emit(
            "call",
            pc=HOOK_ADDR,
            addr=LC_SCHED_ENTRY,
            value=HOOK_CONT_ADDR,
            sp=INIT_SP - 4,
            er=POST_ER,
        )
        b.wrapper_exit()
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.stock_scheduler")

        # 7b) External call to _lc_scheduler from excluded path (e.g. early boot / update loop) MUST fail!
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.emit(
            "call",
            pc=0x010000,
            addr=LC_SCHED_ENTRY,
            value=0x010004,
            sp=INIT_SP - 4,
            er=POST_ER,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.excluded_path")

        # 8) Wrapper dispatching subscribers BEFORE stock scheduler MUST fail with lifecycle.stock_scheduler
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.emit(
            "call",
            pc=HOOK_ADDR,
            addr=LC_SCHED_ENTRY,
            value=HOOK_CONT_ADDR,
            sp=INIT_SP - 4,
            er=POST_ER,
        )
        b.call_sub(SB_LC_ENTRY, lc_event=0)  # dispatched before stock scheduler!
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.stock_scheduler")

        # 8b) Wrapper calling stock scheduler twice MUST fail with lifecycle.stock_scheduler
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.emit(
            "call",
            pc=LC_SCHED_ENTRY,
            addr=SCHED_STUB_ADDR,
            value=LC_SCHED_ENTRY + 4,
            sp=INIT_SP - 8,
            er=POST_ER,
        )
        b.emit(
            "return",
            pc=SCHED_STUB_ADDR + 0x20,
            addr=LC_SCHED_ENTRY + 4,
            sp=INIT_SP - 4,
            er=POST_ER,
            ccr=POST_CCR,
        )
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit()
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.stock_scheduler")

        # 9) Wrapper own instruction work exceeding max_wrapper_fg_insns MUST fail with lifecycle.budget
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.emit(
            "return",
            pc=LC_SCHED_ENTRY + 0x58,
            addr=HOOK_CONT_ADDR,
            sp=INIT_SP,
            er=POST_ER,
            ccr=POST_CCR,
            fg_delta=5000,  # exceeds default 512 wrapper own fg_insns limit!
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.budget")

        # 10) Skipping installed slots on INIT pass MUST fail with lifecycle.slot_order
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)  # skipped slot 1 (probe)!
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.wrapper_exit()
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.slot_order")

        # 11) Skipping all installed slots when lc_initialized=1 written MUST fail with lifecycle.slot_order
        mon = AcceptanceContractMonitor(_make_plan(include_fp=False))
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.wrapper_exit()
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "lifecycle.slot_order")

    # ------------------------------------------------------------------
    # Scratch-bus rules (passing + counterexamples)
    # ------------------------------------------------------------------

    def test_scratch_full_lifecycle_contention_timeout_and_bounds(self) -> None:
        """Acquire, contention deny, inspect+access inside [0,4), stale token deny, timeout->CLEANUP, confirm."""
        plan = _make_plan(include_fp=False, probe_max_scratch=8)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()

        # Pass 1: INIT -> scratch-bus sets FREE, probe acquires (owner=1, size=4, ttl=1) -> 0x101
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.sb_acquire(PROBE_ENTRY + 0x10, owner=1, size=4, ttl=1, ret_token=0x101)
        # Contention while ACTIVE -> must return 0!
        b.sb_acquire(PROBE_ENTRY + 0x20, owner=2, size=4, ttl=5, ret_token=0)
        # Inspect valid token -> ACTIVE, ptr=0xFF909C, reason=0
        b.sb_inspect(
            PROBE_ENTRY + 0x30,
            token=0x101,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        # Authorized write + read within [0, 4)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x38,
            addr=SB_PAYLOAD_START + 3,
            value=0xA5,
            width=1,
            sp=INIT_SP - 42,
        )
        b.emit(
            "data_read",
            pc=PROBE_ENTRY + 0x3C,
            addr=SB_PAYLOAD_START,
            value=0xA5,
            width=4,
            sp=INIT_SP - 42,
        )
        b.ret_sub(PROBE_ENTRY + 0x40)
        b.wrapper_exit()

        # Pass 2: TICK -> TTL 1->0 enters CLEANUP (reason 255), NEVER auto-releases!
        b.wrapper_enter_and_stock_sched(pulse_val=1)
        b.call_sub(SB_LC_ENTRY, lc_event=1)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=1)
        # Stale token 0x001 rejected
        b.sb_inspect(
            PROBE_ENTRY + 0x44, token=0x001, ret_phase=0, ret_ptr=0, ret_reason=0
        )
        # Valid token 0x101 sees CLEANUP (3) + reason 255
        b.sb_inspect(
            PROBE_ENTRY + 0x48,
            token=0x101,
            ret_phase=3,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=255,
        )
        # Zero-clearing teardown within [0, 4) is allowed in CLEANUP
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x4C,
            addr=SB_PAYLOAD_START,
            value=0,
            width=4,
            sp=INIT_SP - 42,
        )
        # Confirm transitions CLEANUP -> FREE (1)
        b.sb_confirm(PROBE_ENTRY + 0x50, token=0x101, ret_ok=1)
        b.ret_sub(PROBE_ENTRY + 0x58)
        b.wrapper_exit()

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.scratch_acquires, 2)
        self.assertEqual(stats.scratch_inspects, 3)
        self.assertEqual(stats.scratch_confirms, 1)

        # Selecting ONLY lifecycle-bus contract on a stack that installs scratch-bus must
        # still permit legitimate scratch-bus API calls & payload writes without unexpected_call!
        lc_only_plan = ComposedContractPlan(
            scenario=plan.scenario,
            contracts=("lifecycle-bus",),
            main_sha256=plan.main_sha256,
            panel_sha256=plan.panel_sha256,
            actors=plan.actors,
            lifecycle_slots=plan.lifecycle_slots,
            exceptions=plan.exceptions,
        )
        lc_only_mon = AcceptanceContractMonitor(lc_only_plan)
        lc_only_mon.feed_all(b.events)
        lc_only_mon.finalize()

    def test_scratch_counterexamples_bounds_inspect_revoke_header_teardown(
        self,
    ) -> None:
        def _boot_with_grant(
            *, inspect: bool = True
        ) -> tuple[AcceptanceContractMonitor, _StreamBuilder]:
            plan = _make_plan(probe_max_scratch=8)
            mon = AcceptanceContractMonitor(plan)
            b = _StreamBuilder()
            b.wrapper_enter_and_stock_sched(write_init=True)
            b.call_sub(SB_LC_ENTRY, lc_event=0)
            b.ret_sub(SB_LC_ENTRY + 0x10)
            b.call_sub(PROBE_ENTRY, lc_event=0)
            b.sb_acquire(PROBE_ENTRY + 0x10, owner=1, size=4, ttl=5, ret_token=0x101)
            if inspect:
                b.sb_inspect(
                    PROBE_ENTRY + 0x20,
                    token=0x101,
                    ret_phase=2,
                    ret_ptr=SB_PAYLOAD_START,
                    ret_reason=0,
                )
            return mon, b

        # 1) Write without inspect in current callback -> scratch.inspect_required
        mon, b = _boot_with_grant(inspect=False)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x30,
            addr=SB_PAYLOAD_START,
            value=1,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.inspect_required")

        # 2) Restored transient OOB write at payload+4 -> scratch.bounds
        mon, b = _boot_with_grant(inspect=True)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x34,
            addr=SB_PAYLOAD_START + 4,
            value=0xEE,
            width=1,
            sp=INIT_SP - 42,
        )
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x38,
            addr=SB_PAYLOAD_START + 4,
            value=0x00,  # restores byte immediately — still caught!
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.bounds")
        self.assertIn("payload+4", str(ctx.exception))
        self.assertIn("[0,4)", str(ctx.exception))

        # 3) Discarded OOB read at payload+4 -> scratch.bounds
        mon, b = _boot_with_grant(inspect=True)
        b.emit(
            "data_read",
            pc=PROBE_ENTRY + 0x34,
            addr=SB_PAYLOAD_START + 4,
            value=0,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.bounds")

        # 4) Access revoked after finish() -> scratch.revoked
        mon, b = _boot_with_grant(inspect=True)
        b.sb_finish(PROBE_ENTRY + 0x40, token=0x101, reason=0, ret_ok=1)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x48,
            addr=SB_PAYLOAD_START,
            value=1,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.revoked")

        # 5) Access revoked when IRQ suspends foreground -> scratch.revoked
        mon, b = _boot_with_grant(inspect=True)
        b.emit(
            "irq",
            pc=PROBE_ENTRY + 0x34,
            addr=0x001000,
            sp=INIT_SP - 46,
            irq_depth=1,
            fg_delta=0,
        )
        b.emit(
            "data_read",
            pc=0x001004,
            addr=SB_PAYLOAD_START,
            value=0,
            width=1,
            sp=INIT_SP - 46,
            irq_depth=1,
            fg_delta=0,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.revoked")

        # 6) Borrower writing scratch-bus header -> scratch.header_owner
        mon, b = _boot_with_grant(inspect=True)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x34,
            addr=SB_HEADER_START,
            value=0,
            width=4,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.header_owner")

        # 7) Non-zero write during CLEANUP teardown -> scratch.teardown_limit
        mon, b = _boot_with_grant(inspect=True)
        b.sb_finish(PROBE_ENTRY + 0x40, token=0x101, reason=5, ret_ok=1)
        b.sb_inspect(
            PROBE_ENTRY + 0x44,
            token=0x101,
            ret_phase=3,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=5,
        )
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x48,
            addr=SB_PAYLOAD_START,
            value=0x55,  # non-zero write during CLEANUP!
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.teardown_limit")

        # 8) Acquiring new work during CLEANUP callback -> scratch.teardown_limit
        plan = _make_plan(include_fp=False, probe_max_scratch=8)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.lc_cancel(PROBE_ENTRY + 0x20, reason=3)
        b.ret_sub(PROBE_ENTRY + 0x30)
        b.wrapper_exit()
        b.wrapper_enter_and_stock_sched(pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=3)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=2, lc_reason=3)
        b.ret_sub(PROBE_ENTRY + 0x30)
        b.call_sub(SB_LC_ENTRY, lc_event=3, lc_reason=3)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=3, lc_reason=3)
        b.sb_acquire(PROBE_ENTRY + 0x40, owner=1, size=4, ttl=5, ret_token=0x101)
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.teardown_limit")

        # 9) Incomplete payload wipe on _sb_acquire -> scratch.wipe_incomplete
        mon = AcceptanceContractMonitor(
            _make_plan(include_fp=False, probe_max_scratch=8)
        )
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=SB_ACQUIRE_ENTRY,
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 46,
            er=(1, 4, 5, 0, 0x44, 0x55, 0x66),
        )
        for off in range(0, 92, 4):  # missed final 4 bytes!
            b.emit(
                "data_write",
                pc=SB_CODE_START + 0x70,
                addr=SB_PAYLOAD_START + off,
                value=0,
                width=4,
                sp=INIT_SP - 46,
            )
        b.emit(
            "return",
            pc=SB_CODE_START + 0x90,
            addr=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 42,
            er=(0x101, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.wipe_incomplete")

    # ------------------------------------------------------------------
    # General rules, named exceptions, and real function-pages client
    # ------------------------------------------------------------------

    def test_main_ram_clear_zero_allowed_nonzero_denied(self) -> None:
        plan = _make_plan()
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        # Zero write from main_ram_clear is allowed by explicit named exception
        b.emit(
            "data_write",
            pc=MAIN_RAM_CLEAR_START + 0x10,
            addr=LC_RAM_START,
            value=0,
            width=4,
        )
        mon.feed_all(b.events)

        # Non-zero write from main_ram_clear is DENIED!
        b2 = _StreamBuilder()
        b2.emit(
            "data_write",
            pc=MAIN_RAM_CLEAR_START + 0x10,
            addr=LC_RAM_START,
            value=1,
            width=1,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b2.events)
        self.assertEqual(ctx.exception.rule, "mem.undeclared_write")

    def test_function_pages_lifecycle_client_exceptions_and_no_lease(self) -> None:
        """function-pages may write its RAM + named CANCEL flag exceptions, never scratch payload."""
        plan = _make_plan(include_fp=True)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.lc_cancel(PROBE_ENTRY + 0x10, reason=4)
        b.ret_sub(PROBE_ENTRY + 0x20)
        b.call_sub(FP_EVENT_ENTRY, lc_event=0)
        b.emit(
            "data_write",
            pc=FP_EVENT_ENTRY + 0x08,
            addr=FP_RAM_START,
            value=0,
            width=1,
            sp=INIT_SP - 42,
        )
        b.ret_sub(FP_EVENT_ENTRY + 0x20)
        b.wrapper_exit()

        # Pass 2: CANCEL(4) + CLEANUP(4) -> function-pages writes named exceptions key_flags & popup
        b.wrapper_enter_and_stock_sched(pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=4)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=2, lc_reason=4)
        b.ret_sub(PROBE_ENTRY + 0x20)
        b.call_sub(FP_EVENT_ENTRY, lc_event=2, lc_reason=4)
        b.emit(
            "data_write",
            pc=FP_EVENT_ENTRY + 0x40,
            addr=FP_KEY_FLAGS_ADDR,
            value=1,
            width=1,
            sp=INIT_SP - 42,
        )
        b.emit(
            "data_write",
            pc=FP_EVENT_ENTRY + 0x44,
            addr=FP_POPUP_FLAGS_ADDR,
            value=0,
            width=1,
            sp=INIT_SP - 42,
        )
        b.ret_sub(FP_EVENT_ENTRY + 0x50)
        b.call_sub(SB_LC_ENTRY, lc_event=3, lc_reason=4)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=3, lc_reason=4)
        b.ret_sub(PROBE_ENTRY + 0x20)
        b.call_sub(FP_EVENT_ENTRY, lc_event=3, lc_reason=4)
        b.ret_sub(FP_EVENT_ENTRY + 0x50)
        b.wrapper_exit()
        mon.feed_all(b.events)
        mon.finalize()

        # Counterexample: function-pages touching scratch payload (no workspace lease) MUST fail!
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.wrapper_enter_and_stock_sched(write_init=True)
        bb.call_sub(FP_EVENT_ENTRY, lc_event=0)
        bb.emit(
            "data_write",
            pc=FP_EVENT_ENTRY + 0x10,
            addr=SB_PAYLOAD_START,
            value=0x11,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "scratch.revoked")

        # Counterexample: function-pages inspecting probe's active token (no lease / wrong owner) MUST fail!
        mon_bad2 = AcceptanceContractMonitor(
            _make_plan(include_fp=True, probe_max_scratch=8)
        )
        bb2 = _StreamBuilder()
        bb2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb2.call_sub(SB_LC_ENTRY, lc_event=0)
        bb2.ret_sub(SB_LC_ENTRY + 0x10)
        bb2.call_sub(PROBE_ENTRY, lc_event=0)
        bb2.sb_acquire(PROBE_ENTRY + 0x10, owner=1, size=8, ttl=5, ret_token=0x101)
        bb2.ret_sub(PROBE_ENTRY + 0x20)
        bb2.call_sub(FP_EVENT_ENTRY, lc_event=0)
        bb2.sb_inspect(
            FP_EVENT_ENTRY + 0x10,
            token=0x101,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad2.feed_all(bb2.events)
        self.assertEqual(ctx.exception.rule, "scratch.owner_mismatch")

        # Counterexample: function-pages finishing probe's active token MUST also fail!
        mon_bad3 = AcceptanceContractMonitor(
            _make_plan(include_fp=True, probe_max_scratch=8)
        )
        bb3 = _StreamBuilder()
        bb3.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        bb3.call_sub(SB_LC_ENTRY, lc_event=0)
        bb3.ret_sub(SB_LC_ENTRY + 0x10)
        bb3.call_sub(PROBE_ENTRY, lc_event=0)
        bb3.sb_acquire(PROBE_ENTRY + 0x10, owner=1, size=8, ttl=5, ret_token=0x101)
        bb3.ret_sub(PROBE_ENTRY + 0x20)
        bb3.call_sub(FP_EVENT_ENTRY, lc_event=0)
        bb3.sb_finish(FP_EVENT_ENTRY + 0x10, token=0x101, reason=1, ret_ok=1)
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad3.feed_all(bb3.events)
        self.assertEqual(ctx.exception.rule, "scratch.owner_mismatch")

    def test_general_undeclared_write_io_fram_unexpected_call_and_missing_hit(
        self,
    ) -> None:
        plan = _make_plan()

        # 1) Undeclared RAM write
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x10,
            addr=0xFF9150,
            value=0x42,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "mem.undeclared_write")

        # 2) Unauthorized I/O write
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x10,
            addr=0xFFFF5E,
            value=0x0F,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "io.unauthorized")

        # 3) Unauthorized FRAM SPI transaction initiated by probe
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.emit(
            "fram_write",
            board="fram",
            pc=PROBE_ENTRY + 0x20,
            initiator_pc=PROBE_ENTRY + 0x10,
            addr=0x0200,
            value=0x5A,
            width=1,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "fram.unauthorized")

        # 4) Unexpected external call from probe
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=0x01E7F4,  # unapproved stock beep helper
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 46,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")

        # 4b) Internal helper tail-jumping to unapproved stock routine MUST fail exec.unexpected_call
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=PROBE_ENTRY + 0x80,  # internal helper
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 46,
        )
        b.emit(
            "jump",
            pc=PROBE_ENTRY + 0x84,
            addr=0x01E7F4,  # unapproved stock routine from helper!
            sp=INIT_SP - 46,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")

        # 4c) Scratch API clobbering ER4..ER6 MUST fail scratch.abi_regs even if caller restores later
        mon = AcceptanceContractMonitor(
            _make_plan(include_fp=False, probe_max_scratch=8)
        )
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=SB_ACQUIRE_ENTRY,
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 46,
            er=(1, 4, 5, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=SB_CODE_START + 0x90,
            addr=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 42,
            er=(0x101, 0, 0, 0, 0x99, 0x55, 0x66),  # clobbered ER4!
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "scratch.abi_regs")

        # 5) Missing required hit on empty run
        mon = AcceptanceContractMonitor(plan)
        with self.assertRaises(ContractFailure) as ctx:
            mon.finalize()
        self.assertEqual(ctx.exception.rule, "contract.missing_hit")

    # ------------------------------------------------------------------
    # Composed image verification, CLI parsing, and fail-closed observer check
    # ------------------------------------------------------------------

    def test_composed_image_stale_bytes_and_unknown_slot_attribution(self) -> None:
        main_img = bytearray(b"\xff" * 393216)
        panel_img = bytes(b"\xff" * 393216)
        lc_code = b"\x54\x70" * 128
        sb_code = b"\x54\x70" * 128
        main_img[LC_CODE_START : LC_CODE_START + len(lc_code)] = lc_code
        main_img[SB_CODE_START : SB_CODE_START + len(sb_code)] = sb_code
        main_img[LC_HANDLERS_BASE : LC_HANDLERS_BASE + 4] = SB_LC_ENTRY.to_bytes(
            4, "big"
        )
        compiled = {
            "lifecycle-bus": {"main": [Region(LC_CODE_START, lc_code, erased=True)]},
            "scratch-bus": {"main": [Region(SB_CODE_START, sb_code, erased=True)]},
        }

        # Happy build with real [lifecycle] patch (scratch-bus slot 0) + test-only overlay in slot 1
        main_img[LC_HANDLERS_BASE + 4 : LC_HANDLERS_BASE + 8] = PROBE_ENTRY.to_bytes(
            4, "big"
        )
        overlay = ContractOverlaySpec(
            name="probe",
            code_ranges=((PROBE_ENTRY, PROBE_END),),
            ram_ranges=((PROBE_RAM_START, PROBE_RAM_END),),
            lifecycle_slot=1,
            lifecycle_entry=PROBE_ENTRY,
            max_scratch_bytes=96,
        )
        plan = build_composed_contract_plan(
            scenario="overlay_ok",
            selected_contracts=("lifecycle-bus", "scratch-bus"),
            patches=("lifecycle-bus", "scratch-bus"),
            main_image=bytes(main_img),
            panel_image=panel_img,
            compiled_by_patch=compiled,
            overlays=(overlay,),
        )
        self.assertIsNotNone(plan)
        assert plan is not None
        self.assertEqual(plan.lifecycle_slots[0], (SB_LC_ENTRY, "scratch-bus"))
        self.assertEqual(plan.lifecycle_slots[1], (PROBE_ENTRY, "probe"))

        # Real [workspace] declarations (swr-plot 52 B owner 4, swr-sweep 64 B owner 5)
        # MUST be derived automatically from patch.toml, while non-workspace clients stay 0.
        ws_img = bytearray(main_img)
        fp_code = b"\x54\x70" * 128
        plot_code = b"\x54\x70" * 128
        sweep_code = b"\x54\x70" * 128
        plot_entry = 0x4B000
        sweep_entry = 0x4C000
        ws_img[FP_EVENT_ENTRY : FP_EVENT_ENTRY + len(fp_code)] = fp_code
        ws_img[plot_entry : plot_entry + len(plot_code)] = plot_code
        ws_img[sweep_entry : sweep_entry + len(sweep_code)] = sweep_code
        ws_img[LC_HANDLERS_BASE + 8 : LC_HANDLERS_BASE + 12] = FP_EVENT_ENTRY.to_bytes(
            4, "big"
        )
        ws_img[LC_HANDLERS_BASE + 20 : LC_HANDLERS_BASE + 24] = plot_entry.to_bytes(
            4, "big"
        )
        ws_img[LC_HANDLERS_BASE + 24 : LC_HANDLERS_BASE + 28] = sweep_entry.to_bytes(
            4, "big"
        )
        ws_compiled = {
            **compiled,
            "function-pages": {"main": [Region(FP_EVENT_ENTRY, fp_code, erased=True)]},
            "swr-plot": {"main": [Region(plot_entry, plot_code, erased=True)]},
            "swr-sweep": {"main": [Region(sweep_entry, sweep_code, erased=True)]},
        }
        ws_plan = build_composed_contract_plan(
            scenario="workspace_limits",
            selected_contracts=("lifecycle-bus", "scratch-bus"),
            patches=(
                "lifecycle-bus",
                "scratch-bus",
                "function-pages",
                "swr-plot",
                "swr-sweep",
            ),
            main_image=bytes(ws_img),
            panel_image=panel_img,
            compiled_by_patch=ws_compiled,
            overlays=(overlay,),
        )
        self.assertIsNotNone(ws_plan)
        assert ws_plan is not None
        self.assertEqual(ws_plan.actors["function-pages"].max_scratch_bytes, 0)
        self.assertIsNone(ws_plan.actors["function-pages"].scratch_owner_id)
        self.assertEqual(ws_plan.actors["swr-plot"].max_scratch_bytes, 52)
        self.assertEqual(ws_plan.actors["swr-plot"].scratch_owner_id, 4)
        self.assertEqual(ws_plan.actors["swr-sweep"].max_scratch_bytes, 64)
        self.assertEqual(ws_plan.actors["swr-sweep"].scratch_owner_id, 5)

        # Counterexample: swr-plot acquiring with wrong owner_id (5 instead of 4) MUST fail!
        ws_mon = AcceptanceContractMonitor(ws_plan)
        wb = _StreamBuilder()
        wb.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        wb.call_sub(SB_LC_ENTRY, lc_event=0)
        wb.ret_sub(SB_LC_ENTRY + 0x10)
        wb.call_sub(PROBE_ENTRY, lc_event=0)
        wb.ret_sub(PROBE_ENTRY + 0x10)
        wb.call_sub(FP_EVENT_ENTRY, lc_event=0)
        wb.ret_sub(FP_EVENT_ENTRY + 0x10)
        wb.call_sub(plot_entry, lc_event=0)
        wb.sb_acquire(plot_entry + 0x10, owner=5, size=52, ttl=5, ret_token=0x105)
        with self.assertRaises(ContractFailure) as ctx:
            ws_mon.feed_all(wb.events)
        self.assertEqual(ctx.exception.rule, "scratch.owner_mismatch")

        # Passing foreground tool callback (swr-plot _plot_tool outside lifecycle dispatch):
        # acquire, inspect, write within [0, 52), return -> revokes grant; second call
        # uses internal helper tail-calling jmp @inspect, then close helper tail-calling jmp @confirm.
        fg_mon = AcceptanceContractMonitor(ws_plan)
        fb = _StreamBuilder()
        # Pass 1: INIT all lifecycle slots (0, 1, 2, 5, 6)
        fb.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            fb.call_sub(entry, lc_event=0)
            fb.ret_sub(entry + 0x10)
        fb.wrapper_exit()

        # Pass 2: Inside stock scheduler, function-pages calls _plot_tool (foreground tool callback!)
        fb.emit(
            "call",
            pc=HOOK_ADDR,
            addr=LC_CODE_START + 0x10,
            value=HOOK_CONT_ADDR,
            sp=INIT_SP - 4,
        )
        fb.emit(
            "call",
            pc=LC_CODE_START + 0x18,
            addr=SCHED_STUB_ADDR,
            value=LC_CODE_START + 0x1C,
            sp=INIT_SP - 8,
        )
        # function-pages calls swr-plot _plot_tool (0x4B000)
        fb.emit(
            "call",
            pc=FP_EVENT_ENTRY + 0x80,
            addr=plot_entry,
            value=FP_EVENT_ENTRY + 0x84,
            sp=INIT_SP - 20,
        )
        # _plot_tool calls _sb_acquire(owner=4, size=52, ttl=30000)
        fb.sb_acquire(plot_entry + 0x20, owner=4, size=52, ttl=30000, ret_token=0x104)
        # _plot_tool calls _sb_inspect(0x104) -> grants [0, 52) strictly to this invocation
        fb.sb_inspect(
            plot_entry + 0x30,
            token=0x104,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        # _plot_tool writes payload+44 (within [0, 52)) and grid buffer outside own RAM
        fb.emit(
            "data_write",
            pc=plot_entry + 0x40,
            addr=SB_PAYLOAD_START + 44,
            value=0x1C20,
            width=2,
            sp=INIT_SP - 20,
        )
        fb.emit(
            "data_write",
            pc=plot_entry + 0x44,
            addr=0xFF2601,
            value=10,
            width=1,
            sp=INIT_SP - 20,
        )
        # _plot_tool returns -> invocation-local inspect grant revoked!
        fb.emit(
            "return",
            pc=plot_entry + 0x50,
            addr=FP_EVENT_ENTRY + 0x84,
            sp=INIT_SP - 16,
        )
        # function-pages _fp_key returns to key-bus while stock_sched is still active!
        fb.emit(
            "return",
            pc=FP_EVENT_ENTRY + 0x90,
            addr=0x41980,
            sp=INIT_SP - 12,
        )
        # Second _plot_tool invocation: calls internal helper which tail-calls jmp @confirm after finish+inspect+wipe
        fb.emit(
            "call",
            pc=FP_EVENT_ENTRY + 0x88,
            addr=plot_entry,
            value=FP_EVENT_ENTRY + 0x8C,
            sp=INIT_SP - 20,
        )
        # Internal helper call (bsr plot_lease_close)
        fb.emit(
            "call",
            pc=plot_entry + 0x60,
            addr=plot_entry + 0xC0,
            value=plot_entry + 0x64,
            sp=INIT_SP - 24,
        )
        fb.sb_finish(plot_entry + 0xC8, token=0x104, reason=0, ret_ok=1)
        fb.sb_inspect(
            plot_entry + 0xD0,
            token=0x104,
            ret_phase=3,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        # Zero-wipe payload+0..4 during CLEANUP
        fb.emit(
            "data_write",
            pc=plot_entry + 0xD8,
            addr=SB_PAYLOAD_START,
            value=0,
            width=4,
            sp=INIT_SP - 24,
        )
        # Tail-call jmp @_sb_confirm -> returns directly to plot_entry + 0x64!
        fb.emit(
            "jump",
            pc=plot_entry + 0xE0,
            addr=SB_CONFIRM_ENTRY,
            sp=INIT_SP - 24,
            er=(0x104, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        fb.emit(
            "return",
            pc=SB_CODE_START + 0xC0,
            addr=plot_entry + 0x64,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # Return from _plot_tool
        fb.emit(
            "return",
            pc=plot_entry + 0x70,
            addr=FP_EVENT_ENTRY + 0x8C,
            sp=INIT_SP - 16,
        )
        # Return from stock_sched, read pulse=0, exit wrapper
        fb.emit(
            "return",
            pc=SCHED_STUB_ADDR + 0x20,
            addr=LC_CODE_START + 0x1C,
            sp=INIT_SP - 4,
            er=POST_ER,
            ccr=POST_CCR,
        )
        fb.emit(
            "data_read",
            pc=LC_CODE_START + 0x24,
            addr=DIAL_MOTION_FLAGS,
            value=0,
            width=1,
            sp=INIT_SP - 4,
        )
        fb.wrapper_exit()
        fg_mon.feed_all(fb.events)
        fg_mon.finalize()

        # Counterexample: re-entering _plot_tool after return without re-inspecting MUST fail scratch.inspect_required!
        fg_bad = AcceptanceContractMonitor(ws_plan)
        fb2 = _StreamBuilder()
        fb2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            fb2.call_sub(entry, lc_event=0)
            fb2.ret_sub(entry + 0x10)
        fb2.wrapper_exit()
        # First _plot_tool call acquires & inspects, then returns
        fb2.emit(
            "call",
            pc=FP_EVENT_ENTRY + 0x80,
            addr=plot_entry,
            value=FP_EVENT_ENTRY + 0x84,
            sp=INIT_SP - 20,
        )
        fb2.sb_acquire(plot_entry + 0x20, owner=4, size=52, ttl=30000, ret_token=0x104)
        fb2.sb_inspect(
            plot_entry + 0x30,
            token=0x104,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        fb2.emit(
            "return",
            pc=plot_entry + 0x50,
            addr=FP_EVENT_ENTRY + 0x84,
            sp=INIT_SP - 16,
        )
        # Second _plot_tool call skips _sb_inspect and tries to write payload -> MUST FAIL!
        fb2.emit(
            "call",
            pc=FP_EVENT_ENTRY + 0x88,
            addr=plot_entry,
            value=FP_EVENT_ENTRY + 0x8C,
            sp=INIT_SP - 20,
        )
        fb2.emit(
            "data_write",
            pc=plot_entry + 0x40,
            addr=SB_PAYLOAD_START,
            value=0x55,
            width=1,
            sp=INIT_SP - 20,
        )
        with self.assertRaises(ContractFailure) as ctx:
            fg_bad.feed_all(fb2.events)
        self.assertEqual(ctx.exception.rule, "scratch.inspect_required")

        # Passing: swr-plot TICK calls swr_sample (0x48600) and swr-sweep TICK calls tx_call (0x42504)
        # while holding an inspected lease; neither external service inherits scratch access.
        svc_mon = AcceptanceContractMonitor(ws_plan)
        sb = _StreamBuilder()
        sb.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            sb.call_sub(entry, lc_event=0)
            sb.ret_sub(entry + 0x10)
        sb.wrapper_exit()
        # Pass 2: TICK (pulse=1)
        sb.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        sb.call_sub(SB_LC_ENTRY, lc_event=1)
        sb.ret_sub(SB_LC_ENTRY + 0x10)
        sb.call_sub(PROBE_ENTRY, lc_event=1)
        sb.ret_sub(PROBE_ENTRY + 0x10)
        sb.call_sub(FP_EVENT_ENTRY, lc_event=1)
        sb.ret_sub(FP_EVENT_ENTRY + 0x10)
        # swr-plot TICK: acquires, inspects, calls swr_sample (0x48600), then writes payload
        sb.call_sub(plot_entry, lc_event=1)
        sb.sb_acquire(plot_entry + 0x10, owner=4, size=52, ttl=10, ret_token=0x104)
        sb.sb_inspect(
            plot_entry + 0x20,
            token=0x104,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        sb.emit(
            "call",
            pc=plot_entry + 0x30,
            addr=0x048600,
            value=plot_entry + 0x34,
            sp=INIT_SP - 46,
        )
        sb.emit(
            "return",
            pc=0x048640,
            addr=plot_entry + 0x34,
            sp=INIT_SP - 42,
        )
        sb.emit(
            "data_write",
            pc=plot_entry + 0x38,
            addr=SB_PAYLOAD_START + 10,
            value=15,
            width=1,
            sp=INIT_SP - 42,
        )
        sb.ret_sub(plot_entry + 0x40)
        # swr-sweep TICK: select stock TX ranges and call TX Bus.
        sb.call_sub(sweep_entry, lc_event=1)
        sb.emit(
            "call",
            pc=sweep_entry + 0x10,
            addr=0x026C8A,
            value=sweep_entry + 0x14,
            sp=INIT_SP - 46,
        )
        sb.emit(
            "return",
            pc=0x026CE6,
            addr=sweep_entry + 0x14,
            sp=INIT_SP - 42,
        )
        sb.emit(
            "call",
            pc=sweep_entry + 0x20,
            addr=0x042504,
            value=sweep_entry + 0x24,
            sp=INIT_SP - 46,
        )
        sb.emit(
            "return",
            pc=0x042580,
            addr=sweep_entry + 0x24,
            sp=INIT_SP - 42,
        )
        sb.ret_sub(sweep_entry + 0x30)
        sb.wrapper_exit()
        svc_mon.feed_all(sb.events)
        svc_mon.finalize()

        # Counterexample: external service (swr_sample) MUST NOT inherit caller's scratch inspect!
        svc_bad = AcceptanceContractMonitor(ws_plan)
        sb2 = _StreamBuilder()
        sb2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            sb2.call_sub(entry, lc_event=0)
            sb2.ret_sub(entry + 0x10)
        sb2.wrapper_exit()
        sb2.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        sb2.call_sub(SB_LC_ENTRY, lc_event=1)
        sb2.ret_sub(SB_LC_ENTRY + 0x10)
        sb2.call_sub(PROBE_ENTRY, lc_event=1)
        sb2.ret_sub(PROBE_ENTRY + 0x10)
        sb2.call_sub(FP_EVENT_ENTRY, lc_event=1)
        sb2.ret_sub(FP_EVENT_ENTRY + 0x10)
        sb2.call_sub(plot_entry, lc_event=1)
        sb2.sb_acquire(plot_entry + 0x10, owner=4, size=52, ttl=10, ret_token=0x104)
        sb2.sb_inspect(
            plot_entry + 0x20,
            token=0x104,
            ret_phase=2,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=0,
        )
        sb2.emit(
            "call",
            pc=plot_entry + 0x30,
            addr=0x048600,
            value=plot_entry + 0x34,
            sp=INIT_SP - 46,
        )
        sb2.emit(
            "data_write",
            pc=0x048610,
            addr=SB_PAYLOAD_START,
            value=1,
            width=1,
            sp=INIT_SP - 46,
        )
        with self.assertRaises(ContractFailure) as ctx:
            svc_bad.feed_all(sb2.events)
        self.assertEqual(ctx.exception.rule, "scratch.revoked")

        # Counterexample: CANCEL subscriber tail-jumping jmp @_sb_acquire MUST fail scratch.teardown_limit!
        tail_bad = AcceptanceContractMonitor(_make_plan(include_fp=False))
        tb = _StreamBuilder()
        tb.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        tb.call_sub(SB_LC_ENTRY, lc_event=0)
        tb.ret_sub(SB_LC_ENTRY + 0x10)
        tb.call_sub(PROBE_ENTRY, lc_event=0)
        tb.ret_sub(PROBE_ENTRY + 0x10)
        tb.wrapper_exit()
        # Request deferred cancel(reason=1)
        tb.lc_cancel(0x010000, reason=1)
        # Pass 2: CANCEL(1) dispatched; slot 1 tail-jumps to _sb_acquire -> MUST fail!
        tb.wrapper_enter_and_stock_sched(write_init=False, pulse_val=0)
        tb.call_sub(SB_LC_ENTRY, lc_event=2, lc_reason=1)
        tb.ret_sub(SB_LC_ENTRY + 0x10)
        tb.call_sub(PROBE_ENTRY, lc_event=2, lc_reason=1)
        tb.emit(
            "jump",
            pc=PROBE_ENTRY + 0x10,
            addr=SB_ACQUIRE_ENTRY,
            sp=INIT_SP - 42,
            er=(1, 8, 5, 0, 0x44, 0x55, 0x66),
        )
        for off in range(0, 96, 4):
            tb.emit(
                "data_write",
                pc=SB_CODE_START + 0x40,
                addr=SB_PAYLOAD_START + off,
                value=0,
                width=4,
                sp=INIT_SP - 42,
            )
        tb.emit(
            "return",
            pc=SB_CODE_START + 0x90,
            addr=LC_DISPATCH_PC + 4,
            sp=INIT_SP - 38,
            er=(0x101, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            tail_bad.feed_all(tb.events)
        self.assertEqual(ctx.exception.rule, "scratch.teardown_limit")

        # Passing + counterexample: swr-sweep phase-3 CLEANUP recovery may write restored
        # original frequency at payload+52..55 and VFO A FREQ, but writing non-zero to
        # payload+0 during CLEANUP MUST still fail scratch.teardown_limit!
        sw_rec_mon = AcceptanceContractMonitor(ws_plan)
        sr = _StreamBuilder()
        sr.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            sr.call_sub(entry, lc_event=0)
            sr.ret_sub(entry + 0x10)
        sr.wrapper_exit()
        # Pass 2: swr-sweep acquires 64 B with ttl=1 in TICK
        sr.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        for entry in (SB_LC_ENTRY, PROBE_ENTRY, FP_EVENT_ENTRY, plot_entry):
            sr.call_sub(entry, lc_event=1)
            sr.ret_sub(entry + 0x10)
        sr.call_sub(sweep_entry, lc_event=1)
        sr.sb_acquire(sweep_entry + 0x10, owner=5, size=64, ttl=1, ret_token=0x105)
        sr.ret_sub(sweep_entry + 0x20)
        sr.wrapper_exit()
        # Pass 3: slot 0 TICK expires TTL -> phase 3 (CLEANUP, reason 255); swr-sweep inspects
        # in phase 3 and writes restored freq at payload+52..55 + VFO A FREQ (0xFF2114) -> ALLOWED!
        sr.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        for entry in (SB_LC_ENTRY, PROBE_ENTRY, FP_EVENT_ENTRY, plot_entry):
            sr.call_sub(entry, lc_event=1)
            sr.ret_sub(entry + 0x10)
        sr.call_sub(sweep_entry, lc_event=1)
        sr.sb_inspect(
            sweep_entry + 0x10,
            token=0x105,
            ret_phase=3,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=255,
        )
        sr.emit(
            "data_write",
            pc=sweep_entry + 0x20,
            addr=SB_PAYLOAD_START + 52,
            value=7074000,
            width=4,
            sp=INIT_SP - 42,
        )
        sr.emit(
            "data_write",
            pc=sweep_entry + 0x24,
            addr=0xFF2114,
            value=7074000,
            width=4,
            sp=INIT_SP - 42,
        )
        sr.ret_sub(sweep_entry + 0x30)
        sr.wrapper_exit()
        sw_rec_mon.feed_all(sr.events)
        sw_rec_mon.finalize()

        # Counterexample: non-zero write at payload+0 during phase-3 CLEANUP still fails!
        sw_rec_bad = AcceptanceContractMonitor(ws_plan)
        sr2 = _StreamBuilder()
        sr2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        for entry in (
            SB_LC_ENTRY,
            PROBE_ENTRY,
            FP_EVENT_ENTRY,
            plot_entry,
            sweep_entry,
        ):
            sr2.call_sub(entry, lc_event=0)
            sr2.ret_sub(entry + 0x10)
        sr2.wrapper_exit()
        sr2.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        for entry in (SB_LC_ENTRY, PROBE_ENTRY, FP_EVENT_ENTRY, plot_entry):
            sr2.call_sub(entry, lc_event=1)
            sr2.ret_sub(entry + 0x10)
        sr2.call_sub(sweep_entry, lc_event=1)
        sr2.sb_acquire(sweep_entry + 0x10, owner=5, size=64, ttl=1, ret_token=0x105)
        sr2.ret_sub(sweep_entry + 0x20)
        sr2.wrapper_exit()
        sr2.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        for entry in (SB_LC_ENTRY, PROBE_ENTRY, FP_EVENT_ENTRY, plot_entry):
            sr2.call_sub(entry, lc_event=1)
            sr2.ret_sub(entry + 0x10)
        sr2.call_sub(sweep_entry, lc_event=1)
        sr2.sb_inspect(
            sweep_entry + 0x10,
            token=0x105,
            ret_phase=3,
            ret_ptr=SB_PAYLOAD_START,
            ret_reason=255,
        )
        sr2.emit(
            "data_write",
            pc=sweep_entry + 0x20,
            addr=SB_PAYLOAD_START,
            value=0x12,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            sw_rec_bad.feed_all(sr2.events)
        self.assertEqual(ctx.exception.rule, "scratch.teardown_limit")

        # Unattributed slot pointer MUST fail with exec.unknown_actor
        with self.assertRaises(ContractFailure) as ctx:
            build_composed_contract_plan(
                scenario="overlay_missing",
                selected_contracts=("lifecycle-bus",),
                patches=("lifecycle-bus",),
                main_image=bytes(main_img),
                panel_image=panel_img,
                compiled_by_patch=compiled,
                overlays=(),
            )
        self.assertEqual(ctx.exception.rule, "exec.unknown_actor")

        # Stale/mismatched composed image bytes MUST fail with image.stale_or_mismatch
        bad_main = bytearray(main_img)
        bad_main[LC_CODE_START] ^= 0xFF
        with self.assertRaises(ContractFailure) as ctx:
            build_composed_contract_plan(
                scenario="stale_image",
                selected_contracts=("lifecycle-bus",),
                patches=("lifecycle-bus",),
                main_image=bytes(bad_main),
                panel_image=panel_img,
                compiled_by_patch=compiled,
                overlays=(overlay,),
            )
        self.assertEqual(ctx.exception.rule, "image.stale_or_mismatch")

    def test_cli_contract_parsing_and_observer_fail_closed(self) -> None:
        self.assertEqual(parse_assert_contracts(None), ())
        self.assertEqual(
            parse_assert_contracts([]), ("lifecycle-bus", "scratch-bus", "key-bus")
        )
        self.assertEqual(
            parse_assert_contracts(["lifecycle-bus,scratch-bus"]),
            ("lifecycle-bus", "scratch-bus"),
        )
        self.assertEqual(parse_assert_contracts(["key-bus"]), ("key-bus",))
        with self.assertRaises(ValueError):
            parse_assert_contracts(["nonexistent-bus"])

        # Missing observer API on RadioSim MUST fail closed (no silent fallback)
        class _OldRadioSim:
            pass

        class _OldMod:
            RadioSim = _OldRadioSim

        with self.assertRaises(ContractFailure) as ctx:
            verify_radiosim_observer_support(_OldMod)
        self.assertEqual(ctx.exception.rule, "observer.unsupported")

        # Mismatched ABI version MUST fail closed
        class _BadAbiSim:
            def enable_observer(self, *args, **kwargs): ...
            def drain_observer_events(self): ...
            def observer_status(self): ...

        class _BadAbiMod:
            RadioSim = _BadAbiSim
            OBS_ABI_VERSION = OBSERVER_ABI_VERSION + 99

        with self.assertRaises(ContractFailure) as ctx:
            verify_radiosim_observer_support(_BadAbiMod)
        self.assertEqual(ctx.exception.rule, "observer.unsupported")

    def test_observed_radiosim_wrapper_chunks_drains_and_handles_restore(self) -> None:
        """ObservedRadioSim attaches before step 0, drains every chunk, and finalizes before restore."""

        class _MockObsError(RuntimeError):
            pass

        class _MockSim:
            def __init__(self, main: bytes, panel: bytes) -> None:
                self.main = main
                self.panel = panel
                self.enabled = False
                self.step_calls: list[int] = []
                self.restored = False
                self._queue: list[FakeObsEvent] = []
                self._next_step_batches: list[list[FakeObsEvent]] = []
                # Match real RadioSim.__init__, which calls self.reset() before returning!
                self.reset()

            def enable_observer(
                self, rules, *, max_events=65536, observe_fram=False
            ) -> None:
                assert not self.step_calls, "observer must attach before any execution"
                self.enabled = True
                self.rules = rules
                self.observe_fram = observe_fram

            def disable_observer(self) -> None:
                self.enabled = False

            def observer_status(self):
                return type(
                    "St", (), {"dropped": 1, "capacity": 64, "total_matched": 65}
                )()

            def drain_observer_events(self):
                out = list(self._queue)
                self._queue.clear()
                return out

            def step_ms(self, ms: int) -> None:
                self.step_calls.append(ms)
                if self._next_step_batches:
                    self._queue.extend(self._next_step_batches.pop(0))

            def reset(self) -> None:
                pass

            def power_cycle(self, *, seed_power_on: bool = True) -> None:
                pass

            def restore(self, snap: bytes) -> None:
                assert not self.enabled, "restore must disable observer first"
                self.restored = True

        class _MockMod:
            RadioSim = _MockSim
            SimObserverError = _MockObsError
            OBS_ABI_VERSION = OBSERVER_ABI_VERSION
            OBS_BOARD_MAIN = 1
            OBS_WATCH_READ = 1
            OBS_WATCH_WRITE = 2
            OBS_WATCH_DEST = 0x10
            OBS_WATCH_ORIGIN = 0x20
            OBS_WATCH_CONTROL = 0x40

            @staticmethod
            def ObsRule(board, flags, lo=0, hi=0):
                return (board, flags, lo, hi)

        plan = _make_plan(include_fp=False)
        mon = AcceptanceContractMonitor(plan)
        sim = create_observed_sim(
            _MockMod, b"\xff" * 16, b"\xff" * 16, plan, mon, step_chunk_ms=100
        )
        self.assertTrue(sim.enabled)
        self.assertTrue(sim.observe_fram)

        # Queue a valid INIT pass and step 250ms -> chunked into 100, 100, 50
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit()
        sim._queue.extend(b.events)
        sim.step_ms(250)
        self.assertEqual(sim.step_calls, [100, 100, 50])

        # Direct restore() during an observed session MUST fail closed (observer.restore_rejected)
        with self.assertRaises(ContractFailure) as ctx:
            sim.restore(b"mid-test-snap")
        self.assertEqual(ctx.exception.rule, "observer.restore_rejected")
        self.assertTrue(sim.enabled)
        self.assertFalse(sim.restored)

        # Explicit baseline parity handoff finalizes contracts first, then disables observer cleanly
        sim.finish_observation_and_restore_baseline(b"stock-snap")
        self.assertFalse(sim.enabled)
        self.assertTrue(sim.restored)
        self.assertEqual(sim.finalize_contracts().lifecycle_inits, 1)

        # Quiescing mid-wrapper boundary: step stops inside wrapper, finalize steps 1 ms to complete it
        mon2 = AcceptanceContractMonitor(plan)
        sim2 = create_observed_sim(
            _MockMod, b"\xff" * 16, b"\xff" * 16, plan, mon2, step_chunk_ms=100
        )
        b2 = _StreamBuilder()
        b2.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b2.call_sub(SB_LC_ENTRY, lc_event=0)
        b2.ret_sub(SB_LC_ENTRY + 0x10)
        b2.call_sub(PROBE_ENTRY, lc_event=0)
        b2.ret_sub(PROBE_ENTRY + 0x10)
        split = len(b2.events)
        b2.wrapper_exit()
        sim2._next_step_batches = [b2.events[:split], b2.events[split:]]
        sim2.step_ms(50)
        self.assertTrue(mon2.has_active_frames())
        stats2 = sim2.finalize_contracts()
        self.assertEqual(stats2.lifecycle_inits, 1)
        self.assertEqual(sim2.step_calls, [50, 1])

        # Genuinely hung invocation still fails exec.incomplete_run after bounded 20 ms allowance
        mon3 = AcceptanceContractMonitor(plan)
        sim3 = create_observed_sim(
            _MockMod, b"\xff" * 16, b"\xff" * 16, plan, mon3, step_chunk_ms=100
        )
        b3 = _StreamBuilder()
        b3.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        sim3._next_step_batches = [b3.events]
        sim3.step_ms(10)
        with self.assertRaises(ContractFailure) as ctx:
            sim3.finalize_contracts()
        self.assertEqual(ctx.exception.rule, "exec.incomplete_run")

        # Phase-locked step_ms(1): the in-flight pass returns cleanly mid-step, then a new
        # pass immediately enters before the 1 ms slice ends. Finalize must stop at the
        # clean zero-frame return boundary instead of aliasing for 20 ms into incomplete_run.
        mon4 = AcceptanceContractMonitor(plan)
        sim4 = create_observed_sim(
            _MockMod, b"\xff" * 16, b"\xff" * 16, plan, mon4, step_chunk_ms=100
        )
        b4 = _StreamBuilder()
        b4.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b4.call_sub(SB_LC_ENTRY, lc_event=0)
        b4.ret_sub(SB_LC_ENTRY + 0x10)
        b4.call_sub(PROBE_ENTRY, lc_event=0)
        b4.ret_sub(PROBE_ENTRY + 0x10)
        split4 = len(b4.events)
        b4.wrapper_exit()
        # Next pass starts in the same 1 ms step and is still inside stock_sched at step end!
        b4.emit(
            "call",
            pc=HOOK_ADDR,
            addr=LC_SCHED_ENTRY,
            value=HOOK_CONT_ADDR,
            sp=INIT_SP - 4,
            er=POST_ER,
        )
        b4.emit(
            "call",
            pc=LC_SCHED_ENTRY + 2,
            addr=SCHED_STUB_ADDR,
            value=LC_SCHED_ENTRY + 6,
            sp=INIT_SP - 8,
            er=POST_ER,
        )
        sim4._next_step_batches = [b4.events[:split4], b4.events[split4:]]
        sim4.step_ms(50)
        self.assertTrue(mon4.has_active_frames())
        stats4 = sim4.finalize_contracts()
        self.assertEqual(stats4.lifecycle_inits, 1)
        self.assertEqual(sim4.step_calls, [50, 1])
        self.assertFalse(sim4.enabled)

    def test_named_exception_dataclass_matching(self) -> None:
        exc = ContractException(
            id="demo.exc",
            actor="probe",
            entry_or_phase="TICK",
            access_kind="data_write",
            lo=0xFF2000,
            hi=0xFF2002,
            value_exact=0,
            rationale="demo",
            test_ref="self",
        )
        self.assertTrue(
            exc.matches_mem(
                actor="probe",
                phase="TICK",
                kind="data_write",
                addr=0xFF2000,
                width=2,
                value=0,
            )
        )
        self.assertFalse(
            exc.matches_mem(
                actor="probe",
                phase="INIT",
                kind="data_write",
                addr=0xFF2000,
                width=2,
                value=0,
            )
        )
        self.assertFalse(
            exc.matches_mem(
                actor="probe",
                phase="TICK",
                kind="data_write",
                addr=0xFF2000,
                width=2,
                value=1,
            )
        )

    # ------------------------------------------------------------------
    # Key-bus 1.0/1.1 acceptance contracts (passing + counterexamples)
    # ------------------------------------------------------------------

    @staticmethod
    def _build_keybus_composed_image(
        *,
        include_kbt1: bool = True,
        include_v11_hooks: bool = True,
        include_modal_slot0: bool = False,
        version_override: str | None = None,
    ) -> tuple[ComposedContractPlan, dict[str, int]]:
        """Build a realistic composed MAIN image with key-bus + function-pages + shift-multi + profiles."""
        main_img = bytearray(b"\xff" * 393216)
        panel_img = bytes(b"\xff" * 393216)

        kb_base = 0x041900
        kb_code = b"\x54\x70" * 512  # 0x41900..0x41D00
        main_img[kb_base : kb_base + len(kb_code)] = kb_code
        if include_kbt1:
            main_img[KB_KBT1_START : KB_KBT1_START + 4] = KB_KBT1_MAGIC

        entries = {
            "turn": kb_base + 0x00,
            "repeat": kb_base + 0x20,
            "final": kb_base + 0x40,
            "press": kb_base + 0x60,
            "short_release": kb_base + 0x80,
            "long_hold": kb_base + 0xA0,
            "multi_press": kb_base + 0xC0,
            "f_preview": kb_base + 0xE0,
            "kb_modal_helper": kb_base + 0x100,
            "kb_slot_helper": kb_base + 0x120,
            "fp_key": 0x049100,
            "fp_turn": 0x049180,
            "sm_press": 0x041240,
            "sm_short_rel": 0x041280,
            "sm_long_hold": 0x041280,
            "sm_f_chord": 0x0412C0,
            "sm_f_preview": 0x041300,
            "sm_ensure_loaded": 0x041340,
            "pr_tool": 0x041E00,
            "old_modal0": 0x045000,
        }

        kb_regions = [Region(kb_base, kb_code, erased=True)]
        if include_kbt1:
            kb_regions.append(Region(KB_KBT1_START, KB_KBT1_MAGIC, erased=True))
        for hook_name, (hook_addr, is_jsr, _, _, v11_only) in KB_HOOK_SPECS.items():
            if v11_only and not include_v11_hooks:
                continue
            op = 0x5E if is_jsr else 0x5A
            hook_bytes = bytes([op]) + entries[hook_name].to_bytes(3, "big")
            main_img[hook_addr : hook_addr + 4] = hook_bytes
            kb_regions.append(Region(hook_addr, hook_bytes))

        fp_code = b"\x54\x70" * 256  # 0x49020..0x49220
        main_img[0x049020 : 0x049020 + len(fp_code)] = fp_code
        main_img[0x0402B0:0x0402B4] = entries["fp_key"].to_bytes(4, "big")
        main_img[0x0402C0:0x0402C4] = entries["fp_turn"].to_bytes(4, "big")

        sm_code = b"\x54\x70" * 256  # 0x41200..0x41400
        main_img[0x041200 : 0x041200 + len(sm_code)] = sm_code
        main_img[0x040004:0x040008] = entries["sm_press"].to_bytes(4, "big")
        main_img[0x040084:0x040088] = entries["sm_short_rel"].to_bytes(4, "big")
        main_img[0x040104:0x040108] = entries["sm_long_hold"].to_bytes(4, "big")
        main_img[0x040200:0x040204] = entries["sm_f_chord"].to_bytes(4, "big")
        main_img[0x040288:0x04028C] = entries["sm_f_preview"].to_bytes(4, "big")

        pr_code = b"\x54\x70" * 128  # 0x41E00..0x41F00
        main_img[0x041E00 : 0x041E00 + len(pr_code)] = pr_code

        overlays: list[ContractOverlaySpec] = []
        if include_modal_slot0:
            main_img[0x0402A0:0x0402A4] = entries["old_modal0"].to_bytes(4, "big")
            overlays.append(
                ContractOverlaySpec(
                    name="legacy-modal",
                    code_ranges=((0x045000, 0x045100),),
                )
            )

        compiled = {
            "key-bus": {"main": kb_regions},
            "function-pages": {"main": [Region(0x049020, fp_code, erased=True)]},
            "shift-multi": {"main": [Region(0x041200, sm_code, erased=True)]},
            "profiles": {"main": [Region(0x041E00, pr_code, erased=True)]},
        }
        plan = build_composed_contract_plan(
            scenario="keybus_unit",
            selected_contracts=("key-bus",),
            patches=("key-bus", "function-pages", "shift-multi", "profiles"),
            main_image=bytes(main_img),
            panel_image=panel_img,
            compiled_by_patch=compiled,
            overlays=tuple(overlays),
            keybus_version_override=version_override,
        )
        assert plan is not None
        return plan, entries

    def test_keybus_version_and_linked_slot_derivation(self) -> None:
        # v1.1 derives all 8 hooks, 8 tables, KBT1 stripped from executable code, profiles in auxiliary_actors
        plan, entries = self._build_keybus_composed_image()
        assert plan.keybus is not None
        self.assertTrue(plan.keybus.is_v11)
        self.assertTrue(plan.keybus.has_kbt1)
        self.assertEqual(len(plan.keybus.hooks), 8)
        self.assertEqual(
            plan.keybus.tables["modal_key"][4], (entries["fp_key"], "function-pages")
        )
        self.assertEqual(
            plan.keybus.tables["turn"][0], (entries["fp_turn"], "function-pages")
        )
        self.assertEqual(
            plan.keybus.tables["f_preview"][2], (entries["sm_f_preview"], "shift-multi")
        )
        self.assertFalse(plan.actors["key-bus"].contains_pc(KB_KBT1_START))
        self.assertIn("profiles", plan.auxiliary_actors)

        # v1.0 derives only the 5 base hooks & 7 base tables (no turn/repeat/final, no KBT1 required)
        plan_v10, _ = self._build_keybus_composed_image(
            include_kbt1=False,
            include_v11_hooks=False,
            version_override="1.0.0",
        )
        assert plan_v10.keybus is not None
        self.assertFalse(plan_v10.keybus.is_v11)
        self.assertEqual(
            set(plan_v10.keybus.hooks.keys()),
            {"press", "short_release", "long_hold", "multi_press", "f_preview"},
        )
        self.assertNotIn("turn", plan_v10.keybus.tables)

        # Counterexample: v1.1 missing KBT1 marker MUST fail image.stale_or_mismatch
        with self.assertRaises(ContractFailure) as ctx:
            self._build_keybus_composed_image(include_kbt1=False)
        self.assertEqual(ctx.exception.rule, "image.stale_or_mismatch")

        # Counterexample: slot pointing into KBT1 (0x041DFC) MUST fail keybus.kbt1_is_data
        main_img = bytearray(b"\xff" * 393216)
        kb_code = b"\x54\x70" * 512
        main_img[0x041900 : 0x041900 + len(kb_code)] = kb_code
        main_img[KB_KBT1_START : KB_KBT1_START + 4] = KB_KBT1_MAGIC
        kb_regions = [
            Region(0x041900, kb_code, erased=True),
            Region(KB_KBT1_START, KB_KBT1_MAGIC, erased=True),
        ]
        for idx, (hook_addr, is_jsr, _, _, _) in enumerate(KB_HOOK_SPECS.values()):
            op = 0x5E if is_jsr else 0x5A
            hb = bytes([op]) + (0x041900 + idx * 0x20).to_bytes(3, "big")
            main_img[hook_addr : hook_addr + 4] = hb
            kb_regions.append(Region(hook_addr, hb))
        main_img[0x0402A0:0x0402A4] = KB_KBT1_START.to_bytes(4, "big")
        with self.assertRaises(ContractFailure) as ctx:
            build_composed_contract_plan(
                scenario="kbt1_slot_ptr",
                selected_contracts=("key-bus",),
                patches=("key-bus",),
                main_image=bytes(main_img),
                panel_image=b"\xff" * 393216,
                compiled_by_patch={"key-bus": {"main": kb_regions}},
            )
        self.assertEqual(ctx.exception.rule, "keybus.kbt1_is_data")

        # Counterexample: unattributed slot pointer MUST fail exec.unknown_actor
        main_img[0x0402A0:0x0402A4] = (0x047700).to_bytes(4, "big")
        with self.assertRaises(ContractFailure) as ctx:
            build_composed_contract_plan(
                scenario="unknown_kb_slot",
                selected_contracts=("key-bus",),
                patches=("key-bus",),
                main_image=bytes(main_img),
                panel_image=b"\xff" * 393216,
                compiled_by_patch={"key-bus": {"main": kb_regions}},
            )
        self.assertEqual(ctx.exception.rule, "exec.unknown_actor")

        # Counterexample: empty run with key-bus selected MUST fail contract.missing_hit
        mon_empty = AcceptanceContractMonitor(plan)
        with self.assertRaises(ContractFailure) as ctx:
            mon_empty.finalize()
        self.assertEqual(ctx.exception.rule, "contract.missing_hit")

    def test_keybus_modal_priority_fallback_suppression_and_ram_owner(self) -> None:
        plan, e = self._build_keybus_composed_image()
        er_save = (0x10, 0x20, 0x30, 0x40, 0x44, 0x55, 0x66)

        # Passing: modal->perkey->stock fallback; modal consume stops scan;
        # short_release consume sets suppress flag; [F] peek-and-cancel; [F] 2s hold extension;
        # cold-boot main_ram_clear zeroing 0xFF9016.
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        # Cold-boot zero clear of kb_f_hold_flags (0xFF9016)
        b.emit(
            "data_write",
            pc=MAIN_RAM_CLEAR_START + 8,
            addr=KB_RAM_START,
            value=0,
            width=1,
            sp=INIT_SP,
        )
        # 1) press(key=1): modal[4] returns 0 -> press[1] returns 0 -> stock 0x00D23C
        b.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["kb_modal_helper"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["kb_modal_helper"] + 8,
            addr=e["fp_key"],
            value=e["kb_modal_helper"] + 12,
            sp=INIT_SP - 28,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["kb_modal_helper"] + 12,
            sp=INIT_SP - 24,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["kb_modal_helper"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["press"] + 16,
            addr=e["sm_press"],
            value=e["press"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["sm_press"] + 16,
            addr=e["press"] + 20,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit("jump", pc=e["press"] + 24, addr=0x00D23C, sp=INIT_SP - 4, er=er_save)

        # 2) press(key=1): modal[4] returns 1 -> consumes, skips press[1] and stock!
        b.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit("return", pc=e["press"] + 28, addr=0x00CE90, sp=INIT_SP, er=er_save)

        # 3) short_release(key=1): modal[4]=0 -> short_release[1]=1 -> sets key_event_flags bit 0 -> rts
        b.emit(
            "call",
            pc=0x00CFA2,
            addr=e["short_release"],
            value=0x00CFA6,
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=e["short_release"] + 8,
            addr=e["fp_key"],
            value=e["short_release"] + 12,
            sp=INIT_SP - 24,
            er=(0x0101, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["short_release"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["short_release"] + 16,
            addr=e["sm_short_rel"],
            value=e["short_release"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # shift-multi _sm_menu_exit calls stock key_press_dispatch (0x00D23C), which saves stock Menu to FRAM
        b.emit(
            "call",
            pc=e["sm_short_rel"] + 8,
            addr=0x00D23C,
            value=e["sm_short_rel"] + 12,
            sp=INIT_SP - 28,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "fram_wren",
            board="fram",
            pc=0x003946,
            addr=0x0000,
            value=0x0E,
            initiator_pc=0x003946,
        )
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003960,
            addr=0x0120,
            value=0x01,
            initiator_pc=0x003960,
        )
        b.emit(
            "return",
            pc=0x00D280,
            addr=e["sm_short_rel"] + 12,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["sm_short_rel"] + 16,
            addr=e["short_release"] + 20,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "data_write",
            pc=e["short_release"] + 22,
            addr=KB_KEY_EVENT_FLAGS,
            value=0x01,
            width=1,
            sp=INIT_SP - 20,
        )
        b.emit(
            "return",
            pc=e["short_release"] + 28,
            addr=0x00CFA6,
            sp=INIT_SP,
            er=er_save,
        )

        # 4) Built-in [F] peek-and-cancel on short_release
        b.emit(
            "call",
            pc=0x00CFA2,
            addr=e["short_release"],
            value=0x00CFA6,
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=e["short_release"] + 8,
            addr=e["fp_key"],
            value=e["short_release"] + 12,
            sp=INIT_SP - 24,
            er=(0x0101, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["short_release"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "data_write",
            pc=e["short_release"] + 18,
            addr=KB_RAM_START,
            value=0,
            width=1,
            sp=INIT_SP - 20,
        )
        b.emit(
            "data_write",
            pc=e["short_release"] + 22,
            addr=KB_KEY_EVENT_FLAGS,
            value=0x01,
            width=1,
            sp=INIT_SP - 20,
        )
        b.emit(
            "return",
            pc=e["short_release"] + 28,
            addr=0x00CFA6,
            sp=INIT_SP,
            er=er_save,
        )

        # 5) Built-in [F] 2-second hold extension on long_hold
        b.emit("jump", pc=0x00CF72, addr=e["long_hold"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=e["long_hold"] + 8,
            addr=e["fp_key"],
            value=e["long_hold"] + 12,
            sp=INIT_SP - 24,
            er=(0x0201, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["long_hold"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "data_write",
            pc=e["long_hold"] + 16,
            addr=KB_RAM_START,
            value=1,
            width=1,
            sp=INIT_SP - 20,
        )
        b.emit(
            "data_write",
            pc=e["long_hold"] + 20,
            addr=KB_KEY_HOLD_TIMER,
            value=200,
            width=1,
            sp=INIT_SP - 20,
        )
        b.emit("return", pc=e["long_hold"] + 28, addr=0x00CE90, sp=INIT_SP, er=er_save)

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.keybus_dispatches, 5)
        self.assertEqual(stats.keybus_short_release_suppressed, 2)

        # Counterexample A: skipping modal_key[4] and calling press[1] directly -> keybus.modal_priority
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 16,
            addr=e["sm_press"],
            value=e["press"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.modal_priority")

        # Counterexample B: continuing to press[1] after modal_key[4] consumed -> keybus.modal_priority
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["press"] + 16,
            addr=e["sm_press"],
            value=e["press"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.modal_priority")

        # Counterexample C: falling through to stock after handler consumed -> keybus.consumption_fallback
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit("jump", pc=e["press"] + 24, addr=0x00D23C, sp=INIT_SP - 4, er=er_save)
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.consumption_fallback")

        # Counterexample D: consumed short_release without setting key_event_flags bit 0 -> keybus.short_release_suppression
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x00CFA2,
            addr=e["short_release"],
            value=0x00CFA6,
            sp=INIT_SP - 4,
            er=er_save,
        )
        bb.emit(
            "call",
            pc=e["short_release"] + 8,
            addr=e["fp_key"],
            value=e["short_release"] + 12,
            sp=INIT_SP - 24,
            er=(0x0101, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["short_release"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["short_release"] + 28,
            addr=0x00CFA6,
            sp=INIT_SP,
            er=er_save,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.short_release_suppression")

        # Counterexample E: foreign write to key-bus RAM (0xFF9016) -> keybus.ram_owner
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "data_write",
            pc=e["sm_press"] + 4,
            addr=KB_RAM_START,
            value=1,
            width=1,
            sp=INIT_SP - 24,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.ram_owner")

        # Counterexample F: handler clobbering ER4 -> keybus.abi_regs
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x99, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.abi_regs")

        # Counterexample G: skipping populated per-key press[1] after modal_key[4]=0 -> keybus.slot_order
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit("jump", pc=e["press"] + 24, addr=0x00D23C, sp=INIT_SP - 4, er=er_save)
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.slot_order")

        # Counterexample H: consumed short_release sets key_event_flags bit 0 then clears it -> keybus.short_release_suppression
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x00CFA2,
            addr=e["short_release"],
            value=0x00CFA6,
            sp=INIT_SP - 4,
            er=er_save,
        )
        bb.emit(
            "call",
            pc=e["short_release"] + 8,
            addr=e["fp_key"],
            value=e["short_release"] + 12,
            sp=INIT_SP - 24,
            er=(0x0101, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["short_release"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "data_write",
            pc=e["short_release"] + 22,
            addr=KB_KEY_EVENT_FLAGS,
            value=0x01,
            width=1,
            sp=INIT_SP - 20,
        )
        bb.emit(
            "data_write",
            pc=e["short_release"] + 24,
            addr=KB_KEY_EVENT_FLAGS,
            value=0x00,
            width=1,
            sp=INIT_SP - 20,
        )
        bb.emit(
            "return",
            pc=e["short_release"] + 28,
            addr=0x00CFA6,
            sp=INIT_SP,
            er=er_save,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.short_release_suppression")

        # Counterexample I: active_key_code=2 routed to unrelated press[1] after modal_key[4]=0 -> keybus.phase_mismatch
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0002, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["press"] + 16,
            addr=e["sm_press"],
            value=e["press"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.phase_mismatch")

        # Counterexample J: invoking press[1] a second time after it already consumed -> keybus.consumption_fallback
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["press"] + 16,
            addr=e["sm_press"],
            value=e["press"] + 20,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["sm_press"] + 16,
            addr=e["press"] + 20,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["press"] + 22,
            addr=e["sm_press"],
            value=e["press"] + 26,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.consumption_fallback")

        # Counterexample K: non-[F] key (active_key_code=2) trying to use built-in [F] 2s hold extension -> keybus.consumption_fallback
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF72, addr=e["long_hold"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["long_hold"] + 8,
            addr=e["fp_key"],
            value=e["long_hold"] + 12,
            sp=INIT_SP - 24,
            er=(0x0202, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["long_hold"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "data_write",
            pc=e["long_hold"] + 20,
            addr=KB_KEY_HOLD_TIMER,
            value=200,
            width=1,
            sp=INIT_SP - 20,
        )
        bb.emit("return", pc=e["long_hold"] + 28, addr=0x00CE90, sp=INIT_SP, er=er_save)
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.consumption_fallback")

        # Passing F-chord: active_key_code=1 ([F]), modal_key[4]=0 -> f_chord[0] with r0l=0 consumes
        mon_fc = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF8C, addr=e["multi_press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["multi_press"] + 8,
            addr=e["fp_key"],
            value=e["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0301, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["multi_press"] + 16,
            addr=e["sm_f_chord"],
            value=e["multi_press"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["sm_f_chord"] + 16,
            addr=e["multi_press"] + 20,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return", pc=e["multi_press"] + 28, addr=0x00CE90, sp=INIT_SP, er=er_save
        )
        mon_fc.feed_all(bb.events)
        fc_stats = mon_fc.finalize()
        self.assertEqual(fc_stats.keybus_f_chord_calls, 1)

        # Counterexample L: non-[F] key (active_key_code=2) routing to f_chord[0] -> keybus.phase_mismatch
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF8C, addr=e["multi_press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["multi_press"] + 8,
            addr=e["fp_key"],
            value=e["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0302, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["multi_press"] + 16,
            addr=e["sm_f_chord"],
            value=e["multi_press"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.phase_mismatch")

        # Counterexample M: active_key_code=1 ([F]) but f_chord[0] called with wrong second key r0l=2 -> exec.unexpected_call
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF8C, addr=e["multi_press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["multi_press"] + 8,
            addr=e["fp_key"],
            value=e["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0301, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["multi_press"] + 16,
            addr=e["sm_f_chord"],
            value=e["multi_press"] + 20,
            sp=INIT_SP - 24,
            er=(2, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")

    def test_keybus_v11_extended_phases_turn_apo_and_kbt1_data(self) -> None:
        plan, e = self._build_keybus_composed_image(include_modal_slot0=True)
        er_save = (0x10, 0x20, 0x30, 0x40, 0x44, 0x55, 0x66)

        # Passing: repeat (phase 4) and final (phase 5) ONLY call modal_key[4] (skip slot 0!);
        # unconsumed turn falls through to multi_continue; consumed turn calls apo_timer_reset then multi_finish.
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        # 1) repeat (phase 4): calls modal_key[4] ONLY -> returns 0 -> stock 0x00D3E0
        b.emit("jump", pc=0x00CF76, addr=e["repeat"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=e["repeat"] + 8,
            addr=e["fp_key"],
            value=e["repeat"] + 12,
            sp=INIT_SP - 24,
            er=(0x0401, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["repeat"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit("jump", pc=e["repeat"] + 24, addr=0x00D3E0, sp=INIT_SP - 4, er=er_save)

        # 2) final (phase 5): calls modal_key[4] ONLY -> returns 1 -> rts to 0x00CFD2
        b.emit(
            "call",
            pc=0x00CFCE,
            addr=e["final"],
            value=0x00CFD2,
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=e["final"] + 8,
            addr=e["fp_key"],
            value=e["final"] + 12,
            sp=INIT_SP - 24,
            er=(0x0501, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["final"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit("return", pc=e["final"] + 24, addr=0x00CFD2, sp=INIT_SP, er=er_save)

        # 3) turn unconsumed -> writes multi_steps -> calls turn[0] (returns 0) -> jmp multi_continue
        b.emit("jump", pc=0x00B932, addr=e["turn"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "data_write",
            pc=e["turn"] + 2,
            addr=KB_MULTI_STEPS,
            value=4,
            width=1,
            sp=INIT_SP - 4,
        )
        b.emit(
            "call",
            pc=e["turn"] + 8,
            addr=e["fp_turn"],
            value=e["turn"] + 12,
            sp=INIT_SP - 24,
            er=(0x0004, 0, 0, 0x0402C4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_turn"] + 16,
            addr=e["turn"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "jump",
            pc=e["turn"] + 24,
            addr=KB_MULTI_CONTINUE,
            sp=INIT_SP - 4,
            er=er_save,
        )

        # 4) turn consumed -> calls turn[0] (returns 1) -> calls apo_timer_reset -> jmp multi_finish
        b.emit("jump", pc=0x00B932, addr=e["turn"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "data_write",
            pc=e["turn"] + 2,
            addr=KB_MULTI_STEPS,
            value=4,
            width=1,
            sp=INIT_SP - 4,
        )
        b.emit(
            "call",
            pc=e["turn"] + 8,
            addr=e["fp_turn"],
            value=e["turn"] + 12,
            sp=INIT_SP - 24,
            er=(0x0404, 0, 0, 0x0402C4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["fp_turn"] + 16,
            addr=e["turn"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["turn"] + 20,
            addr=KB_APO_TIMER_RESET,
            value=e["turn"] + 24,
            sp=INIT_SP - 8,
            er=er_save,
        )
        b.emit(
            "return",
            pc=KB_APO_TIMER_RESET + 16,
            addr=e["turn"] + 24,
            sp=INIT_SP - 4,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "jump",
            pc=e["turn"] + 28,
            addr=KB_MULTI_FINISH,
            sp=INIT_SP - 4,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.keybus_consumed_turns_apo, 1)

        # Counterexample A: repeat (phase 4) delivered to modal_key[0] (< 4) -> keybus.extended_phase_slot
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF76, addr=e["repeat"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["repeat"] + 8,
            addr=e["old_modal0"],
            value=e["repeat"] + 12,
            sp=INIT_SP - 24,
            er=(0x0401, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.extended_phase_slot")

        # Counterexample B: final (phase 5) delivered to modal_key[0] (< 4) -> keybus.extended_phase_slot
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x00CFCE,
            addr=e["final"],
            value=0x00CFD2,
            sp=INIT_SP - 4,
            er=er_save,
        )
        bb.emit(
            "call",
            pc=e["final"] + 8,
            addr=e["old_modal0"],
            value=e["final"] + 12,
            sp=INIT_SP - 24,
            er=(0x0501, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.extended_phase_slot")

        # Counterexample C: consumed turn jumping to multi_finish WITHOUT apo_timer_reset -> keybus.turn_apo_required
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00B932, addr=e["turn"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["turn"] + 8,
            addr=e["fp_turn"],
            value=e["turn"] + 12,
            sp=INIT_SP - 24,
            er=(0x0004, 0, 0, 0x0402C4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["fp_turn"] + 16,
            addr=e["turn"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "jump",
            pc=e["turn"] + 28,
            addr=KB_MULTI_FINISH,
            sp=INIT_SP - 4,
            er=er_save,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.turn_apo_required")

        # Counterexample D: executing KBT1 as code (call/jump to 0x041DFC) -> keybus.kbt1_is_data
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=e["fp_key"] + 4,
            addr=KB_KBT1_START,
            value=e["fp_key"] + 8,
            sp=INIT_SP - 24,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.kbt1_is_data")

        # Counterexample E: ISR calling key-bus entry -> keybus.isr_forbidden
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "jump",
            pc=0x00CF28,
            addr=e["press"],
            sp=INIT_SP - 4,
            irq_depth=1,
            er=er_save,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.isr_forbidden")

        # Counterexample F: press skipping populated modal_key[0] and jumping straight to modal_key[4] -> keybus.slot_order
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.slot_order")

    def test_keybus_preview_er2_bounds_and_restored_write_counterexample(self) -> None:
        plan, e = self._build_keybus_composed_image()
        er2_payload = 0xFF2494
        post_fmt_er = (0, 0, er2_payload + 124, 0, 0x44, 0x55, 0x66)

        # Passing: stock formatter first, then f_preview[2] writes allowed ER2 offsets
        # (+36, +41..55, +100..123), own RAM, and reads own declared FRAM (0x5804).
        # Also verifies function-pages -> profiles auxiliary FRAM read (0x5810) passes.
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        b.emit(
            "call",
            pc=e["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=e["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        b.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=e["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        b.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        # Internal ensure_loaded -> stock fram_read_block on shift-multi's declared FRAM 0x5804
        b.emit(
            "call",
            pc=e["sm_f_preview"] + 4,
            addr=e["sm_ensure_loaded"],
            value=e["sm_f_preview"] + 8,
            sp=INIT_SP - 28,
            er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["sm_ensure_loaded"] + 4,
            addr=0x00379C,
            value=e["sm_ensure_loaded"] + 8,
            sp=INIT_SP - 32,
        )
        b.emit(
            "fram_read",
            board="fram",
            pc=0x0037B0,
            addr=0x5804,
            value=0x53,
            initiator_pc=0x0037B0,
        )
        b.emit(
            "return",
            pc=0x0037C0,
            addr=e["sm_ensure_loaded"] + 8,
            sp=INIT_SP - 28,
        )
        # Write shift-multi own declared RAM (0xFF9006)
        b.emit(
            "data_write",
            pc=e["sm_ensure_loaded"] + 12,
            addr=0xFF9006,
            value=0x1D1E,
            width=2,
            sp=INIT_SP - 28,
        )
        b.emit(
            "return",
            pc=e["sm_ensure_loaded"] + 16,
            addr=e["sm_f_preview"] + 8,
            sp=INIT_SP - 24,
        )
        # Allowed ER2-relative preview writes: +36, +41, +55, +100, +123
        for off in (36, 41, 55, 100, 123):
            b.emit(
                "data_write",
                pc=e["sm_f_preview"] + 16,
                addr=er2_payload + off,
                value=0x20,
                width=1,
                sp=INIT_SP - 24,
            )
        b.emit(
            "return",
            pc=e["sm_f_preview"] + 28,
            addr=e["f_preview"] + 20,
            sp=INIT_SP - 20,
            er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=e["f_preview"] + 32,
            addr=0x022F66,
            sp=INIT_SP,
            er=post_fmt_er,
        )

        # Also verify function-pages calling profiles (_pr_tool) reading profiles FRAM 0x5810 passes!
        er_save = (0x10, 0x20, 0x30, 0x40, 0x44, 0x55, 0x66)
        b.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0000, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=e["fp_key"] + 8,
            addr=e["pr_tool"],
            value=e["fp_key"] + 12,
            sp=INIT_SP - 28,
        )
        b.emit(
            "fram_read",
            board="fram",
            pc=0x0037B0,
            addr=0x5810,
            value=0x50,
            initiator_pc=0x0037B0,
        )
        b.emit(
            "return",
            pc=e["pr_tool"] + 16,
            addr=e["fp_key"] + 12,
            sp=INIT_SP - 24,
        )
        b.emit(
            "return",
            pc=e["fp_key"] + 16,
            addr=e["press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit("return", pc=e["press"] + 28, addr=0x00CE90, sp=INIT_SP, er=er_save)
        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.keybus_preview_calls, 1)

        # Counterexample A: RESTORED out-of-range write at ER2 + 56 (1 byte past sub_text_line)
        # followed immediately by restoring 0x00 before rts -> MUST fail keybus.preview_bounds!
        for bad_off in (35, 37, 40, 56, 99, 124):
            mon_bad = AcceptanceContractMonitor(plan)
            bb = _StreamBuilder()
            bb.emit(
                "call",
                pc=0x022F62,
                addr=e["f_preview"],
                value=0x022F66,
                sp=INIT_SP - 4,
            )
            bb.emit(
                "call",
                pc=e["f_preview"] + 4,
                addr=KB_SOFTKEY_FORMAT,
                value=e["f_preview"] + 8,
                sp=INIT_SP - 8,
            )
            bb.emit(
                "return",
                pc=KB_SOFTKEY_FORMAT + 16,
                addr=e["f_preview"] + 8,
                sp=INIT_SP - 4,
                er=post_fmt_er,
            )
            bb.emit(
                "call",
                pc=e["f_preview"] + 16,
                addr=e["sm_f_preview"],
                value=e["f_preview"] + 20,
                sp=INIT_SP - 24,
                er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
            )
            # Transient out-of-range write + immediate restore before return!
            bb.emit(
                "data_write",
                pc=e["sm_f_preview"] + 16,
                addr=er2_payload + bad_off,
                value=0xAA,
                width=1,
                sp=INIT_SP - 24,
            )
            bb.emit(
                "data_write",
                pc=e["sm_f_preview"] + 20,
                addr=er2_payload + bad_off,
                value=0x00,
                width=1,
                sp=INIT_SP - 24,
            )
            bb.emit(
                "return",
                pc=e["sm_f_preview"] + 28,
                addr=e["f_preview"] + 20,
                sp=INIT_SP - 20,
                er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
            )
            with self.assertRaises(ContractFailure) as ctx:
                mon_bad.feed_all(bb.events)
            self.assertEqual(ctx.exception.rule, "keybus.preview_bounds")

        # Counterexample B: calling f_preview before stock panel_format_function_label -> keybus.preview_order
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.preview_order")

        # Counterexample C: function-pages (no FRAM allocation) issuing fram_wren via raw FRAM write -> fram.unauthorized
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=e["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=e["press"] + 8,
            addr=e["fp_key"],
            value=e["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0001, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["fp_key"] + 8,
            addr=0x00387C,
            value=e["fp_key"] + 12,
            sp=INIT_SP - 28,
        )
        bb.emit(
            "fram_wren",
            board="fram",
            pc=0x003946,
            addr=0x0000,
            value=0x0E,
            initiator_pc=0x003946,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "fram.unauthorized")

        # Counterexample D: corrupted ER2 (payload base + 1) passed to f_preview -> keybus.preview_bounds
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=e["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        bb.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=e["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload + 1, 0x04028C, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.preview_bounds")

        # Counterexample E: runaway f_preview callback exceeding max_callback_fg_insns -> keybus.budget
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=e["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        bb.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=e["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=e["sm_f_preview"] + 28,
            addr=e["f_preview"] + 20,
            sp=INIT_SP - 20,
            er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
            fg_delta=100_000,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.budget")

        # Counterexample F: f_preview calling an unexcepted helper in another actor (fp_key) -> exec.unexpected_call
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=e["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        bb.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=e["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["sm_f_preview"] + 8,
            addr=e["fp_key"],
            value=e["sm_f_preview"] + 12,
            sp=INIT_SP - 28,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")

        # Counterexample G: even an explicitly excepted helper called from f_preview MUST NOT inherit
        # preview write rights and fails keybus.preview_bounds on any payload write!
        plan_with_exc = ComposedContractPlan(
            scenario=plan.scenario,
            contracts=plan.contracts,
            main_sha256=plan.main_sha256,
            panel_sha256=plan.panel_sha256,
            actors=plan.actors,
            lifecycle_slots=plan.lifecycle_slots,
            exceptions=(
                *plan.exceptions,
                ContractException(
                    id="test.sm_preview_lookup",
                    actor="shift-multi",
                    entry_or_phase="kb_f_preview",
                    access_kind="call",
                    lo=0x049020,
                    hi=0x049022,
                    rationale="test read-only lookup helper",
                    test_ref="self",
                ),
            ),
            keybus=plan.keybus,
            auxiliary_actors=plan.auxiliary_actors,
            require_lifecycle_hit=plan.require_lifecycle_hit,
            require_scratch_hit=plan.require_scratch_hit,
            require_keybus_hit=plan.require_keybus_hit,
        )
        mon_bad = AcceptanceContractMonitor(plan_with_exc)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F62,
            addr=e["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=e["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        bb.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=e["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        bb.emit(
            "call",
            pc=e["f_preview"] + 16,
            addr=e["sm_f_preview"],
            value=e["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=e["sm_f_preview"] + 8,
            addr=0x049020,
            value=e["sm_f_preview"] + 12,
            sp=INIT_SP - 28,
        )
        bb.emit(
            "data_write",
            pc=0x049030,
            addr=er2_payload + 56,
            value=0x55,
            width=1,
            sp=INIT_SP - 28,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "keybus.preview_bounds")

    def test_keybus_scratch_lease_and_tail_call_integration(self) -> None:
        """Combined lifecycle-bus + scratch-bus + key-bus: key-triggered workspace flows."""
        main_img = bytearray(b"\xff" * 393216)
        panel_img = bytes(b"\xff" * 393216)

        lc_code = b"\x54\x70" * 128  # 0x48220..0x48320
        lc_hook = bytes([0x5E]) + LC_SCHED_ENTRY.to_bytes(3, "big")
        main_img[LC_CODE_START : LC_CODE_START + len(lc_code)] = lc_code
        main_img[HOOK_ADDR : HOOK_ADDR + 4] = lc_hook

        sb_code = b"\x54\x70" * 256  # 0x48400..0x48600
        main_img[SB_CODE_START : SB_CODE_START + len(sb_code)] = sb_code
        main_img[LC_HANDLERS_BASE : LC_HANDLERS_BASE + 4] = SB_LC_ENTRY.to_bytes(
            4, "big"
        )  # LC slot 0

        kb_base = 0x041900
        kb_code = b"\x54\x70" * 512  # 0x41900..0x41D00
        main_img[kb_base : kb_base + len(kb_code)] = kb_code
        main_img[KB_KBT1_START : KB_KBT1_START + 4] = KB_KBT1_MAGIC

        entries = {
            "turn": kb_base + 0x00,
            "repeat": kb_base + 0x20,
            "final": kb_base + 0x40,
            "press": kb_base + 0x60,
            "short_release": kb_base + 0x80,
            "long_hold": kb_base + 0xA0,
            "multi_press": kb_base + 0xC0,
            "f_preview": kb_base + 0xE0,
            "sw_scan_key": 0x04E000,
            "sw_arm": 0x04E080,
            "sw_acquire_pass": 0x04E100,
            "sw_scan_tool": 0x04E180,
            "fp_key": 0x049100,
            "sm_f_preview": 0x041300,
        }
        kb_regions = [
            Region(kb_base, kb_code, erased=True),
            Region(KB_KBT1_START, KB_KBT1_MAGIC, erased=True),
        ]
        for hook_name, (hook_addr, is_jsr, _, _, _) in KB_HOOK_SPECS.items():
            op = 0x5E if is_jsr else 0x5A
            hb = bytes([op]) + entries[hook_name].to_bytes(3, "big")
            main_img[hook_addr : hook_addr + 4] = hb
            kb_regions.append(Region(hook_addr, hb))

        sw_code = (
            b"\x54\x70" * 256
        )  # 0x4E000..0x4E200 (swr-sweep: workspace owner 5, 64 B)
        main_img[0x04E000 : 0x04E000 + len(sw_code)] = sw_code
        main_img[0x0402A0:0x0402A4] = entries["sw_scan_key"].to_bytes(4, "big")

        fp_code = b"\x54\x70" * 128  # 0x49020..0x49120
        main_img[0x049020 : 0x049020 + len(fp_code)] = fp_code
        main_img[0x0402B0:0x0402B4] = entries["fp_key"].to_bytes(4, "big")

        sm_code = b"\x54\x70" * 128  # 0x41280..0x41380
        main_img[0x041280 : 0x041280 + len(sm_code)] = sm_code
        main_img[0x040288:0x04028C] = entries["sm_f_preview"].to_bytes(4, "big")

        plan = build_composed_contract_plan(
            scenario="keybus_scratch_combo",
            selected_contracts=("lifecycle-bus", "scratch-bus", "key-bus"),
            patches=(
                "lifecycle-bus",
                "scratch-bus",
                "key-bus",
                "swr-sweep",
                "function-pages",
                "shift-multi",
            ),
            main_image=bytes(main_img),
            panel_image=panel_img,
            compiled_by_patch={
                "lifecycle-bus": {
                    "main": [
                        Region(LC_CODE_START, lc_code, erased=True),
                        Region(HOOK_ADDR, lc_hook),
                    ]
                },
                "scratch-bus": {"main": [Region(SB_CODE_START, sb_code, erased=True)]},
                "key-bus": {"main": kb_regions},
                "swr-sweep": {"main": [Region(0x04E000, sw_code, erased=True)]},
                "function-pages": {"main": [Region(0x049020, fp_code, erased=True)]},
                "shift-multi": {"main": [Region(0x041280, sm_code, erased=True)]},
            },
        )
        assert plan is not None
        self.assertEqual(plan.actors["swr-sweep"].scratch_owner_id, 5)
        self.assertEqual(plan.actors["swr-sweep"].max_scratch_bytes, 64)

        def emit_lc_init(b: _StreamBuilder) -> None:
            er_post = (1, 2, 3, 4, 0x44, 0x55, 0x66)
            b.emit(
                "call",
                pc=HOOK_ADDR,
                addr=LC_SCHED_ENTRY,
                value=HOOK_CONT_ADDR,
                sp=INIT_SP - 4,
                er=er_post,
            )
            b.emit(
                "call",
                pc=LC_SCHED_ENTRY + 4,
                addr=SCHED_STUB_ADDR,
                value=LC_SCHED_ENTRY + 8,
                sp=INIT_SP - 8,
            )
            b.emit(
                "return",
                pc=SCHED_STUB_ADDR + 16,
                addr=LC_SCHED_ENTRY + 8,
                sp=INIT_SP - 4,
                er=er_post,
                ccr=0x04,
            )
            b.emit(
                "data_write",
                pc=LC_SCHED_ENTRY + 16,
                addr=LC_RAM_START,
                value=1,
                width=1,
                sp=INIT_SP - 20,
            )
            b.emit(
                "call",
                pc=LC_DISPATCH_PC,
                addr=SB_LC_ENTRY,
                value=LC_DISPATCH_PC + 4,
                sp=INIT_SP - 24,
                er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "return",
                pc=SB_LC_ENTRY + 20,
                addr=LC_DISPATCH_PC + 4,
                sp=INIT_SP - 20,
                er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "return",
                pc=LC_DISPATCH_PC + 20,
                addr=HOOK_CONT_ADDR,
                sp=INIT_SP,
                er=er_post,
                ccr=0x04,
            )

        er_save = (0x10, 0x20, 0x30, 0x40, 0x44, 0x55, 0x66)

        # 1) Passing: _scan_key -> .Larm -> .Lacquire_pass -> jsr _sb_acquire -> jmp _sb_inspect
        #    -> .Larm writes payload[0..64) -> returns -> next _scan_key tail-jumps _sb_finish
        #    -> fp_key tail-jumps swr-sweep _scan_tool (ws_client) -> inspect & cleanup write!
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        emit_lc_init(b)

        # Enter _kb_multi_press -> modal_key[0] (_scan_key)
        b.emit(
            "jump",
            pc=0x00CF8C,
            addr=entries["multi_press"],
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=entries["multi_press"] + 8,
            addr=entries["sw_scan_key"],
            value=entries["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x032B, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        # _scan_key -> .Larm -> .Lacquire_pass
        b.emit(
            "call",
            pc=entries["sw_scan_key"] + 8,
            addr=entries["sw_arm"],
            value=entries["sw_scan_key"] + 12,
            sp=INIT_SP - 28,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=entries["sw_arm"] + 8,
            addr=entries["sw_acquire_pass"],
            value=entries["sw_arm"] + 12,
            sp=INIT_SP - 32,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # .Lacquire_pass calls _sb_acquire(owner=5, size=64, ttl=120)
        b.emit(
            "call",
            pc=entries["sw_acquire_pass"] + 4,
            addr=SB_ACQUIRE_ENTRY,
            value=entries["sw_acquire_pass"] + 8,
            sp=INIT_SP - 36,
            er=(5, 64, 120, 0, 0x44, 0x55, 0x66),
        )
        for off in range(0, 96, 4):
            b.emit(
                "data_write",
                pc=SB_ACQUIRE_ENTRY + 20,
                addr=SB_PAYLOAD_START + off,
                value=0,
                width=4,
                sp=INIT_SP - 36,
            )
        b.emit(
            "return",
            pc=SB_ACQUIRE_ENTRY + 40,
            addr=entries["sw_acquire_pass"] + 8,
            sp=INIT_SP - 32,
            er=(0x0105, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # .Lacquire_pass tail-jumps directly to _sb_inspect(0x0105) -> returns to .Larm!
        b.emit(
            "jump",
            pc=entries["sw_acquire_pass"] + 16,
            addr=SB_INSPECT_ENTRY,
            sp=INIT_SP - 32,
            er=(0x0105, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=SB_INSPECT_ENTRY + 24,
            addr=entries["sw_arm"] + 12,
            sp=INIT_SP - 28,
            er=(2, SB_PAYLOAD_START, 0, 0, 0x44, 0x55, 0x66),
        )
        # .Larm writes legitimately inside granted [0, 64)
        b.emit(
            "data_write",
            pc=entries["sw_arm"] + 16,
            addr=SB_PAYLOAD_START,
            value=0x1234,
            width=2,
            sp=INIT_SP - 28,
        )
        b.emit(
            "data_write",
            pc=entries["sw_arm"] + 20,
            addr=SB_PAYLOAD_START + 60,
            value=0x5678,
            width=4,
            sp=INIT_SP - 28,
        )
        # .Larm returns to _scan_key -> _scan_key returns 1 (consumed) -> _kb_multi_press returns
        b.emit(
            "return",
            pc=entries["sw_arm"] + 28,
            addr=entries["sw_scan_key"] + 12,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["sw_scan_key"] + 20,
            addr=entries["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["multi_press"] + 28,
            addr=0x00BD10,
            sp=INIT_SP,
            er=er_save,
        )

        # Second press: _scan_key tail-jumps directly to _sb_finish(0x0105, reason=1)
        # (returns 1 directly to _kb_multi_press, retiring _scan_key as consumed!)
        b.emit(
            "jump",
            pc=0x00CF8C,
            addr=entries["multi_press"],
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=entries["multi_press"] + 8,
            addr=entries["sw_scan_key"],
            value=entries["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x032B, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "jump",
            pc=entries["sw_scan_key"] + 16,
            addr=SB_FINISH_ENTRY,
            sp=INIT_SP - 24,
            er=(0x0105, 1, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=SB_FINISH_ENTRY + 24,
            addr=entries["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["multi_press"] + 28,
            addr=0x00BD10,
            sp=INIT_SP,
            er=er_save,
        )

        # Third press: modal_key[0] returns 0 -> modal_key[4] (fp_key) tail-jumps to
        # swr-sweep _scan_tool (ws_client) which inspects CLEANUP lease and zero-clears payload!
        b.emit(
            "jump",
            pc=0x00CF28,
            addr=entries["press"],
            sp=INIT_SP - 4,
            er=er_save,
        )
        b.emit(
            "call",
            pc=entries["press"] + 8,
            addr=entries["sw_scan_key"],
            value=entries["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x0002, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["sw_scan_key"] + 20,
            addr=entries["press"] + 12,
            sp=INIT_SP - 20,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=entries["press"] + 16,
            addr=entries["fp_key"],
            value=entries["press"] + 20,
            sp=INIT_SP - 24,
            er=(0x0002, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        b.emit(
            "jump",
            pc=entries["fp_key"] + 12,
            addr=entries["sw_scan_tool"],
            sp=INIT_SP - 24,
            er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=entries["sw_scan_tool"] + 8,
            addr=SB_INSPECT_ENTRY,
            value=entries["sw_scan_tool"] + 12,
            sp=INIT_SP - 28,
            er=(0x0105, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=SB_INSPECT_ENTRY + 24,
            addr=entries["sw_scan_tool"] + 12,
            sp=INIT_SP - 24,
            er=(3, SB_PAYLOAD_START, 1, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "data_write",
            pc=entries["sw_scan_tool"] + 16,
            addr=SB_PAYLOAD_START,
            value=0,
            width=4,
            sp=INIT_SP - 24,
        )
        b.emit(
            "return",
            pc=entries["sw_scan_tool"] + 24,
            addr=entries["press"] + 20,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["press"] + 28,
            addr=0x00CE90,
            sp=INIT_SP,
            er=er_save,
        )

        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.keybus_dispatches, 3)
        self.assertEqual(stats.keybus_modal_calls, 4)
        self.assertEqual(stats.scratch_acquires, 1)
        self.assertEqual(stats.scratch_inspects, 2)
        self.assertEqual(stats.scratch_finishes, 1)

        # Counterexample A: subsequent _scan_key writing payload without inspect() -> scratch.inspect_required
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        emit_lc_init(bb)
        # First acquire + inspect + return (leaving ACTIVE lease, no active grant)
        bb.emit(
            "jump",
            pc=0x00CF8C,
            addr=entries["multi_press"],
            sp=INIT_SP - 4,
            er=er_save,
        )
        bb.emit(
            "call",
            pc=entries["multi_press"] + 8,
            addr=entries["sw_scan_key"],
            value=entries["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x032B, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=entries["sw_scan_key"] + 4,
            addr=SB_ACQUIRE_ENTRY,
            value=entries["sw_scan_key"] + 8,
            sp=INIT_SP - 28,
            er=(5, 64, 120, 0, 0x44, 0x55, 0x66),
        )
        for off in range(0, 96, 4):
            bb.emit(
                "data_write",
                pc=SB_ACQUIRE_ENTRY + 20,
                addr=SB_PAYLOAD_START + off,
                value=0,
                width=4,
                sp=INIT_SP - 28,
            )
        bb.emit(
            "return",
            pc=SB_ACQUIRE_ENTRY + 40,
            addr=entries["sw_scan_key"] + 8,
            sp=INIT_SP - 24,
            er=(0x0105, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=entries["sw_scan_key"] + 20,
            addr=entries["multi_press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "return",
            pc=entries["multi_press"] + 28,
            addr=0x00BD10,
            sp=INIT_SP,
            er=er_save,
        )
        # Next _scan_key tries to write payload without inspect()
        bb.emit(
            "jump",
            pc=0x00CF8C,
            addr=entries["multi_press"],
            sp=INIT_SP - 4,
            er=er_save,
        )
        bb.emit(
            "call",
            pc=entries["multi_press"] + 8,
            addr=entries["sw_scan_key"],
            value=entries["multi_press"] + 12,
            sp=INIT_SP - 24,
            er=(0x032B, 0, 0, 0x0402A4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "data_write",
            pc=entries["sw_scan_key"] + 10,
            addr=SB_PAYLOAD_START,
            value=0xAA,
            width=1,
            sp=INIT_SP - 24,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "scratch.inspect_required")

        # Counterexample B: f_preview callback calling _sb_inspect -> exec.unexpected_call
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        er2_payload = 0xFF8100
        post_fmt_er = (0, 0, er2_payload + 124, 0, 0x44, 0x55, 0x66)
        bb.emit(
            "call",
            pc=0x022F62,
            addr=entries["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "call",
            pc=entries["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=entries["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        bb.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=entries["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        bb.emit(
            "call",
            pc=entries["f_preview"] + 16,
            addr=entries["sm_f_preview"],
            value=entries["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=entries["sm_f_preview"] + 8,
            addr=SB_INSPECT_ENTRY,
            value=entries["sm_f_preview"] + 12,
            sp=INIT_SP - 28,
            er=(0x0105, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")

    def test_failed_monitor_suppresses_teardown_finalize_cascade(self) -> None:
        """Once a primary contract violation fires, finalize() must not cascade."""
        plan = _make_plan()
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x10,
            addr=0xFF9150,
            value=0x42,
            width=1,
            sp=INIT_SP - 42,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon.feed_all(b.events)
        self.assertEqual(ctx.exception.rule, "mem.undeclared_write")
        self.assertTrue(mon.has_active_frames())
        # tearDown() calling finalize() must return stats without masking the primary error
        stats = mon.finalize()
        self.assertEqual(stats.lifecycle_passes, 1)

    def test_ws_client_tail_jump_pops_frame_and_stops_stock_fram_attribution(
        self,
    ) -> None:
        """Workspace client tail-jumping to stock pops its frame and does not own stock FRAM."""
        plan = _make_plan(include_fp=False, probe_max_scratch=32)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        # Foreground call from stock into workspace-capable probe, then tail-jump into stock
        b.emit(
            "call",
            pc=0x022F90,
            addr=PROBE_ENTRY,
            value=0x022F94,
            sp=INIT_SP - 4,
        )
        b.emit(
            "jump",
            pc=PROBE_ENTRY + 0x10,
            addr=0x019000,  # stock helper (not FRAM primitive)
            sp=INIT_SP - 4,
        )
        # Stock routine performs FRAM write; must NOT be blamed on probe, and
        # no return event is emitted when stock returns to stock (outside W_CTRL)
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x015A,
            value=0x12,
            width=1,
        )
        mon.feed_all(b.events)
        self.assertFalse(mon.has_active_frames())

        # Negative: stock -> ws_client -> tail-jump directly to raw KB_FRAM_WRITE_BLOCK
        # MUST retain probe attribution and fail fram.unauthorized on undeclared FRAM!
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit(
            "call",
            pc=0x022F90,
            addr=PROBE_ENTRY,
            value=0x022F94,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "jump",
            pc=PROBE_ENTRY + 0x10,
            addr=KB_FRAM_WRITE_BLOCK,
            sp=INIT_SP - 4,
        )
        bb.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x6000,
            value=0xAA,
            width=1,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "fram.unauthorized")

        # Positive: tail-jump to KB_FRAM_WRITE_BLOCK targeting probe's declared FRAM
        # passes and pops cleanly when fram_write_block returns to stock.
        fram_probe = replace(plan.actors["probe"], fram_ranges=((0x5810, 0x5820),))
        fram_plan = replace(plan, actors={**plan.actors, "probe": fram_probe})
        mon_ok = AcceptanceContractMonitor(fram_plan)
        bok = _StreamBuilder()
        bok.emit(
            "call",
            pc=0x022F90,
            addr=PROBE_ENTRY,
            value=0x022F94,
            sp=INIT_SP - 4,
        )
        bok.emit(
            "jump",
            pc=PROBE_ENTRY + 0x10,
            addr=KB_FRAM_WRITE_BLOCK,
            sp=INIT_SP - 4,
        )
        bok.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x5810,
            value=0x55,
            width=1,
        )
        bok.emit(
            "return",
            pc=KB_FRAM_WRITE_BLOCK + 0x40,
            addr=0x022F94,
            sp=INIT_SP,
        )
        mon_ok.feed_all(bok.events)
        self.assertFalse(mon_ok.has_active_frames())

    def test_sub_internal_stack_buffer_write_and_bounds(self) -> None:
        """sub_internal helper may write caller's stack buffer in same actor, not above entry SP."""
        plan = _make_plan(include_fp=False)
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)  # pre_call_sp = INIT_SP - 38
        # Subscriber allocates 32 B stack buffer -> sp = INIT_SP - 74, calls internal helper
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=PROBE_ENTRY + 0x80,
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 78,  # helper pre_call_sp = INIT_SP - 74
        )
        # Internal helper writes into caller's stack buffer at [INIT_SP - 74, INIT_SP - 70) -> allowed!
        b.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x84,
            addr=INIT_SP - 74,
            value=0x0F0F0F0F,
            width=4,
            sp=INIT_SP - 78,
        )
        b.emit(
            "return",
            pc=PROBE_ENTRY + 0x90,
            addr=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 74,
        )
        b.ret_sub(PROBE_ENTRY + 0x20)
        b.wrapper_exit()
        mon.feed_all(b.events)
        mon.finalize()

        # Negative: writing above lc_subscriber's pre_call_sp MUST fail mem.undeclared_write
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.wrapper_enter_and_stock_sched(write_init=True)
        bb.call_sub(PROBE_ENTRY, lc_event=0)  # pre_call_sp = INIT_SP - 38
        bb.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=PROBE_ENTRY + 0x80,
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 78,
        )
        bb.emit(
            "data_write",
            pc=PROBE_ENTRY + 0x84,
            addr=INIT_SP - 38,  # outside subscriber frame!
            value=0x12345678,
            width=4,
            sp=INIT_SP - 78,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "mem.undeclared_write")

    def test_ext_service_insns_excluded_and_overlay_budget_override(self) -> None:
        """Stock ext_service instructions are excluded from subscriber budget, and overlays can raise budget."""
        ext_target = 0x02950C
        exc = ContractException(
            id="probe.ext_call",
            actor="probe",
            entry_or_phase="TICK",
            access_kind="call",
            lo=ext_target,
            hi=ext_target + 2,
            rationale="test stock call",
            test_ref="tests/test_acceptance_contracts.py",
        )
        base_plan = _make_plan(include_fp=False)
        plan = replace(
            base_plan,
            exceptions=(*base_plan.exceptions, exc),
            require_lifecycle_hit=True,
        )
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.wrapper_enter_and_stock_sched(write_init=True, pulse_val=0)
        b.call_sub(SB_LC_ENTRY, lc_event=0)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=0)
        b.ret_sub(PROBE_ENTRY + 0x10)
        b.wrapper_exit()
        # TICK pass where probe calls approved stock helper that spends 2000 fg insns
        b.wrapper_enter_and_stock_sched(write_init=False, pulse_val=1)
        b.call_sub(SB_LC_ENTRY, lc_event=1)
        b.ret_sub(SB_LC_ENTRY + 0x10)
        b.call_sub(PROBE_ENTRY, lc_event=1)
        b.emit(
            "call",
            pc=PROBE_ENTRY + 0x10,
            addr=ext_target,
            value=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 46,
        )
        b.fg_insn += 2000
        b.insn += 2000
        b.emit(
            "return",
            pc=ext_target + 0x20,
            addr=PROBE_ENTRY + 0x14,
            sp=INIT_SP - 42,
        )
        b.ret_sub(PROBE_ENTRY + 0x20)
        b.wrapper_exit()
        mon.feed_all(b.events)
        stats = mon.finalize()
        self.assertEqual(stats.lifecycle_passes, 2)

        # Overlay max_callback_fg_insns override is honored in build_composed_contract_plan
        main_img = bytearray(b"\xff" * 393216)
        panel_img = bytes(b"\xff" * 393216)
        lc_code = b"\x54\x70" * 128
        main_img[LC_CODE_START : LC_CODE_START + len(lc_code)] = lc_code
        main_img[LC_HANDLERS_BASE + 4 : LC_HANDLERS_BASE + 8] = PROBE_ENTRY.to_bytes(
            4, "big"
        )
        compiled = {
            "lifecycle-bus": {"main": [Region(LC_CODE_START, lc_code, erased=True)]},
        }
        ov = ContractOverlaySpec(
            name="probe",
            code_ranges=((PROBE_ENTRY, PROBE_END),),
            ram_ranges=((PROBE_RAM_START, PROBE_RAM_END),),
            lifecycle_slot=1,
            lifecycle_entry=PROBE_ENTRY,
            max_callback_fg_insns=900,
        )
        ov_plan = build_composed_contract_plan(
            scenario="overlay_budget",
            selected_contracts=("lifecycle-bus",),
            patches=("lifecycle-bus",),
            main_image=bytes(main_img),
            panel_image=panel_img,
            compiled_by_patch=compiled,
            overlays=(ov,),
        )
        assert ov_plan is not None
        self.assertEqual(ov_plan.actors["probe"].max_callback_fg_insns, 900)

    def test_ignored_byte_spans_allow_intentional_compat_mutations(self) -> None:
        """ignored_byte_spans permits intentional test mutations but still catches others."""
        main_img = bytearray(b"\xff" * 393216)
        panel_img = bytes(b"\xff" * 393216)
        lc_code = bytearray(b"\x54\x70" * 128)
        main_img[LC_CODE_START : LC_CODE_START + len(lc_code)] = lc_code
        # Mutate 4 bytes inside lc_code
        mut_addr = LC_CODE_START + 16
        main_img[mut_addr : mut_addr + 4] = b"\x00\x00\x00\x00"
        compiled = {
            "lifecycle-bus": {
                "main": [Region(LC_CODE_START, bytes(lc_code), erased=True)]
            },
        }
        # Without ignored_byte_spans -> fails image.stale_or_mismatch
        with self.assertRaises(ContractFailure) as ctx:
            build_composed_contract_plan(
                scenario="ignored_span_fail",
                selected_contracts=("lifecycle-bus",),
                patches=("lifecycle-bus",),
                main_image=bytes(main_img),
                panel_image=panel_img,
                compiled_by_patch=compiled,
            )
        self.assertEqual(ctx.exception.rule, "image.stale_or_mismatch")

        # With exact ignored_byte_spans covering mut_addr..mut_addr+4 -> passes
        plan = build_composed_contract_plan(
            scenario="ignored_span_ok",
            selected_contracts=("lifecycle-bus",),
            patches=("lifecycle-bus",),
            main_image=bytes(main_img),
            panel_image=panel_img,
            compiled_by_patch=compiled,
            ignored_byte_spans=((mut_addr, mut_addr + 4),),
        )
        self.assertIsNotNone(plan)

    def test_auxiliary_patch_stock_call_fram_and_stack_isolation(self) -> None:
        """Auxiliary patch inside kb_handler_ext separates stock FRAM/stack from direct FRAM."""
        plan, entries = self._build_keybus_composed_image()
        aux_start = 0x41E00
        aux_end = 0x42400
        aux_actor = ActorPlan(
            name="profiles",
            code_ranges=((aux_start, aux_end),),
            ram_ranges=((0xFF9018, 0xFF901F),),
            fram_ranges=((0x5810, 0x5B60),),
        )
        plan = replace(
            plan,
            auxiliary_actors={"profiles": aux_actor},
            require_keybus_hit=True,
        )
        mon = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        er_save = (0x01, 0x02, 0x03, 0x04, 0x44, 0x55, 0x66)
        b.emit("jump", pc=0x00CF28, addr=entries["press"], sp=INIT_SP - 4, er=er_save)
        b.emit(
            "call",
            pc=entries["press"] + 8,
            addr=entries["kb_modal_helper"],
            value=entries["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "call",
            pc=entries["kb_modal_helper"] + 8,
            addr=entries["fp_key"],
            value=entries["kb_modal_helper"] + 12,
            sp=INIT_SP - 28,
            er=(0x01, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        # function-pages calls auxiliary profiles tool
        b.emit(
            "call",
            pc=entries["fp_key"] + 8,
            addr=aux_start,
            value=entries["fp_key"] + 12,
            sp=INIT_SP - 32,
            er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        # profiles allocates a 220-byte stack buffer (must NOT trip function-pages 128 B limit!)
        # and calls stock vfo_set_operating_mode (0x006c1c)
        b.emit(
            "call",
            pc=aux_start + 0x40,
            addr=0x006C1C,
            value=aux_start + 0x44,
            sp=INIT_SP - 256,
        )
        # Stock vfo_set_operating_mode writes stock FRAM 0x015a (allowed!)
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x015A,
            value=0x33,
            width=1,
            sp=INIT_SP - 264,
        )
        b.emit("return", pc=0x006D00, addr=aux_start + 0x44, sp=INIT_SP - 252)
        # profiles calls raw fram_write_block on its own slot 0x5810 (allowed!)
        b.emit(
            "call",
            pc=aux_start + 0x50,
            addr=KB_FRAM_WRITE_BLOCK,
            value=aux_start + 0x54,
            sp=INIT_SP - 256,
        )
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x5810,
            value=0xAA,
            width=1,
            sp=INIT_SP - 260,
        )
        b.emit(
            "return",
            pc=KB_FRAM_WRITE_BLOCK + 0x40,
            addr=aux_start + 0x54,
            sp=INIT_SP - 252,
        )
        # profiles tail-jumping directly to raw fram_write_block retains profiles attribution
        b.emit(
            "jump",
            pc=aux_start + 0x70,
            addr=KB_FRAM_WRITE_BLOCK,
            sp=INIT_SP - 28,
        )
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x5814,
            value=0xCC,
            width=1,
            sp=INIT_SP - 32,
        )
        b.emit(
            "return",
            pc=KB_FRAM_WRITE_BLOCK + 0x40,
            addr=entries["fp_key"] + 12,
            sp=INIT_SP - 28,
        )
        b.emit(
            "return",
            pc=entries["fp_key"] + 20,
            addr=entries["kb_modal_helper"] + 12,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["kb_modal_helper"] + 20,
            addr=entries["press"] + 12,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["press"] + 28,
            addr=0x00CF30,
            sp=INIT_SP,
            er=er_save,
        )
        mon.feed_all(b.events)
        mon.finalize()

        # Negative check: profiles calling raw fram_write_block on unauthorized FRAM STILL fails!
        mon_bad = AcceptanceContractMonitor(plan)
        bb = _StreamBuilder()
        bb.emit("jump", pc=0x00CF28, addr=entries["press"], sp=INIT_SP - 4, er=er_save)
        bb.emit(
            "call",
            pc=entries["press"] + 8,
            addr=entries["kb_modal_helper"],
            value=entries["press"] + 12,
            sp=INIT_SP - 24,
            er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=entries["kb_modal_helper"] + 8,
            addr=entries["fp_key"],
            value=entries["kb_modal_helper"] + 12,
            sp=INIT_SP - 28,
            er=(0x01, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
        )
        bb.emit(
            "call",
            pc=entries["fp_key"] + 8,
            addr=aux_start,
            value=entries["fp_key"] + 12,
            sp=INIT_SP - 32,
        )
        # Internal helper tail-jumping to higher-level stock must NOT strip outer profiles ownership!
        bb.emit(
            "call",
            pc=aux_start + 0x20,
            addr=aux_start + 0x100,
            value=aux_start + 0x24,
            sp=INIT_SP - 36,
        )
        bb.emit(
            "jump",
            pc=aux_start + 0x104,
            addr=0x006C1C,  # higher-level stock routine
            sp=INIT_SP - 36,
        )
        bb.emit(
            "return",
            pc=0x006D00,
            addr=aux_start + 0x24,
            sp=INIT_SP - 32,
        )
        bb.emit(
            "call",
            pc=aux_start + 0x50,
            addr=KB_FRAM_WRITE_BLOCK,
            value=aux_start + 0x54,
            sp=INIT_SP - 36,
        )
        bb.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x003946,
            addr=0x6000,
            value=0xBB,
            width=1,
            sp=INIT_SP - 40,
        )
        with self.assertRaises(ContractFailure) as ctx:
            mon_bad.feed_all(bb.events)
        self.assertEqual(ctx.exception.rule, "fram.unauthorized")

    def test_primary_actor_kb_handler_ext_tail_jump_and_nested_calls_fram_attribution(
        self,
    ) -> None:
        """Primary actors inside kb_handler_ext transfer FRAM ownership across tail-jumps and nested calls."""
        plan, entries = self._build_keybus_composed_image()
        fp_action = 0x049020
        qt_start = 0x04A000
        qt_end = 0x04A400
        tx_start = 0x042500
        tx_end = 0x042900
        qt_actor = ActorPlan(
            name="quick-tune",
            code_ranges=((qt_start, qt_end),),
            ram_ranges=((0xFF957C, 0xFF958C),),
            fram_ranges=((0x5B78, 0x5B7C),),
        )
        tx_actor = ActorPlan(
            name="tx-bus",
            code_ranges=((tx_start, tx_end),),
            ram_ranges=((0xFF9030, 0xFF9038),),
            fram_ranges=(),
        )
        # Include real composed-image fp_tools slot 1 -> _qt_tool so default_contract_exceptions()
        # emits function-pages.dismiss_tool_* (verifying it never shadows kb_handler_ext transfer!).
        fp_img = bytearray(b"\xff" * 393216)
        fp_img[FP_TOOLS_TABLE_START + 4 : FP_TOOLS_TABLE_START + 8] = qt_start.to_bytes(
            4, "big"
        )
        fp_dismiss_excs = [
            exc
            for exc in default_contract_exceptions(
                main_image=bytes(fp_img),
                has_key_bus=True,
                has_function_pages=True,
            )
            if exc.id.startswith(f"function-pages.dismiss_tool_0x{qt_start:06x}_")
        ]
        self.assertEqual(
            {exc.entry_or_phase for exc in fp_dismiss_excs},
            {"CANCEL", "TICK", "CLEANUP"},
        )
        plan = replace(
            plan,
            actors={**plan.actors, "quick-tune": qt_actor},
            auxiliary_actors={**plan.auxiliary_actors, "tx-bus": tx_actor},
            exceptions=(*plan.exceptions, *fp_dismiss_excs),
            require_keybus_hit=True,
        )
        er_save = (0x01, 0x02, 0x03, 0x04, 0x44, 0x55, 0x66)

        def _enter_fp_action(b: _StreamBuilder) -> None:
            # key-bus -> modal_key[4] (fp_key returns 0) -> press[1] shift-multi (kb_handler)
            # -> internal helper -> tail-jump _fp_action (kb_handler_ext)
            b.emit(
                "jump",
                pc=0x00CF28,
                addr=entries["press"],
                sp=INIT_SP - 4,
                er=er_save,
            )
            b.emit(
                "call",
                pc=entries["press"] + 4,
                addr=entries["kb_modal_helper"],
                value=entries["press"] + 8,
                sp=INIT_SP - 24,
                er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "call",
                pc=entries["kb_modal_helper"] + 8,
                addr=entries["fp_key"],
                value=entries["kb_modal_helper"] + 12,
                sp=INIT_SP - 28,
                er=(0x01, 0, 0, 0x0402B4, 0x44, 0x55, 0x66),
            )
            b.emit(
                "return",
                pc=entries["fp_key"] + 12,
                addr=entries["kb_modal_helper"] + 12,
                sp=INIT_SP - 24,
                er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "return",
                pc=entries["kb_modal_helper"] + 20,
                addr=entries["press"] + 8,
                sp=INIT_SP - 20,
                er=(0, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "data_read",
                pc=entries["press"] + 10,
                addr=KB_ACTIVE_KEY_CODE,
                value=1,
                width=1,
                sp=INIT_SP - 20,
                er=er_save,
            )
            b.emit(
                "call",
                pc=entries["press"] + 12,
                addr=entries["kb_slot_helper"],
                value=entries["press"] + 16,
                sp=INIT_SP - 24,
                er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "call",
                pc=entries["kb_slot_helper"] + 8,
                addr=entries["sm_press"],
                value=entries["kb_slot_helper"] + 12,
                sp=INIT_SP - 28,
                er=(0x01, 0, 0, 0x040004, 0x44, 0x55, 0x66),
            )
            b.emit(
                "call",
                pc=entries["sm_press"] + 8,
                addr=entries["sm_press"] + 0x20,
                value=entries["sm_press"] + 12,
                sp=INIT_SP - 32,
                er=(0x01, 0, 0, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "jump",
                pc=entries["sm_press"] + 0x28,
                addr=fp_action,
                sp=INIT_SP - 32,
                er=(0x01A1, 0, 0, 0, 0x44, 0x55, 0x66),
            )

        # 1. Exact #271 path: _fp_action (function-pages, primary actor) -> internal helper ->
        #    tail-jump _qt_tool (quick-tune, primary actor) -> qt_settings -> .Lload ->
        #    fram_read_block(0x5b78) + stock routine + auxiliary tx-bus call -> clean return.
        mon_ok = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        _enter_fp_action(b)
        b.emit(
            "call",
            pc=fp_action + 0x10,
            addr=fp_action + 0x80,
            value=fp_action + 0x14,
            sp=INIT_SP - 36,
        )
        b.emit("return", pc=fp_action + 0x88, addr=fp_action + 0x14, sp=INIT_SP - 32)
        b.emit("jump", pc=fp_action + 0x40, addr=qt_start, sp=INIT_SP - 32)
        # quick-tune internal calls qt_settings -> .Lload -> stock fram_read_block(0x5b78)
        b.emit(
            "call",
            pc=qt_start + 0x20,
            addr=qt_start + 0x100,
            value=qt_start + 0x24,
            sp=INIT_SP - 36,
        )
        b.emit(
            "call",
            pc=qt_start + 0x104,
            addr=qt_start + 0x140,
            value=qt_start + 0x108,
            sp=INIT_SP - 40,
        )
        b.emit(
            "call",
            pc=qt_start + 0x150,
            addr=KB_FRAM_READ_BLOCK,
            value=qt_start + 0x154,
            sp=INIT_SP - 48,
        )
        b.emit(
            "fram_read",
            board="fram",
            pc=0x003976,
            initiator_pc=0x0037AE,
            addr=0x5B78,
            value=0xFF,
            width=1,
            sp=INIT_SP - 52,
        )
        b.emit(
            "return",
            pc=KB_FRAM_READ_BLOCK + 0x38,
            addr=qt_start + 0x154,
            sp=INIT_SP - 44,
        )
        b.emit("return", pc=qt_start + 0x170, addr=qt_start + 0x108, sp=INIT_SP - 36)
        b.emit("return", pc=qt_start + 0x120, addr=qt_start + 0x24, sp=INIT_SP - 32)
        # Higher-level stock call from quick-tune owns its own stock FRAM writes
        b.emit(
            "call",
            pc=qt_start + 0x30,
            addr=0x006C1C,
            value=qt_start + 0x34,
            sp=INIT_SP - 36,
        )
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=0x0037F0,
            addr=0x015A,
            value=0x01,
            width=1,
            sp=INIT_SP - 40,
        )
        b.emit("return", pc=0x006D00, addr=qt_start + 0x34, sp=INIT_SP - 32)
        # Cross-actor call from quick-tune into auxiliary tx-bus
        b.emit(
            "call",
            pc=qt_start + 0x40,
            addr=tx_start + 4,
            value=qt_start + 0x44,
            sp=INIT_SP - 36,
        )
        b.emit("return", pc=tx_start + 0x20, addr=qt_start + 0x44, sp=INIT_SP - 32)
        # _qt_tool returns directly to shift-multi caller (matching _fp_action tail-jump)
        b.emit(
            "return",
            pc=qt_start + 0x60,
            addr=entries["sm_press"] + 12,
            sp=INIT_SP - 28,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["sm_press"] + 16,
            addr=entries["kb_slot_helper"] + 12,
            sp=INIT_SP - 24,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["kb_slot_helper"] + 20,
            addr=entries["press"] + 16,
            sp=INIT_SP - 20,
            er=(1, 0, 0, 0, 0x44, 0x55, 0x66),
        )
        b.emit(
            "return",
            pc=entries["press"] + 28,
            addr=0x00CF30,
            sp=INIT_SP,
            er=er_save,
        )
        mon_ok.feed_all(b.events)
        mon_ok.finalize()

        # 2. Negative check: function-pages itself reading 0x5b78 STILL fails on function-pages.
        mon_fp_bad = AcceptanceContractMonitor(plan)
        b_fp = _StreamBuilder()
        _enter_fp_action(b_fp)
        b_fp.emit(
            "call",
            pc=fp_action + 0x20,
            addr=KB_FRAM_READ_BLOCK,
            value=fp_action + 0x24,
            sp=INIT_SP - 36,
        )
        b_fp.emit(
            "fram_read",
            board="fram",
            pc=0x003976,
            initiator_pc=0x0037AE,
            addr=0x5B78,
            value=0xFF,
            width=1,
            sp=INIT_SP - 40,
        )
        with self.assertRaises(ContractFailure) as ctx_fp:
            mon_fp_bad.feed_all(b_fp.events)
        self.assertEqual(ctx_fp.exception.rule, "fram.unauthorized")
        self.assertEqual(ctx_fp.exception.patch, "function-pages")

        # 3. Negative check: after tail-jump to quick-tune, unauthorized FRAM fails on quick-tune.
        mon_qt_bad = AcceptanceContractMonitor(plan)
        b_qt = _StreamBuilder()
        _enter_fp_action(b_qt)
        b_qt.emit("jump", pc=fp_action + 0x40, addr=qt_start, sp=INIT_SP - 32)
        b_qt.emit(
            "call",
            pc=qt_start + 0x20,
            addr=KB_FRAM_READ_BLOCK,
            value=qt_start + 0x24,
            sp=INIT_SP - 36,
        )
        b_qt.emit(
            "fram_read",
            board="fram",
            pc=0x003976,
            initiator_pc=0x0037AE,
            addr=0x6000,
            value=0xFF,
            width=1,
            sp=INIT_SP - 40,
        )
        with self.assertRaises(ContractFailure) as ctx_qt:
            mon_qt_bad.feed_all(b_qt.events)
        self.assertEqual(ctx_qt.exception.rule, "fram.unauthorized")
        self.assertEqual(ctx_qt.exception.patch, "quick-tune")

        # 4. Negative check: nested call to quick-tune does NOT leak FRAM rights back to function-pages.
        mon_leak = AcceptanceContractMonitor(plan)
        b_leak = _StreamBuilder()
        _enter_fp_action(b_leak)
        b_leak.emit(
            "call",
            pc=fp_action + 0x30,
            addr=qt_start,
            value=fp_action + 0x34,
            sp=INIT_SP - 36,
        )
        b_leak.emit(
            "call",
            pc=qt_start + 0x20,
            addr=KB_FRAM_READ_BLOCK,
            value=qt_start + 0x24,
            sp=INIT_SP - 40,
        )
        b_leak.emit(
            "fram_read",
            board="fram",
            pc=0x003976,
            initiator_pc=0x0037AE,
            addr=0x5B78,
            value=0xFF,
            width=1,
            sp=INIT_SP - 44,
        )
        b_leak.emit(
            "return",
            pc=KB_FRAM_READ_BLOCK + 0x38,
            addr=qt_start + 0x24,
            sp=INIT_SP - 36,
        )
        b_leak.emit(
            "return",
            pc=qt_start + 0x60,
            addr=fp_action + 0x34,
            sp=INIT_SP - 32,
        )
        b_leak.emit(
            "call",
            pc=fp_action + 0x38,
            addr=KB_FRAM_READ_BLOCK,
            value=fp_action + 0x3C,
            sp=INIT_SP - 36,
        )
        b_leak.emit(
            "fram_read",
            board="fram",
            pc=0x003976,
            initiator_pc=0x0037AE,
            addr=0x5B78,
            value=0xFF,
            width=1,
            sp=INIT_SP - 40,
        )
        with self.assertRaises(ContractFailure) as ctx_leak:
            mon_leak.feed_all(b_leak.events)
        self.assertEqual(ctx_leak.exception.rule, "fram.unauthorized")
        self.assertEqual(ctx_leak.exception.patch, "function-pages")

    def test_keybus_f_preview_mbh1_get_desc_and_counterexamples(self) -> None:
        """kb_f_preview allows read-only menu-bus MBH1 mb_api_get_desc (0x051190) and denies mutating/absent calls."""
        base_plan, entries = self._build_keybus_composed_image()
        er2_payload = 0xFF2494
        post_fmt_er = (0, 0, er2_payload + 124, 0, 0x44, 0x55, 0x66)
        fav_preview = 0x040900
        fav_preview_mb = 0x0439B0
        mb_entry_start = 0x053700
        mb_entry_end = 0x053FC0

        fav_actor = ActorPlan(
            name="menu-favorites",
            code_ranges=((0x040600, 0x040BA0), (0x043800, 0x043C00)),
            ram_ranges=((0xFF9000, 0xFF9008), (0xFF9590, 0xFF9594)),
            fram_ranges=((0x5800, 0x5804), (0x5BF0, 0x5BF4)),
        )
        mb_actor = ActorPlan(
            name="menu-bus",
            code_ranges=((0x051188, 0x05119C), (mb_entry_start, mb_entry_end)),
            ram_ranges=(),
            fram_ranges=(),
        )

        img_with_mbh1 = bytearray(b"\xff" * 393216)
        img_with_mbh1[MB_HELPER_ABI_ADDR : MB_HELPER_ABI_ADDR + 4] = MB_HELPER_MAGIC
        mb_excs = default_contract_exceptions(
            main_image=bytes(img_with_mbh1),
            has_key_bus=True,
            has_menu_bus=True,
        )
        mb_ids = {exc.id for exc in mb_excs}
        self.assertIn("menu-favorites.f_preview_mbh1_get_desc", mb_ids)
        self.assertIn("shift-multi.f_preview_mbh1_get_desc", mb_ids)

        kb = base_plan.keybus
        assert kb is not None
        new_f_preview = {
            0: (fav_preview, "menu-favorites"),
            2: (entries["sm_f_preview"], "shift-multi"),
        }
        plan_with_mb = replace(
            base_plan,
            actors={**base_plan.actors, "menu-favorites": fav_actor},
            auxiliary_actors={**base_plan.auxiliary_actors, "menu-bus": mb_actor},
            exceptions=tuple(mb_excs),
            keybus=replace(kb, tables={**kb.tables, "f_preview": new_f_preview}),
            require_keybus_hit=True,
        )

        def _build_preview_stream(
            *,
            fav_target: int = MB_API_GET_DESC,
            sm_target: int = MB_API_GET_DESC,
        ) -> _StreamBuilder:
            b = _StreamBuilder()
            b.emit(
                "call",
                pc=0x022F62,
                addr=entries["f_preview"],
                value=0x022F66,
                sp=INIT_SP - 4,
            )
            b.emit(
                "call",
                pc=entries["f_preview"] + 4,
                addr=KB_SOFTKEY_FORMAT,
                value=entries["f_preview"] + 8,
                sp=INIT_SP - 8,
            )
            b.emit(
                "return",
                pc=KB_SOFTKEY_FORMAT + 16,
                addr=entries["f_preview"] + 8,
                sp=INIT_SP - 4,
                er=post_fmt_er,
            )
            # f_preview[0]: menu-favorites -> fav_preview_mb -> mb_api_get_desc (0x051190) -> jmp _mb_api_get_desc
            b.emit(
                "call",
                pc=entries["f_preview"] + 16,
                addr=fav_preview,
                value=entries["f_preview"] + 20,
                sp=INIT_SP - 24,
                er=(0, 0, er2_payload, 0x040284, 0x44, 0x55, 0x66),
            )
            b.emit(
                "call",
                pc=fav_preview + 0x50,
                addr=fav_preview_mb,
                value=fav_preview + 0x54,
                sp=INIT_SP - 28,
            )
            b.emit(
                "call",
                pc=fav_preview_mb + 0x20,
                addr=fav_target,
                value=fav_preview_mb + 0x24,
                sp=INIT_SP - 32,
            )
            b.emit(
                "jump",
                pc=fav_target,
                addr=mb_entry_start + 0x200,
                sp=INIT_SP - 32,
            )
            b.emit(
                "call",
                pc=mb_entry_start + 0x204,
                addr=mb_entry_start + 0x40,
                value=mb_entry_start + 0x208,
                sp=INIT_SP - 36,
            )
            b.emit(
                "return",
                pc=mb_entry_start + 0x50,
                addr=mb_entry_start + 0x208,
                sp=INIT_SP - 32,
            )
            b.emit(
                "return",
                pc=mb_entry_start + 0x210,
                addr=fav_preview_mb + 0x24,
                sp=INIT_SP - 28,
            )
            b.emit(
                "return",
                pc=fav_preview_mb + 0x40,
                addr=fav_preview + 0x54,
                sp=INIT_SP - 24,
            )
            b.emit(
                "return",
                pc=fav_preview + 0x60,
                addr=entries["f_preview"] + 20,
                sp=INIT_SP - 20,
                er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
            )
            # f_preview[2]: shift-multi -> sm_preview_mb -> mb_api_get_desc (0x051190)
            b.emit(
                "call",
                pc=entries["f_preview"] + 16,
                addr=entries["sm_f_preview"],
                value=entries["f_preview"] + 20,
                sp=INIT_SP - 24,
                er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
            )
            b.emit(
                "call",
                pc=entries["sm_f_preview"] + 0x10,
                addr=sm_target,
                value=entries["sm_f_preview"] + 0x14,
                sp=INIT_SP - 28,
            )
            b.emit(
                "jump",
                pc=sm_target,
                addr=mb_entry_start + 0x200,
                sp=INIT_SP - 28,
            )
            b.emit(
                "return",
                pc=mb_entry_start + 0x210,
                addr=entries["sm_f_preview"] + 0x14,
                sp=INIT_SP - 24,
            )
            b.emit(
                "return",
                pc=entries["sm_f_preview"] + 0x20,
                addr=entries["f_preview"] + 20,
                sp=INIT_SP - 20,
                er=(0, 0, er2_payload, 0, 0x44, 0x55, 0x66),
            )
            b.emit(
                "return",
                pc=entries["f_preview"] + 28,
                addr=0x022F66,
                sp=INIT_SP,
                er=post_fmt_er,
            )
            return b

        # 1. Passing: both menu-favorites and shift-multi call read-only mb_api_get_desc (0x051190).
        mon_ok = AcceptanceContractMonitor(plan_with_mb)
        mon_ok.feed_all(_build_preview_stream().events)
        mon_ok.finalize()

        # 2. Counterexample: mutating mb_api_step_and_commit (0x051194) MUST fail in kb_f_preview.
        mon_mut = AcceptanceContractMonitor(plan_with_mb)
        with self.assertRaises(ContractFailure) as ctx_mut:
            mon_mut.feed_all(_build_preview_stream(sm_target=0x051194).events)
        self.assertEqual(ctx_mut.exception.rule, "exec.unexpected_call")
        self.assertEqual(ctx_mut.exception.patch, "shift-multi")
        self.assertEqual(ctx_mut.exception.addr, 0x051194)

        # 3. Counterexample: without menu-bus MBH1 marker in image, 0x051190 MUST still fail.
        no_mb_excs = default_contract_exceptions(
            main_image=bytes(b"\xff" * 393216),
            has_key_bus=True,
            has_menu_bus=True,
        )
        self.assertNotIn(
            "menu-favorites.f_preview_mbh1_get_desc", {exc.id for exc in no_mb_excs}
        )
        plan_no_mbh1 = replace(plan_with_mb, exceptions=tuple(no_mb_excs))
        mon_no_mbh1 = AcceptanceContractMonitor(plan_no_mbh1)
        with self.assertRaises(ContractFailure) as ctx_no_mb:
            mon_no_mbh1.feed_all(_build_preview_stream().events)
        self.assertEqual(ctx_no_mb.exception.rule, "exec.unexpected_call")
        self.assertEqual(ctx_no_mb.exception.patch, "menu-favorites")
        self.assertEqual(ctx_no_mb.exception.addr, MB_API_GET_DESC)

    def test_observed_sim_stops_feeding_after_contract_failure(self) -> None:
        """Once a ContractFailure fires, subsequent teardown step_ms() calls do not cascade secondary failures."""
        plan, entries = self._build_keybus_composed_image()
        er2_payload = 0xFF2494
        post_fmt_er = (0, 0, er2_payload + 124, 0, 0x44, 0x55, 0x66)

        b_fail = _StreamBuilder()
        b_fail.emit(
            "call",
            pc=0x022F62,
            addr=entries["f_preview"],
            value=0x022F66,
            sp=INIT_SP - 4,
        )
        b_fail.emit(
            "call",
            pc=entries["f_preview"] + 4,
            addr=KB_SOFTKEY_FORMAT,
            value=entries["f_preview"] + 8,
            sp=INIT_SP - 8,
        )
        b_fail.emit(
            "return",
            pc=KB_SOFTKEY_FORMAT + 16,
            addr=entries["f_preview"] + 8,
            sp=INIT_SP - 4,
            er=post_fmt_er,
        )
        b_fail.emit(
            "call",
            pc=entries["f_preview"] + 16,
            addr=entries["sm_f_preview"],
            value=entries["f_preview"] + 20,
            sp=INIT_SP - 24,
            er=(0, 0, er2_payload, 0x04028C, 0x44, 0x55, 0x66),
        )
        # Triggers exec.unexpected_call while sm_f_preview frame is still active.
        b_fail.emit(
            "call",
            pc=entries["sm_f_preview"] + 8,
            addr=0x051194,
            value=entries["sm_f_preview"] + 12,
            sp=INIT_SP - 28,
        )

        # Unrelated later return that would cause exec.unmatched_return if fed into the failed monitor.
        b_later = _StreamBuilder()
        b_later.emit("return", pc=0x02960A, addr=0x050146, sp=INIT_SP - 8)

        batches = [list(b_fail.events), list(b_later.events)]
        disable_calls = 0

        class _ObsErr(RuntimeError):
            pass

        class _FakeRadioSim:
            def __init__(self, main_img: bytes, panel_img: bytes) -> None:
                self._step_calls = 0

            def enable_observer(
                self, rules: Any, *, max_events: int = 0, observe_fram: bool = True
            ) -> None:
                return None

            def disable_observer(self) -> None:
                nonlocal disable_calls
                disable_calls += 1

            def drain_observer_events(self) -> list[Any]:
                return batches.pop(0) if batches else []

            def observer_status(self) -> Any:
                return types.SimpleNamespace(
                    epoch=1, dropped=0, capacity=1024, total_matched=0
                )

            def step_ms(self, ms: int) -> None:
                self._step_calls += 1

        fake_mod = types.SimpleNamespace(
            RadioSim=_FakeRadioSim,
            SimObserverError=_ObsErr,
            ObsRule=lambda *a, **k: (a, k),
            OBS_ABI_VERSION=OBSERVER_ABI_VERSION,
            OBS_BOARD_MAIN=1,
            OBS_BOARD_PANEL=2,
            OBS_WATCH_READ=1,
            OBS_WATCH_WRITE=2,
            OBS_WATCH_CONTROL=16,
            OBS_WATCH_ORIGIN=32,
            OBS_WATCH_DEST=64,
        )
        mon = AcceptanceContractMonitor(plan)
        sim = create_observed_sim(fake_mod, b"\xff" * 16, b"\xff" * 16, plan, mon)

        with self.assertRaises(ContractFailure) as ctx:
            sim.step_ms(50)
        self.assertEqual(ctx.exception.rule, "exec.unexpected_call")
        self.assertTrue(mon.failed)
        self.assertEqual(disable_calls, 1)

        # Teardown step_ms() (e.g. RadioTestCase.hold() finally block) must NOT raise a cascaded error.
        sim.step_ms(260)
        self.assertEqual(sim._step_calls, 2)
        self.assertEqual(len(batches), 1)

    def test_observed_checkpoint_restore_and_cached_snapshot_bypass(self) -> None:
        """Observed checkpoint restore restores monitor state; foreign restores fail; cached_snapshot bypasses."""

        class _ObsErr(RuntimeError):
            pass

        class _FakeStatus:
            def __init__(self, epoch: int) -> None:
                self.epoch = epoch
                self.dropped = 0
                self.capacity = 1024
                self.total_matched = 0

        class _FakeRadioSim:
            def __init__(self, main_img: bytes, panel_img: bytes) -> None:
                self._epoch = 1
                self._snap_seq = 0
                self._known: set[bytes] = set()
                self._ram: dict[int, int] = {}

            def enable_observer(
                self, rules: Any, *, max_events: int = 0, observe_fram: bool = True
            ) -> None:
                return None

            def disable_observer(self) -> None:
                return None

            def drain_observer_events(self) -> list[Any]:
                return []

            def observer_status(self) -> _FakeStatus:
                return _FakeStatus(self._epoch)

            def read_main_ram(self, addr: int) -> int:
                return self._ram.get(addr, 0)

            def step_ms(self, ms: int) -> None:
                return None

            def snapshot(self) -> bytes:
                self._snap_seq += 1
                raw = f"snap-{self._snap_seq}".encode()
                self._known.add(raw)
                return raw

            def restore(self, snapshot: bytes) -> None:
                raise _ObsErr("plain restore rejected")

            def restore_observed_checkpoint(self, snapshot: bytes) -> None:
                if snapshot == b"poked-ram":
                    self._ram[LC_PENDING_CANCEL] = 7
                    for i, b_val in enumerate(
                        (0xFFFFFF05).to_bytes(4, "big") + b"\x00\x01\x01\x00"
                    ):
                        self._ram[SB_HEADER_START + i] = b_val
                    self._epoch += 1
                    return
                if snapshot not in self._known:
                    raise _ObsErr("unknown checkpoint")
                self._epoch += 1

        fake_mod = types.SimpleNamespace(
            RadioSim=_FakeRadioSim,
            SimObserverError=_ObsErr,
            ObsRule=lambda *a, **k: (a, k),
            OBS_ABI_VERSION=OBSERVER_ABI_VERSION,
            OBS_BOARD_MAIN=1,
            OBS_BOARD_PANEL=2,
            OBS_WATCH_READ=1,
            OBS_WATCH_WRITE=2,
            OBS_WATCH_CONTROL=16,
            OBS_WATCH_ORIGIN=32,
            OBS_WATCH_DEST=64,
        )
        plan = _make_plan()
        mon = AcceptanceContractMonitor(plan)
        sim = create_observed_sim(fake_mod, b"\xff" * 16, b"\xff" * 16, plan, mon)
        mon._sb.phase = 2
        mon._sb.token = 0x104
        mon._lc_init_completed_in_epoch = False
        ckpt_a = sim.snapshot()
        mon._sb.phase = 1
        mon._sb.token = 0
        mon._lc_init_completed_in_epoch = True
        _ckpt_b = sim.snapshot()
        # Restore earlier checkpoint A -> monitor state matches A, and fallback baseline refreshes to A!
        sim.restore(ckpt_a)
        self.assertEqual(mon._sb.phase, 2)
        self.assertEqual(mon._sb.token, 0x104)
        self.assertFalse(mon._lc_init_completed_in_epoch)
        self.assertEqual(mon._epoch, 2)
        # Immediate in-place MAIN RAM poke after restoring A keeps A's non-header state (not B's!)
        sim.restore(b"poked-ram")
        self.assertFalse(mon._lc_init_completed_in_epoch)
        self.assertEqual(mon._lc_pending_queued, 7)
        self.assertEqual(mon._sb.generation, 0xFFFFFF)
        self.assertEqual(mon._sb.phase, 1)
        # Foreign snapshot MUST still be rejected!
        with self.assertRaises(ContractFailure) as ctx:
            sim.restore(b"foreign-snap")
        self.assertEqual(ctx.exception.rule, "observer.restore_rejected")

        # AcceptanceSession.cached_snapshot bypasses caching when assert_contracts is set
        from tools.acceptance import AcceptanceSession

        calls = 0

        def _produce() -> bytes:
            nonlocal calls
            calls += 1
            return f"fresh-{calls}".encode()

        session = AcceptanceSession(
            stock_main=b"\xff" * 16,
            stock_panel=b"\xff" * 16,
            radiosim_mod=fake_mod,
            assert_contracts=("lifecycle-bus",),
        )
        self.assertEqual(session.cached_snapshot("prep", _produce), b"fresh-1")
        self.assertEqual(session.cached_snapshot("prep", _produce), b"fresh-2")
        self.assertEqual(calls, 2)

    def test_actor_declarative_fram_access_read_write_enforcement(self) -> None:
        base_plan = _make_plan(include_fp=False)
        probe = replace(
            base_plan.actors["probe"],
            fram_ranges=(),
            fram_read_ranges=((0x5600, 0x560E),),
            fram_write_ranges=((0x016E, 0x0171),),
        )
        plan = replace(base_plan, actors={**base_plan.actors, "probe": probe})

        # Allowed: read on read-only range, wren + write on write-only range.
        mon_ok = AcceptanceContractMonitor(plan)
        b = _StreamBuilder()
        b.emit(
            "fram_read",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 4,
            addr=0x5600,
            value=0x4D,
            width=1,
        )
        b.emit(
            "fram_wren",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 8,
            addr=0,
            value=0,
            width=0,
        )
        b.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 8,
            addr=0x016E,
            value=0x0A,
            width=1,
        )
        mon_ok.feed_all(b.events)
        self.assertEqual(mon_ok.stats.fram_events, 3)

        # Denied: write to a read-only fram_access range.
        mon_bad_w = AcceptanceContractMonitor(plan)
        bw = _StreamBuilder()
        bw.emit(
            "fram_write",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 4,
            addr=0x5600,
            value=0x4D,
            width=1,
        )
        with self.assertRaises(ContractFailure) as ctx_w:
            mon_bad_w.feed_all(bw.events)
        self.assertEqual(ctx_w.exception.rule, "fram.unauthorized")

        # Denied: read from a write-only fram_access range.
        mon_bad_r = AcceptanceContractMonitor(plan)
        br = _StreamBuilder()
        br.emit(
            "fram_read",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 8,
            addr=0x016E,
            value=0x0A,
            width=1,
        )
        with self.assertRaises(ContractFailure) as ctx_r:
            mon_bad_r.feed_all(br.events)
        self.assertEqual(ctx_r.exception.rule, "fram.unauthorized")

        # Denied: fram_wren when actor only has read-only fram_access.
        ro_probe = replace(
            base_plan.actors["probe"],
            fram_ranges=(),
            fram_read_ranges=((0x5600, 0x560E),),
            fram_write_ranges=(),
        )
        ro_plan = replace(base_plan, actors={**base_plan.actors, "probe": ro_probe})
        mon_bad_wren = AcceptanceContractMonitor(ro_plan)
        bwren = _StreamBuilder()
        bwren.emit(
            "fram_wren",
            board="fram",
            pc=0x003946,
            initiator_pc=PROBE_ENTRY + 4,
            addr=0,
            value=0,
            width=0,
        )
        with self.assertRaises(ContractFailure) as ctx_wren:
            mon_bad_wren.feed_all(bwren.events)
        self.assertEqual(ctx_wren.exception.rule, "fram.unauthorized")

    def test_poke_main_ram_observed_safe_and_bounds_checked(self) -> None:
        """RadioTestCase.poke_main_ram performs a single-shot observed-safe RAM poke."""
        from tools.acceptance import RadioTestCase

        class _ObsErr(RuntimeError):
            pass

        class _FakeStatus:
            def __init__(self, epoch: int) -> None:
                self.epoch = epoch
                self.dropped = 0
                self.capacity = 1024
                self.total_matched = 0

        class _FakeRamSim:
            def __init__(self, main_img: bytes, panel_img: bytes) -> None:
                self._epoch = 1
                self._header = b"HDR!"
                # Distinct 0x600-byte prefix so snapshot.count(block) == 1
                self._ram = bytearray(
                    ((i * 37) ^ ((i >> 8) * 19) ^ 13) & 0xFF for i in range(0xA000)
                )

            def enable_observer(
                self, rules: Any, *, max_events: int = 0, observe_fram: bool = True
            ) -> None:
                return None

            def disable_observer(self) -> None:
                return None

            def drain_observer_events(self) -> list[Any]:
                return []

            def observer_status(self) -> _FakeStatus:
                return _FakeStatus(self._epoch)

            def read_main_ram(self, addr: int) -> int:
                return self._ram[addr - 0xFF2000]

            def read_main_ram_bytes(self, addr: int, length: int) -> bytes:
                off = addr - 0xFF2000
                return bytes(self._ram[off : off + length])

            def step_ms(self, ms: int) -> None:
                return None

            def snapshot(self) -> bytes:
                return self._header + bytes(self._ram)

            def restore(self, snapshot: bytes) -> None:
                raise _ObsErr("plain restore rejected")

            def restore_observed_checkpoint(self, snapshot: bytes) -> None:
                if not snapshot.startswith(self._header):
                    raise _ObsErr("bad snapshot header")
                self._ram[:] = snapshot[len(self._header) :]
                self._epoch += 1

        fake_mod = types.SimpleNamespace(
            RadioSim=_FakeRamSim,
            SimObserverError=_ObsErr,
            ObsRule=lambda *a, **k: (a, k),
            OBS_ABI_VERSION=OBSERVER_ABI_VERSION,
            OBS_BOARD_MAIN=1,
            OBS_BOARD_PANEL=2,
            OBS_WATCH_READ=1,
            OBS_WATCH_WRITE=2,
            OBS_WATCH_CONTROL=16,
            OBS_WATCH_ORIGIN=32,
            OBS_WATCH_DEST=64,
        )
        plan = _make_plan()
        mon = AcceptanceContractMonitor(plan)
        sim = create_observed_sim(fake_mod, b"\xff" * 16, b"\xff" * 16, plan, mon)

        class _Harness(RadioTestCase):
            def runTest(self) -> None:
                return None

        case = _Harness()
        case.sim = sim

        clean = sim.snapshot()
        sim.step_ms(50)
        case.poke_main_ram(0xFF2023, b"\x82")
        self.assertEqual(case.ram(0xFF2023), b"\x82")
        sim.step_ms(80)
        sim.restore(clean)
        self.assertNotEqual(case.ram(0xFF2023), b"\x82")

        # Empty write is a safe no-op; out-of-range addresses fail fast.
        case.poke_main_ram(0xFF2023, b"")
        with self.assertRaises(ValueError):
            case.poke_main_ram(0xFF1FFF, b"\x00")
        with self.assertRaises(ValueError):
            case.poke_main_ram(0xFFBFFF, b"\x00\x01")


# ----------------------------------------------------------------------
# Static AST guard against post-step mutated-snapshot sim.restore() calls
# ----------------------------------------------------------------------

# Taint state per local variable: (mutated, stale_after_step)
# - (False, False): unmodified snapshot captured with no intervening step
# - (False, True):  unmodified snapshot checkpoint (always safe to restore)
# - (True, False):  mutated snapshot captured with no intervening step (safe 1-shot poke)
# - (True, True):   mutated snapshot after a step or from a non-fresh source (REJECTED)
_SnapTaint = tuple[bool, bool]

_PURE_SELF_METHODS = frozenset(
    {
        "assertAlmostEqual",
        "assertEqual",
        "assertFalse",
        "assertGreater",
        "assertGreaterEqual",
        "assertIn",
        "assertIs",
        "assertIsInstance",
        "assertIsNone",
        "assertIsNot",
        "assertIsNotNone",
        "assertLess",
        "assertLessEqual",
        "assertNotAlmostEqual",
        "assertNotEqual",
        "assertNotIn",
        "assertRaises",
        "assertRegex",
        "assertTrue",
        "assert_dual_tx_meter",
        "assert_fram",
        "assert_in_flist",
        "assert_in_menu",
        "assert_lcd_changed",
        "assert_lcd_unchanged",
        "assert_no_toast",
        "assert_on_operating_screen",
        "assert_ram",
        "assert_softkey",
        "assert_softkeys",
        "assert_sub_line",
        "assert_toast",
        "assert_wdt_healthy",
        "dsp",
        "dual_tx_meter",
        "fail",
        "flist_selected_label",
        "focused_softkey",
        "format_screen_debug",
        "fram",
        "in_flist",
        "lcd",
        "menu_index",
        "menu_state",
        "mods_selected_label",
        "on_operating_screen",
        "operating_payload",
        "panel_ram",
        "ram",
        "softkeys",
        "subTest",
        "sub_line",
        "toast",
        "toast_timer",
    }
)

_PURE_SIM_METHODS = frozenset(
    {
        "dsp_rt_status",
        "dsp_summary",
        "fram_bytes",
        "lcd_bytes",
        "main_io_shadow",
        "observer_status",
        "read_dsp_dvs_nor",
        "read_dsp_l2",
        "read_main_ram",
        "read_main_ram_bytes",
        "read_panel_ram",
        "status",
    }
)

_PURE_BUILTINS = frozenset(
    {
        "abs",
        "bool",
        "bytearray",
        "bytes",
        "chr",
        "dict",
        "enumerate",
        "getattr",
        "hasattr",
        "hex",
        "int",
        "isinstance",
        "len",
        "list",
        "max",
        "memoryview",
        "min",
        "ord",
        "range",
        "repr",
        "set",
        "slice",
        "str",
        "sum",
        "tuple",
        "zip",
    }
)

_PURE_VALUE_METHODS = frozenset(
    {
        "append",
        "clear",
        "copy",
        "count",
        "decode",
        "encode",
        "endswith",
        "extend",
        "find",
        "from_bytes",
        "fromhex",
        "hex",
        "index",
        "insert",
        "lstrip",
        "pop",
        "replace",
        "rstrip",
        "startswith",
        "strip",
        "to_bytes",
    }
)

_MUTATING_SEQ_METHODS = frozenset({"append", "clear", "extend", "insert", "pop"})


def _join_taint(a: _SnapTaint | None, b: _SnapTaint | None) -> _SnapTaint | None:
    if a is None:
        return b
    if b is None:
        return a
    return (a[0] or b[0], a[1] or b[1])


def _join_envs(
    a: dict[str, _SnapTaint], b: dict[str, _SnapTaint]
) -> dict[str, _SnapTaint]:
    merged: dict[str, _SnapTaint] = {}
    for key in set(a) | set(b):
        joined = _join_taint(a.get(key), b.get(key))
        if joined is not None:
            merged[key] = joined
    return merged


def _mark_stepped(env: dict[str, _SnapTaint]) -> None:
    for name, (mutated, _stale) in list(env.items()):
        env[name] = (mutated, True)


def _is_sim_expr(node: ast.AST) -> bool:
    if isinstance(node, ast.Name):
        return node.id in ("sim", "obs_sim")
    return isinstance(node, ast.Attribute) and node.attr == "sim"


def _is_snapshot_call(node: ast.AST) -> bool:
    return (
        isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "snapshot"
        and _is_sim_expr(node.func.value)
        and not node.args
        and not node.keywords
    )


def _is_restore_call(node: ast.AST) -> bool:
    return (
        isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "restore"
        and _is_sim_expr(node.func.value)
        and bool(node.args)
    )


def _is_pure_call(call: ast.Call) -> bool:
    func = call.func
    if isinstance(func, ast.Name):
        return func.id in _PURE_BUILTINS
    if isinstance(func, ast.Attribute):
        if isinstance(func.value, ast.Name) and func.value.id == "self":
            return func.attr in _PURE_SELF_METHODS
        if _is_sim_expr(func.value):
            return func.attr in _PURE_SIM_METHODS
        return func.attr in _PURE_VALUE_METHODS
    return False


def _find_post_step_mutated_restores(
    source: str, filename: str = "<input>"
) -> list[str]:
    """Return lint violations for post-step mutated-snapshot sim.restore() calls."""
    tree = ast.parse(source, filename=filename)
    violations: list[tuple[int, str]] = []
    seen_lines: set[int] = set()

    def _record(lineno: int, msg: str) -> None:
        if lineno not in seen_lines:
            seen_lines.add(lineno)
            violations.append((lineno, f"{filename}:{lineno}: {msg}"))

    def _eval_expr(node: ast.AST, env: dict[str, _SnapTaint]) -> _SnapTaint | None:
        if isinstance(node, ast.Name):
            return env.get(node.id)
        if isinstance(node, ast.Constant):
            if isinstance(node.value, (bytes, bytearray)):
                return (True, True)
            return None
        if isinstance(node, ast.Call):
            if _is_snapshot_call(node):
                return (False, False)
            if _is_restore_call(node):
                arg_node = node.args[0]
                arg_taint = _eval_expr(arg_node, env)
                for extra in node.args[1:]:
                    _eval_expr(extra, env)
                for kw in node.keywords:
                    _eval_expr(kw.value, env)
                if arg_taint == (True, True):
                    _record(
                        node.lineno,
                        "post-step mutated-snapshot sim.restore() fails under --assert-contracts "
                        "(use self.poke_main_ram() for 1-shot RAM pokes and restore an unmodified snapshot checkpoint)",
                    )
                elif arg_taint != (True, False):
                    # Restoring an unmodified checkpoint invalidates any prior fresh-snapshot pokes.
                    _mark_stepped(env)
                    if isinstance(arg_node, ast.Name) and arg_node.id in env:
                        env[arg_node.id] = (False, False)
                return None

            arg_taints = [_eval_expr(a, env) for a in node.args]
            for kw in node.keywords:
                _eval_expr(kw.value, env)

            if isinstance(node.func, ast.Name) and node.func.id == "bytearray":
                src = arg_taints[0] if arg_taints else None
                if src is not None:
                    return (True, src[1])
                return (True, True)

            if isinstance(node.func, ast.Name) and node.func.id in (
                "bytes",
                "memoryview",
            ):
                if arg_taints and arg_taints[0] is not None:
                    return arg_taints[0]
                return (True, True)

            if isinstance(node.func, ast.Attribute):
                recv_taint = _eval_expr(node.func.value, env)
                if node.func.attr in _MUTATING_SEQ_METHODS and isinstance(
                    node.func.value, ast.Name
                ):
                    cur = env.get(node.func.value.id)
                    env[node.func.value.id] = (True, cur[1] if cur else True)
                if not _is_pure_call(node):
                    _mark_stepped(env)
                elif node.func.attr in ("copy", "replace") and recv_taint is not None:
                    return (True, recv_taint[1])
                return None

            _eval_expr(node.func, env)
            if not _is_pure_call(node):
                _mark_stepped(env)
            return None

        if isinstance(node, ast.Subscript):
            val_taint = _eval_expr(node.value, env)
            _eval_expr(node.slice, env)
            if val_taint is not None and isinstance(node.slice, ast.Slice):
                return (True, val_taint[1])
            return None

        if isinstance(node, ast.BinOp):
            left = _eval_expr(node.left, env)
            right = _eval_expr(node.right, env)
            joined = _join_taint(left, right)
            if joined is not None and isinstance(node.op, ast.Add):
                return (True, joined[1])
            return None

        if isinstance(node, ast.IfExp):
            _eval_expr(node.test, env)
            return _join_taint(_eval_expr(node.body, env), _eval_expr(node.orelse, env))

        if isinstance(node, ast.NamedExpr):
            val = _eval_expr(node.value, env)
            if val is not None:
                env[node.target.id] = val
            else:
                env.pop(node.target.id, None)
            return val

        # Walk remaining child expressions for nested calls/steps.
        for child in ast.iter_child_nodes(node):
            if isinstance(child, ast.expr):
                _eval_expr(child, env)
        return None

    def _assign_target(
        target: ast.AST, taint: _SnapTaint | None, env: dict[str, _SnapTaint]
    ) -> None:
        if isinstance(target, ast.Name):
            if taint is not None:
                env[target.id] = taint
            else:
                env.pop(target.id, None)
        elif isinstance(target, ast.Subscript):
            _eval_expr(target.slice, env)
            if isinstance(target.value, ast.Name):
                cur = env.get(target.value.id)
                env[target.value.id] = (True, cur[1] if cur else True)
            else:
                _eval_expr(target.value, env)
        elif isinstance(target, (ast.Tuple, ast.List)):
            for elt in target.elts:
                _assign_target(elt, None, env)
        elif isinstance(target, ast.Starred):
            _assign_target(target.value, None, env)

    def _walk_block(
        stmts: list[ast.stmt], env: dict[str, _SnapTaint]
    ) -> dict[str, _SnapTaint]:
        cur = dict(env)
        for stmt in stmts:
            if isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                # Analyzed separately in its own scope.
                continue
            if isinstance(stmt, ast.Expr):
                _eval_expr(stmt.value, cur)
            elif isinstance(stmt, ast.Assign):
                val = _eval_expr(stmt.value, cur)
                for target in stmt.targets:
                    _assign_target(target, val, cur)
            elif isinstance(stmt, ast.AnnAssign):
                val = _eval_expr(stmt.value, cur) if stmt.value is not None else None
                _assign_target(stmt.target, val, cur)
            elif isinstance(stmt, ast.AugAssign):
                val = _eval_expr(stmt.value, cur)
                if isinstance(stmt.target, ast.Subscript):
                    _assign_target(stmt.target, val, cur)
                elif isinstance(stmt.target, ast.Name):
                    prev = cur.get(stmt.target.id)
                    joined = _join_taint(prev, val)
                    if joined is not None:
                        cur[stmt.target.id] = (True, joined[1])
            elif isinstance(stmt, ast.If):
                _eval_expr(stmt.test, cur)
                then_env = _walk_block(stmt.body, cur)
                else_env = _walk_block(stmt.orelse, cur)
                cur = _join_envs(then_env, else_env)
            elif isinstance(stmt, (ast.For, ast.AsyncFor)):
                _eval_expr(stmt.iter, cur)
                loop_env = dict(cur)
                for _ in range(3):
                    iter_env = dict(loop_env)
                    _assign_target(stmt.target, None, iter_env)
                    after = _walk_block(stmt.body, iter_env)
                    joined = _join_envs(loop_env, after)
                    if joined == loop_env:
                        break
                    loop_env = joined
                cur = _join_envs(loop_env, _walk_block(stmt.orelse, loop_env))
            elif isinstance(stmt, ast.While):
                loop_env = dict(cur)
                for _ in range(3):
                    iter_env = dict(loop_env)
                    _eval_expr(stmt.test, iter_env)
                    after = _walk_block(stmt.body, iter_env)
                    joined = _join_envs(loop_env, after)
                    if joined == loop_env:
                        break
                    loop_env = joined
                cur = _join_envs(loop_env, _walk_block(stmt.orelse, loop_env))
            elif isinstance(stmt, (ast.With, ast.AsyncWith)):
                exit_steps = False
                for item in stmt.items:
                    ctx_taint = _eval_expr(item.context_expr, cur)
                    if not (
                        isinstance(item.context_expr, ast.Call)
                        and _is_pure_call(item.context_expr)
                    ):
                        exit_steps = True
                    if item.optional_vars is not None:
                        _assign_target(item.optional_vars, ctx_taint, cur)
                cur = _walk_block(stmt.body, cur)
                if exit_steps:
                    _mark_stepped(cur)
            elif isinstance(stmt, ast.Try):
                pre = dict(cur)
                after_body = _walk_block(stmt.body, pre)
                branches = [_walk_block(stmt.orelse, after_body)]
                handler_entry = _join_envs(pre, after_body)
                for handler in stmt.handlers:
                    h_env = dict(handler_entry)
                    if handler.name:
                        h_env.pop(handler.name, None)
                    branches.append(_walk_block(handler.body, h_env))
                merged = branches[0]
                for br in branches[1:]:
                    merged = _join_envs(merged, br)
                cur = _walk_block(stmt.finalbody, merged)
            elif isinstance(stmt, ast.Return):
                if stmt.value is not None:
                    _eval_expr(stmt.value, cur)
            elif isinstance(stmt, ast.Assert):
                _eval_expr(stmt.test, cur)
                if stmt.msg is not None:
                    _eval_expr(stmt.msg, cur)
            elif isinstance(stmt, ast.Raise):
                if stmt.exc is not None:
                    _eval_expr(stmt.exc, cur)
                if stmt.cause is not None:
                    _eval_expr(stmt.cause, cur)
            elif isinstance(stmt, ast.Delete):
                for target in stmt.targets:
                    if isinstance(target, ast.Name):
                        cur.pop(target.id, None)
        return cur

    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            _walk_block(node.body, {})

    return [msg for _, msg in sorted(violations)]


class AcceptanceRestoreLintTests(unittest.TestCase):
    """Fast static AST guard catching post-step mutated-snapshot sim.restore() bugs."""

    def test_lint_accepts_safe_patterns_and_rejects_post_step_mutated_restores(
        self,
    ) -> None:
        safe_src = """
class SafeTest:
    def test_ok(self):
        clean = self.sim.snapshot()
        for flag in (0x80, 0x01):
            self.mode()
            self.poke_main_ram(0xFF2023, bytes([flag | 0x02]))
            self.advance(80)
            self.sim.restore(clean)

    def _one_shot_poke(self, addr, data):
        snap = bytearray(self.sim.snapshot())
        block = self.ram(0xFF2000, 0x600)
        self.assertEqual(snap.count(block), 1)
        pos = snap.index(block) + addr - 0xFF2000
        snap[pos : pos + len(data)] = data
        self.sim.restore(bytes(snap))
        self.assert_ram(addr, data)

    def test_loop_resnapshot_ok(self, offset):
        for _ in range(10):
            snap = bytearray(self.sim.snapshot())
            snap[offset] |= 0x10
            self.sim.restore(bytes(snap))
            self.advance(1)
"""
        self.assertEqual(_find_post_step_mutated_restores(safe_src, "safe.py"), [])

        # Counterexample 1: issue #260 pattern (reuse mutated snapshot after advance)
        bad_reuse = """
class BadReuse:
    def test_bug(self):
        snap = bytearray(self.sim.snapshot())
        pos = snap.index(self.ram(0xFF2000, 0x600)) + 0x23
        snap[pos] = 0x82
        self.sim.restore(bytes(snap))
        self.advance(80)
        snap[pos] = 0x02
        self.sim.restore(bytes(snap))
"""
        hits = _find_post_step_mutated_restores(bad_reuse, "bad_reuse.py")
        self.assertEqual(len(hits), 1)
        self.assertIn("bad_reuse.py:10:", hits[0])

        # Counterexample 2: mutate an older unmodified checkpoint after a step
        bad_mutate_stale = """
class BadMutateStale:
    def test_bug(self):
        clean = self.sim.snapshot()
        self.advance(50)
        snap = bytearray(clean)
        snap[0] = 1
        self.sim.restore(bytes(snap))
"""
        hits = _find_post_step_mutated_restores(bad_mutate_stale, "bad_stale.py")
        self.assertEqual(len(hits), 1)
        self.assertIn("bad_stale.py:8:", hits[0])

        # Counterexample 3: mutated snapshot captured outside loop that steps
        bad_loop = """
class BadLoop:
    def test_bug(self):
        snap = bytearray(self.sim.snapshot())
        for flag in (0x80, 0x01):
            snap[0] = flag
            self.sim.restore(bytes(snap))
            self.advance(80)
"""
        hits = _find_post_step_mutated_restores(bad_loop, "bad_loop.py")
        self.assertEqual(len(hits), 1)
        self.assertIn("bad_loop.py:7:", hits[0])

        # Counterexample 4: step via assert_cat before restoring mutated snapshot
        bad_assert_cat = """
class BadAssertCat:
    def test_bug(self):
        snap = bytearray(self.sim.snapshot())
        self.assert_cat("FA;", "FA007000000;")
        snap[0] = 1
        self.sim.restore(bytes(snap))
"""
        hits = _find_post_step_mutated_restores(bad_assert_cat, "bad_cat.py")
        self.assertEqual(len(hits), 1)
        self.assertIn("bad_cat.py:7:", hits[0])

    def test_acceptance_suites_have_no_post_step_mutated_restores(self) -> None:
        files = sorted(
            [
                *Path(ROOT / "patches").glob("*/test_acceptance.py"),
                *Path(ROOT / "tests" / "acceptance").glob("*.py"),
            ]
        )
        self.assertGreater(len(files), 0)
        violations: list[str] = []
        for path in files:
            rel = path.relative_to(ROOT).as_posix()
            violations.extend(
                _find_post_step_mutated_restores(path.read_text(encoding="utf-8"), rel)
            )
        self.assertEqual(
            violations,
            [],
            "Found post-step mutated-snapshot sim.restore() calls:\n"
            + "\n".join(violations),
        )


if __name__ == "__main__":
    unittest.main()
