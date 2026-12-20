# Runtime CPU Idle Sleep (`idle-sleep`)

Operator-invisible power-saving patch for both **MAIN (`01-10`)** and **PANEL (`01-01`)** that puts each `R5F61653RN50FPV` (H8SX/1653R) MCU into **CPU Sleep mode** (`SBYCR.SSBY = 0`, `SLEEP`) at the bottom of each idle main-loop pass instead of busy-spinning 100% at ~44.24 MHz.

> **Simulator tested (`cpu`).** Verified in host C tests, `h8sx_elf_run`, and dual-MCU `RadioSim` acceptance tests (including stacking with the full Recommended pack). Hardware current measurements and on-radio verification are pending — see the [bench checklist](bench-card.md).

## How it works

Both stock firmwares run tight main loops that poll for work continuously even when every 1 ms tick and UART frame has already been handled. With `idle-sleep`:

- **All peripherals stay awake (`SBYCR.SSBY = 0`):** Timers (`TPU0`/`TPU3`), UARTs (CAT, PANEL, DSP, FC-50), PWMs, ADCs, and encoders keep running at stock clocks with zero baud, timing, or audio changes.
- **Instant interrupt wakeup:** Any peripheral interrupt (UART RX/TX or the existing 1 ms `TGI0A` / `TGI3A` tick) wakes the CPU in under 1 µs. Even if an event lands right before `SLEEP`, the 1 ms tick bounds worst-case wakeup latency to ≤ 1 ms — well inside MAIN's 5 ms PANEL ACK window and the ~379 ms watchdog.
- **Zero-delay fast paths:** `SLEEP` is skipped whenever active TX (`tx_rx_seq_state != 0`), an active band scope sweep, queued CAT commands, pending PANEL/MAIN ACKs, unread UART RX bytes, or a pending 1 ms tick need immediate processing.
- **Safe Software Standby power-off:** Stock boot initializes `io_sbycr = 0xc8` (`SSBY = 1`) for soft power-off. Runtime idle sleep clears only bit 7 (`0x48`, preserving `STS2..0` and `OPE`). MAIN's stock shutdown paths all explicitly write `0xc8` before halting; PANEL's `vector_irq0` power-loss handler does not, so the PANEL half hooks `vector_irq0` after the 3-read `io_port1` bit 0 check to restore `io_sbycr = 0xc8` before the permanent Standby `SLEEP` loop.
- **Mixed-flash safe:** MAIN and PANEL halves have zero wire-protocol coupling and are safe to flash independently or in either order.

## Stacking & compatibility

- **Targets:** MAIN `01-10` **and** PANEL `01-01` (independent; either or both may be installed).
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with:** The full Recommended pack (`key-bus`, `lifecycle-bus`, `display-bus`, `badge-bus`, `scratch-bus`, `function-pages`, `menu-favorites`, `softkey-pages`, `shift-multi`, `dual-tx-meter`, `swr-replay`, `voltmeter`, `bandupdown`, etc.).

## Technical details

### Hooks & behavior

- **MAIN `01-10` hook (`0x0015F2` → `0x50800`):** Wraps `jsr frequency_tx_task` (`0x017BBA`), the last task in `main_task_loop` (`0x0015B6`) before `bra 0x0015B6`. When `cat_rx_queue_count != 0` and `cat_rx_parser_state != 0` (back-to-back CAT command mid-reception), calls `cat_rx_timeout_tick` (`0x019240`) and returns awake so stock `cat_command_poll` does not race `vector_rxi4`'s queue push. Otherwise runs stock `frequency_tx_task` and returns immediately if `tx_rx_seq_state != 0`, `scope_sweep_state != 0`, `cat_rx_queue_count != 0`, `cat_rx_parser_state != 0`, `panel_link_flags` bit 5 (`0x20`, pending PANEL ACK) is set, any of `io_ssr_2`/`io_ssr_4`/`io_ssr_5` has `RDRF` (bit 6) set, or `main_dial_counter != tick_prev_isr_count`. Otherwise clears `io_sbycr` bit 7 (`0xFFFDC6 &= 0x7F`) and executes `SLEEP` (`0x0180`).
- **PANEL `01-01` idle hook (`0x007C7A` → `0x10A00`):** Wraps `jsr key_input_entry` (`0x00932E`) at the tail of `main_loop_fixture_prefix` (`0x007C72`). Calls stock `key_input_entry`, returns immediately if `rx_ring_read_ptr != rx_ring_write_ptr`, `link_status_flags & 0x33 != 0` (DSP-write flags or pending ACK/NAK), `io_ssr_4` `RDRF` (bit 6) is set, or `tick_isr_counter != tick_prev_isr_count`. Otherwise clears `io_sbycr` bit 7 (`0xFFFDC6 &= 0x7F`) and executes `SLEEP` (`0x0180`).
- **PANEL `01-01` power-off hook (`0x001074` → `0x10A00` cave):** Wraps `jsr delay_40_iters` (`0x0016BC`) on the confirmed power-loss branch of `vector_irq0` (`0x001004`), restoring `io_sbycr = 0xC8` (`SSBY = 1`) before `vector_irq0` stops all modules and enters its permanent `SLEEP` loop.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hook | `0x0015F2` (`jsr frequency_tx_task`) | Tail of `main_task_loop`; clear of `lifecycle-bus`, `softkey-pages`, `modekeys`, and all meter hooks. |
| MAIN `01-10` cave | `0x50800`–`0x50893` (148 B) | High erased arena above `band-badge`. |
| PANEL `01-01` hooks | `0x007C7A` (`jsr key_input_entry`), `0x001074` (`jsr delay_40_iters`) | Idle loop tail + confirmed `vector_irq0` power-loss branch. |
| PANEL `01-01` cave | `0x10A00`–`0x10A87` (136 B) | High erased arena above `swr-replay`. |
| RAM / FRAM | `0 B` MAIN RAM, `0 B` PANEL RAM, `0 B` FRAM | Completely stateless. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run:

```sh
mise run check
mise -E h8 run verify-all idle-sleep
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance idle-sleep
```

See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
