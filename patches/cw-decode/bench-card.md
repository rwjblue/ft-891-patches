# Bench verification card: `cw-decode`

## Version 1.1.0 · simulator tested (`1.0.0` radio tested)

No physical FT-891 was used. These are open checks for a separately
approved bench trial, not results. Verify the exact MAIN `01-10` build
with its dependencies in [RadioSim](README.md#reproduce) first. Keep stock
PANEL and DSP. Record the build code and image hashes; prepare stock MAIN
for rollback and review the [recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).

## Checklist

- [ ] Use a rated 50 Ω dummy load and external RF wattmeter, even with
  break-in off. With the key released, verify stock RX on cold boot and
  `19-10 CW DECODE = OFF` on a first install. Stock sidetone and keying
  should work without any decoded text.
- [ ] In CW and CW-R, select **SEND**, disable stock break-in, and send
  letters and words with a straight key and with the electronic keyer.
  Compare against stock sidetone and verify no carrier or unexpected TX
  indication. Check that the text scrolls and clears on idle or mode exit.
- [ ] Check **MODS → CWDEC**, Menu and CAT agree, CLAR restores **OFF**,
  **RECEIVE** reports unavailable, and **BOTH** shows send only. Power-cycle
  and verify only the chosen setting persists, not the text.
- [ ] With the load and meter still connected, test stock break-in at
  minimum power in an authorized band. Compare key-down/up behavior with
  the same stack without the decoder. Stop on unexpected TX, timing, or
  teardown. Check that SPOT and memory playback do not appear as live text.
- [ ] On a mixed Display Bus stack, confirm warnings and existing status
  text take priority over the decoder. When stacked with `dual-tx-meter`
  `1.2.0+` (MAIN + PANEL), verify CW break-in TX shows the compact secondary
  meter on the left and the last 10 CW characters on the right of Page 4
  with Page 5 softkeys untouched, RX expands back to the full 15-character
  ticker, and USB TX or `CW DECODE = OFF` keeps the full 96-column meter.
  Return the setting to **OFF** and verify rollback leaves the stock keying
  path and UI intact.
