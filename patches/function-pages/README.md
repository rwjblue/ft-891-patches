# Function pages · MAIN 01-10

![RadioSim FT-891 LCD showing the MODS F-LIST grid with QTUNE, PROFL, and SWEEP tools](../../docs/screenshots/function-pages.png)

[Issue #106 and LCD captures](https://github.com/rwjblue/ft-891-patches/issues/106)
· [Test checklist](bench-card.md)

Tap F through the stock pages. With subscribers, MODS appears between the
last enabled page and FUNCTION-1. Hold F briefly (~0.5 s until the short cue
click, then release before 1.0 s) on any stock F-LIST page or MODS root page
to step **backward** to the previous enabled page (skipping disabled `05-10`–`05-12`
pages and wrapping cleanly through `MODS` / `MODS 2/2` → `MODS 1/2`). Turn
MULTI to highlight a tool and push it once to select. Tap F (< 0.5 s) to
advance or hold F (~1.0 s) to close. Holding F with A/B/C or MULTI still binds
Shift favorites and Shift MULTI without stepping pages on release. The MODS
cursor survives a visit, not a restart. A saved shortcut survives both.

**The patch alone adds no visible page.** [Profiles](../profiles/README.md)
registers PROFL, which opens its own four-slot selection screen. Tap F there
to return to MODS without losing your place, or hold F to exit. [Quick Tune](../quick-tune/README.md)
registers QTUNE. **Pressing MULTI on QTUNE immediately requests a tuning
carrier.** There is no confirmation screen. [Synthetic SWEEP](../swr-replay/README.md) remains a test fixture.
The grid itself needs no PANEL changes. Radio tested (`1.0.0`) on 2026-12-23
([bench-2026-12-23.md](../../docs/bench-2026-12-23.md)) for the MODS grid and
tool dispatch (`PROFL`, `SWEEP`, `QTUNE`).

## Assign MODS or a tool to any hotkey

**Hotkey-binding policy:** Everything on `MODS` (`PAGE:MODS` and every installed tool) should be bindable to every hotkey surface — plain **`A`/`B`/`C`** ([Soft-key pages](../softkey-pages/README.md)), Shift favorites **`F + A/B/C`** ([Menu Favorites 1.14+](../menu-favorites/README.md)), and Shift MULTI **`F + MULTI`** ([Shift MULTI 0.8+](../shift-multi/README.md)) — unless genuinely technically impossible. TX/RX safety guards run when the shortcut is invoked, not by excluding tools at bind time.

Use Function Pages `1.1.0+` with any combination of [Soft-key pages](../softkey-pages/README.md), [Menu Favorites 1.14+](../menu-favorites/README.md), or [Shift MULTI 0.8+](../shift-multi/README.md) and at least one grid tool (`softkey-pages` is **not** required to bind `MODS` or tools to `F + A/B/C` or `F + MULTI`). No computer or CAT command is needed. **QTUNE and SWEEP can transmit.**

1. In receive, if binding a plain key, choose the desired mode bank on **P1** (SSB, CW, DATA, FM) or **P2**
   with **F + CLAR**. Tap **F** through F-LIST until **MODS** appears. Stay on
   the grid, not a tool's own screen.
2. **For a tool**, highlight **QTUNE**, **SWEEP**, **PROFL**, **PLOT**, **PWR**, **CWDEC**, **MODE**, **WSPR**, **SMAT**, or **EQ** with MULTI (when more than six tools are installed, tap **F** or keep turning **MULTI** past the sixth tool to flip between **MODS 1/2** and **MODS 2/2**). Don't push
   MULTI: that runs the tool. **For the grid itself**, tap **CLAR** on the
   grid and check for `BIND MODS: A B C` (with Soft-key pages) or `BIND MODS: F+KEY` (with Menu Favorites or Shift MULTI alone). Tap CLAR or F again to cancel.
   A short letter tap, MULTI push or turn also cancels the prompt.
3. **Plain soft key (`P1` / `P2`):** Hold **A**, **B** or **C** alone for about a second. With Soft-key pages 2.0+
   (`SKA2`), `MODS SSB A SAVED` or `MODS P2  B SAVED` confirms the new shortcut
   (`DENY` leaves the previous assignment alone). With 1.x (`SKA1`), banners show
   `MODS P1 A SAVED` / `DENIED`. Hold F to exit.
4. **Shift favorite (`FAV`) or Shift MULTI (`F + MULTI`):** While highlighting any
   assignable tool — or while `BIND MODS` is active — press **`F + A`**, **`F + B`**,
   or **`F + C`** (with [Menu Favorites 1.14+](../menu-favorites/README.md)) to
   save it to that Shift favorite, or **`F + MULTI`** (with [Shift MULTI 0.8+](../shift-multi/README.md))
   to bind Shift MULTI. A confirmation beep and MODS closing confirm the bind.
5. Check the label before using the key. **MODS** opens the grid without
   selecting anything. **PWR** opens live RX power editing for the active TX
   band and mode without transmitting (and turns live on `F + turn MULTI`).
   **PROFL** opens the four-slot profile picker directly; **PLOT** opens the SWR
   plot preview directly; **CWDEC** toggles CW send decode directly; **MODE**
   opens [Mode & Sideband Select](../mode-select/README.md) directly on RX.
   On idle RX a fresh **QTUNE** press (plain `A`/`B`/`C`, `F + A/B/C`, or `F + push MULTI`) immediately requests
   [Quick Tune](../quick-tune/README.md). Tap **SWEEP** (`A`/`B`/`C`, `F + A/B/C`, or `F + push MULTI`) for [one automatic
   pass](../swr-sweep/README.md); release within one second (only `MULTI` in `MODS` repeats).
   On Shift MULTI, turning `F + turn MULTI` on any non-rotary tool is a safe no-op and never keys TX; invoke it with `F + push MULTI` on RX.
   A new press stops an active tool. Assignment and restart never start one.

To replace a shortcut, repeat the steps, hold the letter on a stock F-LIST
function (even the original one), or use the numbered Menu's two-tap
assignment. **F + letter** is still the separate Shift favorite. Without any
hotkey patch installed, navigation and MULTI still work without bind prompts.
If the grid or a saved tool disappears, the bound hotkey shows **N/A** and
stays inert until replaced or the same action returns. Recheck your labels after changing a build.

## How it fits

- MAIN 0x004EE4 sees the next valid stock page. On wrap, keep the current
  stock page under MODS and defer the normal page save until the next F tap.
  Never append an index to the six-element stock cursor array.
- At 0x022308 call the stock grid builder once and rewrite only its grid
  block before display comparison. Keep stock PANEL and the common payload.
  Layouts 5, 10, 3 and 2 support up to 2, 3, 5 and 6 wide five-character cells
  per page. When 7–12 tools are installed, MODS paginates across two wide-box
  pages (`MODS 1/2` / `MODS 2/2`, or `MODS1 CLAR:BIND` / `MODS2 CLAR:BIND` with
  a binder installed): turning MULTI steps smoothly across all tools, and
  tapping F advances Page 1 → Page 2 → FUNCTION-1. Some layouts leave empty
  boxes; empty boxes aren't selectable.
- [Key Bus 1.1](../key-bus/README.md) modal slot 4 and turn slot 0 keep
  stock actions and assignments out of the grid. Require its KBT1 marker at
  init. A press owns the gesture through release, even after dismissal.
- [Lifecycle](../lifecycle-bus/README.md) slot 2 counts tools on INIT and
  drops ownership on cancellation or loss of the RX grid. No timer hook,
  FRAM, or scratch lease. Picker grids expire after 120 display frames. A preview
  supplies its own bounded lifetime.

## Experimental tool interface

Twelve optional erased MAIN pointer slots in display order: base slots 0–5 at
`0x49000`–`0x49017` and extended slots 6–11 at `0x49e80`–`0x49e97`, four bytes
apart. Use a placed even callback in `[0x40000, 0x60000)` and declare a
`function-pages` dependency (or, for standalone mods with another primary entry
point like `mode-select`, declare `[[actions]]` for optional MODS registration).
Holes are skipped in display and selection order.
Use ER0–3 and flags for scratch; preserve ER4–6 and SP. Return normally.

- R0L = 0: draw exactly one attribute byte (length 1–5) and five padded
  characters at ER1. No side effects. Called on frame construction.
- R0L = 1: SELECT on initial MULTI press. Return R0 = 0x5047 (PG) to open a
  child grid, 0x5056 (PV) to open a preview or, since 0.4, 0x5258 (RX) to
  close F-LIST and run an action on the same press. Otherwise stay on MODS.
  The opening gesture cannot activate a child.
- R0L = 2: render all 109 bytes at ER1, including the cursor, layout, title
  and unused cells. Stock PANEL inverts the selected cell in layout 9.
- R0L = 3: turn one step in the child (R0H bit 2 set for reverse).
- R0L = 4 or 5: fresh MULTI tap or hold. Function Pages closes the grid
  before dispatch. The tool must recheck its own operating conditions before
  acting. A chord or loss of focus cancels the pending press.
- R0L = 7: RUN_RX. After SELECT returns RX, Function Pages closes the grid
  and calls the same tool synchronously, before release. The tool must check
  its own RX and safety conditions. Older providers never send RUN_RX.
  Quick Tune occupies slot 1 (0x49004); Profiles uses slot 3 (0x4900c);
  Dynamic TX Power (`TOOL:PWR`, code `0xa5`) occupies slot 5 (0x49014);
  Mode & Sideband Select (`TOOL:MODE`, code `0xa8`) optionally occupies
  extended slot 6 (`0x49e80`); Standalone WSPR Beacon (`TOOL:WSPR`, code `0xa9`)
  occupies extended slot 7 (`0x49e84`); SOTAmāt FT8 Self-Spotter (`TOOL:SMAT`,
  code `0xaa`) occupies extended slot 8 (`0x49e88`); Native 3-Band RX Parametric
  EQ (`TOOL:EQ`, code `0xab`) occupies extended slot 9 (`0x49e8c`); ATAS-120A Park Mode
  (`TOOL:PARK`, code `0xac`) occupies extended slot 10 (`0x49e90`).
- R0L = 8: SHORTCUT, on the initial press of a bound plain key (`A`/`B`/`C`) or
  Shift hotkey (`F + A/B/C`, `F + push MULTI`). Recheck the actual held matrix
  and all normal tool guards. Returning `0x5047` (`PG`) or `0x5056` (`PV`) opens
  the tool's child picker or preview directly from the operating screen;
  otherwise return `0`. No synthetic MULTI press, SELECT, release callback or
  retry. The resolved visible ordinal is set first so SWEEP, PROFL and PLOT can
  route live and frozen frames correctly.

The cursor on MODS stays fixed while its selected tool owns a child.
Picker (PG) state is disposable. No dismissal event runs for pickers.
There is no implicit workspace lease or permission to request TX.

### Read-only previews (Function Pages 0.3)

Return R0 = 0x5056 (PV) on SELECT to open a preview. It receives DRAW_PAGE
and TURN like a picker but never TAP or HOLD. A fresh MULTI press or short F
returns to MODS; long F closes F-LIST. Return R0 = 0 on DRAW_PAGE after
filling the grid, or 0x424B (BK) to fall back to MODS in that same frame.

On exit, including loss of focus or lifecycle cancellation, the provider
clears preview ownership and calls the selected tool once with R0L = 6
(DISMISS). Release active resources synchronously. If slot zero has already
revoked a lease, finish teardown during lifecycle CLEANUP instead. Reset
uses INIT, not DISMISS. See the [SWEEP fixture](../../tests/acceptance/swr-session/session.s).

### Assignment interface and configuration handoff

Each owner declares `[[actions]]` in `patch.toml`. The public fields
`type`, `id`, `label` and `assignable` feed the [v1 configuration registry](https://github.com/rwjblue/ft-891-firmware-study/blob/d717bd47dcb6a9653d79e6df6863d2bed7d732c2/docs/configuration-presets.md#where-the-registry-comes-from).
Use the selected manifests, not the example registry. All shipping actions
(`PAGE:MODS` when the grid is nonempty, `TOOL:QTUNE`, `TOOL:SWEEP`, `TOOL:PROFL`,
`TOOL:PLOT`, `TOOL:PWR`, `TOOL:CWDEC`, and `TOOL:MODE`) declare `assignable = true` and are
exposed over CAT FK v1 on `MODEKEYS`/`PAGES` (via Soft-key pages 2.4+), `FAV` (via
Menu Favorites 1.15+), and `MULTI,SHIFT` (via Shift MULTI 0.8+ with Menu
Favorites 1.15+), with `TOOL:PWR` also natively available on `FAV` and
`MULTI,SHIFT` even without Function Pages installed. No new gesture or tool command.

`code` is a permanent internal byte for the typed ID. Never recycle or
renumber one when moving a registration, changing a label or dropping a
provider. `callback` connects a tool to its erased pointer. The [builder](../../tools/patchbuild.ts)
emits eight bytes at `0x49E00 + 8 × slot` for slots 0–5 (page at `0x49E30`) and
`0x49E38 + 8 × (slot - 6)` for extended slots 6–11: code, policy
(only 1 opts in), label length and five padded characters. No descriptor
means grid-only. Allocation checks reject duplicate IDs and codes; structure
checks require a declaration for each shipping registration.

On MAIN, check `FPA1` at `0x4901C` before calling `0x49020` with the code
in R0L. R0H = 0 only resolves a label (ER1 or null); 1 dispatches a fresh
press. The grid checks `SKA1` (1.x, slots 0–5) or `SKA2` (2.0 hybrid, slots 0–14)
at `0x45DFC` before asking `0x45E00` to save (R0H physical key, R0L code;
returns R0H success and R0L destination). Both preserve ER4–6. The grid owns
four more RAM bytes at `0xFF8F90` for press, prompt/result, destination and
timeout. No new stock hooks.

The [CAT picker](../softkey-pages/fk-actions.s) joins the [permanent typed
IDs](../softkey-pages/fk-pages.s) to the installed descriptors by code.
[Offline tests](../../tests/fk.test.ts) check that mapping against every
owner. Policy comes only from the selected build's generated rows. Walk in
code order, skipping holes, unknown IDs, wrong kinds, malformed rows and
ambiguous codes (even a malformed duplicate). Count valid callbacks the
same way as INIT, including legacy tools without descriptors, and require
a nonzero match with `fp_count`. A visible `N` row doesn't authorize a bind.
`Y` also requires FPA1 read-only lookup to return that exact row's label.
No callback runs during this check. Like the panel, this trusts a correctly
linked build: descriptors and pointers are not authenticated.

The grid also supports on-panel Shift chords (`F + A/B/C` and `F + MULTI`) for
`PAGE:MODS` (via `CLAR`) and every assignable tool (`0xa0`–`0xbf`): `F + A/B/C`
checks `FBM1` at `0x43FF4` and calls `0x43FF8` in Menu Favorites 1.14+ (`r1l = slot 0..2`,
`r1h = code`); `F + MULTI` checks `FKM2` at `0x469FC`, validates `0xa0 <= code < 0xc0`
via `fk_multi_valid` (`0x46A00`), and calls `fk_multi_bind` (`0x46A08`) in Shift
MULTI 0.8+. Both work even when `softkey-pages` is not installed.

The local allocations in [patch.toml](patch.toml) are provisional. Check
upstream ledgers again before distributing this or the expanded key bus.
