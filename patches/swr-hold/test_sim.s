	.h8300sx
	.data
	.global state, rx_hz, rx_mode, vfo, wait_flags, mode_flags, elapsed_ms, seq, phdr
state: .space 64
rx_hz: .long 14200000
rx_mode: .byte 1
vfo: .byte 128
wait_flags: .byte 0
mode_flags: .byte 0
elapsed_ms: .byte 0
seq: .byte 0
phdr: .byte 0
	.align 2
	.global forward, reflected, power_group, scale_low, scale_mid, scale_high
	.global atas, tuner, swr_flags, swr_sample
	.global sh_cfg, fram_read_block, fram_write_block
sh_cfg: .space 4
fram_buf: .byte 0xff, 0xff
	.align 2
forward: .byte 128
reflected: .byte 27
power_group: .byte 2
scale_low: .byte 0
scale_mid: .byte 128
scale_high: .byte 255
atas: .byte 0
tuner: .byte 0
swr_flags: .byte 0
	.text
fram_read_block:
	mov.b @fram_buf:24, r0l
	mov.b r0l, @er3
	mov.b @fram_buf+1:24, r0l
	mov.b r0l, @(1:16, er3)
	rts
fram_write_block:
	mov.b @er3, r0l
	mov.b r0l, @fram_buf:24
	mov.b @(1:16, er3), r0l
	mov.b r0l, @fram_buf+1:24
	rts
swr_sample:
	.include "patches/swr-meter/meter.s"
	.text
	.global _main, stock_meter, stock_task
stock_meter:
stock_task:
	mov.l #0x12345678, er0
	mov.l #0x76543210, er3
	ldc #1, ccr
	rts
	.macro put name, value
	mov.b #\value, r0l
	mov.b r0l, @\name:24
	.endm
	.macro call fn
	jsr @\fn:24
	bcc .Lfail:16
	cmp.l #0x12345678, er0
	bne .Lfail:16
	cmp.l #0x76543210, er3
	bne .Lfail:16
	cmp.l er6, er7
	bne .Lfail:16
	.endm
	.macro tick ms
	put elapsed_ms, \ms
	call _observe
	.endm
	.macro expect tx, top, bottom=0
	inc.b r4l
	mov.b #\tx, r0l
	jsr @_badge:24
	cmp.l #\top, er0
	bne .Lfail:16
	.if \top
	cmp.l #\bottom, er1
	bne .Lfail:16
	cmp.l er1, er2
	bne .Lfail:16
	.endif
	.endm
_main:
	mov.l er7, er6
	mov.b #1, r4l
	expect 0, 0
	put wait_flags, 128
	put seq, 3
	put phdr, 4
	tick 1
	put reflected, 90
	call _meter                  ; still settling
	tick 30
	put reflected, 13
	call _meter
	put reflected, 27
	call _meter
	put reflected, 15
	call _meter
	put scale_mid, 254
	put reflected, 130           ; corrected value overflows
	call _meter
	expect 16, 0
	put phdr, 0
	put seq, 6
	tick 50                      ; gate down alone is not RX
	expect 0, 0
	put phdr, 4
	put seq, 3
	put scale_mid, 128
	put reflected, 90
	tick 10                      ; another leading edge must settle
	call _meter
	tick 30
	put reflected, 0
	call _meter                  ; lower reading doesn't erase prior peak
	put phdr, 0
	put wait_flags, 0
	put seq, 0
	tick 1
	expect 0, 0xc0535752, 0xc0312e35
	mov.b #99, r5l
.Lage_hold:
	tick 100
	dec.b r5l
	bne .Lage_hold
	tick 99
	expect 0, 0xc0535752, 0xc0312e35
	tick 1
	expect 0, 0
	put wait_flags, 128
	put seq, 3
	put phdr, 4
	tick 1
	tick 30
	put scale_mid, 128
	put reflected, 0
	call _meter
	put swr_flags, 64
	tick 1
	put swr_flags, 0
	put wait_flags, 0
	put phdr, 0
	put seq, 0
	tick 1
	expect 0, 0
	; Bit 6 (Menu 16-15 = ATAS selected, idle) must still record; bit 7 (queued) must not.
	put atas, 64
	put wait_flags, 128
	put seq, 3
	put phdr, 4
	tick 1
	tick 30
	put reflected, 27
	call _meter
	put phdr, 0
	put wait_flags, 0
	put seq, 0
	tick 1
	expect 0, 0xc0535752, 0xc0312e35
	put atas, 128
	put wait_flags, 128
	put seq, 3
	put phdr, 4
	tick 1
	tick 30
	put reflected, 27
	call _meter
	put phdr, 0
	put wait_flags, 0
	put seq, 0
	tick 1
	expect 0, 0
	put atas, 0
	sub.l er0, er0
	rts
.Lfail:
	mov.b r4l, r0l
	rts
