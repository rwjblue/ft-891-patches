; FT-891 MAIN 01-10: One-Button 5 W CW Quick Tune Carrier (patches/quick-tune).
;
; UX (requires patches/key-bus):
;   - [F] + [A/B] (f_chord[10] at 0x40228): toggles a clean 5 W CW tune
;     carrier from any operating mode (SSB / CW / DATA / AM / FM) on the
;     normal RX operating screen, displaying live SWR (and auto-pairing
;     SWR + PO when stacked with dual-tx-meter). Using [A/B] rather than
;     [FAST] keeps full compatibility with upstream ft891_bandupdown (which
;     intercepts [BAND] and [FAST] at 0xCE82 ahead of key-bus).
;   - Hard 10.00-second auto-stop timer (1000 x 10 ms pulses).
;   - Instant abort on any front-panel key press (modal_key[1] at 0x402a4),
;     VFO dial spin (panel_enc1_raw delta), mic/rear PTT / MOX / CW key /
;     CAT TX, Hi-SWR or SWR/PLL alarm, ATAS/FC-50/alignment entry, or
;     sequencer lockout.
;   - Out-of-band frequencies reject immediately via tx_band_check_update()
;     with stock error beep and zero TX.
;   - Zero FRAM mutation (operating mode, TX power, and TX meter selection
;     remain untouched).
;   - Hardware safety: NEVER touches atas_active_and_tx_flags,
;     atas_manual_ctrl_flags, or rf_dac_ch10 (+12 V ATAS coax bias stays 0 V).
;
; Scratch RAM (0xFF9030..0xFF9035, 6 B):
;   0xFF9030..0xFF9031  qt_ram_magic  (uint16_t: 0x5154 'QT' cold-boot guard)
;   0xFF9032..0xFF9033  qt_ticks      (uint16_t: remaining 10 ms ticks, 0..1000)
;   0xFF9034            qt_active     (bit 0 = request carrier, bit 1 = lock power)
;   0xFF9035            qt_enc1_snap  (uint8_t: panel_enc1_raw at start)

	.h8300sx
	.section .text
	.align 2

	.global _qt_f_chord
	.global _qt_modal_key
	.global _qt_seq_poll
	.global _qt_power_cap
	.global _qt_meter_bar
	.global _qt_meter_badge

; ---------------------------------------------------------------------------
; Internal helper: qt_ensure_init
;   Initializes scratch RAM on cold boot before any hook reads qt_active.
;   Clobbers: r0.
; ---------------------------------------------------------------------------
qt_ensure_init:
	mov.w	@qt_ram_magic:24, r0
	cmp.w	#0x5154, r0		; 'QT'
	beq	.Lqi_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @qt_active:24
	mov.b	r0l, @qt_enc1_snap:24
	sub.w	r0, r0
	mov.w	r0, @qt_ticks:24
	mov.w	#0x5154, r0
	mov.w	r0, @qt_ram_magic:24
.Lqi_done:
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[10] (0x40228): _qt_f_chord ([F] + [A/B])
;   Input:  r0l = second key code (10 = [A/B]).
;   Output: r0l = 1 (consumed) or 0 (fall through to stock).
; ---------------------------------------------------------------------------
_qt_f_chord:
	jsr	@qt_ensure_init:24

	; Do not re-arm during teardown. A key can revoke only the request.
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	beq	.Lfc_check_start:8
	jsr	@qt_stop:24
	mov.b	#1, r0l
	rts

.Lfc_check_start:
	; Require idle RX sequencer state (0) and normal operating screen.
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#0, r0l
	bne	.Lfc_pass:16

	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lfc_pass:16

	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lfc_pass:16

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lfc_pass:16

	mov.b	@wait_display_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0x70, r0l
	bne	.Lfc_pass:16

	mov.b	@wait_tuner_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@scan_status_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@quick_dial_rounding_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	mov.b	@vfo_temp_and_tx_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfc_pass:16

	mov.b	@mox_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lfc_pass:16

	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfc_pass:16

	mov.b	@cat_control_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfc_pass:16

	; Enforce stock TX band limits before starting carrier.
	jsr	@tx_band_check_update:24
	bcc	.Lfc_oob:8
	jsr	@vfo_load_rx:24		; band check selects TX in SPLIT

	; Snapshot main VFO dial encoder, arm 10.00 s timer, and activate.
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	r0l, @qt_enc1_snap:24
	mov.w	#1000, r0
	mov.w	r0, @qt_ticks:24
	mov.b	#3, r0l			; carrier request + power lock
	mov.b	r0l, @qt_active:24
	mov.b	#1, r0l
	rts

.Lfc_oob:
	jsr	@vfo_load_rx:24
	jsr	@beep_error_tone:24
	mov.b	#1, r0l
	rts

.Lfc_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus modal_key[1] (0x402a4): _qt_modal_key
;   Input:  r0l = key code (0..31), r0h = phase (0=press, 1=short_rel,
;           2=long_hold, 3=multi_press).
;   Output: r0l = 1 (consumed) if carrier requested, else 0.
; ---------------------------------------------------------------------------
_qt_modal_key:
	mov.b	r0h, r1h		; preserve phase across qt_ensure_init
	jsr	@qt_ensure_init:24

	mov.b	@qt_active:24, r0l
	btst	#0, r0l
	beq	.Lmk_pass:8

	; Abort immediately on any fresh key press (phase 0), and suppress
	; its subsequent short-release so the abort tap has no side effect.
	cmp.b	#0, r1h
	bne	.Lmk_consume:8

	jsr	@qt_stop:24
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

.Lmk_consume:
	mov.b	#1, r0l
	rts

.Lmk_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02e670, jsr): _qt_seq_poll
;   Wraps tx_poll_data_ptt (0x02f0a6) at the top of tx_rx_sequencer_task.
;   Calls stock first so physical DATA PTT / carrier pin is sampled cleanly,
;   then maintains cw_spot_flags bit 1 while bit 0 is set unless any abort
;   condition or the 10-second timeout fires.
; ---------------------------------------------------------------------------
_qt_seq_poll:
	jsr	@tx_poll_data_ptt:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7

	jsr	@qt_ensure_init:24
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	beq	.Lsp_done:16
	btst	#0, r0l
	beq	.Lsp_unlock:16

	; Abort if physical DATA PTT / external tune key asserted.
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lsp_abort:16

	; Abort if Mic PTT, MOX, CW key, CAT TX, or rear TX-REQ asserted.
	mov.b	@mox_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lsp_abort:16

	mov.b	@cat_control_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_abort:16

	; Abort if [BAND] or [FAST] pressed (covers ft891_bandupdown which
	; intercepts keys 11/12 at 0xCE82 ahead of key-bus modal_key).
	mov.b	@debounced_key_matrix_1:24, r0l
	and.b	#0x18, r0l
	bne	.Lsp_abort:16

	; Abort if main VFO dial moved since Quick Tune started.
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@qt_enc1_snap:24, r1l
	cmp.b	r1l, r0l
	bne	.Lsp_abort:16

	; Abort on Hi-SWR (bit 4) or hardware SWR/PLL alarm (bit 6).
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x50, r0l
	bne	.Lsp_abort:8

	; Abort if ATAS, FC-50, or Service Alignment Mode becomes active.
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0x70, r0l
	bne	.Lsp_abort:8

	mov.b	@wait_tuner_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_abort:8

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_abort:8

	; Abort if TX sequencer entered lockout (states 10 or 11).
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Lsp_abort:8

	; Decrement 10.00 s timer once per 10 ms pulse (dial_motion_flags bit 0).
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lsp_key:8

	mov.w	@qt_ticks:24, r0
	cmp.w	#0, r0
	beq	.Lsp_abort:16
	dec.w	#1, r0
	mov.w	r0, @qt_ticks:24
	cmp.w	#0, r0
	beq	.Lsp_abort:16

.Lsp_key:
	mov.b	@cw_spot_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_spot_flags:24
	bra	.Lsp_done:8

.Lsp_abort:
	jsr	@qt_stop:24
.Lsp_unlock:
	; Task 2 may update the DAC before the sequencer runs again. Only
	; release the lock after stock has finished TX (including DCS tail).
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lsp_done:8
	mov.b	@io_phdr:24, r0l
	btst	#2, r0l
	bne	.Lsp_done:8
	mov.b	@wait_display_flags:24, r0l
	btst	#7, r0l
	bne	.Lsp_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @qt_active:24

.Lsp_done:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

qt_stop:
	sub.w	r0, r0
	mov.w	r0, @qt_ticks:24
	mov.b	#2, r0l			; keep power lock, stop requesting TX
	mov.b	r0l, @qt_active:24
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02bc42, jsr): _qt_power_cap
;   Wraps tx_power_cap_10w_for_tuner (0x02bd4c) inside tx_power_interp_cal_curve.
;   Input/Output: r0l = TX power in watts; preserves er1 (band cal ptr).
; ---------------------------------------------------------------------------
_qt_power_cap:
	jsr	@tx_power_cap_10w_for_tuner:24

	mov.w	r0, @-er7
	jsr	@qt_ensure_init:24
	mov.b	@qt_active:24, r0l
	btst	#1, r0l
	beq	.Lpc_restore:8

	mov.w	@er7+, r0
	cmp.b	#5, r0l
	bls	.Lpc_done:8
	mov.b	#5, r0l
	rts

.Lpc_restore:
	mov.w	@er7+, r0
.Lpc_done:
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02b3fa, jsr): _qt_meter_bar
;   Wraps meter_select_tx_display (0x02b458) inside meter_update_task.
;   Output: r0l = TX meter bar value, r1l = CAT meter value.
; ---------------------------------------------------------------------------
_qt_meter_bar:
	jsr	@qt_ensure_init:24
	mov.b	@qt_active:24, r0l
	btst	#0, r0l
	beq	.Lmb_stock:8

	mov.b	@tx_meter_swr_bar:24, r0l
	mov.b	@tx_meter_swr:24, r1l
	rts

.Lmb_stock:
	jmp	@meter_select_tx_display:24

; ---------------------------------------------------------------------------
; MAIN hook (0x022f5a, jsr): _qt_meter_badge
;   Wraps 3rd panel_format_function_label call (slot 2 = [C]) inside
;   panel_build_operating_payload. After stock returns, er2 = payload + 118.
;   While Quick Tune is transmitting, forces panel_meter_mode_byte (0xff2c2e)
;   and payload[12] (er2 - 106) low nibble to 2 (SWR), preserving TX & peak
;   bits so PANEL shows the SWR badge and dual-tx-meter auto-pairs SWR + PO.
; ---------------------------------------------------------------------------
_qt_meter_badge:
	jsr	@panel_format_function_label:24

	mov.l	er0, @-er7
	mov.l	er2, @-er7

	jsr	@qt_ensure_init:24
	mov.b	@qt_active:24, r0l
	btst	#0, r0l
	beq	.Lbg_done:8

	mov.b	@wait_display_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lbg_done:16

	mov.b	@panel_meter_mode_byte:24, r0l
	and.b	#0xf0, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @panel_meter_mode_byte:24
	sub.l	#106, er2		; payload + 118 - 106 = payload + 12
	mov.b	r0l, @er2

.Lbg_done:
	mov.l	@er7+, er2
	mov.l	@er7+, er0
	rts
