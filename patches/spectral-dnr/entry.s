; FT-891 MAIN 01-10: Spectral DNR (NR2) Runtime Toggle (patches/spectral-dnr).
;
; Menu 19-16 DNR TYPE (CAT EX1916, menu-bus slot 15 @ 0x5103C):
;   0 = YAESU    (stock leaky-LMS DNR; pushes DSP opcode 0x48 = 0)
;   1 = SPECTRAL (Ephraim-Malah MMSE-LSA Spectral NR in USB/LSB, default; pushes 0x48 = 1)
;
; Signaling & mixed-flash safety:
;   - Uses unused DSP opcode 0x48 ([0x48, 0|1, 0x00]) rather than altering 0x45.
;   - Unmodified stock DSP 02-05 has dsp_reg_valid_mask[0x48] == 0: it ACKs 0x48
;     cleanly and ignores it, leaving stock DNR 100% untouched on MAIN-only flashes.
;   - Patched spectral-dnr DSP enables dsp_reg_valid_mask[0x48] = 1 at boot and
;     defaults dsp_reg_table[0x48] = 1, so DSP-only flashes default to SPECTRAL ON.
;   - When Menu 19-16 changes via UI or CAT EX1916, _sdnr_menu_ops pushes
;     [0x48, enabled] directly via dsp_queue_push so the DSP switches live
;     while listening (even while turning MULTI in Menu 19-16 before saving).
;   - On cold boot (before any menu edit), _sdnr_queue_45 pushes [0x48, enabled]
;     immediately before the first [0x45, level] sync.
;
; Scratch RAM (0xFF9640..0xFF9643, 4 B):
;   0xFF9640..0xFF9641  sdnr_ram_magic (uint16_t: 0x5344 'SD' cold-boot guard)
;   0xFF9642            sdnr_enabled   (uint8_t: 0 = YAESU, 1 = SPECTRAL)
;   0xFF9643            sdnr_last_sent (uint8_t: last 0x48 value pushed, 0xFF = dirty)
;
; Persisted FRAM (0x5EC4..0x5EC5, 2 B):
;   [magic 0xAA, enabled 0|1]; defaults to 1 (SPECTRAL) on fresh/corrupt FRAM.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ SDNR_FRAM_ADDR,  0x5ec4
	.equ SDNR_FRAM_MAGIC, 0xaa
	.equ SDNR_RAM_MAGIC,  0x5344	; 'SD'
	.equ SDNR_DSP_OPCODE, 0x48

	.global _sdnr_queue_45
	.global _sdnr_menu_ops
	.global sdnr_menu_desc

; ---------------------------------------------------------------------------
; Helper: sdnr_ensure_loaded
;   Lazy-loads persisted enabled flag from FRAM 0x5EC4..0x5EC5 once per boot.
;   Defaults to 1 (SPECTRAL) when FRAM magic != 0xAA or flag > 1.
;   Marks sdnr_last_sent = 0xFF so the first DNR sync always pushes 0x48.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
sdnr_ensure_loaded:
	mov.w	@sdnr_ram_magic:24, r0
	cmp.w	#SDNR_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7			; 2 B stack buffer (4-byte aligned)
	mov.w	#SDNR_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#SDNR_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	mov.b	#1, r0l			; default SPECTRAL (1) on fresh flash
.Lel_store:
	mov.b	r0l, @sdnr_enabled:24
	mov.b	#0xff, r0l
	mov.b	r0l, @sdnr_last_sent:24
	add.l	#4, er7
	mov.l	@er7+, er2

	mov.w	#SDNR_RAM_MAGIC, r0
	mov.w	r0, @sdnr_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: sdnr_save_fram
;   Persists [0xAA, r0l] to FRAM 0x5EC4..0x5EC5.
;   Input: r0l = enabled (0 or 1).
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
sdnr_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#SDNR_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#SDNR_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Hook: _sdnr_queue_45 (0x01f784 inside dsp_queue_dnr)
;   Replaces `jsr @dsp_queue_push:24` with r0l = 0x45, r1 = 0..15.
;   If sdnr_last_sent != sdnr_enabled, pushes [0x48, sdnr_enabled] first, then
;   chains to stock dsp_queue_push(0x45, level) untouched.
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_sdnr_queue_45:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er3, @-er7
	bsr	sdnr_ensure_loaded:16

	mov.b	@sdnr_enabled:24, r1l
	mov.b	@sdnr_last_sent:24, r0h
	cmp.b	r1l, r0h
	beq	.Lq45_chain:8

	mov.b	r1l, @sdnr_last_sent:24
	mov.b	#0, r1h			; r1 = 0x0000 or 0x0001
	mov.b	#SDNR_DSP_OPCODE, r0l	; opcode 0x48
	jsr	@dsp_queue_push:24

.Lq45_chain:
	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@dsp_queue_push:24

; ---------------------------------------------------------------------------
; Menu Bus slot 15 (19-16 DNR TYPE, EX1916): _sdnr_menu_ops
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_sdnr_menu_ops:
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	sdnr_ensure_loaded:16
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
	mov.b	@sdnr_enabled:24, r0l
	mov.l	@er7+, er3
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @sdnr_enabled:24
	mov.b	@sdnr_last_sent:24, r0h
	cmp.b	r0l, r0h
	beq	.Lmo_ret:8
	mov.b	r0l, @sdnr_last_sent:24
	mov.b	r0l, r1l
	mov.b	#0, r1h
	mov.b	#SDNR_DSP_OPCODE, r0l
	jsr	@dsp_queue_push:24
.Lmo_ret:
	mov.l	@er7+, er3
	rts
.Lmo_commit:
	mov.b	@sdnr_enabled:24, r0l
	bsr	sdnr_save_fram:16
	mov.b	@sdnr_enabled:24, r0l
	mov.b	@sdnr_last_sent:24, r0h
	cmp.b	r0l, r0h
	beq	.Lmo_ret:8
	mov.b	r0l, @sdnr_last_sent:24
	mov.b	r0l, r1l
	mov.b	#0, r1h
	mov.b	#SDNR_DSP_OPCODE, r0l
	jsr	@dsp_queue_push:24
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptor & enum labels (.rodata so verify-patches skips disasm)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC sdnr_menu_desc, MB_KIND_ENUM, 1, 0, 1, 1, sdnr_menu_labels, _sdnr_menu_ops, "DNR TYPE       "
	.align 2
sdnr_menu_labels:
	.ascii	"YAESU     "
	.ascii	"SPECTRAL  "
