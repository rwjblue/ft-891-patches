# CW Auto Hang Delay (`cw-hang`)

**Version 0.1.0: simulator tested only. No physical radio evidence.**

Let CW semi-break-in delay follow your electronic keyer speed automatically
without editing Menu `07-09` whenever you adjust `SPD` / `KS`
([#336](https://github.com/rwjblue/ft-891-patches/issues/336)). Standalone
MAIN `01-10` mod requiring `menu-bus`. No PANEL, DSP, or Lifecycle Bus changes.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-16` — `CW HANG` (CAT `EX1916`)

CW semi-break-in hang mode for live electronic-keyer paddles in simplex CW/CW-R.

- **Kind:** `enum` · **Default:** `FIXED` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `FIXED` | Use the stock 07-09 CW BK-IN DELAY setting (default). |
| `1` | `AUTO` | Scale semi-break-in hang to 8 dit times (max 1500 ms) for live paddles. |

<!-- menu-settings:end -->

## Controls

Choose **Menu 19-16 → CW HANG** (`EX19160;` = `FIXED`, `EX19161;` = `AUTO`). In `AUTO`, semi-break-in hang scales to `min(1500, 8 × floor(1200 / WPM))` ms for proven live electronic-keyer paddle episodes.

Examples in `AUTO`: **1,500 ms** at 4–6 WPM, **800 ms** at 12 WPM, **480 ms** at
20 WPM, **320 ms** at 30 WPM, and **160 ms** at 60 WPM.

- `CLAR` in edit mode restores `FIXED`.
- CAT `EX1916;` reads the current mode; writes during TX or pending keying are
  ignored so clients can read back to confirm.
- Stock `07-09`, CAT `SD`, CAT `EX0709`, and Profiles continue to read, write,
  and recall the stock fixed delay unchanged.
- Standard Menu Bus shortcuts (`A`/`B`/`C`, `F + A/B/C`, `F + MULTI`) work
  automatically when installed.

## Eligibility and exclusions

`AUTO` applies **only** when all of the following hold for a TX episode:

- Simplex **CW** or **CW-R** (SPLIT off)
- Break-In ON (`BI1`) and `07-08 CW BK-IN TYPE` set to **SEMI**
- `07-12 PC KEYING` set to **OFF**
- Electronic keyer enabled (`KR1`) with `04-01 KEYER TYPE` set to `ELEKEY-A`,
  `ELEKEY-B`, `ELEKEY-Y`, or `ACS`
- Synced speed `active_cw_speed_wpm` in `4..60` WPM
- The episode started from a physical paddle contact on the idle electronic
  keyer with no competing TX source

Straight keys, `BUG`, CW memories/beacon (including CAT `KY`), PC keying, CW
SPOT, SSB CW AUTO, MIC/DATA PTT, TX-REQ, MOX, CAT TX, ATAS, external tuners,
Quick Tune, SWR Sweep, and Full QSK remain on the stock path. Any competing
source overlap during an episode latches a veto back to `FIXED` through rekey
until the radio returns to clean RX. Changing speed never resizes a hang
countdown already running.

## Technical details

- **Hooks (MAIN `01-10`):**
  - `0x02a90e` (`cw_paddle_keyer_task`): observes playback and competing sources
    before stock can clear them, then qualifies an idle-to-first-element live
    paddle start.
  - `0x02e674` (`tx_poll_tx_req`): latches competing TX sources (including
    optional `tx-bus` status), resets ownership only at clean RX, and loads the
    FRAM preference once on the first quiet RX pass.
  - `0x02ea7c` (`cw_get_bkin_delay` call in `tx_rx_sequencer_task`): returns the
    speed-scaled delay in `r0` for proven eligible episodes, or tail-calls stock
    `cw_get_bkin_delay` without touching FRAM.
- **Allocations:** MAIN cave at `0x56000`, 8 B RAM (`0xff9660..0xff9668`),
  4 B FRAM (`0x5ec4..0x5ec8`), Menu Bus slot 15 (`0x5103c`, Menu `19-16`).

## Reproduce

```sh
mise -E h8 run verify-all cw-hang
mise -E h8 run test-acceptance --assert-contracts cw-hang
```

See [bench-card.md](bench-card.md) for unperformed physical radio checks.
