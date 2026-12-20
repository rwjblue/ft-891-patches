; Momentary Band Badge (MAIN 01-10)
; Lifecycle Bus slot 7 + Badge Bus slot 4. Zero stock hooks, zero FRAM.
; Original code (MIT).
	.h8300sx
	.text
	.global _band_badge_lifecycle, _band_badge_draw

; Volatile state at `state` (4 bytes):
;   +0 TICKS: remaining 10 ms lifecycle ticks (0 = hidden, 1..200 = showing)
;   +1 SHOWN: displayed band index (0..12)
;   +2 LAST:  last observed VFO-A band nibble (0..12)
;   +3 FLAGS: bit 7 = initialized (0x80), bit 0 = suppress stock BAND SELECT commit (0x01)
	.equ TICKS, 0
	.equ SHOWN, 1
	.equ LAST, 2
	.equ FLAGS, 3
	.equ HOLD_TICKS, 200          ; ~2.0 s at nominal 10 ms lifecycle tick
	.equ BAND_COUNT, 13           ; 0..10 ham bands, 11 MW, 12 GEN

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
	; CANCEL (2) / CLEANUP (3) / unknown: hide badge, keep baseline.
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
	bne .Lpopup_open:16           ; stock BAND SELECT grid open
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
	btst #0, r2l
	bne .Lclear_suppress          ; swallow commit from stock BAND SELECT
	cmp.b #BAND_COUNT, r1l
	bhs .Lclear_ticks             ; guard against out-of-range nibble
	mov.b r1l, @(SHOWN,er3)
	mov.b #HOLD_TICKS, r0l
	mov.b r0l, @(TICKS,er3)
	rts

.Lsame_band:
	bclr #0, r2l
	mov.b r2l, @(FLAGS,er3)       ; stock BAND SELECT closed without changing band
	mov.b @(TICKS,er3), r0l
	beq .Ldone
	dec.b r0l
	mov.b r0l, @(TICKS,er3)
	rts

.Lpopup_open:
	sub.b r0l, r0l
	mov.b r0l, @(TICKS,er3)
	mov.b r1l, @(LAST,er3)
	bset #0, r2l
	mov.b r2l, @(FLAGS,er3)
	rts

.Lquiet_clear:
	mov.b r1l, @(LAST,er3)
.Lclear_suppress:
	bclr #0, r2l
	mov.b r2l, @(FLAGS,er3)
.Lclear_ticks:
	sub.b r0l, r0l
	mov.b r0l, @(TICKS,er3)
.Ldone:
	rts

; ---------------------------------------------------------------------------
; _band_badge_draw (Badge Bus ABI 1: R0L = 0 RX / 0x10 TX)
; Preserves ER4..ER7. Returns ER0 = 4-byte single-row badge (or 0), ER1 = 0.
; ---------------------------------------------------------------------------
_band_badge_draw:
	mov.b r0l, r0l
	bne .Loff                     ; RX only
	mov.b @state+TICKS:24, r0l
	beq .Loff
	mov.b @state+SHOWN:24, r0l
	cmp.b #BAND_COUNT, r0l
	bhs .Loff
	extu.w r0
	extu.l er0
	shll.l #2, er0
	mov.l #.Llabels, er1
	add.l er1, er0
	mov.l @er0, er0
	sub.l er1, er1                ; single-row badge request
	rts
.Loff:
	sub.l er0, er0
	rts

	.section .rodata
	.align 2
.Llabels:
	.long 0xc0313630              ;  0: "160" (1.8 MHz)
	.long 0xc038304d              ;  1: "80M" (3.5 MHz)
	.long 0xc036304d              ;  2: "60M" (5.0 MHz)
	.long 0xc034304d              ;  3: "40M" (7.0 MHz)
	.long 0xc033304d              ;  4: "30M" (10.1 MHz)
	.long 0xc032304d              ;  5: "20M" (14.0 MHz)
	.long 0xc031374d              ;  6: "17M" (18.068 MHz)
	.long 0xc031354d              ;  7: "15M" (21.0 MHz)
	.long 0xc031324d              ;  8: "12M" (24.89 MHz)
	.long 0xc031304d              ;  9: "10M" (28.0 MHz)
	.long 0xe0364d20              ; 10: "6M " (50.0 MHz, 2-char centered)
	.long 0xe04d5720              ; 11: "MW " (<1.8 MHz GEN MW, 2-char centered)
	.long 0xc047454e              ; 12: "GEN" (2..56 MHz GEN HF)
