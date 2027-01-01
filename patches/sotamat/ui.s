; Key Bus 1.2+ extended modal_key_ext[1] (0x58E04) and turn[5] (0x402D4).
; Implements the on-radio SOTAmāt FT8 cockpit, 4-char Suffix editor (with
; 4 FRAM favorites), Callsign editor, 7-item [SET] menu, and UTC Clock editor.
; Original clean-room H8SX assembly (MIT).
;
; Key codes:
;   0x00=MULTI, 0x02=A, 0x03=B, 0x04=CLAR, 0x05=C
; Phases:
;   0=press, 1=short_rel, 2=long_hold, 3=multi_press, 4=repeat, 5=final_rel
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_modal_key
	.global _smat_turn
	.global smat_ui_open_call
	.global smat_ui_open_code

	.equ KEY_MULTI,  0x00
	.equ KEY_A,      0x02
	.equ KEY_B,      0x03
	.equ KEY_CLAR,   0x04
	.equ KEY_C,      0x05
	.equ SET_COUNT,  7		; 0=CALL, 1=SAVE FAV, 2=BURSTS, 3=POWER, 4=OFFSET, 5=TUNE, 6=CLOCK

; ---------------------------------------------------------------------------
; Open Callsign editor (loads active CALL into EDIT_BUF[0..5])
; ---------------------------------------------------------------------------
smat_ui_open_call:
	mov.b	#SMAT_UI_EDIT_CALL, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er1
	mov.b	#6, r2l
	mov.b	#' ', r0l
.Loc_sp:
	mov.b	r0l, @er1+
	dec.b	r2l
	bne	.Loc_sp:8
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	beq	.Loc_ret:8
	mov.l	#smat_ram+SMAT_OFF_CALL, er0
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er1
	mov.b	#6, r2l
.Loc_cp:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Loc_cp:8
.Loc_ret:
	rts

; ---------------------------------------------------------------------------
; Open 4-char SOTAmāt Code/Suffix editor (loads active SUFFIX into EDIT_BUF[0..3])
; ---------------------------------------------------------------------------
smat_ui_open_code:
	mov.b	#SMAT_UI_EDIT_CODE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er1
	mov.b	#4, r2l
	mov.b	#' ', r0l
.Locd_sp:
	mov.b	r0l, @er1+
	dec.b	r2l
	bne	.Locd_sp:8
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Locd_seed:8
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er0
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er1
	mov.b	#4, r2l
.Locd_cp:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Locd_cp:8
	rts
.Locd_seed:
	; Seed first char with '0' so operator sees cursor immediately on fresh setup
	mov.b	#'0', r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_BUF:24
	rts

; ---------------------------------------------------------------------------
; _smat_modal_key (Key Bus 1.2+ extended slot 1, 0x58E04)
;   r0l = key code, r0h = phase (0..5). Return r0l = 1 consumed, 0 pass.
;   Must stay well under 2048 insns (no FT8 encode here!).
; ---------------------------------------------------------------------------
_smat_modal_key:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r1
	cmp.w	#SMAT_RAM_MAGIC, r1
	bne	.Lmk_pass:16

	; Sticky fault notice dismisses on any fresh press while idle
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r1l
	bne	.Lmk_active:8
	btst	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	beq	.Lmk_pass:16
	mov.b	r0h, r0h		; press phase only
	bne	.Lmk_pass:16
	bclr	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	sub.b	r1l, r1l
	mov.b	r1l, @smat_ram+SMAT_OFF_NOTICE_TICKS:24
	mov.b	r1l, @smat_ram+SMAT_OFF_NOTICE_CODE:24
	mov.b	#1, r0l
	rts

.Lmk_active:
	; Consume release phases of the launching key cleanly
	btst	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Lmk_chk_st:8
	mov.b	r0h, r0h
	bne	.Lmk_consume:16

.Lmk_chk_st:
	; During TX_WAIT / TX_MOD / TX_DRAIN / TUNING: any fresh press aborts immediately!
	cmp.b	#SMAT_ST_ARMED, r1l
	beq	.Lmk_armed:8
	mov.b	r0h, r0h
	bne	.Lmk_consume:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	mov.b	#1, r0l
	rts

.Lmk_armed:
	; Consume non-press phases for our modal keys (A, B, C, CLAR, MULTI)
	mov.b	r0h, r0h
	bne	.Lmk_rel_chk:8

	; Dispatch fresh press by UI_MODE
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r1l
	beq	.Lui_live_key:16
	cmp.b	#SMAT_UI_SET_MENU, r1l
	beq	.Lui_set_key:16
	cmp.b	#SMAT_UI_EDIT_CALL, r1l
	beq	.Lui_call_key:16
	cmp.b	#SMAT_UI_EDIT_CODE, r1l
	beq	.Lui_code_key:16
	cmp.b	#SMAT_UI_EDIT_TIME, r1l
	beq	.Lui_time_key:16
	bra	.Lmk_consume:16

.Lmk_rel_chk:
	cmp.b	#KEY_MULTI, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_A, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_B, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_C, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Lmk_consume:16
	; In modal sub-editors consume all keys so nothing leaks
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r1l
	bne	.Lmk_consume:16
.Lmk_pass:
	sub.b	r0l, r0l
	rts
.Lmk_consume:
	mov.b	#1, r0l
	rts

; --- UI_LIVE key handler ---
.Lui_live_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Llv_off:8
	cmp.b	#KEY_A, r0l
	beq	.Llv_go:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Llv_go:8
	cmp.b	#KEY_B, r0l
	beq	.Llv_code:8
	cmp.b	#KEY_C, r0l
	beq	.Llv_set:8
	bra	.Lmk_pass:16

.Llv_off:
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	bra	.Lmk_consume:16

.Llv_go:
	; If unsynced: tap [A]/MULTI snaps 15s UTC slot AND starts spot bursts!
	; If already synced & not spotting: starts spot bursts!
	; If already spotting: re-snaps 15s slot.
	mov.b	@smat_ram+SMAT_OFF_SYNCED:24, r0l
	bne	.Llv_already_syn:8
	jsr	@smat_sync_slot:24
	mov.b	#SMAT_N_SYNC, r0l
	jsr	@smat_set_notice:24
	jsr	@smat_begin_spot:24
	bra	.Llv_beep_ok:8
.Llv_already_syn:
	mov.b	@smat_ram+SMAT_OFF_SPOT_ACTIVE:24, r0l
	bne	.Llv_resync:8
	jsr	@smat_begin_spot:24
	mov.b	r0l, r0l
	beq	.Llv_beep_err:8
	bra	.Llv_beep_ok:8
.Llv_resync:
	jsr	@smat_sync_slot:24
	mov.b	#SMAT_N_SYNC, r0l
	jsr	@smat_set_notice:24
.Llv_beep_ok:
	stm.l	er4-er6, @-er7
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	bra	.Lmk_consume:16
.Llv_beep_err:
	stm.l	er4-er6, @-er7
	jsr	@beep_error_tone:24
	ldm.l	@er7+, er4-er6
	bra	.Lmk_consume:16

.Llv_code:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_code:16
	bra	.Llv_beep_ok:8

.Llv_set:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	bclr	#2, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	mov.b	#SMAT_UI_SET_MENU, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:8

; --- UI_SET_MENU key handler (7 items) ---
; [A]=PRV (or pre-flight TUN on item 5!), [B]=NXT, [C]=SEL/CYCLE, [CLAR]=ESC
.Lui_set_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lset_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lset_prv:8
	cmp.b	#KEY_B, r0l
	beq	.Lset_nxt:8
	cmp.b	#KEY_C, r0l
	beq	.Lset_sel:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lset_sel:8
	bra	.Lmk_consume:16

.Lset_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lset_prv:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	beq	.Lset_wrap_hi:8
	dec.b	r0l
	bra	.Lset_st_idx:8
.Lset_wrap_hi:
	mov.b	#SET_COUNT-1, r0l
.Lset_st_idx:
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	bra	.Llv_beep_ok:16

.Lset_nxt:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	inc.b	r0l
	cmp.b	#SET_COUNT, r0l
	blo	.Lset_st_idx:8
	sub.b	r0l, r0l
	bra	.Lset_st_idx:8

.Lset_sel:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	beq	.Lss_call:16		; 0: CALLSIGN
	cmp.b	#1, r0l
	beq	.Lss_fav:16		; 1: SAVE FAV (stores active suffix in slot FAV_IDX)
	cmp.b	#2, r0l
	beq	.Lss_rpts:16		; 2: BURSTS (cycle 0..3)
	cmp.b	#3, r0l
	beq	.Lss_pwr:16		; 3: POWER (toggle 0..1)
	cmp.b	#4, r0l
	beq	.Lss_freq:16		; 4: OFFSET (cycle 0..4)
	cmp.b	#5, r0l
	beq	.Lss_tune:16		; 5: TUNE (cycle 0..4)
	; 6: CLOCK editor
	mov.b	#SMAT_UI_EDIT_TIME, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lss_call:
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_call:16
	bra	.Llv_beep_ok:16

.Lss_fav:
	; Save active SUFFIX[0..3] into PRESETS[FAV_IDX], advance FAV_IDX
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Llv_beep_err:16
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	and.b	#3, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er1
	mov.b	#4, r2l
.Lssf_cp:
	mov.b	@er1+, r2h
	mov.b	r2h, @er0+
	dec.b	r2l
	bne	.Lssf_cp:8
	; Advance destination slot (0->1->2->3->0) so successive saves fill all 4 favorites!
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	inc.b	r0l
	and.b	#3, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_FAV_IDX:24
	jsr	@smat_save_fram:24
	mov.b	#SMAT_N_SAVED, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_ok:16

.Lss_rpts:
	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	inc.b	r0l
	cmp.b	#4, r0l
	blo	.Lssr_ok:8
	sub.b	r0l, r0l
.Lssr_ok:
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_RPTS:24
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_rpts_counts:24, er0), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_BURST_TOT:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_pwr:
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_PWR:24
	jsr	@smat_recalc_eff_pwr:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	inc.b	r0l
	cmp.b	#5, r0l
	blo	.Lssfr_ok:8
	sub.b	r0l, r0l
.Lssfr_ok:
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_FREQ:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_tune:
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	inc.b	r0l
	cmp.b	#5, r0l
	blo	.Lsst_ok:8
	sub.b	r0l, r0l
.Lsst_ok:
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_TUNE:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

; --- UI_EDIT_CALL key handler: [A]=<, [B]=>, [C]/MULTI=SAV, [CLAR]=ESC ---
.Lui_call_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lec_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lec_left:8
	cmp.b	#KEY_B, r0l
	beq	.Lec_right:8
	cmp.b	#KEY_C, r0l
	beq	.Lec_save:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lec_save:8
	bra	.Lmk_consume:16

.Lec_esc:
	btst	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bne	.Lec_esc_stop:8
	mov.b	#SMAT_UI_SET_MENU, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16
.Lec_esc_stop:
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	bra	.Lmk_consume:16

.Lec_left:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	beq	.Lec_w5:8
	dec.b	r0l
	bra	.Lec_stpos:8
.Lec_w5:
	mov.b	#5, r0l
.Lec_stpos:
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lec_right:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	inc.b	r0l
	cmp.b	#6, r0l
	blo	.Lec_stpos:8
	sub.b	r0l, r0l
	bra	.Lec_stpos:8

.Lec_save:
	; Trim trailing spaces in EDIT_BUF[0..5] -> r2l = len (0..6)
	mov.b	#6, r2l
.Lec_tr:
	mov.b	r2l, r2l
	beq	.Lec_bad:8
	mov.b	r2l, r0l
	dec.b	r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_ram+SMAT_OFF_EDIT_BUF:24, er0), r0l
	cmp.b	#' ', r0l
	bne	.Lec_val:8
	dec.b	r2l
	bra	.Lec_tr:8
.Lec_val:
	mov.w	r2, @-er7		; save len on stack (never alias er4!)
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.b	r2l, r1l
	jsr	@smat_validate_call:24
	mov.w	@er7+, r2
	mov.b	r0l, r0l
	beq	.Lec_bad:8

	; Copy EDIT_BUF -> CALL, persist to FRAM, queue encode
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.l	#smat_ram+SMAT_OFF_CALL, er1
	mov.b	#6, r3l
.Lec_cp:
	mov.b	@er0+, r3h
	mov.b	r3h, @er1+
	dec.b	r3l
	bne	.Lec_cp:8
	mov.b	r2l, @smat_ram+SMAT_OFF_CALL_LEN:24
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CALL_VALID:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	; First-time setup chains directly into 4-char Suffix editor!
	btst	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	beq	.Lec_done_set:8
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_code:16
	bra	.Llv_beep_ok:16
.Lec_done_set:
	mov.b	#SMAT_UI_LIVE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16
.Lec_bad:
	mov.b	#SMAT_N_BAD_ID, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_err:16

; --- UI_EDIT_CODE key handler (4-char SOTAmāt suffix) ---
; [A]=FAV (cycles 4 saved presets), [B]=>, [C]/MULTI=SAV, [CLAR]=ESC
.Lui_code_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lecd_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lecd_fav:8
	cmp.b	#KEY_B, r0l
	beq	.Lecd_right:8
	cmp.b	#KEY_C, r0l
	beq	.Lecd_save:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lecd_save:8
	bra	.Lmk_consume:16

.Lecd_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lecd_fav:
	; Find next non-empty preset among slots 0..3
	mov.b	#4, r2h
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r2l
.Lecd_flp:
	inc.b	r2l
	and.b	#3, r2l
	mov.b	r2l, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	mov.b	@er0, r1l
	cmp.b	#' ', r1l
	bne	.Lecd_fhit:8
	dec.b	r2h
	bne	.Lecd_flp:8
	bra	.Llv_beep_err:16
.Lecd_fhit:
	mov.b	r2l, @smat_ram+SMAT_OFF_FAV_IDX:24
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er1
	mov.b	#4, r3l
.Lecd_fcp:
	mov.b	@er0+, r3h
	mov.b	r3h, @er1+
	dec.b	r3l
	bne	.Lecd_fcp:8
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lecd_right:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	inc.b	r0l
	cmp.b	#4, r0l
	blo	.Lecd_stpos:8
	sub.b	r0l, r0l
.Lecd_stpos:
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lecd_save:
	mov.b	#4, r2l
.Lecd_tr:
	mov.b	r2l, r2l
	beq	.Lecd_bad:8
	mov.b	r2l, r0l
	dec.b	r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_ram+SMAT_OFF_EDIT_BUF:24, er0), r0l
	cmp.b	#' ', r0l
	bne	.Lecd_val:8
	dec.b	r2l
	bra	.Lecd_tr:8
.Lecd_val:
	mov.w	r2, @-er7
	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.b	r2l, r1l
	jsr	@smat_validate_code:24
	mov.w	@er7+, r2
	mov.b	r0l, r0l
	beq	.Lecd_bad:8

	mov.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er1
	mov.b	#4, r3l
.Lecd_cp:
	mov.b	@er0+, r3h
	mov.b	r3h, @er1+
	dec.b	r3l
	bne	.Lecd_cp:8
	mov.b	r2l, @smat_ram+SMAT_OFF_SUF_LEN:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_UI_LIVE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lecd_bad:
	mov.b	#SMAT_N_BAD_CODE, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_err:16

; --- UI_EDIT_TIME key handler: [A]=-1S, [B]=+1S, [C]=:15 snap, [CLAR]=ESC ---
.Lui_time_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Let_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Let_m1:8
	cmp.b	#KEY_B, r0l
	beq	.Let_p1:8
	cmp.b	#KEY_C, r0l
	beq	.Let_snap:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Let_snap:8
	bra	.Lmk_consume:16

.Let_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Let_m1:
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	beq	.Let_m1w:8
	dec.b	r0l
	bra	.Let_st_s:8
.Let_m1w:
	mov.b	#59, r0l
	bra	.Let_st_s:8
.Let_p1:
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Let_st_s:8
	sub.b	r0l, r0l
.Let_st_s:
	mov.b	r0l, @smat_ram+SMAT_OFF_UTC_S:24
	sub.w	r0, r0
	mov.w	r0, @smat_ram+SMAT_OFF_UTC_MS:24
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SYNCED:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	bra	.Llv_beep_ok:16

.Let_snap:
	jsr	@smat_sync_slot:24
	bra	.Llv_beep_ok:16

; ---------------------------------------------------------------------------
; _smat_turn (Key Bus turn slot 5, 0x402D4)
;   r0h bit 2: 0=CW, 1(0x04)=CCW. Return r0l = 1 consumed, 0 pass.
; ---------------------------------------------------------------------------
_smat_turn:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r1
	cmp.w	#SMAT_RAM_MAGIC, r1
	bne	.Ltn_pass:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r1l
	beq	.Ltn_pass:16

	; During TX/TUNING: any MULTI turn aborts immediately!
	cmp.b	#SMAT_ST_ARMED, r1l
	beq	.Ltn_armed:8
	mov.b	#SMAT_N_INT, r0l
	jsr	@smat_request_stop:24
	mov.b	#1, r0l
	rts

.Ltn_armed:
	mov.b	r0h, r2l		; save dir: bit 2 clear=CW, set=CCW
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r1l
	beq	.Ltn_live_band:8
	cmp.b	#SMAT_UI_SET_MENU, r1l
	beq	.Ltn_set:8
	cmp.b	#SMAT_UI_EDIT_CALL, r1l
	beq	.Ltn_call_char:16
	cmp.b	#SMAT_UI_EDIT_CODE, r1l
	beq	.Ltn_code_char:16
	; UI_EDIT_TIME: MULTI adjusts UTC seconds +-1s
	btst	#2, r2l
	bne	.Ltn_tm1:8
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Ltn_tst:8
	sub.b	r0l, r0l
	bra	.Ltn_tst:8
.Ltn_tm1:
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	beq	.Ltn_t59:8
	dec.b	r0l
	bra	.Ltn_tst:8
.Ltn_t59:
	mov.b	#59, r0l
.Ltn_tst:
	mov.b	r0l, @smat_ram+SMAT_OFF_UTC_S:24
	mov.b	#1, r0l
	rts

; Live RX cockpit: MULTI steps FT8 band (80M..6M) while keeping standby armed!
.Ltn_live_band:
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	btst	#2, r2l
	bne	.Ltn_b_ccw:8
	inc.b	r0l
	cmp.b	#SMAT_BAND_COUNT, r0l
	blo	.Ltn_b_go:8
	sub.b	r0l, r0l
	bra	.Ltn_b_go:8
.Ltn_b_ccw:
	mov.b	r0l, r0l
	beq	.Ltn_b_hi:8
	dec.b	r0l
	bra	.Ltn_b_go:8
.Ltn_b_hi:
	mov.b	#SMAT_BAND_COUNT-1, r0l
.Ltn_b_go:
	jsr	@smat_select_band:24
	mov.b	#1, r0l
	rts

; SET_MENU: MULTI scrolls rows 0..6 (and on row 1 SAVE FAV, selects slot 0..3? Simpler: scrolls rows!)
.Ltn_set:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	btst	#2, r2l
	bne	.Ltn_s_ccw:8
	inc.b	r0l
	cmp.b	#SET_COUNT, r0l
	blo	.Ltn_s_st:8
	sub.b	r0l, r0l
	bra	.Ltn_s_st:8
.Ltn_s_ccw:
	mov.b	r0l, r0l
	beq	.Ltn_s_hi:8
	dec.b	r0l
	bra	.Ltn_s_st:8
.Ltn_s_hi:
	mov.b	#SET_COUNT-1, r0l
.Ltn_s_st:
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	mov.b	#1, r0l
	rts

; EDIT_CALL / EDIT_CODE: cycle character in 37-char table (" ABC..Z0..9")
.Ltn_code_char:
	; Same 37-char alphabet for code positions (allows space to shorten 1..3 char suffix)
.Ltn_call_char:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_EDIT_BUF, er0
	mov.b	@er0, r1l		; current ASCII char
	mov.l	#smat_edit_chars, er3
	sub.b	r1h, r1h		; idx = 0..36
.Ltn_find:
	mov.b	@er3+, r2h
	cmp.b	r1l, r2h
	beq	.Ltn_found:8
	inc.b	r1h
	cmp.b	#37, r1h
	blo	.Ltn_find:8
	sub.b	r1h, r1h
.Ltn_found:
	btst	#2, r2l
	bne	.Ltn_ccw:8
	inc.b	r1h
	cmp.b	#37, r1h
	blo	.Ltn_stch:8
	sub.b	r1h, r1h
	bra	.Ltn_stch:8
.Ltn_ccw:
	mov.b	r1h, r1h
	beq	.Ltn_c36:8
	dec.b	r1h
	bra	.Ltn_stch:8
.Ltn_c36:
	mov.b	#36, r1h
.Ltn_stch:
	mov.b	r1h, r3l
	extu.w	r3
	extu.l	er3
	mov.b	@(smat_edit_chars:24, er3), r1l
	mov.b	r1l, @er0
	mov.b	#1, r0l
	rts

.Ltn_pass:
	sub.b	r0l, r0l
	rts

	.section .rodata
smat_edit_chars:
	.ascii	" ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
