; FT-891 MAIN 01-10: Operating Profiles / Mode Presets (patches/profiles).
;
; Four on-radio user-recordable operating profiles:
;   Slot 0: P1:SSB   (FRAM 0x5810..0x58e3, 212 B)
;   Slot 1: P2:CW    (FRAM 0x58e4..0x59b7, 212 B)
;   Slot 2: P3:FT8   (FRAM 0x59b8..0x5a8b, 212 B)
;   Slot 3: P4:USR   (FRAM 0x5a8c..0x5b5f, 212 B)
;
; MODS -> PROFL. Function Pages owns the grid, timeout and input through
; dismissal. Only a new MULTI tap/hold after opening may load/save.
; Page 4 shows the result, never the picker itself.
;
; Slot v2: +0 commit/version (0xa2), +1 mode, +2 MEQ/PROC, +3 VOX/KEYER,
; +4..9 voice/CW monitors, pitch, speed, processor, meter. Menu at +10..209;
; +210..211 CRC-16 over all preceding bytes. Stage on stack only during action.

	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/sub_text_line.inc"
	.section .text
	.align 2

	.global _pr_tool
	.global _pr_overlay

; ---------------------------------------------------------------------------
; Internal helper: pr_ensure_init
;   Lazily initializes RAM state on first use after cold boot.
; ---------------------------------------------------------------------------
pr_ensure_init:
	mov.w	@pr_ram_magic:24, r0
	cmp.w	#0x5052, r0		; 'PR'
	beq	.Lei_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_cursor:24
	mov.b	r0l, @pr_timer:24
	mov.b	r0l, @pr_pop_mask:24
	mov.w	#0x5052, r0
	mov.w	r0, @pr_ram_magic:24
.Lei_done:
	rts

; ---------------------------------------------------------------------------
; Internal helpers: pr_is_normal_screen / pr_rx_ready
;   Returns r0l = 1 (Z clear) when on normal RX operating screen, else 0 (Z set).
;   Preserves er1..er6 (er2 holds the operating payload pointer in _pr_overlay).
; ---------------------------------------------------------------------------
pr_is_normal_screen:
	RX_GUARD_CALL_PRESERVE_ER23 pr_normal_guards, pr_rx_guard_walk
	rts
pr_rx_ready:
	RX_GUARD_CALL_PRESERVE_ER23 pr_rx_ready_guards, pr_rx_guard_walk
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_slot_fram_addr
;   Input:  r0l = slot (0..3)
;   Output: r1  = 0x5810 + slot * 212
; ---------------------------------------------------------------------------
pr_slot_fram_addr:
	mov.b	#212, r0h
	mulxu.b	r0h, r0			; r0 = slot * 212 (0..636)
	add.w	#0x5810, r0
	mov.w	r0, r1
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_scan_populated
;   This is a picker hint only. Re-read the entire slot at recall.
; ---------------------------------------------------------------------------
pr_scan_populated:
	stm.l	er4-er6, @-er7
	sub.w	r4, r4
.Lsp_loop:
	mov.b	r4h, r0l
	jsr	@pr_slot_fram_addr:24
	mov.w	r4, @-er7
	mov.w	#1, r2
	mov.l	#pr_tag_buf, er3
	jsr	@fram_read_block:24
	mov.w	@er7+, r4
	mov.b	@pr_tag_buf:24, r0l
	cmp.b	#0xa2, r0l
	bne	.Lsp_next:8

	mov.b	#1, r0l
	mov.b	r4h, r0h
	cmp.b	#0, r0h
	beq	.Lsp_set:8
.Lsp_shift:
	shll.b	r0l
	dec.b	r0h
	bne	.Lsp_shift:8
.Lsp_set:
	or.b	r0l, r4l

.Lsp_next:
	inc.b	r4h
	cmp.b	#4, r4h
	blo	.Lsp_loop:8

	mov.b	r4l, @pr_pop_mask:24
	ldm.l	@er7+, er4-er6
	rts

; CRC-16/CCITT-FALSE of the staged tag, runtime fields and menu (210 B).
; er3 advances to the big-endian checksum field. Result in r0.
pr_crc:
	mov.w	#0xffff, r0
	mov.b	#210, r2l
.Lcrc_byte:
	mov.b	@er3+, r1l
	xor.b	r1l, r0h
	mov.b	#8, r2h
.Lcrc_bit:
	shll.w	r0
	bcc	.Lcrc_next:8
	xor.w	#0x1021, r0
.Lcrc_next:
	dec.b	r2h
	bne	.Lcrc_bit:8
	dec.b	r2l
	bne	.Lcrc_byte:8
	rts

; Copy one menu between er1 and er3. No stock calls during this copy.
pr_copy_menu:
	mov.b	#200, r2l
.Lcopy:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r2l
	bne	.Lcopy:8
	rts

; Do not keep the FRAM base in a register across stock calls.
pr_selected:
	mov.b	@pr_cursor:24, r0l
	bra	pr_slot_fram_addr:16

pr_save_slot:
	stm.l	er4-er6, @-er7
	sub.l	#212, er7
	jsr	@pr_is_normal_screen:24
	beq	.Laction_cancel:16
	jsr	@vfo_load_rx:24
	mov.l	er7, er3
	mov.b	#0xa2, r0l
	mov.b	r0l, @er3+
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l		; +1 mode (0..10)
	mov.b	r0l, @er3+
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x05, r0l		; +2 MEQ/PROC/MONI bits only
	mov.b	r0l, @er3+
	mov.b	@vox_and_keyer_flags:24, r0l
	and.b	#0xc0, r0l		; +3 VOX/KEYER bits only
	mov.b	r0l, @er3+
	mov.b	@monitor_level_voice:24, r0l
	mov.b	r0l, @er3+		; +4
	mov.b	@monitor_level_cw:24, r0l
	mov.b	r0l, @er3+		; +5
	mov.b	@cw_pitch_setting:24, r0l
	mov.b	r0l, @er3+		; +6
	mov.b	@cw_key_speed_wpm:24, r0l
	mov.b	r0l, @er3+		; +7
	mov.b	@speech_proc_level:24, r0l
	mov.b	r0l, @er3+		; +8
	mov.b	@tx_meter_select:24, r0l
	and.b	#0x0f, r0l		; +9 low nibble
	mov.b	r0l, @er3+
	mov.l	#menu_settings_base, er1
	jsr	@pr_copy_menu:24
	mov.l	er7, er3
	jsr	@pr_crc:24
	mov.w	r0, @er3

	; Recheck after staging, immediately before the first persistent write.
	jsr	@pr_is_normal_screen:24
	beq	.Laction_cancel:16
	jsr	@pr_selected:24
	sub.b	r0l, r0l
	mov.b	r0l, @pr_tag_buf:24
	mov.l	#pr_tag_buf, er3
	mov.w	#1, r2
	jsr	@fram_write_block:24	; invalidate the old commit byte

	jsr	@pr_selected:24
	inc.w	#1, r1
	mov.l	er7, er3
	adds	#1, er3
	mov.w	#211, r2
	jsr	@fram_write_block:24	; body and CRC

	jsr	@pr_selected:24
	mov.l	er7, er3
	mov.w	#1, r2
	jsr	@fram_write_block:24	; publish v2 last
	jsr	@pr_scan_populated:24
	mov.b	#3, r0l
	bra	.Laction_ok:16

pr_load_slot:
	stm.l	er4-er6, @-er7
	sub.l	#212, er7
	jsr	@pr_is_normal_screen:24
	beq	.Laction_cancel:16
	; Never copy directly from FRAM to live settings. Use precisely the
	; snapshot we validate here, not a second read or a picker-time check.
	jsr	@pr_selected:24
	mov.w	#212, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#0xa2, r0l
	bne	.Lld_empty:16
	mov.l	er7, er3
	jsr	@pr_crc:24
	mov.w	@er3, r1
	cmp.w	r1, r0
	bne	.Lld_empty:16
	mov.b	@(1:16, er7), r0l
	cmp.b	#11, r0l
	bhs	.Lld_empty:16

	; Merge global fields into the staged menu, never overwrite them
	; transiently in live RAM with the saved values.
	mov.l	#protected_menu_offsets, er3
	mov.b	#12, r2l
.Lprotected:
	mov.b	@er3+, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(menu_settings_base:32, er0), r1l
	add.l	er7, er0
	mov.b	r1l, @(10:16, er0)
	dec.b	r2l
	bne	.Lprotected:8

	; Preserve 02-01 LCD CONTRAST (high nibble of offset 38, 0xff8d8c) while
	; restoring 02-03 LCD DIMMER (low nibble) from the profile.
	mov.b	@menu_settings_base+38:24, r0l
	and.b	#0xf0, r0l
	mov.b	@(48:16, er7), r1l
	and.b	#0x0f, r1l
	or.b	r1l, r0l
	mov.b	r0l, @(48:16, er7)

	jsr	@pr_is_normal_screen:24
	beq	.Laction_cancel:16
	mov.l	er7, er1
	add.l	#10, er1
	mov.l	#menu_settings_base, er3
	jsr	@pr_copy_menu:24

	; Apply curated runtime toggles with strict bit masks
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0xfa, r0l		; clear only bits 0 & 2 (preserve SPLIT & VFO-B)
	mov.b	@(2:16, er7), r0h
	and.b	#0x05, r0h
	or.b	r0h, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24

	mov.b	@vox_and_keyer_flags:24, r0l
	and.b	#0x3f, r0l		; clear only bits 7 & 6
	mov.b	@(3:16, er7), r0h
	and.b	#0xc0, r0h
	or.b	r0h, r0l
	mov.b	r0l, @vox_and_keyer_flags:24

	; Bound runtime fields before writing live RAM or stock FRAM.
	.macro restore_level dest, max
	mov.b	@er3+, r0l
	cmp.b	#\max, r0l
	bls	1f:8
	mov.b	#\max, r0l
1:
	mov.b	r0l, @\dest:24
	.endm
	mov.l	er7, er3
	adds	#4, er3
	restore_level monitor_level_voice, 100
	restore_level monitor_level_cw, 100
	restore_level cw_pitch_setting, 75
	mov.b	@er3, r0l
	cmp.b	#4, r0l
	bhs	.Lld_speed:8
	mov.b	#4, r0l
	mov.b	r0l, @er3
.Lld_speed:
	restore_level cw_key_speed_wpm, 60
	restore_level speech_proc_level, 100

	mov.b	@tx_meter_select:24, r0l
	and.b	#0xf0, r0l		; preserve high nibble
	mov.b	@er3, r0h
	and.b	#0x0f, r0h
	cmp.b	#4, r0h
	bls	.Lld_meter:8
	mov.b	#4, r0h
.Lld_meter:
	or.b	r0h, r0l
	mov.b	r0l, @tx_meter_select:24

	; Persist updated runtime bytes + 200-byte menu block to stock FRAM
	mov.w	#0x0153, r1
	mov.w	#2, r2
	mov.l	#proc_eq_and_split_flags, er3
	jsr	@fram_write_block:24

	mov.w	#0x0166, r1
	mov.w	#3, r2
	mov.l	#monitor_level_voice, er3
	jsr	@fram_write_block:24

	mov.w	#0x0198, r1
	mov.w	#8, r2
	mov.l	#cw_key_speed_wpm, er3
	jsr	@fram_write_block:24

	mov.w	#0x01e6, r1
	mov.w	#200, r2
	mov.l	#menu_settings_base, er3
	jsr	@fram_write_block:24

	; Switch operating mode cleanly via stock vfo_set_operating_mode if valid & changed
	jsr	@vfo_load_rx:24
	mov.b	@(1:16, er7), r0l
	mov.b	@operating_mode:24, r0h
	and.b	#0x0f, r0h
	cmp.b	r0h, r0l
	beq	.Lld_refresh:8
	; As in the stock mode selector, carry clear means switching is blocked.
	jsr	@vfo_mode_change_prepare:24
	bcc	.Lld_refresh:8
	mov.b	@(1:16, er7), r0l
	jsr	@vfo_set_operating_mode:24

.Lld_refresh:
	mov.b	@cw_force_request_flags:24, r0l
	or.b	#0x30, r0l
	mov.b	r0l, @cw_force_request_flags:24
	jsr	@vfo_mark_full_refresh:24
	mov.b	#2, r0l
.Laction_ok:
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#45, r0l
	mov.b	r0l, @pr_timer:24
	jsr	@beep_long_hold_confirm:24
	bra	.Laction_done:8
.Lld_empty:
	mov.b	#4, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#45, r0l
	mov.b	r0l, @pr_timer:24
	jsr	@beep_key_click:24
	bra	.Laction_done:8
.Laction_cancel:
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_timer:24
.Laction_done:
	add.l	#212, er7
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Function Pages tool slot 3. Only SELECT may request a child. The
; provider closes F-LIST before delivering TAP or HOLD, so save/load use
; the same normal-screen and sequencer checks as before.
; ---------------------------------------------------------------------------
_pr_tool:
	cmp.b	#0, r0l
	beq	.Llabel
	cmp.b	#1, r0l
	beq	.Lopen
	cmp.b	#8, r0l
	beq	.Lopen
	cmp.b	#2, r0l
	beq	.Lpage
	cmp.b	#3, r0l
	beq	.Lturn
	cmp.b	#4, r0l
	beq	pr_load_slot:16
	cmp.b	#5, r0l
	beq	pr_save_slot:16
	sub.w	r0, r0
	rts
.Llabel:
	mov.l	#tool_name, er2
	mov.b	#6, r0l
	bra	.Lcopy_label:16
.Lopen:
	bsr	pr_ensure_init:16
	bsr	pr_rx_ready:16
	beq	.Lbusy
	bsr	pr_scan_populated:16
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_timer:24
	jsr	@beep_key_click:24
	mov.w	#0x5047, r0		; PG
	rts
.Lbusy:
	sub.w	r0, r0
	rts
.Lturn:
	mov.b	@pr_cursor:24, r1l
	btst	#2, r0h
	beq	.Lforward
	dec.b	r1l
	bra	.Lwrap
.Lforward:
	inc.b	r1l
.Lwrap:
	and.b	#3, r1l
	mov.b	r1l, @pr_cursor:24
	jmp	@beep_key_click:24

; PANEL layout 9 draws four adjacent cells, inverting the cursor itself.
; Put the selected slot's tag hint in the title, not the cell attributes.
.Lpage:
	mov.l	er1, er3
	mov.l	#page_template, er2
	mov.b	#43, r0l
	bsr	.Lcopy_label
	mov.b	#66, r0l
	sub.b	r0h, r0h
.Lclear:
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Lclear
	mov.b	@pr_cursor:24, r0l
	mov.b	r0l, @er3
	mov.b	@pr_pop_mask:24, r0h
	btst	r0l, r0h
	beq	.Lnumber
	mov.l	er3, er1
	add.l	#14, er1
	mov.l	#str_saved, er2
	mov.b	#5, r0l
	bsr	.Lcopy_label
.Lnumber:
	mov.b	@er3, r0l
	add.b	#0x31, r0l
	mov.b	r0l, @(11:16, er3)
	rts
.Lcopy_label:
	mov.b	@er2+, r0h
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Lcopy_label
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x022f80, jsr): _pr_overlay
;   Wraps status_overlay_builder (0x0242b0) inside panel_build_operating_payload.
;   On entry er2 = er3 = payload + 152 (0xff252c).
;   Renders 15-char feedback text into Page 4 op_sub_text_line
;   (payload + 41..55, enabled via payload + 36 bit 0) while active.
; ---------------------------------------------------------------------------
_pr_overlay:
	mov.l	er2, @-er7
	jsr	@status_overlay_builder:24
	mov.l	@er7+, er2

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7

	jsr	@pr_ensure_init:24
	mov.b	@pr_ui_mode:24, r4l
	cmp.b	#0, r4l
	beq	.Lov_done:16

	; Auto-cancel immediately on TX or leaving normal operating screen
	jsr	@pr_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Lov_cancel:16

	; Tick frame timeout
	mov.b	@pr_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Lov_cancel:16
	dec.b	r0l
	mov.b	r0l, @pr_timer:24
	cmp.b	#0, r0l
	beq	.Lov_cancel:16

	; er2 = payload base (er2_at_0x22f80 - 152)
	sub.l	#152, er2
	bsr	pr_sub_text_line_init:16
	mov.l	er3, er2		; er2 = dst base (15 chars)

	; Compute er1 = &slot_names[pr_cursor * 6]
	mov.b	@pr_cursor:24, r0l
	and.b	#0x03, r0l
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#slot_names, er0
	mov.l	er0, er1

	; 2=LOADED, 3=SAVED, 4=EMPTY
	cmp.b	#2, r4l
	beq	.Lov_loaded:16
	cmp.b	#3, r4l
	beq	.Lov_saved:16
	mov.l	#str_empty, er0
	mov.l	er2, er3
	mov.b	#6, r4h
.Lov_name:
	mov.b	@er1+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_name:8
	add.l	#3, er3
	mov.l	er0, er1
	mov.b	#5, r4h
	bra	.Lov_copy:8
.Lov_loaded:
	mov.l	#str_loaded, er0
	bra	.Lov_feedback:8
.Lov_saved:
	mov.l	#str_saved, er0
.Lov_feedback:
	mov.l	er2, er3
	mov.b	#7, r4h
.Lov_prefix:
	mov.b	@er0+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_prefix:8
	mov.b	#6, r4h
.Lov_copy:
	mov.b	@er1+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_copy:8
	bra	.Lov_done:8

.Lov_cancel:
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_timer:24

.Lov_done:
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

	SUB_TEXT_LINE_DEFINE_INIT pr_sub_text_line_init
	RX_GUARD_DEFINE_WALKER pr_rx_guard_walk

	.section .rodata
	.align 2
pr_normal_guards:
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
pr_rx_ready_guards:
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARDS_TX_IDLE
	RX_GUARD_END
	.align 2

; 12 whole-byte offsets inside the 200-byte menu block (0xff8d66..0xff8e2d)
; preserved across every profile load (plus 02-01 LCD CONTRAST in the high
; nibble of offset 38, merged above so 02-03 LCD DIMMER switches per profile
; alongside 02-02 KEY BACKLIT and 02-04 TX/BUSY LED at offset 37):
;   0..4:  menu_mem_group_counts (0xff8d66..0xff8d6a)
;   24:    05-07 CAT TOT & 05-08 CAT RTS (0xff8d7e)
;   30:    05-17 REF FREQ ADJ oscillator calibration (0xff8d84)
;   36:    02-06 ZIN LED, 05-05 RF/SQL VR, 05-19 APO, 05-20 FAN (0xff8d8a)
;   39:    02-05 DISPLAY PEAK HOLD & 02-07 DISPLAY POP-UP MENU (0xff8d8d)
;   53:    05-06 CAT RATE & 16-23 EMG (0xff8d9b)
;   91:    05-04 BEEP LEVEL (0xff8dc1)
;   144:   menu_cw_contest_flags (0xff8df6)
protected_menu_offsets:
	.byte 0, 1, 2, 3, 4, 24, 30, 36, 39, 53, 91, 144

slot_names:
	.ascii "P1:SSB"
	.ascii "P2:CW "
	.ascii "P3:FT8"
	.ascii "P4:USR"

tool_name:
	.byte 5
	.ascii "PROFL"
page_template:
	.byte 0, 9, 0
	.ascii "PROFILE 1: EMPTY"
	.byte 3
	.ascii "SSB  "
	.byte 2
	.ascii "CW   "
	.byte 3
	.ascii "FT8  "
	.byte 3
	.ascii "USR  "
str_empty:
	.ascii "EMPTY"
str_loaded:
	.ascii "LOADED "
str_saved:
	.ascii "SAVED  "
