# Display Bus (`display-bus`)

**0.8 · Included in MAIN firmware builds for dependent mods. Tested only in
simulation; not hardware validated.** This MAIN `01-10` provider has no
control of its own. It lets mods share the outgoing operating screen without
each replacing the same stock call. It needs no PANEL patch, new wire fields,
RAM or FRAM.

## ABI 1: completed operating frame

The only hook is `0x022292` in `panel_tx_send_operating`, after MAIN has
built a normal `0x20` frame, including stock warnings and any earlier patches.
The dispatcher calls registered slots in ascending address order, then calls
stock `memcmp_and_copy_short` exactly once with its original registers and
CCR. Stock still decides whether to send and how to checksum the frame.
Other screen messages, including Sweep review, don't use this dispatch.

A callback receives `ER1` pointing to the opcode, immediately before the
182-byte operating payload. Return with `RTS`; preserve `ER4`–`ER7` and
leave changes only in the assigned payload fields and their enable bit.
Never write the opcode, change screens, send a frame, or call the comparator.
Callbacks must remain bounded and issue no FRAM or TX requests. Stock warning
text and flags must not be changed. PANEL draws the stock top-center warning
after the center toast.

| Slot address | Contract |
| --- | --- |
| `0x44300` | Menu Favorites live RX editor. Center toast (payload `124..151` and byte `7` bit `0`). |
| `0x44304` | Quick Tune fallback top-center notice, available only when no existing stock or earlier overlay is active. Payload `152..161` and byte `7` bit `1`. |
| `0x44308` | Badge Bus (since 0.2). Free side badges only, payload `56..75` and `80..99`. |
| `0x4430C` | [CW Send Decoder](../cw-decode/README.md). Free sub-line only (payload `41..55`, byte `36` bit `0`, and byte `172` bit `0` `CW_DECODE_LINE_ACTIVE` for `dual-tx-meter` Page-4 split); yields to stock and earlier overlays. |
| `0x44310` | [Rolling Average Meter](../meter-avg/README.md). Operating payload byte `171` (`0` hidden, `1..99` = average column `0..98`); leaves all other payload bytes and overlays untouched. |
| `0x44314` | [SSB Voice-Memory CQ Repeat](../voice-memory-repeat/README.md). Top-right status banner (payload `162..167` and byte `7` bits `2`/`4`) showing `RPT TX` during repeat playback/teardown and live per-second countdown `RPT 1s`–`RPT59s` / `R 1:00`–`R 5:00` during the RX listening gap; yields to stock `TOT`/`APO`/`REC`/alignment and any foreign top-right status. |
| `0x44318` | [Momentary Band Badge](../band-badge/README.md). Fallback top-center band toast on RX band changes (payload `152..161` and byte `7` bit `1`); yields to stock overlays, Menu Favorites, Quick Tune, Voice-Memory Repeat, and TX. |
| `0x4431C` | [Standalone WSPR Beacon](../wspr-beacon/README.md). Full-screen `0x20` WSPR instrument cockpit and on-radio `[SET]` editors (left badges `L0..L4`, bottom softkeys `[:00]`/`TUN`/`SET`/`[OFF]`, lower 2×14 dialog `OP_FLAGS 0x09`, and Page 4 15-char countdown/TX/tuning bar with byte `172` bit `0`); yields to stock overlays and Hi-SWR during TX. |
| `0x58E20` | [SOTAmāt FT8 Self-Spotter](../sotamat/README.md) (extended slot 0, `display-bus 0.8+`). Full-screen `0x20` SOTAmāt FT8 cockpit, 4-char suffix editor, and `[SET]` editor; yields to stock overlays and Hi-SWR during TX. |

A client declares `requires = ["display-bus", ...]` and an erased 4-byte
pointer at its assigned slot. Erased, odd, or out-of-arena pointers are
skipped. Base slots 0–7 (`0x44300..0x4431F`) and extended slots 8–15
(`0x58E20..0x58E3F`) are dispatched in order. Code starts at `0x44320`. Build
the provider and consumers together from stock; this hook replaces the one in
legacy Menu Favorites (1.0 or older).

See the [verification checklist](bench-card.md).
