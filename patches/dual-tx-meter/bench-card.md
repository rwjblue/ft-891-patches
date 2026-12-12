# Bench verification card — `dual-tx-meter`

Use this checklist when testing `patches/dual-tx-meter` (MAIN `01-10` + PANEL `01-01`, standalone or stacked with `voltmeter` and `key-bus` patches) on a physical FT-891 connected to a **50 Ω dummy load**.

## No functional radio test · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `b2491b803a1636cd72db757fc6860ee97c1d9fe76c15c78e83680c6afdbe7164` only.

Only the MAIN portions of this patch and `voltmeter` were installed. No PANEL or transmit test.

## Pre-flight

- [ ] Built stackable `.patch.json` against your verified local `AH065_M_V0110.bin` and `AH065_P_V0101.bin`:
  - `mise -E h8 run build-patch patches/dual-tx-meter/patch.toml --image "$MAIN" --image "$PANEL" --stackable --out /tmp/ft891_dual_tx_meter.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts stacking `ft891_dual_tx_meter.patch.json` alongside `ft891_voltmeter.patch.json` (and any `key-bus` patches) with zero region overlaps.
- [ ] Flashed both patched MAIN (`AH065_M_V0110`) and PANEL (`AH065_P_V0101`) images via `891flash` and confirmed clean power-on boot.
- [ ] Connected radio to a 50 Ω dummy load at low power (e.g., 10 W CW / RTTY or SSB) before keying PTT.

## Functional checks

- [ ] **RX baseline:** On the normal operating screen (RX), confirm Page 4 shows the normal stock sub-VFO frequency, Clarifier (`CLAR RX/TX`), or memory alpha tag with zero artifacts.
- [ ] **`PO` + `SWR` pair:** Select `F-LIST` → `MTR` → **`PO`**, key TX into dummy load.
  - Expected: Primary meter (Pages 2–3) shows `PO`; Page 4 immediately shows the inverted **`SWR`** badge (`x=21..39`) and framed 98-column bar (`x=41..138`) with the 1-column left SWR baseline indicator and quarter-scale ticks; releasing PTT immediately restores the sub-VFO line.
- [ ] **`SWR` + `PO` pair:** Select `MTR` → **`SWR`**, key TX at 10 W then 50 W.
  - Expected: Primary meter shows `SWR`; Page 4 shows **`PO`** bar scaling cleanly with transmit power.
- [ ] **`ALC` + `PO` pair:** Select `MTR` → **`ALC`**, key SSB/DATA TX and adjust mic/audio drive.
  - Expected: Primary meter shows `ALC`; Page 4 shows **`PO`**.
- [ ] **`COMP` + `ALC` pair:** Select `MTR` → **`COMP`**, enable speech processor on SSB and transmit.
  - Expected: Primary meter shows `COMP`; Page 4 shows **`ALC`**.
- [ ] **`ID` + `PO` pair:** Select `MTR` → **`ID`**, key TX.
  - Expected: Primary meter shows `ID`; Page 4 shows **`PO`**.

## Non-regression & coexistence checks

- [ ] **Stack with `voltmeter`:** Confirm `13.8V` in top-right (Page 0) remains crisp on both RX and TX with zero overlap against Page 4's secondary meter.
- [ ] **Side badges & soft keys:** Confirm left/right Page 4 badges (`x=0..19`, `x=140..159`, e.g. `SQL`, `NAR`, `SPL`, `VOX`) and Page 5 soft-key boxes (`[A]`/`[B]`/`[C]`) have no clipped or smeared pixels on TX.
- [ ] **Overlays during TX:** Trigger a `WAIT` or toast overlay (or high-SWR test at minimal power) and confirm overlays draw cleanly on top of Page 4.
- [ ] **Non-operating screens:** Open Menu, `F-LIST`, Band popup, and Mode popup; confirm none of them are affected.
- [ ] **Single-board safety check (optional):** If flashing PANEL first before MAIN, confirm RX and TX remain 100% stock until MAIN is flashed too.
