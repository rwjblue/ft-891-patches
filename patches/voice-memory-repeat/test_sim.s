; H8SX CPU simulator test for patches/voice-memory-repeat (entry.s + menu.s).
; Exercises cold-boot safety, Menu 19-18 VMR DELAY (EX1918) FRAM persistence
; & corrupt fallback, stock F-LIST pass-through, soft-key short-release
; one-shot vs long-hold repeat, 3 complete playback->EOF->WAIT_RX->LISTEN cycles
; at 5 s interval, Display Bus slot 5 top-right banner formatting and yield
; guards (RPT TX / RPT 5s / RPT15s / R 4:59 / R 5:00), ATAS bit 6 idle
; vs bit 7 queued, empty-slot error (bit 1), manual PTT handoff without
; clobbering PTT, context drift, indefinite repeat (> 6 plays), and 25 s DSP
; play watchdog.

	.h8300sx
	.section .bss
	.align 4
	.global vmr_ram, vmr_cfg, tx_abi, operating_mode, ssb_mode_option_flags
	.global proc_eq_and_split_flags, rx_hz, panel_enc1_raw, panel_link_flags
	.global dsp_link_flags, panel_test_mode_flags, panel_special_mode_flags
	.global radio_mode_flags, cw_edit_and_list_flags, panel_list_screen_flags
	.global panel_popup_screen_flags, panel_aux_popup_timer, softkey_focus_timer
	.global key_event_flags, tx_rx_seq_state, wait_display_flags, io_phdr
	.global io_port2, mox_flags, cat_control_flags, cw_spot_flags
	.global cw_mem_play_rec_flags, dvs_status_flags, dvs_dsp_ack_flags
	.global dvs_channel_state, keyer_or_dvs_sel_ch, atas_active_and_tx_flags
	.global wait_tuner_flags, scan_status_flags, swr_display_flags
	.global tuner_active_flags, vfo_temp_and_tx_flags, soft_key_assignments
	.global quick_dial_rounding_flags
	.global debounced_key_matrix, rx_busy_flags, apo_and_mem_banner_flags

vmr_ram:                 .space 22
	.align 2
vmr_cfg:                 .space 4
fram_buf:                .space 4
tx_abi:                  .space 4
rx_hz:                   .space 4
debounced_key_matrix:    .space 4
panel_aux_popup_timer:   .space 2
softkey_focus_timer:     .space 2
operating_mode:          .space 1
ssb_mode_option_flags:   .space 1
proc_eq_and_split_flags: .space 1
panel_enc1_raw:          .space 1
panel_link_flags:        .space 1
dsp_link_flags:          .space 1
panel_test_mode_flags:   .space 1
panel_special_mode_flags:.space 1
radio_mode_flags:        .space 1
cw_edit_and_list_flags:  .space 1
panel_list_screen_flags: .space 1
panel_popup_screen_flags:.space 1
key_event_flags:         .space 1
tx_rx_seq_state:         .space 1
wait_display_flags:      .space 1
io_phdr:                 .space 1
io_port2:                .space 1
mox_flags:               .space 1
cat_control_flags:       .space 1
cw_spot_flags:           .space 1
cw_mem_play_rec_flags:   .space 1
dvs_status_flags:        .space 1
dvs_dsp_ack_flags:       .space 1
dvs_channel_state:       .space 1
keyer_or_dvs_sel_ch:     .space 1
atas_active_and_tx_flags:.space 1
wait_tuner_flags:        .space 1
scan_status_flags:       .space 1
swr_display_flags:       .space 1
tuner_active_flags:      .space 1
vfo_temp_and_tx_flags:   .space 1
quick_dial_rounding_flags:.space 1
rx_busy_flags:           .space 1
apo_and_mem_banner_flags:.space 1
soft_key_assignments:    .space 3
op_frame:                .space 184

stub_band_ok:            .space 1
stub_vfo_load_rx_calls:  .space 1
stub_func_id:            .space 1
stub_tx_bus_busy:        .space 1
stub_reply_bits:         .space 1
stub_play_calls:         .space 1
stub_last_play_ch:       .space 1
stub_stop_calls:         .space 1
stub_oneshot_calls:      .space 1
stub_last_oneshot_ch:    .space 1
stub_confirm_beeps:      .space 1
stub_error_beeps:        .space 1
stub_click_beeps:        .space 1
stub_cycles:             .space 1
stub_wait:               .space 2

	.section .text
	.align 2
	.global _main, tx_call, dsp_rx_dvs_reply_handler, dvs_channel_play_or_toggle
	.global dvs_stop_and_clear, tx_band_check_update, vfo_load_rx
	.global memory_keyer_or_dvs_play_action
	.global beep_long_hold_confirm, beep_error_tone, beep_key_click
	.global fram_read_block, fram_write_block

fram_read_block:
	mov.b	@fram_buf:24, r0l
	mov.b	r0l, @er3
	mov.b	@fram_buf+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	mov.b	@fram_buf+2:24, r0l
	mov.b	r0l, @(2:16, er3)
	mov.b	@fram_buf+3:24, r0l
	mov.b	r0l, @(3:16, er3)
	rts

fram_write_block:
	mov.b	@er3, r0l
	mov.b	r0l, @fram_buf:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @fram_buf+1:24
	mov.b	@(2:16, er3), r0l
	mov.b	r0l, @fram_buf+2:24
	mov.b	@(3:16, er3), r0l
	mov.b	r0l, @fram_buf+3:24
	rts

tx_call:
	mov.b	@stub_tx_bus_busy:24, r0l
	rts

dsp_rx_dvs_reply_handler:
	mov.b	@stub_reply_bits:24, r0l
	mov.b	@dvs_dsp_ack_flags:24, r0h
	or.b	r0l, r0h
	mov.b	r0h, @dvs_dsp_ack_flags:24
	rts

dvs_channel_play_or_toggle:
	mov.b	r0l, @stub_last_play_ch:24
	mov.b	@stub_play_calls:24, r0h
	inc.b	r0h
	mov.b	r0h, @stub_play_calls:24
	add.b	#6, r0l
	mov.b	r0l, @dvs_channel_state:24
	mov.b	@dvs_dsp_ack_flags:24, r0l
	or.b	#0xa0, r0l
	mov.b	r0l, @dvs_dsp_ack_flags:24
	bset	#4, @mox_flags:24
	rts

dvs_stop_and_clear:
	mov.b	@stub_stop_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stop_calls:24
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_channel_state:24
	mov.b	r0l, @dvs_dsp_ack_flags:24
	bclr	#4, @mox_flags:24
	rts

tx_band_check_update:
	mov.b	@stub_band_ok:24, r0l
	beq	.Lband_no:8
	ldc	#1, ccr
	rts
.Lband_no:
	ldc	#0, ccr
	rts

vfo_load_rx:
	mov.b	@stub_vfo_load_rx_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_vfo_load_rx_calls:24
	rts

memory_keyer_or_dvs_play_action:
	mov.b	r0l, @stub_last_oneshot_ch:24
	mov.b	@stub_oneshot_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_oneshot_calls:24
	rts

beep_long_hold_confirm:
	mov.b	@stub_confirm_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_confirm_beeps:24
	rts

beep_error_tone:
	mov.b	@stub_error_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_error_beeps:24
	rts

beep_key_click:
	mov.b	@stub_click_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_click_beeps:24
	rts

; Helper: setup idle SSB USB radio with Menu 19-18 = 5s (preset 4), Menu 19-19 = INF (0)
setup_idle:
	mov.l	#0xffffffff, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0401, r0		; MB_OP_SET (1), preset 4 (5s)
	jsr	@_vmr_delay_menu_ops:24
	mov.b	#0, r0l
	jsr	@_vmr_lifecycle:24	; INIT
	mov.b	#1, r0l
	mov.b	r0l, @operating_mode:24
	mov.b	r0l, @stub_band_ok:24
	mov.b	#2, r0l
	mov.b	r0l, @ssb_mode_option_flags:24
	mov.l	#14250000, er0
	mov.l	er0, @rx_hz:24
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_link_flags:24
	mov.b	r0l, @dsp_link_flags:24
	mov.b	#0xff, r0l
	mov.b	r0l, @io_port2:24
	sub.b	r0l, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	r0l, @panel_enc1_raw:24
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @io_phdr:24
	mov.b	r0l, @mox_flags:24
	mov.b	r0l, @dvs_status_flags:24
	mov.b	r0l, @dvs_dsp_ack_flags:24
	mov.b	r0l, @dvs_channel_state:24
	mov.b	r0l, @atas_active_and_tx_flags:24
	mov.b	r0l, @tuner_active_flags:24
	mov.b	r0l, @vfo_temp_and_tx_flags:24
	mov.b	r0l, @quick_dial_rounding_flags:24
	mov.b	r0l, @rx_busy_flags:24
	mov.b	r0l, @apo_and_mem_banner_flags:24
	mov.b	r0l, @soft_key_assignments:24
	mov.b	r0l, @soft_key_assignments+1:24
	mov.b	r0l, @soft_key_assignments+2:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @stub_play_calls:24
	mov.b	r0l, @stub_stop_calls:24
	mov.b	r0l, @stub_oneshot_calls:24
	mov.b	r0l, @stub_confirm_beeps:24
	mov.b	r0l, @stub_error_beeps:24
	mov.b	r0l, @stub_click_beeps:24
	mov.b	r0l, @stub_tx_bus_busy:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	rts

; Helper: initialize op_frame with opcode=0x20, payload[7]=r0l, payload[162..167]=spaces
reset_frame:
	mov.l	#op_frame, er1
	mov.b	#0x20, r0h
	mov.b	r0h, @er1
	mov.b	r0l, @(8:16, er1)
	mov.b	#' ', r0l
	mov.b	r0l, @(163:16, er1)
	mov.b	r0l, @(164:16, er1)
	mov.b	r0l, @(165:16, er1)
	mov.b	r0l, @(166:16, er1)
	mov.b	r0l, @(167:16, er1)
	mov.b	r0l, @(168:16, er1)
	rts

_main:
	mov.l	er7, er6
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5

	; 1. Cold boot idle -> Display Bus callback leaves frame untouched
	jsr	@setup_idle:24
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+8:24), r0l
	bne	.Lfail:16
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16

	; 2. F-LIST stays 100% stock: MULTI and A inside F-LIST pass straight through
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#26, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0000, r0		; MULTI press in F-LIST -> pass through
	jsr	@_vmr_modal_key:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.w	#0x0200, r0		; MULTI long-hold in F-LIST -> pass through
	jsr	@_vmr_modal_key:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.w	#0x0002, r0		; A press in F-LIST -> pass through (keep stock assign)
	jsr	@_vmr_modal_key:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	; 3. Long hold on soft key B (key=3) assigned to CH3 (func 27) with idle ATAS bit 6
	;    and stale wait_tuner_flags bit 6 (0x40) starts repeat cleanly
	mov.b	#0x40, r0l
	mov.b	r0l, @atas_active_and_tx_flags:24
	mov.b	r0l, @wait_tuner_flags:24
	mov.b	#27, r0l
	mov.b	r0l, @soft_key_assignments+1:24
	mov.w	#0x0003, r0		; key=3 (B), phase=0 (press)
	jsr	@_vmr_modal_key:24
	mov.w	#0x0203, r0		; key=3 (B), phase=2 (long hold)
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_play_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_last_play_ch:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	@stub_confirm_beeps:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; Check TX banner: replaces stock PLAY (bit 2 set, bit 4 clear) with "RPT TX"
	mov.b	#0x04, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+8:24), r0l
	and.b	#0x14, r0l
	cmp.b	#0x04, r0l
	bne	.Lfail:16
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#'R', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+164:24), r0l
	cmp.b	#'P', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+165:24), r0l
	cmp.b	#'T', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'T', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'X', r0l
	bne	.Lfail:16

	; Yield check: TOT blink-off (rx_busy_flags bit 2) leaves frame untouched
	mov.b	#0x04, r0l
	mov.b	r0l, @rx_busy_flags:24
	mov.b	#0x04, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @rx_busy_flags:24

	; Yield check: APO blink-off (apo_and_mem_banner_flags bit 6) leaves frame untouched
	mov.b	#0x40, r0l
	mov.b	r0l, @apo_and_mem_banner_flags:24
	mov.b	#0x04, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @apo_and_mem_banner_flags:24

	; Run 2 full cycles (confirm TX -> DSP EOF -> WAIT_RX -> 5 s LISTEN -> retrigger)
	mov.b	#2, r0l
	mov.b	r0l, @stub_cycles:24
.Lcycle_loop:
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; REQ_START -> PLAYING
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#2, r0l
	bne	.Lfail:16

	; Deliver DSP 0xC7 normal EOF (bit 0) via wrapper hook
	mov.b	#0x01, r0l
	mov.b	r0l, @stub_reply_bits:24
	jsr	@_vmr_dvs_reply_hook:24
	; Stock mode_change_task clears DVS flags before next tick
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_dsp_ack_flags:24
	mov.b	r0l, @dvs_channel_state:24
	bclr	#4, @mox_flags:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; PLAYING -> WAIT_RX
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#3, r0l
	bne	.Lfail:16

	; RX restored -> enters LISTEN with 5 s
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#4, r0l
	bne	.Lfail:16

	; Check LISTEN banner: "RPT 5s" (bit 2 set, bit 4 clear)
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+8:24), r0l
	and.b	#0x14, r0l
	cmp.b	#0x04, r0l
	bne	.Lfail:16
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#'R', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+164:24), r0l
	cmp.b	#'P', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+165:24), r0l
	cmp.b	#'T', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'5', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'s', r0l
	bne	.Lfail:16

	; Check LISTEN yield on foreign top-right bit 2
	mov.b	#0x04, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16

	; Check 2-digit ("RPT15s") and m:ss ("R 4:59", "R 5:00") formatting, then restore 5
	mov.w	#15, r0
	mov.w	r0, @(vmr_ram+16:24)
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#'1', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'5', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'s', r0l
	bne	.Lfail:16

	mov.w	#299, r0
	mov.w	r0, @(vmr_ram+16:24)
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#'R', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+164:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+165:24), r0l
	cmp.b	#'4', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#':', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'5', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'9', r0l
	bne	.Lfail:16

	mov.w	#300, r0
	mov.w	r0, @(vmr_ram+16:24)
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+165:24), r0l
	cmp.b	#'5', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#':', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'0', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'0', r0l
	bne	.Lfail:16

	mov.w	#5, r0
	mov.w	r0, @(vmr_ram+16:24)

	; Step 500 ticks (5.00 s) -> triggers next cycle
	mov.w	#500, r0
	mov.w	r0, @stub_wait:24
.Llisten_wait:
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.w	@stub_wait:24, r0
	dec.w	#1, r0
	mov.w	r0, @stub_wait:24
	bne	.Llisten_wait:16
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_cycles:24, r0l
	dec.b	r0l
	mov.b	r0l, @stub_cycles:24
	bne	.Lcycle_loop:16

	; Total 3 starts (initial + 2 repeats)
	mov.b	@stub_play_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16

	; 4. Mic PTT during REQ_START cancels and stops DVS without clearing PTT
	bclr	#7, @io_port2:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16
	mov.b	@stub_stop_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	btst	#7, @io_port2:24
	bne	.Lfail:16

	; 5. Empty slot (bit 1) aborts cleanly
	jsr	@setup_idle:24
	mov.b	#25, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	#0x02, r0l
	mov.b	r0l, @stub_reply_bits:24
	jsr	@_vmr_dvs_reply_hook:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16

	; 5b. Soft key A (key=2) assigned to CH4 (func 28): short=one-shot, long=repeat, tap A=stop
	jsr	@setup_idle:24
	mov.b	#28, r0l		; CH4
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0002, r0		; key=2 (A), phase=0 (press)
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	#0x0102, r0		; key=2 (A), phase=1 (short release -> one-shot)
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_oneshot_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_last_oneshot_ch:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	; Long hold A -> arms repeat on CH4
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0		; key=2 (A), phase=2 (long hold)
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	; Tap A again -> cancels and consumes without firing one-shot
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16
	mov.b	@stub_oneshot_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 5c. Indefinite repeat (19-19 = INF): verify 11 consecutive repeats (12 plays)
	;     continue cleanly using Menu 19-18 = 1s (preset 0), then cancel.
	jsr	@setup_idle:24
	mov.w	#0x0001, r0		; MB_OP_SET (1), preset 0 (1s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.b	#25, r0l		; CH1 on A
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+12:24), r0l	; repeats_remaining == 0xff (INF)
	cmp.b	#0xff, r0l
	bne	.Lfail:16
	mov.b	#11, r0l
	mov.b	r0l, @stub_cycles:24
.Linf_loop:
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	#0x01, r0l
	mov.b	r0l, @stub_reply_bits:24
	jsr	@_vmr_dvs_reply_hook:24
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_dsp_ack_flags:24
	mov.b	r0l, @dvs_channel_state:24
	bclr	#4, @mox_flags:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; -> WAIT_RX
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; -> LISTEN (1 s)
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.w	#100, r0
	mov.w	r0, @stub_wait:24
.Linf_wait:
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.w	@stub_wait:24, r0
	dec.w	#1, r0
	mov.w	r0, @stub_wait:24
	bne	.Linf_wait:16
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l			; re-triggered REQ_START
	bne	.Lfail:16
	mov.b	@stub_cycles:24, r0l
	dec.b	r0l
	mov.b	r0l, @stub_cycles:24
	bne	.Linf_loop:16
	; Confirmed 12 plays (initial + 11 repeats) and still armed!
	mov.b	@stub_play_calls:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail:16
	; Operator tap on A cancels cleanly
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16

	; 5c1. Finite repeat count (19-19 = 2 repeats -> 3 plays total, auto-disarms cleanly)
	jsr	@setup_idle:24
	mov.w	#0x0001, r0		; 19-18 = 1s (0)
	jsr	@_vmr_delay_menu_ops:24
	mov.w	#0x0201, r0		; 19-19 = 2 repeats
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	#25, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+12:24), r0l
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	#2, r0l
	mov.b	r0l, @stub_cycles:24
.Lfin_loop:
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	#0x01, r0l
	mov.b	r0l, @stub_reply_bits:24
	jsr	@_vmr_dvs_reply_hook:24
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_dsp_ack_flags:24
	mov.b	r0l, @dvs_channel_state:24
	bclr	#4, @mox_flags:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; -> WAIT_RX
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; -> LISTEN (1 s)
	mov.w	#100, r0
	mov.w	r0, @stub_wait:24
.Lfin_wait:
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.w	@stub_wait:24, r0
	dec.w	#1, r0
	mov.w	r0, @stub_wait:24
	bne	.Lfin_wait:16
	mov.b	@stub_cycles:24, r0l
	dec.b	r0l
	mov.b	r0l, @stub_cycles:24
	bne	.Lfin_loop:16
	; On 3rd play (repeats_remaining == 0): EOF + RX recovery -> auto-IDLE!
	mov.b	@stub_play_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	#0x01, r0l
	mov.b	r0l, @stub_reply_bits:24
	jsr	@_vmr_dvs_reply_hook:24
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_dsp_ack_flags:24
	mov.b	r0l, @dvs_channel_state:24
	bclr	#4, @mox_flags:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; -> WAIT_RX
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @io_phdr:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; repeats_remaining==0 -> IDLE!
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16

	; 5c2. Menu 19-18/19-19 v2 FRAM persistence (6s/7s/9s + 5m/5 repeats),
	;      v1->v2 cold-boot migration, out-of-range rejection, and corrupt fallback
	mov.l	#0xffffffff, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0		; MB_OP_GET 19-18 on erased FRAM -> default 4 (5s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.w	#0x0000, r0		; MB_OP_GET 19-19 on erased FRAM -> default 0 (INF)
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.w	#0x1301, r0		; out-of-range delay SET (19) rejected -> stays 4
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.w	#0x0b01, r0		; out-of-range repeats SET (11) rejected -> stays 0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	; Verify new 6s (5), 7s (6), 9s (8) presets resolve exact seconds
	mov.w	#0x0501, r0		; SET delay 5 (6s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#6, r0
	bne	.Lfail:16
	mov.w	#0x0601, r0		; SET delay 6 (7s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#6, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#7, r0
	bne	.Lfail:16
	mov.w	#0x0801, r0		; SET delay 8 (9s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#8, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#9, r0
	bne	.Lfail:16
	; Persist 5m (18) + 5 repeats -> v2 FRAM ('W', 18, 5, ~(0x57 ^ 18 ^ 5) = 0xbf)
	mov.w	#0x1201, r0		; SET delay 18 (5m = 300s)
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#18, r0l
	bne	.Lfail:16
	mov.w	#0x0501, r0		; SET repeats 5
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.w	#0x0002, r0		; COMMIT -> writes 'W', 0x12, 0x05, 0xbf to fram_buf
	jsr	@_vmr_repeats_menu_ops:24
	mov.b	@fram_buf:24, r0l
	cmp.b	#'W', r0l
	bne	.Lfail:16
	mov.b	@fram_buf+1:24, r0l
	cmp.b	#18, r0l
	bne	.Lfail:16
	mov.b	@fram_buf+2:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@fram_buf+3:24, r0l
	cmp.b	#0xbf, r0l
	bne	.Lfail:16
	; Clear RAM cache -> cold-boot reload restores delay=18 (300 s) & repeats=5
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#18, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#300, r0
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	; Legacy v1 migration: 5s (idx 4, rep 2 -> 0x24/~0x24=0xdb) -> v2 idx 4 (5s), rep 2
	mov.l	#0x560124db, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#5, r0
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#2, r0l
	bne	.Lfail:16
	; Legacy v1 migration: 8s (idx 5, rep 3 -> 0x35/~0x35=0xca) -> v2 idx 7 (8s), rep 3
	mov.l	#0x560135ca, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#7, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#8, r0
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#3, r0l
	bne	.Lfail:16
	; Legacy v1 migration: 10s (idx 6, rep 4 -> 0x46/~0x46=0xb9) -> v2 idx 9 (10s), rep 4
	mov.l	#0x560146b9, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#9, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#10, r0
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	; Legacy v1 migration: 5m (idx 15, rep 5 -> 0x5f/~0x5f=0xa0) -> v2 idx 18 (300s), rep 5
	mov.l	#0x56015fa0, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#18, r0l
	bne	.Lfail:16
	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#300, r0
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	; Corrupt v2 FRAM checksum -> cold-boot reload falls back to defaults (5s, INF)
	mov.l	#0x57120500, er0
	mov.l	er0, @fram_buf:24
	sub.l	er0, er0
	mov.l	er0, @vmr_cfg:24
	mov.w	#0x0000, r0
	jsr	@_vmr_delay_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.w	#0x0000, r0
	jsr	@_vmr_repeats_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail:16

	; 5d. Debounced key matrix: holding arming key stays armed; another key cancels on tick
	jsr	@setup_idle:24
	mov.b	#25, r0l		; CH1 on A
	mov.b	r0l, @soft_key_assignments:24
	mov.b	#0x04, r0l		; A held down
	mov.b	r0l, @debounced_key_matrix:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; still held -> must stay REQ_START
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	sub.b	r0l, r0l		; release A
	mov.b	r0l, @debounced_key_matrix:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; arm_hold_mask cleared, still REQ_START
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#0x08, r0l		; press B (simulating slot-3 consumption during TX)
	mov.b	r0l, @debounced_key_matrix:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24	; must abort immediately!
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16
	mov.b	@stub_stop_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 5e. Out-of-band reject still restores SPLIT RX via vfo_load_rx
	jsr	@setup_idle:24
	sub.b	r0l, r0l
	mov.b	r0l, @stub_band_ok:24
	mov.b	r0l, @stub_vfo_load_rx_calls:24
	mov.b	#25, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+2:24), r0l	; must stay IDLE
	bne	.Lfail:16
	mov.b	@stub_vfo_load_rx_calls:24, r0l
	cmp.b	#1, r0l			; restored RX VFO even on OOB reject
	bne	.Lfail:16

	; 5f. PB OFF long-hold refusal: zero TX, error beep, brief "PB OFF" banner,
	;     yield to foreign top-right bit 2, auto-expiry, and MULTI/PB-ON clear
	jsr	@setup_idle:24
	sub.b	r0l, r0l
	mov.b	r0l, @ssb_mode_option_flags:24	; PB OFF
	mov.b	#25, r0l			; CH1 on A
	mov.b	r0l, @soft_key_assignments:24
	mov.b	#0x04, r0l			; A held down
	mov.b	r0l, @debounced_key_matrix:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0			; long-hold refused (PB OFF)
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+2:24), r0l		; must stay IDLE
	bne	.Lfail:16
	mov.b	@stub_play_calls:24, r0l	; zero DVS start calls
	bne	.Lfail:16
	mov.b	@stub_error_beeps:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+21:24), r0l		; notice_ticks == 150
	cmp.b	#150, r0l
	bne	.Lfail:16
	; Still holding A on next tick must NOT clear notice prematurely
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+21:24), r0l
	cmp.b	#149, r0l
	bne	.Lfail:16
	; Release A -> banner renders "PB OFF" (bit 2 set, bit 4 clear)
	sub.b	r0l, r0l
	mov.b	r0l, @debounced_key_matrix:24
	mov.w	#0x0502, r0			; final release
	jsr	@_vmr_modal_key:24
	sub.b	r0l, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+8:24), r0l
	and.b	#0x14, r0l
	cmp.b	#0x04, r0l
	bne	.Lfail:16
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#'P', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+164:24), r0l
	cmp.b	#'B', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+165:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+166:24), r0l
	cmp.b	#'O', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+167:24), r0l
	cmp.b	#'F', r0l
	bne	.Lfail:16
	mov.b	@(op_frame+168:24), r0l
	cmp.b	#'F', r0l
	bne	.Lfail:16
	; Yield when top-right bit 2 already set
	mov.b	#0x04, r0l
	jsr	@reset_frame:24
	mov.l	#op_frame, er1
	jsr	@_vmr_display:24
	mov.b	@(op_frame+163:24), r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	; Step remaining 149 ticks -> auto-expires cleanly to 0
	mov.w	#149, r0
	mov.w	r0, @stub_wait:24
.Lpb_exp_wait:
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.w	@stub_wait:24, r0
	dec.w	#1, r0
	mov.w	r0, @stub_wait:24
	bne	.Lpb_exp_wait:16
	mov.b	@(vmr_ram+21:24), r0l
	bne	.Lfail:16
	; Re-trigger PB OFF, then MULTI turn clears immediately
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+21:24), r0l
	cmp.b	#150, r0l
	bne	.Lfail:16
	jsr	@_vmr_turn:24
	mov.b	@(vmr_ram+21:24), r0l
	bne	.Lfail:16
	; SPLIT refusal with PB OFF must NOT show PB OFF banner
	mov.b	#0x10, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+21:24), r0l
	bne	.Lfail:16

	; 5g. FH-2 keypad 1..5 (0x10..0x14): short=one-shot, long=repeat without CH on A/B/C,
	;     byte-2 32-key hold mask, cross-surface cancel (FH-2 <-> A), PB OFF hold,
	;     and pass-throughs (direct freq, MEM record, CW mode, other FH-2 keys)
	jsr	@setup_idle:24
	; A/B/C left at 0 (TNR) — FH-2 1 (0x10) short tap still triggers CH1 one-shot
	mov.w	#0x0010, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	#0x0110, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_oneshot_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@stub_last_oneshot_ch:24, r0l
	bne	.Lfail:16			; CH1 (0)

	; FH-2 5 (0x14) long-hold arms CH5 (4) with byte-2 bit 4 (0x10) held
	mov.b	#0x10, r0l
	mov.b	r0l, @debounced_key_matrix+2:24
	mov.w	#0x0014, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	#0x0214, r0
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l				; REQ_START
	bne	.Lfail:16
	mov.b	@(vmr_ram+3:24), r0l
	cmp.b	#4, r0l				; CH5
	bne	.Lfail:16
	mov.b	@(vmr_ram+20:24), r0l
	cmp.b	#1, r0l				; arm_hold_active == 1
	bne	.Lfail:16
	; Still holding FH-2 5 on tick -> stays armed (byte-2 hold mask works!)
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	; Release FH-2 5 -> clears arm_hold_active, stays armed
	sub.b	r0l, r0l
	mov.b	r0l, @debounced_key_matrix+2:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@(vmr_ram+20:24), r0l
	bne	.Lfail:16
	; Cross-surface cancel: [A] bound to CH5 (29) cancels FH-2 5 repeat & consumes with click!
	mov.b	#29, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.b	@stub_click_beeps:24, r0l
	mov.b	r0l, @stub_cycles:24
	mov.w	#0x0002, r0			; press A
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l				; consumed!
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16			; IDLE
	mov.b	@stub_oneshot_calls:24, r0l
	cmp.b	#1, r0l				; NO extra one-shot!
	bne	.Lfail:16
	mov.b	@stub_cycles:24, r0h
	inc.b	r0h
	mov.b	@stub_click_beeps:24, r0l
	cmp.b	r0h, r0l			; click beep played
	bne	.Lfail:16

	; Reverse cross-surface cancel: arm on [A]=CH5 (29), tap FH-2 5 (0x14) -> consumes cleanly
	mov.w	#0x0002, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0202, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	#0x0014, r0			; press FH-2 5
	jsr	@_vmr_modal_key:24
	cmp.b	#1, r0l				; consumed!
	bne	.Lfail:16
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16

	; FH-2 PB OFF refusal stays visible while holding FH-2 2 (0x11 -> byte-2 bit 1 = 0x02)
	jsr	@setup_idle:24
	sub.b	r0l, r0l
	mov.b	r0l, @ssb_mode_option_flags:24	; PB OFF
	mov.b	#0x02, r0l
	mov.b	r0l, @debounced_key_matrix+2:24
	mov.w	#0x0011, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0211, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+21:24), r0l
	cmp.b	#150, r0l
	bne	.Lfail:16
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24		; still holding FH-2 2 -> decrements to 149, not cleared
	mov.b	@(vmr_ram+21:24), r0l
	cmp.b	#149, r0l
	bne	.Lfail:16

	; Direct frequency entry (quick_dial_rounding_flags bit 6 = 0x40):
	; FH-2 1 passes through when idle, and aborts repeat if set while armed
	jsr	@setup_idle:24
	mov.b	#0x40, r0l
	mov.b	r0l, @quick_dial_rounding_flags:24
	mov.w	#0x0010, r0
	jsr	@_vmr_modal_key:24
	mov.b	r0l, r0l
	bne	.Lfail:16			; must pass through (0)
	sub.b	r0l, r0l
	mov.b	r0l, @quick_dial_rounding_flags:24
	mov.w	#0x0010, r0
	jsr	@_vmr_modal_key:24
	mov.w	#0x0210, r0
	jsr	@_vmr_modal_key:24
	mov.b	@(vmr_ram+2:24), r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#0x40, r0l
	mov.b	r0l, @quick_dial_rounding_flags:24
	mov.b	#1, r0l
	jsr	@_vmr_lifecycle:24
	mov.b	@(vmr_ram+2:24), r0l
	bne	.Lfail:16			; aborted cleanly

	; MEM recording armed (dvs_status_flags = 0x40), CW mode, and FH-2 MEM (0x15) pass through
	jsr	@setup_idle:24
	mov.b	#0x40, r0l
	mov.b	r0l, @dvs_status_flags:24
	mov.w	#0x0010, r0
	jsr	@_vmr_modal_key:24
	mov.b	r0l, r0l
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_status_flags:24
	mov.b	#2, r0l				; CW-L
	mov.b	r0l, @operating_mode:24
	mov.w	#0x0010, r0
	jsr	@_vmr_modal_key:24
	mov.b	r0l, r0l
	bne	.Lfail:16
	mov.b	#1, r0l				; USB
	mov.b	r0l, @operating_mode:24
	mov.w	#0x0015, r0			; FH-2 MEM
	jsr	@_vmr_modal_key:24
	mov.b	r0l, r0l
	bne	.Lfail:16

	; 6. Check ER4/ER5/SP preservation
	cmp.l	#0x11223344, er4
	bne	.Lfail:16
	cmp.l	#0x55667788, er5
	bne	.Lfail:16
	cmp.l	er6, er7
	bne	.Lfail:16

	sub.l	er0, er0
	rts
.Lfail:
	mov.l	#1, er0
	rts
