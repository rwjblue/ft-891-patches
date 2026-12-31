; MAIN 01-10, foreground only. Owner 3 (WSPR Beacon) extension for TX Bus 0.11.
; Preserves the 0x42500 ABI header (0x5401 0x5301) unchanged; clients probe
; Owner 3 support via read-only tx_call(0x0303) -> 0x5702 ('W', 2).
;
; Operations (R0H = 3):
;   0x0300  status     -> 0 idle/unowned, 3 requesting+locked, 2 draining+locked
;   0x0301  start      -> R1H watts (5..10), R1L seconds (1..120); strict Hi-SWR abort
;   0x0302  cancel     -> withdraw active request, keep power lock; 2 or 0
;   0x0303  probe      -> read-only capability query -> 0x5702
;   0x0304  tune_start -> R1H watts (5..10), R1L seconds (1..10); tolerates transient
;                         Hi-SWR bit 4 for ATU hunts (still aborts on bit 6 / PLL / key)
	.h8300sx
	.text
	.align 2
	.global txb_wspr_call, txb_wspr_poll_checks, txb_stop
	.equ TXBW_REPORT_TAG, 0x8000
	.equ TXBW_REPORT_TICKS, 150

txb_wspr_call:
	cmp.b	#3, r0l
	beq	.Lw_probe:8
	mov.w	r0, @-er7
	jsr	@txb_ensure_init:24
	mov.w	@er7+, r0
	cmp.b	#0, r0l
	beq	.Lw_status:8
	cmp.b	#2, r0l
	beq	.Lw_cancel:8
	cmp.b	#1, r0l
	beq	.Lw_start_tx:8
	cmp.b	#4, r0l
	beq	.Lw_start_tune:8
.Lw_deny:
	sub.w	r0, r0
	rts

.Lw_probe:
	mov.w	#0x5702, r0		; 'W', ABI rev 2 (supports 0x0304 tune_start)
	rts

.Lw_status:
	mov.b	@txb_active:24, r0l
	btst	#3, r0l
	beq	.Lw_deny:8
	and.b	#3, r0l
	rts

.Lw_cancel:
	mov.b	@txb_active:24, r0l
	cmp.b	#0x0b, r0l
	bne	.Lw_deny:8
	jsr	@txb_stop:24
	mov.b	#2, r0l
	rts

.Lw_start_tune:
	cmp.b	#10, r1l
	bhi	.Lw_s_deny:8
	mov.b	#1, r2l			; tune_mode = 1 (tolerate transient Hi-SWR bit 4)
	bra	.Lw_start_common:8

.Lw_start_tx:
	cmp.b	#120, r1l
	bhi	.Lw_s_deny:8
	sub.b	r2l, r2l		; tune_mode = 0 (strict Hi-SWR abort)

.Lw_start_common:
	cmp.b	#5, r1h
	blo	.Lw_s_deny:8
	cmp.b	#10, r1h
	bhi	.Lw_s_deny:8
	cmp.b	#1, r1l
	blo	.Lw_s_deny:8
	mov.b	@txb_active:24, r0l
	bne	.Lw_s_deny:8
	mov.l	@held_keys:24, er0
	bne	.Lw_s_deny:8
	mov.b	@panel_link:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x80, r0l
	bne	.Lw_s_deny:8
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Lw_s_deny:8
	btst	#0, @io_porti:24
	beq	.Lw_s_deny:8
	mov.b	@swr_display_flags:24, r0l
	btst	#6, r0l			; always reject hardware alarm (bit 6)
	bne	.Lw_s_deny:8
	mov.b	r2l, r2l
	bne	.Lw_swr_ok:8
	btst	#4, r0l			; normal WSPR TX also rejects Hi-SWR (bit 4)
	bne	.Lw_s_deny:8
.Lw_swr_ok:
	mov.w	r2, @-er7		; save tune_mode in r2l
	mov.w	r1, e1			; preserve watts:seconds across guard walk
	mov.l	#txb_start_guards, er2
	jsr	@txb_rx_guard_walk:24
	bne	.Lw_s_band:8
	adds	#2, er7
.Lw_s_deny:
	sub.w	r0, r0
	rts
.Lw_s_band:

	stm.l	er4-er6, @-er7
	mov.l	er1, @-er7
	jsr	@tx_band_check_update:24
	bcc	.Lw_oob:8
	jsr	@vfo_load_rx:24
	mov.l	@er7+, er1
	ldm.l	@er7+, er4-er6

	mov.w	@er7+, r2		; restore tune_mode in r2l
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	r0l, @txb_enc1_snap:24
	mov.w	e1, r0			; r0h = watts, r0l = seconds
	mov.b	r0h, @txb_cap:24
	mov.b	#100, r0h
	mulxu.b	r0h, r0			; 100..12000 (10 ms ticks)
	mov.w	r0, @txb_ticks:24
	sub.b	r0l, r0l
	mov.b	r0l, @txb_stable:24
	jsr	@txb_scan_clr_meta:24
	mov.b	r2l, r2l
	beq	.Lw_pub_act:8
	bset	#7, @txb_scan_flags:24	; bit 7 = WSPR pre-tune Hi-SWR tolerance
.Lw_pub_act:
	mov.b	#0x0b, r0l		; bit 3 (WSPR) | bit 1 (power lock) | bit 0 (request)
	mov.b	r0l, @txb_active:24
	mov.b	#1, r0l
	rts

.Lw_oob:
	adds	#4, er7
	jsr	@vfo_load_rx:24
	jsr	@beep_error_tone:24
	ldm.l	@er7+, er4-er6
	adds	#2, er7			; discard saved tune_mode
	mov.b	#1, r0l
	rts

; Extra per-pass safety checks for Owner 3 (WSPR) inside _txb_seq_poll.
; Returns Z set if OK, Z clear to abort. Clobbers er0.
txb_wspr_poll_checks:
	mov.l	@held_keys:24, er0
	bne	.Lw_fail:8
	btst	#7, @panel_link:24
	beq	.Lw_fail:8
	btst	#0, @io_porti:24
	beq	.Lw_fail:8
	mov.b	@swr_display_flags:24, r0l
	btst	#6, r0l			; always abort on PLL/PA hardware alarm (bit 6)
	bne	.Lw_fail:8
	btst	#7, @txb_scan_flags:24	; pre-tune mode tolerates transient Hi-SWR bit 4
	bne	.Lw_ok:8
	btst	#4, r0l			; normal WSPR TX aborts immediately on Hi-SWR bit 4
	bne	.Lw_fail:8
.Lw_ok:
	sub.b	r0l, r0l
	rts
.Lw_fail:
	mov.b	#1, r0l
	rts

txb_stop:
	btst	#2, @txb_active:24
	bne	.Lw_stop_other:8
	btst	#3, @txb_active:24
	bne	.Lw_stop_wspr:8
	mov.b	r0l, @txb_enc1_snap:24
	mov.w	#TXBW_REPORT_TAG+TXBW_REPORT_TICKS, r0
	bra	.Lw_stop_publish:8
.Lw_stop_wspr:
	sub.b	r0l, r0l
	mov.b	r0l, @txb_stable:24
.Lw_stop_other:
	jsr	@txb_scan_stop_clr:24
	sub.w	r0, r0
.Lw_stop_publish:
	mov.w	r0, @txb_ticks:24
	mov.b	@txb_active:24, r0l
	and.b	#0x0e, r0l		; keep owner (bits 3..2) and power lock (bit 1)
	mov.b	r0l, @txb_active:24
	rts
