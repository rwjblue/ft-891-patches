; H8SX CPU simulator test harness for patches/eco-dim
; (exercises BOTH main_entry.s and panel_entry.s end-to-end in h8sx_elf_run).

	.h8300sx
	.section .data
	.align 2

; MAIN RAM state (two 5 B blocks matching patch.toml)
	.global eco_idle_ticks, eco_magic, eco_preset, eco_stage
	.global eco_flags, eco_prev_enc1, eco_prev_enc2, eco_prev_enc3, eco_cursor
	.align 2
eco_idle_ticks:		.word 0
eco_magic:		.byte 0
eco_preset:		.byte 0
eco_stage:		.byte 0
	.align 2
eco_flags:		.byte 0
eco_prev_enc1:		.byte 0
eco_prev_enc2:		.byte 0
eco_prev_enc3:		.byte 0
eco_cursor:		.byte 0

; Stock MAIN RAM symbols
	.align 2
	.global key_event_flags, wait_display_flags, swr_display_flags
	.global rx_busy_flags, mox_flags, radio_mode_flags
	.global apo_and_mem_banner_flags, panel_test_mode_flags
	.global operating_mode, tx_rx_seq_state, key_dispatch_state
	.global active_key_code, new_key_code
	.global panel_enc1_raw, panel_enc2_raw, panel_enc3_raw
	.global dimmer_tx_and_backlit, contrast_and_lcd_dimmer
	.global io_port1, io_port2
key_event_flags:	.byte 0
wait_display_flags:	.byte 0
swr_display_flags:	.byte 0
rx_busy_flags:		.byte 0
mox_flags:		.byte 0
radio_mode_flags:	.byte 0
apo_and_mem_banner_flags: .byte 0
panel_test_mode_flags:	.byte 0
operating_mode:		.byte 0
tx_rx_seq_state:	.byte 0
key_dispatch_state:	.byte 0
active_key_code:	.byte 0
new_key_code:		.byte 0
panel_enc1_raw:		.byte 0
panel_enc2_raw:		.byte 0
panel_enc3_raw:		.byte 0
dimmer_tx_and_backlit:	.byte 0x76	; 02-04=7, 02-02=6
contrast_and_lcd_dimmer: .byte 0x8a	; 02-01=8, 02-03=10
io_port1:		.byte 0x7f
io_port2:		.byte 0xff

; PANEL RAM & I/O symbols
	.align 2
	.global op_eco_off_mask, pwm_ch3_cache, pwm_tmr1_cache, pwm_tmr0_cache
	.global pwm_ch3_ctrl, pwm_ch3_mode, pwm_ch3_cmp
	.global io_tcr_0, io_tcr_1, io_tcsr_0, io_tcsr_1, io_tcorb_0, io_tcorb_1
op_eco_off_mask:	.byte 0
pwm_ch3_cache:		.byte 10
pwm_tmr1_cache:		.byte 6
pwm_tmr0_cache:		.byte 7
pwm_ch3_ctrl:		.byte 0x01
pwm_ch3_mode:		.byte 0x02
pwm_ch3_cmp:		.byte 160
io_tcr_0:		.byte 0x09
io_tcr_1:		.byte 0x09
io_tcsr_0:		.byte 0x06
io_tcsr_1:		.byte 0x06
io_tcorb_0:		.byte 100
io_tcorb_1:		.byte 80

; Test buffers & counters
	.align 2
sim_fram:		.byte 0xff, 0xff, 0xff, 0xff
sim_payload:		.space 184
sim_grid:		.space 112
sim_tile:		.space 8
sim_beep_clicks:	.byte 0
sim_beep_confirms:	.byte 0
sim_fram_writes:	.byte 0
sim_da_saved:		.byte 0
sim_ex_stored:		.byte 0
sim_ex_errored:		.byte 0
sim_ex_parse_val:	.word 0
sim_ex_parse_ok:	.byte 1
sim_panel_ch3_stock:	.byte 0
sim_panel_tmr1_stock:	.byte 0
sim_panel_tmr0_stock:	.byte 0
sim_key_helper_calls:	.byte 0
sim_key_dispatch_reached: .byte 0
sim_fm_mode_calls:	.byte 0

	.section .text
	.align 2
	.global _main
	.global fram_read_block, fram_write_byte, fram_write_block
	.global stock_is_fm_mode, cat_ex_error, cat_ex_store_hi_nib, cat_ex_parse_2digit
	.global beep_key_click, beep_long_hold_confirm, stock_key_press_helper
	.global pwm_update_ch3, pwm_update_tmr1, pwm_update_tmr0

; --- Stock stubs ---
fram_read_block:
	cmp.w	#0x5b66, r1
	bne	.Lfr_bad
	cmp.w	#4, r2
	bne	.Lfr_bad
	mov.l	#sim_fram, er1
	mov.b	#4, r2l
.Lfr_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r2l
	bne	.Lfr_cp
	rts
.Lfr_bad:
	mov.b	#99, r0l
	bra	fail_code:16

fram_write_block:
	cmp.w	#0x5b66, r1
	bne	.Lfw_bad
	cmp.w	#4, r2
	bne	.Lfw_bad
	mov.l	#sim_fram, er1
	mov.b	#4, r2l
.Lfw_cp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er1+
	dec.b	r2l
	bne	.Lfw_cp
	mov.b	@sim_fram_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_fram_writes:24
	rts
.Lfw_bad:
	mov.b	#98, r0l
	bra	fail_code:16

fram_write_byte:
	mov.b	@sim_da_saved:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_da_saved:24
	rts

stock_is_fm_mode:
	mov.b	@sim_fm_mode_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_fm_mode_calls:24
	sub.b	r0l, r0l		; sets Z=1
	rts

beep_key_click:
	mov.b	@sim_beep_clicks:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_beep_clicks:24
	rts

beep_long_hold_confirm:
	mov.b	@sim_beep_confirms:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_beep_confirms:24
	rts

stock_key_press_helper:
	mov.b	@sim_key_helper_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_key_helper_calls:24
	rts

cat_ex_parse_2digit:
	mov.w	@sim_ex_parse_val:24, r3
	mov.b	@sim_ex_parse_ok:24, r0l
	beq	.Lexp_no
	orc	#1, ccr
	rts
.Lexp_no:
	andc	#0xfe, ccr
	rts

cat_ex_store_hi_nib:
	mov.b	@er5, r0h
	and.b	#0x0f, r0h
	shll.b	#2, r3l
	shll.b	#2, r3l
	or.b	r0h, r3l
	mov.b	r3l, @er5
	mov.b	@sim_ex_stored:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_ex_stored:24
	rts

cat_ex_error:
	mov.b	@sim_ex_errored:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_ex_errored:24
	rts

pwm_update_ch3:
	mov.b	@sim_panel_ch3_stock:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_panel_ch3_stock:24
	rts

pwm_update_tmr1:
	mov.b	@sim_panel_tmr1_stock:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_panel_tmr1_stock:24
	rts

pwm_update_tmr0:
	mov.b	@sim_panel_tmr0_stock:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_panel_tmr0_stock:24
	rts

; Wrapper mimicking key_dispatch_hook 0x00cf10..0x00cf28
sim_key_press_call:
	sub.b	r0l, r0l
	mov.b	r0l, @sim_key_dispatch_reached:24
	jsr	@_eco_key_press_hook:24
	; Reached only if NOT swallowed!
	mov.b	#1, r0l
	mov.b	r0l, @sim_key_dispatch_reached:24
	rts

; Helper: run _eco_payload_hook with er2 = sim_payload + 92
call_payload:
	mov.l	#sim_payload + 92, er2
	jsr	@_eco_payload_hook:24
	rts

; Helper: check er4..er6 sentinel preservation
check_regs:
	cmp.l	#0x44444444, er4
	bne	.Lreg_fail
	cmp.l	#0x55555555, er5
	bne	.Lreg_fail
	cmp.l	#0x66666666, er6
	bne	.Lreg_fail
	rts
.Lreg_fail:
	mov.b	#90, r0l
	bra	fail_code:16

_main:
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.l	#0x66666666, er6

	; === 1. INIT + erased FRAM loads preset=0 (OFF) via first payload build ===
	sub.b	r0l, r0l
	jsr	@_eco_lifecycle:24
	bsr	check_regs:16
	mov.b	@eco_magic:24, r0l
	bne	fail_1:16

	bsr	call_payload:16
	bsr	check_regs:16
	mov.b	@eco_magic:24, r0l
	cmp.b	#0x45, r0l
	bne	fail_2:16
	mov.b	@eco_preset:24, r0l
	bne	fail_3:16
	mov.b	@sim_payload+4:24, r0l
	cmp.b	#0x8a, r0l
	bne	fail_4:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x76, r0l
	bne	fail_5:16
	mov.b	@sim_payload+170:24, r0l
	bne	fail_6:16

	; === 2. MODS -> ECO picker: DRAW, SELECT, TURN->15s, DRAW_PAGE, TAP save ===
	sub.b	r0l, r0l
	mov.l	#sim_tile, er1
	jsr	@_eco_tool:24
	mov.b	@sim_tile:24, r0l
	cmp.b	#3, r0l
	bne	fail_7:16
	mov.b	@sim_tile+1:24, r0l
	cmp.b	#'E', r0l
	bne	fail_7:16

	mov.b	#1, r0l			; SELECT -> returns 'PG' (0x5047)
	jsr	@_eco_tool:24
	cmp.w	#0x5047, r0
	bne	fail_8:16

	mov.b	#3, r0l			; TURN forward (0 -> 1 = 15s)
	sub.b	r0h, r0h
	jsr	@_eco_tool:24
	mov.b	@eco_cursor:24, r0l
	cmp.b	#1, r0l
	bne	fail_9:16

	mov.b	#2, r0l			; DRAW_PAGE (Layout 3)
	mov.l	#sim_grid, er1
	jsr	@_eco_tool:24
	mov.b	@sim_grid:24, r0l
	cmp.b	#1, r0l
	bne	fail_10:16
	mov.b	@sim_grid+1:24, r0l
	cmp.b	#3, r0l
	bne	fail_10:16

	mov.b	#4, r0l			; TAP save -> persists ['E', 1, 0, 0xfe]
	jsr	@_eco_tool:24
	bsr	check_regs:16
	mov.b	@eco_preset:24, r0l
	cmp.b	#1, r0l
	bne	fail_11:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#1, r0l
	bne	fail_11:16
	mov.b	@sim_fram+3:24, r0l
	cmp.b	#0xfe, r0l
	bne	fail_11:16

	; === 3. Auto-dim progression: T-1 -> T (Stage 1), 2*T-1 -> 2*T (Stage 2) ===
	; First tick seeds encoders (idle_ticks -> 1, stays Active)
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	bne	fail_12:16
	; Jump to T-2 (1498): tick 1499 stays Active, tick 1500 enters Stage 1!
	mov.w	#1498, r0
	mov.w	r0, @eco_idle_ticks:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	bne	fail_12:16
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	bsr	check_regs:16
	mov.b	@eco_stage:24, r0l
	cmp.b	#1, r0l
	bne	fail_12:16

	bsr	call_payload:16
	mov.b	@sim_payload+4:24, r0l
	cmp.b	#0x81, r0l		; contrast=8, lcd=1
	bne	fail_13:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x71, r0l		; led=7, key=1
	bne	fail_13:16
	mov.b	@sim_payload+170:24, r0l
	bne	fail_13:16

	; Jump to 2*T-2 (2998): tick 2999 stays Stage 1, tick 3000 enters Stage 2!
	mov.w	#2998, r0
	mov.w	r0, @eco_idle_ticks:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	cmp.b	#1, r0l
	bne	fail_14:16
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	cmp.b	#2, r0l
	bne	fail_14:16

	; RX Stage 2 payload: nibbles=1, byte 170=0x03, LED gently dimmed to 1
	bsr	call_payload:16
	mov.b	@sim_payload+4:24, r0l
	cmp.b	#0x81, r0l
	bne	fail_15:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x11, r0l
	bne	fail_15:16
	mov.b	@sim_payload+170:24, r0l
	cmp.b	#0x03, r0l
	bne	fail_15:16

	; TX Stage 2 payload: TX LED stays full user level (7)!
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bsr	call_payload:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x71, r0l
	bne	fail_16:16
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24

	; Stock 0xff8d8c / 0xff8d8b untouched!
	mov.b	@contrast_and_lcd_dimmer:24, r0l
	cmp.b	#0x8a, r0l
	bne	fail_17:16
	mov.b	@dimmer_tx_and_backlit:24, r0l
	cmp.b	#0x76, r0l
	bne	fail_17:16

	; Service/panel-test bypass skips Stage 2 auto-dimming, yet STILL sanitizes
	; manually saved 00 dimmer levels (0x80 -> wire 0x81 + byte 170 = 0x01)!
	mov.b	#0x80, r0l
	mov.b	r0l, @contrast_and_lcd_dimmer:24
	mov.b	#0x80, r0l
	mov.b	r0l, @radio_mode_flags:24
	bsr	call_payload:16
	mov.b	@sim_payload+4:24, r0l
	cmp.b	#0x81, r0l
	bne	fail_32:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x76, r0l
	bne	fail_32:16
	mov.b	@sim_payload+170:24, r0l
	cmp.b	#0x01, r0l
	bne	fail_32:16
	sub.b	r0l, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @panel_test_mode_flags:24
	bsr	call_payload:16
	mov.b	@sim_payload+4:24, r0l
	cmp.b	#0x81, r0l
	bne	fail_32:16
	mov.b	@sim_payload+5:24, r0l
	cmp.b	#0x76, r0l
	bne	fail_32:16
	mov.b	@sim_payload+170:24, r0l
	cmp.b	#0x01, r0l
	bne	fail_32:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_test_mode_flags:24
	mov.b	#0x8a, r0l
	mov.b	r0l, @contrast_and_lcd_dimmer:24

	; === 4. Stage 2 first-press swallow (front-panel A=2) vs mic key (16) ===
	mov.b	#2, r0l
	mov.b	r0l, @new_key_code:24
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	bsr	sim_key_press_call:16
	mov.b	@eco_stage:24, r0l
	bne	fail_18:16		; must wake
	mov.b	@sim_key_dispatch_reached:24, r0l
	bne	fail_19:16		; must be swallowed!
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	fail_19:16		; bit 0 suppress must be set!

	; Quick toggle via [F]+[FAST] -> Stage 2, mic key (16) wakes AND passes through
	mov.b	#12, r0l
	jsr	@_eco_f_chord:24
	cmp.b	#1, r0l
	bne	fail_20:16
	mov.b	@eco_stage:24, r0l
	cmp.b	#2, r0l
	bne	fail_20:16

	mov.b	#16, r0l
	mov.b	r0l, @new_key_code:24
	bsr	sim_key_press_call:16
	mov.b	@eco_stage:24, r0l
	bne	fail_21:16
	mov.b	@sim_key_dispatch_reached:24, r0l
	cmp.b	#1, r0l
	bne	fail_21:16		; mic key passes through!

	; === 5. Smart wake matrix: RTTY/DATA (6..9) PTT stays dark; AM (4) PTT wakes ===
	mov.b	#2, r0l
	mov.b	r0l, @eco_stage:24
	mov.b	#6, r0l			; RTTY-L (mode 6) -> stay dark
	mov.b	r0l, @operating_mode:24
	mov.b	#0x80, r0l
	mov.b	r0l, @mox_flags:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	cmp.b	#2, r0l
	bne	fail_22:16
	mov.b	#9, r0l			; DATA-U (mode 9) -> stay dark
	mov.b	r0l, @operating_mode:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	cmp.b	#2, r0l
	bne	fail_22:16
	mov.b	#4, r0l			; AM (mode 4) -> non-DATA wakes!
	mov.b	r0l, @operating_mode:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	bne	fail_22:16
	sub.b	r0l, r0l
	mov.b	r0l, @mox_flags:24
	mov.b	r0l, @operating_mode:24
	mov.b	#2, r0l
	mov.b	r0l, @eco_stage:24

	; HI-SWR wakes Stage 2
	mov.b	#0x10, r0l
	mov.b	r0l, @swr_display_flags:24
	mov.b	#1, r0l
	jsr	@_eco_lifecycle:24
	mov.b	@eco_stage:24, r0l
	bne	fail_23:16
	sub.b	r0l, r0l
	mov.b	r0l, @swr_display_flags:24

	; CAT DA write wakes Stage 2 and calls fram_write_byte
	mov.b	#2, r0l
	mov.b	r0l, @eco_stage:24
	jsr	@_eco_cat_da_write:24
	mov.b	@eco_stage:24, r0l
	bne	fail_24:16
	mov.b	@sim_da_saved:24, r0l
	cmp.b	#1, r0l
	bne	fail_24:16

	; === 6. Manual 00 hooks: _eco_dec_0204 & _eco_ex_0204 ===
	mov.b	#0x16, r0l		; 02-04=1, 02-02=6
	mov.b	r0l, @dimmer_tx_and_backlit:24
	jsr	@_eco_dec_0204:24
	mov.b	@dimmer_tx_and_backlit:24, r0l
	cmp.b	#0x06, r0l		; 02-04=0, 02-02=6 untouched!
	bne	fail_25:16
	jsr	@_eco_dec_0204:24	; stays clamped at 0!
	mov.b	@dimmer_tx_and_backlit:24, r0l
	cmp.b	#0x06, r0l
	bne	fail_25:16

	sub.w	r0, r0			; EX0204=00 accepted
	mov.w	r0, @sim_ex_parse_val:24
	jsr	@_eco_ex_0204:24
	mov.b	@sim_ex_stored:24, r0l
	cmp.b	#1, r0l
	bne	fail_26:16
	mov.w	#16, r0			; EX0204=16 rejected
	mov.w	r0, @sim_ex_parse_val:24
	jsr	@_eco_ex_0204:24
	mov.b	@sim_ex_errored:24, r0l
	cmp.b	#1, r0l
	bne	fail_26:16

	; === 7. PANEL companion PWM stop & stock pass-through ===
	; Stock pass-through when op_eco_off_mask == 0
	sub.b	r0l, r0l
	mov.b	r0l, @op_eco_off_mask:24
	jsr	@_eco_panel_ch3:24
	jsr	@_eco_panel_tmr1:24
	jsr	@_eco_panel_tmr0:24
	mov.b	@sim_panel_ch3_stock:24, r0l
	cmp.b	#1, r0l
	bne	fail_27:16
	mov.b	@sim_panel_tmr1_stock:24, r0l
	cmp.b	#1, r0l
	bne	fail_27:16
	mov.b	@sim_panel_tmr0_stock:24, r0l
	cmp.b	#1, r0l
	bne	fail_27:16

	; True-off bits 0..1 (Stage 2 RX): ch3 & TMR1 stopped, TMR0 still calls stock
	mov.b	#0x03, r0l
	mov.b	r0l, @op_eco_off_mask:24
	jsr	@_eco_panel_ch3:24
	jsr	@_eco_panel_tmr1:24
	jsr	@_eco_panel_tmr0:24
	mov.b	@pwm_ch3_cache:24, r0l
	bne	fail_28:16
	mov.b	@pwm_ch3_ctrl:24, r0l
	btst	#0, r0l
	bne	fail_28:16
	mov.b	@pwm_ch3_cmp:24, r0l
	bne	fail_28:16
	mov.b	@pwm_tmr1_cache:24, r0l
	bne	fail_29:16
	mov.b	@io_tcr_1:24, r0l
	bne	fail_29:16
	mov.b	@io_tcorb_1:24, r0l
	bne	fail_29:16
	mov.b	@sim_panel_tmr0_stock:24, r0l
	cmp.b	#2, r0l
	bne	fail_30:16

	; Bit 2 (manual 02-04=00): TMR0 stopped cleanly too
	mov.b	#0x07, r0l
	mov.b	r0l, @op_eco_off_mask:24
	jsr	@_eco_panel_tmr0:24
	mov.b	@pwm_tmr0_cache:24, r0l
	bne	fail_31:16
	mov.b	@io_tcr_0:24, r0l
	bne	fail_31:16
	mov.b	@io_tcorb_0:24, r0l
	bne	fail_31:16

	bsr	check_regs:16
	sub.l	er0, er0
	rts

	.macro FAIL n
fail_\n:
	mov.b	#\n, r0l
	bra	fail_code:16
	.endm

	FAIL 1
	FAIL 2
	FAIL 3
	FAIL 4
	FAIL 5
	FAIL 6
	FAIL 7
	FAIL 8
	FAIL 9
	FAIL 10
	FAIL 11
	FAIL 12
	FAIL 13
	FAIL 14
	FAIL 15
	FAIL 16
	FAIL 17
	FAIL 18
	FAIL 19
	FAIL 20
	FAIL 21
	FAIL 22
	FAIL 23
	FAIL 24
	FAIL 25
	FAIL 26
	FAIL 27
	FAIL 28
	FAIL 29
	FAIL 30
	FAIL 31
	FAIL 32
fail_code:
	extu.w	r0
	extu.l	er0
	rts
