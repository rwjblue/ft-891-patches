; FT-891 MAIN 01-10: Speed-tracking CW semi-break-in hang delay (patches/cw-hang).
;
; Original code (MIT). No PANEL, DSP, or Lifecycle Bus changes.
; Menu 19-16 (CW HANG / EX1916): 0 = FIXED (default), 1 = AUTO.
;
; When AUTO is enabled for a proven live electronic-keyer paddle episode in
; simplex CW/CW-R with 07-08 SEMI, Break-In ON, and 07-12 PC KEYING OFF,
; returns min(1500, 8 * floor(1200 / WPM)) ms at the sequencer hang-load site
; (0x02ea7c). All other sources and overlaps tail-call stock cw_get_bkin_delay.

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/tx_bus_probe.inc"

	.global _ch_keyer_hook
	.global _ch_tx_poll_hook
	.global _ch_hang_hook
	.global cw_hang_menu_desc
	.global cw_hang_menu_ops

; RAM layout at ch_state (0xff9660..0xff9667, 8 B)
	.equ CH_OFF_TAG,    0		; 0x48 ('H')
	.equ CH_OFF_VER,    1		; 0x01
	.equ CH_OFF_MODE,   2		; 0 = FIXED, 1 = AUTO
	.equ CH_OFF_COMP,   3		; ~mode (0xff or 0xfe)
	.equ CH_OFF_LOAD,   4		; 0xa5 after one-time quiet-RX FRAM load
	.equ CH_OFF_LIVE,   5		; 1 iff episode proven from live elekey paddle
	.equ CH_OFF_VETO,   6		; 1 iff competing/non-live source latched
	.equ CH_OFF_PRE,    7		; transient pre-call flag across keyer task

	.equ CH_TAG_MAGIC,  0x48
	.equ CH_VER_CUR,    0x01
	.equ CH_LOAD_MAGIC, 0xa5

	.section .text
	.align 2

; ---------------------------------------------------------------------------
; Optional TX-Bus busy probe (preserves er1..er6, clobbers r0)
; ---------------------------------------------------------------------------
	TX_BUS_DEFINE_IS_BUSY ch_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Helper: ch_has_competing
;   Returns r0l = 1 (Z=0) if any non-live / competing TX source is active,
;   else r0l = 0 (Z=1). Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
ch_has_competing:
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
	bsr	ch_tx_bus_is_busy:16	; Quick Tune / SWR Sweep
	bne	.Lcomp_yes:16
	sub.b	r0l, r0l		; Z=1 -> no competing source
	rts
.Lcomp_yes:
	mov.b	#1, r0l			; Z=0 -> competing source active
	rts

; ---------------------------------------------------------------------------
; Helper: ch_is_eligible_config
;   Returns r0l = 1 (Z=0) iff simplex CW/CW-R, 07-12 PC KEYING OFF,
;   07-08 SEMI, Break-In ON, Keyer ON, and 04-01 in ELEKEY-A..ACS (2..5).
;   Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
ch_is_eligible_config:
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

; ---------------------------------------------------------------------------
; Helper: ch_is_clean_rx
;   Returns r0l = 1 (Z=0) iff sequencer is idle, relay & carrier gate off,
;   physical KEY contacts released, no pending keyer state, no competing src.
;   Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
ch_is_clean_rx:
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lcrx_no:16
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
	bsr	ch_has_competing:16
	bne	.Lcrx_no:16
	mov.b	#1, r0l
	rts
.Lcrx_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: ch_validate_ram_record
;   Returns r0l = current valid mode (0 or 1) with C=1 if valid & loaded,
;   else r0l = 0 with C=0. Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
ch_validate_ram_record:
	mov.b	@ch_state+CH_OFF_LOAD:24, r0l
	cmp.b	#CH_LOAD_MAGIC, r0l
	bne	.Lrec_bad:8
	mov.b	@ch_state+CH_OFF_TAG:24, r0l
	cmp.b	#CH_TAG_MAGIC, r0l
	bne	.Lrec_bad:8
	mov.b	@ch_state+CH_OFF_VER:24, r0l
	cmp.b	#CH_VER_CUR, r0l
	bne	.Lrec_bad:8
	mov.b	@ch_state+CH_OFF_MODE:24, r0l
	cmp.b	#1, r0l
	bhi	.Lrec_bad:8
	mov.b	r0l, r0h
	not.b	r0h
	mov.b	@ch_state+CH_OFF_COMP:24, r0l
	cmp.b	r0h, r0l
	bne	.Lrec_bad:8
	mov.b	@ch_state+CH_OFF_MODE:24, r0l
	orc	#0x01, ccr		; C=1 -> valid
	rts
.Lrec_bad:
	sub.b	r0l, r0l
	andc	#0xfe, ccr		; C=0 -> invalid/unloaded
	rts

; Helper: ch_write_ram_record
;   Stores tagged, versioned mode (r0l: 0 or 1) + complement into RAM.
;   Preserves er1..er6, clobbers r0.
ch_write_ram_record:
	mov.b	r0l, r0h
	mov.b	#CH_TAG_MAGIC, r0l
	mov.b	r0l, @ch_state+CH_OFF_TAG:24
	mov.b	#CH_VER_CUR, r0l
	mov.b	r0l, @ch_state+CH_OFF_VER:24
	mov.b	r0h, @ch_state+CH_OFF_MODE:24
	not.b	r0h
	mov.b	r0h, @ch_state+CH_OFF_COMP:24
	rts

; Helper: ch_latch_veto (clobbers r0l)
ch_latch_veto:
	mov.b	#1, r0l
	mov.b	r0l, @ch_state+CH_OFF_VETO:24
	sub.b	r0l, r0l
	mov.b	r0l, @ch_state+CH_OFF_LIVE:24
	rts

; ---------------------------------------------------------------------------
; Hook 1: 0x02a90e (jsr cw_paddle_keyer_task)
;   Checks playback and competing sources BEFORE stock can clear them, calls
;   cw_paddle_keyer_task once with stock inputs/CCR, then qualifies an
;   idle-to-first-keyed-element live electronic-keyer paddle start while
;   preserving stock outputs and CCR.
; ---------------------------------------------------------------------------
_ch_keyer_hook:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	sub.b	r0l, r0l
	mov.b	r0l, @ch_state+CH_OFF_PRE:24

	bsr	ch_has_competing:16
	bne	.Lkh_veto:8
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Lkh_veto:8

	mov.b	@cw_keyer_state:24, r0l
	bne	.Lkh_call:8

	; Keyer was idle before stock call.
	mov.b	#0x80, r0l
	mov.b	r0l, @ch_state+CH_OFF_PRE:24

	mov.b	@ch_state+CH_OFF_VETO:24, r0l
	bne	.Lkh_call:8
	btst	#0, @cw_keyer_ctrl_flags:24	; key-down must be clear before start
	bne	.Lkh_call:8
	mov.b	@io_port2:24, r0l
	and.b	#0x0c, r0l
	cmp.b	#0x0c, r0l		; physical KEY contact must be asserted
	beq	.Lkh_call:8
	bsr	ch_is_eligible_config:16
	beq	.Lkh_call:8
	mov.b	#0x81, r0l
	mov.b	r0l, @ch_state+CH_OFF_PRE:24
	bra	.Lkh_call:8

.Lkh_veto:
	bsr	ch_latch_veto:16

.Lkh_call:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3

	jsr	@cw_paddle_keyer_task:24

	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.b	@ch_state+CH_OFF_PRE:24, r1l
	sub.b	r0l, r0l
	mov.b	r0l, @ch_state+CH_OFF_PRE:24
	btst	#7, r1l
	beq	.Lkh_done:8

	mov.b	@cw_keyer_state:24, r0l
	beq	.Lkh_done:8		; stayed idle

	cmp.b	#1, r0l
	bne	.Lkh_post_veto:8	; states 6/7/8 (straight key or BUG manual)
	btst	#0, @cw_keyer_ctrl_flags:24
	beq	.Lkh_post_veto:8
	bsr	ch_is_eligible_config:16
	beq	.Lkh_post_veto:8

	btst	#0, r1l			; fresh physical paddle start?
	beq	.Lkh_done:8		; iambic continuation leaves ch_live intact
	mov.b	@ch_state+CH_OFF_VETO:24, r0l
	bne	.Lkh_done:8
	mov.b	#1, r0l
	mov.b	r0l, @ch_state+CH_OFF_LIVE:24
	bra	.Lkh_done:8

.Lkh_post_veto:
	bsr	ch_latch_veto:16

.Lkh_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; Hook 2: 0x02e674 (jsr tx_poll_tx_req)
;   Calls tx_poll_tx_req first, then latches conflicting sources before
;   arbitration, resets live/veto only at clean RX, and performs the one-time
;   FRAM settings load on the first quiet RX pass. Preserves stock outputs/CCR.
; ---------------------------------------------------------------------------
_ch_tx_poll_hook:
	jsr	@tx_poll_tx_req:24

	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	bsr	ch_has_competing:16
	bne	.Ltp_veto:8
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Ltp_veto:8
	mov.b	r0l, r0l
	beq	.Ltp_check_rx:8

	; Active TX/hang/teardown (states 1..9): veto if config became ineligible.
	bsr	ch_is_eligible_config:16
	bne	.Ltp_done:8

.Ltp_veto:
	bsr	ch_latch_veto:16
	bra	.Ltp_done:8

.Ltp_check_rx:
	bsr	ch_is_clean_rx:16
	beq	.Ltp_done:8

	; Clean RX: reset episode state.
	sub.b	r0l, r0l
	mov.b	r0l, @ch_state+CH_OFF_LIVE:24
	mov.b	r0l, @ch_state+CH_OFF_VETO:24

	; One-time FRAM load on the first quiet RX pass.
	mov.b	@ch_state+CH_OFF_LOAD:24, r0l
	cmp.b	#CH_LOAD_MAGIC, r0l
	beq	.Ltp_done:8

	mov.w	#ch_fram_addr, r1
	mov.w	#4, r2
	mov.l	#ch_state, er3
	jsr	@fram_read_block:24

	mov.b	#CH_LOAD_MAGIC, r0l
	mov.b	r0l, @ch_state+CH_OFF_LOAD:24
	bsr	ch_validate_ram_record:16
	bcs	.Ltp_done:8
	sub.b	r0l, r0l		; corrupt/erased -> default FIXED (0)
	bsr	ch_write_ram_record:16

.Ltp_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; Hook 3: 0x02ea7c (jsr cw_get_bkin_delay)
;   Returns min(1500, 8 * floor(1200 / WPM)) in r0 only for a proven eligible
;   live-paddle AUTO episode. Never accesses FRAM. Otherwise tail-calls stock.
; ---------------------------------------------------------------------------
_ch_hang_hook:
	stm.l	er1-er3, @-er7

	bsr	ch_validate_ram_record:16
	bcc	.Lhh_stock:16
	cmp.b	#1, r0l			; AUTO enabled?
	bne	.Lhh_stock:16

	mov.b	@ch_state+CH_OFF_LIVE:24, r0l
	cmp.b	#1, r0l
	bne	.Lhh_stock:16
	mov.b	@ch_state+CH_OFF_VETO:24, r0l
	bne	.Lhh_stock:16
	btst	#5, @cw_spot_flags:24	; CW TX active in sequencer
	beq	.Lhh_stock:16

	bsr	ch_has_competing:16
	bne	.Lhh_stock:16
	bsr	ch_is_eligible_config:16
	beq	.Lhh_stock:16

	mov.b	@active_cw_speed_wpm:24, r1l
	cmp.b	#4, r1l
	blo	.Lhh_stock:16
	cmp.b	#60, r1l
	bhi	.Lhh_stock:16

	; Compute min(1500, 8 * floor(1200 / wpm)) using 32/16 unsigned division.
	mov.l	#1200, er0
	extu.w	r1
	divxu.w	r1, er0			; r0 = floor(1200 / wpm) (20..300)
	shll.w	#2, r0
	shll.w	r0			; r0 = 8 * floor(1200 / wpm) (160..2400)
	cmp.w	#1500, r0
	bls	.Lhh_ret:8
	mov.w	#1500, r0
.Lhh_ret:
	ldm.l	@er7+, er1-er3
	rts

.Lhh_stock:
	ldm.l	@er7+, er1-er3
	jmp	@cw_get_bkin_delay:24

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callback (Menu 19-16 CW HANG / CAT EX1916)
;   Preserves er4..er6 and SP; may clobber er0..er3 and CCR.
;   Rejects SET and COMMIT during TX, pending keying, or before initial load.
; ---------------------------------------------------------------------------
cw_hang_menu_ops:
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	cmp.b	#MB_OP_SET, r0l
	bne	.Lmo_get:8

	; MB_OP_SET: r0h = candidate value (0 or 1)
	cmp.b	#1, r0h
	bhi	.Lmo_get:8
	mov.b	r0h, r1l
	mov.b	@ch_state+CH_OFF_LOAD:24, r0l
	cmp.b	#CH_LOAD_MAGIC, r0l
	bne	.Lmo_get:8
	bsr	ch_is_clean_rx:16
	beq	.Lmo_get:8
	mov.b	r1l, r0l
	bsr	ch_write_ram_record:16
	bra	.Lmo_get:8

.Lmo_commit:
	bsr	ch_validate_ram_record:16
	bcc	.Lmo_get:8
	bsr	ch_is_clean_rx:16
	beq	.Lmo_get:8
	mov.w	#ch_fram_addr, r1
	mov.w	#4, r2
	mov.l	#ch_state, er3
	jsr	@fram_write_block:24

.Lmo_get:
	bsr	ch_validate_ram_record:16
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 descriptor & 10-byte option labels
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC cw_hang_menu_desc, MB_KIND_ENUM, 0, 0, 1, 1, cw_hang_labels, cw_hang_menu_ops, "CW HANG        "
cw_hang_labels:
	.ascii	"FIXED     AUTO      "
