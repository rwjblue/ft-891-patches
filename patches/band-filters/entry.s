/*
 * FT-891 Per-Band / Per-VFO Filter & DSP Preserve (MAIN 01-10)
 *
 * Placed in-place at MAIN 0x00324a (stock filter_reset, size = 2 bytes).
 *
 * Stock MAIN already persists every band's and VFO's 90-byte record
 * (0xFF2070..0xFF20C9) to SPI FRAM (0x089E + band*90 for VFO-A,
 * 0x1654 + band*90 for VFO-B) whenever filter/DSP settings change, and
 * reloads that 90-byte record on band change, [A/B] swap, or memory/QMB
 * recall. Stock vfo_apply_band_record (0x003202) and
 * vfo_reset_inactive_filters (0x00323c) then immediately call filter_reset
 * (0x00324a), which wipes DNR, Clarifier on/off, and all six per-mode
 * filter blocks (SSB, CW, RTTY, DATA, AM, FM) unless vfo_synth_flags bit 0
 * is set (as during cold boot).
 *
 * Returning immediately matches the stock cold-boot early-return path
 * (zero register or memory side effects) on every recall, so each band
 * and VFO retains its own saved settings with 0 B cave, 0 B RAM, and
 * 0 B extra FRAM.
 */

	.h8300sx
	.text
	.global _bf_filter_reset_noop
_bf_filter_reset_noop:
	rts
