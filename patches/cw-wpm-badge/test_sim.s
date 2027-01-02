; H8SX CPU simulator tests for patches/cw-wpm-badge/entry.s.
	.h8300sx
	.include "include/menu_bus.inc"

	.section .data
	.align 2
	.global synth_rx_mode_id, cw_key_speed_wpm, cwb_ram_magic, cwb_enabled
synth_rx_mode_id: .byte 2
cw_key_speed_wpm: .byte 20
	.align 2
cwb_ram_magic:    .word 0
cwb_enabled:      .byte 0
	.byte 0

fram_buf:         .byte 0xff, 0xff
fram_reads:       .byte 0
fram_writes:      .byte 0

	.section .text
	.align 2
	.global fram_read_block, fram_write_block, _main

fram_read_block:
	mov.b	@fram_reads:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_reads:24
	mov.b	@fram_buf:24, r0l
	mov.b	r0l, @er3
	mov.b	@fram_buf+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	rts

fram_write_block:
	mov.b	@fram_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_writes:24
	mov.b	@er3, r0l
	mov.b	r0l, @fram_buf:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @fram_buf+1:24
	rts

_main:
	mov.l	er7, er6
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5

	; 1. Cold boot on erased FRAM defaults ON: CW (2) at 20 WPM -> "WPM" / "20 ".
	sub.b	r0l, r0l
	jsr	@_cwb_badge
	cmp.l	#0x8057504d, er0
	bne	.Lfail:16
	cmp.l	#0xa0323020, er1
	bne	.Lfail:16
	mov.l	er2, er2
	bne	.Lfail:16
	cmp.l	#0x11223344, er4
	bne	.Lfail:16
	cmp.l	#0x55667788, er5
	bne	.Lfail:16
	mov.b	@fram_reads:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 2. Single-digit WPM (8) in CW-R (3) -> "WPM" / " 8 " with zero extra FRAM reads.
	mov.b	#3, r0l
	mov.b	r0l, @synth_rx_mode_id:24
	mov.b	#8, r0l
	mov.b	r0l, @cw_key_speed_wpm:24
	sub.b	r0l, r0l
	jsr	@_cwb_badge
	cmp.l	#0x8057504d, er0
	bne	.Lfail:16
	cmp.l	#0x80203820, er1
	bne	.Lfail:16
	mov.b	@fram_reads:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 3. Max speed (60 WPM) -> "60 ".
	mov.b	#60, r0l
	mov.b	r0l, @cw_key_speed_wpm:24
	jsr	@_cwb_badge
	cmp.l	#0xa0363020, er1
	bne	.Lfail:16

	; 4. Out-of-bounds WPM (3, 61) withdraws cleanly.
	mov.b	#3, r0l
	mov.b	r0l, @cw_key_speed_wpm:24
	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16
	mov.b	#61, r0l
	mov.b	r0l, @cw_key_speed_wpm:24
	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16
	mov.b	#20, r0l
	mov.b	r0l, @cw_key_speed_wpm:24

	; 5. Non-CW modes (USB=1, FM=5, DATA-U=9) withdraw cleanly.
	mov.b	#1, r0l
	mov.b	r0l, @synth_rx_mode_id:24
	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16
	mov.b	#5, r0l
	mov.b	r0l, @synth_rx_mode_id:24
	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16
	mov.b	#9, r0l
	mov.b	r0l, @synth_rx_mode_id:24
	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16

	; 6. Menu 19-33 SET=0 + COMMIT hides badge and persists across cold boot.
	mov.b	#2, r0l
	mov.b	r0l, @synth_rx_mode_id:24
	mov.b	#MB_OP_SET, r0l
	sub.b	r0h, r0h
	jsr	@_cwb_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_cwb_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.b	@fram_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@fram_buf:24, r0l
	cmp.b	#0xa6, r0l
	bne	.Lfail:16
	mov.b	@fram_buf+1:24, r0l
	bne	.Lfail:16

	jsr	@_cwb_badge
	mov.l	er0, er0
	bne	.Lfail:16

	; Cold boot reloads OFF (0).
	sub.w	r0, r0
	mov.w	r0, @cwb_ram_magic:24
	mov.b	#1, r0l
	mov.b	r0l, @cwb_enabled:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_cwb_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail:16

	cmp.l	er6, er7
	bne	.Lfail:16
	sub.l	er0, er0
	rts
.Lfail:
	mov.l	#1, er0
	rts
