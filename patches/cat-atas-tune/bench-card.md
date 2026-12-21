# Bench verification card — `cat-atas-tune`

> **Before testing:** Read the [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md#step-2f--atas-separate-live-antenna-test). Use only `cat-atas-tune` on MAIN `01-10` with stock PANEL `01-01`, then repeat the ATAS checks with `menu-bus` + `atas-tune` added. Start with ATAS off and a rated dummy load. Do not run a motor tune into the load.

These are proposed physical checks, not measured results. RadioSim tests use a virtual antenna and FC-50.

## Pre-flight

- [ ] Follow the [bench prerequisites](../../README.md#before-a-bench-trial), including two verified settings backups.
- [ ] Check board selection, stock and candidate hashes, region preconditions and conflicts for the exact [private build](../../CONTRIBUTING.md#build-one-patch).
- [ ] Connect one CAT client at a time over the Enhanced port. Note its name and version.
- [ ] Record simulator results separately from physical observations.

## Non-ATAS selections stay stock (dummy load)

For each Menu 16-15 setting below, send `AC;`, `AC001;`, `AC;`, `AC021;`, `AC;`, `AC020;`, `AC;`, `AC023;`, `AC;`, `AC0234;`, `AC012;`, `AC;`, `AC000;`, `AC;` one at a time. Compare every reply and every change on the radio with the same sequence on stock firmware.

- [ ] `OFF` and `LAMP`: every write answers `?;` and `AC;` answers `AC000;`.
- [ ] `EXTERNAL` without a tuner: as above.
- [ ] `EXTERNAL` with an FC-50 detected at power-on: `AC021;` switches the tuner on, `AC020;` off, `AC012;` starts an FC-50 tune, and `AC023;` answers `?;`. Only run the tune into a load the FC-50 can match.

## ATAS (live antenna)

Power down before changing connections. Use a properly grounded ATAS-120A with a suitable direct DC path instead of the dummy load. Select `16-15 TUNER SELECT = ATAS`. Monitor RF and motor current and confirm that TNR aborts before testing over CAT. Use only frequencies and modes permitted at your station.

- [ ] Idle receive: `AC;` answers `AC000;`.
- [ ] `AC002;` gets no reply and starts the same sequence as tapping TNR: motor motion, carrier at reduced power, completion beep, return to receive. `AC;` answers `AC002;` during the tune and `AC000;` after.
- [ ] Repeat on another band with `AC012;`.
- [ ] `AC002;` again on the frequency just tuned: no transmission, as with TNR.
- [ ] During a tune, `AC002;` and `AC012;` change nothing.
- [ ] Mid-tune `AC000;` stops the motor and carrier at once and returns to receive. A start during the cooldown answers `?;`; after cooldown it works again without changing frequency. Repeat with `AC010;`.
- [ ] `AC001;` and `AC023;` answer `?;` and don't move the motor.
- [ ] With PTT held, `AC002;` answers `?;` and doesn't start a tune.
- [ ] Hamlib: `rigctl -m 1036 -r <port> -s <rate> vfo_op TUNE` starts a tune and reports no error. A following `f` command works.
- [ ] flrig (FT-891): the Tune button starts a tune and shows it as tuning.

## Non-regression

- [ ] The front-panel TNR start and abort feel unchanged.
- [ ] Manual ATAS UP/DOWN jogs feel unchanged.
- [ ] With `atas-tune`, Menu `19-01` / CAT `EX1901` still selects the target, and a CAT start lands on the selected target.
- [ ] Other CAT commands (`FA`, `MD`, `IF`, `ID`) behave as stock.
