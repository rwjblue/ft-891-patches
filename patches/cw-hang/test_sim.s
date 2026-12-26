; H8SX CPU simulator tests for patches/cw-hang (CW Auto Hang Delay).
; Exercises production entry.s hooks, register/CCR preservation, stack balance,
; speed scaling (4/6/7/12/20/30/60 WPM + out-of-range), FRAM load/fallback,
; busy write rejection, veto persistence, TX-Bus probe, and Menu Bus ABI 1.

	.h8300sx
	.include "include/menu_bus.inc"

	.data
	.global ch_state, ch_fram_addr
	.global wait_display_flags, mox_flags, cw_spot_flags
	.global vfo_temp_and_tx_flags, tx_band_and_1750_flags
	.global cw_breakin_timer_flags, cw_keyer_ctrl_flags, cw_paddle_state_flags
	.global wait_tuner_flags, cw_mem_play_rec_flags, cat_control_flags
	.global dvs_status_flags, key_dial_action_flags, atas_active_and_tx_flags
	.global operating_mode, cw_bkin_and_apf_flags, tx_rx_seq_state
	.global cw_keying_state, cw_breakin_state, cw_keyer_state
	.global cw_text_play_state, cw_paddle_play_state, cw_paddle_rec_state
	.global active_cw_speed_wpm, proc_eq_and_split_flags, vox_and_keyer_flags
	.global menu_cw_keyer_type, menu_cw_weight_bkin_disp, menu_cw_data_rtty_ssb_ptt
	.global io_phdr, io_port2, tx_abi

	.equ ch_fram_addr, 0x5ec4

ch_state:                  .space 8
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
menu_cw_keyer_type:        .byte 0x30
menu_cw_weight_bkin_disp:  .byte 0
menu_cw_data_rtty_ssb_ptt: .byte 0
io_phdr:                   .byte 0
io_port2:                  .byte 0xff

	.align 2
tx_abi:                    .word 0x5401, 0x5301
stub_tx_bus_qt:            .byte 0
stub_tx_bus_sw:            .byte 0
stub_fram:                 .byte 0xff, 0xff, 0xff, 0xff
stub_fram_writes:          .byte 0
stub_stock_delay:          .word 300
stub_keyer_next_state:     .byte 1
stub_keyer_next_ctrl:      .byte 0x01
stub_keyer_clears_mem:     .byte 0
stub_keyer_calls:          .byte 0
stub_poll_calls:           .byte 0

	.text
	.align 2
	.global _main, fram_read_block, fram_write_block
	.global cw_get_bkin_delay, cw_paddle_keyer_task, tx_poll_tx_req, tx_call

fram_read_block:
	mov.l	#stub_fram, er0
	mov.l	@er0, er0
	mov.l	er0, @er3
	rts

fram_write_block:
	mov.l	@er3, er0
	mov.l	#stub_fram, er1
	mov.l	er0, @er1
	mov.b	@stub_fram_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_fram_writes:24
	rts

cw_get_bkin_delay:
	mov.w	@stub_stock_delay:24, r0
	rts

cw_paddle_keyer_task:
	mov.b	@stub_keyer_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_keyer_calls:24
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
	orc	#0x05, ccr		; Z=1, C=1
	rts

tx_poll_tx_req:
	mov.b	@stub_poll_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_poll_calls:24
	mov.l	#0x13572468, er0
	mov.l	#0x24681357, er1
	mov.l	#0xaaaaaaaa, er2
	mov.l	#0x55555555, er3
	orc	#0x01, ccr		; C=1
	rts

tx_call:
	cmp.w	#0x0100, r0
	beq	.Ltxc_qt:8
	mov.b	@stub_tx_bus_sw:24, r0l
	rts
.Ltxc_qt:
	mov.b	@stub_tx_bus_qt:24, r0l
	rts

	.macro putb sym, val
	mov.b	#\val, r0l
	mov.b	r0l, @\sym:24
	.endm

	.macro fail code
	mov.b	#\code, r0l
	rts
	.endm

	.macro check_hang wpm, want, errcode
	putb	active_cw_speed_wpm, \wpm
	jsr	@_ch_hang_hook:24
	cmp.w	#\want, r0
	beq	.Lok_\@:8
	fail	\errcode
.Lok_\@:
	.endm

_main:
	; 1. First quiet RX pass loads erased FRAM -> defaults to FIXED (0) and preserves stock regs/CCR.
	mov.l	er7, er6
	jsr	@_ch_tx_poll_hook:24
	bcc	.Lf1:16
	cmp.l	er6, er7
	bne	.Lf1:16
	cmp.l	#0x13572468, er0
	bne	.Lf1:16
	cmp.l	#0x24681357, er1
	bne	.Lf1:16
	cmp.l	#0xaaaaaaaa, er2
	bne	.Lf1:16
	cmp.l	#0x55555555, er3
	bne	.Lf1:16

	mov.b	#MB_OP_GET, r0l
	jsr	@cw_hang_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lf2:16

	; 2. Enable AUTO via Menu Bus SET + COMMIT on clean RX.
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h
	jsr	@cw_hang_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lf3:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@cw_hang_menu_ops:24
	mov.b	@stub_fram_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lf4:16
	mov.l	@stub_fram:24, er0
	cmp.l	#0x480101fe, er0
	bne	.Lf5:16

	; 3. Live paddle start qualifies and preserves stock keyer outputs/CCR.
	putb	io_port2, 0xf7		; DOT contact asserted (bit 3 low)
	mov.l	er7, er6
	jsr	@_ch_keyer_hook:24
	bne	.Lf6:16
	bcc	.Lf6:16
	cmp.l	er6, er7
	bne	.Lf6:16
	cmp.l	#0x11223344, er0
	bne	.Lf6:16
	cmp.l	#0x55667788, er1
	bne	.Lf6:16
	cmp.l	#0x99aabbcc, er2
	bne	.Lf6:16
	cmp.l	#0xddeeff01, er3
	bne	.Lf6:16

	; Enter active TX (state 3), release paddle, test WPM scaling table.
	putb	io_port2, 0xff
	putb	tx_rx_seq_state, 3
	putb	cw_spot_flags, 0x20
	putb	mox_flags, 0x20		; CW own TX req must not veto
	jsr	@_ch_tx_poll_hook:24

	check_hang 4,  1500, 10
	check_hang 6,  1500, 11
	check_hang 7,  1368, 12
	check_hang 12,  800, 13
	check_hang 20,  480, 14
	check_hang 30,  320, 15
	check_hang 60,  160, 16

	; Out-of-range WPM falls back to stock 300 ms.
	check_hang 3,   300, 17
	check_hang 61,  300, 18

	; CW-R (mode 3) also uses AUTO.
	putb	operating_mode, 0x03
	check_hang 20,  480, 19
	putb	operating_mode, 0x02

	; 4. Busy write rejection during TX leaves AUTO intact and writes no FRAM.
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@cw_hang_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lf20:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@cw_hang_menu_ops:24
	mov.b	@stub_fram_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lf21:16

	; 5. Competing TX-Bus (Quick Tune) vetoes episode and persists after clear.
	putb	stub_tx_bus_qt, 1
	jsr	@_ch_tx_poll_hook:24
	putb	stub_tx_bus_qt, 0
	check_hang 20,  300, 22

	; 6. Clean RX resets veto (even with cw_keyer_ctrl_flags bit 5 = 0x20 set).
	putb	tx_rx_seq_state, 0
	putb	cw_spot_flags, 0
	putb	mox_flags, 0
	putb	cw_keyer_state, 0
	putb	cw_keyer_ctrl_flags, 0x20
	jsr	@_ch_tx_poll_hook:24

	; 7. Memory playback interrupted by paddle: pre-call vetoes before stock clears flag.
	putb	cw_mem_play_rec_flags, 0x40
	putb	stub_keyer_clears_mem, 1
	putb	io_port2, 0xf7
	jsr	@_ch_keyer_hook:24
	putb	stub_keyer_clears_mem, 0
	putb	io_port2, 0xff
	putb	tx_rx_seq_state, 3
	putb	cw_spot_flags, 0x20
	check_hang 20,  300, 23

	; Clean RX recovery, then verify PC KEYING ON falls back to stock.
	putb	tx_rx_seq_state, 0
	putb	cw_spot_flags, 0
	putb	cw_keyer_state, 0
	putb	cw_keyer_ctrl_flags, 0
	jsr	@_ch_tx_poll_hook:24
	putb	io_port2, 0xf7
	jsr	@_ch_keyer_hook:24
	putb	io_port2, 0xff
	putb	tx_rx_seq_state, 3
	putb	cw_spot_flags, 0x20
	putb	menu_cw_data_rtty_ssb_ptt, 0x04
	check_hang 20,  300, 24

	sub.b	r0l, r0l
	rts

.Lf1:  fail 1
.Lf2:  fail 2
.Lf3:  fail 3
.Lf4:  fail 4
.Lf5:  fail 5
.Lf6:  fail 6
.Lf20: fail 20
.Lf21: fail 21
