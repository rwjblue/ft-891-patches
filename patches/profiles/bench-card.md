# Bench verification card: `profiles`

> **Safety reminder:** Never transmit without a dummy load or matched antenna. Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing any experimental patch.

## Pre-flight

- [ ] Verify a radio-specific FRAM backup and note settings before testing. Legacy profiles must be saved again.
- [ ] Build stackable `key-bus.patch.json` (v0.3) and `profiles.patch.json` against verified stock `AH065_M_V0110.bin`.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and verify normal RX operation and CAT connectivity.

## Test matrix

### 1. First-boot empty-slot safety
- [ ] Press **`[F]` + `[QMB]`** on the normal RX screen: confirm Page 4 shows `P1:SSB   EMPTY` (no settings changed, `[F]` release does NOT open `F-LIST`).
- [ ] Turn **MULTI** clockwise and counter-clockwise: confirm cursor steps smoothly `P1:SSB` → `P2:CW` → `P3:FT8` → `P4:USR` → `P1:SSB` without moving VFO-B or Quick Dial.
- [ ] Short-tap **MULTI** on an empty slot: confirm `EMPTY` displays and radio mode/power/menus do not change.
- [ ] Press **`[F]`** while picker is open: confirm picker closes cleanly without opening `F-LIST`.

### 2. Save & recall FT8 vs CW vs SSB
- [ ] Configure **CW**: mode = `CW`, `16-03 HF PWR` = `50 W`, `KEYER` = ON, `SPD` = `22 WPM`, `MTR` = `SWR`, `11-05 SSB MIC` = `MIC`. Press `[F]` + `[QMB]`, turn MULTI to `P2:CW`, **long-hold MULTI (~1 s)** → confirm beep and `SAVED  P2:CW`.
- [ ] Configure **FT8**: mode = `DATA-U`, `16-03 HF PWR` = `25 W`, `08-01` = `OTHERS`, `08-09` = `REAR`, `08-12` = `USB`, `KEYER` = OFF, `PROC` = OFF, `MTR` = `ALC`. Save to `P3:FT8` via long-hold MULTI → confirm `SAVED  P3:FT8`.
- [ ] Press `[F]` + `[QMB]`, select `P2:CW` (confirm it now shows `LD/SV`), **short-tap MULTI**: confirm `LOADED P2:CW`, mode switches to `CW`, `16-03` = `50 W`, `KEYER` = ON, `SPD` = `22 WPM`, `MTR` = `SWR`.
- [ ] Press `[F]` + `[QMB]`, select `P3:FT8`, **short-tap MULTI**: confirm `LOADED P3:FT8`, mode switches to `DATA-U`, `16-03` = `25 W`, `08-09` = `REAR`, `KEYER` = OFF, `MTR` = `ALC`.

### 3. Protected settings stay untouched
- [ ] Note current `02-01` LCD contrast, `05-04` beep level, `05-06` CAT rate, `05-17` REF FREQ ADJ, and enable `SPLIT`.
- [ ] Load `P2:CW` and `P3:FT8`: confirm none of those global/calibration settings changed, `SPLIT` stayed ON, and active CAT session stayed connected.

### 4. Power cycle, TX cancel, and stacking
- [ ] Power-cycle the FT-891: confirm loaded profile persisted to stock FRAM AND `P2:CW` / `P3:FT8` still show `LD/SV` when reopening `[F]` + `[QMB]`.
- [ ] Open `[F]` + `[QMB]` picker and briefly tap PTT (into dummy load): confirm picker immediately cancels on TX.
- [ ] If stacked with `idle-multi`: confirm idle MULTI turns and `[F]` + turn MULTI work normally once picker is closed.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. Profile slots live in unused FRAM (`0x5810`–`0x5B5F`) and are ignored by stock firmware. Reflashing does not undo changes already written to stock settings. Verify them separately against your backup.
