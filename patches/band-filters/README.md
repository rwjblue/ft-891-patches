# Per-Band / Per-VFO Filter, DSP & Clarifier Preserve (`band-filters`)

> **Service Alignment Mode:** Set Menu **`19-06 BAND FILTERS`** = **`OFF`** (or CAT `EX19060;`) before entering Service Alignment Mode — or restore stock MAIN. Alignment relies on `filter_reset` to clear filters and Clarifier settings. Keeping them active can invalidate measurements.

Stops the FT-891 from wiping your receive filter, DSP, and clarifier settings back to factory defaults every time you change bands, press **`[A/B]`**, or recall a memory/QMB channel. Each band and VFO automatically remembers its own settings across band changes and power cycles.

> **Radio tested (`1.1.0`).** Verified on a physical FT-891 on [2026-12-26 (`09KJQ1GK3M`)](../../docs/bench-2026-12-26.md), following the earlier display check on [2026-12-12 (`0CC-000QC7`)](../../docs/bench-2026-12-12.md#paired-main-and-panel).
>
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

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-06` — `BAND FILTERS` (CAT `EX1906`)

Which per-band filter and DSP settings are preserved across band changes and [A/B] swaps.

- **Kind:** `enum` · **Default:** `ALL` (`2`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Stock reset on band change (also safe for Service Alignment Mode). |
| `1` | `SFT+WDH` | Preserve IF SHIFT and IF WIDTH across SSB/CW/RTTY/DATA; reset DNR, Contour, Notch, APF, and Clarifier. |
| `2` | `ALL` | Preserve all filter, DSP, and Clarifier settings per band (default). |

<!-- menu-settings:end -->

Persisted in FRAM `0x5B6C..0x5B6D`.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`menu-bus`](../menu-bus/README.md) (`19-06` / `0x51014`).
- **Conflicts:** `ifshift_preserve` (upstream [`ft891_ifshift_preserve`](https://github.com/fventuri/891flash/tree/main/patch-src/ifshift) only preserves SSB width/shift `0xFF207B`–`0xFF2085`; `band-filters` supersedes it across all 6 modes plus DNR, Contour, Notch/DNF, APF, and Clarifier).
- **Stacks cleanly with:** [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `scope`).

## Technical details

### Why stock FT-891 loses these settings

Stock MAIN `01-10` already saves every band's and VFO's 90-byte (`0x5A`) record (`0xFF2070`–`0xFF20C9`) to SPI FRAM (`0x089E + band * 90` for VFO-A, `0x1654 + band * 90` for VFO-B) as soon as you tweak a filter or DSP control. On band change, `[A/B]` swap, or memory/QMB recall, `vfo_apply_band_record` (`0x0031FA`) and `vfo_reset_inactive_filters` (`0x003220`) load that saved 90-byte record back from FRAM — and then immediately call `filter_reset` (`0x00324A`), which overwrites the loaded filters with factory defaults unless `vfo_synth_flags` bit 0 is set (as during cold boot).

Replacing the entry of `filter_reset` (`0x00324A`, its only two callers in MAIN are `0x003202` and `0x00323C`) with a 2-byte `rts` (`0x54 0x70`) matches stock firmware's own cold-boot early-return path (`0x003252` → `0x00346E`) on every recall. Full factory reset is unaffected because `factory_reset_init_vfo_bands` (`0x001AC2`) initializes all FRAM band/QMB/memory records directly without calling `filter_reset`.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN hooks | `0x003202`, `0x00323c` (`jsr _bf_filter_reset`) | Both callers of stock `filter_reset` (`0x00324A` left stock). |
| MAIN flash cave | `0x51B00` (424 B) | Mode dispatcher, `SFT+WDH` stack snapshot, and `19-06` descriptor. |
| Bus slot | `0x51014` (`menu-bus` slot 5 / `19-06`) | — |
| MAIN scratch RAM | `0xFF954C..0xFF954F` (4 B) | Cold-boot magic + cached mode `0..2`. |
| External SPI FRAM | `0x5B6C..0x5B6D` (2 B) | Magic `0xA5` + mode `0..2` (`OFF`/`SFT+WDH`/`ALL`). |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all band-filters` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
