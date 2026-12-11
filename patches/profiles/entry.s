; FT-891 MAIN 01-10: Operating Profiles / Mode Presets (patches/profiles).
;
; Four on-radio user-recordable operating profiles:
;   Slot 0: P1:SSB   (FRAM 0x5810..0x58e3, 212 B)
;   Slot 1: P2:CW    (FRAM 0x58e4..0x59b7, 212 B)
;   Slot 2: P3:FT8   (FRAM 0x59b8..0x5a8b, 212 B)
;   Slot 3: P4:USR   (FRAM 0x5a8c..0x5b5f, 212 B)
;
; UX (requires patches/key-bus v0.3):
;   - [F] + [QMB] (key 6) opens the live Page 4 profile bar without changing
;     any radio state yet.
;   - Turn MULTI: step cursor P1 -> P2 -> P3 -> P4 (wraps, resets timeout).
;   - Short-tap MULTI: load selected slot (if saved -> apply + "LOADED ...",
;     if empty -> "P?:...   EMPTY" with zero changes).
;   - Long-hold MULTI (~1 s): save current radio state into selected slot
;     (confirmation beep + "SAVED  ...").
;   - Tap [F] or [QMB], key PTT, or wait ~6 s timeout: cancel cleanly.
;
; Each 212-byte FRAM slot stores:
;   +0  magic 'P' (0x50)
;   +1  version 1 (0x01)
;   +2  operating_mode & 0x0f (0..10)
;   +3  proc_eq_and_split_flags & 0x05 (MEQ bit 0, PROC/MONI bit 2; preserves SPLIT/VFO-B)
;   +4  vox_and_keyer_flags & 0xc0 (VOX bit 7, KEYER bit 6)
;   +5  monitor_level_voice (0xff8ce6)
;   +6  monitor_level_cw (0xff8ce7)
;   +7  cw_pitch_setting (0xff8ce8)
;   +8  cw_key_speed_wpm (0xff8d18)
;   +9  speech_proc_level (0xff8d1a)
;   +10 tx_meter_select & 0x0f (0xff8d1f)
;   +11 reserved (0x00)
;   +12..+211  200-byte menu settings block (0xff8d66..0xff8e2d)
;
; On profile load, 14 protected bytes inside 0xff8d66..0xff8e2d are preserved
; on the stack across fram_read_block so calibration (05-17 REF FREQ ADJ),
; memory groups, display/dimmers/beep/APO/fan, CAT rate/TOT/RTS, and contest
; serial flags are never overwritten.

	.h8300sx
	.section .text
	.align 2

	.global _pr_f_chord
	.global _pr_modal_key
	.global _pr_multi_knob
	.global _pr_overlay

; ---------------------------------------------------------------------------
; Internal helper: pr_ensure_init
;   Lazily initializes RAM state on first use after cold boot.
; ---------------------------------------------------------------------------
pr_ensure_init:
	mov.w	@pr_ram_magic:24, r0
	cmp.w	#0x5052, r0		; 'PR'
	beq	.Lei_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_cursor:24
	mov.b	r0l, @pr_timer:24
	mov.b	r0l, @pr_pop_mask:24
	mov.w	#0x5052, r0
	mov.w	r0, @pr_ram_magic:24
.Lei_done:
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_is_normal_screen
;   Returns r0l = 1 when on normal RX operating screen, else 0.
; ---------------------------------------------------------------------------
pr_is_normal_screen:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lns_no:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lns_no:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lns_no:16
	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lns_no:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lns_no:16
	mov.b	@wait_display_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lns_no:16
	mov.b	#1, r0l
	rts
.Lns_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_slot_fram_addr
;   Input:  r0l = slot (0..3)
;   Output: r1  = 0x5810 + slot * 212
; ---------------------------------------------------------------------------
pr_slot_fram_addr:
	mov.b	#212, r0h
	mulxu.b	r0h, r0			; r0 = slot * 212 (0..636)
	add.w	#0x5810, r0
	mov.w	r0, r1
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_scan_populated
;   Reads the 2-byte magic+version header of each slot 0..3 from FRAM and
;   updates pr_pop_mask (bit i = 1 iff magic == 'P' and version == 1).
; ---------------------------------------------------------------------------
pr_scan_populated:
	mov.l	er4, @-er7
	sub.b	r4l, r4l		; mask = 0
	sub.b	r4h, r4h		; slot = 0..3
.Lsp_loop:
	mov.b	r4h, r0l
	jsr	@pr_slot_fram_addr:24	; r1 = FRAM addr
	mov.w	#2, r2
	mov.l	#pr_hdr_buf, er3
	jsr	@fram_read_block:24

	mov.b	@pr_hdr_buf:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lsp_next:8
	mov.b	@pr_hdr_buf+1:24, r0l
	cmp.b	#1, r0l			; version 1
	bne	.Lsp_next:8

	mov.b	#1, r0l
	mov.b	r4h, r0h
	cmp.b	#0, r0h
	beq	.Lsp_set:8
.Lsp_shift:
	shll.b	r0l
	dec.b	r0h
	bne	.Lsp_shift:8
.Lsp_set:
	or.b	r0l, r4l

.Lsp_next:
	inc.b	r4h
	cmp.b	#4, r4h
	blo	.Lsp_loop:8

	mov.b	r4l, @pr_pop_mask:24
	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_save_slot
;   Saves current radio toggles + 200 B menu block into slot @pr_cursor.
; ---------------------------------------------------------------------------
pr_save_slot:
	mov.l	er4, @-er7
	jsr	@vfo_load_rx:24		; SPLIT may leave the TX record selected

	; Build 12-byte header in pr_hdr_buf (start with invalidated magic 0x00, 0x00)
	mov.l	#pr_hdr_buf, er3
	sub.b	r0l, r0l		; +0 invalid magic (0x00) until commit
	mov.b	r0l, @er3+
	mov.b	r0l, @er3+		; +1 invalid version (0x00) until commit
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l		; +2 mode (0..10)
	mov.b	r0l, @er3+
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x05, r0l		; +3 MEQ/PROC/MONI bits only
	mov.b	r0l, @er3+
	mov.b	@vox_and_keyer_flags:24, r0l
	and.b	#0xc0, r0l		; +4 VOX/KEYER bits only
	mov.b	r0l, @er3+
	mov.b	@monitor_level_voice:24, r0l
	mov.b	r0l, @er3+		; +5
	mov.b	@monitor_level_cw:24, r0l
	mov.b	r0l, @er3+		; +6
	mov.b	@cw_pitch_setting:24, r0l
	mov.b	r0l, @er3+		; +7
	mov.b	@cw_key_speed_wpm:24, r0l
	mov.b	r0l, @er3+		; +8
	mov.b	@speech_proc_level:24, r0l
	mov.b	r0l, @er3+		; +9
	mov.b	@tx_meter_select:24, r0l
	and.b	#0x0f, r0l		; +10 low nibble
	mov.b	r0l, @er3+
	sub.b	r0l, r0l		; +11 reserved 0
	mov.b	r0l, @er3+

	; Step 1: Invalidate slot magic+version (0x00, 0x00) before modifying payload
	mov.b	@pr_cursor:24, r0l
	jsr	@pr_slot_fram_addr:24	; r1 = base
	mov.w	r1, r4			; save FRAM base in r4
	mov.w	#2, r2
	mov.l	#pr_hdr_buf, er3
	jsr	@fram_write_block:24

	; Step 2: Write header payload (+2..+11) and 200-byte menu snapshot (+12..+211)
	mov.w	r4, r1
	add.w	#2, r1
	mov.w	#10, r2
	mov.l	#pr_hdr_buf+2, er3
	jsr	@fram_write_block:24

	mov.w	r4, r1
	add.w	#12, r1
	mov.w	#200, r2
	mov.l	#menu_settings_base, er3
	jsr	@fram_write_block:24

	; Step 3: Commit valid magic 'P' (0x50) + version 1 ONLY after full snapshot is written
	mov.b	#0x50, r0l
	mov.b	r0l, @pr_hdr_buf:24
	mov.b	#1, r0l
	mov.b	r0l, @pr_hdr_buf+1:24
	mov.w	r4, r1
	mov.w	#2, r2
	mov.l	#pr_hdr_buf, er3
	jsr	@fram_write_block:24

	; Update populated bitmask, show SAVED toast, play confirmation beep
	jsr	@pr_scan_populated:24
	mov.b	#3, r0l			; ui_mode = 3 (SAVED)
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#45, r0l		; ~2.2 s toast
	mov.b	r0l, @pr_timer:24
	jsr	@beep_long_hold_confirm:24

	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; Internal helper: pr_load_slot
;   Loads slot @pr_cursor from FRAM if populated; preserves 14 protected
;   global/calibration/CAT/memory-group bytes inside 0xff8d66..0xff8e2d.
; ---------------------------------------------------------------------------
pr_load_slot:
	mov.l	er4, @-er7
	mov.l	er5, @-er7
	mov.b	@pr_cursor:24, r0l
	jsr	@pr_slot_fram_addr:24	; r1 = slot FRAM base
	mov.w	r1, r4			; r4 = slot FRAM base

	; Read 12-byte header into pr_hdr_buf
	mov.w	#12, r2
	mov.l	#pr_hdr_buf, er3
	jsr	@fram_read_block:24

	; Validate magic 'P' and version 1
	mov.b	@pr_hdr_buf:24, r0l
	cmp.b	#0x50, r0l
	bne	.Lld_empty:16
	mov.b	@pr_hdr_buf+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lld_empty:16

	; Snapshot 14 protected bytes of menu_settings_base onto stack (16 B frame)
	sub.l	#16, er7
	mov.l	#protected_menu_offsets, er5
	mov.l	er7, er3		; stack save cursor
	mov.b	#14, r2l
.Lld_prot_save:
	mov.b	@er5+, r0l
	extu.w	r0
	extu.l	er0
	add.l	#menu_settings_base, er0
	mov.b	@er0, r1l
	mov.b	r1l, @er3+
	dec.b	r2l
	bne	.Lld_prot_save:8

	; Load 200-byte menu block from FRAM slot + 12 directly into menu_settings_base
	mov.w	r4, r1
	add.w	#12, r1
	mov.w	#200, r2
	mov.l	#menu_settings_base, er3
	jsr	@fram_read_block:24

	; Restore the 14 protected bytes from stack
	mov.l	#protected_menu_offsets, er5
	mov.l	er7, er3
	mov.b	#14, r2l
.Lld_prot_rest:
	mov.b	@er5+, r0l
	extu.w	r0
	extu.l	er0
	add.l	#menu_settings_base, er0
	mov.b	@er3+, r1l
	mov.b	r1l, @er0
	dec.b	r2l
	bne	.Lld_prot_rest:8
	add.l	#16, er7

	; Apply curated runtime toggles with strict bit masks
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0xfa, r0l		; clear only bits 0 & 2 (preserve SPLIT & VFO-B)
	mov.b	@pr_hdr_buf+3:24, r0h
	and.b	#0x05, r0h
	or.b	r0h, r0l
	mov.b	r0l, @proc_eq_and_split_flags:24

	mov.b	@vox_and_keyer_flags:24, r0l
	and.b	#0x3f, r0l		; clear only bits 7 & 6
	mov.b	@pr_hdr_buf+4:24, r0h
	and.b	#0xc0, r0h
	or.b	r0h, r0l
	mov.b	r0l, @vox_and_keyer_flags:24

	; Bound version-1 runtime fields before writing live RAM or stock FRAM.
	.macro restore_level dest, max
	mov.b	@er3+, r0l
	cmp.b	#\max, r0l
	bls	1f:8
	mov.b	#\max, r0l
1:
	mov.b	r0l, @\dest:24
	.endm
	mov.l	#pr_hdr_buf+5, er3
	restore_level monitor_level_voice, 100
	restore_level monitor_level_cw, 100
	restore_level cw_pitch_setting, 75
	mov.b	@er3, r0l
	cmp.b	#4, r0l
	bhs	.Lld_speed:8
	mov.b	#4, r0l
	mov.b	r0l, @er3
.Lld_speed:
	restore_level cw_key_speed_wpm, 60
	restore_level speech_proc_level, 100

	mov.b	@tx_meter_select:24, r0l
	and.b	#0xf0, r0l		; preserve high nibble
	mov.b	@er3, r0h
	and.b	#0x0f, r0h
	cmp.b	#4, r0h
	bls	.Lld_meter:8
	mov.b	#4, r0h
.Lld_meter:
	or.b	r0h, r0l
	mov.b	r0l, @tx_meter_select:24

	; Persist updated runtime bytes + 200-byte menu block to stock FRAM
	mov.w	#0x0153, r1
	mov.w	#2, r2
	mov.l	#proc_eq_and_split_flags, er3
	jsr	@fram_write_block:24

	mov.w	#0x0166, r1
	mov.w	#3, r2
	mov.l	#monitor_level_voice, er3
	jsr	@fram_write_block:24

	mov.w	#0x0198, r1
	mov.w	#8, r2
	mov.l	#cw_key_speed_wpm, er3
	jsr	@fram_write_block:24

	mov.w	#0x01e6, r1
	mov.w	#200, r2
	mov.l	#menu_settings_base, er3
	jsr	@fram_write_block:24

	; Switch operating mode cleanly via stock vfo_set_operating_mode if valid & changed
	jsr	@vfo_load_rx:24
	mov.b	@pr_hdr_buf+2:24, r0l
	cmp.b	#11, r0l
	bhs	.Lld_refresh:8
	mov.b	@operating_mode:24, r0h
	and.b	#0x0f, r0h
	cmp.b	r0h, r0l
	beq	.Lld_refresh:8
	; As in the stock mode selector, carry clear means switching is blocked.
	jsr	@vfo_mode_change_prepare:24
	bcc	.Lld_refresh:8
	mov.b	@pr_hdr_buf+2:24, r0l
	jsr	@vfo_set_operating_mode:24

.Lld_refresh:
	mov.b	@cw_force_request_flags:24, r0l
	or.b	#0x30, r0l
	mov.b	r0l, @cw_force_request_flags:24
	jsr	@vfo_mark_full_refresh:24
	mov.b	#2, r0l			; ui_mode = 2 (LOADED)
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#45, r0l
	mov.b	r0l, @pr_timer:24
	jsr	@beep_long_hold_confirm:24
	bra	.Lld_done:8

.Lld_empty:
	mov.b	#4, r0l			; ui_mode = 4 (EMPTY)
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#45, r0l
	mov.b	r0l, @pr_timer:24
	jsr	@beep_key_click:24

.Lld_done:
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[6] ([F] + [QMB]): _pr_f_chord
;   Opens the live Page 4 profile picker on the normal RX operating screen.
; ---------------------------------------------------------------------------
_pr_f_chord:
	jsr	@pr_ensure_init:24
	jsr	@pr_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Lfc_pass:16

	; Refresh populated bitmask from FRAM and open picker
	jsr	@pr_scan_populated:24
	mov.b	#1, r0l			; ui_mode = 1 (picker open)
	mov.b	r0l, @pr_ui_mode:24
	mov.b	#120, r0l		; ~6 s inactivity timeout
	mov.b	r0l, @pr_timer:24

	; Sync encoder shadow so stale deltas don't jump cursor on open
	mov.b	@multi_encoder_count:24, r0l
	mov.b	r0l, @multi_encoder_shadow:24

	; Suppress [F] release so releasing [F] does not open F-LIST
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lfc_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus modal_key[0]: _pr_modal_key
;   Input:  r0l = active_key_code, r0h = phase (0=press, 1=short_rel, 2=long_hold, 3=multi)
;   Output: r0l = 1 if consumed, 0 to fall through.
; ---------------------------------------------------------------------------
_pr_modal_key:
	mov.w	r0, @-er7
	jsr	@pr_ensure_init:24
	mov.w	@er7+, r0

	mov.b	@pr_ui_mode:24, r1l
	cmp.b	#1, r1l			; only intercept while picker is open
	bne	.Lmk_pass:16

	; Key 0 = MULTI push
	cmp.b	#0, r0l
	beq	.Lmk_multi:8

	; Key 1 = [F], Key 6 = [QMB]: cancel picker on press/short_release
	cmp.b	#1, r0l
	beq	.Lmk_cancel_key:16
	cmp.b	#6, r0l
	beq	.Lmk_cancel_key:16
	bra	.Lmk_pass:16

.Lmk_multi:
	cmp.b	#0, r0h			; press: consume cleanly, keep picker alive
	beq	.Lmk_multi_press:8
	cmp.b	#1, r0h			; short_release: LOAD selected profile
	beq	.Lmk_multi_load:8
	cmp.b	#2, r0h			; long_hold: SAVE into selected profile
	beq	.Lmk_multi_save:8
	bra	.Lmk_consume:16		; multi_press: consume

.Lmk_multi_press:
	mov.b	#120, r0l
	mov.b	r0l, @pr_timer:24
	bra	.Lmk_consume:16

.Lmk_multi_load:
	jsr	@pr_load_slot:24
	bra	.Lmk_suppress_release:8

.Lmk_multi_save:
	jsr	@pr_save_slot:24
.Lmk_suppress_release:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	bra	.Lmk_consume:16

.Lmk_cancel_key:
	; Ignore multi_press (phase 3) so [F]+[QMB] itself doesn't cancel on open
	cmp.b	#3, r0h
	beq	.Lmk_pass:16
	sub.b	r1l, r1l
	mov.b	r1l, @pr_ui_mode:24
	mov.b	r1l, @pr_timer:24
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	bra	.Lmk_consume:16

.Lmk_consume:
	mov.b	#1, r0l
	rts

.Lmk_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x00b52c, jsr): _pr_multi_knob
;   Wraps display_task's jsr multi_knob_handler (0x00b902).
;   When picker is closed, tail-jumps straight to stock multi_knob_handler.
;   When picker is open, consumes MULTI encoder deltas to step pr_cursor 0..3.
; ---------------------------------------------------------------------------
_pr_multi_knob:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	jsr	@pr_ensure_init:24
	mov.b	@pr_ui_mode:24, r0l
	cmp.b	#1, r0l
	bne	.Lkn_stock:8

	mov.b	@multi_encoder_count:24, r0l
	mov.b	@multi_encoder_shadow:24, r0h
	cmp.b	r0h, r0l
	beq	.Lkn_done:8

	mov.b	r0l, @multi_encoder_shadow:24
	sub.b	r0h, r0l		; signed delta in r0l
	mov.b	@pr_cursor:24, r1l
	cmp.b	#0, r0l
	bpl	.Lkn_cw:8
	dec.b	r1l
	bra	.Lkn_mask:8
.Lkn_cw:
	inc.b	r1l
.Lkn_mask:
	and.b	#0x03, r1l
	mov.b	r1l, @pr_cursor:24
	mov.b	#120, r0l
	mov.b	r0l, @pr_timer:24
	jsr	@beep_key_click:24

.Lkn_done:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lkn_stock:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@multi_knob_handler:24

; ---------------------------------------------------------------------------
; MAIN hook (0x022f80, jsr): _pr_overlay
;   Wraps status_overlay_builder (0x0242b0) inside panel_build_operating_payload.
;   On entry er2 = er3 = payload + 152 (0xff252c).
;   Renders 15-char picker/feedback text into Page 4 op_sub_text_line
;   (payload + 41..55, enabled via payload + 36 bit 0) while active.
; ---------------------------------------------------------------------------
_pr_overlay:
	mov.l	er2, @-er7
	jsr	@status_overlay_builder:24
	mov.l	@er7+, er2

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7

	jsr	@pr_ensure_init:24
	mov.b	@pr_ui_mode:24, r4l
	cmp.b	#0, r4l
	beq	.Lov_done:16

	; Auto-cancel immediately on TX or leaving normal operating screen
	jsr	@pr_is_normal_screen:24
	cmp.b	#0, r0l
	beq	.Lov_cancel:16

	; Tick frame timeout
	mov.b	@pr_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Lov_cancel:16
	dec.b	r0l
	mov.b	r0l, @pr_timer:24
	cmp.b	#0, r0l
	beq	.Lov_cancel:16

	; er2 = payload base (er2_at_0x22f80 - 152)
	sub.l	#152, er2

	; Enable op_sub_text_line (op_sub_freq_flags bit 0)
	mov.b	@(36:16, er2), r0l
	or.b	#0x01, r0l
	mov.b	r0l, @(36:16, er2)

	; Space-fill all 15 bytes of op_sub_text_line (@(41..55, er2))
	add.l	#41, er2		; er2 = dst base (15 chars)
	mov.l	er2, er3
	mov.b	#15, r1l
	mov.b	#0x20, r0h
.Lov_fill:
	mov.b	r0h, @er3+
	dec.b	r1l
	bne	.Lov_fill:8

	; Compute er1 = &slot_names[pr_cursor * 6]
	mov.b	@pr_cursor:24, r0l
	and.b	#0x03, r0l
	mov.b	r0l, r4h		; save slot index 0..3 in r4h
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#slot_names, er0
	mov.l	er0, er1

	; Dispatch by ui_mode: 1=picker, 2=LOADED, 3=SAVED, 4=EMPTY
	cmp.b	#2, r4l
	beq	.Lov_loaded:16
	cmp.b	#3, r4l
	beq	.Lov_saved:16
	cmp.b	#4, r4l
	beq	.Lov_empty_txt:16

	; ui_mode == 1 (picker): "<6-char slot>   LD/SV" or "<6-char slot>   EMPTY"
	mov.b	@pr_pop_mask:24, r0l
	mov.b	r4h, r0h
	cmp.b	#0, r0h
	beq	.Lov_chk_bit:8
.Lov_shr:
	shlr.b	r0l
	dec.b	r0h
	bne	.Lov_shr:8
.Lov_chk_bit:
	btst	#0, r0l
	beq	.Lov_empty_txt:16

	; Populated: copy 6-char slot at dst+0, "LD/SV" at dst+9
	mov.l	er2, er3
	mov.b	#6, r0h
.Lov_cp1:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lov_cp1:8
	mov.l	#str_ld_sv, er1
	mov.l	er2, er3
	add.l	#9, er3
	mov.b	#5, r0h
.Lov_cp2:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lov_cp2:8
	bra	.Lov_done:16

.Lov_empty_txt:
	; Empty: copy 6-char slot at dst+0, "EMPTY" at dst+9
	mov.l	er2, er3
	mov.b	#6, r0h
.Lov_cp3:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lov_cp3:8
	mov.l	#str_empty, er1
	mov.l	er2, er3
	add.l	#9, er3
	mov.b	#5, r0h
.Lov_cp4:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lov_cp4:8
	bra	.Lov_done:16

.Lov_loaded:
	; "LOADED " at dst+0, 6-char slot at dst+7
	mov.l	#str_loaded, er0
	mov.l	er2, er3
	mov.b	#7, r4h
.Lov_cp5:
	mov.b	@er0+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_cp5:8
	mov.b	#6, r4h
.Lov_cp6:
	mov.b	@er1+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_cp6:8
	bra	.Lov_done:16

.Lov_saved:
	; "SAVED  " at dst+0, 6-char slot at dst+7
	mov.l	#str_saved, er0
	mov.l	er2, er3
	mov.b	#7, r4h
.Lov_cp7:
	mov.b	@er0+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_cp7:16
	mov.b	#6, r4h
.Lov_cp8:
	mov.b	@er1+, r4l
	mov.b	r4l, @er3+
	dec.b	r4h
	bne	.Lov_cp8:16
	bra	.Lov_done:16

.Lov_cancel:
	sub.b	r0l, r0l
	mov.b	r0l, @pr_ui_mode:24
	mov.b	r0l, @pr_timer:24

.Lov_done:
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

	.section .rodata
	.align 2

; 14 offsets inside the 200-byte menu block (0xff8d66..0xff8e2d) preserved
; across every profile load:
;   0..4:   menu_mem_group_counts (0xff8d66..0xff8d6a)
;   24:     05-07 CAT TOT & 05-08 CAT RTS (0xff8d7e)
;   30:     05-17 REF FREQ ADJ oscillator calibration (0xff8d84)
;   36..39: 02-01..07 display/dimmers/peak/popup, 05-05, 05-19 APO, 05-20 FAN
;   53:     05-06 CAT RATE & 16-23 EMG (0xff8d9b)
;   91:     05-04 BEEP LEVEL (0xff8dc1)
;   144:    menu_cw_contest_flags (0xff8df6)
protected_menu_offsets:
	.byte 0, 1, 2, 3, 4, 24, 30, 36, 37, 38, 39, 53, 91, 144

slot_names:
	.ascii "P1:SSB"
	.ascii "P2:CW "
	.ascii "P3:FT8"
	.ascii "P4:USR"

str_ld_sv:
	.ascii "LD/SV"
str_empty:
	.ascii "EMPTY"
str_loaded:
	.ascii "LOADED "
str_saved:
	.ascii "SAVED  "
