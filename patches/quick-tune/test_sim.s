; Link the real provider for the combined CPU harness. No test stubs enter
; either patch. RadioSim separately checks the fixed ABI addresses.
	.include "patches/tx-bus/test_stubs.s"
	.include "patches/tx-bus/abi.s"
	.include "patches/tx-bus/entry.s"
	.include "patches/tx-bus/start-keys.s"

	.bss
	.align 2
	.global qt_cfg, fram_read_block, fram_write_block
qt_cfg: .space 4
qt_record: .space 4
	.text
fram_read_block:
	mov.l @qt_record:24, er0
	mov.l er0, @er3
	rts
fram_write_block:
	mov.l @er3, er0
	mov.l er0, @qt_record:24
	rts

; SELECT requests a close. Function Pages then sends RUN_RX on the same press.
	.macro select_tool
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	jsr @_qt_tool:24
	cmp.w #0x5258, r0
	bne .Lbad_select:16
	mov.b @txb_active:24, r0l
	bne .Lbad_select:16
	mov.b #7, r0l
	jsr @_qt_tool:24
	sub.b r1l, r1l
	mov.b r1l, @held_keys:24
	.endm

	.macro countdown ticks, suffix
	mov.w #\ticks, r0
	mov.w r0, @txb_ticks:24
	mov.b #0, r0l
	mov.b r0l, @fake_payload+7:24
	mov.l #fake_payload-1, er1
	jsr @_qt_operating_text:24
	mov.b @fake_payload+7:24, r0l
	cmp.b #2, r0l
	bne .Lfail8:16
	mov.l @fake_payload+152:24, er0
	cmp.l #0x2054554e, er0 ; " TUN"
	bne .Lfail8:16
	mov.w @fake_payload+156:24, r0
	cmp.w #0x4520, r0     ; "E "
	bne .Lfail8:16
	mov.l @fake_payload+158:24, er0
	cmp.l #\suffix, er0
	bne .Lfail8:16
	.endm

; --- Test entry point ---
	.global _main
_main:
	mov.b #0x80, r0l
	mov.b r0l, @panel_link:24
	; 1. Cold-boot guard: pre-seed garbage magic & active=1, verify reset to idle
	mov.w	#0xbeef, r0
	mov.w	r0, @txb_ram_magic:24
	mov.b	#1, r0l
	mov.b	r0l, @txb_active:24
	jsr	@_txb_seq_poll:24
	mov.b	@txb_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail1:16
	mov.w	@txb_ram_magic:24, r0
	cmp.w	#0x5154, r0
	bne	.Lfail1:16

	; 2. Out-of-band selection rejects with error beep and zero TX
	sub.b	r0l, r0l
	mov.b	r0l, @stub_band_ok:24
	select_tool
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@txb_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	@stub_err_beeps:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16

	; 3. In-band selection activates with 1000 ticks and enc1 snapshot
	mov.b	#1, r0l
	mov.b	r0l, @stub_band_ok:24
	mov.b	#0x37, r0l
	mov.b	r0l, @panel_enc1_raw:24
	select_tool
	cmp.b	#1, r0l
	bne	.Lfail3:16
	mov.b	@rx_restores:24, r0l
	cmp.b	#2, r0l			; rejected and allowed SPLIT checks
	bne	.Lfail3:16
	mov.b	@txb_active:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail3:16
	mov.w	@txb_ticks:24, r0
	cmp.w	#1000, r0
	bne	.Lfail3:16
	mov.b	@txb_enc1_snap:24, r0l
	cmp.b	#0x37, r0l
	bne	.Lfail3:16

	; Sequencer poll keys cw_spot_flags bit 1
	jsr	@_txb_seq_poll:24
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail3:16

	; 4. Power cap enforces min(5 W, active_power) and preserves er1
	mov.l	#0x12345678, er1
	mov.b	#100, r0l
	jsr	@_txb_power_cap:24
	cmp.b	#5, r0l
	bne	.Lfail4:16
	cmp.l	#0x12345678, er1
	bne	.Lfail4:16

	mov.b	#3, r0l
	jsr	@_txb_power_cap:24
	cmp.b	#3, r0l
	bne	.Lfail4:16

	; 5. SWR bar and badge override
	mov.b	#0x55, r0l
	mov.b	r0l, @tx_meter_swr_bar:24
	mov.b	#0x22, r0l
	mov.b	r0l, @tx_meter_swr:24
	jsr	@_qt_meter_bar:24
	cmp.b	#0x55, r0l
	bne	.Lfail5:16
	cmp.b	#0x22, r1l
	bne	.Lfail5:16

	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x50, r0l		; peak hold + TX + PO
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#fake_payload + 112, er2 ; slot 2 start; stub adds 6 -> +118
	jsr	@_qt_meter_badge:24
	mov.b	@panel_meter_mode_byte:24, r0l
	cmp.b	#0x52, r0l		; peak hold + TX + SWR
	bne	.Lfail5:16
	mov.b	@fake_payload + 10:24, r0l
	bne	.Lfail5:16		; popup byte untouched
	mov.b	@fake_payload + 12:24, r0l
	cmp.b	#0x52, r0l
	bne	.Lfail5:16
	sub.b	r0l, r0l
	mov.b	r0l, @wait_display_flags:24

	; 6. Modal key press (phase 0) aborts and suppresses release
	mov.b	#0, r0h
	mov.b	#1, r0l
	jsr	@_qt_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	@txb_active:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail6:16

	; A new request must not lift the lock or restart during teardown.
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.b #7, r0l
	jsr @_qt_tool:24
	mov.b @txb_active:24, r0l
	cmp.b #2, r0l
	bne .Lfail6:16
	; Scheduler runs before the next sequencer poll. Keep capping even
	; with an idle sequencer if the RF gate is still high.
	mov.b	#100, r0l
	jsr	@_txb_power_cap:24
	cmp.b	#5, r0l
	bne	.Lfail6:16
	mov.b	#4, r0l
	mov.b	r0l, @io_phdr:24
	jsr	@_txb_seq_poll:24
	mov.b	@txb_active:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24
	jsr	@_txb_seq_poll:24

	; A late hold cannot restart. A busy PANEL rejects before a band check.
	mov.w #0x0200, r0
	jsr @_qt_modal_key:24
	mov.b #0x90, r0l
	mov.b r0l, @panel_link:24
	select_tool
	mov.b @txb_active:24, r0l
	bne .Lfail6:16
	mov.b @rx_restores:24, r0l
	cmp.b #2, r0l
	bne .Lfail6:16
	mov.b #0x80, r0l
	mov.b r0l, @panel_link:24

	; Idle power cap & meter pass through to stock
	mov.b	#100, r0l
	jsr	@_txb_power_cap:24
	cmp.b	#100, r0l
	bne	.Lfail6:16
	jsr	@_qt_meter_bar:24
	cmp.b	#0x99, r0l
	bne	.Lfail6:16

	; 7. VFO dial abort + BAND/FAST matrix abort + 10-second timeout abort
	select_tool
	mov.b	#0x38, r0l
	mov.b	r0l, @panel_enc1_raw:24
	jsr	@_txb_seq_poll:24
	mov.b	@txb_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16

	; BAND/FAST bit in debounced_key_matrix_1 aborts immediately
	select_tool
	mov.b	#0x10, r0l
	mov.b	r0l, @debounced_key_matrix_1:24
	jsr	@_txb_seq_poll:24
	mov.b	@txb_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16
	sub.b	r0l, r0l
	mov.b	r0l, @debounced_key_matrix_1:24

	; Render boundary values from the live provider, even on irregular calls.
	select_tool
	countdown 2000, 0x32307320 ; "20s "
	countdown 1900, 0x31397320 ; "19s "
	countdown 1001, 0x31317320 ; "11s "
	countdown 1000, 0x31307320 ; "10s "
	countdown 901,  0x31307320 ; "10s "
	countdown 900,  0x39732020 ; "9s  "
	countdown 101,  0x32732020 ; "2s  "
	countdown 100,  0x31732020 ; "1s  "
	countdown 1,    0x31732020 ; "1s  "

	; At two ticks, the first 10 ms pulse still keys, the second stops.
	mov.w	#2, r0
	mov.w	r0, @txb_ticks:24
	mov.b	#0x01, r0l		; 10 ms pulse
	mov.b	r0l, @dial_motion_flags:24
	jsr	@_txb_seq_poll:24	; 2 -> 1 (still active)
	mov.b	@txb_active:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail7:16
	jsr	@_txb_seq_poll:24	; 1 -> 0 (auto-stop)
	mov.b	@txb_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail7:16

	; A completed request writes its top-center slot, but yields to an
	; existing warning and preserves the Display Bus callee-saved registers.
	sub.b r0l, r0l
	mov.b r0l, @fake_payload+7:24
	mov.l #fake_payload-1, er1
	mov.l #0x12345678, er4
	jsr @_qt_operating_text:24
	cmp.l #0x12345678, er4
	bne .Lfail8:16
	cmp.l #fake_payload-1, er1
	bne .Lfail8:16
	mov.l @fake_payload+152:24, er0
	cmp.l #0x2054494d, er0 ; " TIM"
	bne .Lfail8:16
	mov.l #0x20204869, er0 ; start of stock HI-SWR text
	mov.l er0, @fake_payload+152:24
	jsr @_qt_operating_text:24
	mov.l @fake_payload+152:24, er0
	cmp.l #0x20204869, er0
	bne .Lfail8:16

	; Only SHORTCUT accepts one letter. No held chord, MULTI, or
	; bare release can start via the new TX Bus operation.
	.macro shortcut mask, expected
	mov.l #\mask, er0
	mov.l er0, @held_keys:24
	mov.w #8, r0
	jsr @_qt_tool:24
	mov.b @txb_active:24, r0l
	cmp.b #\expected, r0l
	bne .Lbad_select:16
	.endm
	; Configured shortcut uses the same settings and rejects chords.
	mov.w #0x0905, r0
	mov.w r0, @qt_cfg+2:24
	shortcut 0, 0
	shortcut 0x01000000, 0
	shortcut 0x06000000, 0
	shortcut 0x04000001, 0
	shortcut 0x20000000, 3
	mov.w @txb_ticks:24, r0
	cmp.w #2000, r0
	bne .Lbad_select:16
	mov.b #100, r0l
	jsr @_txb_power_cap:24
	cmp.b #9, r0l
	bne .Lbad_select:16
	mov.l #0x22000000, er0
	mov.l er0, @held_keys:24
	jsr @_txb_seq_poll:24
	mov.b @txb_active:24, r0l
	bne .Lbad_select:16
	sub.b	r0l, r0l
	rts

.Lbad_select: mov.b #9, r0l
	rts
.Lfail1: mov.b #1, r0l
	rts
.Lfail2: mov.b #2, r0l
	rts
.Lfail3: mov.b #3, r0l
	rts
.Lfail4: mov.b #4, r0l
	rts
.Lfail5: mov.b #5, r0l
	rts
.Lfail6: mov.b #6, r0l
	rts
.Lfail7: mov.b #7, r0l
	rts
.Lfail8: mov.b #8, r0l
	rts
