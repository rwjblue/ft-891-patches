# Bench verification card: `data-wide-default`

> **Safety reminder:** This is a receive-only filter-default patch (zero TX path changes). Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing any experimental patch.

## No functional radio test · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `cc31a1bc1333764c45a2356549e58912b9266f42e7fec732473e905b5bef639d` only.

Installed but not exercised. CW recall is not a DATA width check.

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`) and build `data-wide-default.patch.json`.
- [ ] Flash MAIN only via `891flash`, power-cycle the radio, and confirm normal boot and receive audio.

## Test matrix (RX-only)

### 1. Default `DATA-U` width (`WDH` OFF)
- [ ] Tune **20 m FT8** (`14.074 MHz`) and switch mode to **`DATA-U`** with **`WDH` OFF** and **`NAR` OFF**.
- [ ] Confirm CAT `SH0;` returns `SH0017;` (`3000 Hz`) and WSJT-X / audio waterfall displays signals cleanly out to ~3000 Hz (no 500 Hz brick wall around 1250–1500 Hz).

### 2. Narrow toggle (`NAR` ON)
- [ ] Toggle **`NAR` ON** (`WDH` still OFF): confirm passband narrows immediately to **300 Hz** (`SH0;` returns `SH0006;`).
- [ ] Toggle **`NAR` OFF**: confirm passband returns cleanly to **3000 Hz**.

### 3. Manual `WDH` adjustment & long-press reset
- [ ] Enable **`WDH`** and rotate `MULTI` down to `1200 Hz` (or `800 Hz`): confirm audio narrows smoothly as stock.
- [ ] Long-press **`WDH`** to reset to default: confirm width snaps to **3000 Hz** (not 500 Hz).

- [ ] With `NAR` off, send `SH0010;` then `SH0000;`. Re-enable `WDH` and confirm it starts at 3000 Hz. Check the adjustment limits: 500–3000 Hz normally and 50–500 Hz with `NAR` on.

### 4. Other modes unaffected
- [ ] Switch to **USB** (`2400 Hz` default), **CW** (`2400 Hz` / `500 Hz` narrow), **RTTY** (`500 Hz` / `300 Hz` narrow), **AM**, and **FM**: confirm all other modes behave identically to stock.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. No extra FRAM slots are written by `data-wide-default`, so stock firmware resumes cleanly without a factory reset.
