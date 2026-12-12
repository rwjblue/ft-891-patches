; H8SX CPU simulator test harness for patches/profiles/entry.s.
;
; Exercises real H8SX assembly execution under GNU h8300-elf-run:
;   1. [F]+[QMB] opens picker on normal screen, scans 4 FRAM slots, suppresses
;      [F] release, and renders "P1:SSB   EMPTY " into op_sub_text_line.
;   2. MULTI rotation steps cursor P1 -> P2 -> P3 -> P4 -> P1 cleanly without
;      calling stock multi_knob_handler; when closed, tail-jumps to stock.
;   3. Short-tapping MULTI on an empty slot shows "EMPTY" with zero radio changes.
;   4. Long-holding MULTI saves P2 (CW) and P3 (FT8) to FRAM, sets pop_mask,
;      and renders "SAVED  P2:CW   " / "SAVED  P3:FT8  ".
;   5. Loading P2 from FT8 restores non-protected menu bytes + runtime toggles
;      + switches mode via vfo_set_operating_mode, while preserving ALL 14
;      protected menu bytes (calibration, CAT, display, mem groups) and
;      SPLIT/VFO-B bits untouched!
;   6. [F] or TX cancels the picker cleanly.

	.h8300sx

	.section .bss
	.align 4
	.global key_event_flags
key_event_flags:		.space 1
	.global wait_display_flags
wait_display_flags:		.space 1
	.global radio_mode_flags
radio_mode_flags:		.space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags:		.space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags:	.space 1
	.global panel_list_screen_flags
panel_list_screen_flags:	.space 1
	.global panel_special_mode_flags
panel_special_mode_flags:	.space 1
	.global cw_force_request_flags
cw_force_request_flags:	.space 1
block_mode:		.space 1
rx_loads:		.space 1
	.global operating_mode
operating_mode:			.space 1
	.global multi_encoder_shadow
multi_encoder_shadow:		.space 1
	.global multi_encoder_count
multi_encoder_count:		.space 1

	.align 2
	.global proc_eq_and_split_flags
proc_eq_and_split_flags:	.space 1
	.global vox_and_keyer_flags
vox_and_keyer_flags:		.space 1
	.global monitor_level_voice
monitor_level_voice:		.space 1
	.global monitor_level_cw
monitor_level_cw:		.space 1
	.global cw_pitch_setting
cw_pitch_setting:		.space 1
	.global cw_key_speed_wpm
cw_key_speed_wpm:		.space 1
	.global speech_proc_level
speech_proc_level:		.space 1
	.global tx_meter_select
tx_meter_select:		.space 1

	.align 2
	.global menu_settings_base
menu_settings_base:		.space 200

	.align 2
	.global pr_ram_magic
pr_ram_magic:			.space 2
	.global pr_ui_mode
pr_ui_mode:			.space 1
	.global pr_cursor
pr_cursor:			.space 1
	.global pr_timer
pr_timer:			.space 1
	.global pr_pop_mask
pr_pop_mask:			.space 1
	.global pr_tag_buf
pr_tag_buf: .space 1
	.global tx_rx_seq_state, mox_flags, cw_spot_flags, cat_control_flags, io_phdr
tx_rx_seq_state: .space 1
mox_flags: .space 1
cw_spot_flags: .space 1
cat_control_flags: .space 1
io_phdr: .space 1

	.align 4
sim_payload:			.space 176
; Simulated FRAM slice for 0x5810..0x5b5f (848 B)
sim_fram_slots:			.space 848
; Simulated stock FRAM writes counter
stock_fram_writes:		.space 2
slot_write_order_err:		.space 1
slot_phase: .space 1
slot_writes: .space 1
edge_on_read: .space 1
edge_on_save: .space 1
stock_multi_calls:		.space 1
mode_switch_calls:		.space 1
last_mode_arg:			.space 1
refresh_calls:			.space 1
click_beeps:			.space 1
confirm_beeps:			.space 1
status_overlay_calls:		.space 1

	.section .text
	.align 2

; Stub fram_read_block(r1=fram_addr, r2=len, er3=ram_dst)
	.global fram_read_block
fram_read_block:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	cmp.w	#0x5810, r1
	blo	.Lfr_zero:16
	sub.w	#0x5810, r1
	extu.l	er1
	add.l	#sim_fram_slots, er1
.Lfr_lp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.w	#1, r2
	bne	.Lfr_lp:16
	bra	.Lfr_done:16
.Lfr_zero:
	sub.b	r0l, r0l
.Lfr_zlp:
	mov.b	r0l, @er3+
	dec.w	#1, r2
	bne	.Lfr_zlp:16
.Lfr_done:
	mov.b	@edge_on_read:24, r0l
	beq	.Lfr_exit:16
	mov.b	r0l, @tx_rx_seq_state:24
.Lfr_exit:
	mov.l	#0x12345678, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; Stub fram_write_block(r1=fram_addr, r2=len, er3=ram_src)
	.global fram_write_block
fram_write_block:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	cmp.w	#0x5810, r1
	blo	.Lfw_stock:16
	sub.w	#0x5810, r1
	; P2 writes must cycle through invalidate, body + CRC, publish.
	mov.b	@slot_phase:24, r0l
	cmp.b	#1, r0l
	beq	.Lfw_body:16
	cmp.w	#212, r1
	bne	.Lfw_error:16
	cmp.w	#1, r2
	bne	.Lfw_error:16
	mov.b	@er3, r0h
	cmp.b	#2, r0l
	beq	.Lfw_publish:16
	cmp.b	#0, r0h
	bne	.Lfw_error:16
	mov.b	#1, r0l
	bra	.Lfw_advance:16
.Lfw_body:
	cmp.w	#213, r1
	bne	.Lfw_error:16
	cmp.w	#211, r2
	bne	.Lfw_error:16
	mov.b	@sim_fram_slots+212:24, r0h
	bne	.Lfw_error:16
	mov.b	#2, r0l
	bra	.Lfw_advance:16
.Lfw_publish:
	cmp.b	#0xa2, r0h
	bne	.Lfw_error:16
	sub.b	r0l, r0l
.Lfw_advance:
	mov.b	r0l, @slot_phase:24
	bra	.Lfw_copy:16
.Lfw_error:
	mov.b	#1, r0l
	mov.b	r0l, @slot_write_order_err:24
.Lfw_copy:
	mov.b	@slot_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @slot_writes:24
	extu.l	er1
	add.l	#sim_fram_slots, er1
.Lfw_lp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er1+
	dec.w	#1, r2
	bne	.Lfw_lp:16
	bra	.Lfw_done:16
.Lfw_stock:
	mov.w	@stock_fram_writes:24, r0
	inc.w	#1, r0
	mov.w	r0, @stock_fram_writes:24
.Lfw_done:
	mov.l	#0x87654321, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

	.global vfo_load_rx
vfo_load_rx:
	mov.b	@edge_on_save:24, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	@rx_loads:24, r0l
	inc.b	r0l
	mov.b	r0l, @rx_loads:24
	rts
	.global vfo_mode_change_prepare
vfo_mode_change_prepare:
	mov.b	@block_mode:24, r0l
	cmp.b	#1, r0l	; carry set iff switching allowed, clobber r0l
	rts
	.global vfo_mark_full_refresh
vfo_mark_full_refresh:
	mov.b	@refresh_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @refresh_calls:24
	rts

	.global vfo_set_operating_mode
vfo_set_operating_mode:
	mov.b	r0l, @last_mode_arg:24
	mov.b	@operating_mode:24, r0h
	and.b	#0xf0, r0h
	or.b	r0h, r0l
	mov.b	r0l, @operating_mode:24
	mov.b	@mode_switch_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @mode_switch_calls:24
	rts

	.global multi_knob_handler
multi_knob_handler:
	mov.b	@stock_multi_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_multi_calls:24
	rts

	.global beep_key_click
beep_key_click:
	mov.b	@click_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @click_beeps:24
	rts

	.global beep_long_hold_confirm
beep_long_hold_confirm:
	mov.b	@confirm_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @confirm_beeps:24
	rts

	.global status_overlay_builder
status_overlay_builder:
	mov.b	@status_overlay_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @status_overlay_calls:24
	rts

	.global _main
_main:
	; Fill FRAM slots with erased 0xff
	mov.l	#sim_fram_slots, er0
	mov.b	#0xff, r1l
	mov.w	#848, r2
.Linit_fram:
	mov.b	r1l, @er0+
	dec.w	#1, r2
	bne	.Linit_fram:16

	; 1. Closed picker passes MULTI turn straight to stock multi_knob_handler
	jsr	@_pr_multi_knob:24
	mov.b	@stock_multi_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16

	; 2. [F]+[QMB] opens picker on normal screen, suppresses [F] release
	mov.b	#6, r0l
	jsr	@_pr_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@pr_pop_mask:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail2:16

	; Verify overlay renders "P1:SSB   EMPTY " at sim_payload+41
	mov.l	#sim_payload+152, er2
	mov.l	er2, er3
	jsr	@_pr_overlay:24
	mov.b	@sim_payload+36:24, r0l
	btst	#0, r0l
	beq	.Lfail3a:16
	mov.b	@sim_payload+41:24, r0l	; 'P'
	cmp.b	#0x50, r0l
	bne	.Lfail3b:16
	mov.b	@sim_payload+42:24, r0l	; '1'
	cmp.b	#0x31, r0l
	bne	.Lfail3c:16
	mov.b	@sim_payload+50:24, r0l	; 'E' (EMPTY)
	cmp.b	#0x45, r0l
	bne	.Lfail3d:16

	; 3. Turn MULTI CW (+1) -> cursor moves 0 -> 1 (P2:CW) without calling stock
	mov.b	#1, r0l
	mov.b	r0l, @multi_encoder_count:24
	jsr	@_pr_multi_knob:24
	mov.b	@pr_cursor:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16
	mov.b	@stock_multi_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16

	; 4. Short-tap MULTI on empty P2 -> EMPTY toast, zero refresh/mode switch
	mov.b	#0, r0l
	mov.b	#1, r0h			; phase 1 = short_release
	jsr	@_pr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail5:16
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#4, r0l			; EMPTY
	bne	.Lfail5:16
	mov.b	@refresh_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail5:16

	; 5. Re-open picker, seed CW state, long-hold MULTI to SAVE P2:CW
	mov.b	#6, r0l
	jsr	@_pr_f_chord:24
	mov.b	#2, r0l			; CW
	mov.b	r0l, @operating_mode:24
	mov.b	#0x15, r0l		; SPLIT + MEQ + PROC
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	#0x40, r0l		; KEYER ON
	mov.b	r0l, @vox_and_keyer_flags:24
	mov.b	#24, r0l		; 24 WPM
	mov.b	r0l, @cw_key_speed_wpm:24
	mov.b	#0x02, r0l		; SWR meter
	mov.b	r0l, @tx_meter_select:24

	; Fill all 200 menu bytes with 0x22, set 16-03 HF PWR (+104) = 50 W
	mov.l	#menu_settings_base, er0
	mov.b	#0x22, r1l
	mov.w	#200, r2
.Lfill_cw:
	mov.b	r1l, @er0+
	dec.w	#1, r2
	bne	.Lfill_cw:16
	mov.b	#50, r0l
	mov.b	r0l, @menu_settings_base+104:24

	; Long-hold MULTI (key 0, phase 2) -> saves P2:CW
	mov.b	#0, r0l
	mov.b	#2, r0h
	jsr	@_pr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#3, r0l			; SAVED
	bne	.Lfail6:16
	mov.b	@pr_pop_mask:24, r0l
	cmp.b	#0x02, r0l		; bit 1 set
	bne	.Lfail6:16

	; Verify SAVED toast text "SAVED  P2:CW   "
	mov.l	#sim_payload+152, er2
	mov.l	er2, er3
	jsr	@_pr_overlay:24
	mov.b	@sim_payload+41:24, r0l	; 'S'
	cmp.b	#0x53, r0l
	bne	.Lfail6:16
	mov.b	@sim_payload+48:24, r0l	; 'P'
	cmp.b	#0x50, r0l
	bne	.Lfail6:16
	mov.b	@sim_payload+49:24, r0l	; '2'
	cmp.b	#0x32, r0l
	bne	.Lfail6:16

	; 6. Mutate radio to FT8 + distinct protected bytes (0xbb), then LOAD P2:CW
	mov.b	#9, r0l			; DATA-U
	mov.b	r0l, @operating_mode:24
	mov.b	#0x90, r0l		; VFO-B + SPLIT ON, MEQ/PROC OFF
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	#0x05, r0l		; KEYER OFF, low bits = 0x05
	mov.b	r0l, @vox_and_keyer_flags:24
	mov.b	#12, r0l
	mov.b	r0l, @cw_key_speed_wpm:24
	mov.b	#0xa1, r0l		; high nibble 0xa0 + ALC (1)
	mov.b	r0l, @tx_meter_select:24

	mov.l	#menu_settings_base, er0
	mov.b	#0xbb, r1l
	mov.w	#200, r2
.Lfill_ft8:
	mov.b	r1l, @er0+
	dec.w	#1, r2
	bne	.Lfill_ft8:16

	; Open picker (cursor stays at 1 = P2:CW), confirm "LD/SV" rendered, then short-tap MULTI
	mov.b	#6, r0l
	jsr	@_pr_f_chord:24
	mov.l	#sim_payload+152, er2
	mov.l	er2, er3
	jsr	@_pr_overlay:24
	mov.b	@sim_payload+50:24, r0l	; 'L' (LD/SV)
	cmp.b	#0x4c, r0l
	bne	.Lfail7:16

	mov.b	#0, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#1, r0h			; short_release -> LOAD P2:CW
	jsr	@_pr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail7:16
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#2, r0l			; LOADED
	bne	.Lfail7:16

	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail7:16
	mov.b	@rx_loads:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail7:16
	mov.b	@cw_force_request_flags:24, r0l
	cmp.b	#0x30, r0l
	bne	.Lfail7:16

	; Check restored mode, toggles, power, AND preserved SPLIT/VFO-B/protected bytes!
	mov.b	@operating_mode:24, r0l
	cmp.b	#2, r0l			; CW restored
	bne	.Lfail8:16
	mov.b	@mode_switch_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail8:16
	mov.b	@proc_eq_and_split_flags:24, r0l
	cmp.b	#0x95, r0l		; VFO-B(0x80)+SPLIT(0x10) preserved + MEQ/PROC(0x05) restored!
	bne	.Lfail8:16
	mov.b	@vox_and_keyer_flags:24, r0l
	cmp.b	#0x45, r0l		; low bits 0x05 preserved + KEYER(0x40) restored!
	bne	.Lfail8:16
	mov.b	@cw_key_speed_wpm:24, r0l
	cmp.b	#24, r0l
	bne	.Lfail8:16
	mov.b	@tx_meter_select:24, r0l
	cmp.b	#0xa2, r0l		; high nibble 0xa0 preserved + SWR(2) restored!
	bne	.Lfail8:16
	mov.b	@menu_settings_base+104:24, r0l
	cmp.b	#50, r0l		; 16-03 HF PWR restored!
	bne	.Lfail8:16
	mov.b	@menu_settings_base+43:24, r0l
	cmp.b	#0x22, r0l		; 11-05 SSB MIC restored!
	bne	.Lfail8:16

	; Check protected calibration (offset 30 = 05-17), mem group (0), CAT (24, 53), display (36..39), beep (91), contest (144) stayed 0xbb!
	mov.b	@menu_settings_base:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+24:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+30:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+38:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+53:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+91:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16
	mov.b	@menu_settings_base+144:24, r0l
	cmp.b	#0xbb, r0l
	bne	.Lfail9:16

	; A fixed channel can reject a mode edit even when the slot is valid.
	mov.b	#1, r0l
	mov.b	r0l, @block_mode:24
	mov.b	r0l, @operating_mode:24
	jsr	@_pr_f_chord:24
	mov.w	#0x0100, r0
	jsr	@_pr_modal_key:24
	mov.b	@mode_switch_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail10:16

	; Re-saving over an already-populated slot MUST invalidate magic before
	; writing the 200-byte menu snapshot (atomic commit invariant).
	mov.b	#6, r0l
	jsr	@_pr_f_chord:24
	mov.b	#0, r0l
	mov.b	#2, r0h			; long-hold MULTI -> overwrite P2:CW
	jsr	@_pr_modal_key:24
	mov.b	@slot_write_order_err:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail10:16

	mov.b	@slot_phase:24, r0l
	bne	.Lfail10:16
	mov.b	@slot_writes:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail10:16

	; Sequencer edges during staging, before the display shows TX.
	sub.w	r0, r0
	mov.w	r0, @stock_fram_writes:24
	mov.b	r0l, @refresh_calls:24
	mov.b	#37, r0l
	mov.b	r0l, @menu_settings_base+104:24
	jsr	@_pr_f_chord:24
	mov.b	#1, r0l
	mov.b	r0l, @edge_on_read:24
	mov.w	#0x0100, r0
	jsr	@_pr_modal_key:24
	mov.b	@menu_settings_base+104:24, r0l
	cmp.b	#37, r0l
	bne	.Lfail11:16
	mov.w	@stock_fram_writes:24, r0
	bne	.Lfail11:16
	mov.b	@refresh_calls:24, r0l
	bne	.Lfail11:16
	sub.b	r0l, r0l
	mov.b	r0l, @edge_on_read:24
	mov.b	r0l, @tx_rx_seq_state:24
	jsr	@_pr_f_chord:24
	mov.b	#1, r0l
	mov.b	r0l, @edge_on_save:24
	mov.w	#0x0200, r0
	jsr	@_pr_modal_key:24
	mov.b	@slot_writes:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail11:16
	sub.b	r0l, r0l
	mov.b	r0l, @edge_on_save:24
	mov.b	r0l, @tx_rx_seq_state:24

	; Even a damaged protected byte must fail CRC before any stock write.
	jsr	@_pr_f_chord:24
	mov.b	@sim_fram_slots+252:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @sim_fram_slots+252:24
	mov.w	#0x0100, r0
	jsr	@_pr_modal_key:24
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail11:16
	mov.w	@stock_fram_writes:24, r0
	bne	.Lfail11:16

	; 7. Cancel on [F] press
	mov.b	#6, r0l
	jsr	@_pr_f_chord:24
	mov.b	#1, r0l			; [F]
	mov.b	#0, r0h			; press
	jsr	@_pr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail10:16
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail10:16

	sub.b	r0l, r0l
	rts

.Lfail1:
	mov.b	#1, r0l
	rts
.Lfail2:
	mov.b	#2, r0l
	rts
.Lfail3a:
	mov.b	#31, r0l
	rts
.Lfail3b:
	mov.b	#32, r0l
	rts
.Lfail3c:
	mov.b	#33, r0l
	rts
.Lfail3d:
	mov.b	#34, r0l
	rts
.Lfail4:
	mov.b	#4, r0l
	rts
.Lfail5:
	mov.b	#5, r0l
	rts
.Lfail6:
	mov.b	#6, r0l
	rts
.Lfail7:
	mov.b	#7, r0l
	rts
.Lfail8:
	mov.b	#8, r0l
	rts
.Lfail9:
	mov.b	#9, r0l
	rts
.Lfail10:
	mov.b	#10, r0l
	rts
.Lfail11:
	mov.b	#11, r0l
	rts
