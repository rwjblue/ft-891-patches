# CW and RTTY receive decoder: simulator prototype

[Issue #252](https://github.com/rwjblue/ft-891-patches/issues/252) asks for
text on the radio without a computer. The DSP can recognize tones and answer
a poll without changing its UART handler. **MAIN still needs to request those
replies, turn them into characters and send the line to PANEL.** A host C
model does the first two jobs in this experiment. It stops at 15 bytes of
text. There is no installable mod, radio test or change to a preset.

Use only the [December 2022 images](https://github.com/rwjblue/ft-891-firmware-study/blob/main/data/stock-2022-12.toml)
for simulation: MAIN 01-10, PANEL 01-01 and DSP 02-05 (CS4270). **Do not
downgrade a newer DSP**, including 02-06 or 02-08. The codec differs and
[recovery can require Yaesu](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).

## What runs today

The [acceptance test](../tests/acceptance/test-rx-decoder.ts) feeds synthetic
96 kHz third-IF samples into the native C674x emulator, not prerecorded key
states or text. Stock DSP code handles DMA, filtering, demodulation and the
poll. The [new detector](../tests/acceptance/rx-decoder/detector.s) runs on
the emulated CPU. The [host](../tests/acceptance/rx-decoder/probe.rs) gets
its decisions **only** from the UART transmit FIFO.

| DSP 02-05 run | IF stimulus | AF target | Stock line | With detector |
| --- | --- | --- | --- | --- |
| CW mode 2, width code 14 | 23,200 Hz keyed at 20 WPM | 700 Hz | blank | `A` |
| RTTY mode 8, width code 14 | 24,625 / 24,795 Hz, continuous phase | 2,125 / 2,295 Hz | blank | `RY` |

For each pair, the audio checksum matches stock over 1,701 output DMA
blocks. The test rejects interrupt or audio-frame overruns, EMIFA writes
and unexpected DVS state writes. These are short synthetic trials, not a
measurement of copy accuracy, tuning offsets on air or worst-case CPU load.
The IF frequencies describe test inputs, **not** dial frequencies.

- **Audio tap.** Replace the parallel call at `0x1180929c`, after DNF/DNR,
  with a call to the observer. It reads 48 floats via A4 every 4 ms (12 kHz)
  and tail-branches to `dsp_contour_run` at `0x11811e8c` with the original
  buffer and return link. Direct CPU trials stop at that entry in under
  1,500 cycles. They check the samples, link, callee saves, all 76 CW pitch
  settings on both mode paths, invalid pitch, weak and off-frequency tones,
  both RTTY modes, TX and an unrelated mode. No new ISR or stack space.
- **Tone decision.** For CW (DSP 2/7) use pitch command `0x42` in 10 Hz
  steps. For RTTY (3/8) use a fixed high-tone pair, 170 Hz apart. Goertzel
  power must exceed both 0.001 and 16 times frame energy (about two thirds
  of the energy for a clean sinusoid). Otherwise report quiet. This is a
  starting threshold, not adaptive noise tracking. RTTY picks the stronger
  qualifying tone. Nothing here decodes the operator's own keying.
- **Transport.** Leave S-meter, CW zero-beat (`0xa2`) and CTCSS alone.
  Poll `0xae` reads register `0x2e` at `0x11832068` via the
  [stock register bank](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/dsp.md).
  Its command write mask is clear; unmodified DSP returned zeros in both
  trials. This is a **candidate**, not a reserved protocol extension. The
  detector and poll handler run serially in the DSP foreground. TX and
  unsupported modes clear the pair if the tap runs; a stopped AF pipeline
  cannot clear stale data. MAIN must gate it independently.
- **Size.** One 768-byte section at `[0x11837000,0x11837300)` plus an
  8-byte section header gives 125,036 bytes solo. With
  [dsp-idle](../patches/dsp-idle/README.md) and the pinned scope patch,
  both tested orders give identical L2 and 129,124 bytes (1,948 below the
  two-sector ceiling). This checks composition, not simultaneous operation.
  The [fixture](../tests/acceptance/rx-decoder/fixture.toml) is checked
  against the allocation ledger but reserves nothing in the catalog.

### Wire contract and host model

Each reply is `[history, sequence]`. History holds four 2-bit decisions,
newest in bits 1:0: 0 quiet, 2 CW key-down or RTTY mark, 3 RTTY space.
Code 1 is invalid, so a valid first byte cannot be `0x06` (ACK), `0x15`
(NAK) or `0xc7` (DVS). The sequence advances once per observed frame,
modulo 256. The host polls every 8 ms (125 requests + 250 response bytes
per second). It establishes a baseline, ignores duplicates and consumes
1–4 new frames oldest first. A larger delta drops the partial character.
The 16 ms history is a hard limit: measure actual service gaps, not just
average throughput. A receiver must expire stalled sessions well before
sequence wrap at 1.024 seconds. Never play back history from before enable.

The [consumer](../tests/acceptance/rx-decoder/decoder.h) keeps a space-padded
15-character window. CW starts with a supplied speed (10–35 WPM, default
20), debounces edges, tracks small timing changes and uses a binary Morse
tree. It does not acquire an arbitrary sending speed. RTTY (45.45 baud)
starts in letters, locks to a mark-to-space edge and samples bit centers
every 22 ms rather than rounding every bit to five or six frames. It checks start, five LSB-first
ITA2 bits and the first stop center; the sender supplies 1.5 stop bits.
FIGS/LTRS change alphabet and CR/LF separate words. An uncertain data bit
or bad stop discards the character.

## Next implementation: MAIN 01-10 and stock PANEL 01-01

**Start with an instrumented simulator subscriber, not a flash build.**
The following are proposed integration points, not exercised by the DSP
experiment. Keep #252 open through the operator and bench gates.

1. **Prove the link first.** The [MAIN sender](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/main-architecture.md)
   recognizes only `0xa1/0xa2/0xa5/0xf0` as one-byte queries. Enqueuing
   `0xae` normally would send **three** bytes and await an ACK. Explore a
   wrapper at `0x1ef52` that calls `dsp_tx_dequeue_and_send` first, then
   issues at most one due poll only on an idle, ready link with no stock
   queue, retry, ACK, partial pair, active DVS, scope transfer or TX. Never
   busy-wait. Use a distinct expected-reply state and handle the complete
   pair at the `0x203bc` call to `dsp_rx_dispatch`. Chain everything else,
   especially [asynchronous DVS](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/main-dsp-protocol.md#dvs-notifications-on-main).
   Publish a bounded mailbox in the ISR; consume it in foreground. Do not
   take scope's `0x1ef56` or `0x2031e` hooks. Disable coexistence until
   arbitration is demonstrated. Timeout must not retry a previous stock
   command, mistake a late sequence byte for NAK or strand the link busy.
2. **Reuse the [CW send controls](../patches/cw-decode/README.md).** Menu 19-10 defaults to
   OFF. Poll for CW only in RECEIVE or BOTH, never in OFF or SEND. Keep
   the existing CWDEC grid shortcut and saved direction. Don't register
   a second tool or lifecycle subscriber at `0x49000` or `0x48210`. Start
   with a 20 WPM receive seed; never change keyer speed. Keep RTTY a
   separate opt-in, limited to the tested pair until both sidebands, RX
   polarity and other tone settings are mapped.
   Clear RX text and framing on retune, pitch or mode change. Stop on
   TX/PTT, tune, DVS, cancellation or link loss. Recheck the live RX guards
   at use, not just on the [lifecycle tick](../patches/lifecycle-bus/README.md).
3. **Share the row.** Feed the existing [display-bus](../patches/display-bus/README.md)
   callback at `0x4430c`. Keep separate send and receive framing state. In
   BOTH, prioritize local keying even with break-in off. Keep the RX
   unavailable notices until the DSP link is verified. Set payload byte 36
   bit 0 and replace only bytes 41–55 in completed operating frames.
   Yield to CLAR/XIT, text or alpha tags, split, warnings, Profiles, Shift
   MULTI previews and other overlays. On exit leave the next stock frame
   alone; don't restore a cached row. No [PANEL](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/panel.md)
   firmware change is expected.

### Acceptance gates

- [ ] Run all three emulated processors. Decode a callsign, a repeated
  character and a figures exchange from IF to the PANEL row. Confirm no
  new UART traffic in OFF or SEND, no stale RX text with stock DSP, and normal
  meter, zero-beat, keyer, CAT, DVS, scope, watchdog and TX behavior.
- [ ] Inject delayed, missing and reordered replies, an intervening DVS
  pair, one-byte timeouts and sequence wrap. Measure maximum poll gap
  under tuning and menu load. If foreground service routinely misses four
  frames, move symbol timing to DSP and poll completed characters instead.
- [ ] Test noise alone, adjacent carriers, fading, detuning, different
  widths, DNR/DNF, both sidebands and reversed polarity. Record false
  characters and copy errors against known text before choosing thresholds.
- [ ] Keep DSP opt-in and outside Recommended. No physical trial until
  [DSP recovery and bench work](https://github.com/rwjblue/ft-891-patches/issues/228)
  on matching 02-05 hardware is established and a separate bench card exists.

## Reproduce

```sh
mise run check
mise -E h8 run test-acceptance --zip "$STOCK_ZIP" --study-dir "$STUDY" \
  --flash-dir "$FLASH" -j 1 rx_decoder
```

The first command runs the assembler, hazard, allocation, coefficient and
[host framing tests](../tests/acceptance/rx-decoder/test_host.c) offline.
For the second, use a [study checkout](https://github.com/rwjblue/ft-891-firmware-study)
with the native C674x board emulator and the [pinned community patches](../README.md#include-the-community-patches).
Keep stock and temporary images outside all checkouts. Both acceptance tests
must run; missing DSP inputs or scope support can result in skips.
