# Bench verification card — `key-bus`

## Partial radio check · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.3, patch SHA-256 `a2835f34e5a8e35e44fe95a21e16d8955b5ce9955da316858a47cead4e3602f6` only.

- [x] Hold F in the mixed build: Shift preview appeared and shortcuts worked.

No timing measurement. The standalone checks below are separate.

## Pre-flight

- [ ] Built `.patch.json` against your verified local stock MAIN `01-10` image via `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$IMG" --out /tmp/ft891_key_bus.patch.json`.
- [ ] Confirmed `891flash` (`ft891patch`) reports clean `base_sha256`, matching hook `expect` bytes at `0x00cf28`/`0x00cf72`/`0x00cf8c`/`0x00cfa2`/`0x022f62`, and `0xFF` erased cave at `0x41900`. `0x40280` is the preview table.
- [ ] With `bandupdown` 1.1, check tap BAND up, FAST + BAND down, and FAST alone. Hold BAND for two seconds: MODE SELECT should open while held. Release without stepping, then use the main dial for CW → SSB → CW on the same VFO. Check Shift + CLAR again. Record the build and results separately from 1.0.
- [ ] Flashed via `891flash` (standalone or stacked with `menu-favorites`) and confirmed clean power-on boot.

## Standalone non-regression checks (all slots erased `0xFF`)

- [ ] Short-pressing `[F]`, `[A]`, `[B]`, `[C]`, `[CLAR]`, `MULTI`, `[QMB]`, `[M>A]`, `[BAND]`, `[MODE]`, `[FAST]` works identically to stock.
- [ ] Long-pressing `[F]` enters Menu mode, long-pressing `[A]`/`[B]`/`[C]` in F-LIST binds soft keys, and long-pressing `MULTI` resets the active parameter to default.
- [ ] Stock chords and mic keypad buttons behave identically to stock.
