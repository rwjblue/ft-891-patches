; FT-891 MAIN 01-10: Menu Bus (Group 19, MBH1) integration + FKM2 owner for shift-multi.
;
; Keeps shift-multi independently installable without menu-bus: every MBH1 call
; checks both "MBB1" (0x51180) and "MBH1" (0x51184) first.
; FRAM 0x5804..0x5806 reuses magic 'B' (0x42) + preserved reserved byte + slot_k (0..95).
	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global sm_ensure_loaded_cold
	.global sm_has_mbh1
	.global sm_in_menu_browse_mb
	.global sm_chord_bind_mb
	.global save_dial_mb
	.global sm_dispatch_mb
	.global sm_toast_mb
	.global sm_preview_mb
	.global sm_preview_mods
	.global fk_multi_valid_impl
	.global fk_multi_owner_impl
	.global fk_multi_bind_impl

; Cold loader for ensure_loaded (sm_ram_magic != 0x1d1e).
; Accepts 'S' + valid, 'B' + slot_k < 96, or 'M' + valid (migrating 'M'+0x84 -> 0xa5).
; Preserves er1..er6; clobbers er0.
sm_ensure_loaded_cold:
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#sm_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x53, r0l		; 'S' (explicit v0.5+ record)
	beq	.Lelc_check_s:8
	cmp.b	#0x42, r0l		; 'B' (Menu Bus 19-xx slot_k record)
	beq	.Lelc_check_b:8
	cmp.b	#0x4d, r0l		; 'M' (legacy v0.4 record)
	bne	.Lelc_seed:8

	mov.b	@sm_ram_shift:24, r0l
	cmp.b	#0xa0, r0l		; v0.4 never wrote MODS codes (0xa0..0xbf) under 'M'
	blo	.Lelc_m_chk84:8
	cmp.b	#0xbf, r0l
	bls	.Lelc_seed:8
.Lelc_m_chk84:
	cmp.b	#0x84, r0l		; legacy default 16-01 -> migrate to TOOL:PWR
	bne	.Lelc_check_s:8
	mov.b	#0xa5, r0l
	mov.b	r0l, @sm_ram_shift:24
	bra	.Lelc_mark:8

.Lelc_check_b:
	mov.b	@sm_ram_shift:24, r0l
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Lelc_seed:8
	bra	.Lelc_mark:8

.Lelc_check_s:
	mov.b	@sm_ram_shift:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lelc_seed:8
	bra	.Lelc_mark:8

.Lelc_seed:
	sub.b	r0l, r0l
	mov.b	r0l, @sm_ram_buf:24
	mov.b	#0xca, r0l
	mov.b	r0l, @sm_ram_buf+1:24
	mov.b	#0xa5, r0l
	mov.b	r0l, @sm_ram_shift:24

.Lelc_mark:
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	mov.w	#0x1d1e, r0
	mov.w	r0, @sm_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	rts

; Check whether both MBB1 (0x51180) and MBH1 (0x51184) markers are present.
; Output: r0l = 1 (Z=0) if available, 0 (Z=1) otherwise. Preserves er1..er6.
sm_has_mbh1:
	mov.l	@menu_bus_abi:24, er0
	cmp.l	#MENU_BUS_ABI_MAGIC, er0
	bne	.Lsm_mbh_no:8
	mov.l	@menu_bus_helper_abi:24, er0
	cmp.l	#MENU_BUS_HELPER_MAGIC, er0
	bne	.Lsm_mbh_no:8
	mov.b	#1, r0l
	rts
.Lsm_mbh_no:
	sub.b	r0l, r0l
	rts

; Check whether live Menu index in r0l (>= 0x9f) is an installed Menu 19-xx row.
; Output: r0l = 1 (Z=0) if installed Menu 19-xx, else 0 (Z=1). Preserves er4..er6.
sm_in_menu_browse_mb:
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	blo	.Lsm_mbh_no:8
	mov.b	r0l, r2l
	bsr	sm_has_mbh1:16
	beq	.Lsm_mbh_no:8
	mov.b	r2l, r0l
	jsr	@mb_api_live_to_slot:24	; er0 = desc, r1l = slot_k
	mov.l	er0, er0
	beq	.Lsm_mbh_no:8
	mov.b	#1, r0l
	rts

; Persist ['B', preserved_reserved_byte, r1h=slot_k] to FRAM 0x5804..0x5806 and RAM.
save_dial_mb:
	jsr	@ensure_loaded:24
	mov.b	#0x42, r0l		; 'B'
	mov.b	r0l, @sm_ram_buf:24
	mov.b	r1h, @sm_ram_shift:24
	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#sm_ram_buf, er3
	jmp	@fram_write_block:24

; Bind current Menu 19-xx browse row (menu_selected_index >= 0x9f) via [F] + push MULTI.
; Output: r0l = 1 (Z=0) if saved, 0 (Z=1) if invalid/MBH1 absent. Preserves er4..er6.
sm_chord_bind_mb:
	bsr	sm_has_mbh1:16
	beq	.Lsm_mbh_no:8
	mov.b	@menu_selected_index:24, r0l
	jsr	@mb_api_live_to_slot:24	; er0 = desc, r1l = slot_k
	mov.l	er0, er0
	beq	.Lsm_mbh_no:8
	mov.b	r1l, r1h		; r1h = slot_k
	bsr	save_dial_mb:16
	mov.b	#1, r0l
	rts

; Dispatch Shift MULTI turn for a Menu 19-xx binding (sm_ram_buf[0] == 'B', slot_k in r1h).
; Read-only rows are a safe no-op on turn (opened via [F] + push MULTI instead).
; Output: r0l = 1 (Z=0) if stepped/valid (caller arms toast with tag 0x9f), 0 (Z=1) if no-op.
sm_dispatch_mb:
	bsr	sm_has_mbh1:16
	beq	.Lsm_mbh_no:16
	mov.b	@sm_ram_shift:24, r0l
	jsr	@mb_api_get_desc:24
	mov.l	er0, er0
	beq	.Lsm_mbh_no:16
	mov.b	@(MB_OFF_KIND_FLAGS:16, er0), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY -> no-op on turn
	bne	.Lsm_mbh_no:16
	mov.b	@sm_ram_shift:24, r0l
	jmp	@mb_api_step_and_commit:24

; Render Shift MULTI toast for tag 0x9f (er3 = 28-byte toast buffer).
; Output: r0l = 1 (Z=0) if rendered, 0 (Z=1) to fall through to stock.
sm_toast_mb:
	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x42, r0l		; 'B'
	bne	.Lsm_mbh_no:16
	bsr	sm_has_mbh1:16
	beq	.Lsm_mbh_no:16
	mov.b	@sm_ram_shift:24, r0l
	jmp	@mb_api_format_toast:24

; Render [F]-hold preview for Menu 19-xx binding (er2 = &payload[45], 11 chars).
; Writes first 11 chars of desc->title if installed, else "19-XX N/A  ".
sm_preview_mb:
	mov.l	er2, @-er7
	bsr	sm_has_mbh1:16
	beq	.Lpmb_na:8
	mov.b	@sm_ram_shift:24, r0l
	jsr	@mb_api_get_desc:24
	mov.l	er0, er0
	beq	.Lpmb_na:8
	mov.l	@er7+, er2
	add.l	#MB_OFF_TITLE, er0
	mov.b	#11, r1l
.Lpmb_cp:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lpmb_cp:8
	rts
.Lpmb_na:
	mov.l	@er7+, er2
	mov.l	#.Lna_str, er0
	mov.b	#11, r1l
.Lpmb_na_cp:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lpmb_na_cp:8
	rts

; Render [F]-hold preview for MODS code (0xa0..0xbf, excluding 0xa5).
; Input: r0l = code, er2 = &payload[45] (11 chars remaining after "MLT:").
sm_preview_mods:
	mov.l	er2, @-er7
	mov.l	@fp_marker:24, er1
	cmp.l	#0x46504131, er1	; FPA1
	bne	.Lspm_na:8
	sub.b	r0h, r0h		; read-only label lookup
	jsr	@fp_action:24
	mov.l	er1, er1
	beq	.Lspm_na:8
	mov.l	@er7+, er2
	adds	#1, er1			; skip length byte, copy 5-char label
	mov.b	#5, r0h
.Lspm_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lspm_cp:8
	rts
.Lspm_na:
	mov.l	@er7+, er2
	mov.b	#'N', r0l
	mov.b	r0l, @er2+
	mov.b	#'/', r0l
	mov.b	r0l, @er2+
	mov.b	#'A', r0l
	mov.b	r0l, @er2+
	rts

; ---------------------------------------------------------------------------
; FKM2 owner implementations (jumped to from fixed 12-byte table at 0x46a00).
; ---------------------------------------------------------------------------

; fk_multi_valid (0x46a00):
;   Input:  r0l = encoded entry; if r0l == 0xf0, r0h = Menu 19 slot_k (0..95).
;   Output: r0l = 1 (Z=0) if eligible, 0 (Z=1) if denied. Preserves er2..er6.
fk_multi_valid_impl:
	cmp.b	#0xf0, r0l
	bne	.Lfmv_stock:8
	cmp.b	#MENU_BUS_MAX_SLOTS, r0h
	bhs	.Lfmv_no:8
	mov.l	er2, @-er7
	mov.b	r0h, r2l
	bsr	sm_has_mbh1:16
	beq	.Lfmv_pop_no:8
	mov.b	r2l, r0l
	jsr	@mb_api_get_desc:24
	mov.l	er0, er0
	beq	.Lfmv_pop_no:8
	mov.l	@er7+, er2
	mov.b	#1, r0l
	rts
.Lfmv_pop_no:
	mov.l	@er7+, er2
.Lfmv_no:
	sub.b	r0l, r0l
	rts
.Lfmv_stock:
	jmp	@entry_is_valid:24

; fk_multi_bind (0x46a08): on-panel MODS -> F+MULTI (any durable MODS code 0xa0..0xbf).
fk_multi_bind_impl:
	cmp.b	#0xa0, r1h
	blo	.Lfmb_no:8
	cmp.b	#0xbf, r1h
	bhi	.Lfmb_no:8
	jsr	@save_dial:24
	mov.b	#1, r0l
	rts
.Lfmb_no:
	sub.b	r0l, r0l
	rts

; fk_multi_owner (0x46a04):
;   Input:  r1h = validated entry, 0xf0 (Menu 19 write with slot_k in r1l), or 0xff (read).
;   Output: r0l = effective entry (or 0xf0 with r0h = slot_k for Menu 19), 0xfe BUSY, 0xff SAVE.
;   Caller (fk.s) preserves er4..er6; stack budget <= 28 B.
fk_multi_owner_impl:
	mov.w	r1, r4
	mov.l	#cat_cmd_buffer+48, er6
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lcold:16
	; Warm cache: validate RAM state across all discriminators
	; ('S' explicit, 'B' Menu Bus, 'M' legacy/migrated, 0x00 unpersisted default).
	mov.l	#sm_ram_buf, er3
	bsr	.Lram_valid:16
	beq	.Lfailed:16
	mov.l	@sm_ram_buf:24, er5
	and.l	#0xffffff00, er5	; exclude toast state
	mov.l	er5, @er6
	mov.l	er5, @(4, er6)		; live snapshot for drift check
	cmp.b	#0xff, r4h
	beq	.Lresult:16
	mov.b	@(4, er6), r0l
	beq	.Lwarm_uninit:8
	; Persisted 'S', 'B', or 'M': map migrated ('M', res, 0xa5) back to FRAM ('M', res, 0x84).
	cmp.b	#0x4d, r0l
	bne	.Lwarm_cmp:8
	mov.b	@(6, er6), r0l
	cmp.b	#0xa5, r0l
	bne	.Lwarm_cmp:8
	and.l	#0xffff0000, er5
	or.l	#0x00008400, er5
.Lwarm_cmp:
	bsr	.Lcompare:16
	bne	.Lfailed:16
	bra	.Lwarm_live:8
.Lwarm_uninit:
	; Unpersisted default (0x00): confirm FRAM is stably invalid/uninitialized.
	sub.l	er5, er5
	bsr	.Lcompare:16
	mov.l	@er6, er5
	mov.l	er6, er3
	bsr	.Lfram_valid:16
	bne	.Lfailed:16
	bsr	.Lcompare:16
	bne	.Lfailed:16
.Lwarm_live:
	mov.l	@(4, er6), er5
	bsr	.Llive_matches:16
	bne	.Lfailed:16
	mov.l	er5, @er6		; restore effective RAM triple
	bra	.Lloaded:8

.Lcold:
	; Read into unused CAT staging bytes without touching RAM on read/no-op.
	sub.l	er5, er5
	bsr	.Lcompare:16
	mov.l	@er6, er5
	mov.l	er6, er3
	bsr	.Lfram_valid:16
	beq	.Lcold_invalid:8
	; Migrate legacy ('M', res, 0x84) -> effective 0xa5 in staging.
	mov.b	@er6, r0l
	cmp.b	#0x4d, r0l
	bne	.Lloaded:8
	mov.b	@(2, er6), r0l
	cmp.b	#0x84, r0l
	bne	.Lloaded:8
	mov.b	#0xa5, r0l
	mov.b	r0l, @(2, er6)
	bra	.Lloaded:8
.Lcold_invalid:
	bsr	.Lcompare:16
	bne	.Lfailed:16
	mov.l	#0x00caa500, er5	; unpersisted default including reserved byte
	mov.l	er5, @er6

.Lloaded:
	cmp.b	#0xff, r4h
	beq	.Lresult:16
	cmp.b	#0xf0, r4h		; Menu Bus write (slot_k in r4l)?
	beq	.Lwrite_mb:8
	; Non-Menu-Bus write: zero-write no-op ONLY if current magic != 'B' AND val == r4h.
	mov.b	@er6, r0l
	cmp.b	#0x42, r0l
	beq	.Lprep_stock:8
	mov.b	@(2, er6), r0l
	cmp.b	r4h, r0l
	beq	.Lresult:16
.Lprep_stock:
	; Upgrade to explicit 'S' record, preserving reserved byte at +49.
	mov.b	#0x53, r0l
	mov.b	r0l, @er6
	mov.b	r4h, @(2, er6)
	bra	.Ldo_write:8

.Lwrite_mb:
	; Menu Bus write: zero-write no-op ONLY if current magic == 'B' AND slot_k == r4l.
	mov.b	@er6, r0l
	cmp.b	#0x42, r0l
	bne	.Lprep_mb:8
	mov.b	@(2, er6), r0l
	cmp.b	r4l, r0l
	beq	.Lresult:16
.Lprep_mb:
	mov.b	#0x42, r0l		; 'B', preserving reserved byte at +49
	mov.b	r0l, @er6
	mov.b	r4l, @(2, er6)

.Ldo_write:
	mov.l	@er6, er5		; independent expected triple [magic, res, val, 0]
	and.l	#0xffffff00, er5
	jsr	@fk_idle:24
	beq	.Lbusy:8
	; Prime cold cache in RAM only (preserving sm_ram_toast_entry at +3).
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	beq	.Lsave:8
	mov.w	@er6, r0
	mov.w	r0, @sm_ram_buf:24
	mov.b	@(2, er6), r0l
	mov.b	r0l, @sm_ram_buf+2:24
	mov.w	#0x1d1e, r0
	mov.w	r0, @sm_ram_magic:24
.Lsave:
	cmp.b	#0xf0, r4h
	beq	.Lsave_mb:8
	mov.w	r4, r1
	jsr	@save_dial:24
	bra	.Lverify_save:8
.Lsave_mb:
	mov.b	r4l, r1h		; slot_k
	bsr	save_dial_mb:16
.Lverify_save:
	bsr	.Lcompare:16
	bne	.Luncertain:8
	bsr	.Llive_matches:16
	bne	.Luncertain:8
.Lresult:
	mov.b	@er6, r0l
	cmp.b	#0x42, r0l		; 'B' -> (r0l=0xf0, r0h=slot_k)
	bne	.Lres_stock:8
	mov.b	@(2, er6), r0h
	mov.b	#0xf0, r0l
	rts
.Lres_stock:
	mov.b	@(2, er6), r0l
.Lreturn:
	rts
.Lbusy:
	mov.b	#0xfe, r0l
	rts
.Luncertain:
	sub.w	r0, r0			; reload on next use; no rollback claim
	mov.w	r0, @sm_ram_magic:24
.Lfailed:
	mov.b	#0xff, r0l
	rts

.Llive_matches:
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lreturn:8
	mov.l	@sm_ram_buf:24, er0
	and.l	#0xffffff00, er0
	cmp.l	er5, er0
	rts

; Validate live RAM cache: 'S'+valid, 'B'+slot_k<96, 'M'+valid (not 0x84), or 0x00+0xa5.
.Lram_valid:
	mov.b	@er3+, r0l
	adds	#1, er3
	cmp.b	#0x53, r0l
	beq	.Lv_entry:8
	cmp.b	#0x42, r0l
	beq	.Lv_mb:8
	cmp.b	#0x4d, r0l
	bne	.Lv_zero:8
	mov.b	@er3, r0l
	cmp.b	#0x84, r0l
	beq	.Linvalid:8
	jmp	@entry_is_valid:24
.Lv_zero:
	cmp.b	#0x00, r0l
	bne	.Linvalid:8
	mov.b	@er3, r0l
	cmp.b	#0xa5, r0l
	bne	.Linvalid:8
	mov.b	#1, r0l
	rts

; Validate persisted FRAM record: 'S'+valid, 'B'+slot_k<96, or 'M'+valid (excluding 0xa5).
.Lfram_valid:
	mov.b	@er3+, r0l
	adds	#1, er3
	cmp.b	#0x53, r0l
	beq	.Lv_entry:8
	cmp.b	#0x42, r0l
	beq	.Lv_mb:8
	cmp.b	#0x4d, r0l
	bne	.Linvalid:8
	mov.b	@er3, r0l
	cmp.b	#0xa0, r0l
	blo	.Lv_entry:8
	cmp.b	#0xbf, r0l
	bls	.Linvalid:8
.Lv_entry:
	mov.b	@er3, r0l
	jmp	@entry_is_valid:24
.Lv_mb:
	mov.b	@er3, r0l
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhs	.Linvalid:8
	mov.b	#1, r0l
	rts
.Linvalid:
	sub.b	r0l, r0l
	rts

; Z iff all three bytes match ER5.
.Lcompare:
	mov.l	er5, er0
	not.l	er0
	and.l	#0xffffff00, er0
	mov.l	er0, @er6
	mov.l	er6, er3
	mov.w	#0x5804, r1
	mov.w	#3, r2
	jsr	@fram_read_block:24
	mov.l	@er6, er0
	cmp.l	er5, er0
	rts

	.section .rodata
.Lna_str:
	.ascii	"19-XX N/A  "
