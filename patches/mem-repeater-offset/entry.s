; FT-891 MAIN 01-10: Per-Memory Repeater Offsets & Odd-Split TX Frequencies
; (patches/mem-repeater-offset).
;
; Stores an 808-byte FRAM sidecar table at 0x6C00..0x6F27 for standard memory
; channels M-01..M-99 (indices 0..98), leaving stock 90-byte memory records
; untouched for stock-rollback safety and consuming zero PANEL/DSP/bus slots.
;
; FRAM layout (0x6C00..0x6F27, 808 B):
;   0x6C00..0x6C03: magic "MRO1" (0x4D 0x52 0x4F 0x31)
;   0x6C04..0x6C0F: reserved zero bytes
;   0x6C10 + ch * 8 (ch = 0..98):
;     +0: tag (0xA5 = valid, 0x00 = empty)
;     +1: flags (bit 0: 1 = SPL odd-split, 0 = Menu 09-04/09-05 snapshot)
;     +2: xor_check = tag ^ flags ^ b0 ^ b1 ^ b2 ^ b3 ^ 0x5A
;     +3: reserved (0x00)
;     +4..+7: offset_mag_hz (big-endian uint32_t, 1..54,000,000 Hz)
;
; RAM cache (mro_ram, 20 B at 0xFFA400..0xFFA413):
;   +0x00: uint16_t init_magic (0x4D52 = 'MR')
;   +0x02: uint8_t  header_valid (1 if FRAM magic == "MRO1")
;   +0x03: uint8_t  cached_ch (0..98, or 0xFF = uncached)
;   +0x04: uint8_t  cached_valid (0 = none, 1 = valid)
;   +0x05: uint8_t  cached_flags
;   +0x06: uint16_t pad
;   +0x08: uint32_t cached_off_hz
;   +0x0C: uint8_t  fram_buf[8]

	.h8300sx
	.text
	.align 2

	.global _mro_apply_fm_shift, _mro_save_a_to_m, _mro_save_cat_mw
	.global _mro_clear_on_mask, _mro_m_to_a_after_clear

	.equ MRO_MAX_CH,        99
	.equ MRO_FRAM_BASE,     0x6c00
	.equ MRO_FRAM_SLOTS,    0x6c10
	.equ MRO_FRAM_END,      0x6f28
	.equ MRO_HEADER_MAGIC,  0x4d524f31  ; "MRO1"
	.equ MRO_RAM_MAGIC,     0x4d52      ; "MR"
	.equ MRO_SLOT_TAG,      0xa5
	.equ MRO_XOR_SEED,      0x5a
	.equ MRO_10M_LO,        28000000
	.equ MRO_10M_HI_EXCL,   29700001
	.equ MRO_6M_LO,         50000000
	.equ MRO_6M_HI_EXCL,    54000001
	.equ MRO_6M_MAX,        54000000
	.equ MRO_VFO_FREQ_OFF,  0x4a

; ---------------------------------------------------------------------------
; mro_classify_band: classify 32-bit frequency in er1.
; Output: r0l = 1 (10m 28.0..29.7 MHz), 2 (6m 50.0..54.0 MHz), 0 (other).
; Preserves: er1..er6.
; ---------------------------------------------------------------------------
mro_classify_band:
	cmp.l	#MRO_10M_LO, er1
	blo	.Lcb_other:8
	cmp.l	#MRO_10M_HI_EXCL, er1
	blo	.Lcb_10m:8
	cmp.l	#MRO_6M_LO, er1
	blo	.Lcb_other:8
	cmp.l	#MRO_6M_HI_EXCL, er1
	bhs	.Lcb_other:8
	mov.b	#2, r0l
	rts
.Lcb_10m:
	mov.b	#1, r0l
	rts
.Lcb_other:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; mro_ensure_init: check FRAM "MRO1" header once per cold boot.
; Preserves: er1..er6. Clobbers: er0.
; ---------------------------------------------------------------------------
mro_ensure_init:
	mov.w	@mro_ram:24, r0
	cmp.w	#MRO_RAM_MAGIC, r0
	beq	.Lei_done:8
	stm.l	er1-er3, @-er7
	mov.w	#MRO_FRAM_BASE, r1
	mov.w	#4, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_read_block:24
	mov.l	@mro_ram+12:24, er0
	cmp.l	#MRO_HEADER_MAGIC, er0
	beq	.Lei_valid:8
	sub.b	r0l, r0l
	bra	.Lei_store:8
.Lei_valid:
	mov.b	#1, r0l
.Lei_store:
	mov.b	r0l, @mro_ram+2:24
	mov.b	#0xff, r0l
	mov.b	r0l, @mro_ram+3:24
	sub.b	r0l, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	r0l, @mro_ram+5:24
	mov.w	#MRO_RAM_MAGIC, r0
	mov.w	r0, @mro_ram:24
	ldm.l	@er7+, er1-er3
.Lei_done:
	rts

; ---------------------------------------------------------------------------
; mro_format_if_needed: zero all 99 sidecar slots then write "MRO1" header.
; Preserves: er0..er6.
; ---------------------------------------------------------------------------
mro_format_if_needed:
	stm.l	er0-er3, @-er7
	mov.l	er4, @-er7
	sub.l	er0, er0
	mov.l	er0, @mro_ram+12:24
	mov.l	er0, @mro_ram+16:24
	mov.l	#MRO_FRAM_SLOTS, er4
.Lfmt_loop:
	mov.w	r4, r1
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_write_block:24
	add.l	#8, er4
	cmp.l	#MRO_FRAM_END, er4
	blo	.Lfmt_loop:8
	; Write upper half of 16-byte header (zeros at 0x6C08..0x6C0F)
	mov.w	#MRO_FRAM_BASE+8, r1
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_write_block:24
	; Write "MRO1" magic last for atomic first-time initialization
	mov.l	#MRO_HEADER_MAGIC, er0
	mov.l	er0, @mro_ram+12:24
	mov.w	#MRO_FRAM_BASE, r1
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_write_block:24
	mov.b	#1, r0l
	mov.b	r0l, @mro_ram+2:24
	mov.b	#0xff, r0l
	mov.b	r0l, @mro_ram+3:24
	sub.b	r0l, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	r0l, @mro_ram+5:24
	mov.l	@er7+, er4
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; mro_calc_xor: compute slot XOR check over 8-byte buffer at @er3.
; Output: r0l = buf[0] ^ buf[1] ^ buf[4] ^ buf[5] ^ buf[6] ^ buf[7] ^ 0x5A.
; Preserves: er1..er6. Clobbers: r0.
; ---------------------------------------------------------------------------
mro_calc_xor:
	mov.b	@er3, r0l
	mov.b	@(1:16, er3), r0h
	xor.b	r0h, r0l
	mov.b	@(4:16, er3), r0h
	xor.b	r0h, r0l
	mov.b	@(5:16, er3), r0h
	xor.b	r0h, r0l
	mov.b	@(6:16, er3), r0h
	xor.b	r0h, r0l
	mov.b	@(7:16, er3), r0h
	xor.b	r0h, r0l
	xor.b	#MRO_XOR_SEED, r0l
	rts

; ---------------------------------------------------------------------------
; mro_slot_fram_addr: compute FRAM address 0x6C10 + ch * 8.
; Input: r0l = ch (0..98). Output: r1 = FRAM address.
; Preserves: er2..er6. Clobbers: r0, r1.
; ---------------------------------------------------------------------------
mro_slot_fram_addr:
	extu.w	r0
	add.w	r0, r0
	add.w	r0, r0
	add.w	r0, r0
	add.w	#MRO_FRAM_SLOTS, r0
	mov.w	r0, r1
	rts

; ---------------------------------------------------------------------------
; mro_load_slot: look up sidecar entry for ch (r0l = 0..98).
; Output: r0l = 1 + er1 = offset_mag_hz if valid; r0l = 0 + er1 = 0 otherwise.
; Preserves: er2..er6.
; ---------------------------------------------------------------------------
mro_load_slot:
	mov.w	r0, @-er7
	bsr	mro_ensure_init:16
	mov.w	@er7+, r0
	mov.b	@mro_ram+2:24, r0h
	beq	.Lls_none:8
	mov.b	@mro_ram+3:24, r0h
	cmp.b	r0h, r0l
	bne	.Lls_miss:8
	mov.b	@mro_ram+4:24, r0l
	mov.l	@mro_ram+8:24, er1
	rts
.Lls_none:
	sub.b	r0l, r0l
	sub.l	er1, er1
	rts
.Lls_miss:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.b	r0l, r4l
	bsr	mro_slot_fram_addr:16	; r1 = 0x6C10 + ch * 8
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_read_block:24
	mov.l	#mro_ram+12, er3
	mov.b	@er3, r0l
	cmp.b	#MRO_SLOT_TAG, r0l
	bne	.Lls_invalid:8
	mov.l	@(4:16, er3), er1
	mov.l	er1, er1
	beq	.Lls_invalid:8
	cmp.l	#MRO_6M_MAX, er1
	bhi	.Lls_invalid:8
	bsr	mro_calc_xor:16
	mov.b	@(2:16, er3), r0h
	cmp.b	r0h, r0l
	bne	.Lls_invalid:8
	; Valid sidecar entry
	mov.b	r4l, @mro_ram+3:24
	mov.b	#1, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	@(1:16, er3), r0h
	mov.b	r0h, @mro_ram+5:24
	mov.l	er1, @mro_ram+8:24
	bra	.Lls_done:8
.Lls_invalid:
	mov.b	r4l, @mro_ram+3:24
	sub.b	r0l, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	r0l, @mro_ram+5:24
	sub.l	er1, er1
	mov.l	er1, @mro_ram+8:24
.Lls_done:
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; mro_store_slot: persist sidecar entry for ch (r0l), flags (r0h), offset (er1).
; Preserves: er2..er6.
; ---------------------------------------------------------------------------
mro_store_slot:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.l	er5, @-er7
	mov.w	r0, r4			; r4l = ch, r4h = flags
	mov.l	er1, er5		; er5 = offset_mag_hz
	bsr	mro_ensure_init:16
	mov.b	@mro_ram+2:24, r0l
	bne	.Lss_ready:8
	bsr	mro_format_if_needed:16
.Lss_ready:
	mov.l	#mro_ram+12, er3
	mov.b	#MRO_SLOT_TAG, r0l
	mov.b	r0l, @er3
	mov.b	r4h, @(1:16, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(3:16, er3)
	mov.l	er5, @(4:16, er3)
	bsr	mro_calc_xor:16
	mov.b	r0l, @(2:16, er3)
	mov.b	r4l, r0l
	bsr	mro_slot_fram_addr:16	; r1 = 0x6C10 + ch * 8
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_write_block:24
	mov.b	r4l, @mro_ram+3:24
	mov.b	#1, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	r4h, @mro_ram+5:24
	mov.l	er5, @mro_ram+8:24
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; mro_clear_slot: clear sidecar entry for ch (r0l = 0..98).
; Preserves: er2..er6.
; ---------------------------------------------------------------------------
mro_clear_slot:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.l	er4, @-er7
	mov.b	r0l, r4l
	bsr	mro_ensure_init:16
	mov.b	@mro_ram+2:24, r0l
	beq	.Lcs_done:8
	sub.l	er0, er0
	mov.l	er0, @mro_ram+12:24
	mov.l	er0, @mro_ram+16:24
	mov.b	r4l, r0l
	bsr	mro_slot_fram_addr:16
	mov.w	#8, r2
	mov.l	#mro_ram+12, er3
	jsr	@fram_write_block:24
	mov.b	@mro_ram+3:24, r0l
	cmp.b	r4l, r0l
	bne	.Lcs_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @mro_ram+4:24
	mov.b	r0l, @mro_ram+5:24
	sub.l	er0, er0
	mov.l	er0, @mro_ram+8:24
.Lcs_done:
	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; mro_working_matches_rx: returns r0l = 0 iff working buffer holds the RX VFO
; ((vfo_synth_flags bit 3) == (proc_eq_and_split_flags bit 7)).
; Preserves: er1..er6.
; ---------------------------------------------------------------------------
mro_working_matches_rx:
	sub.b	r0l, r0l
	btst	#3, @vfo_synth_flags:24
	beq	.Lwmr_b7:8
	inc.b	r0l
.Lwmr_b7:
	btst	#7, @proc_eq_and_split_flags:24
	beq	.Lwmr_done:8
	dec.b	r0l
.Lwmr_done:
	mov.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x026820): replaces `jsr @0x003eea:24` (mode_is_fm) inside
; vfo_apply_fm_repeater_shift (0x026818).
; Preserves: er2..er6 across all paths.
; ---------------------------------------------------------------------------
_mro_apply_fm_shift:
	jsr	@mode_is_fm:24
	bne	.Lapply_ret:16
	btst	#5, @band_step_flags:24	; direct-freq entry check? -> stock
	bne	.Lapply_stock:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l
	cmp.b	#0x40, r0l		; plain memory mode only
	bne	.Lapply_stock:16
	bsr	mro_working_matches_rx:16
	bne	.Lapply_stock:16
	mov.b	@active_mem_ch:24, r0l
	cmp.b	#MRO_MAX_CH, r0l
	bhs	.Lapply_stock:16
	mov.l	@synth_work_freq_hz:24, er1
	bsr	mro_classify_band:16
	mov.b	r0l, r0l
	beq	.Lapply_ret:16		; outside 10m/6m -> return (stock)
	btst	#3, @vfo_rx_option_flags:24
	bne	.Lapply_lookup:8
	btst	#2, @vfo_rx_option_flags:24
	bne	.Lapply_ret:16		; SIMP -> no shift
.Lapply_lookup:
	mov.b	@active_mem_ch:24, r0l
	bsr	mro_load_slot:16	; r0l = valid, er1 = offset_mag_hz
	mov.b	r0l, r0l
	beq	.Lapply_stock:16	; no sidecar -> fall back to Menu 09-04/09-05
	mov.l	@synth_work_freq_hz:24, er0
	btst	#3, @vfo_rx_option_flags:24
	bne	.Lapply_plus:8
	cmp.l	er1, er0		; underflow guard for '-' shift
	blo	.Lapply_ret:16
	sub.l	er1, er0
	bra	.Lapply_store:8
.Lapply_plus:
	add.l	er1, er0
.Lapply_store:
	mov.l	er0, @synth_work_freq_hz:24
	jmp	@stock_rpt_set_flags:24	; 0x0268a2: set repeater_rev_flags bits 1..0 & rts
.Lapply_stock:
	jmp	@stock_rpt_band_check:24 ; 0x026828: stock 10m/6m Menu 09-04/09-05 path
.Lapply_ret:
	rts

; ---------------------------------------------------------------------------
; Hook 2 (0x006442): replaces `jsr @0x002f28:24` in vfo_a_to_memory_commit.
; Supports both SPL+A->M (odd-split) and Menu 09-04/09-05 snapshot.
; ---------------------------------------------------------------------------
_mro_save_a_to_m:
	stm.l	er0-er3, @-er7
	mov.l	er4, @-er7
	mov.b	#1, r4h			; allow_spl = 1
	bra	.Lsave_common:8

; ---------------------------------------------------------------------------
; Hook 3 (0x01b832): replaces `jsr @0x002f28:24` in CAT MW/MT memory write.
; Snapshots Menu 09-04/09-05 for FM +/- shifts; clears for SIMP or non-FM.
; ---------------------------------------------------------------------------
_mro_save_cat_mw:
	stm.l	er0-er3, @-er7
	mov.l	er4, @-er7
	sub.b	r4h, r4h		; allow_spl = 0

.Lsave_common:
	mov.b	@active_mem_ch:24, r0l
	cmp.b	#MRO_MAX_CH, r0l
	bhs	.Lsave_finish:16
	jsr	@mode_is_fm:24
	bne	.Lsave_clear:16
	mov.l	@active_vfo_freq_hz:24, er1
	bsr	mro_classify_band:16
	mov.b	r0l, r4l		; r4l = band (1=10m, 2=6m)
	beq	.Lsave_clear:16

	; Workflow 1: SPL + A->M odd-split capture (only when allow_spl != 0)
	mov.b	r4h, r4h
	beq	.Lsave_menu:16
	btst	#4, @proc_eq_and_split_flags:24
	beq	.Lsave_menu:16
	mov.l	#vfo_b_record, er2
	btst	#3, @vfo_synth_flags:24
	beq	.Lsave_have_opp:8
	mov.l	#vfo_a_record, er2
.Lsave_have_opp:
	mov.b	@er2, r0l
	and.b	#0x0f, r0l
	cmp.b	#5, r0l			; opposite VFO must also be FM
	bne	.Lsave_menu:16
	mov.l	@(MRO_VFO_FREQ_OFF:16, er2), er1
	bsr	mro_classify_band:16
	mov.b	r0l, r0l
	beq	.Lsave_menu:16		; opposite TX freq must be in 10m or 6m
	mov.l	@active_vfo_freq_hz:24, er3
	cmp.l	er3, er1
	beq	.Lsave_menu:16		; same freq -> fall through to standard shift
	bhi	.Lsave_spl_plus:8
	; TX < RX -> '-' shift, offset = rx - tx
	sub.l	er1, er3
	mov.l	er3, er1
	bclr	#3, @vfo_rx_option_flags:24
	bclr	#2, @vfo_rx_option_flags:24
	bra	.Lsave_spl_store:8
.Lsave_spl_plus:
	; TX > RX -> '+' shift, offset = tx - rx
	sub.l	er3, er1
	bset	#3, @vfo_rx_option_flags:24
	bclr	#2, @vfo_rx_option_flags:24
.Lsave_spl_store:
	mov.b	@active_mem_ch:24, r0l
	mov.b	#1, r0h			; flags = MRO_FLAG_ODD_SPLIT
	bsr	mro_store_slot:16
	bra	.Lsave_finish:8

	; Workflow 2: Snapshot Menu 09-04 (10m) or 09-05 (6m) for '+' or '-' shift
.Lsave_menu:
	btst	#3, @vfo_rx_option_flags:24
	bne	.Lsave_menu_shift:8
	btst	#2, @vfo_rx_option_flags:24
	bne	.Lsave_clear:8		; SIMP -> clear sidecar
.Lsave_menu_shift:
	cmp.b	#1, r4l
	beq	.Lsave_menu_10m:8
	mov.w	@menu_fm_rpt_shift_50m:24, r0
	bra	.Lsave_menu_mul:8
.Lsave_menu_10m:
	mov.w	@menu_fm_rpt_shift_28m:24, r0
.Lsave_menu_mul:
	mov.w	r0, r0
	beq	.Lsave_clear:8
	mov.w	#1000, r1
	mulxu.w	r1, er0
	mov.l	er0, er1
	mov.b	@active_mem_ch:24, r0l
	sub.b	r0h, r0h		; flags = 0 (menu snapshot)
	bsr	mro_store_slot:16
	bra	.Lsave_finish:8

.Lsave_clear:
	mov.b	@active_mem_ch:24, r0l
	bsr	mro_clear_slot:16

.Lsave_finish:
	mov.l	@er7+, er4
	ldm.l	@er7+, er0-er3
	jmp	@fram_save_memory_and_mark:24

; ---------------------------------------------------------------------------
; Hook 4 (0x00303c): replaces `jsr @0x0037e2:24` (fram_write_byte) inside
; memory_toggle_channel_skip after flipping the channel's occupied bit.
; Caller stack has saved 2-byte r0 (r0l = ch) directly above our 4-byte return
; address at @(4, er7).
; ---------------------------------------------------------------------------
_mro_clear_on_mask:
	jsr	@fram_write_byte:24
	mov.w	@(4:16, er7), r0
	cmp.b	#MRO_MAX_CH, r0l
	bhs	.Lclr_ret:8
	stm.l	er0-er3, @-er7
	mov.l	er4, @-er7
	mov.b	r0l, r4l
	jsr	@memory_slot_occupied_bit:24 ; Z=1 (beq) when occupied bit is now 0
	bne	.Lclr_keep:8
	mov.b	r4l, r0l
	bsr	mro_clear_slot:16
.Lclr_keep:
	mov.l	@er7+, er4
	ldm.l	@er7+, er0-er3
.Lclr_ret:
	rts

; ---------------------------------------------------------------------------
; Hook 5 (0x0062be): replaces `jsr @0x002d1c:24` (vfo_update_band_and_save)
; inside memory_to_vfo_a_commit.
; If the recalled memory has a sidecar offset differing from current Menu
; 09-04/09-05, populates RX VFO (SIMP) + TX opposite VFO (SIMP) and enables SPL.
; ---------------------------------------------------------------------------
_mro_m_to_a_after_clear:
	mov.b	@active_mem_ch:24, r0l
	cmp.b	#MRO_MAX_CH, r0l
	bhs	.Lm2a_stock:16
	bsr	mro_working_matches_rx:16
	bne	.Lm2a_stock:16
	jsr	@mode_is_fm:24
	bne	.Lm2a_stock:16
	mov.l	@active_vfo_freq_hz:24, er1
	bsr	mro_classify_band:16
	mov.b	r0l, r0l
	beq	.Lm2a_stock:16
	btst	#3, @vfo_rx_option_flags:24
	bne	.Lm2a_check:8
	btst	#2, @vfo_rx_option_flags:24
	bne	.Lm2a_stock:16		; SIMP -> stock
.Lm2a_check:
	stm.l	er2-er5, @-er7
	mov.b	r0l, r4l		; r4l = band (1=10m, 2=6m)
	mov.b	@vfo_rx_option_flags:24, r4h
	and.b	#0x08, r4h		; r4h != 0 iff '+' shift
	mov.b	@active_mem_ch:24, r0l
	bsr	mro_load_slot:16	; r0l = valid, er1 = offset_mag_hz
	mov.b	r0l, r0l
	beq	.Lm2a_pop_stock:16
	; Compare sidecar offset against current global Menu 09-04/09-05
	cmp.b	#1, r4l
	beq	.Lm2a_menu_10m:8
	mov.w	@menu_fm_rpt_shift_50m:24, r0
	bra	.Lm2a_menu_cmp:8
.Lm2a_menu_10m:
	mov.w	@menu_fm_rpt_shift_28m:24, r0
.Lm2a_menu_cmp:
	mov.w	#1000, r2
	mulxu.w	r2, er0
	cmp.l	er0, er1
	beq	.Lm2a_pop_stock:16	; matches current global menu -> keep standard shift

	; Compute TX frequency in er5
	mov.l	@active_vfo_freq_hz:24, er5
	mov.b	r4h, r4h
	bne	.Lm2a_add:8
	cmp.l	er1, er5
	blo	.Lm2a_pop_stock:16	; underflow guard
	sub.l	er1, er5
	bra	.Lm2a_commit_spl:8
.Lm2a_add:
	add.l	er1, er5

.Lm2a_commit_spl:
	; Switch working buffer to SIMP so VFO mode does not double-shift
	bclr	#3, @vfo_rx_option_flags:24
	bset	#2, @vfo_rx_option_flags:24
	jsr	@vfo_store_working:24
	jsr	@vfo_update_band_and_save:24
	; Populate opposite (TX) VFO with exact TX frequency and SIMP
	bnot	#3, @vfo_synth_flags:24
	mov.l	er5, @active_vfo_freq_hz:24
	jsr	@vfo_store_working:24
	jsr	@vfo_update_band_and_save:24
	bnot	#3, @vfo_synth_flags:24
	; Restore RX VFO into working buffer
	btst	#3, @vfo_synth_flags:24
	bne	.Lm2a_reload_b:8
	jsr	@vfo_load_a:24
	bra	.Lm2a_set_spl:8
.Lm2a_reload_b:
	jsr	@vfo_load_b:24
.Lm2a_set_spl:
	bset	#4, @proc_eq_and_split_flags:24
	jsr	@fram_save_fast_lock_flags:24
	ldm.l	@er7+, er2-er5
	rts

.Lm2a_pop_stock:
	ldm.l	@er7+, er2-er5
.Lm2a_stock:
	jmp	@vfo_update_band_and_save:24
