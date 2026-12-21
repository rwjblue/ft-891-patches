; H8SX CPU simulator harness for patches/cat-dvs-upload/entry.s.
; Verifies _dvs_up_tx_expect_hook, _dvs_up_rx_dispatch_hook, and _cat_dvs_ds.
; Exit 0 passes; any other exit is the failing case number.

	.h8300sx
	.data
	.align 2
	.global dvs_up_ram, cat_cmd_buffer, dsp_tx_queue_count
	.global dsp_rx_expect_mode, dsp_rx_byte0, dsp_rx_byte1, tx_rx_seq_state

dvs_up_ram:
	.space 24
cat_cmd_buffer:
	.space 64
dsp_tx_queue_count:
	.byte 0
dsp_rx_expect_mode:
	.byte 0
dsp_rx_byte0:
	.byte 0
dsp_rx_byte1:
	.byte 0
tx_rx_seq_state:
	.byte 0

marker:
	.byte 0
reply_len:
	.byte 0
pushed_count:
	.byte 0
last_op:
	.byte 0
last_lo:
	.byte 0
last_hi:
	.byte 0
tx_resume_hit:
	.byte 0
tx_resume_z:
	.byte 0
rx_resume_hit:
	.byte 0
rx_resume_r0l:
	.byte 0

	.text
	.align 2
	.global cat_cmd_ds_stock, cat_send_error, cat_send_reply
	.global dsp_queue_push, dsp_tx_expect_resume, dsp_rx_dispatch_resume
	.global _main

; Markers: 1=stock, 2=error, 3=reply
cat_cmd_ds_stock:
	mov.b	#1, r0l
	mov.b	r0l, @marker:24
	rts

cat_send_error:
	mov.b	#2, r0l
	mov.b	r0l, @marker:24
	rts

cat_send_reply:
	mov.b	r0l, @reply_len:24
	mov.b	#3, r0l
	mov.b	r0l, @marker:24
	rts

dsp_queue_push:
	mov.b	r0l, @last_op:24
	mov.b	r1l, @last_lo:24
	mov.b	r1h, @last_hi:24
	mov.b	@pushed_count:24, r2l
	inc.b	r2l
	mov.b	r2l, @pushed_count:24
	mov.b	@dsp_tx_queue_count:24, r2l
	inc.b	r2l
	mov.b	r2l, @dsp_tx_queue_count:24
	rts

; Simulates 0x01F028 (beq 0x01F042) reached via jmp from _dvs_up_tx_expect_hook
dsp_tx_expect_resume:
	beq	.Ltx_was_zero
	mov.b	#0, r0l
	bra	.Ltx_rec
.Ltx_was_zero:
	mov.b	#1, r0l
.Ltx_rec:
	mov.b	r0l, @tx_resume_z:24
	mov.b	#1, r0l
	mov.b	r0l, @tx_resume_hit:24
	rts

; Simulates 0x0203E4 reached via jmp from _dvs_up_rx_dispatch_hook
dsp_rx_dispatch_resume:
	mov.b	r0l, @rx_resume_r0l:24
	mov.b	#1, r0l
	mov.b	r0l, @rx_resume_hit:24
	rts

	.macro check_eq addr, val
	mov.b	@\addr:24, r0l
	cmp.b	#\val, r0l
	bne	.Lfail:16
	.endm

	.macro reset_state
	sub.b	r0l, r0l
	mov.b	r0l, @marker:24
	mov.b	r0l, @reply_len:24
	mov.b	r0l, @pushed_count:24
	mov.b	r0l, @dsp_tx_queue_count:24
	mov.b	r0l, @tx_rx_seq_state:24
	.endm

_main:
	mov.l	er7, er6
	sub.b	r4l, r4l

	; Case 1: _dvs_up_tx_expect_hook sets mode 7 for 0xF8 with Z=0
	inc.b	r4l
	mov.b	#0xf8, r0h
	mov.b	#0, r0l
	jsr	@_dvs_up_tx_expect_hook:24
	check_eq dsp_rx_expect_mode, 7
	check_eq tx_resume_hit, 1
	check_eq tx_resume_z, 0

	; Case 2: _dvs_up_tx_expect_hook sets mode 8 for 0xF9 with Z=0
	inc.b	r4l
	mov.b	#0xf9, r0h
	mov.b	#0, r0l
	jsr	@_dvs_up_tx_expect_hook:24
	check_eq dsp_rx_expect_mode, 8
	check_eq tx_resume_z, 0

	; Case 3: _dvs_up_tx_expect_hook preserves mode 0 for 3-byte write 0x79 with Z=1
	inc.b	r4l
	mov.b	#0x79, r0h
	mov.b	#0, r0l
	jsr	@_dvs_up_tx_expect_hook:24
	check_eq dsp_rx_expect_mode, 0
	check_eq tx_resume_z, 1

	; Case 4: _dvs_up_rx_dispatch_hook captures mode 7 (0xF8) into dvs_up_ram[0..2]
	inc.b	r4l
	mov.b	#7, r0l
	mov.b	r0l, @dsp_rx_expect_mode:24
	mov.b	#0x12, r0l
	mov.b	r0l, @dsp_rx_byte0:24
	mov.b	#0x80, r0l
	mov.b	r0l, @dsp_rx_byte1:24
	jsr	@_dvs_up_rx_dispatch_hook:24
	check_eq dvs_up_ram+0, 0x12
	check_eq dvs_up_ram+1, 0x80
	check_eq dvs_up_ram+2, 1

	; Case 5: _dvs_up_rx_dispatch_hook forwards stock mode 1 to resume with r0l=byte0
	inc.b	r4l
	mov.b	#1, r0l
	mov.b	r0l, @dsp_rx_expect_mode:24
	mov.b	#0x5a, r0l
	mov.b	r0l, @dsp_rx_byte0:24
	sub.b	r0l, r0l
	mov.b	r0l, @rx_resume_hit:24
	jsr	@_dvs_up_rx_dispatch_hook:24
	check_eq rx_resume_hit, 1
	check_eq rx_resume_r0l, 0x5a

	; Case 6: Non-DS01 ("DS;") falls through to stock error stub
	inc.b	r4l
	reset_state
	mov.b	#'D', r0l
	mov.b	r0l, @cat_cmd_buffer+0:24
	mov.b	#'S', r0l
	mov.b	r0l, @cat_cmd_buffer+1:24
	mov.b	#0, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 1

	; Case 7: "DS01I;" replies 15 bytes with ready='1' and queues 0xF8 poll
	inc.b	r4l
	reset_state
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+2:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+3:24
	mov.b	#'I', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#3, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 3
	check_eq reply_len, 15
	check_eq cat_cmd_buffer+5, '1'
	check_eq pushed_count, 1
	check_eq last_op, 0xf8

	; Case 8: "DS01S1R;" starts raw upload and queues 0x78 + 0x47 + 0xF8
	inc.b	r4l
	reset_state
	mov.b	#'S', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#'R', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#5, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 3
	check_eq reply_len, 8
	check_eq dvs_up_ram+3, 1
	check_eq pushed_count, 3

	; Case 9: "DS01W00123426;" (seq=00, data=12 34, csum=00^12^34=26) accepts -> 'O'
	inc.b	r4l
	reset_state
	mov.b	#'W', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#'2', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	mov.b	#'3', r0l
	mov.b	r0l, @cat_cmd_buffer+9:24
	mov.b	#'4', r0l
	mov.b	r0l, @cat_cmd_buffer+10:24
	mov.b	#'2', r0l
	mov.b	r0l, @cat_cmd_buffer+11:24
	mov.b	#'6', r0l
	mov.b	r0l, @cat_cmd_buffer+12:24
	mov.b	#11, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 3
	check_eq reply_len, 11
	check_eq cat_cmd_buffer+7, 'O'
	check_eq dvs_up_ram+4, 1
	check_eq last_op, 0x79
	check_eq last_lo, 0x12
	check_eq last_hi, 0x34

	; Case 10: Bad checksum -> 'E', expected_seq unchanged
	inc.b	r4l
	reset_state
	mov.b	#'7', r0l
	mov.b	r0l, @cat_cmd_buffer+12:24
	mov.b	#11, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 3
	check_eq cat_cmd_buffer+7, 'E'
	check_eq dvs_up_ram+4, 1

	; Case 11: "DS01F;" finishes upload -> upload_active=0
	inc.b	r4l
	reset_state
	mov.b	#'F', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#3, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 3
	check_eq dvs_up_ram+3, 0
	check_eq pushed_count, 3

	; Case 12: TX active refuses "DS01E1;"
	inc.b	r4l
	reset_state
	mov.b	#1, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#'E', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#4, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 2

	; Case 13: Unverified DSP signature refuses "DS01E1;" even on idle RX
	inc.b	r4l
	reset_state
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_up_ram+1:24		; clear DSP signature bit 7
	mov.b	#'E', r0l
	mov.b	r0l, @cat_cmd_buffer+4:24
	mov.b	#'1', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#4, r3l
	jsr	@_cat_dvs_ds:24
	check_eq marker, 2
	check_eq pushed_count, 0

	; Stack balanced check
	cmp.l	er6, er7
	bne	.Lfail:16

	sub.w	r0, r0
	rts

.Lfail:
	extu.w	r4
	mov.w	r4, r0
	rts
