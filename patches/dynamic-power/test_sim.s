; H8SX CPU simulator test harness for patches/dynamic-power/entry.s.
;
; Verifies real H8SX assembly execution in h8sx_elf_run:
;   1. DRAW writes "\x03PWR  " with zero side effects and preserves er4..er6.
;   2. SELECT returns CLOSE_RX (0x5258).
;   3. RUN_RX (7) and SHORTCUT (8) resolve all 60 band_group (0..5) x mode (0..9)
;      combinations identically to power_slot_for_mode, close aux popup, call
;      FPW1 when present, and fall back to stock Menu browse when FPW1 absent.
;   4. TX/menu/popup/special guards fail closed and ignored opcodes return 0.
	.h8300sx

	.section .bss
	.align 4
	.global synth_tx_pwr_band_group, synth_tx_mode_id
	.global fav_auto_marker, fav_api_marker, menu_selected_index, menu_cursor_row
	.global radio_mode_flags, panel_popup_screen_flags, panel_list_screen_flags
	.global panel_special_mode_flags, cw_edit_and_list_flags, wait_display_flags
	.global tx_rx_seq_state, mox_flags, cw_spot_flags, cat_control_flags
	.global io_phdr, tuner_active_flags, vfo_temp_and_tx_flags
fav_auto_marker: .space 4
fav_api_marker: .space 4
synth_tx_pwr_band_group: .space 1
synth_tx_mode_id: .space 1
menu_selected_index: .space 1
menu_cursor_row: .space 1
radio_mode_flags: .space 1
panel_popup_screen_flags: .space 1
panel_list_screen_flags: .space 1
panel_special_mode_flags: .space 1
cw_edit_and_list_flags: .space 1
wait_display_flags: .space 1
tx_rx_seq_state: .space 1
mox_flags: .space 1
cw_spot_flags: .space 1
cat_control_flags: .space 1
io_phdr: .space 1
tuner_active_flags: .space 1
vfo_temp_and_tx_flags: .space 1

	.align 4
cell_buf: .space 8
aux_close_calls: .space 1
fdp1_calls: .space 1
fdp1_last: .space 1
fpw1_calls: .space 1
fpw1_last: .space 1
beep_calls: .space 1

	.section .rodata
; Expected resolved index for modes 0..9 on HF (0..3); +3 on 50 MHz (4..5).
expected_hf:
	.byte 0x84, 0x84, 0x86, 0x86, 0x85, 0x86, 0x86, 0x86, 0x86, 0x86

	.section .text
	.align 2
	.global panel_popup_aux_close, fav_auto_recall, fav_api_recall, beep_long_hold_confirm
panel_popup_aux_close:
	mov.b @aux_close_calls:24, r0l
	inc.b r0l
	mov.b r0l, @aux_close_calls:24
	bclr #3, @panel_popup_screen_flags:24
	mov.l #0x11112222, er4        ; verify _pwr_tool preserves er4..er6
	mov.l #0x33334444, er5
	mov.l #0x55556666, er6
	rts

fav_auto_recall:
	mov.b r0l, @fdp1_last:24
	mov.b @fdp1_calls:24, r0l
	inc.b r0l
	mov.b r0l, @fdp1_calls:24
	mov.l #0xbbbb2222, er1
	rts

fav_api_recall:
	mov.b r0l, @fpw1_last:24
	mov.b @fpw1_calls:24, r0l
	inc.b r0l
	mov.b r0l, @fpw1_calls:24
	mov.l #0xaaaa1111, er1
	rts

beep_long_hold_confirm:
	mov.b @beep_calls:24, r0l
	inc.b r0l
	mov.b r0l, @beep_calls:24
	rts

reset_all:
	sub.b r0l, r0l
	mov.b r0l, @wait_display_flags:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @mox_flags:24
	mov.b r0l, @cw_spot_flags:24
	mov.b r0l, @cat_control_flags:24
	mov.b r0l, @io_phdr:24
	mov.b r0l, @tuner_active_flags:24
	mov.b r0l, @vfo_temp_and_tx_flags:24
	mov.b r0l, @radio_mode_flags:24
	mov.b r0l, @panel_popup_screen_flags:24
	mov.b r0l, @panel_list_screen_flags:24
	mov.b r0l, @panel_special_mode_flags:24
	mov.b r0l, @cw_edit_and_list_flags:24
	mov.b r0l, @menu_selected_index:24
	mov.b r0l, @menu_cursor_row:24
	mov.b r0l, @aux_close_calls:24
	mov.b r0l, @fdp1_calls:24
	mov.b r0l, @fdp1_last:24
	mov.b r0l, @fpw1_calls:24
	mov.b r0l, @fpw1_last:24
	mov.b r0l, @beep_calls:24
	rts

	.global _main
_main:
	mov.l er7, er6
	mov.l #0x44444444, er4
	mov.l #0x55555555, er5

	; === Test 1: DRAW writes "\x03PWR  " (at odd alignment too) ===
	jsr @reset_all
	sub.b r0l, r0l
	mov.l #cell_buf+1, er1
	jsr @_pwr_tool
	cmp.l #0x44444444, er4
	bne .Lfail_1:16
	cmp.l #0x55555555, er5
	bne .Lfail_1:16
	mov.b @cell_buf+1:24, r0l
	cmp.b #3, r0l
	bne .Lfail_1:16
	mov.b @cell_buf+2:24, r0l
	cmp.b #'P', r0l
	bne .Lfail_1:16
	mov.b @cell_buf+3:24, r0l
	cmp.b #'W', r0l
	bne .Lfail_1:16
	mov.b @cell_buf+4:24, r0l
	cmp.b #'R', r0l
	bne .Lfail_1:16
	mov.b @cell_buf+5:24, r0l
	cmp.b #' ', r0l
	bne .Lfail_1:16
	mov.b @cell_buf+6:24, r0l
	cmp.b #' ', r0l
	bne .Lfail_1:16

	; === Test 2: SELECT returns 0x5258 ("RX") ===
	mov.b #1, r0l
	jsr @_pwr_tool
	cmp.w #0x5258, r0
	bne .Lfail_2:16

	; === Test 3: Exhaustive 6x10 band/mode resolution via FDP1 (primary) ===
	mov.l #0x46445031, er0        ; FDP1 installed (Menu Favorites 1.11+)
	mov.l er0, @fav_auto_marker:24
	mov.l #0x46505731, er0        ; FPW1 also present; FDP1 wins
	mov.l er0, @fav_api_marker:24
	sub.b r4l, r4l                ; band_group 0..5
.Lband_loop:
	sub.b r4h, r4h                ; tx_mode 0..9
.Lmode_loop:
	jsr @reset_all
	mov.b r4l, @synth_tx_pwr_band_group:24
	mov.b r4h, @synth_tx_mode_id:24
	mov.b #0x08, r0l              ; aux popup active -> must close cleanly
	mov.b r0l, @panel_popup_screen_flags:24
	mov.b #7, r0l                 ; RUN_RX
	btst #0, r4h
	beq .Ldo_call
	mov.b #8, r0l                 ; SHORTCUT on odd modes
.Ldo_call:
	mov.l #0x12345678, er5
	jsr @_pwr_tool
	cmp.l #0x12345678, er5        ; callee-saved preserved across stock stubs
	bne .Lfail_3:16
	cmp.w #0, r0
	bne .Lfail_3:16
	mov.b @aux_close_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_3:16
	mov.b @panel_popup_screen_flags:24, r0l
	bne .Lfail_3:16
	mov.b @fdp1_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_3:16
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_3:16
	mov.b @beep_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_3:16
	mov.b r4h, r0l
	extu.w r0
	extu.l er0
	add.l #expected_hf, er0
	mov.b @er0, r0l
	cmp.b #4, r4l
	blo .Lchk_idx
	add.b #3, r0l
.Lchk_idx:
	mov.b @fdp1_last:24, r1l
	cmp.b r0l, r1l
	bne .Lfail_3:16
	inc.b r4h
	cmp.b #10, r4h
	blo .Lmode_loop:16
	inc.b r4l
	cmp.b #6, r4l
	blo .Lband_loop:16

	; === Test 3b: Legacy FPW1 fallback when FDP1 absent ===
	jsr @reset_all
	mov.l #0xffffffff, er0
	mov.l er0, @fav_auto_marker:24
	mov.l #0x46505731, er0
	mov.l er0, @fav_api_marker:24
	mov.b #4, r0l                 ; 50 MHz CW -> 16-06 (0x89)
	mov.b r0l, @synth_tx_pwr_band_group:24
	mov.b #2, r0l
	mov.b r0l, @synth_tx_mode_id:24
	mov.b #7, r0l
	jsr @_pwr_tool
	mov.b @fdp1_calls:24, r0l
	bne .Lfail_3:16
	mov.b @fpw1_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_3:16
	mov.b @fpw1_last:24, r0l
	cmp.b #0x89, r0l
	bne .Lfail_3:16

	; === Test 4: Fallback to stock Menu browse when FDP1 and FPW1 absent ===
	jsr @reset_all
	mov.l #0xffffffff, er0
	mov.l er0, @fav_auto_marker:24
	mov.l er0, @fav_api_marker:24
	mov.b #5, r0l                 ; 50 MHz
	mov.b r0l, @synth_tx_pwr_band_group:24
	mov.b #4, r0l                 ; AM -> 16-05 (0x88)
	mov.b r0l, @synth_tx_mode_id:24
	mov.b #2, r0l
	mov.b r0l, @menu_cursor_row:24
	mov.b #7, r0l
	jsr @_pwr_tool
	cmp.w #0, r0
	bne .Lfail_4:16
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_4:16
	mov.b @menu_selected_index:24, r0l
	cmp.b #0x88, r0l
	bne .Lfail_4:16
	mov.b @menu_cursor_row:24, r0l
	bne .Lfail_4:16
	mov.b @radio_mode_flags:24, r0l
	cmp.b #0x08, r0l
	bne .Lfail_4:16
	mov.b @beep_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_4:16

	; === Test 5: Guards fail closed and unknown opcodes return 0 ===
	mov.l #0x46505731, er0
	mov.l er0, @fav_api_marker:24
	jsr @reset_all
	mov.b #0x80, r0l
	mov.b r0l, @wait_display_flags:24
	mov.b #7, r0l
	jsr @_pwr_tool
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_5:16
	jsr @reset_all
	mov.b #0x80, r0l
	mov.b r0l, @panel_popup_screen_flags:24
	mov.b #8, r0l
	jsr @_pwr_tool
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_5:16
	.irp allowed,0x02,0x04,0x06
	jsr @reset_all
	mov.b #\allowed, r0l          ; sticky/stale post-Menu-edit bits allowed
	mov.b r0l, @radio_mode_flags:24
	mov.b #7, r0l
	jsr @_pwr_tool
	mov.b @fpw1_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_5:16
	.endr
	.irp blocked,0x01,0x08,0x0c,0x80
	jsr @reset_all
	mov.b #\blocked, r0l
	mov.b r0l, @radio_mode_flags:24
	mov.b #7, r0l
	jsr @_pwr_tool
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_5:16
	.endr
	jsr @reset_all
	mov.b #2, r0l                 ; DRAW_PAGE -> ignored
	jsr @_pwr_tool
	cmp.w #0, r0
	bne .Lfail_5:16
	mov.b @fpw1_calls:24, r0l
	bne .Lfail_5:16

	cmp.l er6, er7
	bne .Lfail_5:16
	sub.l er0, er0
	rts

.Lfail_1: mov.b #1, r0l
	rts
.Lfail_2: mov.b #2, r0l
	rts
.Lfail_3: mov.b #3, r0l
	rts
.Lfail_4: mov.b #4, r0l
	rts
.Lfail_5: mov.b #5, r0l
	rts
