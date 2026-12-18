; 891flash modekeys 1.0 (320 B) and 1.1 (436 B, shadow RAM 0xFF8F10..12).
; No page service, new hook, or stock word save.
	.h8300sx
	.include "include/mode_class.inc"
	.text
	.align 2
	.global fk_modekeys_slot, fk_modekeys_layout, fk_modekeys_binding

; Eight-character resource. Defer owner and readiness checks until syntax
; is complete. R4H = c0 + absolute slot, cf for an invalid MODEKEYS slot.
fk_modekeys_slot:
	cmp.l #0x4d4f4445, er0        ; MODE
	bne .Lparsed
	mov.l @cat_cmd_buffer+10:24, er0
	cmp.l #0x4b455953, er0        ; KEYS
	bne .Lparsed
	mov.b #0xcf, r4h
	mov.l #.Lclasses, er2
.Lclass:
	mov.b @er2+, r0h              ; absolute base, slot length, prefix
	mov.b @er2+, r1h
	cmp.b r1h, r1l
	bne .Lskip
	mov.l #cat_cmd_buffer+15, er3
.Lprefix:
	mov.b @er2+, r1h
	mov.b @er3+, r0l
	cmp.b r1h, r0l
	bne .Lskip
	mov.b @er2, r1h
	bne .Lprefix
	mov.b @(-1:16, er6), r0l
	add.b #-'A', r0l
	cmp.b #2, r0l
	bhi .Lparsed
	add.b r0h, r0l
	mov.b r0l, r4h
.Lparsed:
	; Under hybrid FKH1, map valid MODEKEYS 0xc0..0xcb -> 0x40..0x4b
	; (allowing Menu & MODS overrides) and invalid 0xcf -> 0xff (SLOT).
	mov.b r4h, r0l
	and.b #0xf0, r0l
	cmp.b #0xc0, r0l
	bne .Lparsed_done
	jsr @fk_hybrid_available:24
	bne .Lparsed_done
	cmp.b #0xcf, r4h
	bne .Lhyb_slot
	mov.b #0xff, r4h
	rts
.Lhyb_slot:
	and.b #0x7f, r4h
.Lparsed_done:
	rts
.Lskip:
	mov.b @er2+, r1h
	bne .Lskip
	mov.b @er2, r1h
	bne .Lclass
	bra .Lparsed

; Called after parsing, before the common idle gate. Preserve the cursor
; or proposed ID in R2L. Never infer the owner from seed data or a redirect.
fk_modekeys_layout:
	jsr @fk_hybrid_available:24
	bne .Lmk_check
	jsr @fk_hybrid_stable:24
	beq .Ltransition:16
	bra .Lother:16
.Lmk_check:
	cmp.b #'C', r4l
	beq .Lcheck
	mov.b r4h, r0l
	and.b #0xf0, r0l
	cmp.b #0xc0, r0l
	bne .Lother
.Lcheck:
	mov.l @mode_task_call:24, er0
	cmp.l #0x5e000000+modekeys_cave, er0
	bne .Labsent
	mov.l @key_bus_f_clar:24, er0
	cmp.l #0xffffffff, er0
	bne .Labsent
	mov.l @fk_pages_marker:24, er0
	cmp.l #0xffffffff, er0
	bne .Labsent
	; CRC-32/ISO-HDLC of the installed cave: 320 B for modekeys 1.0
	; (~0x02A07C5D = 0xFD5F83A2), or continue through 436 B for
	; modekeys 1.1 (~0xAA4A49AD = 0x55B5B652). ER0 starts at ffffffff.
	mov.l #modekeys_cave, er3
.Lbyte:
	mov.b @er3+, r1l
	xor.b r1l, r0l
	mov.b #8, r1h
.Lbit:
	shlr.l er0
	bcc .Lshifted
	xor.l #0xedb88320, er0
.Lshifted:
	dec.b r1h
	bne .Lbit
	cmp.l #modekeys_cave+320, er3
	blo .Lbyte
	bne .Lchk11
	cmp.l #0xfd5f83a2, er0
	beq .Lcrc_ok
.Lchk11:
	cmp.l #modekeys_cave+436, er3
	blo .Lbyte
	cmp.l #0x55b5b652, er0
	bne .Labsent
.Lcrc_ok:
	bsr .Lactive:16
	bne .Ltransition
	cmp.b #0xcf, r4h
	bne .Linstalled
	mov.b #0xff, r4h              ; SLOT only on a verified owner
.Linstalled:
	mov.l #.Lrow, er3
	rts
.Ltransition:
	sub.b r0l, r0l
	rts
.Labsent:
	mov.b #0xfe, r4h
.Lother:
	sub.l er3, er3
	mov.b #1, r0l
	rts

; Z iff the class loaded by the owner agrees with this loop's mode. The
; mode nibble can change before the task at 15EE has swapped the keys.
.Lactive:
	mov.w @modekeys_magic:24, r0
	cmp.w #0xa55a, r0
	bne .Ldone
	MODE_CLASS_LOOKUP_INLINE .Linvalid
	mov.b @modekeys_current:24, r0h
	cmp.b r0h, r0l
	bne .Ldone
	mov.b @modekeys_class:24, r0h
	cmp.b r0h, r0l
.Ldone:
	rts
.Linvalid:
	mov.b #1, r0l
	rts

; R1L = absolute slot, R1H = raw function or ff. R5H holds the original
; active class, R5L the local letter, R4L the requested class, R6 the
; FRAM triple address. Bytes 48..50 hold readback, 52..54 the proposal.
fk_modekeys_binding:
	mov.w r1, r4
	mov.b r1l, r6l
	extu.w r6
	mov.b #3, r0l
	divxu.b r0l, r6
	mov.b r6h, r5l
	mov.b r6l, r4l
	mov.b @modekeys_class:24, r5h
	mulxu.b r0l, r6
	add.w #0x5602, r6
	cmp.b #0xff, r4h
	bne .Lload
	cmp.b r5h, r4l
	beq .Llive_read:16            ; the snapshot may lag panel changes
.Lload:
	sub.b r0l, r0l
	mov.b r0l, @cat_cmd_buffer+51:24
	mov.w #0x5600, r1
	mov.w #1, r2
	mov.l #cat_cmd_buffer+51, er3
	jsr @fram_read_block:24
	mov.b @cat_cmd_buffer+51:24, r0l
	cmp.b #0x4d, r0l
	bne .Lfailed:16
	bsr .Lread_saved:16
	bhi .Lfailed:16
	bsr .Lstable:16
	bne .Lbusy:16
	mov.l #cat_cmd_buffer+48, er1
	cmp.b r5h, r4l
	bne .Lsource
	mov.l #soft_key_assignments, er1
.Lsource:
	mov.l #cat_cmd_buffer+52, er3
	mov.b #3, r2l
.Lcopy:
	mov.b @er1+, r0l
	cmp.b #42, r0l
	bhi .Lfailed:16
	mov.b r0l, @er3+
	dec.b r2l
	bne .Lcopy
	mov.l #cat_cmd_buffer+52, er1
	bsr .Lletter:16
	bhi .Lfailed:16
	cmp.b #0xff, r4h
	beq .Lreturn:16
	cmp.b r4h, r0l
	bne .Lchange
	; A live no-op must not write, even when not yet snapshotted. Don't
	; claim persistence unless the saved target agrees too.
	bra .Lsaved_result:16
.Lchange:
	mov.b r4h, @er1
	jsr @fk_idle:24
	beq .Lbusy
	bsr .Lstable:16
	bne .Lbusy:16
	mov.w r6, r1
	mov.w #3, r2
	mov.l #cat_cmd_buffer+52, er3
	jsr @fram_write_block:24
	bsr .Lread_saved:16
	bhi .Lfailed
	mov.l @cat_cmd_buffer+48:24, er0
	mov.l @cat_cmd_buffer+52:24, er1
	xor.l er1, er0
	and.l #0xffffff00, er0
	bne .Lfailed
	bsr .Lstable
	bne .Lfailed
	cmp.b r5h, r4l
	bne .Lsaved_result
	; Publish just the selected live byte, only after the whole snapshot
	; verified. Never touch the adjacent F-LIST page or either stock word.
	mov.l #soft_key_assignments, er1
	bsr .Lletter
	bhi .Lfailed
	mov.b r4h, @er1
	; On verified modekeys 1.1 (cave byte +320 != 0xFF), keep its shadow
	; byte in sync so _modekeys does not issue a redundant 3-byte FRAM write.
	mov.b @modekeys_cave+320:24, r0l
	cmp.b #0xff, r0l
	beq .Llive_read
	mov.l #modekeys_shadow, er1
	bsr .Lletter
	mov.b r4h, @er1
.Llive_read:
	mov.l #soft_key_assignments, er1
	bra .Lresult
.Lsaved_result:
	mov.l #cat_cmd_buffer+48, er1
.Lresult:
	bsr .Lletter
	bhi .Lfailed
	cmp.b #0xff, r4h
	beq .Lreturn
	cmp.b r4h, r0l
	beq .Lreturn
.Lfailed:
	mov.b #0xff, r0l
	rts
.Lbusy:
	mov.b #0xfe, r0l
.Lreturn:
	rts
; Return the selected address in ER1 and ID in R0L. Each caller must
; branch on HI (invalid ID) after RTS has popped the helper's return PC.
.Lletter:
	mov.b r5l, r0l
	extu.w r0
	extu.l er0
	add.l er0, er1
	mov.b @er1, r0l
	cmp.b #42, r0l
	rts
.Lstable:
	bsr .Lactive:16
	bne .Lreturn
	cmp.b r5h, r0l
	rts

; Poison all three bytes with an invalid ID before every read, including
; verification, so an incomplete transfer cannot reuse stale staging data.
.Lread_saved:
	mov.w r6, r1
	mov.w #3, r2
	mov.l #cat_cmd_buffer+48, er3
	mov.l #0xffffffff, er0
	mov.l er0, @er3
	jsr @fram_read_block:24
	mov.l #cat_cmd_buffer+48, er3
	mov.b #3, r2l
.Lvalidate:
	mov.b @er3+, r0l
	cmp.b #42, r0l
	bhi .Lreturn
	dec.b r2l
	bne .Lvalidate
	cmp.b #42, r0l
	rts

	.section .rodata
.Lclasses:
	.byte 0xc0,4
	.asciz "SSB"
	.byte 0xc3,3
	.asciz "CW"
	.byte 0xc6,5
	.asciz "DATA"
	.byte 0xc9,3
	.asciz "FM"
	.byte 0
.Lrow: .asciz ",MODEKEYS,FFF,02;"
