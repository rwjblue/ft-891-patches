; FT-891 MAIN 01-10: Shared Beacon Bus (patches/beacon-bus).
; Placed in experimental_main_low_cave [0x32000, 0x40000).
;
; Exposes a fixed 4-byte-stride public jump table at 0x32000..0x320b7, plus
; unified main_task_loop (0x0015DE), display-bus (slot 7 via 0x59040 thunk),
; key-bus modal_key_ext[0] (0x58E00), and key-bus turn[4] (0x402D0) dispatch
; over four 4-slot erased client tables at 0x59000..0x5903F.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/beacon-bus/bb_defs.inc"
	.text
	.align 2

	; Fixed-address public API jump table (4 bytes per entry at 0x32000+)
	.global _bb_api_table
	.global _bb_tick
	.global _bb_display
	.global _bb_modal_key
	.global _bb_turn

	.global bb_ensure_init_impl
	.global bb_session_claim_impl
	.global bb_session_release_impl
	.global bb_utc_get_impl
	.global bb_utc_set_impl
	.global bb_utc_sync_slot_impl
	.global bb_utc_nudge_impl
	.global bb_lfsr_next_impl
	.global bb_edit_io_impl
	.global bb_tone_io_impl
	.global bb_sym_io_impl
	.global bb_freq_io_impl
	.global bb_fram_cksum_impl
	.global bb_parse_2dec_impl

_bb_api_table:
	jmp	@bb_ensure_init_impl:24		; 0x32000
	jmp	@bb_session_claim_impl:24	; 0x32004
	jmp	@bb_session_release_impl:24	; 0x32008
	jmp	@bb_utc_get_impl:24		; 0x3200c
	jmp	@bb_utc_set_impl:24		; 0x32010
	jmp	@bb_utc_sync_slot_impl:24	; 0x32014
	jmp	@bb_utc_nudge_impl:24		; 0x32018
	jmp	@bb_lfsr_next_impl:24		; 0x3201c
	jmp	@bb_dds2_begin_impl:24		; 0x32020
	jmp	@bb_dds2_apply_delta_impl:24	; 0x32024
	jmp	@bb_dds2_restore_impl:24	; 0x32028
	jmp	@bb_vfo_snapshot_impl:24	; 0x3202c
	jmp	@bb_vfo_set_impl:24		; 0x32030
	jmp	@bb_vfo_restore_impl:24		; 0x32034
	jmp	@bb_vfo_restore_ext_impl:24	; 0x32038
	jmp	@bb_vfo_check_drift_impl:24	; 0x3203c
	jmp	@bb_check_band_legal_impl:24	; 0x32040
	jmp	@bb_calc_eff_pwr_impl:24	; 0x32044
	jmp	@bb_check_rx_idle_impl:24	; 0x32048
	jmp	@bb_read_swr_impl:24		; 0x3204c
	jmp	@bb_tx_start_impl:24		; 0x32050
	jmp	@bb_tx_cancel_impl:24		; 0x32054
	jmp	@bb_tx_status_impl:24		; 0x32058
	jmp	@bb_tx_swr_guard_impl:24	; 0x3205c
	jmp	@bb_rx_drained_impl:24		; 0x32060
	jmp	@bb_tune_start_impl:24		; 0x32064
	jmp	@bb_tune_step_impl:24		; 0x32068
	jmp	@bb_tune_info_impl:24		; 0x3206c
	jmp	@bb_disp_copy_impl:24		; 0x32070
	jmp	@bb_disp_spaces_impl:24		; 0x32074
	jmp	@bb_disp_open_dlg_impl:24	; 0x32078
	jmp	@bb_disp_fmt2_impl:24		; 0x3207c
	jmp	@bb_disp_fmt_hms_impl:24	; 0x32080
	jmp	@bb_disp_fmt_swr_impl:24	; 0x32084
	jmp	@bb_disp_set_sk24_impl:24	; 0x32088
	jmp	@bb_disp_enable_sub_impl:24	; 0x3208c
	jmp	@bb_disp_edit_caret_impl:24	; 0x32090
	jmp	@bb_ui_step_wrap_impl:24	; 0x32094
	jmp	@bb_edit_step_char37_impl:24	; 0x32098
	jmp	@bb_edit_io_impl:24		; 0x3209c
	jmp	@bb_tone_io_impl:24		; 0x320a0
	jmp	@bb_sym_io_impl:24		; 0x320a4
	jmp	@bb_freq_io_impl:24		; 0x320a8
	jmp	@bb_fram_cksum_impl:24		; 0x320ac
	jmp	@bb_parse_2dec_impl:24		; 0x320b0
	jmp	@bb_disp_edit_time_impl:24	; 0x320b4

; ---------------------------------------------------------------------------
; bb_ensure_init_impl
;   Lazy-initializes bb_ram once per boot. Preserves er4-er6. Clobbers er0-er2.
; ---------------------------------------------------------------------------
bb_ensure_init_impl:
	mov.w	@bb_ram+BB_OFF_MAGIC:24, r0
	cmp.w	#BB_RAM_MAGIC, r0
	beq	.Lei_ret:8

	mov.l	#bb_ram, er2
	mov.b	#BB_RAM_SIZE, r0h
	sub.b	r0l, r0l
.Lei_zero:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lei_zero:8

	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @bb_ram+BB_OFF_PREV_TICK:24
	mov.w	#0xace1, r1
	xor.b	r0l, r1l
	bne	.Lei_lfsr:8
	mov.w	#0xace1, r1
.Lei_lfsr:
	mov.w	r1, @bb_ram+BB_OFF_LFSR:24
	mov.b	#0xff, r0l
	mov.b	r0l, @bb_ram+BB_OFF_LAST_SWR:24
	mov.b	r0l, @bb_ram+BB_OFF_CUR_TONE:24
	mov.w	#BB_RAM_MAGIC, r0
	mov.w	r0, @bb_ram+BB_OFF_MAGIC:24
.Lei_ret:
	rts

; ---------------------------------------------------------------------------
; bb_session_claim_impl(r0l = client_id 1..255, or 0 to query current owner)
;   r0l != 0 -> r0l = 1 claimed, 0 busy
;   r0l == 0 -> r0l = current active owner (0 = free, 1 = wspr-beacon, 2 = sotamat)
; bb_session_release_impl(r0l = client_id)
; ---------------------------------------------------------------------------
bb_session_claim_impl:
	mov.b	@bb_ram+BB_OFF_ACTIVE:24, r0h
	mov.b	r0l, r0l
	beq	.Lsc_query:8
	mov.b	r0h, r0h
	beq	.Lsc_ok:8
	cmp.b	r0l, r0h
	beq	.Lsc_ok:8
	sub.b	r0l, r0l
	rts
.Lsc_query:
	mov.b	r0h, r0l
	rts
.Lsc_ok:
	mov.b	r0l, @bb_ram+BB_OFF_ACTIVE:24
	mov.b	#1, r0l
	rts

bb_session_release_impl:
	mov.b	@bb_ram+BB_OFF_ACTIVE:24, r0h
	cmp.b	r0l, r0h
	bne	.Lsr_ret:8
	sub.b	r0h, r0h
	mov.b	r0h, @bb_ram+BB_OFF_ACTIVE:24
.Lsr_ret:
	rts

; ---------------------------------------------------------------------------
; Shared UTC clock API
;   bb_utc_get_impl -> r0l=synced, r0h=h, r1l=m, r1h=s, r2=ms
;   bb_utc_set_impl(r0h=h, r1l=m, r1h=s) -> ms=0, synced=1
;   bb_utc_sync_slot_impl(r0l=kind: 0=even-min :00, 1=15s boundary)
;   bb_utc_nudge_impl(r0l=op 0..5, r0h=flags: bit0=zero_ms, bit1=mark_synced)
;     op 0: -1s (borrow min/hr)    op 1: +1s (carry min/hr)
;     op 2: +1m (carry hr)         op 3: -1m (borrow hr)
;     op 4: -1s (sec-only 0..59)   op 5: +1s (sec-only 0..59)
; ---------------------------------------------------------------------------
bb_utc_get_impl:
	mov.b	@bb_ram+BB_OFF_SYNCED:24, r0l
	mov.b	@bb_ram+BB_OFF_UTC_H:24, r0h
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r1l
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r1h
	mov.w	@bb_ram+BB_OFF_UTC_MS:24, r2
	rts

bb_utc_set_impl:
	mov.b	r0h, @bb_ram+BB_OFF_UTC_H:24
	mov.b	r1l, @bb_ram+BB_OFF_UTC_M:24
	mov.b	r1h, @bb_ram+BB_OFF_UTC_S:24
.Lutc_stamp_sync:
	sub.w	r0, r0
	mov.w	r0, @bb_ram+BB_OFF_UTC_MS:24
	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @bb_ram+BB_OFF_PREV_TICK:24
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SYNCED:24
	rts

bb_utc_sync_slot_impl:
	mov.b	r0l, r0l
	bne	.Luss_15s:8
	; Kind 0: even minute :00 (WSPR)
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r0l
	and.b	#0xfe, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_M:24
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bra	.Lutc_stamp_sync:8
.Luss_15s:
	; Kind 1: round down to 15s boundary (0, 15, 30, 45) for FT8/SOTAmāt
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	sub.b	r0h, r0h
	mov.b	#15, r1l
	divxu.b	r1l, r0			; r0l = slot 0..3
	mov.b	#15, r0h
	mulxu.b	r0h, r0			; r0l = 0, 15, 30, 45
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bra	.Lutc_stamp_sync:8

bb_utc_nudge_impl:
	mov.b	r0h, r1h		; save flags
	cmp.b	#0, r0l
	beq	.Lun_m1s:8
	cmp.b	#1, r0l
	beq	.Lun_p1s:8
	cmp.b	#2, r0l
	beq	.Lun_p1m:8
	cmp.b	#3, r0l
	beq	.Lun_m1m:8
	cmp.b	#4, r0l
	beq	.Lun_m1s_wrap:8
	cmp.b	#5, r0l
	beq	.Lun_p1s_wrap:8
	rts

.Lun_m1s:
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	bne	.Lun_m1s_dec:8
	mov.b	#59, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bsr	.Lutc_dec_min:16
	bra	.Lun_tail:8
.Lun_m1s_dec:
	dec.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bra	.Lun_tail:8

.Lun_p1s:
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Lun_p1s_st:8
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bsr	.Lutc_inc_min:8
	bra	.Lun_tail:8
.Lun_p1s_st:
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bra	.Lun_tail:8

.Lun_p1m:
	bsr	.Lutc_inc_min:8
	bra	.Lun_tail:8
.Lun_m1m:
	bsr	.Lutc_dec_min:16
	bra	.Lun_tail:8

.Lun_m1s_wrap:
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	bne	.Lun_m1w_d:8
	mov.b	#60, r0l
.Lun_m1w_d:
	dec.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24
	bra	.Lun_tail:8

.Lun_p1s_wrap:
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Lun_p1w_s:8
	sub.b	r0l, r0l
.Lun_p1w_s:
	mov.b	r0l, @bb_ram+BB_OFF_UTC_S:24

.Lun_tail:
	btst	#0, r1h
	beq	.Lun_chk_syn:8
	sub.w	r0, r0
	mov.w	r0, @bb_ram+BB_OFF_UTC_MS:24
.Lun_chk_syn:
	btst	#1, r1h
	beq	.Lun_ret:8
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SYNCED:24
.Lun_ret:
	rts

.Lutc_inc_min:
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Luim_st:8
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_M:24
	mov.b	@bb_ram+BB_OFF_UTC_H:24, r0l
	inc.b	r0l
	cmp.b	#24, r0l
	blo	.Luih_st:8
	sub.b	r0l, r0l
.Luih_st:
	mov.b	r0l, @bb_ram+BB_OFF_UTC_H:24
	rts
.Luim_st:
	mov.b	r0l, @bb_ram+BB_OFF_UTC_M:24
	rts

.Lutc_dec_min:
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r0l
	bne	.Luid_m:8
	mov.b	#59, r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_M:24
	mov.b	@bb_ram+BB_OFF_UTC_H:24, r0l
	bne	.Luid_h:8
	mov.b	#24, r0l
.Luid_h:
	dec.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_H:24
	rts
.Luid_m:
	dec.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_UTC_M:24
	rts

; ---------------------------------------------------------------------------
; bb_lfsr_next_impl -> r0 = 16-bit Galois PRNG (poly 0xB400)
; Preserves er1-er6.
; ---------------------------------------------------------------------------
bb_lfsr_next_impl:
	mov.w	@bb_ram+BB_OFF_LFSR:24, r0
	bne	.Llf_step:8
	mov.w	#0xace1, r0
.Llf_step:
	shlr.w	r0
	bcc	.Llf_st:8
	xor.w	#0xb400, r0
.Llf_st:
	mov.w	r0, @bb_ram+BB_OFF_LFSR:24
	rts

; ---------------------------------------------------------------------------
; bb_edit_io_impl: shared 10-byte editor scratch (bb_ram + BB_OFF_EDIT_BUF)
;   r0l = 0: load (er2=src or 0, r1l=copy_len, r1h=pad_spaces_len 1..10)
;   r0l = 1: copy_out (er2=dst, r0h=src_off, r1l=len)
;   r0l = 2: read_byte (r0h=pos -> r0l=byte)
;   r0l = 3: write_byte (r0h=pos, r1l=val)
;   r0l = 4: trim_trailing (r0h=max_len -> r0l=trimmed_len 0..max_len)
;   r0l = 5: trim_both_copy (r0h=max_len, er2=dst -> r0l=trimmed_len)
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
bb_edit_io_impl:
	cmp.b	#0, r0l
	beq	.Leio_load:8
	cmp.b	#1, r0l
	beq	.Leio_copy_out:8
	cmp.b	#2, r0l
	beq	.Leio_read:8
	cmp.b	#3, r0l
	beq	.Leio_write:8
	cmp.b	#4, r0l
	beq	.Leio_trim_tr:8
	cmp.b	#5, r0l
	beq	.Leio_trim_both:16
	rts

.Leio_load:
	mov.l	#bb_ram+BB_OFF_EDIT_BUF, er3
	mov.b	r1h, r0h
	beq	.Leio_l_cp:8
	mov.b	#' ', r0l
.Leio_l_sp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Leio_l_sp:8
.Leio_l_cp:
	mov.l	er2, er2
	beq	.Leio_ret:8
	mov.b	r1l, r0h
	beq	.Leio_ret:8
	mov.l	#bb_ram+BB_OFF_EDIT_BUF, er3
.Leio_l_lp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Leio_l_lp:8
.Leio_ret:
	rts

.Leio_copy_out:
	sub.l	er3, er3
	mov.b	r0h, r3l
	add.l	#bb_ram+BB_OFF_EDIT_BUF, er3
	mov.b	r1l, r0l
	beq	.Leio_ret:8
.Leio_co_lp:
	mov.b	@er3+, r0h
	mov.b	r0h, @er2+
	dec.b	r0l
	bne	.Leio_co_lp:8
	rts

.Leio_read:
	sub.l	er2, er2
	mov.b	r0h, r2l
	mov.b	@(bb_ram+BB_OFF_EDIT_BUF:24, er2), r0l
	rts

.Leio_write:
	sub.l	er2, er2
	mov.b	r0h, r2l
	mov.b	r1l, @(bb_ram+BB_OFF_EDIT_BUF:24, er2)
	rts

.Leio_trim_tr:
	mov.b	r0h, r0l
.Leio_tt_lp:
	mov.b	r0l, r0l
	beq	.Leio_ret:8
	sub.l	er2, er2
	mov.b	r0l, r2l
	dec.b	r2l
	mov.b	@(bb_ram+BB_OFF_EDIT_BUF:24, er2), r1l
	cmp.b	#' ', r1l
	bne	.Leio_ret:8
	dec.b	r0l
	bra	.Leio_tt_lp:8

.Leio_trim_both:
	mov.l	#bb_ram+BB_OFF_EDIT_BUF, er1
	mov.b	r0h, r0l		; remaining len
.Leio_tb_lead:
	mov.b	r0l, r0l
	beq	.Leio_tb_done:8
	mov.b	@er1, r0h
	cmp.b	#' ', r0h
	bne	.Leio_tb_tr:8
	adds	#1, er1
	dec.b	r0l
	bra	.Leio_tb_lead:8
.Leio_tb_tr:
	sub.l	er3, er3
	mov.b	r0l, r3l
	add.l	er1, er3
.Leio_tb_tlp:
	mov.b	r0l, r0l
	beq	.Leio_tb_done:8
	subs	#1, er3
	mov.b	@er3, r0h
	cmp.b	#' ', r0h
	bne	.Leio_tb_cp:8
	dec.b	r0l
	bra	.Leio_tb_tlp:8
.Leio_tb_cp:
	mov.b	r0l, r3h
.Leio_tb_clp:
	mov.b	@er1+, r0h
	mov.b	r0h, @er2+
	dec.b	r3h
	bne	.Leio_tb_clp:8
.Leio_tb_done:
	rts

; ---------------------------------------------------------------------------
; bb_tone_io_impl: shared 42-byte packed symbol/tone buffer (bb_ram+BB_OFF_TONES)
;   r0l = 0: write_block(er1 = src, r0h = len 1..42)
;   r0l = 1: read_byte(r0h = idx -> r0l = byte)
;   r0l = 2: write_byte(r0h = idx, r1l = val)
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
bb_tone_io_impl:
	cmp.b	#0, r0l
	beq	.Ltio_wblk:8
	cmp.b	#1, r0l
	beq	.Ltio_rb:8
	sub.l	er2, er2
	mov.b	r0h, r2l
	mov.b	r1l, @(bb_ram+BB_OFF_TONES:24, er2)
	rts
.Ltio_rb:
	sub.l	er2, er2
	mov.b	r0h, r2l
	mov.b	@(bb_ram+BB_OFF_TONES:24, er2), r0l
	rts
.Ltio_wblk:
	mov.l	#bb_ram+BB_OFF_TONES, er2
	mov.b	r0h, r0l
	beq	.Ltio_ret:8
.Ltio_lp:
	mov.b	@er1+, r3l
	mov.b	r3l, @er2+
	dec.b	r0l
	bne	.Ltio_lp:8
.Ltio_ret:
	rts

; ---------------------------------------------------------------------------
; bb_sym_io_impl: shared FSK symbol timing state (SYM_IDX, CUR_TONE, SYM_MS)
;   r0l = 0: get -> r0l=sym_idx, r0h=cur_tone, r1=sym_ms
;   r0l = 1: set_ms(r1 = sym_ms)
;   r0l = 2: set_idx(r0h = sym_idx)
;   r0l = 3: set_tone(r0h = cur_tone)
;   r0l = 4: reset(r1 = sym_ms, r0h = cur_tone) -> sym_idx = 0
; Preserves er2-er6.
; ---------------------------------------------------------------------------
bb_sym_io_impl:
	cmp.b	#0, r0l
	beq	.Lsio_get:8
	cmp.b	#1, r0l
	beq	.Lsio_ms:8
	cmp.b	#2, r0l
	beq	.Lsio_idx:8
	cmp.b	#3, r0l
	beq	.Lsio_tone:8
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SYM_IDX:24
	mov.b	r0h, @bb_ram+BB_OFF_CUR_TONE:24
	mov.w	r1, @bb_ram+BB_OFF_SYM_MS:24
	rts
.Lsio_get:
	mov.b	@bb_ram+BB_OFF_SYM_IDX:24, r0l
	mov.b	@bb_ram+BB_OFF_CUR_TONE:24, r0h
	mov.w	@bb_ram+BB_OFF_SYM_MS:24, r1
	rts
.Lsio_ms:
	mov.w	r1, @bb_ram+BB_OFF_SYM_MS:24
	rts
.Lsio_idx:
	mov.b	r0h, @bb_ram+BB_OFF_SYM_IDX:24
	rts
.Lsio_tone:
	mov.b	r0h, @bb_ram+BB_OFF_CUR_TONE:24
	rts

; ---------------------------------------------------------------------------
; bb_freq_io_impl: shared TX_FREQ & RX_FREQ storage
;   r0l = 0: get_tx -> er0 = TX_FREQ
;   r0l = 1: set_tx(er1 = tx_freq)
;   r0l = 2: get_rx -> er0 = RX_FREQ
;   r0l = 3: set_rx(er1 = rx_freq; if r0h != 0 also tunes VFO to USB!)
; Preserves er4-er6.
; ---------------------------------------------------------------------------
bb_freq_io_impl:
	cmp.b	#0, r0l
	beq	.Lfio_gtx:8
	cmp.b	#1, r0l
	beq	.Lfio_stx:8
	cmp.b	#2, r0l
	beq	.Lfio_grx:8
	mov.l	er1, @bb_ram+BB_OFF_RX_FREQ:24
	mov.b	r0h, r0h
	beq	.Lfio_ret:8
	mov.l	er1, er0
	mov.b	#1, r1l
	jmp	@bb_vfo_set_impl:24
.Lfio_gtx:
	mov.l	@bb_ram+BB_OFF_TX_FREQ:24, er0
	rts
.Lfio_stx:
	mov.l	er1, @bb_ram+BB_OFF_TX_FREQ:24
	rts
.Lfio_grx:
	mov.l	@bb_ram+BB_OFF_RX_FREQ:24, er0
.Lfio_ret:
	rts

; ---------------------------------------------------------------------------
; bb_fram_cksum_impl(er3 = buf, r0l = byte_count, r1 = initial_seed) -> r0
; Preserves er4-er6. Clobbers er0-er2, r3l.
; ---------------------------------------------------------------------------
bb_fram_cksum_impl:
	mov.b	r0l, r2l
	mov.w	r1, r0
	mov.l	er3, er1
.Lfck_lp:
	sub.w	r3, r3
	mov.b	@er1+, r3l
	add.w	r3, r0
	rotl.w	r0
	dec.b	r2l
	bne	.Lfck_lp:8
	not.w	r0
	rts

; ---------------------------------------------------------------------------
; bb_parse_2dec_impl(er2 = ASCII ptr) -> r0l (0..99), advances er2 += 2.
; Carry clear = OK, Carry set = invalid. Preserves er3-er6.
; ---------------------------------------------------------------------------
bb_parse_2dec_impl:
	mov.b	@er2+, r0l
	add.b	#-'0', r0l
	cmp.b	#9, r0l
	bhi	.Lp2_bad:8
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	mov.b	@er2+, r1l
	add.b	#-'0', r1l
	cmp.b	#9, r1l
	bhi	.Lp2_bad:8
	add.b	r1l, r0l
	andc	#0xfe, ccr
	rts
.Lp2_bad:
	orc	#0x01, ccr
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x0015DE, jsr): _bb_tick
;   Wraps pll_lock_debounce_task (0x029AFC) in main_task_loop.
;   Advances shared 1 ms TPU0 UTC clock & dispatches bb_tick_slots[0..3]
;   with r0l = dt_ms (0..255), r0h = is_10ms_pulse (0/1).
; ---------------------------------------------------------------------------
_bb_tick:
	jsr	@pll_lock_debounce_task:24

	mov.l	er0, @-er7
	mov.w	@bb_ram+BB_OFF_MAGIC:24, r0
	cmp.w	#BB_RAM_MAGIC, r0
	bne	.Ltk_fast_ret:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	; 1. Advance shared 1 ms TPU0 UTC clock (delta_ms -> r4l)
	mov.l	#bb_ram, er3
	mov.b	@main_dial_counter:24, r0l
	mov.b	@(BB_OFF_PREV_TICK:16, er3), r1l
	mov.b	r0l, @(BB_OFF_PREV_TICK:16, er3)
	sub.b	r1l, r0l
	mov.b	r0l, r4l
	beq	.Ltk_clk_done:8

	extu.w	r0
	mov.w	@(BB_OFF_UTC_MS:16, er3), r1
	add.w	r0, r1
.Ltk_ms_lp:
	cmp.w	#1000, r1
	blo	.Ltk_ms_st:8
	add.w	#-1000, r1
	mov.b	@(BB_OFF_UTC_S:16, er3), r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Ltk_sec_st:8
	sub.b	r0l, r0l
	mov.b	@(BB_OFF_UTC_M:16, er3), r0h
	inc.b	r0h
	cmp.b	#60, r0h
	blo	.Ltk_min_st:8
	sub.b	r0h, r0h
	mov.b	@(BB_OFF_UTC_H:16, er3), r2l
	inc.b	r2l
	cmp.b	#24, r2l
	blo	.Ltk_hr_st:8
	sub.b	r2l, r2l
.Ltk_hr_st:
	mov.b	r2l, @(BB_OFF_UTC_H:16, er3)
.Ltk_min_st:
	mov.b	r0h, @(BB_OFF_UTC_M:16, er3)
.Ltk_sec_st:
	mov.b	r0l, @(BB_OFF_UTC_S:16, er3)
	bra	.Ltk_ms_lp:8
.Ltk_ms_st:
	mov.w	r1, @(BB_OFF_UTC_MS:16, er3)
.Ltk_clk_done:

	; 2. 10 ms pulse flag -> r4h
	sub.b	r4h, r4h
	btst	#0, @dial_motion_flags:24
	beq	.Ltk_walk:8
	mov.b	#1, r4h

	; 3. Dispatch populated bb_tick_slots[0..3] with r0l=dt_ms, r0h=is_10ms
.Ltk_walk:
	mov.l	#bb_tick_slots, er5
	mov.l	#bb_tick_slots + 16, er6
.Ltk_slot:
	mov.l	@er5+, er1
	mov.l	er1, er0
	beq	.Ltk_next:8
	inc.l	#1, er0
	beq	.Ltk_next:8
	mov.w	r4, r0
	jsr	@er1
.Ltk_next:
	cmp.l	er6, er5
	blo	.Ltk_slot:8

	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
.Ltk_fast_ret:
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; _bb_display (reached via 0x59040 display-bus slot 7 thunk)
;   Dispatches populated bb_display_slots[0..3] with er1 = 0x20 frame base.
;   Preserves er4-er6 and SP. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_bb_display:
	mov.w	@bb_ram+BB_OFF_MAGIC:24, r0
	cmp.w	#BB_RAM_MAGIC, r0
	bne	.Ldsp_ret:8
	mov.b	@(BB_OP_FLAGS:16, er1), r0l
	and.b	#0x67, r0l
	bne	.Ldsp_ret:8

	stm.l	er4-er6, @-er7
	mov.l	er1, er4
	mov.l	#bb_display_slots, er5
	mov.l	#bb_display_slots + 16, er6
.Ldsp_slot:
	mov.l	@er5+, er0
	mov.l	er0, er2
	beq	.Ldsp_next:8
	inc.l	#1, er2
	beq	.Ldsp_next:8
	mov.l	er4, er1
	jsr	@er0
.Ldsp_next:
	cmp.l	er6, er5
	blo	.Ldsp_slot:8
	ldm.l	@er7+, er4-er6
.Ldsp_ret:
	rts

; ---------------------------------------------------------------------------
; _bb_modal_key (key-bus modal_key_ext[0], 0x58E00)
; _bb_turn      (key-bus turn[4], 0x402D0)
;   Walks 4 client slots; first handler returning r0l != 0 consumes the event.
;   Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_bb_modal_key:
	mov.l	#bb_modal_key_slots, er3
	bra	.Lkb_walk_entry:8

_bb_turn:
	mov.l	#bb_turn_slots, er3

.Lkb_walk_entry:
	mov.w	@bb_ram+BB_OFF_MAGIC:24, r1
	cmp.w	#BB_RAM_MAGIC, r1
	bne	.Lkb_pass:8

	stm.l	er4-er6, @-er7
	mov.w	r0, r4			; save (r0l, r0h) across slots
	mov.l	er3, er5
	mov.l	er3, er6
	add.l	#16, er6
.Lkb_slot:
	mov.l	@er5+, er1
	mov.l	er1, er0
	beq	.Lkb_next:8
	inc.l	#1, er0
	beq	.Lkb_next:8
	mov.w	r4, r0
	jsr	@er1
	cmp.b	#0, r0l
	bne	.Lkb_hit:8
.Lkb_next:
	cmp.l	er6, er5
	blo	.Lkb_slot:8
	sub.b	r0l, r0l
.Lkb_hit:
	ldm.l	@er7+, er4-er6
	rts

.Lkb_pass:
	sub.b	r0l, r0l
	rts
