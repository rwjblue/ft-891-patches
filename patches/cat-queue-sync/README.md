# CAT RX Queue Interrupt-Race Fix (`cat-queue-sync`)

Fixes a stock `MAIN 01-10` interrupt-safety bug in `cat_command_poll` (`0x01926c`)
that causes back-to-back `;`-terminated CAT commands to be corrupted and rejected
with `?;?;` when the `SCI4` receive interrupt (`vector_rxi4`) completes a second
command while the main loop is dequeuing the first.

## Root cause in stock `MAIN 01-10`

Stock `MAIN` buffers incoming CAT commands in a 30-slot circular queue
(`cat_rx_queue`, `0xff8207`, 60 bytes per slot) indexed by `cat_rx_queue_head`
(`0xff8206`) and `cat_rx_queue_count` (`0xff8205`). The SCI4 receive ISR
(`vector_rxi4` → `cat_rx_queue_push_isr`, `0x01de4e`) computes its write slot as
`tail = (cat_rx_queue_head + cat_rx_queue_count) % 30`.

Yaesu wrapped the main-loop *producer* (Auto Information's `cat_rx_queue_push_atomic`,
`0x01de32`) by masking `SCI4` in `io_iprl` (`0xfffd57`), but left the main-loop
*consumer* (`cat_command_poll`, `0x01926c`) completely unmasked and decremented
`cat_rx_queue_count` **before** copying the slot or advancing `cat_rx_queue_head`:

1. `cat_rx_queue_count--` (`1 → 0`, while `head` is still `0`).
2. `memcpy_bytes` copies 59 bytes from `cat_rx_queue[head]` into `cat_cmd_buffer`.
3. `cat_rx_queue_head++` (`0 → 1`).

If `count == 1` and a second command's `;` triggers `vector_rxi4` anywhere during
step 2's 60-byte copy, the ISR computes `tail = head + 0 = head`, overwrites the
slot currently being copied, and bumps `count` back to `1`. Command 1 finishes
copying torn bytes (`?;`), and `head` advances to stale slot `1`, so the next poll
reads garbage (`?;`) while command 2 is lost in slot `0`. Even when `count >= 2`,
the unmasked `count--` read-modify-write can lose a concurrent ISR increment.

## What this patch changes

- **Single 4-byte `jmp` hook at `0x019298` (`expect = 1a086aa8`):** Replaces the
  stock `count--` / `memcpy_bytes` / `head++` sequence inside `cat_command_poll`
  and resumes at `0x0192da` (`jsr cat_rts_cts_update`), leaving upstream
  `ft891_scope`'s hook at `0x0192db..0x0192dd` completely untouched.
- **Copy first, update atomically:**
  1. Copies `cat_rx_queue[head]` (59 bytes + `cat_cmd_param_len`) into
     `cat_cmd_buffer` **first** while `count >= 1`, so `tail = (head + count) % 30`
     cannot alias `head` (and a full 30-slot queue drops overflow without touching
     any slot). No interrupts are masked during the 60-byte copy.
  2. Masks **only** `SCI4` in `io_iprl` (`0xfffd57` bits 6..4, preserving bits
     3..0 and leaving TPU timers, CW keyer, PANEL, and DSP IRQs unmasked), reads
     back `0xfffd57` as a hardware bus barrier, advances `cat_rx_queue_head`
     (mod 30), re-reads and decrements `cat_rx_queue_count`, and restores
     `0xfffd57`.
- **Footprint:** 104 B MAIN flash cave (`0x54b00`), 0 B MAIN RAM, 0 B FRAM, no
  PANEL or DSP changes, and zero declared conflicts.

## Verification

- `patches/cat-queue-sync/test_host.c`: C99 host model reproducing the stock
  `count == 1` slot-overwrite / desync bug and verifying the patched copy-first
  + SCI4-masked dequeue across `count == 1`, `count == 30`, and wraparound.
- `patches/cat-queue-sync/test_sim.s`: Linked H8SX simulator test executing real
  `_cat_queue_sync_dequeue` with a `memcpy_bytes` stub that actively injects a
  simulated `vector_rxi4` push mid-copy.
- `patches/cat-queue-sync/test-acceptance.ts`: Dual-MCU `RadioSim` acceptance
  suite blasting unpaced multi-command CAT bursts across all 45 boot-phase
  offsets (`0..44 ms`), 36-command ring wraparound, `AI1;` concurrent synthetic
  pushes, and Distribution 20 Recommended stack coexistence.
