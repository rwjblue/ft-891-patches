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
	.global boot_mute, scan, scope, popup, list_flags, special, cw_list, rx_bar
	.global sm_cfg, fram_read_block, fram_write_block
sm_cfg: .space 4
fram_buf: .byte 0xff, 0xff
	.align 2
boot_mute: .word 0
scan: .byte 0
scope: .byte 0
popup: .byte 0
list_flags: .byte 0
special: .byte 0
cw_list: .byte 0
rx_bar: .byte 255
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
	.macro expect tx, row
	inc.b r4l
	mov.b #\tx, r0l
	jsr @_badge:24
	cmp.l #\row, er0
	bne .Lfail:16
	.if \row
	mov.l er1, er1
	bne .Lfail:16
	.endif
	.endm
_main:
	mov.l er7, er6
	mov.b #1, r4l
	tick 0
	call _meter                   ; recovery sample must not seed a peak
	tick 100
	put rx_bar, 146               ; 56 columns = S9 + 10
	call _meter
	mov.b #48, r5l
.Llisten:
	tick 100
	dec.b r5l
	bne .Llisten
	put rx_bar, 0
	call _meter
	expect 0, 0
	put wait_flags, 128
	tick 1
	expect 16, 0x802b3130
	put rx_bar, 255
	call _meter
	put seq, 6                   ; brief carrier gap, display still TX
	tick 250
	put seq, 3
	tick 50
	mov.b #46, r5l
.Lkeyed:
	tick 100
	dec.b r5l
	bne .Lkeyed
	tick 99
	expect 16, 0x802b3130
	tick 1
	expect 16, 0
	tick 250
	expect 16, 0
	put seq, 0
	put wait_flags, 0
	tick 1
	tick 100
	call _meter                   ; full scale must age out
	mov.b #21, r5l
.Lold:
	tick 250
	dec.b r5l
	bne .Lold
	put rx_bar, 0
	call _meter
	put wait_flags, 128
	tick 1
	expect 16, 0xa0533020
	put wait_flags, 0
	tick 1
	tick 99
	call _meter
	put wait_flags, 128
	tick 1
	expect 16, 0
	put wait_flags, 0
	put seq, 0
	tick 1
	tick 100
	put rx_bar, 255
	call _meter
	put scope, 2
	tick 10
	put scope, 0
	put wait_flags, 128
	tick 1
	expect 16, 0
	; 1 ms fast path: 8 ms cadence resets on transient scope even across 1 ms ticks
	put wait_flags, 0
	tick 1
	tick 100
	put rx_bar, 255
	call _meter
	put scope, 2
	mov.b #8, r5l
.Lscope1ms:
	tick 1
	dec.b r5l
	bne .Lscope1ms
	put scope, 0
	put wait_flags, 128
	tick 1
	expect 16, 0
	sub.l er0, er0
	rts
.Lfail:
	mov.b r4l, r0l
	rts
