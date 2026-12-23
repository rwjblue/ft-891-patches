# CTCSS/DCS RX LPF Select (PD2) Sync Fix (`ctcss-lpf-sync`)

Fixes a stock MAIN `01-10` bug where Port D bit 2 (`PD2`, `io_pddr` `0xffff5c`
bit 2 — the CTCSS/DCS RX analog low-pass filter cutoff select) goes out of sync
with `ctcss_isr_flags` (`0xff2052`) bit 4 on cold boot and when scrolling
CTCSS/DCS settings with the `MULTI` knob.

In stock MAIN `01-10`:
- `ctcss_rx_load_filter_coeffs` (`0x02cd12`) sets `ctcss_isr_flags` bit 4
  (`PD2 = 1`, low LPF cutoff) for tone indices `0..19` (`67.0–127.3 Hz`) and
  clears it (`PD2 = 0`, higher cutoff) for indices `20..49` (`131.8–254.1 Hz`).
- `dcs_rx_tpu4_start` (`0x02d354`) sets `ctcss_isr_flags` bit 4 (`PD2 = 1`) for
  DCS decode.
- Only `rf_frontend_gpio_update` (`0x0280dc`, called from
  `vfo_frequency_synth_task`) copies `ctcss_isr_flags` bit 4 to `io_pddr` bit 2.

Two stock paths update `ctcss_isr_flags` bit 4 without refreshing `PD2`:
1. **Cold boot:** `vector_reset` (`0x0007c8`) calls `vfo_frequency_synth_task`
   (`0x000908`) *before* `ctcss_dcs_boot_init` (`0x000918`), leaving `PD2 = 0`
   when booting into FM TSQL (`67.0–127.3 Hz`) or DCS until the next synth
   refresh.
2. **`MULTI`-knob scroll:** `multi_knob_adjust_dispatch` (`0x00bd20`, cases
   `0x25` and `0x26`) calls `ctcss_dcs_sync_mode` (`0x02c8d6`) without marking
   the synth dirty or updating `PD2`, leaving `PD2` stuck when scrolling across
   `127.3 Hz` (`0x13`) ↔ `131.8 Hz` (`0x14`) until you tune, change mode, or
   transmit.

`ctcss-lpf-sync` hooks both RX tail calls inside `ctcss_dcs_sync_mode`
(`0x02c918` and `0x02c92e`) so every RX CTCSS/DCS setup — cold boot, `MULTI`
scroll, F-LIST toggle, CAT, and TX→RX return — immediately mirrors
`ctcss_isr_flags` bit 4 onto `io_pddr` bit 2 (`PD2`).

> **Simulator tested only (`cpu`).** Verified in host C unit tests, the H8SX
> CPU simulator, and full dual-MCU `RadioSim` acceptance tests across cold boot
> (FM TSQL `127.3 Hz`, `131.8 Hz`, and DCS), `MULTI`-knob scrolling across
> `127.3 ↔ 131.8 Hz` and DCS codes, and Recommended stack coexistence. Physical
> bench verification is still pending — see the [bench card](bench-card.md).

## How it works

- **Two tail-call hooks in `ctcss_dcs_sync_mode` (`0x02c8d6`):**
  - `0x02c918` (`jsr @0x02cd12:24` before `rts`) → `jmp @_ctcss_lpf_sync_ctcss:24`
  - `0x02c92e` (`jsr @0x02d354:24` before `rts`) → `jmp @_ctcss_lpf_sync_dcs:24`
- **Immediate, register-transparent `PD2` sync:** Each trampoline runs the
  stock routine (`ctcss_rx_load_filter_coeffs` or `dcs_rx_tpu4_start`), tests
  `ctcss_isr_flags` (`0xff2052`) bit 4, and sets or clears `io_pddr` (`0xffff5c`)
  bit 2 directly — matching `rf_frontend_gpio_update` (`0x028222`) bit-for-bit
  without touching any other Port D pin, any general-purpose register, or
  triggering redundant PLL/DDS/DSP synth passes.

## Footprint and stacking

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` flash cave | `40 B` at `0x54800` | `_ctcss_lpf_sync_ctcss` / `_ctcss_lpf_sync_dcs` + `PD2` mirror |
| MAIN `01-10` hooks | `0x02c918` (`5e02cd12`), `0x02c92e` (`5e02d354`) | RX TSQL and DCS tail calls inside `ctcss_dcs_sync_mode` (`0x02c8d6`) |
| MAIN RAM | `0 B` | Uses stock `ctcss_isr_flags` (`0xff2052`) bit 4 |
| FRAM | `0 B` | 100% rollback-safe |
| Requires / Conflicts | None / None | Stacks cleanly with all local and community patches |
