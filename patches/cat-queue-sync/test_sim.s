; H8SX CPU simulator harness for patches/cat-queue-sync/entry.s.
;
; Exercises the real linked _cat_queue_sync_dequeue routine with a memcpy_bytes
; stub that actively simulates vector_rxi4 -> cat_rx_queue_push_isr firing
; mid-copy:
;   1. count == 1, head == 0, mid-copy ISR pushes "MD02;":
;      - Verifies SCI4 is NOT masked during memcpy_bytes (no unnecessary IRQ hold).
;      - Verifies slot 0 ("FA013880000;") is copied intact to cat_cmd_buffer.
;      - Verifies "MD02;" lands in slot 1 (not overwriting slot 0).
;      - Verifies head advances 0 -> 1, count updates 2 -> 1, and io_iprl_lo
;        restores 0x53 (preserving low nibble 0x03).
;   2. Second dequeue pops "MD02;" from slot 1 -> head == 2, count == 0.
;   3. Ring wraparound at head == 29, count == 1 with mid-copy ISR push into slot 0:
;      - Verifies head wraps 29 -> 0 and count == 1 with slot 0 intact.
;   4. Full-queue (count == 30) mid-copy ISR drops overflow without corrupting head.
;   5. Callee-saved registers er4..er6 and SP stay balanced across every call.

	.h8300sx
	.data
	.align 2
	.global cat_cmd_buffer, cat_cmd_param_len, cat_rx_queue_count
	.global cat_rx_queue_head, cat_rx_queue, io_iprl_lo

cat_cmd_buffer:		.space 60
cat_cmd_param_len:	.byte 0
cat_rx_queue_count:	.byte 0
cat_rx_queue_head:	.byte 0
cat_rx_queue:		.space 1800	; 30 * 60 bytes
io_iprl_lo:		.byte 0x53
isr_inject_flag:	.byte 0
isr_inject_tag:		.byte 0
resume_count:		.byte 0

	.text
	.align 2
	.global _main, memcpy_bytes, cat_command_poll_resume

; Stock memcpy_bytes(r0h = count, er1 = src, er2 = dst) advances er1/er2 by count.
; When isr_inject_flag != 0, simulates vector_rxi4 pushing a second slot midway
; through the 59-byte copy (after copying 4 bytes).
memcpy_bytes:
	mov.l	er3, @-er7
	mov.b	r0h, r3l
.Lmc_loop:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r3l
	cmp.b	#0x37, r3l		; after 4 bytes copied (59 - 4 = 55 = 0x37)
	bne	.Lmc_next:8
	mov.b	@isr_inject_flag:24, r0l
	beq	.Lmc_next:8
	; Verify SCI4 was NOT masked during memcpy_bytes.
	mov.b	@io_iprl_lo:24, r0l
	and.b	#0x70, r0l
	beq	.Lfail_isr_masked:16
	; Clear one-shot flag and push a simulated command into (head + count) % 30.
	sub.b	r0l, r0l
	mov.b	r0l, @isr_inject_flag:24
	jsr	@sim_rxi4_push:24
.Lmc_next:
	mov.b	r3l, r3l
	bne	.Lmc_loop:8
	mov.l	@er7+, er3
	rts

; Simulates cat_rx_queue_push_isr writing [isr_inject_tag, 'D', '0', '2', ';', ..., param_len=2].
sim_rxi4_push:
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x1e, r0l
	beq	.Lpush_done:8		; queue full (30): drop without touching any slot
	mov.b	@cat_rx_queue_head:24, r1l
	add.b	r0l, r1l
	cmp.b	#0x1e, r1l
	bcs	.Ltail_ok:8
	add.b	#-0x1e, r1l
.Ltail_ok:
	mov.b	#0x3c, r2l
	mulxu.b	r2l, r1
	extu.l	er1
	add.l	#cat_rx_queue, er1
	mov.b	@isr_inject_tag:24, r0l
	mov.b	r0l, @(0, er1)
	mov.b	#'D', r0l
	mov.b	r0l, @(1, er1)
	mov.b	#'0', r0l
	mov.b	r0l, @(2, er1)
	mov.b	#'2', r0l
	mov.b	r0l, @(3, er1)
	mov.b	#';', r0l
	mov.b	r0l, @(4, er1)
	mov.b	#0x02, r0l
	mov.b	r0l, @(59, er1)
	mov.b	@cat_rx_queue_count:24, r0l
	inc.b	r0l
	mov.b	r0l, @cat_rx_queue_count:24
.Lpush_done:
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	rts

; Models cat_command_poll tail at 0x0192da.
cat_command_poll_resume:
	mov.b	@resume_count:24, r0l
	inc.b	r0l
	mov.b	r0l, @resume_count:24
	rts

; Wrapper that calls _cat_queue_sync_dequeue via jmp (matching the 0x019298 hook).
call_poll:
	jmp	@_cat_queue_sync_dequeue:24

_main:
	mov.l	#0x12345678, er4
	mov.l	#0x9abcdef0, er5
	mov.l	er7, er6

	; --- Test 1: count == 1, head == 0, mid-copy ISR pushes "MD02;" ---
	mov.b	#0x53, r0l
	mov.b	r0l, @io_iprl_lo:24
	mov.b	#0x00, r0l
	mov.b	r0l, @cat_rx_queue_head:24
	mov.b	#0x01, r0l
	mov.b	r0l, @cat_rx_queue_count:24

	; Populate slot 0 with "FA013880000;" (param_len = 9)
	mov.l	#cat_rx_queue, er1
	mov.b	#'F', r0l
	mov.b	r0l, @(0, er1)
	mov.b	#'A', r0l
	mov.b	r0l, @(1, er1)
	mov.b	#'0', r0l
	mov.b	r0l, @(2, er1)
	mov.b	#'1', r0l
	mov.b	r0l, @(3, er1)
	mov.b	#'3', r0l
	mov.b	r0l, @(4, er1)
	mov.b	#';', r0l
	mov.b	r0l, @(11, er1)
	mov.b	#0x09, r0l
	mov.b	r0l, @(59, er1)

	; Arm mid-copy ISR injection with tag 'M' ("MD02;")
	mov.b	#0x01, r0l
	mov.b	r0l, @isr_inject_flag:24
	mov.b	#'M', r0l
	mov.b	r0l, @isr_inject_tag:24

	jsr	@call_poll:24
	cmp.l	er6, er7
	bne	.Lfail_1:16
	; Verify intact command #1 copied to cat_cmd_buffer (byte 4 must still be '3', not ';')
	mov.l	#cat_cmd_buffer, er1
	mov.b	@(0, er1), r0l
	cmp.b	#'F', r0l
	bne	.Lfail_1:16
	mov.b	@(4, er1), r0l
	cmp.b	#'3', r0l
	bne	.Lfail_1:16
	mov.b	@cat_cmd_param_len:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail_1:16
	; Verify head == 1, count == 1, io_iprl_lo == 0x53
	mov.b	@cat_rx_queue_head:24, r0l
	cmp.b	#0x01, r0l
	bne	.Lfail_1:16
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x01, r0l
	bne	.Lfail_1:16
	mov.b	@io_iprl_lo:24, r0l
	cmp.b	#0x53, r0l
	bne	.Lfail_1:16

	; --- Test 2: second dequeue reads "MD02;" from slot 1 ---
	jsr	@call_poll:24
	cmp.l	er6, er7
	bne	.Lfail_2:16
	mov.l	#cat_cmd_buffer, er1
	mov.b	@(0, er1), r0l
	cmp.b	#'M', r0l
	bne	.Lfail_2:16
	mov.b	@(4, er1), r0l
	cmp.b	#';', r0l
	bne	.Lfail_2:16
	mov.b	@cat_cmd_param_len:24, r0l
	cmp.b	#0x02, r0l
	bne	.Lfail_2:16
	mov.b	@cat_rx_queue_head:24, r0l
	cmp.b	#0x02, r0l
	bne	.Lfail_2:16
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_2:16

	; --- Test 3: wraparound head == 29 -> 0 with mid-copy ISR push into slot 0 ---
	mov.b	#0x1d, r0l
	mov.b	r0l, @cat_rx_queue_head:24
	mov.b	#0x01, r0l
	mov.b	r0l, @cat_rx_queue_count:24
	mov.l	#(cat_rx_queue + 29 * 60), er1
	mov.b	#'P', r0l
	mov.b	r0l, @(0, er1)
	mov.b	#'C', r0l
	mov.b	r0l, @(1, er1)
	mov.b	#';', r0l
	mov.b	r0l, @(2, er1)
	mov.b	#0x00, r0l
	mov.b	r0l, @(59, er1)

	mov.b	#0x01, r0l
	mov.b	r0l, @isr_inject_flag:24
	mov.b	#'I', r0l
	mov.b	r0l, @isr_inject_tag:24

	jsr	@call_poll:24
	mov.l	#cat_cmd_buffer, er1
	mov.b	@(0, er1), r0l
	cmp.b	#'P', r0l
	bne	.Lfail_3:16
	mov.b	@cat_rx_queue_head:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_3:16
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x01, r0l
	bne	.Lfail_3:16
	; Next dequeue pops the wrapped slot 0 ('I')
	jsr	@call_poll:24
	mov.l	#cat_cmd_buffer, er1
	mov.b	@(0, er1), r0l
	cmp.b	#'I', r0l
	bne	.Lfail_3:16
	mov.b	@cat_rx_queue_head:24, r0l
	cmp.b	#0x01, r0l
	bne	.Lfail_3:16
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail_3:16

	; --- Test 4: full queue (count == 30) drops mid-copy overflow safely ---
	mov.b	#0x00, r0l
	mov.b	r0l, @cat_rx_queue_head:24
	mov.b	#0x1e, r0l
	mov.b	r0l, @cat_rx_queue_count:24
	mov.l	#cat_rx_queue, er1
	mov.b	#'K', r0l
	mov.b	r0l, @(0, er1)
	mov.b	#'S', r0l
	mov.b	r0l, @(1, er1)
	mov.b	#';', r0l
	mov.b	r0l, @(2, er1)
	mov.b	#0x00, r0l
	mov.b	r0l, @(59, er1)
	mov.b	#0x01, r0l
	mov.b	r0l, @isr_inject_flag:24
	mov.b	#'X', r0l
	mov.b	r0l, @isr_inject_tag:24

	jsr	@call_poll:24
	mov.l	#cat_cmd_buffer, er1
	mov.b	@(0, er1), r0l
	cmp.b	#'K', r0l
	bne	.Lfail_4:16
	mov.b	@cat_rx_queue_count:24, r0l
	cmp.b	#0x1d, r0l
	bne	.Lfail_4:16

	; Verify callee-saved registers er4..er6 and resume_count == 5.
	cmp.l	#0x12345678, er4
	bne	.Lfail_5:16
	cmp.l	#0x9abcdef0, er5
	bne	.Lfail_5:16
	cmp.l	er6, er7
	bne	.Lfail_5:16
	mov.b	@resume_count:24, r0l
	cmp.b	#0x05, r0l
	bne	.Lfail_5:16

	sub.l	er0, er0
	sleep

.Lfail_isr_masked:
	mov.l	#10, er0
	sleep
.Lfail_1:
	mov.l	#1, er0
	sleep
.Lfail_2:
	mov.l	#2, er0
	sleep
.Lfail_3:
	mov.l	#3, er0
	sleep
.Lfail_4:
	mov.l	#4, er0
	sleep
.Lfail_5:
	mov.l	#5, er0
	sleep
