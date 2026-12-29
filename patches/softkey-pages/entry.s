; FT-891 MAIN 01-10: Hybrid Per-Mode P1 + Universal P2 Soft Keys (patches/softkey-pages 2.0).
;
; Requires key-bus f_chord[4] and f_preview[1]. Hooks 0x0015EE (task_mode_change)
; for immediate per-mode Page 1 switching and 0x022F42 for the P1/P2 RX badge.
; Leaves plain [CLAR] untouched for RIT/XIT. Declares conflicts = ["modekeys"].
;
; Operator behavior:
;   - Page 1 switches automatically by operating mode class:
;       0 = SSB (LSB/USB), 1 = CW (CW-U/CW-L), 2 = DATA/RTTY, 3 = FM/AM.
;   - Press [F] + [CLAR] on RX to toggle between mode Page 1 and universal Page 2.
;   - All 15 slots (12 per-mode P1 + 3 universal P2) support stock F-LIST,
;     numbered Menu ('K'), and MODS ('M') shortcuts, persisted in FRAM 0x5BA0..0x5BEF
;     with non-destructive read-only migration from 1.x ('P') or modekeys ('M').

	.h8300sx
	.include "include/mode_class.inc"
	.include "include/rx_guards.inc"
	.section .text
	.align 2

	.global _skp_f_chord
	.global _skp_current_page
	.global _skp_mode_poll
	.global skp_ensure_loaded, buf_is_valid, snapshot_live
	.global skp_mode_class, skp_active_base, skp_flush_all

; ---------------------------------------------------------------------------
; skp_mode_class: return operating mode class (0..3) in r0l. Preserves er1..er6.
; ---------------------------------------------------------------------------
	MODE_CLASS_DEFINE_LOOKUP skp_mode_class

; ---------------------------------------------------------------------------
; skp_active_base: return current active bank slot base (0,3,6,9 or 12) in r0l.
; ---------------------------------------------------------------------------
skp_active_base:
	mov.b	@skp_ram_buf+1:24, r0l
	bne	.Lab_p2:8
	mov.b	@skp_class:24, r0l
	cmp.b	#4, r0l
	blo	.Lab_mul:8
	sub.b	r0l, r0l
.Lab_mul:
	mov.b	r0l, r0h
	add.b	r0l, r0l
	add.b	r0h, r0l
	rts
.Lab_p2:
	mov.b	#12, r0l
	rts

; ---------------------------------------------------------------------------
; buf_is_valid: er1 -> 20-byte header+banks. Returns r0l = 1 if valid else 0.
; ---------------------------------------------------------------------------
buf_is_valid:
	mov.b	@er1+, r0l
	cmp.b	#0x48, r0l		; 'H'
	bne	.Lbiv_bad:8
	mov.b	@er1+, r0l
	cmp.b	#1, r0l
	bhi	.Lbiv_bad:8

	mov.b	#15, r0h
.Lbiv_loop:
	mov.b	@er1+, r0l
	cmp.b	#0x2a, r0l		; <= 42
	bhi	.Lbiv_bad:8
	dec.b	r0h
	bne	.Lbiv_loop:8

	mov.b	#1, r0l
	rts
.Lbiv_bad:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; skp_flush_all: persist full 80-byte hybrid FRAM block, sync stock FRAM
; 0x016e..0x0170 to match live soft_key_assignments, and clear migrated flag.
; ---------------------------------------------------------------------------
skp_flush_all:
	mov.w	#0x5ba0, r1
	mov.w	#80, r2
	mov.l	#skp_ram_buf, er3
	jsr	@fram_write_block:24
	mov.w	#0x016e, r1
	mov.w	#3, r2
	mov.l	#soft_key_assignments, er3
	jsr	@fram_write_block:24
	sub.b	r0l, r0l
	mov.b	r0l, @skp_migrated:24
	rts

; ---------------------------------------------------------------------------
; skp_ensure_loaded: load 0x5ba0..0x5bef or seed/migrate non-destructively in RAM.
; Preserves er4..er6.
; ---------------------------------------------------------------------------
skp_ensure_loaded:
ensure_loaded:
	mov.w	@skp_ram_magic:24, r0
	cmp.w	#0x4832, r0		; 'H2'
	beq	.Lel_fast:8

	stm.l	er4-er6, @-er7
	mov.w	#0x5ba0, r1
	mov.w	#80, r2
	mov.l	#skp_ram_buf, er3
	jsr	@fram_read_block:24

	mov.l	#skp_ram_buf, er1
	bsr	buf_is_valid:16
	cmp.b	#0, r0l
	beq	.Lel_seed:16

	sub.b	r0l, r0l
	mov.b	r0l, @skp_migrated:24
	mov.b	#1, r4l			; sync_live = 1
	bra	.Lel_sync:16

.Lel_fast:
	rts

.Lel_seed:
	mov.b	#1, r0l
	mov.b	r0l, @skp_migrated:24
	; Clear all 80 bytes (20 B banks + 60 B override records) to 0xff.
	mov.l	#skp_ram_buf, er1
	mov.l	#0xffffffff, er0
	mov.b	#20, r2l
.Lel_wipe:
	mov.l	er0, @er1+
	dec.b	r2l
	bne	.Lel_wipe:8

	mov.b	#0x48, r0l		; 'H'
	mov.b	r0l, @skp_ram_buf:24
	sub.b	r0l, r0l
	mov.b	r0l, @skp_ram_buf+1:24	; active_page = 0
	; Default Page 2: SPL (4), SCP (13), NAR (7; MODS when FPA1 resolves 0xa0).
	mov.b	#4, r0l
	mov.b	r0l, @skp_ram_buf+14:24
	mov.b	#13, r0l
	mov.b	r0l, @skp_ram_buf+15:24
	mov.b	#7, r0l
	mov.b	r0l, @skp_ram_buf+16:24

	; Allocate 24-byte stack scratch buffer for legacy FRAM migration checks.
	sub.l	#24, er7
	mov.l	er7, er5

	; 1) Try legacy softkey-pages 1.x at 0x5807 (8 B).
	mov.w	#0x5807, r1
	mov.w	#8, r2
	mov.l	er5, er3
	jsr	@fram_read_block:24
	mov.b	@er5, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lel_try_mk:16
	mov.b	@(1:16, er5), r0l
	cmp.b	#1, r0l
	bhi	.Lel_try_mk:16
	mov.l	er5, er1
	adds	#2, er1
	mov.b	#6, r0h
.Lel_v1_chk:
	mov.b	@er1+, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lel_try_mk:16
	dec.b	r0h
	bne	.Lel_v1_chk:8

	; Valid 1.x bank: merge valid live F-LIST edits into the legacy active page
	; (1.x saved F-LIST edits to stock FRAM without updating 0x5807 until flip).
	mov.l	er5, er2
	adds	#2, er2
	mov.b	@(1:16, er5), r0l
	beq	.Lel_v1_live:8
	add.l	#3, er2
.Lel_v1_live:
	bsr	snapshot_live:16

	; Copy active_page, replicate P1 across 4 classes, copy P2.
	mov.b	@(1:16, er5), r0l
	mov.b	r0l, @skp_ram_buf+1:24
	mov.b	@(5:16, er5), r0l
	mov.b	r0l, @skp_ram_buf+14:24
	mov.b	@(6:16, er5), r0l
	mov.b	r0l, @skp_ram_buf+15:24
	mov.b	@(7:16, er5), r0l
	mov.b	r0l, @skp_ram_buf+16:24
	mov.l	er5, er1
	adds	#2, er1
	bsr	replicate_p1:16
	mov.b	#1, r4l			; sync_live = 1

.Lel_v1_recs:
	; Also migrate valid 1.x override records from 0x5b80 (24 B).
	mov.w	#0x5b80, r1
	mov.w	#24, r2
	mov.l	er5, er3
	jsr	@fram_read_block:24

	; Migrate P2 overrides (old slots 3..5 -> new slots 12..14).
	sub.b	r6l, r6l		; k = 0..2
.Lel_m_p2:
	mov.b	r6l, r0h
	add.b	#3, r0h			; expected old slot = 3 + k
	mov.b	r0h, r1l
	extu.w	r1
	extu.l	er1
	shll.l	#2, er1
	add.l	er5, er1
	mov.l	er1, er3
	jsr	@decode_record:24
	cmp.b	#0xff, r0l
	beq	.Lel_m_p2_n:8
	cmp.b	#0x9f, r0l
	beq	.Lel_m_p2_n:8
	mov.b	@er3, r1h		; 'K' or 'M'
	mov.b	r6l, r1l
	add.b	#12, r1l		; new slot = 12 + k
	mov.b	r0l, r2h		; code
	mov.b	r0l, r2l
	not.b	r2l			; ~code
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	shll.l	#2, er0
	add.l	#skp_records, er0
	mov.w	r1, @er0
	mov.w	r2, @(2:16, er0)
.Lel_m_p2_n:
	inc.b	r6l
	cmp.b	#3, r6l
	blo	.Lel_m_p2:8

	; Migrate P1 overrides (old slots 0..2 -> classes 0..3).
	sub.b	r6l, r6l		; k = 0..2
.Lel_m_p1:
	mov.b	r6l, r0h		; expected old slot = k
	mov.b	r6l, r1l
	extu.w	r1
	extu.l	er1
	shll.l	#2, er1
	add.l	er5, er1
	mov.l	er1, er3
	jsr	@decode_record:24
	cmp.b	#0xff, r0l
	beq	.Lel_m_p1_n:8
	cmp.b	#0x9f, r0l
	beq	.Lel_m_p1_n:8
	mov.b	@er3, r1h		; 'K' or 'M'
	mov.b	r0l, r2h		; code
	mov.b	r0l, r2l
	not.b	r2l
	mov.b	r6l, r1l		; slot = k, k+3, k+6, k+9
	mov.b	#4, r6h
.Lel_m_p1_c:
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	shll.l	#2, er0
	add.l	#skp_records, er0
	mov.w	r1, @er0
	mov.w	r2, @(2:16, er0)
	add.b	#3, r1l
	dec.b	r6h
	bne	.Lel_m_p1_c:8
.Lel_m_p1_n:
	inc.b	r6l
	cmp.b	#3, r6l
	blo	.Lel_m_p1:8

	bra	.Lel_free:16

.Lel_try_mk:
	; 2) Try legacy upstream modekeys 1.0 at 0x5600 (14 B).
	mov.w	#0x5600, r1
	mov.w	#14, r2
	mov.l	er5, er3
	jsr	@fram_read_block:24
	mov.b	@er5, r0l
	cmp.b	#0x4d, r0l		; 'M'
	bne	.Lel_fresh:16
	mov.l	er5, er1
	adds	#2, er1
	mov.b	#12, r0h
.Lel_mk_chk:
	mov.b	@er1+, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lel_fresh:16
	dec.b	r0h
	bne	.Lel_mk_chk:8

	mov.l	er5, er1
	adds	#2, er1
	mov.l	#skp_ram_buf+2, er2
	mov.b	#12, r0h
.Lel_mk_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lel_mk_cp:8
	bsr	seed_p2_mods:16
	mov.b	#1, r4l			; sync_live = 1
	bra	.Lel_free:8

.Lel_fresh:
	; 3) Fresh seed: curated per-mode Page 1 defaults + P2 MODS when available.
	mov.l	#skp_default_p1, er1
	mov.l	#skp_ram_buf+2, er2
	mov.b	#12, r0h
.Lel_fr_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lel_fr_cp:8
	bsr	seed_p2_mods:16
	mov.b	#1, r4l			; sync_live = 1 (load active mode's defaults)
	bra	.Lel_v1_recs:16

.Lel_free:
	add.l	#24, er7

.Lel_sync:
	jsr	@_skp_clear_ui:24
	bsr	skp_mode_class:16
	mov.b	r0l, @skp_class:24
	mov.b	r4l, r4l
	beq	.Lel_mark:8
	bsr	skp_active_base:16
	extu.w	r0
	extu.l	er0
	add.l	#skp_ram_buf+2, er0
	mov.l	#soft_key_assignments, er2
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0, r1l
	mov.b	r1l, @er2
.Lel_mark:
	mov.w	#0x4832, r0		; 'H2'
	mov.w	r0, @skp_ram_magic:24
	ldm.l	@er7+, er4-er6
	rts

; Seed P2C (slot 14) with PAGE:MODS (0xa0) if FPA1 resolves it as assignable.
; Preserves er4..er6 (fp_action clobbers only er0..er3).
seed_p2_mods:
	mov.l	@fp_marker:24, er2
	cmp.l	#0x46504131, er2	; 'FPA1'
	bne	.Lspm_done:8
	mov.w	#0x00a0, r0		; r0h=0 (lookup), r0l=0xa0 (PAGE:MODS)
	jsr	@fp_action:24
	mov.l	er1, er1
	beq	.Lspm_done:8
	mov.w	#0x4d0e, r0		; 'M', slot 14 (P2C)
	mov.w	r0, @skp_records+56:24
	mov.w	#0xa05f, r0		; code 0xa0, ~code 0x5f
	mov.w	r0, @skp_records+58:24
.Lspm_done:
	rts

; Copy 3-byte triple at er1 into all four P1 mode classes (skp_ram_buf+2..13).
replicate_p1:
	mov.b	@er1, r0h
	mov.b	@(1:16, er1), r0l
	mov.b	@(2:16, er1), r1h
	mov.l	#skp_ram_buf+2, er2
	mov.b	#4, r1l
.Lrep_loop:
	mov.b	r0h, @er2+
	mov.b	r0l, @er2+
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lrep_loop:8
	rts

; er2 points to destination 3-byte triple; invalid live IDs keep fallback.
snapshot_live:
	mov.l	#soft_key_assignments, er1
	mov.b	#3, r0h
.Lsnap_loop:
	mov.b	@er1+, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lsnap_skip:8
	mov.b	r0l, @er2
.Lsnap_skip:
	add.l	#1, er2
	dec.b	r0h
	bne	.Lsnap_loop:8
	rts

; ---------------------------------------------------------------------------
; MAIN loop 0x0015EE hook: _skp_mode_poll (wraps stock task_mode_change 0x02935A).
; ---------------------------------------------------------------------------
_skp_mode_poll:
	jsr	@task_mode_change:24
	; Fast path: once loaded, an unchanged mode class never modifies state.
	mov.l	er0, @-er7
	mov.w	@skp_ram_magic:24, r0
	cmp.w	#0x4832, r0
	bne	.Lmp_unloaded:8
	bsr	skp_mode_class:16	; r0l = new_class (preserves er1..er6)
	mov.b	@skp_class:24, r0h	; r0h = old_class
	cmp.b	r0l, r0h
	beq	.Lmp_fast_ret:16

	stm.l	er1-er3, @-er7
	mov.w	r0, r1			; r1l = new_class, r1h = old_class
	; Never swap classes during TX, CW-in-SSB temp TX, alignment or test mode.
	mov.l	#skp_mode_poll_guards, er2
	bsr	skp_entry_guard_walk:16
	beq	.Lmp_done:16
	bra	.Lmp_swap:8

.Lmp_unloaded:
	stm.l	er1-er3, @-er7
	mov.l	#skp_mode_poll_guards, er2
	bsr	skp_entry_guard_walk:16
	beq	.Lmp_done:16
	bsr	ensure_loaded:16
	bra	.Lmp_done:16

.Lmp_swap:
	mov.b	r1l, @skp_class:24
	mov.b	@skp_ram_buf+1:24, r0l
	bne	.Lmp_done:16		; Page 2 is universal: leave live keys alone

	stm.l	er4-er6, @-er7
	mov.w	r1, r4			; r4l = new_class, r4h = old_class
	; Snapshot live keys into bank[old_class], tracking if any byte changed.
	mov.b	r4h, r0l
	mov.b	r0l, r0h
	add.b	r0l, r0l
	add.b	r0h, r0l		; r0l = old_class * 3
	mov.b	r0l, r5h		; stash old offset
	extu.w	r0
	extu.l	er0
	add.l	#skp_ram_buf+2, er0
	mov.l	er0, er3		; er3 = bank[old_class]
	mov.l	#soft_key_assignments, er1
	sub.b	r5l, r5l		; bank_changed = 0
	mov.b	#3, r2l
.Lmp_snap:
	mov.b	@er1+, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lmp_sn_n:8
	mov.b	@er3, r0h
	cmp.b	r0l, r0h
	beq	.Lmp_sn_n:8
	mov.b	r0l, @er3
	mov.b	#1, r5l
.Lmp_sn_n:
	adds	#1, er3
	dec.b	r2l
	bne	.Lmp_snap:8

	mov.b	r5l, r5l
	beq	.Lmp_load:8
	mov.b	@skp_migrated:24, r0l
	beq	.Lmp_w3:8
	bsr	skp_flush_all:16
	bra	.Lmp_load:8
.Lmp_w3:
	mov.b	r5h, r1l
	extu.w	r1
	extu.l	er1
	mov.l	#skp_ram_buf+2, er3
	add.l	er1, er3
	add.w	#0x5ba2, r1
	mov.w	#3, r2
	jsr	@fram_write_block:24

.Lmp_load:
	; Load bank[new_class] into live RAM; sync stock FRAM only if live changed.
	mov.b	r4l, r0l
	mov.b	r0l, r0h
	add.b	r0l, r0l
	add.b	r0h, r0l		; new_class * 3
	extu.w	r0
	extu.l	er0
	add.l	#skp_ram_buf+2, er0
	mov.l	#soft_key_assignments, er2
	sub.b	r5l, r5l		; live_changed = 0
	mov.b	#3, r3l
.Lmp_cp:
	mov.b	@er0+, r1l
	mov.b	@er2, r1h
	cmp.b	r1l, r1h
	beq	.Lmp_cp_n:8
	mov.b	r1l, @er2
	mov.b	#1, r5l
.Lmp_cp_n:
	adds	#1, er2
	dec.b	r3l
	bne	.Lmp_cp:8

	mov.b	r5l, r5l
	beq	.Lmp_clr:8
	jsr	@fram_save_setting_16e:24
	jsr	@fram_save_setting_170:24
.Lmp_clr:
	sub.b	r0l, r0l
	mov.b	r0l, @skp_ticks:24
	ldm.l	@er7+, er4-er6
.Lmp_done:
	ldm.l	@er7+, er1-er3
.Lmp_fast_ret:
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[4] ([F] + [CLAR]): _skp_f_chord
; ---------------------------------------------------------------------------
_skp_f_chord:
	cmp.b	#4, r0l
	bne	.Lpass:16

	mov.l	#skp_f_chord_guards, er2
	bsr	skp_entry_guard_walk:16
	beq	.Lpass:16

	bsr	ensure_loaded:16

	; Snapshot live soft_key_assignments[0..2] into current active bank.
	bsr	skp_active_base:16
	extu.w	r0
	extu.l	er0
	add.l	#skp_ram_buf+2, er0
	mov.l	er0, er2
	bsr	snapshot_live:16

	; Flip active_page (0 <-> 1), refresh mode class, and load new active bank.
	mov.b	@skp_ram_buf+1:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @skp_ram_buf+1:24
	mov.b	#0x48, r0h
	mov.b	r0h, @skp_ram_buf:24
	bsr	skp_mode_class:16
	mov.b	r0l, @skp_class:24

	bsr	skp_active_base:16
	extu.w	r0
	extu.l	er0
	add.l	#skp_ram_buf+2, er0
	mov.l	#soft_key_assignments, er2
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0, r1l
	mov.b	r1l, @er2

	; Persist hybrid FRAM (full 80 B on first write, else 17 B header+banks).
	mov.b	@skp_migrated:24, r0l
	beq	.Lfc_hdr:8
	bsr	skp_flush_all:16
	bra	.Lfc_stock:8
.Lfc_hdr:
	mov.w	#0x5ba0, r1
	mov.w	#17, r2
	mov.l	#skp_ram_buf, er3
	jsr	@fram_write_block:24
.Lfc_stock:
	jsr	@fram_save_setting_16e:24
	jsr	@fram_save_setting_170:24

	jsr	@panel_popup_aux_close:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24
	mov.b	#1, r0l
	rts

.Lpass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Wrap the first label formatter (0x022F42): draw P1/P2 in a free left RX slot.
; ---------------------------------------------------------------------------
_skp_current_page:
	jsr	@panel_format_function_label:24
	stm.l	er0-er3, @-er7
	sub.b	r0l, r0l
	mov.b	r0l, @skp_shift:24
	mov.b	@tuner_active_flags:24, r0l
	btst	#1, r0l
	bne	.Lbadge_done:8
	mov.b	@(-107:16, er2), r0l
	cmp.b	#0x20, r0l
	bne	.Lbadge_done:8
	mov.b	@wait_display_flags:24, r0l
	btst	#7, r0l
	bne	.Lbadge_done:8

	; Scan the five left badges bottom up (payload +72..+56).
	sub.l	#34, er2
	mov.b	#5, r1l
.Lbadge_next:
	mov.b	@er2, r0l
	bpl	.Lbadge_free:8
	subs	#4, er2
	dec.b	r1l
	bne	.Lbadge_next:8
	bra	.Lbadge_done:8
.Lbadge_free:
	mov.l	er2, @-er7
	bsr	ensure_loaded:16
	mov.l	@er7+, er2
	mov.l	#0xa0503120, er0	; centered P1 or P2
	mov.b	@skp_ram_buf+1:24, r1l
	add.b	r1l, r0h
	mov.l	er0, @er2
.Lbadge_done:
	ldm.l	@er7+, er0-er3
	rts

	RX_GUARD_DEFINE_WALKER skp_entry_guard_walk

	.section .rodata
skp_default_p1:
	.byte	10, 9, 16		; SSB:  WDH, SFT, DNF
	.byte	30, 31, 32		; CW:   SPD, ZIN, APF
	.byte	6, 12, 9		; DATA: ATT, MTR, SFT
	.byte	39, 36, 37		; FM:   RPT, T/D, TNE
	.align 2
skp_mode_poll_guards:
	RX_GUARD_ENTRY wait_display_flags, 0x80
	RX_GUARD_ENTRY tx_rx_seq_state, 0xff
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x20
	RX_GUARD_ENTRY radio_mode_flags, 0x80
	RX_GUARD_ENTRY panel_special_mode_flags, 0x80
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_END
	.align 2
skp_f_chord_guards:
	RX_GUARD_ENTRY wait_display_flags, 0x80
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf0
	RX_GUARD_END
