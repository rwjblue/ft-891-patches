; FT-891 MAIN 01-10: Smart CW Break-In Delay (patches/smart-cw-bkin).
;
; Original code (MIT). Standalone MAIN 01-10 mod (0 B extra FRAM, 3 B RAM).
; Unifies speed-tracking CW semi-break-in hang directly into stock Menu 07-09
; CW BK-IN DELAY (CAT EX0709) using unused bits 2..0 of stock menu_cw_qsk_delay
; (0xff8d6b / FRAM 0x01eb; stock Menu 07-13 uses only bits 7..6):
;   0 = AUTO 8d  (default; 8 dit lengths)
;   1 = AUTO 4d  (4 dit lengths)
;   2 = AUTO 7d  (7 dit lengths)
;   3 = AUTO 10d (10 dit lengths)
;   4 = AUTO 14d (14 dit lengths)
;   5 = AUTO 21d (21 dit lengths)
;   6 = FIXED    (stock cw_bkin_delay_setting_ms @ 0xff8dfc, 30..3000 ms)
;   7 = reserved -> treated identically to 0 (AUTO 8d)
;
; Monotonic ascending scroll order (non-wrapping):
;   AUTO 4d <-> AUTO 7d <-> AUTO 8d <-> AUTO 10d <-> AUTO 14d <-> AUTO 21d
;           <-> 30msec <-> 40msec <-> ... <-> 3000msec
;
; Formula: clamp(N * floor(1200 / WPM), 120, 1500) ms for proven live
; electronic-keyer paddle episodes in simplex CW/CW-R with 07-08 SEMI,
; Break-In ON, and 07-12 PC KEYING OFF. All other sources and overlaps
; tail-call stock cw_get_bkin_delay.

	.h8300sx
	.include "include/tx_bus_probe.inc"

	.global _scb_menu_inc
	.global _scb_menu_dec
	.global _scb_menu_is_default
	.global _scb_menu_reset_default
	.global _scb_menu_format_value
	.global _scb_cat_ex_write
	.global _scb_cat_ex_read
	.global _scb_cat_cmd_sd
	.global _scb_keyer_hook
	.global _scb_tx_poll_hook
	.global _scb_hang_hook

; Volatile RAM layout at scb_state (0xff9660..0xff9662, 3 B)
	.equ SCB_OFF_LIVE, 0		; 1 iff episode proven from live elekey paddle
	.equ SCB_OFF_VETO, 1		; 1 iff competing/non-live source latched
	.equ SCB_OFF_PRE,  2		; transient pre-call flag across keyer task

	.equ SCB_MODE_8D,    0
	.equ SCB_MODE_4D,    1
	.equ SCB_MODE_7D,    2
	.equ SCB_MODE_10D,   3
	.equ SCB_MODE_14D,   4
	.equ SCB_MODE_21D,   5
	.equ SCB_MODE_FIXED, 6

	.equ SCB_MIN_MS,     120
	.equ SCB_MAX_MS,     1500
	.equ SCB_STOCK_MIN,  30
	.equ SCB_STOCK_DEF,  200
	.equ SCB_STOCK_MAX,  3000
	.equ SCB_FRAM_QSK,   0x01eb

	.section .text
	.align 2

; ---------------------------------------------------------------------------
; Optional TX-Bus busy probe (preserves er1..er6, clobbers r0)
; ---------------------------------------------------------------------------
	TX_BUS_DEFINE_IS_BUSY scb_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Mode & fixed-ms helpers (preserve er1..er6 unless noted)
; ---------------------------------------------------------------------------

; Output: r0l = normalized mode 0..6 (reserved 7 -> 0 = AUTO 8d).
scb_get_mode:
	mov.b	@menu_cw_qsk_delay:24, r0l
	and.b	#0x07, r0l
	cmp.b	#7, r0l
	bne	.Lgm_ok:8
	sub.b	r0l, r0l
.Lgm_ok:
	rts

; Input: r0l = new mode (0..6). Output: r0l = updated menu_cw_qsk_delay byte.
; Preserves bits 7..3 of menu_cw_qsk_delay and er1..er6.
scb_set_mode:
	and.b	#0x07, r0l
	mov.b	@menu_cw_qsk_delay:24, r0h
	and.b	#0xf8, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_cw_qsk_delay:24
	rts

; Ensure cw_bkin_delay_setting_ms is always in valid stock range [30..3000],
; resetting to 200 ms if out of range. Preserves er1..er6, clobbers r0.
scb_ensure_valid_fixed_ms:
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#SCB_STOCK_MIN, r0
	blo	.Levf_fix:8
	cmp.w	#SCB_STOCK_MAX, r0
	bls	.Levf_ok:8
.Levf_fix:
	mov.w	#SCB_STOCK_DEF, r0
	mov.w	r0, @cw_bkin_delay_setting_ms:24
.Levf_ok:
	rts

; ---------------------------------------------------------------------------
; Helper: scb_calc_auto_ms
;   Input:  r0l = mode (0..5), r1l = wpm
;   Output: C=1 and r0 = clamp(N * floor(1200 / wpm), 120, 1500) if 4 <= wpm <= 60;
;           C=0 and r0 = 0 if wpm out of range.
;   Preserves er3..er6, clobbers er0, er1, er2.
; ---------------------------------------------------------------------------
scb_calc_auto_ms:
	cmp.b	#4, r1l
	blo	.Lca_bad:8
	cmp.b	#60, r1l
	bhi	.Lca_bad:8

	; Load dit multiplier N into r2 (zero-extended 16-bit).
	extu.w	r0
	extu.l	er0
	mov.l	#.Lscb_dit_table, er2
	add.l	er0, er2
	mov.b	@er2, r2l
	extu.w	r2

	; dit = floor(1200 / wpm) in r0 (20..300).
	mov.l	#1200, er0
	extu.w	r1
	divxu.w	r1, er0

	; ms = N * dit (80..6300), clamp to [120, 1500].
	mulxu.w	r2, er0
	cmp.w	#SCB_MIN_MS, r0
	bhs	.Lca_hi:8
	mov.w	#SCB_MIN_MS, r0
	bra	.Lca_ok:8
.Lca_hi:
	cmp.w	#SCB_MAX_MS, r0
	bls	.Lca_ok:8
	mov.w	#SCB_MAX_MS, r0
.Lca_ok:
	orc	#0x01, ccr
	rts
.Lca_bad:
	sub.w	r0, r0
	andc	#0xfe, ccr
	rts

; ---------------------------------------------------------------------------
; Helper: scb_parse_4digits
;   Input:  er2 = pointer to 4 ASCII characters
;   Output: C=1 and r0 = 0..9999 if all 4 are '0'..'9'; C=0 otherwise.
;   Preserves er3..er6, clobbers er0, er1, er2.
; ---------------------------------------------------------------------------
scb_parse_4digits:
	sub.l	er0, er0
	mov.b	#4, r1h
.Lp4_loop:
	mov.b	@er2+, r1l
	add.b	#0xd0, r1l		; ASCII '0'..'9' -> 0..9
	cmp.b	#10, r1l
	bhs	.Lp4_bad:8
	mov.w	r0, e0			; r0 = r0 * 10 = (r0 * 4 + r0) * 2
	shll.w	#2, r0
	add.w	e0, r0
	shll.w	r0
	add.b	r1l, r0l
	bcc	.Lp4_noc:8
	inc.b	r0h
.Lp4_noc:
	dec.b	r1h
	bne	.Lp4_loop:8
	orc	#0x01, ccr
	rts
.Lp4_bad:
	andc	#0xfe, ccr
	rts

; ---------------------------------------------------------------------------
; Menu 07-09 jump-table handlers (index 0x3a)
; ---------------------------------------------------------------------------

; ptr @ 0x00ff46: increment Menu 07-09 (ascending: 4d..21d -> 30msec..3000msec)
_scb_menu_inc:
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	beq	.Linc_fixed:8
	cmp.b	#SCB_MODE_21D, r0l
	beq	.Linc_to_fixed:8
	extu.w	r0
	extu.l	er0
	mov.l	#.Lscb_inc_tbl, er1
	add.l	er0, er1
	mov.b	@er1, r0l
	bsr	scb_set_mode:16
	bra	scb_ensure_valid_fixed_ms:16
.Linc_to_fixed:
	mov.b	#SCB_MODE_FIXED, r0l
	bsr	scb_set_mode:16
	mov.w	#SCB_STOCK_MIN, r0
	mov.w	r0, @cw_bkin_delay_setting_ms:24
	rts
.Linc_fixed:
	jmp	@stock_0709_inc:24

; ptr @ 0x010b30: decrement Menu 07-09 (descending: 3000msec..30msec -> 21d..4d)
_scb_menu_dec:
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	beq	.Ldec_fixed:8
	extu.w	r0
	extu.l	er0
	mov.l	#.Lscb_dec_tbl, er1
	add.l	er0, er1
	mov.b	@er1, r0l
	bsr	scb_set_mode:16
	bra	scb_ensure_valid_fixed_ms:16
.Ldec_fixed:
	mov.w	@cw_bkin_delay_setting_ms:24, r0
	cmp.w	#SCB_STOCK_MIN, r0
	bhi	.Ldec_stock:8
	; Stepping down from 30msec enters AUTO 21d and restores safe 200 ms fallback.
	mov.b	#SCB_MODE_21D, r0l
	bsr	scb_set_mode:16
	mov.w	#SCB_STOCK_DEF, r0
	mov.w	r0, @cw_bkin_delay_setting_ms:24
	rts
.Ldec_stock:
	jmp	@stock_0709_dec:24

; ptr @ 0x011686: returns Carry C=1 iff Menu 07-09 is at default (AUTO 8d = 0)
_scb_menu_is_default:
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_8D, r0l
	beq	.Ldef_yes:8
	andc	#0xfe, ccr
	rts
.Ldef_yes:
	orc	#0x01, ccr
	rts

; ptr @ 0x0120da: [CLAR] reset Menu 07-09 to default (AUTO 8d, fallback 200 ms)
_scb_menu_reset_default:
	sub.b	r0l, r0l
	bsr	scb_set_mode:16
	mov.w	#SCB_STOCK_DEF, r0
	mov.w	r0, @cw_bkin_delay_setting_ms:24
	rts

; ptr @ 0x012aec: format 15-byte LCD value buffer at er3 (stock PANEL draws first 10 chars).
;   FIXED: delegate to stock formatter ("30msec".."3000msec").
;   AUTO:  "A4d 240ms ", "A8d 480ms ", "A10d 600ms", "A14d1500ms" (space-padded to 15 bytes).
_scb_menu_format_value:
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	bne	.Lfmt_auto:8
	jmp	@stock_0709_format:24

.Lfmt_auto:
	mov.b	r0l, r2h		; save mode (0..5)
	; Pre-fill all 15 bytes of @er3 with ASCII space (0x20), preserving start in er3.
	mov.l	er3, er1
	mov.b	#15, r2l
	mov.b	#0x20, r0l
.Lfmt_clr:
	mov.b	r0l, @er1+
	dec.b	r2l
	bne	.Lfmt_clr:8

	; Emit 'A' + dit count ('4','7','8','10','14','21') + 'd'.
	mov.b	#0x41, r0l		; 'A'
	mov.b	r0l, @er3+
	mov.b	r2h, r0l
	extu.w	r0
	extu.l	er0
	mov.l	#.Lscb_dit_table, er1
	add.l	er0, er1
	mov.b	@er1, r0l		; N in {8, 4, 7, 10, 14, 21}
	sub.b	r2l, r2l		; r2l = 1 iff 2-digit dit count (>= 10)
	cmp.b	#10, r0l
	blo	.Lfmt_dit1:8
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens (1..2), r0h = ones (0..4)
	or.b	#0x30, r0l
	mov.b	r0l, @er3+
	mov.b	r0h, r0l
	mov.b	#1, r2l
.Lfmt_dit1:
	or.b	#0x30, r0l
	mov.b	r0l, @er3+
	mov.b	#0x64, r0l		; 'd'
	mov.b	r0l, @er3+

	; Compute live ms at current active_cw_speed_wpm.
	mov.w	r2, @-er7		; preserve r2l (2-digit dit flag)
	mov.b	r2h, r0l
	mov.b	@active_cw_speed_wpm:24, r1l
	bsr	scb_calc_auto_ms:16
	mov.w	@er7+, r2		; mov.w preserves Carry C
	bcc	.Lfmt_done:8

	; Insert space separator unless 2-digit dit AND 4-digit ms (both need all 10 cols).
	cmp.w	#1000, r0
	bhs	.Lfmt_ms4:8
	mov.b	#0x20, r1l		; ' '
	mov.b	r1l, @er3+
	bra	.Lfmt_hundreds:8
.Lfmt_ms4:
	mov.b	r2l, r2l
	bne	.Lfmt_ms4_nosp:8
	mov.b	#0x20, r1l		; ' ' (fits 10 cols for 1-digit dit + 4-digit ms)
	mov.b	r1l, @er3+
.Lfmt_ms4_nosp:
	sub.w	#1000, r0
	mov.b	#0x31, r1l		; '1'
	mov.b	r1l, @er3+
.Lfmt_hundreds:
	mov.b	#100, r1l
	divxu.b	r1l, r0			; r0l = hundreds (0..9), r0h = rem (0..99)
	or.b	#0x30, r0l
	mov.b	r0l, @er3+
	mov.b	r0h, r0l
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens (0..9), r0h = ones (0..9)
	or.b	#0x30, r0l
	mov.b	r0l, @er3+
	or.b	#0x30, r0h
	mov.b	r0h, @er3+
	mov.b	#0x6d, r0l		; 'm'
	mov.b	r0l, @er3+
	mov.b	#0x73, r0l		; 's'
	mov.b	r0l, @er3+
.Lfmt_done:
	rts

; ptr @ 0x015b8c: CAT EX0709xxxx; write handler
;   Accepts 0004/0007/0008/0010/0014/0021 (AUTO presets) and stock 0030..3000
;   multiples of 10 (FIXED). Returns Carry C=1 on accept (caller persists full
;   200-byte menu block to FRAM), C=0 on reject (?;).
_scb_cat_ex_write:
	mov.l	#cat_cmd_param_0, er2
	bsr	scb_parse_4digits:16
	bcc	.Lexw_err:8

	; Check against the 6 AUTO dit preset values (indices 0..5, all < 256).
	mov.b	r0h, r0h
	bne	.Lexw_check_fixed:8
	mov.l	#.Lscb_dit_table, er2
	sub.b	r1l, r1l
.Lexw_auto_loop:
	mov.b	@er2+, r1h
	cmp.b	r1h, r0l
	beq	.Lexw_set_auto:8
	inc.b	r1l
	cmp.b	#6, r1l
	blo	.Lexw_auto_loop:8

.Lexw_check_fixed:
	; Otherwise check stock fixed delay range: 30..3000 and multiple of 10.
	cmp.w	#SCB_STOCK_MIN, r0
	blo	.Lexw_err:8
	cmp.w	#SCB_STOCK_MAX, r0
	bhi	.Lexw_err:8
	mov.w	r0, r2			; preserve candidate ms
	extu.l	er0
	mov.w	#10, r1
	divxu.w	r1, er0			; e0 = remainder, r0 = quotient
	mov.w	e0, e0
	bne	.Lexw_err:8

	mov.w	r2, @cw_bkin_delay_setting_ms:24
	mov.b	#SCB_MODE_FIXED, r0l
	bsr	scb_set_mode:16
	orc	#0x01, ccr
	rts

.Lexw_set_auto:
	mov.b	r1l, r0l
	bsr	scb_set_mode:16
	bsr	scb_ensure_valid_fixed_ms:16
	orc	#0x01, ccr
	rts

.Lexw_err:
	andc	#0xfe, ccr
	rts

; ptr @ 0x017124: CAT EX0709; read handler
;   FIXED: delegate to stock (EX0709xxxx;).
;   AUTO:  emit EX07090004;/0007;/0008;/0010;/0014;/0021; (11 bytes total).
_scb_cat_ex_read:
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	bne	.Lexr_auto:8
	jmp	@stock_0709_cat_read:24

.Lexr_auto:
	shll.b	r0l			; mode * 2
	extu.w	r0
	extu.l	er0
	mov.l	#.Lscb_cat_auto_digits, er1
	add.l	er0, er1
	mov.l	#cat_cmd_param_0, er2
	mov.b	#0x30, r0l		; '0'
	mov.b	r0l, @er2+
	mov.b	r0l, @er2+
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	mov.b	#0x3b, r0l		; ';'
	mov.b	r0l, @er2+
	mov.b	#11, r0l
	jmp	@cat_send_response:24

; ---------------------------------------------------------------------------
; CAT SD handler (ptr @ 0x019534 -> stock cat_cmd_sd @ 0x01ca0e)
;   SD; read: always delegates to stock (returns valid SD0030;..SD3000;).
;   SDxxxx; write (valid 0030..3000): switches 07-09 to FIXED (6) and persists
;   FRAM 0x01eb before delegating to stock cat_cmd_sd. Invalid SDxxxx; passes
;   straight to stock (emits ?;) without mutating menu_cw_qsk_delay.
; ---------------------------------------------------------------------------
_scb_cat_cmd_sd:
	cmp.b	#4, r3l
	bne	.Lsd_stock:8
	mov.l	#cat_cmd_param_sd, er2
	bsr	scb_parse_4digits:16
	bcc	.Lsd_stock:8
	cmp.w	#SCB_STOCK_MIN, r0
	blo	.Lsd_stock:8
	cmp.w	#SCB_STOCK_MAX, r0
	bhi	.Lsd_stock:8

	; Valid SDxxxx; write (30..3000): switch to FIXED if currently in AUTO.
	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	beq	.Lsd_stock:8
	mov.b	#SCB_MODE_FIXED, r0l
	bsr	scb_set_mode:16		; r0l = updated menu_cw_qsk_delay byte
	mov.w	#SCB_FRAM_QSK, r1
	jsr	@fram_write_byte:24	; preserves r2, er3..er6
	mov.b	#4, r3l			; defensive reload for stock cat_cmd_sd
.Lsd_stock:
	jmp	@cat_cmd_sd:24

; ---------------------------------------------------------------------------
; Episode safety guards (identical coverage to cw-hang 0.1.0)
; ---------------------------------------------------------------------------

; Returns r0l = 1 (Z=0) if any non-live / competing TX source is active,
; else r0l = 0 (Z=1). Preserves er1..er6, clobbers r0.
scb_has_competing:
	mov.b	@io_port2:24, r0l
	and.b	#0xd0, r0l		; MIC PTT (7), TX-REQ (6), DATA PTT (4) active-low
	cmp.b	#0xd0, r0l
	bne	.Lcomp_yes:16
	mov.b	@mox_flags:24, r0l
	and.b	#0xdf, r0l		; all except CW derived TX req (bit 5)
	bne	.Lcomp_yes:16
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x0e, r0l		; DATA PTT (1), SPOT (2), TX-REQ CW (3)
	bne	.Lcomp_yes:16
	btst	#7, @cat_control_flags:24	; CAT TX
	bne	.Lcomp_yes:16
	btst	#1, @tx_band_and_1750_flags:24	; 1750 Hz tone
	bne	.Lcomp_yes:16
	mov.b	@key_dial_action_flags:24, r0l
	and.b	#0xc0, r0l		; TX-REQ CW (7), CW mem-play TX (6)
	bne	.Lcomp_yes:16
	mov.b	@vfo_temp_and_tx_flags:24, r0l
	and.b	#0x30, r0l		; SSB CW AUTO mode
	bne	.Lcomp_yes:16
	mov.b	@cw_mem_play_rec_flags:24, r0l
	and.b	#0xf0, r0l		; paddle/text play or rec
	bne	.Lcomp_yes:16
	mov.b	@cw_paddle_play_state:24, r0l
	bne	.Lcomp_yes:16
	mov.b	@cw_text_play_state:24, r0l
	bne	.Lcomp_yes:16
	mov.b	@cw_paddle_rec_state:24, r0l
	bne	.Lcomp_yes:16
	mov.b	@dvs_status_flags:24, r0l
	and.b	#0xc0, r0l		; DVS rec/play
	bne	.Lcomp_yes:16
	mov.b	@wait_tuner_flags:24, r0l
	and.b	#0xe0, r0l		; external tuner wait/TX/active
	bne	.Lcomp_yes:16
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0xb0, r0l		; ATAS active/TX
	bne	.Lcomp_yes:16
	bsr	scb_tx_bus_is_busy:16	; Quick Tune / SWR Sweep
	bne	.Lcomp_yes:16
	sub.b	r0l, r0l		; Z=1 -> no competing source
	rts
.Lcomp_yes:
	mov.b	#1, r0l			; Z=0 -> competing source active
	rts

; Returns r0l = 1 (Z=0) iff simplex CW/CW-R, 07-12 PC KEYING OFF,
; 07-08 SEMI, Break-In ON, Keyer ON, and 04-01 in ELEKEY-A..ACS (2..5).
; Preserves er1..er6, clobbers r0.
scb_is_eligible_config:
	mov.b	@operating_mode:24, r0l
	and.b	#0x0e, r0l
	cmp.b	#0x02, r0l		; CW-U (2) or CW-R (3)
	bne	.Lcfg_no:8
	btst	#4, @proc_eq_and_split_flags:24	; SPLIT must be OFF
	bne	.Lcfg_no:8
	mov.b	@menu_cw_data_rtty_ssb_ptt:24, r0l
	and.b	#0x0c, r0l		; 07-12 PC KEYING must be OFF (0)
	bne	.Lcfg_no:8
	btst	#6, @menu_cw_weight_bkin_disp:24	; 07-08 must be SEMI (0)
	bne	.Lcfg_no:8
	btst	#1, @cw_bkin_and_apf_flags:24	; Break-In must be ON (1)
	beq	.Lcfg_no:8
	btst	#6, @vox_and_keyer_flags:24	; Keyer must be ON (1)
	beq	.Lcfg_no:8
	mov.b	@menu_cw_keyer_type:24, r0l
	and.b	#0x70, r0l
	cmp.b	#0x20, r0l		; reject OFF (0x00) and BUG (0x10)
	blo	.Lcfg_no:8
	cmp.b	#0x50, r0l		; accept ELEKEY-A..ACS (0x20..0x50)
	bhi	.Lcfg_no:8
	mov.b	#1, r0l
	rts
.Lcfg_no:
	sub.b	r0l, r0l
	rts

; Returns r0l = 1 (Z=0) iff relay & carrier gate off, physical KEY contacts
; released, and no pending keyer state remain. Caller (_scb_tx_poll_hook) has
; already verified tx_rx_seq_state == 0 and scb_has_competing == 0.
; Preserves er1..er6, clobbers r0.
scb_is_clean_rx:
	mov.b	@wait_display_flags:24, r0l
	and.b	#0xc0, r0l		; TX active (7) / DSP TX (6)
	bne	.Lcrx_no:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l		; TX relay (1) / TX carrier gate (2)
	bne	.Lcrx_no:16
	mov.b	@io_port2:24, r0l
	and.b	#0x0c, r0l		; DOT (3) & DASH (2) both released (1)
	cmp.b	#0x0c, r0l
	bne	.Lcrx_no:16
	mov.b	@cw_keyer_state:24, r0l
	bne	.Lcrx_no:16
	mov.b	@cw_keying_state:24, r0l
	bne	.Lcrx_no:16
	mov.b	@cw_breakin_state:24, r0l
	bne	.Lcrx_no:16
	mov.b	@cw_breakin_timer_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lcrx_no:16
	mov.b	@cw_keyer_ctrl_flags:24, r0l
	and.b	#0xdf, r0l		; all except bit 5 (last-element polarity)
	bne	.Lcrx_no:16
	mov.b	@cw_paddle_state_flags:24, r0l
	and.b	#0x0c, r0l		; pending paddle latch (bits 2..3)
	bne	.Lcrx_no:16
	btst	#5, @mox_flags:24	; CW derived TX request
	bne	.Lcrx_no:16
	mov.b	#1, r0l
	rts
.Lcrx_no:
	sub.b	r0l, r0l
	rts

; Helper: scb_latch_veto (clobbers r0l)
scb_latch_veto:
	mov.b	#1, r0l
	mov.b	r0l, @scb_state+SCB_OFF_VETO:24
	sub.b	r0l, r0l
	mov.b	r0l, @scb_state+SCB_OFF_LIVE:24
	rts

; ---------------------------------------------------------------------------
; Hook 1: 0x02a90e (jsr cw_paddle_keyer_task)
;   Observes playback and competing sources before stock can clear them, calls
;   cw_paddle_keyer_task with stock inputs/CCR, then qualifies an
;   idle-to-first-keyed-element live electronic-keyer paddle start.
; ---------------------------------------------------------------------------
_scb_keyer_hook:
	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	; Fast path on quiet RX: idle sequencer, idle keyer, clean episode state,
	; and physical paddles released -> avoid per-pass competing-source scan.
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lkh_full:8
	mov.b	@cw_keyer_state:24, r0l
	bne	.Lkh_full:8
	mov.w	@scb_state:24, r0
	bne	.Lkh_full:8
	mov.b	@io_port2:24, r0l
	and.b	#0x0c, r0l
	cmp.b	#0x0c, r0l
	bne	.Lkh_full:8

	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1

	jsr	@cw_paddle_keyer_task:24

	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	mov.b	@cw_keyer_state:24, r0l
	beq	.Lkh_done:16		; stayed idle -> nothing to do
	; Non-paddle transition from idle (straight key, BUG, or memory play).
	bra	.Lkh_post_veto:16

.Lkh_full:
	sub.b	r0l, r0l
	mov.b	r0l, @scb_state+SCB_OFF_PRE:24

	bsr	scb_has_competing:16
	bne	.Lkh_veto:8
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Lkh_veto:8

	mov.b	@cw_keyer_state:24, r0l
	bne	.Lkh_call:8

	; Keyer was idle before stock call.
	mov.b	#0x80, r0l
	mov.b	r0l, @scb_state+SCB_OFF_PRE:24

	mov.b	@scb_state+SCB_OFF_VETO:24, r0l
	bne	.Lkh_call:8
	btst	#0, @cw_keyer_ctrl_flags:24	; key-down must be clear before start
	bne	.Lkh_call:8
	mov.b	@io_port2:24, r0l
	and.b	#0x0c, r0l
	cmp.b	#0x0c, r0l		; physical KEY contact must be asserted
	beq	.Lkh_call:8
	bsr	scb_is_eligible_config:16
	beq	.Lkh_call:8
	mov.b	#0x81, r0l
	mov.b	r0l, @scb_state+SCB_OFF_PRE:24
	bra	.Lkh_call:8

.Lkh_veto:
	bsr	scb_latch_veto:16

.Lkh_call:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1

	jsr	@cw_paddle_keyer_task:24

	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.b	@scb_state+SCB_OFF_PRE:24, r0h
	sub.b	r0l, r0l
	mov.b	r0l, @scb_state+SCB_OFF_PRE:24
	btst	#7, r0h
	beq	.Lkh_done:8

	mov.b	@cw_keyer_state:24, r0l
	beq	.Lkh_done:8		; stayed idle

	cmp.b	#1, r0l
	bne	.Lkh_post_veto:8	; states 6/7/8 (straight key or BUG manual)
	btst	#0, @cw_keyer_ctrl_flags:24
	beq	.Lkh_post_veto:8
	bsr	scb_is_eligible_config:16
	beq	.Lkh_post_veto:8

	btst	#0, r0h			; fresh physical paddle start?
	beq	.Lkh_done:8		; iambic continuation leaves live intact
	mov.b	@scb_state+SCB_OFF_VETO:24, r0l
	bne	.Lkh_done:8
	mov.b	#1, r0l
	mov.b	r0l, @scb_state+SCB_OFF_LIVE:24
	bra	.Lkh_done:8

.Lkh_post_veto:
	bsr	scb_latch_veto:16

.Lkh_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1
	rts

; ---------------------------------------------------------------------------
; Hook 2: 0x02e674 (jsr tx_poll_tx_req)
;   Calls tx_poll_tx_req first, latches competing sources / ineligible TX config,
;   and resets live/veto only at clean RX. Preserves stock outputs and CCR.
; ---------------------------------------------------------------------------
_scb_tx_poll_hook:
	jsr	@tx_poll_tx_req:24

	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	; Fast path on quiet RX: idle sequencer and clean episode state (live=0, veto=0).
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltp_full:8
	mov.w	@scb_state:24, r0
	beq	.Ltp_done:8

.Ltp_full:
	bsr	scb_has_competing:16
	bne	.Ltp_veto:8
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Ltp_veto:8
	mov.b	r0l, r0l
	beq	.Ltp_check_rx:8

	; Active TX/hang/teardown (states 1..9): veto if config became ineligible.
	bsr	scb_is_eligible_config:16
	bne	.Ltp_done:8

.Ltp_veto:
	bsr	scb_latch_veto:16
	bra	.Ltp_done:8

.Ltp_check_rx:
	bsr	scb_is_clean_rx:16
	beq	.Ltp_done:8
	sub.w	r0, r0
	mov.w	r0, @scb_state:24

.Ltp_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1
	rts

; ---------------------------------------------------------------------------
; Hook 3: 0x02ea7c (jsr cw_get_bkin_delay)
;   Returns clamp(N * floor(1200 / WPM), 120, 1500) in r0 only for a proven
;   eligible live-paddle AUTO episode. Never accesses FRAM. Otherwise tail-calls
;   stock cw_get_bkin_delay.
; ---------------------------------------------------------------------------
_scb_hang_hook:
	stm.l	er1-er3, @-er7

	bsr	scb_get_mode:16
	cmp.b	#SCB_MODE_FIXED, r0l
	beq	.Lhh_stock:16
	mov.b	r0l, r3l		; preserve AUTO mode (0..5)

	mov.b	@scb_state+SCB_OFF_LIVE:24, r0l
	cmp.b	#1, r0l
	bne	.Lhh_stock:16
	mov.b	@scb_state+SCB_OFF_VETO:24, r0l
	bne	.Lhh_stock:16
	btst	#5, @cw_spot_flags:24	; CW TX active in sequencer
	beq	.Lhh_stock:16

	bsr	scb_has_competing:16
	bne	.Lhh_stock:16
	bsr	scb_is_eligible_config:16
	beq	.Lhh_stock:16

	mov.b	r3l, r0l
	mov.b	@active_cw_speed_wpm:24, r1l
	bsr	scb_calc_auto_ms:16
	bcc	.Lhh_stock:16

	ldm.l	@er7+, er1-er3
	rts

.Lhh_stock:
	ldm.l	@er7+, er1-er3
	jmp	@cw_get_bkin_delay:24

; ---------------------------------------------------------------------------
; Read-only lookup tables
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

; Dit counts indexed by stored 3-bit code 0..5:
;   0=8d (def), 1=4d, 2=7d, 3=10d, 4=14d, 5=21d
.Lscb_dit_table:
	.byte	8, 4, 7, 10, 14, 21

; Monotonic ascending scroll order: 1(4d) <-> 2(7d) <-> 0(8d) <-> 3(10d) <-> 4(14d) <-> 5(21d)
; (.Lscb_inc_tbl is only indexed by 0..4; 5->FIXED handled in _scb_menu_inc)
.Lscb_inc_tbl:
	.byte	3, 2, 0, 4, 5
; (.Lscb_dec_tbl is indexed by 0..5; 1 clamps at 1)
.Lscb_dec_tbl:
	.byte	2, 1, 1, 0, 3, 4

; 2-byte ASCII dit digits for CAT EX0709; responses ("00" + 2 digits + ";")
.Lscb_cat_auto_digits:
	.ascii	"080407101421"
