; H8SX CPU simulator tests for Momentary Band Badge (band-badge).
	.h8300sx
	.data
	.global state, vfo_band_indices, vfo_mem_flags, qmb_flags
	.global wait_flags, swr_display_flags, radio_mode, scan_flags, tuner_flags
	.global popup_flags, splash_timer
state:             .space 4
vfo_band_indices:  .byte 0x33
vfo_mem_flags:     .byte 0x80
qmb_flags:         .byte 0x00
wait_flags:        .byte 0x00
swr_display_flags: .byte 0x00
radio_mode:        .byte 0x00
scan_flags:        .byte 0x00
tuner_flags:       .byte 0x00
popup_flags:       .byte 0x00
	.align 2
splash_timer:      .word 0x0000
	; Deliberately place frame at an odd address (matching MAIN 0xff2493)
	.byte 0x00
frame:             .space 183

	.section .rodata
exp_160m: .ascii "   160M   "
exp_80m:  .ascii "   80M    "
exp_60m:  .ascii "   60M    "
exp_40m:  .ascii "   40M    "
exp_30m:  .ascii "   30M    "
exp_20m:  .ascii "   20M    "
exp_17m:  .ascii "   17M    "
exp_15m:  .ascii "   15M    "
exp_12m:  .ascii "   12M    "
exp_10m:  .ascii "   10M    "
exp_6m:   .ascii "    6M    "
exp_mw:   .ascii "    MW    "
exp_gen:  .ascii "   GEN    "
exp_keep: .ascii "  STABLE  "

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

	; Reset frame (opcode 0x20, op_flags=0, meter_mode=0, top_center="  STABLE  ")
reset_frame:
	mov.l #frame, er1
	mov.b #0x20, r0l
	mov.b r0l, @er1
	sub.b r0l, r0l
	mov.b r0l, @(8:16, er1)
	mov.b r0l, @(13:16, er1)
	mov.l #exp_keep, er2
	mov.l #frame+153, er3
	mov.b #10, r0h
.Lrf:
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	dec.b r0h
	bne .Lrf
	rts

	; Invoke _band_badge_draw preserving ER4..ER7.
call_draw:
	mov.l #0x22334455, er5
	mov.l er7, er6
	mov.l #frame, er1
	jsr @_band_badge_draw:24
	cmp.l #0x22334455, er5
	bne .Lfail:16
	cmp.l er6, er7
	bne .Lfail:16
	rts

	; Compare 10 bytes at frame+153 against ER2; branch to .Lfail on mismatch.
check_top10:
	mov.l #frame+153, er3
	mov.b #10, r0h
.Lct:
	mov.b @er2+, r0l
	mov.b @er3+, r1l
	cmp.b r0l, r1l
	bne .Lfail:16
	dec.b r0h
	bne .Lct
	rts

	.macro expect_none
	inc.b r4l
	jsr @reset_frame:24
	jsr @call_draw:24
	mov.b @frame+8:24, r0l
	bne .Lfail:16
	mov.l #exp_keep, er2
	jsr @check_top10:24
	.endm

	.macro expect_toast label
	inc.b r4l
	jsr @reset_frame:24
	jsr @call_draw:24
	mov.b @frame+8:24, r0l
	cmp.b #2, r0l
	bne .Lfail:16
	mov.l #\label, er2
	jsr @check_top10:24
	.endm

_main:
	sub.l er4, er4

	; 1. INIT captures 40M (3) without displaying a toast.
	put vfo_band_indices, 0x33
	life 0
	expect_none
	life 1
	expect_none

	; 2. Changing VFO-B high nibble alone does not trigger.
	put vfo_band_indices, 0x93
	life 1
	expect_none

	; 3. Step through all 13 bands (0..12) and verify every 10-char toast.
	put vfo_band_indices, 0x90
	life 1
	expect_toast exp_160m

	put vfo_band_indices, 0x91
	life 1
	expect_toast exp_80m

	put vfo_band_indices, 0x92
	life 1
	expect_toast exp_60m

	put vfo_band_indices, 0x93
	life 1
	expect_toast exp_40m

	put vfo_band_indices, 0x94
	life 1
	expect_toast exp_30m

	put vfo_band_indices, 0x95
	life 1
	expect_toast exp_20m

	put vfo_band_indices, 0x96
	life 1
	expect_toast exp_17m

	put vfo_band_indices, 0x97
	life 1
	expect_toast exp_15m

	put vfo_band_indices, 0x98
	life 1
	expect_toast exp_12m

	put vfo_band_indices, 0x99
	life 1
	expect_toast exp_10m

	put vfo_band_indices, 0x9a
	life 1
	expect_toast exp_6m

	put vfo_band_indices, 0x9b
	life 1
	expect_toast exp_mw

	put vfo_band_indices, 0x9c
	life 1
	expect_toast exp_gen

	; 4. Exact 200-tick expiry.
	mov.w #199, e4
.Lage:
	mov.b #1, r0l
	sub.b r0h, r0h
	jsr @_band_badge_lifecycle:24
	dec.w #1, e4
	bne .Lage
	expect_toast exp_gen          ; still showing at tick 199
	life 1
	expect_none                   ; expired at tick 200

	; 5. Stock BAND SELECT popup clears while open and shows toast on commit.
	put vfo_band_indices, 0x93    ; 40M active
	life 1
	expect_toast exp_40m
	put popup_flags, 0x40
	life 1
	expect_none                   ; cleared while BAND SELECT open
	put popup_flags, 0x00
	put vfo_band_indices, 0x95    ; committed 20M from BAND SELECT
	life 1
	expect_toast exp_20m

	; 6. Stock BAND SELECT cancelled on same band stays quiet.
	put popup_flags, 0x40
	life 1
	expect_none
	put popup_flags, 0x00
	life 1                        ; still 20M
	expect_none

	; 7. Draw yields to TX meter frames, earlier overlays (0x67), and SWR/PLL faults.
	put vfo_band_indices, 0x99    ; 10M
	life 1
	expect_toast exp_10m

	; TX meter bit 4 in frame payload[12] (@(13, er1))
	inc.b r4l
	jsr @reset_frame:24
	mov.b #0x10, r0l
	mov.b r0l, @frame+13:24
	jsr @call_draw:24
	mov.b @frame+8:24, r0l
	bne .Lfail:16
	mov.l #exp_keep, er2
	jsr @check_top10:24

	; Earlier overlay flags (0x01, 0x02, 0x04, 0x20, 0x40)
	.irp ov,0x01,0x02,0x04,0x20,0x40
	inc.b r4l
	jsr @reset_frame:24
	mov.b #\ov, r0l
	mov.b r0l, @frame+8:24
	jsr @call_draw:24
	mov.b @frame+8:24, r0l
	cmp.b #\ov, r0l
	bne .Lfail:16
	mov.l #exp_keep, er2
	jsr @check_top10:24
	.endr

	; SWR / PLL fault flags (0x10 / 0x40)
	put swr_display_flags, 0x10
	expect_none
	put swr_display_flags, 0x40
	expect_none
	put swr_display_flags, 0x00
	expect_toast exp_10m

	; 8. F-LIST (0x80) clears active toast immediately.
	put popup_flags, 0x80
	life 1
	expect_none
	put popup_flags, 0x00
	life 1
	expect_none

	; 9. TX clears active toast and stays clear on return to RX.
	put vfo_band_indices, 0x9a    ; 6M
	life 1
	expect_toast exp_6m
	put wait_flags, 0x80
	life 1
	expect_none
	put wait_flags, 0x00
	life 1
	expect_none

	; 10. CANCEL (2) clears active toast.
	put vfo_band_indices, 0x95    ; 20M
	life 1
	expect_toast exp_20m
	life 2
	expect_none

	; 11. Memory mode suppresses while active; exit back to VFO on new band shows.
	put vfo_mem_flags, 0x40
	put vfo_band_indices, 0x93
	life 1
	expect_none
	put vfo_mem_flags, 0x80
	put vfo_band_indices, 0x94
	life 1
	expect_toast exp_30m

	; 12. Out-of-range band nibble (>12) never produces a toast.
	put vfo_band_indices, 0x9f
	life 1
	expect_none

	; 13. Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) still display; 0x89 bits suppress.
	put radio_mode, 0x02
	put vfo_band_indices, 0x95
	life 1
	expect_toast exp_20m
	put radio_mode, 0x06
	put vfo_band_indices, 0x94
	life 1
	expect_toast exp_30m
	.irp blocked,0x01,0x08,0x0c,0x80
	put radio_mode, \blocked
	life 1
	expect_none
	.endr
	put radio_mode, 0x02
	put vfo_band_indices, 0x93
	life 1
	expect_toast exp_40m
	put radio_mode, 0x00

	sub.l er0, er0
	rts

.Lfail:
	mov.b r4l, r0l
	bne .Lret
	mov.b #1, r0l
.Lret:
	rts
