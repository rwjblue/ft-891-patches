# Menu Item 3-Character Shift-Preview Abbreviations

When you hold **`[F]`** for ~250 ms on the normal operating screen, `key-bus` activates the live Shift-layer preview and `menu-favorites` displays an inverted **3-character** label inside each of the three bottom soft-key boxes (`[A]`, `[B]`, `[C]`).

- Slots bound to an **`F-LIST` function** show their exact stock 1–3 character label (`WDH`, `MTR`, `NAR`, `DNR`, `SPD`, etc.), inverted.
- Slots bound to a **numbered Menu item** (`01-01`–`18-03`) use the 159-entry mnemonic table below (`fav_menu_abbr_table` in [`entry.s`](entry.s), mirrored in [`menu_favorites.h`](menu_favorites.h) and checked for exact sync in CI).

## 01 — AGC

| Menu | Label | Meaning |
| --- | :---: | --- |
| `01-01` | `AGF` | AGC fast delay |
| `01-02` | `AGM` | AGC mid delay |
| `01-03` | `AGS` | AGC slow delay |

## 02 — Display

| Menu | Label | Meaning |
| --- | :---: | --- |
| `02-01` | `CTR` | LCD contrast |
| `02-02` | `BKL` | Key/panel backlight dimmer |
| `02-03` | `DIM` | LCD brightness dimmer |
| `02-04` | `DTX` | TX/BUSY LED dimmer |
| `02-05` | `PKH` | Meter peak hold duration |
| `02-06` | `ZIN` | CW Zero-In LED indicator |
| `02-07` | `POP` | Pop-up banner display |

## 03 — DVS (Voice Memory)

| Menu | Label | Meaning |
| --- | :---: | --- |
| `03-01` | `DVR` | DVS RX playback output level |
| `03-02` | `DVT` | DVS TX playback output level |

## 04 — Keyer

| Menu | Label | Meaning |
| --- | :---: | --- |
| `04-01` | `KYR` | Internal CW keyer type (default `[F]` + `[A]`) |
| `04-02` | `D/D` | Paddle dot/dash polarity |
| `04-03` | `WGT` | CW dot:dash weight ratio |
| `04-04` | `BCN` | CW beacon repeat interval |
| `04-05` | `NUM` | Contest serial cut-number style |
| `04-06` | `CNT` | Contest serial number counter |
| `04-07` | `CM1` | CW memory slot 1 input mode |
| `04-08` | `CM2` | CW memory slot 2 input mode |
| `04-09` | `CM3` | CW memory slot 3 input mode |
| `04-10` | `CM4` | CW memory slot 4 input mode |
| `04-11` | `CM5` | CW memory slot 5 input mode |

## 05 — General

| Menu | Label | Meaning |
| --- | :---: | --- |
| `05-01` | `NBW` | Noise blanker pulse width |
| `05-02` | `NBR` | Noise blanker rejection |
| `05-03` | `NBL` | Noise blanker level |
| `05-04` | `BEP` | Key beep volume |
| `05-05` | `RFS` | RF gain vs squelch knob function |
| `05-06` | `CAT` | CAT serial baud rate |
| `05-07` | `CTO` | CAT command timeout |
| `05-08` | `RTS` | CAT RTS flow control |
| `05-09` | `MGP` | Memory grouping enable |
| `05-10` | `FMS` | FM quick-setting option |
| `05-11` | `REC` | Voice recorder option |
| `05-12` | `ATA` | ATAS antenna option |
| `05-13` | `QSP` | Quick Split TX offset frequency |
| `05-14` | `TOT` | Transmit time-out timer |
| `05-15` | `MSC` | Microphone up/down scan enable |
| `05-16` | `MSR` | Microphone scan resume behavior |
| `05-17` | `REF` | Master reference oscillator trim |
| `05-18` | `CLR` | Clarifier mode (RX / TX / TRX) |
| `05-19` | `APO` | Auto power-off timer |
| `05-20` | `FAN` | Cooling fan mode |

## 06 — AM Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `06-01` | `AML` | AM RX low-cut frequency |
| `06-02` | `AMS` | AM RX low-cut filter slope |
| `06-03` | `AMH` | AM RX high-cut frequency |
| `06-04` | `AMK` | AM RX high-cut filter slope |
| `06-05` | `AMM` | AM microphone audio source |
| `06-06` | `AMO` | AM RTTY/DATA jack output level |
| `06-07` | `AMP` | AM PTT source selection |

## 07 — CW Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `07-01` | `CWL` | CW RX low-cut frequency |
| `07-02` | `CWS` | CW RX low-cut filter slope |
| `07-03` | `CWH` | CW RX high-cut frequency |
| `07-04` | `CWK` | CW RX high-cut filter slope |
| `07-05` | `CWO` | CW RTTY/DATA jack output level |
| `07-06` | `CWA` | CW auto-keying in SSB mode |
| `07-07` | `CWB` | CW BFO injection sideband |
| `07-08` | `BKI` | CW break-in type (semi / full) |
| `07-09` | `BKD` | CW break-in hang delay |
| `07-10` | `SHP` | CW keying envelope rise time |
| `07-11` | `CWF` | CW displayed frequency offset |
| `07-12` | `PCK` | PC/USB serial CW keying line |
| `07-13` | `QSK` | Full break-in QSK TX delay |

## 08 — Data Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `08-01` | `DAT` | Data sub-mode (PSK / OTHER) |
| `08-02` | `PSK` | PSK audio tone frequency |
| `08-03` | `ODS` | Data OTHER display offset |
| `08-04` | `OSH` | Data OTHER carrier shift |
| `08-05` | `DTL` | Data RX low-cut frequency |
| `08-06` | `DTS` | Data RX low-cut filter slope |
| `08-07` | `DTH` | Data RX high-cut frequency |
| `08-08` | `DTK` | Data RX high-cut filter slope |
| `08-09` | `DIN` | Data TX audio input source |
| `08-10` | `DPT` | Data PTT source selection |
| `08-11` | `DTO` | Data RTTY/DATA jack output level |
| `08-12` | `DBF` | Data BFO sideband (LSB / USB) |

## 09 — FM Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `09-01` | `FMM` | FM microphone audio source |
| `09-02` | `FMO` | FM RTTY/DATA jack output level |
| `09-03` | `PKP` | FM packet PTT source selection |
| `09-04` | `R28` | 28 MHz FM repeater shift |
| `09-05` | `R50` | 50 MHz FM repeater shift |
| `09-06` | `DCS` | FM DCS code polarity |

## 10 — RTTY Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `10-01` | `RTL` | RTTY RX low-cut frequency |
| `10-02` | `RTS` | RTTY RX low-cut filter slope |
| `10-03` | `RTH` | RTTY RX high-cut frequency |
| `10-04` | `RTK` | RTTY RX high-cut filter slope |
| `10-05` | `RSP` | RTTY keying port selection |
| `10-06` | `RRX` | RTTY RX polarity (normal / rev) |
| `10-07` | `RTX` | RTTY TX polarity (normal / rev) |
| `10-08` | `RTO` | RTTY jack output level |
| `10-09` | `RSF` | RTTY FSK shift width |
| `10-10` | `RMK` | RTTY mark tone frequency |
| `10-11` | `RBF` | RTTY BFO sideband |

## 11 — SSB Mode

| Menu | Label | Meaning |
| --- | :---: | --- |
| `11-01` | `SBL` | SSB RX low-cut frequency |
| `11-02` | `SBS` | SSB RX low-cut filter slope |
| `11-03` | `SBH` | SSB RX high-cut frequency |
| `11-04` | `SBK` | SSB RX high-cut filter slope |
| `11-05` | `SBM` | SSB microphone audio source |
| `11-06` | `SBO` | SSB RTTY/DATA jack output level |
| `11-07` | `BFO` | SSB BFO sideband (default `[F]` + `[C]`) |
| `11-08` | `SBP` | SSB PTT source selection |
| `11-09` | `BPF` | SSB TX bandpass filter |

## 12 — RX DSP

| Menu | Label | Meaning |
| --- | :---: | --- |
| `12-01` | `APF` | CW Audio Peak Filter width |
| `12-02` | `CNL` | Contour gain/cut level |
| `12-03` | `CNW` | Contour Q / width |
| `12-04` | `NTW` | Manual IF Notch width |

## 13 — Spectrum Scope

| Menu | Label | Meaning |
| --- | :---: | --- |
| `13-01` | `SCC` | Scope sweep interval |
| `13-02` | `SPN` | Scope frequency span |

## 14 — Tuning

| Menu | Label | Meaning |
| --- | :---: | --- |
| `14-01` | `QDL` | Quick Dial MULTI tuning step |
| `14-02` | `SST` | SSB/CW main dial step |
| `14-03` | `AST` | AM main dial step |
| `14-04` | `FST` | FM main dial step |
| `14-05` | `DST` | Main dial fine/coarse step mode |
| `14-06` | `ACH` | AM channel step |
| `14-07` | `FCH` | FM channel step |

## 15 — TX Audio Equalizer

| Menu | Label | Meaning |
| --- | :---: | --- |
| `15-01` | `E1F` | Mic EQ band 1 center frequency |
| `15-02` | `E1L` | Mic EQ band 1 gain/cut level |
| `15-03` | `E1W` | Mic EQ band 1 bandwidth |
| `15-04` | `E2F` | Mic EQ band 2 center frequency |
| `15-05` | `E2L` | Mic EQ band 2 gain/cut level |
| `15-06` | `E2W` | Mic EQ band 2 bandwidth |
| `15-07` | `E3F` | Mic EQ band 3 center frequency |
| `15-08` | `E3L` | Mic EQ band 3 gain/cut level |
| `15-09` | `E3W` | Mic EQ band 3 bandwidth |
| `15-10` | `P1F` | Processor EQ band 1 frequency |
| `15-11` | `P1L` | Processor EQ band 1 level |
| `15-12` | `P1W` | Processor EQ band 1 bandwidth |
| `15-13` | `P2F` | Processor EQ band 2 frequency |
| `15-14` | `P2L` | Processor EQ band 2 level |
| `15-15` | `P2W` | Processor EQ band 2 bandwidth |
| `15-16` | `P3F` | Processor EQ band 3 frequency |
| `15-17` | `P3L` | Processor EQ band 3 level |
| `15-18` | `P3W` | Processor EQ band 3 bandwidth |

## 16 — TX General

| Menu | Label | Meaning |
| --- | :---: | --- |
| `16-01` | `PWR` | HF SSB TX power (default `[F]` + `[B]`) |
| `16-02` | `AMP` | HF AM TX power |
| `16-03` | `HFP` | HF CW/FM/Data TX power |
| `16-04` | `6SP` | 50 MHz SSB TX power |
| `16-05` | `6AP` | 50 MHz AM TX power |
| `16-06` | `6PW` | 50 MHz CW/FM/Data TX power |
| `16-07` | `MIC` | SSB microphone gain |
| `16-08` | `AMC` | AM microphone gain |
| `16-09` | `FMC` | FM microphone gain |
| `16-10` | `DMC` | Data microphone gain |
| `16-11` | `SDG` | SSB rear-panel data gain |
| `16-12` | `ADG` | AM rear-panel data gain |
| `16-13` | `FDG` | FM rear-panel data gain |
| `16-14` | `DDG` | Data-mode rear-panel data gain |
| `16-15` | `TUN` | Antenna tuner / ATAS selection |
| `16-16` | `VXS` | VOX input source (MIC / DATA) |
| `16-17` | `VXG` | Voice VOX trigger gain |
| `16-18` | `VXD` | Voice VOX hang delay |
| `16-19` | `AVX` | Voice anti-VOX level |
| `16-20` | `DVG` | Data VOX trigger gain |
| `16-21` | `DVD` | Data VOX hang delay |
| `16-22` | `ADV` | Data anti-VOX level |
| `16-23` | `EMG` | Emergency channel enable |

## 17 — Reset

| Menu | Label | Meaning |
| --- | :---: | --- |
| `17-01` | `RST` | Factory / partial reset |

## 18 — Firmware Versions

| Menu | Label | Meaning |
| --- | :---: | --- |
| `18-01` | `VMN` | MAIN firmware version |
| `18-02` | `VDP` | DSP firmware version |
| `18-03` | `VLC` | PANEL (LCD) firmware version |
