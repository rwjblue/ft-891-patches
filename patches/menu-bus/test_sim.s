; H8SX CPU simulator harness for patches/menu-bus/entry.s.
; Sim linker places .data at 0x40000 (inside the [0x40000, 0x60000) range).
	.h8300sx
	.include "include/menu_bus.inc"

	.data
	.align 2
	.global menu_bus_slots, menu_selected_index, menu_cursor_row
	.global mb_edit_state, mb_edit_slot
	.global radio_mode_flags, band_step_flags, menu_labels
	.global menu_fmt_call_site, panel_operating_stage_payload, panel_screen_stage_buf
	.global status_overlay_flags, cat_cmd_buffer, cat_cmd_param_len

; 96-slot table (slots 0..95). Seed slots 0, 2, 5, 7, 95 + bad pointers.
menu_bus_slots:
	.long desc_bool			; slot 0 -> 19-01
	.long 0xffffffff		; slot 1 -> empty
	.long desc_enum			; slot 2 -> 19-03
	.long 0x00040001		; slot 3 -> odd (invalid)
	.long 0x00060000		; slot 4 -> out of range (invalid)
	.long desc_cb			; slot 5 -> 19-06
	.long desc_bad_abi		; slot 6 -> bad ABI version (invalid)
	.long desc_ro			; slot 7 -> 19-08 (READ_ONLY)
	.rept 87
	.long 0xffffffff
	.endr
	.long desc_int			; slot 95 -> 19-96

	.align 2
desc_bool:
	.byte 1, MB_KIND_BOOL, 0, 0, 1, 1, 0, 0
	.long 0
	.long ops_bool
	.ascii "SWR TONE       "
	.byte 0

	.align 2
desc_enum:
	.byte 1, MB_KIND_ENUM | MB_FLAG_VFO_REFRESH, 0, 0, 2, 1, 0, 0
	.long enum_labels
	.long ops_enum
	.ascii "BAND KEY       "
	.byte 0

	.align 2
desc_cb:
	.byte 1, MB_KIND_CALLBACK, 1, 0, 3, 1, 0, 0
	.long 0
	.long ops_cb
	.ascii "ATAS TARGET    "
	.byte 0

	.align 2
desc_ro:
	.byte 1, MB_KIND_INT | MB_FLAG_READ_ONLY, 42, 0, 255, 1, 0, 0
	.long 0
	.long ops_ro
	.ascii "RO INFO        "
	.byte 0

	.align 2
desc_int:
	.byte 1, MB_KIND_INT, 15, 5, 250, 5, 0, 0
	.long 0
	.long ops_int
	.ascii "WAIT DEFER     "
	.byte 0

	.align 2
desc_bad_abi:
	.byte 2, MB_KIND_BOOL, 0, 0, 1, 1, 0, 0
	.long 0
	.long ops_bool
	.ascii "BAD ABI        "
	.byte 0

	.align 2
enum_labels:
	.ascii "PICKER    "
	.ascii "UP-DN     "
	.ascii "HYBRID    "

; Consumer handlers placed in .data (0x40000+) so mb_check_ptr accepts them.
	.align 2
ops_bool:
	mov.l	#val_bool, er2
	bra	ops_common:16
	.align 2
ops_enum:
	mov.l	#val_enum, er2
	bra	ops_common:16
	.align 2
ops_cb:
	cmp.b	#MB_OP_FORMAT, r0l
	bne	.Lcb_rw:16
	mov.w	#0x4342, r1		; "CB"
	mov.w	r1, @er3+
	mov.b	#'=', r1l
	mov.b	r1l, @er3+
	add.b	#'0', r0h
	mov.b	r0h, @er3
	; Also write byte 14 (er3+11 since er3 advanced by 3) to verify 15-byte scratch prevents overrun.
	mov.b	#'!', r1l
	mov.b	r1l, @(11:16, er3)
	rts
.Lcb_rw:
	mov.l	#val_cb, er2
	bra	ops_common:16
	.align 2
ops_ro:
	mov.l	#val_ro, er2
	bra	ops_common:16
	.align 2
ops_int:
	mov.l	#val_int, er2
ops_common:
	cmp.b	#MB_OP_GET, r0l
	beq	.Lops_get:16
	cmp.b	#MB_OP_SET, r0l
	beq	.Lops_set:16
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lops_commit:16
	rts
.Lops_get:
	mov.b	@er2, r0l
	rts
.Lops_set:
	mov.b	r0h, @er2
	mov.b	r0h, r0l
	rts
.Lops_commit:
	mov.b	@er2, r0l
	mov.b	r0l, @(1:16, er2)
	mov.b	@(2:16, er2), r0l
	inc.b	r0l
	mov.b	r0l, @(2:16, er2)
	rts

; Live, saved, commit_count per mock consumer
val_bool:	.byte 0, 0, 0
val_enum:	.byte 1, 1, 0
val_cb:		.byte 2, 2, 0
val_ro:		.byte 42, 42, 0
val_int:	.byte 10, 10, 0

; Stock RAM / state mocks
	.align 2
mb_edit_state:		.byte 0
mb_edit_slot:		.byte 0
menu_selected_index:	.byte 0
menu_cursor_row:	.byte 0
radio_mode_flags:	.byte 0
band_step_flags:	.byte 0
cat_cmd_param_len:	.byte 0
status_overlay_flags:	.byte 0
	.align 2
toast_guard_pre:	.long 0xa5a5a5a5
toast_buf:		.space 28
toast_guard_post:	.long 0x5a5a5a5a
	.align 2
cat_cmd_buffer:		.space 64
	.align 2
panel_operating_stage_payload:	.space 184
	.align 2
panel_screen_stage_buf:		.space 504
	.align 2
; Stub 0x0253a2 jsr target: 0x5e000000 | mock_fmt_value
menu_fmt_call_site:	.long 0

; Synthetic 159 x 35-byte stock menu_labels (only indices 156..158 need real text)
	.align 2
menu_labels:
	.space 156 * 35
	.ascii "18-01VERSION   MAIN VERSION        "
	.ascii "18-02VERSION   DSP VERSION         "
	.ascii "18-03VERSION   LCD VERSION         "

; Call counters / observability
	.align 2
cnt_stock_edit:		.byte 0
cnt_stock_reset:	.byte 0
cnt_stock_exit:		.byte 0
cnt_stock_build:	.byte 0
cnt_vfo_refresh:	.byte 0
cnt_cat_stock:		.byte 0
cnt_cat_err:		.byte 0
cnt_cat_reply:		.byte 0
last_cat_reply_len:	.byte 0
last_fram_156:		.word 0
last_cat_r3l:		.byte 0
cnt_bm_writes:		.byte 0
cnt_multi_done:		.byte 0
cnt_popup_close:	.byte 0
sub_refuse_enter:	.byte 0
sub_entered:		.byte 0
sub_row:		.byte 0
sub_editing:		.byte 0
sub_val:		.byte 5
sub_aborted:		.byte 0
	.align 2
desc_sub:
	.byte 1, MB_KIND_INT | MB_FLAG_SUBSCREEN | MB_FLAG_VFO_REFRESH, 5, 0, 9, 1, 0, 0
	.long 0
	.long ops_sub
	.ascii "SUB PROBE      "
	.byte 0
	.align 2
ops_sub:
	cmp.b	#MB_OP_GET, r0l
	beq	.Lsub_get:16
	cmp.b	#MB_OP_SET, r0l
	beq	.Lsub_set:16
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lsub_ret:16
	cmp.b	#MB_OP_SUBSCREEN_ENTER, r0l
	beq	.Lsub_enter:16
	cmp.b	#MB_OP_SUBSCREEN_TURN, r0l
	beq	.Lsub_turn:16
	cmp.b	#MB_OP_SUBSCREEN_KEY, r0l
	beq	.Lsub_key:16
	cmp.b	#MB_OP_SUBSCREEN_RENDER, r0l
	beq	.Lsub_render:16
.Lsub_ret:
	rts
.Lsub_get:
	mov.b	@sub_val:24, r0l
	rts
.Lsub_set:
	mov.b	r0h, @sub_val:24
	mov.b	r0h, r0l
	rts
.Lsub_enter:
	mov.b	@sub_refuse_enter:24, r0l
	bne	.Lsub_enter_no:8
	mov.b	#1, r0l
	mov.b	r0l, @sub_entered:24
	sub.b	r0l, r0l
	mov.b	r0l, @sub_row:24
	mov.b	r0l, @sub_editing:24
	mov.b	#1, r0l
	rts
.Lsub_enter_no:
	sub.b	r0l, r0l
	rts
.Lsub_turn:
	mov.b	@sub_editing:24, r1l
	bne	.Lsub_turn_val:8
	mov.b	@sub_row:24, r1l
	mov.b	r0h, r0h
	bne	.Lsub_row_ccw:8
	cmp.b	#3, r1l
	bhs	.Lsub_ret:8
	inc.b	r1l
	mov.b	r1l, @sub_row:24
	rts
.Lsub_row_ccw:
	mov.b	r1l, r1l
	beq	.Lsub_ret:8
	dec.b	r1l
	mov.b	r1l, @sub_row:24
	rts
.Lsub_turn_val:
	mov.b	@sub_val:24, r1l
	mov.b	r0h, r0h
	bne	.Lsub_val_ccw:8
	cmp.b	#9, r1l
	bhs	.Lsub_ret:8
	inc.b	r1l
	mov.b	r1l, @sub_val:24
	rts
.Lsub_val_ccw:
	mov.b	r1l, r1l
	beq	.Lsub_ret:8
	dec.b	r1l
	mov.b	r1l, @sub_val:24
	rts
.Lsub_key:
	cmp.b	#MB_KEY_MULTI, r0h
	beq	.Lsub_k_multi:8
	cmp.b	#MB_KEY_F, r0h
	beq	.Lsub_k_f:8
	cmp.b	#MB_KEY_CLAR, r0h
	beq	.Lsub_k_clar:8
	cmp.b	#MB_KEY_ABORT, r0h
	bne	.Lsub_k_stay:8
	mov.b	#1, r0l
	mov.b	r0l, @sub_aborted:24
	sub.b	r0l, r0l
	rts
.Lsub_k_multi:
	mov.b	@sub_editing:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @sub_editing:24
	bra	.Lsub_k_stay:8
.Lsub_k_clar:
	mov.b	#5, r0l
	mov.b	r0l, @sub_val:24
	bra	.Lsub_k_stay:8
.Lsub_k_f:
	mov.b	@sub_editing:24, r0l
	beq	.Lsub_k_exit:8
	sub.b	r0l, r0l
	mov.b	r0l, @sub_editing:24
.Lsub_k_stay:
	mov.b	#1, r0l
	rts
.Lsub_k_exit:
	sub.b	r0l, r0l
	rts
.Lsub_render:
	mov.b	@sub_row:24, r0l
	mov.b	@sub_editing:24, r1l
	beq	.Lsub_rnd_cur:8
	or.b	#0x08, r0l
.Lsub_rnd_cur:
	mov.b	r0l, @er3
	mov.b	#0x01, r0l
	mov.b	r0l, @(1:16, er3)
	; Write "SUB0 " at row 0 ID (+2) and digit at row 0 value (+37)
	mov.l	#0x53554230, er0
	mov.l	er0, @(2:16, er3)
	mov.b	@sub_val:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @(37:16, er3)
	rts
	.align 2
sim_bitmap_fram:
	.rept MENU_BUS_BITMAP_BYTES
	.byte 0xff
	.endr

; ---------------------------------------------------------------------------
; Stubs for stock MAIN routines
; ---------------------------------------------------------------------------
	.text
	.align 2
	.global menu_scroll_item, menu_edit_step, menu_item_is_default
	.global menu_item_reset_default, menu_exit_edit_mode, fram_save_setting_156
	.global fram_read_byte, fram_read_block, fram_write_byte
	.global vfo_mark_full_refresh, panel_buf_clear_183, panel_tx_buf_clear_500
	.global panel_build_operating_payload, panel_build_menu_screen_cont
	.global memcpy_bytes, cat_send_error, cat_send_reply, cat_cmd_ex
	.global menu_multi_done, panel_popup_close_all_and_save
	.global _main

menu_multi_done:
	mov.b	@cnt_multi_done:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_multi_done:24
	rts
panel_popup_close_all_and_save:
	mov.b	@cnt_popup_close:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_popup_close:24
	bclr	#3, @radio_mode_flags:24
	jsr	@_mb_save_cursor_safe:24
	orc	#0x01, ccr
	rts

menu_scroll_item:
	rts
menu_edit_step:
	mov.b	@cnt_stock_edit:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_stock_edit:24
	rts
menu_item_reset_default:
	mov.b	@cnt_stock_reset:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_stock_reset:24
	rts
menu_exit_edit_mode:
	mov.b	@cnt_stock_exit:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_stock_exit:24
	rts
fram_save_setting_156:
	mov.w	@menu_selected_index:24, r0
	mov.w	r0, @last_fram_156:24
	rts
fram_read_byte:
	; In: r1 = 16-bit FRAM addr (0x5ed0..0x5edb). Out: r0l = byte, r1 += 1; preserves r2, er3, er4-er6.
	cmp.w	#0x5ed0, r1
	blo	.Lfrb_bad:16
	cmp.w	#0x5edc, r1
	bhs	.Lfrb_bad:16
	mov.l	er2, @-er7
	mov.w	r1, r2
	sub.w	#0x5ed0, r2
	extu.l	er2
	add.l	#sim_bitmap_fram, er2
	mov.b	@er2, r0l
	inc.w	#1, r1
	mov.l	@er7+, er2
	rts
.Lfrb_bad:
	mov.b	#0, r0l
	rts
fram_write_byte:
	; In: r0l = byte, r1 = 16-bit FRAM addr (0x5ed0..0x5edb). Out: r0l = 0, r1 += 1; preserves r2, er3, er4-er6.
	cmp.w	#0x5ed0, r1
	blo	.Lfwb_bad:16
	cmp.w	#0x5edc, r1
	bhs	.Lfwb_bad:16
	mov.l	er2, @-er7
	mov.w	r1, r2
	sub.w	#0x5ed0, r2
	extu.l	er2
	add.l	#sim_bitmap_fram, er2
	mov.b	r0l, @er2
	mov.b	@cnt_bm_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_bm_writes:24
	sub.b	r0l, r0l
	inc.w	#1, r1
	mov.l	@er7+, er2
	rts
.Lfwb_bad:
	sub.b	r0l, r0l
	rts
fram_read_block:
	; In: r1 = 0x5ed0, r2 = count (12), er3 = dst. Out: r1 += count, r2 = 0, er3 += count; preserves er4-er6.
	cmp.w	#0x5ed0, r1
	blo	.Lfrblk_bad:16
	mov.w	r1, r0
	add.w	r2, r0
	cmp.w	#0x5edc, r0
	bhi	.Lfrblk_bad:16
	mov.l	er4, @-er7
	mov.w	r1, r4
	sub.w	#0x5ed0, r4
	extu.l	er4
	add.l	#sim_bitmap_fram, er4
.Lfrblk_lp:
	mov.b	@er4+, r0l
	mov.b	r0l, @er3+
	inc.w	#1, r1
	dec.w	#1, r2
	bne	.Lfrblk_lp:16
	mov.l	@er7+, er4
	rts
.Lfrblk_bad:
	rts
vfo_mark_full_refresh:
	mov.b	@cnt_vfo_refresh:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_vfo_refresh:24
	rts
panel_buf_clear_183:
	rts
panel_tx_buf_clear_500:
	mov.l	#panel_screen_stage_buf, er0
	mov.w	#500, r1
	sub.b	r2l, r2l
.Lclr500:
	mov.b	r2l, @er0+
	dec.w	#1, r1
	bne	.Lclr500:16
	rts
panel_build_operating_payload:
	rts
panel_build_menu_screen_cont:
	mov.b	@cnt_stock_build:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_stock_build:24
	rts
memcpy_bytes:
	; r0h = count, er1 = src, er2 = dst
	mov.b	r0h, r0h
	beq	.Lmc_done:16
.Lmc_loop:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lmc_loop:16
.Lmc_done:
	rts
menu_item_is_default:
	; Return C=1 for idx 156 (18-01), C=0 otherwise
	cmp.b	#156, r0l
	beq	.Lisdef_yes:16
	andc	#0xfe, ccr
	rts
.Lisdef_yes:
	orc	#0x01, ccr
	rts

; Mock live formatter at 0x0253a2 (mimics build-version on 18-01)
mock_fmt_value:
	cmp.b	#156, r0l
	bne	.Lfmt_other:16
	mov.l	#0x3043432d, er1	; "0CC-"
	mov.l	er1, @er3
	rts
.Lfmt_other:
	mov.l	#0x56303130, er1	; "V010"
	mov.l	er1, @er3
	rts

cat_send_error:
	mov.b	@cnt_cat_err:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_cat_err:24
	rts
cat_send_reply:
	mov.b	r0l, @last_cat_reply_len:24
	mov.b	@cnt_cat_reply:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_cat_reply:24
	rts
cat_cmd_ex:
	mov.b	r3l, @last_cat_r3l:24
	mov.b	@cnt_cat_stock:24, r0l
	inc.b	r0l
	mov.b	r0l, @cnt_cat_stock:24
	rts

; ---------------------------------------------------------------------------
; Test driver
; ---------------------------------------------------------------------------
_main:
	mov.l	er7, er6
	; Populate menu_fmt_call_site = 0x5e000000 | mock_fmt_value
	mov.l	#mock_fmt_value, er0
	or.l	#0x5e000000, er0
	mov.l	er0, @menu_fmt_call_site:24

	; --- 1. Scroll across 158 -> 159..163 and clamp at 163 (5 valid slots) ---
	mov.b	#158, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#3, r0l
	mov.b	r0l, @menu_cursor_row:24
	sub.b	r0l, r0l
	mov.b	r0l, @band_step_flags:24	; CW
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5
	mov.b	#8, r2l
.Lt_scroll:
	jsr	@_mb_scroll_item:24
	dec.b	r2l
	bne	.Lt_scroll:16
	cmp.l	er7, er6
	bne	.Lfail:16
	cmp.l	#0x11223344, er4
	bne	.Lfail:16
	cmp.l	#0x55667788, er5
	bne	.Lfail:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#163, r0l			; 158 + 5 valid slots
	bne	.Lfail:16

	; --- 2. Stock fast-path when all 4 rows are stock (idx 10, cur 2) ---
	mov.b	#10, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#2, r0l
	mov.b	r0l, @menu_cursor_row:24
	jsr	@_mb_build_menu_screen:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@cnt_stock_build:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; --- 3. Mixed screen: sel=159 (19-01), cur=3 -> rows 156,157,158,159 ---
	mov.b	#159, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#3, r0l
	mov.b	r0l, @menu_cursor_row:24
	mov.b	#0x0c, r0l			; menu active + edit
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_build_menu_screen:24
	cmp.l	er7, er6
	bne	.Lfail:16
	; Verify ext[0] = 3 | 8 = 0x0b
	mov.b	@panel_screen_stage_buf+0xb7:24, r0l
	cmp.b	#0x0b, r0l
	bne	.Lfail:16
	; Verify is_default mask: row 0 (18-01 -> C=1) and row 3 (19-01 val=0==def=0) -> 0x09
	mov.b	@panel_screen_stage_buf+0xb8:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail:16
	; Verify row 0 (18-01) got live formatter "0CC-"
	mov.l	@panel_screen_stage_buf+0xb9+35:24, er0
	cmp.l	#0x3043432d, er0
	bne	.Lfail:16
	; Verify row 3 (19-01): "19-01", "MODS", "SWR ", "OFF "
	mov.l	@panel_screen_stage_buf+0xb9+150:24, er0
	cmp.l	#0x31392d30, er0		; "19-0"
	bne	.Lfail:16
	mov.b	@panel_screen_stage_buf+0xb9+154:24, r0l
	cmp.b	#'1', r0l
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9+155:24, er0
	cmp.l	#0x4d4f4453, er0		; "MODS"
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9+185:24, er0
	cmp.l	#0x4f464620, er0		; "OFF "
	bne	.Lfail:16

	; --- 4. Mixed custom screen: sel=163 (19-96), cur=3 -> rows 19-03,19-06,19-08,19-96 ---
	mov.b	#163, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_build_menu_screen:24
	; Row 0 = slot 2 (19-03): "UP-D"
	mov.b	@panel_screen_stage_buf+0xb9+4:24, r0l
	cmp.b	#'3', r0l
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9+35:24, er0
	cmp.l	#0x55502d44, er0		; "UP-D"
	bne	.Lfail:16
	; Row 1 = slot 5 (19-06): "CB=2"
	mov.b	@panel_screen_stage_buf+0xb9+54:24, r0l
	cmp.b	#'6', r0l
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9+85:24, er0
	cmp.l	#0x43423d32, er0		; "CB=2"
	bne	.Lfail:16
	; Row 2 = slot 7 (19-08): "42  "
	mov.l	@panel_screen_stage_buf+0xb9+135:24, er0
	cmp.l	#0x34322020, er0		; "42  "
	bne	.Lfail:16
	; Row 3 = slot 95 (19-96): "19-96", "10  "
	mov.b	@panel_screen_stage_buf+0xb9+153:24, r0l
	cmp.b	#'9', r0l
	bne	.Lfail:16
	mov.b	@panel_screen_stage_buf+0xb9+154:24, r0l
	cmp.b	#'6', r0l
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9+185:24, er0
	cmp.l	#0x31302020, er0		; "10  "
	bne	.Lfail:16

	; --- 5. Edit step, CLAR reset, MULTI commit + VFO refresh ---
	; Stock fallback on idx 50
	mov.b	#50, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_edit_step:24
	jsr	@_mb_reset_default:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@cnt_stock_edit:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@cnt_stock_reset:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@cnt_stock_exit:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; Custom edit on idx 160 (slot 2 -> 19-03 ENUM):
	; First verify entering & exiting edit mode without stepping leaves bitmap untouched (0xFF, 0 writes).
	mov.b	#160, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail:16
	mov.b	@cnt_bm_writes:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail:16

	; Edit CW (1 -> 2), then CLAR (2 -> 0), then CW (0 -> 1), then commit -> pins slot 2 bit to 0 (0xFB)
	sub.b	r0l, r0l
	mov.b	r0l, @band_step_flags:24	; CW
	jsr	@_mb_edit_step:24
	mov.b	@val_enum:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	jsr	@_mb_reset_default:24
	mov.b	@val_enum:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail:16
	jsr	@_mb_edit_step:24
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x08, r0l			; edit bit 2 cleared, bit 1 NOT set
	bne	.Lfail:16
	mov.b	@val_enum+1:24, r0l		; saved == 1
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@cnt_vfo_refresh:24, r0l	; MB_FLAG_VFO_REFRESH triggered (2x incl. no-op edit)
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l	; slot 2 bit cleared -> 0xFB
	cmp.b	#0xfb, r0l
	bne	.Lfail:16
	mov.b	@cnt_bm_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; CLAR + MULTI commit (without subsequent CW edit) -> resets to 0 AND restores slot 2 bit to 1 (0xFF)
	jsr	@_mb_reset_default:24
	mov.b	@val_enum:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail:16
	; Clamped CCW at min=0 must not overwrite CLAR_RESET state
	mov.b	#0x04, r0l
	mov.b	r0l, @band_step_flags:24	; CCW
	jsr	@_mb_edit_step:24
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@val_enum+1:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l	; slot 2 bit restored -> 0xFF
	cmp.b	#0xff, r0l
	bne	.Lfail:16
	mov.b	@cnt_bm_writes:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16

	; Re-edit CW (0 -> 1) + commit -> pins slot 2 bit back to 0 (0xFB)
	sub.b	r0l, r0l
	mov.b	r0l, @band_step_flags:24	; CW
	jsr	@_mb_edit_step:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@val_enum+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xfb, r0l
	bne	.Lfail:16
	mov.b	@cnt_bm_writes:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16

	; Abandoned edit: step slot 0 (idx 159), then [F] exit (_mb_save_cursor_safe) -> does NOT pin slot 0
	mov.b	#159, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_edit_step:24
	jsr	@_mb_save_cursor_safe:24
	mov.b	@mb_edit_state:24, r0l
	bne	.Lfail:16
	jsr	@_mb_exit_edit_mode:24
	mov.b	@sim_bitmap_fram:24, r0l	; slot 0 bit still 1 (0xFB, only slot 2 pinned)
	cmp.b	#0xfb, r0l
	bne	.Lfail:16
	; Restore val_bool live & saved to 0 for later MBH1 test
	sub.b	r0l, r0l
	mov.b	r0l, @val_bool:24
	mov.b	r0l, @val_bool+1:24
	mov.b	r0l, @val_bool+2:24

	; READ_ONLY on idx 162 (slot 7 -> 19-08): step & reset are no-ops and leave bitmap untouched
	mov.b	#162, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_edit_step:24
	jsr	@_mb_reset_default:24
	jsr	@_mb_exit_edit_mode:24
	mov.b	@val_ro:24, r0l
	cmp.b	#42, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xfb, r0l
	bne	.Lfail:16

	; --- 6. Rollback-safe FRAM 0x0156 save ---
	mov.b	#160, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#2, r0l
	mov.b	r0l, @menu_cursor_row:24
	jsr	@_mb_save_cursor_safe:24
	mov.w	@last_fram_156:24, r0
	cmp.w	#0x9e03, r0			; persisted clamped (0x9e, 3)
	bne	.Lfail:16
	mov.b	@menu_selected_index:24, r0l	; live RAM preserved
	cmp.b	#160, r0l
	bne	.Lfail:16
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16

	; --- 7. CAT EX19XX read, write, errors, and non-19 stock pass-through ---
	; Stock pass-through: "EX1107;" with r3l=0x5a preserved
	mov.l	#0x45583131, er0		; "EX11"
	mov.l	er0, @cat_cmd_buffer:24
	mov.w	#0x3037, r0			; "07"
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#4, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	mov.b	#0x5a, r3l
	jsr	@_mb_cat_ex:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@cnt_cat_stock:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@last_cat_r3l:24, r0l
	cmp.b	#0x5a, r0l
	bne	.Lfail:16

	; Read EX1996; -> "EX1996010;" (len 10)
	mov.l	#0x45583139, er0		; "EX19"
	mov.l	er0, @cat_cmd_buffer:24
	mov.w	#0x3936, r0			; "96"
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#4, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@last_cat_reply_len:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail:16
	mov.l	@cat_cmd_buffer+6:24, er0
	cmp.l	#0x3031303b, er0		; "010;"
	bne	.Lfail:16

	; Write EX1996125; -> updates val_int live & saved to 125 and pins slot 95 (byte 11 -> 0x7F)
	mov.l	#0x3132353b, er0		; "125;"
	mov.l	er0, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@val_int:24, r0l
	cmp.b	#125, r0l
	bne	.Lfail:16
	mov.b	@val_int+1:24, r0l
	cmp.b	#125, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram+11:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail:16

	; Read EX1900; -> "EX1900FBFFFFFFFFFFFFFFFFFFFF7F;" (31 bytes)
	mov.w	#0x3030, r0			; "00"
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#4, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@last_cat_reply_len:24, r0l
	cmp.b	#31, r0l
	bne	.Lfail:16
	mov.w	@cat_cmd_buffer+6:24, r0	; "FB"
	cmp.w	#0x4642, r0
	bne	.Lfail:16
	mov.w	@cat_cmd_buffer+28:24, r0	; "7F"
	cmp.w	#0x3746, r0
	bne	.Lfail:16
	mov.b	@cat_cmd_buffer+30:24, r0l	; ";"
	cmp.b	#';', r0l
	bne	.Lfail:16

	; Reset EX1900R03; -> restores slot 2 bit (0xFF), preserves val_enum==1
	mov.b	#'R', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'3', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	mov.b	#7, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	cmp.l	er7, er6
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail:16
	mov.b	@val_enum:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; CLAR on 19-03 (idx 160, slot 2), then CAT EX19031;, then MULTI commit:
	; CAT write must invalidate pending CLAR reset so MULTI exit keeps slot 2 pinned (0xFB).
	mov.b	#160, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_reset_default:24
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_CLAR_RESET, r0l
	bne	.Lfail:16
	mov.w	#0x3033, r0			; "03"
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#5, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@mb_edit_state:24, r0l
	bne	.Lfail:16
	jsr	@_mb_exit_edit_mode:24
	mov.b	@val_enum+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xfb, r0l
	bne	.Lfail:16
	; Restore slot 2 bit to 1 via EX1900R03; for later tests
	mov.w	#0x3030, r0			; "00"
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#'R', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'3', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	mov.b	#7, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail:16

	; Reset EX1900R96; -> restores slot 95 bit (0xFF), preserves val_int==125
	mov.b	#'9', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'6', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	jsr	@_mb_cat_ex:24
	mov.b	@sim_bitmap_fram+11:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail:16
	mov.b	@val_int:24, r0l
	cmp.b	#125, r0l
	bne	.Lfail:16

	; Invalid EX1900 commands (R00, R97, X03, R3) -> 4 cat_send_error calls
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	r0l, @cat_cmd_buffer+8:24
	jsr	@_mb_cat_ex:24
	mov.b	#'9', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'7', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	jsr	@_mb_cat_ex:24
	mov.b	#'X', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'3', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	jsr	@_mb_cat_ex:24
	mov.b	#'R', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#6, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@cnt_cat_err:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail:16

	; Uninstalled EX1902; and out-of-range EX1997; -> cat_send_error (5x, 6x)
	mov.w	#0x3032, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#4, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.w	#0x3937, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	jsr	@_mb_cat_ex:24
	mov.b	@cnt_cat_err:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail:16

	; READ_ONLY write EX1908050; -> cat_send_error (7x), val_ro stays 42, bitmap stays 0xFF
	mov.w	#0x3038, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.l	#0x3035303b, er0
	mov.l	er0, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@cnt_cat_err:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail:16
	mov.b	@val_ro:24, r0l
	cmp.b	#42, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail:16

	; --- 8. MBH1 ABI markers & 5 exported helpers (via api.s trampolines) ---
	mov.l	@menu_bus_abi:24, er0
	cmp.l	#MENU_BUS_ABI_MAGIC, er0
	bne	.Lfail:16
	mov.l	@menu_bus_helper_abi:24, er0
	cmp.l	#MENU_BUS_HELPER_MAGIC, er0
	bne	.Lfail:16

	; Preserve ER4..ER6 across every MBH1 call
	mov.l	#0x13572468, er4
	mov.l	#0x24681357, er5

	; 8a. mb_api_live_to_slot <-> mb_api_slot_to_live round-trips (slots 0, 7, 95 + bad)
	mov.b	#158, r0l
	jsr	@mb_api_live_to_slot:24
	bne	.Lfail:16			; Z=1 expected for stock index
	mov.l	er0, er0
	bne	.Lfail:16

	mov.b	#159, r0l			; slot 0 -> 19-01 (verify Z=0 even when r1l==0!)
	jsr	@mb_api_live_to_slot:24
	beq	.Lfail:16
	cmp.l	#desc_bool, er0
	bne	.Lfail:16
	cmp.b	#0, r1l
	bne	.Lfail:16

	mov.b	#0, r0l
	jsr	@mb_api_slot_to_live:24
	beq	.Lfail:16
	cmp.l	#desc_bool, er0
	bne	.Lfail:16
	cmp.b	#159, r1l
	bne	.Lfail:16

	mov.b	#162, r0l			; slot 7 -> 19-08
	jsr	@mb_api_live_to_slot:24
	beq	.Lfail:16
	cmp.l	#desc_ro, er0
	bne	.Lfail:16
	cmp.b	#7, r1l
	bne	.Lfail:16

	mov.b	#7, r0l
	jsr	@mb_api_slot_to_live:24
	beq	.Lfail:16
	cmp.l	#desc_ro, er0
	bne	.Lfail:16
	cmp.b	#162, r1l
	bne	.Lfail:16

	mov.b	#163, r0l			; slot 95 -> 19-96
	jsr	@mb_api_live_to_slot:24
	beq	.Lfail:16
	cmp.l	#desc_int, er0
	bne	.Lfail:16
	cmp.b	#95, r1l
	bne	.Lfail:16

	mov.b	#95, r0l
	jsr	@mb_api_slot_to_live:24
	beq	.Lfail:16
	cmp.l	#desc_int, er0
	bne	.Lfail:16
	cmp.b	#163, r1l
	bne	.Lfail:16

	; Empty/invalid/out-of-range return 0, Z=1
	mov.b	#1, r0l
	jsr	@mb_api_slot_to_live:24
	bne	.Lfail:16
	mov.b	#96, r0l
	jsr	@mb_api_slot_to_live:24
	bne	.Lfail:16
	mov.b	#164, r0l
	jsr	@mb_api_live_to_slot:24
	bne	.Lfail:16

	; 8b. mb_api_get_desc
	mov.b	#2, r0l
	jsr	@mb_api_get_desc:24
	beq	.Lfail:16
	cmp.l	#desc_enum, er0
	bne	.Lfail:16
	mov.b	#1, r0l
	jsr	@mb_api_get_desc:24
	bne	.Lfail:16
	mov.b	#96, r0l
	jsr	@mb_api_get_desc:24
	bne	.Lfail:16

	; 8c. mb_api_step_and_commit:
	; Seed menu_selected_index = 42 and confirm it stays untouched.
	mov.b	#42, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	mov.b	r0l, @cnt_vfo_refresh:24
	mov.b	r0l, @band_step_flags:24	; CW

	; slot 0 (bool, val=0 -> 1, commits=1, pins bit 0 -> 0xFE)
	mov.b	#0, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@val_bool:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@val_bool+2:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail:16
	; Second CW at max=1: returns 1, skips FRAM commit & bitmap write
	mov.b	@cnt_bm_writes:24, r0l
	mov.w	r0, @-er7
	mov.b	#0, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_bool+2:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	@er7+, r1
	mov.b	@cnt_bm_writes:24, r0l
	cmp.b	r1l, r0l
	bne	.Lfail:16

	; slot 2 (enum + VFO_REFRESH, val=1 -> 2, pins bit 2 -> 0xFA, triggers vfo_mark_full_refresh)
	mov.b	#2, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_enum:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	@cnt_vfo_refresh:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xfa, r0l
	bne	.Lfail:16

	; slot 5 (callback, val=2 -> 3, pins bit 5 -> 0xDA) & slot 95 (int, val=125 -> CCW -> 120, pins bit 95 -> 0x7F)
	mov.b	#5, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_cb:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram:24, r0l
	cmp.b	#0xda, r0l
	bne	.Lfail:16
	mov.b	#0x04, r0l
	mov.b	r0l, @band_step_flags:24	; CCW
	mov.b	#95, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_int:24, r0l
	cmp.b	#120, r0l
	bne	.Lfail:16
	mov.b	@val_int+1:24, r0l
	cmp.b	#120, r0l
	bne	.Lfail:16
	mov.b	@sim_bitmap_fram+11:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail:16

	; READ_ONLY (slot 7) and uninstalled (slot 1) return 0 (Z=1)
	mov.b	#7, r0l
	jsr	@mb_api_step_and_commit:24
	bne	.Lfail:16
	mov.b	#1, r0l
	jsr	@mb_api_step_and_commit:24
	bne	.Lfail:16
	; menu_selected_index untouched
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#42, r0l
	bne	.Lfail:16

	; 8d. mb_api_format_toast across all 4 kinds + buffer guard + overlay flag
	sub.b	r0l, r0l
	mov.b	r0l, @status_overlay_flags:24
	mov.b	#0, r0l				; bool (ON)
	mov.l	#toast_buf, er3
	jsr	@mb_api_format_toast:24
	beq	.Lfail:16
	mov.b	@status_overlay_flags:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	@toast_buf:24, er0
	cmp.l	#0x53575220, er0		; "SWR "
	bne	.Lfail:16
	mov.l	@toast_buf+14:24, er0
	cmp.l	#0x4f4e2020, er0		; "ON  "
	bne	.Lfail:16

	mov.b	#2, r0l				; enum (HYBRID)
	mov.l	#toast_buf, er3
	jsr	@mb_api_format_toast:24
	beq	.Lfail:16
	mov.l	@toast_buf+14:24, er0
	cmp.l	#0x48594252, er0		; "HYBR"
	bne	.Lfail:16

	mov.b	#5, r0l				; callback (CB=3 + byte 14 '!' guard)
	mov.l	#toast_buf, er3
	jsr	@mb_api_format_toast:24
	beq	.Lfail:16
	mov.l	@toast_buf+14:24, er0
	cmp.l	#0x43423d33, er0		; "CB=3"
	bne	.Lfail:16
	mov.l	@toast_guard_pre:24, er0
	cmp.l	#0xa5a5a5a5, er0
	bne	.Lfail:16
	mov.l	@toast_guard_post:24, er0
	cmp.l	#0x5a5a5a5a, er0
	bne	.Lfail:16

	mov.b	#95, r0l			; int (120)
	mov.l	#toast_buf, er3
	jsr	@mb_api_format_toast:24
	beq	.Lfail:16
	mov.l	@toast_buf+14:24, er0
	cmp.l	#0x31323020, er0		; "120 "
	bne	.Lfail:16

	; Uninstalled slot returns 0 and leaves status_overlay_flags clear
	sub.b	r0l, r0l
	mov.b	r0l, @status_overlay_flags:24
	mov.b	#1, r0l
	mov.l	#toast_buf, er3
	jsr	@mb_api_format_toast:24
	bne	.Lfail:16
	mov.b	@status_overlay_flags:24, r0l
	bne	.Lfail:16

	; Confirm ER4..ER6 and SP preserved across all MBH1 calls
	cmp.l	#0x13572468, er4
	bne	.Lfail:16
	cmp.l	#0x24681357, er5
	bne	.Lfail:16

	; 9. Interactive 0x40 sub-screen lifecycle (MB_FLAG_SUBSCREEN in slot 10)
	mov.l	#desc_sub, er0
	mov.l	er0, @menu_bus_slots+40:24	; slot 10 -> 19-11 (ordinal 4 -> live idx 163)

	; 9a. Refused enter clears bit 2 and stays out of subscreen
	mov.b	#1, r0l
	mov.b	r0l, @sub_refuse_enter:24
	mov.b	#163, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#2, r0l
	mov.b	r0l, @menu_cursor_row:24
	mov.b	#0x0c, r0l			; bit 3 (Menu) | bit 2 (set by stock 0x439a)
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_enter_edit_mode:24
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x08, r0l			; bit 2 cleared on refusal
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	bne	.Lfail:16
	mov.b	@cnt_multi_done:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 9b. Accepted enter keeps bit 3 | bit 2 and sets MB_EDIT_SUBSCREEN + slot 10
	sub.b	r0l, r0l
	mov.b	r0l, @sub_refuse_enter:24
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_enter_edit_mode:24
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x0c, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_slot:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail:16

	; 9c. Turn CCW at row 0 clamps at 0; Turn CW (row 0 -> 1), MULTI push (enter value edit),
	;     CCW down to 0 and once more clamps at 0, then CW back to 6.
	mov.b	#0x04, r0l			; CCW
	mov.b	r0l, @band_step_flags:24
	jsr	@_mb_edit_step:24
	mov.b	@sub_row:24, r0l
	bne	.Lfail:16
	sub.b	r0l, r0l			; CW
	mov.b	r0l, @band_step_flags:24
	jsr	@_mb_edit_step:24
	mov.b	@sub_row:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	jsr	@_mb_exit_edit_mode:24		; MULTI -> enter value edit, stays in subscreen
	mov.b	@sub_editing:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lfail:16
	; Set val = 0, turn CCW -> must clamp at 0 (not wrap to 255)
	sub.b	r0l, r0l
	mov.b	r0l, @sub_val:24
	mov.b	#0x04, r0l
	mov.b	r0l, @band_step_flags:24
	jsr	@_mb_edit_step:24
	mov.b	@sub_val:24, r0l
	bne	.Lfail:16
	; Restore val = 5 and turn CW -> 6
	mov.b	#5, r0l
	mov.b	r0l, @sub_val:24
	sub.b	r0l, r0l
	mov.b	r0l, @band_step_flags:24
	jsr	@_mb_edit_step:24		; CW -> val 5 -> 6
	mov.b	@sub_val:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail:16

	; 9d. Render 0x40 sub-screen: ext[0]=0x09 (row 1 | invert), ext[1]=1, row0="SUB0" val="6"
	jsr	@_mb_build_menu_screen:24
	mov.b	@panel_screen_stage_buf:24, r0l
	cmp.b	#0x40, r0l
	bne	.Lfail:16
	mov.b	@panel_screen_stage_buf+0xb7:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail:16
	mov.l	@panel_screen_stage_buf+0xb9:24, er0
	cmp.l	#0x53554230, er0
	bne	.Lfail:16
	mov.b	@panel_screen_stage_buf+0xb9+35:24, r0l
	cmp.b	#'6', r0l
	bne	.Lfail:16

	; 9e. Live CAT EX19117; while subscreen open updates val=7 WITHOUT dropping subscreen!
	mov.l	#0x45583139, er0
	mov.l	er0, @cat_cmd_buffer:24
	mov.l	#0x3131373b, er0
	mov.l	er0, @cat_cmd_buffer+4:24
	mov.b	#5, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@sub_val:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lfail:16

	; 9f. CLAR resets val -> 5 and stays in subscreen
	jsr	@_mb_reset_default:24
	mov.b	@sub_val:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lfail:16

	; 9g. First [F] via _mb_f_key_hook cancels inner edit, keeps bit 3 | bit 2, returns Carry=1
	jsr	@_mb_f_key_hook:24
	bcc	.Lfail:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x0c, r0l
	bne	.Lfail:16
	mov.b	@sub_editing:24, r0l
	bne	.Lfail:16
	mov.b	@cnt_popup_close:24, r0l
	bne	.Lfail:16

	; 9h. Second [F] exits subscreen -> Menu stays active (bit 3=1, bit 2=0), cursor preserved, VFO refresh, Carry=1!
	sub.b	r0l, r0l
	mov.b	r0l, @cnt_vfo_refresh:24
	jsr	@_mb_f_key_hook:24
	bcc	.Lfail:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	bne	.Lfail:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#163, r0l
	bne	.Lfail:16
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	@cnt_vfo_refresh:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 9i. Third [F] now delegates to stock panel_popup_close_all_and_save -> clamps FRAM 0x0156 to 0x9e03!
	jsr	@_mb_f_key_hook:24
	bcc	.Lfail:16
	mov.b	@cnt_popup_close:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	@last_fram_156:24, r0
	cmp.w	#0x9e03, r0
	bne	.Lfail:16

	; 9j. Forced popup close (ABORT) notifies consumer, clears bit 2 & mb_edit_state
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_mb_enter_edit_mode:24
	bclr	#3, @radio_mode_flags:24
	jsr	@_mb_save_cursor_safe:24
	mov.b	@sub_aborted:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail:16
	mov.b	@mb_edit_state:24, r0l
	bne	.Lfail:16

	; Confirm ER4..ER6 and SP still preserved
	cmp.l	#0x13572468, er4
	bne	.Lfail:16
	cmp.l	#0x24681357, er5
	bne	.Lfail:16

	cmp.l	er7, er6
	bne	.Lfail:16
	sub.l	er0, er0
	rts

.Lfail:
	mov.l	#1, er0
	rts
