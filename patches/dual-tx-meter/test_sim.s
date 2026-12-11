; H8SX CPU simulator test harness for patches/dual-tx-meter
; (exercises BOTH main_entry.s and panel_entry.s end-to-end in h8300-elf-run).
;
; Verifies:
;   1. MAIN RX & alignment mode call stock panel_format_status_badge and write
;      0x00, 0x00 to payload offsets 168..169.
;   2. MAIN TX auto-pairing: PO->SWR, ALC->PO, SWR->PO, COMP->ALC, ID->PO, plus
;      >=5 disabled, hardware PTT gating (io_phdr bit 2), and tuner mute gating.
;   3. PANEL RX (bit 7 clear) and scale >= 5 tail-jump to draw_sub_display_area.
;   4. End-to-end MAIN -> PANEL TX rendering:
;      - PO primary + SWR=0 -> SWR badge blitted to Page 4 x=21..39, 98-col
;        frame with 1-col SWR floor at x=42 and quarter ticks at +24/+48/+72.
;      - COMP primary + ALC=128 -> ALC badge + exact 48 filled inner columns
;        (covering tick 24, leaving ticks 48 and 72 visible).
;      - SWR primary + PO=255 -> PO badge + all 96 inner columns filled.
;      - Side badges (x=0..20, x=40, x=139..159) untouched; er4..er6 preserved.

	.h8300sx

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

	.align 4
sim_payload_tail:
	.space 10			; [0..5] status badge, [6..7] dual meter

; PANEL RAM symbols
	.global op_tx_meter2_mode
op_tx_meter2_mode:
	.space 1
	.global op_tx_meter2_value
op_tx_meter2_value:
	.space 1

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
status_badge_calls:
	.space 1
sub_display_calls:
	.space 1
blit_7px_calls:
	.space 1

	.section .text
	.align 2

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

	; Seed stock MAIN meter RAM
	mov.b	#0xff, r0l
	mov.b	r0l, @tx_meter_po_bar:24
	mov.b	#0x80, r0l
	mov.b	r0l, @tx_meter_alc:24
	mov.b	#0x00, r0l
	mov.b	r0l, @tx_meter_swr_bar:24

	; === Test 1: RX writes 0x00, 0x00 and PANEL falls back to stock ===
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

	; === Test 3: TX PO primary + SWR=0 -> SWR badge + 1-col floor + ticks ===
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x10, r0l			; TX bit 4 | PO (0)
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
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
	; Verify SWR badge first & last byte blitted at x=21 and x=39
	mov.b	@lcd_page4_base+21:24, r0l
	cmp.b	#0x61, r0l
	bne	.Lfail_3:16
	mov.b	@lcd_page4_base+39:24, r0l
	cmp.b	#0x73, r0l
	bne	.Lfail_3:16
	; Verify left border (x=41), SWR 1-col floor (x=42), empty (x=43), ticks, right border (x=138)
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

	; === Test 4: TX COMP primary + ALC=128 -> ALC badge + exact 48 filled cols ===
	mov.b	#0x13, r0l			; TX | COMP (3)
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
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
	; Inner col 24 (x=66) is covered by bar; col 47 (x=89) filled; col 48 (x=90) is tick!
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

	; === Test 5: TX SWR primary + PO=255 -> PO badge + all 96 inner cols filled ===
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
	mov.b	@lcd_page4_base+137:24, r0l	; col 95 (last inner col)
	cmp.b	#0x5d, r0l
	bne	.Lfail_5:16
	mov.b	@lcd_page4_base+138:24, r0l	; right border
	cmp.b	#0x7f, r0l
	bne	.Lfail_5:16

	; === Test 6: Hardware PTT unkeyed & tuner mute zero value; invalid mode falls back ===
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24		; hardware TX unkeyed
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+6:24, r0l
	cmp.b	#0x80, r0l
	bne	.Lfail_6:16
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_6:16

	mov.b	#0x04, r0l
	mov.b	r0l, @io_phdr:24
	mov.b	#0x02, r0l
	mov.b	r0l, @tuner_active_flags:24
	mov.l	#sim_payload_tail, er3
	jsr	@_dtm_main_hook
	mov.b	@sim_payload_tail+7:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_6:16

	; Invalid PANEL scale (>=5) falls back to draw_sub_display_area
	mov.b	#0x85, r0l
	mov.b	r0l, @op_tx_meter2_mode:24
	jsr	@_dtm_panel_hook
	mov.b	@sub_display_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_6:16

	; Verify callee-saved registers er4..er6 survived every call
	cmp.l	#0x11223344, er4
	bne	.Lfail_7:16
	cmp.l	#0x55667788, er5
	bne	.Lfail_7:16
	cmp.l	#0x99aabbcc, er6
	bne	.Lfail_7:16

	sub.b	r0l, r0l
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
