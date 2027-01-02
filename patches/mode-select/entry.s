; MAIN 01-10. Keep stock's popup, cursor and mode validation. Lists wait for a
; MULTI or BAND press: the stock timer word is only a click request, never a countdown.
; One byte: negative tags for MODE SELECT, otherwise a sideband cell or pending AUTO.
	.equ UNTOUCHED, 0xff
	.equ SELECTED, 0xfe
	.equ BAND_KEY, 11
	.equ PENDING_AUTO, 3       ; AUTO shown, cursor not touched yet
	.h8300sx
	.include "include/rx_guards.inc"
	.text
	.align 2
	.global _select_open, _select_key, _select_turn, _select_dial
	.global _select_tick, _select_frame, _effective_mode, _pitch_shift
	.global _select_tool

; r0l is the requested ID. Fall through the original dispatch for every
; other mode and for fixed 11-07 overrides in BFO-eligible VFO contexts.
; Preserve the rest of er0.
_effective_mode:
	cmp.b #2, r0l
	bhs .Lother
	bsr per_record_ssb
	bcs .Lkeep
	mov.b r0l, r0l
	bne .Lother
	jmp @stock_lsb:24
.Lother:
	jmp @stock_usb_or_other:24
.Lkeep:
	rts

; Carry set when the active record's stored LSB/USB ID governs (either Menu
; 11-07 is AUTO in a BFO-eligible context, or the current context ignores
; 11-07, such as QMB, M-CH, MT, PMS, or lists). Carry clear only when a fixed
; 11-07 override is in effect. Preserves er0.
per_record_ssb:
	jsr @allows_bfo:24
	bcc .Lset_c                ; QMB / M-CH / MT / PMS / lists ignore 11-07
	mov.w r0, @-er7
	mov.b @bfo:24, r0l
	and.b #3, r0l
	cmp.b #2, r0l
	bne .Lfixed_bfo
	mov.w @er7+, r0
.Lset_c:
	orc #1, ccr
	rts
.Lfixed_bfo:
	mov.w @er7+, r0
	andc #0xfe, ccr
	rts

; Carry set in every context where stock allows changing the mode: VFO, QMB,
; MT, PMS-MT, HOME, and editable memory channels (001-099, P1L-P9U). Carry
; clear on read-only 5 MHz (501-513) and EMG memory channels. Clobbers r0l.
can_select_ssb:
	jsr @mode_is_memory_only:24
	bcc .Lset_c
	jmp @active_mem_editable:24

; OFFSET normally moves the dial by two pitches between opposite SSB
; IDs. Give only the pitch calculator the same frequency-derived SSB ID
; on both sides of a transition whenever per-record SSB is active (AUTO
; in VFO, or any non-VFO context). The real new mode is already in RAM.
_pitch_shift:
	bsr per_record_ssb
	bcc .Lpitch
	and.b #15, r0h             ; old mode, without record flags
	cmp.b #2, r0h
	bhs .Lnew_mode
	jsr @standard_usb:24
	bst #0, r0h
.Lnew_mode:
	cmp.b #2, r0l
	bhs .Lpitch
	jsr @standard_usb:24
	bst #0, r0l
.Lpitch:
	jmp @pitch_shift:24

_select_open:
	bsr reset_phase:16
	jmp @open_timer:24

reset_phase:
	sub.w r0, r0
	mov.w r0, @timer:24
	mov.b #UNTOUCHED, r0l
	mov.b r0l, @phase:24
; Don't carry partial VFO travel or unprocessed encoder samples across screens.
sync_knobs:
	sub.w r0, r0
	mov.w r0, @dial_delta:24
	mov.b @dial_raw:24, r0l
	mov.b r0l, @dial_prev:24
	mov.b @multi_raw:24, r0l
	mov.b r0l, @multi_prev:24
	rts

; Commit synchronously on a MULTI or BAND down edge: timer 1 requests it. Don't
; leave a pending click that subsequent dial travel can re-arm.
; BAND accepts too, as in stock, but through our sideband-aware path.
_select_key:
	mov.w r0, r0
	beq .Lopen
	cmp.w #BAND_KEY, r0
	bne .Lpass
.Lopen:
	mov.b @popup:24, r0l
	and.b #0x60, r0l
	beq .Lpass
	bset #0, @key_flags:24
	btst #5, r0l
	beq .Lrequest
	mov.b @phase:24, r0l
	bmi .Lchoose
	bsr touch_side:16
	bra .Lrequest
.Lchoose:
	mov.b #SELECTED, r0l
	mov.b r0l, @phase:24
.Lrequest:
	mov.w #1, r0
	mov.w r0, @timer:24
	stm.l er4-er6, @-er7
	bsr _select_tick:16
	ldm.l @er7+, er4-er6
.Lhandled:
	mov.b #1, r0l
	rts
.Lpass:
	sub.b r0l, r0l
	rts

; Key Bus has already populated the stock step direction. The stock band
; tail also skips the unselectable cell, saves the cursor and returns.
_select_turn:
	mov.b @popup:24, r0l
	and.b #0x60, r0l
	beq .Lpass
	stm.l er4-er6, @-er7
	jsr @short_timer:24
	btst #6, @popup:24
	beq .Lmode
	jsr @step_band:24
	bra .Lturned
.Lmode:
	bsr step_mode:16
.Lturned:
	ldm.l @er7+, er4-er6
	bra .Lhandled

_select_dial:
	bsr step_mode:16
	jmp @dial_done:24

step_mode:
	mov.b @phase:24, r0l
	bpl .Lside
	mov.b #SELECTED, r0l
	mov.b r0l, @phase:24
	mov.l #mode_cursor, er1
	mov.b #5, r2h
	jsr @step_wrap:24
	jmp @save_cursor:24
.Lside:
	bsr touch_side
	mov.l #phase, er1
	mov.b #2, r2h
	jmp @step_wrap:24

touch_side:
	cmp.b #PENDING_AUTO, r0l
	bne .Ltouched
	mov.b #1, r0l
	mov.b r0l, @phase:24
.Ltouched:
	rts

; Check for interruption while the list is open, not just on acceptance.
_select_tick:
	mov.b @popup:24, r0l
	and.b #0x60, r0l
	beq .Lreturn:16
	RX_GUARD_CALL_PRESERVE_ER23 ms_rx_guards, ms_rx_guard_walk
	beq .Labort:16
	mov.b @port2:24, r0l
	and.b #0x90, r0l
	cmp.b #0x90, r0l
	bne .Labort:16
	mov.w @timer:24, r0
	cmp.w #1, r0
	bne .Lreturn:16            ; no click: stay open, no countdown
	btst #6, @popup:24
	bne .Lfinish
	mov.b @phase:24, r0l
	bpl .Lapply                ; _select_key already resolved PENDING_AUTO
	mov.b @mode_cursor:24, r0l
	bne .Lfinish
	bsr can_select_ssb:16
	bcc .Lfinish               ; read-only 5 MHz / EMG channel: stock path
	mov.b #PENDING_AUTO, r0l
	mov.b r0l, @phase:24
	mov.w #300, r0
	mov.w r0, @timer:24        ; anything but 1, or AUTO commits next tick
	bset #2, @trigger:24
	bra sync_knobs:16
.Lfinish:
	bsr sync_knobs:16
	jmp @stock_tick:24
.Labort:
	bsr reset_phase:16
	btst #6, @popup:24
	beq .Lclose
	jmp @close_band:24
.Lclose:
	jmp @close_mode:24

; Only restore 11-07 to AUTO when 11-07 actually governs the active context
; (VFO, band-hopped MT, or HOME after prepare_mode exits to VFO). Leave the
; other six bits alone. Stock mode setup handles CW pitch, memory tune, VFO
; storage and the full synth refresh.
.Lapply:
	bsr can_select_ssb:16
	bcc .Labort
	bset #0, @key_flags:24
	bsr sync_knobs:16
	jsr @close_mode:24
	bset #1, @trigger:24
	jsr @prepare_mode:24
	bcc .Lreturn
	; Unwind the CW pitch using the *old* BFO, just as if the operator
	; selected SSB first and then edited 11-07. Reversing these actions
	; moves the dial twice the pitch on a 40 m CW -> forced USB return.
	mov.b @phase:24, r0l
	beq .Llsb
	cmp.b #2, r0l
	beq .Lusb
	jsr @standard_usb:24       ; frequency arm, even if 11-07 is forced
	bcc .Llsb
.Lusb:
	jsr @apply_usb:24
	bra .Lmenu
.Llsb:
	jsr @apply_lsb:24
.Lmenu:
	jsr @allows_bfo:24
	bcc .Lbeep                 ; QMB / M-CH->MT / MT / PMS-MT ignore 11-07
	mov.b @bfo:24, r0l
	and.b #0xfc, r0l
	or.b #2, r0l
	mov.b @bfo:24, r0h
	cmp.b r0h, r0l
	beq .Lbeep
	mov.b r0l, @bfo:24
	jsr @save_menu:24
	jsr @refresh:24
.Lbeep:
	jmp @beep:24
.Lreturn:
	rts

; Reuse stock PANEL's three-column popup. Keep the underlying operating
; payload, replace only the cursor, layout, heading and grid cells.
_select_frame:
	jsr @build_mode:24
	mov.b @phase:24, r0l
	bmi .Lreturn
	cmp.b #PENDING_AUTO, r0l
	bne .Lgrid
	mov.b #1, r0l
.Lgrid:
	mov.l #grid, er2
	mov.b r0l, @er2+
	mov.b #10, r0l
	mov.b r0l, @er2+
	adds #1, er2
	mov.l #labels, er1
	mov.b #34, r0l
.Lcopy:
	mov.b @er1+, r0h
	mov.b r0h, @er2+
	dec.b r0l
	bne .Lcopy
	mov.b #72, r0l
	sub.b r0h, r0h
.Lclear:
	mov.b r0h, @er2+
	dec.b r0l
	bne .Lclear
	rts

	RX_GUARD_DEFINE_WALKER ms_rx_guard_walk

; Optional Function Pages tool callback (MODS slot 6, TOOL:MODE, code 0xa8).
; DRAW writes [4, 'M', 'O', 'D', 'E', ' ']; SELECT closes MODS so RUN_RX opens
; MODE SELECT on normal RX; SHORTCUT opens MODE SELECT directly from plain
; A/B/C, F+A/B/C, or F+push MULTI. Preserves er4..er6 and sp.
_select_tool:
	cmp.b #0, r0l
	bne .Ltool_sel
	mov.l #tool_label, er2
	mov.b #6, r0l
.Ltool_draw:
	mov.b @er2+, r0h
	mov.b r0h, @er1+
	dec.b r0l
	bne .Ltool_draw
	rts
.Ltool_sel:
	cmp.b #1, r0l
	bne .Ltool_run
	mov.w #0x5258, r0          ; CLOSE: leave MODS before opening MODE SELECT
	rts
.Ltool_run:
	cmp.b #7, r0l              ; RUN_RX
	beq .Ltool_open
	cmp.b #8, r0l              ; SHORTCUT
	bne .Ltool_ret
.Ltool_open:
	mov.l #ms_tool_guards, er2
	bsr ms_rx_guard_walk:16
	beq .Ltool_ret
	mov.b @port2:24, r0l
	and.b #0x90, r0l
	cmp.b #0x90, r0l
	bne .Ltool_ret
	stm.l er4-er6, @-er7
	btst #3, @popup:24
	beq .Ltool_no_aux
	jsr @panel_popup_aux_close:24
.Ltool_no_aux:
	mov.b @popup:24, r0l
	and.b #0x3f, r0l
	or.b #0x20, r0l
	mov.b r0l, @popup:24
	bsr _select_open:16
	bset #2, @trigger:24
	jsr @vfo_load_rx:24
	jsr @get_operating_mode_id:24
	and.b #0x0f, r0l
	cmp.b #10, r0l
	bls .Ltool_cur
	sub.b r0l, r0l
.Ltool_cur:
	extu.w r0
	extu.l er0
	mov.b @(mode_cursor_map:32, er0), r0l
	mov.b r0l, @mode_cursor:24
	jsr @save_cursor:24
	jsr @beep_long_hold_confirm:24
	ldm.l @er7+, er4-er6
.Ltool_ret:
	sub.w r0, r0
	rts

	.section .rodata
	.align 2
ms_tool_guards:
	RX_GUARD_ENTRY cw_edit, 0x80
	RX_GUARD_ENTRY panel_list, 0x90
	RX_GUARD_ENTRY special_mode, 0x82
	RX_GUARD_ENTRY popup, 0xf0
	RX_GUARD_ENTRY tuner_active, 0x02
ms_rx_guards:
	RX_GUARD_ENTRY radio_mode, 0x89
	RX_GUARD_ENTRY tx_state, 0xff
	RX_GUARD_ENTRY mox, 0xf8
	RX_GUARD_ENTRY wait_flags, 0x80
	RX_GUARD_ENTRY spot, 0x02
	RX_GUARD_ENTRY cat_control, 0x80
	RX_GUARD_ENTRY phdr, 0x04
	RX_GUARD_END
tool_label:
	.byte 4
	.ascii "MODE "
labels:
	.ascii "SSB SIDEBAND    "
	.byte 3
	.ascii "LSB  "
	.byte 4
	.ascii "AUTO "
	.byte 3
	.ascii "USB  "
