# Bench verification card — `key-bus`

## Pre-flight

- [ ] Built `.patch.json` against your verified local stock MAIN `01-10` image via `mise -E h8 run build-patch patches/key-bus/patch.toml --image "$IMG" --out /tmp/ft891_key_bus.patch.json`.
- [ ] Confirmed `891flash` (`ft891patch`) reports clean `base_sha256`, matching hook `expect` bytes at `0x00cf28`/`0x00cf72`/`0x00cf8c`/`0x00cfa2`/`0x022f62`, and `0xFF` erased cave at `0x41900`. `0x40280` is the preview table.
- [ ] Account for upstream `bandupdown` bypassing the bus for `[BAND]` and `[FAST]` when stacked.
- [ ] Flashed via `891flash` (standalone or stacked with `menu-favorites`) and confirmed clean power-on boot.

## Standalone non-regression checks (all slots erased `0xFF`)

- [ ] Short-pressing `[F]`, `[A]`, `[B]`, `[C]`, `[CLAR]`, `MULTI`, `[QMB]`, `[M>A]`, `[BAND]`, `[MODE]`, `[FAST]` works identically to stock.
- [ ] Long-pressing `[F]` enters Menu mode, long-pressing `[A]`/`[B]`/`[C]` in F-LIST binds soft keys, and long-pressing `MULTI` resets the active parameter to default.
- [ ] Stock chords and mic keypad buttons behave identically to stock.
