; MAIN 01-10: Menu Bus (Group 19, MBH1) integration for menu-favorites.
;
; Keeps menu-favorites independently installable without menu-bus: every MBH1
; call checks both "MBB1" (0x51180) and "MBH1" (0x51184) first.
; Sidecar FRAM 0x5bf0..0x5bf3 = ['B', k0, k1, k2], cached in RAM 0xff9590..0xff9593.
	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/menu_recall.inc"
	.include "include/mods_identities.inc"
	.section .text
	.align 2

	.global fav_ensure_loaded_cold
	.global fav_clear_mb_ram
	.global fav_save_slot_mb
	.global fav_long_hold_mb
	.global fav_preview_mb
	.global fav_preview_mods
	.global fav_recall_mods
	.global fav_chord_recall_mb
	.global _fav_recall_menubus
	.global fav_live_turn_mb
	.global fav_live_frame_mb
	.global fav_fk_parse_mb
	.global fav_fk_read_mb
	.global fav_fk_write_mb
	.global fav_fk_actions
	.global fav_fk_format_mods

; Check whether both MBB1 (0x51180) and MBH1 (0x51184) markers are present.
; Output: r0l = 1 (Z=0) if available, 0 (Z=1) otherwise. Preserves er1..er6.
mb_has_mbh1:
	mov.l	@menu_bus_abi:24, er0
	cmp.l	#MENU_BUS_ABI_MAGIC, er0
	bne	.Lmb_no:8
	mov.l	@menu_bus_helper_abi:24, er0
	cmp.l	#MENU_BUS_HELPER_MAGIC, er0
	bne	.Lmb_no:8
	mov.b	#1, r0l
	rts
.Lmb_no:
	sub.b	r0l, r0l
	rts

; Cold loader for ensure_loaded (fav_ram_magic != 0xfa55).
; Reads 0x5800..0x5803, lazily reads 0x5bf0..0x5bf3 ONLY if any slot == 0x9f.
; Preserves er1..er6; clobbers er0.
fav_ensure_loaded_cold:
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@fav_ram_buf:24, r0l
	cmp.b	#0x46, r0l		; 'F'
	bne	.Lelc_seed:16

	mov.b	@fav_ram_slots:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lelc_seed:16
	mov.b	@fav_ram_slots+1:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lelc_seed:16
	mov.b	@fav_ram_slots+2:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lelc_seed:16

	; Check whether any slot holds FAV_MENUBUS_TAG (0x9f).
	mov.b	@fav_ram_slots:24, r0l
	cmp.b	#0x9f, r0l
	beq	.Lelc_read_mb:8
	mov.b	@fav_ram_slots+1:24, r0l
	cmp.b	#0x9f, r0l
	beq	.Lelc_read_mb:8
	mov.b	@fav_ram_slots+2:24, r0l
	cmp.b	#0x9f, r0l
	beq	.Lelc_read_mb:8

	; Lazy path: no Menu 19 slots -> initialize RAM sidecar with 0 SPI reads.
	mov.l	#0x42ffffff, er0
	mov.l	er0, @fav_ram_mb_buf:24
	bra	.Lelc_mark:16

.Lelc_read_mb:
	mov.w	#0x5bf0, r1
	mov.w	#4, r2
	mov.l	#fav_ram_mb_buf, er3
	jsr	@fram_read_block:24

	mov.b	@fav_ram_mb_buf:24, r0l
	cmp.b	#0x42, r0l		; 'B'
	bne	.Lelc_seed:16

	; Validate slot_k < 96 for every slot whose primary byte is 0x9f.
	mov.l	#fav_ram_slots, er1
	mov.l	#fav_ram_mb_slots, er2
	mov.b	#3, r3l
.Lelc_chk_loop:
	mov.b	@er1+, r0l
	mov.b	@er2+, r0h
	cmp.b	#0x9f, r0l
	bne	.Lelc_chk_next:8
	cmp.b	#MENU_BUS_MAX_SLOTS, r0h
	bhs	.Lelc_seed:16
.Lelc_chk_next:
	dec.b	r3l
	bne	.Lelc_chk_loop:8
	bra	.Lelc_mark:8

.Lelc_seed:
	mov.l	#0x46cfc5ca, er0	; 'F', DNR (0xcf), IPO (0xc5), WDH (0xca)
	mov.l	er0, @fav_ram_buf:24
	mov.l	#0x42ffffff, er0	; 'B', 0xff, 0xff, 0xff
	mov.l	er0, @fav_ram_mb_buf:24

.Lelc_mark:
	mov.w	#0xfa55, r0
	mov.w	r0, @fav_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	rts

; Clear RAM sidecar entry for non-Menu-19 save_slot (r1l = 0..2).
; Preserves er1..er6; clobbers er0.
fav_clear_mb_ram:
	mov.w	r2, @-er7
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	#0xff, r2l
	mov.b	r2l, @er0
	mov.w	@er7+, r2
	rts

; Persist Menu 19 slot in atomic write order: sidecar 0x5bf0 FIRST, primary 0x5800 SECOND.
; Input: r1l = fav_slot (0..2), r1h = slot_k (0..95). Preserves er4..er6.
fav_save_slot_mb:
	jsr	@ensure_loaded:24

	mov.b	#0x42, r0l		; 'B'
	mov.b	r0l, @fav_ram_mb_buf:24
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	r1h, @er0

	mov.w	r1, @-er7
	mov.w	#0x5bf0, r1
	mov.w	#4, r2
	mov.l	#fav_ram_mb_buf, er3
	jsr	@fram_write_block:24
	mov.w	@er7+, r1

	mov.b	#0x46, r0l		; 'F'
	mov.b	r0l, @fav_ram_buf:24
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_slots, er0
	mov.b	#0x9f, r2l		; FAV_MENUBUS_TAG (do not touch r0h!)
	mov.b	r2l, @er0

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jmp	@fram_write_block:24

; Front-panel long-hold on Menu 19-xx row (menu_selected_index >= 0x9f).
; Input: r1l = fav_slot (0..2), r0l = menu_selected_index.
; Output: r0l = 1 (Z=0) if saved, 0 (Z=1) if MBH1 absent or invalid index.
fav_long_hold_mb:
	mov.b	r0l, r2l
	bsr	mb_has_mbh1:16
	beq	.Llhmb_fail:8
	mov.w	r1, @-er7		; save fav_slot in r1l
	mov.b	r2l, r0l
	jsr	@mb_api_live_to_slot:24	; er0 = desc, r1l = slot_k
	mov.l	er0, er0
	beq	.Llhmb_pop_fail:8
	mov.b	r1l, r0h		; stash slot_k
	mov.w	@er7+, r1		; restore r1l = fav_slot
	mov.b	r0h, r1h		; r1h = slot_k
	bsr	fav_save_slot_mb:16
	mov.b	#1, r0l
	rts
.Llhmb_pop_fail:
	adds	#2, er7
.Llhmb_fail:
	sub.b	r0l, r0l
	rts

; [F]-hold preview for FAV_MENUBUS_TAG (0x9f).
; Input: r0l = slot_idx (0..2), er2 = &op_softkey[slot_idx].
; Writes 6 bytes ([0x85,'1','9','-',tens,ones] or [0x83,'N','/','A',' ',' '])
; and advances er2 by 6. Preserves er3..er6.
fav_preview_mb:
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.l	er2, @-er7
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	@er0, r4l		; slot_k (0..95)

	bsr	mb_has_mbh1:16
	beq	.Lpmb_na:8
	mov.b	r4l, r0l
	jsr	@mb_api_get_desc:24
	beq	.Lpmb_na:8

	mov.l	@er7+, er2
	mov.b	#0x85, r0l		; inverted 5-char "19-XX"
	mov.b	r0l, @er2+
	mov.b	#'1', r0l
	mov.b	r0l, @er2+
	mov.b	#'9', r0l
	mov.b	r0l, @er2+
	mov.b	#'-', r0l
	mov.b	r0l, @er2+
	mov.b	r4l, r0l
	inc.b	r0l			; 1..96
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens, r0h = ones
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er2+
	mov.b	r0h, @er2+
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	rts

.Lpmb_na:
	mov.l	@er7+, er2
	mov.l	#0x834e2f41, er0	; inverted "N/A"
	mov.l	er0, @er2
	adds	#4, er2
	mov.w	#0x2020, r0
	mov.w	r0, @er2
	adds	#2, er2
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	rts

; Recall Menu 19 slot from _fav_f_chord (r1l = fav_slot 0..2).
fav_chord_recall_mb:
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	@er0, r0l
	; Fall through into _fav_recall_menubus

; Optional caller ABI (FMB1 at 0x43fe4 / 0x43fe8): _fav_recall_menubus
; Input:  r0l = slot_k (0..95)
; Output: r0l = 1 (Z=0) if opened (live overlay or Menu browse); 0 (Z=1) if uninstalled/absent.
; Preserves er4..er6 and SP; clobbers er0..er3.
_fav_recall_menubus:
	stm.l	er4-er5, @-er7
	mov.b	r0l, r4l		; r4l = slot_k
	bsr	mb_has_mbh1:16
	beq	.Lrmb_fail:8
	mov.b	r4l, r0l
	jsr	@mb_api_slot_to_live:24	; er0 = desc, r1l = live_index (159..254)
	beq	.Lrmb_fail:8
	mov.b	r1l, r4h		; r4h = live_index

	mov.b	@(MB_OFF_KIND_FLAGS:16, er0), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY
	bne	.Lrmb_browse:8

	jsr	@live_rx:24		; clean RX, no aux popup bit 3, no special mode bit 1
	beq	.Lrmb_browse:8

	mov.b	@panel_enc2_raw:24, r0l
	mov.b	r0l, @multi_knob_prev_raw:24
	mov.b	#0x52, r1h		; LIVE_TAG_MENUBUS
	mov.b	r4l, r1l		; slot_k (0..95)
	mov.w	r1, @live_focus:24
	mov.w	#300, r0		; ~3 s timeout
	mov.w	r0, @live_ticks:24
	mov.b	#1, r0l
	ldm.l	@er7+, er4-er5
	rts

.Lrmb_browse:
	mov.b	r4h, r0l		; live_index (159..254)
	MENU_RECALL_OPEN_BROWSE
	mov.b	#1, r0l
	ldm.l	@er7+, er4-er5
	rts

.Lrmb_fail:
	sub.b	r0l, r0l
	ldm.l	@er7+, er4-er5
	rts

; Live RX turn helper for tag 0x52 (r0l = slot_k). Returns r0l = 1 (ok) / 0 (cancel).
fav_live_turn_mb:
	mov.b	r0l, r1l
	bsr	mb_has_mbh1:16
	beq	.Lltmb_fail:8
	mov.b	r1l, r0l
	jmp	@mb_api_step_and_commit:24
.Lltmb_fail:
	sub.b	r0l, r0l
	rts

; Live RX frame helper for tag 0x52 (r0l = slot_k, er3 = live_box).
fav_live_frame_mb:
	mov.b	r0l, r1l
	bsr	mb_has_mbh1:16
	beq	.Llfmb_done:8
	mov.b	r1l, r0l
	jmp	@mb_api_format_toast:24
.Llfmb_done:
	rts

; CAT FK v1: parse & validate MENU:19XX (r0l = II 0..99, r4h = dest slot).
; Sets r2l = 0xf0 (FK_TOKEN_MENUBUS), r2h = slot_k (0..95) if eligible; else leaves r2l = 0xff.
; Preserves er4..er6.
fav_fk_parse_mb:
	mov.b	r0l, r0l
	beq	.Lfkpmb_no:8
	cmp.b	#MENU_BUS_MAX_SLOTS, r0l
	bhi	.Lfkpmb_no:8
	dec.b	r0l			; slot_k = 0..95
	mov.b	r0l, r3l

	; Hybrid PAGES/MODEKEYS (bit 6 set, bit 7 clear) require FKB1 alongside FKH1.
	btst	#6, r4h
	beq	.Lfkpmb_chk_mb:8
	mov.l	@fk_pages_marker:24, er0
	cmp.l	#0x464b4831, er0	; FKH1
	bne	.Lfkpmb_no:8
	mov.l	@fk_pages_menubus_marker:24, er0
	cmp.l	#0x464b4231, er0	; FKB1
	bne	.Lfkpmb_no:8

.Lfkpmb_chk_mb:
	bsr	mb_has_mbh1:16
	beq	.Lfkpmb_no:8
	mov.w	r3, @-er7
	mov.b	r3l, r0l
	jsr	@mb_api_get_desc:24
	mov.w	@er7+, r3
	mov.l	er0, er0
	beq	.Lfkpmb_no:8
	mov.b	#0xf0, r2l		; FK_TOKEN_MENUBUS
	mov.b	r3l, r2h		; slot_k (0..95)
.Lfkpmb_no:
	rts

; CAT FK v1 FAV read of 0x9f slot: r1l = fav_slot (0..2) -> r0l = 0xf0, r0h = slot_k.
fav_fk_read_mb:
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	@er0, r0h
	mov.b	#0xf0, r0l
	rts

; CAT FK v1 FAV write of MENU:19XX:
;   Input:  r1l = fav_slot (0..2), r0l = current primary byte, r2h = target slot_k (0..95)
;   Output: r0l = 0xf0 & r0h = slot_k (ok), r0l = 0xfe (BUSY), or r0l = 0xff (SAVE).
;   Uses cat_cmd_buffer+48..55 for both 4-byte FRAM readbacks. Preserves er4..er6.
fav_fk_write_mb:
	cmp.b	#0x9f, r0l
	bne	.Lfkwmb_write:8
	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_mb_slots, er0
	mov.b	@er0, r0h
	cmp.b	r2h, r0h
	bne	.Lfkwmb_write:8
	mov.b	#0xf0, r0l		; zero-write no-op
	rts

.Lfkwmb_write:
	jsr	@fk_idle:24
	beq	.Lfkwmb_busy:16
	mov.b	r2h, r1h		; r1l = fav_slot, r1h = slot_k
	mov.w	r1, @-er7
	bsr	fav_save_slot_mb:16

	; Verify primary 0x5800..0x5803 into cat_cmd_buffer+48..51
	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#cat_cmd_buffer+48, er3
	mov.l	@fav_ram_buf:24, er0
	not.l	er0
	mov.l	er0, @er3
	jsr	@fram_read_block:24
	mov.l	@cat_cmd_buffer+48:24, er0
	mov.l	@fav_ram_buf:24, er2
	cmp.l	er2, er0
	bne	.Lfkwmb_uncertain:16

	; Verify sidecar 0x5bf0..0x5bf3 into cat_cmd_buffer+52..55
	mov.w	#0x5bf0, r1
	mov.w	#4, r2
	mov.l	#cat_cmd_buffer+52, er3
	mov.l	@fav_ram_mb_buf:24, er0
	not.l	er0
	mov.l	er0, @er3
	jsr	@fram_read_block:24
	mov.l	@cat_cmd_buffer+52:24, er0
	mov.l	@fav_ram_mb_buf:24, er2
	cmp.l	er2, er0
	bne	.Lfkwmb_uncertain:16

	mov.w	@er7+, r1		; r1l = fav_slot, r1h = slot_k
	jsr	@fav_read_slot:24
	cmp.b	#0x9f, r0l
	bne	.Lfkwmb_uncertain_nopop:8
	bsr	fav_fk_read_mb:16	; r0l = 0xf0, r0h = cached slot_k
	cmp.b	r1h, r0h
	bne	.Lfkwmb_uncertain_nopop:8
	rts

.Lfkwmb_uncertain:
	adds	#2, er7
.Lfkwmb_uncertain_nopop:
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	mov.b	#0xff, r0l
	rts
.Lfkwmb_busy:
	mov.b	#0xfe, r0l
	rts

; ---------------------------------------------------------------------------
; MODS (function-pages FPA1) preview, recall, and CAT FK v1 support for FAV
; and MULTI,SHIFT. Works independently of softkey-pages.
; ---------------------------------------------------------------------------

; [F]-hold preview for MODS code (0xa0..0xbf, excluding native 0xa5).
; Input: r0l = code, er2 = &op_softkey[slot]. Advances er2 by 6; preserves er3..er6.
fav_preview_mods:
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.l	er2, @-er7
	mov.l	@fp_marker:24, er1
	cmp.l	#0x46504131, er1	; FPA1
	bne	.Lpmb_na:16
	sub.b	r0h, r0h		; read-only label lookup
	jsr	@fp_action:24
	mov.l	er1, er1
	beq	.Lpmb_na:16
	mov.l	@er7+, er2
	mov.b	@er1+, r0l
	and.b	#0x07, r0l
	or.b	#0x80, r0l		; inverted softkey box
	mov.b	r0l, @er2+
	mov.b	#5, r0h
.Lpm_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lpm_cp:8
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	rts

; Recall MODS code (0xa0..0xbf) from _fav_f_chord via FPA1 (r0h = 1).
; Input: r0l = code. Output: r0l = 1 (Z=0) if dispatched, 0 (Z=1) if unavailable.
; Preserves er4..er6.
fav_recall_mods:
	mov.l	@fp_marker:24, er1
	cmp.l	#0x46504131, er1	; FPA1
	bne	.Lrm_fail:8
	mov.w	r0, @-er7
	mov.b	@panel_popup_screen_flags:24, r1l
	btst	#3, r1l
	beq	.Lrm_no_aux:8
	jsr	@panel_popup_aux_close:24
	sub.w	r1, r1
	mov.w	r1, @panel_popup_aux_timer:24
.Lrm_no_aux:
	mov.w	@er7+, r0
	mov.b	#1, r0h			; fresh operating press (SHORTCUT)
	jsr	@fp_action:24
	mov.l	er1, er1
	beq	.Lrm_fail:8
	mov.b	#1, r0l
	rts
.Lrm_fail:
	sub.b	r0l, r0l
	rts

; Format MODS code (r2l = 0xa0..0xbf) for CAT FK01V reply.
; Output: er0 = pointer to "PAGE:..." / "TOOL:..." (past leading ',') or 0 if unknown.
fav_fk_format_mods:
	mov.l	#fav_mods_identities, er0
.Lffm_find:
	mov.b	@er0+, r3l
	beq	.Lffm_none:8
	cmp.b	r2l, r3l
	beq	.Lffm_found:8
.Lffm_skip:
	mov.b	@er0+, r3l
	bne	.Lffm_skip:8
	bra	.Lffm_find:8
.Lffm_found:
	adds	#1, er0			; skip leading ','
	rts
.Lffm_none:
	sub.l	er0, er0
	rts

; Dynamic MODS actions (A / Q / W) on FAV (0..2) and MULTI,SHIFT (0x21).
; Same ABI as fk_actions: r4l=op, r4h=slot, er5=req end, r2l=cursor/entry.
; Returns Z clear with er1=reply end on completed A row; else Z set with er1=er5.
fav_fk_actions:
	cmp.b	#'R', r4l
	beq	.Lffa_done:16
	cmp.b	#'A', r4l
	beq	.Lffa_walk:8
	cmp.b	#0xff, r2l		; already parsed as eligible MENU/FUNC
	bne	.Lffa_done:16
.Lffa_walk:
	mov.l	#fav_mods_identities, er6
.Lffa_next:
	mov.b	@er6+, r0l
	beq	.Lffa_done:16
	cmp.b	#'A', r4l
	beq	.Lffa_eval:8
	; Locate second comma in "FK01x,res,slot,KIND:ID" dynamically.
	mov.l	#cat_cmd_buffer+6, er1
.Lffa_c1:
	mov.b	@er1+, r0l
	cmp.b	#',', r0l
	bne	.Lffa_c1:8
.Lffa_c2:
	mov.b	@er1+, r0l
	cmp.b	#',', r0l
	bne	.Lffa_c2:8
	subs	#1, er1
	mov.l	er6, er3
.Lffa_cmp:
	mov.b	@er3+, r0h
	cmp.l	er5, er1
	beq	.Lffa_end_cmp:8
	mov.b	@er1+, r0l
	cmp.b	r0h, r0l
	bne	.Lffa_skip:8
	bra	.Lffa_cmp:8
.Lffa_end_cmp:
	cmp.b	#';', r0h
	bne	.Lffa_skip:8
.Lffa_eval:
	mov.w	r2, @-er7
	mov.w	r4, @-er7
	bsr	fav_fk_mods_status:16
	mov.w	@er7+, r4
	mov.w	@er7+, r2
	cmp.b	#'A', r4l
	beq	.Lffa_list:8
	cmp.b	#'Y', r0l
	bne	.Lffa_done:8
	mov.b	@(-1:16, er6), r2l
.Lffa_done:
	mov.l	er5, er1
	sub.b	r0l, r0l
	rts
.Lffa_list:
	mov.b	r0l, r0l
	beq	.Lffa_skip:8
	mov.b	r2l, r2l
	beq	.Lffa_row:8
	dec.b	r2l
.Lffa_skip:
	mov.b	@er6+, r0h
	bne	.Lffa_skip:8
	bra	.Lffa_next:16
.Lffa_row:
	mov.l	er5, er1
.Lffa_copy:
	mov.b	@er6+, r0h
	cmp.b	#';', r0h
	beq	.Lffa_flag:8
	mov.b	r0h, @er1+
	bra	.Lffa_copy:8
.Lffa_flag:
	mov.b	#',', r0h
	mov.b	r0h, @er1+
	mov.b	r0l, @er1+
	mov.b	r0h, @er1+
	mov.b	#'0', r0h
	mov.b	r0h, @er1+
	mov.b	@(-2:16, er5), r0h
	mov.b	@(-1:16, er5), r0l
	inc.b	r0l
	cmp.b	#'9', r0l
	bls	.Lffa_cur_ok:8
	mov.b	#'0', r0l
	inc.b	r0h
.Lffa_cur_ok:
	mov.b	r0h, @er1+
	mov.b	r0l, @er1+
	mov.b	#';', r0h
	mov.b	r0h, @er1+
	mov.b	#1, r0l			; Z clear: send completed A row
	rts

; Evaluate MODS identity at er6 (",KIND:ID;", code at er6-1) for destination r4h.
; Output: r0l = 'Y', 'N', or 0 (not installed / skip). Preserves er5, er6.
fav_fk_mods_status:
	mov.b	@(-1:16, er6), r1l	; durable code
	cmp.b	#0xa5, r1l		; TOOL:PWR is always natively supported
	bne	.Lfms_fpa1:8
	btst	#5, r4h			; MULTI,SHIFT?
	beq	.Lfms_yes:16
	mov.b	#0xa5, r0l
	jsr	@fk_multi_valid:24	; clobbers er0, er1
	beq	.Lfms_none:16
	bra	.Lfms_yes:16
.Lfms_fpa1:
	mov.l	@fp_marker:24, er0
	cmp.l	#0x46504131, er0	; FPA1
	bne	.Lfms_none:16
	mov.b	r4h, r0h		; stash dest slot (for MULTI,SHIFT bit 5 check)
	mov.w	r0, @-er7		; stack[0..1]: r0h = dest slot
	mov.b	r1l, r4l		; target code
	sub.b	r4h, r4h		; valid callback count
	sub.l	er2, er2		; matched descriptor ptr
	mov.l	#fp_tools, er3
.Lfms_slot:
	mov.l	@er3+, er1
	cmp.l	#0x40000, er1
	blo	.Lfms_adv:8
	cmp.l	#0x60000, er1
	bhs	.Lfms_adv:8
	btst	#0, r1l
	bne	.Lfms_adv:8
	inc.b	r4h
	mov.l	er3, er1
	cmp.l	#fp_tools+4, er1
	blo	.Lfms_desc_ext:8
	cmp.l	#fp_tools+24, er1
	bhi	.Lfms_desc_ext:8
	sub.l	#fp_tools+4, er1
	shll.l	er1
	add.l	#fp_descriptors, er1
	bra	.Lfms_desc_cmp:8
.Lfms_desc_ext:
	sub.l	#fp_tools_ext+4, er1
	shll.l	er1
	add.l	#fp_descriptors_ext, er1
.Lfms_desc_cmp:
	mov.b	@er1, r0l
	cmp.b	r4l, r0l
	bne	.Lfms_adv:8
	mov.l	er2, er2
	bne	.Lfms_pop_none:16	; ambiguous duplicate
	mov.l	er1, er2
.Lfms_adv:
	cmp.l	#fp_tools+24, er3
	bne	.Lfms_adv_ext:8
	mov.l	#fp_tools_ext, er3
	bra	.Lfms_slot:8
.Lfms_adv_ext:
	cmp.l	#fp_tools_ext+24, er3
	bne	.Lfms_slot:8
	mov.b	@fp_count:24, r0l
	beq	.Lfms_pop_none:16
	cmp.b	r4h, r0l
	bne	.Lfms_pop_none:16
	mov.b	@(1:16, er6), r0h
	mov.b	@fp_descriptors+48:24, r0l
	cmp.b	r4l, r0l
	bne	.Lfms_tool:8
	mov.l	er2, er2
	bne	.Lfms_pop_none:16
	cmp.b	#'P', r0h
	bne	.Lfms_pop_none:16
	mov.l	#fp_descriptors+48, er2
	bra	.Lfms_desc:8
.Lfms_tool:
	cmp.b	#'T', r0h
	bne	.Lfms_pop_none:16
	mov.l	er2, er2
	beq	.Lfms_pop_none:16
.Lfms_desc:
	mov.b	@(1:16, er2), r4h
	cmp.b	#1, r4h
	bhi	.Lfms_pop_none:16
	adds	#2, er2
	mov.l	er2, er1
	mov.b	@er1+, r0h
	beq	.Lfms_pop_none:16
	cmp.b	#5, r0h
	bhi	.Lfms_pop_none:16
	mov.b	#5, r3l
.Lfms_lbl:
	mov.b	@er1+, r0l
	mov.b	r0h, r0h
	beq	.Lfms_pad:8
	dec.b	r0h
	cmp.b	#'0', r0l
	blo	.Lfms_pop_none:16
	cmp.b	#'9', r0l
	bls	.Lfms_lbl_ok:8
	cmp.b	#'A', r0l
	blo	.Lfms_pop_none:16
	cmp.b	#'Z', r0l
	bhi	.Lfms_pop_none:16
	bra	.Lfms_lbl_ok:8
.Lfms_pad:
	cmp.b	#' ', r0l
	bne	.Lfms_pop_none:16
.Lfms_lbl_ok:
	dec.b	r3l
	bne	.Lfms_lbl:8
	mov.w	@er7+, r3		; r3h = dest slot
	cmp.b	#1, r4h
	bne	.Lfms_no:8
	mov.l	er2, @-er7
	mov.w	r3, @-er7
	mov.b	r4l, r0l
	sub.b	r0h, r0h
	jsr	@fp_action:24
	mov.w	@er7+, r3
	mov.l	@er7+, er2
	cmp.l	er1, er2
	bne	.Lfms_none:8
	btst	#5, r3h			; MULTI,SHIFT? gate on fk_multi_valid(code)
	beq	.Lfms_yes:8
	mov.b	r4l, r0l
	jsr	@fk_multi_valid:24
	beq	.Lfms_none:8
.Lfms_yes:
	mov.b	#'Y', r0l
	rts
.Lfms_no:
	btst	#5, r3h
	beq	.Lfms_ret_no:8
	mov.b	r4l, r0l
	jsr	@fk_multi_valid:24
	beq	.Lfms_none:8
.Lfms_ret_no:
	mov.b	#'N', r0l
	rts
.Lfms_pop_none:
	adds	#2, er7
.Lfms_none:
	sub.b	r0l, r0l
	rts

	.section .rodata
	MODS_IDENTITIES_TABLE fav_mods_identities
