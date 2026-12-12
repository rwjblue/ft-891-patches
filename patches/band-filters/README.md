# Per-Band / Per-VFO Filter, DSP & Clarifier Preserve (`band-filters`)

> **Never enter Service Alignment Mode with `band-filters` installed. Restore stock MAIN first.** Alignment relies on `filter_reset` to clear filters and Clarifier settings. Keeping them active can invalidate measurements.

Stops the FT-891 from wiping your receive filter, DSP, and clarifier settings back to factory defaults every time you change bands, press **`[A/B]`**, or recall a memory/QMB channel. Each band and VFO automatically remembers its own settings across band changes and power cycles.

> **Simulator-tested (`cpu`). Partial radio check** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.1, `ba90458a75b6…` only). CW on 20 m and 40 m recalled independent DNR and WIDTH settings after band changes and restart. This was not a passband measurement or a same-band mode test ([#73](https://github.com/rwjblue/ft-891-patches/issues/73)). See the [open bench checks](bench-card.md).

## How it works on the radio

Dial in your filters on any band (for example, narrow CW width + APF + DNR on 40 m, and wide SSB width + IF shift + Contour on 20 m) and change bands via `[BAND]`, CAT `BD`/`BU`/`BS`, or `[A/B]` swap. Every band and VFO keeps its own saved receive setup independently:

| Setting | Modes | Stock band change / `[A/B]` | With `band-filters` |
| --- | --- | --- | --- |
| **IF WIDTH** (`WDH` on/off + normal & narrow) | SSB, CW, RTTY, DATA | Wiped to factory defaults | Preserved per band & VFO |
| **IF SHIFT** (`SFT` on/off + Hz offset) | SSB, CW, RTTY, DATA | Zeroed / turned off | Preserved per band & VFO |
| **DNR** (on/off + level `1..15`) | All non-FM | Reset to OFF + level `1` | Preserved per band & VFO |
| **CONTOUR** (on/off + frequency) | SSB, CW, RTTY, DATA, AM, FM | Turned off + reset to 300 Hz | Preserved per band & VFO |
| **MANUAL NOTCH & DNF** (on/off + frequency) | SSB, CW, RTTY, DATA, AM, FM | Turned off + reset to 1500 Hz | Preserved per band & VFO |
| **CW APF** (on/off + −250 to +250 Hz offset) | CW, CW-R | Turned off | Preserved per band & VFO |
| **Clarifier (RIT/XIT)** (on/off + offset Hz) | All | Turned off (offset kept) | Preserved per band & VFO |

Stock firmware already kept frequency, mode, `NB`, `IPO/AMP`, `ATT`, `NAR`, `AGC`, and `CW BK-IN` per band; those continue working identically.

> **Check XIT before transmitting.** Returning to a band or swapping VFOs with `[A/B]` can restore an armed TX Clarifier and its offset. Because Clarifier on/off is stored inside each band's own record, leaving Clarifier ON on 40 m will **not** bleed onto 20 m (20 m loads its own Clarifier state). Returning to 40 m restores 40 m's Clarifier ON state — matching what stock firmware already does across a power cycle.

### What stays global (unchanged)

Settings outside the per-band record remain global as stock: RF power (`16-01`–`16-06`), CW speed/pitch/keyer type (`04-01`), VOX/PROC/MONI/mic gain/TX EQ, meter selection, and soft-key assignments.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** None (standalone).
- **Conflicts:** `ifshift_preserve` (upstream [`ft891_ifshift_preserve`](https://github.com/fventuri/891flash/tree/main/patch-src/ifshift) only preserves SSB width/shift `0xFF207B`–`0xFF2085`; `band-filters` supersedes it across all 6 modes plus DNR, Contour, Notch/DNF, APF, and Clarifier).
- **Stacks cleanly with:** [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `scope`).

## Technical details

### Why stock FT-891 loses these settings

Stock MAIN `01-10` already saves every band's and VFO's 90-byte (`0x5A`) record (`0xFF2070`–`0xFF20C9`) to SPI FRAM (`0x089E + band * 90` for VFO-A, `0x1654 + band * 90` for VFO-B) as soon as you tweak a filter or DSP control. On band change, `[A/B]` swap, or memory/QMB recall, `vfo_apply_band_record` (`0x0031FA`) and `vfo_reset_inactive_filters` (`0x003220`) load that saved 90-byte record back from FRAM — and then immediately call `filter_reset` (`0x00324A`), which overwrites the loaded filters with factory defaults unless `vfo_synth_flags` bit 0 is set (as during cold boot).

Replacing the entry of `filter_reset` (`0x00324A`, its only two callers in MAIN are `0x003202` and `0x00323C`) with a 2-byte `rts` (`0x54 0x70`) matches stock firmware's own cold-boot early-return path (`0x003252` → `0x00346E`) on every recall. Full factory reset is unaffected because `factory_reset_init_vfo_bands` (`0x001AC2`) initializes all FRAM band/QMB/memory records directly without calling `filter_reset`.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN in-place edit | `0x00324A` (2 B: `54 70` `rts`) | Stock `filter_reset` entry. |
| MAIN flash cave | `0 B` | No cave needed. |
| MAIN scratch RAM | `0 B` | — |
| External SPI FRAM | `0 B` | Uses stock per-band/per-VFO 90-byte FRAM records. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all band-filters` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
