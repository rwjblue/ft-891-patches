; H8SX CPU simulator tests for Momentary Band Badge (band-badge).
	.h8300sx
	.data
	.global state, vfo_band_indices, vfo_mem_flags, qmb_flags
	.global wait_flags, radio_mode, scan_flags, tuner_flags, popup_flags, splash_timer
state:            .space 4
vfo_band_indices: .byte 0x33
vfo_mem_flags:    .byte 0x80
qmb_flags:        .byte 0x00
wait_flags:       .byte 0x00
radio_mode:       .byte 0x00
scan_flags:       .byte 0x00
tuner_flags:      .byte 0x00
popup_flags:      .byte 0x00
	.align 2
splash_timer:     .word 0x0000

	.text
	.global _main

	.macro put name, val
	mov.b #\val, r0l
	mov.b r0l, @\name:24
	.endm

	.macro life ev
	inc.b r4l
	mov.l #0x11223344, er5
	mov.l er7, er6
	mov.b #\ev, r0l
	sub.b r0h, r0h
	jsr @_band_badge_lifecycle:24
	cmp.l #0x11223344, er5
	bne .Lfail:16
	cmp.l er6, er7
	bne .Lfail:16
	.endm

	.macro expect tx, expected
	inc.b r4l
	mov.l #0x22334455, er5
	mov.l #0x66778899, er6
	mov.b #\tx, r0l
	jsr @_band_badge_draw:24
	cmp.l #0x22334455, er5
	bne .Lfail:16
	cmp.l #0x66778899, er6
	bne .Lfail:16
	cmp.l #\expected, er0
	bne .Lfail:16
	.if \expected
	mov.l er1, er1
	bne .Lfail:16                 ; must request single-row badge (er1 == 0)
	.endif
	.endm

_main:
	sub.l er4, er4

	; 1. INIT captures 40M (3) without displaying a badge.
	put vfo_band_indices, 0x33
	life 0
	expect 0, 0
	life 1
	expect 0, 0

	; 2. Changing VFO-B high nibble alone does not trigger.
	put vfo_band_indices, 0x93
	life 1
	expect 0, 0

	; 3. Step through all 13 bands (0..12) and verify every badge word.
	put vfo_band_indices, 0x90
	life 1
	expect 0, 0xc0313630          ; 0: 160
	expect 16, 0                  ; hidden on TX

	put vfo_band_indices, 0x91
	life 1
	expect 0, 0xc038304d          ; 1: 80M

	put vfo_band_indices, 0x92
	life 1
	expect 0, 0xc036304d          ; 2: 60M

	put vfo_band_indices, 0x93
	life 1
	expect 0, 0xc034304d          ; 3: 40M

	put vfo_band_indices, 0x94
	life 1
	expect 0, 0xc033304d          ; 4: 30M

	put vfo_band_indices, 0x95
	life 1
	expect 0, 0xc032304d          ; 5: 20M

	put vfo_band_indices, 0x96
	life 1
	expect 0, 0xc031374d          ; 6: 17M

	put vfo_band_indices, 0x97
	life 1
	expect 0, 0xc031354d          ; 7: 15M

	put vfo_band_indices, 0x98
	life 1
	expect 0, 0xc031324d          ; 8: 12M

	put vfo_band_indices, 0x99
	life 1
	expect 0, 0xc031304d          ; 9: 10M

	put vfo_band_indices, 0x9a
	life 1
	expect 0, 0xe0364d20          ; 10: 6M

	put vfo_band_indices, 0x9b
	life 1
	expect 0, 0xe04d5720          ; 11: MW

	put vfo_band_indices, 0x9c
	life 1
	expect 0, 0xc047454e          ; 12: GEN

	; 4. Exact 200-tick expiry.
	mov.w #199, e4
.Lage:
	mov.b #1, r0l
	sub.b r0h, r0h
	jsr @_band_badge_lifecycle:24
	dec.w #1, e4
	bne .Lage
	expect 0, 0xc047454e          ; still showing at tick 199
	life 1
	expect 0, 0                   ; expired at tick 200

	; 5. Stock BAND SELECT popup suppresses its commit transition.
	put popup_flags, 0x40
	life 1
	put popup_flags, 0x00
	put vfo_band_indices, 0x95    ; committed 20M from BAND SELECT
	life 1
	expect 0, 0

	; Next direct band change displays normally.
	put vfo_band_indices, 0x9a
	life 1
	expect 0, 0xe0364d20          ; 6M

	; 6. Stock BAND SELECT cancelled on same band does not suppress later change.
	put popup_flags, 0x40
	life 1
	expect 0, 0
	put popup_flags, 0x00
	life 1                        ; same band (10)
	put vfo_band_indices, 0x99
	life 1
	expect 0, 0xc031304d          ; 10M

	; 7. TX clears active badge and stays clear on return to RX.
	put wait_flags, 0x80
	life 1
	expect 0, 0
	put wait_flags, 0x00
	life 1
	expect 0, 0

	; 8. CANCEL (2) clears active badge.
	put vfo_band_indices, 0x95
	life 1
	expect 0, 0xc032304d
	life 2
	expect 0, 0

	; 9. Memory mode suppresses while active; exit back to VFO on new band shows.
	put vfo_mem_flags, 0x40
	put vfo_band_indices, 0x93
	life 1
	expect 0, 0
	put vfo_mem_flags, 0x80
	put vfo_band_indices, 0x94
	life 1
	expect 0, 0xc033304d          ; 30M

	; 10. Out-of-range band nibble (>12) never produces a badge.
	put vfo_band_indices, 0x9f
	life 1
	expect 0, 0

	; 11. Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) still display; 0x89 bits suppress.
	put radio_mode, 0x02
	put vfo_band_indices, 0x95
	life 1
	expect 0, 0xc032304d          ; 20M
	put radio_mode, 0x06
	put vfo_band_indices, 0x94
	life 1
	expect 0, 0xc033304d          ; 30M
	.irp blocked,0x01,0x08,0x0c,0x80
	put radio_mode, \blocked
	life 1
	expect 0, 0
	.endr
	put radio_mode, 0x02
	put vfo_band_indices, 0x93
	life 1
	expect 0, 0xc034304d          ; 40M
	put radio_mode, 0x00

	sub.l er0, er0
	rts

.Lfail:
	mov.b r4l, r0l
	bne .Lret
	mov.b #1, r0l
.Lret:
	rts
