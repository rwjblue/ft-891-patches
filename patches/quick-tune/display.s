; Display Bus slot 1: ER1 points one byte before the 0x20 payload.
	.h8300sx
	.text
	.global _qt_operating_text
	.equ OP_FLAGS, 8
	.equ TOP_CENTER, 153

_qt_operating_text:
	; Yield to every earlier overlay, including HI-SWR, WAIT and Favorites.
	mov.b @(OP_FLAGS:16, er1), r0l
	and.b #0x67, r0l
	bne .Ldone:16
	mov.b @swr_display_flags:24, r0l
	and.b #0x50, r0l
	bne .Ldone:16
	mov.w @tx_abi:24, r0
	cmp.w #0x5401, r0
	bne .Ldone:16
	mov.w #0x0103, r0      ; Quick Tune feedback (TX Bus 0.2 returns zero)
	jsr @tx_call:24
	cmp.w #0, r0
	beq .Ldone:16
	blt .Lstopped

	; Round up the bus's real timer: 1..100 ticks -> 1s, never show 0s.
	mov.b @qt_auto:24, r2l
	beq .Lfixed
	mov.l #0x20415554, er2 ; " AUT"
	mov.w #0x4f20, r3     ; "O "
	bra .Lprefix
.Lfixed:
	mov.l #0x2054554e, er2 ; " TUN"
	mov.w #0x4520, r3     ; "E "
.Lprefix:
	mov.l er2, @(TOP_CENTER:16, er1)
	mov.w r3, @(TOP_CENTER+4:16, er1)
	mov.b #'0', r2l
.Lsecond:
	inc.b r2l
	sub.w #100, r0
	bhi .Lsecond
	mov.b #'s', r2h
	cmp.b #':', r2l
	blo .Lsingle
	mov.b #'1', r2h
	add.b #-10, r2l
	cmp.b #':', r2l
	blo .Ltwo
	inc.b r2h
	add.b #-10, r2l
.Ltwo:
	mov.w r2, @(TOP_CENTER+6:16, er1)
	mov.w #0x7320, r2     ; "s "
	bra .Lsuffix
.Lsingle:
	mov.b r2l, @(TOP_CENTER+6:16, er1)
	mov.b r2h, @(TOP_CENTER+7:16, er1)
	mov.w #0x2020, r2
.Lsuffix:
	mov.w r2, @(TOP_CENTER+8:16, er1)
	bra .Lenable

.Lstopped:
	mov.l #text_timeout, er2
	cmp.w #-1, r0
	beq .Lcopy
	mov.l #text_cancel, er2
	cmp.w #-2, r0
	beq .Lcopy
	mov.l #text_interrupt, er2
	cmp.w #-3, r0
	beq .Lcopy
	mov.l #text_stable, er2
	cmp.w #-5, r0
	beq .Lcopy
	mov.l #text_stopped, er2
.Lcopy:
	mov.l er1, er3
	add.l #TOP_CENTER, er3
	mov.b #10, r0h
.Lnext:
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	dec.b r0h
	bne .Lnext
.Lenable:
	mov.b @(OP_FLAGS:16, er1), r0l
	or.b #2, r0l
	mov.b r0l, @(OP_FLAGS:16, er1)
.Ldone:
	rts

	.section .rodata
text_timeout:   .ascii " TIMEOUT  "
text_cancel:    .ascii "  CANCEL  "
text_interrupt: .ascii "INTERRUPT "
text_stable:    .ascii "  STABLE  "
text_stopped:   .ascii " STOPPED  "
