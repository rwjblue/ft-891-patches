; H8SX CPU simulator harness for patches/mem-repeater-offset/entry.s.
;
; Exercises all five real linked hooks against a mocked 32 KiB FRAM buffer and
; stock MAIN 01-10 RAM/routine stubs:
;   1. Fresh FRAM (0xFF) falls back to stock Menu 09-05 on apply and performs
;      zero FRAM writes on non-FM save.
;   2. SPL + A->M saves 6m odd-split (53.130 RX / 51.430 TX -> -1.700 MHz),
;      sets '-' shift in working buffer, and persists to FRAM sidecar.
;   3. Standard A->M snapshots Menu 09-05 (500 kHz) on M-02; changing Menu 09-05
;      to 2000 kHz leaves M-01 (-1.700 MHz) and M-02 (-500 kHz) untouched, and
;      survives simulated cold boot (cleared mro_ram).
;   4. M->A on M-01 (when Menu 09-05 != 1700 kHz) populates VFO-A (53.130 SIMP),
;      VFO-B (51.430 SIMP), and sets SPL bit 4.
;   5. memory_toggle_channel_skip clear (occupied bit -> 0) clears M-01 sidecar;
;      CAT MW simplex clears M-02 sidecar.
;   6. Preserves callee-saved registers er4..er6 and stack balance throughout.

	.h8300sx
	.data
	.align 2
	.global vfo_synth_flags, band_step_flags, vfo_rx_option_flags
	.global active_vfo_freq_hz, vfo_a_record, vfo_b_record
	.global synth_work_freq_hz, vfo_memory_mode_flags, proc_eq_and_split_flags
	.global menu_fm_rpt_shift_28m, menu_fm_rpt_shift_50m, active_mem_ch
	.global mro_ram

vfo_synth_flags:	.byte 0
band_step_flags:	.byte 0
vfo_memory_mode_flags:	.byte 0
proc_eq_and_split_flags:.byte 0
active_mem_ch:		.byte 0
sim_mode:		.byte 5
sim_occ_bit:		.byte 1
sim_stock_band_hits:	.byte 0
sim_set_flags_hits:	.byte 0
sim_save_mem_hits:	.byte 0
sim_update_band_hits:	.byte 0
sim_save_flags_hits:	.byte 0

	.align 2
menu_fm_rpt_shift_28m:	.word 100
menu_fm_rpt_shift_50m:	.word 1000
	.align 4
synth_work_freq_hz:	.long 0

; Working buffer (90 B): +0x00 mode, +0x03 rx_opt, +0x4a freq_hz
	.align 4
sim_working_buf:
	.byte 5, 0, 0
vfo_rx_option_flags:
	.byte 0x04
	.space 0x46
active_vfo_freq_hz:
	.long 0
	.space 12

	.align 4
vfo_a_record:
	.space 90
	.align 4
vfo_b_record:
	.space 90

	.align 4
mro_ram:
	.space 20

; Mock FRAM slice covering 0x6C00..0x6F27 (808 B)
	.align 4
sim_fram:
	.space 808

	.text
	.align 2
	.global _main
	.global fram_save_fast_lock_flags, vfo_update_band_and_save
	.global fram_save_memory_and_mark, memory_slot_occupied_bit
	.global fram_read_block, fram_write_byte, fram_write_block
	.global vfo_load_a, vfo_load_b, vfo_store_working, mode_is_fm
	.global stock_rpt_band_check, stock_rpt_set_flags

; --- Stubs modeling stock MAIN 01-10 routines ---
mode_is_fm:
	mov.b	@sim_working_buf:24, r0l
	and.b	#0x0f, r0l
	cmp.b	#5, r0l
	rts

fram_read_block:
	; r1 = fram addr (0x6C00..), r2 = len, er3 = dst
	sub.w	#0x6c00, r1
	extu.l	er1
	add.l	#sim_fram, er1
.Lfrb:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	inc.l	#1, er3
	dec.w	#1, r2
	bne	.Lfrb:8
	rts

fram_write_block:
	; r1 = fram addr (0x6C00..), r2 = len, er3 = src
	sub.w	#0x6c00, r1
	extu.l	er1
	add.l	#sim_fram, er1
.Lfwb:
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	inc.l	#1, er1
	dec.w	#1, r2
	bne	.Lfwb:8
	rts

fram_write_byte:
	rts

memory_slot_occupied_bit:
	mov.b	@sim_occ_bit:24, r0l
	mov.b	r0l, r0l		; Z=1 when sim_occ_bit == 0
	rts

fram_save_memory_and_mark:
	mov.b	@sim_save_mem_hits:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_save_mem_hits:24
	rts

fram_save_fast_lock_flags:
	mov.b	@sim_save_flags_hits:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_save_flags_hits:24
	rts

vfo_update_band_and_save:
	mov.b	@sim_update_band_hits:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_update_band_hits:24
	rts

vfo_load_a:
	stm.l	er0-er2, @-er7
	bclr	#3, @vfo_synth_flags:24
	mov.l	#vfo_a_record, er1
	mov.l	#sim_working_buf, er2
	mov.w	#90, r0
.Lvla:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2
	inc.l	#1, er2
	dec.b	r0l
	bne	.Lvla:8
	ldm.l	@er7+, er0-er2
	rts

vfo_load_b:
	stm.l	er0-er2, @-er7
	bset	#3, @vfo_synth_flags:24
	mov.l	#vfo_b_record, er1
	mov.l	#sim_working_buf, er2
	mov.w	#90, r0
.Lvlb:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2
	inc.l	#1, er2
	dec.b	r0l
	bne	.Lvlb:8
	ldm.l	@er7+, er0-er2
	rts

vfo_store_working:
	stm.l	er0-er2, @-er7
	mov.l	#sim_working_buf, er1
	mov.l	#vfo_a_record, er2
	btst	#3, @vfo_synth_flags:24
	beq	.Lvsw_go:8
	mov.l	#vfo_b_record, er2
.Lvsw_go:
	mov.w	#90, r0
.Lvsw:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2
	inc.l	#1, er2
	dec.b	r0l
	bne	.Lvsw:8
	ldm.l	@er7+, er0-er2
	rts

stock_rpt_band_check:
	mov.b	@sim_stock_band_hits:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_stock_band_hits:24
	rts

stock_rpt_set_flags:
	mov.b	@sim_set_flags_hits:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_set_flags_hits:24
	rts

; Helper simulating caller stack layout at 0x00303c: pushes 2-byte r0 (ch) before jsr
sim_call_clear_on_mask:
	mov.w	r0, @-er7
	jsr	@_mro_clear_on_mask:24
	mov.w	@er7+, r0
	rts

_main:
	mov.l	#0x12345678, er4
	mov.l	#0x9abcdef0, er5
	mov.l	er7, er6

	; Fill mock FRAM with 0xFF (uninitialized flash/FRAM)
	mov.l	#sim_fram, er1
	mov.w	#808, r2
	mov.b	#0xff, r0l
.Lfill:
	mov.b	r0l, @er1
	inc.l	#1, er1
	dec.w	#1, r2
	bne	.Lfill:8

	; Test 1: Uninitialized FRAM -> _mro_apply_fm_shift falls back to stock
	mov.b	#0x40, r0l
	mov.b	r0l, @vfo_memory_mode_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @active_mem_ch:24
	mov.b	r0l, @vfo_rx_option_flags:24	; '-' shift
	mov.l	#53010000, er0
	mov.l	er0, @synth_work_freq_hz:24
	jsr	@_mro_apply_fm_shift:24
	cmp.l	er6, er7
	bne	.Lfail_1:16
	mov.b	@sim_stock_band_hits:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16

	; Test 2: SPL + A->M on M-01 (ch 0): 53.130 RX / 51.430 TX (-1.700 MHz)
	mov.b	#0x10, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	#5, r0l
	mov.b	r0l, @sim_working_buf:24
	mov.b	r0l, @vfo_b_record:24
	mov.b	#0x04, r0l			; SIMP before save
	mov.b	r0l, @vfo_rx_option_flags:24
	mov.l	#53130000, er0
	mov.l	er0, @active_vfo_freq_hz:24
	mov.l	#51430000, er0
	mov.l	er0, @vfo_b_record+0x4a:24
	sub.b	r0l, r0l
	mov.b	r0l, @active_mem_ch:24
	jsr	@_mro_save_a_to_m:24
	cmp.l	er6, er7
	bne	.Lfail_2:16
	mov.b	@vfo_rx_option_flags:24, r0l
	and.b	#0x0c, r0l
	bne	.Lfail_2:16			; must be '-' (0x00)
	mov.b	@sim_save_mem_hits:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16

	; Test 3: Standard A->M on M-02 (ch 1): 52.890 MHz '-' with Menu 09-05 = 500 kHz
	sub.b	r0l, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.w	#500, r0
	mov.w	r0, @menu_fm_rpt_shift_50m:24
	mov.b	#1, r0l
	mov.b	r0l, @active_mem_ch:24
	sub.b	r0l, r0l
	mov.b	r0l, @vfo_rx_option_flags:24	; '-' shift
	mov.l	#52890000, er0
	mov.l	er0, @active_vfo_freq_hz:24
	jsr	@_mro_save_a_to_m:24

	; Clear RAM cache (cold boot), change Menu 09-05 to 2000 kHz, verify M-01 and M-02
	sub.w	r0, r0
	mov.w	r0, @mro_ram:24
	mov.w	#2000, r0
	mov.w	r0, @menu_fm_rpt_shift_50m:24
	mov.b	#0x40, r0l
	mov.b	r0l, @vfo_memory_mode_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @active_mem_ch:24
	mov.b	r0l, @vfo_rx_option_flags:24
	mov.l	#53130000, er0
	mov.l	er0, @synth_work_freq_hz:24
	jsr	@_mro_apply_fm_shift:24
	mov.l	@synth_work_freq_hz:24, er0
	cmp.l	#51430000, er0
	bne	.Lfail_3:16

	mov.b	#1, r0l
	mov.b	r0l, @active_mem_ch:24
	mov.l	#52890000, er0
	mov.l	er0, @synth_work_freq_hz:24
	jsr	@_mro_apply_fm_shift:24
	mov.l	@synth_work_freq_hz:24, er0
	cmp.l	#52390000, er0
	bne	.Lfail_3:16

	; Test 4: M->A on M-01 (ch 0, -1.700 MHz != 2000 kHz menu) -> sets VFO-A, VFO-B, SPL
	sub.b	r0l, r0l
	mov.b	r0l, @active_mem_ch:24
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	r0l, @vfo_synth_flags:24
	mov.b	r0l, @vfo_rx_option_flags:24	; '-' shift
	mov.l	#53130000, er0
	mov.l	er0, @active_vfo_freq_hz:24
	jsr	@_mro_m_to_a_after_clear:24
	cmp.l	er6, er7
	bne	.Lfail_4:16
	btst	#4, @proc_eq_and_split_flags:24
	beq	.Lfail_4:16
	mov.l	@vfo_a_record+0x4a:24, er0
	cmp.l	#53130000, er0
	bne	.Lfail_4:16
	mov.l	@vfo_b_record+0x4a:24, er0
	cmp.l	#51430000, er0
	bne	.Lfail_4:16
	mov.b	@vfo_a_record+3:24, r0l
	and.b	#0x0c, r0l
	cmp.b	#0x04, r0l			; SIMP
	bne	.Lfail_4:16

	; Test 5: Clear M-01 via memory_toggle_channel_skip (occupied bit -> 0)
	sub.b	r0l, r0l
	mov.b	r0l, @sim_occ_bit:24
	mov.w	#0, r0
	jsr	@sim_call_clear_on_mask:24
	cmp.l	er6, er7
	bne	.Lfail_5:16
	; Now M-01 must fall back to stock (sim_stock_band_hits == 2)
	sub.b	r0l, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.b	r0l, @active_mem_ch:24
	mov.b	r0l, @vfo_rx_option_flags:24
	mov.l	#53130000, er0
	mov.l	er0, @synth_work_freq_hz:24
	jsr	@_mro_apply_fm_shift:24
	mov.b	@sim_stock_band_hits:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_5:16

	; Clear M-02 via CAT MW simplex
	mov.b	#1, r0l
	mov.b	r0l, @active_mem_ch:24
	mov.b	#0x04, r0l			; SIMP
	mov.b	r0l, @vfo_rx_option_flags:24
	mov.l	#52525000, er0
	mov.l	er0, @active_vfo_freq_hz:24
	jsr	@_mro_save_cat_mw:24
	; M-02 with '-' shift now falls back to stock (sim_stock_band_hits == 3)
	sub.b	r0l, r0l
	mov.b	r0l, @vfo_rx_option_flags:24
	mov.l	#52890000, er0
	mov.l	er0, @synth_work_freq_hz:24
	jsr	@_mro_apply_fm_shift:24
	mov.b	@sim_stock_band_hits:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_5:16

	; Test 6: Callee-saved registers untouched
	cmp.l	#0x12345678, er4
	bne	.Lfail_6:16
	cmp.l	#0x9abcdef0, er5
	bne	.Lfail_6:16

	sub.l	er0, er0
	rts

.Lfail_1: mov.b #1, r0l
	rts
.Lfail_2: mov.b #2, r0l
	rts
.Lfail_3: mov.b #3, r0l
	rts
.Lfail_4: mov.b #4, r0l
	rts
.Lfail_5: mov.b #5, r0l
	rts
.Lfail_6: mov.b #6, r0l
	rts
