# Bench verification card — `idle-multi`

Use this checklist when testing `patches/idle-multi` (stacked with `patches/key-bus`, and optionally `patches/menu-favorites`) on a physical FT-891 running stock MAIN `01-10`.

## Suspected problem · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `5e7769b3221f543052f593abd91840af188fb36dd477c065def1c2004c151632` only.

**Inconclusive ([#70](https://github.com/rwjblue/ft-891-patches/issues/70)), not a pass.** F + turn beeped and dismissed the Shift preview. Plain MULTI showed no effect after an attempted WDH binding.

- [ ] Record binding confirmation, mode, knob focus and WIDTH enable. Compare actual values before and after each turn independently of the display; check the power setting before any TX.

## Pre-flight

- [ ] Built stackable `.patch.json` files against your verified local `AH065_M_V0110.bin`:
  - `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_key_bus.patch.json`
  - `mise -E h8 run build-patch patches/idle-multi/patch.toml --image "$MAIN" --stackable --out /tmp/ft891_idle_multi.patch.json`
- [ ] Confirmed `891flash` (`ft891patch`) accepts stacking `key-bus` + `idle-multi` (+ `menu-favorites` if desired) with clean `base_sha256`, matching hook `expect` bytes at `0x00b98c` and `0x022f6c`, and `0xFF` erased cave and pointer slots.
- [ ] Flashed via `891flash` and confirmed clean power-on boot.

## First-boot defaults (Dial 1 = `WDH`, Dial 2 = `16-01 HF SSB PWR`)

- [ ] **Dial 1 when idle:** Focus a non-adjustable soft key (e.g., `SPL`, `NAR`, or `VOX`) so Quick Dial is off, then turn **MULTI**.
  - Expected: With WIDTH enabled, adjusts **`WDH`** (IF Width) on the stock DSP bar. With WIDTH off or in FM, confirm the next Quick Dial or VFO-B turn still works; `[A]`/`[B]`/`[C]` soft keys remain unchanged.
- [ ] **Dial 2 (`[F]` + turn `MULTI`):** Hold **`[F]`** and turn **MULTI** (both with Quick Dial ON and OFF), then release **`[F]`**.
  - Expected: Adjusts **`16-01 HF SSB PWR`** live, shows `"HF SSB PWR   <NN>W"` in the operating-screen toast bar, persists across power cycle, and releasing `[F]` does **not** open `F-LIST` or Menu.
- [ ] **Immediate transition back to stock:** Right after `[F]` + turn `MULTI` with Quick Dial ON, release `[F]` and turn plain **MULTI**.
  - Expected: Immediately steps VFO/Quick Dial without getting stuck on the Menu toast.

## On-radio rebinding & persistence

- [ ] **Short-tap safety in Menu browse:** Open Menu (`[F]` hold), scroll to `16-01`, briefly tap **MULTI**.
  - Expected: Enters Menu Edit mode normally (does NOT rebind Dial 1).
- [ ] **Long-hold Menu bind (Dial 1):** In Menu browse, scroll to `16-03 HF PWR` (or `11-07 SSB BFO`) and **long-hold MULTI (~1 s)** until confirm beep.
  - Expected: Idle plain `MULTI` now adjusts that Menu item with a live toast.
- [ ] **`[F]` + push `MULTI` bind (Dial 2):** In `F-LIST`, highlight `SPD` (CW WPM) or `MON`, press **`[F]` + push `MULTI`**.
  - Expected: Confirm beep, `F-LIST` closes, `[F]` + turn `MULTI` now adjusts `SPD`/`MON`.
- [ ] **Power-cycle persistence:** Power off 5 s, power on, verify both custom dials persist from FRAM `0x5804`–`0x5806`.

## Non-regression checks

- [ ] **Quick Dial / VFO-B / Clarifier / adjustable soft keys (`WDH`, `MON`, `SFT`, `NB`, `DNR`):** Plain `MULTI` behaves 100% identically to stock.
- [ ] **Menu `17-01 RESET`:** Pressing/holding `MULTI` on `17-01` behaves identically to stock (cannot be bound to a dial).
- [ ] **Stacking with `menu-favorites`:** Recall an adjustable `F-LIST` favorite via `[F]` + `[C]`, then turn plain `MULTI` — adjusts that recalled favorite cleanly.
