# SOTAmāt FT8 Self-Spotter (`sotamat`) — Physical Hardware Bench Card

> **Safety prerequisite:** Perform all initial RF tests into a **50 Ω dummy load** rated for at least 25 W with a nearby SDR (or second receiver running WSJT-X / SparkSDR in FT8 mode) before connecting an antenna.

## Pre-flight setup

- [ ] Back up stock FRAM before flashing (`891flash` / WebSerial backup).
- [ ] Flash `sotamat` + dependencies (`key-bus`, `function-pages`, `tx-bus`, `display-bus`, `menu-bus`, `swr-meter`; optionally stacked with `wspr-beacon` and `us-60m-vfo`).
- [ ] Verify cold boot on normal SSB/CW RX (zero stray TX, normal `MODS` pagination showing `SMAT`).
- [ ] Confirm Menu `19-27 SMAT PWR` (`5W`), `19-28 SMAT RPTS` (`3 BURSTS`), `19-29 SMAT FREQ` (`RANDOM` or `1500Hz`), and `19-30 SMAT TUNE` (`OFF`).

## RF & WSJT-X / SparkSDR decode checks (50 Ω dummy load)

- [ ] Tune radio to `14.285.000 USB`, launch `MODS → SMAT`, enter callsign and a test 4-char code (e.g., `1FDG`), verify live cockpit parks on `14.074.000 USB` and shows formatted Free Text (`SM <CALL>/1FDG` or `S <CALL>/1FDG` or `STM <CALL>/14CL`).
- [ ] Set `19-29 = 1500Hz` and `19-28 = 1 BURST` (or `3 BURSTS`), sync on a `:00 / :15 / :30 / :45` UTC boundary with `[A] :15`, and observe TX on SDR waterfall tuned to `14.074.000 USB`.
- [ ] **Polarity & tone spacing check:** Confirm 8 distinct FT8 tones spaced `6.25 Hz` apart (`+43.75 Hz` total width) starting at `+1500 Hz` (`14.075.500 MHz` RF) with **non-inverted** tone order (`DDS2_BASE − delta` across the high-side 1st TX mixer, accounting for the inverting `PH3`/`FSK` → `FSELECT` hardware stage so `PH3 = 1` selects `FREQ0` and `PH3 = 0` selects `FREQ1`; WSJT-X decodes the exact Free Text message cleanly with `0.0 s`–`0.5 s` DT).
- [ ] **CW BFO (`07-07`) display & restore check:** With Menu `07-07` set to `AUTO` on 40 m (`7.074 MHz`) and `LSB` on 20 m (`14.074 MHz`), confirm the LCD displays `CWU` (never `CWL`) during TX and restores Menu `07-07` unchanged after completion and `[CLAR]` abort.
- [ ] **Spectral cleanliness check:** Inspect ±100 Hz around the 50 Hz FT8 signal on SDR waterfall for phase-continuous 8-FSK key-click shoulders; note whether stepped GFSK shaping is desired in a follow-up.
- [ ] **Auto-restore & Clarifier check:** Confirm that after the final burst completes, the radio displays `SPOT SENT!` and automatically restores `14.285.000 USB` (and test from `7.032.000 CW` as well as with Clarifier `RIT`/`XIT`/`TRX` enabled on VFO-A and VFO-B, verifying unshifted FT8 TX and exact mode + frequency + `11-07`/`07-07` BFO + Clarifier restoration).

## Safety & interoperability checks

- [ ] **Instant abort:** Press `[CLAR]` (`[OFF]`) mid-burst and verify TX drops within `< 50 ms`, DDS2 returns to nominal, and QSO VFO restores cleanly.
- [ ] **Main dial / MULTI abort:** Spin the main VFO dial or `MULTI` mid-burst and verify immediate abort + clean restore.
- [ ] **Hi-SWR protection:** Test into a known high-SWR dummy mismatch (> 3.5:1) at 5 W and verify calibrated `>= 3.0:1` guard aborts within ~1 s and posts sticky `SMAT HI-SWR!`.
- [ ] **Pre-spot tuning (if equipped):** Test `19-30 = FC-50` or `ATU 5W` and confirm clean tune-then-spot transition.
- [ ] **Coexistence with `wspr-beacon`:** If both are installed, confirm `SMAT` and `WSPR` launch independently, save to disjoint FRAM (`0x6020` vs `0x6000`), and never collide in TX.
- [ ] **On-air SOTAmāt test:** Once dummy-load WSJT-X decode passes cleanly, run a real on-air SOTAmāt spot (or `TEST` command) on 20m (`14.074`) and confirm SparkSDR → PSKReporter → SOTAmāt reception.
