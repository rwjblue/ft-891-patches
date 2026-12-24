; FKA1 extends FKH1 on MODEKEYS (0..11) and PAGES P2 (12..14).
; FK checks owner pointers, parses the counted request and gates idle RX first.
	.h8300sx
	.text
	.align 2
	.global fk_page_actions, fk_action_binding
fk_page_actions:
	jmp @lookup_action:24
fk_action_binding:
	jmp @fk_save_action:24

; R4L = A/Q/W, ER5 = request end. Walk the manifest-checked permanent
; identities in code order, not grid order. Every W does a fresh lookup.
; R2L = remaining A cursor or ff for an ineligible proposal. Only a match
; may issue the private 9f token with the durable code in R2H.
lookup_action:
	mov.l @fp_marker:24, er0
	cmp.l #0x46504131, er0        ; FPA1
	bne .Ldone
	mov.l #fk_identities, er6
.Lnext:
	mov.b @er6+, r0l
	beq .Ldone
	cmp.b #'A', r4l
	beq .Lcheck
	; Locate the comma preceding ,PAGE:... or ,TOOL:... dynamically
	; (handles PAGES,P2A [15], MODEKEYS,CWA [18], SSBA [19], DATAA [20]).
	mov.l #cat_cmd_buffer+6, er1
.Lc1:
	mov.b @er1+, r0l
	cmp.b #',', r0l
	bne .Lc1
.Lc2:
	mov.b @er1+, r0l
	cmp.b #',', r0l
	bne .Lc2
	subs #1, er1
	mov.l er6, er3
.Lmatch:
	mov.b @er3+, r0h
	cmp.l er5, er1
	beq .Lend
	mov.b @er1+, r0l
	cmp.b r0h, r0l
	bne .Lskip
	bra .Lmatch
.Lend:
	cmp.b #';', r0h
	bne .Lskip
.Lcheck:
	mov.w r2, @-er7
	mov.w r4, @-er7
	bsr .Linstalled:16
	mov.w @er7+, r4
	mov.w @er7+, r2
	cmp.b #'A', r4l
	beq .Llist
	cmp.b #'Y', r0l
	bne .Ldone
	mov.b @(-1:16,er6), r2h
	mov.b #0x9f, r2l
.Ldone:
	mov.l er5, er1
	sub.b r0l, r0l                 ; Z: let FK handle END/CURSOR/Q/W
	rts
.Llist:
	mov.b r0l, r0l
	beq .Lskip
	mov.b r2l, r2l
	beq .Lrow
	dec.b r2l
.Lskip:
	mov.b @er6+, r0h
	bne .Lskip
	bra .Lnext

; At most seven entries (six tools and a page), so only the units digit
; advances. Even an 18-character ID ends within byte 55 of the CAT slot.
.Lrow:
	mov.l er5, er1
.Lcopy:
	mov.b @er6+, r0h
	cmp.b #';', r0h
	beq .Lflag
	mov.b r0h, @er1+
	bra .Lcopy
.Lflag:
	mov.b #',', r0h
	mov.b r0h, @er1+
	mov.b r0l, @er1+
	mov.b r0h, @er1+
	mov.b #'0', r0h
	mov.b r0h, @er1+
	mov.b @(-2:16,er5), r0h
	mov.b @(-1:16,er5), r0l
	inc.b r0l
	cmp.b #'9', r0l
	bls .Lcur_ok
	mov.b #'0', r0l
	inc.b r0h
.Lcur_ok:
	mov.b r0h, @er1+
	mov.b r0l, @er1+
	mov.b #';', r0h
	mov.b r0h, @er1+
	mov.b #1, r0l                  ; Z clear: send completed row
	rts

; ER6 points to ",KIND:ID;". Return Y/N or zero (no trustworthy row).
.Linstalled:
	mov.b @(-1:16,er6), r4l
	sub.b r4h, r4h
	sub.l er2, er2
	mov.l #fp_tools, er3
.Lslot:
	mov.l @er3+, er1
	cmp.l #0x40000, er1
	blo .Ladvance
	cmp.l #0x60000, er1
	bhs .Ladvance
	btst #0, r1l
	bne .Ladvance
	inc.b r4h
	mov.l er3, er1
	cmp.l #fp_tools+4, er1
	blo .Ldesc_ext
	cmp.l #fp_tools+24, er1
	bhi .Ldesc_ext
	sub.l #fp_tools+4, er1
	shll.l er1
	add.l #fp_descriptors, er1
	bra .Ldesc_cmp
.Ldesc_ext:
	sub.l #fp_tools_ext+4, er1
	shll.l er1
	add.l #fp_descriptors_ext, er1
.Ldesc_cmp:
	mov.b @er1, r0l
	cmp.b r4l, r0l
	bne .Ladvance
	mov.l er2, er2
	bne .Lmissing:16
	mov.l er1, er2
.Ladvance:
	cmp.l #fp_tools+24, er3
	bne .Ladv_ext
	mov.l #fp_tools_ext, er3
	bra .Lslot
.Ladv_ext:
	cmp.l #fp_tools_ext+24, er3
	bne .Lslot
	mov.b @fp_count:24, r0l
	beq .Lmissing:16
	cmp.b r4h, r0l
	bne .Lmissing:16
	mov.b @(1,er6), r0h
	mov.b @fp_descriptors+48:24, r0l
	cmp.b r4l, r0l
	bne .Ltool
	mov.l er2, er2
	bne .Lmissing:16
	cmp.b #'P', r0h
	bne .Lmissing:16
	mov.l #fp_descriptors+48, er2
	bra .Ldescriptor
.Ltool:
	cmp.b #'T', r0h
	bne .Lmissing:16
	mov.l er2, er2
	beq .Lmissing:16
.Ldescriptor:
	mov.b @(1,er2), r4h
	cmp.b #1, r4h
	bhi .Lmissing
	adds #2, er2
	mov.l er2, er1
	mov.b @er1+, r0h
	beq .Lmissing
	cmp.b #5, r0h
	bhi .Lmissing
	mov.b #5, r3l
.Llabel:
	mov.b @er1+, r0l
	mov.b r0h, r0h
	beq .Lpadding
	dec.b r0h
	cmp.b #'0', r0l
	blo .Lmissing
	cmp.b #'9', r0l
	bls .Lvalid
	cmp.b #'A', r0l
	blo .Lmissing
	cmp.b #'Z', r0l
	bhi .Lmissing
	bra .Lvalid
.Lpadding:
	cmp.b #' ', r0l
	bne .Lmissing
.Lvalid:
	dec.b r3l
	bne .Llabel
	mov.b #'N', r0l
	cmp.b #1, r4h
	bne .Lreturn
	mov.l er2, @-er7
	mov.b r4l, r0l
	sub.b r0h, r0h
	jsr @fp_action:24
	mov.l @er7+, er2
	cmp.l er1, er2
	bne .Lmissing
	mov.b #'Y', r0l
.Lreturn:
	rts
.Lmissing:
	sub.b r0l, r0l
	rts
