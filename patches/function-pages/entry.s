; MAIN 01-10. The stock page and its cursor stay valid underneath MODS.
	.h8300sx
	.include "include/rx_guards.inc"
	.text
	.global _fp_event, _fp_cycle, _fp_turn, _fp_key, _fp_frame, _fp_grid_rx

; FPA1 at 0x49020: R0L = durable code. R0H = 0 for read-only lookup,
; 1 for a fresh operating press. ER1 = six-byte label or null on lookup.
; Neither lookup nor binding calls a tool, even to get its name.
	.global _fp_action
_fp_action:
	mov.b @fp_count:24, r1l
	beq .Lunknown:16
	mov.b @fp_descriptors+48:24, r1l
	cmp.b r0l, r1l
	beq .Lpage
	mov.w r0, @-er7
	mov.l #fp_tools, er3
	sub.b r0h, r0h              ; visible ordinal, not a registration slot
.Lfind:
	bsr next_tool:16
	beq .Lno_match
	bsr descriptor:16
	mov.l er3, @-er7
	mov.b @er1, r3l
	cmp.b r0l, r3l
	beq .Lmatch
	mov.l @er7+, er3
	inc.b r0h
	bra .Lfind
.Lno_match:
	adds #2, er7
	bra .Lunknown:16
.Lmatch:
	adds #4, er7
	mov.b r0h, r3h
	mov.w @er7+, r0
	bra .Lfound
.Lpage:
	mov.l #fp_descriptors+48, er1
	sub.l er2, er2
.Lfound:
	mov.b @(1,er1), r3l
	cmp.b #1, r3l
	bne .Lunknown:16
	adds #2, er1
	cmp.b #0, r0h
	beq .Lreturn_action:16
	cmp.b #1, r0h
	bne .Lunknown:16
	mov.b @fp_active:24, r3l
	bne .Lunknown:16
	mov.l er2, er2
	beq .Lopen
	mov.b r3h, @fp_cursor:24    ; route child/SWEEP frames to the resolved tool
	mov.l er1, @-er7
	mov.w #8, r0                ; SHORTCUT, never SELECT or MULTI hold
	jsr @er2
	mov.l @er7+, er1
	cmp.w #CHILD, r0
	beq .Lopen_child
	cmp.w #PREVIEW, r0
	beq .Lopen_preview
	rts
.Lopen_child:
	mov.b #120, r0l
	mov.b r0l, @fp_timer:24
	mov.b #2, r0l
	bra .Lset_active
.Lopen_preview:
	mov.b #VIEW, r0l
.Lset_active:
	bset #7, @popup:24
	mov.b r0l, @fp_active:24
	rts
.Lopen:
	mov.b @fp_cursor:24, r1l
	mov.b @fp_count:24, r1h
	cmp.b r1h, r1l
	blo .Lvalid
	sub.b r1l, r1l
	mov.b r1l, @fp_cursor:24
.Lvalid:
	bset #7, @popup:24
	mov.b #1, r1l
	mov.b r1l, @fp_active:24
.Lreturn_action:
	rts
.Lunknown:
	sub.l er1, er1
	rts

; ER3 points just past the selected pointer. Descriptors are twice as wide.
descriptor:
	mov.l er3, er1
	cmp.l #fp_tools+4, er1
	blo .Ldesc_ext
	cmp.l #fp_tools+24, er1
	bhi .Ldesc_ext
	sub.l #fp_tools+4, er1
	shll.l er1
	add.l #fp_descriptors, er1
	rts
.Ldesc_ext:
	sub.l #fp_tools_ext+4, er1
	shll.l er1
	add.l #fp_descriptors_ext, er1
	rts

; ER3 iterates immutable tool slots (0..5 at fp_tools, 6..11 at fp_tools_ext).
; Return the next callback in ER2 or 0.
next_tool:
	cmp.l #fp_tools+24, er3
	bne .Lnt_check_ext
	mov.l #fp_tools_ext, er3
.Lnt_check_ext:
	cmp.l #fp_tools_ext+24, er3
	beq .Lend
	mov.l @er3+, er2
	cmp.l #0x40000, er2
	blo next_tool
	cmp.l #0x60000, er2
	bhs next_tool
	btst #0, r2l
	bne next_tool
	mov.l er2, er2
	rts
.Lend:
	sub.l er2, er2
	rts

; fp_active: 0 stock, 1 MODS, 2 child grid, 3 child with a fresh MULTI
; press, 4 preview. A preview owns its lifetime and never receives a
; load/save gesture. Only previews opt into the DISMISS callback.
	.equ CHILD, 0x5047
	.equ PREVIEW, 0x5056
	.equ VIEW, 4
	.equ DISMISS, 6
	.equ BACK, 0x424b
	.equ CLOSE, 0x5258    ; RX: close the grid before running the action
	.equ RUN_RX, 7
	.equ DRAW_PAGE, 2
	.equ TURN, 3
	.equ TAP, 4
	.equ HOLD, 5

; INIT counts installed entries, not currently available actions. Older
; key-bus builds ignore our two slots: never expose a grid without input.
_fp_event:
	cmp.b #0, r0l
	bne .Levent
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_cursor:24
	mov.b r0l, @fp_count:24
	mov.b r0l, @fp_timer:24
	mov.b r0l, @fp_f_cue:24
	sub.l er1, er1
	mov.l er1, @fp_press:24
	mov.l @key_bus_api:24, er1
	cmp.l #0x4b425431, er1   ; KBT1: turn and extended phases
	bne .Ldone:16
	mov.l #fp_tools, er3
.Lcount:
	bsr next_tool
	beq .Lpublish
	inc.b r0l
	bra .Lcount
.Lpublish:
	mov.b r0l, @fp_count:24
	rts
.Levent:
	cmp.b #1, r0l
	bne .Levent_non_tick
	mov.b @fp_active:24, r1l
	beq .Ldone:16
	bsr grid_rx:16
	beq .Lcancel
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	bne .Lnot_root
	mov.b @fp_notice:24, r1l
	beq .Ldone:16
	dec.b r1l
	mov.b r1l, @fp_notice:24
	bne .Ldone:16
	mov.b r1l, @fp_feedback:24
	rts
.Levent_non_tick:
	sub.b r1l, r1l
	mov.b r1l, @fp_f_cue:24
	mov.b @fp_active:24, r1l
	beq .Ldone:16
	bra .Lcancel
.Lnot_root:
	cmp.b #VIEW, r1l
	beq .Ldone                 ; bounded by the preview's own lease
	; Expire between frames, not midway through a stock grid build.
	mov.b @fp_timer:24, r1l
	bne .Ldone:16
.Lcancel:
	; A held F must not become a shortcut or re-open the grid on release.
	mov.l @held_keys:24, er1
	beq .Lclose
	bset #0, @key_flags:24
.Lclose:
	bclr #7, @popup:24
.Lforget:
	bsr dismiss_view:16
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	mov.b r0l, @fp_f_cue:24
	mov.w #0, r1
	mov.w r1, @fp_press:24
.Ldone:
	rts

; Z clear only while the RX function grid has focus. Recheck at input,
; rather than relying on the timing of the slow lifecycle notification.
; Preserves r0, er4..er6; clobbers er2..er3; returns result in r1l (Z set/clear).
_fp_grid_rx:
grid_rx:
	mov.b @popup:24, r1l
	and.b #0xf8, r1l
	cmp.b #0x80, r1l
	bne .Lno
	mov.w r0, @-er7
	mov.l #fp_grid_guards, er2
	bsr fp_rx_guard_walk:16
	mov.b r0l, r1l
	mov.w @er7+, r0
	mov.b r1l, r1l
	rts
.Lno:
	sub.b r1l, r1l
	rts

; Stock has already skipped disabled pages. Defer only the wrap to zero.
_fp_cycle:
	mov.b @fp_active:24, r1l
	bne .Lactive_cycle
	cmp.b #0, r0l
	bne .Lstock
	mov.b @fp_count:24, r1l
	beq .Lstock
	bsr grid_rx:16
	beq .Lstock
	mov.b #1, r1l
	mov.b r1l, @fp_active:24
	rts
.Lactive_cycle:
	cmp.b #1, r1l
	bne .Lstock
	; MODS consumes F down. Play the stock click only on a real advance.
	stm.l er0-er3, @-er7
	jsr @beep_key_click:24
	ldm.l @er7+, er0-er3
	; With 7..12 tools, tapping F on page 1 (cursor < 6) advances to page 2
	; (cursor = 6); tapping F on page 2 resets cursor to 0 and leaves MODS.
	mov.b @fp_count:24, r1l
	cmp.b #7, r1l
	blo .Lstock
	mov.b @fp_cursor:24, r1l
	cmp.b #6, r1l
	bhs .Lleave_p2
	mov.b #6, r1l
	mov.b r1l, @fp_cursor:24
	sub.w r1, r1
	mov.w r1, @fp_press:24
	rts
.Lleave_p2:
	sub.b r1l, r1l
	mov.b r1l, @fp_cursor:24
.Lstock:
	mov.w r0, @-er7
	bsr dismiss_view:16
	mov.w @er7+, r0
	sub.b r1l, r1l
	mov.b r1l, @fp_active:24
	mov.b r1l, @fp_feedback:24
	mov.b r1l, @fp_press:24
	mov.b r0l, @stock_page:24
	jmp @stock_page_save:24

selected_tool:
	mov.b @fp_cursor:24, r1l
	mov.l #fp_tools, er3
.Llookup:
	bsr next_tool:16
	beq .Lmissing
	dec.b r1l
	bpl .Llookup
	mov.l er2, er2
.Lmissing:
	rts

dismiss_view:
	mov.b @fp_active:24, r1l
	cmp.b #VIEW, r1l
	bne .Lnot_view
	mov.b #1, r1l
	mov.b r1l, @fp_active:24
	bsr selected_tool:16
	beq .Lnot_view
	mov.b #DISMISS, r0l
	jmp @er2
.Lnot_view:
	rts

_fp_key:
	mov.b @fp_active:24, r1l
	bne .Lfp_active_key
	cmp.b #1, r0l
	bne .Lpass:16
	mov.b @fp_f_cue:24, r1l
	sub.b r1h, r1h
	mov.b r1h, @fp_f_cue:24
	cmp.b #1, r0h
	bne .Lpass:16
	jsr @_fp_is_brief_f:24
	beq .Lpass:16
	bsr grid_rx:16
	beq .Lpass:16
	jsr @_fp_step_prev_page:24
	bra .Lhandled:16
.Lfp_active_key:
	bsr grid_rx:16
	beq .Ldisarm:16
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	bne .Lordinary
	bsr has_any_binder:16
	bne .Lordinary
.Lbind_ok:
	cmp.b #2, r0l
	blo .Lother_key
	cmp.b #5, r0l
	bls bind_key:16
.Lother_key:
	mov.b @fp_feedback:24, r1l
	cmp.b #1, r1l
	bne .Lclear_notice
	; Inside BIND MODS: F+A/B/C or F+MULTI binds PAGE:MODS; F press stays
	; armed, long F closes, and any other key cancels without running a tool.
	cmp.b #1, r0l
	bne cancel_bind:16
	cmp.b #0, r0h
	beq .Lhandled:16
	cmp.b #3, r0h
	beq mods_chord_or_disarm:16
	cmp.b #2, r0h
	bne cancel_bind:16
.Lclear_notice:
	sub.w r1, r1
	mov.w r1, @fp_press:24
.Lordinary:
	cmp.b #1, r0l
	bne .Lbutton
	mov.b @fp_f_cue:24, r1l
	sub.b r1h, r1h
	mov.b r1h, @fp_f_cue:24
	; Let a short F release reach the stock cycle only at the root;
	; a brief hold (~0.5 s) steps backward to the previous enabled page.
	cmp.b #1, r0h
	bne .Lnot_back
	mov.b @fp_active:24, r1h
	cmp.b #1, r1h
	bne .Lback_to_mods
	jsr @_fp_is_brief_f:24
	beq .Lpass:16
	jsr @_fp_step_prev_page:24
	bra .Lhandled:16
.Lback_to_mods:
	bsr dismiss_view:16
	mov.b #1, r1l
	mov.b r1l, @fp_active:24
	bra .Ldrop:16
.Lnot_back:
	cmp.b #2, r0h
	beq .Lforget:16          ; forward long F to close F-LIST
	cmp.b #0, r0h
	beq .Lhandled:16
	bra mods_chord_or_disarm:16
.Lbutton:
	cmp.b #0, r0l
	bne .Ldisarm:16
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	bne .Lchild
	bset #0, @key_flags:24   ; own the opening push through release
	cmp.b #0, r0h
	bne .Lhandled:16
	bsr selected_tool:16
	beq .Lhandled:16
	mov.b #1, r0l            ; SELECT can clobber ER0-3
	mov.l er2, @-er7
	jsr @er2
	mov.l @er7+, er2
	cmp.w #CLOSE, r0
	bne .Lcheck_preview
	bsr .Lclose:16           ; root, not a preview: ER2 stays valid
	mov.b #RUN_RX, r0l
	bra .Lsend:16
.Lcheck_preview:
	cmp.w #PREVIEW, r0
	bne .Lpicker
	mov.b #VIEW, r1l
	bra .Larm
.Lpicker:
	cmp.w #CHILD, r0
	bne .Lhandled:16
	mov.b #2, r1l
	bra .Larm
.Lchild:
	cmp.b #0, r0h
	bne .Lfinish
	mov.l @held_keys:24, er2
	cmp.l #0x01000000, er2   ; MULTI alone
	bne .Ldisarm
	cmp.b #VIEW, r1l
	beq .Lback_to_mods:16
	mov.b #3, r1l
.Larm:
	mov.b r1l, @fp_active:24
	bra .Lrefresh
.Lfinish:
	cmp.b #3, r1l
	bne .Ldrop
	cmp.b #2, r0h
	bhi .Ldisarm             ; including a second key during MULTI
	; A tap or hold ends the grid before the client checks normal RX.
	bsr selected_tool:16
	beq .Ldisarm
	bset #0, @key_flags:24
	bsr .Lclose:16
	mov.b #TAP, r0l
	cmp.b #1, r0h
	beq .Lsend
	mov.b #HOLD, r0l
.Lsend:
	jsr @er2
	bra .Lhandled
.Ldisarm:
	sub.w r1, r1
	mov.w r1, @fp_press:24
	mov.b @fp_active:24, r1l
	cmp.b #3, r1l
	bne .Ldrop
	mov.b #2, r1l
	mov.b r1l, @fp_active:24
	bra .Ldrop
.Lpass:
	sub.b r0l, r0l
	rts
.Lrefresh:
	mov.b #120, r1l          ; child inactivity in display frames
	mov.b r1l, @fp_timer:24
	bra .Lhandled
.Ldrop:
	bset #0, @key_flags:24
.Lhandled:
	mov.b #1, r0l
	rts

_fp_turn:
	mov.b @fp_active:24, r1l
	beq .Lpass
	bsr grid_rx:16
	beq .Lhandled
	mov.l @held_keys:24, er2
	bne .Ldisarm:16
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	beq .Lroot_turn
	bsr selected_tool:16
	beq .Lhandled
	mov.b #TURN, r0l         ; r0h retains the Key Bus direction
	jsr @er2
	bra .Lrefresh
.Lroot_turn:
	sub.w r1, r1
	mov.w r1, @fp_press:24
	mov.b @fp_count:24, r1h
	mov.b @fp_cursor:24, r1l
	; Like the stock grid, step once per routed movement. The raw delta
	; is not a detent count (RadioSim reports four counts per click).
	btst #2, r0h
	beq .Lforward
	cmp.b #0, r1l
	bne .Lback
	mov.b r1h, r1l
.Lback:
	dec.b r1l
	bra .Lsave
.Lforward:
	inc.b r1l
	cmp.b r1h, r1l
	blo .Lsave
	sub.b r1l, r1l
.Lsave:
	mov.b r1l, @fp_cursor:24
	bra .Lhandled

; Only an uninterrupted single-letter hold from this root may write.
; Do not set suppress on down: stock needs to count to the hold threshold.
bind_key:
	cmp.b #0, r0h
	bne .Lbind_end
	mov.b r0l, @fp_press:24
	bra .Lhandled:16
.Lbind_end:
	mov.b @fp_press:24, r1l
	cmp.b r0l, r1l
	bne .Ldrop:16
	sub.b r1l, r1l
	mov.b r1l, @fp_press:24
	cmp.b #4, r0l
	bne .Lletter
	cmp.b #1, r0h
	bne cancel_bind
	mov.b @fp_feedback:24, r1l
	cmp.b #1, r1l
	beq cancel_bind
	mov.b #1, r1l
	mov.b r1l, @fp_feedback:24
	sub.b r1l, r1l
	mov.b r1l, @fp_notice:24
	bra .Ldrop:16
cancel_bind:
	sub.w r1, r1
	mov.w r1, @fp_press:24
	bra .Ldrop:16
.Lletter:
	cmp.b #2, r0h
	bne cancel_bind
	bsr has_skp:16
	bne cancel_bind
	bset #0, @key_flags:24
	mov.w r0, @-er7
	mov.b @fp_feedback:24, r1l
	cmp.b #1, r1l
	beq .Lbind_page
	bsr selected_tool:16
	beq .Lno_tool
	bsr descriptor:16
	bra .Lbind
.Lbind_page:
	mov.l #fp_descriptors+48, er1
.Lbind:
	mov.w @er7+, r0
	mov.b r0l, r0h
	mov.b @er1, r0l             ; R0H = key code, not local slot
	jsr @skp_bind:24             ; validates policy, matrix, destination and RX
	mov.b r0l, @fp_slot:24
	mov.b #2, r1l
	cmp.b #0, r0h
	bne .Lresult
	inc.b r1l
.Lresult:
	mov.b r1l, @fp_feedback:24
	mov.b #180, r1l
	mov.b r1l, @fp_notice:24
	bra .Lhandled:16
.Lno_tool:
	adds #2, er7
	bra cancel_bind

; Keep the common operating payload. Replace only the 109-byte grid block
; in the function-screen builder, before stock comparison and transmission.
_fp_frame:
	jsr @stock_build_grid:24
	jsr @_fp_tick_f_cue:24
	mov.b @fp_active:24, r0l
	beq .Lreturn:16
	cmp.b #1, r0l
	beq .Lmods
	cmp.b #VIEW, r0l
	beq .Lrender_child
	mov.b @fp_timer:24, r0l
	beq .Lrender_child
	dec.b r0l
	mov.b r0l, @fp_timer:24
.Lrender_child:
	bsr selected_tool:16
	beq .Lcancel:16
	mov.l #grid, er1
	mov.b #DRAW_PAGE, r0l
	jsr @er2
	cmp.w #BACK, r0
	bne .Lreturn:16
	mov.b @fp_active:24, r1l
	cmp.b #VIEW, r1l
	bne .Lreturn:16
	bsr dismiss_view:16
.Lmods:
	stm.l er4-er6, @-er7
	mov.l #grid, er5
	mov.b @fp_cursor:24, r0l
	mov.b @fp_count:24, r1l
	sub.w r6, r6                 ; r6l = page (0 or 1), r6h = skip count (0 or 6)
	cmp.b #7, r1l
	blo .Lpage_ok
	cmp.b #6, r0l
	blo .Lpage1
	mov.b #1, r6l
	mov.b #6, r6h
	add.b #-6, r0l
	add.b #-6, r1l
	bra .Lpage_ok
.Lpage1:
	mov.b #6, r1l
.Lpage_ok:
	mov.b r0l, @er5
	extu.w r1
	extu.l er1
	mov.b @(layouts:32,er1), r0l
	mov.b r0l, @(1,er5)
	mov.l #heading, er1
	bsr has_skp:16
	beq .Lhas_skp
	bsr has_any_binder:16
	bne .Lheading
	mov.l #hint, er1
	mov.b @fp_feedback:24, r0l
	beq .Lheading
	mov.l #prompt_shift, er1
	cmp.b #1, r0l
	beq .Lheading
	mov.l #heading, er1
	bra .Lheading
.Lhas_skp:
	mov.l #hint, er1
	mov.b @fp_feedback:24, r0l
	beq .Lheading
	mov.l #prompt, er1
	cmp.b #1, r0l
	beq .Lheading
	cmp.l #0x534b4132, er2
	beq .Lska2_hdr
	mov.l #saved, er1
	cmp.b #2, r0l
	beq .Lheading
	mov.l #denied, er1
	bra .Lheading
.Lska2_hdr:
	mov.l #saved2, er1
	cmp.b #2, r0l
	beq .Lheading
	mov.l #denied2, er1
.Lheading:
	add.l #3, er5
	mov.b #16, r0l
.Ltitle:
	mov.b @er1+, r0h
	mov.b r0h, @er5
	adds #1, er5
	dec.b r0l
	bne .Ltitle
	mov.b @fp_feedback:24, r0l
	bne .Lcheck_dest
	mov.b @fp_count:24, r0h
	cmp.b #7, r0h
	blo .Lcells:16
	mov.b #'1', r0h
	add.b r6l, r0h               ; '1' for page 1, '2' for page 2
	bsr has_any_binder:16
	beq .Lpage_hint_hdr
	mov.b r0h, @grid+8:24        ; "MODS 1/2        " / "MODS 2/2        "
	mov.b #'/', r0h
	mov.b r0h, @grid+9:24
	mov.b #'2', r0h
	mov.b r0h, @grid+10:24
	bra .Lcells:16
.Lpage_hint_hdr:
	mov.b r0h, @grid+7:24        ; "MODS1 CLAR:BIND " / "MODS2 CLAR:BIND "
	bra .Lcells:16
.Lcheck_dest:
	cmp.b #2, r0l
	blo .Lcells
	mov.l @skp_marker:24, er2
	cmp.l #0x534b4132, er2
	beq .Lska2_dest
	mov.b @fp_slot:24, r0l
	mov.b #0x31, r0h
	cmp.b #3, r0l
	blo .Ldest
	add.b #-3, r0l
	inc.b r0h
.Ldest:
	add.b #0x41, r0l
	mov.b r0h, @grid+9:24
	mov.b r0l, @grid+11:24
	bra .Lcells
.Lska2_dest:
	mov.b @fp_slot:24, r0l
	cmp.b #15, r0l
	blo .Lska2_div
	sub.b r0l, r0l
.Lska2_div:
	extu.w r0
	mov.b #3, r1l
	divxu.b r1l, r0             ; r0l = bank (0..4), r0h = letter (0..2)
	mov.b r0h, r1l
	add.b #0x41, r1l
	mov.b r1l, @grid+12:24
	mov.b #3, r0h
	mulxu.b r0h, r0
	extu.l er0
	add.l #banks2, er0
	mov.b @er0+, r1l
	mov.b r1l, @grid+8:24
	mov.b @er0+, r1l
	mov.b r1l, @grid+9:24
	mov.b @er0, r1l
	mov.b r1l, @grid+10:24
.Lcells:
	mov.l er5, er1
	mov.b #90, r0l
	sub.b r0h, r0h
.Lwipe:
	mov.b r0h, @er1
	adds #1, er1
	dec.b r0l
	bne .Lwipe
	mov.l #fp_tools, er4
.Lskip_page:
	mov.b r6h, r6h
	beq .Ldraw_page
	mov.l er4, er3
	bsr next_tool:16
	beq .Ldrawn
	mov.l er3, er4
	dec.b r6h
	bra .Lskip_page
.Ldraw_page:
	mov.b #6, r6h                ; at most six wide cells per MODS page
	mov.b #3, r6l
.Ldraw:
	mov.b r6h, r6h
	beq .Ldrawn
	mov.l er4, er3
	bsr next_tool:16
	beq .Ldrawn
	mov.l er3, er4
	mov.l er5, er1
	sub.b r0l, r0l           ; DRAW: ER1 points to one six-byte cell
	jsr @er2
	add.l #6, er5
	dec.b r6h
	dec.b r6l
	bne .Ldraw
	add.l #12, er5           ; second row starts at wire slot 5
	bra .Ldraw
.Ldrawn:
	ldm.l @er7+, er4-er6
.Lreturn:
	rts

has_skp:
	mov.l @skp_marker:24, er2
	cmp.l #0x534b4131, er2      ; SKA1
	beq .Lhs_done
	cmp.l #0x534b4132, er2      ; SKA2
.Lhs_done:
	rts

has_any_binder:
	bsr has_skp:8
	beq .Lhs_done
	mov.l @fav_bind_marker:24, er2
	cmp.l #0x46424d31, er2      ; FBM1
	beq .Lhs_done
	mov.l @fk_multi_marker:24, er2
	cmp.l #0x464b4d32, er2      ; FKM2
	rts

; On-panel MODS root F+A/B/C -> FAV (via FBM1) and F+MULTI -> shift-multi
; (via FKM2 fk_multi_valid + fk_multi_bind). Placed after _fp_frame so
; existing hot paths keep their exact layout and alignment.
mods_chord_or_disarm:
	cmp.b #3, r0h
	bne .Ldisarm:16
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	bne .Ldisarm:16
	bsr mods_chord_bind:8
	beq .Ldisarm:16
	bsr .Lclose:16
	jsr @beep_long_hold_confirm:24
	bra .Ldrop:16

mods_chord_bind:
	mov.b @fp_feedback:24, r0l
	cmp.b #1, r0l
	beq .Lmcb_page
	bsr selected_tool:16
	beq .Lmcb_no
	bsr descriptor:16
	bra .Lmcb_desc
.Lmcb_page:
	mov.l #fp_descriptors+48, er1
.Lmcb_desc:
	mov.b @(1,er1), r0h
	cmp.b #1, r0h
	bne .Lmcb_no
	mov.b @er1, r1h
	cmp.b #0xa0, r1h
	blo .Lmcb_no
	cmp.b #0xc0, r1h
	bhs .Lmcb_no
	mov.l @held_keys:24, er0
	cmp.l #0x03000000, er0      ; F + MULTI
	beq .Lmcb_multi
	sub.b r1l, r1l
	cmp.l #0x06000000, er0      ; F + A -> slot 0
	beq .Lmcb_fav
	inc.b r1l
	cmp.l #0x0a000000, er0      ; F + B -> slot 1
	beq .Lmcb_fav
	inc.b r1l
	cmp.l #0x22000000, er0      ; F + C -> slot 2
	bne .Lmcb_no
.Lmcb_fav:
	mov.l @fav_bind_marker:24, er0
	cmp.l #0x46424d31, er0      ; FBM1
	bne .Lmcb_no
	jmp @fav_bind_mods:24
.Lmcb_multi:
	mov.l @fk_multi_marker:24, er0
	cmp.l #0x464b4d32, er0      ; FKM2
	bne .Lmcb_no
	mov.w r1, @-er7
	mov.b r1h, r0l
	jsr @fk_multi_valid:24
	mov.w @er7+, r1
	mov.b r0l, r0l
	beq .Lmcb_no
	jmp @fk_multi_bind:24
.Lmcb_no:
	sub.b r0l, r0l
	rts

	RX_GUARD_DEFINE_WALKER fp_rx_guard_walk

	.section .rodata
	.align 2
fp_grid_guards:
	RX_GUARD_ENTRY radio_mode, 0x89
	RX_GUARD_ENTRY panel_list, 0x90
	RX_GUARD_ENTRY special_mode, 0x82
	RX_GUARD_ENTRY cw_edit, 0x80
	RX_GUARD_ENTRY wait_flags, 0x80
	RX_GUARD_ENTRY tx_seq, 0xff
	RX_GUARD_END
layouts: .byte 5, 5, 5, 10, 3, 3, 2
heading: .ascii "MODS            "
hint:   .ascii "MODS  CLAR:BIND "
prompt: .ascii "BIND MODS: A B C"
prompt_shift: .ascii "BIND MODS: F+KEY"
saved:  .ascii "MODS P1 A SAVED "
denied: .ascii "MODS P1 A DENIED"
saved2: .ascii "MODS SSB A SAVED"
denied2:.ascii "MODS SSB A DENY "
banks2: .ascii "SSBCW DATFM P2 "
