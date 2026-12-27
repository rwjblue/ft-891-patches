; Exercise the production scheduler wrapper with stock routines stubbed out.
	.h8300sx
	.data
	.global state, tick_elapsed_delta, operating_mode, cw_keyer_ctrl_flags
	.global cw_mem_play_rec_flags, vox_and_keyer_flags, menu_cw_keyer_type
	.global active_cw_speed_wpm, cw_spot_flags, radio_mode_flags, cw_config
	.global wait_display_flags, tx_rx_seq_state, mox_flags, cat_control_flags, io_phdr
	.equ cw_config, 0x5b74
state:                  .space 28
tick_elapsed_delta:     .byte 10
operating_mode:         .byte 2
cw_keyer_ctrl_flags:    .byte 0
cw_mem_play_rec_flags:  .byte 0
vox_and_keyer_flags:    .byte 0x40
menu_cw_keyer_type:     .byte 0x10
active_cw_speed_wpm:   .byte 20
cw_spot_flags:          .byte 0
radio_mode_flags:      .byte 0
wait_display_flags:    .byte 0
tx_rx_seq_state:       .byte 0
mox_flags:             .byte 0
cat_control_flags:     .byte 0
io_phdr:               .byte 0
contact:               .byte 0
calls:                 .byte 0
frame:                 .space 183

	.text
	.global _main, cw_keying_task, cw_calc_dot_ticks, fram_read_block, fram_write_block
cw_keying_task:
	mov.b @contact:24, r0l
	mov.b r0l, @cw_keyer_ctrl_flags:24
	mov.b @calls:24, r0l
	inc.b r0l
	mov.b r0l, @calls:24
	mov.l #0x10203040, er0
	mov.l #0x50607080, er1
	mov.l #0x90a0b0c0, er2
	mov.l #0xd0e0f001, er3
	orc #0x05, ccr               ; return with Z and C set
	rts

cw_calc_dot_ticks:
	mov.w #60, r0
	rts

fram_read_block:
	mov.w #0xffff, r0            ; erased setting
	mov.w r0, @er3
fram_write_block:
	rts

	.macro put target, value
	mov.b #\value, r0l
	mov.b r0l, @\target:24
	.endm

	.macro expect target, value
	mov.b @\target:24, r0l
	cmp.b #\value, r0l
	bne .Lfail:16
	.endm

_main:
	sub.b r0l, r0l
	jsr @_cw_event:24
	expect state+1, 0            ; cold boot defaults to OFF
	put contact, 1
	jsr @_cw_observe:24
	expect calls, 1              ; even OFF still calls stock keying
	expect cw_keyer_ctrl_flags, 1
	expect state+3, 0

	put state+1, 1
	put contact, 0
	mov.l er7, er6
	jsr @_cw_observe:24
	bne .Lfail:16
	bcc .Lfail:16
	cmp.l er6, er7
	bne .Lfail:16
	cmp.l #0x10203040, er0
	bne .Lfail:16
	cmp.l #0x50607080, er1
	bne .Lfail:16
	cmp.l #0x90a0b0c0, er2
	bne .Lfail:16
	cmp.l #0xd0e0f001, er3
	bne .Lfail:16
	expect calls, 2
	expect state+3, 20           ; stock key release armed the paddle decoder

	put contact, 1
	mov.b #6, r4l
.Lmark:
	jsr @_cw_observe:24
	dec.b r4l
	bne .Lmark
	put contact, 0
	mov.b #13, r4l
.Lgap:
	jsr @_cw_observe:24
	dec.b r4l
	bne .Lgap
	; Seed upper bits of payload byte 172 (@(173, er1)) to prove only bit 0 is touched.
	put frame+173, 0xaa
	mov.l #frame, er1
	jsr @_cw_display:24
	expect frame+37, 1
	expect frame+42, 32
	expect frame+56, 'E'
	expect frame+173, 0xab       ; bit 0 set (CW_DECODE_LINE_ACTIVE), bits 7..1 preserved

	; An occupied sub-line must not be touched, and byte 172 bit 0 must be cleared.
	put frame+56, 'X'
	put frame+173, 0xab
	mov.l #frame, er1
	jsr @_cw_display:24
	expect frame+56, 'X'
	expect frame+173, 0xaa       ; bit 0 cleared while preserving bits 7..1

	; An active overlay must also yield and clear byte 172 bit 0.
	put frame+37, 0
	put frame+8, 0x01
	put frame+173, 0x55
	mov.l #frame, er1
	jsr @_cw_display:24
	expect frame+37, 0
	expect frame+173, 0x54

	; Inactive source (OFF / cleared) must clear byte 172 bit 0.
	put frame+8, 0
	put state+3, 0
	put frame+173, 0x01
	mov.l #frame, er1
	jsr @_cw_display:24
	expect frame+37, 0
	expect frame+173, 0x00

	sub.b r0l, r0l
	rts
.Lfail:
	mov.b #1, r0l
	rts
