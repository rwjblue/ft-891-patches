# Bench Card: MAIN Menu Bus (`menu-bus`)

- **Target:** MAIN `01-10` only (stock PANEL `01-01` and DSP `02-05`)
- **Prerequisites:** Back up FRAM before flashing. Test first standalone (empty
  bus), then paired with at least one `menu-bus` consumer and `build-version`.

## 1. Empty bus stock equivalence
1. Flash `menu-bus` alone (no `menu-bus` consumers).
2. Hold `[F]` to enter Menu and scroll clockwise to the end.
   - **Pass:** Menu stops at `18-03 LCD VERSION`; no `19-xx` group appears.
3. Send `EX1107;` and `EX1901;` over USB CAT.
   - **Pass:** `EX1107;` returns the stock `11-07` value; `EX1901;` returns `?;`.

## 2. Custom `19-xx` browsing, editing, and `build-version` coexistence
1. Flash `menu-bus` with one or more `menu-bus` consumers (and `build-version`).
2. Hold `[F]` to open Menu, scroll past `18-03` into `19-xx`.
   - **Pass:** Header displays `19-XX` and `MODS`, titles and values render
     cleanly, and empty slots are skipped with no blank rows.
   - **Pass:** When `18-01 MAIN` and `19-xx` appear on the same 4-row screen,
     `18-01` still shows `build-version`'s `DDD-MMMMMM` code.
3. Click `MULTI` on a writable `19-xx` item, turn `MULTI` CW/CCW, press `CLAR`
   to reset to default, adjust again, and click `MULTI` to commit.
   - **Pass:** Value updates live, resets on `CLAR`, commits on `MULTI`, and
     persists across power cycle.
4. Exit Menu with `[F]` while sitting on a `19-xx` item. Confirm `BAND SELECT` /
   `MODE SELECT` still open normally on RX.

## 3. CAT `EX19XX` read/write
1. Over USB CAT, send `EX19XX;` for an installed slot and `EX19XX;` for an
   uninstalled slot (plus `EX1997;`).
   - **Pass:** Installed slot returns `EX19XX<val>;`; uninstalled/invalid slots
     return `?;`.
2. Send `EX19XX<new>;` for a valid value, then `EX19XX;` and power cycle.
   - **Pass:** Write succeeds silently, takes effect immediately (including live
     LCD update if Menu is open), and persists across power cycle. Out-of-range
     or read-only writes return `?;`.
