# `panel-relay` 0.1 · experimental forwarding in MAIN

This changes how MAIN forwards bytes **in PANEL update mode**. It doesn't
change PANEL, DSP, the host, the boot protocol or the verification policy.
The source here stays separate from the bench kit and recommended stacks.
No radio has qualified this patch.

[Study #244](https://github.com/rwjblue/ft-891-firmware-study/issues/244)
specifies automatic inclusion alongside build identity **only when the web
builder otherwise modifies MAIN**. The relay has no checkbox or recipe bit.
It doesn't add a MAIN operation to PANEL/DSP-only work, alter genuine stock
restores or restrict which boards you can prepare, download or update.
The manifest and image digest distinguish builds of the same recipe; they
don't identify the running relay.

[Bench card](bench-card.md) · [Study #215](https://github.com/rwjblue/ft-891-firmware-study/issues/215)

One native inquiry received 32 of 117 expected map bytes. The browser
separately timed out; it didn't measure 32. A polled relay waiting for the
other transmitter can lose input if characters arrive faster than it can
send them. The [study](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/panel-relay.md)
reproduces this with 10-bit arrivals and 11-bit output. The real cadence
and cause are unknown. A peer that stops at 32 also gives a short reply;
buffering can't recover bytes that never arrive.

## What runs

- MAIN `01-10` only, [December 2022 stock fingerprint](../../data/stock-2022-12.toml).
  A four-byte JMP at `0x26330` replaces the first service call **after**
  both UART initializers and the stock stale-error clears. The new loop
  calls the same power-button task (`0xfc2`) then scheduler/watchdog
  (`0x2c7bc`) on every pass. No normal boot, reset vector or CAT hook.
- [Original assembly](entry.s) occupies `[0x48000,0x48102)`, 258 erased
  bytes checked against stock. [Spec](patch.toml) declares both regions;
  the allocation check includes the local specs and pinned upstream ledger.
  No fixed RAM, FRAM, shared slots, dependencies or protocol recognition.
  Compare against pristine stock **and** reject overlapping stack writes;
  don't apply an unguarded public JSON to an installed image.
- SCI4 (host) and SCI5 (PANEL) stay polled at 19,200 8N2. Each pass can
  receive and transmit one byte in each direction. Check ORER/FER/PER and
  RDRF together, read RDR then clear RDRF. On TDRE, write TDR then clear
  TDRE. No wait for the shifter or reset of either UART. There is no
  flow control: either 255-byte usable queue can fill. On full or detected
  receive error, drop pending work, restore SP and jump to stock `0x263e8`.
  That's a terminal service loop, **not** resync. A prefix can already be
  on the wire. A stalled peer or a truncated frame need not raise any local
  error. Host timeouts, framing, checksum and full byte comparison still matter.

### Stack audit

The bridge doesn't return. At `0xffbffc` reserve 516 bytes once: four byte
indices and two 256-byte rings, one slot left empty in each. The last byte
is at `0xffbffb`. `ER0`–`ER2` and arithmetic flags are temporary; no live
value crosses a call. No change to interrupt masks, `ER3`–`ER6` or the
caller's return slot. Interrupts and calls grow below `0xffbdf8`.

`stock-binary` budget on the three MAIN builds below: follow both sides of
branches, include four bytes per call, register saves and inline dispatch
tables (dispatcher `0x2a6aa` consumes its return PC), through return or
shutdown sleep. The power path costs up to 84 bytes including its call;
scheduler including watchdog costs 10, not concurrent. In the simulated
bridge checkpoint, interrupt mode 2, TPU0 and external IRQ2 are enabled,
SCI interrupts off. Budget **both** TGI0A (6-byte exception frame + 2 saved)
and IRQ2 power loss (6 + up to 52) on top even if they don't coincide:
`0xffbdf8 - 84 - 8 - 58 = 0xffbd62`. That's 10,266 bytes above `0xff9548`,
the conservative end of [known allocations](../../data/upstream-allocations.toml).
The error path reclaims all 516 first. This conditional estimate isn't a
RAM ownership proof or a bound for other ISRs, reentry, other builds or
hardware faults. The wire test services TPU0, not a physical power loss.

## Reproduce privately

Use [H8SX binutils 2.47](../../CONTRIBUTING.md) and a private empty directory
outside **all** checkouts. Keep images, traces and every `--image` JSON
there: it contains stock bytes. Check SHA-256 of the official ZIP and decoded
MAIN/PANEL against the profile above. Never substitute a similar version.

From this repo, set `ZIP` to the archive, `OUT` to that private directory,
`MAIN` and `PANEL` to the verified decoded stock files, `STUDY` to a full
study checkout containing `c2b07344` (tested at `3f0f2057`), `FLASH` to
`rwjblue/891flash` at `553a81a8b29e37edca0042b5fefcda8c69a3e509` and
`PATCHER` to its offline `ft891patch` executable. Use absolute paths.
Run in Bash with full git history for the two archives:

```bash
set -euo pipefail
umask 077
git -C "$STUDY" archive c2b07344864539d213966020c3c8f00a793c2197 sim/web/patches | tar -x -C "$OUT"
git archive 702332a7eac06298cca1a77aafa686da5fd1a876 patches | tar -x -C "$OUT"
export FT891_RELAY_ARCHIVE="$OUT/sim/web/patches"
export FT891_FLASH_DIR="$FLASH" FT891_STUDY_DIR="$STUDY"
mise run check
mise -E h8 run verify-all panel-relay
FT891_RELAY_FULL=1 mise -E h8 run test-acceptance --zip "$ZIP" -j 1 panel-relay
mise -E h8 run build-patch patches/panel-relay/patch.toml --stackable --image "$MAIN" --out "$OUT/relay.json"
"$PATCHER" patch -target main -in "$MAIN" -patch "$OUT/relay.json" -out "$OUT/stock-relay.bin"
```

For the historical nine-mod comparison, use the **archived** sources. The
acceptance test pins the seven raw JSONs, the two [community files](../../data/891flash.toml)
and the recorded MAIN image. Build private guards separately, never edit
the archived JSONs. `dual-tx-meter` needs both stock inputs to build guards;
only MAIN is composed. No `build-version` embedding.

```bash
args=(-target main -in "$MAIN" -patch "$FLASH/patches/ft891_voltmeter.patch.json" -patch "$FLASH/patches/ft891_bandupdown.patch.json")
for p in key-bus menu-favorites idle-multi dual-tx-meter band-filters softkey-pages data-wide-default; do
  spec="$OUT/patches/$p/patch.toml"
  mise -E h8 run build-patch "$spec" --out "$OUT/$p.public.json"
  cmp "$OUT/$p.public.json" "$FT891_RELAY_ARCHIVE/$p.patch.json"
  images=(--image "$MAIN")
  if [[ $p == dual-tx-meter ]]; then images+=(--image "$PANEL"); fi
  mise -E h8 run build-patch "$spec" "${images[@]}" --stackable --out "$OUT/$p.json"
  args+=(-patch "$OUT/$p.json")
done
"$PATCHER" patch "${args[@]}" -out "$OUT/installed.bin"
"$PATCHER" patch "${args[@]}" -patch "$OUT/relay.json" -out "$OUT/installed-relay.bin"
shasum -a 256 "$OUT"/*.bin "$OUT/relay.json"
```

### Review fingerprints

Historical [#81](https://github.com/rwjblue/ft-891-patches/pull/81)
comparisons without embedded identity, **not** web outputs or a statement
about what's installed now. All MAIN files are 393,216 bytes. The recorded
nine-mod baseline uses `bandupdown` 1.1, not the [earlier trial](../../docs/bench-2026-12-12.md).
The separate `81cf2d04` pair uses `idle-multi` and `softkey-pages` 0.2
instead of 0.1. Compare within a pair, not by recipe `0CC-000QW3`.

| MAIN | SHA-256 |
| --- | --- |
| Stock | `ce63d753f453a4de60cde100afaa1da607779b22af7dbd037187277e506272a3` |
| Stock + relay only | `6989b88b3053e345e7113c0abbada82c03d3e572c0d182a9f1e5eb7b61639153` |
| Recorded nine-mod baseline | `c6c66ad1516b13a9b504e0d85d30119ba56be286199a485317e0a5217970c7f5` |
| Recorded selection + relay | `89cc520c62fd40e532e414fb3fa1b65d2fdeadaae611ba3b25c92f9a68044e07` |
| `81cf2d04` control | `886cecd715a285afbe883215742bab9347ec0e5052ebb60875e527227beac667` |
| `81cf2d04` + relay | `ced66998a096771fd8b9b908209850c2cb51a6c98369eccb7f4ad5e8596faa51` |

SHA-256 of private stackable `relay.json`: `3898eb0e78c015e780ab078a1e24d6aaf48adb10f97ce626915a1c1b6b5244bd`.
Hook: `ba9be272abb9ce8208653909467a39b0ce3b8c21159eeb3bb74a4226093d7af1`.
Body: `13f34efba6dc084b6b441ca01e0666b63662700f66990f7f5ea3716f92c86af6`.

## Evidence and limits

The host C test checks arithmetic only. The flat H8SX test runs `entry.s`
with stub services. The [acceptance suite](test_acceptance.py) runs built
MAIN instructions with stock PANEL for boot/LCD/CAT, then a silent synthetic
peer for bridge entry. The [wire fixture](wire.rs) reuses the study's SCI
registers and boot checkpoint. One RDR, TDR and shifter per direction;
16 ticks/bit, 176 ticks out. No queued input, USB, analog sampling, actual
PANEL loader or erase. These are `cpu` results, not `bench` results.

At 160 ticks in, 36 instructions/tick and zero TDRE lead, controls pass
18/32 bytes then lose the long replies after 32. With one/two bits of lead
they forward 33/34. The patch passes the 117-byte map and 1,030-byte reply.
The sweep varies CPU service, TDRE lead and 152–176 tick arrival spacing
with jitter. Forced queue exhaustion, CPU blackout and receive errors stop
forwarding in either direction. Lowest observed SP during transfer:
`0xffbde6`; on long power press: `0xffbdde`. Both versions reach the same
release wait; the fixture doesn't model completion of polled shutdown.

Ordinary acceptance uses stock and current builds and a 2 KiB synthetic
exchange. The archive variable adds the historical nine-mod pair. Full mode
uses 3,072 ordered 134-byte packets, all ACKs including end, adjusted total
and comparison of all 393,216 synthetic bytes using 1,024, 128 and 16 byte
reads in separate continuous sessions. Truncation, wrong geometry, count,
checksum, total and sum-preserving corruption must fail. Neither these
checks nor a successful `0x26` proves the loader will accept `0x52`.

## Future host decision, not a feature of 0.1

The [running-relay tests and host contract](identification.md) show why
neither a verified MAIN installation nor a passing map identifies the
current relay. At 174 ticks in, both MAIN loops pass the same 117 bytes;
only 0.1 forwards the full 1,030-byte test reply. No probe or qualified
identity. Ordinary PANEL operations retain short checksum verification,
including after a modified MAIN install. A qualified positive in the current
session would require both checksum and full readback. Never fall back
after a failed exchange.
