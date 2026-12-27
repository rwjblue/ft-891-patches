; Momentary Band Badge (MAIN 01-10)
; Lifecycle Bus slot 7 + Display Bus slot 6. Zero stock hooks, zero FRAM.
; Original code (MIT).
	.h8300sx
	.text
	.global _band_badge_lifecycle, _band_badge_draw

; Volatile state at `state` (4 bytes):
;   +0 TICKS: remaining 10 ms lifecycle ticks (0 = hidden, 1..200 = showing)
;   +1 SHOWN: displayed band index (0..12)
;   +2 LAST:  last observed VFO-A band nibble (0..12)
;   +3 FLAGS: bit 7 = initialized (0x80)
	.equ TICKS, 0
	.equ SHOWN, 1
	.equ LAST, 2
	.equ FLAGS, 3
	.equ HOLD_TICKS, 200          ; ~2.0 s at nominal 10 ms lifecycle tick
	.equ BAND_COUNT, 13           ; 0..10 ham bands, 11 MW, 12 GEN
	.equ OP_FLAGS, 8              ; payload[7]: op_overlay_flags
	.equ OP_METER_MODE, 13        ; payload[12]: bit 4 = TX meter
	.equ TOP_CENTER, 153          ; payload[152..161]: 10-char top-center toast

; ---------------------------------------------------------------------------
; _band_badge_lifecycle (Lifecycle Bus ABI 1: R0L = event, R0H = reason)
; Preserves ER4..ER6 and SP. Uses only ER0..ER3.
; ---------------------------------------------------------------------------
_band_badge_lifecycle:
	mov.l #state, er3
	cmp.b #0, r0l                 ; INIT
	beq .Linit
	cmp.b #1, r0l                 ; TICK
	beq .Ltick
	; CANCEL (2) / CLEANUP (3) / unknown: hide toast, keep baseline.
	sub.b r0l, r0l
	mov.b r0l, @(TICKS,er3)
	rts

.Linit:
	mov.b @vfo_band_indices:24, r1l
	and.b #0x0f, r1l
.Linit_sync:
	sub.b r0l, r0l
	mov.b r0l, @(TICKS,er3)
	mov.b r0l, @(SHOWN,er3)
	mov.b r1l, @(LAST,er3)
	mov.b #0x80, r0l
	mov.b r0l, @(FLAGS,er3)
	rts

.Ltick:
	mov.b @vfo_band_indices:24, r1l
	and.b #0x0f, r1l
	mov.b @(FLAGS,er3), r2l
	bpl .Linit_sync               ; uninitialized: sync baseline without showing
	mov.w @splash_timer:24, r0
	bne .Lquiet_clear:16          ; splash screen still active
	btst #7, @wait_flags:24
	bne .Lquiet_clear:16          ; TX active
	btst #6, @popup_flags:24
	bne .Lclear_ticks:16          ; BAND SELECT open: hide now, preserve LAST for commit toast
	mov.b @popup_flags:24, r0l
	and.b #0xb8, r0l
	bne .Lquiet_clear:16          ; F-LIST / MODE SELECT / quick list / aux DSP popup
	mov.b @radio_mode:24, r0l
	and.b #0x89, r0l
	bne .Lquiet_clear:16          ; Menu / alignment / reset (ignore sticky/stale bits 1..2)
	btst #7, @scan_flags:24
	bne .Lquiet_clear:16          ; Scan active
	btst #1, @tuner_flags:24
	bne .Lquiet_clear:16          ; Spectrum scope active
	mov.b @vfo_mem_flags:24, r0l
	and.b #0x7e, r0l
	bne .Lquiet_clear:16          ; Memory / MT / QMB-MT / HOME / PMS
	btst #0, @qmb_flags:24
	bne .Lquiet_clear:16          ; QMB recall active

	; Plain VFO RX: compare live VFO-A band nibble with last observed.
	mov.b @(LAST,er3), r0l
	cmp.b r0l, r1l
	beq .Lsame_band
	mov.b r1l, @(LAST,er3)
	cmp.b #BAND_COUNT, r1l
	bhs .Lclear_ticks             ; guard against out-of-range nibble
	mov.b r1l, @(SHOWN,er3)
	mov.b #HOLD_TICKS, r0l
	mov.b r0l, @(TICKS,er3)
	rts

.Lsame_band:
	mov.b @(TICKS,er3), r0l
	beq .Ldone
	dec.b r0l
	mov.b r0l, @(TICKS,er3)
	rts

.Lquiet_clear:
	mov.b r1l, @(LAST,er3)
.Lclear_ticks:
	sub.b r0l, r0l
	mov.b r0l, @(TICKS,er3)
.Ldone:
	rts

; ---------------------------------------------------------------------------
; _band_badge_draw (Display Bus ABI 1, slot 6: ER1 points to 0x20 opcode)
; Preserves ER4..ER7 (and ER1). Writes 10-char centered toast to payload
; 152..161 and sets op_overlay_flags bit 1 when active on plain RX and no
; stock or earlier Display Bus overlay is present.
; ---------------------------------------------------------------------------
_band_badge_draw:
	mov.b @state+TICKS:24, r0l
	beq .Ldraw_done:16
	btst #7, @wait_flags:24
	bne .Ldraw_done:16            ; RX only (live TX guard)
	mov.b @(OP_METER_MODE:16, er1), r0l
	btst #4, r0l
	bne .Ldraw_done:16            ; RX only (TX meter frame guard)
	mov.b @(OP_FLAGS:16, er1), r0l
	and.b #0x67, r0l
	bne .Ldraw_done:16            ; yield to QMB / DSP popup / stock or earlier toasts
	mov.b @swr_display_flags:24, r0l
	and.b #0x50, r0l
	bne .Ldraw_done:16            ; yield to HI-SWR / PLL alarm
	mov.b @state+SHOWN:24, r0l
	cmp.b #BAND_COUNT, r0l
	bhs .Ldraw_done:16
	extu.w r0
	extu.l er0
	shll.l #2, er0
	mov.l #.Llabels, er2
	add.l er0, er2
	mov.l er1, er3
	add.l #TOP_CENTER, er3
	mov.b #' ', r0h
	mov.b r0h, @er3+
	mov.b r0h, @er3+
	mov.b r0h, @er3+
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	mov.b @er2+, r0l
	mov.b r0l, @er3+
	mov.b r0h, @er3+
	mov.b r0h, @er3+
	mov.b r0h, @er3+
	mov.b @(OP_FLAGS:16, er1), r0l
	or.b #2, r0l
	mov.b r0l, @(OP_FLAGS:16, er1)
.Ldraw_done:
	rts

	.section .rodata
	.align 2
.Llabels:
	.ascii "160M"                 ;  0: "   160M   " (1.8 MHz)
	.ascii "80M "                 ;  1: "   80M    " (3.5 MHz)
	.ascii "60M "                 ;  2: "   60M    " (5.0 MHz)
	.ascii "40M "                 ;  3: "   40M    " (7.0 MHz)
	.ascii "30M "                 ;  4: "   30M    " (10.1 MHz)
	.ascii "20M "                 ;  5: "   20M    " (14.0 MHz)
	.ascii "17M "                 ;  6: "   17M    " (18.068 MHz)
	.ascii "15M "                 ;  7: "   15M    " (21.0 MHz)
	.ascii "12M "                 ;  8: "   12M    " (24.89 MHz)
	.ascii "10M "                 ;  9: "   10M    " (28.0 MHz)
	.ascii " 6M "                 ; 10: "    6M    " (50.0 MHz)
	.ascii " MW "                 ; 11: "    MW    " (<1.8 MHz GEN MW)
	.ascii "GEN "                 ; 12: "   GEN    " (2..56 MHz GEN HF)
