; Isolated H8SX CPU simulator tests for patches/rx-eq (MAIN 01-10).
	.h8300sx
	.include "include/menu_bus.inc"

	.section .bss
	.align 2
	.global rxeq_ram, dsp_tx_queue_count
	.global wait_display_flags, radio_mode_flags, cw_edit_and_list_flags
	.global panel_popup_screen_flags, panel_list_screen_flags, panel_special_mode_flags
	.global tx_rx_seq_state, mox_flags, cw_spot_flags, cat_control_flags
	.global io_phdr, tuner_active_flags, vfo_temp_and_tx_flags

rxeq_ram:		.space 48
sim_fram:		.space 32
dsp_tx_queue_count:	.space 2
wait_display_flags:	.space 1
radio_mode_flags:	.space 1
cw_edit_and_list_flags:	.space 1
panel_popup_screen_flags: .space 1
panel_list_screen_flags: .space 1
panel_special_mode_flags: .space 1
tx_rx_seq_state:	.space 1
mox_flags:		.space 1
cw_spot_flags:		.space 1
cat_control_flags:	.space 1
io_phdr:		.space 1
tuner_active_flags:	.space 1
vfo_temp_and_tx_flags:	.space 1

	.align 2
cnt_sync_3d:		.space 2
cnt_fram_write:		.space 2
cnt_beep_click:		.space 2
cnt_beep_confirm:	.space 2
dsp_push_len:		.space 2
dsp_push_ops:		.space 32
dsp_push_args:		.space 64
	.align 2
render_pad:		.space 1		; force odd address (like 0xff2601)!
render_buf:		.space 208
	.align 2
fp_grid_buf:		.space 112

	.section .text
	.align 2
	.global fram_read_block, fram_write_block, dsp_sync_cmd_3d, dsp_queue_push
	.global beep_key_click, beep_long_hold_confirm, _main

fram_read_block:
	mov.l	#sim_fram, er0
	mov.w	r2, r1
.Lfr_lp:
	mov.b	@er0+, r2l
	mov.b	r2l, @er3+
	dec.w	#1, r1
	bne	.Lfr_lp:8
	rts

fram_write_block:
	mov.l	#sim_fram, er0
	mov.w	r2, r1
.Lfw_lp:
	mov.b	@er3+, r2l
	mov.b	r2l, @er0+
	dec.w	#1, r1
	bne	.Lfw_lp:8
	mov.w	@cnt_fram_write:24, r0
	inc.w	#1, r0
	mov.w	r0, @cnt_fram_write:24
	rts

dsp_sync_cmd_3d:
	mov.w	@cnt_sync_3d:24, r0
	inc.w	#1, r0
	mov.w	r0, @cnt_sync_3d:24
	rts

dsp_queue_push:
	mov.w	@dsp_push_len:24, r2
	cmp.w	#32, r2
	bhs	.Ldp_full:8
	extu.l	er2
	mov.b	r0l, @(dsp_push_ops:32, er2)
	shll.l	er2
	mov.w	r1, @(dsp_push_args:32, er2)
	mov.w	@dsp_push_len:24, r2
	inc.w	#1, r2
	mov.w	r2, @dsp_push_len:24
.Ldp_full:
	mov.b	@dsp_tx_queue_count:24, r2l
	inc.b	r2l
	mov.b	r2l, @dsp_tx_queue_count:24
	rts

beep_key_click:
	mov.w	@cnt_beep_click:24, r0
	inc.w	#1, r0
	mov.w	r0, @cnt_beep_click:24
	rts

beep_long_hold_confirm:
	mov.w	@cnt_beep_confirm:24, r0
	inc.w	#1, r0
	mov.w	r0, @cnt_beep_confirm:24
	rts

_main:
	mov.l	er7, er6
	mov.l	#0x13572468, er4
	mov.l	#0x24681357, er5

	; Fill blank 0xFF FRAM (guard bytes are zero-initialized in BSS = RX idle)
	mov.l	#sim_fram, er0
	mov.b	#32, r1l
	mov.b	#0xff, r1h
.Lblank:
	mov.b	r1h, @er0+
	dec.b	r1l
	bne	.Lblank:8

	; 1. Cold boot on blank FRAM: GET returns 0 (OFF), zero FRAM writes, sync pushes 0x26=0 only.
	mov.b	#MB_OP_GET, r0l
	jsr	@_rxeq_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.w	@cnt_fram_write:24, r0
	bne	.Lfail:16

	jsr	@_rxeq_dsp_sync:24
	mov.w	@cnt_sync_3d:24, r0
	cmp.w	#1, r0
	bne	.Lfail:16
	mov.w	@dsp_push_len:24, r0
	cmp.w	#1, r0
	bne	.Lfail:16
	mov.b	@dsp_push_ops:24, r0l
	cmp.b	#0x26, r0l
	bne	.Lfail:16
	mov.w	@dsp_push_args:24, r0
	bne	.Lfail:16

	; 2. SET preset=1 (VOICE) -> sync pushes 9 band ops 0x27..0x2f FIRST, then 0x26=1 LAST!
	;    Check band 1 gain (-3 dB) is sign-extended to 0xfffd!
	sub.w	r0, r0
	mov.w	r0, @dsp_push_len:24
	mov.b	r0l, @dsp_tx_queue_count:24
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h
	jsr	@_rxeq_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	jsr	@_rxeq_dsp_sync:24
	mov.w	@dsp_push_len:24, r0
	cmp.w	#10, r0
	bne	.Lfail:16
	mov.b	@dsp_push_ops:24, r0l
	cmp.b	#0x27, r0l
	bne	.Lfail:16
	mov.w	@dsp_push_args+2:24, r0
	cmp.w	#0xfffd, r0
	bne	.Lfail:16
	mov.b	@dsp_push_ops+9:24, r0l
	cmp.b	#0x26, r0l
	bne	.Lfail:16
	mov.w	@dsp_push_args+18:24, r0
	cmp.w	#1, r0
	bne	.Lfail:16

	; 3. Sub-screen UX: enter -> CCW at row 0 clamps to 0 -> CW to row 1 -> MULTI copies VOICE into USR1 & enters Freq edit!
	mov.b	#MB_OP_SUBSCREEN_ENTER, r0l
	jsr	@_rxeq_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_TURN, r0l
	mov.b	#1, r0h
	jsr	@_rxeq_menu_ops:24
	mov.b	@rxeq_ram+3:24, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_TURN, r0l
	mov.b	#0, r0h
	jsr	@_rxeq_menu_ops:24
	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_MULTI, r0h
	jsr	@_rxeq_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@rxeq_ram+2:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.b	@rxeq_ram+4:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_TURN, r0l
	mov.b	#0, r0h
	jsr	@_rxeq_menu_ops:24
	mov.b	@rxeq_ram+8:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_RENDER, r0l
	mov.l	#render_buf, er3
	jsr	@_rxeq_menu_ops:24
	mov.b	@render_buf:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail:16
	mov.b	@render_buf+2:24, r0l
	cmp.b	#'R', r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_F, r0h
	jsr	@_rxeq_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_F, r0h
	jsr	@_rxeq_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16

	; 3b. External CAT preset write (MB_OP_SET) while editing a band field resets OFF_FIELD=0
	;     so subsequent turns browse rows rather than mutating a factory curve in place.
	mov.b	#MB_OP_SUBSCREEN_ENTER, r0l
	jsr	@_rxeq_menu_ops:24
	mov.b	#MB_OP_SUBSCREEN_TURN, r0l
	mov.b	#0, r0h			; row 0 -> 1
	jsr	@_rxeq_menu_ops:24
	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_MULTI, r0h	; enter Band 1 Freq edit (field = 1)
	jsr	@_rxeq_menu_ops:24
	mov.b	@rxeq_ram+4:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_SET, r0l		; external CAT EX19311; -> VOICE
	mov.b	#1, r0h
	jsr	@_rxeq_menu_ops:24
	mov.b	@rxeq_ram+4:24, r0l
	bne	.Lfail:16		; field must reset to 0!
	; Restore preset=4 (USR1) without losing saved FRAM usr1[0].freq=4
	mov.b	#MB_OP_SET, r0l
	mov.b	#4, r0h
	jsr	@_rxeq_menu_ops:24
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_rxeq_menu_ops:24

	; 4. Cold-boot reload from persisted FRAM restores preset=4 and usr1[0].freq=4!
	sub.w	r0, r0
	mov.w	r0, @rxeq_ram:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_rxeq_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.b	@rxeq_ram+8:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail:16

	; 5. Function Pages TOOL:EQ: blocked on TX (io_phdr bit 2), succeeds on RX!
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#8, r0l			; SHORTCUT while TX active -> must return 0!
	jsr	@_rxeq_tool:24
	cmp.w	#0, r0
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24

	mov.b	#1, r0l
	jsr	@_rxeq_tool:24
	cmp.w	#0x5047, r0
	bne	.Lfail:16
	mov.b	#3, r0l
	mov.b	#0, r0h
	jsr	@_rxeq_tool:24
	mov.b	@rxeq_ram+5:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	#2, r0l
	mov.l	#fp_grid_buf, er1
	jsr	@_rxeq_tool:24
	mov.b	@fp_grid_buf:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@fp_grid_buf+1:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	#4, r0l
	jsr	@_rxeq_tool:24
	mov.b	@rxeq_ram+2:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16

	; Verify ER4, ER5, SP preserved across all calls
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
