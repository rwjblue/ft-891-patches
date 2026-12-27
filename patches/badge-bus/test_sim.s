	.h8300sx
	.data
	.global badge_slots, last_position, radio_mode, tuner_flags, volt_hook_target
badge_slots: .long first, -1, 0x40001, 0x60000, -1, -1, -1, -1
last_position: .byte 255,0,0,0,0,0,0,0
radio_mode: .byte 0
tuner_flags: .byte 0
volt_hook_target: .word 0
	.byte 0
opcode: .byte 0x20
payload: .space 182
	.align 2
first:
	mov.l #0xc0535752, er0
	mov.l #0xc0312e35, er1
	mov.l er1, er2
	rts
second:
	mov.l #0xe0533720, er0
	sub.l er1, er1
	rts

	.text
	.global _main
	.macro call
	mov.l #opcode, er1
	jsr @_badge_frame:24
	cmp.l er7, er6
	bne .Lbad:16
	.endm
	.macro check offset, expected
	mov.l @payload+\offset:24, er0
	cmp.l #\expected, er0
	bne .Lbad:16
	.endm
	.macro set offset, value
	mov.l #\value, er0
	mov.l er0, @payload+\offset:24
	.endm
_main:
	mov.l er7, er6
	call
	; Default placement prefers right column R2/R3 (88, 92).
	check 88, 0xc0535752
	check 92, 0xc0312e35
	; NAR occupies R2, FST occupies R4, and voltmeter reserves R0: no right pair fits,
	; so first falls back to left column L1/L2 (60, 64) while single-row second takes R3 (92).
	set 88, 0xc04e4152
	set 92, 0
	set 96, 0xc0465354
	mov.w #0xf130, r0
	mov.w r0, @volt_hook_target:24
	mov.l #second, er0
	mov.l er0, @badge_slots+4:24
	call
	check 88, 0xc04e4152
	check 92, 0xe0533720
	check 96, 0xc0465354
	check 60, 0xc0535752
	check 64, 0xc0312e35
	; Right column opens again, but sticky prior placements L1/L2 and R3 still fit.
	set 60, 0
	set 64, 0
	set 88, 0
	set 92, 0
	set 96, 0
	call
	check 60, 0xc0535752
	check 64, 0xc0312e35
	check 92, 0xe0533720
	; Fill all except R0 and R1. A voltage call leaves only R1.
	set 56, -1
	set 60, -1
	set 64, -1
	set 68, -1
	set 72, -1
	set 88, -1
	set 92, -1
	set 96, -1
	call
	check 80, 0
	check 84, 0xc0312e35
	check 76, 0
	check 100, 0
	; A top-right overlay masks both. A top-center warning masks all.
	set 84, 0
	mov.b #4, r0l
	mov.b r0l, @payload+7:24
	call
	check 84, 0
	set 88, 0
	set 92, 0
	mov.b #2, r0l
	mov.b r0l, @payload+7:24
	call
	check 88, 0
	check 92, 0
	; Popup gone: scope reuse and alignment must still be left alone.
	sub.b r0l, r0l
	mov.b r0l, @payload+7:24
	mov.b #2, r0l
	mov.b r0l, @tuner_flags:24
	call
	check 88, 0
	check 92, 0
	sub.b r0l, r0l
	mov.b r0l, @tuner_flags:24
	mov.b #0x80, r0l
	mov.b r0l, @radio_mode:24
	call
	check 88, 0
	check 92, 0
	; Slot 4 (index 4, offset +16) dispatches on an open operating frame -> R2 (88).
	sub.b r0l, r0l
	mov.b r0l, @radio_mode:24
	mov.l #-1, er0
	mov.l er0, @badge_slots:24
	mov.l er0, @badge_slots+4:24
	mov.l #second, er0
	mov.l er0, @badge_slots+16:24
	set 60, 0
	set 64, 0
	set 88, 0
	set 92, 0
	call
	check 88, 0xe0533720
	sub.l er0, er0
	rts
.Lbad:
	mov.b #1, r0l
	rts
