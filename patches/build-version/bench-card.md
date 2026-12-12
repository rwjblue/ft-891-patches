# Bench Verification Card — `build-version`

> **Status:** Simulator-tested (`test_host.c`, `test_sim.s`, `test_acceptance.py`); awaiting physical FT-891 bench verification.

## Pre-Flight

- [ ] Follow the [bench prerequisites](../../README.md#before-a-bench-trial), including two verified 32 KiB FRAM reads. Confirm the builder filled the slots; do not test placeholder strings.
- [ ] Record the prepared `MAIN` SHA-256 and expected build code (`DDD-MMMMMM` / `DDD-MMMMMM+SSSS` / `VS...;`) from `ft891.n1rwj.com/flash.html` or the build manifest.
- [ ] Keep radio connected to a dummy load (this patch never triggers TX, but follow standard bench discipline).

## 1. Menu `18-01 MAIN` Check

1. Boot the FT-891 normally.
2. Long-press **`[F]`** to open the Menu list and scroll to **`18-01 MAIN`**.
3. **Pass criteria:**
   - [ ] `18-01 MAIN` displays the exact 10-character `DDD-MMMMMM` build code from the manifest (no garbled characters or spillover).
   - [ ] `18-02 DSP` and `18-03 LCD` continue displaying stock `V02-05` / `V01-01` versions.
   - [ ] Scrolling through neighboring menus (`17-xx`, `01-01`, etc.) shows normal values with no display glitches.

## 2. Power-On `0x71` Version Info Screen Check

1. Power OFF the radio.
2. Enter the stock power-on Version Info screen (if triggered on your unit) or check when `0x71` is displayed.
3. **Pass criteria:**
   - [ ] Line 1 displays `MAIN:DDD-MMMMMM`, followed by `+SSSS` only if the builder supplied a commit suffix. Check the remaining padding and compare with the manifest.
   - [ ] Line 2 (`DSP`) and Line 3 (`PANEL`) remain stock and properly aligned.

## 3. CAT `VS;` Query & Read-Only Safety Check

1. Connect the Enhanced USB CAT port at your configured Menu `05-06` baud rate (e.g., 38400 8-N-2).
2. Send `VS;`.
   - [ ] Compare `VS<date>,<commit>,<code>,<mods>;` to the [builder format](README.md#surfaces). Allow a shortened mod list for long replies.
3. Send `VS1;` and `VS0;`.
   - [ ] Radio replies `?;` to both (strictly read-only).
4. Send `ID;` and `FA;`.
   - [ ] Radio replies `ID0650;` and the current VFO-A frequency normally.
5. Close the CAT terminal so the browser can open the port. In the [Version Decoder](https://ft891.n1rwj.com/flash.html#decode), match the baud rate and select **Fetch from Radio via CAT**.
   - [ ] Decoder reads `VS;`, matches the catalog selection and date to the manifest. Check any custom files separately.

## 4. Stacking Check (Optional)

- [ ] Keep `scope` out of this trial; see [the reported RAM conflict](https://github.com/fventuri/891flash/issues/7).
- [ ] If stacked with `key-bus` / `idle-multi` / `dual-tx-meter`, verify normal operating screen and menus remain unaffected.
