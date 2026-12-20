; FT-891 PANEL 01-01: Runtime CPU idle sleep, SCKCR 0x0112 clock reduction,
; and power-off SSBY restore (patches/idle-sleep v0.2.0).
;
; Addresses #225 / #236 (Part of #223).
;
; Hook 1 at 0x007c7a (jsr key_input_entry in main_loop_fixture_prefix 0x007c72):
;   1. Always runs stock key_input_entry first.
;   2. Skips SLEEP (returns immediately) while any of the following is active:
;        - Unread frame in rx_ring_buffer (rx_ring_read_ptr != rx_ring_write_ptr)
;        - Pending DSP-write flags (bits 1..0) or ACK/NAK TX (bits 5..4) in
;          link_status_flags (0xff2d58 & 0x33 != 0)
;        - Pending SCI4 RX byte (panel_io_ssr_4 RDRF bit 6 != 0)
;        - Pending 1 ms TGI3A tick (tick_isr_counter != panel_tick_prev_isr_count)
;   3. On the first idle pass (post-boot, keeping boot timings stock):
;        - Switch panel_io_sckcr (0xfffdc4) from 0x0010 to 0x0112
;          (Iphi = Pphi = 22.12 MHz, Bphi = 11.06 MHz; peripheral clocks unchanged).
;   4. Clears SBYCR.SSBY (panel_io_sbycr &= 0x7f), restores er1/er0, executes
;      SLEEP (0x0180), and returns cleanly on IRQ wake.
;
; Hook 2 at 0x001074 (jsr delay_40_iters on the confirmed power-loss branch of
; vector_irq0 0x001004, after the 3-read io_port1 bit 0 check):
;   Calls stock delay_40_iters and restores panel_io_sbycr = 0xc8 (SSBY = 1)
;   before vector_irq0 disables clocks and enters its permanent SLEEP loop.

	.h8300sx
	.section .text
	.align 2

	.global _sleep_panel_idle
	.global _sleep_panel_irq0_hook

_sleep_panel_idle:
	jsr	@key_input_entry:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7

	; Stay awake if RX ring buffer has unread bytes from MAIN
	mov.l	@rx_ring_read_ptr:24, er0
	mov.l	@rx_ring_write_ptr:24, er1
	cmp.l	er1, er0
	bne	.Lpanel_skip:16

	; Stay awake if DSP-write flags (bits 1..0) or ACK/NAK TX (bits 5..4) pending
	mov.b	@link_status_flags:24, r0l
	and.b	#0x33, r0l
	bne	.Lpanel_skip:16

	; Stay awake if PANEL SCI4 has RDRF set (bit 6)
	mov.b	@panel_io_ssr_4:24, r0l
	btst	#6, r0l
	bne	.Lpanel_skip:16

	; Stay awake if a 1 ms TGI3A tick arrived since scheduler_update_ticks
	mov.b	@tick_isr_counter:24, r0l
	mov.b	@panel_tick_prev_isr_count:24, r0h
	cmp.b	r0h, r0l
	bne	.Lpanel_skip:16

	; First idle pass (post-boot): apply SCKCR = 0x0112 (Iphi = Pphi = 22.12 MHz,
	; Bphi = 11.06 MHz; stock PANEL MSTPCR* already stops unused peripherals).
	mov.w	@panel_io_sckcr:24, r0
	cmp.w	#0x0112, r0
	beq	.Lpanel_clk_done:8
	mov.w	#0x0112, r0
	mov.w	r0, @panel_io_sckcr:24
.Lpanel_clk_done:

	; Clear SBYCR.SSBY (bit 7) so SLEEP enters CPU Sleep mode (peripherals on)
	mov.b	@panel_io_sbycr:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @panel_io_sbycr:24

	mov.l	@er7+, er1
	mov.l	@er7+, er0
	sleep
	rts

.Lpanel_skip:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

_sleep_panel_irq0_hook:
	jsr	@delay_40_iters:24

	mov.l	er0, @-er7
	mov.b	#0xc8, r0l
	mov.b	r0l, @panel_io_sbycr:24
	mov.l	@er7+, er0
	rts
