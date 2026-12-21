; FT-891 MAIN 01-10: Eco Backlight Dimming (patches/eco-dim).
;
; Features:
;   - F -> MODS -> ECO (MODS slot 0, TOOL:ECO, code 0xa6) 5-preset Layout 3
;     picker (OFF, 15s, 30s, 60s, 3m) persisted in FRAM 0x5b66..0x5b69.
;   - Two-stage inactivity curve driven by independent 10 ms lifecycle-bus
;     Slot 3 countdown (never piggybacks on apo_timer_reset):
;       * T   -> Stage 1 Dim: LCD (02-03) & Key (02-02) = min(user, 1)
;       * 2*T -> Stage 2 Off: LCD & Key = true 0% via safe wire byte 170
;                (nibble 1 on wire so stock PANEL never underflows);
;                TX/BUSY LED (02-04) stays full user level on TX and clamps
;                to min(user, 1) during RX idle.
;   - Instant Dark/Wake toggle via TOOL:ECO (0xa6) and [F]+[FAST] (f_chord[12]).
;   - Smart wake matrix: wakes on front-panel keys, encoders (VFO/MULTI/RF-SQL),
;     [PWR/LOCK], mic keys, non-DATA Mic PTT, explicit CAT DA write, and
;     HI-SWR / TOT / APO-1min alarms; ignores AF GAIN, S-meter/BUSY, CAT
;     read/poll, DATA/CAT PTT, and CW paddle when dark (resets idle only if awake).
;   - Stage 2 first-press swallow on front-panel action keys (0..15) before
;     key-bus dispatch so bound softkeys (QTUNE/BAND) cannot blindly misfire.
;   - Manual 00 support for Menus 02-02..02-04, CAT DA, and CAT EX (02-01
;     LCD Contrast remains clamped 1..15).
;
; RAM layout (10 B across two 5 B gaps: 0xff9058..0xff905c & 0xff908a..0xff908e):
;   0xff9058 (2 B): eco_idle_ticks (uint16_t big-endian, 10 ms ticks)
;   0xff905a (1 B): eco_magic      (0x45 'E' once FRAM loaded)
;   0xff905b (1 B): eco_preset     (0=OFF, 1=15s, 2=30s, 3=60s, 4=3m)
;   0xff905c (1 B): eco_stage      (0=Active, 1=Stage 1 Dim, 2=Stage 2 Off)
;   0xff908a (1 B): eco_flags      (b0=MANUAL_DARK, b1=WAS_DIMMED, b2=ENC_SEEDED)
;   0xff908b (1 B): eco_prev_enc1  (VFO dial raw snapshot)
;   0xff908c (1 B): eco_prev_enc2  (MULTI knob raw snapshot)
;   0xff908d (1 B): eco_prev_enc3  (RF/SQL ring raw snapshot)
;   0xff908e (1 B): eco_cursor     (0..4 picker cursor)

	.h8300sx
	.section .text
	.align 2

	.global _eco_lifecycle
	.global _eco_payload_hook
	.global _eco_key_press_hook
	.global _eco_modal_key
	.global _eco_f_chord
	.global _eco_tool
	.global _eco_cat_da_write
	.global _eco_dec_0204
	.global _eco_ex_0204
	.global eco_ensure_loaded
	.global eco_wake_inline
	.global eco_save_fram

	.equ ECO_MAGIC,      0x45
	.equ ECO_FRAM_ADDR,  0x5b66
	.equ ECO_FLAG_MAN,   0x01
	.equ ECO_FLAG_WDIM,  0x02
	.equ ECO_FLAG_SEED,  0x04

; ---------------------------------------------------------------------------
; Internal helper: eco_wake_inline
;   Wakes radio to Active (stage=0, clears MANUAL_DARK, resets idle_ticks).
;   Clobbers only r0l/r0. Preserves er1..er6.
; ---------------------------------------------------------------------------
eco_wake_inline:
	sub.w	r0, r0
	mov.b	r0l, @eco_stage:24
	mov.w	r0, @eco_idle_ticks:24
	bclr	#0, @eco_flags:24
	rts

; ---------------------------------------------------------------------------
; Internal helper: eco_ensure_loaded
;   Lazily reads and validates 4 B FRAM at 0x5b66..0x5b69 once per boot.
;   MUST NOT be called from _eco_lifecycle (zero stock calls in lifecycle-bus).
;   Preserves er4..er6; clobbers er0..er3.
; ---------------------------------------------------------------------------
eco_ensure_loaded:
	mov.b	@eco_magic:24, r0l
	cmp.b	#ECO_MAGIC, r0l
	beq	.Lel_done:8

	sub.l	#4, er7
	mov.w	#ECO_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	sub.b	r1l, r1l		; default preset = 0 (OFF)
	mov.b	@er7, r0l
	cmp.b	#ECO_MAGIC, r0l
	bne	.Lel_store:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#5, r0l
	bhs	.Lel_store:8
	mov.b	@(2:16, er7), r0h
	bne	.Lel_store:8
	mov.b	r0l, r0h
	not.b	r0h
	mov.b	@(3:16, er7), r2l
	cmp.b	r0h, r2l
	bne	.Lel_store:8
	mov.b	r0l, r1l

.Lel_store:
	add.l	#4, er7
	mov.b	r1l, @eco_preset:24
	mov.b	r1l, @eco_cursor:24
	sub.w	r0, r0
	mov.b	r0l, @eco_stage:24
	mov.b	r0l, @eco_flags:24
	mov.w	r0, @eco_idle_ticks:24
	mov.b	#ECO_MAGIC, r0l
	mov.b	r0l, @eco_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; lifecycle-bus Slot 3 (0x4820c): _eco_lifecycle
;   r0l = event (0=INIT, 1=TICK, 2=CANCEL, 3=CLEANUP), r0h = reason.
;   STRICT CONTRACT: zero external calls, writes ONLY to 0xff8ff4..0xff8ffd,
;   preserves er4..er6 and sp.
; ---------------------------------------------------------------------------
_eco_lifecycle:
	cmp.b	#0, r0l
	beq	.Llc_init:8
	cmp.b	#1, r0l
	beq	.Llc_tick:8
	; CANCEL (2) / CLEANUP (3): wake if initialized
	mov.b	@eco_magic:24, r0l
	cmp.b	#ECO_MAGIC, r0l
	bne	.Llc_ret:8
	bra	eco_wake_inline:16

.Llc_init:
	; Clear both 5 B RAM blocks (0xff9058..0xff905c & 0xff908a..0xff908e)
	sub.l	er0, er0
	mov.l	er0, @eco_idle_ticks:24
	mov.b	r0l, @eco_stage:24
	mov.l	er0, @eco_flags:24
	mov.b	r0l, @eco_cursor:24
.Llc_ret:
	rts

.Llc_tick:
	mov.b	@eco_magic:24, r0l
	cmp.b	#ECO_MAGIC, r0l
	bne	.Llc_ret:8

	; Clear WAS_DIMMED once key dispatch returns to idle
	mov.b	@key_dispatch_state:24, r0l
	bne	.Llc_chk_align:8
	bclr	#1, @eco_flags:24

.Llc_chk_align:
	; Alignment / service mode stays awake
	mov.b	@radio_mode_flags:24, r0l
	btst	#7, r0l
	bne	.Llc_wake:16

	; 1. Encoders: VFO (enc1), MULTI (enc2), RF/SQL (enc3)
	mov.b	@panel_enc1_raw:24, r1l
	mov.b	@panel_enc2_raw:24, r1h
	mov.b	@panel_enc3_raw:24, r2l
	mov.b	@eco_flags:24, r0l
	btst	#2, r0l
	bne	.Llc_chk_enc:8
	mov.b	r1l, @eco_prev_enc1:24
	mov.b	r1h, @eco_prev_enc2:24
	mov.b	r2l, @eco_prev_enc3:24
	bset	#2, @eco_flags:24
	bra	.Llc_chk_pwr:8

.Llc_chk_enc:
	mov.b	@eco_prev_enc1:24, r0l
	cmp.b	r0l, r1l
	bne	.Llc_enc_moved:8
	mov.b	@eco_prev_enc2:24, r0l
	cmp.b	r0l, r1h
	bne	.Llc_enc_moved:8
	mov.b	@eco_prev_enc3:24, r0l
	cmp.b	r0l, r2l
	beq	.Llc_chk_pwr:8
.Llc_enc_moved:
	mov.b	r1l, @eco_prev_enc1:24
	mov.b	r1h, @eco_prev_enc2:24
	mov.b	r2l, @eco_prev_enc3:24
	bra	.Llc_wake:16

.Llc_chk_pwr:
	; 2. [PWR/LOCK] active-low on io_port1 bit 3
	mov.b	@io_port1:24, r0l
	btst	#3, r0l
	beq	.Llc_wake:16

	; 3. Non-DATA physical Mic PTT (mox_flags bit 7 or io_port2 bit 7 low)
	mov.b	@mox_flags:24, r0l
	btst	#7, r0l
	bne	.Llc_ptt_mode:8
	mov.b	@io_port2:24, r0l
	btst	#7, r0l
	bne	.Llc_chk_alarms:8
.Llc_ptt_mode:
	; Stock MAIN operating_mode (0xff2070 & 0x0f, include/mode_class.h):
	;   0..5 = LSB/USB/CW-U/CW-L/AM/FM (wake on Mic PTT)
	;   6..9 = RTTY-L/RTTY-U/DATA-L/DATA-U (stay dark on Mic PTT)
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	cmp.b	#6, r0l
	blo	.Llc_wake:16
	cmp.b	#9, r0l
	bhi	.Llc_wake:16

.Llc_chk_alarms:
	; 4. Safety alarms: HI-SWR (0xff2013 b3..4), TOT (0xff2017 b2..3), APO 1-min (0xff2025 b6)
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x18, r0l
	bne	.Llc_wake:16
	mov.b	@rx_busy_flags:24, r0l
	and.b	#0x0c, r0l
	bne	.Llc_wake:16
	mov.b	@apo_and_mem_banner_flags:24, r0l
	btst	#6, r0l
	bne	.Llc_wake:16

	; 5. CW paddle / straight key (io_port2 bits 2..3 active-low):
	;    reset idle timer ONLY if already awake; never wake from Dim/Off.
	mov.b	@io_port2:24, r0l
	and.b	#0x0c, r0l
	cmp.b	#0x0c, r0l
	beq	.Llc_timer:8
	mov.b	@eco_stage:24, r0l
	bne	.Llc_timer:8
	sub.w	r0, r0
	mov.w	r0, @eco_idle_ticks:24

.Llc_timer:
	; 6. Auto-dim progression (stop counting once in Stage 2)
	mov.b	@eco_stage:24, r0l
	cmp.b	#2, r0l
	bhs	.Llc_done:8

	mov.b	@eco_preset:24, r0l
	beq	.Llc_done:8
	cmp.b	#5, r0l
	bhs	.Llc_done:8

	extu.w	r0
	extu.l	er0
	shll.l	#1, er0
	add.l	#eco_t1_table, er0
	mov.w	@er0, r2		; r2 = T (ticks)
	beq	.Llc_done:8

	mov.w	@eco_idle_ticks:24, r0
	cmp.w	#0xffff, r0
	beq	.Llc_cmp:8
	inc.w	#1, r0
	mov.w	r0, @eco_idle_ticks:24

.Llc_cmp:
	mov.w	r2, r1
	shll.w	r1			; r1 = 2*T (unsigned, max 36000)
	cmp.w	r1, r0
	blo	.Llc_chk_s1:8
	mov.b	#2, r0l
	mov.b	r0l, @eco_stage:24
	rts

.Llc_chk_s1:
	cmp.w	r2, r0
	blo	.Llc_done:8
	mov.b	@eco_stage:24, r0l
	bne	.Llc_done:8
	mov.b	#1, r0l
	mov.b	r0l, @eco_stage:24
.Llc_done:
	rts

.Llc_wake:
	bra	eco_wake_inline:16

; ---------------------------------------------------------------------------
; MAIN hook (0x022f00, jsr): _eco_payload_hook
;   Wraps stock_is_fm_mode (0x003eea) inside panel_build_operating_payload.
;   On entry: er2 = payload + 92 (so byte 4 = -88, byte 5 = -87, byte 170 = +78).
;   Covers all 7 PANEL screen types (0x20/0x21/0x40/0x42/0x43/0x70/0x72).
;   Preserves er0..er6 and tail-jumps to stock_is_fm_mode so CCR is intact.
; ---------------------------------------------------------------------------
_eco_payload_hook:
	stm.l	er0-er3, @-er7
	mov.l	er2, @-er7
	bsr	eco_ensure_loaded:16
	mov.l	@er7+, er2

	; Read stock user settings without mutating 0xff8d8c / 0xff8d8b
	; r0h = contrast (upper nibble of 0xff8d8c, NEVER modified)
	; r0l = eff_lcd  (lower nibble of 0xff8d8c)
	; r1h = eff_led  (upper nibble of 0xff8d8b)
	; r1l = eff_key  (lower nibble of 0xff8d8b)
	mov.b	@contrast_and_lcd_dimmer:24, r0l
	mov.b	r0l, r0h
	and.b	#0xf0, r0h
	and.b	#0x0f, r0l

	mov.b	@dimmer_tx_and_backlit:24, r1l
	mov.b	r1l, r1h
	shlr.b	#2, r1h
	shlr.b	#2, r1h
	and.b	#0x0f, r1l

	; Bypass automatic dimming in alignment/service or panel test mode,
	; while still running .Lph_encode so any manually saved 00 dimmer level
	; is safely encoded (wire nibble 1 + byte 170 off_mask, never nibble 0).
	mov.b	@radio_mode_flags:24, r3l
	btst	#7, r3l
	bne	.Lph_encode:8
	mov.b	@panel_test_mode_flags:24, r3l
	bne	.Lph_encode:8

	mov.b	@eco_stage:24, r3l
	beq	.Lph_encode:8
	cmp.b	#1, r3l
	bne	.Lph_stage2:8

	; Stage 1 Dim: LCD & Key = min(user, 1); LED untouched
	cmp.b	#1, r0l
	bls	.Lph_s1_key:8
	mov.b	#1, r0l
.Lph_s1_key:
	cmp.b	#1, r1l
	bls	.Lph_encode:8
	mov.b	#1, r1l
	bra	.Lph_encode:8

.Lph_stage2:
	; Stage 2 Off: LCD=0, Key=0; LED = user during TX, min(user, 1) on RX
	sub.b	r0l, r0l
	sub.b	r1l, r1l
	mov.b	@tx_rx_seq_state:24, r3l
	bne	.Lph_encode:8
	mov.b	@wait_display_flags:24, r3l
	btst	#7, r3l
	bne	.Lph_encode:8
	cmp.b	#1, r1h
	bls	.Lph_encode:8
	mov.b	#1, r1h

.Lph_encode:
	; Safe wire encoding: nibble 0 -> wire nibble 1 + matching bit in byte 170
	sub.b	r3h, r3h		; r3h = off_mask
	cmp.b	#0, r0l
	bne	.Lph_enc_key:8
	mov.b	#1, r0l
	or.b	#0x01, r3h		; bit 0 = LCD true-off
.Lph_enc_key:
	cmp.b	#0, r1l
	bne	.Lph_enc_led:8
	mov.b	#1, r1l
	or.b	#0x02, r3h		; bit 1 = Key true-off
.Lph_enc_led:
	cmp.b	#0, r1h
	bne	.Lph_store:8
	mov.b	#1, r1h
	or.b	#0x04, r3h		; bit 2 = TX/BUSY LED true-off

.Lph_store:
	or.b	r0h, r0l		; byte 4 = (contrast << 4) | wire_lcd
	mov.b	r0l, @(-88:16, er2)
	shll.b	#2, r1h
	shll.b	#2, r1h
	or.b	r1h, r1l		; byte 5 = (wire_led << 4) | wire_key
	mov.b	r1l, @(-87:16, er2)
	mov.b	r3h, @(78:16, er2)	; byte 170 = off_mask

	ldm.l	@er7+, er0-er3
	jmp	@stock_is_fm_mode:24

; ---------------------------------------------------------------------------
; MAIN hook (0x00cf10, jsr): _eco_key_press_hook
;   Wraps stock 0x02ac44 inside key_dispatch_hook before active_key_code copy
;   and key-bus dispatch. Runs BEFORE modal_key[0..7] so a blind first press
;   on [A]/[B]/[C] (even bound to QTUNE via softkey-pages) cannot misfire!
; ---------------------------------------------------------------------------
_eco_key_press_hook:
	jsr	@stock_key_press_helper:24
	mov.b	@eco_magic:24, r0l
	cmp.b	#ECO_MAGIC, r0l
	bne	.Lkph_pass:8

	mov.b	@eco_stage:24, r0l
	beq	.Lkph_active:8
	cmp.b	#1, r0l
	beq	.Lkph_stage1:8

	; Stage 2 Dark: wake to Active; swallow front-panel keys (0..15) only
	bsr	eco_wake_inline:16
	bclr	#1, @eco_flags:24
	mov.b	@new_key_code:24, r0l
	cmp.b	#16, r0l
	bhs	.Lkph_pass:8		; mic keys pass through

	; Swallow press + release: mirror stock active_key_code, set suppress bit 0,
	; pop 0x00cf14 return address and return directly out of key_dispatch_hook.
	mov.b	r0l, @active_key_code:24
	bset	#0, @key_event_flags:24
	adds	#4, er7
	rts

.Lkph_stage1:
	; Stage 1 Dim: wake + set WAS_DIMMED (prevents toggle double-dark) + pass through
	bsr	eco_wake_inline:16
	bset	#1, @eco_flags:24
	rts

.Lkph_active:
	sub.w	r0, r0
	mov.w	r0, @eco_idle_ticks:24
	bclr	#1, @eco_flags:24
.Lkph_pass:
	rts

; ---------------------------------------------------------------------------
; key-bus modal_key[7] (0x402bc): _eco_modal_key
;   r0l = key, r0h = phase (0..5). Preserves er4..er6.
;   Handles simultaneous multi-key presses (phase 3) that bypass 0x00cf10.
; ---------------------------------------------------------------------------
_eco_modal_key:
	mov.b	@eco_magic:24, r1l
	cmp.b	#ECO_MAGIC, r1l
	bne	.Lmk_pass:8
	cmp.b	#3, r0h
	bne	.Lmk_pass:8

	mov.b	@eco_stage:24, r1l
	beq	.Lmk_active:8
	cmp.b	#1, r1l
	beq	.Lmk_s1:8
	; Simultaneous chord while Stage 2 Dark: wake and swallow chord
	bsr	eco_wake_inline:16
	bclr	#1, @eco_flags:24
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts
.Lmk_s1:
	bsr	eco_wake_inline:16
	bset	#1, @eco_flags:24
	bra	.Lmk_pass:8
.Lmk_active:
	sub.w	r1, r1
	mov.w	r1, @eco_idle_ticks:24
.Lmk_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: eco_toggle_dark_beep
;   Instant Dark / Wake toggle shared by [F]+[FAST] and TOOL:ECO.
;   Preserves er4..er6; clobbers er0..er3.
; ---------------------------------------------------------------------------
eco_toggle_dark_beep:
	bsr	eco_ensure_loaded:16
	mov.b	@radio_mode_flags:24, r0l
	btst	#7, r0l
	bne	.Ltdb_done:8
	mov.b	@panel_test_mode_flags:24, r0l
	bne	.Ltdb_done:8

	mov.b	@eco_stage:24, r0l
	bne	.Ltdb_wake:8
	mov.b	@eco_flags:24, r0l
	btst	#1, r0l			; WAS_DIMMED on initial press -> stay Active
	bne	.Ltdb_wake:8

	; Awake -> jump straight to Stage 2 Dark
	mov.b	#2, r0l
	mov.b	r0l, @eco_stage:24
	bset	#0, @eco_flags:24
	sub.w	r0, r0
	mov.w	r0, @eco_idle_ticks:24
	jmp	@beep_key_click:24

.Ltdb_wake:
	bclr	#1, @eco_flags:24
	bsr	eco_wake_inline:16
	jmp	@beep_key_click:24
.Ltdb_done:
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[12] (0x40230): _eco_f_chord ([F] + [FAST])
; ---------------------------------------------------------------------------
_eco_f_chord:
	bsr	eco_toggle_dark_beep:16
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; function-pages MODS Slot 0 (0x49000): _eco_tool (TOOL:ECO, code 0xa6)
;   r0l = opcode (0=DRAW, 1=SELECT, 2=DRAW_PAGE, 3=TURN, 4=TAP, 5=HOLD, 8=SHORTCUT).
;   Preserves er4..er6; clobbers er0..er3.
; ---------------------------------------------------------------------------
_eco_tool:
	cmp.b	#0, r0l
	beq	.Ltl_draw:8
	cmp.b	#1, r0l
	beq	.Ltl_select:8
	cmp.b	#2, r0l
	beq	.Ltl_page:16
	cmp.b	#3, r0l
	beq	.Ltl_turn:16
	cmp.b	#4, r0l
	beq	.Ltl_save:16
	cmp.b	#5, r0l
	beq	.Ltl_save:16
	cmp.b	#8, r0l
	beq	.Ltl_shortcut:16
	sub.w	r0, r0
	rts

.Ltl_draw:
	mov.l	#eco_tile_label, er2
	mov.b	#6, r0l
	bra	eco_copy_bytes:16

.Ltl_select:
	bsr	eco_ensure_loaded:16
	mov.b	@eco_preset:24, r0l
	mov.b	r0l, @eco_cursor:24
	jsr	@beep_key_click:24
	mov.w	#0x5047, r0		; 'PG' (child picker)
	rts

.Ltl_shortcut:
	bsr	eco_toggle_dark_beep:16
	sub.w	r0, r0
	rts

.Ltl_turn:
	mov.b	@eco_cursor:24, r1l
	btst	#2, r0h
	beq	.Ltl_fwd:8
	cmp.b	#0, r1l
	bne	.Ltl_dec:8
	mov.b	#4, r1l
	bra	.Ltl_set_cur:8
.Ltl_dec:
	dec.b	r1l
	bra	.Ltl_set_cur:8
.Ltl_fwd:
	inc.b	r1l
	cmp.b	#5, r1l
	blo	.Ltl_set_cur:8
	sub.b	r1l, r1l
.Ltl_set_cur:
	mov.b	r1l, @eco_cursor:24
	jmp	@beep_key_click:24

.Ltl_save:
	bsr	eco_ensure_loaded:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltl_save_done:8
	mov.b	@eco_cursor:24, r1l
	cmp.b	#5, r1l
	blo	.Ltl_save_ok:8
	sub.b	r1l, r1l
.Ltl_save_ok:
	mov.b	r1l, @eco_preset:24
	bsr	eco_wake_inline:16
	mov.b	r1l, r0l
	bsr	eco_save_fram:16
	jsr	@beep_long_hold_confirm:24
.Ltl_save_done:
	sub.w	r0, r0
	rts

; Persist 4-byte FRAM record ['E', r0l, 0x00, ~r0l] at 0x5b66..0x5b69.
; Preserves er4..er6.
eco_save_fram:
	sub.l	#4, er7
	mov.b	#ECO_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	sub.b	r1l, r1l
	mov.b	r1l, @(2:16, er7)
	not.b	r0l
	mov.b	r0l, @(3:16, er7)
	mov.w	#ECO_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	rts

; Render 109-byte Layout 3 (5-cell grid: OFF, 15S, 30S / 60S, 3M) at er1.
.Ltl_page:
	mov.l	er1, er3		; er3 = grid base
	; Zero all 109 bytes first
	mov.b	#109, r0l
	sub.b	r0h, r0h
.Lpg_zero:
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Lpg_zero:8

	; Byte 0 = cursor (0..4), byte 1 = layout 3
	mov.b	@eco_cursor:24, r0l
	cmp.b	#5, r0l
	blo	.Lpg_cur_ok:8
	sub.b	r0l, r0l
.Lpg_cur_ok:
	mov.b	r0l, @er3
	mov.b	#3, r0h
	mov.b	r0h, @(1:16, er3)

	; Copy 16-byte title at er3+3 ("ECO DIM: " + 7-char preset string)
	mov.l	er3, er1
	adds	#2, er1
	adds	#1, er1
	mov.l	#eco_title_prefix, er2
	mov.b	#9, r0l
	bsr	eco_copy_bytes:8

	; Append 7-char selected preset name (er1 now at er3+12)
	mov.b	@er3, r0l
	mov.b	#7, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#eco_title_names, er0
	mov.l	er0, er2
	mov.b	#7, r0l
	bsr	eco_copy_bytes:8

	; Row 0: wire slots 0, 1, 2 at er3+19 (18 bytes: OFF, 15S, 30S)
	mov.l	er3, er1
	add.l	#19, er1
	mov.l	#eco_cells_row0, er2
	mov.b	#18, r0l
	bsr	eco_copy_bytes:8

	; Row 1: wire slots 5, 6 at er3+49 (12 bytes: 60S, 3M)
	mov.l	er3, er1
	add.l	#49, er1
	mov.l	#eco_cells_row1, er2
	mov.b	#12, r0l
	bsr	eco_copy_bytes:8
	rts

eco_copy_bytes:
	mov.b	@er2+, r0h
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	eco_copy_bytes:8
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x01a3c0, jsr): _eco_cat_da_write
;   Wraps fram_write_byte (0x0037e2) at the end of CAT DA Set.
;   Wakes eco-dim to Active on explicit CAT DA write, then finishes stock save.
; ---------------------------------------------------------------------------
_eco_cat_da_write:
	stm.l	er0-er3, @-er7
	mov.b	@eco_magic:24, r0l
	cmp.b	#ECO_MAGIC, r0l
	bne	.Lcda_tail:8
	bsr	eco_wake_inline:16
.Lcda_tail:
	ldm.l	@er7+, er0-er3
	jmp	@fram_write_byte:24

; ---------------------------------------------------------------------------
; MAIN hook (0x010d44, jmp): _eco_dec_0204
;   Allows Menu 02-04 (TX/BUSY LED, high nibble of 0xff8d8b) to decrement to 0
;   while keeping Menu 02-01 (LCD Contrast, 0x010d00) clamped at 1..15.
; ---------------------------------------------------------------------------
_eco_dec_0204:
	mov.b	@dimmer_tx_and_backlit:24, r0l
	mov.b	r0l, r0h
	and.b	#0x0f, r0h
	and.b	#0xf0, r0l
	beq	.Ldec04_done:8
	add.b	#-0x10, r0l
	or.b	r0h, r0l
	mov.b	r0l, @dimmer_tx_and_backlit:24
.Ldec04_done:
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x015ee4, jmp): _eco_ex_0204
;   Allows CAT EX0204 (TX/BUSY LED) to accept 00..15 while keeping 02-01 at 01..15.
; ---------------------------------------------------------------------------
_eco_ex_0204:
	mov.l	#dimmer_tx_and_backlit, er5
	jsr	@cat_ex_parse_2digit:24
	bcc	.Lex04_err:8
	cmp.w	#0x10, r3
	bhs	.Lex04_err:8
	jmp	@cat_ex_store_hi_nib:24
.Lex04_err:
	jmp	@cat_ex_error:24

	.section .rodata
	.align 2
eco_t1_table:
	.word	0		; 0: OFF
	.word	1500		; 1: 15s (1500 x 10 ms)
	.word	3000		; 2: 30s
	.word	6000		; 3: 60s
	.word	18000		; 4: 3m (180s)

eco_tile_label:
	.byte	3
	.ascii	"ECO  "

eco_title_prefix:
	.ascii	"ECO DIM: "

eco_title_names:
	.ascii	"OFF    "
	.ascii	"15 SEC "
	.ascii	"30 SEC "
	.ascii	"60 SEC "
	.ascii	"3 MIN  "

eco_cells_row0:
	.byte	3
	.ascii	"OFF  "
	.byte	3
	.ascii	"15S  "
	.byte	3
	.ascii	"30S  "

eco_cells_row1:
	.byte	3
	.ascii	"60S  "
	.byte	2
	.ascii	"3M   "
