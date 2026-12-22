; FT-891 MAIN 01-10: Controlled-Envelope SSB (CESSB) Runtime Toggle (patches/cessb).
;
; Menu 19-13 CESSB (CAT EX1913, menu-bus slot 12 @ 0x51030):
;   0 = OFF (Stock PROC: sets bit 14 = 0x4000 on non-zero 0x56 TX PROC words)
;   1 = ON  (CESSB, default: sends unmodified stock 0x56 words, bit 14 = 0)
;
; Signaling & mixed-flash safety:
;   - When PROC is OFF (0x1000), _cessb_queue_56 NEVER sets bit 14 so stock
;     DSP 02-05 keeps its 0.353f PROC-OFF limiter intact.
;   - When PROC is ON (1..100) and 19-13 CESSB == OFF, _cessb_queue_56 ORs
;     0x4000 into the 16-bit 0x56 argument. Unmodified stock DSP 02-05 masks
;     & 0x0FFF and caches positive halfwords cleanly; patched cessb DSP sees
;     bit 14 == 1 and falls back bit-exact to stock PROC.
;   - When 19-13 CESSB changes via Menu or CAT EX1913, invalidating
;     dsp_last_queued_56 (0xFF2E98) = 0xFF causes dsp_poll_tx_proc_a5 to push
;     the updated 0x56 word on the next TX poll tick (<30 ms, even mid-TX).
;
; Scratch RAM (0xFF958C..0xFF958F, 4 B):
;   0xFF958C..0xFF958D  cessb_ram_magic (uint16_t: 0x4345 'CE' cold-boot guard)
;   0xFF958E            cessb_enabled   (uint8_t: 1 = CESSB ON, 0 = Stock PROC)
;   0xFF958F            reserved pad
;
; Persisted FRAM (0x5B7C..0x5B7D, 2 B):
;   [magic 0xAA, enabled 0|1]; defaults to 1 (ON) on fresh/corrupt FRAM.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ CESSB_FRAM_ADDR,  0x5b7c
	.equ CESSB_FRAM_MAGIC, 0xaa
	.equ CESSB_RAM_MAGIC,  0x4345	; 'CE'

	.global _cessb_queue_56
	.global _cessb_menu_ops
	.global cessb_menu_desc

; ---------------------------------------------------------------------------
; Helper: cessb_ensure_loaded
;   Lazy-loads persisted enabled flag from FRAM 0x5B7C..0x5B7D once per boot.
;   Defaults to 1 (ON) when FRAM magic != 0xAA or flag > 1.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
cessb_ensure_loaded:
	mov.w	@cessb_ram_magic:24, r0
	cmp.w	#CESSB_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7			; 2 B stack buffer (4-byte aligned)
	mov.w	#CESSB_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#CESSB_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	mov.b	#1, r0l			; default ON (CESSB) on fresh flash
.Lel_store:
	mov.b	r0l, @cessb_enabled:24
	add.l	#4, er7
	mov.l	@er7+, er2

	mov.w	#CESSB_RAM_MAGIC, r0
	mov.w	r0, @cessb_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: cessb_save_fram
;   Persists [0xAA, r0l] to FRAM 0x5B7C..0x5B7D.
;   Input: r0l = enabled (0 or 1).
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
cessb_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#CESSB_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#CESSB_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Hook: _cessb_queue_56 (0x01fbe2 inside dsp_poll_tx_proc_a5)
;   Replaces `jsr @dsp_queue_push:24` with r0l = 0x56, r1 = 0x1000 or 1..100.
;   When 19-13 CESSB == OFF (0) and (r1 & 0x0FFF) != 0, sets bit 14 (0x4000).
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_cessb_queue_56:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er3, @-er7
	bsr	cessb_ensure_loaded:16
	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.l	@er7+, er0

	mov.b	@cessb_enabled:24, r0h
	bne	.Lq56_chain:8		; CESSB ON -> keep bit 14 clear

	; Check (r1 & 0x0FFF) != 0 so PROC OFF (0x1000) is never altered.
	mov.b	r1h, r0h
	and.b	#0x0f, r0h
	or.b	r1l, r0h
	beq	.Lq56_chain:8

	or.b	#0x40, r1h		; set bit 14 = CESSB_BYPASS (0x4000)
.Lq56_chain:
	jmp	@dsp_queue_push:24

; ---------------------------------------------------------------------------
; Menu Bus slot 12 (19-13 CESSB, EX1913): _cessb_menu_ops
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_cessb_menu_ops:
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	cessb_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	mov.l	@er7+, er3
	rts
.Lmo_get:
	mov.b	@cessb_enabled:24, r0l
	mov.l	@er7+, er3
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @cessb_enabled:24
	mov.b	#0xff, r0h
	mov.b	r0h, @dsp_last_queued_56:24
	mov.l	@er7+, er3
	rts
.Lmo_commit:
	mov.b	@cessb_enabled:24, r0l
	bsr	cessb_save_fram:16
	mov.b	#0xff, r0h
	mov.b	r0h, @dsp_last_queued_56:24
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptor (.rodata so verify-patches skips disassembling data)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC cessb_menu_desc, MB_KIND_BOOL, 1, 0, 1, 1, 0, _cessb_menu_ops, "CESSB          "
