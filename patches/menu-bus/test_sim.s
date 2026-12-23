; H8SX CPU simulator harness for patches/menu-bus/entry.s.
; Sim linker places .data at 0x40000 (inside the [0x40000, 0x60000) range).
	.h8300sx
	.include "include/menu_bus.inc"

	.data
	.align 2
	.global menu_bus_slots, menu_selected_index, menu_cursor_row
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

; ---------------------------------------------------------------------------
; Stubs for stock MAIN routines
; ---------------------------------------------------------------------------
	.text
	.align 2
	.global menu_scroll_item, menu_edit_step, menu_item_is_default
	.global menu_item_reset_default, menu_exit_edit_mode, fram_save_setting_156
	.global vfo_mark_full_refresh, panel_buf_clear_183, panel_tx_buf_clear_500
	.global panel_build_operating_payload, panel_build_menu_screen_cont
	.global memcpy_bytes, cat_send_error, cat_send_reply, cat_cmd_ex
	.global _main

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

	; Custom edit on idx 160 (slot 2 -> 19-03 ENUM, val=1 -> CW -> 2 -> CLAR -> 0 -> CW -> 1 -> commit)
	mov.b	#160, r0l
	mov.b	r0l, @menu_selected_index:24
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
	mov.b	@cnt_vfo_refresh:24, r0l	; MB_FLAG_VFO_REFRESH triggered
	cmp.b	#1, r0l
	bne	.Lfail:16

	; READ_ONLY on idx 162 (slot 7 -> 19-08): step & reset are no-ops
	mov.b	#162, r0l
	mov.b	r0l, @menu_selected_index:24
	jsr	@_mb_edit_step:24
	jsr	@_mb_reset_default:24
	mov.b	@val_ro:24, r0l
	cmp.b	#42, r0l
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

	; Write EX1996125; -> updates val_int live & saved to 125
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

	; Uninstalled EX1902; and out-of-range EX1997; -> cat_send_error (2x)
	mov.w	#0x3032, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.b	#4, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.w	#0x3937, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	jsr	@_mb_cat_ex:24
	mov.b	@cnt_cat_err:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16

	; READ_ONLY write EX1908050; -> cat_send_error (3x), val_ro stays 42
	mov.w	#0x3038, r0
	mov.w	r0, @cat_cmd_buffer+4:24
	mov.l	#0x3035303b, er0
	mov.l	er0, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	mov.b	r0l, @cat_cmd_param_len:24
	jsr	@_mb_cat_ex:24
	mov.b	@cnt_cat_err:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	@val_ro:24, r0l
	cmp.b	#42, r0l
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

	; slot 0 (bool, val=0 -> 1, commits=1)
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
	; Second CW at max=1: returns 1, skips FRAM commit (commits still 1)
	mov.b	#0, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_bool+2:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; slot 2 (enum + VFO_REFRESH, val=1 -> 2, triggers vfo_mark_full_refresh)
	mov.b	#2, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_enum:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	@cnt_vfo_refresh:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; slot 5 (callback, val=2 -> 3) & slot 95 (int, val=125 -> CCW -> 120)
	mov.b	#5, r0l
	jsr	@mb_api_step_and_commit:24
	beq	.Lfail:16
	mov.b	@val_cb:24, r0l
	cmp.b	#3, r0l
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

	cmp.l	er7, er6
	bne	.Lfail:16
	sub.l	er0, er0
	rts

.Lfail:
	mov.l	#1, er0
	rts
