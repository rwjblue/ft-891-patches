# Bench verification card — `softkey-pages`

Use this checklist when testing `patches/softkey-pages` (stacked with `patches/key-bus`, and optionally `menu-favorites` and `idle-multi`; do **not** stack with upstream `ft891_modekeys`) on a physical FT-891 running stock MAIN `01-10`.

## Partial radio check · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `7e9b167fc18bc4ff858590c82f69c3685487a8de03173767ca1a723af88d3f10` only.

- [x] Switch pages with F + CLAR and observe the A/B/C labels change. The double beep was initially confusing ([#69](https://github.com/rwjblue/ft-891-patches/issues/69)).

Exact defaults, release behavior, rebinding and persistence remain open.

## Pre-flight

- [ ] Built stackable `.patch.json` files against your verified local `AH065_M_V0110.bin`:
  - `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_key_bus.patch.json`
  - `mise -E h8 run build-patch patches/softkey-pages/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_softkey_pages.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts stacking `key-bus` + `softkey-pages` (+ `menu-favorites` / `idle-multi`) and manually excluded `ft891_modekeys.patch.json`. `891flash` does not enforce the `conflicts` metadata; the two patches can overwrite each other’s assignments.
- [ ] Noted current `[A]`/`[B]`/`[C]` soft keys before flashing; flashed via `891flash` and confirmed clean power-on boot.

## Functional checks

- [ ] **First flip (`[F]` + `[CLAR]`):** From normal operating screen, hold `[F]` and tap `[CLAR]`.
  - Expected: Confirmation beep; `[A]`/`[B]`/`[C]` labels immediately switch to Page 1 defaults (`WDH`, `DNR`, `MON`); releasing `[F]` does **not** open `F-LIST`.
- [ ] **Flip back (`[F]` + `[CLAR]`):** Hold `[F]` and tap `[CLAR]` again.
  - Expected: `[A]`/`[B]`/`[C]` immediately return to your original Page 0 soft keys.
- [ ] **Stock `F-LIST` rebinding per page:** Flip to Page 1, open `F-LIST`, long-hold `[B]` to assign `SPD` (or `NB`). Flip back to Page 0, then back to Page 1.
  - Expected: Page 0 is unchanged; Page 1 remembers `SPD` on `[B]`.
- [ ] **Power-cycle persistence:** Leave the radio on Page 1, power off for 5 s, power back on.
  - Expected: Boots directly onto Page 1 with your customized keys; `[F]` + `[CLAR]` still flips cleanly back to Page 0.

## Non-regression checks

- [ ] **Plain `[CLAR]`:** Short-tapping `[CLAR]` on the operating screen still toggles RIT/XIT normally; `[CLAR]` in Menu Edit mode still resets the item to default.
- [ ] **Popup/menu guards:** While in Menu mode, `F-LIST`, Band popup, Mode popup, or Memory list, `[F]` + `[CLAR]` does **not** flip pages.
- [ ] **Full stack:** Stack `key-bus` + `menu-favorites` + `idle-multi` + `softkey-pages` together and confirm `[F]`+`[A]`/`[B]`/`[C]`, idle/`[F]`+`MULTI`, and `[F]`+`[CLAR]` all coexist cleanly.
