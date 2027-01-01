; Display Bus 0.8+ extended slot 0 (0x58E20): full-screen MAIN-only SOTAmāt
; FT8 cockpit, 4-char Suffix editor, Callsign editor, [SET] menu, and status.
; Original clean-room H8SX assembly (MIT).
;
; ER1 points 1 byte before the 0x20 PANEL payload (payload offset k = @(k+1, er1)):
;   OP_FLAGS        = +8    (bit 0=2-line center toast, bit 3=lower pos)
;   METER_MODE      = +13   (payload[12]: 0x00=NONE blanks meter behind dialog)
;   SUB_FREQ_FLAGS  = +37   (bit 0=15-char op_sub_text_line)
;   SUB_TEXT_LINE   = +42   (15 ASCII bytes)
;   LEFT_BADGES     = +57   (5 x 4 B: [flags, c0, c1, c2])
;   SOFTKEYS        = +101  (4 x 6 B: [attr, c0..c4])
;   TOAST_LINE1     = +125  (14 ASCII bytes)
;   TOAST_LINE2     = +139  (14 ASCII bytes)
;   CW_LINE_FLAG    = +173  (payload byte 172 bit 0: active Page-4 line on TX)
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_display

	.equ OP_FLAGS,       8
	.equ METER_MODE,     13
	.equ SUB_FREQ_FLAGS, 37
	.equ SUB_TEXT_LINE,  42
	.equ LEFT_BADGES,    57
	.equ SOFTKEYS,       101
	.equ TOAST_LINE1,    125
	.equ TOAST_LINE2,    139
	.equ CW_LINE_FLAG,   173

; Copy r2l bytes from @er0+ to @er3+. Clobbers er0, er3, r2.
.Lcp_n:
	mov.b	@er0+, r2h
	mov.b	r2h, @er3+
	dec.b	r2l
	bne	.Lcp_n:8
	rts

; Fill r2l spaces at @er3+. Clobbers r0l, r2l.
.Lsp_n:
	mov.b	#' ', r0l
.Lsp_lp:
	mov.b	r0l, @er3+
	dec.b	r2l
	bne	.Lsp_lp:8
	rts

; Format u8 (0..99) in r0l as 2 ASCII digits at @er3+. Clobbers r0, r2l.
.Lfmt2:
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	r0h, @er3+
	rts

; Write 1 left badge at er3: r2h=flags (0x80=3ch, 0xa0=2ch, 0xc0=inv3, 0xe0=inv2), er0->3 chars
.Lset_badge:
	mov.b	r2h, @er3+
	mov.b	#3, r2l
	bra	.Lcp_n:8

; Write 1 softkey at er3: r2h=attr (bit7=inv, low nibble=len 1..3; 0=hidden), er0->5 chars
.Lset_sk:
	mov.b	r2h, @er3+
	mov.b	#5, r2l
	bra	.Lcp_n:8

; Open lower 2x14 dialog box (blanks meter so nothing clips!)
.Lopen_dlg:
	mov.b	@(OP_FLAGS:16, er1), r0l
	or.b	#0x09, r0l		; bit 0 = toast on, bit 3 = lower position
	mov.b	r0l, @(OP_FLAGS:16, er1)
	sub.b	r0l, r0l
	mov.b	r0l, @(METER_MODE:16, er1)
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#28, r2l
	bra	.Lsp_n:8

; ---------------------------------------------------------------------------
; _smat_display (Display Bus 0.8+ extended slot 0, 0x58E20)
;   Preserves er4-er6 and SP. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_smat_display:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r0
	cmp.w	#SMAT_RAM_MAGIC, r0
	bne	.Ld_ret_fast:8

	; Yield to stock warnings/overlays
	mov.b	@(OP_FLAGS:16, er1), r0l
	and.b	#0x67, r0l
	bne	.Ld_ret_fast:8

	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Ld_active:8
	; Idle: only draw active toast notice (e.g. SPOT SENT!)
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	beq	.Ld_ret_fast:8
	stm.l	er4-er6, @-er7
	mov.l	er1, er5
	bsr	.Ldraw_notice:16
	ldm.l	@er7+, er4-er6
.Ld_ret_fast:
	rts

.Ld_active:
	stm.l	er4-er6, @-er7
	mov.l	er1, er5

	; --- 1. Left column badges (L0..L4) ---
	mov.l	er5, er3
	add.l	#LEFT_BADGES, er3
	; L0: inverted 3-char [SMT]
	mov.b	#0xc0, r2h
	mov.l	#.Llbl_smt, er0
	bsr	.Lset_badge:16

	; L1: State badge ([TX] inv2 / [TUN] inv3 / SET / RDY / [SYN] inv3)
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r4l
	cmp.b	#SMAT_ST_TX_WAIT, r4l
	beq	.Lb_tx:8
	cmp.b	#SMAT_ST_TX_MOD, r4l
	beq	.Lb_tx:8
	cmp.b	#SMAT_ST_TX_DRAIN, r4l
	beq	.Lb_tx:8
	cmp.b	#SMAT_ST_TUNING, r4l
	beq	.Lb_tun:8
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	bne	.Lb_set:8
	mov.b	@smat_ram+SMAT_OFF_SYNCED:24, r0l
	beq	.Lb_syn:8
	mov.b	#0x80, r2h
	mov.l	#.Llbl_rdy, er0
	bra	.Lb_l1_go:8
.Lb_syn:
	mov.b	#0xc0, r2h		; inverted [SYN] prompts operator to sync :15
	mov.l	#.Llbl_syn, er0
	bra	.Lb_l1_go:8
.Lb_set:
	mov.b	#0x80, r2h
	mov.l	#.Llbl_set, er0
	bra	.Lb_l1_go:8
.Lb_tun:
	mov.b	#0xc0, r2h
	mov.l	#.Llbl_tun, er0
	bra	.Lb_l1_go:8
.Lb_tx:
	mov.b	#0xe0, r2h		; inverted 2-char centered [TX]
	mov.l	#.Llbl_tx, er0
.Lb_l1_go:
	bsr	.Lset_badge:16

	; L2: Power ("5W " centered 2-char, or "10W" 3-char)
	mov.b	@smat_ram+SMAT_OFF_EFF_PWR:24, r0l
	cmp.b	#10, r0l
	bhs	.Lb_10w:8
	mov.b	#0xa0, r2h
	mov.l	#.Llbl_5w, er0
	bra	.Lb_l2_go:8
.Lb_10w:
	mov.b	#0x80, r2h
	mov.l	#.Llbl_10w, er0
.Lb_l2_go:
	bsr	.Lset_badge:16

	; L3: Bursts ("1/3" 3-char while spotting, else "3X " centered 2-char)
	mov.b	@smat_ram+SMAT_OFF_SPOT_ACTIVE:24, r0l
	bne	.Lb_frac:8
	mov.b	#0xa0, r2h
	mov.b	r2h, @er3+
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'X', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	bra	.Lb_l4:8
.Lb_frac:
	mov.b	#0x80, r2h
	mov.b	r2h, @er3+
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	inc.b	r0l
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r1l
	cmp.b	r1l, r0l
	bls	.Lb_fr_ok:8
	mov.b	r1l, r0l
.Lb_fr_ok:
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'/', r0l
	mov.b	r0l, @er3+
	mov.b	r1l, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+

	; L4: Band (80M..6M, inverted [OOB] if illegal!)
.Lb_l4:
	mov.b	@smat_ram+SMAT_OFF_BAND_LEGAL:24, r0l
	beq	.Lb_oob:8
	mov.b	#0x80, r2h
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#smat_band_names, er0
	bra	.Lb_l4_go:8
.Lb_oob:
	mov.b	#0xc0, r2h
	mov.l	#.Llbl_oob, er0
.Lb_l4_go:
	bsr	.Lset_badge:16

	; --- 2. Bottom 4 softkeys (bit 7 = inverted, low nibble = len 1..3) ---
	mov.l	er5, er3
	add.l	#SOFTKEYS, er3
	cmp.b	#SMAT_ST_ARMED, r4l
	bne	.Lsk_tx_only:16

	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	beq	.Lsk_live:16
	cmp.b	#SMAT_UI_SET_MENU, r0l
	beq	.Lsk_set:16
	cmp.b	#SMAT_UI_EDIT_CALL, r0l
	beq	.Lsk_call:16
	cmp.b	#SMAT_UI_EDIT_CODE, r0l
	beq	.Lsk_code:16
	; UI_EDIT_TIME: -1S / +1S / [:15] / ESC
	mov.b	#0x03, r2h
	mov.l	#.Lsk_m1s, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_p1s, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_s15, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_esc, er0
	bsr	.Lset_sk:16
	bra	.Ld_body:16

.Lsk_live:
	mov.b	@smat_ram+SMAT_OFF_SYNCED:24, r0l
	bne	.Lsk_lv_go:8
	mov.b	#0x83, r2h		; inverted [:15]
	mov.l	#.Lsk_s15, er0
	bra	.Lsk_lv_a:8
.Lsk_lv_go:
	mov.b	#0x83, r2h		; inverted [GO!]
	mov.l	#.Lsk_go, er0
.Lsk_lv_a:
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_code_l, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_set_l, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_off, er0
	bsr	.Lset_sk:16
	bra	.Ld_body:16

.Lsk_set:
	mov.b	#0x03, r2h
	mov.l	#.Lsk_prv, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_nxt, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_sel, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_esc, er0
	bsr	.Lset_sk:16
	bra	.Ld_body:16

.Lsk_call:
	mov.b	#0x01, r2h
	mov.l	#.Lsk_lt, er0
	bsr	.Lset_sk:16
	mov.b	#0x01, r2h
	mov.l	#.Lsk_gt, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_sav, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_esc, er0
	bsr	.Lset_sk:16
	bra	.Ld_body:16

.Lsk_code:
	mov.b	#0x03, r2h
	mov.l	#.Lsk_fav, er0
	bsr	.Lset_sk:16
	mov.b	#0x01, r2h
	mov.l	#.Lsk_gt, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_sav, er0
	bsr	.Lset_sk:16
	mov.b	#0x03, r2h
	mov.l	#.Lsk_esc, er0
	bsr	.Lset_sk:16
	bra	.Ld_body:16

.Lsk_tx_only:
	; Blank A/B/C; leave only inverted [OFF] armed during TX/TUNING
	mov.b	#0x00, r2h
	mov.l	#.Lsk_blank, er0
	bsr	.Lset_sk:16
	mov.b	#0x00, r2h
	mov.l	#.Lsk_blank, er0
	bsr	.Lset_sk:16
	mov.b	#0x00, r2h
	mov.l	#.Lsk_blank, er0
	bsr	.Lset_sk:16
	mov.b	#0x83, r2h
	mov.l	#.Lsk_off, er0
	bsr	.Lset_sk:16

; --- 3. Page 4 telemetry & Modal Dialogs / Notice Toasts ---
.Ld_body:
	mov.l	er5, er1
	; If a toast notice is active while LIVE, show it cleanly
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	bne	.Ld_ui_dlg:16
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	beq	.Ld_page4:8
	bsr	.Ldraw_notice:16
	bra	.Ld_page4:8

.Ld_ui_dlg:
	bsr	.Lopen_dlg:16
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	cmp.b	#SMAT_UI_SET_MENU, r0l
	beq	.Ldlg_set:16
	cmp.b	#SMAT_UI_EDIT_CALL, r0l
	beq	.Ldlg_call:16
	cmp.b	#SMAT_UI_EDIT_CODE, r0l
	beq	.Ldlg_code:16
	bra	.Ldlg_time:16

; --- Page 4 (15-char sub-text line) ---
.Ld_page4:
	mov.b	@(SUB_FREQ_FLAGS:16, er5), r0l
	or.b	#0x01, r0l
	mov.b	r0l, @(SUB_FREQ_FLAGS:16, er5)
	mov.b	@(CW_LINE_FLAG:16, er5), r0l
	or.b	#0x01, r0l
	mov.b	r0l, @(CW_LINE_FLAG:16, er5)
	mov.l	er5, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#15, r2l
	bsr	.Lsp_n:16
	mov.l	er5, er3
	add.l	#SUB_TEXT_LINE, er3

	cmp.b	#SMAT_ST_TUNING, r4l
	beq	.Lp4_tun:16
	cmp.b	#SMAT_ST_TX_WAIT, r4l
	beq	.Lp4_tx:16
	cmp.b	#SMAT_ST_TX_MOD, r4l
	beq	.Lp4_tx:16
	cmp.b	#SMAT_ST_TX_DRAIN, r4l
	beq	.Lp4_tx:16

	; ARMED: if SPOT_ACTIVE -> "SPOT IN 0:XX", else show formatted FT8 MSG13!
	mov.b	@smat_ram+SMAT_OFF_SPOT_ACTIVE:24, r0l
	beq	.Lp4_msg:8
	mov.l	#.Lp4_spot_in, er0
	mov.b	#10, r2l
	bsr	.Lcp_n:16
	jsr	@smat_secs_to_slot:24
	bsr	.Lfmt2:16
	bra	.Ld_done:16

.Lp4_msg:
	mov.b	@smat_ram+SMAT_OFF_MSG_VALID:24, r0l
	beq	.Lp4_set_prompt:8
	mov.l	#smat_ram+SMAT_OFF_MSG13, er0
	mov.b	#13, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lp4_set_prompt:
	mov.l	#.Lp4_need_id, er0
	mov.b	#14, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16

.Lp4_tx:
	; "TX 1/3  42/79  "
	mov.b	#'T', r0l
	mov.b	r0l, @er3+
	mov.b	#'X', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	inc.b	r0l
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r1l
	cmp.b	r1l, r0l
	bls	.Lp4_tx_ok:8
	mov.b	r1l, r0l
.Lp4_tx_ok:
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'/', r0l
	mov.b	r0l, @er3+
	mov.b	r1l, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_SYM_IDX:24, r0l
	bsr	.Lfmt2:16
	mov.b	#'/', r0l
	mov.b	r0l, @er3+
	mov.b	#'7', r0l
	mov.b	r0l, @er3+
	mov.b	#'9', r0l
	mov.b	r0l, @er3+
	bra	.Ld_done:16

.Lp4_tun:
	; "TUNING 20M 1.2"
	mov.l	#.Lp4_tuning, er0
	mov.b	#7, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#smat_band_names, er0
	mov.b	#3, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_LAST_SWR:24, r0l
	cmp.b	#0xff, r0l
	beq	.Ld_done:16
	mov.b	#' ', r2l
	mov.b	r2l, @er3+
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	#'.', r2l
	mov.b	r2l, @er3+
	mov.b	r0h, @er3+
	bra	.Ld_done:16

; --- Modal Dialog Renderers ---
.Ldlg_call:
	; Line 1: "CALL: N1RWJ   "   Line 2: "      ^       "
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ldl_call, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	add.b	#6, r0l
	extu.w	r0
	extu.l	er0
	add.l	er0, er3
	mov.b	#'^', r0l
	mov.b	r0l, @er3
	bra	.Ld_done:16

.Ldlg_code:
	; Line 1: "CODE: 1FDG    "   Line 2: "      ^       "
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ldl_code, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.b	#4, r2l
	bsr	.Lcp_n:16
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	add.b	#6, r0l
	extu.w	r0
	extu.l	er0
	add.l	er0, er3
	mov.b	#'^', r0l
	mov.b	r0l, @er3
	bra	.Ld_done:16

.Ldlg_time:
	; Line 1: "UTC 14:30:00  "   Line 2: "NEXT SLOT :00s"
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ldl_utc, er0
	mov.b	#4, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_UTC_H:24, r0l
	bsr	.Lfmt2:16
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_UTC_M:24, r0l
	bsr	.Lfmt2:16
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	bsr	.Lfmt2:16
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#.Ldl_slot, er0
	mov.b	#10, r2l
	bsr	.Lcp_n:16
	jsr	@smat_secs_to_slot:24
	bsr	.Lfmt2:16
	mov.b	#'S', r0l
	mov.b	r0l, @er3
	bra	.Ld_done:16

.Ldlg_set:
	; Line 1: "SET X/7: <NAME>"  Line 2: current value
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ldl_set_hdr, er0
	mov.b	#4, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r6l
	mov.b	r6l, r0l
	add.b	#'1', r0l
	mov.b	r0l, @er3+
	mov.l	#.Ldl_of7, er0
	mov.b	#3, r2l
	bsr	.Lcp_n:16
	mov.b	r6l, r0l
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lset_names, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16

	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.b	r6l, r0l
	beq	.Lds_call:16
	cmp.b	#1, r0l
	beq	.Lds_fav:16
	cmp.b	#2, r0l
	beq	.Lds_rpts:16
	cmp.b	#3, r0l
	beq	.Lds_pwr:16
	cmp.b	#4, r0l
	beq	.Lds_freq:16
	cmp.b	#5, r0l
	beq	.Lds_tune:16
	; 6: CLOCK
	mov.l	#.Lds_clk_val, er0
	mov.b	#14, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_call:
	mov.l	#smat_ram+SMAT_OFF_CALL, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_fav:
	mov.l	#.Lds_fav_lbl, er0
	mov.b	#5, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	and.b	#3, r0l
	add.b	#'1', r0l
	mov.b	r0l, @er3+
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er0
	mov.b	#4, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_rpts:
	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lds_rpts_tbl, er0
	mov.b	#10, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_pwr:
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lds_pwr_tbl, er0
	mov.b	#6, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lds_freq_tbl, er0
	mov.b	#10, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16
.Lds_tune:
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lds_tune_tbl, er0
	mov.b	#10, r2l
	bsr	.Lcp_n:16
	bra	.Ld_done:16

; --- Notice Toast Renderer (er5 = frame base) ---
.Ldraw_notice:
	mov.l	er5, er1
	bsr	.Lopen_dlg:16
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	cmp.b	#SMAT_N_SENT, r0l
	beq	.Ldn_sent:8
	cmp.b	#SMAT_N_TUNE_OK, r0l
	beq	.Ldn_tun_ok:8
	cmp.b	#SMAT_N_TUNE_BAD, r0l
	beq	.Ldn_tun_bad:8
	cmp.b	#14, r0l
	bhi	.Ldn_ret:8
	; Table lookup (28 bytes per entry, indices 1..14)
	dec.b	r0l
	mov.b	#28, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lnotice_tbl, er0
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#28, r2l
	bsr	.Lcp_n:16
.Ldn_ret:
	rts

.Ldn_sent:
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ln_sent_l1, er0
	mov.b	#14, r2l
	bsr	.Lcp_n:16
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#smat_ram+SMAT_OFF_TOAST_MSG, er0
	mov.b	#13, r2l
	bsr	.Lcp_n:16
	rts

.Ldn_tun_ok:
	bsr	.Ldn_tun_hdr:16
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	mov.b	#'O', r0l
	mov.b	r0l, @er3+
	mov.b	#'K', r0l
	mov.b	r0l, @er3+
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#.Ln_tun_ok2, er0
	mov.b	#14, r2l
	bsr	.Lcp_n:16
	rts

.Ldn_tun_bad:
	bsr	.Ldn_tun_hdr:16
	mov.b	#'!', r0l
	mov.b	r0l, @er3+
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#.Ln_tun_bad2, er0
	mov.b	#14, r2l
	bsr	.Lcp_n:16
	rts

.Ldn_tun_hdr:
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.b	@smat_ram+SMAT_OFF_SAVED_BAND:24, r0l
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#smat_band_names, er0
	mov.b	#3, r2l
	bsr	.Lcp_n:16
	mov.l	#.Ln_swr_sp, er0
	mov.b	#5, r2l
	bsr	.Lcp_n:16
	mov.b	@smat_ram+SMAT_OFF_LAST_SWR:24, r0l
	cmp.b	#0xff, r0l
	beq	.Ldth_unk:8
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	#'.', r2l
	mov.b	r2l, @er3+
	mov.b	r0h, @er3+
	rts
.Ldth_unk:
	mov.b	#'-', r0l
	mov.b	r0l, @er3+
	mov.b	#'.', r0l
	mov.b	r0l, @er3+
	mov.b	#'-', r0l
	mov.b	r0l, @er3+
	rts

.Ld_done:
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Constant strings
; ---------------------------------------------------------------------------
	.section .rodata
.Llbl_smt:	.ascii	"SMT"
.Llbl_rdy:	.ascii	"RDY"
.Llbl_syn:	.ascii	"SYN"
.Llbl_set:	.ascii	"SET"
.Llbl_tun:	.ascii	"TUN"
.Llbl_tx:	.ascii	"TX "
.Llbl_5w:	.ascii	"5W "
.Llbl_10w:	.ascii	"10W"
.Llbl_oob:	.ascii	"OOB"

.Lsk_s15:	.ascii	":15  "
.Lsk_go:	.ascii	"GO!  "
.Lsk_code_l:	.ascii	"MSG  "
.Lsk_set_l:	.ascii	"SET  "
.Lsk_off:	.ascii	"OFF  "
.Lsk_prv:	.ascii	"PRV  "
.Lsk_nxt:	.ascii	"NXT  "
.Lsk_sel:	.ascii	"SEL  "
.Lsk_esc:	.ascii	"ESC  "
.Lsk_lt:	.ascii	"<    "
.Lsk_gt:	.ascii	">    "
.Lsk_sav:	.ascii	"SAV  "
.Lsk_fav:	.ascii	"FAV  "
.Lsk_m1s:	.ascii	"-1S  "
.Lsk_p1s:	.ascii	"+1S  "
.Lsk_blank:	.byte	0, 0, 0, 0, 0

.Lp4_spot_in:	.ascii	"SPOT IN 0:"
.Lp4_need_id:	.ascii	"SET CALL+CODE "
.Lp4_tuning:	.ascii	"TUNING "
.Ldl_call:	.ascii	"CALL: "
.Ldl_code:	.ascii	"CODE: "
.Ldl_utc:	.ascii	"UTC "
.Ldl_slot:	.ascii	"NEXT SLOT "
.Ldl_set_hdr:	.ascii	"SET "
.Ldl_of7:	.ascii	"/7:"
.Lset_names:
	.ascii	"CALL  "
	.ascii	"SV FAV"
	.ascii	"BURSTS"
	.ascii	"POWER "
	.ascii	"OFFSET"
	.ascii	"TUNE  "
	.ascii	"CLOCK "
.Lds_clk_val:	.ascii	"UTC / +-1S    "
.Lds_fav_lbl:	.ascii	"SLOT "
.Lds_rpts_tbl:
	.ascii	"3 BURSTS  "
	.ascii	"2 BURSTS  "
	.ascii	"4 BURSTS  "
	.ascii	"1 BURST   "
.Lds_pwr_tbl:
	.ascii	"5W    "
	.ascii	"10W   "
.Lds_freq_tbl:
	.ascii	"RANDOM    "
	.ascii	"1000 HZ   "
	.ascii	"1500 HZ   "
	.ascii	"2000 HZ   "
	.ascii	"2500 HZ   "
.Lds_tune_tbl:
	.ascii	"OFF       "
	.ascii	"FC-50     "
	.ascii	"ATU 5W    "
	.ascii	"ATU 8W    "
	.ascii	"ATU 10W   "

.Ln_sent_l1:	.ascii	"SPOT SENT!    "
.Ln_swr_sp:	.ascii	" SWR "
.Ln_tun_ok2:	.ascii	"READY TO SPOT "
.Ln_tun_bad2:	.ascii	"CHECK ANTENNA "

; 28-byte fixed notice table for codes 1..14 (codes 2, 10, 11 handled dynamically)
.Lnotice_tbl:
	.ascii	"SMAT STOPPED  VFO RESTORED  "	; 1: STOP
	.ascii	"SPOT SENT!                  "	; 2: SENT (dynamic)
	.ascii	"SMAT HI-SWR!  TX ABORTED    "	; 3: SWR
	.ascii	"SMAT PLL ERR  TX ABORTED    "	; 4: PLL
	.ascii	"SMAT ABORTED  VFO RESTORED  "	; 5: INT
	.ascii	"NO CALL/CODE  SET IN SMAT   "	; 6: NOID
	.ascii	"BAND OOB!     PICK LEGAL BND"	; 7: OOB
	.ascii	"SYNCED :15!   SPOTTING...   "	; 8: SYNC
	.ascii	"SMAT BUSY     TX IN USE     "	; 9: BUSY
	.ascii	"TUNE OK       READY TO SPOT "	; 10: TUNE_OK (dynamic)
	.ascii	"TUNE FAIL     CHECK ANTENNA "	; 11: TUNE_BAD (dynamic)
	.ascii	"SMAT SAVED    SETTINGS OK   "	; 12: SAVED
	.ascii	"INVALID CALL! NEED 3-6 CHARS"	; 13: BAD_ID
	.ascii	"INVALID CODE! NEED 1-4 CHARS"	; 14: BAD_CODE
