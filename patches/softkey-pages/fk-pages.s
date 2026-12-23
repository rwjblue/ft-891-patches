; FKH1 + FKB1, entered only by the shared idle-RX FK handler.
; Fixed 8-byte jump table at 0x46200 (FKH1) + 4-byte entry at 0x4620c (FKB1):
;   +0 (0x46200): fk_pages_binding         (R1L = slot 0..14, R1H = Menu, c0+FUNC, or ff read)
;   +4 (0x46204): fk_hybrid_stable         (Z set if uninitialized or mode-class switch pending)
;   +c (0x4620c): fk_pages_menubus_binding (R1L = slot 0..14, R1H = Menu 19 slot_k 0..95)
; Return the effective entry (f0 + R0H=slot_k for Menu 19), a0 + ER2 pointing to
; a typed dynamic suffix, fe BUSY or ff SAVE. Use only cat_cmd_buffer+48..59.
	.h8300sx
	.text
	.align 2
	.global fk_pages_binding_impl, fk_hybrid_stable_impl
	.global fk_pages_menubus_binding_impl, fk_save_action, fk_identities

fk_hybrid_stable_impl:
	mov.w @skp_ram_magic:24, r0
	cmp.w #0x4832, r0
	bne .Lnot_stable
	jsr @skp_mode_class:24
	mov.b @skp_class:24, r0h
	cmp.b r0h, r0l
	bne .Lnot_stable
	mov.b #1, r0l
	rts
.Lnot_stable:
	sub.b r0l, r0l
	rts

fk_pages_binding_impl:
	mov.w r1, r4
	bra .Lload
; FKA1 only. Keep the policy-checked code separate from FKH1's FUNC tag.
fk_save_action:
	mov.w r1, e4
	mov.w r1, r4
	mov.b #0x9f, r4h
	bra .Lload
; FKB1 only. R1L = abs_slot (0..14), R1H = Menu 19 physical slot_k (0..95).
fk_pages_menubus_binding_impl:
	cmp.b #96, r1h
	bhs .Lfailed:16
	mov.w r1, e4
	mov.w r1, r4
	mov.b #0xf0, r4h
.Lload:
	jsr @skp_ensure_loaded:24
	mov.l #skp_ram_buf, er1
	jsr @buf_is_valid:24
	beq .Lfailed:16
	cmp.b #15, r4l
	bhs .Lfailed:16
	mov.b r4l, r0l
	jsr @slot_record:24
	mov.l er3, er5
	cmp.b #0xff, r4h
	beq .Leffective:16

	; Preflight: confirm RAM matches FRAM (or FRAM is still uninitialized when migrated).
	mov.b @skp_migrated:24, r0l
	bne .Lmigrated_preflight
	bsr .Lcheck_record:16
	bne .Lfailed:16
	bsr .Lcheck_hdr_slot:16
	bne .Lfailed:16
	sub.b r6h, r6h
	bra .Lpropose
.Lmigrated_preflight:
	; Confirm FRAM 0x5ba0 still does not hold a different persisted 'H' header.
	mov.l #cat_cmd_buffer+48, er3
	mov.w #0x4800, r0
	mov.w r0, @er3
	mov.w #0x5ba0, r1
	mov.w #2, r2
	jsr @fram_read_block:24
	mov.b @cat_cmd_buffer+48:24, r0l
	cmp.b #0x48, r0l
	beq .Lfailed:16
	mov.b #1, r6h                 ; first real mutation must flush full 80 B

.Lpropose:
	bsr .Loverride:16
	mov.b r0l, r6l
	cmp.b #0xf0, r4h              ; FKB1 Menu Bus write (slot_k in e4 high byte)
	beq .Lpropose_mb
	mov.b #0x4b, r0h              ; 'K'
	cmp.b #0x9f, r4h
	bhi .Lfunction:16
	blo .Lreplace
	mov.w e4, r0
	mov.b r0h, r4h
	mov.b #0x4d, r0h              ; 'M'
	bra .Lreplace
.Lpropose_mb:
	mov.w e4, r0
	mov.b r0h, r4h                ; slot_k (0..95)
	mov.b #0x42, r0h              ; 'B'
.Lreplace:
	mov.b r0h, r1h                ; stash 'K', 'M', or 'B' in r1h
	jsr @fk_idle:24
	beq .Lbusy:16
	bsr fk_hybrid_stable_impl:16
	beq .Lbusy:16
	; Zero-write no-op ONLY when BOTH record tag ('K'/'M'/'B') AND code match.
	bsr .Loverride:16
	cmp.b r1h, r0h
	bne .Lreplace_write
	cmp.b r4h, r0l
	beq .Leffective:16
.Lreplace_write:
	mov.b r1h, r0h
	mov.b r4l, r0l
	mov.w r0, @er5
	mov.b r4h, r0h
	mov.b r4h, r0l
	not.b r0l
	mov.w r0, @(2,er5)
	mov.w r1, @-er7
	bsr .Lsave_record:16
	bne .Luncertain_pop:16
	mov.w @er7+, r1
	bsr .Loverride:16
	cmp.b r1h, r0h
	bne .Luncertain:16
	cmp.b r4h, r0l
	bne .Luncertain:16
	bra .Loverlaid:16
.Luncertain_pop:
	adds #2, er7
	bra .Luncertain:16

.Lfunction:
	; Persist and verify the underlying stock ID BEFORE clearing any override.
	bsr .Lsource:16
	bne .Linactive:16
	; Active slot: handle pure no-op (matching stock ID, no override) with 0 writes.
	mov.b @er1, r1l
	add.b #0xc0, r1l
	cmp.b r4h, r1l
	bne .Lactive_mut
	cmp.b #0xff, r6l
	beq .Lverify:16
.Lactive_mut:
	mov.b r1l, r3h                ; stash old tagged active ID
	mov.b r0l, r3l                ; stash local key 0..2
	mov.b r6h, r6h
	beq .Lactive_stock
	; First real write from fresh/migrated state: flush hybrid + sync 0x16e..0x170
	; so fk_stock_binding's pair check matches active curated defaults in RAM.
	jsr @fk_idle:24
	beq .Lbusy:16
	bsr fk_hybrid_stable_impl:16
	beq .Lbusy:16
	mov.w r3, @-er7
	jsr @skp_flush_all:24
	bsr .Lcheck_hdr_slot:16
	beq .Lflush_ok
	adds #2, er7
	bra .Luncertain:16
.Lflush_ok:
	mov.w @er7+, r3
	sub.b r6h, r6h
.Lactive_stock:
	mov.b r3l, r1l                ; local key 0..2
	mov.b r4h, r1h
	add.b #0x40, r1h              ; raw stock ID 0..42
	mov.w r3, @-er7
	jsr @fk_stock_binding:24
	mov.w @er7+, r3
	cmp.b #42, r0l
	bhi .Lreturn:16               ; shared word save returned BUSY or SAVE
	; Also keep skp_ram_buf[2 + slot] and FRAM 0x5ba2 + slot in sync.
	mov.b r4l, r1l
	extu.w r1
	extu.l er1
	add.l #skp_ram_buf+2, er1
	mov.b r0l, r2l
	mov.b @er1, r2h
	cmp.b r2l, r2h
	beq .Lactive_bank_done
.Lactive_bank_write:
	mov.b r2l, @er1
	mov.b r6h, r6h
	beq .Lactive_one
	jsr @skp_flush_all:24
	sub.b r6h, r6h
	bra .Lactive_chk
.Lactive_one:
	mov.l er1, er3
	mov.b r4l, r1l
	extu.w r1
	add.w #0x5ba2, r1
	mov.w #1, r2
	jsr @fram_write_block:24
.Lactive_chk:
	bsr .Lcheck_hdr_slot:16
	bne .Luncertain:16
.Lactive_bank_done:
	mov.b r3h, r6h                ; old tagged ID for interrupt check
	bra .Lclear:16

.Linactive:
	mov.b @er1, r0l
	add.b #0xc0, r0l
	cmp.b r4h, r0l
	beq .Lsame
	jsr @fk_idle:24
	beq .Lbusy:16
	bsr fk_hybrid_stable_impl:16
	beq .Lbusy:16
	mov.b r4h, r0l
	add.b #0x40, r0l
	mov.b r0l, @er1
	mov.b r6h, r6h
	beq .Lone_id
	jsr @skp_flush_all:24
	sub.b r6h, r6h
	bra .Lverify_bank
.Lone_id:
	mov.l er1, er3
	mov.b r4l, r1l
	extu.w r1
	add.w #0x5ba2, r1
	mov.w #1, r2
	jsr @fram_write_block:24
.Lverify_bank:
	bsr .Lcheck_hdr_slot:16
	bne .Luncertain:16
	mov.b #0xff, r6h              ; underlying bank changed
	bra .Lclear
.Lsame:
	mov.b r4h, r6h                ; underlying bank unchanged
.Lclear:
	cmp.b #0xff, r6l
	beq .Lverify
	jsr @fk_idle:24
	beq .Linterrupted
	bsr fk_hybrid_stable_impl:16
	beq .Linterrupted
	mov.l #0xffffffff, er0
	mov.l er0, @er5
	bsr .Lsave_record:16
	bne .Luncertain
.Lverify:
	bsr .Leffective:16
	cmp.b r4h, r0l
	bne .Luncertain
	rts
.Linterrupted:
	cmp.b r4h, r6h
	beq .Lbusy
	bra .Lfailed
.Luncertain:
	sub.w r0, r0
	mov.w r0, @skp_ram_magic:24
.Lfailed:
	mov.b #0xff, r0l
	rts
.Lbusy:
	mov.b #0xfe, r0l
.Lreturn:
	rts

.Loverride:
	mov.b r4l, r0h
	mov.l er5, er3
	jmp @decode_record:24

.Leffective:
	bsr .Loverride:16
	cmp.b #0xff, r0l
	bne .Loverlaid
	bsr .Lsource:16
	mov.b @er1, r0l
	cmp.b #42, r0l
	bhi .Lfailed
	add.b #0xc0, r0l
	rts
.Loverlaid:
	cmp.b #0x42, r0h              ; 'B' (Menu Bus 19-xx) -> (r0l=0xf0, r0h=slot_k)
	bne .Loverlaid_km
	mov.b r0l, r0h
	mov.b #0xf0, r0l
	rts
.Loverlaid_km:
	cmp.b #0x9e, r0l
	bls .Lreturn
	mov.l #fk_identities, er2
.Lfind:
	mov.b @er2+, r0h
	beq .Lfailed
	cmp.b r0h, r0l
	beq .Lfound
.Lskip:
	mov.b @er2+, r0h
	bne .Lskip
	bra .Lfind
.Lfound:
	mov.b #0xa0, r0l
	rts

; ER1 -> authoritative ID byte. Z set if active (R0L = local key 0..2),
; Z clear if inactive (ER1 -> skp_ram_buf + 2 + slot).
.Lsource:
	jsr @skp_active_base:24
	mov.b r0l, r0h                ; active_base
	mov.b r4l, r0l
	sub.b r0h, r0l                ; diff = slot - active_base
	cmp.b #3, r0l
	bhs .Lsaved
	mov.b r0l, r1l
	extu.w r1
	extu.l er1
	add.l #soft_key_assignments, er1
	cmp.b r0l, r0l                ; Z set
	rts
.Lsaved:
	mov.b r4l, r1l
	extu.w r1
	extu.l er1
	add.l #skp_ram_buf+2, er1
	mov.b #1, r0l                 ; Z clear
	rts

; Persist record (flushing full 80 B if migrated), then read back & verify.
.Lsave_record:
	mov.b @skp_migrated:24, r0l
	beq .Lsr_raw
	jsr @skp_flush_all:24
	bsr .Lcheck_hdr_slot:16
	bne .Lsr_done
	bra .Lcheck_record
.Lsr_raw:
	mov.l er5, er3
	jsr @write_record_raw:24
.Lcheck_record:
	mov.l er5, er1
	sub.l #skp_records, er1
	add.w #0x5bb4, r1
	mov.w #4, r2
	mov.l #cat_cmd_buffer+56, er3
	mov.l @er5, er0
	not.l er0
	mov.l er0, @er3
	jsr @fram_read_block:24
	mov.l @cat_cmd_buffer+56:24, er0
	mov.l @er5, er1
	cmp.l er1, er0
.Lsr_done:
	rts

; Z iff FRAM header (0x5ba0..0x5ba1) AND target bank byte (0x5ba2+slot) match RAM.
.Lcheck_hdr_slot:
	mov.l #cat_cmd_buffer+48, er3
	mov.w @skp_ram_buf:24, r0
	not.w r0
	mov.w r0, @er3
	mov.w #0x5ba0, r1
	mov.w #2, r2
	jsr @fram_read_block:24
	mov.w @cat_cmd_buffer+48:24, r0
	mov.w @skp_ram_buf:24, r1
	cmp.w r1, r0
	bne .Lchs_done
	mov.b r4l, r1l
	extu.w r1
	extu.l er1
	mov.b @(skp_ram_buf+2:32, er1), r0l
	mov.b r0l, r0h
	not.b r0h
	mov.b r0h, @cat_cmd_buffer+50:24
	add.w #0x5ba2, r1
	mov.w #1, r2
	mov.l #cat_cmd_buffer+50, er3
	mov.w r0, @-er7
	jsr @fram_read_block:24
	mov.w @er7+, r0
	mov.b @cat_cmd_buffer+50:24, r1l
	cmp.b r0l, r1l
.Lchs_done:
	rts

	.section .rodata
fk_identities:
	.byte 0xa0
	.asciz ",PAGE:MODS;"
	.byte 0xa1
	.asciz ",TOOL:QTUNE;"
	.byte 0xa2
	.asciz ",TOOL:SWEEP;"
	.byte 0xa3
	.asciz ",TOOL:PROFL;"
	.byte 0xa4
	.asciz ",TOOL:PLOT;"
	.byte 0xa5
	.asciz ",TOOL:PWR;"
	.byte 0xa6
	.asciz ",TOOL:ECO;"
	.byte 0xa7
	.asciz ",TOOL:CWDEC;"
	.byte 0
