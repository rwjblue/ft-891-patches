# MAIN lifecycle bus · ABI 1

[Plan and migration gates](https://github.com/rwjblue/ft-891-patches/issues/107) ·
[Local consumer registry](../README.md#main-bus-consumers) ·
[Simulator checks](bench-card.md)

This opt-in MAIN 01-10 patch provides ordered notifications, not a new OS
or an input handler. It works without key-bus or scratch-bus. No stock
feature has been moved. The four-byte hook at 0x015BA calls the original
scheduler (0x02A86C) once, then runs registered callbacks before task 3.
The scheduler body and other callers, including update service paths, are
untouched. See [normal-loop ordering](https://github.com/rwjblue/ft-891-firmware-study/blob/8af62dd2208a4d6f9a85734a7be5b0ed7373dd40/docs/main-architecture.md#L16-L46).

## Calling convention

Sixteen 4-byte big-endian pointers in ascending slot order: base slots 0–7
at `[0x48200, 0x48220)` and (since 1.2.0) extended slots 8–15 at
`[0x58E40, 0x58E60)`. Slot zero is reserved for [scratch-bus](../scratch-bus/README.md).
Declare one callback with an erased pointer at `0x48200 + 4 × slot` (slots
0–7) or `0x58E40 + 4 × (slot − 8)` (slots 8–15). Use a placed even code
address in `[0x40000, 0x60000)`. The dispatcher skips null, erased, odd and
out-of-range values. Only the link audit can verify actual code boundaries.
Never jump through a writable pointer.

- R0L = event, R0H = reason (zero for INIT and TICK). ER0–3 and CCR are
  scratch. Preserve ER4–6 and SP. Return normally; **do not chain to stock**.
- INIT (0) runs once per stock RAM-clear epoch at the first normal scheduler
  return. This is **not** early boot. Explicitly clear all private tokens.
- TICK (1) runs once on a pass with bit 0 of 0xFF200D set. This is a nominal
  10 ms pulse, not a time guarantee or a catch-up loop.
- Request global cancellation at **0x48220** with a nonzero R0L reason;
  R0H and CCR are scratch. The first pending reason wins. Reserve 255 for
  scratch timeout. A request is not an acknowledgement. Use a checked
  token, not this broadcast, to end a particular lease.
- Snapshot pending requests before INIT. If set, deliver CANCEL (2) to all
  slots, then CLEANUP (3) to all slots, then TICK if due. Requests during
  callbacks wait for the next pass. Stop work on CANCEL; on CLEANUP finish
  or keep supervising. Don't start new work during teardown. A client must
  tolerate a tick on the same pass and repeated cancellations.

Foreground only. No recursive dispatch, waiting, ISR callers or deferred
access to someone else's buffer. Keep synchronous safety and input checks
in the original path. This provider doesn't sense faults, link loss or keys.
Timer callbacks must be bounded. They run before the rest of the main loop.

## Footprint

206 bytes of code at `[0x48220, 0x482EE)`, 64 reserved slot bytes (32 base at
`[0x48200, 0x48220)` and 32 extended at `[0x58E40, 0x58E60)`) and two
RAM bytes at `[0xFF9090, 0xFF9092)` for initialized and pending reason. No
FRAM. The wrapper adds one return address during stock, then saves 30 bytes
and uses two 4-byte calls through callback entry (38 bytes additional,
excluding the client and interrupts). Not hardware-qualified.
