; MAIN 01-10 stock global F-LIST assignments and layout/page helpers.
	.h8300sx
	.text
	.align 2
	.global fk_stock_entry, fk_keys_available, fk_keys_binding
	.global fk_layout_row, fk_pages_slot, fk_hybrid_available, fk_actions

fk_stock_entry:
	stm.l er4-er6, @-er7
	mov.b #1, r2l                 ; check pair before exposing a hidden ID
	bsr .Lstock:16
	ldm.l @er7+, er4-er6
	rts

; Z set for a global layout. Soft-key pages owns F+CLAR even on P1;
; 891flash modekeys redirects the main loop's mode-task call on every mode.
; Check installed code, not the current labels, VS or stale FRAM records.
fk_keys_available:
	mov.l @key_bus_f_clar:24, er0
	cmp.l #0xffffffff, er0
	bne .Llayout
	mov.l @fk_pages_marker:24, er0
	cmp.l #0xffffffff, er0
	bne .Llayout
.Lmode:
	mov.l @mode_task_call:24, er0
	cmp.l #0x5e000000+mode_task, er0 ; exact stock JSR, not only its operand
.Llayout:
	rts

; FKP1 must belong to the installed F+CLAR handler. Never fall back to
; KEYS for a legacy page owner, an unknown ABI or per-mode switching.
.Lpages_available:
	mov.l @fk_pages_marker:24, er0
	cmp.l #0x464b5031, er0
	bne .Llayout
	mov.l @key_bus_f_clar:24, er0
	cmp.l #0xffffffff, er0
	beq .Lmissing
	mov.l @fk_pages_marker-4:24, er3
	cmp.l er3, er0
	beq .Lmode
.Lmissing:
	mov.b #1, r0l
	rts

; FKH1 (softkey-pages 2.0 hybrid): owns both F+CLAR and mode_task_call.
fk_hybrid_available:
	mov.l @fk_pages_marker:24, er0
	cmp.l #0x464b4831, er0         ; FKH1
	bne .Lha_no
	mov.l @key_bus_f_clar:24, er0
	cmp.l #0xffffffff, er0
	beq .Lha_no
	mov.l @fk_pages_marker-4:24, er3
	cmp.l er3, er0
	bne .Lha_no
	mov.l @fk_pages_marker-8:24, er3
	cmp.l #0xffffff, er3
	bhi .Lha_no
	or.l #0x5e000000, er3
	mov.l @mode_task_call:24, er0
	cmp.l er3, er0
	rts
.Lha_no:
	mov.b #1, r0l
	rts

fk_layout_row:
	bsr fk_keys_available:16
	bne .Ltry_pages
	mov.l #.Lkeys_row, er0
	rts
.Ltry_pages:
	bsr .Lpages_available:16
	bne .Lnone
	mov.l #.Lpages_row, er0
	rts
.Lnone:
	sub.l er0, er0
	rts

; Called only for five-character resources, with ER0 holding the first four.
fk_pages_slot:
	cmp.l #0x50414745, er0
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+10:24, r0l
	cmp.b #'S', r0l
	bne .Lreturn_slot
	bsr .Lpages_available:16
	beq .Lpg_v1
	bsr fk_hybrid_available:16
	bne .Lreturn_slot
	mov.b #0xff, r4h
	cmp.b #3, r1l
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+12:24, r0l
	cmp.b #'P', r0l
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+13:24, r0h
	cmp.b #'2', r0h               ; hybrid PAGES exposes P2A..P2C only
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+14:24, r0l
	add.b #-'A', r0l
	cmp.b #2, r0l
	bhi .Lreturn_slot
	add.b #12, r0l
	or.b #0x40, r0l
	mov.b r0l, r4h
	rts
.Lpg_v1:
	mov.b #0xff, r4h
	cmp.b #3, r1l
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+12:24, r0l
	cmp.b #'P', r0l
	bne .Lreturn_slot
	mov.b @cat_cmd_buffer+14:24, r0l
	add.b #-'A', r0l
	cmp.b #2, r0l
	bhi .Lreturn_slot
	mov.b @cat_cmd_buffer+13:24, r0h
	cmp.b #'1', r0h
	beq .Lfirst
	cmp.b #'2', r0h
	bne .Lreturn_slot
	add.b #3, r0l
.Lfirst:
	or.b #0x40, r0l
	mov.b r0l, r4h
.Lreturn_slot:
	rts

; Handle dynamic actions on FKP1/FKH1 (via FKA1), FAV (native TOOL:PWR +
; installed FPA1 MODS actions), and MULTI,SHIFT (gated on fk_multi_valid).
fk_actions:
	mov.b r4h, r0l
	and.b #0xf0, r0l
	cmp.b #0x40, r0l
	beq .Lpages_ext:16
	cmp.b #0x00, r0l              ; FAV (0..2)
	beq .Lfav_multi_ext
	cmp.b #0x20, r0l              ; MULTI,SHIFT (0x21)
	bne .Lskip:16
.Lfav_multi_ext:
	jmp @fav_fk_actions:24
.Lpages_ext:
	cmp.b #'A', r4l
	beq .Lextension
	cmp.b #'R', r4l
	beq .Lskip
	cmp.b #0xff, r2l              ; not an eligible stock action
	bne .Lskip
.Lextension:
	mov.l @fk_actions_marker:24, er0
	cmp.l #0x464b4131, er0
	bne .Lskip
	mov.l @fk_actions_marker-4:24, er0
	mov.l @key_bus_f_clar:24, er3
	cmp.l er3, er0
	bne .Lskip
	jmp @fk_page_actions:24
.Lskip:
	sub.b r0l, r0l
	rts

; R1L = slot, R1H = raw stock ID or ff (read). Return live ID, fe (BUSY)
; or ff (SAVE). FK has saved er4..er6 and no longer needs the parse state.
fk_keys_binding:
	sub.b r2l, r2l                ; global no-op needs no SPI access
.Lstock:
	mov.b r1l, r4l
	extu.w r4
	extu.l er4
	add.l #soft_key_assignments, er4
	mov.b @er4, r0l
	cmp.b #42, r0l
	bhi .Lfailed
	cmp.b #0xff, r1h
	beq .Lreturn
	cmp.b r1h, r0l
	bne .Lcheck_stock
	mov.b r2l, r2l
	beq .Lreturn
.Lcheck_stock:
	mov.b r0l, r6l
	mov.b r1h, r6h
	mov.l er4, er5
	bclr #0, r5l                 ; A/B or C/F-LIST page
	bsr .Lcheck_pair:16           ; don't overwrite an out-of-sync neighbor
	bne .Lfailed
	mov.b r6l, r0l
	cmp.b r6h, r0l                ; verify even an unchanged ID under an override
	beq .Lreturn
	jsr @fk_idle:24
	beq .Lbusy
	mov.b r6h, @er4
	cmp.l #soft_key_assignments, er5
	bne .Lsave_c
	jsr @fram_save_setting_16e:24
	bra .Lverify
.Lsave_c:
	jsr @fram_save_setting_170:24
.Lverify:
	bsr .Lcheck_pair:16
	bne .Lrestore
	mov.b @er4, r0l
	cmp.b r6h, r0l
	beq .Lreturn
.Lrestore:
	mov.b r6l, @er4               ; don't leave a failed edit live
.Lfailed:
	mov.b #0xff, r0l
	rts
.Lbusy:
	mov.b #0xfe, r0l
.Lreturn:
	rts

; Compare both bytes of the stock save unit. Poison the staging bytes
; first so a partial SPI read cannot reuse a previous successful result.
.Lcheck_pair:
	mov.w #0x16e, r1
	cmp.l #soft_key_assignments, er5
	beq .Lread
	adds #2, er1
.Lread:
	mov.w #2, r2
	mov.l #cat_cmd_buffer+48, er3
	mov.w @er5, r0
	not.w r0
	mov.w r0, @er3
	jsr @fram_read_block:24
	mov.w @cat_cmd_buffer+48:24, r0
	mov.w @er5, r1
	cmp.w r1, r0
	rts

	.section .rodata
.Lkeys_row:  .asciz ",KEYS,007,02;"
.Lpages_row: .asciz ",PAGES,03F,02;"
