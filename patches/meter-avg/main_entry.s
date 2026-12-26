; FT-891 MAIN 01-10: Rolling Average Meter (Ghost Meter, patches/meter-avg).
;
; Original code (MIT). Menu 19-17 (METER AVG / CAT EX1917):
;   0 = OFF (default), 1 = RX, 2 = RX+PO (primary PO meter only).
;
; Observes meter_update_task (0x02a8ac) on real 10 ms update opportunities
; (dial_motion_flags bit 0), averages panel_meter_value (0xff2444) across a
; 1-second (100 x 10 ms) elapsed-time ring with 100 ms post-reset settling
; and 150 ms stale clear, and publishes 0 (hidden) or 1..99 (columns 0..98)
; into operating-frame payload byte 171 via Display Bus slot 4 (0x44310).

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/tx_bus_probe.inc"

	.global _ma_meter_hook
	.global _ma_display
	.global ma_menu_desc
	.global ma_menu_ops

; MAIN RAM layout at ma_state (0xff9700..0xff9787, 136 B)
	.equ MA_OFF_TAG,     0		; 0x4d ('M')
	.equ MA_OFF_VER,     1		; 0x01
	.equ MA_OFF_MODE,    2		; 0=OFF, 1=RX, 2=RX+PO
	.equ MA_OFF_COMP,    3		; ~mode
	.equ MA_OFF_LOAD,    4		; 0xa5 once quiet-RX FRAM load completed
	.equ MA_OFF_DIR,     5		; 0=idle, 1=RX, 2=TX PO
	.equ MA_OFF_SETTLE,  6		; 0..100 ms settling countdown
	.equ MA_OFF_STALE,   7		; 0..150 ms since last valid sample
	.equ MA_OFF_HEAD,    8		; 0..99 ring bucket index
	.equ MA_OFF_COUNT,   9		; 0..100 valid sample count
	.equ MA_OFF_SUM,     10		; u16 sum of valid samples (0..25500)
	.equ MA_OFF_HZ,      12		; u32 context rx_hz
	.equ MA_OFF_OMODE,   16		; u8 context operating_mode
	.equ MA_OFF_VFO,     17		; u8 context vfo_memory_mode_flags
	.equ MA_OFF_SPLIT,   18		; u8 context proc_eq_and_split_flags & 0x90
	.equ MA_OFF_MTR,     19		; u8 context tx_meter_select & 0x0f
	.equ MA_OFF_ACCUM,   20		; u8 0..9 ms remainder for 10 ms bucket roll
	.equ MA_OFF_PUB,     21		; u8 published byte: 0 hidden, 1..99 -> 0..98
	.equ MA_OFF_VALID,   22		; 13 B bitmap (bits 0..99), 1 B pad at 35
	.equ MA_OFF_RING,    36		; 100 B sample ring (36..135)

	.equ MA_TAG_MAGIC,   0x4d
	.equ MA_VER_CUR,     0x01
	.equ MA_LOAD_MAGIC,  0xa5
	.equ MA_SETTLE_MS,   100
	.equ MA_STALE_MS,    150
	.equ MA_MIN_SAMPLES, 10
	.equ MA_RING_LEN,    100

	.section .text
	.align 2

; ---------------------------------------------------------------------------
; Optional TX-Bus busy probe (preserves er1..er6, clobbers r0)
; ---------------------------------------------------------------------------
	TX_BUS_DEFINE_IS_BUSY ma_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Helper: ma_validate_ram
;   Returns r0l = mode (0..2) with C=1 if loaded & valid, else r0l = 0, C=0.
;   Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
ma_validate_ram:
	mov.b	@ma_state+MA_OFF_LOAD:24, r0l
	cmp.b	#MA_LOAD_MAGIC, r0l
	bne	.Lvr_bad:8
	mov.b	@ma_state+MA_OFF_TAG:24, r0l
	cmp.b	#MA_TAG_MAGIC, r0l
	bne	.Lvr_bad:8
	mov.b	@ma_state+MA_OFF_VER:24, r0l
	cmp.b	#MA_VER_CUR, r0l
	bne	.Lvr_bad:8
	mov.b	@ma_state+MA_OFF_MODE:24, r0l
	cmp.b	#2, r0l
	bhi	.Lvr_bad:8
	mov.b	r0l, r0h
	not.b	r0h
	mov.b	@ma_state+MA_OFF_COMP:24, r0l
	cmp.b	r0h, r0l
	bne	.Lvr_bad:8
	mov.b	@ma_state+MA_OFF_MODE:24, r0l
	orc	#0x01, ccr
	rts
.Lvr_bad:
	sub.b	r0l, r0l
	andc	#0xfe, ccr
	rts

; Store valid mode r0l (0..2) into RAM record. Preserves er1..er6, clobbers r0.
ma_write_ram:
	mov.b	r0l, r0h
	mov.b	#MA_TAG_MAGIC, r0l
	mov.b	r0l, @ma_state+MA_OFF_TAG:24
	mov.b	#MA_VER_CUR, r0l
	mov.b	r0l, @ma_state+MA_OFF_VER:24
	mov.b	r0h, @ma_state+MA_OFF_MODE:24
	not.b	r0h
	mov.b	r0h, @ma_state+MA_OFF_COMP:24
	rts

; ---------------------------------------------------------------------------
; Helper: ma_clear_window (er3 = ma_state)
;   Clears ring validity bitmap, head, count, sum, accum_ms, stale_ms, pub_byte.
;   Preserves er3..er6, clobbers er0..er2.
; ---------------------------------------------------------------------------
ma_clear_window:
	sub.l	er0, er0
	mov.w	r0, @(MA_OFF_HEAD:16, er3)	; head=0, count=0
	mov.w	r0, @(MA_OFF_SUM:16, er3)	; sum=0
	mov.b	r0l, @(MA_OFF_STALE:16, er3)
	mov.w	r0, @(MA_OFF_ACCUM:16, er3)	; accum=0, pub=0
	mov.l	er3, er1
	add.l	#MA_OFF_VALID, er1
	mov.b	#14, r2l			; 13 B bitmap + 1 B pad
.Lcw_loop:
	mov.b	r0l, @er1+
	dec.b	r2l
	bne	.Lcw_loop:8
	rts

; Full reset: clear window, active_dir=0, settle_ms=100.
ma_reset:
	sub.b	r0l, r0l
	mov.b	r0l, @(MA_OFF_DIR:16, er3)
	mov.b	#MA_SETTLE_MS, r0l
	mov.b	r0l, @(MA_OFF_SETTLE:16, er3)
	bra	ma_clear_window:16

; ---------------------------------------------------------------------------
; Helper: ma_get_eligible_dir
;   Input:  r0l = mode (0..2)
;   Output: r0l = 0 (blocked/ineligible), 1 (RX S-meter), 2 (TX PO primary)
;   Preserves er2..er6, clobbers er0, r1l.
; ---------------------------------------------------------------------------
ma_get_eligible_dir:
	mov.b	r0l, r1l		; save mode in r1l (caller-saved)
	beq	.Lged_no:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lged_no:16
	btst	#3, @panel_test_mode_flags:24
	bne	.Lged_no:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf8, r0l		; F-LIST and modal popup screens
	bne	.Lged_no:16
	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lged_no:16
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x82, r0l
	bne	.Lged_no:16
	btst	#7, @cw_edit_and_list_flags:24
	bne	.Lged_no:16
	btst	#1, @tuner_active_flags:24
	bne	.Lged_no:16
	btst	#7, @scan_status_flags:24
	bne	.Lged_no:16
	btst	#6, @vfo_temp_and_tx_flags:24
	bne	.Lged_no:16
	mov.w	@boot_mute:24, r0
	bne	.Lged_no:16
	mov.b	@wait_tuner_flags:24, r0l
	and.b	#0xe0, r0l
	bne	.Lged_no:16
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0xb0, r0l
	bne	.Lged_no:16
	btst	#6, @swr_display_flags:24
	bne	.Lged_no:16
	mov.b	@rx_busy_flags:24, r0l
	and.b	#0x18, r0l
	bne	.Lged_no:16
	bsr	ma_tx_bus_is_busy:16
	bne	.Lged_no:16

	btst	#7, @wait_display_flags:24
	bne	.Lged_tx:16

	; RX path: require idle sequencer and carrier gate off
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lged_no:16
	btst	#2, @io_phdr:24
	bne	.Lged_no:16
	mov.b	#1, r0l
	rts

.Lged_tx:
	cmp.b	#2, r1l			; RX+PO enabled?
	bne	.Lged_no:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l			; active TX only (clears CW hang/gate gaps)
	bne	.Lged_no:16
	btst	#2, @io_phdr:24		; TX RF carrier gate must be asserted
	beq	.Lged_no:16
	btst	#7, @tx_band_and_1750_flags:24	; out-of-band TX inhibit
	bne	.Lged_no:16
	mov.b	@tx_meter_select:24, r0l
	and.b	#0x0f, r0l		; PO (0) must be primary TX meter
	bne	.Lged_no:16
	mov.b	#2, r0l
	rts

.Lged_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Hook: 0x02a8ac (jsr meter_update_task)
;   Calls stock meter_update_task once, preserves all stock outputs and CCR.
; ---------------------------------------------------------------------------
_ma_meter_hook:
	jsr	@meter_update_task:24

	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.l	#ma_state, er3

	; One-time quiet RX FRAM load (never load on TX).
	mov.b	@(MA_OFF_LOAD:16, er3), r0l
	cmp.b	#MA_LOAD_MAGIC, r0l
	beq	.Lmh_loaded:16

	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lmh_reset_done:16
	mov.b	@wait_display_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Lmh_reset_done:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Lmh_reset_done:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lmh_reset_done:16
	mov.w	@boot_mute:24, r0
	bne	.Lmh_reset_done:16

	mov.w	#ma_fram_addr, r1
	mov.w	#4, r2
	jsr	@fram_read_block:24
	mov.l	#ma_state, er3
	mov.b	#MA_LOAD_MAGIC, r0l
	mov.b	r0l, @(MA_OFF_LOAD:16, er3)
	bsr	ma_validate_ram:16
	bcs	.Lmh_loaded:16
	sub.b	r0l, r0l
	bsr	ma_write_ram:16

.Lmh_loaded:
	bsr	ma_validate_ram:16
	bcc	.Lmh_reset_done:16
	bsr	ma_get_eligible_dir:16	; r0l = 0, 1 (RX), or 2 (TX PO)
	mov.b	r0l, r2l		; r2l = cur_dir
	beq	.Lmh_reset_done:16

	; Check context continuity (dir, freq, mode, vfo/mem, split, tx_meter).
	mov.b	@(MA_OFF_DIR:16, er3), r0l
	cmp.b	r2l, r0l
	bne	.Lmh_ctx_reset:16
	mov.l	@rx_hz:24, er0
	mov.l	@(MA_OFF_HZ:16, er3), er1
	cmp.l	er1, er0
	bne	.Lmh_ctx_reset:16
	mov.b	@operating_mode:24, r0l
	mov.b	@(MA_OFF_OMODE:16, er3), r1l
	cmp.b	r1l, r0l
	bne	.Lmh_ctx_reset:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	mov.b	@(MA_OFF_VFO:16, er3), r1l
	cmp.b	r1l, r0l
	bne	.Lmh_ctx_reset:16
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x90, r0l
	mov.b	@(MA_OFF_SPLIT:16, er3), r1l
	cmp.b	r1l, r0l
	bne	.Lmh_ctx_reset:16
	mov.b	@tx_meter_select:24, r0l
	and.b	#0x0f, r0l
	mov.b	@(MA_OFF_MTR:16, er3), r1l
	cmp.b	r1l, r0l
	beq	.Lmh_ctx_ok:16

.Lmh_ctx_reset:
	mov.b	r2l, @(MA_OFF_DIR:16, er3)
	bsr	ma_clear_window:16
	mov.b	#MA_SETTLE_MS, r0l
	mov.b	r0l, @(MA_OFF_SETTLE:16, er3)
	mov.l	@rx_hz:24, er0
	mov.l	er0, @(MA_OFF_HZ:16, er3)
	mov.b	@operating_mode:24, r0l
	mov.b	r0l, @(MA_OFF_OMODE:16, er3)
	mov.b	@vfo_memory_mode_flags:24, r0l
	mov.b	r0l, @(MA_OFF_VFO:16, er3)
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x90, r0l
	mov.b	r0l, @(MA_OFF_SPLIT:16, er3)
	mov.b	@tx_meter_select:24, r0l
	and.b	#0x0f, r0l
	mov.b	r0l, @(MA_OFF_MTR:16, er3)
	bra	.Lmh_done:16

.Lmh_reset_done:
	bsr	ma_reset:16
	bra	.Lmh_done:16

.Lmh_ctx_ok:
	; Elapsed ms delta (u8) in r2l.
	mov.b	@tick_elapsed_delta:24, r2l

	; Post-reset 100 ms settling discard.
	mov.b	@(MA_OFF_SETTLE:16, er3), r0l
	beq	.Lmh_settled:16
	cmp.b	r0l, r2l
	bhs	.Lmh_settle_end:8
	sub.b	r2l, r0l
	mov.b	r0l, @(MA_OFF_SETTLE:16, er3)
	bra	.Lmh_done:16
.Lmh_settle_end:
	sub.b	r0l, r0l
	mov.b	r0l, @(MA_OFF_SETTLE:16, er3)

.Lmh_settled:
	; Check stale timeout (16-bit add prevents u8 wrap on large deltas).
	mov.b	@(MA_OFF_STALE:16, er3), r0l
	extu.w	r0
	mov.b	r2l, r1l
	extu.w	r1
	add.w	r1, r0
	cmp.w	#MA_STALE_MS, r0
	blo	.Lmh_not_stale:16
	bsr	ma_clear_window:16
	mov.b	#MA_SETTLE_MS, r0l
	mov.b	r0l, @(MA_OFF_SETTLE:16, er3)
	bra	.Lmh_done:16
.Lmh_not_stale:
	mov.b	r0l, @(MA_OFF_STALE:16, er3)

	; Advance elapsed 10 ms buckets once at least one sample has locked phase.
	mov.b	@(MA_OFF_COUNT:16, er3), r0l
	beq	.Lmh_maybe_sample:16

	mov.b	@(MA_OFF_ACCUM:16, er3), r0l
	extu.w	r0
	mov.b	r2l, r1l
	extu.w	r1
	add.w	r1, r0			; r0 = accum + dt
.Lmh_age_loop:
	cmp.w	#10, r0
	blo	.Lmh_age_save:16
	add.w	#-10, r0
	mov.w	r0, @-er7		; save remaining accum

	; head = (head + 1) % 100
	mov.b	@(MA_OFF_HEAD:16, er3), r1l
	inc.b	r1l
	cmp.b	#MA_RING_LEN, r1l
	blo	.Lmh_head_ok:8
	sub.b	r1l, r1l
.Lmh_head_ok:
	mov.b	r1l, @(MA_OFF_HEAD:16, er3)

	; Check if expired bucket was valid; if so clear bit, sum -= old, count--.
	bsr	ma_bucket_bit:16	; er1 = &valid[head>>3], r0h = bitmask, r2h = head
	mov.b	@er1, r0l
	and.b	r0h, r0l
	beq	.Lmh_age_next:8
	not.b	r0h
	mov.b	@er1, r0l
	and.b	r0h, r0l
	mov.b	r0l, @er1

	sub.l	er1, er1
	mov.b	r2h, r1l
	add.l	er3, er1
	mov.b	@(MA_OFF_RING:16, er1), r0l
	extu.w	r0
	mov.w	@(MA_OFF_SUM:16, er3), r1
	sub.w	r0, r1
	mov.w	r1, @(MA_OFF_SUM:16, er3)
	mov.b	@(MA_OFF_COUNT:16, er3), r0l
	dec.b	r0l
	mov.b	r0l, @(MA_OFF_COUNT:16, er3)

.Lmh_age_next:
	mov.w	@er7+, r0
	bra	.Lmh_age_loop:16

.Lmh_age_save:
	mov.b	r0l, @(MA_OFF_ACCUM:16, er3)

.Lmh_maybe_sample:
	; Sample only on real 10 ms meter_update_task opportunities (dial_motion_flags bit 0).
	btst	#0, @dial_motion_flags:24
	beq	.Lmh_compute_pub:16

	mov.b	@(MA_OFF_COUNT:16, er3), r0l
	bne	.Lmh_write_bucket:8
	sub.b	r0l, r0l
	mov.b	r0l, @(MA_OFF_ACCUM:16, er3)	; phase-lock on first valid sample

.Lmh_write_bucket:
	mov.b	@(MA_OFF_HEAD:16, er3), r1l
	bsr	ma_bucket_bit:16	; er1 = &valid[head>>3], r0h = bitmask, r2h = head
	mov.b	@er1, r0l
	and.b	r0h, r0l
	beq	.Lmh_new_slot:8

	; Bucket already valid: subtract previous byte before overwriting.
	sub.l	er1, er1
	mov.b	r2h, r1l
	add.l	er3, er1
	mov.b	@(MA_OFF_RING:16, er1), r0l
	extu.w	r0
	mov.w	@(MA_OFF_SUM:16, er3), r1
	sub.w	r0, r1
	mov.w	r1, @(MA_OFF_SUM:16, er3)
	bra	.Lmh_store_val:8

.Lmh_new_slot:
	mov.b	@er1, r0l
	or.b	r0h, r0l
	mov.b	r0l, @er1
	mov.b	@(MA_OFF_COUNT:16, er3), r0l
	inc.b	r0l
	mov.b	r0l, @(MA_OFF_COUNT:16, er3)

.Lmh_store_val:
	sub.l	er2, er2
	mov.b	@(MA_OFF_HEAD:16, er3), r2l
	add.l	er3, er2
	mov.b	@panel_meter_value:24, r0l
	mov.b	r0l, @(MA_OFF_RING:16, er2)
	extu.w	r0
	mov.w	@(MA_OFF_SUM:16, er3), r1
	add.w	r0, r1
	mov.w	r1, @(MA_OFF_SUM:16, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(MA_OFF_STALE:16, er3)

.Lmh_compute_pub:
	mov.b	@(MA_OFF_COUNT:16, er3), r1l
	cmp.b	#MA_MIN_SAMPLES, r1l
	blo	.Lmh_hide:16

	; Exact rounded average columns: round(sum * 98 / (256 * count))
	; = (sum * 98 + count * 128) / (count * 256)
	mov.w	@(MA_OFF_SUM:16, er3), r0
	mov.w	#98, r2
	mulxu.w	r2, er0			; er0 = sum * 98 (0..2,499,000)
	mov.b	r1l, r1h
	sub.b	r1l, r1l		; r1 = count * 256 (2560..25600)
	mov.w	r1, r2
	shlr.w	r2			; r2 = count * 128
	extu.l	er2
	add.l	er2, er0		; er0 = sum * 98 + count * 128
	divxu.w	r1, er0			; r0 = cols (0..98)
	cmp.w	#98, r0
	bls	.Lmh_cols_ok:8
	mov.w	#98, r0
.Lmh_cols_ok:
	inc.b	r0l			; 1..99 encodes 0..98 columns
	mov.b	r0l, @(MA_OFF_PUB:16, er3)
	bra	.Lmh_done:8

.Lmh_hide:
	sub.b	r0l, r0l
	mov.b	r0l, @(MA_OFF_PUB:16, er3)

.Lmh_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; Helper: ma_bucket_bit
;   Input:  r1l = bucket index (0..99), er3 = ma_state
;   Output: er1 = &ma_state.valid[idx>>3], r0h = (1 << (idx & 7)), r2h = idx
;   Preserves er3..er6.
ma_bucket_bit:
	mov.b	r1l, r2h
	mov.b	r1l, r0l
	and.b	#7, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(ma_bit_mask:32, er0), r0h
	shlr.b	r1l
	shlr.b	r1l
	shlr.b	r1l
	extu.w	r1
	extu.l	er1
	add.l	er3, er1
	add.l	#MA_OFF_VALID, er1
	rts

; ---------------------------------------------------------------------------
; Display Bus Slot 4 callback (0x44310):
;   ER1 points to opcode 0x20 immediately before the 182-byte payload.
;   Writes payload byte 171 (@(172:16, er1)): 0 = hidden, 1..99 = cols 0..98.
;   Re-checks direction, overrides, TX gate, and frame displayed scale.
;   Preserves er4..er7; may clobber er0..er3 and CCR.
; ---------------------------------------------------------------------------
_ma_display:
	mov.l	er1, er3		; save frame pointer in er3
	bsr	ma_validate_ram:16
	bcc	.Lmd_hide:16
	bsr	ma_get_eligible_dir:16	; r0l = 0, 1 (RX), 2 (TX PO)
	mov.b	r0l, r2l
	beq	.Lmd_hide:16

	mov.b	@ma_state+MA_OFF_DIR:24, r0l
	cmp.b	r2l, r0l
	bne	.Lmd_hide:16

	mov.b	@ma_state+MA_OFF_PUB:24, r2h
	beq	.Lmd_hide:16
	cmp.b	#99, r2h
	bhi	.Lmd_hide:16

	; Verify frame's op_meter_mode (payload byte 12 -> @(13:16, er3)) agrees!
	mov.b	@(13:16, er3), r0l
	cmp.b	#1, r2l
	bne	.Lmd_chk_tx:8
	btst	#4, r0l			; RX must have TX bit 4 == 0
	bne	.Lmd_hide:16
	bra	.Lmd_emit:8
.Lmd_chk_tx:
	and.b	#0x17, r0l		; TX PO must have bit 4 == 1 and scale == 0
	cmp.b	#0x10, r0l
	bne	.Lmd_hide:16

.Lmd_emit:
	mov.b	r2h, @(172:16, er3)
	rts
.Lmd_hide:
	sub.b	r0l, r0l
	mov.b	r0l, @(172:16, er3)
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callback (Menu 19-17 METER AVG / CAT EX1917)
;   Preserves er4..er6 and SP; may clobber er0..er3 and CCR.
; ---------------------------------------------------------------------------
ma_menu_ops:
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmmo_commit:8
	cmp.b	#MB_OP_SET, r0l
	bne	.Lmmo_get:8

	cmp.b	#2, r0h
	bhi	.Lmmo_get:8
	mov.b	r0h, r2l
	mov.b	@ma_state+MA_OFF_LOAD:24, r0l
	cmp.b	#MA_LOAD_MAGIC, r0l
	bne	.Lmmo_get:8
	mov.b	r2l, r0l
	bsr	ma_write_ram:16
	mov.l	#ma_state, er3
	bsr	ma_reset:16
	bra	.Lmmo_get:8

.Lmmo_commit:
	bsr	ma_validate_ram:16
	bcc	.Lmmo_get:8
	mov.w	#ma_fram_addr, r1
	mov.w	#4, r2
	mov.l	#ma_state, er3
	jsr	@fram_write_block:24

.Lmmo_get:
	bsr	ma_validate_ram:16
	rts

; ---------------------------------------------------------------------------
; Read-only data
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC ma_menu_desc, MB_KIND_ENUM, 0, 0, 2, 1, ma_labels, ma_menu_ops, "METER AVG      "
ma_labels:
	.ascii	"OFF       RX        RX+PO     "
ma_bit_mask:
	.byte	0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80
