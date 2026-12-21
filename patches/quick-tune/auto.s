; Observe only meter_update_task's TX path (never CAT RM6). MAIN 01-10
; samples AN1 then AN2 in the same scheduler pass, before meter selection.
; The TX Bus countdown identifies missed meter pulses; the scheduler clock
; independently bounds sample gaps and elapsed time across byte wrap.
	.h8300sx
	.include "include/swr_math.inc"
	.text
	.global qt_observe
	.equ CLOCK, 1
	.equ LAST_TICKS, 2
	.equ ELAPSED, 4
	.equ INTERVALS, 6
	.equ ARMED, 7
	.equ LOW, 8
	.equ HIGH, 9
	.equ PEAK, 10
	.equ GROUP, 11

qt_observe:
	mov.l #qt_auto, er3
	mov.b @tx_rx_seq_state:24, r0l
	cmp.b #3, r0l
	bne .Llost:16
	btst #7, @wait_display_flags:24
	beq .Llost:16
	btst #2, @io_phdr:24
	beq .Llost:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	mov.w @(LAST_TICKS, er3), r1
	mov.w r0, @(LAST_TICKS, er3)
	sub.w r0, r1
	mov.b @(CLOCK, er3), r2l
	mov.b @tick_prev_isr_count:24, r0l
	mov.b r0l, @(CLOCK, er3)
	sub.b r2l, r0l
	beq .Lgap:16
	cmp.b #15, r0l
	bhi .Lgap:16
	cmp.w #1, r1
	bne .Lgap:16
	extu.w r0
	mov.w @(ELAPSED, er3), r1
	add.w r0, r1
	mov.w r1, @(ELAPSED, er3)
	mov.b @(INTERVALS, er3), r0l
	inc.b r0l
	mov.b r0l, @(INTERVALS, er3)
	mov.b @(ARMED, er3), r0h
	bne .Lsample
	; First 500 ms are for carrier startup, not evidence of stability.
	cmp.b #50, r0l
	blo .Lreturn:16
	cmp.w #500, r1
	blo .Lreturn:16
	mov.b #1, r0l
	mov.b r0l, @(ARMED, er3)
.Lsample:
	mov.b @swr_display_flags:24, r0l
	and.b #0x58, r0l
	bne .Linvalid:16
	bsr qt_scale:16
	beq .Linvalid:16
	mov.b @forward:24, r0l
	mov.b @reflected:24, r1l
	mov.b #1, r2h
	jsr @swr_sample:24
	cmp.b #255, r0h            ; no valid pair or calibration
	beq .Linvalid:16

	; A falling forward level can mimic a good ratio during foldback.
	; Require at least 80% of the highest qualified forward indication.
	mov.b @forward:24, r1l
	mov.b @(PEAK, er3), r2l
	cmp.b r2l, r1l
	bls .Lcompare
	mov.b r1l, @(PEAK, er3)
.Lcompare:
	mov.b #5, r1h
	mulxu.b r1h, r1
	extu.w r2
	shll.w #2, r2
	cmp.w r2, r1
	blo .Linvalid:16
	cmp.b #15, r0h             ; ceiling; includes HIGH
	bhi .Linvalid:16
	mov.b @power_group:24, r1l
	mov.b @(GROUP, er3), r1h
	cmp.b r1h, r1l
	bne .Lseed
	mov.b @(LOW, er3), r1l
	beq .Lseed
	mov.b @(HIGH, er3), r1h
	cmp.b r0l, r1l
	bls .Lmin
	mov.b r0l, r1l
.Lmin:
	cmp.b r0h, r1h
	bhs .Lmax
	mov.b r0h, r1h
.Lmax:
	mov.b r1l, @(LOW, er3)
	mov.b r1h, @(HIGH, er3)
	sub.b r1l, r1h
	cmp.b #1, r1h
	bhi .Lseed                 ; compare with the whole window, not last pair
	mov.b @(INTERVALS, er3), r0l
	cmp.b #50, r0l
	blo .Lreturn
	mov.w @(ELAPSED, er3), r0
	cmp.w #500, r0
	blo .Lreturn
	mov.w #0x0107, r0
	jmp @tx_call:24
.Linvalid:
	sub.w r0, r0
.Lseed:
	mov.b r0l, @(LOW, er3)
	mov.b r0h, @(HIGH, er3)
	mov.b @power_group:24, r0l
	mov.b r0l, @(GROUP, er3)
	sub.w r0, r0
	mov.w r0, @(ELAPSED, er3)
	mov.b r0l, @(INTERVALS, er3)
.Lreturn:
	rts
.Llost:
	sub.w r0, r0
	mov.w r0, @(LAST_TICKS, er3)
.Lgap:
	sub.l er0, er0
	mov.l er0, @(ELAPSED, er3)
	mov.l er0, @(LOW, er3)
	rts

	SWR_DEFINE_LOOKUP_SCALE qt_scale
