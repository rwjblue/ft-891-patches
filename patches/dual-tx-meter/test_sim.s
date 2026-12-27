; H8SX CPU simulator test harness for patches/dual-tx-meter
; (exercises BOTH main_entry.s and panel_entry.s end-to-end in h8300-elf-run).
;
; Verifies:
;   1. MAIN RX & alignment mode call stock panel_format_status_badge and write
;      0x00, 0x00 to payload offsets 168..169 without touching FRAM.
;   2. Erased FRAM (0xff, 0xff) defaults to AUTO (0); AUTO pairs PO->SWR,
;      ALC->PO, SWR->PO, COMP->ALC, ID->PO, >=5 disabled; hardware PTT gating
;      (io_phdr bit 2) and tuner mute gating work identically.
;   3. Menu 19-14 (_dtm_menu_ops): GET, SET (0..5), out-of-range SET rejected,
;      COMMIT writes [0xab, val] to FRAM 0x5b7e..0x5b7f, cold-boot reload
;      restores persisted setting, out-of-range FRAM byte defaults to AUTO.
;   4. Explicit secondary meter choices (1=PO, 2=ALC, 3=SWR, 4=COMP, 5=ID):
;      - SWR primary + explicit ALC -> ALC badge + bar (issue #293 case).
;      - PO primary + explicit COMP -> calls meter_calc_comp, renders COMP badge + bar.
;      - PO primary + explicit ID -> reads tx_meter_id, renders ID badge + bar.
;      - SWR primary + explicit SWR (same as primary) -> renders cleanly.
;      - PTT unkeyed / tuner mute skip meter_calc_comp and zero value.
;   5. PANEL RX (bit 7 clear) and scale >= 5 tail-jump to draw_sub_display_area;
;      side badges (x=0..20, x=40, x=139..159) untouched; er4..er6 preserved.

	.h8300sx
	.include "include/menu_bus.inc"

	.section .rodata
	.align 4

; Synthetic 19-byte badge bitmaps (no vendor artwork)
sim_bmp_po:
	.byte 0x41,0x42,0x43,0x44,0x45,0x46,0x47,0x48,0x49,0x4a
	.byte 0x4b,0x4c,0x4d,0x4e,0x4f,0x50,0x51,0x52,0x53
sim_bmp_alc:
	.byte 0x51,0x52,0x53,0x54,0x55,0x56,0x57,0x58,0x59,0x5a
	.byte 0x5b,0x5c,0x5d,0x5e,0x5f,0x60,0x61,0x62,0x63
sim_bmp_swr:
	.byte 0x61,0x62,0x63,0x64,0x65,0x66,0x67,0x68,0x69,0x6a
	.byte 0x6b,0x6c,0x6d,0x6e,0x6f,0x70,0x71,0x72,0x73
sim_bmp_comp:
	.byte 0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x29,0x2a
	.byte 0x2b,0x2c,0x2d,0x2e,0x2f,0x30,0x31,0x32,0x33
sim_bmp_id:
	.byte 0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x39,0x3a
	.byte 0x3b,0x3c,0x3d,0x3e,0x3f,0x40,0x41,0x42,0x43

	.align 2
; Stock-format 12-byte sprite descriptors: x, ybit, page_ptr, bmp_ptr, w, h
sim_desc_po:
	.byte 21, 0
	.long sim_dummy_page3
	.long sim_bmp_po
	.byte 19, 7
sim_desc_alc:
	.byte 21, 0
	.long sim_dummy_page3
	.long sim_bmp_alc
	.byte 19, 7
sim_desc_swr:
	.byte 21, 0
	.long sim_dummy_page3
	.long sim_bmp_swr
	.byte 19, 7
sim_desc_comp:
	.byte 21, 0
	.long sim_dummy_page3
	.long sim_bmp_comp
	.byte 19, 7
sim_desc_id:
	.byte 21, 0
	.long sim_dummy_page3
	.long sim_bmp_id
	.byte 19, 7

	.align 4
	.global meter_badge_desc_ptrs
meter_badge_desc_ptrs:
	.long sim_desc_po
	.long sim_desc_alc
	.long sim_desc_swr
	.long sim_desc_comp
	.long sim_desc_id

	.section .bss
	.align 4

; MAIN RAM symbols
	.global wait_display_flags
wait_display_flags:
	.space 1
	.global radio_mode_flags
radio_mode_flags:
	.space 1
	.global tuner_active_flags
tuner_active_flags:
	.space 1
	.global io_phdr
io_phdr:
	.space 1
	.global panel_meter_mode_byte
panel_meter_mode_byte:
	.space 1
	.global tx_meter_po_bar
tx_meter_po_bar:
	.space 1
	.global tx_meter_alc
tx_meter_alc:
	.space 1
	.global tx_meter_swr_bar
tx_meter_swr_bar:
	.space 1
	.global tx_meter_id
tx_meter_id:
	.space 1

	.align 4
	.global dtm_cfg
dtm_cfg:
	.space 4

	.align 4
sim_payload_tail:
	.space 10			; [0..5] status badge, [6..7] dual meter

; Simulated 2-byte FRAM backing 0x5b7e..0x5b7f
sim_fram:
	.space 2
sim_comp_val:
	.space 1
comp_calc_calls:
	.space 1
fram_read_calls:
	.space 1
fram_write_calls:
	.space 1
sim_fram_bad_addr:
	.space 1

; PANEL RAM symbols
	.global op_tx_meter2_mode
op_tx_meter2_mode:
	.space 1
	.global op_tx_meter2_value
op_tx_meter2_value:
	.space 1
	.global op_cw_decode_flags
op_cw_decode_flags:
	.space 1
	.global op_sub_text_line
op_sub_text_line:
	.space 15

	.align 4
	.global lcd_page4_base
lcd_page4_base:
	.space 160
sim_dummy_page3:
	.space 160

; Stub state & counters
sim_sprite_x:
	.space 1
sim_sprite_ybit:
	.space 1
sim_sprite_w:
	.space 1
sim_sprite_h:
	.space 1
sim_text_x:
	.space 1
sim_text_ybit:
	.space 1
sim_text_count:
	.space 1
sim_rendered_text:
	.space 16
status_badge_calls:
	.space 1
sub_display_calls:
	.space 1
blit_7px_calls:
	.space 1
small_text_calls:
	.space 1

	.section .text
	.align 2

; Stub: stock fram_read_block(r1=addr, r2=len, er3=dst); clobbers er0..er3
	.global fram_read_block
fram_read_block:
	cmp.w	#0x5b7e, r1
	bne	.Lfr_bad:8
	cmp.w	#2, r2
	bne	.Lfr_bad:8
	mov.b	@fram_read_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_read_calls:24
	mov.b	@sim_fram:24, r0l
	mov.b	r0l, @er3+
	mov.b	@sim_fram+1:24, r0l
	mov.b	r0l, @er3+
	mov.l	#0xdead1111, er0
	mov.l	#0xdead2222, er1
	mov.l	#0xdead3333, er2
	mov.l	#0xdead4444, er3
	rts
.Lfr_bad:
	mov.b	#1, r0l
	mov.b	r0l, @sim_fram_bad_addr:24
	rts

; Stub: stock fram_write_block(r1=addr, r2=len, er3=src); clobbers er0..er3
	.global fram_write_block
fram_write_block:
	cmp.w	#0x5b7e, r1
	bne	.Lfw_bad:8
	cmp.w	#2, r2
	bne	.Lfw_bad:8
	mov.b	@fram_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_calls:24
	mov.b	@er3+, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	@er3+, r0l
	mov.b	r0l, @sim_fram+1:24
	mov.l	#0xbeef1111, er0
	mov.l	#0xbeef2222, er1
	mov.l	#0xbeef3333, er2
	mov.l	#0xbeef4444, er3
	rts
.Lfw_bad:
	mov.b	#1, r0l
	mov.b	r0l, @sim_fram_bad_addr:24
	rts

; Stub: stock meter_calc_comp returns bar reading in r0l and intentionally clobbers er0..er6
	.global meter_calc_comp
meter_calc_comp:
	mov.b	@comp_calc_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @comp_calc_calls:24
	mov.l	#0x13572468, er1
	mov.l	#0x24681357, er2
	mov.l	#0x35792468, er3
	mov.l	#0x468a3579, er4
	mov.l	#0x579b468a, er5
	mov.l	#0x68ac579b, er6
	mov.l	#0xaaaa5500, er0
	mov.b	@sim_comp_val:24, r0l
	rts

; Stub: stock panel_format_status_badge writes 6 spaces at er3 and clobbers er0..er2
	.global panel_format_status_badge
panel_format_status_badge:
	mov.b	@status_badge_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @status_badge_calls:24
	mov.b	#0x20, r0l
	mov.b	#6, r0h
.Lsb_loop:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsb_loop:16
	mov.l	#0xdeadbeef, er0
	mov.l	#0xcafebabe, er1
	mov.l	#0x11223344, er2
	rts

; Stub: stock draw_sub_display_area
	.global draw_sub_display_area
draw_sub_display_area:
	mov.b	@sub_display_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sub_display_calls:24
	rts

; Stub: stock load_text_descriptor (matches PANEL 0x005062 exact layout)
	.global load_text_descriptor
load_text_descriptor:
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_text_x:24
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_text_ybit:24
	mov.l	@er5+, er2
	mov.l	@er5+, er1
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_text_count:24
	rts

; Stub: stock render_text_small_6px (copies sim_text_count chars from er1 into
; sim_rendered_text, paints 5 cols x 0x2a at er2 + x + 6*i for non-space chars,
; and intentionally clobbers er4..er6 like real glyph_render_small_6px)
	.global render_text_small_6px
render_text_small_6px:
	mov.b	@small_text_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @small_text_calls:24
	sub.l	er0, er0
	mov.b	@sim_text_x:24, r0l
	add.l	er0, er2			; er2 = page4 + x
	mov.l	#sim_rendered_text, er3
	mov.b	@sim_text_count:24, r4l
.Lrts_char:
	cmp.b	#0, r4l
	beq	.Lrts_done:8
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	mov.b	#0x00, r0h
	cmp.b	#0x20, r0l
	beq	.Lrts_paint:8
	mov.b	#0x2a, r0h			; bits 1,3,5 -> inside y=33..37
.Lrts_paint:
	mov.b	#5, r5l
.Lrts_col:
	mov.b	r0h, @er2+
	dec.b	r5l
	bne	.Lrts_col:8
	inc.l	#1, er2				; 1-px inter-char gap (6-px pitch)
	dec.b	r4l
	bra	.Lrts_char:8
.Lrts_done:
	mov.l	#0x77777777, er4
	mov.l	#0x88888888, er5
	mov.l	#0x99999999, er6
	rts

; Stub: stock load_sprite_descriptor (matches PANEL 0x005084 exact layout)
	.global load_sprite_descriptor
load_sprite_descriptor:
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_sprite_x:24
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_sprite_ybit:24
	mov.l	@er5+, er2
	mov.l	@er5+, er1
	mov.b	@er5+, r0l
	mov.b	r0l, @sim_sprite_w:24
	mov.b	@er5, r0l
	mov.b	r0l, @sim_sprite_h:24
	rts

; Stub: stock blit_sprite_7px (copies sim_sprite_w bytes from er1 to er2 + sim_sprite_x,
; intentionally clobbering er6/er4/er0 like real blit_sprite_masked)
	.global blit_sprite_7px
blit_sprite_7px:
	mov.b	@blit_7px_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @blit_7px_calls:24
	sub.l	er0, er0
	mov.b	@sim_sprite_x:24, r0l
	add.l	er0, er2
	mov.b	@sim_sprite_w:24, r0h
.Lbl_loop:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lbl_loop:16
	mov.l	#0x55555555, er4
	mov.l	#0x66666666, er6
	rts

; Helper: seed lcd_page4_base with sentinels outside x=21..39 and x=41..138
seed_page4:
	mov.l	#lcd_page4_base, er2
	sub.b	r0l, r0l
	mov.b	#160, r0h
.Lsp_clr:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsp_clr:16

	mov.b	#0xa5, r0l
	mov.b	r0l, @lcd_page4_base:24		; x=0
	mov.b	r0l, @lcd_page4_base+19:24	; x=19
	mov.b	#0x5a, r0l
	mov.b	r0l, @lcd_page4_base+20:24	; x=20
	mov.b	#0x3c, r0l
	mov.b	r0l, @lcd_page4_base+40:24	; x=40
	mov.b	#0xc3, r0l
	mov.b	r0l, @lcd_page4_base+139:24	; x=139
	mov.b	#0x5a, r0l
	mov.b	r0l, @lcd_page4_base+140:24	; x=140
	mov.b	r0l, @lcd_page4_base+159:24	; x=159
	rts

; Helper: verify side-badge & gutter sentinels are intact (returns r0l=0 ok, 1 fail)
check_page4_guards:
	mov.b	@lcd_page4_base:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+19:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+20:24, r0l
	cmp.b	#0x5a, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+40:24, r0l
	cmp.b	#0x3c, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+139:24, r0l
	cmp.b	#0xc3, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+140:24, r0l
	cmp.b	#0x5a, r0l
	bne	.Lcpg_bad:16
	mov.b	@lcd_page4_base+159:24, r0l
	cmp.b	#0x5a, r0l
	bne	.Lcpg_bad:16
	sub.b	r0l, r0l
	rts
.Lcpg_bad:
	mov.b	#1, r0l
	rts

	.global _main
_main:
	; Seed callee-saved sentinels
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5
	mov.l	#0x99aabbcc, er6

	; Seed erased FRAM (0xff, 0xff) and stock MAIN meter RAM
	mov.b	#0xff, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	r0l, @sim_fram+1:24
	mov.b	#0xff, r0l
	mov.b	r0l, @tx_meter_po_bar:24
	mov.b	#0x80, r0l
	mov.b	r0l, @tx_meter_alc:24
	mov.b	#0x00, r0l
	mov.b	r0l, @tx_meter_swr_bar:24
	mov.b	#0x40, r0l
	mov.b	r0l, @tx_meter_id:24
	mov.b	#0xc0, r0l
	mov.b	r0l, @sim_comp_val:24

	; === Test 1: RX writes 0x00, 0x00 without FRAM read and PANEL falls back to stock ===
	sub.b	r0l, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @tuner_active_flags:24
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#0x00, r0l
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.b	#0xaa, r0l
	mov.b	r0l, @sim_payload_tail+6:24
	mov.b	r0l, @sim_payload_tail+7:24

	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@status_badge_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail_1:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_1:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_1:16

	; Feed RX wire bytes to PANEL -> must call draw_sub_display_area
	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@_dtm_panel_hook
	mov.b	@sub_display_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@blit_7px_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail_1:16

	; === Test 2: Alignment mode stays 100% stock on TX ===
	mov.b	#0x80, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @wait_display_flags:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_2:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_2:16
	sub.b	r0l, r0l
	mov.b	r0l, @radio_mode_flags:24

	; === Test 3: Erased FRAM -> AUTO: TX PO primary + SWR=0 -> SWR badge + 1-col floor ===
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x10, r0l			; TX bit 4 | PO (0)
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x82, r0l			; active | SWR (2)
	bne	.Lfail_3:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_3:16

	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x61, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+39:24, r0l
	cmp.b	#0x73, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+41:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+42:24, r0l
	cmp.b	#0x5d, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+43:24, r0l
	cmp.b	#0x41, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+66:24, r0l	; 42 + 24
	cmp.b	#0x63, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+90:24, r0l	; 42 + 48
	cmp.b	#0x63, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+114:24, r0l	; 42 + 72
	cmp.b	#0x63, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+138:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail_3:16

	; === Test 4: AUTO COMP primary + ALC=128 -> ALC badge + exact 48 filled cols ===
	mov.b	#0x13, r0l			; TX | COMP (3)
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@fram_read_calls:24, r0l	; cached in RAM, still 1 read
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x81, r0l			; active | ALC (1)
	bne	.Lfail_4:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x80, r0l
	bne	.Lfail_4:16

	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_4:16
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x51, r0l			; ALC badge[0]
	bne	.Lfail_4:16
	mov.b	@lcd_page4_base+66:24, r0l
	cmp.b	#0x5d, r0l
	bne	.Lfail_4:16
	mov.b	@lcd_page4_base+89:24, r0l
	cmp.b	#0x5d, r0l
	bne	.Lfail_4:16
	mov.b	@lcd_page4_base+90:24, r0l
	cmp.b	#0x63, r0l
	bne	.Lfail_4:16
	mov.b	@lcd_page4_base+91:24, r0l
	cmp.b	#0x41, r0l
	bne	.Lfail_4:16

	; === Test 5: AUTO SWR primary + PO=255 -> PO badge + all 96 inner cols filled ===
	mov.b	#0x12, r0l			; TX | SWR (2)
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x80, r0l			; active | PO (0)
	bne	.Lfail_5:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_5:16

	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_5:16
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x41, r0l			; PO badge[0]
	bne	.Lfail_5:16
	mov.b	@lcd_page4_base+137:24, r0l
	cmp.b	#0x5d, r0l
	bne	.Lfail_5:16
	mov.b	@lcd_page4_base+138:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail_5:16

	; === Test 6: Menu 19-14 SET/COMMIT/cold-boot & explicit SWR+ALC (#293) ===
	mov.b	#MB_OP_GET, r0l
	jsr	@_dtm_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail_6:16

	; Out-of-range SET(6) must be ignored
	mov.b	#6, r0h
	mov.b	#MB_OP_SET, r0l
	jsr	@_dtm_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail_6:16

	; SET(2 = ALC) + COMMIT -> FRAM [0xab, 2]
	mov.b	#2, r0h
	mov.b	#MB_OP_SET, r0l
	jsr	@_dtm_menu_ops
	cmp.b	#2, r0l
	bne	.Lfail_6:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_dtm_menu_ops
	cmp.b	#2, r0l
	bne	.Lfail_6:16
	mov.b	@sim_fram:24, r0l
	cmp.b	#0xab, r0l
	bne	.Lfail_6:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_6:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_6:16

	; Cold boot reload (clear RAM magic) restores 2 (ALC)
	sub.w	r0, r0
	mov.w	r0, @dtm_cfg:24
	mov.b	#0x12, r0l			; TX | SWR (2) primary
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_6:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x81, r0l			; active | ALC (1) paired with SWR primary!
	bne	.Lfail_6:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x80, r0l
	bne	.Lfail_6:16

	; === Test 7: Explicit COMP (4) & ID (5) & same-as-primary SWR (3) ===
	; Explicit COMP (4) -> calls meter_calc_comp, emits 0x83 + 0xc0, renders COMP badge
	mov.b	#4, r0h
	mov.b	#MB_OP_SET, r0l
	jsr	@_dtm_menu_ops
	mov.b	#0x10, r0l			; TX | PO primary
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@comp_calc_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x83, r0l			; active | COMP (3)
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0xc0, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_7:16
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x21, r0l			; COMP badge[0]
	bne	.Lfail_7:16

	; PTT unkeyed skips meter_calc_comp and zeroes value
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@comp_calc_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_7:16

	; Tuner mute skips meter_calc_comp and zeroes value
	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#0x02, r0l
	mov.b	r0l, @tuner_active_flags:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@comp_calc_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_7:16
	sub.b	r0l, r0l
	mov.b	r0l, @tuner_active_flags:24

	; Explicit ID (5) -> reads tx_meter_id (0x40), renders ID badge
	mov.b	#5, r0h
	mov.b	#MB_OP_SET, r0l
	jsr	@_dtm_menu_ops
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x84, r0l			; active | ID (4)
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x40, r0l
	bne	.Lfail_7:16
	mov.b	@sim_payload_tail+6:24, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	@sim_payload_tail+7:24, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x31, r0l			; ID badge[0]
	bne	.Lfail_7:16

	; Explicit SWR (3) when primary is also SWR (2) -> emits 0x82 cleanly
	mov.b	#3, r0h
	mov.b	#MB_OP_SET, r0l
	jsr	@_dtm_menu_ops
	mov.b	#0x12, r0l			; TX | SWR primary
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x82, r0l
	bne	.Lfail_7:16

	; === Test 8: Out-of-range FRAM defaults to AUTO; invalid PANEL scale falls back ===
	mov.b	#0xab, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	#7, r0l				; out of range (>= 6)
	mov.b	r0l, @sim_fram+1:24
	sub.w	r0, r0
	mov.w	r0, @dtm_cfg:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_dtm_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail_8:16

	; Invalid PANEL scale (>=5) falls back to draw_sub_display_area
	mov.b	#0x85, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	jsr	@_dtm_panel_hook
	mov.b	@sub_display_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_8:16

	; No bad FRAM addresses/lengths
	mov.b	@sim_fram_bad_addr:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail_8:16

	; === Test 9: Page-4 Horizontal Split with cw-decode active (byte 172 bit 0) ===
	; Populate 15-char op_sub_text_line = "ABCDE  CQ N1RWJ" -> last 10 chars = "  CQ N1RWJ"
	mov.l	#op_sub_text_line, er2
	mov.b	#'A', r0l
	mov.b	r0l, @er2+
	mov.b	#'B', r0l
	mov.b	r0l, @er2+
	mov.b	#'C', r0l
	mov.b	r0l, @er2+
	mov.b	#'D', r0l
	mov.b	r0l, @er2+
	mov.b	#'E', r0l
	mov.b	r0l, @er2+
	mov.b	#' ', r0l
	mov.b	r0l, @er2+
	mov.b	#' ', r0l
	mov.b	r0l, @er2+
	mov.b	#'C', r0l
	mov.b	r0l, @er2+
	mov.b	#'Q', r0l
	mov.b	r0l, @er2+
	mov.b	#' ', r0l
	mov.b	r0l, @er2+
	mov.b	#'N', r0l
	mov.b	r0l, @er2+
	mov.b	#'1', r0l
	mov.b	r0l, @er2+
	mov.b	#'R', r0l
	mov.b	r0l, @er2+
	mov.b	#'W', r0l
	mov.b	r0l, @er2+
	mov.b	#'J', r0l
	mov.b	r0l, @er2

	; Upper bits of byte 172 without bit 0 (0xfe) must stay full-width (no text call)
	mov.b	#0xfe, r0l
	mov.b	r0l, @op_cw_decode_flags:24
	mov.b	#0x80, r0l			; active | PO
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	#0x00, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	mov.b	@small_text_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+138:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail_10:16

	; Split mode: byte 172 = 0xa1 (bit 0 set), SWR val=0 -> 1-col floor, ticks 8/16/24
	mov.b	#0xa1, r0l
	mov.b	r0l, @op_cw_decode_flags:24
	mov.b	#0x82, r0l			; active | SWR
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	#0x00, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_10:16
	mov.b	@small_text_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_text_x:24, r0l
	cmp.b	#77, r0l
	bne	.Lfail_10:16
	mov.b	@sim_text_ybit:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_text_count:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_10:16
	mov.b	@sim_rendered_text+2:24, r0l	; 'C' from "  CQ N1RWJ"
	cmp.b	#'C', r0l
	bne	.Lfail_10:16
	mov.b	@sim_rendered_text+9:24, r0l	; 'J'
	cmp.b	#'J', r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+41:24, r0l
	cmp.b	#0x7f, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+42:24, r0l	; SWR 1-col floor
	cmp.b	#0x5d, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+43:24, r0l
	cmp.b	#0x41, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+50:24, r0l	; 42 + 8
	cmp.b	#0x63, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+58:24, r0l	; 42 + 16
	cmp.b	#0x63, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+66:24, r0l	; 42 + 24
	cmp.b	#0x63, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+74:24, r0l	; right border
	cmp.b	#0x7f, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+75:24, r0l	; 2-px blank gap
	cmp.b	#0x00, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+76:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+135:24, r0l	; last painted col of 'J'
	cmp.b	#0x2a, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+136:24, r0l	; trailing blank col
	cmp.b	#0x00, r0l
	bne	.Lfail_10:16

	; Split mode: PO val=128 -> 16 filled cols (x=42..57), middle tick at x=58
	mov.b	#0x01, r0l
	mov.b	r0l, @op_cw_decode_flags:24
	mov.b	#0x80, r0l			; active | PO
	mov.b	r0l, @op_tx_meter2_mode:24
	mov.b	#0x80, r0l			; 128
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	mov.b	@lcd_page4_base+57:24, r0l	; col 15 filled
	cmp.b	#0x5d, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+58:24, r0l	; col 16 tick
	cmp.b	#0x63, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+59:24, r0l	; col 17 empty
	cmp.b	#0x41, r0l
	bne	.Lfail_10:16

	; Split mode: PO val=255 -> all 32 inner cols filled (x=42..73), right border x=74
	mov.b	#0xff, r0l
	mov.b	r0l, @op_tx_meter2_value:24
	jsr	@seed_page4
	jsr	@_dtm_panel_hook
	jsr	@check_page4_guards
	cmp.b	#0, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+73:24, r0l	; col 31 filled
	cmp.b	#0x5d, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+74:24, r0l	; right border
	cmp.b	#0x7f, r0l
	bne	.Lfail_10:16
	mov.b	@lcd_page4_base+75:24, r0l	; gap untouched
	cmp.b	#0x00, r0l
	bne	.Lfail_10:16

	; Verify callee-saved registers er4..er6 survived every call
	cmp.l	#0x11223344, er4
	bne	.Lfail_9:16
	cmp.l	#0x55667788, er5
	bne	.Lfail_9:16
	cmp.l	#0x99aabbcc, er6
	bne	.Lfail_9:16

	sub.b	r0l, r0l
	rts

.Lfail_10:
	mov.b	#10, r0l
	rts

.Lfail_1:
	mov.b	#1, r0l
	rts
.Lfail_2:
	mov.b	#2, r0l
	rts
.Lfail_3:
	mov.b	#3, r0l
	rts
.Lfail_4:
	mov.b	#4, r0l
	rts
.Lfail_5:
	mov.b	#5, r0l
	rts
.Lfail_6:
	mov.b	#6, r0l
	rts
.Lfail_7:
	mov.b	#7, r0l
	rts
.Lfail_8:
	mov.b	#8, r0l
	rts
.Lfail_9:
	mov.b	#9, r0l
	rts
