# Hybrid Per-Mode & Two-Page Soft Keys (`softkey-pages`)

Combines **per-mode Page 1 soft keys** (separate `[A]`/`[B]`/`[C]` banks for **SSB**, **CW**, **DATA/RTTY**, and **FM/AM** that switch automatically when operating mode changes) with a **universal Page 2** toggled via **`[F]` + `[CLAR]`** — **15 customizable plain soft-key slots** total, while leaving plain **`[CLAR]`** available on the operating screen for RIT/XIT (`05-18 CLAR SELECT`) and Menu default-reset.

![FT-891 160x48 LCD mockup showing Page 1 soft keys, holding [F] to preview PG2 above [CLAR], and the toggled Page 2 soft keys WDH DNR MON](../../docs/mockups/softkey-pages.png)

*Original 0.1 mockup. The red highlights are for illustration. Version 0.2+ shows the current page (`P1`/`P2`) on the left, and version 2.0 switches Page 1 automatically by operating mode class.*

> **Simulator-tested (`cpu`).** Version 2.1 (hybrid per-mode Page 1 + universal Page 2 from [#133](https://github.com/rwjblue/ft-891-patches/issues/133), plus `TOOL:PWR` `0xa5` registration and `16-01` → `HSP` mnemonic from [#183](https://github.com/rwjblue/ft-891-patches/issues/183)) is verified in H8SX unit/CPU simulation and full dual-MCU RadioSim only. Earlier partial radio checks on [2026-12-12](../../docs/bench-2026-12-12.md) covered 0.1–0.3 single-page toggling only and do not qualify 2.x. See the [open bench checks](bench-card.md).

## How to use it

- **Per-mode Page 1 (`P1`):** Page 1 automatically tracks four operating mode classes whenever you change mode (front panel, `mode-select`, band hop, `[A/B]` VFO swap, or CAT `MD`):
  - **SSB:** LSB / USB
  - **CW:** CW-U / CW-L
  - **DATA:** DATA-L / DATA-U / RTTY-L / RTTY-U
  - **FM:** FM / AM
  - Mode-driven swaps are blocked during TX and CW keying so soft keys never shift mid-transmission.
- **Universal Page 2 (`P2`):** From the normal receive operating screen (no menu, pop-up, or list open), **hold `[F]`** and **tap `[CLAR]`** to toggle between your current mode's Page 1 and the shared Page 2.
  - While you are on **Page 2**, changing modes keeps Page 2 active — flipping back to Page 1 later loads the *new* mode's Page 1 bank.
  - Look for **`P1`** or **`P2`** on the left of the normal RX screen, usually just above the soft keys. Holding `[F]` for ~250 ms previews inverted **`PG2`** (on Page 1) or **`PG1`** (on Page 2) above `[CLAR]`.
- **First-boot defaults & non-destructive migration:**
  - **Upgrading from `softkey-pages` 1.x:** Automatically imports your existing Page 1 (replicated to all 4 mode classes), Page 2, active page, and Menu/MODS shortcuts from FRAM `0x5807` / `0x5B80` into RAM on first boot without overwriting legacy FRAM.
  - **Upgrading from upstream `ft891_modekeys` 1.0:** Automatically imports your four per-mode banks from FRAM `0x5600` (with Page 2 defaulting to **`SPL`**, **`SCP`**, and **`MODS`** when Function Pages is installed with at least one tool, or **`NAR`** otherwise) without overwriting `0x5600`.
  - **Fresh stock radio:** Seeds per-mode Page 1 defaults (**SSB:** `WDH`/`SFT`/`DNF`, **CW:** `SPD`/`ZIN`/`APF`, **DATA/RTTY:** `ATT`/`MTR`/`SFT`, **FM/AM:** `RPT`/`T/D`/`TNE`) and universal Page 2 (`SPL`/`SCP`/`MODS`, falling back to `NAR` without Function Pages).
  - Nothing is written to the new FRAM block (`0x5BA0`–`0x5BEF`) until your first page flip, mode-bank swap, or binding change.
- **Set or restore an F-LIST key:** Use the normal stock **`F-LIST`** gesture (short-tap `[F]`, highlight any function, long-hold `[A]`, `[B]`, or `[C]`) on whichever mode/page is active.
- **Assign MODS or a tool (simulator only):** On [MODS](../function-pages/README.md#assign-mods-or-a-tool-to-any-hotkey), highlight any installed tool (**QTUNE**, **SWEEP**, **PROFL**, **PLOT**, **PWR**, or **CWDEC**) and hold a letter. To bind the page instead, tap **CLAR** first. Check the bank (`SSB`, `CW`, `DAT`, `FM`, or `P2`) and `SAVED` or `DENY` in the heading (requires Function Pages 1.1+ for direct picker/preview launch and `SKA2` per-mode banners). A fresh press on RX can transmit immediately for QTUNE or start a single pass for SWEEP, open the picker/preview for PROFL/PLOT, toggle CWDEC, open live RX power for PWR, or open the grid for MODS. Per the repo's [hotkey-binding policy](../../AGENTS.md#hotkey-binding-policy), plain `A`/`B`/`C` supports all 43 stock `F-LIST` functions (including momentary `MOX`/`TXW`/`ATAS`), all numbered Menu `01-01`–`18-03` and `19-xx` items, and every installed `MODS` action.
- **Elsewhere:** Quick-tapping `[CLAR]` still toggles RIT/XIT on the operating screen, and pressing `[CLAR]` while editing a Menu item still resets it to default.

### Example: plain A for HF PWR, Shift A for KEYER TYPE

1. In RX, switch to the mode bank (e.g., **SSB** on **P1**) or **P2**. Hold F for two seconds to open Menu. Highlight **16-03 HF PWR** without entering edit mode. A brief bank hint (`SSB: A B C`, `CW:  A B C`, `DAT: A B C`, `FM:  A B C`, or `P2:  A B C`) replaces the group name once per visit.
2. **Tap A briefly.** Check `SSB A?A=OK` (or `P2  A?A=OK`) in the header. The row number, name and value stay visible. Nothing is saved yet. Changing rows or waiting about 2.5 seconds cancels. Another letter asks about that key instead.
3. **Tap A again** while that question is visible. Look for `SSB A DONE` (or `P2  A DONE`). Give the prompt at least a quarter second; don't double-click or hold. Leave Menu with F. A now reads **HFP** in that bank. Repeat for any of the 15 slots.
4. **Tap A on RX.** With [`menu-favorites`](../menu-favorites/README.md), check the named watt setting, then turn MULTI. Each change saves; press MULTI or F to dismiss. This edits the bound HF or 50 MHz setting (`16-01`–`16-06`), not necessarily the current band or mode. `04-01` and `11-07` also show live choices (keyer type and global SSB BFO). Other rows, or any row without the live handler, open highlighted. No action or setting change just from assigning or recalling a numbered item.
5. **F + A** is still the shared favorite (default `KEY`). **Holding** A on a Menu row for about one second changes that Shift favorite when installed, not plain A. **F + CLAR** switches to P2, where A is still `WDH` by default.

To undo a numbered key, open F-LIST on that mode/page and hold the same key on the desired function. Even reassigning the original function removes the numbered shortcut. See the [mnemonics](../menu-favorites/menu-abbreviations.md). No `menu-favorites` dependency is required to assign keys or open rows.

### Configure per-mode P1 and universal P2 over CAT

Use **Soft-key pages 2.0** with **[Menu Favorites 1.9](../menu-favorites/README.md#changing-a-favorite-over-cat)**,
Key Bus and Display Bus, built together from stock MAIN. Simulator only.
The panel still works without Favorites, but there's no FK handler then.
Discover the layout on every connection; never guess from a build code or from the current labels.

On idle receive with no keys held, popups or TX Watch, use an exclusive
connection. Require `AI;` → `AI0;`. Send one command at a time. Hybrid 2.0
publishes **`MODEKEYS,FFF`** (the 12 per-mode Page 1 slots `SSBA`..`FMC`) and
**`PAGES,038`** (bits 3..5 = universal Page 2 slots `P2A`..`P2C`; `P1A`..`P1C`
return `FK01E,SLOT;`). All 15 slots accept stock F-LIST functions, numbered
Menu items, and eligible MODS actions without switching mode or page. For
example, replace **P2C** with **16-03 HF PWR** and **CW B** with **WDH** while
receiving SSB on P1:

| Request | Reply |
| --- | --- |
| `FK01C,00;` | `FK01C,00,FAV,007,01;` |
| `FK01C,01;` | `FK01C,01,MODEKEYS,FFF,02;` |
| `FK01C,02;` | `FK01C,02,PAGES,038,03;` |
| `FK01C,03;` | `FK01C,03,END;` |
| `FK01Q,MODEKEYS,CWB,FUNC:10;` | `FK01Q,MODEKEYS,CWB,FUNC:10,Y;` |
| **After confirmation:** `FK01W,MODEKEYS,CWB,FUNC:10;` | `FK01V,MODEKEYS,CWB,FUNC:10;` |
| `FK01Q,PAGES,P2C,MENU:1603;` | `FK01Q,PAGES,P2C,MENU:1603,Y;` |
| `FK01R,PAGES,P2C;` | `FK01V,PAGES,P2C,FUNC:03;` |
| **After confirmation:** `FK01W,PAGES,P2C,MENU:1603;` | `FK01V,PAGES,P2C,MENU:1603;` |
| `FK01R,PAGES,P2C;` | `FK01V,PAGES,P2C,MENU:1603;` |

The active mode, active page, power settings and F+C stay put. Switch to CW to
see WDH or to P2 to see HFP. Skip unchanged writes. Stop on errors, timeouts or
unexpected replies. After an uncertain write, rediscover and read again, **don't
retry** or assume a rollback.

- `MODEKEYS,FFF` covers `SSBA..SSBC`, `CWA..CWC`, `DATAA..DATAC`, `FMA..FMC`
  (slots `0..11`). `PAGES,038` covers `P2A..P2C` (slots `12..14`). Choose any of
  the [159 Menu items, 43 F-LIST functions](https://github.com/rwjblue/ft-891-firmware-study/blob/79f901ae7c87b73ec0769c35ed4bae41cf5d0cc8/docs/configuration-presets.md#actions),
  or installed eligible MODS actions.
- Read an existing MODS shortcut by permanent ID, even if the tool is now
  unavailable (`N/A`). A known ID on read isn't permission to assign it.
- An unknown or damaged `M` record returns `SAVE` on read, not the hidden
  function. Stop a preset apply there. A deliberate replacement with a valid
  Menu or function can still clear it. For an invalid `K`, both the panel
  and FK fall back to the stock function. Reads never repair FRAM.

### Assign MODS and tools over CAT

With [Function Pages 0.6](../function-pages/README.md) and at least one
installed tool, use `A` on any `MODEKEYS` (`SSBA`..`FMC`) or `PAGES` (`P2A`..`P2C`)
slot to see dynamic choices. For example, with Quick Tune and Profiles:

| Request | Reply |
| --- | --- |
| `FK01A,PAGES,P2B,000;` | `FK01A,PAGES,P2B,000,PAGE:MODS,Y,001;` |
| `FK01A,PAGES,P2B,001;` | `FK01A,PAGES,P2B,001,TOOL:QTUNE,Y,002;` |
| `FK01A,PAGES,P2B,002;` | `FK01A,PAGES,P2B,002,TOOL:PROFL,Y,003;` |
| `FK01A,PAGES,P2B,003;` | `FK01A,PAGES,P2B,003,END;` |
| `FK01Q,MODEKEYS,SSBA,PAGE:MODS;` | `FK01Q,MODEKEYS,SSBA,PAGE:MODS,Y;` |
| **After confirmation:** `FK01W,MODEKEYS,SSBA,PAGE:MODS;` | `FK01V,MODEKEYS,SSBA,PAGE:MODS;` |
| `FK01R,MODEKEYS,SSBA;` | `FK01V,MODEKEYS,SSBA,PAGE:MODS;` |

Start at `000` and follow each next cursor to `END`. Never infer the ID from
its position or display label. **`Y` means assignable, not safe to run.**
`PAGE:MODS` opens the grid only. A fresh press of an assigned `TOOL:QTUNE`
can transmit immediately; `TOOL:SWEEP` can request a sweep. `TOOL:PROFL`,
`TOOL:PLOT`, and `TOOL:CWDEC` also appear with `Y` when installed (launching
their picker, preview, or toggle directly). Browsing and assigning don't open
anything, run a tool or change the hidden function. The panel and CAT share
one shortcut per letter and page. Shift favorites and Shift MULTI stay separate
(and support the same `MODS` actions independently via Menu Favorites 1.14+ and
Shift MULTI 0.8+, even without Soft-key pages).

With older Favorites or page owners that offer only stock `PAGES` assignments,
no compatible grid or no tools, `A` ends at `000`. `Q` returns `N` and `W`
returns `VALUE` for unavailable actions, **even if already saved**. A legacy
tool without an ID can populate MODS without appearing as a separate choice.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md).
- Page changes are blocked during TX, even if `[F]` was pressed in RX. A page change closes any active DSP auxiliary bar.
- **Conflicts:** `modekeys` (upstream [`ft891_modekeys`](https://github.com/fventuri/891flash/tree/main/patch-src/modekeys) also swaps `0xFF8CEE`–`0xFF8CF0` automatically on mode changes).
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`shift-multi`](../shift-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### How it works

Two `key-bus` slots handle switching and preview. A third handles plain keys and confirmation. A main-loop mode-task hook handles immediate per-mode Page 1 switching, and a MAIN display hook identifies the active page:

- At `0x0015EE` (replacing the stock call to `task_mode_change` at `0x02935A`, which is why this patch conflicts with upstream `ft891_modekeys`), call `task_mode_change` first, then poll the operating mode class (`0` = SSB, `1` = CW, `2` = DATA/RTTY, `3` = FM/AM). When on RX (outside TX/CW keying) and `active_page == 0`, changing mode class snapshots live `soft_key_assignments` into the departing class, loads the incoming class into `0xFF8CEE`–`0xFF8CF0`, and persists to FRAM. When on Page 2 (`active_page == 1`), `skp_class` updates silently without touching live keys.
- At `0x022F42`, call the stock label formatter first. For normal RX frames (`0x20`, scope off), scan the [left status slots](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/panel.md) at payload offsets 72 down to 56. Write the two-character badge (`P1`/`P2`) only where the visibility bit is clear. Leave the four key labels, right column and overlay fields alone.
- On first load after boot, read FRAM `0x5BA0`–`0x5BEF` (80 B: magic `'H'`, `active_page`, 15 stock function IDs, 3 pad bytes, and 15 × 4 B override records). If `'H'` is absent, migrate read-only into RAM from legacy `softkey-pages 1.x` (`0x5807` + `0x5B80`) or upstream `modekeys 1.0` (`0x5600`), or seed the curated per-mode Page 1 banks (`WDH`/`SFT`/`DNF`, `SPD`/`ZIN`/`APF`, `ATT`/`MTR`/`SFT`, `RPT`/`T/D`/`TNE`) plus `SPL`/`SCP`/`MODS` (fallback `NAR` when `FPA1` is absent) for Page 2. Legacy FRAM regions are never written.
- On each `[F]` + `[CLAR]` chord, snapshot live `soft_key_assignments` into the departing bank (current mode class if P1, or P2), flip `active_page ^= 1`, load the incoming bank into `0xFF8CEE`–`0xFF8CF0`, flush FRAM `0x5BA0`–`0x5BEF`, and call stock `fram_save_setting_16e` (`0x002736`) and `fram_save_setting_170` (`0x002744`).
- During `[F]`-hold preview (`≥ 250 ms`), `f_preview[1]` rewrites the 4th soft-key box (`payload + 118..123`) to inverted `"PG2"` or `"PG1"`.
- Numbered Menu (`'K'`), Menu Bus 19-xx (`'B'`), and MODS (`'M'`) overrides use fifteen separate four-byte records at `0x5BB4 + 4 × slot` (`0..2` SSB, `3..5` CW, `6..8` DATA, `9..11` FM, `12..14` P2). Each holds `'K'`/`'B'`/`'M'`, slot (0–14), code (stock menu index, physical `menu-bus` slot `0..95`, or MODS code) and bytewise complement. Invalid `'K'` records leave the stock key alone; damaged or unavailable `'B'`/`'M'` records display `N/A` and remain inert.
- Menu 19-xx shortcuts require [`menu-bus`](../menu-bus/README.md) (`MBH1` at `0x51184`) at runtime only (`softkey-pages` remains independently installable without `menu-bus`). Installed Menu 19 slots display plain `19-XX` and recall via optional `FMB1` (`0x43FE4`/`0x43FE8`) when `menu-favorites` ≥ 1.13 is present (live overlay for editable items, Menu browse for `READ_ONLY` items) or open Menu browse directly on the item's live index otherwise. Long-holding `[A]`/`[B]`/`[C]` on a Menu 19-xx row passes through to `menu-favorites`.
- Optional CAT FK v1 Menu 19 writes use **`FKB1`** (`0x46208`) + 4-byte trampoline `0x4620C` (`fk_pages_menubus_binding`).

### FK owner and persistence

The [v1 handler](../menu-favorites/fk.s) owns framing, discovery, eligibility,
errors and the idle-RX gate. For hybrid 2.0 it requires **`FKH1`** at `0x461FC`,
the preceding `_skp_f_chord` pointer (`0x461F8`) matching Key Bus F+CLAR, and
the `_skp_mode_poll` pointer (`0x461F4`) matching the `JSR` target at `0x0015EE`.

Fixed 8-byte jump table at `0x46200` ([`fk-entry.s`](fk-entry.s)):
- `0x46200` (`fk_pages_binding`): R1L names slot `0..14` (`0..11` `MODEKEYS`, `12..14` `PAGES P2`) and R1H holds the Menu index, `0xC0` plus function ID, or `0xFF` for read. R0L returns the effective encoding, `0xA0` with an ID suffix in ER2, `0xFE` busy or `0xFF` uncertain.
- `0x46204` (`fk_hybrid_stable`): returns Z clear iff RAM is loaded and `skp_class` agrees with the current operating mode class (Z set returns `BUSY` during a pending mode transition).

[Dynamic lookup](fk-actions.s) additionally requires `FKA1` at `0x46BFC`
with matching `_skp_f_chord` at `0x46BF8`. Entry `0x46C00` handles `A` and
checks exact typed IDs on `Q` and **every** `W` across all 15 slots.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `f_chord[4]` (`0x40210`) + `f_preview[1]` (`0x40284`) + `modal_key[3]` (`0x402AC`) — 3 × 4 B | Operating-screen CLAR stays stock. |
| MAIN hooks | `0x0015EE`, `0x022F42`, `0x022284`, `0x022402`, `0x02A93C`, `0x0055E2`, `0x005656`, `0x005684` | Mode-task hook (`0x0015EE`), badge, labels, Menu header, timer and stock assignment saves. |
| MAIN flash cave | `0x45000`–`0x45328`, `0x45DFC`–`0x45F39`, `0x461F4`–`0x46207`, `0x46BF4`–`0x46D9B`, `0x46E00`–`0x473BD`, `0x47400`–`0x47C07` (5069 B code/tables + 12 B markers + 16 B owner pointers) | High erased arena. |
| MAIN scratch RAM | `0xFF8F94`–`0xFF8FEF` (92 B) | Unified hybrid bank cache, 15 override records, mode class and prompt state. |
| External SPI FRAM | `0x5BA0`–`0x5BEF` (80 B active) + `0x5807`–`0x580E` / `0x5B80`–`0x5B97` (32 B legacy read-only migration reserve) | Hybrid header, 5 × 3 stock banks and 15 Menu/MODS override records. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all softkey-pages` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).

For the paired provider run `mise -E h8 run verify-all menu-favorites softkey-pages`
and, with private inputs, `mise -E h8 run test-acceptance softkey-pages menu-favorites function-pages -k test_fk`.
The [protocol](https://github.com/rwjblue/ft-891-firmware-study/blob/0f6151ddead0fea2de11650362de6c0d0751f483/docs/configuration-protocol.md)
and [pinned fixtures](../../tests/fixtures/fk-v1) define the wire IDs. The CPU
harness injects late busy, stale data and dropped writes. RadioSim checks
all stock IDs, panel edits, unavailable tools, unchanged neighbors and restart.
The full stock-action loop used 80 ms per exchange; shorter simulator waits
produced a partial reply at 15 ms and a stock `?;` at 30 ms. These are not
hardware timing limits.
