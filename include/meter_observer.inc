; Shared H8SX observer wrapper, RX-identity snapshot/comparison, and
; elapsed-ms timer aging helpers (swr-hold, s-meter-hold).
;
; Original code (MIT). Included via `.include "include/meter_observer.inc"`
; (assembled with `-I <repo_root>`).

; ---------------------------------------------------------------------------
; OBS_WRAP target, state_sym, observer
;   Call the displaced stock routine once, then observe its result without
;   changing stock return registers or CCR. Foreground-only.
;   Uses `stc ccr, r0l` + `mov.w r0, @-er7` to avoid the H8SX simulator
;   `stc ccr, @-er7` hazard.
; ---------------------------------------------------------------------------
.macro OBS_WRAP target, state_sym, observer
	jsr	@\target:24
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	mov.l	#\state_sym, er3
	bsr	\observer:16
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts
.endm

; ---------------------------------------------------------------------------
; RX_ID_SNAPSHOT [hz_off=HZ], [mode_off=MODE], [vfo_off=VFO_ID]
;   Snapshot rx_hz, rx_mode, and vfo into state struct at er3.
;   Clobbers:  er0
;   Preserves: er1..er6, sp
;   Symbols:   rx_hz, rx_mode, vfo
; ---------------------------------------------------------------------------
.macro RX_ID_SNAPSHOT hz_off=HZ, mode_off=MODE, vfo_off=VFO_ID
	mov.l	@rx_hz:24, er0
	mov.l	er0, @(\hz_off, er3)
	mov.b	@rx_mode:24, r0l
	mov.b	r0l, @(\mode_off, er3)
	mov.b	@vfo:24, r0l
	mov.b	r0l, @(\vfo_off, er3)
.endm

; ---------------------------------------------------------------------------
; RX_ID_DEFINE_MATCHES [label], [hz_off=HZ], [mode_off=MODE], [vfo_off=VFO_ID]
;   Compare current rx_hz, rx_mode, and vfo against snapshot at er3.
;   Output:    Z set iff all three match; Z clear on mismatch.
;   Clobbers:  er0, er1
;   Preserves: er2..er6, sp
;   Symbols:   rx_hz, rx_mode, vfo
; ---------------------------------------------------------------------------
.macro RX_ID_DEFINE_MATCHES label=rx_id_matches, hz_off=HZ, mode_off=MODE, vfo_off=VFO_ID
	.text
	.align 2
\label:
	mov.l	@rx_hz:24, er0
	mov.l	@(\hz_off, er3), er1
	cmp.l	er1, er0
	bne	.Lrxid_done_\@:8
	mov.b	@rx_mode:24, r0l
	mov.b	@(\mode_off, er3), r1l
	cmp.b	r1l, r0l
	bne	.Lrxid_done_\@:8
	mov.b	@vfo:24, r0l
	mov.b	@(\vfo_off, er3), r1l
	cmp.b	r1l, r0l
.Lrxid_done_\@:
	rts
.endm

; ---------------------------------------------------------------------------
; TIMER_AGE_MS_SUB
;   Subtract zero-extended @elapsed_ms:24 from 16-bit timer in r0.
;   Output:    r0 = r0 - elapsed_ms, CCR flags set by sub.w (`bhi` => > 0).
;   Clobbers:  r0, r1
;   Preserves: er2..er6, sp
;   Symbols:   elapsed_ms
; ---------------------------------------------------------------------------
.macro TIMER_AGE_MS_SUB
	mov.b	@elapsed_ms:24, r1l
	extu.w	r1
	sub.w	r1, r0
.endm
