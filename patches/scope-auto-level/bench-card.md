# Band Scope Auto Level (`scope-auto-level`) — Bench Card

Receive-only band scope display mod (`MAIN 01-10` only; `0 B` PANEL flash; no TX path changes).

## 1. Pre-flight (offline & simulator)

- `mise run check`
- `mise -E h8 run verify-all scope-auto-level`
- `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance scope-auto-level`

## 2. On-radio checks (FT-891 MAIN 01-10, receive-only)

1. **Fresh-flash default & `[C]` softkey indicator:**
   - Flash a build containing `scope-auto-level` and open the Band Scope (`[B] SCP` or F-LIST `SCOPE`).
   - Confirm softkey **`[C]`** defaults to **`AUT`** rendered inverted (dark text on a solid highlight box, non-blinking).
   - Before a sweep completes (or right after changing band/span while bins are blank), confirm unswept bins stay blank (`0 px`) rather than filling with `1 px` bars.
2. **4-way `[C]` cycle & instant frozen-trace A/B comparison:**
   - Run a single sweep (`[B] SWP`) on an active band (e.g. 40 m or 20 m) and let it freeze.
   - Tap **`[C]`** repeatedly and confirm the exact cycle:
     `AUT` (inverted) → `LV1` → `LV2` → `LV3` → `AUT` (inverted).
   - Confirm toggling between `AUT` and `LV1`/`LV2`/`LV3` redraws immediately on the frozen trace without re-sweeping, and that cycling back to `LV1`/`LV2`/`LV3` matches stock heights (confirming `scope_bins_buf` is unmodified).
3. **Noisy low band (40 m / 80 m):**
   - Sweep across an active 40 m or 80 m segment (SSB/CW/FT8) at multiple spans (`10 kHz`, `20 kHz`, `50 kHz`, `100 kHz`).
   - Compare `AUT` vs `LV1`/`LV2`/`LV3`: confirm the ambient noise floor settles near the subtle `1 px` baseline (`BASE_PX = 1`) and weak stations clearly stand out above the grass.
   - Check whether continuous sweep (`SWP` active) feels visually steady or flickers frame-to-frame (note whether future EMA smoothing is wanted).
4. **Strong adjacent station (`p98` clipping):**
   - Tune near a very strong S9+20/+40 signal or broadcast carrier alongside weaker signals in the same span.
   - Confirm the strong signal pins cleanly at full bar height without crushing the weaker signals down into the noise floor.
5. **Quiet high band (10 m / 6 m or dummy load / disconnected antenna):**
   - Switch to a quiet 10 m or 6 m segment (or 50 Ω dummy load) and run a sweep.
   - Confirm the `MIN_SPAN = 64` clamp keeps empty receiver noise low (~`1–3 px`) rather than blowing up random grass to full-height bars.
6. **Out-of-band edges:**
   - Tune near `30 kHz` or `56 MHz` with a wide span so part of the trace is out of band.
   - Confirm out-of-band bins remain blank (`0 px`) while in-band noise stays at `1 px`.
7. **Power-cycle persistence, Menu `19-03` / CAT `EX1903`, & stock rollback safety:**
   - Select `LV2`, power-cycle the radio, reopen Band Scope, and confirm `LV2` persisted and **Menu `19-03 SCOPE AUTO LVL`** / CAT `EX1903;` report `OFF` (`0`).
   - Enable `ON` (`1`) via **Menu `19-03`** or `EX19031;`, power-cycle the radio, reopen Band Scope, and confirm `AUT` persisted (including if booting directly into Band Scope).
   - Optional: flash stock `MAIN 01-10` while saved in `AUT` and confirm stock opens cleanly on `LV3` with no invalid level state.
