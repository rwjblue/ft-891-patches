# Badge Bus (MAIN 01-10, ABI 1)

![RadioSim FT-891 LCD showing Badge Bus right-column placement with 60M / 9W, plain SWR 1.5, and stock FST stacked cleanly](../../docs/screenshots/badge-bus.png)

`1.1.0` simulator tested (`1.0.0` radio tested on [2026-12-26, Dist 20 `09KJQ1GK3M`](../../docs/bench-2026-12-26.md)). No new controls. Requires [Display Bus 0.2](../display-bus/README.md)
slot 2 at 0x44308. **Build the providers and clients together**: Display Bus
0.1 does not dispatch that slot. No PANEL code, new wire fields or FRAM.

## Requesting a badge

Register an erased MAIN pointer at 0x4D000 + 4 × slot (slots 0–7), declare
the `badge-bus` dependency, and return with RTS. Slots 0, 1, and 3 are assigned to
[SWR hold](https://github.com/rwjblue/ft-891-patches/issues/143),
[S-meter hold](https://github.com/rwjblue/ft-891-patches/issues/144), and
[us-60m-vfo](../us-60m-vfo/README.md).
Slots 2 and 4–7 are available for future clients (`voice-memory-repeat` moved off slot 2 to Display Bus slot 5 in 1.1.0; `band-badge` moved off slot 4 to Display Bus slot 6 in 1.1.0). Callbacks run in slot order
on eligible operating frames only. R0L is 0 for RX or 0x10 for TX (meter
mode bit 4). Preserve ER4–ER7. Return three big-endian, four-byte records:

| Register | Meaning |
| --- | --- |
| ER0 | First row, or zero to withdraw the request |
| ER1 | Second row, or zero for a single-row request |
| ER2 | Compact alternative to the pair, or zero to require both rows |

Use flags `0x80` (plain 3-char) or `0xA0` (plain 2-char centered + trailing
space) for non-inverted text (matching `P1`/`P2`), or `0xC0` / `0xE0` to draw a
filled inverted box (matching stock status badges). Bit 7 (`0x80`) signals a
present record, bit 6 (`0x40`) enables the inverted box, and bit 5 (`0x20`)
centers two characters. For example, plain SWR over 1.5 returns `0x80535752`,
`0x80312E35`, `0x80312E35`. Clients own sample validity, timing and reset.
Never use callback counts for elapsed time, write the frame, request TX or
write FRAM. Return zero at expiry: the normal frame comparison sees the change
even with no dial movement.

## Placement

The [stock slots](https://github.com/rwjblue/ft-891-firmware-study/blob/a1e61fd8032b2c7b4979da4a293a0ef0f021b71f/docs/studies/panel-operating-lcd.md)
are L0–L4 (payload +56..75) and R0–R4 (+80..99). Visible stock badges,
P1/P2 and earlier grants win. Keep R0 free for the voltmeter and R0/R1 for
a top-right status. Skip alignment, scope, QMB, DSP and center messages.

Prefer the right column first (`R2/R3` above `FST` and below voltmeter, then
`R1/R2`, `R3/R4`, `R0/R1`), falling back to the left column (`L1/L2`, `L2/L3`,
`L3/L4`, `L0/L1`) only when no right-column pair fits; single-row requests
likewise prefer the right column (`R2`, `R3`, `R1`, `R4`, `R0`) before falling
back to the left (`L2`, `L3`, `L1`, `L4`, `L0`). Prefer the last legal location
of the same height over a move. Never displace a badge to make room.
The eight bytes at 0xFF8FF4 are placement hints, not addresses or locks.
Stock clears this scratch area at boot. Code starts at 0x4D020.

See the [verification checklist](bench-card.md).
