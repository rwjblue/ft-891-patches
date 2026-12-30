; MAIN 01-10. All times count foreground pulses, never assume RX on timeout.
; Scratch 0..40 trace, 41 progress, 42 step kHz, 43 initial cursor,
; 44 lower kHz, 46 window min, 47 consecutive count,
; 48 original Hz, 52 expected VFO Hz, 56 mode, 57 MODS cursor, 58 deadline.
; 60 repeat flag, 61 active VFO selector, 62 opening key mask, 63 window tail/hi.
	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/swr_math.inc"
	.include "include/swr_tuner_path.inc"
	.include "include/scratch_lease.inc"
	.text
	.global _scan_tool, _scan_key, _scan_turn, _scan_event
	.equ RELEASE, 1
	.equ SETTLE, 2
	.equ KEYING, 3
	.equ SAMPLE, 4
	.equ DRAIN, 5
	.equ QUIET, 6
	.equ RESTORE, 7
	.equ RESULT, 8
	.equ STOP, 9
	.equ REST, 10
	.equ NEXT, 11
	.equ BLANK, 12
	.equ STEP_SETTLE, 13
	.equ FREQ, 74               ; frequency within the 90-byte stock VFO record
	.equ POINTS, 41
	.equ PASS_TICKS, 1000
	.equ REST_TICKS, 150
	.equ REST_BUDGET, 400
	.equ LEASE_TICKS, 4000
	.equ LEASE_BYTES, 64

_scan_tool:
	cmp.b #0, r0l
	bne .Lselect
	mov.l #.Lname, er2
	mov.b #6, r0l
	bra .Lcopy:16
.Lselect:
	cmp.b #1, r0l
	bne .Lother
	mov.w #0x5258, r0           ; close MODS and check RX on the same press
	rts
.Lother:
	cmp.b #7, r0l               ; RUN_RX
	beq .Larm:16
	cmp.b #8, r0l               ; SHORTCUT: one pass only
	beq .Lshortcut:16
	cmp.b #6, r0l
	beq .Ldismiss:16
	cmp.b #3, r0l
	beq .Lcursor:16
	cmp.b #2, r0l
	bne .Lpass:16
	bra .Lplot
.Lcopy:
	mov.b @er2+, r0h
	mov.b r0h, @er1
	adds #1, er1
	dec.b r0l
	bne .Lcopy
	sub.w r0, r0
	rts
.Lplot:
	mov.b @phase:24, r0l
	beq .Lnotice:16
	mov.l er1, er2
	mov.l #.Lheader, er3
	mov.b #7, r0l
.Lprefix:
	mov.b @er3+, r0h
	mov.b r0h, @er2+
	dec.b r0l
	bne .Lprefix
	mov.b #56, r0l
	sub.b r0h, r0h
.Lprefix_zero:
	mov.b r0h, @er2+
	dec.b r0l
	bne .Lprefix_zero
	mov.b @phase:24, r0l
	cmp.b #RESULT, r0l
	beq .Lfrozen:16
	mov.l er2, @-er7
	mov.l @lease:24, er0
	jsr @inspect:24
	mov.l @er7+, er2
	cmp.l #2, er0
	bne .Lback:16
	mov.b #0x54, r0l            ; RUN
	mov.b @(60,er1), r0h
	beq .Ltag
	inc.b r0l                    ; RPT
	mov.b @phase:24, r0h
	cmp.b #REST, r0h
	beq .Lrest_tag
	cmp.b #NEXT, r0h
	bne .Ltag
.Lrest_tag:
	inc.b r0l                    ; between passes, show completed LOW
.Ltag:
	mov.b r0l, @(-61,er2)
	mov.b @(42,er1), r0l
	bsr .Lformat:16
	mov.w @(44,er1), r0
	mov.w r0, @er2
	adds #2, er2
	mov.b #10, r0l
.Lsend:
	mov.l @er1+, er3
	mov.l er3, @er2
	adds #4, er2
	dec.b r0l
	bne .Lsend
	mov.b @er1+, r0l
	mov.b r0l, @er2
	mov.b @er1, r0l             ; next point, not a cursor measurement
	cmp.b #40, r0l
	bls .Ltail
	mov.b #40, r0l
	bra .Ltail
.Lfrozen:
	mov.b @dial:24, r0l          ; completed slot count in review
	cmp.b #POINTS, r0l
	beq .Lfull_graph
	mov.b #0x57, r0l             ; PAU: prefix only
	mov.b r0l, @(-61,er2)
.Lfull_graph:
	mov.b @ticks:24, r0l         ; no countdown while reviewing
	bsr .Lformat:16
	mov.w @frozen_c+10:24, r0
	mov.w r0, @er2
	adds #2, er2
	mov.l #frozen_a, er1
	bsr .Lcopy16:16
	mov.l #frozen_b, er1
	bsr .Lcopy16:16
	mov.l #frozen_c, er1
	mov.b #2, r0l
	bsr .Lwords:16
	mov.b @er1+, r0l
	mov.b r0l, @er2
	mov.b @er1, r0l
.Ltail:
	mov.b #POINTS, r0h
	mov.b r0h, @(1,er2)
	mov.b r0l, @(2,er2)
	bsr sweep_tuner_path:16
	mov.b r0h, @(3,er2)
	sub.w r0, r0
	rts
; Keep fixed-step frames compatible. PLT2 requires an explicit step.
.Lformat:
	cmp.b #5, r0l
	beq .Lformatted
	mov.b r0l, @(-56,er2)
	mov.b #0x32, r0l
	mov.b r0l, @(-57,er2)
.Lformatted:
	rts
.Lcopy16:
	mov.b #4, r0l
.Lwords:
	mov.l @er1+, er3
	mov.l er3, @er2
	adds #4, er2
	dec.b r0l
	bne .Lwords
	rts
; A refused start is a read-only Function Pages preview, not a result.
; Phase stays idle: MULTI returns to MODS and cannot restart from here.
.Lnotice:
	mov.l er1, er2
	mov.b #109, r0l
	sub.b r0h, r0h
.Lclear_notice:
	mov.b r0h, @er2+
	dec.b r0l
	bne .Lclear_notice
	mov.b #1, r0l
	mov.b r0l, @er1             ; cursor 1 (centered middle cell)
	mov.b #10, r0l
	mov.b r0l, @(1,er1)         ; layout 10 (3-cell single row)
	adds #2, er1
	adds #1, er1
	mov.l #frozen_a, er2
	mov.b #16, r0l
	bsr .Lcopy:16
	adds #4, er1
	adds #2, er1                ; slot 1 (grid + 25): centered BACK button
	mov.l #.Lback_cell, er2
	mov.b #6, r0l
	bra .Lcopy:16
.Lback:
	mov.w #0x424b, r0
	rts
.Ldismiss:
	mov.b @phase:24, r0l
	cmp.b #RESULT, r0l
	beq .Lreset:16
	bra .Lpass
.Lcursor:
	mov.b @phase:24, r1l
	cmp.b #RESULT, r1l
	bne .Lpass
	mov.b @frozen_c+9:24, r0l
	btst #2, r0h
	bne .Lleft
	cmp.b #40, r0l
	bhs .Lpass
	inc.b r0l
	bra .Lsave
.Lleft:
	cmp.b #0, r0l
	beq .Lpass
	dec.b r0l
.Lsave:
	mov.b r0l, @frozen_c+9:24
.Lpass:
	sub.w r0, r0
	rts

; A key or MULTI turn latches an abort even if it ends before the next tick.
_scan_key:
	mov.b @phase:24, r1l
	beq .Lpass
	cmp.b #RESULT, r1l
	bne .Lrunning
	cmp.w #0, r0               ; MULTI down from frozen view
	bne .Lpass
	bset #0, @key_flags:24
	bclr #7, @popup:24
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	bsr .Lreset:16
	bsr .Larm:16
	bra .Leat
.Lrunning:
	cmp.b #0, r0h
	beq .Lkey_stop
	cmp.b #3, r0h
	bne .Leat
.Lkey_stop:
	bset #0, @key_flags:24
	cmp.w #0, r0
	bne .Llatch
	cmp.b #STOP, r1l
	beq .Leat
	mov.b #3, r0l               ; deliberate pause (clears any fault code)
	mov.b r0l, @abort_scan:24
	bra .Leat
_scan_turn:
	mov.b @phase:24, r1l
	beq .Lpass
	cmp.b #RESULT, r1l
	beq .Lpass:16
.Llatch:
	mov.b #1, r0l               ; competing input overrides pause or fault notice
	mov.b r0l, @abort_scan:24
.Leat:
	mov.b #1, r0l
	rts

.Lshortcut:
	mov.l @held:24, er0
	cmp.l #0x04000000, er0      ; plain A
	beq .Lshortcut_ok
	cmp.l #0x08000000, er0      ; plain B
	beq .Lshortcut_ok
	cmp.l #0x20000000, er0      ; plain C
	beq .Lshortcut_ok
	cmp.l #0x06000000, er0      ; F + A
	beq .Lshortcut_ok
	cmp.l #0x0a000000, er0      ; F + B
	beq .Lshortcut_ok
	cmp.l #0x22000000, er0      ; F + C
	beq .Lshortcut_ok
	cmp.l #0x03000000, er0      ; F + MULTI
	bne .Ldeny:16
.Lshortcut_ok:
	mov.b #0x80, r0h            ; tag shortcut in scratch byte 62 bit 7
	bra .Lguard
.Larm:
	mov.l @held:24, er0
	cmp.l #0x01000000, er0
	bne .Ldeny:16
	sub.b r0h, r0h              ; grid MULTI: bit 7 clear (allows hold-to-repeat)
.Lguard:
	mov.w r0, @-er7             ; preserve shortcut tag in r0h across guards
	mov.l @tx_abi:24, er0
	cmp.l #0x54015301, er0
	bne .Ldeny_pop:16
	mov.b @phase:24, r0l
	bne .Ldeny_pop:16
	bsr .Lenvironment:16
	beq .Ldeny_pop:16
	bsr .Lrx:16
	beq .Ldeny_pop:16
	bsr .Lsimplex:16
	beq .Lsetup_error_pop:16
	bsr .Lscale:16
	beq .Lcal_error_pop:16
	bsr .Lvfo_record:16
	mov.b @er2, r0l
	cmp.b #9, r0l               ; simplex SSB, CW, AM, FM, RTTY or DATA
	bhi .Lsetup_error_pop:16
	mov.l @(FREQ,er2), er0
	mov.l @rx_hz:24, er1
	cmp.l er1, er0
	bne .Lsetup_error_pop:16
	mov.l @tx_hz:24, er1
	cmp.l er1, er0
	bne .Lsetup_error_pop:16
	bsr _scan_plan:16
	cmp.w #0, r0
	beq .Lrange_error_pop:16
	mov.w r1, @-er7
	mov.w r0, @-er7
	bsr .Lacquire_pass:16
	mov.w @er7+, r2
	mov.w @er7+, r3
	cmp.l #2, er0
	bne .Lbusy_pop:16
	mov.w r3, @(42,er1)
	mov.w r2, @(44,er1)
	mov.w @er7+, r0             ; r0h = 0x80 (shortcut) or 0x00 (grid MULTI)
	mov.b @held:24, r0l
	or.b r0h, r0l
	mov.b r0l, @(62,er1)
	bsr .Lvfo_record:16
	mov.b @split:24, r0l
	and.b #0x80, r0l
	mov.b r0l, @(61,er1)
	mov.l @(FREQ,er2), er0
	mov.l er0, @(48,er1)
	mov.l er0, @(52,er1)
	mov.b @er2, r0l
	mov.b r0l, @(56,er1)
	mov.b @fp_cursor:24, r0l
	mov.b r0l, @(57,er1)
	mov.w #PASS_TICKS, r0        ; nominal ten seconds, not a hardware cutoff
	mov.w r0, @(58,er1)
	mov.b @encoder:24, r0l
	mov.b r0l, @dial:24
	mov.b #200, r0l             ; release within two seconds or cancel
	mov.b r0l, @ticks:24
	mov.b #RELEASE, r0l
	mov.b r0l, @phase:24
	; Settle existing VFO saves while still at the operator's exact
	; frequency. Never write dirty flags ourselves or flush a scan point.
	; Stock flush_vfo clears BOTH full-record bits (0x80 and 0x20) at once,
	; so when both VFOs need a full save, flush the inactive VFO first and
	; then persist the active VFO via save_vfo before settling any remaining
	; active mode/frequency dirty bit. Preserve ER4-ER6 across stock calls
	; for key-bus callers (modal_key / function-pages).
	bsr .Lpending:16
	beq .Larmed
	stm.l er4-er6, @-er7
	mov.b @motion:24, r0l
	and.b #0xa0, r0l
	cmp.b #0xa0, r0l
	bne .Lflush_active
	btst #7, @split:24
	bne .Lflush_other_a
	jsr @load_b:24
	bra .Lflush_other
.Lflush_other_a:
	jsr @load_a:24
.Lflush_other:
	jsr @flush_vfo:24
	jsr @load_rx:24
	jsr @save_vfo:24
	bra .Lflush_check
.Lflush_active:
	jsr @load_rx:24
	jsr @flush_vfo:24
.Lflush_check:
	; A full flush can leave the mode/frequency bit pending.
	bsr .Lpending:16
	beq .Larmed_restore
	jsr @load_rx:24
	jsr @flush_vfo:24
.Larmed_restore:
	ldm.l @er7+, er4-er6
.Larmed:
	sub.w r0, r0
	rts
.Ldeny_pop:
	adds #2, er7
	bra .Ldeny:16
.Lsetup_error_pop:
	adds #2, er7
.Lsetup_error:
	mov.l #.Lsimplex_msg, er1
	bra .Lreason
.Lcal_error_pop:
	adds #2, er7
.Lcal_error:
	mov.l #.Lcal_msg, er1
	bra .Lreason
.Lrange_error_pop:
	adds #2, er7
.Lrange_error:
	mov.l #.Lrange_msg, er1
	bra .Lreason
.Lbusy_pop:
	adds #2, er7
.Lbusy:
	mov.l #.Lbusy_msg, er1
.Lreason:
	mov.l #frozen_a, er2
	bsr .Lcopy16:16
	mov.b #4, r0l
	mov.b r0l, @fp_active:24
	bset #7, @popup:24
.Ldeny:
	stm.l er4-er6, @-er7
	jsr @beep_error:24
	ldm.l @er7+, er4-er6
	rts

.Lacquire_pass:
	mov.l #5, er0
	mov.l #LEASE_BYTES, er1
	mov.l #LEASE_TICKS, er2     ; independent watchdog, never write its countdown
	jsr @acquire:24
	mov.l er0, @lease:24
	jmp @inspect:24

; ER2 = selected record, R3L = its stock persistence bits. Never use a
; pointer from scratch. Inactive VFO saves do not cover temporary points.
.Lvfo_record:
	mov.l #mode, er2
	mov.b #0xc0, r3l
	btst #7, @split:24
	beq .Lselected
	add.l #90, er2
	mov.b #0x30, r3l
.Lselected:
	rts
.Lpending:
	bsr .Lvfo_record
	mov.b @motion:24, r0l
	and.b r3l, r0l
	rts

; Simplex, no overlays, competing controls or warnings.
.Lcommon:
	bsr .Lscale:16
	beq .Lunsafe:16
	bsr .Lsimplex:16
	beq .Lunsafe:16
	bra .Lenvironment
.Lscale:
	bsr sweep_lookup_scale:16
	beq .Lunsafe:16
	cmp.b #0, r2l
	beq .Lunsafe:16
	cmp.b #255, r2l
	rts
.Lsimplex:
	mov.b @memory:24, r0l
	cmp.b #0x80, r0l
	bne .Lunsafe:16
	btst #4, @split:24
	bne .Lunsafe:16
	bsr .Lvfo_record:16
	mov.b @(2,er2), r0l
	btst #7, r0l
	bne .Lunsafe:16
	mov.b #1, r0l
	rts
.Lenvironment:
	btst #7, @link_flags:24
	beq .Lunsafe:16
	btst #4, @link_flags:24
	beq .Llink_ok
	; Busy PANEL plot redraws can trigger up to two stock retries before ACK.
	; Never extend a point or advance RX until ACK; abort on a third miss.
	mov.b @phase:24, r0l
	cmp.b #SETTLE, r0l
	blo .Lunsafe:16
	cmp.b #STEP_SETTLE, r0l
	bhi .Lunsafe:16
	mov.b @retries:24, r0l
	cmp.b #2, r0l
	blo .Lunsafe:16
.Llink_ok:
	mov.l #sweep_common_guards, er0
	bra .Lguard_walk:8
.Lnotice_env:
	btst #7, @link_flags:24
	beq .Lunsafe:16
	mov.l #sweep_ui_guards, er0
	bra .Lguard_walk:8
.Lrx:
	mov.l #sweep_rx_guards, er0
.Lguard_walk:
	stm.l er2-er3, @-er7
	mov.l er0, er2
	bsr sweep_rx_guard_walk:16
	ldm.l @er7+, er2-er3
	mov.b r0l, r0l
	rts
.Lunsafe:
	sub.b r0l, r0l
	rts

_scan_event:
	cmp.b #0, r0l
	beq .Lreset:16
	mov.b @phase:24, r1l
	beq .Learly
	cmp.b #RESULT, r1l         ; Function Pages owns dismissal in review
	beq .Learly
	cmp.b #2, r0l
	bne .Lrun
	mov.b #1, r0l              ; cancel supersedes pause before CLEANUP
	mov.b r0l, @abort_scan:24
.Learly:
	rts
.Lrun:
	mov.l er4, @-er7
	mov.l @lease:24, er0
	jsr @inspect:24
	mov.l er1, er4
	cmp.l #3, er0
	beq .Labort:16
	cmp.l #2, er0
	beq .Lactive
	; Lost ownership: withdraw without touching foreign scratch or VFO.
	mov.w #0x0202, r0
	jsr @tx_call:24
	bsr .Lreset:16
	bra .Ldone:16
.Lactive:
	mov.b @abort_scan:24, r0l
	bne .Labort:16
	mov.b @ticks:24, r0l
	beq .Labort:16
	mov.w @(58,er4), r0
	beq .Labort_gen:16
	dec.w #1, r0
	mov.w r0, @(58,er4)
	beq .Labort_gen:16
	bsr .Lcommon:16
	beq .Lcommon_abort:16
	mov.b @encoder:24, r0l
	mov.b @dial:24, r1l
	cmp.b r0l, r1l
	bne .Labort:16
	mov.b @split:24, r0l
	and.b #0x80, r0l
	mov.b @(61,er4), r1l
	cmp.b r0l, r1l
	bne .Labort:16
	bsr .Lpending:16           ; never begin or continue with a new dirty record
	bne .Labort:16
	mov.b @er2, r0l
	mov.b @(56,er4), r1l
	cmp.b r0l, r1l
	bne .Labort:16
	mov.l @(FREQ,er2), er0
	mov.l @(52,er4), er1
	cmp.l er0, er1
	bne .Labort:16
	mov.b @phase:24, r0l
	cmp.b #RELEASE, r0l
	beq .Lrelease:16
	mov.l @held:24, er1
	bne .Labort:16
	cmp.b #DRAIN, r0l
	beq .Ldrain:16
	cmp.b #KEYING, r0l
	beq .Lkeying:16
	cmp.b #SAMPLE, r0l
	beq .Lsample:16
	cmp.b #BLANK, r0l
	beq .Lblank_step:16
	cmp.b #STEP_SETTLE, r0l
	beq .Lstep_settle:16
	bsr .Lrx:16
	beq .Labort:16
	; Retry clears for retransmission. Wait for ACK, not just that bit.
	mov.b @retries:24, r0l
	cmp.b #1, r0l
	blo .Labort:16
	mov.b @link_flags:24, r0l
	and.b #0x58, r0l
	bne .Ldone:16
	bsr .Lcount:16
	bne .Ldone:16
	; A delay never authorizes a point by itself. Verify synth completion
	; and both effective frequencies before asking the stock sequencer.
	mov.b @synth:24, r0l
	and.b #0xa0, r0l
	bne .Labort:16
	mov.l @(52,er4), er1
	mov.l @rx_hz:24, er0
	cmp.l er1, er0
	bne .Labort:16
	mov.l @tx_hz:24, er0
	cmp.l er1, er0
	bne .Labort:16
	mov.b @phase:24, r0l
	cmp.b #RESTORE, r0l
	beq .Lfinish_pass:16
	cmp.b #REST, r0l
	beq .Lrenew:16
	cmp.b #NEXT, r0l
	beq .Lnext:16
	cmp.b #SETTLE, r0l
	beq .Lstart:16
	cmp.b #QUIET, r0l
	bne .Labort:16
	mov.b @(41,er4), r0l
	cmp.b #POINTS, r0l
	beq .Lrestore:16
	bhi .Labort:16
	bra .Lpoint:16
.Lrelease:
	bsr .Lrx:16
	beq .Labort:16
	bsr .Lcount:16
	beq .Labort:16
	; A shortcut (bit 7 set) must be released within one second. Never
	; reinterpret a held or replaced opening key as a request for another pass.
	; For F+chords, allow monotonic narrowing as the two keys release in any order.
	mov.b @(62,er4), r1h
	btst #7, r1h
	beq .Lcheck_held
	mov.b @ticks:24, r0l
	cmp.b #100, r0l
	bls .Labort:16
.Lcheck_held:
	mov.l @held:24, er0
	beq .Lreleased
	and.l #0x00ffffff, er0
	bne .Labort:16
	mov.b @held:24, r0l
	mov.b r1h, r1l
	and.b #0x7f, r1l
	mov.b r1l, r0h
	not.b r0h
	and.b r0l, r0h
	bne .Labort:16
	and.b r0l, r1l
	and.b #0x80, r1h
	or.b r1l, r1h
	mov.b r1h, @(62,er4)
	bra .Ldone:16
.Lreleased:
	mov.b @ticks:24, r0l
	cmp.b #100, r0l
	bhi .Lfirst
	mov.b #1, r0l               ; hold: repeat until explicitly stopped
	mov.b r0l, @(60,er4)
	bra .Lfirst
.Lnext:
	bsr .Lhome:16
	beq .Labort:16
	; Never join two passes or label a stale sample at the moving cursor.
	mov.l er4, er1
	mov.b #42, r0l
	sub.b r0h, r0h
.Lnew_trace:
	mov.b r0h, @er1+
	dec.b r0l
	bne .Lnew_trace
.Lfirst:
	mov.w #PASS_TICKS, r0
	mov.w r0, @(58,er4)
.Lpoint:
	bsr .Lnext_freq:16
	beq .Labort:16
	mov.b #SETTLE, r1l
	bra .Ltune
.Lnext_freq:
	; Revalidate the plan before each VFO step (RX or blanked relay-held).
	mov.l @(48,er4), er0
	bsr _scan_plan:16
	cmp.w #0, r0
	beq .Lnf_bad
	mov.w @(44,er4), r2
	cmp.w r2, r0
	bne .Lnf_bad
	mov.w @(42,er4), r2
	cmp.w r2, r1
	bne .Lnf_bad
	mov.b @(41,er4), r1l
	cmp.b #POINTS, r1l
	bhs .Lnf_bad
	mulxu.b r1h, r1
	add.w r1, r0
	mov.w #1000, r1
	mulxu.w r1, er0
	mov.l er0, er0              ; Z clear (non-zero Hz)
	rts
.Lnf_bad:
	sub.l er0, er0
	rts
.Lrestore:
	mov.l @(48,er4), er0
	mov.b #RESTORE, r1l
.Ltune:
	mov.b r1l, @phase:24
	mov.l er0, @(52,er4)
	; Change only the RAM frequency field. No direct synthesizer writes,
	; CAT commands, band changes or persistent VFO-dirty requests.
	bsr .Lvfo_record:16
	mov.l er0, @(FREQ,er2)
	jsr @mark_dirty:24
	mov.b #3, r0l
	bra .Ltimer:16
.Lstart:
	btst #0, @io_porti:24
	beq .Labort_pll:16
	mov.w #0x0208, r0           ; start relay-held pass (dual watchdogs)
	jsr @tx_call:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Labort_gen:16
	mov.b #KEYING, r0l
	mov.b r0l, @phase:24
	mov.b #12, r0l             ; abort on missing gate, never retry
	bra .Ltimer:16
.Lkeying:
	btst #0, @io_porti:24
	beq .Labort_pll:16
	bsr .Lowned:16
	beq .Labort_gen:16
	bsr .Lgate:16
	bne .Lfirst_tick
	bsr .Lcount:16
	beq .Labort_gen:16
	bra .Ldone:16
.Lfirst_tick:
	btst #0, @io_porti:24
	beq .Labort_pll:16
	bsr .Lread_reflected:16
	beq .Labort_clip:16
	mov.b #SAMPLE, r0l
	mov.b r0l, @phase:24
	sub.w r0, r0
	mov.w r0, @(46,er4)
	mov.b r0l, @(63,er4)
	mov.b #8, r0l              ; nominal 80 ms after observing the gate
	bra .Ltimer:16
.Lsample:
	btst #0, @io_porti:24
	beq .Labort_pll:16
	bsr .Lowned:16
	beq .Labort_gen:16
	bsr .Lgate:16
	beq .Labort_gen:16
	bsr .Lread_reflected:16
	beq .Labort_clip:16
	bsr .Lcount:16
	cmp.b #4, r0l              ; skip first three full ticks (take ticks 4..0)
	bhi .Ldone:16
	bsr .Lreading:16
	mov.b @abort_scan:24, r0l
	bne .Labort:16
	mov.b @ticks:24, r0l
	bne .Ldone:16
	; Commit the completed point before blanking or tearing down to RX.
	sub.l er0, er0
	mov.b @(41,er4), r0l
	cmp.b #POINTS, r0l
	bhs .Labort_gen:16
	mov.l er4, er2
	add.l er0, er2
	sub.b r1l, r1l
	mov.b r1l, @er2              ; a gap replaces any old reading
	mov.b @(47,er4), r1l
	cmp.b #3, r1l
	blo .Lgap
	mov.b @(46,er4), r0h
	mov.b @(63,er4), r1h
	and.b #0x70, r1h
	shlr.b #2, r1h
	shlr.b r1h                  ; 2 * hi_count
	cmp.b r1l, r1h              ; round up when at least half hit min + 1
	blo .Lstore
	inc.b r0h
.Lstore:
	mov.b r0h, @er2
.Lgap:
	inc.b r0l
	mov.b r0l, @(41,er4)
	cmp.b #POINTS, r0l
	beq .Lend_pass
	; Snapshot RF hardware segment indices while still on this point, then
	; blank RF gate (io_phdr bit 2 -> 0) while holding TX/RX relay closed.
	mov.b @lpf_band:24, r0l
	mov.b r0l, @(46,er4)
	mov.b @vco_band:24, r0l
	mov.b r0l, @(47,er4)
	mov.b @power_group:24, r0l
	mov.b r0l, @(62,er4)
	mov.b @cal_band:24, r0l
	mov.b r0l, @(63,er4)
	mov.w #0x0209, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Labort_gen:16
	mov.b #BLANK, r0l
	mov.b r0l, @phase:24
	mov.b #4, r0l              ; wait for confirmed RF-gate-low before stepping
	bra .Ltimer:16
.Lend_pass:
	mov.w #0x0202, r0
	jsr @tx_call:24
	mov.b #DRAIN, r0l
	mov.b r0l, @phase:24
	mov.b #50, r0l
	bra .Ltimer:16
.Lblank_step:
	bsr .Lowned:16
	beq .Labort_gen:16
	bsr .Lrelay_held:16
	beq .Labort_gen:16
	btst #2, @phdr:24
	beq .Lblank_ready
	bsr .Lcount:16
	beq .Labort_gen:16
	bra .Ldone:16
.Lblank_ready:
	mov.b @retries:24, r0l
	cmp.b #1, r0l
	blo .Labort:16
	mov.b @link_flags:24, r0l
	and.b #0x58, r0l
	bne .Ldone:16
	bsr .Lnext_freq:16
	beq .Labort_gen:16
	mov.b #STEP_SETTLE, r1l
	mov.b r1l, @phase:24
	mov.l er0, @(52,er4)
	bsr .Lvfo_record:16
	mov.l er0, @(FREQ,er2)
	jsr @mark_dirty:24
	mov.b #2, r0l              ; 20 ms blanked synth + PLL settle
	bra .Ltimer:16
.Lstep_settle:
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Labort_gen:16
	bsr .Lrelay_held:16
	beq .Labort_gen:16
	btst #2, @phdr:24          ; RF gate must remain low across VFO step
	bne .Labort_gen:16
	mov.b @retries:24, r0l
	cmp.b #1, r0l
	blo .Labort:16
	mov.b @link_flags:24, r0l
	and.b #0x58, r0l
	bne .Ldone:16
	bsr .Lcount:16
	bne .Ldone:16
	mov.b @synth:24, r0l
	and.b #0xa0, r0l
	bne .Labort_gen:16
	mov.l @(52,er4), er1
	mov.l @tx_hz:24, er0
	cmp.l er1, er0
	bne .Labort_gen:16
	; Confirm TX LPF, VCO, PA band group, and cal band stayed invariant.
	; Any segment change triggers full RX teardown instead of unblanking.
	mov.b @lpf_band:24, r0l
	mov.b @(46,er4), r1l
	cmp.b r1l, r0l
	bne .Lend_pass:16
	mov.b @vco_band:24, r0l
	mov.b @(47,er4), r1l
	cmp.b r1l, r0l
	bne .Lend_pass:16
	mov.b @power_group:24, r0l
	mov.b @(62,er4), r1l
	cmp.b r1l, r0l
	bne .Lend_pass:16
	mov.b @cal_band:24, r0l
	mov.b @(63,er4), r1l
	cmp.b r1l, r0l
	bne .Lend_pass:16
	btst #0, @io_porti:24
	beq .Labort_pll:16
	mov.w #0x020a, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Labort_gen:16
	mov.b #KEYING, r0l
	mov.b r0l, @phase:24
	mov.b #12, r0l
	bra .Ltimer:16
.Ldrain:
	; Once our request is gone a new carrier bit belongs to DATA PTT.
	btst #1, @spot:24
	bne .Labort:16
	bsr .Lrx:16
	bne .Ldrained
	bsr .Lcount:16
	beq .Labort_gen:16
	bra .Ldone:16
.Ldrained:
	mov.b #QUIET, r0l
	mov.b r0l, @phase:24
	mov.b #3, r0l              ; additional RX buffer before changing VFO
.Ltimer:
	mov.b r0l, @ticks:24
	bra .Ldone:16
.Lcount:
	mov.b @ticks:24, r0l
	dec.b r0l
	mov.b r0l, @ticks:24
	rts
.Lowned:
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lunsafe:16
	mov.l @tx_hz:24, er0
	mov.l @(52,er4), er1
	cmp.l er1, er0
	bne .Lunsafe:16
	mov.b #1, r0l
	rts
.Lrelay_held:
	mov.b @seq:24, r0l
	cmp.b #3, r0l
	bne .Lunsafe:16
	btst #7, @wait_flags:24
	beq .Lunsafe:16
	btst #1, @phdr:24
	beq .Lunsafe:16
	mov.b #1, r0l
	rts
.Lgate:
	bsr .Lrelay_held
	beq .Lunsafe:16
	btst #2, @phdr:24
	rts

; The meter returns an invalid sentinel for full scale. In Sweep a clipped
; reflected byte must abort, even while settling, not become another gap.
.Lread_reflected:
	mov.b @reflected:24, r1l
	cmp.b #255, r1l
	rts

; Require at least three consecutive settled floor readings within a 1-tenth
; span (max - min <= 1). High SWR (>= 3.0:1) plots normally on the auto-scaled
; graph; overrange (> 9.9:1, SWR_HIGH = 254) clamps to 9.9 (99).
; Zero reflected remains a gap: indistinguishable from detector floor.
.Lreading:
	bsr .Lscale:16
	beq .Lcal_trip:16
	cmp.b #0, r1l
	beq .Linvalid:16
	mov.b @forward:24, r0l
	mov.b #1, r2h
	jsr @swr_sample:24
	cmp.b #255, r0h
	beq .Linvalid:16
	cmp.b #254, r0l             ; overrange (> 9.9:1): clamp to 9.9 on graph
	bne .Lcandidate:8
	mov.b #99, r0l
.Lcandidate:
	; r0l = floor swr10 (10..99).
	; Scratch 46 = min, 47 = count (0..5),
	; 63 = [bit 7: last_is_hi | bits 6..4: hi_count (0..5) | bits 2..0: tail_len].
	mov.b @(47,er4), r1h
	beq .Lseed:16
	mov.b @(46,er4), r1l
	mov.b @(63,er4), r2l
	cmp.b r1l, r0l
	beq .Lhit_min
	blo .Lbelow_min
	; r0l > min: check min + 1, then min + 2 (shift up preserving trailing min + 1 run)
	inc.b r1l
	cmp.b r1l, r0l
	beq .Lhit_hi
	inc.b r1l
	cmp.b r1l, r0l
	bne .Lseed:16
	btst #7, r2l
	beq .Lseed:16
	dec.b r1l                   ; new min = old min + 1
	mov.b r1l, @(46,er4)
	and.b #0x07, r2l
	inc.b r2l
	mov.b r2l, @(47,er4)        ; new count = tail_len + 1
	mov.b #0x91, r2l            ; last_is_hi=1, hi_count=1, tail_len=1
	mov.b r2l, @(63,er4)
	rts
.Lhit_min:
	inc.b r1h
	mov.b r1h, @(47,er4)
	btst #7, r2l
	bne .Lhit_min_flip
	inc.b r2l
	mov.b r2l, @(63,er4)
	rts
.Lhit_min_flip:
	and.b #0x70, r2l
	or.b #0x01, r2l
	mov.b r2l, @(63,er4)
	rts
.Lhit_hi:
	inc.b r1h
	mov.b r1h, @(47,er4)
	add.b #0x10, r2l            ; hi_count++ (<= 5, bit 7 preserved)
	btst #7, r2l
	beq .Lhit_hi_flip
	inc.b r2l
	mov.b r2l, @(63,er4)
	rts
.Lhit_hi_flip:
	and.b #0x70, r2l
	or.b #0x81, r2l
	mov.b r2l, @(63,er4)
	rts
.Lbelow_min:
	; r0l < min: accept iff x == min - 1 and last_is_hi == 0 (preserve trailing min run)
	dec.b r1l
	cmp.b r1l, r0l
	bne .Lseed
	btst #7, r2l
	bne .Lseed
	mov.b r0l, @(46,er4)
	and.b #0x07, r2l
	mov.b r2l, r1h
	inc.b r1h
	mov.b r1h, @(47,er4)        ; new count = tail_len + 1
	shll.b #2, r2l
	shll.b #2, r2l              ; new hi_count = tail_len << 4, last_is_hi = 0
	or.b #0x01, r2l             ; tail_len = 1
	mov.b r2l, @(63,er4)
	rts
.Lseed:
	mov.b r0l, @(46,er4)
	mov.b #1, r0l
	mov.b r0l, @(47,er4)
	mov.b r0l, @(63,er4)        ; last_is_hi=0, hi_count=0, tail_len=1
	rts
.Linvalid:
	sub.w r0, r0
	mov.w r0, @(46,er4)
	mov.b r0l, @(63,er4)
	rts
.Lcal_trip:
	mov.b #0x0d, r0l            ; code 3 (CHECK SWR CAL) | abort
	mov.b r0l, @abort_scan:24
	rts

; Only reached after checking the sequencer, PANEL, synth and both frequencies.
.Lfinish_pass:
	bsr .Lhome:16
	beq .Labort:16
	mov.b @(60,er4), r0l
	beq .Lshow:16
	mov.b #REST, r0l
	mov.b r0l, @phase:24
	mov.w #REST_BUDGET, r0
	mov.w r0, @(58,er4)
	mov.b #REST_TICKS, r0l
	bra .Ltimer:16
.Lhome:
	mov.b @(41,er4), r0l
	cmp.b #POINTS, r0l
	bne .Lnot_home
	mov.l @(48,er4), er0
	mov.l @(52,er4), er1
	cmp.l er1, er0
	bne .Lnot_home
	mov.b @fp_active:24, r0l
	bne .Lnot_home
	mov.b @(57,er4), r0l
	mov.b @fp_cursor:24, r1l
	cmp.b r0l, r1l
	bne .Lnot_home
	mov.b #1, r0l
	rts
.Lnot_home:
	sub.b r0l, r0l
	rts

; One foreground callback, no queued grant: close the completed pass and
; acquire a new token. Keep the trace on the stack, not in released scratch.
.Lrenew:
	bsr .Lhome:16
	beq .Labort:16
	sub.l #LEASE_BYTES, er7
	mov.l er4, er1
	mov.l er7, er2
	mov.b #LEASE_BYTES/4, r0l
	bsr .Lwords:16
	bsr .Lclose_lease:16
	cmp.l #1, er0
	bne .Lrenew_failed
	bsr .Lacquire_pass:16
	cmp.l #2, er0
	bne .Lrenew_failed
	mov.l er1, er2
	mov.l er7, er1
	mov.b #LEASE_BYTES/4, r0l
	bsr .Lwords:16
	add.l #LEASE_BYTES, er7
	mov.b #NEXT, r0l             ; recheck RX, PANEL and inputs on the next tick
	mov.b r0l, @phase:24
	mov.b #1, r0l
	bra .Ltimer:16
.Lrenew_failed:
	add.l #LEASE_BYTES, er7
	bra .Ldrop:16               ; already home in RX, never retry the grant

.Lshow:
	mov.b @fp_active:24, r0l
	bne .Ldrop:16
	mov.b @(57,er4), r0l
	mov.b @fp_cursor:24, r1l
	cmp.b r0l, r1l
	bne .Ldrop:16
	mov.l er4, er1
	mov.l #frozen_a, er2
	bsr .Lcopy16:16
	mov.l #frozen_b, er2
	bsr .Lcopy16:16
	mov.l #frozen_c, er2
	mov.b #2, r0l
	bsr .Lwords:16
	mov.b @er1, r0l
	mov.b r0l, @er2
	mov.b @(43,er4), r0l
	mov.b r0l, @frozen_c+9:24
	mov.w @(44,er4), r0
	mov.w r0, @frozen_c+10:24
	mov.b @(42,er4), r0h
	mov.b @(41,er4), r0l
	mov.w r0, @-er7
	bsr .Ldiscard:16             ; no scratch lease or deadline in review
	mov.w @er7+, r0
	mov.b r0h, @ticks:24
	mov.b r0l, @dial:24
	mov.b #RESULT, r0l
	mov.b r0l, @phase:24
	mov.b #4, r0l
	mov.b r0l, @fp_active:24
	bset #7, @popup:24
	bra .Ldone:16
.Lcommon_abort:
	btst #6, @swr_flags:24
	bne .Labort_pll
	bsr .Lscale:16
	beq .Labort_cal
	bra .Labort
.Labort_clip:
	mov.b #0x05, r0l            ; code 1 (DETECTOR CLIP) | abort
	bra .Labort_set
.Labort_pll:
	mov.b #0x09, r0l            ; code 2 (PLL UNLOCKED) | abort
	bra .Labort_set
.Labort_cal:
	mov.b #0x0d, r0l            ; code 3 (CHECK SWR CAL) | abort
	bra .Labort_set
.Labort_gen:
	mov.b #0x11, r0l            ; code 4 (SWEEP ABORTED) | abort
.Labort_set:
	mov.b @abort_scan:24, r0h
	bne .Labort                 ; never overwrite an earlier user cancel/pause/fault
	mov.b r0l, @abort_scan:24
.Labort:
	mov.b @phase:24, r0l
.Lstop:
	cmp.b #STOP, r0l
	beq .Lwithdraw
	mov.b #4, r0l
	mov.b r0l, @ticks:24
	mov.b #STOP, r0l
	mov.b r0l, @phase:24
	bset #0, @abort_scan:24
.Lwithdraw:
	; A pause or fault notice is discarded if an independent PTT or competing
	; control intervenes while waiting for RX. Never shorten withdrawal or recovery.
	mov.b @abort_scan:24, r0l
	and.b #0x1e, r0l            ; bit 1 (pause) or bits 4..2 (fault code)
	beq .Lstop_tx
	btst #1, r0l
	beq .Lcheck_fault_env
	bsr .Lcommon:16
	beq .Lcancel_pause
	bra .Lcheck_competing_tx
.Lcheck_fault_env:
	bsr .Lnotice_env:16
	beq .Lcancel_pause
.Lcheck_competing_tx:
	btst #0, @txb_active:24     ; allow our own request until withdrawn
	bne .Lstop_tx
	btst #1, @spot:24
	beq .Lstop_tx
.Lcancel_pause:
	mov.b #1, r0l               ; clear pause and fault code, keep abort bit
	mov.b r0l, @abort_scan:24
.Lstop_tx:
	mov.w #0x0202, r0
	jsr @tx_call:24
	bsr .Lrx:16
	bne .Lrecover
	mov.b #4, r0l             ; held PTT owns TX, never restore under it
	mov.b r0l, @ticks:24
	bra .Ldone:16
.Lrecover:
	bsr .Lcount:16
	bne .Ldone:16
	; Only restore the record we borrowed. A change of RX selector must
	; not leave a temporary point parked in the now-inactive record.
	mov.l #mode, er2
	mov.b @(61,er4), r3l
	beq .Loriginal_a
	add.l #90, er2
.Loriginal_a:
	mov.l @(FREQ,er2), er0
	mov.l @(52,er4), er1
	cmp.l er1, er0
	bne .Ldrop:16             ; operator changed the frequency: don't undo it
	mov.l @(48,er4), er1
	cmp.l er1, er0
	beq .Lverify
	mov.l er1, @(52,er4)
	mov.l er1, @(FREQ,er2)
	jsr @mark_dirty:24
	bra .Lwait_rx
.Lverify:
	mov.b @split:24, r0l
	and.b #0x90, r0l
	cmp.b r3l, r0l
	bne .Ldrop                ; no review if RX changed or split took over
	mov.l @rx_hz:24, er0
	cmp.l er1, er0
	bne .Lwait_rx
	mov.l @tx_hz:24, er0
	cmp.l er1, er0
	bne .Lwait_rx
	mov.b @abort_scan:24, r0l
	and.b #0x1e, r0l
	beq .Ldrop
	mov.l @lease:24, er0
	jsr @inspect:24
	cmp.l #2, er0
	bne .Ldrop
	mov.b @abort_scan:24, r0l
	btst #1, r0l
	beq .Lcheck_fault_notice:16
	; Never present the unrefreshed tail as part of a paused pass.
	bsr .Lcommon:16
	beq .Ldrop
	sub.l er0, er0
	mov.b @(41,er4), r0l
	mov.l er4, er1
	add.l er0, er1
	sub.b r2l, r2l              ; clear via R2, preserving ER1
.Lblank:
	cmp.b #POINTS, r0l
	bhs .Lshow:16
	mov.b r2l, @er1
	adds #1, er1
	inc.b r0l
	bra .Lblank
.Lwait_rx:
	mov.b #4, r0l
	mov.b r0l, @ticks:24
	bra .Ldone
.Ldrop_pop:
	adds #2, er7
.Ldrop:
	bsr .Ldiscard:16
.Ldone:
	mov.l @er7+, er4
	rts
.Lcheck_fault_notice:
	and.b #0x1c, r0l
	beq .Ldrop
	cmp.b #0x10, r0l
	bhi .Ldrop
	mov.w r0, @-er7             ; save fault code across .Lnotice_env / .Ldiscard
	bsr .Lnotice_env:16
	beq .Ldrop_pop
	mov.b @fp_active:24, r0l
	bne .Ldrop_pop
	mov.b @(57,er4), r0l
	mov.b @fp_cursor:24, r1l
	cmp.b r0l, r1l
	bne .Ldrop_pop
	bsr .Ldiscard:16
	mov.w @er7+, r0
	add.b #-4, r0l              ; code 1..4 -> 0, 4, 8, 12
	extu.w r0
	shll.w #2, r0               ; -> 0, 16, 32, 48
	extu.l er0
	add.l #.Lfault_msgs, er0
	mov.l er0, er1
	bsr .Lreason:16
	bra .Ldone
.Ldiscard:
	bsr .Lclose_lease:16
	bra .Lreset
	SCRATCH_LEASE_DEFINE_CLOSE .Lclose_lease, .Lclose_discard, lease, LEASE_BYTES/4
.Lreset:
	sub.l er0, er0
	mov.l er0, @lease:24
	mov.w r0, @phase:24
	mov.b r0l, @abort_scan:24
	mov.b r0l, @dial:24
	rts

; Route only the display builder through the selected tool. Normal operating
; state, sequencer checks and warning popups remain stock between frames.
	.global _scan_frame
_scan_frame:
	mov.b @phase:24, r0l
	cmp.b #SETTLE, r0l
	blo .Lstock
	cmp.b #RESULT, r0l
	blo .Llive
	cmp.b #REST, r0l
	blo .Lstock
	cmp.b #STEP_SETTLE, r0l
	bhi .Lstock
.Llive:
	mov.b @fp_active:24, r0l
	bne .Lstock
	bsr .Lcommon:16
	beq .Lstock
	mov.b #4, r0l
	mov.b r0l, @fp_active:24
	bset #7, @popup:24
	jsr @build_frame:24
	bclr #7, @popup:24
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	rts
.Lstock:
	jmp @build_frame:24

; Plan before acquiring scratch or touching the VFO. ER0 = exact home Hz.
; Return R0 = lower kHz (zero refuses), R1H = step kHz, R1L = home cursor.
; The MAIN 01-10 selector returns a count in R4 and Hz pairs at ER2.
; It neither selects a VFO nor requests TX. Never join disjoint records.
	.global _scan_plan
_scan_plan:
	cmp.l #54000000, er0       ; bound every kHz quotient before division
	bhs .Lno_plan:16
	mov.l er4, @-er7
	mov.l er0, @-er7
	jsr @tx_ranges:24
	mov.l @er7+, er0
	mov.w r4, r3
	mov.l @er7+, er4
	cmp.w #1, r3
	blo .Lno_plan:16
	cmp.w #11, r3
	bhi .Lno_plan:16
.Lregion:
	mov.l @er2+, er1
	cmp.l er1, er0
	blo .Lno_plan:16
	cmp.l @er2, er0
	bls .Lsegment
	adds #4, er2
	dec.w #1, r3
	bne .Lregion
	bra .Lno_plan:16
.Lsegment:
	; Whole-kHz inner limits. Stock maxima are inclusive; keep the grid
	; at least 1 kHz inside each half-open band, even on wide-TX radios.
	mov.l @er2, er3
	mov.w #1000, r2
	add.l #999, er1
	divxu.w r2, er1
	inc.w #1, r1
	adds #1, er3
	divxu.w r2, er3
	dec.w #1, r3
	divxu.w r2, er0             ; test membership BEFORE rounding home
	mov.l #.Lbands, er2
.Lband:
	mov.w @er2+, e1
	cmp.w e1, r0
	blo .Lno_plan:16
	mov.w @er2+, e1
	cmp.w e1, r0
	bhs .Lband
	mov.w @(-4,er2), e1
	inc.w #1, e1
	cmp.w e1, r1
	bhs .Lupper
	mov.w e1, r1
.Lupper:
	mov.w @(-2,er2), e1
	dec.w #1, e1
	cmp.w e1, r3
	bls .Lrounded
	mov.w e1, r3
.Lrounded:
	cmp.w #500, e0
	blo .Lfit
	inc.w #1, r0
.Lfit:
	; Largest centered 41-point grid up to +/-100 kHz. At the very
	; edge, move only the minimum span inward and keep CUR near home.
	mov.w r1, r2
	add.w #40, r2
	cmp.w r2, r3
	blo .Lno_plan
	mov.w r1, e1
	mov.w #0x0514, r1          ; step, cursor 20
.Ltry:
	mov.b r1h, r2l
	mulxu.b r1l, r2
	mov.w r0, e0
	sub.w r2, e0
	cmp.w e1, e0
	blo .Lsmaller
	add.w r0, r2
	cmp.w r3, r2
	bhi .Lsmaller
	mov.w e0, r0
	rts
.Lsmaller:
	dec.b r1h
	bne .Ltry
	sub.w #40, r3
	cmp.w e1, e0
	bhs .Lright_edge
	mov.w e1, r3
.Lright_edge:
	sub.w r3, r0
	bhs .Linside
	sub.w r0, r0
.Linside:
	cmp.w #40, r0
	bls .Lcursor_ok
	mov.w #40, r0
.Lcursor_ok:
	mov.b r0l, r1l
	mov.b #1, r1h
	mov.w r3, r0
	rts
.Lno_plan:
	sub.w r0, r0
	rts

	SWR_DEFINE_LOOKUP_SCALE sweep_lookup_scale
	SWR_DEFINE_TUNER_PATH sweep_tuner_path
	RX_GUARD_DEFINE_WALKER sweep_rx_guard_walk

	.section .rodata
	.align 2
sweep_common_guards:
	RX_GUARD_ENTRY swr_flags, 0x40
sweep_ui_guards:
	RX_GUARD_ENTRY panel_test, 0x08
	RX_GUARD_ENTRY trigger, 0x80
	RX_GUARD_ENTRY mode_flags, 0x89
	RX_GUARD_ENTRY atas, 0xb0
	RX_GUARD_ENTRY tuner, 0x80
	RX_GUARD_ENTRY scope_state, 0xff
	RX_GUARD_ENTRY scan_flags, 0x80
	RX_GUARD_ENTRY quick, 0x80
	RX_GUARD_ENTRY temp, 0x40
	RX_GUARD_ENTRY cw_edit, 0x80
	RX_GUARD_ENTRY special, 0x82
	RX_GUARD_ENTRY lists, 0x90
	RX_GUARD_ENTRY popup, 0xf8
	RX_GUARD_ENTRY mox, 0xf8
	RX_GUARD_ENTRY cat_flags, 0x80
	RX_GUARD_END
	.align 2
sweep_rx_guards:
	RX_GUARD_ENTRY txb_active, 0xff
	RX_GUARD_ENTRY seq, 0xff
	RX_GUARD_ENTRY phdr, 0x06
	RX_GUARD_ENTRY wait_flags, 0x80
	RX_GUARD_ENTRY temp, 0x01
	RX_GUARD_ENTRY spot, 0x02
	RX_GUARD_ENTRY mox, 0xf8
	RX_GUARD_ENTRY cat_flags, 0x80
	RX_GUARD_END
; Sweep policy in half-open kHz, independent of hardware expansion.
; No general coverage, channelized 60 m or interpolation between bands.
	.align 2
.Lbands:
	.word 1800,2000, 3500,4000, 7000,7300, 10100,10150, 14000,14350
	.word 18068,18168, 21000,21450, 24890,24990, 28000,29700, 50000,54000
.Lsimplex_msg: .ascii "USE SIMPLEX VFO "
.Lrange_msg:   .ascii "NO SWEEP RANGE  "
.Lbusy_msg:    .ascii "SWEEP BUSY      "
.Lfault_msgs:
.Lclip_msg:    .ascii "DETECTOR CLIP   "
.Lpll_msg:     .ascii "PLL UNLOCKED    "
.Lcal_msg:     .ascii "CHECK SWR CAL   "
.Labort_msg:   .ascii "SWEEP ABORTED   "
.Lback_cell:   .byte 4
	.ascii "BACK "
.Lname:
	.byte 5
	.ascii "SWEEP"
.Lheader:
	.byte 0,10,0x53
	.ascii "PLT1"
