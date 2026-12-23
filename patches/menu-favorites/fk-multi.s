; MULTI is independent of the plain layout. FKM2 belongs to the installed
; rotation hook and the F + MULTI binding handler, not to a saved M record.
	.h8300sx
	.text
	.align 2
	.global fk_extra_row, fk_multi_slot, fk_multi_allowed, fk_multi_binding

; Nonzero C cursor. ER3 = verified MODEKEYS row or zero. Return ER0 = row
; or zero, with R2L the remaining distance past END in the latter case.
fk_extra_row:
	mov.l er3, er0
	bne .Lplain
	jsr @fk_hybrid_available:24
	bne .Lnot_hybrid
	dec.b r2l
	bne .Lhyb_p2
	mov.l #.Lhyb_mk, er0
	rts
.Lhyb_p2:
	dec.b r2l
	bne .Lhyb_multi
	mov.l #.Lhyb_pg, er0
	rts
.Lhyb_multi:
	bsr .Lavailable:16
	bne .Lend
	mov.l #.Lafter_hybrid, er0
	bra .Lmulti
.Lnot_hybrid:
	jsr @fk_layout_row:24
	mov.l er0, er0
	beq .Lno_plain
.Lplain:
	dec.b r2l
	beq .Ldone
	bsr .Lavailable:16
	bne .Lend
	mov.l #.Lafter_plain, er0
	bra .Lmulti
.Lno_plain:
	bsr .Lavailable:16
	bne .Lend
	mov.l #.Lafter_fav, er0
.Lmulti:
	dec.b r2l
	beq .Ldone
.Lend:
	dec.b r2l
	sub.l er0, er0
.Ldone:
	rts

; Z iff present. Preserve the slot length, cursor and request pointers.
.Lavailable:
	mov.l @fk_multi_marker:24, er0
	cmp.l #0x464b4d32, er0        ; FKM2
	bne .Ldone
	mov.l @multi_turn_call:24, er0
	mov.l @fk_multi_marker-4:24, er3
	cmp.l #0xffffff, er3
	bhi .Labsent
	or.l #0x5e000000, er3         ; JSR _sm_multi_knob
	cmp.l er3, er0
	bne .Ldone
	mov.l @key_bus_f_multi:24, er0
	cmp.l #0xffffffff, er0
	beq .Labsent
	mov.l @fk_multi_marker-8:24, er3
	cmp.l er3, er0
	rts
.Labsent:
	mov.b #1, r0l
	rts

; Five-letter resource starting MULT, validated slot identifier at offset 12.
fk_multi_slot:
	mov.b @cat_cmd_buffer+10:24, r0l
	cmp.b #'I', r0l
	bne .Lslot_done
	bsr .Lavailable:16
	bne .Lslot_done
	mov.b #0xff, r4h
	cmp.b #5, r1l
	bne .Lslot_done
	mov.l @cat_cmd_buffer+12:24, er0
	cmp.l #0x53484946, er0        ; SHIF
	bne .Lslot_done
	mov.b @cat_cmd_buffer+16:24, r0l
	cmp.b #'T', r0l
	bne .Lslot_done
	mov.b #0x21, r4h
.Lslot_done:
	rts

; Q and W share the panel's entry_is_valid (and MBH1 validation for r0l=0xf0, r0h=slot_k).
fk_multi_allowed:
	mov.w r2, r0
	jsr @fk_multi_valid:24
	bne .Lallowed
	mov.b #0xff, r2l
.Lallowed:
	mov.l er5, er1
	rts

; Return the effective entry and the exact end of the SHIFT slot.
fk_multi_binding:
	mov.l #cat_cmd_buffer+17, er0
	mov.l er0, @-er7
	jsr @fk_multi_owner:24
	mov.l @er7+, er1
	rts

	.section .rodata
.Lafter_fav:    .asciz ",MULTI,002,02;"
.Lafter_plain:  .asciz ",MULTI,002,03;"
.Lafter_hybrid: .asciz ",MULTI,002,04;"
.Lhyb_mk:       .asciz ",MODEKEYS,FFF,02;"
.Lhyb_pg:       .asciz ",PAGES,038,03;"
