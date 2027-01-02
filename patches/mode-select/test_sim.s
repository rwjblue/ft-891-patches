; Run the real decision and commit path against counting stock stubs.
	.h8300sx
	.data
	.global phase, key_flags, wait_flags, mox, spot, radio_mode
	.global cw_edit, tuner_active, panel_list, special_mode
	.global trigger, popup, cat_control, timer, tx_state
	.global dial_prev, dial_raw, multi_prev, multi_raw, dial_delta, grid
	.global mode_cursor, bfo, phdr, port2, mode_cursor_map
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
cw_edit: .byte 0
tuner_active: .byte 0
panel_list: .byte 0
special_mode: .byte 0
trigger: .byte 0
popup: .byte 32
cat_control: .byte 0
mem_only: .byte 0
mem_editable: .byte 1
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
sim_mode_id: .byte 0
sim_cursor_saves: .byte 0
sim_confirms: .byte 0
sim_aux_closes: .byte 0
tool_cell: .space 6
mode_cursor_map: .byte 0, 0, 1, 1, 4, 5, 2, 2, 3, 3, 5
grid: .space 110
	.text
	.global _main, stock_tick, open_timer, short_timer, step_wrap, save_cursor
	.global close_mode, close_band, dial_done, step_band, build_mode, apply_lsb, apply_usb
	.global stock_lsb, stock_usb_or_other, mode_is_memory_only, active_mem_editable
	.global allows_bfo, standard_usb, pitch_shift
	.global prepare_mode, beep, beep_long_hold_confirm, refresh, save_menu
	.global vfo_load_rx, get_operating_mode_id, panel_popup_aux_close
open_timer:
short_timer:
step_wrap:
dial_done:
step_band:
build_mode:
beep:
refresh:
pitch_shift:
vfo_load_rx:
	rts
save_cursor:
	mov.b @sim_cursor_saves:24, r0l
	inc.b r0l
	mov.b r0l, @sim_cursor_saves:24
	rts
beep_long_hold_confirm:
	mov.b @sim_confirms:24, r0l
	inc.b r0l
	mov.b r0l, @sim_confirms:24
	rts
panel_popup_aux_close:
	bclr #3, @popup:24
	mov.b @sim_aux_closes:24, r0l
	inc.b r0l
	mov.b r0l, @sim_aux_closes:24
	rts
get_operating_mode_id:
	mov.b @sim_mode_id:24, r0l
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
mode_is_memory_only:
	bld #0, @mem_only:24
	rts
active_mem_editable:
	bld #0, @mem_editable:24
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
	; Only fixed 11-07 in a BFO-eligible VFO context dispatches to stock SSB tails.
	; Non-VFO contexts (allowed=0) and VFO AUTO (0xa6) keep the stored SSB ID directly.
	.irp setting,0xa4,0xa5,0xa6,0xa7
	put bfo, \setting
	put allowed, 0
	matrix 0, 0
	put allowed, 1
	.if \setting == 0xa6
	matrix 0, 0
	.else
	matrix 1, 2
	.endif
	.endr
	put bfo, 0xa6
	; Pitch sees the stock standard for both SSB arguments in VFO AUTO and in
	; non-VFO contexts (even when 11-07 is fixed), and raw arguments only when
	; a fixed 11-07 override governs VFO.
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
	put allowed, 0
	mov.w #0x8001, r0
	jsr @_pitch_shift
	cmp.w #0x0000, r0
	bne .Lfail:16
	mov.w #0x0201, r0
	jsr @_pitch_shift
	cmp.w #0x0200, r0
	bne .Lfail:16
	put allowed, 1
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
	; Non-VFO editable context (QMB / M-CH->MT / MT / PMS-MT): SSB SIDEBAND
	; opens and applies LSB/USB cleanly without overwriting a fixed 11-07.
	put allowed, 0
	put mem_only, 1
	put mem_editable, 1
	put bfo, 0xa4
	put applied, 0xff
	bset #5, @popup:24
	jsr @_select_open
	click
	check phase, 3
	put phase, 2
	click
	check applied, 1
	check saved, 2
	check bfo, 0xa4
	check popup, 0
	; Read-only M-CH (5 MHz / EMG): skips SSB SIDEBAND and falls through to stock.
	put mem_editable, 0
	bset #5, @popup:24
	jsr @_select_open
	click
	check popup, 0
	put mem_only, 0
	put mem_editable, 1
	put allowed, 1
	put bfo, 0xa6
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
	bset #7, @port2:24

	; _select_tool: DRAW writes [4, 'M', 'O', 'D', 'E', ' '].
	mov.l #tool_cell, er1
	sub.b r0l, r0l
	jsr @_select_tool
	check tool_cell, 4
	check tool_cell+1, 'M'
	check tool_cell+2, 'O'
	check tool_cell+3, 'D'
	check tool_cell+4, 'E'
	check tool_cell+5, ' '

	; _select_tool: SELECT returns CLOSE (0x5258) without opening MODE SELECT.
	mov.b #1, r0l
	jsr @_select_tool
	cmp.w #0x5258, r0
	bne .Lfail:16
	check popup, 0

	; _select_tool: SHORTCUT (r0l == 8) opens MODE SELECT, closes aux popup,
	; maps CW-L (mode 3) -> cursor 1, saves cursor, beeps, and returns 0.
	put popup, 0x08
	put trigger, 0
	put sim_mode_id, 3
	put sim_cursor_saves, 0
	put sim_confirms, 0
	put sim_aux_closes, 0
	put phase, 2
	mov.b #8, r0l
	jsr @_select_tool
	mov.w r0, r0
	bne .Lfail:16
	check popup, 0x20
	check phase, 0xff
	check trigger, 4
	check mode_cursor, 1
	check sim_cursor_saves, 1
	check sim_confirms, 1
	check sim_aux_closes, 1

	; _select_tool: blocked when another popup (MODE SELECT already open), TX,
	; Menu, CW edit, panel list, special mode, scope, or active port2 PTT.
	put sim_confirms, 0
	mov.b #8, r0l              ; popup == 0x20 already open
	jsr @_select_tool
	check sim_confirms, 0
	put popup, 0
	put tx_state, 1
	mov.b #8, r0l
	jsr @_select_tool
	check popup, 0
	put tx_state, 0
	put radio_mode, 0x08
	mov.b #8, r0l
	jsr @_select_tool
	check popup, 0
	put radio_mode, 0x06       ; stale post-Menu-edit bits still allow open!
	put sim_mode_id, 9         ; DATA-U -> cursor 3
	mov.b #7, r0l              ; RUN_RX
	jsr @_select_tool
	check popup, 0x20
	check mode_cursor, 3
	check sim_confirms, 1
	put radio_mode, 0
	put popup, 0
	put tuner_active, 2        ; scope active -> blocked
	mov.b #8, r0l
	jsr @_select_tool
	check popup, 0
	put tuner_active, 0
	bclr #7, @port2:24         ; PTT line active -> blocked
	mov.b #8, r0l
	jsr @_select_tool
	check popup, 0
	bset #7, @port2:24

	cmp.l #0x56789abc, er4
	bne .Lfail
	cmp.l er6, er7
	bne .Lfail
	sub.b r0l, r0l
	rts
.Lfail:
	mov.b #1, r0l
	rts
