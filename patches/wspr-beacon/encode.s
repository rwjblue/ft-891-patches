; WSPR-2 Type 1 encoder, callsign/grid validator, CW CH5 parser, and band LUT.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_char_code
	.global _wspr_normalize_call
	.global _wspr_validate_grid
	.global _wspr_parse_call_grid
	.global _wspr_encode
	.global _wspr_unpack_sym
	.global _wspr_find_band
	.global _wspr_find_band_idx
	.global _wspr_band_center_hz
	.global _wspr_lfsr_next
	.global _wspr_popcount11
	.global _wspr_select_next_band
	.global _wspr_pick_offset_hz
	.global _wspr_band_bit
	.global wspr_tone_deltas
	.global wspr_duty_periods
	.global wspr_freq_offsets
	.global wspr_preset_masks
	.global wspr_band_tags

; ---------------------------------------------------------------------------
; _wspr_char_code: r0l = ASCII -> r0l = 0..9 ('0'..'9'), 10..35 ('A'..'Z'),
;                  36 (' '), or 0xff invalid. Preserves all other regs.
; ---------------------------------------------------------------------------
_wspr_char_code:
	cmp.b	#'0', r0l
	blo	.Lcc_chk_sp:8
	cmp.b	#'9', r0l
	bhi	.Lcc_chk_az:8
	add.b	#-'0', r0l
	rts
.Lcc_chk_az:
	cmp.b	#'A', r0l
	blo	.Lcc_bad:8
	cmp.b	#'Z', r0l
	bhi	.Lcc_bad:8
	add.b	#-('A' - 10), r0l
	rts
.Lcc_chk_sp:
	cmp.b	#' ', r0l
	bne	.Lcc_bad:8
	mov.b	#36, r0l
	rts
.Lcc_bad:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Upper-case helper: r0l = ASCII -> uppercase in r0l. Preserves other regs.
; ---------------------------------------------------------------------------
.Lto_upper:
	cmp.b	#'a', r0l
	blo	.Ltu_ret:8
	cmp.b	#'z', r0l
	bhi	.Ltu_ret:8
	add.b	#-32, r0l
.Ltu_ret:
	rts

; ---------------------------------------------------------------------------
; _wspr_normalize_call
;   Input:  er0 = raw call ptr, r1l = len (3..6), er2 = out6 ptr (6 bytes)
;   Output: r0l = 1 valid, 0 invalid. Preserves er4-er6.
; ---------------------------------------------------------------------------
_wspr_normalize_call:
	stm.l	er4-er6, @-er7
	sub.l	#8, er7			; 6-byte tmp on stack
	cmp.b	#3, r1l
	blo	.Lnc_fail:16
	cmp.b	#6, r1l
	bhi	.Lnc_fail:16

	mov.l	er0, er4		; raw
	mov.l	er2, er5		; out6
	mov.b	r1l, r6l		; len
	mov.l	er7, er3		; tmp
	mov.b	r6l, r1h
.Lnc_copy_tmp:
	mov.b	@er4+, r0l
	bsr	.Lto_upper:16
	mov.b	r0l, r2l
	bsr	_wspr_char_code:16
	cmp.b	#35, r0l		; only '0'..'9' and 'A'..'Z'
	bhi	.Lnc_fail:16
	mov.b	r2l, @er3+
	dec.b	r1h
	bne	.Lnc_copy_tmp:8

	; Determine shift (1 if tmp[1] is digit and tmp[2] is NOT digit;
	; else 0 if tmp[2] is digit; else invalid).
	mov.b	@(1:16, er7), r0l
	cmp.b	#'0', r0l
	blo	.Lnc_chk_idx2:8
	cmp.b	#'9', r0l
	bhi	.Lnc_chk_idx2:8
	mov.b	@(2:16, er7), r0h
	cmp.b	#'0', r0h
	blo	.Lnc_shift1:8
	cmp.b	#'9', r0h
	bls	.Lnc_shift0:8
.Lnc_shift1:
	mov.b	#1, r6h			; shift = 1
	bra	.Lnc_check_fit:8
.Lnc_chk_idx2:
	mov.b	@(2:16, er7), r0h
	cmp.b	#'0', r0h
	blo	.Lnc_fail:16
	cmp.b	#'9', r0h
	bhi	.Lnc_fail:16
.Lnc_shift0:
	sub.b	r6h, r6h		; shift = 0

.Lnc_check_fit:
	mov.b	r6l, r0l
	add.b	r6h, r0l
	cmp.b	#6, r0l
	bhi	.Lnc_fail:16

	; Space-fill out6[0..5]
	mov.l	er5, er3
	mov.b	#6, r1h
	mov.b	#' ', r0l
.Lnc_sp:
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lnc_sp:8

	; Copy tmp[0..len-1] to out6[shift..shift+len-1]
	mov.l	er5, er3
	mov.b	r6h, r0l
	beq	.Lnc_no_off:8
	adds	#1, er3
.Lnc_no_off:
	mov.l	er7, er4
	mov.b	r6l, r1h
.Lnc_place:
	mov.b	@er4+, r0l
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lnc_place:8

	; Validate out6[0..5]:
	;   [0] <= 36, [1] <= 35, [2] <= 9, [3..5] in 'A'..'Z' or ' '
	mov.b	@er5, r0l
	bsr	_wspr_char_code:16
	cmp.b	#36, r0l
	bhi	.Lnc_fail:8
	mov.b	@(1:16, er5), r0l
	bsr	_wspr_char_code:16
	cmp.b	#35, r0l
	bhi	.Lnc_fail:8
	mov.b	@(2:16, er5), r0l
	bsr	_wspr_char_code:16
	cmp.b	#9, r0l
	bhi	.Lnc_fail:8

	mov.l	er5, er3
	add.l	#3, er3
	mov.b	#3, r1h
.Lnc_val_tail:
	mov.b	@er3+, r0l
	cmp.b	#' ', r0l
	beq	.Lnc_tail_ok:8
	cmp.b	#'A', r0l
	blo	.Lnc_fail:8
	cmp.b	#'Z', r0l
	bhi	.Lnc_fail:8
.Lnc_tail_ok:
	dec.b	r1h
	bne	.Lnc_val_tail:8

	add.l	#8, er7
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lnc_fail:
	add.l	#8, er7
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_validate_grid
;   Input:  er0 = grid4 ptr, er2 = out4 ptr
;   Output: r0l = 1 valid, 0 invalid. Preserves er4-er6.
; ---------------------------------------------------------------------------
_wspr_validate_grid:
	mov.l	er0, er1
	mov.b	@er1+, r0l
	bsr	.Lto_upper:16
	cmp.b	#'A', r0l
	blo	.Lvg_bad:8
	cmp.b	#'R', r0l
	bhi	.Lvg_bad:8
	mov.b	r0l, @er2+

	mov.b	@er1+, r0l
	bsr	.Lto_upper:16
	cmp.b	#'A', r0l
	blo	.Lvg_bad:8
	cmp.b	#'R', r0l
	bhi	.Lvg_bad:8
	mov.b	r0l, @er2+

	mov.b	@er1+, r0l
	cmp.b	#'0', r0l
	blo	.Lvg_bad:8
	cmp.b	#'9', r0l
	bhi	.Lvg_bad:8
	mov.b	r0l, @er2+

	mov.b	@er1+, r0l
	cmp.b	#'0', r0l
	blo	.Lvg_bad:8
	cmp.b	#'9', r0l
	bhi	.Lvg_bad:8
	mov.b	r0l, @er2+

	mov.b	#1, r0l
	rts
.Lvg_bad:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_parse_call_grid
;   Parses "CALL GRID" (from CAT BMC or CW CH5 FRAM text).
;   Input:  er0 = text ptr, r1l = max_len, er2 = out_call6, er3 = out_grid4
;   Output: r0l = call_len (3..6) on success, or 0 on invalid. Preserves er4-er6.
; ---------------------------------------------------------------------------
_wspr_parse_call_grid:
	stm.l	er4-er6, @-er7
	sub.l	#8, er7			; temp buffer for normalize_call check
	mov.l	er0, er4		; text ptr
	mov.b	r1l, r5l		; remaining len
	mov.l	er2, er6		; out_call6
	mov.l	er3, @-er7		; save out_grid4 on stack

	; Skip leading spaces / NULs
.Lpcg_skip0:
	mov.b	r5l, r5l
	beq	.Lpcg_fail:16
	mov.b	@er4, r0l
	cmp.b	#' ', r0l
	beq	.Lpcg_adv0:8
	cmp.b	#0, r0l
	bne	.Lpcg_cstart:8
.Lpcg_adv0:
	adds	#1, er4
	dec.b	r5l
	bra	.Lpcg_skip0:8

.Lpcg_cstart:
	mov.l	er4, er2		; cstart
	sub.b	r5h, r5h		; clen = 0
.Lpcg_cloop:
	mov.b	r5l, r5l
	beq	.Lpcg_cend:8
	mov.b	@er4, r0l
	cmp.b	#' ', r0l
	beq	.Lpcg_cend:8
	cmp.b	#',', r0l
	beq	.Lpcg_cend:8
	cmp.b	#0, r0l
	beq	.Lpcg_cend:8
	cmp.b	#'}', r0l
	beq	.Lpcg_cend:8
	cmp.b	#';', r0l
	beq	.Lpcg_cend:8
	adds	#1, er4
	inc.b	r5h
	dec.b	r5l
	bra	.Lpcg_cloop:8

.Lpcg_cend:
	cmp.b	#3, r5h
	blo	.Lpcg_fail:16
	cmp.b	#6, r5h
	bhi	.Lpcg_fail:16

	; Skip separator spaces / commas
.Lpcg_skip1:
	mov.b	r5l, r5l
	beq	.Lpcg_fail:16
	mov.b	@er4, r0l
	cmp.b	#' ', r0l
	beq	.Lpcg_adv1:8
	cmp.b	#',', r0l
	bne	.Lpcg_gstart:8
.Lpcg_adv1:
	adds	#1, er4
	dec.b	r5l
	bra	.Lpcg_skip1:8

.Lpcg_gstart:
	cmp.b	#4, r5l
	blo	.Lpcg_fail:16

	; Accept 4-char grid ("FN41") OR valid 6-char grid ("FN41ab" -> truncated to "FN41")
	cmp.b	#4, r5l
	beq	.Lpcg_trail_ok:8
	mov.b	@(4:16, er4), r0l
	cmp.b	#' ', r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#0, r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#'}', r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#';', r0l
	beq	.Lpcg_trail_ok:8
	; Check valid 6-char subsquare (chars 4..5 in A..X / a..x, then end or delim)
	cmp.b	#6, r5l
	blo	.Lpcg_fail:16
	bsr	.Lto_upper:16
	cmp.b	#'A', r0l
	blo	.Lpcg_fail:16
	cmp.b	#'X', r0l
	bhi	.Lpcg_fail:16
	mov.b	@(5:16, er4), r0l
	bsr	.Lto_upper:16
	cmp.b	#'A', r0l
	blo	.Lpcg_fail:16
	cmp.b	#'X', r0l
	bhi	.Lpcg_fail:16
	cmp.b	#6, r5l
	beq	.Lpcg_trail_ok:8
	mov.b	@(6:16, er4), r0l
	cmp.b	#' ', r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#0, r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#'}', r0l
	beq	.Lpcg_trail_ok:8
	cmp.b	#';', r0l
	bne	.Lpcg_fail:16

.Lpcg_trail_ok:
	; Validate callsign into stack scratch (er7+4)
	mov.l	er2, @-er7		; push cstart
	mov.l	er2, er0
	mov.b	r5h, r1l
	mov.l	er7, er2
	add.l	#8, er2			; stack scratch (past cstart & out_grid4)
	bsr	_wspr_normalize_call:16
	mov.l	@er7+, er2		; pop cstart
	cmp.b	#0, r0l
	beq	.Lpcg_fail:8

	; Validate grid directly into out_grid4
	mov.l	@er7, er3		; peek out_grid4
	mov.l	er2, @-er7		; push cstart
	mov.l	er4, er0		; gstart
	mov.l	er3, er2		; out_grid4
	bsr	_wspr_validate_grid:16
	mov.l	@er7+, er2		; pop cstart
	cmp.b	#0, r0l
	beq	.Lpcg_fail:8

	; Copy upper-cased callsign into out_call6, space-padded to 6 bytes
	mov.l	er6, er3
	mov.b	#6, r1h
	mov.b	#' ', r0l
.Lpcg_pad:
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lpcg_pad:8

	mov.l	er6, er3
	mov.b	r5h, r1h
.Lpcg_cp:
	mov.b	@er2+, r0l
	bsr	.Lto_upper:16
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lpcg_cp:8

	adds	#4, er7			; pop out_grid4
	add.l	#8, er7			; pop temp
	mov.b	r5h, r0l		; return call_len (3..6)
	ldm.l	@er7+, er4-er6
	rts

.Lpcg_fail:
	adds	#4, er7
	add.l	#8, er7
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; 32-bit multiply helpers for packing N (clobbers er1; er0 = result).
; ---------------------------------------------------------------------------
.Lmul10_er0:
	mov.l	er0, er1
	shll.l	er1			; *2
	shll.l	#2, er0
	shll.l	er0			; *8
	add.l	er1, er0		; *10
	rts

.Lmul27_er0:
	mov.l	er0, er1		; *1
	mov.l	er0, er2
	shll.l	#2, er2			; *4
	add.l	er2, er1		; *5
	shll.l	#2, er0
	shll.l	#2, er0
	shll.l	er0			; *32
	sub.l	er1, er0		; *27
	rts

.Lmul36_er0:
	shll.l	#2, er0			; *4
	mov.l	er0, er1		; *4
	shll.l	#2, er0
	shll.l	er0			; *32
	add.l	er1, er0		; *36
	rts

; ---------------------------------------------------------------------------
; 32-bit parity: er0 -> r0l = parity(er0) (0 or 1). Clobbers er0, er1.
; ---------------------------------------------------------------------------
.Lparity32:
	mov.w	e0, r1
	xor.w	r1, r0			; fold 32 -> 16 in r0
	xor.b	r0h, r0l		; fold 16 -> 8 in r0l
	mov.b	r0l, r0h
	shlr.b	#2, r0h
	shlr.b	#2, r0h
	xor.b	r0h, r0l		; fold 8 -> 4
	mov.b	r0l, r0h
	shlr.b	#2, r0h
	xor.b	r0h, r0l		; fold 4 -> 2
	mov.b	r0l, r0h
	shlr.b	r0h
	xor.b	r0h, r0l		; fold 2 -> 1
	and.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_encode
;   Full Type 1 WSPR-2 encoder writing 41 packed bytes to wspr_ram+WSPR_OFF_PACKED.
;   Input:  er0 = call_raw ptr, r1l = call_len, er2 = grid4 ptr, r1h = power_dbm
;   Output: r0l = 1 OK, 0 invalid. Preserves er4-er6.
; ---------------------------------------------------------------------------
_wspr_encode:
	stm.l	er4-er6, @-er7
	sub.l	#76, er7		; [0..5]=c6, [6..9]=g4, [10]=dbm, [11]=pad, [12..32]=conv_tmp, [33..73]=packed
	mov.b	r1h, @(10:16, er7)
	mov.l	er2, @-er7		; save grid4 ptr

	; Validate power_dbm (0..60, %10 in {0,3,7})
	cmp.b	#60, r1h
	bhi	.Lenc_fail_pop:16
	sub.w	r3, r3
	mov.b	r1h, r3l
	mov.b	#10, r2l
	divxu.b	r2l, r3			; r3h = remainder
	cmp.b	#0, r3h
	beq	.Lenc_dbm_ok:8
	cmp.b	#3, r3h
	beq	.Lenc_dbm_ok:8
	cmp.b	#7, r3h
	bne	.Lenc_fail_pop:16
.Lenc_dbm_ok:
	; Normalize callsign into stack [0..5]
	mov.l	er7, er2
	adds	#4, er2			; stack c6
	bsr	_wspr_normalize_call:16
	cmp.b	#0, r0l
	beq	.Lenc_fail_pop:16

	; Validate grid into stack [6..9]
	mov.l	@er7+, er0		; pop grid4 ptr
	mov.l	er7, er2
	add.l	#6, er2			; stack g4
	bsr	_wspr_validate_grid:16
	cmp.b	#0, r0l
	beq	.Lenc_fail:16

	; --- Step 1: Pack callsign N (28-bit) into er4 ---
	sub.l	er0, er0
	mov.b	@(0:16, er7), r0l
	bsr	_wspr_char_code:16	; er0 = c(c6[0])
	bsr	.Lmul36_er0:16
	mov.l	er0, er4
	sub.l	er0, er0
	mov.b	@(1:16, er7), r0l
	bsr	_wspr_char_code:16
	add.l	er4, er0
	bsr	.Lmul10_er0:16
	mov.l	er0, er4
	sub.l	er0, er0
	mov.b	@(2:16, er7), r0l
	bsr	_wspr_char_code:16
	add.l	er4, er0

	; 3 suffix chars c6[3..5]: each N = N*27 + (code - 10)
	mov.l	er7, er5
	add.l	#3, er5
	mov.b	#3, r6l
.Lenc_suf:
	bsr	.Lmul27_er0:16
	mov.l	er0, er4
	sub.l	er0, er0
	mov.b	@er5+, r0l
	bsr	_wspr_char_code:16
	add.b	#-10, r0l
	add.l	er4, er0
	dec.b	r6l
	bne	.Lenc_suf:8
	mov.l	er0, er4		; er4 = N (28-bit)

	; --- Step 2: Pack grid + power M (22-bit) into er5 ---
	; M1 = (179 - 10*(g4[0]-'A') - (g4[2]-'0')) * 180 + 10*(g4[1]-'A') + (g4[3]-'0')
	mov.b	@(6:16, er7), r0l
	add.b	#-'A', r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0			; r0 = 10 * (g0 - 'A')
	sub.w	r1, r1
	mov.b	@(8:16, er7), r1l
	add.b	#-'0', r1l
	add.w	r1, r0
	mov.w	#179, r1
	sub.w	r0, r1			; r1 = 179 - 10*g0 - g2
	sub.l	er0, er0
	mov.w	r1, r0
	mov.w	#180, r1
	mulxu.w	r1, er0			; er0 = (...) * 180 (<= 32220)

	mov.b	@(7:16, er7), r1l
	add.b	#-'A', r1l
	mov.b	#10, r1h
	mulxu.b	r1h, r1			; r1 = 10 * (g1 - 'A')
	sub.l	er2, er2
	mov.w	r1, r2
	add.l	er2, er0
	sub.l	er2, er2
	mov.b	@(9:16, er7), r2l
	add.b	#-'0', r2l
	add.l	er2, er0		; er0 = M1

	; M = M1 * 128 + dbm + 64
	shll.l	#2, er0
	shll.l	#2, er0
	shll.l	#2, er0
	shll.l	er0			; *128
	sub.l	er2, er2
	mov.b	@(10:16, er7), r2l
	add.b	#64, r2l
	add.l	er2, er0
	mov.l	er0, er5		; er5 = M (22-bit)

	; --- Step 3: K=32 rate-1/2 convolutional encoder -> 162 bits in stack conv_tmp [12..32] ---
	; Zero conv_tmp (21 bytes)
	mov.l	er7, er2
	add.l	#12, er2
	mov.b	#21, r0h
	sub.b	r0l, r0l
.Lenc_zconv:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lenc_zconv:8

	; Pre-align N (bits 27..0 -> bits 31..4) and M (bits 21..0 -> bits 31..10)
	; so we can simply shift MSB out into C!
	shll.l	#2, er4
	shll.l	#2, er4			; N << 4
	mov.b	#5, r0l
.Lenc_sh_m:
	shll.l	#2, er5
	dec.b	r0l
	bne	.Lenc_sh_m:8		; M << 10

	sub.l	er6, er6		; er6 = 32-bit shift register `reg`
	sub.w	r3, r3			; r3l = i (0..80), r3h = out_bit_idx (0..160)
.Lenc_conv_loop:
	; Extract next input bit into C: i<28 -> N, i<50 -> M, else 0
	cmp.b	#28, r3l
	blo	.Lenc_bit_n:8
	cmp.b	#50, r3l
	blo	.Lenc_bit_m:8
	shll.l	er6			; shift in 0
	bra	.Lenc_got_bit:8
.Lenc_bit_n:
	shll.l	er4
	rotxl.l	er6
	bra	.Lenc_got_bit:8
.Lenc_bit_m:
	shll.l	er5
	rotxl.l	er6
.Lenc_got_bit:
	; Compute c0 = parity32(reg & 0xF2D05351)
	mov.l	er6, er0
	and.l	#0xf2d05351, er0
	bsr	.Lparity32:16
	mov.b	r0l, r2l		; save c0
	; Store c0 at bit (2*i) = r3h
	mov.b	r3h, r0l
	bsr	.Lset_conv_bit:16
	inc.b	r3h

	; Compute c1 = parity32(reg & 0xE4613C47)
	mov.l	er6, er0
	and.l	#0xe4613c47, er0
	bsr	.Lparity32:16
	mov.b	r0l, r2l		; save c1
	mov.b	r3h, r0l
	bsr	.Lset_conv_bit:16
	inc.b	r3h

	inc.b	r3l
	cmp.b	#81, r3l
	blo	.Lenc_conv_loop:16

	; --- Step 4: Bit-reversal interleave + sync merge -> stack packed [33..73] (41 bytes) ---
	; Zero packed (41 bytes)
	mov.l	er7, er2
	add.l	#33, er2
	mov.b	#41, r0h
	sub.b	r0l, r0l
.Lenc_zpack:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lenc_zpack:8

	; For i = 0..255 (r4 = 16-bit counter), p = r5l (0..161):
	sub.w	r4, r4			; i = 0
	sub.b	r5l, r5l		; p = 0
.Lenc_intl_loop:
	; j = bitrev8(r4l) in r5h
	mov.b	r4l, r0l
	sub.b	r5h, r5h
	mov.b	#8, r0h
.Lenc_rev:
	shlr.b	r0l
	rotxl.b	r5h
	dec.b	r0h
	bne	.Lenc_rev:8

	cmp.b	#162, r5h
	bhs	.Lenc_intl_next:8

	; Read data_bit = conv_bit[p] into r6l
	mov.b	r5l, r0l
	bsr	.Lget_conv_bit:16
	mov.b	r0l, r6l		; 0 or 1
	shll.b	r6l			; 2 * data_bit

	; Read sync_bit[j] (j = r5h) from wspr_sync_packed
	sub.l	er2, er2
	mov.b	r5h, r2l
	shlr.b	#2, r2l
	shlr.b	r2l			; byte = j >> 3
	add.l	#wspr_sync_packed, er2
	mov.b	@er2, r0l
	mov.b	r5h, r0h
	and.b	#7, r0h
	btst	r0h, r0l
	beq	.Lenc_sync0:8
	or.b	#1, r6l			; sym = sync[j] + 2*data_bit
.Lenc_sync0:
	; Pack sym (r6l) into stack packed[j >> 2] at shift (j & 3) * 2
	sub.l	er2, er2
	mov.b	r5h, r2l
	shlr.b	#2, r2l			; byte = j >> 2
	add.l	er7, er2
	add.l	#33, er2
	mov.b	r5h, r0h
	and.b	#3, r0h
	beq	.Lenc_sh_done:8
.Lenc_sh_sym:
	shll.b	#2, r6l
	dec.b	r0h
	bne	.Lenc_sh_sym:8
.Lenc_sh_done:
	mov.b	@er2, r0l
	or.b	r6l, r0l
	mov.b	r0l, @er2

	inc.b	r5l
	cmp.b	#162, r5l
	bhs	.Lenc_done:8
.Lenc_intl_next:
	inc.w	#1, r4
	cmp.w	#256, r4
	blo	.Lenc_intl_loop:16

.Lenc_done:
	; Copy 41 packed bytes into beacon-bus shared tone buffer
	mov.l	er7, er1
	add.l	#33, er1
	mov.b	#41, r0h
	sub.b	r0l, r0l		; op 0 = write_block
	jsr	@bb_tone_io:24
	add.l	#76, er7
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lenc_fail_pop:
	adds	#4, er7
.Lenc_fail:
	add.l	#76, er7
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; Set bit r0l (0..161) in stack conv_tmp (er7+4+12) if r2l != 0. Clobbers er0, er1, er2.
.Lset_conv_bit:
	mov.b	r2l, r2l
	beq	.Lscb_ret:8
	sub.l	er2, er2
	mov.b	r0l, r2l
	shlr.b	#2, r2l
	shlr.b	r2l			; byte index = bit >> 3
	add.l	er7, er2
	add.l	#16, er2
	and.b	#7, r0l
	mov.b	@er2, r1l
	bset	r0l, r1l
	mov.b	r1l, @er2
.Lscb_ret:
	rts

; Get bit r0l (0..161) from stack conv_tmp (er7+4+12) -> r0l (0 or 1). Clobbers er0, er2.
.Lget_conv_bit:
	sub.l	er2, er2
	mov.b	r0l, r2l
	shlr.b	#2, r2l
	shlr.b	r2l
	add.l	er7, er2
	add.l	#16, er2
	and.b	#7, r0l
	mov.b	@er2, r0h
	btst	r0l, r0h
	beq	.Lgcb_zero:8
	mov.b	#1, r0l
	rts
.Lgcb_zero:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_unpack_sym: r0l = sym_idx (0..161) -> r0l = tone (0..3). Clobbers er0, er2.
; ---------------------------------------------------------------------------
_wspr_unpack_sym:
	mov.w	r0, @-er7
	mov.b	r0l, r0h
	shlr.b	#2, r0h
	mov.b	#1, r0l			; op 1 = read_byte
	jsr	@bb_tone_io:24
	mov.w	@er7+, r2
	and.b	#3, r2l
	beq	.Lus_mask:8
.Lus_sh:
	shlr.b	#2, r0l
	dec.b	r2l
	bne	.Lus_sh:8
.Lus_mask:
	and.b	#3, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_find_band_idx: er0 = freq_hz -> r0l = band index (0..10), or 0xff.
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_wspr_find_band_idx:
	mov.l	#wspr_band_table, er2
	sub.b	r1l, r1l		; idx = 0
.Lfbi_loop:
	mov.l	@er2+, er3		; low_hz
	cmp.l	er3, er0
	blo	.Lfbi_skip:8
	mov.l	@er2+, er3		; high_hz
	cmp.l	er3, er0
	bhi	.Lfbi_skip2:8
	mov.b	r1l, r0l
	rts
.Lfbi_skip:
	adds	#4, er2
.Lfbi_skip2:
	adds	#4, er2
	inc.b	r1l
	cmp.b	#11, r1l
	blo	.Lfbi_loop:8
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_band_center_hz: r0l = band index (0..10) -> er0 = WSPR center Hz (or 0).
; Preserves er4-er6. Clobbers er0.
; ---------------------------------------------------------------------------
_wspr_band_center_hz:
	cmp.b	#11, r0l
	bhs	.Lbch_bad:8
	mov.b	#12, r0h
	mulxu.b	r0h, r0			; r0 = idx * 12
	sub.w	e0, e0
	add.l	#wspr_band_table+8, er0
	mov.l	@er0, er0
	rts
.Lbch_bad:
	sub.l	er0, er0
	rts

; ---------------------------------------------------------------------------
; _wspr_find_band: er0 = freq_hz -> er0 = standard WSPR TX center Hz (or 0).
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_wspr_find_band:
	bsr	_wspr_find_band_idx:16
	cmp.b	#11, r0l
	bhs	.Lfb_zero:8
	bra	_wspr_band_center_hz:8
.Lfb_zero:
	sub.l	er0, er0
	rts

; ---------------------------------------------------------------------------
; _wspr_band_bit: r0l = band index (0..10) -> r0 = (1 << r0l), or 0 if >= 11.
; Preserves er1-er6. Clobbers er0.
; ---------------------------------------------------------------------------
_wspr_band_bit:
	cmp.b	#11, r0l
	bhs	.Lbb_zero:8
	mov.w	#1, e0
	mov.b	r0l, r0l
	beq	.Lbb_done:8
.Lbb_sh:
	shll.w	e0
	dec.b	r0l
	bne	.Lbb_sh:8
.Lbb_done:
	mov.w	e0, r0
	rts
.Lbb_zero:
	sub.w	r0, r0
	rts

; ---------------------------------------------------------------------------
; _wspr_lfsr_next: delegates to beacon-bus shared 16-bit Galois LFSR -> r0.
; Preserves er1-er6.
; ---------------------------------------------------------------------------
_wspr_lfsr_next:
	jmp	@bb_lfsr_next:24

; ---------------------------------------------------------------------------
; _wspr_popcount11: r0 = 11-bit mask -> r0l = count of set bits (0..11).
; Preserves er2-er6. Clobbers r0, r1.
; ---------------------------------------------------------------------------
_wspr_popcount11:
	and.w	#0x07ff, r0
	sub.b	r1l, r1l
	mov.b	#11, r1h
.Lpc_loop:
	shlr.w	r0
	bcc	.Lpc_next:8
	inc.b	r1l
.Lpc_next:
	dec.b	r1h
	bne	.Lpc_loop:8
	mov.b	r1l, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_select_next_band:
;   Input: r0 = 11-bit mask, r1l = cur_band (0..10 or 0xff), r1h = rand (0/1)
;   Output: r0l = next band index (0..10) or 0xff if mask empty.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_wspr_select_next_band:
	and.w	#0x07ff, r0
	beq	.Lsnb_none:16
	mov.w	r0, r2			; r2 = mask
	mov.b	r1h, r1h
	bne	.Lsnb_rand:8

	; Sequential ascending from (cur_band + 1) % 11 (or 0 if cur_band >= 11)
	mov.b	r1l, r3l
	cmp.b	#11, r3l
	blo	.Lsnb_seq_inc:8
	sub.b	r3l, r3l
	bra	.Lsnb_seq_go:8
.Lsnb_seq_inc:
	inc.b	r3l
	cmp.b	#11, r3l
	blo	.Lsnb_seq_go:8
	sub.b	r3l, r3l
.Lsnb_seq_go:
	mov.b	#11, r3h
.Lsnb_seq_loop:
	mov.b	r3l, r0l
	bsr	_wspr_band_bit:16
	and.w	r2, r0
	bne	.Lsnb_seq_hit:8
	inc.b	r3l
	cmp.b	#11, r3l
	blo	.Lsnb_seq_nxt:8
	sub.b	r3l, r3l
.Lsnb_seq_nxt:
	dec.b	r3h
	bne	.Lsnb_seq_loop:8
.Lsnb_none:
	mov.b	#0xff, r0l
	rts
.Lsnb_seq_hit:
	mov.b	r3l, r0l
	rts

.Lsnb_rand:
	; Exclude cur_band when popcount(mask) >= 2 to prevent back-to-back repeat
	mov.w	r2, r0
	mov.w	r1, @-er7		; save cur_band in r1l
	bsr	_wspr_popcount11:16	; r0l = popcount(r2)
	mov.w	@er7+, r1
	cmp.b	#2, r0l
	blo	.Lsnb_cand_ok:8
	cmp.b	#11, r1l
	bhs	.Lsnb_cand_ok:8
	mov.b	r1l, r0l
	bsr	_wspr_band_bit:16
	not.w	r0
	and.w	r0, r2			; cand = mask & ~(1 << cur_band)
.Lsnb_cand_ok:
	mov.w	r2, r0
	bsr	_wspr_popcount11:16	; r0l = pop_c (1..11)
	mov.b	r0l, r3h		; save pop_c
	bsr	_wspr_lfsr_next:16	; r0 = u16 PRNG
	sub.w	e0, e0
	sub.w	r1, r1
	mov.b	r3h, r1l
	divxu.w	r1, er0			; e0 = lfsr % pop_c (0..pop_c-1)
	mov.w	e0, r0			; r0l = pick index
	sub.b	r3l, r3l		; band = 0..10
.Lsnb_rloop:
	shlr.w	r2
	bcc	.Lsnb_rnxt:8
	mov.b	r0l, r0l
	beq	.Lsnb_rhit:8
	dec.b	r0l
.Lsnb_rnxt:
	inc.b	r3l
	cmp.b	#11, r3l
	blo	.Lsnb_rloop:8
	bra	.Lsnb_none:8
.Lsnb_rhit:
	mov.b	r3l, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_pick_offset_hz: resolves Menu 19-22 offset (-80..+80 Hz) into er0.
;   When cfg_freq == 9 (RANDOM), draws a fresh LFSR slot (0..8).
;   Preserves er4-er6. Clobbers er0-er2.
; ---------------------------------------------------------------------------
_wspr_pick_offset_hz:
	sub.l	er1, er1
	mov.b	@wspr_ram+WSPR_OFF_CFG_FREQ:24, r1l
	cmp.b	#9, r1l
	beq	.Lpoh_rand:8
	cmp.b	#8, r1l
	bls	.Lpoh_lut:8
	mov.b	#4, r1l
	bra	.Lpoh_lut:8
.Lpoh_rand:
	bsr	_wspr_lfsr_next:16	; r0 = u16 PRNG
	sub.w	e0, e0
	mov.w	#9, r2
	divxu.w	r2, er0			; e0 = lfsr % 9 (0..8)
	sub.l	er1, er1
	mov.w	e0, r1
.Lpoh_lut:
	add.l	#wspr_freq_offsets, er1
	mov.b	@er1, r0l
	exts.w	r0
	exts.l	er0
	rts

; ---------------------------------------------------------------------------
; Read-only protocol tables (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

wspr_sync_packed:
	.byte	0x03, 0x71, 0xa4, 0x07, 0xa4, 0x40, 0xb3, 0x58
	.byte	0x58, 0x95, 0x34, 0x56, 0x04, 0xc9, 0xcd, 0xe2
	.byte	0xa0, 0x0c, 0x58, 0x63, 0x00, 0x00

; AD9834 DDS2 LSB magnitudes subtracted from DDS2_BASE at 34.5 MHz clock
; (0.1285225 Hz/LSB); high-side 1st TX mixer inverts 1st IF so lowering DDS2
; raises transmitted RF by +0 / +1.414 / +2.956 / +4.370 Hz:
wspr_tone_deltas:
	.byte	0, 11, 23, 34

; Duty-cycle slot periods (1 TX every N even-minute slots): 20/25/33/50/100/10%
wspr_duty_periods:
	.byte	5, 4, 3, 2, 1, 10

; Signed Hz offsets around +1500 Hz center (Menu 19-22: 0..8; 9 = RANDOM)
wspr_freq_offsets:
	.byte	-80, -60, -40, -20, 0, 20, 40, 60, 80, 0

	.align 2
; Menu 19-24 band-hop preset bitmasks (bits 0..10 = 160m..6m)
wspr_preset_masks:
	.word	0x0000			; 0: CURRENT (single-band)
	.word	0x02a8			; 1: 40-10 EFHW (40,20,15,10m)
	.word	0x03f8			; 2: 40-10 ALL  (40,30,20,17,15,12,10m)
	.word	0x02aa			; 3: 80-10 EFHW (80,40,20,15,10m)
	.word	0x03fa			; 4: 80-10 ALL  (80,40,30,20,17,15,12,10m)
	.word	0x03e0			; 5: DAY HF     (20,17,15,12,10m)
	.word	0x003a			; 6: NIGHT HF   (80,40,30,20m)
	.word	0x02a8			; 7: CUSTOM     (placeholder; uses cfg_mask)

; 4-byte band tags for notices and editors ("160M", "80M ", ..., "6M  ")
wspr_band_tags:
	.ascii	"160M80M 60M 40M 30M 20M 17M 15M 12M 10M 6M  "

	.align 2
; 11 bands: [low_hz, high_hz, tx_center_hz] (USB dial + 1500 Hz)
wspr_band_table:
	.long	 1800000,  2000000,  1838100	; 0: 160m
	.long	 3500000,  4000000,  3570100	; 1: 80m
	.long	 5250000,  5410000,  5366200	; 2: 60m (WRC-15 / US 5.3647 MHz USB)
	.long	 7000000,  7300000,  7040100	; 3: 40m
	.long	10100000, 10150000, 10140200	; 4: 30m
	.long	14000000, 14350000, 14097100	; 5: 20m
	.long	18068000, 18168000, 18106100	; 6: 17m
	.long	21000000, 21450000, 21096100	; 7: 15m
	.long	24890000, 24990000, 24926100	; 8: 12m
	.long	28000000, 29700000, 28126100	; 9: 10m
	.long	50000000, 54000000, 50294500	; 10: 6m
