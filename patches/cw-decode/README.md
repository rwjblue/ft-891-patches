# CW Send Decoder

![RadioSim FT-891 LCD strip showing full 15-character CW send-decode sub-line on RX and Page-4 horizontal split with dual-tx-meter compact SWR bar plus live CW text on TX](../../docs/screenshots/cw-decode.png)

**Simulator tested (`1.1.0`); `1.0.0` radio tested.** Live CW send decoding was confirmed on a physical FT-891 on [2026-12-26 (Dist 20 `09KJQ1GK3M`)](../../docs/bench-2026-12-26.md). Version `1.1.0` adds a 1-bit wire flag (`0x20` payload byte `172` bit `0`) so [`dual-tx-meter`](../dual-tx-meter/README.md) `1.2.0+` shares Page 4 horizontally during CW transmit (compact secondary meter on the left + last 10 CW characters in `small_6px` on the right) and smoothly expands back to the full 15-character ticker on receive.

Check your own sending, including sidetone practice with break-in disabled.
This opt-in patch ([#252](https://github.com/rwjblue/ft-891-patches/issues/252))
changes only MAIN `01-10`. Stock PANEL `01-01` draws the text. It adds no
receive audio processing and does not change DSP firmware.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-10` — `CW DECODE` (CAT `EX1910`)

Choose a CW decode direction. Only live sending can be decoded; this does not change break-in.

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Disable the CW send decoder and keep the normal display (default). |
| `1` | `SEND` | Scroll your live sent CW characters across the sub-frequency row. |
| `2` | `RECEIVE` | Receive decoding is unavailable; no sent text. |
| `3` | `BOTH` | Decodes sending only; receive decoding is unavailable. |

<!-- menu-settings:end -->

## Controls

In CW or CW-R, choose **Menu 19-10 → CW DECODE** (`EX19100;`–`EX19103;`). CLAR in edit mode restores **OFF**, the default on first install. Only live sending can be decoded in this version (`RECEIVE` briefly shows `RX UNAVAILABLE` and `BOTH` briefly shows `BOTH: SEND ONLY`).

- The MODS grid's **CWDEC** cell (or a hotkey bound to `TOOL:CWDEC` on plain
  `A`/`B`/`C`, `F + A/B/C`, or `F + push MULTI`) toggles just sending: OFF ↔ SEND or
  RECEIVE ↔ BOTH. CAT `EX1910;` reads the saved direction. Only the setting
  persists across restarts, never the text.
- For a straight key, turn the keyer off or set **04-01 KEYER TYPE** to
  **OFF**. For paddles, use the normal electronic keyer. You don't need to
  choose the input separately in CW DECODE.
- **SEND does not disable transmission.** Use stock break-in OFF for
  sidetone-only practice. With break-in ON, stock keying still requests TX.
- The most recent 15 characters scroll across the sub-frequency row. A word
  space appears with the next letter. After eight seconds of silence the
  normal row returns. Existing sub-line text, alpha tags and warnings take
  priority. Live keying only: SPOT and memory playback are excluded.
- When stacked with [`dual-tx-meter`](../dual-tx-meter/README.md) `1.2.0+`,
  CW transmit automatically splits Page 4 horizontally: the secondary meter
  uses a compact 34-column bar on the left (`x=41..74`) while the last 10
  sent CW characters stay live on the right (`x=77..136`, `small_6px`) with
  Page 5 softkeys untouched. Returning to receive expands back to the full
  15-character ticker. Non-CW transmit and CW transmit with `CW DECODE` OFF
  keep the full 96-column secondary meter.

## What gets decoded

The observer wraps the scheduler's call to `cw_keying_task` at `0x02a91e`.
It runs stock once, then samples bit 0 of `cw_keyer_ctrl_flags` and the
elapsed scheduler ticks. It does not use PTT, the TX hang timer, sidetone
frequency or raw paddle closures as Morse elements. In particular, holding
the dit paddle for three elements produces S, not one long dah.

For paddles, the stock dot timer supplies the unit. For a straight key,
start with a 60 ms dit, use the first plausible mark to estimate the unit,
then average three parts previous estimate with one part measured dit
(or dah divided by three). Ignore transitions that reverse within 5 ms.
A mark of at least two units is a dah; gaps of two and five units separate
letters and words.
A binary tree translates up to six elements, including digits and common
punctuation. Unknown codes display as `?`.

This is an estimate, not a copy of the transmitted waveform. A first mark
near 120 ms can be a slow dit or a fast dah. Uneven spacing or an abrupt
speed change can also split or join letters. Changing keying source or
paddle speed, leaving CW, or switching the decoder off clears the line.

## Reproduce

Follow [local acceptance setup](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware), then run:

```sh
mise -E h8 run test-acceptance cw-decode
```

The tests drive simulated KEY contacts and read the completed MAIN frame
and the stock PANEL buffer. They include `CQ N1RWJ` at 15/20/25 WPM on
paddles and 12/16/20/25/28 WPM by hand with timing variation and deliberately
mismatched keyer speeds. Other cases exercise a changing hand speed,
contact bounce, break-in, sidetone, menu persistence, scrolling and Shift
preview priority. These are synthetic inputs, not physical key or RF tests.

## Build and rollback

Build [`patch.toml`](patch.toml) with Menu Bus, Display Bus, Function Pages,
and Lifecycle Bus. Function Pages also pulls in Key Bus. The patch stays
MAIN-only (`0 B` PANEL flash) and uses 1,232 MAIN cave bytes at `0x52800`,
28 scratch RAM bytes at `0xff955c`, and a two-byte FRAM direction record at
`0x5b74`. It registers Menu `19-10`, the assignable `CWDEC` tool (`0xa7`),
Display Bus slot 3, Lifecycle Bus slot 4, and sets `0x20` operating-payload
byte `172` bit `0` (`MAIN 0xFF2540` → `PANEL 0xFF2A07`) whenever it populates
`op_sub_text_line` (clearing bit `0` whenever it yields or is inactive, and
preserving bits `7..1`). Stock PANEL and older `dual-tx-meter` PANEL builds
ignore byte `172` cleanly.

Turn the setting **OFF** before removing the patch if you want it off when
reinstalling. Removing the patch restores the stock UI and keying path but
does not erase the FRAM direction record. See the [bench card](bench-card.md)
for unperformed hardware checks.
