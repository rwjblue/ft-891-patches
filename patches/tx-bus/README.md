# MAIN TX Bus (simulator only)

TX Bus 0.11.0 owns the two time-sensitive TX hooks. It adds no control,
changes no mode and initiates nothing by itself. [Quick Tune 2.6](../quick-tune/README.md),
[SWR Sweep](../swr-sweep/README.md), and [WSPR Beacon](../wspr-beacon/README.md) share the timed CW request. ATAS and ordinary TX sources remain
stock. This isn't an RF cutoff or permission to change frequency.

## ABI 1

Check the word 0x5401 at 0x42500 before calling 0x42504 from the foreground.
R0H is the owner (1 = Quick Tune, 2 = SWR Sweep, 3 = WSPR Beacon), R0L the operation. Sweep
also checks the extension word 0x5301 at 0x42502; WSPR Beacon probes Owner 3 support with read-only `0x0303` (`-> 0x5702`). Unknown operations and
owners return zero. Status and cancellation apply only to the calling
owner. Bits 3..2 of `txb_active` identify Sweep (`0x04`) and WSPR (`0x08`) even while draining. There is
no queue or retry.

| Operation | Result in R0L |
| --- | --- |
| 0 · status | 0 idle, 3 requesting with power lock, 2 draining with power lock |
| 1 · start | Quick Tune requires synchronous RUN_RX with MULTI alone; Sweep requires all keys released. 1 consumed (including stock error beep on band rejection), 0 refused. Check status for ownership. |
| 2 · cancel | Withdraw an active request, keeping the lock. Returns 2 on transition, otherwise 0. |
| 3 · Quick Tune feedback (since 0.3) | Owner 1 only. Signed R0: positive = real ticks (10 ms each) remaining, 0 = no feedback, −1 = expired, −2 = control cancelled, −3 = competing TX, −4 = other stop, −5 = stable indication. Owner 2 and older TX Bus versions return 0. |
| 4 · Quick Tune shortcut (since 0.4) | Owner 1 only. Same checks and result as start, but requires exactly A, B or C alone instead of MULTI. Older providers reject it. |
| 5 / 6 · Configured Quick Tune (0.5; 2–30 s since 0.9) | Owner 1 only. Same guards as 1 / 4 respectively; R1H = watts (5–10), R1L = seconds (2–30). Reject invalid requests. Older providers return zero. |
| 7 · Stable indication (0.6) | Owner 1 requesting only. Queue an early stop for the next sequencer poll (1), otherwise return 0. Interlocks, competing inputs and expiry win. Every accepted start clears the pending flag. |
| 8 · Start relay-held sweep pass (0.8) | Owner 2 only. Same guards as start plus `io_phdr` bits 1–2 clear and raw `io_porti` bit 0 locked. Arms a 750-pulse (7.5 s) pass ceiling and a 25-pulse (250 ms) per-point RF burst watchdog at 5 W. Returns 1 consumed, 0 refused. |
| 9 · Blank RF gate (0.8) | Owner 2 relay-held requesting only. Asserts stock carrier blanking (`cw_spot_flags` bit 6 + blank timer) to drop `io_phdr` bit 2 while holding the TX/RX relay closed, with a 60-pulse (600 ms) blanked deadline. Returns 1 or 0. |
| 10 · Unblank RF gate (0.8) | Owner 2 relay-held blanked only. Requires sequencer state 3, relay bit 1 high, RF gate bit 2 low, raw `io_porti` bit 0 locked, and an accepted stock band check (dropping TX on OOB). Reloads the 25-pulse RF burst watchdog and clears blanking. Returns 1 or 0. |
| 0 / 1 / 2 / 3 / 4 · WSPR Beacon (0.10–0.11) | Owner 3 only. `0x0303` probes support (`-> 0x5702`). `0x0301` starts a WSPR frame with `R1H` = watts (`5..10`), `R1L` = seconds (`1..120`, e.g., `115` s watchdog for a `110.592` s WSPR-2 frame), aborting immediately on stock Hi-SWR (`swr_display_flags` bit 4) as well as PLL unlock, key press, dial motion, and competing TX. `0x0304` (0.11) starts a `1..10` s (`5..10` W) ATU pre-tune burst that tolerates transient Hi-SWR bit 4 during ATU hunts while still enforcing bit 6 hardware alarm, PLL lock, key press, dial motion, and competing TX. `0x0300` status and `0x0302` cancel match Owners 1–2. |

Status, cancel and feedback clobber R0 and CCR. Feedback is read-only. A stop
report expires after 150 slow pulses and is cleared on successful start or
cold initialization.
It does not indicate the radio's TX/RX state. Start uses the stock band-check and
VFO restore calling conventions. No interrupt or lifecycle callbacks.
Keep the current state until the next sequencer poll evaluates teardown.

## Ordering and storage

- 0x02E670 calls stock DATA PTT polling first. Only an active request can
  add the carrier bit. Check competing inputs, warnings (hardware PLL/fault bit 6
  for both owners; both 5–10 W Quick Tune and 5 W SWR Sweep tolerate stock
  Hi-SWR bit 4 so ATU tuning hunts and off-resonance sweep points complete while
  stock ALC protects the finals), lockout and the
  timeout every pass (100 pulses per second for Quick Tune, 25 per legacy Sweep point, or dual 750-pulse pass / 25-pulse RF-on / 60-pulse blanked caps plus raw `io_porti` bit 0 PLL-lock supervision for relay-held Sweep). A pulse isn't a
  watchdog. The next start is refused until stock sequencer, TX/RX relay, carrier gate
  and TX indication all clear.
- 0x02BC42 calls the stock tuner cap first, then limits an active or draining
  request to the lower of the result and the latched ceiling.
  Legacy starts and Sweep always latch 5 W; legacy Quick Tune runs for 10 s. This is a setting, not a
  guarantee of actual output. Another TX source may keep the gate high.
- MAIN 01-10, 996 bytes at `0x42500` plus 648 at `0x4DF60`, ceiling, pending
  flag, and Sweep hold/burst state at `0xFF9578..0xFF957B` and the original six bytes at `0xFF9030`. While requesting, the counter and snapshot hold the timeout and
  starting dial position. After a Quick Tune stop, the counter holds a tagged
  notice lifetime and the snapshot holds its reason; neither feeds the TX
  sequencer then. Sweep does not create a notice. No PANEL, FRAM or scratch
  lease. Never stack with old versions.

See [the stop experiments](../../docs/main-buses.md#swr-sweep-stop-experiment)
and [verification](bench-card.md).
