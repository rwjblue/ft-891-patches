; FT-891 MAIN 01-10: Runtime CPU idle sleep, SCKCR 0x0112 clock reduction, and
; unused peripheral stops (patches/idle-sleep v0.2.0).
;
; Addresses #225 / #236 (Part of #223).
;
; Hook 1 at 0x0015f2 (jsr frequency_tx_task, the last call in main_task_loop
; 0x0015b6 before bra 0x0015b6):
;   1. If a CAT command is already queued (cat_rx_queue_count != 0) AND SCI4 is
;      actively mid-frame receiving another command (cat_rx_parser_state != 0),
;      service cat_rx_timeout_tick and return awake so cat_command_poll does not
;      race vector_rxi4's cat_rx_queue_push_isr on back-to-back CAT bursts.
;      Otherwise run stock frequency_tx_task normally.
;   2. Skip SLEEP (return immediately) while any of the following is active:
;        - TX/RX sequencer active (tx_rx_seq_state != 0)
;        - Spectrum scope sweep active (scope_sweep_state != 0)
;        - Pending CAT commands queued (cat_rx_queue_count != 0)
;        - In-flight CAT command reception (cat_rx_parser_state != 0)
;        - Pending PANEL link ACK to send (panel_link_flags bit 5 != 0)
;        - Pending UART RX byte in SCI2 (DSP), SCI4 (CAT), or SCI5 (PANEL)
;          (RDRF bit 6 != 0)
;        - Pending 1 ms TGI0A tick (main_dial_counter != main_tick_prev_isr_count)
;   3. On the first idle pass (post-boot, keeping boot/power-off timings stock):
;        - Switch io_sckcr (0xfffdc4) from 0x0010 to 0x0112
;          (Iphi = Pphi = 22.12 MHz, Bphi = 11.06 MHz; peripheral clocks unchanged).
;        - Stop unused 8-bit timers TMR0..7:
;          main_io_mstpcra_hi |= 0x03 (MSTPA9..8) and
;          main_io_mstpcrc_hi |= 0x30 (MSTPC13..12), preserving MSTPCRC low byte
;          (0xe0, 40 KiB on-chip RAM).
;   4. Whenever no external FC-50 tuner is active (wait_timer_flags bit 0 == 0),
;      stop idle SCI6 (main_io_mstpcrc_hi |= 0x40, MSTPC14).
;   5. Clear SBYCR.SSBY (main_io_sbycr &= 0x7f, preserving STS2..0/OPE),
;      restore er0, execute SLEEP (0x0180), and return cleanly on IRQ wake.
;
; Hook 2 at 0x02e3f2 (jmp _sleep_main_tuner_sci6_init at tuner_sci6_init entry):
;   Clears MSTPC14 (main_io_mstpcrc_hi &= 0xbf) so SCI6 is clocked before any
;   SCI6 register write, executes the displaced io_scr_6 = 0, and jumps to
;   0x02e3fa (tuner_sci6_init + 8). Clobbers only r0l (identical to stock entry).
;
; All stock MAIN shutdown/standby paths explicitly write io_sckcr = 0x0010,
; io_sbycr = 0xc8 (SSBY = 1), and MSTPCRA/B/C = 0xffff before Software Standby.

	.h8300sx
	.section .text
	.align 2

	.global _sleep_main_idle
	.global _sleep_main_tuner_sci6_init

_sleep_main_idle:
	mov.l	er0, @-er7

	; Avoid Yaesu's unmasked cat_command_poll / cat_rx_queue_push_isr race
	; when a back-to-back CAT command is mid-reception while queue is non-empty.
	mov.b	@cat_rx_queue_count:24, r0l
	beq	.Lmain_call_stock
	mov.b	@cat_rx_parser_state:24, r0l
	beq	.Lmain_call_stock
	jsr	@cat_rx_timeout_tick:24
.Lmain_skip:
	mov.l	@er7+, er0
	rts

.Lmain_call_stock:
	jsr	@frequency_tx_task:24

	; Keep active TX/RX sequencing (CW QSK, PTT, tuner) at full speed
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lmain_skip

	; Keep active spectrum scope sweeps at full speed
	mov.b	@scope_sweep_state:24, r0l
	bne	.Lmain_skip

	; Drain queued or in-flight CAT commands without sleeping
	mov.b	@cat_rx_queue_count:24, r0l
	bne	.Lmain_skip
	mov.b	@cat_rx_parser_state:24, r0l
	bne	.Lmain_skip

	; Transmit pending PANEL ACK immediately (panel_link_flags bit 5)
	mov.b	@panel_link_flags:24, r0l
	btst	#5, r0l
	bne	.Lmain_skip

	; Stay awake if SCI2 (DSP), SCI4 (CAT), or SCI5 (PANEL) has RDRF set
	mov.b	@io_ssr_2:24, r0l
	btst	#6, r0l
	bne	.Lmain_skip
	mov.b	@io_ssr_4:24, r0l
	btst	#6, r0l
	bne	.Lmain_skip
	mov.b	@io_ssr_5:24, r0l
	btst	#6, r0l
	bne	.Lmain_skip

	; Stay awake if a 1 ms TGI0A tick arrived since scheduler_update_ticks
	mov.b	@main_dial_counter:24, r0l
	mov.b	@main_tick_prev_isr_count:24, r0h
	cmp.b	r0h, r0l
	bne	.Lmain_skip

	; First idle pass (post-boot): apply SCKCR = 0x0112 (Iphi = Pphi = 22.12 MHz,
	; Bphi = 11.06 MHz) and stop unused 8-bit timers TMR0..7.
	mov.w	@main_io_sckcr:24, r0
	cmp.w	#0x0112, r0
	beq	.Lmain_clk_done:8
	mov.w	#0x0112, r0
	mov.w	r0, @main_io_sckcr:24
	mov.b	@main_io_mstpcra_hi:24, r0l
	or.b	#0x03, r0l
	mov.b	r0l, @main_io_mstpcra_hi:24
	mov.b	@main_io_mstpcrc_hi:24, r0l
	or.b	#0x30, r0l
	mov.b	r0l, @main_io_mstpcrc_hi:24
.Lmain_clk_done:

	; Stop idle SCI6 (FC-50 external tuner, MSTPC14) when wait_timer_flags bit 0 == 0
	mov.b	@wait_timer_flags:24, r0l
	btst	#0, r0l
	bne	.Lmain_sci6_done:8
	mov.b	@main_io_mstpcrc_hi:24, r0l
	btst	#6, r0l
	bne	.Lmain_sci6_done:8
	or.b	#0x40, r0l
	mov.b	r0l, @main_io_mstpcrc_hi:24
.Lmain_sci6_done:

	; Clear SBYCR.SSBY (bit 7) so SLEEP enters CPU Sleep mode (peripherals on)
	mov.b	@main_io_sbycr:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @main_io_sbycr:24

	mov.l	@er7+, er0
	sleep
	rts

_sleep_main_tuner_sci6_init:
	; Un-stop SCI6 (clear MSTPC14) before stock tuner_sci6_init touches SCI6 regs
	mov.b	@main_io_mstpcrc_hi:24, r0l
	and.b	#0xbf, r0l
	mov.b	r0l, @main_io_mstpcrc_hi:24
	; Execute displaced io_scr_6 = 0 (0x02e3f2..0x02e3f9) and resume at 0x02e3fa
	sub.b	r0l, r0l
	mov.b	r0l, @io_scr_6:24
	jmp	@tuner_sci6_init_resume:24
