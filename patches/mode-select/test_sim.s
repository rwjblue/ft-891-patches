; Run the real decision and commit path against counting stock stubs.
	.h8300sx
	.data
	.global phase, key_flags, wait_flags, mox, spot, radio_mode
	.global trigger, popup, cat_control, timer, tx_state
	.global dial_prev, dial_raw, multi_prev, multi_raw, dial_delta, grid
	.global mode_cursor, bfo, phdr, port2
	.align 2
phase: .byte 2
	.align 2
timer: .word 0
dial_delta: .word 60
key_flags: .byte 0
wait_flags: .byte 0
mox: .byte 0
spot: .byte 0
radio_mode: .byte 0
trigger: .byte 0
popup: .byte 32
cat_control: .byte 0
plain: .byte 1
allowed: .byte 1
standard: .byte 1
dispatched: .byte 0
tx_state: .byte 0
dial_prev: .byte 0
dial_raw: .byte 20
multi_prev: .byte 0
multi_raw: .byte 4
mode_cursor: .byte 0
bfo: .byte 0xa4
phdr: .byte 0
port2: .byte 0xff
applied: .byte 0xff
saved: .byte 0
permit: .byte 0
grid: .space 110
	.text
	.global _main, stock_tick, open_timer, short_timer, step_wrap, save_cursor
	.global close_mode, close_band, dial_done, step_band, build_mode, apply_lsb, apply_usb
	.global stock_lsb, stock_usb_or_other, plain_vfo, allows_bfo, standard_usb, pitch_shift
	.global prepare_mode, beep, refresh, save_menu
open_timer:
short_timer:
step_wrap:
save_cursor:
dial_done:
step_band:
build_mode:
beep:
refresh:
pitch_shift:
	rts
stock_tick:                        ; visible to checks: the list closes
	sub.b r0l, r0l
	mov.b r0l, @popup:24
	rts
close_mode:
close_band:
	bclr #5, @popup:24
	rts
prepare_mode:
	bld #0, @permit:24
	rts
plain_vfo:
	bld #0, @plain:24
	rts
allows_bfo:
	bld #0, @allowed:24
	rts
standard_usb:
	bld #0, @standard:24
	rts
stock_lsb:
	bset #0, @dispatched:24
	rts
stock_usb_or_other:
	bset #1, @dispatched:24
	rts
apply_lsb:
	sub.b r0l, r0l
	bra .Lapplied
apply_usb:
	mov.b #1, r0l
.Lapplied:
	mov.b r0l, @applied:24
	rts
save_menu:
	mov.b @saved:24, r0l
	inc.b r0l
	mov.b r0l, @saved:24
	rts
	.macro check addr, expected
	mov.b @\addr:24, r0l
	cmp.b #\expected, r0l
	bne .Lfail:16
	.endm
	.macro click
	sub.w r0, r0
	jsr @_select_key
	cmp.b #1, r0l
	bne .Lfail:16
	.endm
	.macro put addr, value
	mov.b #\value, r0l
	mov.b r0l, @\addr:24
	.endm
	.macro effective mode, expected
	put dispatched, 0
	mov.l #(0x1234ab00 + \mode), er0
	jsr @_effective_mode
	cmp.l #(0x1234ab00 + \mode), er0
	bne .Lfail:16
	check dispatched, \expected
	.endm
	.macro matrix lsb, usb
	effective 0, \lsb
	effective 1, \usb
	.irp id,2,3,4,5,6,7,8,9,10
	effective \id, 2
	.endr
	.endm
	.macro choose cell, mode, saves
	bset #5, @popup:24
	jsr @_select_open
	click
	put phase, \cell
	click
	check applied, \mode
	check saved, \saves
	check bfo, 0xa6
	check popup, 0
	.endm
_main:
	mov.l er7, er6
	mov.l #0x56789abc, er4
	; The two stock tails are distinct. Only eligible AUTO SSB skips them.
	.irp setting,0xa4,0xa5,0xa6,0xa7
	put bfo, \setting
	put allowed, 0
	matrix 1, 2
	put allowed, 1
	.if \setting == 0xa6
	matrix 0, 0
	.else
	matrix 1, 2
	.endif
	.endr
	put bfo, 0xa6
	put plain, 0
	effective 0, 1
	effective 1, 2
	put plain, 1
	; Pitch sees the stock standard for both SSB arguments, not the flip.
	mov.w #0x8001, r0
	jsr @_pitch_shift
	cmp.w #0x0101, r0
	bne .Lfail:16
	put standard, 0
	mov.w #0x0201, r0
	jsr @_pitch_shift
	cmp.w #0x0200, r0
	bne .Lfail:16
	put bfo, 0xa4
	mov.w #0x0201, r0
	jsr @_pitch_shift
	cmp.w #0x0201, r0
	bne .Lfail:16
	jsr @_select_open
	check phase, 0xff
	check dial_delta+1, 0
	check dial_prev, 20
	check multi_prev, 4
	click
	check phase, 3
	check timer, 1
	check timer+1, 44
	check key_flags, 1
	mov.w #0x0100, r0
	jsr @_select_key
	check phase, 3
	jsr @_select_frame
	check grid, 1
	check grid+1, 10
	check grid+25, 4
	click                       ; mode validation denied
	check saved, 0
	check applied, 0xff
	check bfo, 0xa4
	bset #0, @permit:24
	choose 3, 0, 1             ; explicit AUTO click, forced USB cleared
	choose 2, 1, 1             ; no extra Menu writes while AUTO
	choose 0, 0, 1
	put standard, 1
	put bfo, 0xa5
	choose 1, 1, 2             ; AUTO after turning, forced LSB cleared
	bset #5, @popup:24
	jsr @_select_open
	click
	; No click pending: the list stays open and nothing counts down.
	jsr @_select_tick
	jsr @_select_tick
	check timer, 1
	check timer+1, 44
	check popup, 32
	put key_flags, 0
	put applied, 0xff
	mov.w #11, r0              ; BAND accepts AUTO, just like MULTI
	jsr @_select_key
	cmp.b #1, r0l
	bne .Lfail:16
	check popup, 0
	check key_flags, 1
	check applied, 1
	check saved, 2
	mov.w #11, r0              ; no list: BAND stays stock
	jsr @_select_key
	mov.b r0l, r0l
	bne .Lfail:16
	bset #5, @popup:24
	jsr @_select_open
	click
	; Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) keep popup open.
	.irp allowed,0x02,0x04,0x06
	put radio_mode, \allowed
	jsr @_select_tick
	check popup, 32
	check phase, 3
	.endr
	; Guarded bits (0x01 reset, 0x08 menu, 0x0c menu edit, 0x80 align) abort.
	.irp blocked,0x01,0x08,0x0c,0x80
	bset #5, @popup:24
	jsr @_select_open
	put radio_mode, \blocked
	jsr @_select_tick
	check popup, 0
	check phase, 0xff
	.endr
	put radio_mode, 0x00
	bset #5, @popup:24
	jsr @_select_open
	click
	bclr #7, @port2:24         ; interrupt an open list
	jsr @_select_tick
	check popup, 0
	check phase, 0xff
	check saved, 2
	cmp.l #0x56789abc, er4
	bne .Lfail
	cmp.l er6, er7
	bne .Lfail
	sub.b r0l, r0l
	rts
.Lfail:
	mov.b #1, r0l
	rts
