# MAIN bus adoption audit

The [lifecycle dispatcher](../patches/lifecycle-bus/README.md) and
[temporary workspace](../patches/scratch-bus/README.md) are separate,
opt-in simulator prototypes. [#107](https://github.com/rwjblue/ft-891-patches/issues/107)
and [#108](https://github.com/rwjblue/ft-891-patches/issues/108) track the
plans. No existing patch has changed dependencies. An exclusive screen
does not imply exclusive memory access.

## Registering a client

The [consumer ledger](../patches/README.md#main-bus-consumers) is generated
from local patch manifests. Only physical reservations belong in 891flash.
For example, a hypothetical borrower would add these fields to its own
manifest (illustrative, **not** a slot or ID assignment):

```toml
requires = ["lifecycle-bus", "scratch-bus"]

[lifecycle]
abi = 1
slot = 1

[workspace]
abi = 1
owner_id = 1
size = 44

[[target.main.ptr]]
address = 0x48204
symbol = "_example_event"
over = "erased"
```

A tick-only consumer omits the workspace table and scratch dependency.
Do not claim the provider's RAM again. Declare any private storage, including
a retained token, normally. Use the acquire and inspect calls, not a symbol
alias for the payload. Match the manifest owner and bound at all call sites.
Only providers declare `bus_abi`. The local allocation checker validates
ABI 1, unique slots and IDs, dependencies, pointer placement, capacity and
physical claims. Regenerate with `mise exec -- node tools/gen-catalog.ts`
and run `mise run check`. Local declarations are not a runtime permission
system. Existing stack metadata still carries dependencies and physical
claims; outside tooling doesn't enforce the logical contract.

## Decisions for current patches

Baseline [fafc47e](https://github.com/rwjblue/ft-891-patches/tree/fafc47e56a41bb6cd0a7c9513c556aef8113ee7d/patches).
Compare [MAIN loop order](https://github.com/rwjblue/ft-891-firmware-study/blob/8af62dd2208a4d6f9a85734a7be5b0ed7373dd40/docs/main-architecture.md#L16-L46).
A post-scheduler tick does not reproduce a pre-stock timer wrapper,
a payload count or an every-pass check.

| Patch | Lifecycle | Workspace |
| --- | --- | --- |
| [softkey-pages](../patches/softkey-pages/plain.s) | First tick candidate. Preserve prompt, hint, assignment and release behavior. | Keep 34 bytes of cache/records and seven mixed-lifetime bytes. Even idle ticks write state. |
| [mode-select](../patches/mode-select/entry.s) | Key Bus modal/turn callbacks plus the stock band/mode popup. No timeout: a MULTI or BAND press accepts; F cancels. Optionally registers MODS slot 6 (`TOOL:MODE`, `0xa8`) when Function Pages 1.2+ is installed while keeping hold-BAND standalone. | One byte for the current chooser. Reinitialize at MODE SELECT entry. SSB choices use stock VFO records and reset a fixed Menu 11-07 to AUTO. |
| [menu-favorites](../patches/menu-favorites/live.s) | Second tick candidate. Keep local checks at open, turn, draw and dismiss. | Six cache bytes plus four live bytes. A token costs as much as the editor. The direct-open ABI can't report busy. |
| [shift-multi](../patches/shift-multi/entry.s) | Keep input, preview and toast routing. No free-running timer to replace. | Keep cache and press state across the gesture. |
| [profiles](../patches/profiles/entry.s) | Function Pages owns picker cancellation and the 120-frame timeout. Keep synchronous actions and 45-frame feedback in Profiles. | Keep cursor, cache and one-byte staging. The 212-byte buffer is stack-local. |
| [key-bus](../patches/key-bus/entry.s) | Independent key phases. No extra modal slot. | Keep the press byte; it can coexist with an active lease. |
| [atas-tune](../patches/atas-tune/entry.s) | Keep the task 10 hook after stock checks and the 35-frame banner. | Keep 10 bytes. Init and delegated states reset six fine-state bytes even while idle. A lease would require guarded reads and resets, best = 99, busy handling and proven cleanup on all paths. |
| [quick-tune](../patches/quick-tune/entry.s) | TX Bus owns every-pass sequencer and power hooks. Keep meter and immediate modal cancellation in the client. | TX Bus owns the original six bytes. Stop and unlocked are distinct. Never release on UI dismissal. |
| [band-filters](../patches/band-filters/patch.toml) | Exact in-place return. | Stock records. |
| [build-version](../patches/build-version/patch.toml) | On-demand formatting and CAT. | Fixed ROM and stock output buffers. |
| [data-wide-default](../patches/data-wide-default/patch.toml) | Constant edits. | No private state. |
| [dual-tx-meter](../patches/dual-tx-meter/patch.toml) | Keep paired per-frame render hooks. | Wire fields, not a persistent buffer. |
| [panel-relay](../patches/panel-relay/entry.s) | Exclude terminal update loop and preserve watchdog service. | Separate 516-byte update stack. |

## SWR Sweep stop experiment

[SWEEP](https://github.com/rwjblue/ft-891-patches/issues/101) can use
Lifecycle for session cleanup, **not** as an independent carrier deadline.
The [RadioSim tests](../tests/acceptance/test-swr-stop.ts) observe MAIN
01-10 and PANEL 01-01 with Quick Tune as the existing carrier owner (2.0 baseline, 2.1 via [TX Bus](../patches/tx-bus/README.md)).
The baseline doesn't change the sequencer, watchdog firmware or power
hooks. The separate interrupt experiment below injects a one-shot stop.
Neither contains a transmitting SWEEP patch.

- **Normal loop:** a [slot 4 observer](../tests/acceptance/swr-stop/observer.s)
  requests cancellation once it sees the modeled carrier gate high. Both
  CANCEL and CLEANUP arrive. Quick Tune isn't a subscriber. Its request
  and the gate are still active 20 ms later, before the test taps CLAR.
- **Late loop:** delay the observer's return by 120 simulated base ticks.
  At each 1 ms sample for 105 ms the request is pending and the gate is
  high. PANEL continues servicing its watchdog. MAIN's watchdog is armed
  with stock timing, receives no kicks in that interval and doesn't expire.
  This exceeds the proposed 100 ms point limit even if a future subscriber
  could stop instantly on CANCEL. The same test runs with all twelve
  requested companions and the shared providers.
- **Competing source:** the [Quick Tune overlap test](../patches/quick-tune/test-acceptance.ts)
  separately shows why even withdrawing a carrier request is insufficient:
  held mic PTT or CW can keep the gate high. Don't restore or advance the
  frequency on a cancel notification, a cleared request or a lease expiry.
- **Power floor:** all 18 stock power-limit pairs have a 5 W minimum.
  In CW on HF and 50 MHz, stock CAT rejects 1 W and 4 W and leaves the
  previous 10 W setting intact. It accepts 5 W. This is a setting, not a
  measured peak. Don't synthesize a lower setting by changing calibration.

Run the [acceptance suite](../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware)
with filters `test_swr_stop quick-tune` and the pinned 891flash inputs.
The observer exists only in the in-memory test image. The I/O shadow is
neither an RF measurement nor a continuous trace between samples.

Before acquisition, prove a stop independent of foreground progress, an
exclusive carrier owner that prevents rekey until release, and actual RF
cessation before any frequency change. The stock gate is evaluated from
both the sequencer and the mode-change timer path. Keep the factory checks
in both. No physical tests or hardware qualification are implied.

### TX bus: can an interrupt stop a stalled owner?

The [test-only wrapper](../tests/acceptance/tx-interrupt/interrupt.s) runs before
stock TGI0A (vector 88) in an in-memory RadioSim image. It counts interrupts
from the observer entering its 120-tick stall, **not** from key-up. At tick
75 it withdraws Quick Tune's request if still active, leaving the power lock
set. The trigger gives us time to observe the result before MAIN resumes.
It isn't a proposed RF deadline.

| Intervention | Next 30 one-ms samples during stall | Once foreground resumes |
| --- | --- | --- |
| Withdraw request | Gate still high | Returns to RX without another source |
| Also clear the modeled gate once | Gate low | Returns to RX without another source |
| Same clear with mic PTT held across it | Gate low | Gate high again with Quick Tune's request still off |

The one-shot tests also run with the twelve companions **and** ATAS Tune
installed. In a separate control with only stock mic PTT requesting TX,
the interrupt leaves the gate high. ATAS isn't driving the motor here.
The [tests](../tests/acceptance/test-swr-stop.ts) check the original vector,
watchdog progress, power lock and recovery. No normal patch takes this vector.

**Decision:** share Quick Tune’s existing behavior, not a global unkey.
The interrupt runs during
this particular stall, but isn't independent of the CPU or interrupt mask.
A single clear doesn't prevent rekey. A TX bus must keep ownership through
teardown and distinguish abort, inhibit and confirmed RX. Before allowing
SWEEP to change frequency, test a latched inhibit against both stock gate
paths, including an interrupt between a decision and a write. Require release
and a fresh start. Leave unrelated PTT and stock ATAS sequencing alone.

## Automatic SWR Sweep in RadioSim

[SWR Sweep](../patches/swr-sweep/README.md) is an optional bench candidate
for [#101](https://github.com/rwjblue/ft-891-patches/issues/101). Unlike the synthetic replay test, MAIN actually steps the
simulated VFO and requests each point. Unlike Manual SWR Plot, it doesn't
wait for an operator to key or turn the dial. The test supplies synthetic
calibration and detector inputs, not the answers or the next frequency.

- **Start:** on MODS → SWEEP, click MULTI for one pass (RUN). Hold for
  about a second and release for repeat (RPT). No second click. The
  opening press never keys. Reject a hold of two seconds or more, busy
  scratch, erased scale, SPLIT or an unsupported setup. Either simplex VFO
  can be active in SSB, CW, AM, FM, RTTY or DATA. Both effective frequencies
  must match the selected VFO. Before leasing scratch, intersect
  the selected MAIN 01-10 TX interval (stock selector 0x026C8A) with the
  [ten-band sweep policy](../patches/swr-sweep/README.md#where-will-it-sweep).
  Test exact Hz before rounding. A wider radio cannot add channels or bridge
  holes. Refuse a segment without room for the minimum guarded 40 kHz span.
  This is **not** permission to transmit. The same stock
  band check runs for every point. No changes to transmit coverage.
- **Save before moving:** MAIN can leave a frequency save pending after a
  single dial step. On a valid press with scratch acquired, load the active
  RX record and run the stock flush only if that record is dirty. A full
  flush can leave a frequency save pending, so allow one more stock flush
  at home. When both VFO records have pending full saves (`0xff200d & 0xa0 == 0xa0`),
  flush the inactive VFO first (since stock clears both full-record bits together)
  and then persist the active VFO via stock `vfo_update_band_and_save` before
  settling any remaining mode/frequency bit, preserving an inactive frequency save
  instead of refusing with `SWEEP BUSY`. Every
  active tick checks the captured selector, mode and active dirty bits;
  a change aborts rather than saving a temporary point or starting again.
- **Acquire:** Recheck the plan before each move. Scratch bytes 42–45
  hold step, initial cursor and lower kHz. For each of 41 slots calculate
  the frequency from the base and index, not a running sum. Within a single
  RF hardware segment (invariant TX LPF, VCO band, PA band group, and cal band
  index), TX Bus 0.9.0 holds the mechanical TX/RX relay (`io_phdr` bit 1) closed
  across the pass (1 relay cycle per pass) while blanking the RF carrier gate
  (`io_phdr` bit 2) via stock carrier blanking (`cw_spot_flags` bit 6 + blank
  timer) before every frequency step. SWEEP waits for confirmed `io_phdr`
  bit 2 == 0 and PANEL ACK before updating the VFO, holds RF blanked through
  synth completion and a 20 ms settle window, verifies `synth_tx_effective_hz`,
  RF segment invariance (falling back to confirmed full RX teardown across any
  boundary), raw active-low `io_porti` bit 0 PLL lock, and stock TX band limits
  before unblanking. On pass completion, pause, repeat RX rest, or any abort,
  SWEEP drops both RF gate and TX/RX relay and waits for confirmed full RX
  (`seq`, `io_phdr` bits 1 and 2, TX indication, and power lock all clear)
  before restoring the home VFO and checking both effective RX and TX
  frequencies. Never advance on a PANEL retry. A busy display can miss an ACK
  even in simulation. Up to two late ACKs during plot redraws don't extend a
  point; wait for stock retransmission before proceeding. Stop on a third miss,
  loss of ready, a competing control, raw PLL unlock, or a warning. Don't
  resume after an interruption.
- **Measure:** use the shared group 0, 1–3 or 4 Q7 correction for both
  validation and sampling. Reject unknown groups and zero or erased scales.
  After observing the modeled gate, skip three pulses, sample five settled
  pulses, and require at least three consecutive settled floor indications from
  the [raw-pair helper](../patches/swr-meter/README.md) within a 1-tenth span
  (`max - min <= 1`), recording the majority/rounded tenth. Weak forward, wild
  swings, drifting ramps, or zero reflected input leave a gap (zero reflected
  is indistinguishable from detector floor). A full-scale raw reflected byte
  (`255`) while the gate is observed aborts and discards the trace, even before
  settling, and surfaces a centered `DETECTOR CLIP` notice after restoring RX.
  Valid unclipped high-SWR points (`3.0`–`9.9:1`, including `>= 5.0:1` where
  stock sets `swr_display_flags` bits 3–4) plot normally on the auto-scaled
  graph rather than aborting, with overrange (`> 9.9:1`, `SWR_HIGH`) clamped to
  `9.9`. Hardware PLL unlock (`io_porti` bit 0 or `swr_display_flags` bit 6),
  invalid cal scale, and watchdog/TX-Bus stops surface `PLL UNLOCKED`,
  `CHECK SWR CAL`, or `SWEEP ABORTED` notices after clean RX restore. Settled
  readings do not prove freshness, settling, calibration or lack of foldback.
- **Repeat:** clear the old curve before the next pass so the moving
  cursor never shows a previous reading. Hide LOW while refreshing.
  Return to the exact starting Hz and show LOW between passes. After all 41
  points and at least 150 foreground RX rest pulses, close the old scratch
  lease and acquire a fresh token. Recheck RX, PANEL, mode, frequency and
  inputs on the next tick before beginning another pass. Repeat continues
  until stopped, with no fixed pass count or session limit. It is not an
  unattended transmit mode; RX rests do not establish a safe thermal duty cycle.
- **Pause and inspect:** click MULTI during acquisition to stop and restore
  RX, or click during RX rest. Drop the unrefreshed tail. The frozen graph (PAU if partial, AUT if complete) has no timeout. Turn
  MULTI to inspect, click for a new pass or hold for repeat. Tap F to exit.
  An interruption such as PTT isn't a pause: discard the partial record,
  wait out the competing source before restoring and don't undo an external
  frequency change. Tuner path stays unknown.
- **Check restoration:**
  The DSP caches its last TX mode in RX. Check the next ordinary PTT as
  well as both VFOs, RX settings, power, accessory state and FRAM writes.

Run `mise -E h8 run test-acceptance swr-sweep` with the
[local prerequisites](../CONTRIBUTING.md). The [tests](../patches/swr-sweep/test-acceptance.ts)
now exercise the actual patch manifests without substituting a test build.
TX Bus 0.9.0 owns Owner 2 relay-held sweep operations (`0x0208` start pass,
`0x0209` blank RF gate, `0x020a` unblank RF gate) alongside legacy `0x0201`
point requests, enforcing dual watchdogs: a 750-pulse (7.5 s) whole-pass
ceiling, a 25-pulse (250 ms) per-point RF-on burst cap, a 60-pulse (600 ms)
blanked step cap, and sub-millisecond raw `io_porti` bit 0 PLL-lock supervision
while unblanked (tolerating stock `swr_display_flags` bit 4 `HI-SWR` for both
Quick Tune and 5 W Sweep while keeping bit 6 PLL alarm abort for both). Lifecycle slot 6 supervises a
64-byte lease (owner 5). The consumer keeps the 1,000-pulse pass budget,
400-pulse rest budget and 4,000-pulse lease watchdog. It does not refresh
an active lease or retry a denied grant. These are foreground limits, not
hard deadlines. Review copies
the 41 readings, cursor and lower kHz to private RAM, reuses the idle
countdown and dial snapshot for step and progress, and releases the lease. Function Pages can still
dismiss the graph on loss of RX focus. During acquisition the patch
wraps the frame builder at 0x021FFC to present the graph only for the
duration of that call, not as a persistent menu during TX.

**Simulator evidence only.** Relay-held RF-gate-blanked stepping has not been
verified on physical hardware and requires oscilloscope RF-envelope,
spectrum-analyzer spur, and PA thermal verification before on-air use. Sampling
the gate in RadioSim can't bound continuous RF duration, residual carrier leak,
or peak power. A stalled foreground can outlast the nominal point, and held PTT
can keep transmitting on a temporary frequency.
The [stop experiment](#swr-sweep-stop-experiment) still applies. This does
not qualify an inhibit, physical disconnect, detector behavior, operating
privileges, accessories or RF exposure. See the [bench card](../patches/swr-sweep/bench-card.md).

## Hotkey-binding policy

Every `F-LIST` item (including `PAGE:MODS` and all `MODS` tools) and every numbered Menu item (including all `19-xx` Menu Bus items) should be bindable to all hotkey surfaces — plain `A`/`B`/`C` (`softkey-pages`), Shift favorites `F+A`/`F+B`/`F+C` (`menu-favorites`), and Shift MULTI `F+MULTI` (`shift-multi`) — unless genuinely technically impossible. Do not exclude items for overly conservative UX or safety assumptions; TX/RX, mode, and busy guards run at invocation time in the owning tool or bus.

Exhaustive technical limits:

- **Momentary press-and-hold `F-LIST` functions** (`MOX` 18, `TXW` 19, `ATAS UP` 41, `ATAS DN` 42) require a paired key-release event, so they are excluded from Shift chords (`F+A/B/C` and `F+MULTI`) while remaining available on plain `A`/`B`/`C`.
- **Non-rotary items on Shift MULTI** (`MODS` tools other than `TOOL:PWR`, `PAGE:MODS`, non-adjustable `F-LIST` functions, stock browse-only Menu `17-01`–`18-03`, and read-only Menu `19-xx`) cannot be stepped by turning the encoder: `F+turn MULTI` is a safe no-op (never keying TX), while `F+push MULTI` on normal RX invokes the bound action or opens Menu browse.
- **Uninstalled providers** render `N/A` and stay inert until reinstalled or rebound.

Implementation invariants across the buses:

- `function-pages` (`FPA1` at `0x49020`) dispatches `SHORTCUT` (`r0l == 8`) via `jsr @er2` and opens child pickers (`0x5047` `PG`, e.g. `PROFL`) or previews (`0x5056` `PV`, e.g. `PLOT`) directly when returned, and enables `CLAR` (`BIND MODS`) whenever any of `SKA1`/`SKA2`, `FBM1`, or `FKM2` is present.
- `menu-favorites` (`FBM1`) and `shift-multi` (`FKM2`) resolve `MODS` labels, preview text, recall, and CAT `FK` v1 dynamic actions directly against `FPA1` using the shared `include/mods_identities.inc` table so `MODS` shortcuts work even when `softkey-pages` is not installed.
- `tx-bus` (`0.7+`) and `swr-sweep` (`0.6+`) accept Shift-chord starts (`F+A`, `F+B`, `F+C`, `F+MULTI`) alongside plain `A`/`B`/`C` and track a monotonically-narrowing held-key chord mask until release so releasing `F` and the second key in either order never aborts the request while any third key or re-press cancels immediately.
- Shared `include/key_action.inc` (and C99 mirror `include/key_action.h`) provides two source-included helpers so patches never hardcode key-matrix byte-0 masks or duplicate surface mappings without bumping `key-bus` ABI:
  - `KEY_RESOLVE_FLIST_ID`: resolves physical key codes (`0..31`) on a clean operating screen (after earlier `modal_key` overrides such as `softkey-pages`) to stock F-LIST function IDs (`[A]/[B]/[C]` `2/3/5` → `soft_key_assignments[0..2]`; FH-2 `1`–`5` `0x10..0x14` → `CH1`–`CH5` `25..29` guarded by `RX_GUARD_DIRECT_FREQ` on `quick_dial_rounding_flags` bit 6).
  - `KEY_ANY_OTHER_DOWN_32`: masks a held arming key code (`0..31`) across all four bytes of `debounced_key_matrix[0..3]` (`0xFF2410..0xFF2413`) and clears its active flag once released.

## Migration gates

1. Compare soft-key hint 220→219, display window, assignment, second tap,
   Menu exit and idle writes. Compare favorites at 299/300 pulses, turn on
   expiry, focus refresh, dismissal, RX loss and stock focus expiry. Preserve
   the existing relative order. The current wrappers at 0x02A93C and
   0x02A940 chain to stock. Never register them directly as callbacks. Test
   standalone and combined, including same-pass input; keep the original
   hooks if the new position changes observable behavior.
2. For a borrower, prove that every access including init, inactive ticks,
   reset helpers and late callbacks is guarded. Exercise contention, poison,
   alternating owners, reboot during work and cleanup, fault, timeout and
   link loss. Check actual writes, not just the final screen. On failed
   cleanup retain ownership. Avoid persistent state in borrowed memory.
3. Preserve key-bus ordering and original compatibility exclusions, including
   modekeys vs softkey-pages and IF-SHIFT preserve vs band-filters. Leave
   the community scope reservation starting at 0xFF9100 alone. No stock
   receive buffers or FRAM are part of the workspace.
