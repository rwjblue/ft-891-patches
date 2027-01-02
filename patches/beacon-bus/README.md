# `beacon-bus`

Shared MAIN-only infrastructure provider for AD9834 DDS2 FSK beacons (`wspr-beacon`, `sotamat`).

## What it provides

- **Shared 1 ms TPU0 UTC clock:** Advances a single wrap-safe UTC clock (`HH:MM:SS.mmm`) in `main_task_loop` (`0x0015DE`). Syncing UTC once via either WSPR (`DT1` / `[A] :00`) or SOTAmāt (`SFT` / `[A] :15`) keeps both beacons synchronized simultaneously.
- **Session mutual exclusion:** Tracks the active beacon client so `wspr-beacon` and `sotamat` never interfere with each other's VFO, TX-bus lease, or shared symbol buffer.
- **AD9834 DDS2 SPI/FSK keying & glitch-free restore:** Handles high-side 1st TX mixer inversion (`DDS2_BASE - delta`), `PH3` / `FSELECT` `Q1117` inverter polarity, and glitch-free dual-register `FREQ0`/`FREQ1` + `PH3` restoration on return to RX.
- **VFO / Mode / Clarifier / BFO snapshot & restore:** Snapshots and restores active VFO-A/VFO-B frequency and mode, RAM Menu `11-07` SSB BFO, RAM Menu `07-07` CW BFO (preserving upper bits), and Clarifier bit 7 on `0xff20cc` (`vfo_a_record+2`, even on VFO-B).
- **Pre-TX FC-50 / ATU tuning & TX-bus Owner 3 supervision:** Manages FC-50 or 5/8/10 W inline ATU tuning with `<= 1.5:1` SWR early-stop, Owner 3 burst launch/cancel, sustained `>= 3.0:1` SWR TX abort, and confirmed full-RX drain.
- **Display, UI, and FRAM helpers:** Shared `0x20` operating-frame helpers (lower 2x14 meter-blanked dialogs, `HH:MM:SS`, SWR `X.Y`, caret editors, softkeys, 37-char alphabet stepping) and 16-bit FRAM checksums.
- **Unified bus fan-out:** Consumes only one `main_task_loop` hook (`0x0015DE`), one `display-bus` slot (`0x4431C`), one `key-bus` `modal_key` slot (`0x58E00`), and one `key-bus` `turn` slot (`0x402D0`) — via 12 bytes of high-cave trampolines at `0x59040`–`0x5904B` — fanning out to up to 4 beacon clients registered in `0x59000`–`0x5903F`.

## Status

- **Evidence:** Verified in host C99 unit tests, isolated H8SX CPU simulation, and dual-MCU RadioSim acceptance tests (including shared UTC sync and mutual exclusion between `wspr-beacon` and `sotamat`).
- **Hardware bench status:** **Simulator tested only — physical dummy-load + SDR bench check pending.**

## Resource footprint

| Resource | Usage |
| --- | --- |
| MAIN low flash cave | `0x32000`–`0x33153` (4,436 B: fixed 4-byte jump table + shared library) |
| MAIN high flash slots + thunks | `0x59000`–`0x5903F` (64 B erased client tables) + `0x59040`–`0x5904B` (12 B bus callback trampolines) |
| MAIN scratch RAM | `0xFF9800`–`0xFF9867` (104 B shared state, tones, and editor scratch) |
| External SPI FRAM | **0 bytes** |

## Tests and build

See [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), [private builds](../../CONTRIBUTING.md#build-one-patch) and the [bench card](bench-card.md).

```sh
mise -E h8 run verify-all beacon-bus
```
