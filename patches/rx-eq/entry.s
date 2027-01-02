; FT-891 MAIN 01-10: Native 3-Band RX Parametric EQ (patches/rx-eq).
;
; Surfaces (zero PANEL changes, zero key-bus modal slots, zero BAND/FAST chords):
;   1. Menu 19-31 RX EQ (CAT EX1931, menu-bus slot 30 @ 0x51078):
;      - Enum 0..5: OFF, VOICE, CW, DX, USR1, USR2 (default 0 = OFF).
;      - Interactive 4-row 0x40 PEQ sub-screen (MB_FLAG_SUBSCREEN):
;          Row 0: Preset selector (OFF, VOICE, CW, DX, USR1, USR2)
;          Rows 1-3: Bands 1-3 (Freq 0/100..3200 Hz, Q 0.5/1..10, Gain -20..+10 dB)
;        Live DSP auditioning on every MULTI detent; tweaking a band while on a
;        factory preset copies the curve into USR1 automatically; CLAR resets
;        active row/band; [F] backs out of field edit -> row browse -> saves
;        FRAM & returns cleanly to exact 19-31 Menu row.
;   2. [F] -> MODS -> EQ (TOOL:EQ, function-pages ext slot 9 @ 0x49e8c, code 0xab):
;      - 6-cell preset picker (OFF, VOICE, CW, DX, USR1, USR2), assignable to
;        plain A/B/C, F+A/B/C, and F+MULTI via standard Function Pages SHORTCUT.
;   3. MAIN -> DSP sync hook (0x01ef4e inside dsp_link_task, wraps dsp_sync_cmd_3d):
;      - Pushes unused 3-byte UART0 opcodes 0x27..0x2f (bands first) and 0x26
;        (enable last) via dsp_queue_push once DSP link is up, without ever
;        overflowing dsp_tx_queue_count. Mixed-flash safe against stock DSP.
;
; Volatile MAIN RAM (0xFF9A10..0xFF9A3F, 48 B):
;   +0x00 (2 B): magic 0x5251 ('RQ')
;   +0x02 (1 B): preset (0..5)
;   +0x03 (1 B): row (0..3)
;   +0x04 (1 B): field (0=browse, 1=Preset/Freq, 2=Q/BW, 3=Gain)
;   +0x05 (1 B): fp_cursor (0..5)
;   +0x06 (2 B): dirty_mask (u16: bit 0 = op 0x26 enable, bits 1..9 = ops 0x27..0x2f)
;   +0x08 (9 B): usr1[3] = {freq_u8, gain_s8, bw_u8} x 3
;   +0x11 (9 B): usr2[3] = {freq_u8, gain_s8, bw_u8} x 3
;   +0x1a (9 B): active[3] = active curve pushed to DSP & rendered
;   +0x23..+0x2f: reserved
;
; Persisted FRAM (0x6050..0x606F, 32 B):
;   +0x00 (2 B): 0x52, 0x51 ('RQ')
;   +0x02 (1 B): version 0x01
;   +0x03 (1 B): preset (0..5)
;   +0x04 (9 B): usr1[9]
;   +0x0d (9 B): usr2[9]
;   +0x16 (8 B): reserved (0)
;   +0x1e (2 B): CRC-16/CCITT-FALSE (big-endian) over bytes 0..29

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/rx_guards.inc"
	.section .text
	.align 2

	.equ RXEQ_RAM_MAGIC,  0x5251	; 'RQ'
	.equ RXEQ_FRAM_ADDR,  0x6050
	.equ RXEQ_FRAM_VER,   0x01
	.equ RXEQ_FRAM_LEN,   32
	.equ RXEQ_OP_ENABLE,  0x26
	.equ RXEQ_PRESET_MAX, 5
	.equ RXEQ_FREQ_MAX,   32	; 3200 Hz (0 = band off)
	.equ RXEQ_BW_MAX,     10	; 0 = Q 0.5, 1..10 = Q 1..10
	.equ RXEQ_GAIN_MIN,   -20
	.equ RXEQ_GAIN_MAX,   10

	.equ OFF_MAGIC,       0
	.equ OFF_PRESET,      2
	.equ OFF_ROW,         3
	.equ OFF_FIELD,       4
	.equ OFF_FP_CUR,      5
	.equ OFF_DIRTY,       6
	.equ OFF_USR1,        8
	.equ OFF_USR2,        17
	.equ OFF_ACTIVE,      26

	.global _rxeq_dsp_sync
	.global _rxeq_menu_ops
	.global _rxeq_tool
	.global rxeq_menu_desc

; ============================================================================
; CRC-16/CCITT-FALSE over 30 bytes at er3.
; Returns CRC in r0, er3 advanced to +30. Clobbers r1l, r2.
; ============================================================================
rxeq_crc30:
	mov.w	#0xffff, r0
	mov.b	#30, r2l
.Lcrc_b:
	mov.b	@er3+, r1l
	xor.b	r1l, r0h
	mov.b	#8, r2h
.Lcrc_bit:
	shll.w	r0
	bcc	.Lcrc_nx:8
	xor.w	#0x1021, r0
.Lcrc_nx:
	dec.b	r2h
	bne	.Lcrc_bit:8
	dec.b	r2l
	bne	.Lcrc_b:8
	rts

; ============================================================================
; Copy r0h bytes from @er1+ to @er2+. Preserves er3..er6.
; ============================================================================
rxeq_copy:
	mov.b	r0h, r0h
	beq	.Lcp_done:8
.Lcp_lp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lcp_lp:8
.Lcp_done:
	rts

; ============================================================================
; Sanitize 3 bands (9 bytes) at er2 in-place:
;   freq in [0, 32], gain in [-20, +10] (signed), bw in [0, 10].
; Preserves er3..er6.
; ============================================================================
rxeq_sanitize_9:
	mov.b	#3, r0h
.Lsan_lp:
	mov.b	@er2, r0l
	cmp.b	#RXEQ_FREQ_MAX, r0l
	bls	.Lsan_g:8
	mov.b	#RXEQ_FREQ_MAX, r0l
	mov.b	r0l, @er2
.Lsan_g:
	adds	#1, er2
	mov.b	@er2, r0l
	cmp.b	#RXEQ_GAIN_MAX, r0l
	ble	.Lsan_glo:8
	mov.b	#RXEQ_GAIN_MAX, r0l
	mov.b	r0l, @er2
	bra	.Lsan_bw:8
.Lsan_glo:
	cmp.b	#RXEQ_GAIN_MIN, r0l
	bge	.Lsan_bw:8
	mov.b	#RXEQ_GAIN_MIN, r0l
	mov.b	r0l, @er2
.Lsan_bw:
	adds	#1, er2
	mov.b	@er2, r0l
	cmp.b	#RXEQ_BW_MAX, r0l
	bls	.Lsan_nx:8
	mov.b	#RXEQ_BW_MAX, r0l
	mov.b	r0l, @er2
.Lsan_nx:
	adds	#1, er2
	dec.b	r0h
	bne	.Lsan_lp:8
	rts

; ============================================================================
; rxeq_apply_preset
;   Loads active[9] from current rxeq_ram[OFF_PRESET] and sets dirty_mask so
;   _rxeq_dsp_sync pushes bands 0x27..0x2f first and enable 0x26 last.
;   Preserves er4..er6. Clobbers er0..er3.
; ============================================================================
rxeq_apply_preset:
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	cmp.b	#RXEQ_PRESET_MAX, r0l
	bls	.Lap_ok:8
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
.Lap_ok:
	cmp.b	#0, r0l
	beq	.Lap_off:8
	cmp.b	#4, r0l
	beq	.Lap_u1:8
	cmp.b	#5, r0l
	beq	.Lap_u2:8
	; Factory preset 1..3 -> rxeq_factory_presets + (preset-1)*9
	dec.b	r0l
	mov.b	#9, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#rxeq_factory_presets, er0
	mov.l	er0, er1
	bra	.Lap_copy:8
.Lap_u1:
	mov.l	#rxeq_ram+OFF_USR1, er1
	bra	.Lap_copy:8
.Lap_u2:
	mov.l	#rxeq_ram+OFF_USR2, er1
.Lap_copy:
	mov.l	#rxeq_ram+OFF_ACTIVE, er2
	mov.b	#9, r0h
	bsr	rxeq_copy:16
	mov.w	#0x03ff, r0		; push all 9 band regs + enable=1
	mov.w	r0, @rxeq_ram+OFF_DIRTY:24
	rts
.Lap_off:
	; Display USR1 curves muted/bypassed or flat 0 dB when OFF, send enable=0
	mov.l	#rxeq_default_usr2, er1
	mov.l	#rxeq_ram+OFF_ACTIVE, er2
	mov.b	#9, r0h
	bsr	rxeq_copy:16
	mov.w	#0x0001, r0		; push enable=0 only
	mov.w	r0, @rxeq_ram+OFF_DIRTY:24
	rts

; ============================================================================
; rxeq_ensure_loaded
;   Cold-boot lazy loader from FRAM 0x6050..0x606F (zero FRAM writes on blank).
;   Preserves er4..er6. Clobbers er0..er3.
; ============================================================================
rxeq_ensure_loaded:
	mov.w	@rxeq_ram+OFF_MAGIC:24, r0
	cmp.w	#RXEQ_RAM_MAGIC, r0
	beq	.Lel_done:16

	sub.l	#RXEQ_FRAM_LEN, er7
	mov.w	#RXEQ_FRAM_ADDR, r1
	mov.w	#RXEQ_FRAM_LEN, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.w	@er7, r0
	cmp.w	#RXEQ_RAM_MAGIC, r0
	bne	.Lel_defaults:16
	mov.b	@(2:16, er7), r0l
	cmp.b	#RXEQ_FRAM_VER, r0l
	bne	.Lel_defaults:16
	mov.l	er7, er3
	bsr	rxeq_crc30:16
	mov.w	@er3, r1
	cmp.w	r1, r0
	bne	.Lel_defaults:16
	mov.b	@(3:16, er7), r0l
	cmp.b	#RXEQ_PRESET_MAX, r0l
	bhi	.Lel_defaults:16

	; Valid persisted FRAM record -> copy preset, usr1, usr2 and sanitize
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	mov.l	er7, er1
	add.l	#4, er1
	mov.l	#rxeq_ram+OFF_USR1, er2
	mov.b	#18, r0h
	bsr	rxeq_copy:16
	mov.l	#rxeq_ram+OFF_USR1, er2
	bsr	rxeq_sanitize_9:16
	mov.l	#rxeq_ram+OFF_USR2, er2
	bsr	rxeq_sanitize_9:16
	bra	.Lel_finish:8

.Lel_defaults:
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	mov.l	#rxeq_default_usr1, er1
	mov.l	#rxeq_ram+OFF_USR1, er2
	mov.b	#18, r0h		; usr1 (9) + usr2 (9) contiguous in rodata
	bsr	rxeq_copy:16

.Lel_finish:
	add.l	#RXEQ_FRAM_LEN, er7
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_ROW:24
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	mov.b	r0l, @rxeq_ram+OFF_FP_CUR:24
	mov.w	#RXEQ_RAM_MAGIC, r0
	mov.w	r0, @rxeq_ram+OFF_MAGIC:24
	bsr	rxeq_apply_preset:16
.Lel_done:
	rts

; ============================================================================
; rxeq_save_fram
;   Stages 32 B record with CRC-16/CCITT-FALSE on stack and writes FRAM 0x6050.
;   Preserves er4..er6. Clobbers er0..er3.
; ============================================================================
rxeq_save_fram:
	sub.l	#RXEQ_FRAM_LEN, er7
	mov.w	#RXEQ_RAM_MAGIC, r0
	mov.w	r0, @er7
	mov.b	#RXEQ_FRAM_VER, r0l
	mov.b	r0l, @(2:16, er7)
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	mov.b	r0l, @(3:16, er7)
	mov.l	#rxeq_ram+OFF_USR1, er1
	mov.l	er7, er2
	add.l	#4, er2
	mov.b	#18, r0h
	bsr	rxeq_copy:16
	; Zero reserved bytes +22..+29 (8 bytes)
	sub.b	r0l, r0l
	mov.b	#8, r0h
.Lsf_z:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsf_z:8
	mov.l	er7, er3
	bsr	rxeq_crc30:16
	mov.w	r0, @er3
	mov.w	#RXEQ_FRAM_ADDR, r1
	mov.w	#RXEQ_FRAM_LEN, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#RXEQ_FRAM_LEN, er7
	rts

; ============================================================================
; Hook: _rxeq_dsp_sync (0x01ef4e inside dsp_link_task, wraps dsp_sync_cmd_3d)
;   Runs only when boot_link_ready_flags bit 5 is set (DSP link ready).
;   Drains dirty opcodes 0x27..0x2f FIRST, then 0x26 (enable) LAST so DSP
;   always sees populated band registers before turning EQ on.
;   Preserves er4..er6.
; ============================================================================
_rxeq_dsp_sync:
	jsr	@dsp_sync_cmd_3d:24
	bsr	rxeq_ensure_loaded:16
	mov.w	@rxeq_ram+OFF_DIRTY:24, r0
	beq	.Lsync_done:16
	stm.l	er4-er5, @-er7
	mov.w	r0, r4			; r4 = dirty_mask

	; 1. Drain band opcodes 0x27..0x2f (bits 1..9 -> active[0..8])
	mov.b	#0, r5l			; idx = 0..8
	mov.w	#0x0002, e5		; e5 = 1 << (idx + 1)
.Lsync_band:
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#85, r0l
	bhs	.Lsync_save:16
	mov.w	r4, r0
	and.w	e5, r0
	beq	.Lsync_next:16

	; Fetch active[idx]: idx 1, 4, 7 are signed gain_s8; others unsigned u8
	mov.b	r5l, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(rxeq_ram+OFF_ACTIVE:32, er0), r1l
	cmp.b	#1, r5l
	beq	.Lsync_sext:8
	cmp.b	#4, r5l
	beq	.Lsync_sext:8
	cmp.b	#7, r5l
	beq	.Lsync_sext:8
	extu.w	r1
	bra	.Lsync_push:8
.Lsync_sext:
	exts.w	r1
.Lsync_push:
	mov.b	#RXEQ_OP_ENABLE+1, r0l
	add.b	r5l, r0l
	jsr	@dsp_queue_push:24
	mov.w	e5, r0
	not.w	r0
	and.w	r0, r4

.Lsync_next:
	shll.w	e5
	inc.b	r5l
	cmp.b	#9, r5l
	blo	.Lsync_band:16

	; 2. Drain enable opcode 0x26 (bit 0) only after all band bits (1..9) clear
	mov.w	r4, r0
	and.w	#0x03fe, r0
	bne	.Lsync_save:8
	btst	#0, r4l
	beq	.Lsync_save:8
	mov.b	@dsp_tx_queue_count:24, r0l
	cmp.b	#85, r0l
	bhs	.Lsync_save:8
	mov.b	@rxeq_ram+OFF_PRESET:24, r1l
	beq	.Lsync_en0:8
	mov.b	#1, r1l
.Lsync_en0:
	extu.w	r1
	mov.b	#RXEQ_OP_ENABLE, r0l
	jsr	@dsp_queue_push:24
	bclr	#0, r4l

.Lsync_save:
	mov.w	r4, @rxeq_ram+OFF_DIRTY:24
	ldm.l	@er7+, er4-er5
.Lsync_done:
	rts

; ============================================================================
; Internal helper: rxeq_ensure_user_editable
;   If preset < 4 (OFF/VOICE/CW/DX), switches to USR1 (4); for VOICE/CW/DX,
;   copies the active factory curve into usr1 first so tweaking preserves the
;   curve you were auditioning. Marks dirty_mask = 0x03ff.
;   Preserves er4..er6.
; ============================================================================
rxeq_ensure_user_editable:
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	cmp.b	#4, r0l
	bhs	.Leu_done:8
	cmp.b	#0, r0l
	beq	.Leu_set4:8
	; Copy active[9] (current factory curve) -> usr1[9]
	mov.l	#rxeq_ram+OFF_ACTIVE, er1
	mov.l	#rxeq_ram+OFF_USR1, er2
	mov.b	#9, r0h
	bsr	rxeq_copy:16
.Leu_set4:
	mov.b	#4, r0l
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	bsr	rxeq_apply_preset:16
.Leu_done:
	rts

; ============================================================================
; Internal helper: rxeq_sync_user_band
;   Copies active[9] back to the active user slot (USR1 or USR2) and sets
;   dirty_mask = 0x03ff so live DSP auditioning updates immediately.
; ============================================================================
rxeq_sync_user_band:
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	cmp.b	#4, r0l
	beq	.Lsub_u1:8
	cmp.b	#5, r0l
	bne	.Lsub_dirty:8
	mov.l	#rxeq_ram+OFF_USR2, er2
	bra	.Lsub_cp:8
.Lsub_u1:
	mov.l	#rxeq_ram+OFF_USR1, er2
.Lsub_cp:
	mov.l	#rxeq_ram+OFF_ACTIVE, er1
	mov.b	#9, r0h
	bsr	rxeq_copy:16
.Lsub_dirty:
	mov.w	#0x03ff, r0
	mov.w	r0, @rxeq_ram+OFF_DIRTY:24
	rts

; ============================================================================
; Menu Bus slot 30 (Menu 19-31 RX EQ / CAT EX1931): _rxeq_menu_ops
;   Preserves er4..er6 and er7.
; ============================================================================
_rxeq_menu_ops:
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	rxeq_ensure_loaded:16
	mov.w	@er7+, r0
	mov.l	@er7+, er3

	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:16
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:16
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:16
	cmp.b	#MB_OP_SUBSCREEN_ENTER, r0l
	beq	.Lmo_enter:16
	cmp.b	#MB_OP_SUBSCREEN_TURN, r0l
	beq	.Lmo_turn:16
	cmp.b	#MB_OP_SUBSCREEN_KEY, r0l
	beq	.Lmo_key:16
	cmp.b	#MB_OP_SUBSCREEN_RENDER, r0l
	beq	.Lmo_render:16
	rts

.Lmo_get:
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	rts

.Lmo_set:
	mov.b	r0h, r0l
	cmp.b	#RXEQ_PRESET_MAX, r0l
	bls	.Lmo_s_ok:8
	mov.b	#RXEQ_PRESET_MAX, r0l
.Lmo_s_ok:
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bsr	rxeq_apply_preset:16
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	rts

.Lmo_commit:
	bra	rxeq_save_fram:16

.Lmo_enter:
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_ROW:24
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	mov.b	#1, r0l
	rts

; ----------------------------------------------------------------------------
; MB_OP_SUBSCREEN_TURN: r0h = 0 (CW) / 1 (CCW)
; ----------------------------------------------------------------------------
.Lmo_turn:
	mov.b	@rxeq_ram+OFF_FIELD:24, r1l
	bne	.Lt_edit:16
	; Browse rows 0..3 (explicit zero check before CCW decrement!)
	mov.b	@rxeq_ram+OFF_ROW:24, r1l
	mov.b	r0h, r0h
	bne	.Lt_row_ccw:8
	cmp.b	#3, r1l
	bhs	.Lt_done:8
	inc.b	r1l
	mov.b	r1l, @rxeq_ram+OFF_ROW:24
	rts
.Lt_row_ccw:
	mov.b	r1l, r1l
	beq	.Lt_done:8
	dec.b	r1l
	mov.b	r1l, @rxeq_ram+OFF_ROW:24
.Lt_done:
	rts

.Lt_edit:
	mov.b	@rxeq_ram+OFF_ROW:24, r2l
	bne	.Lt_band:16
	; Row 0: step preset 0..5 with live DSP auditioning
	mov.b	@rxeq_ram+OFF_PRESET:24, r1l
	mov.b	r0h, r0h
	bne	.Lt_pre_ccw:8
	cmp.b	#RXEQ_PRESET_MAX, r1l
	bhs	.Lt_done:8
	inc.b	r1l
	bra	.Lt_pre_set:8
.Lt_pre_ccw:
	mov.b	r1l, r1l
	beq	.Lt_done:8
	dec.b	r1l
.Lt_pre_set:
	mov.b	r1l, @rxeq_ram+OFF_PRESET:24
	bra	rxeq_apply_preset:16

.Lt_band:
	; er2 = &rxeq_ram[OFF_ACTIVE + (row - 1) * 3]
	dec.b	r2l
	mov.b	#3, r2h
	mulxu.b	r2h, r2
	extu.l	er2
	add.l	#rxeq_ram+OFF_ACTIVE, er2
	; r1l = field (1=Freq, 2=Q/BW, 3=Gain), r0h = dir (0=CW, 1=CCW)
	cmp.b	#1, r1l
	beq	.Lt_freq:8
	cmp.b	#2, r1l
	beq	.Lt_bw:8
	; field == 3: Gain (signed s8 -20..+10 at er2+1)
	adds	#1, er2
	mov.b	@er2, r1l
	mov.b	r0h, r0h
	bne	.Lt_g_ccw:8
	cmp.b	#RXEQ_GAIN_MAX, r1l
	bge	.Lt_done:16
	inc.b	r1l
	bra	.Lt_b_wr:16
.Lt_g_ccw:
	cmp.b	#RXEQ_GAIN_MIN, r1l
	ble	.Lt_done:16
	dec.b	r1l
	bra	.Lt_b_wr:16

.Lt_freq:
	mov.b	@er2, r1l
	mov.b	r0h, r0h
	bne	.Lt_f_ccw:8
	cmp.b	#RXEQ_FREQ_MAX, r1l
	bhs	.Lt_done:16
	inc.b	r1l
	bra	.Lt_b_wr:16
.Lt_f_ccw:
	mov.b	r1l, r1l
	beq	.Lt_done:16
	dec.b	r1l
	bra	.Lt_b_wr:16

.Lt_bw:
	adds	#2, er2
	mov.b	@er2, r1l
	mov.b	r0h, r0h
	bne	.Lt_q_ccw:8
	cmp.b	#RXEQ_BW_MAX, r1l
	bhs	.Lt_done:16
	inc.b	r1l
	bra	.Lt_b_wr:8
.Lt_q_ccw:
	mov.b	r1l, r1l
	beq	.Lt_done:16
	dec.b	r1l
.Lt_b_wr:
	mov.b	r1l, @er2
	bra	rxeq_sync_user_band:16

; ----------------------------------------------------------------------------
; MB_OP_SUBSCREEN_KEY: r0h = MB_KEY_MULTI(0)/F(1)/CLAR(2)/ABORT(3)
; ----------------------------------------------------------------------------
.Lmo_key:
	cmp.b	#MB_KEY_MULTI, r0h
	beq	.Lk_multi:16
	cmp.b	#MB_KEY_F, r0h
	beq	.Lk_f:16
	cmp.b	#MB_KEY_CLAR, r0h
	beq	.Lk_clar:16
	; MB_KEY_ABORT
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bsr	rxeq_save_fram:16
	sub.b	r0l, r0l
	rts

.Lk_multi:
	mov.b	@rxeq_ram+OFF_ROW:24, r1l
	bne	.Lk_m_band:8
	; Row 0: toggle field 0 <-> 1, saving FRAM on finish
	mov.b	@rxeq_ram+OFF_FIELD:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bne	.Lk_stay:16
	bsr	rxeq_save_fram:16
	bra	.Lk_stay:16
.Lk_m_band:
	mov.b	@rxeq_ram+OFF_FIELD:24, r0l
	bne	.Lk_m_step:8
	; Entering band edit: auto-copy factory preset into USR1 if needed
	bsr	rxeq_ensure_user_editable:16
	mov.b	#1, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bra	.Lk_stay:16
.Lk_m_step:
	inc.b	r0l
	cmp.b	#4, r0l
	blo	.Lk_m_wr:8
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bsr	rxeq_save_fram:16
	bra	.Lk_stay:16
.Lk_m_wr:
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bra	.Lk_stay:16

.Lk_clar:
	mov.b	@rxeq_ram+OFF_ROW:24, r1l
	bne	.Lk_c_band:8
	; Row 0 CLAR: reset preset -> OFF
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bsr	rxeq_apply_preset:16
	bsr	rxeq_save_fram:16
	bra	.Lk_stay:16
.Lk_c_band:
	; Band CLAR: ensure user editable and reset this band to flat default
	bsr	rxeq_ensure_user_editable:16
	mov.b	@rxeq_ram+OFF_ROW:24, r1l
	dec.b	r1l
	mov.b	#3, r1h
	mulxu.b	r1h, r1
	extu.l	er1
	mov.l	er1, er2
	add.l	#rxeq_default_usr2, er1
	add.l	#rxeq_ram+OFF_ACTIVE, er2
	mov.b	#3, r0h
	bsr	rxeq_copy:16
	bsr	rxeq_sync_user_band:16
	bsr	rxeq_save_fram:16
	bra	.Lk_stay:8

.Lk_f:
	mov.b	@rxeq_ram+OFF_FIELD:24, r0l
	beq	.Lk_exit:8
	sub.b	r0l, r0l
	mov.b	r0l, @rxeq_ram+OFF_FIELD:24
	bsr	rxeq_save_fram:16
.Lk_stay:
	mov.b	#1, r0l
	rts
.Lk_exit:
	bsr	rxeq_save_fram:16
	sub.b	r0l, r0l
	rts

; ----------------------------------------------------------------------------
; MB_OP_SUBSCREEN_RENDER: er3 = panel_screen_stage_buf + 0xb7 (ODD-aligned!)
;   Byte stores ONLY into er3! Preserves er4..er6.
; ----------------------------------------------------------------------------
.Lmo_render:
	stm.l	er4-er6, @-er7
	mov.b	@rxeq_ram+OFF_ROW:24, r0l
	mov.b	@rxeq_ram+OFF_FIELD:24, r1l
	beq	.Lr_cur:8
	or.b	#0x08, r0l		; invert row when editing
.Lr_cur:
	mov.b	r0l, @er3
	sub.b	r0l, r0l
	mov.b	r0l, @(1:16, er3)

	adds	#2, er3			; er3 = row 0 base (0xff2603, stride 50)

	; --- Row 0: "RX-EQPRESET    ACTIVE CURVE   " + preset label (10 B) ---
	mov.l	#rxeq_row0_hdr, er1
	mov.l	er3, er2
	mov.b	#30, r0h
	bsr	rxeq_copy:16
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#rxeq_preset_labels, er0
	mov.l	er0, er1
	mov.l	er3, er2
	add.l	#35, er2
	mov.b	#10, r0h
	bsr	rxeq_copy:16

	; --- Rows 1..3: Bands 0..2 ---
	add.l	#50, er3
	mov.l	er3, er5		; er5 = current row dest base
	sub.b	r4l, r4l		; r4l = band 0..2
	mov.l	#rxeq_ram+OFF_ACTIVE, er6

.Lr_band_lp:
	; ID (5 B) + Group (10 B) from rxeq_band_hdrs[band * 15]
	mov.b	r4l, r0l
	mov.b	#15, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#rxeq_band_hdrs, er0
	mov.l	er0, er1
	mov.l	er5, er2
	mov.b	#15, r0h
	bsr	rxeq_copy:16

	; Title (+15..+29, 15 chars): " 300Hz Q2  -3dB" (or "OFF    Q2   0dB")
	mov.l	er5, er2
	add.l	#15, er2
	mov.b	@er6, r0l		; freq_100hz (0..32)
	bsr	rxeq_fmt_freq6:16	; writes 6 chars (" 300Hz" or "OFF   ")
	mov.b	#' ', r0l
	mov.b	r0l, @er2+
	mov.b	#'Q', r0l
	mov.b	r0l, @er2+
	mov.b	@(2:16, er6), r0l	; bw (0..10)
	bsr	rxeq_fmt_q3:16		; writes 3 chars ("0.5" or "2  " or "10 ")
	mov.b	@(1:16, er6), r0l	; gain_s8 (-20..+10)
	bsr	rxeq_fmt_gain4:16	; writes 4 chars (" -3d" -> wait, let's do 4 chars "-3dB" or "+10d" -> exact 15 chars!)

	; Value column (+35..+44, 10 chars):
	; If this row is actively being edited, show focused "F:...", "Q:...", "G:..."
	mov.l	er5, er2
	add.l	#35, er2
	mov.b	@rxeq_ram+OFF_ROW:24, r0l
	mov.b	r4l, r0h
	inc.b	r0h			; row index = band + 1
	cmp.b	r0h, r0l
	bne	.Lr_val_idle:16
	mov.b	@rxeq_ram+OFF_FIELD:24, r0l
	beq	.Lr_val_idle:16
	cmp.b	#1, r0l
	beq	.Lr_val_f:8
	cmp.b	#2, r0l
	beq	.Lr_val_q:8
	; field == 3: "G:+10dB"
	mov.b	#'G', r0l
	mov.b	r0l, @er2+
	mov.b	#':', r0l
	mov.b	r0l, @er2+
	mov.b	@(1:16, er6), r0l
	bsr	rxeq_fmt_gain5:16
	bra	.Lr_band_nx:16
.Lr_val_f:
	mov.b	#'F', r0l
	mov.b	r0l, @er2+
	mov.b	#':', r0l
	mov.b	r0l, @er2+
	mov.b	@er6, r0l
	bsr	rxeq_fmt_freq6:16
	bra	.Lr_band_nx:16
.Lr_val_q:
	mov.b	#'Q', r0l
	mov.b	r0l, @er2+
	mov.b	#':', r0l
	mov.b	r0l, @er2+
	mov.b	@(2:16, er6), r0l
	bsr	rxeq_fmt_q3:16
	bra	.Lr_band_nx:16

.Lr_val_idle:
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	bne	.Lr_vi_on:8
	mov.l	#rxeq_str_bypass, er1
	mov.b	#6, r0h
	bsr	rxeq_copy:16
	bra	.Lr_band_nx:8
.Lr_vi_on:
	mov.b	@er6, r0l
	bne	.Lr_vi_gain:8
	mov.l	#rxeq_str_off, er1
	mov.b	#3, r0h
	bsr	rxeq_copy:16
	bra	.Lr_band_nx:8
.Lr_vi_gain:
	mov.b	@(1:16, er6), r0l
	bsr	rxeq_fmt_gain5:16

.Lr_band_nx:
	add.l	#3, er6
	add.l	#50, er5
	inc.b	r4l
	cmp.b	#3, r4l
	blo	.Lr_band_lp:16

	ldm.l	@er7+, er4-er6
	rts

; ----------------------------------------------------------------------------
; Byte-only LCD formatting helpers (advance er2; preserve er4..er6)
; ----------------------------------------------------------------------------
; rxeq_fmt_freq6: r0l = freq_100hz (0..32) -> writes 6 bytes ("OFF   " or " 300Hz" / "3200Hz")
rxeq_fmt_freq6:
	mov.b	r0l, r0l
	bne	.Lff_nz:8
	mov.l	#rxeq_str_off6, er1
	mov.b	#6, r0h
	bra	rxeq_copy:16
.Lff_nz:
	; Divide r0l by 10 -> tens (0..3), ones (0..9)
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens (0..3), r0h = ones (0..9)
	mov.b	r0l, r0l
	bne	.Lff_t:8
	mov.b	#' ', r1l
	bra	.Lff_w1:8
.Lff_t:
	mov.b	r0l, r1l
	add.b	#'0', r1l
.Lff_w1:
	mov.b	r1l, @er2+
	mov.b	r0h, r1l
	add.b	#'0', r1l
	mov.b	r1l, @er2+
	mov.b	#'0', r1l
	mov.b	r1l, @er2+
	mov.b	r1l, @er2+
	mov.b	#'H', r1l
	mov.b	r1l, @er2+
	mov.b	#'z', r1l
	mov.b	r1l, @er2+
	rts

; rxeq_fmt_q3: r0l = bw (0..10) -> writes 3 bytes ("0.5", "1  ".."9  ", "10 ")
rxeq_fmt_q3:
	mov.b	r0l, r0l
	bne	.Lfq_nz:8
	mov.b	#'0', r1l
	mov.b	r1l, @er2+
	mov.b	#'.', r1l
	mov.b	r1l, @er2+
	mov.b	#'5', r1l
	mov.b	r1l, @er2+
	rts
.Lfq_nz:
	cmp.b	#10, r0l
	blo	.Lfq_1d:8
	mov.b	#'1', r1l
	mov.b	r1l, @er2+
	mov.b	#'0', r1l
	mov.b	r1l, @er2+
	mov.b	#' ', r1l
	mov.b	r1l, @er2+
	rts
.Lfq_1d:
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	#' ', r1l
	mov.b	r1l, @er2+
	mov.b	r1l, @er2+
	rts

; rxeq_fmt_gain4: r0l = signed gain (-20..+10) -> writes 4 bytes ("-20", " -3", " +0", "+10") + "d" -> wait:
; Actually title has 6 (" 300Hz") + 1 (" ") + 1 ("Q") + 3 ("2  ") = 11 bytes used, 4 bytes left in 15-char title!
; So 4 bytes = " -3d" -> even nicer: " -3 " or "+10 " (3-char signed dB + ' ' or "dB" in value)!
; Wait: 6 + 1 + 1 + 3 + 4 = 15: write " " + 3-char signed dB ("-20", " -3", "  0", " +3", "+10")!
rxeq_fmt_gain4:
	mov.b	#' ', r1l
	mov.b	r1l, @er2+
	bra	rxeq_fmt_s3:8

; rxeq_fmt_gain5: r0l = signed gain (-20..+10) -> writes 5 bytes (3-char signed + "dB")
rxeq_fmt_gain5:
	bsr	rxeq_fmt_s3:8
	mov.b	#'d', r1l
	mov.b	r1l, @er2+
	mov.b	#'B', r1l
	mov.b	r1l, @er2+
	rts

; rxeq_fmt_s3: r0l = signed (-20..+10) -> writes 3 bytes ("-20", " -3", "  0", " +3", "+10")
rxeq_fmt_s3:
	mov.b	r0l, r0l
	beq	.Ls3_zero:8
	bpl	.Ls3_pos:8
	neg.b	r0l
	mov.b	#'-', r1h
	bra	.Ls3_abs:8
.Ls3_pos:
	mov.b	#'+', r1h
.Ls3_abs:
	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens, r0h = ones
	mov.b	r0l, r0l
	bne	.Ls3_2d:8
	mov.b	#' ', r1l
	mov.b	r1l, @er2+
	mov.b	r1h, @er2+
	mov.b	r0h, r1l
	add.b	#'0', r1l
	mov.b	r1l, @er2+
	rts
.Ls3_2d:
	mov.b	r1h, @er2+
	mov.b	r0l, r1l
	add.b	#'0', r1l
	mov.b	r1l, @er2+
	mov.b	r0h, r1l
	add.b	#'0', r1l
	mov.b	r1l, @er2+
	rts
.Ls3_zero:
	mov.b	#' ', r1l
	mov.b	r1l, @er2+
	mov.b	r1l, @er2+
	mov.b	#'0', r1l
	mov.b	r1l, @er2+
	rts

; ============================================================================
; RX guard for Function Pages TOOL:EQ invocation (zero sticky bits!)
; ============================================================================
rxeq_rx_ready:
	RX_GUARD_CALL_PRESERVE_ER23 rxeq_rx_guards, rxeq_rx_guard_walk
	rts

; ============================================================================
; Function Pages extended slot 9 (0x49e8c, TOOL:EQ, code 0xab): _rxeq_tool
;   Preserves er4..er6 and er7.
; ============================================================================
_rxeq_tool:
	cmp.b	#0, r0l
	beq	.Lfp_label:8
	cmp.b	#1, r0l
	beq	.Lfp_open:8
	cmp.b	#8, r0l
	beq	.Lfp_open:8
	cmp.b	#2, r0l
	beq	.Lfp_page:16
	cmp.b	#3, r0l
	beq	.Lfp_turn:16
	cmp.b	#4, r0l
	beq	.Lfp_apply:16
	cmp.b	#5, r0l
	beq	.Lfp_apply:16
	sub.w	r0, r0
	rts

.Lfp_label:
	mov.l	er1, er2
	mov.l	#rxeq_tool_name, er1
	mov.b	#6, r0h
	bra	rxeq_copy:16

.Lfp_open:
	bsr	rxeq_rx_ready:16
	beq	.Lfp_busy:8
	bsr	rxeq_ensure_loaded:16
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	mov.b	r0l, @rxeq_ram+OFF_FP_CUR:24
	jsr	@beep_key_click:24
	mov.w	#0x5047, r0		; 'PG' -> open 6-cell child preset picker
	rts
.Lfp_busy:
	sub.w	r0, r0
	rts

.Lfp_turn:
	mov.b	@rxeq_ram+OFF_FP_CUR:24, r1l
	btst	#2, r0h
	beq	.Lfp_fwd:8
	mov.b	r1l, r1l
	bne	.Lfp_dec:8
	mov.b	#RXEQ_PRESET_MAX, r1l
	bra	.Lfp_wr:8
.Lfp_dec:
	dec.b	r1l
	bra	.Lfp_wr:8
.Lfp_fwd:
	inc.b	r1l
	cmp.b	#RXEQ_PRESET_MAX+1, r1l
	blo	.Lfp_wr:8
	sub.b	r1l, r1l
.Lfp_wr:
	mov.b	r1l, @rxeq_ram+OFF_FP_CUR:24
	jmp	@beep_key_click:24

.Lfp_apply:
	bsr	rxeq_rx_ready:16
	beq	.Lfp_ap_done:8
	bsr	rxeq_ensure_loaded:16
	mov.b	@rxeq_ram+OFF_FP_CUR:24, r0l
	cmp.b	#RXEQ_PRESET_MAX, r0l
	bls	.Lfp_ap_ok:8
	sub.b	r0l, r0l
.Lfp_ap_ok:
	mov.b	r0l, @rxeq_ram+OFF_PRESET:24
	bsr	rxeq_apply_preset:16
	bsr	rxeq_save_fram:16
	jmp	@beep_long_hold_confirm:24
.Lfp_ap_done:
	rts

; DRAW_PAGE: fill all 109 bytes at er1 (layout 2 = 6 wide 5-char cells,
;   row 1 at wire slots 0..2, 12-byte gap for unused slots 3..4, row 2 at slots 5..7).
.Lfp_page:
	mov.l	er1, er3		; er3 = grid base
	mov.l	er1, er2
	mov.l	#rxeq_fp_template, er1
	mov.b	#67, r0h
	bsr	rxeq_copy:16
	; Zero remaining 42 bytes (+67..+108)
	sub.b	r0l, r0l
	mov.b	#42, r0h
.Lfp_clr:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lfp_clr:8
	; Cursor byte (+0)
	mov.b	@rxeq_ram+OFF_FP_CUR:24, r0l
	mov.b	r0l, @er3
	; Active preset name into title +10..+14 ("RX EQ: VOICE    ")
	mov.b	@rxeq_ram+OFF_PRESET:24, r0l
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#rxeq_preset_labels, er0
	mov.l	er0, er1
	mov.l	er3, er2
	add.l	#10, er2
	mov.b	#5, r0h
	bra	rxeq_copy:16

	RX_GUARD_DEFINE_WALKER rxeq_rx_guard_walk

; ============================================================================
; Read-only tables (.rodata so verify-patches skips disassembly)
; ============================================================================
	.section .rodata
	.align 2
	MENU_BUS_DESC rxeq_menu_desc, MB_KIND_ENUM | MB_FLAG_SUBSCREEN, 0, 0, 5, 1, rxeq_preset_labels, _rxeq_menu_ops, "RX EQ          "
	.align 2

rxeq_rx_guards:
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARDS_TX_IDLE
	RX_GUARD_END
	.align 2

; 6 x 10-byte Menu Bus enum labels (indices 0..5)
rxeq_preset_labels:
	.ascii	"OFF       "
	.ascii	"VOICE     "
	.ascii	"CW        "
	.ascii	"DX        "
	.ascii	"USR1      "
	.ascii	"USR2      "

; Factory curves (3 presets x 3 bands x {freq_100hz, gain_s8, bw_u8}):
;   1 = VOICE: 300Hz Q2 -3dB, 1400Hz Q2 +3dB, 2600Hz Q2 -3dB
;   2 = CW:    300Hz Q1 -6dB,  700Hz Q4 +4dB, 1800Hz Q1 -6dB
;   3 = DX:    300Hz Q2 -8dB, 1200Hz Q2 +2dB, 2200Hz Q2 +6dB
rxeq_factory_presets:
	.byte	3, -3, 2,   14,  3, 2,   26, -3, 2
	.byte	3, -6, 1,    7,  4, 4,   18, -6, 1
	.byte	3, -8, 2,   12,  2, 2,   22,  6, 2

; Default user curves on blank FRAM (18 contiguous bytes = usr1 + usr2):
;   USR1: 300Hz Q2 0dB, 1000Hz Q2 +3dB, 2400Hz Q2 +2dB
;   USR2: 300Hz Q2 0dB, 1200Hz Q2  0dB, 2400Hz Q2  0dB (also band CLAR reset)
rxeq_default_usr1:
	.byte	3,  0, 2,   10,  3, 2,   24,  2, 2
rxeq_default_usr2:
	.byte	3,  0, 2,   12,  0, 2,   24,  0, 2

rxeq_row0_hdr:
	.ascii	"RX-EQPRESET    ACTIVE CURVE   "
rxeq_band_hdrs:
	.ascii	"BND-1LOW       "
	.ascii	"BND-2MID       "
	.ascii	"BND-3HIGH      "
rxeq_str_bypass:
	.ascii	"BYPASS"
rxeq_str_off6:
rxeq_str_off:
	.ascii	"OFF   "

rxeq_tool_name:
	.byte	2
	.ascii	"EQ   "

; Function Pages child picker template (67 bytes: 3 hdr + 16 title +
;   row 1 slots 0..2 [18 B] + unused wire slots 3..4 [12 B zeros] + row 2 slots 5..7 [18 B])
rxeq_fp_template:
	.byte	0, 2, 0
	.ascii	"RX EQ:          "
	.byte	3
	.ascii	"OFF  "
	.byte	5
	.ascii	"VOICE"
	.byte	2
	.ascii	"CW   "
	.space	12
	.byte	2
	.ascii	"DX   "
	.byte	4
	.ascii	"USR1 "
	.byte	4
	.ascii	"USR2 "
