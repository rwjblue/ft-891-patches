# `ssb-bfo-shortcut` — `[F]` + `[CLAR]` jump to menu `11-07 SSB BFO`

Addresses [#2](https://github.com/rwjblue/ft-891-patches/issues/2).

## Status

- **Evidence:** `stock-binary` (MAIN `01-10` symbols and call site), `cpu` (H8SX simulator pass on `entry.s` + host C unit tests on the behavioral model).
- **Hardware bench status:** **Untested on a physical FT-891.** Follow [`bench-card.md`](bench-card.md) before relying on this patch or proposing it upstream to `fventuri/891flash`.

## Operator behavior

From the normal operating screen (no popup, list screen, CW text editor, alignment mode, or write/test screen active):

1. Hold **`[F]`** and tap **`[CLAR]`** before `[F]`'s 1-second long-press timer expires.
2. The radio plays the stock long-hold confirmation beep and opens the numbered menu directly on **`11-07 SSB BFO`** (top row highlighted, browse mode).
3. Push **MULTI** to enter edit mode, rotate **MULTI** to select `USB` / `LSB` / `AUTO`, push **MULTI** to save to FRAM, and tap **`[F]`** to return to the operating screen.

Why **`[F]` + `[CLAR]`**?

- Pressing **`[F]`** first changes no radio state on key-down (it only arms short-release F-LIST or 1-second long-hold Menu).
- Adding **`[CLAR]`** while holding `[F]` transitions `key_dispatch_hook` from state `1` to state `2` and tail-jumps to `key_multi_press_dispatch` (`0x00d46c`), suppressing both `[F]`'s short-release/long-hold and `[CLAR]`'s normal clarifier toggle.
- In stock MAIN `01-10`, `key_multi_press_dispatch` is a no-op for `active_key_code == 1` (`[F]`), so this chord has zero stock conflict.

## Resource footprint & stackability

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash hook | `0x00cf8c` (4 B) | Tail-jump inside `key_dispatch_hook` (`0x00ce82`) to `key_multi_press_dispatch` (`0x00d46c`). Clear of `bandupdown` (`0x0ce82`–`0x0ce89`) and all other published `891flash` hooks. |
| MAIN flash cave | `0x40000`–`0x400b7` (184 B) | Inside the reserved experimental arena `[0x40000, 0x60000)`. |
| MAIN scratch RAM | **0 bytes** | Uses only stock RAM globals. |
| External FRAM | **0 bytes** | Stock menu commit persists `11-07 SSB BFO` normally. |
| PANEL / DSP | **Untouched** | MAIN-only patch. |

## Tests and build

```sh
# Offline checks (host C unit tests + allocation check + lint)
mise run check

# H8SX CPU simulator test of entry.s
mise -E h8 -E sim run test-sim ssb-bfo-shortcut

# Build an 891flash JSON against your local decoded MAIN 01-10 image
mise -E h8 run build-patch patches/ssb-bfo-shortcut/patch.toml \
  --image /path/to/AH065_M_V0110.bin \
  --out /tmp/ft891_ssb_bfo_shortcut.patch.json
```
