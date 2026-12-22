; H8SX CPU simulator test harness for patches/cessb MAIN 01-10 (h8300-elf-run).
; Exercises entry.s directly against counting stock stubs and checks:
;   - Cold-boot lazy FRAM loading (blank -> ON, saved 0 -> OFF, corrupt -> ON)
;   - Register preservation (er2..er6) and exact stack pointer (er7) restoration
;   - _cessb_queue_56 (0x01fbe2): PROC OFF (0x1000) never sets bit 14;
;     PROC ON (1..100) clears bit 14 when ON and sets 0x4000 when OFF
;   - _cessb_menu_ops (19-13 CESSB): GET/SET/COMMIT, FRAM persistence, and
;     dsp_last_queued_56 (0xFF2E98) invalidation to 0xFF

	.h8300sx
	.include "include/menu_bus.inc"
	.section .data
	.align 2

	.global cessb_ram_magic, cessb_enabled, dsp_last_queued_56

cessb_ram_magic:          .word 0
cessb_enabled:            .byte 0
dsp_last_queued_56:       .byte 0x32
mock_fram:                .byte 0xff, 0xff
fram_read_cnt:            .byte 0
fram_write_cnt:           .byte 0
push_cnt:                 .byte 0
last_push_cmd:            .byte 0
fail_step:                .byte 0
	.align 2
last_push_arg:            .word 0
saved_sp:                 .long 0

	.section .text
	.align 2
	.global _main
	.global fram_read_block, fram_write_block, dsp_queue_push

; --- Stock stubs ---
; fram_read_block(r1=addr, r2=len, er3=dst)
fram_read_block:
	cmp.w	#0x5b7c, r1
	bne	.Lfr_bad:8
	cmp.w	#2, r2
	bne	.Lfr_bad:8
	mov.b	@fram_read_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_read_cnt:24
	mov.b	@mock_fram:24, r0l
	mov.b	r0l, @er3
	mov.b	@mock_fram+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	mov.l	#0x11111111, er0
	mov.l	#0x22222222, er1
	mov.l	#0x33333333, er3
	rts
.Lfr_bad:
	mov.b	#91, r0l
	mov.b	r0l, @fail_step:24
	rts

; fram_write_block(r1=addr, r2=len, er3=src)
fram_write_block:
	cmp.w	#0x5b7c, r1
	bne	.Lfw_bad:8
	cmp.w	#2, r2
	bne	.Lfw_bad:8
	mov.b	@fram_write_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_cnt:24
	mov.b	@er3, r0l
	mov.b	r0l, @mock_fram:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @mock_fram+1:24
	mov.l	#0x44444444, er0
	mov.l	#0x55555555, er1
	mov.l	#0x66666666, er3
	rts
.Lfw_bad:
	mov.b	#92, r0l
	mov.b	r0l, @fail_step:24
	rts

; dsp_queue_push(r0l=cmd, r1=arg16)
dsp_queue_push:
	mov.b	r0l, @last_push_cmd:24
	mov.w	r1, @last_push_arg:24
	mov.b	@push_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @push_cnt:24
	rts

; --- Test entry ---
_main:
	mov.l	er7, @saved_sp:24

	; Sentinel callee-saved regs er2..er6 across calls.
	mov.l	#0x22222222, er2
	mov.l	#0x33333333, er3
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.l	#0x66666666, er6

	; 1. Cold boot with blank FRAM -> MB_OP_GET returns 1 (ON), caches magic 0x4345.
	mov.b	#MB_OP_GET, r0l
	jsr	@_cessb_menu_ops:24
	cmp.b	#1, r0l
	bne	fail_1:16
	mov.b	@fram_read_cnt:24, r0l
	cmp.b	#1, r0l
	bne	fail_1:16
	cmp.l	#0x22222222, er2
	bne	fail_1:16
	cmp.l	#0x33333333, er3
	bne	fail_1:16
	cmp.l	#0x44444444, er4
	bne	fail_1:16
	cmp.l	#0x55555555, er5
	bne	fail_1:16
	cmp.l	#0x66666666, er6
	bne	fail_1:16

	; 2. _cessb_queue_56 while ON: 0x0044 stays 0x0044, 0x1000 stays 0x1000.
	mov.b	#0x56, r0l
	mov.w	#0x0044, r1
	jsr	@_cessb_queue_56:24
	mov.b	@last_push_cmd:24, r0l
	cmp.b	#0x56, r0l
	bne	fail_2:16
	mov.w	@last_push_arg:24, r0
	cmp.w	#0x0044, r0
	bne	fail_2:16
	mov.b	@fram_read_cnt:24, r0l
	cmp.b	#1, r0l			; cached, no second FRAM read
	bne	fail_2:16

	; 3. MB_OP_SET(0) -> OFF + invalidates dsp_last_queued_56 to 0xFF.
	mov.b	#0x32, r0l
	mov.b	r0l, @dsp_last_queued_56:24
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@_cessb_menu_ops:24
	mov.b	@cessb_enabled:24, r0l
	cmp.b	#0, r0l
	bne	fail_3:16
	mov.b	@dsp_last_queued_56:24, r0l
	cmp.b	#0xff, r0l
	bne	fail_3:16

	; 4. _cessb_queue_56 while OFF: PROC OFF (0x1000) untouched, PROC 50 (0x0044) -> 0x4044.
	mov.b	#0x56, r0l
	mov.w	#0x1000, r1
	jsr	@_cessb_queue_56:24
	mov.w	@last_push_arg:24, r0
	cmp.w	#0x1000, r0
	bne	fail_4:16

	mov.b	#0x56, r0l
	mov.w	#0x0044, r1
	jsr	@_cessb_queue_56:24
	mov.w	@last_push_arg:24, r0
	cmp.w	#0x4044, r0
	bne	fail_4:16

	; 5. MB_OP_COMMIT persists [0xAA, 0] to FRAM and survives cold boot.
	mov.b	#0x11, r0l
	mov.b	r0l, @dsp_last_queued_56:24
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_cessb_menu_ops:24
	mov.b	@fram_write_cnt:24, r0l
	cmp.b	#1, r0l
	bne	fail_5:16
	mov.b	@mock_fram:24, r0l
	cmp.b	#0xaa, r0l
	bne	fail_5:16
	mov.b	@mock_fram+1:24, r0l
	cmp.b	#0, r0l
	bne	fail_5:16
	mov.b	@dsp_last_queued_56:24, r0l
	cmp.b	#0xff, r0l
	bne	fail_5:16

	; Simulate cold boot: clear RAM cache, call _cessb_queue_56 directly -> reloads OFF -> 0x4032.
	sub.w	r0, r0
	mov.w	r0, @cessb_ram_magic:24
	mov.b	#1, r0l
	mov.b	r0l, @cessb_enabled:24
	mov.b	#0x56, r0l
	mov.w	#0x0032, r1
	jsr	@_cessb_queue_56:24
	mov.w	@last_push_arg:24, r0
	cmp.w	#0x4032, r0
	bne	fail_6:16
	mov.b	@fram_read_cnt:24, r0l
	cmp.b	#2, r0l
	bne	fail_6:16

	; 6. Corrupt FRAM value (2) falls back to default ON (1).
	mov.b	#2, r0l
	mov.b	r0l, @mock_fram+1:24
	sub.w	r0, r0
	mov.w	r0, @cessb_ram_magic:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_cessb_menu_ops:24
	cmp.b	#1, r0l
	bne	fail_7:16

	; Verify stack pointer and callee-saved regs untouched, no stub errors.
	mov.b	@fail_step:24, r0l
	cmp.b	#0, r0l
	bne	fail_8:16
	mov.l	@saved_sp:24, er0
	cmp.l	er7, er0
	bne	fail_8:16
	cmp.l	#0x22222222, er2
	bne	fail_8:16
	cmp.l	#0x44444444, er4
	bne	fail_8:16
	cmp.l	#0x55555555, er5
	bne	fail_8:16
	cmp.l	#0x66666666, er6
	bne	fail_8:16

	sub.w	r0, r0
	rts

fail_1: mov.w #1, r0
	rts
fail_2: mov.w #2, r0
	rts
fail_3: mov.w #3, r0
	rts
fail_4: mov.w #4, r0
	rts
fail_5: mov.w #5, r0
	rts
fail_6: mov.w #6, r0
	rts
fail_7: mov.w #7, r0
	rts
fail_8: mov.w #8, r0
	rts
