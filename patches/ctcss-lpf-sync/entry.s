; FT-891 MAIN 01-10: CTCSS/DCS RX LPF Select (PD2) Sync Fix
; (patches/ctcss-lpf-sync).
;
; Stock rf_frontend_gpio_update (0x0280dc) mirrors ctcss_isr_flags (0xff2052)
; bit 4 onto Port D bit 2 (io_pddr 0xffff5c bit 2, PD2), which selects the
; CTCSS/DCS RX analog LPF cutoff:
;   - ctcss_rx_load_filter_coeffs (0x02cd12): bit 4 = 1 for tone index < 0x14
;     (67.0–127.3 Hz), bit 4 = 0 for tone index >= 0x14 (131.8–254.1 Hz).
;   - dcs_rx_tpu4_start (0x02d354): bit 4 = 1 for DCS.
;
; Two stock paths update ctcss_isr_flags bit 4 without refreshing PD2:
;   1. Cold boot: vector_reset runs vfo_frequency_synth_task (0x000908) before
;      ctcss_dcs_boot_init (0x000918, which falls into ctcss_dcs_sync_mode).
;   2. MULTI-knob scroll: multi_knob_adjust_dispatch cases 0x25 (0x00c6f6) and
;      0x26 (0x00c726) call ctcss_dcs_sync_mode (0x02c8d6) without marking the
;      synth dirty or updating PD2.
;
; Both paths — and every other RX CTCSS/DCS setup caller — execute the two RX
; tail calls in ctcss_dcs_sync_mode (0x02c8d6):
;   - 0x02c918 (`jsr @0x02cd12:24` before `rts`) -> `jmp @_ctcss_lpf_sync_ctcss:24`
;   - 0x02c92e (`jsr @0x02d354:24` before `rts`) -> `jmp @_ctcss_lpf_sync_dcs:24`
;
; Each trampoline runs the stock setup routine and immediately mirrors
; ctcss_isr_flags bit 4 onto io_pddr bit 2 (PD2), preserving all general-purpose
; registers (er0..er6) and leaving every other Port D pin untouched.

	.h8300sx
	.text
	.align 2

	.global _ctcss_lpf_sync_ctcss, _ctcss_lpf_sync_dcs

_ctcss_lpf_sync_ctcss:
	jsr	@ctcss_rx_load_filter_coeffs:24
	bra	_ctcss_lpf_apply_pd2:8

_ctcss_lpf_sync_dcs:
	jsr	@dcs_rx_tpu4_start:24

_ctcss_lpf_apply_pd2:
	btst	#4, @ctcss_isr_flags:32
	beq	.Lpd2_clear:8
	bset	#2, @io_pddr:32
	rts
.Lpd2_clear:
	bclr	#2, @io_pddr:32
	rts
