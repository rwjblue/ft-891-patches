# Bench verification card — `menu-favorites`

Use this checklist when testing `patches/menu-favorites` on a physical FT-891 running stock MAIN `01-10` (decoded `AH065_M_V0110.bin`, SHA-256 `ce63d753f453a4de60cde100afaa1da607779b22af7dbd037187277e506272a3`).

## Partial radio check · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.2, patch SHA-256 `8b090ed69976956dc634068aa0728ff8d0b15e383176c5849ce05b22822d6dff` only.

- [x] Assign one numbered favorite and recall it with F + a soft key. The row opened highlighted in browse mode; editing still required a MULTI push.

This does not establish specific rows, hold times, all slots, F-LIST behavior or persistence.

## Pre-flight

- [ ] Built stackable `.patch.json` files for **`key-bus`** and **`menu-favorites`** against your verified local `AH065_M_V0110.bin`:
  - `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_key_bus.patch.json`
  - `mise -E h8 run build-patch patches/menu-favorites/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_menu_favorites.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts stacking `ft891_key_bus.patch.json` + `ft891_menu_favorites.patch.json` with clean `base_sha256`, matching `key-bus` hook `expect` bytes, and `0xFF` erased pointer slots (`0x40008`–`0x40217`) and cave (`0x40600`).
- [ ] Noted current `[A]`/`[B]`/`[C]` soft keys and menu values (`04-01`, `11-07`, `16-01`) before flashing.
- [ ] Flashed patched MAIN image via `891flash` and confirmed clean power-on boot.

## First-boot defaults & menu recall

- [ ] **`[F]` + `[A]`:** Hold `[F]`, tap `[A]` within ~0.5 s, release both.
  - Expected: Confirmation beep; opens **`04-01 KEYER TYPE`** (row 0, browse mode). Exit with `[F]`.
- [ ] **`[F]` + `[B]`:** Hold `[F]`, tap `[B]`.
  - Expected: Opens **`16-01 HF SSB PWR`**. Exit with `[F]`.
- [ ] **`[F]` + `[C]`:** Hold `[F]`, tap `[C]`.
  - Expected: Opens **`11-07 SSB BFO`**. Exit with `[F]`.

## On-radio Menu rebinding & persistence

- [ ] **Accidental short tap safety:** Open Menu (`[F]` hold), scroll to `01-01`, briefly tap `[A]` (<0.5 s). Exit and press `[F]` + `[A]`.
  - Expected: Slot A is **unchanged** (`04-01`); soft-key A did **not** trigger.
- [ ] **Long-hold Menu rebind:** Open Menu, scroll to **`05-18 CLAR SELECT`** (or `16-03 HF PWR`), and **hold `[A]`** for ~1 s until confirmation beep. Exit and press `[F]` + `[A]`.
  - Expected: `[F]` + `[A]` now jumps straight to `05-18` (or `16-03`).

## On-radio F-LIST binding & recall

- [ ] Use the second key within 1 s of `[F]`. Verify `MOX`, `TXW` and ATAS arrows give an error beep without changing slots. Check `SFT` and `WDH` give MULTI focus to the DSP bar.

- [ ] **Bind toggle F-LIST item (e.g., `SPL` or `NAR`):** Tap `[F]` to open `F-LIST`, scroll to **`SPL`** (or **`NAR`**), press **`[F]` + `[B]`**.
  - Expected: Confirmation beep; F-LIST closes; normal `[A]`/`[B]`/`[C]` soft keys are unchanged.
- [ ] **Recall toggle F-LIST item:** From normal operating screen, press **`[F]` + `[B]`**.
  - Expected: Toggles `SPL` (or `NAR`) directly without modifying `[A]`/`[B]`/`[C]` soft keys.
- [ ] **Bind MULTI-adjustable F-LIST item (e.g., `MON` or `WDH`):** Open `F-LIST`, scroll to **`MON`** (or **`WDH`**), press **`[F]` + `[C]`**.
  - Expected: Confirmation beep; F-LIST closes.
- [ ] **Recall adjustable F-LIST item:** From normal operating screen, press **`[F]` + `[C]`**, then rotate **MULTI**.
  - Expected: Toast overlay appears for `MON` (or `WDH`), rotating **MULTI** adjusts it live, and `[A]`/`[B]`/`[C]` soft-key bindings remain unchanged.
- [ ] **Power-cycle persistence:** Power radio off for 5 s, power back on, and verify all 3 custom slots (`[F]` + `[A]`/`[B]`/`[C]`) still recall their saved Menu and F-LIST items from FRAM `0x5800`–`0x5803`.

## Non-regression & stacking checks

- [ ] **Stock `[CLAR]` (RIT/XIT):** Tap `[CLAR]` on operating screen still toggles RIT/XIT; `[CLAR]` in menu edit mode still resets item to default; `[F]` + `[CLAR]` is untouched.
- [ ] **Stock F-LIST soft-key binding:** Open `F-LIST`, long-hold `[A]`/`[B]`/`[C]` (~1 s) still assigns normal soft keys as usual.
- [ ] **Popup & list guards:** With Band popup, Mode popup, or Memory list open, `[F]` + `[A]`/`[B]`/`[C]` does **not** trigger favorites.
- [ ] **Stacking check (optional):** Stack with `ft891_bandupdown.patch.json` and `ft891_modekeys.patch.json` in `891flash`, confirm zero region/RAM/FRAM overlap, and verify all three coexist cleanly.

## Recording results

Record date, radio firmware versions, stacked patches (if any), and pass/fail observations before promoting evidence from `cpu` to `bench`.
