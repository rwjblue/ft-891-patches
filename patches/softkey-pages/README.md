# Two-Page Soft-Key Toggle (`softkey-pages`)

Doubles your front-panel `[A]`/`[B]`/`[C]` soft keys from **3 to 6** by letting **`[F]` + `[CLAR]`** flip between two independent customizable pages — while leaving plain **`[CLAR]`** 100% stock for RIT/XIT (`05-18 CLAR SELECT`) and Menu default-reset.

![FT-891 160x48 LCD mockup showing Page 1 soft keys, holding [F] to preview PG2 above [CLAR], and the toggled Page 2 soft keys WDH DNR MON](../../docs/mockups/softkey-pages.png)

*(Mockup highlights the Shift-layer `PG2` preview and Page 2 soft keys in red for clarity; they render monochrome black on the actual 160×48 LCD.)*

> **Simulator-tested (`cpu`). Partial radio check** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.1, `7e9b167fc18b…` only). F + CLAR changed the A/B/C labels. The double beep initially sounded like cancellation ([#69](https://github.com/rwjblue/ft-891-patches/issues/69)). No rebind or persistence check. See the [open bench checks](bench-card.md).

## How to use it

- **Flip between Page 1 and Page 2:** From the normal receive operating screen (no menu, pop-up, or list open), **hold `[F]`** and **tap `[CLAR]`**.
  - After holding `[F]` for ~250 ms, the 4th bottom box (`CLA`, directly above `[CLAR]`) flips to an inverted **`PG2`** (while on Page 1) or **`PG1`** (while on Page 2) so you can see which page you are switching to.
  - Tapping `[CLAR]` plays the confirmation beep and swaps both the `[A]`/`[B]`/`[C]` labels and their button actions immediately.
- **First-boot defaults:**
  - **Page 1** is seeded automatically from whatever `[A]`/`[B]`/`[C]` soft keys you already have configured on your radio (so nothing is overwritten).
  - **Page 2** starts with **`WDH`**, **`DNR`**, **`MON`**.
- **Customize either page on the radio:** Use the normal stock **`F-LIST`** gesture (short-tap `[F]`, highlight any function, long-hold `[A]`, `[B]`, or `[C]`) on whichever page is active. Whenever you flip pages, `softkey-pages` snapshots your current `[A]`/`[B]`/`[C]` assignments into the departing page, loads the incoming page, and saves both pages to FRAM so they survive power cycles.
- **Plain `[CLAR]` is untouched:** Quick-tapping `[CLAR]` still toggles RIT/XIT on the operating screen, and pressing `[CLAR]` while editing a Menu item still resets it to default.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md).
- Page changes are blocked during TX, even if `[F]` was pressed in RX. A page change closes any active DSP auxiliary bar.
- **Conflicts:** `modekeys` (upstream [`ft891_modekeys`](https://github.com/fventuri/891flash/tree/main/patch-src/modekeys) also swaps `0xFF8CEE`–`0xFF8CF0` automatically on mode changes).
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`idle-multi`](../idle-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### How it works

`softkey-pages` attaches exclusively to two `key-bus` slots (`f_chord[4]` for `[F]` + `[CLAR]` and `f_preview[1]` for the live `PG1`/`PG2` label), writing zero stock ROM hooks:

- On first toggle after boot (detected via a 2-byte RAM magic `'PG'` at `0xFF900C`), it reads FRAM `0x5807`–`0x580E`. If uninitialized (magic != `'P'`), it copies the live `soft_key_assignments` (`0xFF8CEE`–`0xFF8CF0`) into Page 0 and seeds Page 1 with `[10, 15, 3]` (`WDH`, `DNR`, `MON`).
- On each `[F]` + `[CLAR]` chord, it snapshots the live `soft_key_assignments` into the active page, flips `active_page ^= 1`, writes the incoming page into `0xFF8CEE`–`0xFF8CF0`, persists the 8-byte block to FRAM `0x5807`–`0x580E`, and calls stock `fram_save_setting_16e` (`0x002736`) and `fram_save_setting_170` (`0x002744`) so stock FRAM stays in sync across cold boots.
- During `[F]`-hold preview (`≥ 250 ms`), `f_preview[1]` rewrites the 4th soft-key box (`payload + 118..123`) to inverted `"PG2"` or `"PG1"`.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `f_chord[4]` (`0x40210`) + `f_preview[1]` (`0x40284`) — 2 × 4 B | Zero stock ROM hooks; leaves plain `[CLAR]` untouched. |
| MAIN flash cave | `0x40D00`–`0x40F27` (552 B) | High erased arena. |
| MAIN scratch RAM | `0xFF900C`–`0xFF9015` (10 B) | 2 B cache magic (`'PG'`) + 8 B FRAM mirror. |
| External SPI FRAM | `0x5807`–`0x580E` (8 B) | Magic `'P'` (`0x50`) + active page (`0`/`1`) + 3 B Page 0 + 3 B Page 1. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all softkey-pages` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
