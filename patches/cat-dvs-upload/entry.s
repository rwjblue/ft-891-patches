; FT-891 MAIN 01-10: USB CAT DVS Voice-Memory Upload & Readback (DS01)
;
; Claims unused stock CAT stub DS (cat_handler_table[25] @ 0x019418, stock 0x01A49E).
; Non-DS01 requests fall through to stock 0x01A49E (?;).
;
; Hooks (completely disjoint from ft891_scope and voice-memory-repeat):
;   0x019418 (ptr)  -> _cat_dvs_ds
;   0x01F022 (jsr)  -> _dvs_up_tx_expect_hook (registers 1-byte DSP polls 0xF8/0xF9)
;   0x0203DE (jmp)  -> _dvs_up_rx_dispatch_hook (captures 2-byte replies for modes 7/8)
;
; MAIN RAM [0xFF9600, 0xFF9618) (24 bytes, volatile):
;   +0x00  poll_lo       (last 0xF8 reply low byte)
;   +0x01  poll_hi       (last 0xF8 reply high byte; bit 7 = DSP cave signature)
;   +0x02  poll_valid    (1 once at least one 0xF8 reply received)
;   +0x03  upload_active (1 between DS01S and DS01F/DS01A)
;   +0x04  expected_seq  (next expected DS01W sequence byte 0..255)
;   +0x05  rb_count      (number of 0xF9 halfwords captured, 0..8)
;   +0x06  pad[2]
;   +0x08  rb_buf[16]    (8 halfwords captured from 0xF9 readback polls)

	.h8300sx
	.section .text
	.align 2
	.global _cat_dvs_ds
	.global _dvs_up_tx_expect_hook
	.global _dvs_up_rx_dispatch_hook

; ============================================================================
; Hook 1: dsp_tx_dequeue_and_send @ 0x01F022 (replaces mov.b r0l, @0xFF2D43:32)
;   r0h = dsp_tx_frame_buf[0], r0l = stock expect mode (0 if not A1/A2/A5/F0).
;   Stores r0l -> @dsp_rx_expect_mode with CCR Z flag set for r0l == 0, then
;   jumps to 0x01F028 (jmp does not modify CCR on H8SX).
; ============================================================================
_dvs_up_tx_expect_hook:
	or.b	r0l, r0l
	bne	.Ltx_store
	cmp.b	#0xf8, r0h
	beq	.Ltx_mode7
	cmp.b	#0xf9, r0h
	bne	.Ltx_store
	mov.b	#8, r0l
	bra	.Ltx_store
.Ltx_mode7:
	mov.b	#7, r0l
.Ltx_store:
	mov.b	r0l, @dsp_rx_expect_mode:24
	jmp	@dsp_tx_expect_resume:24

; ============================================================================
; Hook 2: dsp_rx_dispatch @ 0x0203DE (replaces mov.b @0xFF2E83:32, r0l)
;   Captures 2-byte replies for expect modes 7 (0xF8) and 8 (0xF9); all other
;   modes jump straight back to 0x0203E4 (leaving voice-memory-repeat @ 0x203FE
;   and all stock handlers untouched).
; ============================================================================
_dvs_up_rx_dispatch_hook:
	mov.b	@dsp_rx_expect_mode:24, r0h
	cmp.b	#7, r0h
	beq	.Lrx_mode7
	cmp.b	#8, r0h
	beq	.Lrx_mode8
	mov.b	@dsp_rx_byte0:24, r0l
	jmp	@dsp_rx_dispatch_resume:24

.Lrx_mode7:
	mov.b	@dsp_rx_byte0:24, r0l
	mov.b	r0l, @dvs_up_ram+0:24
	mov.b	@dsp_rx_byte1:24, r0l
	mov.b	r0l, @dvs_up_ram+1:24
	mov.b	#1, r0l
	mov.b	r0l, @dvs_up_ram+2:24
	rts

.Lrx_mode8:
	mov.b	@dvs_up_ram+5:24, r0l		; rb_count
	cmp.b	#8, r0l
	bcc	.Lrx_done
	push.l	er1
	extu.w	r0
	shll.w	r0				; r0 = rb_count * 2
	extu.l	er0
	mov.l	#dvs_up_ram+8, er1
	add.l	er0, er1
	mov.b	@dsp_rx_byte0:24, r0l
	mov.b	r0l, @er1+
	mov.b	@dsp_rx_byte1:24, r0l
	mov.b	r0l, @er1
	mov.b	@dvs_up_ram+5:24, r0l
	inc.b	r0l
	mov.b	r0l, @dvs_up_ram+5:24
	pop.l	er1
.Lrx_done:
	rts

; ============================================================================
; CAT Handler: DS (cat_handler_table[25] @ 0x019418)
;   Entry: r3l = param length between "DS" and ";"; cat_cmd_buffer = "DS..."
; ============================================================================
_cat_dvs_ds:
	cmp.b	#3, r3l
	bcs	.Lstock
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'0', r0l
	bne	.Lstock
	mov.b	@cat_cmd_buffer+3:24, r0l
	cmp.b	#'1', r0l
	bne	.Lstock

	mov.b	@cat_cmd_buffer+4:24, r0l
	cmp.b	#'I', r0l
	beq	.Lcmd_info:16
	cmp.b	#'E', r0l
	beq	.Lcmd_erase:16
	cmp.b	#'S', r0l
	beq	.Lcmd_start:16
	cmp.b	#'W', r0l
	beq	.Lcmd_write:16
	cmp.b	#'F', r0l
	beq	.Lcmd_finish:16
	cmp.b	#'A', r0l
	beq	.Lcmd_abort:16
	cmp.b	#'R', r0l
	beq	.Lcmd_read_req:16
	cmp.b	#'G', r0l
	beq	.Lcmd_read_get:16

.Lerror:
	jmp	@cat_send_error:24

.Lstock:
	jmp	@cat_cmd_ds_stock:24

; ---------------------------------------------------------------------------
; DS01I; -> DS01I<ready1><stat4><qfree2><txrx1><rb1>; (15 bytes)
; ---------------------------------------------------------------------------
.Lcmd_info:
	cmp.b	#3, r3l
	bne	.Lerror:16
	; Queue a fresh 0xF8 status poll if queue has headroom
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#90, r0l
	bcc	.Linfo_fmt
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

.Linfo_fmt:
	push.l	er4
	mov.l	#cat_cmd_buffer+5, er4
	; <ready1>: '1' iff poll_valid != 0 && (poll_hi & 0x80) != 0
	mov.b	#'0', r0l
	mov.b	@dvs_up_ram+2:24, r0h
	beq	.Linfo_rdy_wr
	btst	#7, @dvs_up_ram+1:24
	beq	.Linfo_rdy_wr
	mov.b	#'1', r0l
.Linfo_rdy_wr:
	mov.b	r0l, @er4+
	; <stat4>: poll_hi then poll_lo as 4 uppercase hex digits
	mov.b	@dvs_up_ram+1:24, r0l
	bsr	.Lput_hex2:16
	mov.b	@dvs_up_ram+0:24, r0l
	bsr	.Lput_hex2:16
	; <qfree2>: max(0, 96 - dsp_tx_queue_count)
	bsr	.Lcalc_qfree:16
	bsr	.Lput_hex2:16
	; <txrx1>: '0' if tx_rx_seq_state == 0 else '1'
	mov.b	#'0', r0l
	mov.b	@tx_rx_seq_state:24, r0h
	beq	.Linfo_tx_wr
	mov.b	#'1', r0l
.Linfo_tx_wr:
	mov.b	r0l, @er4+
	; <rb1>: '0' + rb_count
	mov.b	@dvs_up_ram+5:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er4+
	mov.b	#';', r0l
	mov.b	r0l, @er4
	pop.l	er4
	mov.b	#15, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01E<1..5>; -> erase channel via stock DSP 0x47 = 0x3000 | ((ch-1) << 8)
; ---------------------------------------------------------------------------
.Lcmd_erase:
	cmp.b	#4, r3l
	bne	.Lerror:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lerror:16
	mov.b	@dvs_up_ram+3:24, r0l		; refuse if upload active
	bne	.Lerror:16
	; Require verified DSP cave signature (poll_valid != 0 && bit 7 of poll_hi)
	mov.b	@dvs_up_ram+2:24, r0l
	beq	.Lerror:16
	btst	#7, @dvs_up_ram+1:24
	beq	.Lerror:16
	mov.b	@cat_cmd_buffer+5:24, r0l
	bsr	.Lparse_ch:16			; r0l = 0..4, C=1 on error
	bcs	.Lerror:16
	mov.b	r0l, r1h			; save ch (0..4) in r1h
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#90, r0l
	bcc	.Lerror:16

	; Disable upload mode first (0x78 0x00 0x00)
	push.w	r1
	mov.b	#0x78, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	pop.w	r1

	; Stock erase: 0x47 lo=0x00 hi=(0x30 | ch)
	or.b	#0x30, r1h
	mov.b	#0x00, r1l
	mov.b	#0x47, r0l
	jsr	@dsp_queue_push:24

	; Refresh status poll
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01S<1..5><P|R>; -> start Processed (1) or Raw (2) upload into erased ch
; ---------------------------------------------------------------------------
.Lcmd_start:
	cmp.b	#5, r3l
	bne	.Lerror:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lerror:16
	; Require verified DSP cave signature (poll_valid != 0 && bit 7 of poll_hi)
	mov.b	@dvs_up_ram+2:24, r0l
	beq	.Lerror:16
	btst	#7, @dvs_up_ram+1:24
	beq	.Lerror:16
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#85, r0l
	bcc	.Lerror:16

	mov.b	@cat_cmd_buffer+5:24, r0l
	bsr	.Lparse_ch:16			; r0l = 0..4
	bcs	.Lerror:16
	mov.b	r0l, r1h			; r1h = ch (0..4)

	mov.b	@cat_cmd_buffer+6:24, r0l
	cmp.b	#'P', r0l
	beq	.Lstart_p
	cmp.b	#'R', r0l
	bne	.Lerror:16
	mov.b	#2, r1l
	bra	.Lstart_go
.Lstart_p:
	mov.b	#1, r1l
.Lstart_go:
	; Reset MAIN upload state
	mov.b	#1, r0l
	mov.b	r0l, @dvs_up_ram+3:24		; upload_active = 1
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_up_ram+4:24		; expected_seq = 0

	; 1. Set DSP upload_mode (0x78 lo=mode hi=0x00)
	push.w	r1
	mov.b	#0x00, r1h
	mov.b	#0x78, r0l
	jsr	@dsp_queue_push:24
	pop.w	r1

	; 2. Stock DVS record start: 0x47 lo=0x00 hi=(0x10 | ch)
	or.b	#0x10, r1h
	mov.b	#0x00, r1l
	mov.b	#0x47, r0l
	jsr	@dsp_queue_push:24

	; 3. Refresh status poll
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#8, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01W<seq2><4*N hex><csum2>; (1 <= N <= 10 words = 4..40 ADPCM samples)
;   Replies:
;     DS01W<seq2>O<qfree2>;  (accepted or idempotent duplicate of prev seq)
;     DS01W<seq2>B<qfree2>;  (DSP queue busy, retry same seq)
;     DS01W<seq2>Q;          (sequence mismatch)
;     DS01W<seq2>E;          (checksum / hex error)
; ---------------------------------------------------------------------------
.Lcmd_write:
	; Require upload_active == 1 and tx_rx_seq_state == 0
	mov.b	@dvs_up_ram+3:24, r0l
	beq	.Lerror:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lerror:16
	; Param len r3l must be 7 + 4*N for 1 <= N <= 10 -> r3l in [11..47], (r3l - 7) % 4 == 0
	cmp.b	#11, r3l
	bcs	.Lerror:16
	cmp.b	#48, r3l
	bcc	.Lerror:16
	mov.b	r3l, r0l
	add.b	#-7, r0l			; r0l = payload hex len (4..40)
	mov.b	r0l, r0h
	and.b	#3, r0h
	bne	.Lerror:16

	push.l	er4
	push.l	er5
	push.l	er6
	; r4l = N (word count = payload_hex_len / 4, 1..10)
	shlr.b	r0l
	shlr.b	r0l
	mov.b	r0l, r4l

	; Parse seq2 at cat_cmd_buffer+5
	mov.l	#cat_cmd_buffer+5, er2
	bsr	.Lparse_hex2:16
	bcs	.Lw_err
	mov.b	r0l, r4h			; r4h = seq
	mov.b	r0l, r5h			; r5h = running XOR checksum

	; First pass: validate all 2*N payload bytes + csum2 without mutating queue
	mov.b	r4l, r5l
	shll.b	r5l				; r5l = 2*N bytes
	mov.l	#cat_cmd_buffer+7, er6
.Lw_chk_loop:
	mov.l	er6, er2
	bsr	.Lparse_hex2:16
	bcs	.Lw_err
	xor.b	r0l, r5h
	add.l	#2, er6
	dec.b	r5l
	bne	.Lw_chk_loop

	; Parse trailing csum2 at er6
	mov.l	er6, er2
	bsr	.Lparse_hex2:16
	bcs	.Lw_err
	cmp.b	r5h, r0l
	bne	.Lw_err

	; Check sequence number against expected_seq
	mov.b	@dvs_up_ram+4:24, r0l
	cmp.b	r0l, r4h
	beq	.Lw_seq_ok
	; Idempotent retransmit of previous accepted seq?
	dec.b	r0l
	cmp.b	r0l, r4h
	beq	.Lw_ok_reply
	; Sequence mismatch -> DS01W<seq2>Q;
	mov.b	#'Q', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	pop.l	er6
	pop.l	er5
	pop.l	er4
	mov.b	#9, r0l
	jmp	@cat_send_reply:24

.Lw_err:
	mov.b	#'E', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+8:24
	pop.l	er6
	pop.l	er5
	pop.l	er4
	mov.b	#9, r0l
	jmp	@cat_send_reply:24

.Lw_seq_ok:
	; Backpressure: require dsp_tx_queue_count + N <= 84
	mov.b	@dsp_tx_queue_count:24, r0l
	add.b	r4l, r0l
	cmp.b	#85, r0l
	bcs	.Lw_enqueue
	; Busy -> DS01W<seq2>B<qfree2>;
	mov.b	#'B', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.l	#cat_cmd_buffer+8, er4
	bsr	.Lcalc_qfree:16
	bsr	.Lput_hex2:16
	mov.b	#';', r0l
	mov.b	r0l, @er4
	pop.l	er6
	pop.l	er5
	pop.l	er4
	mov.b	#11, r0l
	jmp	@cat_send_reply:24

.Lw_enqueue:
	; Second pass: push N words via dsp_queue_push(0x79, (hi<<8)|lo)
	mov.l	#cat_cmd_buffer+7, er6
.Lw_push_loop:
	mov.l	er6, er2
	bsr	.Lparse_hex2:16
	mov.b	r0l, r1l			; lo byte
	add.l	#2, er6
	mov.l	er6, er2
	bsr	.Lparse_hex2:16
	mov.b	r0l, r1h			; hi byte
	add.l	#2, er6
	mov.b	#0x79, r0l
	jsr	@dsp_queue_push:24
	dec.b	r4l
	bne	.Lw_push_loop

	; Advance expected_seq; every 4th packet piggyback 0xF8 status poll
	mov.b	@dvs_up_ram+4:24, r0l
	inc.b	r0l
	mov.b	r0l, @dvs_up_ram+4:24
	and.b	#3, r0l
	bne	.Lw_ok_reply
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

.Lw_ok_reply:
	mov.b	#'O', r0l
	mov.b	r0l, @cat_cmd_buffer+7:24
	mov.l	#cat_cmd_buffer+8, er4
	bsr	.Lcalc_qfree:16
	bsr	.Lput_hex2:16
	mov.b	#';', r0l
	mov.b	r0l, @er4
	pop.l	er6
	pop.l	er5
	pop.l	er4
	mov.b	#11, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01F; -> finish upload: queue stock stop/flush (0x47=0), clear upload_mode
; ---------------------------------------------------------------------------
.Lcmd_finish:
	cmp.b	#3, r3l
	bne	.Lerror:16
	mov.b	@dvs_up_ram+3:24, r0l
	beq	.Lerror:16
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#90, r0l
	bcc	.Lerror:16
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_up_ram+3:24		; upload_active = 0
	; 1. Stock stop/flush: 0x47 0x00 0x00
	mov.b	#0x47, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	; 2. Restore stock mic recording: 0x78 0x00 0x00
	mov.b	#0x78, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	; 3. Refresh status poll
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01A; -> unconditional abort/reset to stock idle
; ---------------------------------------------------------------------------
.Lcmd_abort:
	cmp.b	#3, r3l
	bne	.Lerror:16
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_up_ram+3:24		; upload_active = 0
	mov.b	r0l, @dvs_up_ram+5:24		; rb_count = 0
	mov.b	#0x47, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	mov.b	#0x78, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	mov.b	#0xf8, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24

	mov.b	#'0', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

; ---------------------------------------------------------------------------
; DS01R<1..5><off6>; -> request 8 halfwords (16 B) readback from DVS NOR
; ---------------------------------------------------------------------------
.Lcmd_read_req:
	cmp.b	#10, r3l
	bne	.Lerror:16
	; Require verified DSP cave and queue space for 10 entries
	mov.b	@dvs_up_ram+2:24, r0l
	beq	.Lerror:16
	btst	#7, @dvs_up_ram+1:24
	beq	.Lerror:16
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#80, r0l
	bcc	.Lerror:16

	mov.b	@cat_cmd_buffer+5:24, r0l
	bsr	.Lparse_ch:16			; r0l = 0..4
	bcs	.Lerror:16

	push.l	er4
	push.l	er5
	push.l	er6
	mov.b	r0l, r4h			; r4h = ch (0..4)

	; Parse 6-hex byte offset into er6 (b2=bits 23..16, b1=bits 15..8, b0=bits 7..0)
	sub.l	er6, er6
	mov.l	#cat_cmd_buffer+6, er2
	bsr	.Lparse_hex2:16
	bcs	.Lrr_err
	cmp.b	#8, r0l
	bcc	.Lrr_err
	extu.w	r0
	mov.w	r0, e6				; bits 23..16 (0x00..0x07)
	mov.l	#cat_cmd_buffer+8, er2
	bsr	.Lparse_hex2:16
	bcs	.Lrr_err
	mov.b	r0l, r6h			; bits 15..8
	mov.l	#cat_cmd_buffer+10, er2
	bsr	.Lparse_hex2:16
	bcs	.Lrr_err
	mov.b	r0l, r6l			; bits 7..0
	; Enforce even alignment and off <= 0x07FFF0
	btst	#0, r6l
	bne	.Lrr_err
	cmp.l	#0x0007fff1, er6
	bcc	.Lrr_err

	; Reset rb_count = 0
	sub.b	r0l, r0l
	mov.b	r0l, @dvs_up_ram+5:24

	; Queue seek_hi: 0x78 hi=(0x10 | ch) lo=((off >> 11) & 0xFF)
	mov.l	er6, er0
	shlr.l	#2, er0
	shlr.l	#2, er0
	shlr.l	#2, er0
	shlr.l	#2, er0
	shlr.l	#2, er0
	shlr.l	er0				; er0 = off >> 11
	mov.b	r0l, r1l
	mov.b	r4h, r1h
	or.b	#0x10, r1h
	mov.b	#0x78, r0l
	jsr	@dsp_queue_push:24

	; Queue seek_lo: 0x78 hi=(0x20 | ((off >> 8) & 7)) lo=(off & 0xFE)
	mov.b	r6h, r1h
	and.b	#7, r1h
	or.b	#0x20, r1h
	mov.b	r6l, r1l
	and.b	#0xfe, r1l
	mov.b	#0x78, r0l
	jsr	@dsp_queue_push:24

	; Queue 8 x 0xF9 readback polls
	mov.b	#8, r4l
.Lrr_poll_loop:
	mov.b	#0xf9, r0l
	sub.w	r1, r1
	jsr	@dsp_queue_push:24
	dec.b	r4l
	bne	.Lrr_poll_loop

	pop.l	er6
	pop.l	er5
	pop.l	er4
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+12:24
	mov.b	#13, r0l
	jmp	@cat_send_reply:24

.Lrr_err:
	pop.l	er6
	pop.l	er5
	pop.l	er4
	jmp	@cat_send_error:24

; ---------------------------------------------------------------------------
; DS01G; -> DS01GB; while <8 halfwords buffered, else DS01G<32 hex>; (38 B)
; ---------------------------------------------------------------------------
.Lcmd_read_get:
	cmp.b	#3, r3l
	bne	.Lerror:16
	mov.b	@dvs_up_ram+5:24, r0l
	cmp.b	#8, r0l
	bcc	.Lrg_ready
	mov.b	#'B', r0l
	mov.b	r0l, @cat_cmd_buffer+5:24
	mov.b	#';', r0l
	mov.b	r0l, @cat_cmd_buffer+6:24
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

.Lrg_ready:
	push.l	er4
	push.l	er5
	mov.l	#cat_cmd_buffer+5, er4
	mov.l	#dvs_up_ram+8, er5
	mov.b	#16, r1l
.Lrg_loop:
	mov.b	@er5+, r0l
	bsr	.Lput_hex2:16
	dec.b	r1l
	bne	.Lrg_loop
	mov.b	#';', r0l
	mov.b	r0l, @er4
	pop.l	er5
	pop.l	er4
	mov.b	#38, r0l
	jmp	@cat_send_reply:24

; ============================================================================
; Small helpers
; ============================================================================

; .Lparse_ch: r0l = '1'..'5' -> r0l = 0..4, C=0; else C=1
.Lparse_ch:
	add.b	#-'1', r0l
	cmp.b	#5, r0l
	bcc	.Lch_bad
	andc	#0xfe, ccr
	rts
.Lch_bad:
	orc	#0x01, ccr
	rts

; .Lcalc_qfree: returns r0l = max(0, 96 - dsp_tx_queue_count)
.Lcalc_qfree:
	mov.b	@dsp_tx_queue_count:24, r0h
	cmp.b	#96, r0h
	bcc	.Lqf_zero
	mov.b	#96, r0l
	sub.b	r0h, r0l
	rts
.Lqf_zero:
	sub.b	r0l, r0l
	rts

; .Lparse_hex1: r0l = ASCII '0'..'9'/'A'..'F' -> r0l = 0..15, C=0; else C=1
.Lparse_hex1:
	add.b	#-'0', r0l
	cmp.b	#10, r0l
	bcs	.Lh1_ok
	add.b	#-('A' - '0' - 10), r0l
	cmp.b	#10, r0l
	bcs	.Lh1_bad
	cmp.b	#16, r0l
	bcc	.Lh1_bad
.Lh1_ok:
	andc	#0xfe, ccr
	rts
.Lh1_bad:
	orc	#0x01, ccr
	rts

; .Lparse_hex2: er2 -> 2 ASCII hex chars; returns r0l = byte, C=0; else C=1
.Lparse_hex2:
	mov.b	@er2, r0l
	bsr	.Lparse_hex1
	bcs	.Lh2_bad
	shll.b	#2, r0l
	shll.b	#2, r0l
	mov.b	r0l, r0h
	mov.b	@(1, er2), r0l
	bsr	.Lparse_hex1
	bcs	.Lh2_bad
	or.b	r0h, r0l
	andc	#0xfe, ccr
	rts
.Lh2_bad:
	orc	#0x01, ccr
	rts

; .Lput_hex2: write byte r0l as 2 uppercase ASCII hex chars at @er4++
.Lput_hex2:
	mov.b	r0l, r0h
	shlr.b	#2, r0l
	shlr.b	#2, r0l
	bsr	.Lput_nib
	mov.b	r0h, r0l
	and.b	#0x0f, r0l
.Lput_nib:
	cmp.b	#10, r0l
	bcs	.Lnib_dig
	add.b	#('A' - 10), r0l
	bra	.Lnib_wr
.Lnib_dig:
	add.b	#'0', r0l
.Lnib_wr:
	mov.b	r0l, @er4+
	rts
