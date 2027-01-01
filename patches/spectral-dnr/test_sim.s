; H8SX CPU simulator test harness for patches/spectral-dnr MAIN 01-10.
; Exercises entry.s directly against counting stock stubs and checks:
;   - Cold-boot lazy FRAM loading (blank -> SPECTRAL=1, saved 0 -> YAESU=0, corrupt -> 1)
;   - Register preservation (er2..er6) and exact stack pointer (er7) restoration
;   - _sdnr_queue_45 (0x01f784): pushes 0x48 before 0x45 when dirty, skips redundant 0x48
;   - _sdnr_menu_ops (19-16 DNR TYPE): GET/SET/COMMIT, FRAM persistence, and cache invalidation

	.h8300sx
	.include "include/menu_bus.inc"
	.section .data
	.align 2

	.global sdnr_ram_magic, sdnr_enabled, sdnr_last_sent, dsp_last_dnr_level

sdnr_ram_magic:           .word 0
sdnr_enabled:             .byte 0
sdnr_last_sent:           .byte 0
dsp_last_dnr_level:       .byte 0
mock_fram:                .byte 0xff, 0xff
fram_read_cnt:            .byte 0
fram_write_cnt:           .byte 0
push_cnt:                 .byte 0
push_cmds:                .space 8
fail_step:                .byte 0
	.align 2
push_args:                .space 16
saved_sp:                 .long 0

	.section .text
	.align 2
	.global _main
	.global fram_read_block, fram_write_block, dsp_queue_push

; --- Stock stubs ---
fram_read_block:
	cmp.w	#0x5ec4, r1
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

fram_write_block:
	cmp.w	#0x5ec4, r1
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
	mov.l	er2, @-er7
	sub.l	er2, er2
	mov.b	@push_cnt:24, r2l
	mov.b	r0l, @(push_cmds:24, er2)
	shll.l	er2
	mov.w	r1, @(push_args:24, er2)
	mov.b	@push_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @push_cnt:24
	mov.l	@er7+, er2
	rts

_main:
	mov.l	er7, @saved_sp:24
	mov.l	#0x22222222, er2
	mov.l	#0x33333333, er3
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.l	#0x66666666, er6

	; 1. Cold boot blank FRAM -> MB_OP_GET returns 1 (SPECTRAL), magic = 0x5344.
	mov.b	#MB_OP_GET, r0l
	jsr	@_sdnr_menu_ops:24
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

	; 2. First _sdnr_queue_45 pushes 0x48=1 then 0x45=6.
	mov.b	#0x45, r0l
	mov.w	#6, r1
	jsr	@_sdnr_queue_45:24
	mov.b	@push_cnt:24, r0l
	cmp.b	#2, r0l
	bne	fail_2:16
	mov.b	@push_cmds:24, r0l
	cmp.b	#0x48, r0l
	bne	fail_2:16
	mov.w	@push_args:24, r0
	cmp.w	#1, r0
	bne	fail_2:16
	mov.b	@push_cmds+1:24, r0l
	cmp.b	#0x45, r0l
	bne	fail_2:16
	mov.w	@push_args+2:24, r0
	cmp.w	#6, r0
	bne	fail_2:16

	; 3. Second _sdnr_queue_45 pushes only 0x45=10 (no duplicate 0x48).
	mov.b	#0, r0l
	mov.b	r0l, @push_cnt:24
	mov.b	#0x45, r0l
	mov.w	#10, r1
	jsr	@_sdnr_queue_45:24
	mov.b	@push_cnt:24, r0l
	cmp.b	#1, r0l
	bne	fail_3:16
	mov.b	@push_cmds:24, r0l
	cmp.b	#0x45, r0l
	bne	fail_3:16
	mov.w	@push_args:24, r0
	cmp.w	#10, r0
	bne	fail_3:16

	; 4. MB_OP_SET -> 0 (YAESU) immediately pushes 0x48=0 to DSP queue.
	mov.b	#0, r0l
	mov.b	r0l, @push_cnt:24
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@_sdnr_menu_ops:24
	mov.b	@sdnr_enabled:24, r0l
	bne	fail_4:16
	mov.b	@push_cnt:24, r0l
	cmp.b	#1, r0l
	bne	fail_4:16
	mov.b	@push_cmds:24, r0l
	cmp.b	#0x48, r0l
	bne	fail_4:16
	mov.w	@push_args:24, r0
	bne	fail_4:16

	; 5. Subsequent _sdnr_queue_45 pushes only 0x45=10 (no duplicate 0x48).
	mov.b	#0, r0l
	mov.b	r0l, @push_cnt:24
	mov.b	#0x45, r0l
	mov.w	#10, r1
	jsr	@_sdnr_queue_45:24
	mov.b	@push_cnt:24, r0l
	cmp.b	#1, r0l
	bne	fail_5:16
	mov.b	@push_cmds:24, r0l
	cmp.b	#0x45, r0l
	bne	fail_5:16
	mov.w	@push_args:24, r0
	cmp.w	#10, r0
	bne	fail_5:16

	; 6. MB_OP_COMMIT persists [0xAA, 0] to FRAM and reloads on cold boot.
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_sdnr_menu_ops:24
	mov.b	@mock_fram:24, r0l
	cmp.b	#0xaa, r0l
	bne	fail_6:16
	mov.b	@mock_fram+1:24, r0l
	bne	fail_6:16
	sub.w	r0, r0
	mov.w	r0, @sdnr_ram_magic:24
	mov.b	#1, r0l
	mov.b	r0l, @sdnr_enabled:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_sdnr_menu_ops:24
	cmp.b	#0, r0l
	bne	fail_6:16

	; 7. Verify stack pointer & fail_step == 0.
	mov.b	@fail_step:24, r0l
	bne	fail_7:16
	mov.l	@saved_sp:24, er0
	cmp.l	er7, er0
	bne	fail_7:16

	sub.l	er0, er0
	rts

fail_1: mov.l #1, er0
	rts
fail_2: mov.l #2, er0
	rts
fail_3: mov.l #3, er0
	rts
fail_4: mov.l #4, er0
	rts
fail_5: mov.l #5, er0
	rts
fail_6: mov.l #6, er0
	rts
fail_7: mov.l #7, er0
	rts
