# Bench verification card — `dual-tx-meter`

Use this checklist when testing `patches/dual-tx-meter` (MAIN `01-10` + PANEL `01-01`, with required `menu-bus` on MAIN, standalone or stacked with `voltmeter` and `key-bus` patches) on a physical FT-891 connected to a **50 Ω dummy load**.

## MAIN only · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `b2491b803a1636cd72db757fc6860ee97c1d9fe76c15c78e83680c6afdbe7164` only.

Only the MAIN portions of this patch and `voltmeter` were installed. No PANEL or transmit test.

## Paired radio check · 2026-12-12

[Paired `0CC-000QC7`](../../docs/bench-2026-12-12.md#paired-main-and-panel) · exact files unknown. The operator reported working dual TX meters (v1.0 auto-pairing) and a voltage display consistent with the supply. No paired readings, calibration, independent RF measurement or check of all meter combinations.

## Pre-flight

- [ ] Built stackable `.patch.json` files against your verified local `AH065_M_V0110.bin` and `AH065_P_V0101.bin`:
  - `mise -E h8 run build-patch patches/menu-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_menu_bus.patch.json`
  - `mise -E h8 run build-patch patches/dual-tx-meter/patch.toml --image "$MAIN" --image "$PANEL" --stackable --out /tmp/ft891_dual_tx_meter.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts stacking `ft891_menu_bus.patch.json` + `ft891_dual_tx_meter.patch.json` alongside `ft891_voltmeter.patch.json` (and any `key-bus` patches) with zero region overlaps.
- [ ] Flashed both patched MAIN (`AH065_M_V0110`) and PANEL (`AH065_P_V0101`) images via `891flash` (v1.2.0 updates PANEL for `cw-decode` Page-4 horizontal split coexistence) and confirmed clean power-on boot.
- [ ] Connected radio to a 50 Ω dummy load at low power (e.g., 10 W CW / RTTY or SSB) before keying PTT.

## Functional checks (`AUTO` default)

- [ ] **RX baseline:** On the normal operating screen (RX), confirm Page 4 shows the normal stock sub-VFO frequency, Clarifier (`CLAR RX/TX`), or memory alpha tag with zero artifacts.
- [ ] **Default Menu `19-14`:** Open Menu → scroll to **`19-14 MODS DUAL TX MTR`**; confirm it defaults to **`AUTO`** on a fresh flash (and CAT `EX1914;` returns `EX19140;`).
- [ ] **`PO` + `SWR` pair (`AUTO`):** Select `F-LIST` → `MTR` → **`PO`**, key TX into dummy load.
  - Expected: Primary meter (Pages 2–3) shows `PO`; Page 4 immediately shows the inverted **`SWR`** badge (`x=21..39`) and framed 98-column bar (`x=41..138`) with the 1-column left SWR baseline indicator and quarter-scale ticks; releasing PTT immediately restores the sub-VFO line.
- [ ] **`SWR` + `PO` pair (`AUTO`):** Select `MTR` → **`SWR`**, key TX at 10 W then 50 W.
  - Expected: Primary meter shows `SWR`; Page 4 shows **`PO`** bar scaling cleanly with transmit power.
- [ ] **`ALC` + `PO` pair (`AUTO`):** Select `MTR` → **`ALC`**, key SSB/DATA TX and adjust mic/audio drive.
  - Expected: Primary meter shows `ALC`; Page 4 shows **`PO`**.
- [ ] **`COMP` + `ALC` pair (`AUTO`):** Select `MTR` → **`COMP`**, enable speech processor on SSB and transmit.
  - Expected: Primary meter shows `COMP`; Page 4 shows **`ALC`**.
- [ ] **`ID` + `PO` pair (`AUTO`):** Select `MTR` → **`ID`**, key TX.
  - Expected: Primary meter shows `ID`; Page 4 shows **`PO`**.

## Functional checks (Menu `19-14` explicit secondary meters & persistence)

- [ ] **`SWR` + `ALC` (external wattmeter setup):** Set `F-LIST` → `MTR` → **`SWR`** and Menu `19-14 DUAL TX MTR` → **`ALC`** (or CAT `EX19142;`). Key SSB/DATA TX.
  - Expected: Primary meter shows `SWR`; Page 4 shows live **`ALC`** badge and bar.
- [ ] **Explicit `COMP` & `ID`:** Set Menu `19-14` → **`COMP`** (`EX19144;`, with SSB `PROC` ON) and **`ID`** (`EX19145;`) while keeping primary `PO`. Key TX.
  - Expected: Page 4 shows live **`COMP`** (deflecting with speech compression) and **`ID`** (deflecting with PA current) cleanly with stock badges.
- [ ] **Same-as-primary check:** Set both `MTR` and Menu `19-14` to **`SWR`** (`EX19143;`), key TX and release.
  - Expected: Both meters draw cleanly without artifacts and RX restores stock Page 4.
- [ ] **Persistence & `[CLAR]` reset:** Power-cycle the radio and confirm Menu `19-14` retains its saved setting. Open Menu `19-14`, click `MULTI` to edit, press `[CLAR]`, and confirm it resets to **`AUTO`**; click `MULTI` to save.
- [ ] **Hotkey binding (when stacked with `softkey-pages` / `menu-favorites` / `shift-multi`):** Bind Menu `19-14` to `[F]+MULTI`, hold `[F]` to confirm `MLT:DUAL TX MTR`, and turn `[F]+MULTI` on RX to step and save the secondary meter live.

## Non-regression & coexistence checks

- [ ] **Stack with `cw-decode` `1.1.0+`:** Enable Menu `19-10 CW DECODE = SEND` and break-in ON in CW mode. Key CW into a dummy load and confirm Page 4 splits cleanly into the compact secondary meter bar (`x=41..74`) on the left and the last 10 live CW characters (`small_6px`, `x=77..136`) on the right with Page 5 softkeys untouched; confirm returning to RX expands back to the full 15-character ticker, and confirm USB TX or `CW DECODE = OFF` uses the full 96-column bar.
- [ ] **Stack with `voltmeter`:** Confirm `13.8V` in top-right (Page 0) remains crisp on both RX and TX with zero overlap against Page 4's secondary meter.
- [ ] **Side badges & soft keys:** Confirm left/right Page 4 badges (`x=0..19`, `x=140..159`, e.g. `SQL`, `NAR`, `SPL`, `VOX`) and Page 5 soft-key boxes (`[A]`/`[B]`/`[C]`) have no clipped or smeared pixels on TX.
- [ ] **Overlays during TX:** Trigger a `WAIT` or toast overlay (or high-SWR test at minimal power) and confirm overlays draw cleanly on top of Page 4.
- [ ] **Non-operating screens:** Open Menu, `F-LIST`, Band popup, and Mode popup; confirm none of them are affected.
- [ ] **Single-board safety check (optional):** If flashing PANEL first before MAIN, confirm RX and TX remain 100% stock until MAIN is flashed too.
