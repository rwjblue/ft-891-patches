; MAIN 01-10, ABI 1. Foreground only. Not a scheduler entry hook: boot,
; alignment and the update-mode service loop must not call plug-ins.
	.h8300sx
	.text
	.global _lc_cancel
	.global _lc_scheduler

; Fixed public entry at 0x48220. Queue the first nonzero reason (r0l).
; No callbacks here, even when called by a handler. Clobbers r0h, CCR.
_lc_cancel:
	mov.b @lc_pending:24, r0h
	bne .Lreturn
	mov.b r0l, @lc_pending:24
.Lreturn:
	rts

_lc_scheduler:
	jsr @scheduler_and_timers_task:24
; Save the *result* of stock. STM/LDM leave CCR alone.
	stm.l er0-er1, @-er7
	stc ccr, r0l
	mov.w r0, @-er7
; Fast path on quiet 1 ms passes (9/10 passes): initialized, no pending
; cancel, and no 10 ms slow tick.
	mov.w @lc_initialized:24, r0	; r0h=lc_initialized, r0l=lc_pending
	cmp.w #0x0100, r0
	bne .Llc_slow:8
	btst #0, @dial_motion_flags:24
	bne .Llc_slow:8
.Llc_ret:
	mov.w @er7+, r0
	ldc r0l, ccr
	ldm.l @er7+, er0-er1
	rts

.Llc_slow:
	stm.l er2-er3, @-er7
	stm.l er4-er6, @-er7
; Snapshot before callbacks so a request from any phase waits one pass.
	mov.b @lc_pending:24, r6h
	sub.b r0l, r0l
	mov.b r0l, @lc_pending:24
	mov.b @lc_initialized:24, r0l
	bne .Lcancel
	mov.b #1, r0l
	mov.b r0l, @lc_initialized:24
	sub.w r4, r4		; INIT
	bsr .Ldispatch:16
.Lcancel:
	mov.b r6h, r4h
	beq .Ltick
	mov.b #2, r4l		; CANCEL(reason)
	bsr .Ldispatch:16
	mov.b #3, r4l		; CLEANUP(reason) after all cancels
	bsr .Ldispatch:16
.Ltick:
	btst #0, @dial_motion_flags:24
	beq .Lrestore
	mov.w #1, r4		; TICK: one stock slow pulse, no catch-up
	bsr .Ldispatch:16
.Lrestore:
	ldm.l @er7+, er4-er6
	ldm.l @er7+, er2-er3
	bra .Llc_ret:8

; Immutable, ordered tables (base slots 0..7, then extended slots 8..15).
; ABI clients preserve er4-er6 and SP. Uses direct jsr @er1 with zero extra
; stack depth compared to 1.0.0. Build-time audit checks that a pointer
; targets placed code. Runtime range/alignment checks are not a substitute
; for checking the stack.
.Ldispatch:
	mov.l #lc_handlers, er5
.Lslot:
	mov.l @er5+, er1
	cmp.l #0x40000, er1
	blo .Lnext:8
	cmp.l #0x60000, er1
	bhs .Lnext:8
	btst #0, r1l
	bne .Lnext:8
	mov.w r4, r0
	jsr @er1
.Lnext:
	cmp.l #lc_handlers+32, er5
	beq .Lext:8
	cmp.l #lc_handlers_ext+32, er5
	bne .Lslot:8
	rts
.Lext:
	mov.l #lc_handlers_ext, er5
	bra .Lslot:8
