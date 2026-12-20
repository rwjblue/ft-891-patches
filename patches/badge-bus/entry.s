; Display Bus slot 2, ER1 at the opcode. Only write whole status records.
	.h8300sx
	.text
	.global _badge_frame
_badge_frame:
	mov.b @er1, r0l
	cmp.b #0x20, r0l
	bne .Lreturn
	btst #7, @radio_mode:24       ; alignment
	bne .Lreturn
	btst #1, @tuner_flags:24      ; scope may reuse an old buffer
	bne .Lreturn
	mov.b @(8:16,er1), r0l
	and.b #0x63, r0l              ; QMB, DSP, center popups and warnings
	beq .Lbegin
.Lreturn:
	rts
.Lbegin:
	stm.l er4-er6, @-er7
	mov.l er1, er4
	adds #1, er4                  ; payload base
	mov.l #badge_slots, er5
	mov.l #last_position, er6
.Lnext:
	mov.l @er5+, er3
	cmp.l #0x40000, er3
	blo .Lskip:16
	cmp.l #0x60000, er3
	bhs .Lskip:16
	btst #0, r3l
	bne .Lskip:16
	mov.b @(12:16,er4), r0l
	and.b #0x10, r0l              ; RX = 0, TX = 0x10
	jsr @er3
	mov.l er0, er0                ; ER0 = top, ER1 = bottom, ER2 = compact
	bpl .Lwithdraw
	mov.l er5, @-er7
	mov.l er1, er1
	bmi .Lpair
	mov.l er0, er2                ; single-row request
	stm.l er0-er2, @-er7
	bra .Lsingle
.Lpair:
	stm.l er0-er2, @-er7
	mov.l #.Lpairs, er5
	mov.b #0x80, r2h
	bsr .Lchoose:16
	mov.b r2l, r2l
	beq .Lcompact
	mov.b r2l, @er6
	bclr #7, r2l
	extu.w r2
	extu.l er2
	mov.l er2, er3
	add.l er4, er3
	ldm.l @er7+, er0-er2
	mov.l er0, @er3
	mov.l er1, @(4:16,er3)
	bra .Lpop
.Lcompact:
	mov.l @(8:16,er7), er0
	bpl .Lnone
.Lsingle:
	mov.l #.Lsingles, er5
	sub.b r2h, r2h
	bsr .Lchoose:16
	mov.b r2l, r2l
	beq .Lnone
	mov.b r2l, @er6
	extu.w r2
	extu.l er2
	mov.l er2, er3
	add.l er4, er3
	ldm.l @er7+, er0-er2
	mov.l er2, @er3
	bra .Lpop
.Lnone:
	ldm.l @er7+, er0-er2
	mov.l @er7+, er5
.Lwithdraw:
	sub.b r0l, r0l
	mov.b r0l, @er6
	bra .Lskip
.Lpop:
	mov.l @er7+, er5
.Lskip:
	adds #1, er6
	cmp.l #badge_slots+32, er5
	blo .Lnext:16
	ldm.l @er7+, er4-er6
	rts

; First legal offset unless our prior placement of the same height still
; fits. A corrupt hint can't cause an out-of-range read or write. Recheck
; visibility against this frame, including grants to preceding clients.
.Lchoose:
	sub.b r2l, r2l
	sub.l er3, er3
.Lcandidate:
	mov.b @er5+, r3l
	beq .Ldone
	cmp.b #80, r3l
	blo .Lvisible
	cmp.b #84, r3l
	bhi .Lvisible
	mov.b @(7:16,er4), r0l
	btst #2, r0l                  ; top-right status spans R0/R1
	bne .Lcandidate
	cmp.b #80, r3l
	bne .Lvisible
	mov.w @volt_hook_target:24, r0
	cmp.w #0xf130, r0             ; live voltmeter's MAIN call to 0x2f130
	beq .Lcandidate
.Lvisible:
	mov.l er4, er0
	add.l er3, er0
	mov.b @er0, r1l
	bmi .Lcandidate
	mov.b r2h, r2h
	beq .Lfits
	mov.b @(4:16,er0), r1l
	bmi .Lcandidate
.Lfits:
	mov.b r3l, r1l
	or.b r2h, r1l
	mov.b r2l, r2l
	bne .Lprior
	mov.b r1l, r2l
.Lprior:
	mov.b @er6, r1h
	cmp.b r1h, r1l
	bne .Lcandidate
	mov.b r1l, r2l
.Ldone:
	rts

	.section .rodata
.Lpairs:   .byte 60,88,64,84,68,92,56,80,0
.Lsingles: .byte 64,88,68,92,60,84,72,96,56,80,0
