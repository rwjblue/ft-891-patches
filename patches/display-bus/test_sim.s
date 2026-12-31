	.h8300sx
	.data
	.global display_slots, display_slots_ext
display_slots: .long -1, -1, -1, -1, -1, -1, -1, -1, client_a  ; ninth word past table must not run
display_slots_ext: .long -1, -1, -1, -1, -1, -1, -1, -1, client_a ; ninth word past ext table must not run
	.align 2
client_a:
	mov.b #1, r0l
	mov.b r0l, @(1:16, er1)
	bra .Lclobber
client_b:
	mov.b @(1:16, er1), r0l
	add.b #2, r0l
	mov.b r0l, @(1:16, er1)
.Lclobber:
	sub.l er0, er0
	sub.l er1, er1
	sub.l er2, er2
	sub.l er3, er3
	rts
frame: .byte 0x20, 0
calls: .byte 0

	.text
	.global _main, memcmp_and_copy_short
	.macro dispatch expected
	mov.l #0xffffffff, er0
	mov.l #frame, er1
	mov.l #0x12345678, er2
	mov.l #0x76543210, er3
	ldc #1, ccr
	jsr @_display_operating_frame:24
	bcc .Lfail:16
	cmp.l er6, er7
	bne .Lfail:16
	mov.b @frame+1:24, r0l
	cmp.b #\expected, r0l
	bne .Lfail:16
	.endm
_main:
	mov.l er7, er6
	dispatch 0
	mov.l #0x40001, er0
	mov.l er0, @display_slots:24
	mov.l #0x60000, er0
	mov.l er0, @display_slots+4:24
	dispatch 0
	mov.l #client_b, er0
	mov.l er0, @display_slots+4:24
	dispatch 2
	mov.l #client_a, er0
	mov.l er0, @display_slots:24
	dispatch 3
	mov.l #client_b, er0
	mov.l er0, @display_slots+8:24
	dispatch 5
	mov.l #client_b, er0
	mov.l er0, @display_slots+12:24
	dispatch 7
	mov.l #client_b, er0
	mov.l er0, @display_slots+16:24
	dispatch 9
	mov.l #client_b, er0
	mov.l er0, @display_slots+20:24
	dispatch 11
	mov.l #client_b, er0
	mov.l er0, @display_slots+24:24
	dispatch 13
	mov.l #client_b, er0
	mov.l er0, @display_slots+28:24
	dispatch 15
	mov.l #client_b, er0
	mov.l er0, @display_slots_ext:24
	dispatch 17
	mov.l #client_b, er0
	mov.l er0, @display_slots_ext+28:24
	dispatch 19
	mov.b #0x43, r0l
	mov.b r0l, @frame:24
	dispatch 19
	mov.b @calls:24, r0l
	cmp.b #13, r0l
	bne .Lfail
	sub.l er0, er0
	rts

memcmp_and_copy_short:
	bcc .Lfail
	cmp.l #0xffffffff, er0
	bne .Lfail
	cmp.l #frame, er1
	bne .Lfail
	cmp.l #0x12345678, er2
	bne .Lfail
	cmp.l #0x76543210, er3
	bne .Lfail
	mov.b @calls:24, r0l
	inc.b r0l
	mov.b r0l, @calls:24
	ldc #1, ccr
	rts
.Lfail:
	mov.b #1, r0l
	rts
