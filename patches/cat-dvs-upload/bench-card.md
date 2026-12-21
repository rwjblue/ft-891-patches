# Bench verification card — `cat-dvs-upload`

> **STOP — MANDATORY HARDWARE PRE-FLIGHT (`Menu 18-02 == 02-05` ONLY):**
>
> 1. Power on the FT-891 and open **Menu `18-02` (`DSP VERSION`)**.
> 2. **Confirm it displays `02-05`** (Cirrus Logic **`CS4270`** audio codec).
> 3. **DO NOT PROCEED** if `Menu 18-02` displays **`02-06`**, **`02-08`** (rev-5 `TLV320AIC3204` codec), or anything other than `02-05`. Flashing a `02-05` DSP image onto `V02-06`/`V02-08` hardware will break DSP audio/codec operation.
> 4. Verify your local stock `AH065_V0205.dat` SHA-256 matches `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600` (124,260 bytes) and keep stock `AH065_M_V0110.SFL` + `AH065_V0205.dat` ready for rollback.

Use this checklist when verifying `patches/cat-dvs-upload` v0.1.0 (`MAIN 01-10` + `DSP 02-05` / `CS4270` only) on a physical FT-891 connected to a **50 Ω dummy load** at **13.8 V**.

## Pre-flight & recovery readiness

- [ ] Confirmed **Menu `18-02 DSP VERSION == 02-05`** and **Menu `18-01 MAIN VERSION == 01-10`** on the target radio.
- [ ] Verified stock `AH065_V0205.dat` (`124,260` B, SHA-256 `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600`) and stock `AH065_M_V0110.SFL`.
- [ ] Built private `.patch.json` / `.dat` strictly outside any Git/jj checkout:
  - `mise -E h8 run build-patch patches/cat-dvs-upload/patch.toml --zip /path/to/FT-891_Firmware_Update_2022_12.zip --stackable --out /tmp/ft891_cat_dvs_upload.patch.json`
- [ ] Confirmed composed DSP `.dat` file length is `≤ 131,072` bytes (`0x20000`, 2 × 64 KiB NOR sectors) — solo is `125,644` B; stacked with `ft891_scope` + `dsp-idle` is `129,732` B.
- [ ] Flashed patched **MAIN `01-10`** (with `PGM` switch `LEFT` during flash, returned `RIGHT` before normal boot) and patched **DSP `02-05`** in `DSP WRITE MODE` (`[PWR/LOCK]` + `[F]` + `[C]` while powering on, `PGM` switch `RIGHT`):
  - `ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:<candidate-sha256>" "$PORT" /path/to/patched/AH065_V0205.dat`

## Stock rollback procedure

`cat-dvs-upload` has zero EMIFA NOR write instructions (every write/erase runs through unmodified stock DSP DVS routines, and the static build audit forbids any reference below `0x60180000`). To restore stock firmware at any time:

1. Flash stock `AH065_V0205.dat` in `DSP WRITE MODE` (`[PWR/LOCK]` + `[F]` + `[C]`, `PGM` = `RIGHT`):
   ```sh
   ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600" "$PORT" /path/to/stock/AH065_V0205.dat
   ```
2. Flash stock `AH065_M_V0110.SFL` in MAIN write mode (`PGM` = `LEFT`), return `PGM` to `RIGHT`, and power-cycle.

## Functional bench checks (50 Ω dummy load, low TX power = 5–10 W)

- [ ] **Boot & stock CAT sanity:** Radio boots cleanly, `Menu 18-02` reports `02-05`, `ID;` returns `ID0650;`, `DS;` and `DS00;` return `?;`.
- [ ] **`DS01` probe:**
  - `python3 patches/cat-dvs-upload/dvs_upload.py --port "$PORT" probe` reports `ready=True` (`dsp_stat` bit 15 = 1, `mode=0`, `stage=0`, `ring=0`).
- [ ] **Non-destructive readback first (backup):**
  - If a channel already contains a stock hand-mic recording, run `python3 patches/cat-dvs-upload/dvs_upload.py --port "$PORT" download --channel <ch> /tmp/backup_ch<ch>.wav` and listen to the downloaded `.wav` on the host computer to confirm clean, intelligible 12 kHz PCM readback before erasing anything.
- [ ] **Raw (`R`) upload + SHA-256 readback verification (test channel, e.g., CH5):**
  - Upload a short 2–5 s test `.wav` with `--mode raw --verify`:
    `python3 patches/cat-dvs-upload/dvs_upload.py --port "$PORT" upload --channel 5 /tmp/test_clip.wav --mode raw --verify`
  - Confirm `--verify` reports a bit-exact SHA-256 match against the ADPCM-decoded audio with zero errors.
  - Play back locally via monitor (`MONI ON` + `PB05;` or front-panel DVS playback into dummy load) and verify clean audio with zero buzz, pitch shift, or premature truncation.
- [ ] **Processed (`P`, default) upload + PROC/EQ parity check:**
  - Record a reference phrase on CH4 using the stock hand mic with `PROC ON` (e.g., `PR01;`, `PL060;`) and your normal TX Parametric EQ settings.
  - Upload a clean voice `.wav` to CH5 with default `--mode processed --verify`:
    `python3 patches/cat-dvs-upload/dvs_upload.py --port "$PORT" upload --channel 5 /tmp/voice_clip.wav --verify`
  - Download CH5 back and compare against a `--mode raw` upload of the same `.wav`; confirm the Processed upload reflects active TX Speech Processor, EQ, and SSB passband shaping matching hand-mic DVS sound.
- [ ] **Channel isolation check:** Confirm uploading to CH5 does not alter CH1–CH4 (spot-check CH4 readback SHA-256 unchanged).
- [ ] **Stock hand-mic DVS regression check:** After uploading over CAT, record a short clip on CH5 using the normal front-panel hand mic and confirm stock recording and playback still work identically (`upload_mode` returned cleanly to `0`).
- [ ] **TX-active & abort safety checks:**
  - While keyed into the dummy load (`TX1;`), confirm `DS01S5P;` returns `?;` immediately without disturbing TX.
  - Send `DS01A;` mid-upload (or Ctrl-C during upload) and confirm `python3 patches/cat-dvs-upload/dvs_upload.py --port "$PORT" probe` returns `mode=0, stage=0` and normal RX/TX resumes immediately.
- [ ] **Throughput measurement:** Record wall-clock time for a 10 s clip at `38400` baud (`____ s`, expected ~6–8 s including erase + stream + verify).
- [ ] **Clean stock rollback check (if finishing test session):** Restore stock firmware or keep tested build and log results in [#241](https://github.com/rwjblue/ft-891-patches/issues/241).
