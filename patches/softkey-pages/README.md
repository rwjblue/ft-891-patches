# `softkey-pages` — Two-Page Soft-Key Toggle (`[F]` + `[CLAR]`, MAIN `01-10`)

Addresses [#1](https://github.com/rwjblue/ft-891-patches/issues/1). Lets **`[F]` + `[CLAR]`** flip `[A]`/`[B]`/`[C]` between two independent soft-key pages (6 total front-panel soft keys) while leaving plain **`[CLAR]`** completely untouched for RIT/XIT (`05-18 CLAR SELECT`) and Menu default-reset.

## Status

- **Evidence:** `stock-binary` (MAIN `01-10` symbols, FRAM helpers `0x002736`/`0x002744`, live `soft_key_assignments` `0xff8cee`–`0xff8cf0`), `cpu` (host C99 unit tests + GNU `h8300-elf-run` H8SX CPU simulation + static disassembly audit passing).
- **Hardware bench status:** **Untested on a physical FT-891.** Follow [`bench-card.md`](bench-card.md) before relying on this patch or proposing it upstream to `fventuri/891flash`.

## Operator behavior

- **Flip soft-key page:** From the normal operating screen (no menu, popup, or list open), hold **`[F]`** and tap **`[CLAR]`**. After holding `[F]` for ~250 ms, the 4th bottom box (`CLA`, right above `[CLAR]`) flips to inverted **`PG2`** (on Page 0) or **`PG1`** (on Page 1) so you can see the target page before tapping `[CLAR]`.
  - On first boot, **Page 0** is seeded automatically from your current live `[A]`/`[B]`/`[C]` soft keys (so nothing is lost), and **Page 1** starts with `WDH`, `DNR`, `MON`.
  - Both on-screen labels and key actions update immediately, and the confirmation beep plays.
- **Customize either page:** Use the **stock `F-LIST` gesture** (short-tap `[F]`, highlight any function, long-hold `[A]`/`[B]`/`[C]`) while on Page 0 or Page 1. Whenever you flip pages, `softkey-pages` snapshots your live `[A]`/`[B]`/`[C]` into the departing page, loads the incoming page, and persists both pages to FRAM (`0x5807`–`0x580e`) as well as stock FRAM (`0x16e`, `0x170`).
- **Plain `[CLAR]` stays 100% stock:** RIT/XIT toggle on the operating screen and reset-to-default in Menu Edit mode are unaffected.

## Resource footprint & stackability

- **Requires:** [`key-bus`](../key-bus/README.md).
- **Conflicts:** `modekeys` (upstream [`ft891_modekeys`](https://github.com/fventuri/891flash/tree/main/patch-src/modekeys) also swaps `0xFF8CEE`–`0xFF8CF0` on mode changes).
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`idle-multi`](../idle-multi/README.md), and all other published `fventuri/891flash` patches (`bandupdown`, `voltmeter`, `ifshift_preserve`, `quickdial_fine`, `waitdefer`, `scope`).

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `f_chord[4]` (`0x40210`) + `f_preview[1]` (`0x40284`) — 2 × 4 B | Zero stock ROM hooks; leaves `press`/`short_release`/`long_hold`/`multi_press` on `[CLAR]` completely untouched. |
| MAIN flash cave | `0x40d00`–`0x40f17` (536 B) | Clear of `key-bus`, `menu-favorites`, `idle-multi`, `dual-tx-meter`, and all upstream `891flash` caves. |
| MAIN scratch RAM | `0xFF900c`–`0xFF9015` (10 B) | Follows `idle-multi` (`0xFF9006`–`0xFF900b`). |
| External SPI FRAM | `0x5807`–`0x580e` (8 B) | Magic `'P'` + active page + Page 0/1 `[A,B,C]`; follows `idle-multi` (`0x5804`–`0x5806`). |

## Tests and build

```sh
mise run check
mise -E h8 -E sim run verify-all softkey-pages
```
