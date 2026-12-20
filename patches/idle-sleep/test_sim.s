; H8SX CPU simulator test harness for patches/idle-sleep
; (exercises main_entry.s and panel_entry.s in h8sx_elf_run).
;
; Verifies:
;   1. MAIN _sleep_main_idle calls frequency_tx_task and skips SLEEP (leaving
;      main_io_sbycr untouched at 0xc8) for every guard:
;        - tx_rx_seq_state != 0
;        - scope_sweep_state != 0
;        - cat_rx_queue_count != 0
;        - panel_link_flags bit 5 (pending ACK)
;        - io_ssr_2 / io_ssr_4 / io_ssr_5 bit 6 (RDRF)
;        - main_dial_counter != main_tick_prev_isr_count
;   2. PANEL _sleep_panel_idle calls key_input_entry and skips SLEEP (leaving
;      panel_io_sbycr untouched at 0xc8) for every guard:
;        - rx_ring_read_ptr != rx_ring_write_ptr
;        - link_status_flags & 0x33 (0x01, 0x02, 0x10, 0x20)
;        - panel_io_ssr_4 bit 6 (RDRF)
;        - tick_isr_counter != panel_tick_prev_isr_count
;   3. PANEL _sleep_panel_irq0_hook calls delay_40_iters and restores
;      panel_io_sbycr from 0x48 (SSBY = 0) back to 0xc8 (SSBY = 1).
;   4. Callee-saved registers er4..er6 survive all calls.
;   5. Final idle call to _sleep_main_idle clears main_io_sbycr SSBY (0x48)
;      and executes SLEEP (0x0180), which halts h8sx_elf_run with exit code 0;
;      returning instead fails immediately with exit code 20.

	.h8300sx

	.section .bss
	.align 4

; MAIN stub RAM / I/O symbols
	.global panel_link_flags
panel_link_flags:
	.space 1
	.global main_dial_counter
main_dial_counter:
	.space 1
	.global main_tick_prev_isr_count
main_tick_prev_isr_count:
	.space 1
	.global tx_rx_seq_state
tx_rx_seq_state:
	.space 1
	.global cat_rx_queue_count
cat_rx_queue_count:
	.space 1
	.global cat_rx_parser_state
cat_rx_parser_state:
	.space 1
	.global scope_sweep_state
scope_sweep_state:
	.space 1
	.global io_ssr_2
io_ssr_2:
	.space 1
	.global io_ssr_4
io_ssr_4:
	.space 1
	.global io_ssr_5
io_ssr_5:
	.space 1
	.global main_io_sbycr
main_io_sbycr:
	.space 1

	.align 4
; PANEL stub RAM / I/O symbols
	.global rx_ring_read_ptr
rx_ring_read_ptr:
	.space 4
	.global rx_ring_write_ptr
rx_ring_write_ptr:
	.space 4
	.global link_status_flags
link_status_flags:
	.space 1
	.global tick_isr_counter
tick_isr_counter:
	.space 1
	.global panel_tick_prev_isr_count
panel_tick_prev_isr_count:
	.space 1
	.global panel_io_ssr_4
panel_io_ssr_4:
	.space 1
	.global panel_io_sbycr
panel_io_sbycr:
	.space 1

; Call counters
freq_tx_calls:
	.space 1
cat_timeout_calls:
	.space 1
key_input_calls:
	.space 1
delay_40_calls:
	.space 1

	.section .text
	.align 2

; Stub: stock frequency_tx_task (clobbers er0..er2)
	.global frequency_tx_task
frequency_tx_task:
	mov.b	@freq_tx_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @freq_tx_calls:24
	mov.l	#0xdeadbeef, er0
	mov.l	#0xcafebabe, er1
	mov.l	#0x11223344, er2
	rts

; Stub: stock cat_rx_timeout_tick (clobbers er0)
	.global cat_rx_timeout_tick
cat_rx_timeout_tick:
	mov.b	@cat_timeout_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @cat_timeout_calls:24
	mov.l	#0x13579bdf, er0
	rts

; Stub: stock key_input_entry (clobbers er0..er2)
	.global key_input_entry
key_input_entry:
	mov.b	@key_input_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @key_input_calls:24
	mov.l	#0xabcdef01, er0
	mov.l	#0x23456789, er1
	mov.l	#0x55aa55aa, er2
	rts

; Stub: stock delay_40_iters
	.global delay_40_iters
delay_40_iters:
	mov.b	@delay_40_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @delay_40_calls:24
	mov.l	#0x99887766, er0
	rts

; Helper: seed MAIN state to quiet RX idle with SBYCR = 0xc8
seed_main_idle:
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @scope_sweep_state:24
	mov.b	r0l, @cat_rx_queue_count:24
	mov.b	r0l, @cat_rx_parser_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_link_flags:24
	mov.b	#0x84, r0l
	mov.b	r0l, @io_ssr_2:24
	mov.b	r0l, @io_ssr_4:24
	mov.b	r0l, @io_ssr_5:24
	mov.b	#0x2a, r0l
	mov.b	r0l, @main_dial_counter:24
	mov.b	r0l, @main_tick_prev_isr_count:24
	mov.b	#0xc8, r0l
	mov.b	r0l, @main_io_sbycr:24
	rts

; Helper: seed PANEL state to quiet RX idle with SBYCR = 0xc8
seed_panel_idle:
	mov.l	#0x00ff2010, er0
	mov.l	er0, @rx_ring_read_ptr:24
	mov.l	er0, @rx_ring_write_ptr:24
	mov.b	#0x80, r0l
	mov.b	r0l, @link_status_flags:24
	mov.b	#0x84, r0l
	mov.b	r0l, @panel_io_ssr_4:24
	mov.b	#0x11, r0l
	mov.b	r0l, @tick_isr_counter:24
	mov.b	r0l, @panel_tick_prev_isr_count:24
	mov.b	#0xc8, r0l
	mov.b	r0l, @panel_io_sbycr:24
	rts

	.global _main
_main:
	; Seed callee-saved sentinels
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5
	mov.l	#0x99aabbcc, er6

	; === MAIN Tests 1..8: every active guard skips SLEEP & preserves SBYCR ===

	; Test 1: active TX (tx_rx_seq_state != 0)
	jsr	@seed_main_idle
	mov.b	#1, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_1:16

	; Test 2: active scope sweep (scope_sweep_state != 0)
	jsr	@seed_main_idle
	mov.b	#2, r0l
	mov.b	r0l, @scope_sweep_state:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_2:16

	; Test 3: pending CAT command (cat_rx_queue_count != 0, parser idle)
	jsr	@seed_main_idle
	mov.b	#1, r0l
	mov.b	r0l, @cat_rx_queue_count:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_3:16

	; Test 3b: mid-command CAT RX alone (parser != 0, queue == 0) stays awake
	jsr	@seed_main_idle
	mov.b	#8, r0l
	mov.b	r0l, @cat_rx_parser_state:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_3:16

	; Test 3c: queued + mid-command CAT burst defers frequency_tx_task via cat_rx_timeout_tick
	jsr	@seed_main_idle
	mov.b	#2, r0l
	mov.b	r0l, @cat_rx_queue_count:24
	mov.b	#8, r0l
	mov.b	r0l, @cat_rx_parser_state:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_3:16
	mov.b	@cat_timeout_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16

	; Test 4: pending PANEL ACK (panel_link_flags bit 5)
	jsr	@seed_main_idle
	mov.b	#0xa0, r0l
	mov.b	r0l, @panel_link_flags:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_4:16

	; Test 5: SCI2 RDRF set
	jsr	@seed_main_idle
	mov.b	#0xc4, r0l
	mov.b	r0l, @io_ssr_2:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_5:16

	; Test 6: SCI4 RDRF set
	jsr	@seed_main_idle
	mov.b	#0xc4, r0l
	mov.b	r0l, @io_ssr_4:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_6:16

	; Test 7: SCI5 RDRF set
	jsr	@seed_main_idle
	mov.b	#0xc4, r0l
	mov.b	r0l, @io_ssr_5:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_7:16

	; Test 8: pending 1 ms TGI0A tick
	jsr	@seed_main_idle
	mov.b	#0x2b, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_sleep_main_idle
	mov.b	@main_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_8:16

	mov.b	@freq_tx_calls:24, r0l
	cmp.b	#9, r0l
	bne	.Lfail_8:16

	; === PANEL Tests 9..15: every active guard skips SLEEP & preserves SBYCR ===

	; Test 9: unread RX ring bytes (read != write)
	jsr	@seed_panel_idle
	mov.l	#0x00ff2020, er0
	mov.l	er0, @rx_ring_write_ptr:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_9:16

	; Test 10: link_status_flags bit 5 (ACK pending)
	jsr	@seed_panel_idle
	mov.b	#0x20, r0l
	mov.b	r0l, @link_status_flags:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_10:16

	; Test 11: link_status_flags bit 4 (NAK pending)
	jsr	@seed_panel_idle
	mov.b	#0x10, r0l
	mov.b	r0l, @link_status_flags:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_11:16

	; Test 12: link_status_flags bit 1 (DSP write mode entry)
	jsr	@seed_panel_idle
	mov.b	#0x02, r0l
	mov.b	r0l, @link_status_flags:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_12:16

	; Test 13: link_status_flags bit 0 (DSP write mode exit)
	jsr	@seed_panel_idle
	mov.b	#0x01, r0l
	mov.b	r0l, @link_status_flags:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_13:16

	; Test 14: PANEL SCI4 RDRF set
	jsr	@seed_panel_idle
	mov.b	#0xc4, r0l
	mov.b	r0l, @panel_io_ssr_4:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_14:16

	; Test 15: pending 1 ms TGI3A tick
	jsr	@seed_panel_idle
	mov.b	#0x12, r0l
	mov.b	r0l, @tick_isr_counter:24
	jsr	@_sleep_panel_idle
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_15:16

	mov.b	@key_input_calls:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail_15:16

	; === Test 16: PANEL vector_irq0 hook restores SBYCR 0x48 -> 0xc8 ===
	mov.b	#0x48, r0l
	mov.b	r0l, @panel_io_sbycr:24
	jsr	@_sleep_panel_irq0_hook
	mov.b	@delay_40_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_16:16
	mov.b	@panel_io_sbycr:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_16:16

	; === Test 17: callee-saved er4..er6 survived every call ===
	cmp.l	#0x11223344, er4
	bne	.Lfail_17:16
	cmp.l	#0x55667788, er5
	bne	.Lfail_17:16
	cmp.l	#0x99aabbcc, er6
	bne	.Lfail_17:16

	; === Test 18: quiet MAIN idle call executes SLEEP (exits h8sx_elf_run 0) ===
	jsr	@seed_main_idle
	mov.w	#0x1234, r1
	mov.w	#0x5678, r2
	jsr	@_sleep_main_idle

	; Reaching here means _sleep_main_idle failed to execute SLEEP!
	mov.b	#18, r0l
	rts

.Lfail_1:
	mov.b	#1, r0l
	rts
.Lfail_2:
	mov.b	#2, r0l
	rts
.Lfail_3:
	mov.b	#3, r0l
	rts
.Lfail_4:
	mov.b	#4, r0l
	rts
.Lfail_5:
	mov.b	#5, r0l
	rts
.Lfail_6:
	mov.b	#6, r0l
	rts
.Lfail_7:
	mov.b	#7, r0l
	rts
.Lfail_8:
	mov.b	#8, r0l
	rts
.Lfail_9:
	mov.b	#9, r0l
	rts
.Lfail_10:
	mov.b	#10, r0l
	rts
.Lfail_11:
	mov.b	#11, r0l
	rts
.Lfail_12:
	mov.b	#12, r0l
	rts
.Lfail_13:
	mov.b	#13, r0l
	rts
.Lfail_14:
	mov.b	#14, r0l
	rts
.Lfail_15:
	mov.b	#15, r0l
	rts
.Lfail_16:
	mov.b	#16, r0l
	rts
.Lfail_17:
	mov.b	#17, r0l
	rts
