# Can the host identify the running MAIN relay?

**Not from the existing PANEL exchange.** Stock MAIN and `panel-relay` 0.1
can return exactly the same good replies before selection, including the
entire erase map. At that same input rate, one loses most of a longer
reply. No new command, firmware, host permission or hardware result here.

[Issue #83](https://github.com/rwjblue/ft-891-patches/issues/83) ·
[Host #245](https://github.com/rwjblue/ft-891-firmware-study/issues/245) ·
[Hardware evidence still needed](https://github.com/rwjblue/ft-891-firmware-study/issues/215)

## A counterexample on the CPU

`cpu` — [Reproduce privately](README.md#reproduce-privately) with the
[December 2022 profile](../../data/stock-2022-12.toml). The ordinary
`panel-relay` acceptance run includes the following controls. The archive
adds the historical nine-mod pair; `FT891_RELAY_FULL=1` adds the complete
transfers. No vendor updater execution or real boot ROM.

[The test](test-acceptance.ts) boots MAIN with a silent peer. From the
seven-second checkpoint, [the wire model](wire.rs) observes both UARTs and
counts visits to the expected MAIN loop (`0x26330` or `0x4800a`) at the
expected stack depth. Only the simulator sees those PCs. No bytes at boot
or during another 100 ms idle. Each synthetic client gets its own start:

- [Yaesu-style](https://github.com/rwjblue/ft-891-firmware-study/blob/daa580cc/docs/panel-relay.md#what-yfsw023exe-actually-does)
  and upstream-style success prefixes: sync, `20`, `27`. Model the 100 ms
  pause after the `55` exchange vs before sending `55`, respectively.
- Short hosted inquiry: add `25`. Map inquiry: also add `26`. Stop before
  selection. Each request and reply must pass unmodified, with no extras.

At 36 instructions/tick, 174 ticks between PANEL characters, 176 out,
16 ticks/bit and zero transmit-ready lead, **all four prefixes matched**
in bytes and whole simulated milliseconds. The longer burst below is a
separate transport test on a restored checkpoint, not a pre-erase read.

| Synthetic input | Stock polling loop | Buffered 0.1 |
| --- | ---: | ---: |
| Valid 14-range map | 117/117 | 117/117 |
| Reply carrying 1,024 bytes | 262/1,030 | 1,030/1,030 |

The result holds on stock and the current and archived MAIN stacks. A
separate negative control fills the same `build-version` slots on both
current variants. Both answer the same `ID;` and `VS;` on normal boot with
stock PANEL despite different MAIN bytes. The fixed example commit in
these tests is **not** a browser build.

The [2026-12-12 automatic web comparison](https://github.com/rwjblue/ft-891-firmware-study/issues/244#issuecomment-7661486595)
uses the **same** recipe `0CC-000QW3` and identity fields before and after
adding the relay (MAIN `20523ac5…` vs `655eb5a6…`). [Both builds](https://github.com/rwjblue/ft-891-patches/issues/83#issuecomment-7661544214)
reproduce the result above with identical CAT replies. The [earlier
selectable experiment](https://github.com/rwjblue/ft-891-patches/issues/83#issuecomment-7661219211)
used different labels. Those were historical test inputs, not a recipe
bit or installation instructions.

Even a retained 32-byte map prefix from 0.1 joined to the remaining bytes
from stock after a reset passes the map checks.
A dropped, duplicated or altered byte can break framing or checksum;
passing those checks does not establish freshness.

## What could distinguish them?

- **Host serial data:** Both loops pass bytes through. The replies describe
  the loader, not MAIN. An extra query can reach the loader on legacy
  systems. No private opcode, banner, altered reply, timing watermark or
  intentional overflow. A host timeout or a short sender isn't a signature.
- **Modem signals:** The [CAT flow-control routine](https://github.com/rwjblue/ft-891-firmware-study/blob/daa580cc/data/map/MAIN-01-10/cat.tsv)
  uses P1.6 in normal mode. Varying the [model's P1.7 input](https://github.com/rwjblue/ft-891-firmware-study/blob/daa580cc/sim/core/ft891_board.c#L1013-L1025)
  between inquiries produced no P1.6 direction or latch transition on either
  loop. This doesn't establish physical routing, driver behavior, safe use
  on a misidentified port or isolation from hardware flow control. Don't
  toggle serial control lines to identify a relay.
- **Both links, not Web Serial:** On a complete, lossless reply count
  finished PANEL characters minus host-facing character **starts** at the
  last arrival. The modeled stock loop can hold three not yet started:
  RDR, one CPU-held byte and TDR. The shifter has already started. At 174
  ticks the count was **two on both**. At 160 ticks 0.1 delivered the
  entire map with **eleven** pending. That rules out the modeled stock
  pipeline under those conditions, not another buffer. It doesn't identify
  a build or qualify `52`. A USB read size or timestamp cannot give this
  count. A smaller count doesn't identify stock either.

## Host contract v1

**Qualified tuples: none.** There is no probe in v1. A full MAIN readback
can establish installed bytes at that time. Optional normal CAT can tell
us about that running application. Neither crosses the reboot into PANEL
mode. A planned image, browser tab, completed step, port name, label or
skipped CAT is not evidence. Automatic inclusion in an otherwise modified
MAIN changes neither board availability nor the ordinary PANEL workflow.
No recipe, previous MAIN result or remembered trial flag selects a check
or forces a stop after MAIN.

| Evidence in this one PANEL operation | Decision before selection |
| --- | --- |
| Absent by design (including stock and 0.1) | Not identified as stock. Use the ordinary short checksum path for stock restores, supported legacy and automatic-relay builds. Stop a full-only fixture job. |
| Positive (synthetic only) | Require an exact qualified tuple and a fresh complete map, then checksum **and** full comparison, even for stock PANEL. |
| Incompatible (a witness reports an unqualified scheme, build, profile or limits) | Stop. Do not guess a read size. |
| Error (missing expected evidence, bad frame, conflicting or stale result, uncertain continuity) | Stop. Never reinterpret as absent. |

A future positive needs a MAIN-local observation tied to this boot and a
fresh, single-use operation challenge, not a replayable identifier. Bind
it to one exclusive connection, physical target and operation. Invalidate
on reset, mode/device/port/owner change, disconnect or reopen, reload,
intervening MAIN work (including stock restore), cancellation, error or
completion. No retry, fallback, cached grant or diagnostic continuation.
If continuity can't be established, don't admit the positive.

For example, a closed test fixture could own the reset counter, MAIN
image and execution monitor. Open a new observation window with a nonce
on the **fixture control channel**, never the loader UART. Require the
monitor to observe the expected loop forwarding this inquiry and return
the nonce, reset counter and image digest. Recheck the same epoch before
selection; consume the observation once. Test by changing MAIN or resetting
between inquiry and decision. Without an independent trusted monitor this
example is only a simulator test design, not an option on a radio.

Match a reviewed evidence scheme/version, exact MAIN composition and
[hook/body fingerprints](README.md#review-fingerprints), independently
qualified loader and one tested read size. Synthetic profile only:
MAIN `01-10`, PANEL target `01-01`, 19,200 8N2 host, `4C03R5F61653R`
(MCU product, not board ID), 128-byte unit, one inclusive `0..0x05ffff`
MAT, checksummed 117-byte map with 14 exact ranges. Exercise 16, 128 or
1,024 data bytes per read in separate runs (six more bytes on the wire).
Require all statuses and ACKs including end, the exact adjusted total and
all 393,216 bytes in order in the same operation. No size negotiation.

## Qualification stages, not approval to run them

1. **Offline now:** Run the controls above, including the original clients'
   prefixes. Use synthetic positives only in isolated host tests. Reject
   old challenges, swapped targets, interrupted sessions and same-sum
   corruption. Don't give a page parameter or saved record that authority.
2. **Separately approved inquiry only:** The [bench card](bench-card.md)
   recommends reviewing MAIN first, then independent fresh map inquiries.
   For a separate instrumented fixture study, synchronize both links to one clock,
   match the complete map at both ends and bound start/stop uncertainty.
   Count ambiguous output starts as already started. Discard noisy, partial
   or unsynchronized observations. Stop before selection even if the lower
   bound exceeds three. This tests forwarding, not identity.
3. **Before any automatic recognition:** Require a separately reviewed
   isolated MAIN-local channel. First demonstrate on a controlled fixture
   that only the intended running loop answers a fresh challenge, resets
   invalidate it and neither ordinary serial client nor loader sees any
   extra traffic or flow-control change. Test late join, wrong mode, replay,
   loss and substitution. If isolation or freshness fails, keep the set
   empty. No such channel is established on this radio.
4. **Independent loader gate:** Qualify each exact profile and read size
   on a recoverable test fixture, including rejection and interruption.
   A separately authorized, independently needed supervised update would
   still have to establish the actual total and full same-session readback.
   Review that evidence before considering any production tuple. No map
   trial or previous MAIN verification authorizes that step.
