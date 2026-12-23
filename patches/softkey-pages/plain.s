; Hybrid per-mode P1 + universal P2 overrides (15 slots: 0..11 mode P1, 12..14 P2).
; Keep stock function IDs in live RAM and skp_ram_buf; only independent records name Menus or MODS.
	.h8300sx
	.include "include/menu_abbr_table.inc"
	.include "include/menu_bus.inc"
	.include "include/menu_recall.inc"
	.include "include/rx_guards.inc"
	.section .text
	.align 2
	.global _skp_clear_ui
	.global record, write_record, write_record_raw, rx_common, slot_record, decode_record
	.global _skp_labels
	.global _skp_menu_frame
	.global _skp_tick
	.global _skp_key
	.global _skp_save_a, _skp_save_b, _skp_save_c
	.global _skp_f_preview

; ---------------------------------------------------------------------------
; key-bus f_preview[1] ([F] held >= 250 ms): _skp_f_preview
;   Writes inverted "PG2" (on Page 1) or "PG1" (on Page 2) into op_softkey_3.
; ---------------------------------------------------------------------------
_skp_f_preview:
	mov.l	er2, @-er7
	jsr	@skp_ensure_loaded:24
	mov.l	@er7+, er2

	mov.b	#1, r0l
	mov.b	r0l, @skp_shift:24
	mov.l	#0x83504732, er0	; inverted PG2, or PG1 from page 2
	mov.b	@skp_ram_buf+1:24, r1l
	sub.b	r1l, r0l
	mov.l	er0, @(118:16, er2)
	mov.w	#0x2020, r0
	mov.w	r0, @(122:16, er2)
	rts

_skp_clear_ui:
	sub.l	er0, er0
	mov.l	er0, @skp_prompt:24	; prompt(2), ticks(1), shown(1)
	mov.w	r0, @skp_press:24	; press(1), shift(1)
	mov.b	r0l, @skp_hint:24
	rts

; r0l = local slot 0..2 -> r0h = absolute slot 0..14, er3 = its record.
record:
	mov.b	r0l, r1l
	jsr	@skp_active_base:24
	add.b	r1l, r0l
slot_record:
	extu.w	r0
	extu.l	er0
	mov.l	er0, er3
	shll.l	#2, er3
	add.l	#skp_records, er3
	mov.b	r0l, r0h
	rts

.Labsent_fast:
	sub.b	r0h, r0h
	rts

; Return (r0h = tag, r0l = code):
;   'K' (0x4b) + Menu index (0x00..0x9e) for valid Menu records;
;   'M' (0x4d) + MODS code (0xa0..0xfe) for valid MODS records;
;   'B' (0x42) + Menu Bus slot_k (0x00..0x5f) for valid Menu 19 records;
;   'M' (0x4d) + 0x9f for damaged MODS or Menu Bus records (stay inert);
;   0x00       + 0xff for absent/invalid Menu records.
lookup:
	bsr	record:16
decode_record:
	mov.b	@er3, r0l
	cmp.b	#0xff, r0l
	beq	.Labsent_fast:8
	cmp.b	#0x4d, r0l
	beq	.Lmods:8
	cmp.b	#0x42, r0l
	beq	.Lmenubus:8
	cmp.b	#0x4b, r0l
	bne	.Labsent:8
	mov.b	@(1:16, er3), r0l
	cmp.b	r0h, r0l
	bne	.Labsent:8
	mov.b	@(3:16, er3), r0l
	not.b	r0l
	cmp.b	#0x9e, r0l
	bhi	.Labsent:8
	mov.b	@(2:16, er3), r0h
	cmp.b	r0h, r0l
	bne	.Labsent:8
	mov.b	#0x4b, r0h		; 'K'
	rts
.Lmods:
	mov.b	@(1, er3), r0l
	cmp.b	r0h, r0l
	bne	.Ldamaged:8
	mov.b	@(2, er3), r0l
	cmp.b	#0xa0, r0l
	blo	.Ldamaged:8
	cmp.b	#0xff, r0l
	beq	.Ldamaged:8
	mov.b	@(3, er3), r0h
	not.b	r0h
	cmp.b	r0h, r0l
	bne	.Ldamaged:8
	mov.b	#0x4d, r0h		; 'M'
	rts
.Lmenubus:
	mov.b	@(1, er3), r0l
	cmp.b	r0h, r0l
	bne	.Ldamaged:8
	mov.b	@(2, er3), r0l
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Ldamaged:8
	mov.b	@(3, er3), r0h
	not.b	r0h
	cmp.b	r0h, r0l
	bne	.Ldamaged:8
	mov.b	#0x42, r0h		; 'B'
	rts
.Ldamaged:
	mov.b	#0x4d, r0h
	mov.b	#0x9f, r0l
	rts
.Labsent:
	sub.b	r0h, r0h
	mov.b	#0xff, r0l
	rts

; Check whether both MBB1 (0x51180) and MBH1 (0x51184) markers are present.
; Output: r0l = 1 (Z=0) if available, 0 (Z=1) otherwise. Preserves er1..er6.
skp_has_mbh1:
	mov.l	@menu_bus_abi:24, er0
	cmp.l	#MENU_BUS_ABI_MAGIC, er0
	bne	.Lmbh_no:8
	mov.l	@menu_bus_helper_abi:24, er0
	cmp.l	#MENU_BUS_HELPER_MAGIC, er0
	bne	.Lmbh_no:8
	mov.b	#1, r0l
	rts
.Lmbh_no:
	sub.b	r0l, r0l
	rts

; er3 points into skp_records. Flush full block if still migrated-only.
write_record:
	mov.b	@skp_migrated:24, r0l
	beq	write_record_raw:8
	jmp	@skp_flush_all:24
write_record_raw:
	mov.l	er3, er1
	sub.l	#skp_records, er1
	add.w	#0x5bb4, r1
	mov.w	#4, r2
	jmp	@fram_write_block:24

; Success-only F-LIST paths: sync skp_ram_buf[2 + abs_slot] and clear override.
_skp_save_a:
	stm.l	er0-er3, @-er7
	sub.b	r0l, r0l
	bra	.Lsave_ab:8
_skp_save_b:
	stm.l	er0-er3, @-er7
	mov.b	#1, r0l
.Lsave_ab:
	bsr	save_slot_stock:16
	ldm.l	@er7+, er0-er3
	jmp	@fram_save_setting_16e:24
_skp_save_c:
	stm.l	er0-er3, @-er7
	mov.b	#2, r0l
	bsr	save_slot_stock:16
	ldm.l	@er7+, er0-er3
	jmp	@fram_save_setting_170:24

; r0l = local key 0..2. Update active bank byte + clear any K/M override.
save_slot_stock:
	stm.l	er4-er5, @-er7
	mov.b	r0l, r4l		; r4l = local key 0..2
	jsr	@skp_ensure_loaded:24
	mov.b	r4l, r0l
	bsr	record:16		; r0h = abs_slot (0..14), er3 = record ptr
	mov.b	r0h, r4h		; r4h = abs_slot
	mov.l	er3, er5		; er5 = record ptr

	; Update skp_ram_buf[2 + abs_slot] from newly written live soft_key_assignments[key].
	mov.b	r4l, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(soft_key_assignments:32, er0), r1l
	cmp.b	#0x2a, r1l
	bhi	.Lss_chk_ovr:8
	mov.b	r4h, r0l
	extu.w	r0
	extu.l	er0
	mov.b	r1l, @(skp_ram_buf+2:32, er0)

.Lss_chk_ovr:
	mov.b	r4h, r0h
	mov.l	er5, er3
	bsr	decode_record:16
	mov.b	r0l, r2h		; 0xff = no override present
	cmp.b	#0xff, r2h
	beq	.Lss_persist:8
	mov.l	#0xffffffff, er0
	mov.l	er0, @er5

.Lss_persist:
	mov.b	@skp_migrated:24, r0l
	beq	.Lss_inc:8
	jsr	@skp_flush_all:24
	bra	.Lss_done:8
.Lss_inc:
	; Persist the single updated bank byte at 0x5ba2 + abs_slot.
	mov.b	r4h, r1l
	extu.w	r1
	extu.l	er1
	mov.l	#skp_ram_buf+2, er3
	add.l	er1, er3
	add.w	#0x5ba2, r1
	mov.w	#1, r2
	mov.w	r2, @-er7
	jsr	@fram_write_block:24
	mov.w	@er7+, r2
	cmp.b	#0xff, r2h
	beq	.Lss_done:8
	mov.l	er5, er3
	bsr	write_record_raw:16
.Lss_done:
	ldm.l	@er7+, er4-er5
	rts

; Patch only ABC labels in the completed operating frame.
_skp_labels:
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	jsr	@skp_ensure_loaded:24
	mov.b	@skp_shift:24, r0l
	beq	.Lplain:8
	mov.l	@fav_preview_ptr:24, er0
	cmp.l	#0xffffffff, er0
	bne	.Llabels_done:16
.Lplain:
	mov.l	#panel_operating_frame+101, er2
	sub.b	r1l, r1l
.Llabel:
	mov.b	r1l, r0l
	bsr	lookup:16
	cmp.b	#0xff, r0l
	beq	.Lnext:16
	cmp.b	#0x42, r0h		; 'B' (Menu Bus 19-xx)
	beq	.Lmb_label:16
	cmp.b	#0x9f, r0l
	blo	.Lmenu_label:16
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	jsr	@mods_label:24
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	bra	.Lnext:16
.Lmb_label:
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.b	r0l, r4l		; preserve slot_k (0..95)
	bsr	skp_has_mbh1:16
	beq	.Lmb_label_na:8
	mov.b	r4l, r0l
	jsr	@mb_api_get_desc:24
	mov.l	er0, er0
	beq	.Lmb_label_na:8
	mov.l	@er7, er2		; payload softkey base (preserve on stack)
	mov.b	#0x05, r0l		; plain 5-char "19-XX"
	mov.b	r0l, @er2
	mov.b	#'1', r0l
	mov.b	r0l, @(1:16, er2)
	mov.b	#'9', r0l
	mov.b	r0l, @(2:16, er2)
	mov.b	#'-', r0l
	mov.b	r0l, @(3:16, er2)
	mov.b	r4l, r0l
	inc.b	r0l			; 1..96
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens, r0h = ones
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @(4:16, er2)
	mov.b	r0h, @(5:16, er2)
	bra	.Lmb_label_done:8
.Lmb_label_na:
	mov.l	@er7, er2
	mov.l	#0x034e2f41, er0	; plain "N/A"
	mov.l	er0, @er2
	mov.w	#0x2020, r0
	mov.w	r0, @(4:16, er2)
.Lmb_label_done:
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	bra	.Lnext:8
.Lmenu_label:
	MENU_ABBR_WRITE_SOFTKEY 0x03
.Lnext:
	add.l	#6, er2
	inc.b	r1l
	cmp.b	#3, r1l
	blo	.Llabel:16
.Llabels_done:
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	mov.l	#panel_operating_frame, er1
	jmp	@panel_operating_continue:24

; Z clear only on RX, outside special and secondary screens.
; Preserves er1..er6 (required by _skp_tick, which only saves er0-er1).
rx_ok:
	RX_GUARD_CALL_PRESERVE_ER23 skp_rx_ok_guards, skp_rx_guard_walk
	rts
rx_common:
	RX_GUARD_CALL_PRESERVE_ER23 skp_rx_common_guards, skp_rx_guard_walk
	rts

; Modal slot 3: r0h = key-bus phase, r0l = key code.
_skp_key:
	stm.l	er4-er6, @-er7
	mov.w	r0, r4
	bsr	handle_key:16
	ldm.l	@er7+, er4-er6
	rts
handle_key:
	cmp.b	#0, r4h
	bne	.Ldecode:8
	sub.b	r0l, r0l
	mov.b	r0l, @skp_press:24
.Ldecode:
	mov.b	r4l, r5l
	cmp.b	#5, r5l
	bne	.Lab:8
	dec.b	r5l
	bra	.Labc:8
.Lab:
	cmp.b	#2, r5l
	blo	.Lcancel_pass:16
	cmp.b	#3, r5l
	bhi	.Lcancel_pass:16
.Labc:
	add.b	#-2, r5l
	jsr	@skp_ensure_loaded:24
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#8, r0l
	beq	.Lbrowse:16
	and.b	#0x89, r0l		; ignore stale Menu edit bit 2 on RX (0x04/0x06)
	bne	.Lcancel_pass:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lcancel_pass:16
	mov.b	r5l, r0l
	bsr	lookup:16
	cmp.b	#0xff, r0l
	beq	.Lpass:16
	mov.w	r0, r6			; r6h = tag ('K'/'M'/'B'), r6l = code
	cmp.b	#0, r4h
	bne	.Lconsume:16
	bsr	rx_ok:16
	beq	.Lconsume:16
	cmp.b	#0x42, r6h		; 'B' (Menu Bus 19-xx)
	beq	.Lrecall_mb:8
	cmp.b	#0x9f, r6l
	blo	.Lrecall_menu:8
	bset	#0, @key_event_flags:24
	jsr	@mods_press:24
	bra	.Lconsume:16
.Lrecall_mb:
	jsr	@panel_popup_aux_close:24
	mov.l	@fav_mb_marker:24, er0
	cmp.l	#0x464d4231, er0	; FMB1 (Menu Favorites >= 1.13)
	bne	.Lrecall_mb_browse:8
	mov.b	r6l, r0l
	jsr	@fav_mb_recall:24
	mov.b	r0l, r0l
	bne	.Lconfirm:16
	bra	.Lconsume:16		; uninstalled / absent MBH1 -> inert, no confirm beep
.Lrecall_mb_browse:
	bsr	skp_has_mbh1:16
	beq	.Lconsume:16
	mov.b	r6l, r0l
	jsr	@mb_api_slot_to_live:24	; er0 = desc, r1l = live_index
	mov.l	er0, er0
	beq	.Lconsume:16
	mov.b	r1l, r0l
	MENU_RECALL_OPEN_BROWSE
	bra	.Lconfirm:16
.Lrecall_menu:
	mov.b	r6l, r0l
	bsr	skp_recall_fpw1_or_browse:16
	bra	.Lconfirm:16

.Lbrowse:
	bsr	rx_ok:16
	beq	.Lcancel:16
	mov.b	@menu_selected_index:24, r6l
	cmp.b	#0x9e, r6l
	bls	.Lbrowse_ok:8
	bsr	skp_has_mbh1:16
	beq	.Lcancel:16
	mov.b	r6l, r0l
	jsr	@mb_api_live_to_slot:24
	mov.l	er0, er0
	beq	.Lcancel:16
.Lbrowse_ok:
	cmp.b	#0, r4h
	bne	.Lrelease:8
	mov.b	r4l, @skp_press:24
	mov.b	#1, r0l
	rts
.Lrelease:
	mov.b	@skp_press:24, r0l
	cmp.b	r4l, r0l
	bne	.Lcancel:16
	sub.b	r0l, r0l
	mov.b	r0l, @skp_press:24
	cmp.b	#1, r4h
	beq	.Lshort:8
	cmp.b	#2, r4h
	bne	.Lcancel:16
	mov.l	@key_hold_a_ptr:24, er0
	cmp.l	#0xffffffff, er0
	beq	.Lcancel:16
	bra	.Lcancel_pass:16
.Lshort:
	mov.b	r5l, r0l
	bsr	record:16
	mov.b	r6l, r0l
	mov.w	@skp_prompt:24, r1
	cmp.w	r1, r0
	bne	.Lask:16
	mov.b	@skp_ticks:24, r1l
	beq	.Lask:16
	cmp.b	#225, r1l
	bhi	.Lask:16
	mov.b	@skp_shown:24, r1l
	cmp.b	#1, r1l
	bne	.Lask:16
	cmp.b	#0x9e, r6l
	bhi	.Lshort_mb:8
	mov.b	#0x4b, r1h		; 'K'
	mov.b	r0h, r1l
	mov.w	r1, @er3
	mov.b	r6l, r1h
	mov.b	r6l, r1l
	not.b	r1l
	mov.w	r1, @(2:16, er3)
	bra	.Lshort_write:8
.Lshort_mb:
	mov.l	er3, @-er7
	mov.w	r0, @-er7		; r0h = abs_slot
	bsr	skp_has_mbh1:16
	beq	.Lshort_mb_fail:8
	mov.b	r6l, r0l
	jsr	@mb_api_live_to_slot:24	; er0 = desc, r1l = slot_k
	mov.l	er0, er0
	beq	.Lshort_mb_fail:8
	mov.b	r1l, r2h		; r2h = slot_k
	mov.w	@er7+, r0		; r0h = abs_slot
	mov.l	@er7+, er3
	mov.b	#0x42, r1h		; 'B'
	mov.b	r0h, r1l		; abs_slot
	mov.w	r1, @er3
	mov.b	r2h, r2l
	not.b	r2l
	mov.w	r2, @(2:16, er3)
	bra	.Lshort_write:8
.Lshort_mb_fail:
	adds	#2, er7
	adds	#4, er7
	bra	.Lcancel:16
.Lshort_write:
	bsr	write_record:16
	mov.b	#2, r0l
	mov.b	r0l, @skp_shown:24
	mov.b	#100, r0l
	mov.b	r0l, @skp_ticks:24
.Lconfirm:
	jsr	@beep_long_hold_confirm:24
	bra	.Lconsume:8
.Lask:
	mov.w	r0, @skp_prompt:24
	sub.b	r0l, r0l
	mov.b	r0l, @skp_shown:24
	mov.b	#1, r0l
	mov.b	r0l, @skp_hint:24
	mov.b	#250, r0l
	mov.b	r0l, @skp_ticks:24
	bra	.Lconsume:8
.Lcancel_pass:
	sub.b	r0l, r0l
	mov.b	r0l, @skp_ticks:24
.Lpass:
	sub.b	r0l, r0l
	rts
.Lcancel:
	sub.b	r0l, r0l
	mov.b	r0l, @skp_ticks:24
.Lconsume:
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts

prompt_valid:
	mov.b	@skp_ticks:24, r0l
	beq	.Linvalid:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#8, r0l
	bne	.Linvalid:8
	mov.b	@menu_selected_index:24, r0l
	mov.b	@skp_prompt+1:24, r1l
	cmp.b	r0l, r1l
	bne	.Linvalid:8
	bra	rx_ok:16
.Linvalid:
	sub.b	r0l, r0l
	rts

_skp_tick:
	stm.l	er0-er1, @-er7
	mov.b	@radio_mode_flags:24, r0l
	btst	#3, r0l
	bne	.Lmenu:8
	sub.b	r0l, r0l
	bra	.Lhint_store:8
.Lmenu:
	mov.b	@skp_hint:24, r0l
	bne	.Lcount:8
	mov.b	#220, r0l
.Lcount:
	cmp.b	#1, r0l
	beq	.Lhint_store:8
	dec.b	r0l
.Lhint_store:
	mov.b	r0l, @skp_hint:24
	bsr	prompt_valid:16
	beq	.Lexpired:8
	mov.b	@skp_ticks:24, r0l
	dec.b	r0l
.Lexpired:
	mov.b	r0l, @skp_ticks:24
	ldm.l	@er7+, er0-er1
	jmp	@panel_popup_aux_timer_noop:24

; Replace only the selected row's 10-byte group field in the Menu header.
; Shows exact bank name: SSB, CW, DAT, FM, or P2.
_skp_menu_frame:
	jsr	@panel_build_menu_screen:24
	stm.l	er0-er3, @-er7
	bsr	prompt_valid:16
	bne	.Lrow:8
	mov.b	@skp_hint:24, r0l
	cmp.b	#1, r0l
	bls	.Lframe_end:16
	cmp.b	#110, r0l
	bhi	.Lframe_end:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#8, r0l
	bne	.Lframe_end:16
	bsr	rx_ok:16
	beq	.Lframe_end:16
	jsr	@skp_ensure_loaded:24
	bsr	group_address:16
	beq	.Lframe_end:16
	mov.l	er0, er2
	; Active bank index 0..4: active_page ? 4 : skp_class.
	mov.b	@skp_ram_buf+1:24, r0l
	beq	.Lh_cls:8
	mov.b	#4, r0l
	bra	.Lh_cp:8
.Lh_cls:
	mov.b	@skp_class:24, r0l
	cmp.b	#4, r0l
	blo	.Lh_cp:8
	sub.b	r0l, r0l
.Lh_cp:
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lhints, er0
	mov.b	#10, r1l
.Lh_loop:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lh_loop:8
	bra	.Lframe_end:16
.Lrow:
	bsr	group_address:16
	beq	.Lframe_end:16
	bra	.Lprompt:8

group_address:
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#3, r0l
	bhi	.Linvalid_row:8
	mov.b	#50, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#menu_list_group, er0
	rts
.Linvalid_row:
	sub.l	er0, er0
	rts

.Lprompt:
	; Format "<BANK> <L>?<L>=OK" or "<BANK> <L> DONE" (exact 10 bytes).
	mov.l	er0, er2
	mov.b	@skp_prompt:24, r0l
	extu.w	r0
	mov.b	#3, r1l
	divxu.b	r1l, r0			; r0l = bank (0..4), r0h = letter idx (0..2)
	mov.b	r0h, r1l
	add.b	#0x41, r1l		; 'A'..'C'
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lbanks, er0
	mov.b	@er0+, r3l
	mov.b	r3l, @er2+
	mov.b	@er0+, r3l
	mov.b	r3l, @er2+
	mov.b	@er0, r3l
	mov.b	r3l, @er2+
	mov.b	#0x20, r3l
	mov.b	r3l, @er2+
	mov.b	r1l, @er2+		; letter
	mov.b	@skp_shown:24, r3l
	cmp.b	#2, r3l
	beq	.Lsaved:8
	mov.b	#0x3f, r3l		; '?'
	mov.b	r3l, @er2+
	mov.b	r1l, @er2+		; letter
	mov.b	#0x3d, r3l		; '='
	mov.b	r3l, @er2+
	mov.b	#0x4f, r3l		; 'O'
	mov.b	r3l, @er2+
	mov.b	#0x4b, r3l		; 'K'
	mov.b	r3l, @er2+
	mov.b	#1, r0l
	mov.b	r0l, @skp_shown:24
	bra	.Lframe_end:8
.Lsaved:
	mov.b	#0x20, r3l		; " DONE"
	mov.b	r3l, @er2+
	mov.l	#0x444f4e45, er1
	mov.l	er1, @er2
.Lframe_end:
	ldm.l	@er7+, er0-er3
	rts

	MENU_RECALL_DEFINE_FPW1_OR_BROWSE skp_recall_fpw1_or_browse, 1
	RX_GUARD_DEFINE_WALKER skp_rx_guard_walk

	.section .rodata
	.align 2
skp_rx_ok_guards:
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf0
skp_rx_common_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_tx_trigger_flags, 0x80
	RX_GUARD_END
.Lhints:
	.ascii	"SSB: A B C"
	.ascii	"CW:  A B C"
	.ascii	"DAT: A B C"
	.ascii	"FM:  A B C"
	.ascii	"P2:  A B C"
.Lbanks:
	.ascii	"SSB"
	.ascii	"CW "
	.ascii	"DAT"
	.ascii	"FM "
	.ascii	"P2 "
