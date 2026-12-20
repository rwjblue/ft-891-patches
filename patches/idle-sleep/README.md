# Runtime CPU Idle Sleep (`idle-sleep`)

Operator-invisible power-saving patch for both **MAIN (`01-10`)** and **PANEL (`01-01`)** that puts each `R5F61653RN50FPV` (H8SX/1653R) MCU into **CPU Sleep mode** (`SBYCR.SSBY = 0`, `SLEEP`) at the bottom of each idle main-loop pass, lowers post-boot system clocks via `SCKCR = 0x0112` (`Iφ = Pφ = 22.12 MHz`, `Bφ = 11.06 MHz`), and stops MAIN's unused 8-bit timers (`TMR0..7`) plus idle `SCI6` (external FC-50 tuner, cleanly re-enabled on init).

> **Simulator tested (`cpu`).** Verified in H8SX CPU sim and dual-MCU `RadioSim` acceptance tests (including `SCKCR` clock scaling, `MSTPCR` peripheral gating, FC-50 tuner attach/tune/detach, and stacking with `eco-dim` + the full Recommended pack). Hardware current measurements and on-radio verification are pending — see the [bench checklist](bench-card.md).

## How it works

Both stock firmwares leave `SCKCR = 0x0010` (`Iφ = 44.24 MHz`, `Pφ = 22.12 MHz`, unused external bus `Bφ = 44.24 MHz`) and spin 100% in tight main loops even when every 1 ms tick and UART frame has already been handled. Based on the Renesas `REJ09B0413-0200` Table 29.2 current curves, `SLEEP` alone at 44.24 MHz saves ~10–25 mA combined across MAIN + PANEL; adding `SCKCR = 0x0112` clock reduction and MAIN unused peripheral stops cuts another ~15–28 mA, for an estimated **~25–53 mA** total 3.3 V / 13.8 V receive reduction (1:1 through the linear 3.3 V LDOs):

- **Zero peripheral clock changes (`SCKCR = 0x0112`):** On the first post-boot idle pass (leaving boot and power-off timings 100% stock), both MAIN and PANEL switch `Iφ` from `×4` (44.24 MHz) to `×2` (22.12 MHz) and unused external bus `Bφ` from `×4` to `×1` (11.06 MHz) while keeping `Pφ` at stock `×2` (22.12 MHz). Every UART baud rate (CAT, PANEL, DSP, FC-50), 1 ms `TPU0`/`TPU3` tick, backlight PWM, sidetone pitch, and WDT timeout stays identical.
- **Unused MAIN peripheral module-stops (`MSTPCRA`/`MSTPCRC`):** On MAIN's first idle pass, stops unused 8-bit timers `TMR0..7` (`MSTPCRA` high byte `|= 0x03`, `MSTPCRC` high byte `|= 0x30`, preserving `MSTPCRC` low byte `0xE0` for 40 KiB on-chip RAM). Also stops `SCI6` (`MSTPC14`, `MSTPCRC` high byte `|= 0x40`) whenever no external FC-50 tuner is active (`wait_timer_flags` bit 0 == 0), with a `tuner_sci6_init` (`0x02E3F2`) entry hook clearing `MSTPC14` before stock code touches any `SCI6` register. (PANEL already stops all unused peripherals in stock `MSTPCR*`.)
- **All active peripherals stay awake (`SBYCR.SSBY = 0`):** Timers (`TPU0`/`TPU3`), active UARTs, PWMs, ADCs, DACs, and encoders keep running uninterrupted during `SLEEP`.
- **Instant interrupt wakeup:** Any peripheral interrupt (UART RX/TX or the existing 1 ms `TGI0A` / `TGI3A` tick) wakes the CPU in under 1 µs. Even if an event lands right before `SLEEP`, the 1 ms tick bounds worst-case wakeup latency to ≤ 1 ms — well inside MAIN's 5 ms PANEL ACK window and the ~379 ms watchdog.
- **Zero-delay fast paths:** `SLEEP` is skipped whenever active TX (`tx_rx_seq_state != 0`), an active band scope sweep, queued or mid-frame CAT commands, pending PANEL/MAIN ACKs, unread UART RX bytes, or a pending 1 ms tick need immediate processing.
- **Safe Software Standby power-off:** Stock boot initializes `io_sbycr = 0xc8` (`SSBY = 1`) for soft power-off. Runtime idle sleep clears only bit 7 (`0x48`, preserving `STS2..0` and `OPE`). MAIN's stock shutdown paths all explicitly restore `io_sckcr = 0x0010`, `io_sbycr = 0xc8`, and `MSTPCRA/B/C = 0xffff` before halting; PANEL's `vector_irq0` power-loss handler does not restore `SBYCR`, so the PANEL half hooks `vector_irq0` after the 3-read `io_port1` bit 0 check to restore `io_sbycr = 0xc8` before the permanent Standby `SLEEP` loop.
- **Mixed-flash safe:** MAIN and PANEL halves have zero wire-protocol coupling and are safe to flash independently or in either order.

## Stacking & compatibility

- **Targets:** MAIN `01-10` **and** PANEL `01-01` (independent; either or both may be installed).
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with:** `eco-dim` and the full Recommended pack (`key-bus`, `lifecycle-bus`, `display-bus`, `badge-bus`, `scratch-bus`, `function-pages`, `menu-favorites`, `softkey-pages`, `shift-multi`, `dual-tx-meter`, `swr-replay`, `voltmeter`, `bandupdown`, etc.).

## Technical details

### Hooks & behavior

- **MAIN `01-10` idle hook (`0x0015F2` → `0x50800`):** Wraps `jsr frequency_tx_task` (`0x017BBA`), the last task in `main_task_loop` (`0x0015B6`) before `bra 0x0015B6`. When `cat_rx_queue_count != 0` and `cat_rx_parser_state != 0` (back-to-back CAT command mid-reception), calls `cat_rx_timeout_tick` (`0x019240`) and returns awake so stock `cat_command_poll` does not race `vector_rxi4`'s queue push. Otherwise runs stock `frequency_tx_task` and returns immediately if `tx_rx_seq_state != 0`, `scope_sweep_state != 0`, `cat_rx_queue_count != 0`, `cat_rx_parser_state != 0`, `panel_link_flags` bit 5 (`0x20`, pending PANEL ACK) is set, any of `io_ssr_2`/`io_ssr_4`/`io_ssr_5` has `RDRF` (bit 6) set, or `main_dial_counter != tick_prev_isr_count`. On the first idle pass (`io_sckcr != 0x0112`), writes `io_sckcr = 0x0112`, sets `io_mstpcra` high byte `|= 0x03` (`TMR0..3`), and sets `io_mstpcrc` high byte `|= 0x30` (`TMR4..7`, leaving low byte `0xE0` untouched). Whenever `wait_timer_flags` bit 0 is clear, sets `io_mstpcrc` high byte `|= 0x40` (`SCI6`). Then clears `io_sbycr` bit 7 (`0xFFFDC6 &= 0x7F`) and executes `SLEEP` (`0x0180`).
- **MAIN `01-10` `tuner_sci6_init` hook (`0x02E3F2` → `0x50800` cave):** Replaces the 8-byte `io_scr_6 = 0` prologue with a `jmp` that clears `MSTPC14` (`0xFFFDCC &= 0xBF`), executes `io_scr_6 = 0`, and resumes stock `tuner_sci6_init` at `0x02E3FA`. Clobbers only `r0l` (matching stock entry).
- **PANEL `01-01` idle hook (`0x007C7A` → `0x10A00`):** Wraps `jsr key_input_entry` (`0x00932E`) at the tail of `main_loop_fixture_prefix` (`0x007C72`). Calls stock `key_input_entry`, returns immediately if `rx_ring_read_ptr != rx_ring_write_ptr`, `link_status_flags & 0x33 != 0` (DSP-write flags or pending ACK/NAK), `io_ssr_4` `RDRF` (bit 6) is set, or `tick_isr_counter != tick_prev_isr_count`. On the first idle pass (`io_sckcr != 0x0112`), writes `io_sckcr = 0x0112`. Then clears `io_sbycr` bit 7 (`0xFFFDC6 &= 0x7F`) and executes `SLEEP` (`0x0180`).
- **PANEL `01-01` power-off hook (`0x001074` → `0x10A00` cave):** Wraps `jsr delay_40_iters` (`0x0016BC`) on the confirmed power-loss branch of `vector_irq0` (`0x001004`), restoring `io_sbycr = 0xC8` (`SSBY = 1`) before `vector_irq0` stops all modules and enters its permanent `SLEEP` loop.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hooks | `0x0015F2` (`jsr frequency_tx_task`), `0x02E3F2` (`jmp` at `tuner_sci6_init`) | Tail of `main_task_loop` + external tuner `SCI6` init prologue; clear of `eco-dim`, `lifecycle-bus`, `softkey-pages`, `modekeys`, and all meter hooks. |
| MAIN `01-10` cave | `0x50800`–`0x508F7` (248 B) | High erased arena between `band-badge` and `eco-dim` (`0x50A00`). |
| PANEL `01-01` hooks | `0x007C7A` (`jsr key_input_entry`), `0x001074` (`jsr delay_40_iters`) | Idle loop tail + confirmed `vector_irq0` power-loss branch. |
| PANEL `01-01` cave | `0x10A00`–`0x10A9B` (156 B) | High erased arena between `swr-replay` and `eco-dim` (`0x10B00`). |
| RAM / FRAM | `0 B` MAIN RAM, `0 B` PANEL RAM, `0 B` FRAM | Completely stateless. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run:

```sh
mise run check
mise -E h8 run verify-all idle-sleep
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance idle-sleep
```

See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
