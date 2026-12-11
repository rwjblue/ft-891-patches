/*
 * H8SX CPU simulator test for patches/band-filters (MAIN 01-10).
 *
 * Verifies under h8300-elf-run that calling _bf_filter_reset_noop (the 2-byte
 * rts placed at stock filter_reset 0x00324a):
 *   1. Leaves all 90 bytes of a non-default working VFO record (all 6 modes'
 *      filter blocks, DNR on/off + level, CW APF, and Clarifier on/off) intact
 *      when vfo_synth_flags bit 0 is clear (normal band recall / [A/B] swap)
 *      and when bit 0 is set (cold boot).
 *   2. Preserves er0..er6 untouched across the call (zero register side
 *      effects, matching stock 0x003252 -> 0x00346e early return).
 *   3. Preserves independent per-band records across a 40m -> 20m -> 40m
 *      band-recall round trip through the 90-byte working buffer.
 */

	.h8300sx
	.text
	.global _main
_main:
	/* Seed working VFO record (90 bytes) with distinct non-default pattern 0x80..0xd9. */
	mov.l	#sim_working, er0
	mov.b	#0x80, r1l
	mov.w	#90, r2
.seed_work:
	mov.b	r1l, @er0+
	inc.b	r1l
	dec.w	#1, r2
	bne	.seed_work

	/* Mirror expected copy into sim_band40. */
	mov.l	#sim_working, er0
	mov.l	#sim_band40, er1
	mov.w	#90, r2
.copy_40:
	mov.b	@er0+, r3l
	mov.b	r3l, @er1+
	dec.w	#1, r2
	bne	.copy_40

	/* Seed sim_band20 with distinct pattern (Clarifier OFF = 0x00 at +2). */
	mov.l	#sim_band20, er0
	mov.b	#0x20, r1l
	mov.w	#90, r2
.seed_20:
	mov.b	r1l, @er0+
	inc.b	r1l
	dec.w	#1, r2
	bne	.seed_20
	sub.b	r0l, r0l
	mov.b	r0l, @sim_band20+2:32

	/* Test 1: vfo_synth_flags = 0 (band recall); verify registers er0..er6 survive. */
	sub.b	r0l, r0l
	mov.b	r0l, @sim_vfo_synth_flags:32

	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er1
	mov.l	#0x99aabbcc, er2
	mov.l	#0xddeeff00, er3
	mov.l	#0x13572468, er4
	mov.l	#0x24681357, er5
	mov.l	#0xa55a5aa5, er6

	jsr	@_bf_filter_reset_noop:24

	cmp.l	#0x11223344, er0
	bne	.fail_1:16
	cmp.l	#0x55667788, er1
	bne	.fail_1:16
	cmp.l	#0x99aabbcc, er2
	bne	.fail_1:16
	cmp.l	#0xddeeff00, er3
	bne	.fail_1:16
	cmp.l	#0x13572468, er4
	bne	.fail_1:16
	cmp.l	#0x24681357, er5
	bne	.fail_1:16
	cmp.l	#0xa55a5aa5, er6
	bne	.fail_1:16

	/* Verify all 90 bytes of sim_working still match sim_band40. */
	mov.l	#sim_working, er0
	mov.l	#sim_band40, er1
	mov.w	#90, r2
.cmp_1:
	mov.b	@er0+, r3l
	mov.b	@er1+, r3h
	cmp.b	r3l, r3h
	bne	.fail_2:16
	dec.w	#1, r2
	bne	.cmp_1

	/* Test 2: Simulate switch to 20 m (load sim_band20 -> working, call noop). */
	mov.l	#sim_band20, er0
	mov.l	#sim_working, er1
	mov.w	#90, r2
.load_20:
	mov.b	@er0+, r3l
	mov.b	r3l, @er1+
	dec.w	#1, r2
	bne	.load_20

	jsr	@_bf_filter_reset_noop:24

	mov.l	#sim_working, er0
	mov.l	#sim_band20, er1
	mov.w	#90, r2
.cmp_2:
	mov.b	@er0+, r3l
	mov.b	@er1+, r3h
	cmp.b	r3l, r3h
	bne	.fail_3:16
	dec.w	#1, r2
	bne	.cmp_2

	/* Verify Clarifier bit on 20 m remained OFF (0x00). */
	mov.b	@sim_working+2:32, r0l
	cmp.b	#0, r0l
	bne	.fail_4:16

	/* Test 3: Switch back to 40 m with cold-boot flag = 1 as well. */
	mov.b	#1, r0l
	mov.b	r0l, @sim_vfo_synth_flags:32
	mov.l	#sim_band40, er0
	mov.l	#sim_working, er1
	mov.w	#90, r2
.load_40:
	mov.b	@er0+, r3l
	mov.b	r3l, @er1+
	dec.w	#1, r2
	bne	.load_40

	jsr	@_bf_filter_reset_noop:24

	mov.l	#sim_working, er0
	mov.l	#sim_band40, er1
	mov.w	#90, r2
.cmp_3:
	mov.b	@er0+, r3l
	mov.b	@er1+, r3h
	cmp.b	r3l, r3h
	bne	.fail_5:16
	dec.w	#1, r2
	bne	.cmp_3

	/* All checks passed. */
	sub.b	r0l, r0l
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
sim_vfo_synth_flags:
	.space 2
sim_working:
	.space 90
	.align 2
sim_band40:
	.space 90
	.align 2
sim_band20:
	.space 90
