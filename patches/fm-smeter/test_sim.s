; H8SX CPU simulator tests for patches/fm-smeter/entry.s.
	.h8300sx
	.include "include/menu_bus.inc"

	.section .data
	.align 2
	.global radio_mode_flags, fms_ram_magic, fms_mode
radio_mode_flags: .byte 0
	.align 2
fms_ram_magic:    .word 0
fms_mode:         .byte 0
	.byte 0

synth_is_fm:      .byte 1
fram_buf:         .byte 0xff, 0xff
fram_reads:       .byte 0
fram_writes:      .byte 0
synth_calls:      .byte 0

	.section .text
	.align 2
	.global synth_rx_mode_is_fm, fram_read_block, fram_write_block, _main

; Stock synth_rx_mode_is_fm sets Z=1 when synth_is_fm != 0 (FM), Z=0 otherwise.
synth_rx_mode_is_fm:
	mov.b	@synth_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @synth_calls:24
	mov.b	@synth_is_fm:24, r0l
	cmp.b	#1, r0l
	rts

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

	; 1. Cold boot on erased FRAM defaults to STOCK (0): FM returns Z=1.
	mov.b	#1, r0l
	mov.b	r0l, @synth_is_fm:24
	jsr	@_fms_check_fm
	bne	.Lfail:16
	mov.b	@fms_mode:24, r0l
	bne	.Lfail:16
	mov.b	@fram_reads:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 2. Second call hits RAM cache (no extra FRAM read) and preserves Z=0 on non-FM.
	sub.b	r0l, r0l
	mov.b	r0l, @synth_is_fm:24
	jsr	@_fms_check_fm
	beq	.Lfail:16
	mov.b	@fram_reads:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 3. Menu SET = 1 (DSP) + COMMIT writes FRAM and clears Z even when FM.
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h
	jsr	@_fms_menu_ops
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_fms_menu_ops
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@fram_writes:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@fram_buf:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lfail:16
	mov.b	@fram_buf+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	mov.b	#1, r0l
	mov.b	r0l, @synth_is_fm:24
	mov.l	#0x12345678, er4
	mov.l	#0x9abcdef0, er5
	jsr	@_fms_check_fm
	beq	.Lfail:16		; must be Z=0 (DSP path)
	cmp.l	#0x12345678, er4
	bne	.Lfail:16
	cmp.l	#0x9abcdef0, er5
	bne	.Lfail:16

	; 4. Service Alignment Mode (radio_mode_flags bit 7) bypasses DSP -> Z=1.
	mov.b	#0x80, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_fms_check_fm
	bne	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @radio_mode_flags:24

	; 5. Cold boot reloads DSP (1) from persisted FRAM.
	sub.w	r0, r0
	mov.w	r0, @fms_ram_magic:24
	mov.b	r0l, @fms_mode:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_fms_menu_ops
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@fram_reads:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail:16

	; 6. Corrupt FRAM value (> 1) falls back safely to STOCK (0).
	sub.w	r0, r0
	mov.w	r0, @fms_ram_magic:24
	mov.b	#2, r0l
	mov.b	r0l, @fram_buf+1:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_fms_menu_ops
	bne	.Lfail:16

	cmp.l	er6, er7
	bne	.Lfail:16
	sub.l	er0, er0
	rts
.Lfail:
	mov.l	#1, er0
	rts
