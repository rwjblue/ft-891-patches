; MAIN 01-10. Dispatch completed 0x20 frames before the stock comparison.
	.h8300sx
	.text
	.global _display_operating_frame
_display_operating_frame:
	stm.l er0-er3, @-er7
	stc ccr, r0l
	mov.w r0, @-er7
	stm.l er4-er6, @-er7
	mov.b @er1, r0l
	cmp.b #0x20, r0l
	bne .Lrestore
	mov.l er1, er5
	mov.l #display_slots, er6
.Lnext:
	mov.l @er6+, er0
	cmp.l #0x40000, er0
	blo .Ladvance
	cmp.l #0x60000, er0
	bhs .Ladvance
	btst #0, r0l
	bne .Ladvance
	mov.l er5, er1
	jsr @er0
.Ladvance:
	cmp.l #display_slots+20, er6
	blo .Lnext
.Lrestore:
	ldm.l @er7+, er4-er6
	mov.w @er7+, r0
	ldc r0l, ccr
	ldm.l @er7+, er0-er3
	jmp @memcmp_and_copy_short:24
