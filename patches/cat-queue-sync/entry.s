; FT-891 MAIN 01-10: CAT RX Queue Interrupt-Race Fix
; (patches/cat-queue-sync).
;
; Stock cat_command_poll (0x01926c) dequeues a 60-byte command slot from the
; 30-slot circular queue cat_rx_queue (0xff8207) without masking SCI4 RXI4:
;   1. Decrements cat_rx_queue_count (0xff8205) FIRST (0x019298..0x01929f).
;   2. Copies 59 bytes + param_len from slot[head] via memcpy_bytes (0x0192ba).
;   3. Increments cat_rx_queue_head (0xff8206) AFTER (0x0192c6..0x0192d9).
;
; Meanwhile vector_rxi4 -> cat_rx_queue_push_isr (0x01de4e) computes the
; producer slot as tail = (cat_rx_queue_head + cat_rx_queue_count) % 30.
; When count == 1 and a second ';'-terminated CAT command finishes arriving
; during memcpy_bytes, tail == head + 0 == head: the ISR overwrites the slot
; currently being copied and increments count back to 1, after which
; cat_command_poll finishes copying torn bytes ('?;') and advances head past
; the freshly written slot so the next poll reads stale slot head+1 ('?;').
; Even when count >= 2, the unmasked RMW on cat_rx_queue_count can lose an
; ISR increment.
;
; Fix (hooked via 4-byte jmp at 0x019298, leaving 0x0192da jsr cat_rts_cts_update
; and upstream ft891_scope's 0x0192db hook completely untouched):
;   1. Copy slot[head] into cat_cmd_buffer + cat_cmd_param_len FIRST while
;      count >= 1 (so tail = (head + count) % 30 never aliases head, and full
;      queue count == 30 rejects pushes without touching any slot).
;   2. Mask ONLY SCI4 in io_iprl low byte (0xfffd57 bits 6..4, matching stock
;      cat_rx_queue_push_atomic @ 0x01de32 while preserving bits 3..0 and
;      leaving all non-SCI4 IRQs unmasked), read back io_iprl_lo as a hardware
;      bus barrier, atomically advance head (mod 30) and re-read/decrement
;      count, then restore io_iprl_lo.
;   3. Jump to cat_command_poll_resume (0x0192da, jsr cat_rts_cts_update).

	.h8300sx
	.text
	.align 2

	.global _cat_queue_sync_dequeue

_cat_queue_sync_dequeue:
	; 1. Copy slot[head] (59 data bytes + 1 param_len byte) before touching
	;    head or count. Clobbers only r0, er1, er2, r3l (identical to stock).
	mov.b	@cat_rx_queue_head:24, r1l
	mov.b	#0x3c, r3l
	mulxu.b	r3l, r1
	extu.l	er1
	add.l	#cat_rx_queue, er1
	mov.l	#cat_cmd_buffer, er2
	mov.b	#0x3b, r0h
	jsr	@memcpy_bytes:24
	mov.b	@er1, r0l
	mov.b	r0l, @cat_cmd_param_len:24

	; 2. Mask SCI4 IRQ priority nibble (bits 6..4 of 0xfffd57) and read back
	;    to complete the peripheral write before mutating head & count.
	mov.b	@io_iprl_lo:24, r1l
	mov.b	r1l, r1h
	and.b	#0x0f, r1h
	mov.b	r1h, @io_iprl_lo:24
	mov.b	@io_iprl_lo:24, r0l

	; Advance head = (head + 1) % 30.
	mov.b	@cat_rx_queue_head:24, r0l
	inc.b	r0l
	cmp.b	#0x1e, r0l
	bcs	.Lhead_ok:8
	mov.b	#0x00, r0l
.Lhead_ok:
	mov.b	r0l, @cat_rx_queue_head:24

	; Re-read count inside the masked critical section and decrement by 1.
	mov.b	@cat_rx_queue_count:24, r0l
	dec.b	r0l
	mov.b	r0l, @cat_rx_queue_count:24

	; Restore saved io_iprl_lo (re-enabling SCI4 IRQ).
	mov.b	r1l, @io_iprl_lo:24

	; 3. Resume stock cat_command_poll at 0x0192da (jsr cat_rts_cts_update).
	jmp	@cat_command_poll_resume:24
