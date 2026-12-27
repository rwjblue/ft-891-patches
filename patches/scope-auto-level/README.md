# Band Scope Auto Level (`scope-auto-level`)

![RadioSim FT-891 LCD strip comparing stock manual LV2 vs Auto Level (AUT) on the built-in LCD band scope](../../docs/screenshots/scope-auto-level.png)

Adds automatic noise-floor tracking and contrast scaling (**`AUT`**) to the FT-891's built-in LCD band scope.

On stock firmware, the LCD scope only offers three fixed manual level shifts (**`LV1`**, **`LV2`**, **`LV3`** — shifting the 25-pixel bars down by 16, 8, or 0 pixels). On noisy low bands (40 m / 80 m) signals can get lost in mid-scale grass or disappear completely if you step down a full `LV` notch. `scope-auto-level` tracks each sweep's ambient noise floor automatically and stretches real signals cleanly across the full 25-pixel bar height while clamping quiet bands (10 m / 6 m) so random receiver noise is not blown up into full-height bars.

- **Target:** `MAIN 01-10` only (`0 B` PANEL flash, `DSP` untouched)
- **Dependencies:** [`menu-bus`](../menu-bus/README.md) (`19-03` / `0x51008`; no `key-bus` dependency; completely disjoint from upstream `ft891_scope`)
- **Status:** Simulator tested only (requires physical radio bench verification before 1.0)

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-03` — `SCOPE AUTO LVL` (CAT `EX1903`)

Enable automatic noise-floor tracking and contrast scaling (AUT) on the LCD band scope.

- **Kind:** `bool` · **Default:** `ON` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Use manual LV1/LV2/LV3 scope levels. |
| `1` | `ON` | Auto-scale scope noise floor and contrast (default). |

<!-- menu-settings:end -->

## Operator Controls & Behavior

- **4-way `[C]` softkey cycle** on the Band Scope screen:
  `LV1` → `LV2` → `LV3` → **`AUT`** → `LV1`.
- **`AUT` indicator:** When Auto Level is active, softkey **`[C]`** shows **`AUT`** inverted (dark text on a solid highlight box, non-blinking) so you can tell at a glance that automatic scaling is engaged.
- **Menu & CAT control:** Toggle **Menu `19-03 SCOPE AUTO LVL`** (`OFF` / `ON`, default `ON`) or send CAT **`EX19030;`** / **`EX19031;`** in sync with the `[C]` softkey.
- **Default & persistence:** Defaults to **ON (`AUT`)** on a fresh flash and persists across power cycles in a dedicated 2-byte FRAM record (`0x5B62..0x5B63`).
- **Instant A/B comparison:** Rescaling runs non-destructively on the outgoing `0x21` / `0x70` scope frame without modifying `scope_bins_buf` (`0xFF8A59`). Tapping `[C]` switches instantly between **`AUT`** and stock **`LV1`/`LV2`/`LV3`** on a frozen trace without waiting for a new sweep, and mid-sweep updates are never double-scaled.
- **Clean stock rollback:** Stock `scope_and_panel_flags` (`0xFF8D04` / FRAM `0x0184`) bits `1..0` remain strictly within `0..2` (`LV3` fallback while in `AUT`), so flashing back to stock firmware leaves the scope on a valid stock level.

## Scaling Algorithm (v0.1)

Stateless, pure unsigned integer math per outgoing 151-bin frame:

1. Build an exact 256-byte stack-local histogram over the 151 outgoing bins (`0xFF280B..0xFF28A1` for `0x21`).
2. If all 151 bins are `0` (pre-sweep blank buffer), keep every bin at `0` (`0 px`).
3. Estimate **noise floor** at `p25` (rank `38` of `151`) and **ceiling** at `p98` (rank `148` of `151`, ignoring the top 3 bins so a single S9+40 adjacent station pins at `25 px` without crushing weaker signals).
4. Clamp dynamic range to `span = max(ceiling - floor, 64)` (`MIN_SPAN = 64` counts) so quiet high bands (10 m / 6 m) keep receiver noise low instead of amplifying grass to full height.
5. Map each bin to desired bar height `0..25 px`:
   - `bin == 0` → `0 px` (preserves out-of-band `< 30 kHz` / `> 56 MHz` and unswept blank bins)
   - `0 < bin <= floor` → `1 px` (`BASE_PX = 1`, subtle live noise-floor baseline)
   - `bin > floor` → `min(25, 1 + round((bin - floor) * 24 / span))`
6. Translate desired pixel height `0..25` through a 26-byte inverse-PANEL lookup table centered in each stock `draw_scope_screen` (`0x004224`) bucket (with `scope_level_offset = 0`), producing exact single-pixel heights and avoiding stock PANEL's 13-pixel plateau.

## Allocations

- **MAIN flash cave:** `0x4FC00` (see `patch.toml` for exact byte size)
- **Bus pointer slot:** `0x51008` (`menu-bus` Slot 2 / `19-03`)
- **MAIN scratch RAM:** `0xFF8FF0..0xFF8FF3` (`4 B`: 2-byte cold-boot cache magic + enabled flag + pad)
- **External FRAM:** `0x5B62..0x5B63` (`2 B`: magic `0xA9` + enabled flag `0|1`)
- **MAIN hooks:**
  - `0x02235C` (`panel_tx_send_scope` `0x022354` → `panel_build_scope_frame` `0x025D96`)
  - `0x025EDE` (`panel_build_startup_message` `0x025E90` → `panel_build_scope_payload` `0x025DAA`)
  - `0x005222` (scope-active `[C]` press → `fram_save_setting_184` `0x0027D0`)
