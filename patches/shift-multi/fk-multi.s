; FKM2. Called by Menu Favorites' FK handler after its idle RX gate, and by
; Function Pages (0x46a08) for on-panel MODS -> F+MULTI binding.
;   +0 (0x46a00): fk_multi_valid — R0L = encoded entry, Z set if denied.
;   +4 (0x46a04): fk_multi_owner — R1H = validated entry or ff (read).
;                 Return effective entry, fe BUSY or ff SAVE. ER4..6 saved by caller.
;   +8 (0x46a08): fk_multi_bind  — R1H = validated MODS code (0xa5).
;                 Return R0L = 1 if saved, 0 if denied. Preserves ER4..6.
	.h8300sx
	.text
	.align 2
	.global fk_multi_valid, fk_multi_owner, fk_multi_bind
fk_multi_valid:
	jmp @entry_is_valid:24
fk_multi_owner:
	jmp @fk_multi_owner_impl:24
fk_multi_bind:
	jmp @fk_multi_bind_impl:24

fk_multi_bind_impl:
	cmp.b #0xa5, r1h
	bne .Lmb_no
	jsr @save_dial:24
	mov.b #1, r0l
	rts
.Lmb_no:
	sub.b r0l, r0l
	rts

fk_multi_owner_impl:
	mov.w r1, r4
	mov.l #cat_cmd_buffer+48, er6
	mov.w @sm_ram_magic:24, r0
	cmp.w #0x1d1e, r0
	bne .Lcold:8
	; Warm cache: validate RAM state across all 4 discriminators
	; ('S' explicit, 'M' legacy/migrated, 0x00 unpersisted default).
	mov.l #sm_ram_buf, er3
	bsr .Lram_valid:16
	beq .Lfailed:16
	mov.l @sm_ram_buf:24, er5
	and.l #0xffffff00, er5        ; exclude toast state
	mov.l er5, @er6
	mov.l er5, @(4, er6)          ; live snapshot for drift check
	cmp.b #0xff, r4h
	beq .Lresult:16
	mov.b @(4, er6), r0l
	beq .Lwarm_uninit:8
	; Persisted 'S' or 'M': map migrated ('M', res, 0xa5) back to FRAM ('M', res, 0x84).
	cmp.b #0x4d, r0l
	bne .Lwarm_cmp:8
	mov.b @(6, er6), r0l
	cmp.b #0xa5, r0l
	bne .Lwarm_cmp:8
	and.l #0xffff0000, er5
	or.l #0x00008400, er5
.Lwarm_cmp:
	bsr .Lcompare:16
	bne .Lfailed:16
	bra .Lwarm_live:8
.Lwarm_uninit:
	; Unpersisted default (0x00): confirm FRAM is stably invalid/uninitialized.
	sub.l er5, er5
	bsr .Lcompare:16
	mov.l @er6, er5
	mov.l er6, er3
	bsr .Lfram_valid:16
	bne .Lfailed:16
	bsr .Lcompare:16
	bne .Lfailed:16
.Lwarm_live:
	mov.l @(4, er6), er5
	bsr .Llive_matches:16
	bne .Lfailed:16
	mov.l er5, @er6               ; restore effective RAM triple
	bra .Lloaded:8

.Lcold:
	; Read into unused CAT staging bytes without touching RAM on read/no-op.
	sub.l er5, er5
	bsr .Lcompare:16
	mov.l @er6, er5
	mov.l er6, er3
	bsr .Lfram_valid:16
	beq .Lcold_invalid:8
	; Migrate legacy ('M', res, 0x84) -> effective 0xa5 in staging.
	mov.b @er6, r0l
	cmp.b #0x4d, r0l
	bne .Lloaded:8
	mov.b @(2, er6), r0l
	cmp.b #0x84, r0l
	bne .Lloaded:8
	mov.b #0xa5, r0l
	mov.b r0l, @(2, er6)
	bra .Lloaded:8
.Lcold_invalid:
	bsr .Lcompare:16
	bne .Lfailed:8
	mov.l #0x00caa500, er5        ; unpersisted default including reserved byte
	mov.l er5, @er6

.Lloaded:
	cmp.b #0xff, r4h
	beq .Lresult:8
	mov.b @(2, er6), r0l
	cmp.b r4h, r0l
	beq .Lreturn:8
	; Upgrade to explicit 'S' record, preserving reserved byte at +49.
	mov.b #0x53, r0l
	mov.b r0l, @er6
	mov.b r4h, @(2, er6)
	mov.l @er6, er5               ; independent expected triple ['S', res, r4h, 0]
	and.l #0xffffff00, er5
	jsr @fk_idle:24
	beq .Lbusy:8
	; Prime cold cache in RAM only (preserving sm_ram_toast_entry at +3).
	mov.w @sm_ram_magic:24, r0
	cmp.w #0x1d1e, r0
	beq .Lsave:8
	mov.w @er6, r0
	mov.w r0, @sm_ram_buf:24
	mov.b @(2, er6), r0l
	mov.b r0l, @sm_ram_buf+2:24
	mov.w #0x1d1e, r0
	mov.w r0, @sm_ram_magic:24
.Lsave:
	mov.w r4, r1
	jsr @save_dial:24
	bsr .Lcompare:16
	bne .Luncertain:8
	bsr .Llive_matches:8
	bne .Luncertain:8
.Lresult:
	mov.b @(2, er6), r0l
.Lreturn:
	rts
.Lbusy:
	mov.b #0xfe, r0l
	rts
.Luncertain:
	sub.w r0, r0                  ; reload on next use; no rollback claim
	mov.w r0, @sm_ram_magic:24
.Lfailed:
	mov.b #0xff, r0l
	rts

.Llive_matches:
	mov.w @sm_ram_magic:24, r0
	cmp.w #0x1d1e, r0
	bne .Lreturn:8
	mov.l @sm_ram_buf:24, er0
	and.l #0xffffff00, er0
	cmp.l er5, er0
	rts

; Validate live RAM cache: 'S' + valid, 'M' + valid (not raw 0x84), or 0x00 + 0xa5.
.Lram_valid:
	mov.b @er3+, r0l
	adds #1, er3
	cmp.b #0x53, r0l
	beq .Lv_entry:8
	cmp.b #0x4d, r0l
	bne .Lv_zero:8
	mov.b @er3, r0l
	cmp.b #0x84, r0l              ; migrated 'M' stores 0xa5 in RAM, never 0x84
	beq .Linvalid:8
	jmp @entry_is_valid:24
.Lv_zero:
	cmp.b #0x00, r0l
	bne .Linvalid:8
	mov.b @er3, r0l
	cmp.b #0xa5, r0l
	bne .Linvalid:8
	mov.b #1, r0l
	rts

; Validate persisted FRAM record: 'S' + valid, or 'M' + valid (excluding 0xa5).
.Lfram_valid:
	mov.b @er3+, r0l
	adds #1, er3
	cmp.b #0x53, r0l
	beq .Lv_entry:8
	cmp.b #0x4d, r0l
	bne .Linvalid:8
	mov.b @er3, r0l
	cmp.b #0xa5, r0l              ; v0.4 never wrote 0xa5 under 'M'
	beq .Linvalid:8
.Lv_entry:
	mov.b @er3, r0l
	jmp @entry_is_valid:24
.Linvalid:
	sub.b r0l, r0l
	rts

; Z iff all three bytes match ER5. Invert each expected byte so a short
; transfer cannot verify against earlier contents of the staging slot.
.Lcompare:
	mov.l er5, er0
	not.l er0
	and.l #0xffffff00, er0
	mov.l er0, @er6
	mov.l er6, er3
	mov.w #0x5804, r1
	mov.w #3, r2
	jsr @fram_read_block:24
	mov.l @er6, er0
	cmp.l er5, er0
	rts
