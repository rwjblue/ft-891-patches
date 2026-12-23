# Shift MULTI (`shift-multi`)

Hold **F** and turn **MULTI** on the receive screen to adjust one setting
without giving up a soft key. For example, keep DNR on MULTI and use F + turn
for CW speed. Release F and the next plain turn goes back to the radio.
There is no need to deselect DNR. Plain turns, pushes and long holds don't
assign or invoke this shortcut.

**0.7.0 · Simulator tested.** MAIN 01-10, requires [Key Bus](../key-bus/README.md).
The earlier on-radio SPEED check in [#70](https://github.com/rwjblue/ft-891-patches/issues/70)
doesn't qualify this version. See the [bench card](bench-card.md).

## Use and assign

- **Preview before turning.** Dismiss any open value box, then
  hold F for about a quarter second and check
  `MLT:`. The first turn replaces the preview with the adjustment. Turning
  earlier can already change the value. The default is **dynamic TX power (`TOOL:PWR`)**,
  which resolves the active TX VFO's stock power register (`16-01` through `16-06`)
  at runtime, shows the resolved bucket on `[F]` hold (`MLT:HF SSB PWR`, `MLT:HF PWR`,
  `MLT:50M PWR`, etc.), and renders `AUTO:HF SSB` / `AUTO:HF AM` / `AUTO:HF OTHER` /
  `AUTO:50M SSB` / `AUTO:50M AM` / `AUTO:50M OTHER` with a `W` suffix (e.g. `50W`)
  on the live turn toast. Explicitly bound `16-01`–`16-06` rows keep their stock
  Menu title and also display the `W` suffix. It changes the saved power setting, not a measurement.
  Check it before TX.
- **MODS (`TOOL:PWR`):** With [Function Pages 0.7+](../function-pages/README.md)
  and [Dynamic TX Power](../dynamic-power/README.md), highlight **PWR** in
  `MODS` and press **`[F]` + push `MULTI`** to rebind Shift MULTI back to
  dynamic TX power.
- **F-LIST:** Highlight an adjustable function such as SPD, WDH or MON.
  Hold F and promptly push MULTI, before the one-second hold action. A
  confirmation beep and the grid closing indicate assignment. Enable the
  function separately in a supported mode; a binding doesn't enable it.
- **Numbered Menu:** Hold F for two seconds to open Menu. Highlight an
  editable row (`01-01` through `16-23`, or an editable `19-xx` mod item when
  [`menu-bus`](../menu-bus/README.md) 0.2+ `MBH1` is installed) without entering
  edit mode. Hold F and promptly push MULTI. After the beep, tap F to leave Menu.
  Reset, firmware version, and read-only `19-xx` rows cannot be bound.
  When a bound `19-xx` mod is later uninstalled, `[F]`-hold previews `MLT:19-XX N/A`,
  shifted turns are a clean no-op, and CAT `FK01R` still reports `MENU:19XX`.
- **Adjust:** On the normal RX screen (including while a DSP bar or value box
  is open), hold F and turn MULTI. Keep holding F for more steps. Releasing F
  immediately dismisses any value box, DSP bar, or Meter/AGC popup opened by
  Shift MULTI without opening F-LIST, and returns plain MULTI to the radio.
  During TX both turns defer to stock.

Upgrading from 0.4 keeps any custom **shifted** assignment (such as `SPD`, `MON`,
or `16-03`) unchanged, and seamlessly upgrades the old uncustomized default
(`'M'` + `16-01`) to dynamic `TOOL:PWR`. Explicitly binding `16-01` in 0.5+
writes magic `'S'` so a fixed `16-01` choice stays fixed across band and mode
changes. The former plain-turn assignment has no effect, and holding MULTI alone
no longer binds anything.

## Configure over CAT

With [Menu Favorites 1.10](../menu-favorites/README.md#changing-a-favorite-over-cat),
FK v1 exposes only `MULTI,SHIFT`. The mask is `002`: SHIFT keeps bit 1;
NORMAL is unavailable (`SLOT`), not renumbered or redirected. Without a
matching owner there is no MULTI row and requests return `RESOURCE`.
`FK01A,MULTI,SHIFT,000;` advertises `TOOL:PWR,Y,001;`, and `001` returns `END`.

On idle RX, use one exclusive connection with TX Watch off and `AI;` →
`AI0;`. Example: assign MONITOR without changing its level. Follow each
returned cursor to END; the plain layout may be absent, PAGES or MODEKEYS
instead of KEYS.

| Request | Reply on a global-key build |
| --- | --- |
| `FK01C,00;` | `FK01C,00,FAV,007,01;` |
| `FK01C,01;` | `FK01C,01,KEYS,007,02;` |
| `FK01C,02;` | `FK01C,02,MULTI,002,03;` |
| `FK01C,03;` | `FK01C,03,END;` |
| `FK01A,MULTI,SHIFT,000;` | `FK01A,MULTI,SHIFT,000,TOOL:PWR,Y,001;` |
| `FK01R,MULTI,SHIFT;` | `FK01V,MULTI,SHIFT,TOOL:PWR;` |
| `FK01Q,MULTI,SHIFT,FUNC:03;` | `FK01Q,MULTI,SHIFT,FUNC:03,Y;` |
| **After confirmation:** `FK01W,MULTI,SHIFT,FUNC:03;` | `FK01V,MULTI,SHIFT,FUNC:03;` |
| `FK01R,MULTI,SHIFT;` | `FK01V,MULTI,SHIFT,FUNC:03;` |

Probe first. Only `TOOL:PWR`, the panel's adjustable functions, and editable Menu rows
qualify. Stop on errors or uncertain replies. After `SAVE`, reconnect,
rediscover and reread the binding; don't assume rollback.

## Implementation

Key Bus slots: F press, short release and long hold (key 1), F chord
(MULTI, key 0) and preview slot 2. Stock F down closes Menu immediately.
On editable browse rows only, defer that exit to F release or the hold
threshold so the chord can arrive. No bare MULTI button slots are installed.
The rotation hook at `0x00B98C` clears only our own temporary display focus
(sentinel `0xFE` toasts, `0x534D`-tagged DSP bars, and Shift MULTI-opened
Meter/AGC popups) before stock handoff, and allows shifted turns directly from
an open DSP bar or toast while keeping external popups untouched on plain turns.
The overlay hook at `0x022F6C` renders a Menu title
and value or delegates a function adjustment to the stock renderer while `[F]`
is held alone, and immediately closes Shift MULTI's own toast, DSP bar, or
Meter/AGC popup as soon as `[F]` is released (leaving stock and `menu-favorites`
popups untouched).

### Optional FK owner

[Menu Favorites](../menu-favorites/fk-multi.s) checks `FKM2` at `0x469FC`
and verifies the two preceding pointers against the installed F chord and
rotation call. The [owner](fk-multi.s) supplies eligibility at `0x46A00`,
read/write at `0x46A04`, and on-panel MODS binding (`fk_multi_bind`, code `0xA5`)
at `0x46A08`. Mixing old and new owners disables dial CAT access (and
`Menu Favorites 1.10` gates `TOOL:PWR` on `fk_multi_valid(0xA5)` for mixed
`shift-multi 0.4` builds).

The FRAM record remains `0x5804`–`0x5806`: marker (`'S'` `0x53` for explicit
0.5+ writes, `'B'` `0x42` for Menu Bus `19-xx` physical `slot_k` `0..95`, or
legacy `'M'` `0x4D` from 0.4), reserved byte, binding.
Never interpret the reserved byte as a setting. Preserve it on valid-record
updates, even if it would have been an invalid assignment. Erased or invalid
FRAM (including `'M'` + `0xA5`, which 0.4 never wrote) lazy-seeds `TOOL:PWR`
in RAM only without writing FRAM on boot, preview, turn, or CAT read. Legacy
`'M'` + `0x84` resolves dynamically to `TOOL:PWR` in RAM without rewriting FRAM,
while other `'M'` records stay unchanged. Explicit panel or CAT writes upgrade
the marker to `'S'`. Cold CAT reads confirm an invalid record twice; reads,
rejections and unchanged writes never write FRAM. Writes check the loaded record
against FRAM, recheck idle RX and verify all three saved and live bytes. Failed
verification invalidates the cache.

Run `mise -E h8 run verify-all shift-multi` and the
[dual-MCU tests](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware).
