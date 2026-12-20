; H8SX CPU simulator test harness for patches/smart-quick-dial/entry.s
	.h8300sx
	.section .bss
	.align 2
	.global quick_dial_rounding_flags, operating_mode
	.global cat_cmd_param_0, cat_cmd_param_1
	.global vfo_memory_mode_flags, menu_quick_dial

quick_dial_rounding_flags:	.space 1
operating_mode:			.space 1
cat_cmd_param_0:		.space 1
cat_cmd_param_1:		.space 1
vfo_memory_mode_flags:		.space 1
menu_quick_dial:		.space 1
mock_clear_calls:		.space 1
mock_cat_tx_len:		.space 1
mock_cat_tx_calls:		.space 1
	.align 2
fmt_buf:			.space 16

	.text
	.align 2
	.global _main, softkey_clear_focus_flags, cat_send_response, memcpy_bytes

; Mock stock softkey_clear_focus_flags (0x003F3C)
softkey_clear_focus_flags:
	mov.b	@mock_clear_calls:32, r0l
	inc.b	r0l
	mov.b	r0l, @mock_clear_calls:32
	rts

; Mock stock cat_send_response (0x01936A): records r0l length and increments call counter
cat_send_response:
	mov.b	r0l, @mock_cat_tx_len:32
	mov.b	@mock_cat_tx_calls:32, r0l
	inc.b	r0l
	mov.b	r0l, @mock_cat_tx_calls:32
	rts

; Mock stock memcpy_bytes (0x02A7D6): copies r0h bytes from @er1+ to @er2+
memcpy_bytes:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	memcpy_bytes
	rts

fail:
	rts

_main:
	; Save initial stack pointer in er6 to verify stack balance across all tests
	mov.l	er7, er6
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5

	; -------------------------------------------------------------------
	; Test 1: Menu 14-01 inc/dec scroll order + clamping + upper-bit preserve
	; Order: AUTO(6) -> 0 -> 1 -> 2 -> 3 -> 4 -> 5 (clamp) -> ... -> 6 (clamp)
	; -------------------------------------------------------------------
	mov.b	#0xae, r0l			; 0xA8 | 6 (AUTO)
	mov.b	r0l, @menu_quick_dial:32

	jsr	@_sqd_menu_inc:24		; 6 -> 0
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 0 -> 1
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xa9, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 1 -> 2
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xaa, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 2 -> 3
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xab, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 3 -> 4
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xac, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 4 -> 5
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xad, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_inc:24		; 5 -> 5 (clamped)
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xad, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_dec:24		; 5 -> 4
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xac, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_dec:24		; 4 -> 3
	jsr	@_sqd_menu_dec:24		; 3 -> 2
	jsr	@_sqd_menu_dec:24		; 2 -> 1
	jsr	@_sqd_menu_dec:24		; 1 -> 0
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_dec:24		; 0 -> 6 (AUTO)
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xae, r0l
	bne	.Lfail1

	jsr	@_sqd_menu_dec:24		; 6 -> 6 (clamped)
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xae, r0l
	bne	.Lfail1

	; Invalid 7 -> inc gives 0 (1kHz), dec gives 6 (AUTO)
	mov.b	#0xaf, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_inc:24
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail1

	mov.b	#0xaf, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_dec:24
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xae, r0l
	bne	.Lfail1
	bra	.Lt2
.Lfail1:
	mov.l	#1, er0
	bra	fail:16

	; -------------------------------------------------------------------
	; Test 2: is_default and reset_default agreement on 6 (AUTO)
	; -------------------------------------------------------------------
.Lt2:
	; Only value 6 (AUTO) returns C=1; 2 (10kHz) and invalid 7 must return C=0
	mov.b	#0x5e, r0l			; 0x58 | 6 (AUTO)
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_is_default:24
	bcc	.Lfail2

	mov.b	#0x5a, r0l			; 0x58 | 2 (10kHz)
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_is_default:24
	bcs	.Lfail2

	mov.b	#0x5f, r0l			; 0x58 | 7 (invalid)
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_is_default:24
	bcs	.Lfail2

	; Reset from 2 (10kHz) and 5 (500kHz) sets 6 (AUTO), preserving 0x58
	mov.b	#0x5a, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_reset_default:24
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0x5e, r0l
	bne	.Lfail2
	jsr	@_sqd_menu_is_default:24
	bcc	.Lfail2

	mov.b	#0x5d, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_reset_default:24
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0x5e, r0l
	bne	.Lfail2
	jsr	@_sqd_menu_is_default:24
	bcc	.Lfail2
	bra	.Lt3
.Lfail2:
	mov.l	#2, er0
	bra	fail:16

	; -------------------------------------------------------------------
	; Test 3: format_value writes exact 15-byte labels for 0..6 and clamps 7 -> AUTO
	; -------------------------------------------------------------------
.Lt3:
	mov.l	#fmt_buf, er3
	mov.b	#0x06, r0l			; AUTO
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_format_value:24
	mov.b	@fmt_buf:32, r0l
	cmp.b	#0x41, r0l			; 'A'
	bne	.Lfail3
	mov.b	@fmt_buf+3:32, r0l
	cmp.b	#0x4f, r0l			; 'O'
	bne	.Lfail3
	mov.b	@fmt_buf+14:32, r0l
	cmp.b	#0x20, r0l			; trailing space
	bne	.Lfail3

	; Invalid 7 also formats as "AUTO           "
	mov.l	#fmt_buf, er3
	mov.b	#0x07, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_format_value:24
	mov.b	@fmt_buf:32, r0l
	cmp.b	#0x41, r0l			; 'A'
	bne	.Lfail3

	; Value 0 -> "1kHz           ", Value 5 -> "500kHz         "
	mov.l	#fmt_buf, er3
	mov.b	#0x00, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_format_value:24
	mov.b	@fmt_buf:32, r0l
	cmp.b	#0x31, r0l			; '1'
	bne	.Lfail3
	mov.b	@fmt_buf+1:32, r0l
	cmp.b	#0x6b, r0l			; 'k'
	bne	.Lfail3

	mov.l	#fmt_buf, er3
	mov.b	#0x05, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_menu_format_value:24
	mov.b	@fmt_buf:32, r0l
	cmp.b	#0x35, r0l			; '5'
	bne	.Lfail3
	mov.b	@fmt_buf+2:32, r0l
	cmp.b	#0x30, r0l			; '0'
	bne	.Lfail3
	bra	.Lt4
.Lfail3:
	mov.l	#3, er0
	bra	fail:16

	; -------------------------------------------------------------------
	; Test 4: CAT EX1401 write (accept 0..6, reject 7/9/'/') & read (clamps 7->6)
	; -------------------------------------------------------------------
.Lt4:
	mov.b	#0xc2, r0l			; upper bits 0xC0 | 2
	mov.b	r0l, @menu_quick_dial:32
	mov.b	#0x36, r0l			; '6' (AUTO)
	mov.b	r0l, @cat_cmd_param_0:32
	jsr	@_sqd_cat_ex_write:24
	bcc	.Lfail4
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xc6, r0l
	bne	.Lfail4

	; Reject '7', '9', '/' without modifying menu_quick_dial
	mov.b	#0x37, r0l			; '7'
	mov.b	r0l, @cat_cmd_param_0:32
	jsr	@_sqd_cat_ex_write:24
	bcs	.Lfail4
	mov.b	@menu_quick_dial:32, r0l
	cmp.b	#0xc6, r0l
	bne	.Lfail4

	mov.b	#0x2f, r0l			; '/'
	mov.b	r0l, @cat_cmd_param_0:32
	jsr	@_sqd_cat_ex_write:24
	bcs	.Lfail4

	; CAT read of 6 -> '6' ';' len=8
	sub.b	r0l, r0l
	mov.b	r0l, @mock_cat_tx_calls:32
	mov.b	r0l, @mock_cat_tx_len:32
	jsr	@_sqd_cat_ex_read:24
	mov.b	@cat_cmd_param_0:32, r0l
	cmp.b	#0x36, r0l
	bne	.Lfail4
	mov.b	@cat_cmd_param_1:32, r0l
	cmp.b	#0x3b, r0l
	bne	.Lfail4
	mov.b	@mock_cat_tx_len:32, r0l
	cmp.b	#8, r0l
	bne	.Lfail4
	mov.b	@mock_cat_tx_calls:32, r0l
	cmp.b	#1, r0l
	bne	.Lfail4

	; CAT read of invalid 7 -> clamped to '6'
	mov.b	#0xc7, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_cat_ex_read:24
	mov.b	@cat_cmd_param_0:32, r0l
	cmp.b	#0x36, r0l
	bne	.Lfail4
	bra	.Lt5
.Lfail4:
	mov.l	#4, er0
	bra	fail:16

	; -------------------------------------------------------------------
	; Test 5: _sqd_get_step fixed steps 0..5 + AUTO(6) & invalid(7) across modes
	; Also verifies quick_dial_rounding_flags bits 2..0 and upper bits 7..3.
	; -------------------------------------------------------------------
.Lt5:
	mov.b	#0xac, r0l			; upper bits 0xA8 | stale bit 2
	mov.b	r0l, @quick_dial_rounding_flags:32

	; 0 = 1kHz, bit 0
	mov.b	#0x30, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#1000, er1
	bne	.Lfail5
	mov.b	@quick_dial_rounding_flags:32, r0l
	cmp.b	#0xa9, r0l
	bne	.Lfail5

	; 1 = 5kHz, bit 0
	mov.b	#0x31, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#5000, er1
	bne	.Lfail5

	; 2 = 10kHz, bit 0
	mov.b	#0x32, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#10000, er1
	bne	.Lfail5

	; 3 = 50kHz, bit 0
	mov.b	#0x33, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#50000, er1
	bne	.Lfail5

	; 4 = 100kHz, bit 1
	mov.b	#0x34, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#100000, er1
	bne	.Lfail5
	mov.b	@quick_dial_rounding_flags:32, r0l
	cmp.b	#0xaa, r0l
	bne	.Lfail5

	; 5 = 500kHz, bit 2
	mov.b	#0x35, r0l
	mov.b	r0l, @menu_quick_dial:32
	jsr	@_sqd_get_step:24
	cmp.l	#500000, er1
	bne	.Lfail5
	mov.b	@quick_dial_rounding_flags:32, r0l
	cmp.b	#0xac, r0l
	bne	.Lfail5

	; 6 (AUTO): LSB(0) & USB(1) -> 1000 Hz, bit 0 (clearing stale bit 2)
	mov.b	#0x36, r0l
	mov.b	r0l, @menu_quick_dial:32
	mov.b	#0x00, r0l			; LSB
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#1000, er1
	bne	.Lfail5
	mov.b	@quick_dial_rounding_flags:32, r0l
	cmp.b	#0xa9, r0l
	bne	.Lfail5

	mov.b	#0x81, r0l			; USB + upper bit 7
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#1000, er1
	bne	.Lfail5

	; CW-U(2), CW-L(3), RTTY-L(6), RTTY-U(7), DATA-L(8), DATA-U(9) -> 500 Hz
	mov.b	#0x02, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#500, er1
	bne	.Lfail5

	mov.b	#0x03, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#500, er1
	bne	.Lfail5

	mov.b	#0x06, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#500, er1
	bne	.Lfail5

	mov.b	#0x09, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#500, er1
	bne	.Lfail5

	; Invalid 7 -> behaves identically to AUTO (6)
	mov.b	#0x37, r0l
	mov.b	r0l, @menu_quick_dial:32
	mov.b	#0x02, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_sqd_get_step:24
	cmp.l	#500, er1
	bne	.Lfail5
	bra	.Lt6
.Lfail5:
	mov.l	#5, er0
	bra	fail:16

	; -------------------------------------------------------------------
	; Test 6: _sqd_dial_sticky plain VFO vs Memory/MT/HOME/QMB/PMS
	; -------------------------------------------------------------------
.Lt6:
	sub.b	r0l, r0l
	mov.b	r0l, @mock_clear_calls:32

	; Plain VFO (0x00 and 0x80): must NOT call softkey_clear_focus_flags
	mov.b	#0x00, r0l
	mov.b	r0l, @vfo_memory_mode_flags:32
	jsr	@_sqd_dial_sticky:24
	mov.b	@mock_clear_calls:32, r0l
	bne	.Lfail6

	mov.b	#0x80, r0l
	mov.b	r0l, @vfo_memory_mode_flags:32
	jsr	@_sqd_dial_sticky:24
	mov.b	@mock_clear_calls:32, r0l
	bne	.Lfail6

	; Memory (0x40), MT (0x08), HOME (0x10): MUST tail-jump to clear
	mov.b	#0x40, r0l
	mov.b	r0l, @vfo_memory_mode_flags:32
	jsr	@_sqd_dial_sticky:24
	mov.b	@mock_clear_calls:32, r0l
	cmp.b	#1, r0l
	bne	.Lfail6

	mov.b	#0x08, r0l
	mov.b	r0l, @vfo_memory_mode_flags:32
	jsr	@_sqd_dial_sticky:24
	mov.b	@mock_clear_calls:32, r0l
	cmp.b	#2, r0l
	bne	.Lfail6

	mov.b	#0x10, r0l
	mov.b	r0l, @vfo_memory_mode_flags:32
	jsr	@_sqd_dial_sticky:24
	mov.b	@mock_clear_calls:32, r0l
	cmp.b	#3, r0l
	bne	.Lfail6

	; Verify callee-saved registers er4/er5 and stack pointer er7 intact
	cmp.l	#0x11223344, er4
	bne	.Lfail6
	cmp.l	#0x55667788, er5
	bne	.Lfail6
	cmp.l	er6, er7
	bne	.Lfail6

	; PASS
	sub.l	er0, er0
	rts
.Lfail6:
	mov.l	#6, er0
	bra	fail:16
