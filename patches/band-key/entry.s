; FT-891 MAIN 01-10: Runtime-Selectable [BAND] Key on Key Bus (patches/band-key).
;
; Menu 19-05 BAND KEY (CAT EX1905):
;   0 = PICKER  (default) Stock BAND SELECT popup (enhanced if mode-select is installed)
;   1 = UP-DN   Tap [BAND] = Band Up, [FAST]+[BAND] = Band Down
;               (repeatable while [FAST] held, either press/release order),
;               hold [BAND] = MODE SELECT, tap [FAST] alone = FAST toggle.
;
; Uses key-bus slots 11 ([BAND]) and 12 ([FAST]) with normal-screen guards so
; eco-dim Stage 2 wake/swallow (0x00cf10) and menus/popups take precedence.
; Declares conflicts = ["bandupdown"].

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global _bk_fast_press, _bk_fast_release, _bk_fast_long
	.global _bk_band_release, _bk_chord_multi
	.global _bk_menu_ops, bk_menu_desc

	.equ BK_RAM_MAGIC, 0x424b      ; 'BK'
	.equ BK_FRAM_ADDR, 0x5b6a
	.equ BK_FRAM_MAGIC, 0xa8
	.equ BK_DEFAULT_MODE, 0        ; PICKER

; Load persisted mode (0=PICKER, 1=UP-DN) into bk_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
bk_ensure_loaded:
	mov.w	@bk_cfg:24, r0
	cmp.w	#BK_RAM_MAGIC, r0
	beq	.Lel_done:8
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.w	#BK_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#BK_FRAM_MAGIC, r0l
	bne	.Lel_def:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_def:
	mov.b	#BK_DEFAULT_MODE, r0l
.Lel_store:
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.b	r0l, @bk_cfg+2:24
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
	mov.w	#BK_RAM_MAGIC, r0
	mov.w	r0, @bk_cfg:24
.Lel_done:
	rts

bk_save_fram:
	stm.l	er2-er3, @-er7
	sub.l	#4, er7
	mov.b	#BK_FRAM_MAGIC, r0l
	mov.b	r0l, @er7
	mov.b	@bk_cfg+2:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.w	#BK_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	ldm.l	@er7+, er2-er3
	rts

; Return r0l = 1 (Z=0) iff mode == UP-DN and radio is on the normal operating
; screen (no Menu, F-LIST, popup, list, test, or special screen).
; Preserves er4..er6. Clobbers er0..er3.
bk_is_updn_normal:
	bsr	bk_ensure_loaded:16
	mov.b	@bk_cfg+2:24, r0l
	beq	.Lun_no:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lun_no:8
	btst	#7, @cw_edit_and_list_flags:24
	bne	.Lun_no:8
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lun_no:8
	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lun_no:8
	btst	#3, @panel_test_mode_flags:24
	bne	.Lun_no:8
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x82, r0l
	bne	.Lun_no:8
	mov.b	#1, r0l
	rts
.Lun_no:
	sub.b	r0l, r0l
	rts

; key-bus press[12] ([FAST]): defer FAST toggle until release in UP-DN mode.
_bk_fast_press:
	bsr	bk_is_updn_normal:16
	beq	.Lbk_pass:8
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
	mov.b	#1, r0l
	rts

; key-bus long_hold[12] ([FAST]): keep State 1 alive while [FAST] held > 1 s.
_bk_fast_long:
	bsr	bk_is_updn_normal:16
	beq	.Lbk_pass:8
	mov.b	#200, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.b	#1, r0l
	rts

; key-bus short_release[12] ([FAST]): toggle FAST if no [FAST]+[BAND] chord ran.
_bk_fast_release:
	bsr	bk_is_updn_normal:16
	beq	.Lfr_clear_pass:8
	mov.b	@bk_phase:24, r0l
	sub.b	r1l, r1l
	mov.b	r1l, @bk_phase:24
	mov.b	r0l, r0l
	bne	.Lbk_consumed:8
	stm.l	er4-er6, @-er7
	jsr	@fast_toggle:24
	ldm.l	@er7+, er4-er6
.Lbk_consumed:
	mov.b	#1, r0l
	rts
.Lfr_clear_pass:
	mov.b	r0l, @bk_phase:24	; r0l is 0 from bk_is_updn_normal
.Lbk_pass:
	sub.b	r0l, r0l
	rts

; Call stock band_step_worker (clobbers ER4/ER6) while preserving key-bus ABI.
bk_call_band_step:
	stm.l	er4-er6, @-er7
	mov.b	#1, r0l
	jsr	@band_step_worker:24
	ldm.l	@er7+, er4-er6
	rts

; key-bus short_release[11] ([BAND]): tap [BAND] steps Band UP (TX-locked).
_bk_band_release:
	bsr	bk_is_updn_normal:16
	beq	.Lbk_pass:8
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
	jsr	@tx_ready_gate:24
	bne	.Lbk_consumed:8
	bclr	#2, @band_step_flags:24
	bsr	bk_call_band_step:8
	bra	.Lbk_consumed:8

; key-bus multi_press[11] & multi_press[12] ([FAST]+[BAND] in either press order):
; step Band DOWN and re-arm State 1 on key 12 so repeated [BAND] taps step again
; while [FAST] stays held without toggling FAST on release.
_bk_chord_multi:
	bsr	bk_is_updn_normal:16
	beq	.Lbk_pass:8
	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x00180000, er0	; byte 1 = bit 3 (BAND) | bit 4 (FAST) only
	bne	.Lbk_pass:8
	mov.b	#1, r0l
	mov.b	r0l, @bk_phase:24	; mark FAST spent
	jsr	@tx_ready_gate:24
	bne	.Lcm_rearm:8
	bset	#2, @band_step_flags:24
	bsr	bk_call_band_step:8
.Lcm_rearm:
	mov.w	#0x010c, r0		; key_dispatch_state=1, active_key_code=12
	mov.w	r0, @key_dispatch_state:24
	mov.b	#200, r0l
	mov.b	r0l, @key_hold_timer:24
	bra	.Lbk_consumed:8

_bk_menu_ops:
	stm.l	er2-er3, @-er7
	mov.w	r0, @-er7
	bsr	bk_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8
	bsr	bk_save_fram:16
	bra	.Lmo_get:8
.Lmo_set:
	cmp.b	#2, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @bk_cfg+2:24
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
.Lmo_get:
	mov.b	@bk_cfg+2:24, r0l
	ldm.l	@er7+, er2-er3
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC bk_menu_desc, MB_KIND_ENUM, BK_DEFAULT_MODE, 0, 1, 1, bk_menu_labels, _bk_menu_ops, "BAND KEY       "
	.align 2
bk_menu_labels:
	.ascii	"PICKER    "
	.ascii	"UP-DN     "
