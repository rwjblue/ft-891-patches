# SSB Voice-Memory CQ Repeat (`voice-memory-repeat`)

> **Simulator tested (`1.1.0`; `1.0.0` radio tested).** Core DVS voice memory playback and repeat were confirmed on physical FT-891 radios on 2026-12-23 (Dist 15 `072NWC6KEF`; see [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)) and 2026-12-26 (Dist 20 `09KJQ1GK3M`). `1.1.0` moves the repeat/countdown display from Badge Bus into the top-right `PLAY` status banner and drops the channel number ([issue #349](https://github.com/rwjblue/ft-891-patches/issues/349)); verified in simulation including `voltmeter` coexistence. Always verify TX into a rated 50 Ω dummy load or matched antenna. See the [bench card](bench-card.md) and [tracking issue #103](https://github.com/rwjblue/ft-891-patches/issues/103).

Operator-attended SSB (USB/LSB, simplex) CQ repeat using stock DVS voice memories (`CH1`–`CH5`), stock TX/RX sequencing, and the stock Menu `04-04 BEACON INTERVAL` timing table.

## How it works

- **Elecraft-style soft keys (`[A]`/`[B]`/`[C]`):**
  - Assign `CH1`–`CH5` to any soft key (`[A]`, `[B]`, or `[C]` — works with stock soft keys, `softkey-pages` Page 1 and Page 2, and `modekeys`) via the normal stock F-LIST assignment (`MESSAGE` page via Menu `05-11`).
  - **F-LIST itself stays 100% stock:** programming `[A]`/`[B]`/`[C]` and pressing `MULTI` inside F-LIST behave identically to stock firmware.
  - **Short press `[A]`/`[B]`/`[C]`** on the operating screen plays the selected voice memory **once** via stock `memory_keyer_or_dvs_play_action` (local speaker review if F-LIST **`PB`** is OFF; single on-air TX if **`PB`** is ON). Pressing again while a stock one-shot is playing stops it immediately.
  - **Long hold `[A]`/`[B]`/`[C]` (~1 s)** on idle USB/LSB simplex RX with F-LIST **`PB`** ON and Menu `04-04 BEACON INTERVAL` set to a non-zero gap plays a confirmation beep, immediately keys the first transmission, and repeats up to **5 times** (6 total plays — enough for 5 full-length 20 s repeats regardless of `04-04` gap), displaying **`RPT TX`** during repeat transmission/teardown and **`RPT 5s`** (`RPT 1s`–`RPT 9s`, `RPT10s`–`RPT99s`, `RPT>99`) during the RX listening gap in the stock top-right `PLAY` status box (via Display Bus slot 5). Stock `voltmeter` (`1.1+`) hides automatically while the top-right box is active and restores once repeat ends, and the banner yields cleanly to stock `TOT`/`APO`/`REC`/alignment overlays. If `PB` is OFF or `04-04` is `OFF`, long-hold refuses cleanly with an error tone and zero RF.
  - **Shift favorites (`[F]` + `[A]`/`[B]`/`[C]` via `menu-favorites`):** binding `CH1`–`CH5` to a Shift favorite stays one-shot only (no repeat mode).
- **Full listening gap after RX recovery:** Each interval countdown starts only after DSP reports normal playback completion (`0xC7 <ch|0x20>`) **and** MAIN's TX/RX sequencer returns to idle RX with the RF gate off.
- **Immediate cancellation & repeat cap:**
  - Caps each repeat session at **5 repeats** (6 total plays, then automatically disarms cleanly after final RX recovery), with a 25 s per-play DSP watchdog so TX can never hang. Volatile RAM only, never armed on boot or restart.
  - Cancels immediately on any key press (tapping the arming soft key `[A]`/`[B]`/`[C]` or `MULTI` stops cleanly without re-triggering one-shot), `MULTI` rotation, Mic/DATA PTT, TX-REQ, CW key/paddle, CAT TX, MOX, VFO dial movement, frequency/mode/split/`PB` change, menu/list/popup entry, ATAS/FC-50/TX-Bus/scan activation, SWR/PLL/TOT fault, empty slot (`0xC7 <ch|0x40>`), or DSP/PANEL link drop.
  - On cancellation, stops DVS only if currently owned by this feature; never clears manual Mic/DATA PTT, MOX, or CAT TX.

## Stacking & resources

- **Target:** MAIN `01-10` only (no PANEL or DSP changes, 0 B FRAM).
- **Requires:** `key-bus`, `lifecycle-bus`, `display-bus` (`0.5+`, no `badge-bus` needed).
- **Allocations:** MAIN flash cave `0x4E400` (`entry.s`), volatile RAM `0xFF9070`–`0xFF9086` (22 B), Lifecycle Bus slot 1 (`0x48204`), Display Bus slot 5 (`0x44314`), Key Bus `modal_key[6]` (`0x402B8`) and `turn[3]` (`0x402CC`), and a 4-byte `jsr` wrapper at `0x0203FE` around `dsp_rx_dvs_reply_handler`.
