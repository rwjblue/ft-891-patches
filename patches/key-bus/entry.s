; FT-891 MAIN 01-10: Shared 32-key dispatch bus & [F]-Shift preview (patches/key-bus).
;
; Key phases, MULTI rotation and the tail soft-key formatter share these
; erased (0xFF) four-byte callback slots:
;   0x40000..0x4007f  press[0..31]          (key_press_dispatch)
;   0x40080..0x400ff  short_release[0..31]  (key_short_release_dispatch)
;   0x40100..0x4017f  long_hold[0..31]      (key_long_hold_dispatch)
;   0x40180..0x401ff  multi_press[0..31]    (key_multi_press_dispatch)
;   0x40200..0x4027f  f_chord[0..31]        ([F] + second key 0..31)
;   0x40280..0x4029f  f_preview[0..7]       (live Shift preview while [F] held >= 250 ms)
;   0x402a0..0x402bf  modal_key[0..7]       (slots 4..7 also get repeat/final)
;   0x402c0..0x402df  turn[0..7]            (r0l=raw magnitude, r0h=0 forward/4 reverse)
;
; Built-in [F] ergonomics on the normal operating screen (RX, no menu/popup/list):
;   - When NO f_chord[0..31] or f_preview[0..7] slot is populated:
;       * Preserves stock 1.0 s [F] Menu long-hold and stock < 1.0 s F-LIST
;         release timing (no 2.0 s reload, no 250 ms peek-and-cancel, no preview).
;   - When ANY f_chord[0..31] or f_preview[0..7] slot is populated:
;       * Quick tap [F] (< 250 ms, key_hold_timer > 150) -> stock F-LIST.
;       * Hold [F] >= 250 ms (key_hold_timer <= 150 or second 1 s phase):
;           - Calls all populated f_preview[0..7] callbacks with er2 = payload base
;             (0xff2494: sub_freq_flags=+36, sub_text_line=+41, softkey_0..3=+100/+106/+112/+118).
;           - Extends Menu long-hold from 1.0 s to 2.0 s by reloading key_hold_timer = 200
;             once on the first 1.0 s expiry (kb_f_hold_flags = 1).
;           - Releasing [F] between 250 ms and 2.0 s without pressing another key
;             quietly cancels the preview (suppresses accidental F-LIST).
;           - Holding [F] to 2.0 s opens stock numbered Menu.
;
; Handler ABI:
;   Key/chord handlers: r0l = key index (0..31; second key for f_chord).
;     Scratch er0..er3 saved/restored by key-bus; preserve er4..er6.
;     Return r0l != 0 if handled; r0l == 0 to fall through to stock.
;   f_preview handlers: er2 = operating payload base (0xff2494).
;     Scratch er0..er3 saved/restored by key-bus; preserve er4..er6.

	.h8300sx
	.include "include/rx_guards.inc"
	.section .text
	.align 2

	.global _kb_key_press
	.global _kb_short_release
	.global _kb_long_hold
	.global _kb_multi_press
	.global _kb_softkey_preview
	.global _kb_turn, _kb_repeat, _kb_final

; Replace the step-count store, before Favorites and shift-multi. Both paths
; must still service APO and consume the raw encoder delta exactly once.
_kb_turn:
	mov.b r0l, @multi_steps:24
	stm.l er0-er3, @-er7
	mov.b @band_step_flags:24, r0h
	and.b #4, r0h
	mov.l #key_bus_turn_table, er3
	bsr kb_intercept:16
	ldm.l @er7+, er0-er3
	bne .Lturned
	jmp @multi_continue:24
.Lturned:
	jsr @apo_timer_reset:24
	jmp @multi_finish:24

; Older modal handlers must never see a new phase. In particular, a
; simultaneous chord can reach final release without a preceding press.
_kb_repeat:
	stm.l er0-er3, @-er7
	mov.b #4, r0h
	bsr kb_extended:16
	ldm.l @er7+, er0-er3
	beq .Lrepeat_stock
	rts
.Lrepeat_stock:
	jmp @key_repeat_hold_dispatch:24
_kb_final:
	stm.l er0-er3, @-er7
	mov.b #5, r0h
	bsr kb_extended:16
	ldm.l @er7+, er0-er3
	beq .Lfinal_stock
	rts
.Lfinal_stock:
	jmp @key_final_release_dispatch:24
kb_extended:
	mov.b @active_key_code:24, r0l
	mov.l #key_bus_modal_key_table + 16, er3
	bra kb_modal_tail:16

; ---------------------------------------------------------------------------
; Internal helpers: kb_is_normal_screen / kb_allows_shift
;   Returns r0l = 1 when safe, else 0. Preserves er1..er6 (er2 holds the
;   operating payload pointer in _kb_softkey_preview).
; ---------------------------------------------------------------------------
kb_is_normal_screen:
	RX_GUARD_CALL_PRESERVE_ER23 kb_normal_guards, kb_rx_guard_walk
	rts

; Chords can also bind in Menu or F-LIST, but never on secondary screens.
kb_allows_shift:
	RX_GUARD_CALL_PRESERVE_ER23 kb_shift_guards, kb_rx_guard_walk
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_has_f_shift_consumers
;   Scans contiguous key_bus_f_chord_table (32 slots, 0x40200..0x4027f) and
;   key_bus_f_preview_table (8 slots, 0x40280..0x4029f). Returns r0l = 1 if
;   any 32-bit slot is neither 0x00000000 nor 0xffffffff, else 0.
;   Preserves er1, er2, er4..er6 (er2 holds the payload pointer in preview).
; ---------------------------------------------------------------------------
kb_has_f_shift_consumers:
	mov.l	#key_bus_f_chord_table, er3
.Lhfs_loop:
	mov.l	@er3+, er0
	beq	.Lhfs_next:8
	inc.l	#1, er0
	bne	.Lhfs_yes:8
.Lhfs_next:
	cmp.l	#key_bus_f_preview_table + 32, er3
	bne	.Lhfs_loop:8
	sub.b	r0l, r0l
	rts
.Lhfs_yes:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_f_past_preview
;   Returns r0l = 1 if [F] has been held >= 250 ms (kb_f_hold_flags != 0 or
;   key_hold_timer <= 150), else 0.
; ---------------------------------------------------------------------------
kb_f_past_preview:
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Lfpp_yes:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#150, r0l
	bls	.Lfpp_yes:16
	sub.b	r0l, r0l
	rts
.Lfpp_yes:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_call_modal_key
;   Input:  r0l = active_key_code, r0h = phase (0=press, 1=short_release,
;           2=long_hold, 3=multi_press).
;   Output: r0l != 0 (Z clear) if a handler consumed the event.
; ---------------------------------------------------------------------------
kb_call_modal_key:
	mov.l #key_bus_modal_key_table, er3
kb_modal_tail:
	mov.l er4, @-er7
	mov.l #key_bus_modal_key_table + 32, er4
	mov.w r0, r2
	bsr .Lmk_scan:16
	bne .Lmk_hit:8
	mov.l #key_bus_modal_key_ext_table, er3
	mov.l #key_bus_modal_key_ext_table + 32, er4
	bsr .Lmk_scan:16
.Lmk_hit:
	mov.l @er7+, er4
	cmp.b #0, r0l
	rts
kb_intercept:
	mov.l er4, @-er7
	mov.l #key_bus_turn_table + 32, er4
	mov.w r0, r2
	bsr .Lmk_scan:16
	bra .Lmk_hit:8

.Lmk_scan:
.Lmk_loop:
	mov.l	@er3+, er1
	mov.l	er1, er0
	beq	.Lmk_next:8
	inc.l	#1, er0
	beq	.Lmk_next:8

	mov.w	r2, @-er7
	mov.l	er3, @-er7
	mov.w	r2, r0			; restore both callback arguments
	jsr	@er1
	mov.l	@er7+, er3
	mov.w	@er7+, r2
	cmp.b	#0, r0l
	bne	.Lmk_scan_ret:8

.Lmk_next:
	cmp.l er4, er3
	bne .Lmk_loop:8
	sub.b r0l, r0l
.Lmk_scan_ret:
	cmp.b #0, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_call_slot
;   Input:  r0l = key index (0..31), er1 = pointer table base
;   Output: r0l != 0 if slot populated and handler handled event, else 0.
; ---------------------------------------------------------------------------
kb_call_slot:
	cmp.b	#32, r0l
	bhs	.Lcs_miss:16

	mov.b	r0l, r2l		; save key index
	extu.w	r0
	extu.l	er0
	shll.l	#2, er0			; key * 4
	add.l	er0, er1		; &table[key]
	mov.l	@er1, er1		; handler pointer

	mov.l	er1, er0
	beq	.Lcs_miss:16		; 0x00000000 -> empty
	inc.l	#1, er0
	beq	.Lcs_miss:16		; 0xffffffff -> erased

	mov.b	r2l, r0l		; pass key index to handler
	jsr	@er1
	rts

.Lcs_miss:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_decode_f_chord
;   If active_key_code == 1 ([F]) and debounced_key_matrix has [F] (byte 0
;   bit 1) plus exactly one other key bit across bytes 0..3, returns that
;   second key index (0..31) in r0l. Otherwise returns 0xff.
; ---------------------------------------------------------------------------
kb_decode_f_chord:
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lfc_none:16

	mov.b	@debounced_key_matrix:24, r0l
	btst	#1, r0l
	beq	.Lfc_none:16

	sub.b	r1l, r1l		; byte_idx = 0..3
	sub.b	r1h, r1h		; found_count = 0
	mov.b	#0xff, r2l		; found_key = 0xff
	mov.l	#debounced_key_matrix, er3

.Lfc_byte_loop:
	mov.b	@er3+, r0l
	cmp.b	#0, r1l
	bne	.Lfc_not_b0:16
	and.b	#0xfd, r0l		; mask off [F] bit in byte 0
.Lfc_not_b0:
	cmp.b	#0, r0l
	beq	.Lfc_next_byte:16

	cmp.b	#0, r1h
	bne	.Lfc_none:16		; more than one byte had a key bit

	mov.b	r0l, r0h
	dec.b	r0h
	and.b	r0l, r0h
	bne	.Lfc_none:16		; more than one bit set in this byte

	mov.b	r1l, r2l
	shll.b	#2, r2l
	shll.b	#1, r2l			; byte_idx * 8
.Lfc_bit_loop:
	btst	#0, r0l
	bne	.Lfc_bit_found:16
	shlr.b	r0l
	inc.b	r2l
	bra	.Lfc_bit_loop:16

.Lfc_bit_found:
	mov.b	#1, r1h

.Lfc_next_byte:
	inc.b	r1l
	cmp.b	#4, r1l
	blo	.Lfc_byte_loop:16

	cmp.b	#1, r1h
	bne	.Lfc_none:16
	mov.b	r2l, r0l
	rts

.Lfc_none:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x00cf28, jmp): _kb_key_press
; ---------------------------------------------------------------------------
_kb_key_press:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lkp_disp:16
	sub.b	r1l, r1l
	mov.b	r1l, @kb_f_hold_flags:24

.Lkp_disp:
	mov.b	#0, r0h			; phase 0 = press
	jsr	@kb_call_modal_key:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_press_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_press_dispatch:24

; ---------------------------------------------------------------------------
; Hook 2 (0x00cfa2, jsr): _kb_short_release
; ---------------------------------------------------------------------------
_kb_short_release:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	@active_key_code:24, r0l
	mov.b	#1, r0h			; phase 1 = short_release
	jsr	@kb_call_modal_key:24
	cmp.b	#0, r0l
	bne	.Lsr_consumed:16
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_short_release_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lsr_consumed:16

	; Peek-and-cancel: releasing [F] after >= 250 ms on the normal screen
	; cancels the Shift preview quietly instead of opening F-LIST, only
	; when at least one [F]-Shift consumer (f_chord or f_preview) is installed.
	; Keep stock guard order before the table scan so quick < 250 ms [F] taps
	; and non-normal screens pay zero scan cost.
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lsr_stock:16

	jsr	@kb_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Lsr_clear_stock:16

	jsr	@kb_f_past_preview:24
	cmp.b	#0, r0l
	beq	.Lsr_clear_stock:16

	bsr	kb_has_f_shift_consumers:16
	cmp.b	#0, r0l
	beq	.Lsr_clear_stock:16

	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24
.Lsr_consumed:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l		; suppress final release too
	mov.b	r0l, @key_event_flags:24
	bra	.Lkb_handled:16

.Lsr_clear_stock:
	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24

.Lsr_stock:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_short_release_dispatch:24

; ---------------------------------------------------------------------------
; Hook 3 (0x00cf72, jmp): _kb_long_hold
; ---------------------------------------------------------------------------
_kb_long_hold:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	@active_key_code:24, r0l
	mov.b	#2, r0h			; phase 2 = long_hold
	jsr	@kb_call_modal_key:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16

	; Extend [F] Menu long-hold from 1.0 s to 2.0 s on the normal screen
	; only when at least one [F]-Shift consumer (f_chord or f_preview) is installed.
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Llh_disp:16

	jsr	@kb_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Llh_clear_disp:16

	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Llh_clear_disp:16

	bsr	kb_has_f_shift_consumers:16
	cmp.b	#0, r0l
	beq	.Llh_clear_disp:16

	; First 1.0 s tick: arm second 1.0 s phase and stay in state 1
	mov.b	#1, r0l
	mov.b	r0l, @kb_f_hold_flags:24
	mov.b	#200, r0l
	mov.b	r0l, @key_hold_timer:24
	bra	.Lkb_handled:16

.Llh_clear_disp:
	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24

.Llh_disp:
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_long_hold_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_long_hold_dispatch:24

; ---------------------------------------------------------------------------
; Hook 4 (0x00cf8c, jmp): _kb_multi_press
; ---------------------------------------------------------------------------
_kb_multi_press:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	@active_key_code:24, r0l
	mov.b	#3, r0h			; phase 3 = multi_press
	jsr	@kb_call_modal_key:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16

	jsr	@kb_allows_shift:24
	cmp.b	#0, r0l
	beq	.Lmp_try_multi:16
	jsr	@kb_decode_f_chord:24
	cmp.b	#0xff, r0l
	beq	.Lmp_try_multi:16
	mov.l	#key_bus_f_chord_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	beq	.Lmp_try_multi:16
	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24
	bra	.Lkb_handled:16

.Lmp_try_multi:
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_multi_press_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_multi_press_dispatch:24

; ---------------------------------------------------------------------------
; Hook 5 (0x022f62, jsr): _kb_softkey_preview
;   Wraps the 4th panel_format_function_label call (slot 3 = [CLA]).
;   After stock finishes, er2 points to payload + 124 (0xff2510 on hardware).
;   When [F] has been held >= 250 ms on the normal screen, calls each
;   populated f_preview[0..7] callback with er2 = payload base (0xff2494).
; ---------------------------------------------------------------------------
_kb_softkey_preview:
	jsr	@panel_format_function_label:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	@key_dispatch_state:24, r0l
	cmp.b	#1, r0l
	bne	.Lkb_handled:16

	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lkb_handled:16

	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	bne	.Lkb_handled:16

	jsr	@kb_f_past_preview:24
	cmp.b	#0, r0l
	beq	.Lkb_handled:16

	jsr	@kb_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Lkb_handled:16

	; er2 = payload_base (er2_after_slot3 - 124). When no f_preview handler
	; is installed, the 8-slot loop below skips all erased/null slots without
	; invoking callbacks (cheaper than scanning all 40 Shift slots first).
	sub.l	#124, er2
	mov.l	#key_bus_f_preview_table, er3

.Lfp_loop:
	mov.l	@er3+, er1
	mov.l	er1, er0
	beq	.Lfp_next:16
	inc.l	#1, er0
	beq	.Lfp_next:16

	mov.l	er2, @-er7
	mov.l	er3, @-er7
	jsr	@er1
	mov.l	@er7+, er3
	mov.l	@er7+, er2

.Lfp_next:
	cmp.l	#key_bus_f_preview_table + 32, er3
	bne	.Lfp_loop:16

.Lkb_handled:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

	RX_GUARD_DEFINE_WALKER kb_rx_guard_walk

	.section .rodata
	.align 2
kb_normal_guards:
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY cw_edit_and_list_flags, 0x80
	RX_GUARD_ENTRY panel_list_screen_flags, 0x90
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf0
	RX_GUARD_ENTRY wait_display_flags, 0x80
kb_shift_guards:
	RX_GUARD_ENTRY panel_special_mode_flags, 0x82
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x40
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_tx_trigger_flags, 0x80
	RX_GUARD_END
