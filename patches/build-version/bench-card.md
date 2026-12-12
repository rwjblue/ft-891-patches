# Bench Verification Card — `build-version`

> **Status:** Simulator-tested (`test_host.c`, `test_sim.s`, `test_acceptance.py`); awaiting physical FT-891 bench verification.

## Pre-Flight

- [ ] Capture and save a verified 32 KiB FRAM backup before flashing.
- [ ] Record the prepared `MAIN` SHA-256 and expected build code (`DDD-MMMMMM` / `DDD-MMMMMM+SSSS` / `VS...;`) from `ft891.n1rwj.com/flash.html` or the build manifest.
- [ ] Keep radio connected to a dummy load (this patch never triggers TX, but follow standard bench discipline).

## 1. Menu `18-01 MAIN` Check

1. Boot the FT-891 normally.
2. Long-press **`[F]`** to open the Menu list and scroll to **`18-01 MAIN`**.
3. **Pass criteria:**
   - [ ] `18-01 MAIN` displays the exact 10-character `DDD-MMMMMM` build code from the manifest (no garbled characters or spillover).
   - [ ] `18-02 DSP` and `18-03 PANEL` continue displaying stock `V02-05` / `V01-01` versions.
   - [ ] Scrolling through neighboring menus (`17-xx`, `01-01`, etc.) shows normal values with no display glitches.

## 2. Power-On `0x71` Version Info Screen Check

1. Power OFF the radio.
2. Enter the stock power-on Version Info screen (if triggered on your unit) or check when `0x71` is displayed.
3. **Pass criteria:**
   - [ ] Line 1 displays `MAIN:DDD-MMMMMM+SSSS` (20 chars, exact match to manifest).
   - [ ] Line 2 (`DSP`) and Line 3 (`PANEL`) remain stock and properly aligned.

## 3. CAT `VS;` Query & Read-Only Safety Check

1. Connect the Enhanced USB CAT port at your configured Menu `05-06` baud rate (e.g., 38400 8-N-1).
2. Send `VS;`.
   - [ ] Radio replies with the exact expected `VS<DDD-MMMMMM>,<SSSS>,<mods>;` string.
3. Send `VS1;` and `VS0;`.
   - [ ] Radio replies `?;` to both (strictly read-only).
4. Send `ID;` and `FA;`.
   - [ ] Radio replies `ID0650;` and the current VFO-A frequency normally.
5. In `ft891.n1rwj.com/flash.html`, expand **What's on My Radio? (Version Decoder)** and click **Read from Radio via CAT**.
   - [ ] Decoder reads `VS;`, lists the exact installed mods and build date, and matches the manifest.

## 4. Stacking Check (Optional)

- [ ] If stacked with `scope` (`ZS;`), verify both `VS;` and `ZS` commands work cleanly on the same image.
- [ ] If stacked with `key-bus` / `idle-multi` / `dual-tx-meter`, verify normal operating screen and menus remain unaffected.
