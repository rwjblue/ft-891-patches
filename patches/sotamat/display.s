; Beacon Bus slot 1 display handler (0x59014) for SOTAmāt FT8 cockpit & dialogs.
; Uses beacon-bus shared 0x20 operating-frame display helpers.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_display

	.equ SUB_TEXT_LINE,  42
	.equ LEFT_BADGES,    57
	.equ TOAST_LINE1,    125
	.equ TOAST_LINE2,    139

.Lset_badge:
	mov.b	r2h, @er3+
	mov.b	#3, r2l
	jmp	@bb_disp_copy:24

; ---------------------------------------------------------------------------
; _smat_display (beacon-bus display_slots[1], 0x59014)
;   Input: er1 = 0x20 frame base. Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_smat_display:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r0
	cmp.w	#SMAT_RAM_MAGIC, r0
	bne	.Ld_ret_fast:8

	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Ld_active:8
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
	mov.b	#0xc0, r2h
	mov.l	#.Llbl_smt, er0
	bsr	.Lset_badge:8

	; L1: State badge ([TX] / [TUN] / SET / RDY / [SYN])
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
	jsr	@bb_utc_get:24
	mov.b	r0l, r0l
	beq	.Lb_syn:8
	mov.b	#0x80, r2h
	mov.l	#.Llbl_rdy, er0
	bra	.Lb_l1_go:8
.Lb_syn:
	mov.b	#0xc0, r2h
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
	mov.b	#0xe0, r2h
	mov.l	#.Llbl_tx, er0
.Lb_l1_go:
	bsr	.Lset_badge:16

	; L2: Power ("5W " or "10W")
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

	; L3: Bursts ("1/3" while spotting, else "3X ")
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

	; L4: Band (80M..6M, or [OOB])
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

	; --- 2. Bottom 4 softkeys (via 24-byte tables + bb_disp_set_sk24) ---
	mov.l	er5, er1
	cmp.b	#SMAT_ST_ARMED, r4l
	bne	.Lsk_tx:8
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	beq	.Lsk_live:8
	cmp.b	#SMAT_UI_SET_MENU, r0l
	beq	.Lsk_set:8
	cmp.b	#SMAT_UI_EDIT_CALL, r0l
	beq	.Lsk_call:8
	cmp.b	#SMAT_UI_EDIT_CODE, r0l
	beq	.Lsk_code:8
	mov.l	#.Lsk_tbl_time, er0
	bra	.Lsk_go:8
.Lsk_live:
	jsr	@bb_utc_get:24
	mov.b	r0l, r0l
	beq	.Lsk_unsync:8
	mov.l	#.Lsk_tbl_go, er0
	bra	.Lsk_go:8
.Lsk_unsync:
	mov.l	#.Lsk_tbl_s15, er0
	bra	.Lsk_go:8
.Lsk_set:
	mov.l	#.Lsk_tbl_set, er0
	bra	.Lsk_go:8
.Lsk_call:
	mov.l	#.Lsk_tbl_call, er0
	bra	.Lsk_go:8
.Lsk_code:
	mov.l	#.Lsk_tbl_code, er0
	bra	.Lsk_go:8
.Lsk_tx:
	mov.l	#.Lsk_tbl_tx, er0
.Lsk_go:
	mov.l	er5, er1
	jsr	@bb_disp_set_sk24:24

	; --- 3. Body: UI Dialogs / Notice Toasts / Page 4 Telemetry ---
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r0l
	bne	.Ld_ui_dlg:16
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	beq	.Ld_page4:8
	bsr	.Ldraw_notice:16

.Ld_page4:
	mov.l	er5, er1
	mov.b	#1, r0l			; enable sub-text + CW_LINE_FLAG
	jsr	@bb_disp_enable_sub:24
	mov.l	er5, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#15, r2l
	jsr	@bb_disp_spaces:24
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

	mov.b	@smat_ram+SMAT_OFF_SPOT_ACTIVE:24, r0l
	beq	.Lp4_msg:8
	mov.l	#.Lp4_spot_in, er0
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	jsr	@smat_secs_to_slot:24
	jsr	@bb_disp_fmt2:24
	bra	.Ld_done:16

.Lp4_msg:
	mov.b	@smat_ram+SMAT_OFF_MSG_VALID:24, r0l
	beq	.Lp4_need:8
	mov.l	#smat_ram+SMAT_OFF_MSG13, er0
	mov.b	#13, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16
.Lp4_need:
	mov.l	#.Lp4_need_id, er0
	mov.b	#14, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16

.Lp4_tx:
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
	mov.b	r0l, @er3+
	mov.b	#0, r0l			; bb_sym_io get -> r0l = sym_idx
	jsr	@bb_sym_io:24
	jsr	@bb_disp_fmt2:24
	mov.b	#'/', r0l
	mov.b	r0l, @er3+
	mov.b	#'7', r0l
	mov.b	r0l, @er3+
	mov.b	#'9', r0l
	mov.b	r0l, @er3+
	bra	.Ld_done:16

.Lp4_tun:
	mov.l	#.Lp4_tuning, er0
	mov.b	#7, r2l
	jsr	@bb_disp_copy:24
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#smat_band_names, er0
	mov.b	#3, r2l
	jsr	@bb_disp_copy:24
	sub.b	r0l, r0l		; bb_tune_info -> r0h = last_swr
	jsr	@bb_tune_info:24
	cmp.b	#0xff, r0h
	beq	.Ld_done:16
	mov.b	#' ', r2l
	mov.b	r2l, @er3+
	mov.b	r0h, r0l
	jsr	@bb_disp_fmt_swr:24
	bra	.Ld_done:16

; --- Modal Dialog Renderers ---
.Ld_ui_dlg:
	mov.l	er5, er1
	cmp.b	#SMAT_UI_SET_MENU, r0l
	beq	.Ldlg_set:16
	cmp.b	#SMAT_UI_EDIT_CALL, r0l
	beq	.Ldlg_call:8
	cmp.b	#SMAT_UI_EDIT_CODE, r0l
	beq	.Ldlg_code:8
	; UI_EDIT_TIME: shared Line 1 "UTC HH:MM:SS  ", custom Line 2 "NEXT SLOT XXS"
	sub.l	#16, er7
	mov.l	#.Ldl_slot, er0
	mov.l	er7, er3
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	jsr	@smat_secs_to_slot:24
	jsr	@bb_disp_fmt2:24
	mov.b	#'S', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3
	mov.l	er5, er1
	mov.l	er7, er0
	jsr	@bb_disp_edit_time:24
	add.l	#16, er7
	bra	.Ld_done:16

.Ldlg_call:
	mov.l	#.Ldl_call, er0
	mov.b	#0, r2l
	mov.b	#6, r2h
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r3l
	jsr	@bb_disp_edit_caret:24
	bra	.Ld_done:16

.Ldlg_code:
	mov.l	#.Ldl_code, er0
	mov.b	#0, r2l
	mov.b	#4, r2h
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r3l
	jsr	@bb_disp_edit_caret:24
	bra	.Ld_done:16

.Ldlg_set:
	jsr	@bb_disp_open_dlg:24
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ldl_set_hdr, er0
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r6l
	mov.b	r6l, r0l
	add.b	#'1', r0l
	mov.b	r0l, @er3+
	mov.l	#.Ldl_of7, er0
	mov.b	#3, r2l
	jsr	@bb_disp_copy:24
	mov.b	r6l, r0l
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lset_names, er0
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24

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
	mov.l	#.Lds_clk_val, er0
	mov.b	#14, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16
.Lds_call:
	mov.l	#smat_ram+SMAT_OFF_CALL, er0
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16
.Lds_fav:
	mov.l	#.Lds_fav_lbl, er0
	mov.b	#5, r2l
	jsr	@bb_disp_copy:24
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	and.b	#3, r0l
	add.b	#'1', r0l
	mov.b	r0l, @er3+
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er0
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16
.Lds_rpts:
	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	mov.l	#.Lds_rpts_tbl, er2
	bra	.Lds_lut10:8
.Lds_pwr:
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lds_pwr_tbl, er0
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16
.Lds_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	mov.l	#.Lds_freq_tbl, er2
	bra	.Lds_lut10:8
.Lds_tune:
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	mov.l	#.Lds_tune_tbl, er2
.Lds_lut10:
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	er2, er0
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	bra	.Ld_done:16

; --- Notice Toast Renderer ---
.Ldraw_notice:
	mov.l	er5, er1
	jsr	@bb_disp_open_dlg:24
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	cmp.b	#SMAT_N_SENT, r0l
	beq	.Ldn_sent:8
	cmp.b	#SMAT_N_TUNE_OK, r0l
	beq	.Ldn_tun_ok:8
	cmp.b	#SMAT_N_TUNE_BAD, r0l
	beq	.Ldn_tun_bad:8
	cmp.b	#14, r0l
	bhi	.Ldn_ret:8
	dec.b	r0l
	mov.b	#28, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#.Lnotice_tbl, er0
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#28, r2l
	jmp	@bb_disp_copy:24
.Ldn_ret:
	rts

.Ldn_sent:
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.l	#.Ln_sent_l1, er0
	mov.b	#14, r2l
	jsr	@bb_disp_copy:24
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#smat_ram+SMAT_OFF_MSG13, er0
	mov.b	#13, r2l
	jmp	@bb_disp_copy:24

.Ldn_tun_ok:
	bsr	.Ldn_tun_hdr:8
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
	jmp	@bb_disp_copy:24

.Ldn_tun_bad:
	bsr	.Ldn_tun_hdr:8
	mov.b	#'!', r0l
	mov.b	r0l, @er3+
	mov.l	er5, er3
	add.l	#TOAST_LINE2, er3
	mov.l	#.Ln_tun_bad2, er0
	mov.b	#14, r2l
	jmp	@bb_disp_copy:24

.Ldn_tun_hdr:
	mov.l	er5, er3
	add.l	#TOAST_LINE1, er3
	mov.b	@smat_ram+SMAT_OFF_SAVED_BAND:24, r0l
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#smat_band_names, er0
	mov.b	#3, r2l
	jsr	@bb_disp_copy:24
	mov.l	#.Ln_swr_sp, er0
	mov.b	#5, r2l
	jsr	@bb_disp_copy:24
	sub.b	r0l, r0l
	jsr	@bb_tune_info:24
	mov.b	r0h, r0l
	jmp	@bb_disp_fmt_swr:24

.Ld_done:
	ldm.l	@er7+, er4-er6
	rts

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

.Lsk_tbl_s15:
	.byte	0x83, ':', '1', '5', ' ', ' '
	.byte	0x03, 'M', 'S', 'G', ' ', ' '
	.byte	0x03, 'S', 'E', 'T', ' ', ' '
	.byte	0x83, 'O', 'F', 'F', ' ', ' '
.Lsk_tbl_go:
	.byte	0x83, 'G', 'O', '!', ' ', ' '
	.byte	0x03, 'M', 'S', 'G', ' ', ' '
	.byte	0x03, 'S', 'E', 'T', ' ', ' '
	.byte	0x83, 'O', 'F', 'F', ' ', ' '
.Lsk_tbl_set:
	.byte	0x03, 'P', 'R', 'V', ' ', ' '
	.byte	0x03, 'N', 'X', 'T', ' ', ' '
	.byte	0x83, 'S', 'E', 'L', ' ', ' '
	.byte	0x03, 'E', 'S', 'C', ' ', ' '
.Lsk_tbl_call:
	.byte	0x01, '<', ' ', ' ', ' ', ' '
	.byte	0x01, '>', ' ', ' ', ' ', ' '
	.byte	0x83, 'S', 'A', 'V', ' ', ' '
	.byte	0x03, 'E', 'S', 'C', ' ', ' '
.Lsk_tbl_code:
	.byte	0x03, 'F', 'A', 'V', ' ', ' '
	.byte	0x01, '>', ' ', ' ', ' ', ' '
	.byte	0x83, 'S', 'A', 'V', ' ', ' '
	.byte	0x03, 'E', 'S', 'C', ' ', ' '
.Lsk_tbl_time:
	.byte	0x03, '-', '1', 'S', ' ', ' '
	.byte	0x03, '+', '1', 'S', ' ', ' '
	.byte	0x83, ':', '1', '5', ' ', ' '
	.byte	0x03, 'E', 'S', 'C', ' ', ' '
.Lsk_tbl_tx:
	.byte	0x00, 0, 0, 0, 0, 0
	.byte	0x00, 0, 0, 0, 0, 0
	.byte	0x00, 0, 0, 0, 0, 0
	.byte	0x83, 'O', 'F', 'F', ' ', ' '

.Lp4_spot_in:	.ascii	"SPOT IN 0:"
.Lp4_need_id:	.ascii	"SET CALL+CODE "
.Lp4_tuning:	.ascii	"TUNING "
.Ldl_call:	.ascii	"CALL: "
.Ldl_code:	.ascii	"CODE: "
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
