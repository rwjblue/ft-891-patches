# Shift MULTI — receive-only bench card

0.5.0 · pending hardware verification. Record build code, MAIN digest,
mode, soft-key page and original settings. Stay in RX. Check all six stock
power rows (`16-01`–`16-06`) before and after. Don't turn if the preview is unexpected.

- [ ] On erased FRAM (or upgraded from a default 0.4 `'M'` + `16-01` record),
  check `[F]` hold shows `MLT:HF SSB PWR` on 20m USB, `MLT:HF PWR` on 20m CW,
  `MLT:50M PWR` on 6m CW, and `MLT:50M AM PWR` on 6m AM, and adjusts only the
  matching register.
- [ ] Upgrade with a known non-default shifted assignment (e.g., `SPD`). Hold F
  without turning; check the previous `MLT:` label is preserved. No plain
  assignment should run.
- [ ] Explicitly bind `16-01` in Menu (`[F]` + `MULTI`), switch to 6m CW, and
  confirm `MLT:HF SSB PWR` stays fixed to `16-01` across reboot. Then rebind
  back to dynamic TX power from `MODS → PWR` (`[F]` + `MULTI`).
- [ ] In CW activate SPEED, dismiss its value and highlight SPEED in F-LIST.
  Hold F and promptly push MULTI. Check the confirmation beep and grid exit.
- [ ] Dismiss the DNR box but leave DNR selected. Check `MLT:SPD`, turn once, pause, then turn again
  with F held. Check each WPM step. Release F: no list or Menu. A plain turn
  adjusts DNR, not speed. Repeat with Quick Dial and confirm normal handoff.
- [ ] Compare plain turns and MULTI pushes/holds with stock in F-LIST and
  Menu. On a non-adjustable focused slot, a plain turn must not change WIDTH.
- [ ] In numbered Menu browse, check a tap and an unchorded hold of F each
  exit once. On 02-01 hold F and push MULTI, then tap F to exit. Check the
  contrast preview, two-line adjustment and persistence across a restart.
- [ ] With Menu Favorites 1.10, follow the [CAT example](README.md#configure-over-cat).
  Verify `MULTI,002`, `FK01A,MULTI,SHIFT,000;` → `TOOL:PWR,Y,001;`, unavailable
  NORMAL, and unchanged monitor level.
- [ ] Restore original settings, soft keys and shifted binding. Record actual
  results separately from simulator evidence in [#70](https://github.com/rwjblue/ft-891-patches/issues/70)
  and [#183](https://github.com/rwjblue/ft-891-patches/issues/183).
