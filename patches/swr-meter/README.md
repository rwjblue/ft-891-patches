# SWR meter (`swr-meter`)

> **Radio tested (`1.0.0`).** Exercised live on a physical FT-891 on [2026-12-26 (Dist 20 `09KJQ1GK3M`)](../../docs/bench-2026-12-26.md) via `swr-hold` and `swr-sweep`.

This is a pure MAIN arithmetic helper for [SWR Sweep](https://github.com/rwjblue/ft-891-patches/issues/101).
It has no stock caller. The ATAS and replay **host models** use the same
[reference](swr_meter.h). [Manual SWR Plot](../swr-plot/README.md) calls the raw entry. ATAS firmware is unchanged.

## Calls

MAIN 01-10, 104 bytes at 0x48600. No hooks, static RAM, FRAM or PANEL code.
Both entries take forward counts in r0l and reflected counts in r1l. They
clobber er0–er2 and CCR. The corrected entry uses one nested call. On return,
r0l is the floor and r0h the ceiling of 10 × (F + R) / (F − R).

- `_swr_corrected` (+2) accepts an already corrected byte. It preserves
  [ATAS](../atas-tune/README.md) semantics: floor for coarse capture, ceiling
  for settled decisions, 99 for readings above 9.9 or R ≥ F, 255 for F < 10.
  It **cannot** recover information lost in the stock correction.
- `_swr_sample` (+0) accepts raw bytes, Q7 correction in r2l and explicit
  qualification in r2h. Use the ceiling for synthetic replay. Compare
  F × 128 with R × correction without first truncating to a byte. Even a
  fractional count can affect a threshold. Both result bytes are 255 for
  missing qualification (anything except 1), forward below 10, full-scale
  input or zero/erased correction. Both are 254 for R ≥ F after correction
  or a ratio above 9.9. Never treat either sentinel as a minimum. Replay
  shows gaps for both. High readings aren't permission to continue a sweep.

A caller must establish scale validity for the band, point identity, fresh
paired conversions, settling and absence of foldback **before** qualification.
The passive plot filters stock detector indications, not calibrated
acquisition results. It never makes TX decisions. See the [stock meter experiment](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/studies/tx-meters.md#when-a-zero-is-not-a-match)
for why neither a displayed zero nor a stale RAM pair establishes a match.
