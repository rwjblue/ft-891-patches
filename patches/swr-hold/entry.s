	.h8300sx
	.include "include/meter_observer.inc"
	.include "include/swr_math.inc"
	.text
	.global _meter, _observe, _badge
_meter:
	OBS_WRAP stock_meter, state, .Lsample
_observe:
	jsr @stock_task:24
	stm.l er0-er1, @-er7
	stc ccr, r0l
	mov.w r0, @-er7

	; Fast path on quiet RX: loaded, idle (state[0..3] == 0), and on RX.
	mov.w @sh_cfg:24, r0
	cmp.w #0x5348, r0
	bne .Lobs_slow:8
	mov.l @state:24, er0
	bne .Lobs_slow:8
	btst #7, @wait_flags:24
	bne .Lobs_slow:8
.Lobs_ret:
	mov.w @er7+, r0
	ldc r0l, ccr
	ldm.l @er7+, er0-er1
	rts
.Lobs_slow:
	stm.l er2-er3, @-er7
	mov.l #state, er3
	bsr .Ltick:16
	ldm.l @er7+, er2-er3
	bra .Lobs_ret:8

; Phase: 0 idle, 1 collecting, 2 excluded until RX, 3 displaying.
	.equ PEAK, 1                  ; zero = missing, 10..99 = valid
	.equ TIME, 2                  ; gate settling on TX, lifetime on RX
	.equ HZ, 4
	.equ MODE, 8
	.equ VFO_ID, 9
	.equ SETTLE_MS, 30

; At the normal TX meter call only. The scheduler acquired AN1 and AN2
; this pass, before meter selection. Never treat an RM6 query as a sample.
.Lsample:
	mov.b @er3, r0l
	cmp.b #1, r0l
	bne .Lreturn
	mov.w @(TIME,er3), r0
	bne .Lreturn
	btst #2, @phdr:24
	beq .Lreturn
	bsr swr_hold_lookup_scale:16
	beq .Lreturn
.Lqualify:
	; Reject corrected readings that overflow the stock byte, even if
	; the helper would report a saturated ratio rather than an error.
	mov.b @reflected:24, r1l
	mov.b r1l, r0l
	mulxu.b r2l, r0
	btst #7, r0h
	bne .Lreturn
	mov.b @forward:24, r0l
	mov.b #1, r2h
	jsr @swr_sample:24
	cmp.b #255, r0l
	beq .Lreturn
	cmp.b #254, r0l
	bne .Lcompare
	mov.b #99, r0l
.Lcompare:
	mov.b @(PEAK,er3), r1l
	cmp.b r1l, r0l
	bls .Lreturn
	mov.b r0l, @(PEAK,er3)
.Lreturn:
	rts

; After the sequencer. Consume the scheduler's wrap-safe 1 ms delta
; exactly once per pass, including when the display isn't operating.
.Ltick:
	jsr @sh_ensure_loaded:24
	mov.b @sh_cfg+2:24, r0l
	beq .Lclear:16
	mov.b @er3, r0l
	btst #7, @wait_flags:24
	beq .Lrx:16
	cmp.b #2, r0l
	beq .Lreturn
	cmp.b #1, r0l
	beq .Lcheck
	mov.l #0x01000000+SETTLE_MS, er0
	mov.l er0, @er3
	RX_ID_SNAPSHOT HZ, MODE, VFO_ID
.Lcheck:
	bsr .Lunsafe:16
	bne .Lexclude
	mov.b @seq:24, r0l
	cmp.b #3, r0l
	bne .Lgap
	btst #2, @phdr:24
	beq .Lgap
	mov.w @(TIME,er3), r0
	beq .Lreturn
	bsr .Lage:16
	bhi .Lsave
	sub.w r0, r0
	bra .Lsave
.Lgap:
	mov.w #SETTLE_MS, r0
.Lsave:
	mov.w r0, @(TIME,er3)
	rts
.Lexclude:
	mov.b #2, r0l
	mov.b r0l, @er3
	rts
.Lrx:
	mov.b r0l, r0l
	beq .Ldone
	cmp.b #2, r0l
	beq .Lclear
	bsr .Lunsafe:16
	bne .Lclear
	btst #2, @phdr:24
	bne .Lclear
	mov.b @(PEAK,er3), r0l
	beq .Lclear
	mov.b @er3, r0l
	cmp.b #3, r0l
	beq .Lholding
	mov.b #3, r0l
	mov.b r0l, @er3
	jsr @sh_get_hold_ms:24
	bra .Lsave
.Lholding:
	mov.w @(TIME,er3), r0
	bsr .Lage
	bhi .Lsave
.Lclear:
	sub.l er0, er0
	mov.l er0, @er3
.Ldone:
	rts
.Lage:
	TIMER_AGE_MS_SUB
	rts
.Lunsafe:
	mov.b @swr_flags:24, r0l
	and.b #0x40, r0l            ; hardware fault, not the HI-SWR overlay
	bne .Ldone
	mov.b @atas:24, r0l
	and.b #0xb0, r0l
	bne .Ldone
	btst #7, @tuner:24
	bne .Ldone
	btst #7, @mode_flags:24
	bne .Ldone
	mov.b @seq:24, r0l
	cmp.b #10, r0l
	bhs .Lfault
	bra swr_hold_rx_id_matches:8
.Lfault:
	mov.b #1, r0l
	rts

	RX_ID_DEFINE_MATCHES swr_hold_rx_id_matches, HZ, MODE, VFO_ID
	SWR_DEFINE_LOOKUP_SCALE swr_hold_lookup_scale

_badge:
	mov.b r0l, r0l
	bne .Loff
	mov.b @state:24, r0l
	cmp.b #3, r0l
	bne .Loff
	mov.b @state+PEAK:24, r0l
	extu.w r0
	mov.b #10, r1l
	divxu.b r1l, r0
	mov.l #0x80302e30, er1
	add.b r0h, r1l
	mov.w e1, r2
	add.b r0l, r2l
	mov.w r2, e1
	mov.l er1, er2
	mov.l #0x80535752, er0
	rts
.Loff:
	sub.l er0, er0
	rts
