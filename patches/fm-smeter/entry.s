; FT-891 MAIN 01-10: Opt-in FM DSP S-Meter Path (patches/fm-smeter).
;
; Menu 19-32 FM SMETER (CAT EX1932, menu-bus slot 31 @ 0x5107C):
;   0 = STOCK (default): FM / FM-N LCD reads analog AN2 via meter_calc_fm_smeter.
;   1 = DSP:             FM / FM-N LCD skips meter_calc_fm_smeter and falls
;                        through to stock meter_interp_smeter(dsp_rx_smeter_avg)
;                        using the 11-point 05-01..05-11 calibration curve so
;                        front-panel LCD and CAT SM0; / RM1; agree.
;
; Hook: wraps jsr synth_rx_mode_is_fm (0x003ee2) at 0x02b678 inside
; meter_calc_rx_smeter (0x02b66c). Leaves the other four callers of
; synth_rx_mode_is_fm untouched, sits after Service Alignment capture calls,
; and bypasses cleanly whenever STOCK (0) or Service Alignment Mode
; (radio_mode_flags bit 7) is active.
;
; Scratch RAM (0xFF9980..0xFF9983, 4 B):
;   0xFF9980..0xFF9981  fms_ram_magic (uint16_t: 0x4653 'FS' cold-boot guard)
;   0xFF9982            fms_mode      (uint8_t: 0 = STOCK, 1 = DSP)
;   0xFF9983            pad
;
; Persisted FRAM (0x5EDC..0x5EDD, 2 B):
;   [magic 0xA5, mode 0|1]; defaults to 0 (STOCK) on erased/corrupt FRAM.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ FMS_FRAM_ADDR,  0x5edc
	.equ FMS_FRAM_MAGIC, 0xa5
	.equ FMS_RAM_MAGIC,  0x4653	; 'FS'

	.global _fms_check_fm
	.global _fms_menu_ops
	.global fms_menu_desc

; ---------------------------------------------------------------------------
; Helper: fms_ensure_loaded
;   Lazy-loads persisted mode from FRAM 0x5EDC..0x5EDD once per cold boot.
;   Defaults to 0 (STOCK) when magic != 0xA5 or mode > 1.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
fms_ensure_loaded:
	mov.w	@fms_ram_magic:24, r0
	cmp.w	#FMS_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.w	#FMS_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#FMS_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	sub.b	r0l, r0l
.Lel_store:
	mov.b	r0l, @fms_mode:24
	add.l	#4, er7
	mov.l	@er7+, er2

	mov.w	#FMS_RAM_MAGIC, r0
	mov.w	r0, @fms_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: fms_save_fram
;   Persists [0xA5, r0l] to FRAM 0x5EDC..0x5EDD.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
fms_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#FMS_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#FMS_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Hook (0x02b678, jsr): _fms_check_fm
;   Wraps synth_rx_mode_is_fm inside meter_calc_rx_smeter.
;   Returns stock CCR (Z=1 for FM, Z=0 otherwise) when STOCK or Service
;   Alignment Mode is active; clears Z (CCR bit 2) when DSP mode is active so
;   meter_calc_rx_smeter falls through to stock meter_interp_smeter.
; ---------------------------------------------------------------------------
_fms_check_fm:
	stm.l	er0-er3, @-er7
	btst	#7, @radio_mode_flags:24
	bne	.Lcf_stock:8
	bsr	fms_ensure_loaded:16
	mov.b	@fms_mode:24, r0l
	beq	.Lcf_stock:8
	ldm.l	@er7+, er0-er3
	jsr	@synth_rx_mode_is_fm:24
	andc	#0xfb, ccr		; Z=0 -> fall through to DSP S-meter path
	rts
.Lcf_stock:
	ldm.l	@er7+, er0-er3
	jmp	@synth_rx_mode_is_fm:24

; ---------------------------------------------------------------------------
; Menu Bus slot 31 (19-32 FM SMETER, CAT EX1932): _fms_menu_ops
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_fms_menu_ops:
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	fms_ensure_loaded:16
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
	mov.b	@fms_mode:24, r0l
	mov.l	@er7+, er3
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @fms_mode:24
	mov.l	@er7+, er3
	rts
.Lmo_commit:
	mov.b	@fms_mode:24, r0l
	bsr	fms_save_fram:16
	mov.b	@fms_mode:24, r0l
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptor & enum labels (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC fms_menu_desc, MB_KIND_ENUM, 0, 0, 1, 1, fms_menu_labels, _fms_menu_ops, "FM SMETER      "
	.align 2
fms_menu_labels:
	.ascii	"STOCK     "
	.ascii	"DSP       "
