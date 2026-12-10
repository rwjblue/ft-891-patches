# Bench verification card — `ssb-bfo-shortcut`

Use this checklist when testing `patches/ssb-bfo-shortcut` on a physical FT-891 running stock MAIN `01-10` (decoded `AH065_M_V0110.bin`, SHA-256 `ce63d753f453a4de60cde100afaa1da607779b22af7dbd037187277e506272a3`).

## Pre-flight

- [ ] Built `.patch.json` against your verified local `AH065_M_V0110.bin` via `mise -E h8 run build-patch patches/ssb-bfo-shortcut/patch.toml --image "$MAIN" --out /tmp/ft891_ssb_bfo_shortcut.patch.json`.
- [ ] Confirmed `891flash` (`ft891patch`) reports clean `base_sha256`, `expect` match at `0x00cf8c`, and `0xFF` erased cave at `0x40000`.
- [ ] Backed up current menu settings (or noted current `11-07 SSB BFO` value and last-opened menu item).
- [ ] Flashed patched MAIN image via `891flash` and confirmed clean power-on boot.

## Core shortcut checks

- [ ] **Normal operating screen (`[F]` + `[CLAR]`):** Hold `[F]`, tap `[CLAR]` within ~0.5 s, release both.
  - Expected: Confirmation beep plays; screen switches to the 4-row menu with **`11-07 SSB BFO`** highlighted on row 0 (browse mode); clarifier (`CLAR`) did **not** toggle.
- [ ] **Edit & save:** Push **MULTI**, rotate to change `11-07 SSB BFO` (`USB` / `LSB` / `AUTO`), push **MULTI** to commit, tap **`[F]`** to exit.
  - Expected: Operating screen returns cleanly; power-cycling the radio preserves the new `11-07 SSB BFO` setting.
- [ ] **Peek & exit:** Press `[F]` + `[CLAR]`, then immediately tap `[F]` without pushing MULTI.
  - Expected: Returns cleanly to operating screen with `11-07 SSB BFO` unchanged.
- [ ] **Restoring prior menu item:** Scroll to a different menu (e.g. `05-01`), exit with `[F]`, then hold `[F]` alone for 1 s.
  - Expected: Stock `[F]` long-press still opens the last menu item (`05-01`), unaffected unless `[F]` + `[CLAR]` is used.

## Non-regression & guard checks

- [ ] **Stock `[F]` tap:** Short tap `[F]` still opens F-LIST and cycles pages.
- [ ] **Stock `[F]` hold:** Holding `[F]` alone (~1 s) still opens the menu at the last visited item.
- [ ] **Stock `[CLAR]` tap:** Short tap `[CLAR]` still toggles Clarifier normally.
- [ ] **F-LIST open guard:** Tap `[F]` to open F-LIST, then try `[F]` + `[CLAR]`.
  - Expected: Does **not** jump into menu `11-07 SSB BFO`.
- [ ] **Band / Mode popup guard:** Open Band (`[BAND]` tap) or Mode (`[BAND]` hold) popup, then try `[F]` + `[CLAR]`.
  - Expected: Does **not** jump into menu `11-07 SSB BFO`.
- [ ] **Already-in-menu guard:** Open menu normally on another item (e.g. `01-01`), then try `[F]` + `[CLAR]`.
  - Expected: Does **not** overwrite the current menu selection.
- [ ] **Stacking check (optional):** Stack with `ft891_bandupdown.patch.json` and `ft891_modekeys.patch.json` in `891flash`, confirm zero region overlap, and verify both `[BAND]` stepping and `[F]` + `[CLAR]` work cleanly together.

## Recording results

Record date, radio serial/firmware versions, stacked patches (if any), and pass/fail observations in [#2](https://github.com/rwjblue/ft-891-patches/issues/2) before promoting evidence from `cpu` to `bench`.
