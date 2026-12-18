# Bench verification card — `menu-favorites`

Use this checklist when testing `patches/menu-favorites` on a physical FT-891 running stock MAIN `01-10` (decoded `AH065_M_V0110.bin`, SHA-256 `ce63d753f453a4de60cde100afaa1da607779b22af7dbd037187277e506272a3`).

## 1.10 · Dynamic TX power (`TOOL:PWR`, `0xa5`) & `16-01` → `HSP` — future receive-only qualification, not performed

- [ ] Confirm default Shift preview on `[F]` hold shows `KEY`, `HSP`, `BFO` (for `16-01`).
- [ ] Over CAT `FK` v1, verify `FK01A,FAV,B,000;` returns `TOOL:PWR,Y,001;` and `001` returns `END;`. Write `TOOL:PWR` to `FAV,B` (or bind from `MODS -> PWR` via `[F]+[B]`), verify Shift preview shows `PWR`, and confirm `[F]+[B]` opens `HF SSB PWR` on 20m USB, `HF PWR` on 20m CW, `50M PWR` on 6m CW, and `50M AM PWR` on 6m AM.
- [ ] Verify binding `TOOL:PWR` persists across power cycle and leaves fixed `16-01`–`16-06` slots working normally.

## 1.9 · Hybrid per-mode P1 + universal P2 — future receive-only qualification, not performed

- [ ] With Soft-key pages 2.0, check `FK01C` reports `FAV,007`, `MODEKEYS,FFF`,
  `PAGES,038` (plus `MULTI,002` with Shift MULTI 0.4), `END`. Confirm
  `FK01R,PAGES,P1A;` returns `FK01E,SLOT;` and `FK01R,KEYS,A;` returns
  `FK01E,RESOURCE;`.
- [ ] Follow the [Soft-key pages 2.0 checklist](../softkey-pages/bench-card.md)
  for cross-mode and cross-page `FUNC:`, `MENU:`, and `PAGE:MODS` writes without
  switching operating mode or page. Verify community `modekeys 1.0` builds still
  report `MODEKEYS,FFF` only (`FUNC:` only).

## 1.8 · Shift MULTI — future receive-only qualification, not performed

- [ ] Follow the [Shift MULTI checklist](../shift-multi/bench-card.md) with 0.4.
  Expect `MULTI,002` before `END` on each layout. NORMAL should return `SLOT`.
  Without a compatible owner, expect no row and `RESOURCE` for SHIFT.

## 1.7 · Dynamic choices — future receive-only qualification, not performed

- [ ] Follow the [Soft-key pages 1.3 checklist](../softkey-pages/bench-card.md).
  Verify the old empty picker on Shift favorites, Shift MULTI and other key layouts.
  Don't press assigned tool keys. No transmit or tool execution tests here.

## 1.5 · Per-mode A/B/C — future receive-only qualification, not performed

- [ ] Use the CAT precautions below with community modekeys 1.0, **not**
  Soft-key pages. Record all twelve keys, Shift favorites and current mode.
  Check `FAV,007`, `MODEKEYS,FFF`, `END`; `KEYS` and `PAGES` must be absent.
- [ ] On SSB follow the [CW B exchange](README.md#changing-a-per-mode-key-over-cat).
  Verify unchanged mode and labels, then WDH in CW and CW-R. Do not press
  assigned functions. Check DATA shares its keys with RTTY and FM with AM.
- [ ] Rebind a live key to a receive-only function in F-LIST. Read it after
  exit, change another letter in the same class over CAT, and verify both
  labels after restart and a round trip through a different class. Check the
  other ten keys, Shift favorites and F-LIST page. Restore and reread all
  assignments after a cold restart. Record timing and any errors.

## 1.4 · Either page — future receive-only qualification, not performed

- [ ] With Soft-key pages 1.2, check `FAV,007`, `PAGES,03F`, `END` and the
  [six-key checklist](../softkey-pages/bench-card.md#12--fk-v1--future-receive-only-qualification-not-performed).
  F+B must be independent of both P1B and P2B. Never press a tool shortcut.

## 1.3 · Plain A/B/C — future receive-only qualification, not performed

- [ ] Use the CAT precautions below. Record A/B/C and F+A/B/C separately.
  On one global set, check `FAV,007`, `KEYS,007`, then `END`. On a separate
  build with legacy pages, expect `END` immediately after `FAV`
  and `RESOURCE` on `FK01R,KEYS,B;`. Do not write to a missing bank.
- [ ] On the global layout only, follow the [plain B exchange](README.md#changing-a-plain-key-over-cat).
  Verify TNR without pressing it, no tuning or TX, unchanged A/C and Shift
  labels, and the same read and label after a cold restart. Check C separately
  with a receive-only function; verify the last F-LIST page is unchanged.
- [ ] Replace B by holding it on WIDTH in F-LIST. Verify `FUNC:10` after
  exit. Restore the original assignments and verify again after restart.

## 1.2 · FK v1 — future receive-only qualification, not performed

- [ ] Record build, CAT rate and original assignments and power settings. Use
  exclusive CAT with TX Watch off, no PTT and `AI;` → `AI0;`. Stop on any
  error, timeout, wrong version or unsolicited data; don't retry a write.
- [ ] Follow the [F+B exchange](README.md#changing-a-favorite-over-cat).
  Verify HFP on Shift preview, unchanged F+A/F+C, plain keys, Menu cursor
  and power. Check the read and preview again after a cold restart.
- [ ] Rebind B from the panel. Verify CAT reads it immediately after exit.
  Restore the original binding, verify after restart and record serial timing
  at each supported rate. Recheck stock ID/EX and any installed VS/ZS.
  Record results in [#147](https://github.com/rwjblue/ft-891-patches/issues/147).

## 1.1 · simulator only

Re-run the receive-only edit, timeout and focus checks with Display Bus 0.1
and Key Bus. Verify the Favorites overlay with stock PANEL and in the
Recommended stack. The older radio observations do not qualify 1.1.

## Partial radio check · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.2, patch SHA-256 `8b090ed69976956dc634068aa0728ff8d0b15e383176c5849ce05b22822d6dff` only.

- [x] Assign one numbered favorite and recall it with F + a soft key. The row opened highlighted in browse mode; editing still required a MULTI push.

This does not establish specific rows, hold times, all slots, F-LIST behavior or persistence.

## Paired radio check · 2026-12-12

[Paired `0CC-000QC7`](../../docs/bench-2026-12-12.md#paired-main-and-panel) · exact files unknown. HF power adjustment and an SSB BFO change were reported before 0.5. The report does not establish that both HF rows were edited or that both encoders worked. KEYER TYPE and the added 0.5 rows remain open.

## 0.5 · receive-only retest ([#92](https://github.com/rwjblue/ft-891-patches/issues/92))

- [ ] Stay on RX, no PTT or carrier. Record build identity, all six original power settings, page and assignments. These are stored settings, not output measurements.
- [ ] From HF SSB, recall 16-05 on a Shift slot. Release F. Check **50M AM PWR** and the original watts. Dismiss without turning and check Menu agrees. Reopen, turn one click within range, then confirm only 16-05 changed, including after restart.
- [ ] Repeat with 16-02, 16-04 and 16-06, using plain keys on both pages. Check the name against the [table](README.md#editing-on-the-rx-screen), the W suffix, timeout and normal MULTI focus. Spot-check 16-01 and 16-03, KEY and BFO. Restore settings and assignments. Record results in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).

## 0.4 · receive-only retest ([#91](https://github.com/rwjblue/ft-891-patches/issues/91))

- [ ] Stay on RX. Record identity, original settings and key bindings. Don't key the radio. With default Shift slots, try F+A and F+C, release F and check the current choice. Dismiss without a turn; verify unchanged values.
- [ ] Reopen, turn one click each way within range, check Menu agrees and test the three-second timeout. BFO is global: check another band and restore the original choice. Confirm F+B still shows watts.
- [ ] Repeat from plain keys on both pages, restart, check normal MULTI focus and the previous Menu cursor. Restore all settings and bindings. Record physical results in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).

## 0.3 · receive-only retest ([#72](https://github.com/rwjblue/ft-891-patches/issues/72))

- [ ] Record the exact patch digest, build identity, slots, mode and original 16-01/16-03 settings. Stay in RX. Skip unrelated controls; no PTT or carrier tests.
- [ ] Recall each power favorite on both pages. Release F. Check the name and original watts before turning; confirm no change on recall alone.
- [ ] Turn one click down (up if at minimum), then one more within limits. Check one update per click. Dismiss with MULTI, repeat with F, then try a three-second timeout. Confirm the previous focus gets the next click, not the power box.
- [ ] Check both numbered settings and restart. Only the selected item should have changed. Restore and recheck both original values, any affected focus settings and assignments. Verify KEY still opens highlighted, not editing.

## Pre-flight

- [ ] Built stackable `.patch.json` files for **`key-bus`**, **`display-bus`**, and **`menu-favorites`** against your verified local `AH065_M_V0110.bin`:
  - `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_key_bus.patch.json`
  - `mise -E h8 run build-patch patches/display-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_display_bus.patch.json`
  - `mise -E h8 run build-patch patches/menu-favorites/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_menu_favorites.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts the three patches together with clean `base_sha256`, matching stock hook bytes and erased pointer slots and caves.
- [ ] Noted current `[A]`/`[B]`/`[C]` soft keys and menu values (`04-01`, `11-07`, `16-01`) before flashing.
- [ ] Flashed patched MAIN image via `891flash` and confirmed clean power-on boot.

## First-boot defaults & menu recall

- [ ] **`[F]` + `[A]`:** Hold `[F]`, tap `[A]` within ~0.5 s, release both.
  - Expected: Confirmation beep; shows **`KEYER TYPE`** and its current choice on RX. Exit with `[F]`.
- [ ] **`[F]` + `[B]`:** Hold `[F]`, tap `[B]`.
  - Expected: **`HF SSB PWR`** and watts on RX. Exit with `[F]`.
- [ ] **`[F]` + `[C]`:** Hold `[F]`, tap `[C]`.
  - Expected: Shows **`SSB BFO`** and its global choice on RX. Exit with `[F]`.

## On-radio Menu rebinding & persistence

- [ ] **Accidental short tap safety:** Open Menu (`[F]` hold), scroll to `01-01`, briefly tap `[A]` (<0.5 s). Exit and press `[F]` + `[A]`.
  - Expected: Slot A is **unchanged** (`04-01`); soft-key A did **not** trigger.
- [ ] **Long-hold Menu rebind:** Open Menu, scroll to **`05-18 CLAR SELECT`** (or `16-03 HF PWR`), and **hold `[A]`** for ~1 s until confirmation beep. Exit and press `[F]` + `[A]`.
  - Expected: `[F]` + `[A]` now highlights `05-18` (or shows `HF PWR` and watts for `16-03`).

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
