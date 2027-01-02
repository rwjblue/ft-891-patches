; FT-891 MAIN 01-10: Shared Menu Bus provider (patches/menu-bus, ABI 1).
;
; Appends a custom numbered Menu group (19-01..19-96, header "MODS      ")
; immediately after stock 18-03 LCD VERSION (index 158 / 0x9e) and forwards
; CAT EX1901..EX1996 reads/writes to each registered consumer patch.
;
; Zero PANEL changes, 2 B volatile scratch RAM (edit-tracking), 12 B FRAM
; (0x5ed0..0x5edc active-high accept-defaults bitmap: bit 1 = accept defaults,
; bit 0 = user-pinned), zero key-bus dependency.
; When all 96 erased pointer slots (0x51000..0x51180) are empty, Menu 19 does
; not appear and menu behavior matches stock byte-for-byte.
;
; Consumer ABI 1 (ops_ptr, even address in [0x40000, 0x60000)):
;   Inputs:  r0l = op (0=GET, 1=SET, 2=COMMIT, 3=FORMAT)
;            r0h = value (for SET/FORMAT)
;            er1 = descriptor pointer (32-byte MENU_BUS_DESC in .rodata)
;            er3 = 15-byte space-padded value buffer (for FORMAT; 10 chars visible)
;   Returns: r0l = current/accepted value (for GET/SET)
;   Preserves: ER4..ER6 and ER7 (SP); may clobber ER0..ER3 and CCR.

	.h8300sx
	.include "include/menu_bus.inc"
	.equ MB_BITMAP_FRAM_ADDR, 0x5ed0
	.section .text
	.align 2

	.global _mb_scroll_item
	.global _mb_build_menu_screen
	.global _mb_edit_step
	.global _mb_reset_default
	.global _mb_exit_edit_mode
	.global _mb_save_cursor_safe
	.global _mb_cat_ex
	.global _mb_api_live_to_slot
	.global _mb_api_slot_to_live
	.global _mb_api_get_desc
	.global _mb_api_step_and_commit
	.global _mb_api_format_toast
	.global mb_nth_slot
	.global mb_get_slot_by_k
	.global mb_call_op

; ---------------------------------------------------------------------------
; Internal helpers
; ---------------------------------------------------------------------------

; Check whether ER0 is an even pointer in [0x40000, 0x60000).
; Returns Z=0 (valid) or Z=1 (invalid). Preserves ER0..ER6.
mb_check_ptr:
	cmp.l	#0x40000, er0
	blo	.Lptr_bad:16
	cmp.l	#0x60000, er0
	bhs	.Lptr_bad:16
	btst	#0, r0l
	bne	.Lptr_bad:16
	andc	#0xfb, ccr		; Z=0 -> valid
	rts
.Lptr_bad:
	orc	#0x04, ccr		; Z=1 -> invalid
	rts

; Validate candidate descriptor pointer in ER0.
; Returns ER0 = valid pointer (Z=0) or 0 (Z=1). Preserves ER4..ER6.
mb_validate_desc:
	bsr	mb_check_ptr:16
	beq	.Ldesc_bad:16
	mov.b	@er0, r1l
	cmp.b	#MENU_BUS_ABI_VERSION, r1l
	bne	.Ldesc_bad:16
	mov.l	er0, er2
	mov.l	@(MB_OFF_OPS_PTR:16, er2), er0
	bsr	mb_check_ptr:16
	beq	.Ldesc_bad:16
	mov.b	@(MB_OFF_KIND_FLAGS:16, er2), r1l
	and.b	#MB_KIND_MASK, r1l
	cmp.b	#MB_KIND_ENUM, r1l
	bne	.Ldesc_ok:16
	mov.l	@(MB_OFF_OPTIONS_PTR:16, er2), er0
	bsr	mb_check_ptr:16
	beq	.Ldesc_bad:16
.Ldesc_ok:
	mov.l	er2, er0
	mov.l	er0, er0		; Z=0
	rts
.Ldesc_bad:
	sub.l	er0, er0		; Z=1
	rts

; Count valid populated slots across 0..95.
; Returns R0L = count (0..96). Preserves ER4..ER6.
mb_count_slots:
	stm.l	er4-er5, @-er7
	mov.l	#menu_bus_slots, er4
	sub.b	r5l, r5l		; r5l = valid count
	mov.b	#MENU_BUS_MAX_SLOTS, r5h
.Lcnt_loop:
	mov.l	@er4+, er0
	bsr	mb_validate_desc:16
	beq	.Lcnt_next:16
	inc.b	r5l
.Lcnt_next:
	dec.b	r5h
	bne	.Lcnt_loop:16
	mov.b	r5l, r0l
	ldm.l	@er7+, er4-er5
	rts

; Find the R0L-th (0-based) populated slot.
; Returns ER0 = valid descriptor pointer (or 0), R1L = physical slot k (0..95).
; Preserves ER4..ER6.
mb_nth_slot:
	stm.l	er4-er5, @-er7
	mov.b	r0l, r5l		; target ordinal
	mov.l	#menu_bus_slots, er4
	sub.b	r5h, r5h		; k = 0..95
.Lnth_loop:
	mov.l	@er4+, er0
	bsr	mb_validate_desc:16
	beq	.Lnth_next:16
	mov.b	r5l, r5l
	beq	.Lnth_found:16
	dec.b	r5l
.Lnth_next:
	inc.b	r5h
	cmp.b	#MENU_BUS_MAX_SLOTS, r5h
	blo	.Lnth_loop:16
	sub.l	er0, er0
	sub.b	r1l, r1l
	ldm.l	@er7+, er4-er5
	rts
.Lnth_found:
	mov.b	r5h, r1l
	mov.l	er0, er0		; guarantee Z=0 even when r5h == 0 (slot 0)
	ldm.l	@er7+, er4-er5
	rts

; Look up physical slot R0L (0..95).
; Returns ER0 = valid descriptor pointer (Z=0) or 0 (Z=1). Preserves ER4..ER6.
mb_get_slot_by_k:
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Lgetk_bad:16
	extu.w	r0
	extu.l	er0
	shll.l	#2, er0
	add.l	#menu_bus_slots, er0
	mov.l	@er0, er0
	bra	mb_validate_desc:16
.Lgetk_bad:
	sub.l	er0, er0
	rts

; Invoke consumer op: R0L = op, R0H = arg, ER1 = desc, ER3 = fmt buf.
; Returns R0L = consumer return value. Preserves ER4..ER6.
mb_call_op:
	mov.l	@(MB_OFF_OPS_PTR:16, er1), er2
	jsr	@er2
	rts

; Update one bit of the 12-byte FRAM accept-defaults bitmap (0x5ed0..0x5edb).
; Active-high on erased 0xFF FRAM: 1 = accept defaults, 0 = user-pinned.
; Writes FRAM (single-byte fram_write_byte) only when the byte actually changes.
; In:  r0l = physical slot_k (0..95)
;      r0h = 0 to clear bit (user-pinned), non-zero to set bit (accept defaults)
; Preserves ER4..ER6 and SP; may clobber ER0..ER3 and CCR.
mb_bitmap_update_slot:
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Lbm_done:8
	; Any bitmap write/reset for the active Menu slot supersedes pending
	; edit or CLAR-reset state (even when the FRAM bit is already at the
	; target value) so a subsequent MULTI exit cannot undo a CAT write.
	; Never clear MB_EDIT_SUBSCREEN so live CAT writes cannot drop an
	; open interactive sub-screen.
	mov.b	@mb_edit_slot:24, r1l
	cmp.b	r0l, r1l
	bne	.Lbm_no_inv:8
	mov.b	@mb_edit_state:24, r1l
	cmp.b	#MB_EDIT_SUBSCREEN, r1l
	beq	.Lbm_no_inv:8
	sub.b	r1l, r1l
	mov.b	r1l, @mb_edit_state:24
.Lbm_no_inv:
	mov.b	r0h, r2h		; r2h = desired state (0=clear, !=0=set)
	mov.b	r0l, r1l
	and.b	#0x07, r1l		; bit_idx = slot & 7
	mov.b	#1, r2l			; r2l = mask (1 << bit_idx)
	mov.b	r1l, r1l
	beq	.Lbm_mask_ok:8
.Lbm_shl:
	shll.b	r2l
	dec.b	r1l
	bne	.Lbm_shl:8
.Lbm_mask_ok:
	mov.b	r0l, r1l
	shlr.b	r1l
	shlr.b	r1l
	shlr.b	r1l			; byte_idx = slot >> 3 (0..11)
	extu.w	r1
	add.w	#MB_BITMAP_FRAM_ADDR, r1
	mov.w	r1, r3			; save FRAM address (fram_read_byte increments r1)
	jsr	@fram_read_byte:24	; r0l = current FRAM byte; preserves r2, er3, er4..er6
	mov.b	r0l, r0h		; save current byte for no-op diff check
	mov.b	r2h, r2h
	beq	.Lbm_clear:8
	or.b	r2l, r0l		; set bit -> 1 (accept defaults)
	bra	.Lbm_cmp:8
.Lbm_clear:
	not.b	r2l
	and.b	r2l, r0l		; clear bit -> 0 (user-pinned)
.Lbm_cmp:
	cmp.b	r0h, r0l
	beq	.Lbm_done:8
	mov.w	r3, r1
	jsr	@fram_write_byte:24
.Lbm_done:
	rts

; Format value R0L for descriptor ER4 into 15-byte space-filled buffer ER3.
; Preserves ER4..ER6.
mb_format_value:
	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r1l
	and.b	#MB_KIND_MASK, r1l
	cmp.b	#MB_KIND_BOOL, r1l
	beq	.Lfmt_bool:16
	cmp.b	#MB_KIND_ENUM, r1l
	beq	.Lfmt_enum:16
	cmp.b	#MB_KIND_INT, r1l
	beq	.Lfmt_int:16
	; MB_KIND_CALLBACK: delegate FORMAT (op 3) to consumer
	mov.b	r0l, r0h
	mov.b	#MB_OP_FORMAT, r0l
	mov.l	er4, er1
	bra	mb_call_op:16

.Lfmt_bool:
	mov.b	r0l, r0l
	beq	.Lfmt_off:16
	mov.w	#0x4f4e, r1		; "ON"
	mov.w	r1, @er3
	rts
.Lfmt_off:
	mov.b	#'O', r1l
	mov.b	r1l, @er3+
	mov.w	#0x4646, r1		; "FF"
	mov.w	r1, @er3
	rts

.Lfmt_enum:
	mov.b	@(MB_OFF_MAX:16, er4), r1l
	cmp.b	r1l, r0l
	bls	.Lfmt_enum_ok:16
	mov.b	r1l, r0l
.Lfmt_enum_ok:
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	mov.l	@(MB_OFF_OPTIONS_PTR:16, er4), er1
	add.l	er0, er1
	mov.b	#10, r2l
.Lfmt_enum_cp:
	mov.b	@er1+, r2h
	mov.b	r2h, @er3+
	dec.b	r2l
	bne	.Lfmt_enum_cp:16
	rts

.Lfmt_int:
	; Unsigned 0..255 left-aligned decimal ASCII into ER3.
	cmp.b	#100, r0l
	blo	.Lfmt_int_lt100:16
	extu.w	r0
	mov.b	#100, r1l
	divxu.b	r1l, r0			; r0l = hundreds (1..2), r0h = rem (0..99)
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	r0h, r0l
	bra	.Lfmt_int_2dig:16
.Lfmt_int_lt100:
	cmp.b	#10, r0l
	blo	.Lfmt_int_1dig:16
.Lfmt_int_2dig:
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens, r0h = ones
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	r0h, r0l
.Lfmt_int_1dig:
	add.b	#'0', r0l
	mov.b	r0l, @er3
	rts

; ---------------------------------------------------------------------------
; 1. Menu browse scroll hook (0x00b9ae jsr menu_scroll_item)
;    Clamps menu_selected_index to 0 .. (158 + count).
; ---------------------------------------------------------------------------
_mb_scroll_item:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24

	bsr	mb_count_slots:16
	mov.b	r0l, r4l		; count (0..96)
	mov.b	#158, r4h
	add.b	r4l, r4h		; last_idx = 158 + count (158..254)

	btst	#2, @band_step_flags:24
	bne	.Lscroll_ccw:16

	; CW: increment while menu_selected_index < last_idx
	mov.b	@menu_selected_index:24, r0l
	cmp.b	r4h, r0l
	bhs	.Lscroll_done:16
	inc.b	r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#3, r0l
	bhs	.Lscroll_done:16
	inc.b	r0l
	mov.b	r0l, @menu_cursor_row:24
	bra	.Lscroll_done:16

.Lscroll_ccw:
	mov.b	@menu_selected_index:24, r0l
	beq	.Lscroll_done:16
	dec.b	r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	@menu_cursor_row:24, r0l
	beq	.Lscroll_done:16
	dec.b	r0l
	mov.b	r0l, @menu_cursor_row:24

.Lscroll_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; 2. Menu screen builder hook (0x0252f8 jmp _mb_build_menu_screen)
;    Fast-paths straight to stock when count == 0 or all 4 visible rows are
;    stock (no wrap). On mixed/custom screens, formats stock rows through
;    the live jsr target at 0x0253a2 so build-version on 18-01 stays intact.
; ---------------------------------------------------------------------------
_mb_build_menu_screen:
	stm.l	er4-er6, @-er7
	btst	#2, @radio_mode_flags:24
	beq	.Lbuild_not_sub:8
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lbuild_not_sub:8
	jmp	@_mb_subscreen_build_screen:24
.Lbuild_not_sub:
	bsr	mb_count_slots:16
	mov.b	r0l, r4l		; count (0..96)
	beq	.Lbuild_stock:16

	mov.b	#MENU_BUS_STOCK_COUNT, r4h
	add.b	r4l, r4h		; total = 159 + count (160..255)

	mov.b	@menu_selected_index:24, r0l
	mov.b	@menu_cursor_row:24, r1l
	cmp.b	r1l, r0l
	blo	.Lbuild_wrap_top:16
	sub.b	r1l, r0l		; top_idx = sel - cur
	cmp.b	#156, r0l		; top_idx <= 155 -> rows <= 158 (all stock)
	blo	.Lbuild_stock:16
	bra	.Lbuild_custom:16

.Lbuild_wrap_top:
	; sel < cur -> top_idx = total - (cur - sel)
	sub.b	r0l, r1l		; cur - sel (1..3)
	mov.b	r4h, r0l
	sub.b	r1l, r0l		; top_idx in [total-3, total-1]

.Lbuild_custom:
	; r0l = top_idx, r4h = total. Save across stock preamble calls.
	mov.b	r0l, r4l		; r4l = cur_idx, r4h = total
	mov.w	r4, @-er7

	jsr	@panel_buf_clear_183:24
	jsr	@panel_tx_buf_clear_500:24
	mov.b	#0x40, r0l
	mov.b	r0l, @panel_screen_stage_buf:24
	mov.l	#panel_operating_stage_payload, er2
	jsr	@panel_build_operating_payload:24
	mov.l	#panel_operating_stage_payload, er1
	mov.l	#panel_screen_stage_buf+1, er2
	mov.b	#0xb6, r0h
	jsr	@memcpy_bytes:24

	mov.w	@er7+, r4		; r4l = top_idx, r4h = total

	; ext[0] (0xff2601) = menu_cursor_row | (edit ? 8 : 0)
	mov.b	@menu_cursor_row:24, r0l
	btst	#2, @radio_mode_flags:24
	beq	.Lbuild_no_inv:16
	or.b	#0x08, r0l
.Lbuild_no_inv:
	mov.b	r0l, @panel_screen_stage_buf+0xb7:24
	sub.b	r0l, r0l
	mov.b	r0l, @panel_screen_stage_buf+0xb8:24

	; Loop row = 0..3; r5l = row, r5h = bitmask (1<<row), er6 = row_ptr
	sub.b	r5l, r5l
	mov.b	#1, r5h
	mov.l	#panel_screen_stage_buf+0xb9, er6

.Lbuild_row_loop:
	cmp.b	#MENU_BUS_STOCK_COUNT, r4l
	bhs	.Lbuild_bus_row:16

	; --- Stock row (idx < 159) ---
	stm.l	er4-er6, @-er7
	mov.b	r4l, r0l
	jsr	@menu_item_is_default:24
	bcc	.Lbuild_stk_ndef:16
	ldm.l	@er7+, er4-er6
	mov.b	@panel_screen_stage_buf+0xb8:24, r0l
	or.b	r5h, r0l
	mov.b	r0l, @panel_screen_stage_buf+0xb8:24
	bra	.Lbuild_stk_lbl:16
.Lbuild_stk_ndef:
	ldm.l	@er7+, er4-er6

.Lbuild_stk_lbl:
	; Copy 35 bytes from menu_labels + idx * 35 to er6
	stm.l	er4-er6, @-er7
	mov.b	r4l, r0l
	mov.b	#35, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#menu_labels, er0
	mov.l	er0, er1
	mov.l	er6, er2
	mov.b	#35, r0h
	jsr	@memcpy_bytes:24
	ldm.l	@er7+, er4-er6

	; Space-fill 15 value bytes at er6 + 35
	mov.l	er6, er3
	add.l	#35, er3
	mov.b	#15, r1l
	mov.b	#0x20, r1h
.Lbuild_stk_sp:
	mov.b	r1h, @er3+
	dec.b	r1l
	bne	.Lbuild_stk_sp:16

	; Call live formatter at 0x0253a2 (stock menu_item_format_value or build-version)
	stm.l	er4-er6, @-er7
	mov.l	er6, er3
	add.l	#35, er3
	mov.b	r4l, r0l
	mov.l	@menu_fmt_call_site:24, er1
	and.l	#0x00ffffff, er1
	jsr	@er1
	ldm.l	@er7+, er4-er6
	bra	.Lbuild_next_row:16

	; --- Menu Bus custom row (idx >= 159) ---
.Lbuild_bus_row:
	mov.b	r4l, r0l
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	bsr	mb_nth_slot:16		; er0 = desc, r1l = slot_k
	mov.l	er0, er0
	beq	.Lbuild_next_row:16

	mov.l	er4, @-er7
	mov.l	er0, er4		; er4 = desc
	mov.l	er6, er2		; er2 = write cursor

	; +0..+4: "19-XX" where XX = slot_k + 1 (01..96)
	mov.w	#0x3139, r0		; "19"
	mov.w	r0, @er2+
	mov.b	#'-', r0l
	mov.b	r0l, @er2+
	mov.b	r1l, r0l
	inc.b	r0l			; 1..96
	extu.w	r0
	mov.b	#10, r1h
	divxu.b	r1h, r0			; r0l = tens, r0h = ones
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er2+
	mov.b	r0h, @er2+

	; +5..+14: "MODS      " (10 B)
	mov.l	#.Lgroup_mods, er1
	mov.b	#10, r3l
.Lbuild_grp_cp:
	mov.b	@er1+, r3h
	mov.b	r3h, @er2+
	dec.b	r3l
	bne	.Lbuild_grp_cp:16

	; +15..+29: 15-byte title from desc + 16
	mov.l	er4, er1
	add.l	#MB_OFF_TITLE, er1
	mov.b	#15, r3l
.Lbuild_ttl_cp:
	mov.b	@er1+, r3h
	mov.b	r3h, @er2+
	dec.b	r3l
	bne	.Lbuild_ttl_cp:16

	; +30..+49: 5-byte title pad + 15-byte value field filled with spaces
	mov.b	#20, r1l
	mov.b	#0x20, r1h
.Lbuild_val_sp:
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lbuild_val_sp:16

	; Query consumer GET -> r0l = current value
	sub.b	r0l, r0l		; MB_OP_GET = 0
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16		; r0l = val

	; Update is_default bitmask if val == desc->default_val (r5h still holds 1<<row)
	mov.b	@(MB_OFF_DEFAULT:16, er4), r1l
	cmp.b	r1l, r0l
	bne	.Lbuild_bus_fmt:16
	mov.b	@panel_screen_stage_buf+0xb8:24, r1h
	or.b	r5h, r1h
	mov.b	r1h, @panel_screen_stage_buf+0xb8:24

.Lbuild_bus_fmt:
	mov.l	er6, er3
	add.l	#35, er3
	bsr	mb_format_value:16

	mov.l	@er7+, er4

.Lbuild_next_row:
	inc.b	r4l
	cmp.b	r4h, r4l
	blo	.Lbuild_no_wrap:16
	sub.b	r4l, r4l
.Lbuild_no_wrap:
	add.l	#50, er6
	shll.b	r5h
	inc.b	r5l
	cmp.b	#4, r5l
	blo	.Lbuild_row_loop:16

	ldm.l	@er7+, er4-er6
	rts

.Lbuild_stock:
	ldm.l	@er7+, er4-er6
	jsr	@panel_buf_clear_183:24
	jmp	@panel_build_menu_screen_cont:24

; Shared edit-step helper for a validated, non-read-only descriptor in ER4.
; Reads direction from band_step_flags bit 2 (0 = CW, 1 = CCW).
; Returns R0L = 1 (Z=0) if value changed (SET called and accepted new value),
;         R0L = 0 (Z=1) if already clamped at limit (SET skipped or unchanged).
; Preserves ER4..ER6 and SP; may clobber ER0..ER3 and CCR.
mb_step_desc:
	mov.l	er5, @-er7
	mov.l	er6, @-er7

	; GET current value
	sub.b	r0l, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16		; r0l = cur_val
	mov.w	r0, @-er7		; save old cur_val (low byte)
	extu.w	r0
	mov.w	r0, r5			; r5 = cur_val (0..255)

	mov.b	@(MB_OFF_STEP:16, er4), r1l
	bne	.Lstep_step_ok:16
	mov.b	#1, r1l
.Lstep_step_ok:
	extu.w	r1			; r1 = step (1..255)

	mov.b	@(MB_OFF_MIN:16, er4), r6l
	mov.b	@(MB_OFF_MAX:16, er4), r6h

	btst	#2, @band_step_flags:24
	bne	.Lstep_dec:16

	; CW increment: r5 = min(r5 + r1, max)
	add.w	r1, r5
	mov.b	r6h, r2l
	extu.w	r2			; r2 = max
	cmp.w	r2, r5
	bls	.Lstep_clamp_min:16
	mov.w	r2, r5
	bra	.Lstep_clamp_min:16

.Lstep_dec:
	; CCW decrement: clamp at min without unsigned underflow
	mov.b	r6l, r2l
	extu.w	r2			; r2 = min
	add.w	r1, r2			; r2 = min + step
	cmp.w	r2, r5
	bls	.Lstep_set_min:16
	sub.w	r1, r5
	mov.b	r6h, r2l
	extu.w	r2
	cmp.w	r2, r5
	bls	.Lstep_apply:16
	mov.w	r2, r5
	bra	.Lstep_apply:16

.Lstep_set_min:
	mov.b	r6l, r5l
	bra	.Lstep_apply:16

.Lstep_clamp_min:
	mov.b	r6l, r2l
	extu.w	r2
	cmp.w	r2, r5
	bhs	.Lstep_apply:16
	mov.w	r2, r5

.Lstep_apply:
	mov.w	@er7+, r6		; r6l = old cur_val
	cmp.b	r6l, r5l
	beq	.Lstep_unchanged:16

	mov.b	#MB_OP_SET, r0l
	mov.b	r5l, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16		; r0l = accepted value
	cmp.b	r6l, r0l
	beq	.Lstep_unchanged:16

	mov.l	@er7+, er6
	mov.l	@er7+, er5
	mov.b	#1, r0l			; Z=0 -> changed
	rts

.Lstep_unchanged:
	mov.l	@er7+, er6
	mov.l	@er7+, er5
	sub.b	r0l, r0l		; Z=1 -> unchanged
	rts

; ---------------------------------------------------------------------------
; 3. Menu edit step hook (0x00b9b4 jsr menu_edit_step)
; ---------------------------------------------------------------------------
_mb_edit_step:
	mov.l	er0, @-er7
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Ledit_chk_idx:8
	mov.l	@er7+, er0
	jmp	@_mb_subscreen_turn:24
.Ledit_chk_idx:
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	bhs	.Ledit_bus:16
	mov.l	@er7+, er0
	jmp	@menu_edit_step:24

.Ledit_bus:
	mov.l	@er7+, er0
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	mov.b	@menu_selected_index:24, r0l
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	bsr	mb_nth_slot:16
	mov.l	er0, er4
	beq	.Ledit_done:16
	mov.b	r1l, r5l		; physical slot_k (0..95)

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY
	bne	.Ledit_done:16

	bsr	mb_step_desc:16
	beq	.Ledit_done:16		; unchanged (clamped) -> do not mark dirty

	mov.b	#MB_EDIT_DIRTY, r0l
	mov.b	r0l, @mb_edit_state:24
	mov.b	r5l, @mb_edit_slot:24

.Ledit_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; 4. Menu CLAR default reset hook (0x005da8 jsr menu_item_reset_default)
; ---------------------------------------------------------------------------
_mb_reset_default:
	mov.l	er0, @-er7
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lreset_chk_idx:8
	mov.l	@er7+, er0
	jmp	@_mb_subscreen_clar:24
.Lreset_chk_idx:
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	bhs	.Lreset_bus:16
	mov.l	@er7+, er0
	jmp	@menu_item_reset_default:24

.Lreset_bus:
	mov.l	@er7+, er0
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	mov.b	@menu_selected_index:24, r0l
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	bsr	mb_nth_slot:16
	mov.l	er0, er4
	beq	.Lreset_done:16
	mov.b	r1l, r5l		; physical slot_k (0..95)

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY
	bne	.Lreset_done:16

	mov.b	#MB_OP_SET, r0l
	mov.b	@(MB_OFF_DEFAULT:16, er4), r0h
	mov.l	er4, er1
	bsr	mb_call_op:16

	mov.b	#MB_EDIT_CLAR_RESET, r0l
	mov.b	r0l, @mb_edit_state:24
	mov.b	r5l, @mb_edit_slot:24

.Lreset_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; 5. Menu MULTI commit / exit edit hook (0x0043a6 jsr menu_exit_edit_mode)
; ---------------------------------------------------------------------------
_mb_exit_edit_mode:
	mov.l	er0, @-er7
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lexit_chk_idx:8
	mov.l	@er7+, er0
	jmp	@_mb_subscreen_multi:24
.Lexit_chk_idx:
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	bhs	.Lexit_bus:16
	mov.l	@er7+, er0
	jmp	@menu_exit_edit_mode:24

.Lexit_bus:
	mov.l	@er7+, er0
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	bclr	#2, @radio_mode_flags:24

	mov.b	@menu_selected_index:24, r0l
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	bsr	mb_nth_slot:16
	mov.l	er0, er4
	beq	.Lexit_clear:16
	mov.b	r1l, r5l		; physical slot_k (0..95)

	mov.b	#MB_OP_COMMIT, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16

	; Persist accept-defaults bitmap transition for committed edit or CLAR reset
	mov.b	@mb_edit_state:24, r0l
	mov.b	@mb_edit_slot:24, r1l
	sub.b	r2l, r2l
	mov.b	r2l, @mb_edit_state:24
	cmp.b	r5l, r1l
	bne	.Lexit_vfo:16
	cmp.b	#MB_EDIT_DIRTY, r0l
	beq	.Lexit_pin:16
	cmp.b	#MB_EDIT_CLAR_RESET, r0l
	bne	.Lexit_vfo:16
	mov.b	r5l, r0l
	mov.b	#1, r0h			; restore bit to 1 (accept defaults)
	bsr	mb_bitmap_update_slot:16
	bra	.Lexit_vfo:16
.Lexit_pin:
	mov.b	r5l, r0l
	sub.b	r0h, r0h		; clear bit to 0 (user-pinned)
	bsr	mb_bitmap_update_slot:16

.Lexit_vfo:
	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#5, r0l			; MB_FLAG_VFO_REFRESH
	beq	.Lexit_done:16
	jsr	@vfo_mark_full_refresh:24
	bra	.Lexit_done:16

.Lexit_clear:
	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24

.Lexit_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; 6. Rollback-safe FRAM 0x0156 cursor save (0x004146 & 0x004e1a)
;    Clamps persisted FRAM 0x0156..0x0157 to (0x9e, 3) whenever the live
;    cursor sits on a custom 19-xx item, preserving live RAM during the
;    current power session.
; ---------------------------------------------------------------------------
_mb_save_cursor_safe:
	mov.l	er0, @-er7
	btst	#2, @radio_mode_flags:24
	beq	.Lsave_no_sub:8
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lsave_no_sub:8
	jsr	@_mb_subscreen_abort:24
.Lsave_no_sub:
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	bhs	.Lsave_clamp:16
	mov.l	@er7+, er0
	jmp	@fram_save_setting_156:24

.Lsave_clamp:
	mov.l	@er7+, er0
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24

	mov.w	@menu_selected_index:24, r4
	mov.w	#0x9e03, r0		; 18-03 (0x9e), row 3
	mov.w	r0, @menu_selected_index:24
	jsr	@fram_save_setting_156:24
	mov.w	r4, @menu_selected_index:24

	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; 7. CAT EX handler (cat_handler_table[32] @ 0x019434)
;    Forwards EX1901..EX1996 reads/writes to the registered slot consumer.
;    All non-19 EX commands restore ER0..ER3 identically and tail-jump to
;    stock cat_cmd_ex (0x01a558).
; ---------------------------------------------------------------------------
_mb_cat_ex:
	stm.l	er0-er3, @-er7
	mov.b	@cat_cmd_param_len:24, r0l
	cmp.b	#4, r0l
	blo	.Lcat_stock:16
	mov.w	@cat_cmd_buffer+2:24, r1
	cmp.w	#0x3139, r1		; "19"
	bne	.Lcat_stock:16

	; Group 19 confirmed. Discard saved stock regs after saving ER4..ER6.
	stm.l	er4-er6, @-er7

	; Parse 2-digit item number II at cat_cmd_buffer+4..+5
	mov.b	@cat_cmd_buffer+4:24, r0l
	add.b	#-'0', r0l
	cmp.b	#9, r0l
	bhi	.Lcat_err:16
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	mov.b	@cat_cmd_buffer+5:24, r1l
	add.b	#-'0', r1l
	cmp.b	#9, r1l
	bhi	.Lcat_err:16
	add.b	r1l, r0l		; item_num = 0..99
	beq	.Lcat_ex1900:16		; 00 -> EX1900 bitmap query / reset
	dec.b	r0l			; slot_k = 0..98 (mb_get_slot_by_k checks < 96)
	extu.w	r0
	mov.w	r0, e5			; save physical slot_k across parsing & consumer ops
	bsr	mb_get_slot_by_k:16
	mov.l	er0, er4
	beq	.Lcat_err:16

	; Expected decimal digit width r5l = 1 (<=9), 2 (<=99), or 3 (<=255)
	mov.b	@(MB_OFF_MAX:16, er4), r0l
	mov.b	#1, r5l
	cmp.b	#9, r0l
	bls	.Lcat_w_ok:16
	mov.b	#2, r5l
	cmp.b	#99, r0l
	bls	.Lcat_w_ok:16
	mov.b	#3, r5l
.Lcat_w_ok:

	mov.b	@cat_cmd_param_len:24, r0l
	cmp.b	#4, r0l
	beq	.Lcat_read:16

	; Write: param_len must equal 4 + r5l
	mov.b	#4, r1l
	add.b	r5l, r1l
	cmp.b	r1l, r0l
	bne	.Lcat_err:16

	; Reject READ_ONLY items
	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#4, r0l
	bne	.Lcat_err:16

	; Parse r5l decimal digits at cat_cmd_buffer+6 into 16-bit r6
	mov.l	#cat_cmd_buffer+6, er2
	sub.w	r6, r6
	mov.b	r5l, r5h
.Lcat_parse:
	mov.b	@er2+, r1l
	add.b	#-'0', r1l
	cmp.b	#9, r1l
	bhi	.Lcat_err:16
	; r6 = r6 * 10 + r1l (16-bit; max 999)
	mov.w	r6, r0
	shll.w	r0			; 2*r6
	mov.w	r0, r3
	shll.w	r3
	shll.w	r3			; 8*r6
	add.w	r3, r0			; 10*r6
	extu.w	r1
	add.w	r1, r0
	mov.w	r0, r6
	dec.b	r5h
	bne	.Lcat_parse:16

	; Range check min_val <= r6 <= max_val (16-bit)
	mov.b	@(MB_OFF_MIN:16, er4), r0l
	extu.w	r0
	cmp.w	r0, r6
	blo	.Lcat_err:16
	mov.b	@(MB_OFF_MAX:16, er4), r0l
	extu.w	r0
	cmp.w	r0, r6
	bhi	.Lcat_err:16

	; SET then COMMIT
	mov.b	#MB_OP_SET, r0l
	mov.b	r6l, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16

	mov.b	#MB_OP_COMMIT, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16

	mov.w	e5, r0			; r0l = physical slot_k (0..95)
	sub.b	r0h, r0h		; clear bit to 0 (user-pinned)
	bsr	mb_bitmap_update_slot:16

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#5, r0l			; MB_FLAG_VFO_REFRESH
	beq	.Lcat_write_done:16
	jsr	@vfo_mark_full_refresh:24

.Lcat_write_done:
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	rts

.Lcat_read:
	; GET value and clamp to <= max_val for fixed-width decimal output
	sub.b	r0l, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16		; r0l = val
	mov.b	@(MB_OFF_MAX:16, er4), r1l
	cmp.b	r1l, r0l
	bls	.Lcat_rd_fmt:16
	mov.b	r1l, r0l
.Lcat_rd_fmt:
	mov.l	#cat_cmd_buffer+6, er2
	cmp.b	#3, r5l
	blo	.Lcat_rd_chk2:16
	extu.w	r0
	mov.b	#100, r1l
	divxu.b	r1l, r0
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	r0h, r0l
	bra	.Lcat_rd_2:16
.Lcat_rd_chk2:
	cmp.b	#2, r5l
	blo	.Lcat_rd_1:16
.Lcat_rd_2:
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	r0h, r0l
.Lcat_rd_1:
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	#';', r0l
	mov.b	r0l, @er2+

	; Total length = 7 + r5l in r0l; pop er4-er6 and discard saved er0-er3
	mov.b	#7, r0l
	add.b	r5l, r0l
	ldm.l	@er7+, er4-er6
	add.l	#16, er7
	jmp	@cat_send_reply:24

.Lcat_err:
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	jmp	@cat_send_error:24

; EX1900; -> EX1900<24 uppercase hex chars>; (12-byte accept-defaults bitmap)
; EX1900R<NN>; -> set slot NN-1 (NN=01..96) bit back to 1 (accept defaults)
.Lcat_ex1900:
	mov.b	@cat_cmd_param_len:24, r0l
	cmp.b	#4, r0l
	beq	.Lcat_1900_read:16
	cmp.b	#7, r0l			; "1900R" + 2 digits
	bne	.Lcat_err:16
	mov.b	@cat_cmd_buffer+6:24, r0l
	cmp.b	#'R', r0l
	bne	.Lcat_err:16
	mov.b	@cat_cmd_buffer+7:24, r0l
	add.b	#-'0', r0l
	cmp.b	#9, r0l
	bhi	.Lcat_err:16
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	mov.b	@cat_cmd_buffer+8:24, r1l
	add.b	#-'0', r1l
	cmp.b	#9, r1l
	bhi	.Lcat_err:16
	add.b	r1l, r0l		; NN = 0..99
	beq	.Lcat_err:16		; 00 invalid
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhi	.Lcat_err:16		; 97..99 invalid
	dec.b	r0l			; slot_k = 0..95
	mov.b	#1, r0h			; restore bit to 1 (accept defaults)
	bsr	mb_bitmap_update_slot:16
	bra	.Lcat_write_done:16

.Lcat_1900_read:
	sub.l	#MENU_BUS_BITMAP_BYTES, er7
	mov.w	#MB_BITMAP_FRAM_ADDR, r1
	mov.w	#MENU_BUS_BITMAP_BYTES, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.l	er7, er1
	mov.l	#cat_cmd_buffer+6, er2
	mov.b	#MENU_BUS_BITMAP_BYTES, r3l
.Lcat_1900_hex:
	mov.b	@er1+, r0l
	mov.b	r0l, r0h
	shlr.b	r0h
	shlr.b	r0h
	shlr.b	r0h
	shlr.b	r0h
	cmp.b	#10, r0h
	blo	.Lcat_hi_dig:8
	add.b	#('A' - '0' - 10), r0h
.Lcat_hi_dig:
	add.b	#'0', r0h
	mov.b	r0h, @er2+
	and.b	#0x0f, r0l
	cmp.b	#10, r0l
	blo	.Lcat_lo_dig:8
	add.b	#('A' - '0' - 10), r0l
.Lcat_lo_dig:
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	dec.b	r3l
	bne	.Lcat_1900_hex:16

	mov.b	#';', r0l
	mov.b	r0l, @er2+
	add.l	#MENU_BUS_BITMAP_BYTES, er7

	mov.b	#(6 + MENU_BUS_BITMAP_BYTES * 2 + 1), r0l
	ldm.l	@er7+, er4-er6
	add.l	#16, er7
	jmp	@cat_send_reply:24

.Lcat_stock:
	ldm.l	@er7+, er0-er3
	jmp	@cat_cmd_ex:24

; ---------------------------------------------------------------------------
; 8. MBH1 Exported Helper ABI (jumped to from 0x51188..0x5119b)
;    All entries preserve ER4..ER6 and SP; may clobber ER0..ER3 and CCR.
; ---------------------------------------------------------------------------

; 0x51188: mb_api_live_to_slot
; In:  r0l = menu_selected_index
; Out: er0 = valid desc ptr (0, Z=1 if < 159 or invalid), r1l = slot_k (0..95)
_mb_api_live_to_slot:
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	blo	.Lapi_l2s_bad:16
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	bra	mb_nth_slot:16
.Lapi_l2s_bad:
	sub.l	er0, er0
	sub.b	r1l, r1l
	rts

; 0x5118c: mb_api_slot_to_live
; In:  r0l = slot_k (0..95)
; Out: er0 = valid desc ptr (0, Z=1 if uninstalled/invalid), r1l = live index (159..254)
_mb_api_slot_to_live:
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Lapi_s2l_bad:16
	stm.l	er4-er6, @-er7
	mov.l	#menu_bus_slots, er4
	mov.b	r0l, r5l		; target slot_k (0..95)
	sub.b	r5h, r5h		; k = 0..target
	mov.b	#MENU_BUS_STOCK_COUNT, r6l	; running live index (159..254)
.Lapi_s2l_loop:
	cmp.b	r5l, r5h
	beq	.Lapi_s2l_target:16
	mov.l	@er4+, er0
	bsr	mb_validate_desc:16
	beq	.Lapi_s2l_next:16
	inc.b	r6l
.Lapi_s2l_next:
	inc.b	r5h
	bra	.Lapi_s2l_loop:16
.Lapi_s2l_target:
	mov.l	@er4, er0
	bsr	mb_validate_desc:16
	beq	.Lapi_s2l_fail:16
	mov.b	r6l, r1l
	mov.l	er0, er0		; guarantee Z=0
	ldm.l	@er7+, er4-er6
	rts
.Lapi_s2l_fail:
	sub.l	er0, er0
	sub.b	r1l, r1l
	ldm.l	@er7+, er4-er6
	rts
.Lapi_s2l_bad:
	sub.l	er0, er0
	sub.b	r1l, r1l
	rts

; 0x51190: mb_api_get_desc
; In:  r0l = slot_k (0..95)
; Out: er0 = valid desc ptr (0, Z=1 if uninstalled/invalid)
_mb_api_get_desc:
	bra	mb_get_slot_by_k:16

; 0x51194: mb_api_step_and_commit
; In:  r0l = slot_k (0..95); direction from band_step_flags bit 2 (0=CW, 1=CCW)
; Out: r0l = 1 (Z=0) if editable & active; 0 (Z=1) if uninstalled or READ_ONLY
_mb_api_step_and_commit:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r5l		; physical slot_k (0..95)
	bsr	mb_get_slot_by_k:16
	mov.l	er0, er4
	beq	.Lapi_sac_fail:16

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY
	bne	.Lapi_sac_fail:16

	bsr	mb_step_desc:16
	beq	.Lapi_sac_ok:16		; already clamped -> skip COMMIT & bitmap write, still return 1

	mov.b	#MB_OP_COMMIT, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16

	mov.b	r5l, r0l
	sub.b	r0h, r0h		; clear bit to 0 (user-pinned)
	bsr	mb_bitmap_update_slot:16

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#5, r0l			; MB_FLAG_VFO_REFRESH
	beq	.Lapi_sac_ok:16
	jsr	@vfo_mark_full_refresh:24

.Lapi_sac_ok:
	mov.b	#1, r0l			; Z=0
	ldm.l	@er7+, er4-er6
	rts

.Lapi_sac_fail:
	sub.b	r0l, r0l		; Z=1
	ldm.l	@er7+, er4-er6
	rts

; 0x51198: mb_api_format_toast
; In:  r0l = slot_k (0..95), er3 = 28-byte toast buffer
; Out: r0l = 1 (Z=0) if formatted + status_overlay_flags bit 0 set; 0 (Z=1) if uninstalled
_mb_api_format_toast:
	stm.l	er4-er6, @-er7
	mov.l	er3, er5		; er5 = 28-byte toast buffer
	bsr	mb_get_slot_by_k:16
	mov.l	er0, er4
	beq	.Lapi_fmt_fail:16

	; Space-fill 28-byte toast buffer
	mov.l	er5, er2
	mov.b	#28, r1l
	mov.b	#0x20, r1h
.Lapi_fmt_sp:
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lapi_fmt_sp:16

	; Line 1 ([0..13]): copy first 14 bytes of desc->title
	mov.l	er4, er1
	add.l	#MB_OFF_TITLE, er1
	mov.l	er5, er2
	mov.b	#14, r0l
.Lapi_fmt_ttl:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2+
	dec.b	r0l
	bne	.Lapi_fmt_ttl:16

	; Allocate 16-byte stack scratch (15 bytes space-filled) to guard CALLBACK FORMAT
	sub.l	#16, er7
	mov.l	er7, er2
	mov.b	#15, r1l
	mov.b	#0x20, r1h
.Lapi_fmt_vsp:
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lapi_fmt_vsp:16

	; GET current value and format into 15-byte stack scratch
	sub.b	r0l, r0l		; MB_OP_GET
	sub.b	r0h, r0h
	mov.l	er4, er1
	bsr	mb_call_op:16		; r0l = current value
	mov.l	er7, er3
	bsr	mb_format_value:16

	; Line 2 ([14..27]): copy first 14 bytes of formatted value
	mov.l	er7, er1
	mov.l	er5, er2
	add.l	#14, er2
	mov.b	#14, r0l
.Lapi_fmt_val:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2+
	dec.b	r0l
	bne	.Lapi_fmt_val:16

	add.l	#16, er7
	bset	#0, @status_overlay_flags:24
	mov.b	#1, r0l			; Z=0
	ldm.l	@er7+, er4-er6
	rts

.Lapi_fmt_fail:
	sub.b	r0l, r0l		; Z=1
	ldm.l	@er7+, er4-er6
	rts

	.section .rodata
	.align 2
.Lgroup_mods:
	.ascii "MODS      "
