; FT-891 MAIN 01-10: Progressive Main VFO Dial Acceleration (patches/vfo-accel).
;
; Original code (MIT). No PANEL, DSP, timer ISR, or Lifecycle Bus changes.
; Menu 19-15 (VFO ACCEL / CAT EX1915): 0 = OFF (default), 1 = ON.
;
; Hooks (all 4-byte stock jsr sites):
;   0x0015ce (jsr scope_sweep_task)           -> _va_tick_hook
;   0x00b528 (jsr main_dial_handler)          -> _va_dial_hook
;   0x00b6a4 (jsr vfo_rx_step_by_dial)        -> _va_step_hook
;   0x026222 (jsr panel_encoders_sync_baseline)-> _va_resync_hook (ISR-safe)

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"

	.global _va_tick_hook
	.global _va_dial_hook
	.global _va_step_hook
	.global _va_resync_hook
	.global vfo_accel_menu_desc
	.global vfo_accel_menu_ops

; MAIN RAM layout at va_state (0xff9620..0xff9637, 24 B)
	.equ VA_OFF_TAG,        0	; 0x56 ('V')
	.equ VA_OFF_VER,        1	; 0x01
	.equ VA_OFF_ENABLED,    2	; 0 = OFF, 1 = ON
	.equ VA_OFF_COMP,       3	; ~enabled
	.equ VA_OFF_LOAD,       4	; 0xa5 after first quiet-RX FRAM load
	.equ VA_OFF_IN_PHYS,    5	; 0xa5 ONLY while inside main_dial_handler
	.equ VA_OFF_RESYNC,     6	; 1 written by ISR-safe PANEL resync hook
	.equ VA_OFF_TIER,       7	; 0 = 1x, 1 = 2x, 2 = 4x
	.equ VA_OFF_DIR,        8	; 0 = none, 1 = up, 2 = down
	.equ VA_OFF_HI2,        9	; consecutive same-dir intervals >= 160 cnt/s
	.equ VA_OFF_HI4,        10	; consecutive same-dir intervals >= 360 cnt/s
	.equ VA_OFF_DT,         11	; elapsed ms since last accepted report (0..80)
	.equ VA_OFF_CTX_OMODE,  12	; last RX operating_mode & 0x0f
	.equ VA_OFF_CTX_VFO,    13	; last proc_eq_and_split_flags & 0x80
	.equ VA_OFF_CTX_BAND,   14	; last vfo_band_indices
	.equ VA_OFF_CTX_VALID,  15	; 1 when post-step context snapshot is armed
	.equ VA_OFF_CTX_HZ,     16	; u32 BE last RX VFO frequency in Hz
	.equ VA_OFF_ORIG,       20	; saved stock cat_main_dial_steps around step
	.equ VA_OFF_PAD,        21	; 3 bytes padding -> 24 B total

	.equ VA_TAG_MAGIC,      0x56
	.equ VA_VER_CUR,        0x01
	.equ VA_LOAD_MAGIC,     0xa5
	.equ VA_PHYS_MAGIC,     0xa5
	.equ VA_IDLE_MS,        80
	.equ VA_MAX_EXTRA,      16
	.equ VA_MAX_BOOSTED,    127

	.equ VFO_REC_OMODE_OFF, 0x00
	.equ VFO_REC_CLAR_OFF,  0x02
	.equ VFO_REC_HZ_OFF,    0x4a

	.section .text
	.align 2

; ---------------------------------------------------------------------------
; Shared guard walker and optional TX-Bus busy probe
; ---------------------------------------------------------------------------
	RX_GUARD_DEFINE_WALKER va_rx_guard_walk
	TX_BUS_DEFINE_IS_BUSY va_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Helper: va_validate_ram
;   Returns r0l = enabled (0..1) with C=1 if loaded & valid, else r0l=0, C=0.
;   Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
va_validate_ram:
	mov.b	@va_state+VA_OFF_LOAD:24, r0l
	cmp.b	#VA_LOAD_MAGIC, r0l
	bne	.Lvr_bad:8
	mov.b	@va_state+VA_OFF_TAG:24, r0l
	cmp.b	#VA_TAG_MAGIC, r0l
	bne	.Lvr_bad:8
	mov.b	@va_state+VA_OFF_VER:24, r0l
	cmp.b	#VA_VER_CUR, r0l
	bne	.Lvr_bad:8
	mov.b	@va_state+VA_OFF_ENABLED:24, r0l
	cmp.b	#1, r0l
	bhi	.Lvr_bad:8
	mov.b	r0l, r0h
	not.b	r0h
	mov.b	@va_state+VA_OFF_COMP:24, r0l
	cmp.b	r0h, r0l
	bne	.Lvr_bad:8
	mov.b	@va_state+VA_OFF_ENABLED:24, r0l
	orc	#0x01, ccr
	rts
.Lvr_bad:
	sub.b	r0l, r0l
	andc	#0xfe, ccr
	rts

; Write valid enabled value r0l (0..1) into RAM record. Preserves er1..er6.
va_write_ram:
	mov.b	r0l, r0h
	mov.b	#VA_TAG_MAGIC, r0l
	mov.b	r0l, @va_state+VA_OFF_TAG:24
	mov.b	#VA_VER_CUR, r0l
	mov.b	r0l, @va_state+VA_OFF_VER:24
	mov.b	r0h, @va_state+VA_OFF_ENABLED:24
	not.b	r0h
	mov.b	r0h, @va_state+VA_OFF_COMP:24
	rts

; ---------------------------------------------------------------------------
; Helper: va_reset_history
;   Clears tier, dir, hi2, hi4, ctx_valid, and saturates dt_ms to 80.
;   Preserves er1..er6, clobbers r0.
; ---------------------------------------------------------------------------
va_reset_history:
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_TIER:24
	mov.b	r0l, @va_state+VA_OFF_DIR:24
	mov.b	r0l, @va_state+VA_OFF_HI2:24
	mov.b	r0l, @va_state+VA_OFF_HI4:24
	mov.b	r0l, @va_state+VA_OFF_CTX_VALID:24
	mov.b	#VA_IDLE_MS, r0l
	mov.b	r0l, @va_state+VA_OFF_DT:24
	rts

; ---------------------------------------------------------------------------
; Helper: va_consume_resync
;   If ISR PANEL resync flag is set, clears it and resets history.
;   Returns r0l = 1 (Z=0) if resync occurred, else 0 (Z=1). Preserves er1..er6.
; ---------------------------------------------------------------------------
va_consume_resync:
	mov.b	@va_state+VA_OFF_RESYNC:24, r0l
	beq	.Lcr_none:8
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_RESYNC:24
	bsr	va_reset_history:16
	mov.b	#1, r0l
	rts
.Lcr_none:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: va_get_rx_vfo_ptr
;   Returns er1 = &vfo_a_record (proc_eq_and_split_flags bit 7 == 0)
;              or &vfo_b_record (bit 7 == 1).
;   Preserves er0, er2..er6.
; ---------------------------------------------------------------------------
va_get_rx_vfo_ptr:
	mov.l	#vfo_a_record, er1
	btst	#7, @proc_eq_and_split_flags:24
	beq	.Lgv_done:8
	mov.l	#vfo_b_record, er1
.Lgv_done:
	rts

; ---------------------------------------------------------------------------
; Helper: va_is_tx_busy
;   Returns r0l = 1 (Z=0) if TX / TX-Bus busy (block FRAM mutation), else 0.
;   Preserves er1..er6, clobbers er0, er2, er3 -> preserves er2..er3 via macro.
; ---------------------------------------------------------------------------
va_is_tx_busy:
	RX_GUARD_CALL_PRESERVE_ER23 va_tx_idle_guards, va_rx_guard_walk
	beq	.Ltb_yes:8
	btst	#0, @vfo_temp_and_tx_flags:24
	bne	.Ltb_yes:8
	bsr	va_tx_bus_is_busy:16
	bne	.Ltb_yes:8
	sub.b	r0l, r0l
	rts
.Ltb_yes:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: va_is_eligible
;   Returns r0l = 1 (Z=0) iff feature is ON and radio is on the normal,
;   unlocked, simplex, plain-VFO RX screen in SSB or CW with [FAST] off and
;   Clarifier inactive. Preserves er4..er6; clobbers er0..er3.
; ---------------------------------------------------------------------------
va_is_eligible:
	bsr	va_validate_ram:16
	bcc	.Lel_no:16
	mov.b	r0l, r0l
	beq	.Lel_no:16

	btst	#3, @boot_link_ready_flags:24
	beq	.Lel_no:16

	mov.l	#va_elig_guards, er2
	bsr	va_rx_guard_walk:16
	beq	.Lel_no:16

	bsr	va_tx_bus_is_busy:16
	bne	.Lel_no:16

	; Check authoritative RX VFO record: Clarifier inactive & SSB/CW only (0..3).
	bsr	va_get_rx_vfo_ptr:16
	mov.b	@(VFO_REC_CLAR_OFF:16, er1), r0l
	and.b	#0x80, r0l
	bne	.Lel_no:8
	mov.b	@(VFO_REC_OMODE_OFF:16, er1), r0l
	and.b	#0x0f, r0l
	cmp.b	#3, r0l
	bhi	.Lel_no:8

	mov.b	#1, r0l
	rts
.Lel_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: va_check_context
;   If CTX_VALID is set, compares current RX (omode, vfo_sel, band, rx_hz)
;   against snapshot; resets history on any mismatch.
;   Preserves er4..er6; clobbers er0..er2.
; ---------------------------------------------------------------------------
va_check_context:
	mov.b	@va_state+VA_OFF_CTX_VALID:24, r0l
	beq	.Lcc_ok:16

	bsr	va_get_rx_vfo_ptr:16
	mov.b	@(VFO_REC_OMODE_OFF:16, er1), r0l
	and.b	#0x0f, r0l
	mov.b	@va_state+VA_OFF_CTX_OMODE:24, r0h
	cmp.b	r0h, r0l
	bne	.Lcc_reset:8

	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	@va_state+VA_OFF_CTX_VFO:24, r0h
	cmp.b	r0h, r0l
	bne	.Lcc_reset:8

	mov.b	@vfo_band_indices:24, r0l
	mov.b	@va_state+VA_OFF_CTX_BAND:24, r0h
	cmp.b	r0h, r0l
	bne	.Lcc_reset:8

	mov.l	@(VFO_REC_HZ_OFF:16, er1), er0
	mov.l	@va_state+VA_OFF_CTX_HZ:24, er2
	cmp.l	er2, er0
	bne	.Lcc_reset:8
.Lcc_ok:
	rts
.Lcc_reset:
	bra	va_reset_history:16

; ---------------------------------------------------------------------------
; Helper: va_snapshot_context
;   Records current RX (omode, vfo_sel, band, rx_hz) and arms CTX_VALID = 1.
;   Preserves er4..er6; clobbers er0..er1.
; ---------------------------------------------------------------------------
va_snapshot_context:
	bsr	va_get_rx_vfo_ptr:16
	mov.b	@(VFO_REC_OMODE_OFF:16, er1), r0l
	and.b	#0x0f, r0l
	mov.b	r0l, @va_state+VA_OFF_CTX_OMODE:24

	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	r0l, @va_state+VA_OFF_CTX_VFO:24

	mov.b	@vfo_band_indices:24, r0l
	mov.b	r0l, @va_state+VA_OFF_CTX_BAND:24

	mov.l	@(VFO_REC_HZ_OFF:16, er1), er0
	mov.l	er0, @va_state+VA_OFF_CTX_HZ:24

	mov.b	#1, r0l
	mov.b	r0l, @va_state+VA_OFF_CTX_VALID:24
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x0015ce): jsr scope_sweep_task -> _va_tick_hook
;   Calls stock scope_sweep_task once, performs one-time quiet-RX FRAM load,
;   accumulates scheduler tick_elapsed_delta (saturating at 80 ms), and
;   invalidates history on >=80 ms idle, PANEL resync, exclusion, or retune.
;   Preserves stock return registers (er0..er3) and CCR.
; ---------------------------------------------------------------------------
_va_tick_hook:
	jsr	@scope_sweep_task:24
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	bsr	va_consume_resync:16

	; One-time quiet-RX FRAM load on boot.
	mov.b	@va_state+VA_OFF_LOAD:24, r0l
	cmp.b	#VA_LOAD_MAGIC, r0l
	beq	.Ltk_loaded:16

	btst	#3, @boot_link_ready_flags:24
	beq	.Ltk_done:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Ltk_done:16
	bsr	va_is_tx_busy:16
	bne	.Ltk_done:16

	mov.w	#va_fram_addr, r1
	mov.w	#4, r2
	mov.l	#va_state, er3
	jsr	@fram_read_block:24

	mov.b	#VA_LOAD_MAGIC, r0l
	mov.b	r0l, @va_state+VA_OFF_LOAD:24
	bsr	va_validate_ram:16
	bcs	.Ltk_load_ok:8
	sub.b	r0l, r0l
	bsr	va_write_ram:16
.Ltk_load_ok:
	bsr	va_reset_history:16
	bra	.Ltk_done:16

.Ltk_loaded:
	; Accumulate scheduler elapsed ms once per pass, saturating at 80 ms.
	mov.b	@va_state+VA_OFF_DT:24, r0l
	extu.w	r0
	mov.b	@tick_elapsed_delta:24, r1l
	extu.w	r1
	add.w	r1, r0
	cmp.w	#VA_IDLE_MS, r0
	blo	.Ltk_dt_ok:8
	bsr	va_reset_history:16
	bra	.Ltk_done:16
.Ltk_dt_ok:
	mov.b	r0l, @va_state+VA_OFF_DT:24

	; Invalidate immediately on any exclusion or context change even with no dial motion.
	bsr	va_is_eligible:16
	beq	.Ltk_inval:8
	bsr	va_check_context:16
	bra	.Ltk_done:8
.Ltk_inval:
	bsr	va_reset_history:16

.Ltk_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; Hook 2 (0x00b528): jsr main_dial_handler -> _va_dial_hook
;   Marks physical origin ONLY while main_dial_handler executes, and only when
;   pre-dispatch normal-RX eligibility holds. Preserves entry/return regs & CCR.
; ---------------------------------------------------------------------------
_va_dial_hook:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	bsr	va_consume_resync:16
	bsr	va_is_eligible:16
	beq	.Ldh_inelig:8
	bsr	va_check_context:16
	mov.b	#VA_PHYS_MAGIC, r0l
	mov.b	r0l, @va_state+VA_OFF_IN_PHYS:24
	bra	.Ldh_call:8
.Ldh_inelig:
	bsr	va_reset_history:16
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_IN_PHYS:24

.Ldh_call:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3

	jsr	@main_dial_handler:24

	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_IN_PHYS:24
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1
	rts

; ---------------------------------------------------------------------------
; Hook 3 (0x00b6a4): jsr vfo_rx_step_by_dial -> _va_step_hook
;   When physical origin is armed and still eligible at the step, temporarily
;   substitutes the boosted magnitude in cat_main_dial_steps around stock
;   vfo_rx_step_by_dial, restores the original magnitude before returning, and
;   snapshots post-step context. CAT/mic/excluded callers pass straight through.
; ---------------------------------------------------------------------------
_va_step_hook:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.b	@va_state+VA_OFF_IN_PHYS:24, r0l
	cmp.b	#VA_PHYS_MAGIC, r0l
	bne	.Lsh_passthrough:16

	bsr	va_consume_resync:16
	bne	.Lsh_passthrough:16

	bsr	va_is_eligible:16
	beq	.Lsh_reset_pass:16

	bsr	va_check_context:16

	mov.b	@cat_main_dial_steps:24, r2l	; r2l = orig count
	mov.b	r2l, r0l
	beq	.Lsh_reset_pass:16
	cmp.b	#128, r0l			; ambiguous 0x80 or >=128: leave stock
	bhs	.Lsh_reset_pass:16

	mov.b	r2l, @va_state+VA_OFF_ORIG:24

	; Determine direction: 1 = up (bit 2 clear), 2 = down (bit 2 set).
	mov.b	#1, r2h
	btst	#2, @band_step_flags:24
	beq	.Lsh_dir_ok:8
	mov.b	#2, r2h
.Lsh_dir_ok:
	; Check first movement, reversal, zero interval, or >= 80 ms idle.
	mov.b	@va_state+VA_OFF_DIR:24, r0l
	cmp.b	r2h, r0l
	bne	.Lsh_restart:16
	mov.b	@va_state+VA_OFF_DT:24, r3l	; r3l = dt_ms
	beq	.Lsh_restart:16
	cmp.b	#VA_IDLE_MS, r3l
	bhs	.Lsh_restart:16

	; Valid same-direction interval (1 <= dt <= 79, 1 <= count <= 127).
	; rate_lhs (r0) = count * 100 (100..12700)
	mov.b	r2l, r0l
	mov.b	#100, r0h
	mulxu.b	r0h, r0				; r0 = count * 100

	; Update hi2: rate_lhs >= 16 * dt (160 counts/s)
	mov.b	r3l, r1l
	mov.b	#16, r1h
	mulxu.b	r1h, r1
	cmp.w	r1, r0
	blo	.Lsh_clr_hi2:8
	mov.b	@va_state+VA_OFF_HI2:24, r1l
	cmp.b	#2, r1l
	bhs	.Lsh_chk_hi4:8
	inc.b	r1l
	mov.b	r1l, @va_state+VA_OFF_HI2:24
	bra	.Lsh_chk_hi4:8
.Lsh_clr_hi2:
	sub.b	r1l, r1l
	mov.b	r1l, @va_state+VA_OFF_HI2:24

.Lsh_chk_hi4:
	; Update hi4: rate_lhs >= 36 * dt (360 counts/s)
	mov.b	r3l, r1l
	mov.b	#36, r1h
	mulxu.b	r1h, r1
	cmp.w	r1, r0
	blo	.Lsh_clr_hi4:8
	mov.b	@va_state+VA_OFF_HI4:24, r1l
	cmp.b	#2, r1l
	bhs	.Lsh_tier_upd:8
	inc.b	r1l
	mov.b	r1l, @va_state+VA_OFF_HI4:24
	bra	.Lsh_tier_upd:8
.Lsh_clr_hi4:
	sub.b	r1l, r1l
	mov.b	r1l, @va_state+VA_OFF_HI4:24

.Lsh_tier_upd:
	; Update tier with hysteresis. r0 still holds count * 100, r3l = dt.
	mov.b	@va_state+VA_OFF_TIER:24, r3h	; r3h = current tier (0..2)
	beq	.Lsh_from_t0:8
	cmp.b	#1, r3h
	beq	.Lsh_from_t1:8

	; Currently tier 2 (4x): < 120 -> 1x; < 270 -> 2x; else stay 4x.
	mov.b	r3l, r1l
	mov.b	#12, r1h
	mulxu.b	r1h, r1
	cmp.w	r1, r0
	blo	.Lsh_set_t0:16
	mov.b	r3l, r1l
	mov.b	#27, r1h
	mulxu.b	r1h, r1
	cmp.w	r1, r0
	blo	.Lsh_set_t1:16
	bra	.Lsh_tier_done:16

.Lsh_from_t0:
	; Currently tier 0 (1x): hi4 >= 2 -> 4x; hi2 >= 2 -> 2x; else stay 1x.
	mov.b	@va_state+VA_OFF_HI4:24, r1l
	cmp.b	#2, r1l
	bhs	.Lsh_set_t2:16
	mov.b	@va_state+VA_OFF_HI2:24, r1l
	cmp.b	#2, r1l
	bhs	.Lsh_set_t1:16
	bra	.Lsh_tier_done:16

.Lsh_from_t1:
	; Currently tier 1 (2x): < 120 -> 1x; hi4 >= 2 -> 4x; else stay 2x.
	mov.b	r3l, r1l
	mov.b	#12, r1h
	mulxu.b	r1h, r1
	cmp.w	r1, r0
	blo	.Lsh_set_t0:8
	mov.b	@va_state+VA_OFF_HI4:24, r1l
	cmp.b	#2, r1l
	bhs	.Lsh_set_t2:8
	bra	.Lsh_tier_done:8

.Lsh_set_t0:
	sub.b	r3h, r3h
	bra	.Lsh_store_tier:8
.Lsh_set_t1:
	mov.b	#1, r3h
	bra	.Lsh_store_tier:8
.Lsh_set_t2:
	mov.b	#2, r3h
.Lsh_store_tier:
	mov.b	r3h, @va_state+VA_OFF_TIER:24

.Lsh_tier_done:
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_DT:24	; reset elapsed ms for next interval

	; Compute boosted magnitude: r2l = orig (1..127), r3h = tier (0..2).
	mov.b	r2l, r0l
	extu.w	r0				; r0 = orig
	mov.b	r3h, r3h
	beq	.Lsh_apply:8			; tier 0 -> extra = 0
	mov.w	r0, r1				; r1 = orig (extra for 2x)
	cmp.b	#1, r3h
	beq	.Lsh_cap_extra:8
	add.w	r0, r1				; 2 * orig
	add.w	r0, r1				; 3 * orig (extra for 4x)
.Lsh_cap_extra:
	cmp.w	#VA_MAX_EXTRA, r1
	bls	.Lsh_add_extra:8
	mov.w	#VA_MAX_EXTRA, r1
.Lsh_add_extra:
	add.w	r1, r0				; r0 = orig + extra
	cmp.w	#VA_MAX_BOOSTED, r0
	bls	.Lsh_apply:8
	mov.w	#VA_MAX_BOOSTED, r0
	bra	.Lsh_apply:8

.Lsh_restart:
	sub.b	r0l, r0l
	mov.b	r0l, @va_state+VA_OFF_TIER:24
	mov.b	r0l, @va_state+VA_OFF_HI2:24
	mov.b	r0l, @va_state+VA_OFF_HI4:24
	mov.b	r0l, @va_state+VA_OFF_DT:24
	mov.b	r2h, @va_state+VA_OFF_DIR:24
	mov.b	r2l, r0l			; unboosted orig

.Lsh_apply:
	mov.b	r0l, @cat_main_dial_steps:24

	; Restore exact stock entry registers & CCR and invoke vfo_rx_step_by_dial.
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3

	jsr	@vfo_rx_step_by_dial:24

	; Save stock return registers & CCR, restore original magnitude, snapshot context.
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.b	@va_state+VA_OFF_ORIG:24, r0l
	mov.b	r0l, @cat_main_dial_steps:24
	bsr	va_snapshot_context:16

	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

.Lsh_reset_pass:
	bsr	va_reset_history:16
.Lsh_passthrough:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	jmp	@vfo_rx_step_by_dial:24

; ---------------------------------------------------------------------------
; Hook 4 (0x026222): jsr panel_encoders_sync_baseline -> _va_resync_hook
;   Runs inside vector_rxi5 ISR on PANEL 0xf0 resync. Uses word-aligned stack
;   saves, preserves all registers & CCR, and sets only the 1-byte resync flag.
; ---------------------------------------------------------------------------
_va_resync_hook:
	jsr	@panel_encoders_sync_baseline:24
	stm.l	er0-er1, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	mov.b	#1, r0l
	mov.b	r0l, @va_state+VA_OFF_RESYNC:24
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er1
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callback: vfo_accel_menu_ops
;   r0l = op (MB_OP_GET=0, MB_OP_SET=1, MB_OP_COMMIT=2), r0h = value.
;   Preserves ER4..ER6 and SP; may clobber ER0..ER3 and CCR.
; ---------------------------------------------------------------------------
vfo_accel_menu_ops:
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmop_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmop_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmop_commit:8
	sub.b	r0l, r0l
	rts

.Lmop_get:
	bsr	va_validate_ram:16
	rts

.Lmop_set:
	mov.b	r0h, r1l			; requested value (0..1)
	cmp.b	#1, r1l
	bhi	.Lmop_get:8
	bsr	va_is_tx_busy:16
	bne	.Lmop_get:8
	mov.b	r1l, r0l
	bsr	va_write_ram:16
	mov.b	#VA_LOAD_MAGIC, r0l
	mov.b	r0l, @va_state+VA_OFF_LOAD:24
	bsr	va_reset_history:16
	mov.b	r1l, r0l
	rts

.Lmop_commit:
	bsr	va_is_tx_busy:16
	bne	.Lmop_get:8
	bsr	va_validate_ram:16
	bcs	.Lmop_commit_write:8
	sub.b	r0l, r0l
	bsr	va_write_ram:16
	mov.b	#VA_LOAD_MAGIC, r0l
	mov.b	r0l, @va_state+VA_OFF_LOAD:24
.Lmop_commit_write:
	mov.w	#va_fram_addr, r1
	mov.w	#4, r2
	mov.l	#va_state, er3
	jsr	@fram_write_block:24
	bsr	va_reset_history:16
	mov.b	@va_state+VA_OFF_ENABLED:24, r0l
	rts

; ---------------------------------------------------------------------------
; Read-only data: guard tables & Menu Bus ABI 1 descriptor (19-15 VFO ACCEL)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

va_tx_idle_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARD_END

	.align 2
va_elig_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_SCREEN_BASE
	RX_GUARDS_BG_BUSY
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x01
	RX_GUARD_ENTRY vfo_memory_mode_flags, 0x7e
	RX_GUARD_ENTRY fast_and_lock_flags, 0xa0
	RX_GUARD_ENTRY proc_eq_and_split_flags, 0x10
	RX_GUARD_ENTRY quick_dial_rounding_flags, 0xd0
	RX_GUARD_ENTRY scope_sweep_state, 0xff
	RX_GUARD_END

	MENU_BUS_DESC vfo_accel_menu_desc, MB_KIND_BOOL, 0, 0, 1, 1, 0, vfo_accel_menu_ops, "VFO ACCEL      "
