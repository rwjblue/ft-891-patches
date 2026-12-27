# Smart CW Break-In Delay (`smart-cw-bkin`)

**Version 0.2.0: simulator tested only. No physical radio evidence.**

Unifies speed-tracking CW semi-break-in delay directly into stock **Menu `07-09 CW BK-IN DELAY`** (CAT `EX0709`) with six dit-length `AUTO` presets ahead of stock `30msec`–`3000msec` fixed delays ([#336](https://github.com/rwjblue/ft-891-patches/issues/336)). Standalone `MAIN 01-10` mod (`0 B` extra FRAM, `3 B` volatile RAM, no `menu-bus` or other dependencies; `PANEL` and `DSP` untouched). Replaces `cw-hang` (`aliases = ["cw-hang"]`).

![Menu 07-09 CW BK-IN DELAY displaying A8d 480ms at 20 WPM](../../docs/screenshots/smart-cw-bkin.png)

<!-- menu-settings:start -->

## Menu Settings

### Stock Menu `07-09` — `CW BK-IN DELAY` (CAT `EX0709`)

Adds six speed-tracking AUTO dit-length presets (4d–21d, clamped 120–1500 ms, displaying live ms at current WPM) ahead of stock 30msec–3000msec fixed delays for live electronic-keyer paddles in simplex CW/CW-R.

- **Kind:** `enum` · **Default:** `AUTO 8d`

| Value | Label | Description |
| :---: | --- | --- |
| `0004` | `AUTO 4d` | 4 dit lengths (snappy contest, > 3-dit letter gap; clamped 120–1500 ms). |
| `0007` | `AUTO 7d` | 7 dit lengths (1 word space; clamped 120–1500 ms). |
| `0008` | `AUTO 8d` | 8 dit lengths (1 dit longer than a 7-dit word pause; default; clamped 120–1500 ms). |
| `0010` | `AUTO 10d` | 10 dit lengths (~1.5 word spaces; clamped 120–1500 ms). |
| `0014` | `AUTO 14d` | 14 dit lengths (2 word spaces; clamped 120–1500 ms). |
| `0021` | `AUTO 21d` | 21 dit lengths (3 word spaces; clamped 120–1500 ms). |
| `0030..3000` | `30msec..3000msec` | Fixed break-in delay in 10 ms steps (stock range; also selected by CAT SDxxxx;). |

<!-- menu-settings:end -->

## Controls and live display

Scroll **Menu `07-09 CW BK-IN DELAY`** in monotonic ascending order (non-wrapping):

`AUTO 4d` ↔ `AUTO 7d` ↔ **`AUTO 8d`** *(default)* ↔ `AUTO 10d` ↔ `AUTO 14d` ↔ `AUTO 21d` ↔ `30msec` ↔ `40msec` ↔ … ↔ `3000msec`

While an `AUTO` preset is selected, Menu `07-09` displays **both** the dit count and the live computed delay at your current `SPD` / `KS` keyer speed inside the 10-character PANEL value column — for example `A8d 480ms` at 20 WPM, `A10d 600ms` at 20 WPM, or `A14d1500ms` at 10 WPM.

Delay formula for proven live electronic-keyer paddle episodes:

`clamp(N × floor(1200 / WPM), 120, 1500)` ms

- **120 ms floor:** prevents mechanical T/R relay chatter on `AUTO 4d` above 40 WPM.
- **1,500 ms ceiling:** caps slow-speed presets (for example `AUTO 21d` at 15 WPM or `AUTO 8d` at 4–6 WPM).

| Preset | `EX0709` | 15 WPM | 20 WPM | 30 WPM | 45 WPM | 60 WPM |
| --- | :---: | ---: | ---: | ---: | ---: | ---: |
| `AUTO 4d` | `0004` | `320 ms` | `240 ms` | `160 ms` | `120 ms` | `120 ms` |
| `AUTO 7d` | `0007` | `560 ms` | `420 ms` | `280 ms` | `182 ms` | `140 ms` |
| **`AUTO 8d`** *(default)* | `0008` | `640 ms` | `480 ms` | `320 ms` | `208 ms` | `160 ms` |
| `AUTO 10d` | `0010` | `800 ms` | `600 ms` | `400 ms` | `260 ms` | `200 ms` |
| `AUTO 14d` | `0014` | `1120 ms` | `840 ms` | `560 ms` | `364 ms` | `280 ms` |
| `AUTO 21d` | `0021` | `1500 ms` | `1260 ms` | `840 ms` | `546 ms` | `420 ms` |

- **`[CLAR]` reset and default indicator:** both agree on `AUTO 8d` (and restore the underlying fixed fallback to `200 ms`).
- **CAT `EX0709`:** reads and writes `EX07090004;`, `0007;`, `0008;`, `0010;`, `0014;`, `0021;` for `AUTO` presets and stock `EX07090030;`–`EX07093000;` (multiples of 10) for `FIXED`. Invalid codes return `?;`.
- **CAT `SD` compatibility:** `SD;` always returns a valid `SD0030;`–`SD3000;` value so Hamlib, flrig, N1MM+, and WSJT-X never break. Writing `SDxxxx;` (`0030`–`3000`) switches Menu `07-09` to `FIXED` and persists the change to FRAM; invalid `SD` writes return `?;` without leaving `AUTO`.
- **Operating Profiles & factory reset:** because the 3-bit mode lives inside the stock 200-byte menu block (`0xff8d6b` / FRAM `0x01eb`), [Profiles](../profiles/README.md) save and recall your `07-09` preset automatically, and stock factory reset lands cleanly on `AUTO 8d`.
- **Rollback safety:** `cw_bkin_delay_setting_ms` (`0xff8dfc`) always holds a valid `30..3000` ms value (`200 ms` on fresh flash, `[CLAR]` reset, or stepping down from `30msec` into `AUTO 21d`). Rolling back to stock firmware lands on a safe fixed delay and preserves Menu `07-13 QSK DELAY TIME` untouched.

## Eligibility and exclusions

`AUTO` applies **only** when all of the following hold for a TX episode:

- Simplex **CW** or **CW-R** (SPLIT off)
- Break-In ON (`BI1`) and `07-08 CW BK-IN TYPE` set to **SEMI**
- `07-12 PC KEYING` set to **OFF**
- Electronic keyer enabled (`KR1`) with `04-01 KEYER TYPE` set to `ELEKEY-A`, `ELEKEY-B`, `ELEKEY-Y`, or `ACS`
- Synced speed `active_cw_speed_wpm` in `4..60` WPM
- The episode started from a physical paddle contact on the idle electronic keyer with no competing TX source

Straight keys, `BUG`, CW memories/beacon (including CAT `KY`), PC keying, CW SPOT, SSB CW AUTO, MIC/DATA PTT, TX-REQ, MOX, CAT TX, ATAS, external tuners, Quick Tune, SWR Sweep, and Full QSK stay on the stock path (using the preserved valid fixed delay in `0xff8dfc`). Any competing source overlap during an episode latches a veto back to the fixed delay through rekey until the radio returns to clean RX. Changing speed never resizes a hang countdown already running.

## Technical details

- **Storage (0 B extra FRAM):** unused bits `2..0` of stock `menu_cw_qsk_delay` (`0xff8d6b`, FRAM `0x01eb`; stock Menu `07-13` uses only bits `7..6` and preserves bits `5..0` on every write): `0` = `AUTO 8d` (default), `1` = `AUTO 4d`, `2` = `AUTO 7d`, `3` = `AUTO 10d`, `4` = `AUTO 14d`, `5` = `AUTO 21d`, `6` = `FIXED`, `7` = reserved (`AUTO 8d`).
- **Menu `07-09` jump-table pointers (MAIN `01-10`):** `0x00ff46` (`inc`), `0x010b30` (`dec`), `0x011686` (`is_default`), `0x0120da` (`reset_default`), `0x012aec` (`format_value`), `0x015b8c` (`cat_ex_write`), `0x017124` (`cat_ex_read`).
- **CAT `SD` pointer:** `0x019534` (`cat_cmd_sd`).
- **Sequencer / keyer hooks:** `0x02a90e` (`cw_paddle_keyer_task`), `0x02e674` (`tx_poll_tx_req`), `0x02ea7c` (`cw_get_bkin_delay` call in `tx_rx_sequencer_task`).
- **Allocations:** MAIN cave at `0x56000`, `3 B` volatile RAM (`0xff9660..0xff9663`), `0 B` extra FRAM (declared write access to stock FRAM `0x01eb` on `SDxxxx;` -> `FIXED`).

## Reproduce

```sh
mise -E h8 run verify-all smart-cw-bkin
mise -E h8 run test-acceptance --assert-contracts smart-cw-bkin
```

See [bench-card.md](bench-card.md) for unperformed physical radio checks.
