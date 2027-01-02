; Sparse table, last slot, cancellation, failure with a legacy input bus.
	.h8300sx
	.data
	.global fp_tools, fp_tools_ext, fp_active, fp_count, fp_cursor, key_bus_api
	.global popup, key_flags, held_keys, radio_mode, cw_edit, panel_list
	.global special_mode, wait_flags, tx_seq, stock_page, grid
fp_tools: .long -1, tool, 0, 0x40001, 0x60000, tool
fp_tools_ext: .long -1, -1, -1, -1, -1, -1
	.global fp_descriptors, fp_descriptors_ext, fp_press, fp_feedback, fp_slot, fp_notice
	.global fp_f_cue, menu_fm_rec_atas_flags, key_dispatch_state, active_key_code, key_hold_timer
	.global skp_marker, skp_bind
	.global fav_bind_marker, fav_bind_mods
	.global fk_multi_marker, fk_multi_valid, fk_multi_bind
	.global beep_long_hold_confirm
fp_descriptors:
	.space 8
	.byte 0xa1, 1, 5
	.ascii "FIRST"
	.space 24
	.byte 0xa2, 1, 5
	.ascii "OTHER"
	.byte 0xa0, 1, 4
	.ascii "MODS "
fp_descriptors_ext:
	.space 48
fp_press: .byte 0
fp_feedback: .byte 0
fp_slot: .byte 0
fp_notice: .byte 0
fp_f_cue: .byte 0
menu_fm_rec_atas_flags: .byte 0
key_dispatch_state: .byte 0
active_key_code: .byte 0
key_hold_timer: .byte 200
fram_170_saves: .byte 0
skp_marker: .long -1
fav_bind_marker: .long -1
fk_multi_marker: .long -1
key_bus_api: .long 0
held_keys: .long 0

tool:
	cmp.b #0, r0l
	beq .Ldraw
	mov.b r0l, @picked:24
	sub.l er2, er2             ; callback scratch, not a preserved pointer
	cmp.b #7, r0l
	bne .Lresult
	btst #7, @popup:24
	beq .Lresult
	bclr #0, @picked:24        ; RUN_RX arrived before close
.Lresult:
	mov.w @request:24, r0
	rts
.Ldraw:
	mov.b #5, r0l
	mov.b r0l, @er1
	rts
	.align 2
request: .word 0x5047
fp_active: .byte 0
fp_cursor: .byte 0
fp_count: .byte 0
	.global fp_timer
fp_timer: .byte 0
popup: .byte 0x80
key_flags: .byte 0
radio_mode: .byte 0
cw_edit: .byte 0
panel_list: .byte 0
special_mode: .byte 0
wait_flags: .byte 0
tx_seq: .byte 0
stock_page: .byte 2
clicks: .byte 0
confirms: .byte 0
fav_bound_slot: .byte 0xff
fav_bound_code: .byte 0
multi_bound_code: .byte 0
multi_allow_pwr: .byte 0
picked: .byte 0
bound: .byte 0
grid: .space 109
	.text
	.global stock_page_save, stock_build_grid, beep_key_click, fram_write_byte, _main
fram_write_byte:
	cmp.w #0x0171, r1
	bne .Lfail:16
	mov.b @fram_170_saves:24, r0l
	inc.b r0l
	mov.b r0l, @fram_170_saves:24
	rts
beep_key_click:
	mov.b @clicks:24, r0l
	inc.b r0l
	mov.b r0l, @clicks:24
	rts
beep_long_hold_confirm:
	mov.b @confirms:24, r0l
	inc.b r0l
	mov.b r0l, @confirms:24
	rts
fav_bind_mods:
	cmp.b #2, r1l
	bhi .Lfb_no
	cmp.b #0xa0, r1h
	blo .Lfb_no
	cmp.b #0xbf, r1h
	bhi .Lfb_no
	mov.b r1l, @fav_bound_slot:24
	mov.b r1h, @fav_bound_code:24
	mov.b #1, r0l
	rts
.Lfb_no:
	sub.b r0l, r0l
	rts
fk_multi_valid:
	cmp.b #0xa0, r0l
	blo .Lmv_no
	cmp.b #0xbf, r0l
	bhi .Lmv_no
	mov.b @multi_allow_pwr:24, r0l
	rts
.Lmv_no:
	sub.b r0l, r0l
	rts
fk_multi_bind:
	cmp.b #0xa0, r1h
	blo .Lmv_no
	cmp.b #0xbf, r1h
	bhi .Lmv_no
	mov.b r1h, @multi_bound_code:24
	mov.b #1, r0l
	rts
skp_bind:
	mov.b r0l, @bound:24
	mov.w #0x0102, r0
	rts
stock_page_save:
stock_build_grid:
	rts
	.macro check addr, expected
	mov.b @\addr:24, r0l
	cmp.b #\expected, r0l
	bne .Lfail:16
	.endm
_main:
	sub.w r0, r0
	jsr @_fp_event
	check fp_count, 0
	mov.l #0x4b425431, er0
	mov.l er0, @key_bus_api:24
	sub.w r0, r0
	jsr @_fp_event
	check fp_count, 2
	sub.w r0, r0
	jsr @_fp_cycle
	check stock_page, 2
	check fp_active, 1
	mov.w #0x0404, r0
	jsr @_fp_turn
	check fp_cursor, 1
	jsr @_fp_frame
	check grid, 1
	check grid+1, 5
	check grid+19, 5
	check grid+25, 5
	check picked, 0
	sub.w r0, r0
	jsr @_fp_key
	check picked, 1
	check key_flags, 1
	check fp_active, 2
	check fp_timer, 120
	; Opening hold, repeat and release are not child actions.
	mov.w #0x0200, r0
	jsr @_fp_key
	mov.w #0x0400, r0
	jsr @_fp_key
	mov.w #0x0100, r0
	jsr @_fp_key
	mov.w #0x0500, r0
	jsr @_fp_key
	check picked, 1
	check fp_active, 2
	; A fresh press arms the action. Another key disarms it.
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	sub.w r0, r0
	jsr @_fp_key
	check fp_active, 3
	mov.w #0x0306, r0
	jsr @_fp_key
	mov.w #0x0100, r0
	jsr @_fp_key
	check fp_active, 2
	check picked, 1
	; Short F backs up one level (picker) without losing the tool cursor.
	mov.w #0x0101, r0
	jsr @_fp_key
	check fp_active, 1
	check fp_cursor, 1
	check popup, 0x80
	; Preview turns go to the child; F synchronously notifies it exactly
	; on exit, without waiting for a lifecycle tick or a display frame.
	mov.w #0x5056, r0
	mov.w r0, @request:24
	sub.w r0, r0
	jsr @_fp_key
	check fp_active, 4
	sub.l er0, er0
	mov.l er0, @held_keys:24
	jsr @_fp_turn
	check picked, 3
	check fp_cursor, 1
	mov.w #0x0101, r0
	jsr @_fp_key
	check picked, 6
	check fp_active, 1
	sub.b r0l, r0l
	mov.b r0l, @key_flags:24
	mov.b #2, r0l
	mov.b r0l, @held_keys:24
	jsr @_fp_event
	check key_flags, 1
	check fp_active, 0
	check popup, 0
	; SELECT returning RX closes both grid states, not the key gesture.
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	sub.w r0, r0
	mov.b r0l, @key_flags:24
	jsr @_fp_cycle
	mov.w #0x5258, r0
	mov.w r0, @request:24
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	sub.w r0, r0
	jsr @_fp_key
	cmp.b #1, r0l
	bne .Lfail:16
	check picked, 7
	check fp_active, 0
	check key_flags, 1
	check popup, 0
	check stock_page, 2
	; Lookup skips sparse slots; revoked policy and missing tools have no
	; label. No query, page open or bind ever invokes the current cursor.
	mov.l er7, er6
	mov.w #0xa2, r0
	jsr @_fp_action
	cmp.l #fp_descriptors+42, er1
	bne .Lfail:16
	mov.w #0xa3, r0
	jsr @_fp_action
	mov.l er1, er1
	bne .Lfail:16
	mov.b #9, r0l
	mov.b r0l, @fp_cursor:24
	mov.w #0x01a0, r0
	jsr @_fp_action
	check fp_cursor, 0
	check fp_active, 1
	check picked, 7
	mov.l #0x534b4131, er0
	mov.l er0, @skp_marker:24
	mov.w #5, r0
	jsr @_fp_key
	mov.w #0x0305, r0
	jsr @_fp_key
	mov.w #0x0205, r0
	jsr @_fp_key
	check bound, 0
	mov.w #5, r0
	jsr @_fp_key
	mov.w #0x0205, r0
	jsr @_fp_key
	check bound, 0xa1
	check fp_slot, 2
	check picked, 7
	mov.b #2, r0l
	jsr @_fp_event
	mov.w #0x01a2, r0
	jsr @_fp_action
	check picked, 8
	check fp_cursor, 1
	; SHORTCUT returning CHILD (0x5047) opens child grid directly with er1 != 0.
	mov.w #0x5047, r0
	mov.w r0, @request:24
	sub.b r0l, r0l
	mov.b r0l, @popup:24
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_timer:24
	mov.w #0x01a2, r0
	jsr @_fp_action
	mov.l er1, er1
	beq .Lfail:16
	check picked, 8
	check fp_active, 2
	check fp_timer, 120
	check popup, 0x80
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	mov.w #0x5258, r0
	mov.w r0, @request:24
	bclr #0, @fp_descriptors+41:24
	mov.w #0x01a2, r0
	jsr @_fp_action
	mov.l er1, er1
	bne .Lfail:16
	mov.l #-1, er0
	mov.l er0, @fp_tools+20:24
	bset #0, @fp_descriptors+41:24
	mov.w #0xa2, r0
	jsr @_fp_action
	mov.l er1, er1
	bne .Lfail:16
	; A relocated tool with a renamed label retains its code.
	mov.b #0xa2, r0l
	mov.b r0l, @fp_descriptors+8:24
	mov.w #0xa2, r0
	jsr @_fp_action
	cmp.l #fp_descriptors+10, er1
	bne .Lfail:16
	; Only leaving MODS clicks, and the stock page still wraps to zero.
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	sub.w r0, r0
	jsr @_fp_cycle
	check fp_active, 1
	check clicks, 0
	sub.w r0, r0
	jsr @_fp_cycle
	check fp_active, 0
	check stock_page, 0
	check clicks, 1
	; Verify SKA2 hybrid banner formats bank + letter cleanly (slot 12 -> "MODS P2  A SAVED").
	mov.l #0x534b4132, er0
	mov.l er0, @skp_marker:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	mov.b #2, r0l
	mov.b r0l, @fp_feedback:24
	mov.b #12, r0l
	mov.b r0l, @fp_slot:24
	jsr @_fp_frame
	check grid+8, 0x50          ; 'P'
	check grid+9, 0x32          ; '2'
	check grid+10, 0x20         ; ' '
	check grid+12, 0x41         ; 'A'
	check grid+14, 0x53         ; 'S'
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_feedback:24

	; === MODS root F+A/B/C -> FAV (FBM1) and F+MULTI -> shift-multi (FKM2) ===
	; Re-register slot 5 with code 0xa5 (TOOL:PWR) and keep slot 1 as 0xa1 (QTUNE).
	mov.l #tool, er0
	mov.l er0, @fp_tools+20:24
	mov.b #0xa5, r0l
	mov.b r0l, @fp_descriptors+40:24
	mov.b #0xa1, r0l
	mov.b r0l, @fp_descriptors+8:24
	mov.b #1, r0l
	mov.b r0l, @fp_descriptors+9:24
	mov.b r0l, @fp_descriptors+41:24
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	; Cursor 0 = slot 1 (0xa1 QTUNE): F+B binds FAV slot 1, closes MODS, beeps!
	mov.l #0x46424d31, er0        ; FBM1
	mov.l er0, @fav_bind_marker:24
	mov.l #0x464b4d32, er0        ; FKM2
	mov.l er0, @fk_multi_marker:24
	mov.b #1, r0l
	mov.b r0l, @multi_allow_pwr:24
	sub.b r0l, r0l
	mov.b r0l, @fp_cursor:24
	mov.l #0x0a000000, er0        ; F + B
	mov.l er0, @held_keys:24
	mov.w #0x0301, r0             ; F multi_press
	jsr @_fp_key
	check fp_active, 0
	check popup, 0
	check fav_bound_slot, 1
	check fav_bound_code, 0xa1
	check confirms, 1
	; Cursor 0 = slot 1 (0xa1 QTUNE): F+MULTI binds shift-multi, closes MODS, beeps!
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	mov.l #0x03000000, er0        ; F + MULTI
	mov.l er0, @held_keys:24
	mov.w #0x0301, r0
	jsr @_fp_key
	check fp_active, 0
	check popup, 0
	check multi_bound_code, 0xa1
	check confirms, 2
	; BIND MODS (fp_feedback=1) WITHOUT softkey-pages: F+B binds PAGE:MODS (0xa0) to FAV!
	mov.l #-1, er0
	mov.l er0, @skp_marker:24
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_cursor:24
	mov.b r0l, @fp_feedback:24
	mov.l #0x0a000000, er0        ; F + B
	mov.l er0, @held_keys:24
	mov.w #0x0301, r0
	jsr @_fp_key
	check fp_active, 0
	check fp_feedback, 0
	check fav_bound_code, 0xa0
	check confirms, 3
	; Cursor 1 = 0xa5 at MODS root: F+B binds FAV slot 1, closes MODS, beeps!
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	mov.w #0x0301, r0
	jsr @_fp_key
	check fp_active, 0
	check popup, 0
	check fav_bound_slot, 1
	check fav_bound_code, 0xa5
	check confirms, 4
	; Cursor 1 = 0xa5 with old shift-multi 0.4 (multi_allow_pwr=0): F+MULTI stays inert!
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	sub.b r0l, r0l
	mov.b r0l, @multi_allow_pwr:24
	mov.b r0l, @multi_bound_code:24
	mov.l #0x03000000, er0
	mov.l er0, @held_keys:24
	mov.w #0x0301, r0
	jsr @_fp_key
	check fp_active, 1
	check multi_bound_code, 0
	check confirms, 4
	; Cursor 1 = 0xa5 with updated shift-multi (multi_allow_pwr=1): F+MULTI binds, closes MODS, beeps!
	mov.b #1, r0l
	mov.b r0l, @multi_allow_pwr:24
	mov.w #0x0301, r0
	jsr @_fp_key
	check fp_active, 0
	check popup, 0
	check multi_bound_code, 0xa5
	check confirms, 5

	; Extended MODS slots (6..11) + 2-page wide-box pagination when fp_count == 7.
	mov.l #tool, er0
	mov.l er0, @fp_tools:24
	mov.l er0, @fp_tools+4:24
	mov.l er0, @fp_tools+8:24
	mov.l er0, @fp_tools+12:24
	mov.l er0, @fp_tools+16:24
	mov.l er0, @fp_tools+20:24
	mov.l er0, @fp_tools_ext:24
	mov.b #0xa8, r0l
	mov.b r0l, @fp_descriptors_ext:24
	mov.b #1, r0l
	mov.b r0l, @fp_descriptors_ext+1:24
	mov.b #4, r0l
	mov.b r0l, @fp_descriptors_ext+2:24
	mov.b #'M', r0l
	mov.b r0l, @fp_descriptors_ext+3:24
	mov.b #'O', r0l
	mov.b r0l, @fp_descriptors_ext+4:24
	mov.b #'D', r0l
	mov.b r0l, @fp_descriptors_ext+5:24
	mov.b #'E', r0l
	mov.b r0l, @fp_descriptors_ext+6:24
	mov.b #' ', r0l
	mov.b r0l, @fp_descriptors_ext+7:24
	sub.b r0l, r0l                ; INIT recounts 7 tools across both tables
	jsr @_fp_event
	check fp_count, 7
	; FPA1 read-only lookup resolves extended slot 6 descriptor at fp_descriptors_ext+2.
	mov.w #0x00a8, r0
	jsr @_fp_action
	cmp.l #fp_descriptors_ext+2, er1
	bne .Lfail:16
	; FPA1 SHORTCUT sets fp_cursor = 6 and invokes slot 6 with r0l = 8.
	sub.w r0, r0
	mov.w r0, @request:24
	mov.b r0l, @picked:24
	mov.w #0x01a8, r0
	jsr @_fp_action
	check fp_cursor, 6
	check picked, 8
	check fp_active, 0
	; Page 1 frame (fp_cursor = 0, fp_count = 7) uses layout 2 + "MODS1 CLAR:BIND ".
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #1, r0l
	mov.b r0l, @fp_active:24
	sub.b r0l, r0l
	mov.b r0l, @fp_cursor:24
	jsr @_fp_frame
	check grid, 0                 ; local cursor 0
	check grid+1, 2               ; layout 2 (6 wide cells)
	check grid+7, '1'             ; "MODS1 CLAR:BIND "
	; Tap F on Page 1 advances to Page 2 (fp_cursor = 6) without leaving MODS.
	sub.b r0l, r0l
	jsr @_fp_cycle
	check fp_active, 1
	check fp_cursor, 6
	; Page 2 frame (fp_cursor = 6, fp_count = 7) uses layout 5 + local cursor 0 + "MODS2".
	jsr @_fp_frame
	check grid, 0                 ; local cursor 0
	check grid+1, 5               ; layout 5 (2 wide cells, 1 populated)
	check grid+7, '2'             ; "MODS2 CLAR:BIND "
	; Tap F on Page 2 resets fp_cursor = 0 and leaves MODS to stock FUNCTION-1.
	sub.b r0l, r0l
	jsr @_fp_cycle
	check fp_active, 0
	check fp_cursor, 0

	; === Brief [F] hold (~0.5 s) backward page stepping (Issue #332) ===
	; 1. Short [F] tap (< 0.5 s, timer=160) on stock page passes to stock (r0l == 0).
	mov.b #0x80, r0l
	mov.b r0l, @popup:24
	mov.b #0, r0l
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_f_cue:24
	mov.b r0l, @stock_page:24
	mov.b #0xa0, r0l              ; FM (bit 7) + ATAS (bit 5) enabled; REC (bit 6) disabled
	mov.b r0l, @menu_fm_rec_atas_flags:24
	mov.b #160, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0             ; F short_release
	jsr @_fp_key
	cmp.b #0, r0l
	bne .Lfail:16
	check fp_active, 0
	check stock_page, 0

	; 2. Holding [F] to timer=100 (~0.5 s) triggers single cue beep on _fp_frame.
	mov.b #0, r0l
	mov.b r0l, @clicks:24
	mov.b #1, r0l
	mov.b r0l, @key_dispatch_state:24
	mov.b r0l, @active_key_code:24
	mov.b #0, r0l
	mov.b r0l, @key_flags:24
	mov.b #100, r0l
	mov.b r0l, @key_hold_timer:24
	jsr @_fp_frame
	check fp_f_cue, 1
	check clicks, 1
	; Second frame while still held does not re-beep.
	jsr @_fp_frame
	check clicks, 1

	; 3. Brief [F] release on FUNCTION-1 (0) wraps back into MODS 2/2 (fp_count=7).
	mov.b #0, r0l
	mov.b r0l, @fram_170_saves:24
	mov.w #0x0101, r0
	jsr @_fp_key
	cmp.b #1, r0l
	bne .Lfail:16
	check fp_active, 1
	check fp_cursor, 6
	check stock_page, 5           ; RAM updated to last enabled page (ATAS)
	check fram_170_saves, 0       ; no FRAM write entering MODS
	check fp_f_cue, 0
	check clicks, 1               ; no extra beep on release

	; 4. Brief [F] release on MODS 2/2 steps back to MODS 1/2 (fp_cursor=0).
	mov.b #90, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	cmp.b #1, r0l
	bne .Lfail:16
	check fp_active, 1
	check fp_cursor, 0
	check fram_170_saves, 0

	; 5. Brief [F] release on MODS 1/2 leaves MODS to last enabled stock page (ATAS=5).
	mov.b #90, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	cmp.b #1, r0l
	bne .Lfail:16
	check fp_active, 0
	check stock_page, 5
	check fram_170_saves, 1

	; 6. Brief [F] release on ATAS (5) skips disabled REC (4) -> lands on FM (3).
	mov.b #85, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	cmp.b #1, r0l
	bne .Lfail:16
	check stock_page, 3
	check fram_170_saves, 2

	; 7. Brief [F] release on FM (3) -> CW (2) -> FUNCTION-2 (1) -> FUNCTION-1 (0).
	mov.b #85, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	check stock_page, 2
	mov.b #85, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	check stock_page, 1
	mov.b #85, r0l
	mov.b r0l, @key_hold_timer:24
	mov.w #0x0101, r0
	jsr @_fp_key
	check stock_page, 0

	; 8. Long [F] hold (r0h=2) on stock page clears cue and passes through to close.
	mov.b #1, r0l
	mov.b r0l, @fp_f_cue:24
	mov.w #0x0201, r0
	jsr @_fp_key
	cmp.b #0, r0l
	bne .Lfail:16
	check fp_f_cue, 0

	; 9. Chord (r0h=3) on stock page clears cue and passes through to key-bus f_chord.
	mov.b #1, r0l
	mov.b r0l, @fp_f_cue:24
	mov.w #0x0301, r0
	jsr @_fp_key
	cmp.b #0, r0l
	bne .Lfail:16
	check fp_f_cue, 0

	cmp.l er6, er7
	bne .Lfail:16
	sub.l er0, er0
	rts
.Lfail:
	mov.l #1, er0
	rts
