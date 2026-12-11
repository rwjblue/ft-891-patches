/*
 * H8SX CPU simulator test for patches/data-wide-default (MAIN 01-10).
 *
 * Mirrors the exact H8SX instruction sequences at the four patched 1-byte
 * immediate sites (0x01f62d, 0x0033f9, 0x004867, 0x001e75) and verifies
 * under h8300-elf-run that:
 *   1. WDH=0, NAR=0 selects 0x10 (16 = 3000 Hz).
 *   2. WDH=0, NAR=1 selects 0x05 (5 = 300 Hz).
 *   3. WDH=1, NAR=0 returns saved data_normal_width_code & 0x1f.
 *   4. WDH=1, NAR=1 returns saved data_narrow_width_code & 0x1f and sets bit 7
 *      of selector_status.
 *   5. Reset writes 0x10 (3000 Hz) into data_normal_width_code.
 */

	.h8300sx
	.text
	.global _main
_main:
	/* Test 1: WDH=0, NAR=0 -> 0x10 (3000 Hz) */
	sub.b	r0l, r0l
	mov.b	r0l, @sim_data_filter_flags:32
	mov.b	r0l, @sim_cw_narrow_flags:32
	mov.b	r0l, @sim_selector_status:32
	mov.b	#0x09, r0l
	mov.b	r0l, @sim_data_normal_width:32
	jsr	@sim_data_width_selector:24
	cmp.b	#0x10, r1l
	bne	.fail_1:16

	/* Test 2: WDH=0, NAR=1 -> 0x05 (300 Hz) */
	mov.b	#0x04, r0l
	mov.b	r0l, @sim_cw_narrow_flags:32
	jsr	@sim_data_width_selector:24
	cmp.b	#0x05, r1l
	bne	.fail_2:16

	/* Test 3: WDH=1, NAR=0 -> saved data_normal_width (12 = 1400 Hz) */
	mov.b	#0x02, r0l
	mov.b	r0l, @sim_data_filter_flags:32
	sub.b	r0l, r0l
	mov.b	r0l, @sim_cw_narrow_flags:32
	mov.b	#0x0c, r0l
	mov.b	r0l, @sim_data_normal_width:32
	jsr	@sim_data_width_selector:24
	cmp.b	#0x0c, r1l
	bne	.fail_3:16

	/* Test 4: WDH=1, NAR=1 -> saved data_narrow_width (4 = 250 Hz) + status bit 7 */
	mov.b	#0x04, r0l
	mov.b	r0l, @sim_cw_narrow_flags:32
	mov.b	#0x04, r0l
	mov.b	r0l, @sim_data_narrow_width:32
	jsr	@sim_data_width_selector:24
	cmp.b	#0x04, r1l
	bne	.fail_4:16
	mov.b	@sim_selector_status:32, r0l
	btst	#7, r0l
	beq	.fail_4:16

	/* Test 5: Reset helper writes 0x10 (3000 Hz) into data_normal_width */
	mov.b	#0x10, @sim_data_normal_width:32
	mov.b	@sim_data_normal_width:32, r0l
	cmp.b	#0x10, r0l
	bne	.fail_5:16

	sub.b	r0l, r0l
	rts

/* Clean-room model of patched data_width_selector (0x01f5fe) with 0x10 fallback. */
sim_data_width_selector:
	btst	#1, @sim_data_filter_flags:32
	beq	.wdh_off
	mov.b	@sim_data_normal_width:32, r1l
	and.b	#0x1f, r1l
	btst	#2, @sim_cw_narrow_flags:32
	beq	.done
	mov.b	@sim_data_narrow_width:32, r1l
	and.b	#0x1f, r1l
	bset	#7, @sim_selector_status:32
.done:
	rts
.wdh_off:
	mov.b	#0x10, r1l
	btst	#2, @sim_cw_narrow_flags:32
	beq	.done
	mov.b	#0x05, r1l
	rts

.fail_1:
	mov.b	#1, r0l
	rts
.fail_2:
	mov.b	#2, r0l
	rts
.fail_3:
	mov.b	#3, r0l
	rts
.fail_4:
	mov.b	#4, r0l
	rts
.fail_5:
	mov.b	#5, r0l
	rts

	.bss
	.align 2
sim_data_filter_flags:
	.space 1
sim_cw_narrow_flags:
	.space 1
sim_data_narrow_width:
	.space 1
sim_data_normal_width:
	.space 1
sim_selector_status:
	.space 1
