# Customizable Menu & F-LIST Favorites (`menu-favorites`)

Adds **three on-radio programmable shortcut slots** on **`[F]` + `[A]`**, **`[F]` + `[B]`**, and **`[F]` + `[C]`** that can jump directly to **any numbered Menu item (`01-01`–`18-03` and all installed `19-xx` Menu Bus items)**, trigger **any non-momentary `F-LIST` function**, or launch **any installed `MODS` page/tool** (`PAGE:MODS`, `QTUNE`, `SWEEP`, `PROFL`, `PLOT`, `PWR`, `CWDEC`) — without sacrificing your normal `[A]`/`[B]`/`[C]` soft keys, touching `[CLAR]`, or requiring `softkey-pages`.

![FT-891 160x48 LCD mockup showing normal RX screen vs holding [F] for at least 250 ms to reveal inverted KEY, PWR, BFO favorite labels on [A], [B], [C]](../../docs/mockups/menu-favorites.png)

*(Mockup highlights the Shift-layer favorite boxes in red for clarity; they render as inverted monochrome black boxes on the actual 160×48 LCD.)*

> **1.14 lifts the `MODS` tool restriction on `FAV` and `MULTI,SHIFT` ([#290](https://github.com/rwjblue/ft-891-patches/issues/290)): every installed `MODS` action (`PAGE:MODS`, `QTUNE`, `SWEEP`, `PROFL`, `PLOT`, `PWR`, `CWDEC`) now binds via on-panel `F + A/B/C` (`FBM1`) and CAT `FK` v1 (`A`/`Q`/`W`/`R`), previews on `[F]`-hold, and dispatches through `FPA1` — even when `softkey-pages` is not installed.** Simulator only.
> **1.13 adds full Menu `19-xx` (`menu-bus` 0.2+ `MBH1`) support across front-panel long-hold binding (with error-beep fix when `MBH1` is absent), inverted `19-XX`/`N/A` Shift preview, live RX MULTI editing (exported via `FMB1` at `0x43FE4`/`0x43FE8` for `softkey-pages`), read-only Menu browse recall, and CAT `FK` v1 `MENU:1901`..`MENU:1996`, backed by a power-loss-atomic 4-byte FRAM sidecar (`0x5BF0..0x5BF3`) and 4-byte RAM cache (`0xFF9590..0xFF9593`).** Simulator only.
> **1.11 shares TX-VFO resolution and 28-byte toast formatting via `include/dynamic_power.inc`, adds `FDP1` (`0x43FEC` / `0x43FF0`) auto-power live recall, and labels dynamic `TOOL:PWR` toasts `AUTO:HF SSB` / `AUTO:HF AM` / `AUTO:HF OTHER` / `AUTO:50M SSB` / `AUTO:50M AM` / `AUTO:50M OTHER` with a `W` suffix while keeping stock titles for direct `16-01`–`16-06` favorites.** Simulator only.
> **1.10 adds native band- and mode-aware TX power (`TOOL:PWR`, code `0xa5`) across Shift favorites (`FAV`), on-panel `MODS -> PWR` binding (`FBM1`), and CAT `FK` v1 (`FAV` and `MULTI,SHIFT`), and renames numbered `16-01` preview from `PWR` to `HSP` so `PWR` belongs exclusively to dynamic TX power.** Simulator only.
> **1.8 configures [Shift MULTI 0.4+](../shift-multi/README.md#configure-over-cat) on any key layout.** Simulator only.
> **1.7 adds [MODS and tool configuration](../softkey-pages/README.md#assign-mods-and-tools-over-cat) on both pages with Soft-key pages 1.3.** Simulator only.
> **1.5 adds [per-mode key configuration](#changing-a-per-mode-key-over-cat) for community modekeys 1.0.** Simulator only.
> **1.9 connects the shared FK handler to hybrid [Soft-key pages 2.0](../softkey-pages/README.md#configure-per-mode-p1-and-universal-p2-over-cat) (`MODEKEYS,FFF` + `PAGES,038`) as well as legacy 1.x (`PAGES,03F`) and community `modekeys 1.0/1.1`.** Simulator only.
> **1.3 adds [plain A/B/C configuration](#changing-a-plain-key-over-cat) to the [FK interface](#changing-a-favorite-over-cat) introduced in 1.2.** Both are simulator-only.
> No hardware qualification or website bundle is implied.
>
> **1.1 is simulator-only.** It moves the live RX editor display to the shared
> Display Bus without changing controls or settings. The observations below
> do not qualify 1.1 on a radio.
>
> **Partial radio check.** On [one MAIN + PANEL build, `0CC-000QC7`](../../docs/bench-2026-12-12.md#paired-main-and-panel), the operator recalled three custom Shift favorites, adjusted HF power with MULTI and changed SSB BFO. This was before 0.5, not a test of KEYER TYPE or the new HF AM and 50 MHz rows. The exact files are unknown.
>
> **0.5 remains simulator-only (`cpu`).** Previous partial radio check on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.2, `8b090ed69976…` only). The operator assigned and recalled one numbered item. That version highlighted the row, even for power ([#71](https://github.com/rwjblue/ft-891-patches/issues/71), [#72](https://github.com/rwjblue/ft-891-patches/issues/72)). See the [open bench checks](bench-card.md).

## How to use it

### Recalling a favorite (from the normal operating screen)

1. **Hold `[F]`** — after ~250 ms, `[A]`, `[B]`, and `[C]` flip to **inverted 3-character labels** showing what each slot is bound to (for example, `KEY`, `HSP`, `BFO`, dynamic `PWR`, or stock `F-LIST` names like `WDH`, `MTR`, `NAR`).
2. **Tap `[A]`, `[B]`, or `[C]`** while still holding `[F]` (before the 2-second Menu hold expires):
   - **`04-01 KEYER TYPE` (`KEY`) or `11-07 SSB BFO` (`BFO`):** Release F and turn MULTI to change the displayed choice. SSB BFO is global, not per VFO.
   - **Power (`16-01` through `16-06`, or dynamic `TOOL:PWR`):** Release F. Check the name and watts, then turn MULTI immediately. No initial push. `TOOL:PWR` resolves the active TX VFO's band and mode (`16-01`–`16-06`) at recall time.
   - **Other numbered Menu items:** Plays the confirmation beep and jumps straight into the numbered Menu with that item highlighted at the top. Push **MULTI** to edit, rotate to change, push **MULTI** to save, and tap **`[F]`** to return to the operating screen.
   - **`F-LIST` function (`TNR`, `VOX`, `MON`, `SPL`, `NAR`, `WDH`, `MTR`, `SCP`, `SFT`, `DNR`, `NB`, `SPD`, `ZIN`, etc.):** Runs the function directly without disturbing your `[A]`/`[B]`/`[C]` soft keys. Toggle items act immediately; adjustable items pop up their live overlay and focus the **MULTI** knob.
   - **`MODS` page or tool (`MODS`, `QTUNE`, `SWEEP`, `PROFL`, `PLOT`, `CWDEC`, `PWR`):** Invokes the tool directly on RX via `FPA1` (or opens live dynamic TX power for `PWR`). **QTUNE and SWEEP can transmit immediately**; releasing `F` and the letter in either order keeps the request running cleanly, while pressing any other key cancels. If a bound `MODS` provider is later uninstalled, `[F]`-hold shows `N/A` and recalling plays an error beep.
3. Want to peek without running anything? Just release **`[F]`** before 2.0 s and the screen quietly returns to normal.

### Editing on the RX screen

All three defaults now stay on the operating screen. The same editor works on either page when a supported item is assigned to a plain [soft key](../softkey-pages/README.md). To browse instead, hold F for two seconds.

- **KEYER TYPE:** Turn through the six stock choices. Opening or dismissing leaves the keyer's dot/dash memory alone. Turning uses the usual Menu latch handling.
- **SSB BFO:** Choose USB, LSB or AUTO. A fixed choice applies across bands and VFOs. Restore AUTO to return to automatic sideband selection.
- **Power:** The two lines show the **bound setting**, not measured output or necessarily the current mode's power. For example, in SSB you can adjust `16-03` (HF CW/FM/data) without changing `16-01` (HF SSB). The same applies to AM and 50 MHz. Wait for the named box before turning. If a stock popup takes the F tap, close it and try again.

| Menu | Preview | RX box | Stored setting |
| --- | --- | --- | --- |
| `TOOL:PWR` | PWR | *(resolved TX VFO)* | Dynamic (`16-01`–`16-06`) |
| 16-01 | HSP | HF SSB PWR | HF SSB |
| 16-02 | AMP | HF AM PWR | HF AM |
| 16-03 | HFP | HF PWR | HF CW/FM/RTTY/data |
| 16-04 | 6SP | 50M SSB PWR | 50 MHz SSB |
| 16-05 | 6AP | 50M AM PWR | 50 MHz AM |
| 16-06 | 6PW | 50M PWR | 50 MHz CW/FM/RTTY/data |

Opening the box does not change the setting. Each turn uses the stock editor and saves changes immediately. Tap MULTI or F to dismiss, or wait about three seconds after the last turn. Dismissal **doesn't undo** a change. Other keys cancel the box and behave normally. TX cancels it; returning to RX does not rearm it. Once closed, MULTI follows its usual focus or dial binding.

On the 160×48 stock PANEL in RadioSim, F+A showed `KEYER TYPE` above `ELEKEY-B` and F+C showed `SSB BFO` above `AUTO`. One click down changed those values to `ELEKEY-A` and `LSB` respectively. The default B shortcut showed `HF SSB PWR` above `50W`, then `49W` after one click down. From 7 MHz SSB, recalling 16-05 showed `50M AM PWR` above `25W`. One click down showed `24W` and left HF SSB at 50 W. In this simulation AM stopped at 40 W, other slots at 50 W, and all six at 5 W on the low end. The radio’s stock editor decides the limits, not the patch. With `16-03` on Shift+A, three clicks down left SSB at 50 W and gave 47 W in CW after restart. The full MAIN test includes filled `build-version` slots and `panel-relay`; it doesn't reproduce either radio trial.

### First-boot defaults

If external FRAM (`0x5800`) has not been initialized yet, the defaults below live in RAM. Only an explicit assignment writes the four-byte record (prior flashers with saved `'F'` records keep their existing assignments untouched):

| Shortcut | Slot | Default binding | Shift preview label |
| --- | :---: | --- | :---: |
| **`[F]` + `[A]`** | 0 | `F-LIST 15` (`DNR` · Noise Reduction) | `DNR` |
| **`[F]` + `[B]`** | 1 | `F-LIST 5` (`IPO` · Preamp Bypass) | `IPO` |
| **`[F]` + `[C]`** | 2 | `F-LIST 10` (`WDH` · IF Width) | `WDH` |

### Rebinding any slot on the radio (no PC needed)

**Hotkey-binding policy:** Everything from `F-LIST` (including `PAGE:MODS` and all installed `MODS` tools) and the numbered Menu (including all `19-xx` Menu Bus items) is bindable to `F + A/B/C` unless genuinely technically impossible. The only excluded items are momentary press-and-hold `F-LIST` functions (`MOX`, `TXW`, `ATAS UP`, `ATAS DN`), which require a paired key-release event that Shift chords do not provide.

- **Bind any numbered Menu item (`01-01`–`18-03` or `19-xx`):** Long-hold **`[F]`** (2 s) to open the numbered Menu, scroll to any item in browse mode (edit box off), and **hold `[A]`, `[B]`, or `[C]` for ~1 second** until the confirmation beep plays. A brief tap never changes a Shift favorite. With `softkey-pages` 0.3+ a brief tap previews a plain-key assignment.
- **Bind an `F-LIST` function:** Short-tap **`[F]`** to open **`F-LIST`**, highlight any non-momentary function, and promptly press **`[F]` + `[A]` / `[B]` / `[C]`** until the confirmation beep plays (`F-LIST` closes automatically). Inside `F-LIST`, `[F]` still has the stock 1.0 s long-hold threshold. Stock long-hold `[A]`/`[B]`/`[C]` inside `F-LIST` still assigns normal soft keys as usual.
- **Bind any `MODS` tool or `PAGE:MODS`:** With [Function Pages 1.1+](../function-pages/README.md) (no `softkey-pages` required), open **`MODS`**, highlight any tool (**`QTUNE`**, **`SWEEP`**, **`PROFL`**, **`PLOT`**, **`PWR`**, **`CWDEC`**) — or tap **`[CLAR]`** to bind **`MODS`** itself — and press **`[F]` + `[A]` / `[B]` / `[C]`** until the confirmation beep plays (`MODS` closes automatically). You can also assign `TOOL:PWR` to any `FAV` slot over CAT `FK` v1 even without `function-pages` or `dynamic-power` installed.
- All three bindings persist in external SPI FRAM across power cycles.

### Changing a favorite over CAT

To point **F+B** at **16-03** without opening the editor, use one exclusive
CAT connection on idle receive. Close popups, release the keys and leave TX
Watch off. Check `AI;` returns `AI0;` first. Stop if not; FK never changes AI.
Send one request at a time and wait for its exact reply. Walk discovery to
`END` and probe every proposed change before writing any. The examples here
omit Shift MULTI. With [Shift MULTI 0.4](../shift-multi/README.md#configure-over-cat),
expect `MULTI,002` (SHIFT only) just before `END`, even if there is no plain-key resource.

For example, with the default F+B and an older, panel-only Soft-key pages build:

| Request | Reply |
| --- | --- |
| `FK01C,00;` | `FK01C,00,FAV,007,01;` |
| `FK01C,01;` | `FK01C,01,END;` |
| `FK01Q,FAV,B,MENU:1603;` | `FK01Q,FAV,B,MENU:1603,Y;` |
| `FK01R,FAV,B;` | `FK01V,FAV,B,MENU:1601;` |
| **After confirmation:** `FK01W,FAV,B,MENU:1603;` | `FK01V,FAV,B,MENU:1603;` |
| `FK01R,FAV,B;` | `FK01V,FAV,B,MENU:1603;` |

Now hold F to see **HFP** over B. Power values, plain keys, F+A and F+C
stay put. A panel assignment shows up on the next read. Skip the write if
already set. Stop on any error, unexpected traffic or timeout. An uncertain
write (including `FK01E,SAVE;`) is not a rollback. Reconnect, discover and
read again instead of retrying.

On a standalone `menu-favorites` build without `function-pages`, `FK01A,FAV,B,000;` returns `FK01A,FAV,B,000,TOOL:PWR,Y,001;` and `001` returns `END`. When [Function Pages](../function-pages/README.md) (`FPA1`) is installed (with or without `softkey-pages`), `FK01A` on `FAV` (and `MULTI,SHIFT` with Shift MULTI 0.8+) enumerates all installed `MODS` actions (`PAGE:MODS`, `TOOL:QTUNE`, `TOOL:SWEEP`, `TOOL:PROFL`, `TOOL:PLOT`, `TOOL:PWR`, `TOOL:CWDEC`) in permanent code order. Use `MENU:` with four digits (`0101`–`1803` and installed `1901`–`1996`), `FUNC:` with two (e.g. WIDTH is `FUNC:10`), or any listed `PAGE:`/`TOOL:` action. `Q` returns `N` for unavailable actions,
including momentary functions 18, 19, 41 and 42. See the pinned [CAT protocol](https://github.com/rwjblue/ft-891-firmware-study/blob/0f6151ddead0fea2de11650362de6c0d0751f483/docs/configuration-protocol.md)
and [preset IDs](https://github.com/rwjblue/ft-891-firmware-study/blob/0f6151ddead0fea2de11650362de6c0d0751f483/docs/configuration-presets.md).

### Changing a plain key over CAT

With one global set of buttons, discovery continues past `FAV`. For example,
to replace **B** (Scope here) with **Tuner**, use the same idle RX precautions
as above. Leave **F+B** alone:

| Request | Reply |
| --- | --- |
| `FK01C,00;` | `FK01C,00,FAV,007,01;` |
| `FK01C,01;` | `FK01C,01,KEYS,007,02;` |
| `FK01C,02;` | `FK01C,02,END;` |
| `FK01Q,KEYS,B,FUNC:00;` | `FK01Q,KEYS,B,FUNC:00,Y;` |
| `FK01R,KEYS,B;` | `FK01V,KEYS,B,FUNC:13;` |
| **After confirmation:** `FK01W,KEYS,B,FUNC:00;` | `FK01V,KEYS,B,FUNC:00;` |
| `FK01R,KEYS,B;` | `FK01V,KEYS,B,FUNC:00;` |

B now reads **TNR**. This does not start tuning. To replace the binding on
the panel, open F-LIST and hold B on a different function. Read B again
after returning to idle receive.

- `007` means A, B and C. `KEYS` accepts the 43 stock F-LIST IDs (`FUNC:00`
  through `FUNC:42`), **not** CLAR, Menu items, pages or tools. The dynamic
  list ends at `000`. Unlike a Shift chord, a plain key has a matching
  release, so it can hold MOX, TX Watch or a manual ATAS direction. A `Y`
  means assignable, not usable in the current mode. **Check the label before
  pressing a key. Some functions can transmit.**
- No `KEYS` row? Don't infer the layout from the labels or build code.
  On either soft-key page and with per-mode keys, direct `KEYS` requests
  return `FK01E,RESOURCE;`. With [Soft-key pages 2.0](../softkey-pages/README.md#configure-per-mode-p1-and-universal-p2-over-cat),
  discovery offers both `MODEKEYS,FFF` (12 per-mode Page 1 slots) and
  `PAGES,038` (3 universal Page 2 slots `P2A`..`P2C`, rejecting `P1A`..`P1C`
  with `SLOT`), with full F-LIST, Menu, and MODS shortcut support across all 15
  slots. Legacy Soft-key pages 1.x continues to offer `PAGES,03F`, and
  community modekeys 1.0 offers `MODEKEYS,FFF` (F-LIST functions only). Never
  install pages and community modekeys together: both would control the same
  three live assignments.

### Changing a per-mode key over CAT

With [community modekeys 1.0/1.1](https://github.com/rwjblue/891flash/tree/186b031141207b6768b08b8f4761dbeb433ef883/patch-src/modekeys)
**instead of pages**, configure any of four sets without switching modes.
For example, while receiving SSB, replace Scope on **CW B** with WIDTH.
Follow the same [idle RX and confirmation rules](#changing-a-favorite-over-cat).

| Request | Reply |
| --- | --- |
| `FK01C,00;` | `FK01C,00,FAV,007,01;` |
| `FK01C,01;` | `FK01C,01,MODEKEYS,FFF,02;` |
| `FK01C,02;` | `FK01C,02,END;` |
| `FK01Q,MODEKEYS,CWB,FUNC:10;` | `FK01Q,MODEKEYS,CWB,FUNC:10,Y;` |
| `FK01R,MODEKEYS,CWB;` | `FK01V,MODEKEYS,CWB,FUNC:13;` |
| **After confirmation:** `FK01W,MODEKEYS,CWB,FUNC:10;` | `FK01V,MODEKEYS,CWB,FUNC:10;` |
| `FK01R,MODEKEYS,CWB;` | `FK01V,MODEKEYS,CWB,FUNC:10;` |

The SSB labels and F+B stay unchanged. Next time you select CW or CW-R,
look for **WDH** over B. `FFF` covers A, B, C in each class in this order:
`SSB` (USB/LSB), `CW` (both directions), `DATA` (including RTTY), `FM`
(including AM). Use `DATAA` for DATA A and `FMC` for AM C. Only `FUNC:00`
through `FUNC:42` are eligible, just as on global keys. `A` ends at `000`.
Neither `KEYS` nor `PAGES` is available.

**After a panel edit**, reads show the live key right away. The community
patch normally saves the whole set only when you leave that class. Skip
unchanged writes: if the live key already matches but its saved copy differs,
`W` returns `SAVE` without writing. A changed write in the current class also
saves any pending panel edits to the other two keys. A write to another
class never saves or switches the current set. Stop on `SAVE` as above.

### Shift-layer label reference

Favorites ignore Shift chords during TX. `MOX`, `TXW` and manual ATAS up/down need a matching key release, so binding or recalling them gives an error beep. Rebind any old slots for these functions. MULTI follows the recalled function’s toast or DSP bar (`WDH`, `SFT`, `NCH`, `CNT`).

Every one of the 159 numbered Menu items has a **globally unique 3-character mnemonic** that never collides with any `F-LIST` label or `softkey-pages` (`PG1`/`PG2`). See [`menu-abbreviations.md`](menu-abbreviations.md) for the complete lookup table.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md) and [`display-bus`](../display-bus/README.md) 0.1. Build from stock with both providers; do not overlay an older version.
- **Conflicts:** None.
- **Stacks cleanly with:** [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### FRAM encoding & label codegen

- **FRAM (`0x5800`–`0x5803`, 4 B):** `0x5800` = magic `'F'` (`0x46`), `0x5801`–`0x5803` = slots A/B/C. Byte values `0x00`–`0x9E` select numbered Menu indices `0..158`; `0x9F` selects Menu Bus `19-xx` (sidecar `0x5BF0`–`0x5BF3`); `0xA0`–`0xBF` select permanent `MODS` codes (`0xA0` `PAGE:MODS`, `0xA1` `QTUNE`, `0xA2` `SWEEP`, `0xA3` `PROFL`, `0xA4` `PLOT`, `0xA5` `TOOL:PWR`, `0xA7` `CWDEC`); `0xC0`–`0xEA` select `F-LIST` function IDs `0..42`.
- **Single-source-of-truth labels:** [`shift-labels.toml`](shift-labels.toml) defines all 159 menu mnemonics and 44 `F-LIST` labels; `mise run gen-menu-labels` (`tools/gen-menu-labels.ts`) generates `include/menu_abbr_table.inc` (478 B `.rodata` shared with `softkey-pages`), `include/menu_abbr_table.h`, and [`menu-abbreviations.md`](menu-abbreviations.md), and CI verifies uniqueness and exact file sync.
- **Preview hook:** Registers in `key-bus` `f_preview[0]` (`0x40280`), writing inverted stock 6-byte soft-key labels (`length | 0x80` + ASCII) into `op_softkey_0..2` (`payload + 100..117`) while `[F]` is held ≥ 250 ms.

### Live Menu dispatch

`live.s` intercepts rotation before `shift-multi`. Only a live RX focus for `0x0C`, `0x62` or `0x84`–`0x89` can step the stock editor. Stage the stock 15-byte formatted value in the 28-byte box, then copy at most 14 characters to the second line. Only power gets a W suffix. Restore the Menu cursor before saving. The 10 ms tick cancels private focus without extending a stock timer. The outgoing operating-frame comparison sees the completed two-row box, including the PANEL enable flag. No synthetic F-LIST IDs.

Optional MAIN interfaces:
- **`FDP1` (`0x43FEC` / `0x43FF0`):** check `FDP1` at `0x43FEC` before calling `0x43FF0` with a resolved power Menu index (`0x84`–`0x89`) in `r0l` from a normal RX gesture. Opens live RX power editing with tag `0x51` so the center box displays `AUTO:...` + `W`. Used by Dynamic TX Power 0.2+.
- **`FBM1` (`0x43FF4` / `0x43FF8`):** check `FBM1` at `0x43FF4` before calling `0x43FF8` (`r1l` = slot `0..2`, `r1h` = durable MODS code `0xa0`–`0xbf`; returns `r0l = 1` on save, `0` on denial; preserves `er4`–`er6`). Used by Function Pages 1.1+ for on-panel `MODS -> F+A/B/C` binding.
- **`FPW1` (`0x43FFC` / `0x44000`):** check `FPW1` at `0x43FFC` before calling `0x44000` with a validated numbered index in `r0l` from a normal RX gesture. Clobbers `er0`–`er3`. The caller handles the key event and beep.

### FK dispatch and persistence

[The handler](fk.s) replaces only the rejected FK pointer at `0x19444`.
Stock normalizes case and can reject TX Watch traffic or a 55-byte request
with `?;` before dispatch. Check version before syntax, including the 46-byte
v1 limit. Validate the counted fields before checking idle RX, destination,
cursor and eligibility. The longest negative probe reply is 39 bytes for KEYS, 42 for PAGES, 45 for MULTI or 47 for MODEKEYS,
within the 56-byte limit. A `PAGES` picker row with an 18-character ID
uses 50 bytes. Reuse the 60-byte staging slot and stock reply
routine at `0x1936A`.

CW Spot, keyer playback (including gaps) and DVS recording or playback
are busy even when the TX sequencer is idle. FK checks the same playback
bits as [MAIN 01-10 at `0x07804`](https://github.com/rwjblue/ft-891-firmware-study/blob/74e7f6ae43f3d5d3b197432273822bd266babcce/data/map/MAIN-01-10/vfo-mode-actions.tsv).

`FAV` reads share the panel cache and defaults. Only changed writes recheck idle,
call the panel save routine and compare the full FRAM record with the live
one using bytes 48–51 of the staging slot. Format the reply from a fresh
slot read. A mismatch invalidates the cache and reports `SAVE`. No new
persistent format, RAM allocation, key events or editor calls.

[KEYS](fk-keys.s) shares that parser, RX gate and reply path. It needs no
second CAT hook or dispatcher. Discovery and direct requests both require
an unused Key Bus F+CLAR slot (`0x40210`), an erased page API marker
and the stock mode-task call at `0x15EE`. This excludes [Soft-key pages](../softkey-pages/patch.toml)
and [modekeys](https://github.com/rwjblue/891flash/tree/186b031141207b6768b08b8f4761dbeb433ef883/patch-src/modekeys)
regardless of the active bank or stale FRAM from a different build.

[Stock F-LIST](https://github.com/rwjblue/ft-891-firmware-study/blob/79f901ae7c87b73ec0769c35ed4bae41cf5d0cc8/docs/studies/key-softkey.md)
saves the assignment **before** checking mode validity. FK reads the live
IDs at `0xFF8CEE`–`0xFF8CF0` directly. A changed write checks the whole
stock word against FRAM, rechecks idle RX, changes only the selected ID
and calls `0x2736` (A/B at `0x16E`) or `0x2744` (C/F-LIST page at `0x170`).
It verifies the word and effective ID without selecting or running anything.
An invalid live ID or mismatched word gives `SAVE`; failed verification
restores the old live ID, not necessarily the stored value.

[MODEKEYS](fk-modekeys.s) first checks for hybrid Soft-key pages 2.0 (`FKH1` at
`0x461FC`, matching F+CLAR at `0x461F8` and the `0x0015EE` mode-task target at
`0x461F4`). Under `FKH1`, `MODEKEYS` slots `SSBA`..`FMC` route to the page
owner as slots `0..11` (enabling Menu items and `FKA1` dynamic choices), while
`PAGES` exposes only `P2A`..`P2C` as slots `12..14` and `fk_hybrid_stable`
(`0x46204`) returns `BUSY` during a pending mode transition. Without `FKH1`, it
falls back to checking community modekeys 1.0/1.1: the exact task call at `0x15EE`,
CRC-32 `02A07C5D` (320-byte v1.0) or `AA4A49AD` (436-byte v1.1) at `0x2F600`, and absence of the
F+CLAR and FKP1 owners. This identifies the pinned layout, not a security
signature. A different redirect gets no plain-key resource. Discovery and
per-mode operations return `BUSY` until the owner's RAM signature and loaded
class agree with the operating mode. Editing rechecks class and idle RX
immediately before saving.

For inactive reads and all writes, require the `M` seed at `0x5600` and a
complete valid class triple at `0x5602 + 3 × class`. A changed write uses
the owner's three-byte block save (`0x387C`), starting from live RAM for
the loaded class or the saved triple otherwise. Verify all three bytes
with `0x379C` before publishing a live change. Bytes 48–54 of the CAT
slot hold the readback and proposal. No writes to the global stock words.
Invalid or incomplete records return `SAVE`, not guessed defaults. The
owner has no checksum: corruption to another valid ID is indistinguishable
from an assignment.

[MULTI](fk-multi.s) appends a row after any plain-key provider, or after
`FAV` alone. Both discovery and direct access require [the matching dial
owner](../shift-multi/README.md#optional-fk-owner). `Q` and `W` use its panel
validator, not the favorite or plain-key function lists.

`FAV` and `MULTI,SHIFT` (gated on `fk_multi_valid(0xA5)`) natively advertise
`TOOL:PWR` at `000` (`END` at `001`), while `PAGES` (and `MODEKEYS` under hybrid
`FKH1`) continue to enumerate installed `PAGE:` / `TOOL:` actions via `FKA1`. The
[FKA1 check](fk-keys-impl.s) requires the matching FKP1/FKH1 owner as well.
Without it, `PAGES`/`MODEKEYS` never call the extension: the list ends at `000`, `Q`
returns `N` and `W` returns `VALUE` for dynamic proposals on valid destinations.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `press`/`short_release`/`long_hold`/`multi_press`/`f_chord` keys `2` (`[A]`), `3` (`[B]`), `5` (`[C]`) + `f_preview[0]` and `modal_key[2]` — 17 × 4 B | No CLAR or MULTI table slots. |
| MAIN hooks | `0x00B940`, `0x02A940`, `0x019444` | Encoder route, tick and FK handler pointer. Display Bus slot 0 (`0x44300`) supplies the live toast. |
| MAIN flash cave | `0x40600`–`0x40BDF`, `0x40C00`–`0x40FC3`, `0x43FEC`–`0x4428B`, `0x44400`–`0x44A1A`, `0x46000`–`0x46007`, `0x46500`–`0x467F3`, `0x46800`–`0x46955` (5809 B total) | Shared `include/dynamic_power.inc` toast formatter lives in `0x40C00`. |
| MAIN scratch RAM | `0xFF9000`–`0xFF9005`, `0xFF9060`–`0xFF9063` (10 B) | Cache magic, FRAM mirror, live focus and countdown. |
| External SPI FRAM | `0x5800`–`0x5803` (4 B) | Magic `'F'` + 3 slot bytes. |

Checked against the [upstream ledgers](https://github.com/rwjblue/891flash/tree/186b031141207b6768b08b8f4761dbeb433ef883/docs),
local manifests and a stock MAIN image. The FK regions leave room for
Soft-key pages 2.0 (`fk-pages.s` at `0x45000`, `SKA2` at `0x45DFC`, `FKH1` at
`0x461F4`–`0x46207`, and `FKA1` at `0x46BF4`–`0x46D9B`). No new RAM, FRAM or hooks.

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all menu-favorites` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).

[Offline fixtures](../../tests/fixtures/fk-v1) are exact copies of the
[study v1 inputs](https://github.com/rwjblue/ft-891-firmware-study/tree/74e7f6ae43f3d5d3b197432273822bd266babcce/data/configuration/v1).
The H8SX harness injects short reads, dropped saves, stale neighbors and
late transitions. It checks balanced returns and a 48-byte stack guard with
stubbed stock calls, not a hardware stack bound. With [study `0f6151dd`](https://github.com/rwjblue/ft-891-firmware-study/tree/0f6151ddead0fea2de11650362de6c0d0751f483)
(same fixtures) and the [pinned 891flash inputs](../../data/891flash.toml),
run `mise -E h8 run test-acceptance menu-favorites -k test_fk` with private
stock. RadioSim exercised 159 Menu and 39 function codes for FAV, all 43
functions for KEYS and MODEKEYS, all twelve per-mode slots, ten mode choices,
Shift MULTI with and without a plain-key provider, all 155 editable Menu and
17 adjustable function codes for MULTI, layout exclusion, write counts, panel rebinding, restart, AI, TX Watch, 54/55-byte framing,
ID, EX, VS and the scope **MAIN** ZS parser, not scope DSP. A split write
completed with a 5 ms simulated gap; at 50 ms the partial request expired.
These timings are not serial-port guarantees.
