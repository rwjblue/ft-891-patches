; FT-891 MAIN 01-10: Band Scope Auto Level (patches/scope-auto-level).
;
; Automatic noise-floor tracking and contrast scaling for the built-in LCD
; band scope (100% MAIN 01-10 only, 0 B PANEL flash, no key-bus dependency).
;
; Operator behavior:
;   - 4-way [C] softkey cycle on Band Scope: LV1 -> LV2 -> LV3 -> AUT -> LV1.
;   - Defaults ON (AUT) on a fresh flash; persisted in 2 B FRAM (0x5B62..0x5B63:
;     [magic 0xA9, enabled 0|1]).
;   - Keeps stock scope_and_panel_flags (0xFF8D04 / FRAM 0x0184) bits 1..0
;     strictly in 0..2 (LV3 fallback on AUT) for clean stock firmware rollback.
;   - Non-destructive: rescales only the 151-bin copy inside outgoing 0x21 /
;     0x70 scope frames without modifying scope_bins_buf (0xFF8A59).
;   - When Auto is active: forces scope_level_offset = 0, writes inverted AUT
;     (attr 0x83, "AUT  ") to softkey [C], and rescales the 151 bins using a
;     256-byte stack-local histogram (floor = p25 rank 38, ceiling = p98 rank
;     148, span = max(ceiling - floor, 64), BASE_PX = 1, out-of-band/blank 0
;     bins -> 0 px) mapped through a 26-byte inverse-PANEL lookup table.
;
; Scratch RAM (0xFF8FF0..0xFF8FF3, 4 B):
;   0xFF8FF0..0xFF8FF1  sal_ram_magic  (uint16_t: 0x5341 'SA' cold-boot guard)
;   0xFF8FF2            sal_enabled    (uint8_t: 1 = AUT, 0 = stock LV1..LV3)
;   0xFF8FF3            reserved pad

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ SAL_FRAM_ADDR, 0x5b62
	.equ SAL_FRAM_MAGIC, 0xa9
	.equ SAL_RAM_MAGIC, 0x5341
	.equ SAL_NUM_BINS, 151
	.equ SAL_P25_RANK, 38
	.equ SAL_P98_RANK, 148
	.equ SAL_MIN_SPAN, 64
	.equ SAL_BASE_PX, 1
	.equ SAL_MAX_PX, 25
	.equ SAL_SCALE_RANGE, 24
	.equ SAL_BINS_OFF, 15
	.equ SAL_SOFTKEY_C_OFF, 178

	.global _sal_send_scope
	.global _sal_startup_scope
	.global _sal_key_c
	.global sal_apply_scope_block
	.global _sal_menu_ops
	.global sal_menu_desc

; ---------------------------------------------------------------------------
; Helper: sal_ensure_loaded
;   Lazy-loads persisted enabled flag from FRAM 0x5B62..0x5B63 on cold boot.
;   Defaults to ON (1) when FRAM magic != 0xA9 or flag > 1.
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
sal_ensure_loaded:
	mov.w	@sal_ram_magic:24, r0
	cmp.w	#SAL_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7			; 2 B stack buffer (4-byte aligned)
	mov.w	#SAL_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#SAL_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	mov.b	#1, r0l			; default ON (AUT) on fresh flash
.Lel_store:
	mov.b	r0l, @sal_enabled:24
	add.l	#4, er7
	mov.l	@er7+, er2

	mov.w	#SAL_RAM_MAGIC, r0
	mov.w	r0, @sal_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: sal_save_fram
;   Persists [0xA9, r0l] to FRAM 0x5B62..0x5B63.
;   Input: r0l = enabled (0 or 1).
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
sal_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#SAL_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#SAL_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Helper: sal_apply_scope_block
;   Post-processes a 184-byte outgoing scope payload block in place when Auto
;   is enabled.
;   Input: er2 = block_base (0xFF27FC for 0x21 frame, 0xFF2AE8 for 0x70).
;   Preserves: er2. Clobbers: er0, er1, er3, er4, er5, er6.
; ---------------------------------------------------------------------------
sal_apply_scope_block:
	bsr	sal_ensure_loaded:16

	mov.b	@sal_enabled:24, r0l
	cmp.b	#0, r0l
	beq	.Lab_ret:16

	; Force scope_level_offset = 0 so PANEL applies zero manual shift.
	sub.b	r0l, r0l
	mov.b	r0l, @er2

	; Overwrite softkey [C] (offset +178) with inverted "AUT  " (attr 0x83).
	mov.l	er2, er3
	add.l	#SAL_SOFTKEY_C_OFF, er3
	mov.b	#0x83, r0l
	mov.b	r0l, @er3+
	mov.b	#'A', r0l
	mov.b	r0l, @er3+
	mov.b	#'U', r0l
	mov.b	r0l, @er3+
	mov.b	#'T', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	mov.b	r0l, @er3+

	; Allocate 256-byte stack-local histogram hist[0..255] and zero it.
	sub.l	#256, er7
	sub.l	er0, er0
	mov.l	er7, er3
	mov.b	#64, r1l
.Lzero_hist:
	mov.l	er0, @er3+
	dec.b	r1l
	bne	.Lzero_hist:8

	; Populate histogram over the 151 bins at er5 = block_base + 15.
	mov.l	er2, er5
	add.l	#SAL_BINS_OFF, er5
	mov.l	er5, er3
	mov.b	#SAL_NUM_BINS, r1l
.Lhist_loop:
	sub.l	er0, er0
	mov.b	@er3+, r0l
	add.l	er7, er0
	mov.b	@er0, r1h
	inc.b	r1h
	mov.b	r1h, @er0
	dec.b	r1l
	bne	.Lhist_loop:8

	; All-zero pre-sweep buffer: keep every bin at 0 (0 px).
	mov.b	@er7, r0l
	cmp.b	#SAL_NUM_BINS, r0l
	beq	.Lab_done:16

	; Single scan v = 0..255 for floor (p25, rank 38) and ceiling (p98, rank 148).
	; r0l = cum, r0h = v, r4l = floor, r4h = have_floor, r1l = ceiling.
	mov.l	er7, er3
	sub.b	r0l, r0l
	sub.b	r0h, r0h
	sub.w	r4, r4
	sub.b	r1l, r1l
.Lpct_loop:
	mov.b	@er3+, r1h
	add.b	r1h, r0l
	cmp.b	#0, r4h
	bne	.Lpct_check_ceil:8
	cmp.b	#SAL_P25_RANK, r0l
	blo	.Lpct_next:8
	mov.b	r0h, r4l
	mov.b	#1, r4h
.Lpct_check_ceil:
	cmp.b	#SAL_P98_RANK, r0l
	bhs	.Lpct_got_ceil:8
.Lpct_next:
	inc.b	r0h
	bne	.Lpct_loop:8
	mov.b	#255, r1l
	bra	.Lpct_have_both:8
.Lpct_got_ceil:
	mov.b	r0h, r1l
.Lpct_have_both:

	; span = max(ceiling - floor, SAL_MIN_SPAN), half_span = span >> 1.
	; Keep r4l = floor, r1l = span (64..255), r1h = half_span (32..127).
	sub.b	r4l, r1l
	cmp.b	#SAL_MIN_SPAN, r1l
	bhs	.Lspan_ok:8
	mov.b	#SAL_MIN_SPAN, r1l
.Lspan_ok:
	mov.b	r1l, r1h
	shlr.b	r1h

	; Rescale all 151 bins in place via sal_px_lut.
	mov.b	#SAL_NUM_BINS, r4h
	mov.l	#sal_px_lut, er6
.Lscale_loop:
	mov.b	@er5, r0l
	cmp.b	#0, r0l
	beq	.Lscale_store:8		; bin == 0 -> 0 px (out-of-band / blank)
	cmp.b	r4l, r0l
	bls	.Lscale_base:8		; 0 < bin <= floor -> 1 px
	sub.b	r4l, r0l		; r0l = delta = bin - floor
	cmp.b	r1l, r0l
	bhs	.Lscale_max:8		; delta >= span -> 25 px

	; px = 1 + (delta * 24 + half_span) / span
	mov.b	#SAL_SCALE_RANGE, r3l
	mulxu.b	r3l, r0			; r0 = delta * 24 (<= 6096)
	sub.w	r3, r3
	mov.b	r1h, r3l		; r3 = half_span (<= 127)
	add.w	r3, r0			; r0 = delta * 24 + half_span (<= 6223)
	divxu.b	r1l, r0			; r0l = quotient (0..24)
	inc.b	r0l			; r0l = 1..25
	bra	.Lscale_store:8
.Lscale_base:
	mov.b	#SAL_BASE_PX, r0l
	bra	.Lscale_store:8
.Lscale_max:
	mov.b	#SAL_MAX_PX, r0l
.Lscale_store:
	extu.w	r0
	extu.l	er0
	add.l	er6, er0
	mov.b	@er0, r0l
	mov.b	r0l, @er5+
	dec.b	r4h
	bne	.Lscale_loop:8

.Lab_done:
	add.l	#256, er7
.Lab_ret:
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02235C, jsr): _sal_send_scope
;   Wraps panel_tx_send_scope (0x022354) -> panel_build_scope_frame (0x025D96).
;   Post-processes the 184-byte scope block at panel_scope_block (0xFF27FC)
;   before memcmp_and_copy while preserving all registers.
; ---------------------------------------------------------------------------
_sal_send_scope:
	jsr	@panel_build_scope_frame:24
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.l	er5, @-er7
	mov.l	er6, @-er7

	mov.l	#panel_scope_block, er2
	bsr	sal_apply_scope_block:16

	mov.l	@er7+, er6
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x025EDE, jsr): _sal_startup_scope
;   Wraps panel_build_startup_message (0x025E90) -> panel_build_scope_payload
;   (0x025DAA). Entry er2 = 184-byte scope block destination inside 0x70 frame.
;   Preserves stock's post-call register state identically.
; ---------------------------------------------------------------------------
_sal_startup_scope:
	mov.l	er2, @-er7		; save block_base
	jsr	@panel_build_scope_payload:24
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7		; save stock returned er2
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.l	er5, @-er7
	mov.l	er6, @-er7

	mov.l	@(28:16, er7), er2	; block_base saved below er0..er6
	bsr	sal_apply_scope_block:16

	mov.l	@er7+, er6
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	add.l	#4, er7			; drop saved block_base
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x005222, jsr): _sal_key_c
;   Wraps the scope-active [C] press call to fram_save_setting_184 (0x0027D0)
;   after stock has decremented scope_and_panel_flags bits 1..0 (2->1->0->2).
;   Implements 4-way cycle: LV1 -> LV2 -> LV3 -> AUT -> LV1 while keeping
;   stock bits 1..0 strictly in 0..2 (LV3 = 0 fallback on AUT).
; ---------------------------------------------------------------------------
_sal_key_c:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	bsr	sal_ensure_loaded:16

	mov.b	@sal_enabled:24, r0l
	cmp.b	#0, r0l
	beq	.Lkc_was_manual:8

	; AUT -> LV1: disable Auto, persist, and force stock bits 1..0 = 2 (LV1).
	sub.b	r0l, r0l
	mov.b	r0l, @sal_enabled:24
	bsr	sal_save_fram:16
	mov.b	@scope_and_panel_flags:24, r0l
	and.b	#0xfc, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @scope_and_panel_flags:24
	bra	.Lkc_chain:8

.Lkc_was_manual:
	; If stock just wrapped LV3 (0) -> 2, enter AUT and keep stock bits = 0 (LV3).
	mov.b	@scope_and_panel_flags:24, r0l
	and.b	#0x03, r0l
	cmp.b	#0x02, r0l
	bne	.Lkc_chain:8

	mov.b	#1, r0l
	mov.b	r0l, @sal_enabled:24
	bsr	sal_save_fram:16
	mov.b	@scope_and_panel_flags:24, r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @scope_and_panel_flags:24

.Lkc_chain:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@fram_save_setting_184:24

; ---------------------------------------------------------------------------
; Menu Bus slot 2 (19-03 SCOPE AUTO LVL, EX1903): _sal_menu_ops
;   Preserves ER4..ER6 and ER7.
; ---------------------------------------------------------------------------
_sal_menu_ops:
	mov.w	r0, @-er7
	bsr	sal_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	rts
.Lmo_get:
	mov.b	@sal_enabled:24, r0l
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @sal_enabled:24
	rts
.Lmo_commit:
	mov.b	@sal_enabled:24, r0l
	bra	sal_save_fram:16

; ---------------------------------------------------------------------------
; Read-only lookup table (.rodata so verify-patches skips disassembling data)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
sal_px_lut:
	.byte	  0,  52,  57,  65,  73,  81,  89,  97
	.byte	105, 113, 121, 129, 137, 147, 157, 165
	.byte	173, 181, 189, 197, 205, 213, 221, 229
	.byte	237, 250

	.align 2
	MENU_BUS_DESC sal_menu_desc, MB_KIND_BOOL, 1, 0, 1, 1, 0, _sal_menu_ops, "SCOPE AUTO LVL "
