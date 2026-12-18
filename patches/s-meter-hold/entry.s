	.h8300sx
	.include "include/meter_observer.inc"
	.text
	.global _meter, _observe, _badge
_meter:
	OBS_WRAP stock_meter, state, .Lsample
_observe:
	OBS_WRAP stock_task, state, .Ltick

; 0 idle, 1 RX settling, 2 listening, 3 keyed (including expired).
	.equ INDEX, 1
	.equ TIME, 2
	.equ HZ, 4
	.equ MODE, 8
	.equ VFO_ID, 9
	.equ FROZEN, 10
	.equ RING, 12
	.equ BUCKETS, 50
	.equ STEP_MS, 100
	.equ HOLD_MS, 5000
	.equ RECOVER_MS, 100

; Stock has updated the RX display byte (including the FM path).
; Store columns + 1 so valid no-signal and no sample stay distinct.
.Lsample:
	mov.b @er3, r0l
	cmp.b #2, r0l
	bne .Ldone
	btst #7, @wait_flags:24
	bne .Ldone
	mov.b @rx_bar:24, r0l
	mov.b #98, r1l
	mulxu.b r1l, r0
	add.w #128, r0
	inc.b r0h
	mov.b @(INDEX,er3), r1l
	extu.w r1
	extu.l er1
	add.l er3, er1
	mov.b @(RING,er1), r0l
	cmp.b r0l, r0h
	bls .Ldone
	mov.b r0h, @(RING,er1)
.Ldone:
	rts

; Run after synth refresh, once per normal pass. Check the stable RX
; identity, not the frequency chosen by split for the transmission.
.Ltick:
	mov.b @mode_flags:24, r0l
	and.b #0x88, r0l
	bne .Lreset
	mov.b @popup:24, r0l
	and.b #0xf8, r0l
	bne .Lreset
	mov.b @list_flags:24, r0l
	and.b #0x90, r0l
	bne .Lreset
	mov.b @special:24, r0l
	and.b #0x82, r0l
	bne .Lreset
	btst #7, @cw_list:24
	bne .Lreset
	btst #1, @scope:24
	bne .Lreset
	btst #7, @scan:24
	bne .Lreset
	mov.w @boot_mute:24, r0
	bne .Lreset
	mov.b @er3, r2l
	beq .Lstart
	bsr smeter_rx_id_matches:16
	beq .Lvalid
.Lreset:
	sub.l er0, er0
	mov.l er0, @er3
	mov.b r0l, @(FROZEN,er3)
	rts
.Lvalid:
	btst #7, @wait_flags:24
	bne .Ltx:16
	cmp.b #3, r2l
	beq .Lstart
	bsr .Lready:16
	bne .Lreset
	bsr .Lage:16
	bhi .Lsave:16
	cmp.b #2, r2l
	beq .Lroll:16
	mov.b #2, r2l
	mov.b r2l, @er3
	mov.w #STEP_MS, r0
	bra .Lsave:16
.Lstart:
	btst #7, @wait_flags:24
	bne .Lreset
	bsr .Lready:16
	bne .Lreset
	mov.l #0x01000000+RECOVER_MS, er0
	mov.l er0, @er3
	RX_ID_SNAPSHOT HZ, MODE, VFO_ID
	sub.l er0, er0
	mov.w r0, @(FROZEN,er3)
	mov.l #state+RING, er1
	mov.b #13, r2l               ; 50 slots and two pad bytes
.Lwipe:
	mov.l er0, @er1
	adds #4, er1
	dec.b r2l
	bne .Lwipe
	rts
.Lready:
	mov.b @seq:24, r0l
	bne .Lret
	btst #2, @phdr:24
.Lret:
	rts
.Lage:
	mov.w @(TIME,er3), r0
	TIMER_AGE_MS_SUB
	rts

; Carry lateness to the next bucket. The 8-bit delta can cross at most
; three boundaries; no loop depends on the age of an old sample.
.Lroll:
	sub.l er1, er1
	mov.b @(INDEX,er3), r1l
.Ladvance:
	inc.b r1l
	cmp.b #BUCKETS, r1l
	blo .Lempty
	sub.b r1l, r1l
.Lempty:
	sub.b r2l, r2l
	mov.b r2l, @(state+RING:32,er1)
	add.w #STEP_MS, r0
	ble .Ladvance
	mov.b r1l, @(INDEX,er3)
.Lsave:
	mov.w r0, @(TIME,er3)
	rts

.Ltx:
	cmp.b #3, r2l
	beq .Lheld
	cmp.b #2, r2l
	bne .Lreset:16
	mov.l #state+RING, er1
	sub.b r0l, r0l
	mov.b #BUCKETS, r2l
.Lmax:
	mov.b @er1+, r0h
	cmp.b r0h, r0l
	bhs .Lnext
	mov.b r0h, r0l
.Lnext:
	dec.b r2l
	bne .Lmax
	mov.b r0l, @(FROZEN,er3)
	mov.b #3, r0l
	mov.b r0l, @er3
	mov.w #HOLD_MS, r0
	bra .Lsave
.Lheld:
	bsr .Lage:16
	bhi .Lsave
	sub.w r0, r0
	mov.b r0l, @(FROZEN,er3)
	bra .Lsave

; S1, S3, S5, S7, S9 centers at 2,14,26,38,50 columns, then
; 6 columns per 10 dB. Round midpoint ties up, cap at +60.
_badge:
	mov.b r0l, r0l
	beq .Loff
	mov.b @state:24, r0l
	cmp.b #3, r0l
	bne .Loff
	mov.b @state+FROZEN:24, r0l
	beq .Loff
	cmp.b #1, r0l
	beq .Lzero
	extu.w r0
	mov.b #6, r1l
	divxu.b r1l, r0
	inc.b r0l
	cmp.b #9, r0l
	bls .Lunit
	cmp.b #15, r0l
	bls .Lover
	mov.b #15, r0l
.Lover:
	add.b #-9, r0l
	mov.l #0xc02b3030, er1
	add.b r0l, r1h
	mov.l #0xe0533920, er0
	bra .Lcompact
.Lzero:
	sub.b r0l, r0l
.Lunit:
	mov.l #0xe0533020, er1
	add.b r0l, r1h
	mov.l #0xe0504b20, er0
.Lcompact:
	mov.l er1, er2
	rts
.Loff:
	sub.l er0, er0
	rts

	RX_ID_DEFINE_MATCHES smeter_rx_id_matches, HZ, MODE, VFO_ID
