; FT-891 MAIN 01-10: Runtime CPU idle sleep hook (patches/idle-sleep).
;
; Addresses #225 (Part of #223). Hooked at 0x0015f2 (jsr frequency_tx_task,
; the last call in main_task_loop 0x0015b6 before bra 0x0015b6).
;
; Behavior:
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
;   3. Otherwise clear SBYCR.SSBY (main_io_sbycr &= 0x7f, preserving STS2..0/OPE),
;      restore er0, execute SLEEP (0x0180), and return cleanly on IRQ wake.
;
; All stock MAIN shutdown/standby paths explicitly write io_sbycr = 0xc8
; (SSBY = 1) before halting in Software Standby.

	.h8300sx
	.section .text
	.align 2

	.global _sleep_main_idle

_sleep_main_idle:
	mov.l	er0, @-er7

	; Avoid Yaesu's unmasked cat_command_poll / cat_rx_queue_push_isr race
	; when a back-to-back CAT command is mid-reception while queue is non-empty.
	mov.b	@cat_rx_queue_count:24, r0l
	beq	.Lmain_call_stock
	mov.b	@cat_rx_parser_state:24, r0l
	beq	.Lmain_call_stock
	jsr	@cat_rx_timeout_tick:24
	bra	.Lmain_skip:16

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

	; Clear SBYCR.SSBY (bit 7) so SLEEP enters CPU Sleep mode (peripherals on)
	mov.b	@main_io_sbycr:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @main_io_sbycr:24

	mov.l	@er7+, er0
	sleep
	rts

.Lmain_skip:
	mov.l	@er7+, er0
	rts
