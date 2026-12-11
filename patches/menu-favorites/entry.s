; FT-891 MAIN 01-10: Customizable 3-slot Universal Favorites ([F]+[A]/[B]/[C]).
;
; Requires patches/key-bus (registers 4-byte erased handler pointers in
; key-bus slots 2=[A], 3=[B], 5=[C] across press, short_release, long_hold,
; multi_press, and f_chord; never hooks stock key-dispatch ROM directly).
;
; Each slot stores either a numbered menu item (0x00..0x9e = 01-01..18-03) or
; an F-LIST front-panel function (0xc0..0xea = 0xc0 + func_id 0..42), persisted
; in SPI FRAM 0x5800..0x5803 and cached in MAIN RAM 0xFF9000..0xFF9005.
; Leaves [CLAR], [F]+[CLAR], MULTI, and [F]+MULTI untouched.
;
; Handler ABI (called by key-bus):
;   Input:  r0l = key code (2=[A], 3=[B], 5=[C]).
;   Scratch: er0..er3 are saved/restored by key-bus; er4..er6 preserved.
;   Return: r0l = 1 if handled, r0l = 0 to fall through to stock.

	.h8300sx
	.section .text
	.align 2

	.global _fav_key_press
	.global _fav_short_release
	.global _fav_long_hold
	.global _fav_multi_press
	.global _fav_f_chord
	.global _fav_f_preview

; ---------------------------------------------------------------------------
; Internal helper: key_to_slot
;   Input:  r0l = key code
;   Output: r0l = 0 ([A]=2), 1 ([B]=3), 2 ([C]=5), else 0xff.
; ---------------------------------------------------------------------------
key_to_slot:
	cmp.b	#2, r0l
	beq	.Lkts_0:16
	cmp.b	#3, r0l
	beq	.Lkts_1:16
	cmp.b	#5, r0l
	beq	.Lkts_2:16
	mov.b	#0xff, r0l
	rts
.Lkts_0:
	sub.b	r0l, r0l
	rts
.Lkts_1:
	mov.b	#1, r0l
	rts
.Lkts_2:
	mov.b	#2, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: entry_is_valid
;   Input:  r0l = slot byte
;   Output: r0l = 1 if valid (0x00..0x9e or 0xc0..0xea), else 0.
; ---------------------------------------------------------------------------
entry_is_valid:
	cmp.b	#0x9e, r0l
	bls	.Leiv_ok:16
	cmp.b	#0xc0, r0l
	blo	.Leiv_bad:16
	cmp.b	#0xea, r0l
	bls	.Leiv_ok:16
.Leiv_bad:
	sub.b	r0l, r0l
	rts
.Leiv_ok:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: menu_browse_slot
;   Input:  r0l = key code
;   Output: r0l = slot 0..2 if in menu browse mode and key is A/B/C, else 0xff.
; ---------------------------------------------------------------------------
menu_browse_slot:
	mov.b	r0l, r0h		; preserve key code in r0h
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lmbs_none:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#0x08, r0l
	bne	.Lmbs_none:16

	mov.b	r0h, r0l
	jmp	@key_to_slot:24

.Lmbs_none:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: ensure_loaded
;   Ensures fav_ram_buf (4 bytes: 'F' + 3 slots) is loaded from FRAM
;   0x5800..0x5803 (or seeded with defaults if uninitialized/corrupt).
;   Preserves er1..er3; clobbers er0.
; ---------------------------------------------------------------------------
ensure_loaded:
	mov.w	@fav_ram_magic:24, r0
	cmp.w	#0xfa55, r0
	beq	.Lel_done:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@fav_ram_buf:24, r0l
	cmp.b	#0x46, r0l		; 'F'
	bne	.Lel_seed:16

	mov.b	@fav_ram_slots:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	mov.b	@fav_ram_slots+1:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	mov.b	@fav_ram_slots+2:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	bra	.Lel_mark:16

.Lel_seed:
	mov.b	#0x46, r0l
	mov.b	r0l, @fav_ram_buf:24
	mov.b	#0x0c, r0l		; 04-01 KEYER TYPE
	mov.b	r0l, @fav_ram_slots:24
	mov.b	#0x84, r0l		; 16-01 HF SSB PWR
	mov.b	r0l, @fav_ram_slots+1:24
	mov.b	#0x62, r0l		; 11-07 SSB BFO
	mov.b	r0l, @fav_ram_slots+2:24

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_write_block:24

.Lel_mark:
	mov.w	#0xfa55, r0
	mov.w	r0, @fav_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Internal helper: save_slot
;   Input: r1l = slot index (0..2), r1h = validated encoded entry byte
;   Saves into RAM cache and persists 4 bytes to FRAM 0x5800..0x5803.
; ---------------------------------------------------------------------------
save_slot:
	jsr	@ensure_loaded:24

	mov.b	#0x46, r0l
	mov.b	r0l, @fav_ram_buf:24

	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_slots, er0
	mov.b	r1h, @er0

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_write_block:24
	rts

; ---------------------------------------------------------------------------
; key-bus press[2,3,5]: _fav_key_press
; ---------------------------------------------------------------------------
_fav_key_press:
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lret_pass:16

	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus short_release[2,3,5] & multi_press[2,3,5]: suppress in menu browse
; ---------------------------------------------------------------------------
_fav_short_release:
_fav_multi_press:
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lret_pass:16

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus long_hold[2,3,5]: _fav_long_hold
; ---------------------------------------------------------------------------
_fav_long_hold:
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lret_pass:16

	mov.b	r0l, r1l		; slot 0..2
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9e, r0l
	bhi	.Llh_finish:16

	mov.b	r0l, r1h
	jsr	@save_slot:24

.Llh_finish:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[2,3,5]: _fav_f_chord
;   Input: r0l = second key code (2=[A], 3=[B], 5=[C]).
; ---------------------------------------------------------------------------
_fav_f_chord:
	jsr	@key_to_slot:24
	cmp.b	#0xff, r0l
	beq	.Lret_pass:16
	mov.b	r0l, r1l		; slot 0..2

	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lret_pass:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lret_pass:16

	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lret_pass:16

	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lret_pass:16

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	cmp.b	#0x80, r0l		; F-LIST open alone -> bind F-LIST item
	beq	.Lfc_bind_flist:16
	cmp.b	#0x00, r0l		; normal operating screen -> recall slot
	bne	.Lret_pass:16

	; --- Recall from normal operating screen ---
	jsr	@ensure_loaded:24

	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_slots, er0
	mov.b	@er0, r0l

	cmp.b	#0xc0, r0l
	bhs	.Lfc_recall_flist:16

	; Recall numbered menu item (0x00..0x9e)
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	mov.b	r0l, @menu_cursor_row:24

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfb, r0l
	or.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24
	mov.b	#1, r0l
	rts

.Lfc_recall_flist:
	; Recall F-LIST function (func_id = entry - 0xc0, 0..42)
	mov.l	er4, @-er7
	add.b	#0x40, r0l		; -0xc0 mod 256
	mov.b	r0l, r4l		; callee-saved across stock dispatch calls
	mov.b	r0l, @active_function_id:24

	; Clear any pre-existing temporary focus/toast timer so we only assign
	; softkey_temp_func_id if THIS dispatch arms softkey_focus_timer.
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

	mov.b	@key_event_flags:24, r0l
	and.b	#0xfe, r0l
	mov.b	r0l, @key_event_flags:24

	; Run function_press_dispatch with F-LIST bit 7 temporarily set so
	; softkey_assign_and_save / softkey_focus_or_clear_toast preserve A/B/C.
	mov.b	@panel_popup_screen_flags:24, r0l
	or.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	mov.b	r4l, r0l
	jsr	@function_press_dispatch:24

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	; Complete short-release functions (TNR, SPL, ZIN) unless suppressed.
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfc_check_toast:16

	mov.b	r4l, r0l
	jsr	@function_short_release_dispatch:24

.Lfc_check_toast:
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	beq	.Lfc_flist_finish:16

	mov.b	r4l, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

.Lfc_flist_finish:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	mov.l	@er7+, er4
	mov.b	#1, r0l
	rts

.Lfc_bind_flist:
	; --- Inside F-LIST: bind highlighted function to slot 0..2 ---
	mov.l	er4, @-er7
	mov.b	r1l, r4l		; preserve slot 0..2 across stock call
	jsr	@function_grid_cursor_to_func_id:24
	cmp.b	#0x2a, r0l
	bhi	.Lfc_bind_pass:16

	or.b	#0xc0, r0l		; tag as F-LIST entry (0xc0..0xea)
	mov.b	r4l, r1l
	mov.b	r0l, r1h
	jsr	@save_slot:24

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x7f, r0l		; close F-LIST cleanly
	mov.b	r0l, @panel_popup_screen_flags:24

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24
	mov.l	@er7+, er4
	mov.b	#1, r0l
	rts

.Lfc_bind_pass:
	mov.l	@er7+, er4

.Lret_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus f_preview[0] ([F] held >= 250 ms): _fav_f_preview
;   Input: er2 = operating payload base (0xff2494).
;   Writes inverted 3-char mnemonics (menu items) or inverted stock labels
;   (F-LIST items) into op_softkey_0..2 (@(100..117, er2)).
; ---------------------------------------------------------------------------
_fav_f_preview:
	jsr	@ensure_loaded:24	; preserves er1..er3

	mov.l	er4, @-er7
	add.l	#100, er2		; er2 = &op_softkey_0
	mov.l	#fav_ram_slots, er4	; er4 = &fav_ram_slots[0..2]
	mov.b	#3, r3h			; slot countdown (3..1)

.Lfp_slot_loop:
	mov.b	@er4+, r0l		; entry byte
	cmp.b	#0x9e, r0l
	bls	.Lfp_menu:16
	cmp.b	#0xc0, r0l
	blo	.Lfp_skip:16
	cmp.b	#0xea, r0l
	bhi	.Lfp_skip:16

	; F-LIST item: copy stock 6-byte function_labels[fid] with invert bit 7
	add.b	#0x40, r0l		; fid = entry - 0xc0 (0..42)
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#function_labels, er0
	mov.b	@er0+, r1l
	and.b	#0x07, r1l
	or.b	#0x80, r1l		; inverted box
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	bra	.Lfp_next:16

.Lfp_menu:
	; Menu item 0..158: copy 3-char mnemonic from fav_menu_abbr_table, inverted
	mov.b	#3, r0h
	mulxu.b	r0h, r0			; r0 = idx * 3 (0..474)
	extu.l	er0
	add.l	#fav_menu_abbr_table, er0
	mov.b	#0x83, r1l		; 3 chars, inverted
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	@er0+, r1l
	mov.b	r1l, @er2+
	mov.b	#0x20, r1l
	mov.b	r1l, @er2+
	mov.b	r1l, @er2+
	bra	.Lfp_next:16

.Lfp_skip:
	add.l	#6, er2

.Lfp_next:
	dec.b	r3h
	bne	.Lfp_slot_loop:16

	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; Original 3-char menu mnemonic table for all 159 FT-891 menu items (01-01..18-03)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
fav_menu_abbr_table:
	; 01-01..01-03 (3)
	.ascii "AGFAGMAGS"
	; 02-01..02-07 (7)
	.ascii "CTRBKLDIMDTXPKHZINPOP"
	; 03-01..03-02 (2)
	.ascii "DVRDVT"
	; 04-01..04-11 (11)
	.ascii "KYRD/DWGTBCNNUMCNTCM1CM2CM3CM4CM5"
	; 05-01..05-20 (20)
	.ascii "NBWNBRNBLBEPRFSCATCTORTSMGPFMSRECATAQSPTOTMSCMSRREFCLRAPOFAN"
	; 06-01..06-07 (7)
	.ascii "AMLAMSAMHAMKAMMAMOAMP"
	; 07-01..07-13 (13)
	.ascii "CWLCWSCWHCWKCWOCWACWBBKIBKDSHPCWFPCKQSK"
	; 08-01..08-12 (12)
	.ascii "DATPSKODSOSHDTLDTSDTHDTKDINDPTDTODBF"
	; 09-01..09-06 (6)
	.ascii "FMMFMOPKPR28R50DCS"
	; 10-01..10-11 (11)
	.ascii "RTLRTSRTHRTKRSPRRXRTXRTO"
	.ascii "RSFRMKRBF"
	; 11-01..11-09 (9)
	.ascii "SBLSBSSBHSBKSBMSBOBFOSBPBPF"
	; 12-01..12-04 (4)
	.ascii "APFCNLCNWNTW"
	; 13-01..13-02 (2)
	.ascii "SCCSPN"
	; 14-01..14-07 (7)
	.ascii "QDLSSTASTFSTDSTACHFCH"
	; 15-01..15-18 (18)
	.ascii "E1FE1LE1WE2FE2LE2WE3FE3LE3W"
	.ascii "P1FP1LP1WP2FP2LP2WP3FP3LP3W"
	; 16-01..16-23 (23)
	.ascii "PWRAMPHFP6SP6AP6PWMICAMCFMCDMC"
	.ascii "SDGADGFDGDDGTUNVXSVXGVXDAVXDVGDVDADVEMG"
	; 17-01 (1)
	.ascii "RST"
	; 18-01..18-03 (3)
	.ascii "VMNVDPVLC"
	.byte 0x00			; pad to even length (478 B)
