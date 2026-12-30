; H8SX CPU simulator tests for patches/vfo-accel (Menu 19-15 VFO ACCEL).
; Verifies Vector A (5,5,10,10), Vector B (10,10,26,26), cat_main_dial_steps
; restoration, non-physical CAT passthrough, >=80 ms idle reset, reversal,
; context change reset, ISR-safe PANEL resync, ambiguous 0x80 & 127 cap,
; Menu Bus GET/SET/COMMIT, FRAM corrupt fallback, and register/CCR/SP preservation.

	.h8300sx
	.include "include/menu_bus.inc"

	.data
	.global va_state, va_fram_addr, tx_abi
	.global boot_link_ready_flags, wait_display_flags, band_step_flags
	.global mox_flags, cw_spot_flags, vfo_temp_and_tx_flags
	.global quick_dial_rounding_flags, radio_mode_flags, cw_edit_and_list_flags
	.global scan_status_flags, wait_tuner_flags, tuner_active_flags
	.global cw_mem_play_rec_flags, panel_popup_screen_flags, panel_list_screen_flags
	.global panel_test_mode_flags, cat_control_flags, dvs_status_flags
	.global panel_special_mode_flags, atas_active_and_tx_flags
	.global vfo_a_record, vfo_b_record, tick_elapsed_delta, tx_rx_seq_state
	.global cat_main_dial_steps, scope_sweep_state, vfo_memory_mode_flags
	.global fast_and_lock_flags, proc_eq_and_split_flags, vfo_band_indices, io_phdr

	.equ va_fram_addr, 0x5ec0

	.align 2
va_state:                 .space 24
tx_abi:                   .word 0x5401, 0x5301
vfo_a_record:             .space 90
vfo_b_record:             .space 90
boot_link_ready_flags:    .byte 0x08
wait_display_flags:       .byte 0
band_step_flags:          .byte 0
mox_flags:                .byte 0
cw_spot_flags:            .byte 0
vfo_temp_and_tx_flags:    .byte 0
quick_dial_rounding_flags:.byte 0
radio_mode_flags:         .byte 0
cw_edit_and_list_flags:   .byte 0
scan_status_flags:        .byte 0
wait_tuner_flags:         .byte 0
tuner_active_flags:       .byte 0
cw_mem_play_rec_flags:    .byte 0
panel_popup_screen_flags: .byte 0
panel_list_screen_flags:  .byte 0
panel_test_mode_flags:    .byte 0
cat_control_flags:        .byte 0
dvs_status_flags:         .byte 0
panel_special_mode_flags: .byte 0
atas_active_and_tx_flags: .byte 0
tick_elapsed_delta:       .byte 0
tx_rx_seq_state:          .byte 0
cat_main_dial_steps:      .byte 0
scope_sweep_state:        .byte 0
vfo_memory_mode_flags:    .byte 0
fast_and_lock_flags:      .byte 0
proc_eq_and_split_flags:  .byte 0
vfo_band_indices:         .byte 0x05
io_phdr:                  .byte 0

	.align 2
stub_fram:                .byte 0x56, 0x01, 0x01, 0xfe	; ON
last_step_seen:           .byte 0
	.byte 0

	.text
	.align 2
	.global _main, fram_read_block, fram_write_block, tx_call
	.global scope_sweep_task, main_dial_handler, vfo_rx_step_by_dial
	.global panel_encoders_sync_baseline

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

tx_call:
	sub.b	r0l, r0l
	rts

scope_sweep_task:
	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er1
	mov.l	#0x99aabbcc, er2
	mov.l	#0xddeeff01, er3
	orc	#0x0f, ccr
	rts

panel_encoders_sync_baseline:
	mov.l	#0x22334455, er0
	mov.l	#0x66778899, er1
	orc	#0x0f, ccr
	rts

; Simulated main_dial_handler calls _va_step_hook (mirrors 0x00b6a4 inside 0x00b532).
main_dial_handler:
	jsr	@_va_step_hook:24
	mov.l	#0x33445566, er0
	mov.l	#0x778899aa, er1
	orc	#0x0f, ccr
	rts

; Simulated vfo_rx_step_by_dial records cat_main_dial_steps and updates vfo_a_record freq (+10 Hz/step).
vfo_rx_step_by_dial:
	mov.b	@cat_main_dial_steps:24, r0l
	mov.b	r0l, @last_step_seen:24
	extu.w	r0
	mov.w	#10, r1
	mulxu.w	r1, er0
	mov.l	@vfo_a_record+0x4a:24, er1
	btst	#2, @band_step_flags:24
	bne	.Lstub_down:8
	add.l	er0, er1
	bra	.Lstub_store:8
.Lstub_down:
	sub.l	er0, er1
.Lstub_store:
	mov.l	er1, @vfo_a_record+0x4a:24
	mov.l	#0x44556677, er0
	mov.l	#0x55667788, er1
	orc	#0x0f, ccr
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
	; Seed VFO-A: USB (1), clarifier OFF (0), freq = 14,200,000 Hz.
	putb	vfo_a_record+0, 1
	putb	vfo_a_record+2, 0
	mov.l	#14200000, er0
	mov.l	er0, @vfo_a_record+0x4a:24

	; 1. First quiet RX tick loads ON from FRAM and preserves stock regs/N,Z,V,C/SP.
	mov.l	er7, er6
	jsr	@_va_tick_hook:24
	stc	ccr, r4l
	and.b	#0x0f, r4l
	cmp.b	#0x0f, r4l
	bne	.Lf1:16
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

	; 2. Vector A: four +5 reports 20 ms apart -> 5, 5, 10, 10 (+300 Hz) and orig restored.
	putb	band_step_flags, 0
	putb	cat_main_dial_steps, 5
	mov.l	er7, er6
	jsr	@_va_dial_hook:24
	stc	ccr, r4l
	and.b	#0x0f, r4l
	cmp.b	#0x0f, r4l
	bne	.Lf2:16
	cmp.l	er6, er7
	bne	.Lf2:16
	cmp.l	#0x33445566, er0
	bne	.Lf2:16
	cmp.l	#0x778899aa, er1
	bne	.Lf2:16
	mov.b	@last_step_seen:24, r0l
	cmp.b	#5, r0l
	bne	.Lf2:16
	mov.b	@cat_main_dial_steps:24, r0l
	cmp.b	#5, r0l
	bne	.Lf2:16

	putb	tick_elapsed_delta, 20
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 5
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#5, r0l
	bne	.Lf2:16

	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 5
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf2:16
	mov.b	@cat_main_dial_steps:24, r0l
	cmp.b	#5, r0l			; original magnitude MUST be restored!
	bne	.Lf2:16

	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 5
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf2:16
	mov.l	@vfo_a_record+0x4a:24, er0
	cmp.l	#14200300, er0
	bne	.Lf2:16

	; 3. Non-physical step call (CAT EU/ED) while tier=2x MUST NOT boost.
	putb	cat_main_dial_steps, 5
	mov.l	er7, er6
	jsr	@_va_step_hook:24
	stc	ccr, r4l
	and.b	#0x0f, r4l
	cmp.b	#0x0f, r4l
	bne	.Lf3:16
	cmp.l	er6, er7
	bne	.Lf3:16
	cmp.l	#0x44556677, er0
	bne	.Lf3:16
	cmp.l	#0x55667788, er1
	bne	.Lf3:16
	mov.b	@last_step_seen:24, r0l
	cmp.b	#5, r0l
	bne	.Lf3:16

	; External retune from CAT must reset history on next tick -> next physical +5 is 1x.
	putb	tick_elapsed_delta, 20
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 5
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#5, r0l
	bne	.Lf3:16

	; 4. Vector B: four -10 reports 20 ms apart -> 10, 10, 26, 26 (4x +16 cap).
	putb	band_step_flags, 0x04		; down
	putb	tick_elapsed_delta, 80
	jsr	@_va_tick_hook:24		; >=80 ms idle reset
	putb	tick_elapsed_delta, 20

	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf4:16

	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf4:16

	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#26, r0l
	bne	.Lf4:16
	mov.b	@cat_main_dial_steps:24, r0l
	cmp.b	#10, r0l
	bne	.Lf4:16

	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#26, r0l
	bne	.Lf4:16

	; 5. Reversal drops immediately to 1x.
	putb	band_step_flags, 0
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf5:16

	; 6. ISR-safe PANEL resync preserves regs/N,Z,V,C/SP and invalidates history.
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; hi4=1
	mov.l	er7, er6
	jsr	@_va_resync_hook:24
	stc	ccr, r4l
	and.b	#0x0f, r4l
	cmp.b	#0x0f, r4l
	bne	.Lf6:16
	cmp.l	er6, er7
	bne	.Lf6:16
	cmp.l	#0x22334455, er0
	bne	.Lf6:16
	cmp.l	#0x66778899, er1
	bne	.Lf6:16
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l			; restarted -> 1x (not 26!)
	bne	.Lf6:16

	; 7. 127 total cap & ambiguous 0x80 (128) untouched.
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 120
	jsr	@_va_dial_hook:24		; hi4=1 -> 120
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 120
	jsr	@_va_dial_hook:24		; hi4=2 -> 120+16 capped to 127
	mov.b	@last_step_seen:24, r0l
	cmp.b	#127, r0l
	bne	.Lf7:16
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 128
	jsr	@_va_dial_hook:24		; ambiguous 0x80 stays 128 and resets
	mov.b	@last_step_seen:24, r0l
	cmp.b	#128, r0l
	bne	.Lf7:16

	; 8. Brief (< 80 ms) Band Select (0x40) & Mode Select (0x20) popup transitions:
	;    reaching 4x then opening a popup immediately clears tier/dir/hi2/hi4 on the
	;    very next tick (10 ms < 80 ms) and closing 10 ms later starts fresh at 1x.
	putb	band_step_flags, 0
	putb	tick_elapsed_delta, 80
	jsr	@_va_tick_hook:24		; clean baseline
	putb	tick_elapsed_delta, 20
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; dir=1, 1x
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; hi4=1
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; tier=2 (4x)
	mov.b	@va_state+7:24, r0l
	cmp.b	#2, r0l
	bne	.Lf10:16

	; Open Band Select (bit 6 = 0x40) for only 10 ms (< 80 ms idle threshold).
	putb	panel_popup_screen_flags, 0x40
	putb	tick_elapsed_delta, 10
	jsr	@_va_tick_hook:24
	mov.b	@va_state+7:24, r0l		; tier == 0
	bne	.Lf10:16
	mov.b	@va_state+8:24, r0l		; dir == 0
	bne	.Lf10:16
	mov.b	@va_state+9:24, r0l		; hi2 == 0
	bne	.Lf10:16
	mov.b	@va_state+10:24, r0l		; hi4 == 0
	bne	.Lf10:16
	; Fast dial burst while Band Select is open stays unboosted & history stays 0.
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf10:16
	mov.b	@va_state+7:24, r0l
	bne	.Lf10:16
	; Close Band Select 10 ms later (total 20 ms < 80 ms) -> first turn is 1x.
	putb	panel_popup_screen_flags, 0x00
	putb	tick_elapsed_delta, 10
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf10:16
	mov.b	@va_state+7:24, r0l
	bne	.Lf10:16

	; Repeat for Mode Select (bit 5 = 0x20) with immediate _va_dial_hook before tick.
	putb	tick_elapsed_delta, 20
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; hi4=1
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; tier=2 (4x)
	mov.b	@va_state+7:24, r0l
	cmp.b	#2, r0l
	bne	.Lf10:16
	putb	panel_popup_screen_flags, 0x20
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24		; dial hook clears history immediately
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf10:16
	mov.b	@va_state+7:24, r0l
	bne	.Lf10:16
	mov.b	@va_state+8:24, r0l
	bne	.Lf10:16
	mov.b	@va_state+9:24, r0l
	bne	.Lf10:16
	mov.b	@va_state+10:24, r0l
	bne	.Lf10:16
	putb	panel_popup_screen_flags, 0x00
	putb	tick_elapsed_delta, 10
	jsr	@_va_tick_hook:24
	putb	cat_main_dial_steps, 10
	jsr	@_va_dial_hook:24
	mov.b	@last_step_seen:24, r0l
	cmp.b	#10, r0l
	bne	.Lf10:16

	; 9. Menu Bus GET/SET/COMMIT & corrupt FRAM fallback to OFF.
	mov.b	#MB_OP_GET, r0l
	jsr	@vfo_accel_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lf8:16
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@vfo_accel_menu_ops:24
	bne	.Lf8:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@vfo_accel_menu_ops:24
	bne	.Lf8:16
	mov.b	@stub_fram+2:24, r0l
	bne	.Lf8:16
	mov.b	@stub_fram+3:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lf8:16

	; Corrupt FRAM + cold load -> defaults to OFF (0).
	putb	stub_fram+0, 0xff
	putb	va_state+4, 0			; clear load flag
	jsr	@_va_tick_hook:24
	mov.b	#MB_OP_GET, r0l
	jsr	@vfo_accel_menu_ops:24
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
.Lf10: fail 10
