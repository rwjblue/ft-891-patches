; FT-891 PANEL 01-01: Eco-Dim true 0% PWM backlight companion (patches/eco-dim).
;
; Hooks the three PWM updater calls inside lcd_flush (0x005ab0, 0x005ab4,
; 0x005ab8), disjoint from voltmeter (0x005a72) and dual-tx-meter (0x0024c6).
;
; Wire contract (base payload byte 170: MAIN 0xff253e -> PANEL 0xff2a05):
;   bit 0: LCD Backlight (pwm_ch3, 0xfffb00..0xfffb1a) true-off
;   bit 1: Key Backlight (TMR1, 0xffffb1/b3/b7) true-off
;   bit 2: TX/BUSY LED   (TMR0, 0xffffb0/b2/b6) true-off
;
; Mixed-flash safety:
;   - Stock MAIN always sends 0x00 at byte 170 -> all 3 hooks tail-jump
;     directly to stock PWM updaters (100% stock behavior).
;   - When a true-off bit is set, zeroing the channel's stock cache byte
;     (0xff2d22 / 0xff2d23 / 0xff2d24) ensures stock PWM updaters automatically
;     re-enable and reprogram the timer the moment the bit clears (even when
;     waking to dimmer level 1).
;   - io_dadr0 (0xffff68) is never cleared, so TX/BUSY LED hardware power
;     stays available during TX.

	.h8300sx
	.section .text
	.align 2

	.global _eco_panel_ch3
	.global _eco_panel_tmr1
	.global _eco_panel_tmr0

; ---------------------------------------------------------------------------
; Hook 1 (0x005ab0, jsr): wraps pwm_update_ch3 (0x0084c2) — LCD backlight
; ---------------------------------------------------------------------------
_eco_panel_ch3:
	mov.b	@op_eco_off_mask:24, r0l
	btst	#0, r0l
	beq	.Lch3_stock:8
	mov.b	@pwm_ch3_cache:24, r0l
	beq	.Lch3_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @pwm_ch3_cache:24
	bclr	#0, @pwm_ch3_ctrl:24
	mov.b	r0l, @pwm_ch3_cmp:24
	mov.b	r0l, @pwm_ch3_mode:24
.Lch3_done:
	rts
.Lch3_stock:
	jmp	@pwm_update_ch3:24

; ---------------------------------------------------------------------------
; Hook 2 (0x005ab4, jsr): wraps pwm_update_tmr1 (0x00844e) — Key backlight
; ---------------------------------------------------------------------------
_eco_panel_tmr1:
	mov.b	@op_eco_off_mask:24, r0l
	btst	#1, r0l
	beq	.Ltmr1_stock:8
	mov.b	@pwm_tmr1_cache:24, r0l
	beq	.Ltmr1_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @pwm_tmr1_cache:24
	mov.b	r0l, @io_tcr_1:24
	mov.b	r0l, @io_tcsr_1:24
	mov.b	r0l, @io_tcorb_1:24
.Ltmr1_done:
	rts
.Ltmr1_stock:
	jmp	@pwm_update_tmr1:24

; ---------------------------------------------------------------------------
; Hook 3 (0x005ab8, jsr): wraps pwm_update_tmr0 (0x0083d6) — TX/BUSY LED
; ---------------------------------------------------------------------------
_eco_panel_tmr0:
	mov.b	@op_eco_off_mask:24, r0l
	btst	#2, r0l
	beq	.Ltmr0_stock:8
	mov.b	@pwm_tmr0_cache:24, r0l
	beq	.Ltmr0_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @pwm_tmr0_cache:24
	mov.b	r0l, @io_tcr_0:24
	mov.b	r0l, @io_tcsr_0:24
	mov.b	r0l, @io_tcorb_0:24
.Ltmr0_done:
	rts
.Ltmr0_stock:
	jmp	@pwm_update_tmr0:24
