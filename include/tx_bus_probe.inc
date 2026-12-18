; Shared H8SX helper for probing optional TX-Bus (Quick Tune + SWR Sweep).
;
; Original code (MIT). Included via `.include "include/tx_bus_probe.inc"`
; (assembled with `-I <repo_root>`). Patches stay independently installable at
; runtime while sharing one source of truth for TX-Bus busy detection.

; ---------------------------------------------------------------------------
; TX_BUS_DEFINE_IS_BUSY [label]
;   Probes optional tx-bus ABI headers at tx_abi (0x42500):
;     - Quick Tune (0x5401): tx_call(0x0100) status
;     - SWR Sweep  (0x5301): tx_call(0x0200) status
;
;   Output:    r0l = 0 (Z set) if TX-Bus is absent or idle across both owners;
;              r0l != 0 (Z clear) if either owner is active.
;   Clobbers:  r0 only (matches tx_call status contract).
;   Preserves: er1..er6, sp.
;   Symbols:   tx_abi, tx_call
; ---------------------------------------------------------------------------
.macro TX_BUS_DEFINE_IS_BUSY label=tx_bus_is_busy
	.text
	.align 2
\label:
	mov.w	@tx_abi:24, r0
	cmp.w	#0x5401, r0
	bne	.Ltxb_idle_\@:8
	mov.w	#0x0100, r0		; status only: Quick Tune
	jsr	@tx_call:24
	mov.b	r0l, r0l
	bne	.Ltxb_done_\@:8
	mov.w	@tx_abi+2:24, r0
	cmp.w	#0x5301, r0
	bne	.Ltxb_idle_\@:8
	mov.w	#0x0200, r0		; status only: Sweep extension
	jsr	@tx_call:24
	mov.b	r0l, r0l
	rts
.Ltxb_idle_\@:
	sub.b	r0l, r0l
.Ltxb_done_\@:
	rts
.endm
