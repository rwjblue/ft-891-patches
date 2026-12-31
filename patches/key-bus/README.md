# Shared Key Dispatch Bus & `[F]`-Shift Preview (`key-bus`)

Base patch for MAIN `01-10` that adds a comfortable **`[F]`-Shift layer with live on-screen previews** and lets multiple front-panel mods (`menu-favorites`, `softkey-pages`, `shift-multi`, and future key/mic shortcuts) stack together cleanly without colliding on stock key-dispatch code.

![RadioSim FT-891 LCD strip showing normal RX screen vs holding [F] for at least 250 ms to reveal live Shift-layer preview](../../docs/screenshots/key-bus.png)

*(With `key-bus` installed alone, all plugin slots stay empty and the screen remains stock; the capture above shows live Shift preview with `menu-favorites`, `softkey-pages`, and `shift-multi` installed.)*

> **Partial radio check.** On [one MAIN + PANEL build, `0CC-000QC7`](../../docs/bench-2026-12-12.md#paired-main-and-panel), the operator recalled three custom Shift favorites. A plain key and its Shift shortcut both worked on P2. This doesn't identify the installed file or verify every chord.
>
> **Simulator-tested (`cpu`). Partial radio check** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.3, `a2835f34e5a8…` only). Holding F showed the Shift preview and shortcuts worked. Timing and the full key matrix remain open. See the [open bench checks](bench-card.md).

## How it works on the radio

On the normal receive operating screen (no menu, pop-up, list, or TX active), `key-bus` automatically adapts **`[F]`** timing based on whether any `[F]`-Shift mod (`menu-favorites`, `softkey-pages`, `shift-multi`, or another `f_chord`/`f_preview` consumer) is installed:

- **With at least one `[F]`-Shift mod installed:**
  - **Quick tap `[F]` (`< 250 ms`):** 100% stock — immediately opens **`F-LIST`**, and rapid-tapping `[F]` continues cycling through `F-LIST` pages as usual.
  - **Hold `[F]` (`250 ms` – `2.0 s`):** Switches the operating screen into **live Shift preview** (for example, showing your `menu-favorites` codes on `[A]`/`[B]`/`[C]`, `PG1`/`PG2` above `[CLAR]`, and `MLT:<binding>` on Page 4). While holding `[F]`, tap any chord key or turn **MULTI** to run its shifted action.
  - **Peek and cancel (release between `250 ms` and `2.0 s`):** If you hold `[F]` just to check what is bound and let go without pressing another key, the radio quietly returns to the normal screen **without** popping open `F-LIST`.
  - **Hold `[F]` for `2.0 s`:** Opens the numbered **Menu** as usual (extended from stock's 1.0 s so you have a relaxed 1.75 s window to read the preview and tap a chord key).
- **Without any `[F]`-Shift mod installed** (for example standalone `key-bus`, or builds where `key-bus` is pulled in only by non-Shift mods like `voice-memory-repeat`, `swr-sweep`, `quick-tune`, `band-key`, `clar-xit`, or `eco-dim`):
  - **`[F]` stays 100% stock** — holding `[F]` for **`1.0 s`** opens the numbered **Menu** immediately, releasing `[F]` anywhere under `1.0 s` opens **`F-LIST`**, and Shift preview is skipped.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch required — even for the live Shift preview).
- **Required by:** [`mode-select`](../mode-select/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`function-pages`](../function-pages/README.md) (including Profiles), [`quick-tune`](../quick-tune/README.md).
- **Conflicts:** None.
- **Stacks cleanly with:** [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### Hook points & erased slot tables (`0x40000`–`0x402DF`)

`key-bus` 1.1 (simulator only) hooks six `key_dispatch_hook` (`0x00CE82`) phases, MULTI rotation and the tail soft-key formatter (`0x022F62` in `panel_build_operating_payload`) once, then dispatches through eight erased (`0xFF`) big-endian 4-byte function-pointer tables. Because `key-bus` reserves those tables without emitting bytes into them, dependent patches can write individual 4-byte `ptr` regions without overlapping `key-bus` or each other in `891flash`.

| Table | Base address | Size | Index | Stock fallback |
| --- | --- | ---: | --- | --- |
| `press` | `0x40000` | 128 B | `active_key_code` (`0..31`) | `key_press_dispatch` (`0x00D23C`) |
| `short_release` | `0x40080` | 128 B | `active_key_code` (`0..31`) | `key_short_release_dispatch` (`0x00D2C8`) |
| `long_hold` | `0x40100` | 128 B | `active_key_code` (`0..31`) | `key_long_hold_dispatch` (`0x00D354`) |
| `multi_press` | `0x40180` | 128 B | `active_key_code` (`0..31`) | `key_multi_press_dispatch` (`0x00D46C`) |
| `f_chord` | `0x40200` | 128 B | Second key (`0..31`) while `[F]` (`1`) is held | Falls back to `multi_press[1]`, then stock |
| `f_preview` | `0x40280` | 32 B | Plugin slot (`0..7`) called while `[F]` held ≥ 250 ms | Invokes all populated slots in order (`er2` = payload base `0xFF2494`) |
| `modal_key` | `0x402A0` | 32 B | Modal interceptor (`0..7`) before per-key tables | `r0l` = key, `r0h` = phase. Only slots 4–7 get repeat (4) and final release (5). |
| `modal_key_ext` | `0x58E00` | 32 B | Extended modal interceptor (`0..7`, logical `8..15`, 1.2+) | Scanned immediately after `modal_key[0..7]`; receives all six phases `0..5`. |
| `turn` | `0x402C0` | 32 B | MULTI rotation interceptor (`0..7`) | `r0l` = raw delta magnitude (not detents), `r0h` = 0 forward / 4 reverse. Fall through to the original route, including Favorites and shift-multi. |

Common front-panel key codes (`byte 0` of `debounced_key_matrix`): `0` = `MULTI` push, `1` = `[F]`, `2` = `[A]`, `3` = `[B]`, `4` = `[CLAR]`, `5` = `[C]`, `6` = `[QMB]`, `7` = `[M>A]` (`8..15` = `BAND`/`MODE`/`FAST`/`V/M`, `16..31` = microphone keypad).

See the [generated key slot registry](../README.md#key-bus-consumers) for
current assignments. Indexes are relative to each table, starting at zero.
Key dispatch and preview stay independent of the [lifecycle bus](../lifecycle-bus/README.md):
a key callback must handle the current input phase, not wait for a slow tick.

### Plugin ABI

Dependent patches declare `requires = ["key-bus"]` and populate their slots via `[[target.main.ptr]]` with `over = "erased"`:

- **Key handlers:** `r0l` holds the key index (`0..31`; for `f_chord`, the second key held with `[F]`). `key-bus` preserves `er0`–`er3` across calls; plugins may use `er0`–`er3` as scratch and must preserve `er4`–`er6`. Return `r0l != 0` (`1`) if handled, or `0` to fall through cleanly to stock. On a consumed short release (including a modal handler), the bus also suppresses stock final release dispatch. Shift previews and chords skip Version Info, Memory Temp, panel test and startup screens.
- **Preview callbacks (`f_preview[0..7]`):** Called on every operating-screen frame while `[F]` is held ≥ 250 ms with `er2 = 0xFF2494` (start of the `0x20` PANEL payload). Callbacks may rewrite soft-key boxes (`er2 + 100..123`) or the Page 4 sub-display line (flags at `er2 + 36`, text at `er2 + 41..55`; `+69..99` holds status badges) before the packet is sent to PANEL.
- **Modal and turn callbacks (1.1):** Same register rules as key handlers. Return 1 to consume the event, 0 to try the next slot. Modal phases 0–3 remain press, short release, long hold and chord. To own a whole gesture across a screen change, set bit 0 of `key_event_flags` at press too. No later release callback is guaranteed. A consumed turn still resets APO and clears the pending steps.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN reserved erased slots | `0x40000`–`0x402DF` (736 B) + `0x58E00`–`0x58E1F` (32 B) | Left erased (`0xFF`) for dependent plugins (`modal_key_ext` added in 1.2). |
| MAIN flash cave | `0x41900`–`0x41DB7` (1208 B) | High erased arena; clear of all published `891flash` caves. |
| Turn and extended phase ABI marker | `0x41DFC` (4 B) | `KBT1` lets optional clients skip activation on older builds. |
| MAIN flash hooks | `0x00B932`, `0x00CF28`, `0x00CF72`, `0x00CF76`, `0x00CF8C`, `0x00CFA2`, `0x00CFCE`, `0x022F62` (8 × 4 B) | MULTI steps, six key phases and soft-key formatter. |
| MAIN scratch RAM | `0xFF9016` (1 B) | `[F]` 2-second hold extension state (`0` = first 1 s, `1` = second 1 s). |
| External SPI FRAM | `0 B` | — |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all key-bus` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
