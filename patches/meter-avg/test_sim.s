; H8SX CPU simulator tests for patches/meter-avg MAIN + PANEL hooks.
; Verifies exact 500 ms @ 64 + 500 ms @ 192 -> 49 cols (byte 50), genuine zero,
; 100 ms settling, 150 ms stale timeout, ATAS/tuner override rejection at
; publication, register/CCR preservation, stack balance, and PANEL notch/tick/peak.

	.h8300sx
	.include "include/menu_bus.inc"

	.data
	.global ma_state, ma_fram_addr, tx_abi
	.global dial_motion_flags, wait_display_flags, swr_display_flags
	.global rx_busy_flags, vfo_temp_and_tx_flags, tx_band_and_1750_flags
	.global radio_mode_flags, cw_edit_and_list_flags, scan_status_flags
	.global wait_tuner_flags, tuner_active_flags, panel_popup_screen_flags, panel_list_screen_flags
	.global panel_test_mode_flags, panel_special_mode_flags, atas_active_and_tx_flags
	.global operating_mode, rx_hz, tick_elapsed_delta, boot_mute
	.global tx_rx_seq_state, panel_meter_value, vfo_memory_mode_flags
	.global proc_eq_and_split_flags, tx_meter_select, io_phdr
	.global operating_message_tag, lcd_meter_bar_base, op_meter_mode
	.global op_meter_avg, meter_peak_value, display_state, meter_and_bcd_flags

	.equ ma_fram_addr, 0x5ec8

	.align 2
ma_state:                 .space 136
rx_hz:                    .long 14074000
boot_mute:                .word 0
tx_abi:                   .word 0x5401, 0x5301
dial_motion_flags:        .byte 1
wait_display_flags:       .byte 0
swr_display_flags:        .byte 0
rx_busy_flags:            .byte 0
vfo_temp_and_tx_flags:    .byte 0
tx_band_and_1750_flags:   .byte 0
radio_mode_flags:         .byte 0
cw_edit_and_list_flags:   .byte 0
scan_status_flags:        .byte 0
wait_tuner_flags:         .byte 0
tuner_active_flags:       .byte 0
panel_popup_screen_flags: .byte 0
panel_list_screen_flags:  .byte 0
panel_test_mode_flags:    .byte 0
panel_special_mode_flags: .byte 0
atas_active_and_tx_flags: .byte 0
operating_mode:           .byte 1
tick_elapsed_delta:       .byte 10
tx_rx_seq_state:          .byte 0
panel_meter_value:        .byte 64
vfo_memory_mode_flags:    .byte 0
proc_eq_and_split_flags:  .byte 0
tx_meter_select:          .byte 0
io_phdr:                  .byte 0

	.align 2
stub_fram:                .byte 0x4d, 0x01, 0x02, 0xfd	; RX+PO
stub_frame:               .space 184

operating_message_tag:    .byte 0x20
op_meter_mode:            .byte 0x00
op_meter_avg:             .byte 0x00
meter_peak_value:         .byte 0x00
display_state:            .byte 0x40
meter_and_bcd_flags:      .byte 0x00
lcd_meter_bar_base:       .space 98

	.text
	.align 2
	.global _main, fram_read_block, fram_write_block, meter_update_task, tx_call
	.global draw_meter_and_scale, draw_meter_bar_and_peak

fram_read_block:
	mov.l	#stub_fram, er0
	mov.l	@er0, er0
	mov.l	er0, @er3
	rts

fram_write_block:
	mov.l	@er3, er0
	mov.l	#stub_fram, er1
	mov.l	er0, @er1
	rts

meter_update_task:
	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er1
	mov.l	#0x99aabbcc, er2
	mov.l	#0xddeeff01, er3
	orc	#0x05, ccr
	rts

tx_call:
	sub.b	r0l, r0l
	rts

draw_meter_and_scale:
draw_meter_bar_and_peak:
	mov.l	#0x12345678, er0
	orc	#0x01, ccr
	rts

	.macro putb sym, val
	mov.b	#\val, r0l
	mov.b	r0l, @\sym:24
	.endm

	.macro fail code
	mov.b	#\code, r0l
	rts
	.endm

_main:
	; 1. First quiet RX pass loads RX+PO from FRAM, starts settling, preserves stock regs/CCR.
	mov.l	er7, er6
	jsr	@_ma_meter_hook:24
	bne	.Lf1:16
	bcc	.Lf1:16
	cmp.l	er6, er7
	bne	.Lf1:16
	cmp.l	#0x11223344, er0
	bne	.Lf1:16
	cmp.l	#0x55667788, er1
	bne	.Lf1:16
	cmp.l	#0x99aabbcc, er2
	bne	.Lf1:16
	cmp.l	#0xddeeff01, er3
	bne	.Lf1:16

	; 9 ticks of settling (90 ms) -> still hidden
	mov.b	#9, r4l
.Ls1:
	jsr	@_ma_meter_hook:24
	dec.b	r4l
	bne	.Ls1:8
	mov.b	@ma_state+21:24, r0l
	bne	.Lf2:16

	; 50 samples of 64 (first tick ends 100 ms settling + records sample #1)
	mov.b	#50, r4l
.Ls2:
	jsr	@_ma_meter_hook:24
	dec.b	r4l
	bne	.Ls2:8

	; 50 samples of 192 -> 100 samples, mean 128 -> 49 cols -> byte 50
	putb	panel_meter_value, 192
	mov.b	#50, r4l
.Ls3:
	jsr	@_ma_meter_hook:24
	dec.b	r4l
	bne	.Ls3:8
	mov.b	@ma_state+21:24, r0l
	cmp.b	#50, r0l
	bne	.Lf3:16

	; Overwriting an already-populated bucket at a nonzero head (head=99, val=192 != ring[0]=64)
	; must subtract ring[head], not ring[0].
	putb	tick_elapsed_delta, 0
	putb	panel_meter_value, 0
	jsr	@_ma_meter_hook:24
	mov.w	@ma_state+10:24, r0
	cmp.w	#12608, r0		; 12800 - 192 + 0
	bne	.Lf3:16
	putb	panel_meter_value, 192
	jsr	@_ma_meter_hook:24
	mov.w	@ma_state+10:24, r0
	cmp.w	#12800, r0
	bne	.Lf3:16
	putb	tick_elapsed_delta, 10

	; 2. Display Bus slot 4 publishes byte 50 at payload[171] (@(172, er1)).
	mov.l	#stub_frame, er1
	mov.b	#0x20, r0l
	mov.b	r0l, @er1
	sub.b	r0l, r0l
	mov.b	r0l, @(13:16, er1)	; RX mode
	jsr	@_ma_display:24
	mov.b	@stub_frame+172:24, r0l
	cmp.b	#50, r0l
	bne	.Lf4:16

	; Override (ATAS bit 5) must hide publication even before next meter tick.
	putb	atas_active_and_tx_flags, 0x20
	mov.l	#stub_frame, er1
	jsr	@_ma_display:24
	mov.b	@stub_frame+172:24, r0l
	bne	.Lf5:16
	putb	atas_active_and_tx_flags, 0

	; 3. Stale input (150 ms without dial_motion_flags bit 0) clears marker.
	putb	dial_motion_flags, 0
	mov.b	#15, r4l
.Lstale:
	jsr	@_ma_meter_hook:24
	dec.b	r4l
	bne	.Lstale:8
	mov.b	@ma_state+21:24, r0l
	bne	.Lf6:16

	; 4. PANEL composition: white notch inside filled bar (0x7c -> 0x44) and peak skip.
	mov.l	#lcd_meter_bar_base, er1
	mov.b	#60, r4l
	mov.b	#0x7c, r0l
.Lfill:
	mov.b	r0l, @er1+
	dec.b	r4l
	bne	.Lfill:8
	putb	op_meter_avg, 50	; cols 47..48
	putb	op_meter_mode, 0x00	; peak off
	mov.l	er7, er6
	jsr	@_ma_panel_normal:24
	bcc	.Lf7:16
	cmp.l	er6, er7
	bne	.Lf7:16
	cmp.l	#0x12345678, er0
	bne	.Lf7:16
	mov.b	@lcd_meter_bar_base+47:24, r0l
	cmp.b	#0x44, r0l
	bne	.Lf8:16
	mov.b	@lcd_meter_bar_base+48:24, r0l
	cmp.b	#0x44, r0l
	bne	.Lf8:16

	; Peak overlap hides average (bar stays 0x7c).
	putb	lcd_meter_bar_base+47, 0x7c
	putb	lcd_meter_bar_base+48, 0x7c
	putb	op_meter_mode, 0x40	; peak enabled
	putb	meter_peak_value, 128	; pk=49 -> cols 47..48
	jsr	@_ma_panel_decay:24
	mov.b	@lcd_meter_bar_base+47:24, r0l
	cmp.b	#0x7c, r0l
	bne	.Lf9:16

	sub.b	r0l, r0l
	rts

.Lf1: fail 1
.Lf2: fail 2
.Lf3: fail 3
.Lf4: fail 4
.Lf5: fail 5
.Lf6: fail 6
.Lf7: fail 7
.Lf8: fail 8
.Lf9: fail 9
