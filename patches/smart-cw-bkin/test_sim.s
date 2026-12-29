; H8SX CPU simulator tests for patches/smart-cw-bkin (Smart CW Break-In Delay).
; Exercises production entry.s Menu 07-09 7-table handlers, CAT SD hook,
; 07-13 QSK bit isolation, live-ms LCD formatting, EX0709 read/write,
; speed scaling across all 6 AUTO presets (with 120 ms floor & 1500 ms cap),
; live-paddle qualification, competing-source veto, TX-Bus probe, and CCR/reg preservation.

	.h8300sx

	.data
	.global scb_state
	.global wait_display_flags, mox_flags, cw_spot_flags
	.global vfo_temp_and_tx_flags, tx_band_and_1750_flags
	.global cw_breakin_timer_flags, cw_keyer_ctrl_flags, cw_paddle_state_flags
	.global wait_tuner_flags, cw_mem_play_rec_flags, cat_control_flags
	.global dvs_status_flags, key_dial_action_flags, atas_active_and_tx_flags
	.global operating_mode, cw_bkin_and_apf_flags, tx_rx_seq_state
	.global cat_cmd_param_sd, cat_cmd_param_0
	.global cw_keying_state, cw_breakin_state, cw_keyer_state
	.global cw_text_play_state, cw_paddle_play_state, cw_paddle_rec_state
	.global active_cw_speed_wpm, proc_eq_and_split_flags, vox_and_keyer_flags
	.global menu_cw_qsk_delay, menu_cw_keyer_type, menu_cw_weight_bkin_disp
	.global menu_cw_data_rtty_ssb_ptt, cw_bkin_delay_setting_ms
	.global io_phdr, io_port2, tx_abi

	.align 2
scb_state:                 .space 3
wait_display_flags:        .byte 0
mox_flags:                 .byte 0
cw_spot_flags:             .byte 0
vfo_temp_and_tx_flags:     .byte 0
tx_band_and_1750_flags:    .byte 0
cw_breakin_timer_flags:    .byte 0
cw_keyer_ctrl_flags:       .byte 0
cw_paddle_state_flags:     .byte 0
wait_tuner_flags:          .byte 0
cw_mem_play_rec_flags:     .byte 0
cat_control_flags:         .byte 0
dvs_status_flags:          .byte 0
key_dial_action_flags:     .byte 0
atas_active_and_tx_flags:  .byte 0
operating_mode:            .byte 0x02
cw_bkin_and_apf_flags:     .byte 0x02
tx_rx_seq_state:           .byte 0
cw_keying_state:           .byte 0
cw_breakin_state:          .byte 0
cw_keyer_state:            .byte 0
cw_text_play_state:        .byte 0
cw_paddle_play_state:      .byte 0
cw_paddle_rec_state:       .byte 0
active_cw_speed_wpm:       .byte 20
proc_eq_and_split_flags:   .byte 0
vox_and_keyer_flags:       .byte 0x40
menu_cw_qsk_delay:         .byte 0x80	; 07-13 = 25ms (bits 7..6 = 2), 07-09 = AUTO 8d (0)
menu_cw_keyer_type:        .byte 0x30
menu_cw_weight_bkin_disp:  .byte 0
menu_cw_data_rtty_ssb_ptt: .byte 0
io_phdr:                   .byte 0
io_port2:                  .byte 0xff

	.align 2
cw_bkin_delay_setting_ms:  .word 200
cat_cmd_param_sd:          .space 4
cat_cmd_param_0:           .space 8
fmt_buf:                   .space 16

	.align 2
tx_abi:                    .word 0x5401, 0x5301
stub_tx_bus_qt:            .byte 0
stub_tx_bus_sw:            .byte 0
stub_fram_writes:          .byte 0
stub_fram_last_addr:       .word 0
stub_fram_last_byte:       .byte 0
stub_stock_inc_calls:      .byte 0
stub_stock_dec_calls:      .byte 0
stub_stock_fmt_calls:      .byte 0
stub_stock_exr_calls:      .byte 0
stub_stock_sd_calls:       .byte 0
stub_cat_send_len:         .byte 0
stub_keyer_next_state:     .byte 1
stub_keyer_next_ctrl:      .byte 0x01
stub_keyer_clears_mem:     .byte 0

	.section .rodata
exp_auto_8d_20:  .ascii "A8d 480ms      "
exp_auto_4d_20:  .ascii "A4d 240ms      "
exp_auto_10d_20: .ascii "A10d 600ms     "
exp_auto_14d_10: .ascii "A14d1500ms     "
exp_auto_4d_45:  .ascii "A4d 120ms      "
exp_ex_0008:     .ascii "0008;"
exp_ex_0021:     .ascii "0021;"

	.text
	.align 2
	.global _main, fram_write_byte
	.global stock_0709_inc, stock_0709_dec, stock_0709_format, stock_0709_cat_read
	.global cat_send_response, cat_cmd_sd
	.global cw_get_bkin_delay, cw_paddle_keyer_task, tx_poll_tx_req, tx_call

fram_write_byte:
	mov.b	r0l, @stub_fram_last_byte:24
	mov.w	r1, @stub_fram_last_addr:24
	mov.b	@stub_fram_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_fram_writes:24
	sub.b	r0l, r0l
	inc.w	#1, r1
	rts

stock_0709_inc:
	mov.b	@stub_stock_inc_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_inc_calls:24
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	add.w	#10, r0
	cmp.w	#3000, r0
	bls	.Lsinc_st:8
	mov.w	#3000, r0
.Lsinc_st:
	mov.w	r0, @cw_bkin_delay_setting_ms:24
	rts

stock_0709_dec:
	mov.b	@stub_stock_dec_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_dec_calls:24
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	sub.w	#10, r0
	cmp.w	#30, r0
	bhs	.Lsdec_st:8
	mov.w	#30, r0
.Lsdec_st:
	mov.w	r0, @cw_bkin_delay_setting_ms:24
	rts

stock_0709_format:
	mov.b	@stub_stock_fmt_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_fmt_calls:24
	rts

stock_0709_cat_read:
	mov.b	@stub_stock_exr_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_exr_calls:24
	rts

cat_send_response:
	mov.b	r0l, @stub_cat_send_len:24
	rts

cat_cmd_sd:
	mov.b	@stub_stock_sd_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_sd_calls:24
	rts

cw_get_bkin_delay:
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	rts

cw_paddle_keyer_task:
	mov.b	@stub_keyer_clears_mem:24, r0l
	beq	.Lkstub_nomem:8
	sub.b	r0l, r0l
	mov.b	r0l, @cw_mem_play_rec_flags:24
.Lkstub_nomem:
	mov.b	@stub_keyer_next_state:24, r0l
	mov.b	r0l, @cw_keyer_state:24
	mov.b	@stub_keyer_next_ctrl:24, r0l
	mov.b	r0l, @cw_keyer_ctrl_flags:24
	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er1
	mov.l	#0x99aabbcc, er2
	mov.l	#0xddeeff01, er3
	orc	#0x05, ccr
	rts

tx_poll_tx_req:
	mov.l	#0x13572468, er0
	mov.l	#0x24681357, er1
	mov.l	#0xaaaaaaaa, er2
	mov.l	#0x55555555, er3
	orc	#0x01, ccr
	rts

tx_call:
	cmp.w	#0x0100, r0
	beq	.Ltxc_qt:8
	mov.b	@stub_tx_bus_sw:24, r0l
	rts
.Ltxc_qt:
	mov.b	@stub_tx_bus_qt:24, r0l
	rts

; Helper: compare N bytes at er1 vs er2 (r0l = count); returns Z=1 if equal.
memeq:
	mov.b	@er1+, r3l
	mov.b	@er2+, r3h
	cmp.b	r3h, r3l
	bne	.Lmeq_ne:8
	dec.b	r0l
	bne	memeq:8
	sub.b	r0l, r0l
	rts
.Lmeq_ne:
	mov.b	#1, r0l
	rts

	.macro putb sym, val
	mov.b	#\val, r0l
	mov.b	r0l, @\sym:24
	.endm

	.macro set4 buf, c0, c1, c2, c3
	mov.l	#\buf, er2
	mov.b	#\c0, r0l
	mov.b	r0l, @er2+
	mov.b	#\c1, r0l
	mov.b	r0l, @er2+
	mov.b	#\c2, r0l
	mov.b	r0l, @er2+
	mov.b	#\c3, r0l
	mov.b	r0l, @er2+
	.endm

	.macro fail code
	mov.b	#\code, r0l
	rts
	.endm

	.macro check_fmt exp, errcode
	mov.l	#fmt_buf, er3
	jsr	@_scb_menu_format_value:24
	mov.l	#fmt_buf, er1
	mov.l	#\exp, er2
	mov.b	#15, r0l
	bsr	memeq:16
	beq	.Lfok_\@:8
	fail	\errcode
.Lfok_\@:
	.endm

	.macro check_hang wpm, want, errcode
	putb	active_cw_speed_wpm, \wpm
	jsr	@_scb_hang_hook:24
	cmp.w	#\want, r0
	beq	.Lhok_\@:8
	fail	\errcode
.Lhok_\@:
	.endm

_main:
	; 1. Default state (0x80 -> 07-13=25ms, 07-09=AUTO 8d): is_default=1, format="AUTO 8d  480ms ".
	jsr	@_scb_menu_is_default:24
	bcc	.Lf1:16
	check_fmt exp_auto_8d_20, 2

	; 2. CAT EX0709; read in AUTO 8d emits "0008;" (len 11).
	jsr	@_scb_cat_ex_read:24
	mov.b	@stub_cat_send_len:24, r0l
	cmp.b	#11, r0l
	bne	.Lf3:16
	mov.l	#cat_cmd_param_0, er1
	mov.l	#exp_ex_0008, er2
	mov.b	#5, r0l
	bsr	memeq:16
	bne	.Lf4:16

	; 3. Scroll down: 8d(0) -> 7d(2) -> 4d(1) -> clamp 4d(1), preserving bits 7..3 (0x80).
	jsr	@_scb_menu_dec:24
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x82, r0l
	bne	.Lf5:16
	jsr	@_scb_menu_is_default:24
	bcs	.Lf6:16
	jsr	@_scb_menu_dec:24
	jsr	@_scb_menu_dec:24	; clamp at 4d
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x81, r0l
	bne	.Lf7:16
	check_fmt exp_auto_4d_20, 8

	; 4. 4d @ 45 WPM floors at 120ms -> "AUTO 4d  120ms ".
	putb	active_cw_speed_wpm, 45
	check_fmt exp_auto_4d_45, 9
	putb	active_cw_speed_wpm, 20

	; 5. Scroll up: 4d(1) -> 7d(2) -> 8d(0) -> 10d(3) -> 14d(4) -> 21d(5) -> FIXED(6, 30ms) -> 40ms.
	jsr	@_scb_menu_inc:24	; 7d
	jsr	@_scb_menu_inc:24	; 8d
	jsr	@_scb_menu_inc:24	; 10d
	check_fmt exp_auto_10d_20, 10
	jsr	@_scb_menu_inc:24	; 14d
	putb	active_cw_speed_wpm, 10
	check_fmt exp_auto_14d_10, 11	; 14*120 = 1680 -> 1500ms (4 digits)
	putb	active_cw_speed_wpm, 20
	jsr	@_scb_menu_inc:24	; 21d (0x85)
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lf12:16
	jsr	@_scb_menu_inc:24	; FIXED (0x86), cw_bkin_delay_setting_ms = 30
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lf13:16
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#30, r0
	bne	.Lf14:16
	jsr	@_scb_menu_inc:24	; stock inc -> 40 ms
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#40, r0
	bne	.Lf15:16

	; FIXED format and EX0709 read delegate to stock.
	mov.l	#fmt_buf, er3
	jsr	@_scb_menu_format_value:24
	mov.b	@stub_stock_fmt_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lf16:16
	jsr	@_scb_cat_ex_read:24
	mov.b	@stub_stock_exr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lf17:16

	; 6. Scroll down from 40ms -> 30ms -> AUTO 21d (0x85) with safe 200 ms fallback!
	jsr	@_scb_menu_dec:24	; 30 ms
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#30, r0
	bne	.Lf18:16
	jsr	@_scb_menu_dec:24	; AUTO 21d + 200 ms
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lf19:16
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#200, r0
	bne	.Lf20:16

	; 7. CAT EX0709 write: valid FIXED (0500), valid AUTO (0021), invalid (0005, 0035, 3010).
	set4	cat_cmd_param_0, '0', '5', '0', '0'
	jsr	@_scb_cat_ex_write:24
	bcc	.Lf21:16
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lf22:16
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#500, r0
	bne	.Lf23:16

	set4	cat_cmd_param_0, '0', '0', '2', '1'
	jsr	@_scb_cat_ex_write:24
	bcc	.Lf24:16
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lf25:16
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#500, r0		; preserved valid fixed ms!
	bne	.Lf26:16
	jsr	@_scb_cat_ex_read:24
	mov.l	#cat_cmd_param_0, er1
	mov.l	#exp_ex_0021, er2
	mov.b	#5, r0l
	bsr	memeq:16
	bne	.Lf27:16

	set4	cat_cmd_param_0, '0', '0', '0', '5'
	jsr	@_scb_cat_ex_write:24
	bcs	.Lf28:16
	set4	cat_cmd_param_0, '0', '0', '3', '5'
	jsr	@_scb_cat_ex_write:24
	bcs	.Lf29:16
	set4	cat_cmd_param_0, '3', '0', '1', '0'
	jsr	@_scb_cat_ex_write:24
	bcs	.Lf30:16

	; 8. CAT SD: read (r3l=0) and invalid write (0020) leave AUTO 21d intact and write no FRAM.
	sub.b	r3l, r3l
	jsr	@_scb_cat_cmd_sd:24
	set4	cat_cmd_param_sd, '0', '0', '2', '0'
	mov.b	#4, r3l
	jsr	@_scb_cat_cmd_sd:24
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lf31:16
	mov.b	@stub_fram_writes:24, r0l
	bne	.Lf32:16

	; Valid SD0300; switches to FIXED (0x86), writes FRAM 0x01eb once, and calls stock cat_cmd_sd.
	set4	cat_cmd_param_sd, '0', '3', '0', '0'
	mov.b	#4, r3l
	jsr	@_scb_cat_cmd_sd:24
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lf33:16
	mov.b	@stub_fram_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lf34:16
	mov.w	@stub_fram_last_addr:24, r0
	cmp.w	#0x01eb, r0
	bne	.Lf35:16
	mov.b	@stub_fram_last_byte:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lf36:16

	; 9. [CLAR] reset restores AUTO 8d (0x80) and 200 ms fallback.
	jsr	@_scb_menu_reset_default:24
	mov.b	@menu_cw_qsk_delay:24, r0l
	cmp.b	#0x80, r0l
	bne	.Lf37:16
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#200, r0
	bne	.Lf38:16

	; 10. Sequencer hooks: register/CCR preservation, live paddle timing, floor/cap, veto & recovery.
	mov.l	er7, er6
	jsr	@_scb_tx_poll_hook:24
	bcc	.Lf39:16
	cmp.l	er6, er7
	bne	.Lf39:16
	cmp.l	#0x13572468, er0
	bne	.Lf39:16
	cmp.l	#0x24681357, er1
	bne	.Lf39:16
	cmp.l	#0xaaaaaaaa, er2
	bne	.Lf39:16
	cmp.l	#0x55555555, er3
	bne	.Lf39:16

	putb	io_port2, 0xf7		; DOT contact asserted
	mov.l	er7, er6
	jsr	@_scb_keyer_hook:24
	bne	.Lf40:16
	bcc	.Lf40:16
	cmp.l	er6, er7
	bne	.Lf40:16
	cmp.l	#0x11223344, er0
	bne	.Lf40:16
	cmp.l	#0x55667788, er1
	bne	.Lf40:16
	cmp.l	#0x99aabbcc, er2
	bne	.Lf40:16
	cmp.l	#0xddeeff01, er3
	bne	.Lf40:16

	putb	io_port2, 0xff
	putb	tx_rx_seq_state, 3
	putb	cw_spot_flags, 0x20
	putb	mox_flags, 0x20
	jsr	@_scb_tx_poll_hook:24

	; AUTO 8d scaling
	check_hang 20,  480, 41
	check_hang 30,  320, 42
	check_hang 4,  1500, 43
	; AUTO 4d floor at 45 WPM -> 120 ms
	putb	menu_cw_qsk_delay, 0x81
	check_hang 45,  120, 44
	; AUTO 21d cap at 15 WPM -> 1500 ms
	putb	menu_cw_qsk_delay, 0x85
	check_hang 15, 1500, 45
	; FIXED -> stock 200 ms
	putb	menu_cw_qsk_delay, 0x86
	check_hang 20,  200, 46
	; Back to AUTO 8d, competing TX-Bus (Quick Tune) vetoes until clean RX
	putb	menu_cw_qsk_delay, 0x80
	putb	stub_tx_bus_qt, 1
	jsr	@_scb_tx_poll_hook:24
	putb	stub_tx_bus_qt, 0
	check_hang 20,  200, 47

	; Clean RX clears veto; fast-path idle RX non-paddle keyer start still latches veto
	putb	tx_rx_seq_state, 0
	putb	cw_spot_flags, 0
	putb	mox_flags, 0
	putb	cw_keyer_state, 0
	putb	cw_keyer_ctrl_flags, 0x20
	jsr	@_scb_tx_poll_hook:24
	mov.w	@scb_state:24, r0
	bne	.Lf48:16

	putb	io_port2, 0xff		; paddles released -> enters quiet-RX fast path
	putb	stub_keyer_next_state, 1
	putb	stub_keyer_next_ctrl, 0x01
	jsr	@_scb_keyer_hook:24
	mov.b	@scb_state+1:24, r0l	; veto must be latched
	cmp.b	#1, r0l
	bne	.Lf48:16
	mov.b	@scb_state:24, r0l	; live must stay 0
	bne	.Lf48:16

	sub.b	r0l, r0l
	rts

.Lf1:  fail 1
.Lf3:  fail 3
.Lf4:  fail 4
.Lf5:  fail 5
.Lf6:  fail 6
.Lf7:  fail 7
.Lf12: fail 12
.Lf13: fail 13
.Lf14: fail 14
.Lf15: fail 15
.Lf16: fail 16
.Lf17: fail 17
.Lf18: fail 18
.Lf19: fail 19
.Lf20: fail 20
.Lf21: fail 21
.Lf22: fail 22
.Lf23: fail 23
.Lf24: fail 24
.Lf25: fail 25
.Lf26: fail 26
.Lf27: fail 27
.Lf28: fail 28
.Lf29: fail 29
.Lf30: fail 30
.Lf31: fail 31
.Lf32: fail 32
.Lf33: fail 33
.Lf34: fail 34
.Lf35: fail 35
.Lf36: fail 36
.Lf37: fail 37
.Lf38: fail 38
.Lf39: fail 39
.Lf40: fail 40
.Lf48: fail 48
