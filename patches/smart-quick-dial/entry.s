; FT-891 Smart Quick Dial (MAIN 01-10)
; Zero private RAM, zero FRAM. Standalone (supersedes upstream quickdial_fine).
;
; Part 1 — Mode-aware Menu 14-01 QUICK DIAL (bits 2..0 of menu_quick_dial):
;   Scroll order (non-wrapping ascending):
;     AUTO (6, default) <-> 1kHz (0) <-> 5kHz (1) <-> 10kHz (2)
;              <-> 50kHz (3) <-> 100kHz (4) <-> 500kHz (5)
;   Invalid 3-bit value 7 is clamped safely to AUTO (6) everywhere.
;   In AUTO (6), LSB/USB step 1 kHz and CW/RTTY/DATA step 500 Hz using stock
;   grid-snapping rounding (bit 0 of quick_dial_rounding_flags). AM (14-06) and
;   FM/FM-N (14-07) remain untouched stock paths.
;
; Part 2 — Sticky Quick Dial:
;   Guarded hook at main_dial_step_dispatch's focus-clear call (0x00B6BC).
;   In plain VFO (vfo_memory_mode_flags & 0x7E == 0), keeps VFO-A Quick Dial
;   armed across main VFO fine tuning. In Memory/MT/HOME/QMB/PMS (!= 0),
;   tail-jumps to stock softkey_clear_focus_flags (0x003F3C).

	.h8300sx
	.text
	.align 2
	.global _sqd_menu_inc, _sqd_menu_dec
	.global _sqd_menu_is_default, _sqd_menu_reset_default
	.global _sqd_menu_format_value
	.global _sqd_cat_ex_write, _sqd_cat_ex_read
	.global _sqd_get_step, _sqd_dial_sticky

; ---------------------------------------------------------------------------
; Menu 14-01 increment / decrement handlers (ptr @ 0x01000A, 0x010BF4)
; Preserves menu_quick_dial bits 7..3 and caller registers er2..er6.
; ---------------------------------------------------------------------------
_sqd_menu_inc:
	mov.l	#.Lsqd_inc_tbl, er1
	bra	.Lsqd_menu_step

_sqd_menu_dec:
	mov.l	#.Lsqd_dec_tbl, er1
.Lsqd_menu_step:
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0x07, r0l
	extu.w	r0
	extu.l	er0
	add.l	er0, er1
	mov.b	@er1, r0l
	mov.b	@menu_quick_dial:32, r0h
	and.b	#0xf8, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_quick_dial:32
	rts

; ---------------------------------------------------------------------------
; Menu 14-01 default indicator (ptr @ 0x01174A)
; Returns Carry C=1 iff (menu_quick_dial & 7) == 6 (AUTO).
; ---------------------------------------------------------------------------
_sqd_menu_is_default:
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0x07, r0l
	cmp.b	#6, r0l
	beq	.Lsqd_def_yes
	andc	#0xfe, ccr
	rts
.Lsqd_def_yes:
	orc	#0x01, ccr
	rts

; ---------------------------------------------------------------------------
; Menu 14-01 [CLAR] reset to default (ptr @ 0x01219E)
; Writes 6 (AUTO) to bits 2..0 while preserving bits 7..3.
; ---------------------------------------------------------------------------
_sqd_menu_reset_default:
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0xf8, r0l
	or.b	#6, r0l
	mov.b	r0l, @menu_quick_dial:32
	rts

; ---------------------------------------------------------------------------
; Menu 14-01 LCD value formatter (ptr @ 0x012BB0)
; Input: er3 = 15-byte destination buffer. Clamps invalid 7 -> 6 (AUTO).
; ---------------------------------------------------------------------------
_sqd_menu_format_value:
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0x07, r0l
	cmp.b	#7, r0l
	bne	.Lsqd_fmt_ok
	mov.b	#6, r0l
.Lsqd_fmt_ok:
	mov.l	#.Lsqd_labels, er1
	mov.b	#15, r2l
	mulxu.b	r2l, r0
	extu.l	er0
	add.l	er0, er1
	mov.b	#15, r0h
	mov.l	er3, er2
	jmp	@memcpy_bytes:24

; ---------------------------------------------------------------------------
; CAT EX1401x; write handler (ptr @ 0x015C50)
; Accepts ASCII '0'..'6' at cat_cmd_param_0 (0xFF81CE); rejects '7'..'9' and
; non-digits. Returns Carry C=1 on accept, C=0 on reject (?;).
; ---------------------------------------------------------------------------
_sqd_cat_ex_write:
	mov.b	@cat_cmd_param_0:32, r0l
	add.b	#0xd0, r0l			; ASCII '0'..'6' -> 0..6 (mod 256)
	cmp.b	#7, r0l
	bcc	.Lsqd_cat_w_err
	mov.b	@menu_quick_dial:32, r0h
	and.b	#0xf8, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_quick_dial:32
	orc	#0x01, ccr
	rts
.Lsqd_cat_w_err:
	andc	#0xfe, ccr
	rts

; ---------------------------------------------------------------------------
; CAT EX1401; read handler (ptr @ 0x0171E8)
; Formats single digit '0'..'6' + ';' at 0xFF81CE..0xFF81CF and transmits 8 B.
; ---------------------------------------------------------------------------
_sqd_cat_ex_read:
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0x07, r0l
	cmp.b	#7, r0l
	bne	.Lsqd_cat_r_ok
	mov.b	#6, r0l
.Lsqd_cat_r_ok:
	or.b	#0x30, r0l
	mov.b	r0l, @cat_cmd_param_0:32
	mov.b	#0x3b, r0l
	mov.b	r0l, @cat_cmd_param_1:32
	mov.b	#8, r0l
	jmp	@cat_send_response:24

; ---------------------------------------------------------------------------
; Quick Dial step selector (jmp hook @ 0x027734 in vfo_get_tuning_step_hz)
; Output: er1 = step in Hz; quick_dial_rounding_flags bits 2..0 updated
; atomically (bits 7..3 preserved). Preserves er2..er6.
; ---------------------------------------------------------------------------
_sqd_get_step:
	bclr	#2, @quick_dial_rounding_flags:32
	bclr	#1, @quick_dial_rounding_flags:32
	bclr	#0, @quick_dial_rounding_flags:32
	mov.b	@menu_quick_dial:32, r0l
	and.b	#0x07, r0l
	cmp.b	#6, r0l
	bcc	.Lsqd_step_auto
	cmp.b	#4, r0l
	beq	.Lsqd_step_100k
	bhi	.Lsqd_step_500k
	bset	#0, @quick_dial_rounding_flags:32
	extu.w	r0
	extu.l	er0
	add.l	er0, er0
	add.l	er0, er0
	mov.l	#.Lsqd_fixed_steps, er1
	add.l	er0, er1
	mov.l	@er1, er1
	rts
.Lsqd_step_100k:
	bset	#1, @quick_dial_rounding_flags:32
	mov.l	#100000, er1
	rts
.Lsqd_step_500k:
	bset	#2, @quick_dial_rounding_flags:32
	mov.l	#500000, er1
	rts
.Lsqd_step_auto:
	bset	#0, @quick_dial_rounding_flags:32
	mov.b	@operating_mode:32, r0l
	and.b	#0x0f, r0l
	cmp.b	#2, r0l
	bcs	.Lsqd_auto_ssb
	mov.l	#500, er1
	rts
.Lsqd_auto_ssb:
	mov.l	#1000, er1
	rts

; ---------------------------------------------------------------------------
; Sticky Quick Dial guard (jsr hook @ 0x00B6BC in main_dial_step_dispatch)
; Plain VFO (vfo_memory_mode_flags & 0x7E == 0): return immediately without
; clearing softkey_and_scope_flags so VFO-A Quick Dial stays active.
; Non-VFO (Memory/MT/HOME/QMB/PMS): tail-jump to softkey_clear_focus_flags.
; ---------------------------------------------------------------------------
_sqd_dial_sticky:
	mov.b	@vfo_memory_mode_flags:32, r0l
	and.b	#0x7e, r0l
	beq	.Lsqd_sticky_keep
	jmp	@softkey_clear_focus_flags:24
.Lsqd_sticky_keep:
	rts

; ---------------------------------------------------------------------------
; Read-only lookup tables (linked after __place0_text_end)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 4
.Lsqd_fixed_steps:
	.long	1000
	.long	5000
	.long	10000
	.long	50000

; Non-wrapping ascending scroll order: 6(AUTO) <-> 0 <-> 1 <-> 2 <-> 3 <-> 4 <-> 5
; Invalid value 7 is treated as 6 (AUTO).
.Lsqd_inc_tbl:
	.byte	1, 2, 3, 4, 5, 5, 0, 0
.Lsqd_dec_tbl:
	.byte	6, 0, 1, 2, 3, 4, 6, 6

; 7 x 15-byte space-padded ASCII labels indexed by stored value 0..6.
.Lsqd_labels:
	.ascii	"1kHz           "
	.ascii	"5kHz           "
	.ascii	"10kHz          "
	.ascii	"50kHz          "
	.ascii	"100kHz         "
	.ascii	"500kHz         "
	.ascii	"AUTO           "
