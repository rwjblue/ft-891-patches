; Cold-boot init, FRAM persistence (0x6000..0x6019, v3), and Menu Bus 19-20..19-26.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "include/menu_bus.inc"
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global wspr_ensure_init
	.global wspr_save_fram
	.global wspr_pwr_desc
	.global wspr_duty_desc
	.global wspr_freq_desc
	.global wspr_id_desc
	.global wspr_bands_desc
	.global wspr_hop_desc
	.global wspr_tune_desc

; ---------------------------------------------------------------------------
; 16-bit checksum over 24 bytes at er3 -> r0. Clobbers er0, er1, er2, r3l.
; ---------------------------------------------------------------------------
.Lfram_cksum:
	mov.w	#0xa55a, r0
	mov.l	er3, er2
	mov.b	#24, r3l
.Lfc_loop:
	sub.w	r1, r1
	mov.b	@er2+, r1l
	add.w	r1, r0
	rotl.w	r0
	dec.b	r3l
	bne	.Lfc_loop:8
	not.w	r0
	rts

; ---------------------------------------------------------------------------
; wspr_ensure_init
;   Initializes volatile RAM (192 B) and lazy-loads 26-byte FRAM record once per boot.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_ensure_init:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r0
	cmp.w	#WSPR_RAM_MAGIC, r0
	beq	.Lei_done:16

	; Zero entire 192 B volatile block first
	mov.l	#wspr_ram, er2
	mov.b	#WSPR_OFF_RAM_SIZE, r0h
	sub.b	r0l, r0l
.Lei_zero:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lei_zero:8

	; Initialize non-zero runtime defaults
	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_PREV_TICK:24
	mov.w	#0xace1, r1
	xor.b	r0l, r1l
	bne	.Lei_lfsr_ok:8
	mov.w	#0xace1, r1
.Lei_lfsr_ok:
	mov.w	r1, @wspr_ram+WSPR_OFF_LFSR:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CUR_TONE:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_LAST_SWR:24

	; Read 26-byte FRAM record into stack buffer (28 B aligned)
	sub.l	#28, er7
	mov.w	#WSPR_FRAM_ADDR, r1
	mov.w	#WSPR_FRAM_SIZE, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@(0:16, er7), r0l
	cmp.b	#WSPR_FRAM_MAGIC, r0l
	bne	.Lei_defaults:16
	mov.b	@(1:16, er7), r0l
	cmp.b	#WSPR_FRAM_VER, r0l
	bne	.Lei_defaults:16

	mov.l	er7, er3
	bsr	.Lfram_cksum:16
	mov.w	@(24:16, er7), r1
	cmp.w	r1, r0
	bne	.Lei_defaults:16

	; Validate ranges before accepting
	mov.b	@(12:16, er7), r0l	; pwr (0..1)
	cmp.b	#1, r0l
	bhi	.Lei_defaults:16
	mov.b	@(13:16, er7), r0l	; duty (0..5)
	cmp.b	#5, r0l
	bhi	.Lei_defaults:16
	mov.b	@(14:16, er7), r0l	; freq_off (0..9)
	cmp.b	#9, r0l
	bhi	.Lei_defaults:16
	mov.b	@(15:16, er7), r0l	; id_src (0..2)
	cmp.b	#2, r0l
	bhi	.Lei_defaults:16
	mov.b	@(16:16, er7), r0l	; call_valid (0..1)
	cmp.b	#1, r0l
	bhi	.Lei_defaults:16
	mov.b	@(18:16, er7), r0l	; bands preset (0..7)
	cmp.b	#7, r0l
	bhi	.Lei_defaults:16
	mov.b	@(19:16, er7), r0l	; hop mode (0..3)
	cmp.b	#3, r0l
	bhi	.Lei_defaults:16
	mov.w	@(20:16, er7), r0	; custom 11-bit mask (0x001..0x7ff)
	beq	.Lei_defaults:16
	cmp.w	#0x07ff, r0
	bhi	.Lei_defaults:16
	mov.b	@(22:16, er7), r0l	; tune mode (0..4)
	cmp.b	#4, r0l
	bhi	.Lei_defaults:16

	; Copy persisted config into RAM cache
	mov.b	@(12:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_PWR:24
	mov.b	@(13:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_DUTY:24
	mov.b	@(14:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_FREQ:24
	mov.b	@(15:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
	mov.b	@(16:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.b	@(17:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	@(18:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	mov.b	@(19:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_HOP:24
	mov.w	@(20:16, er7), r0
	mov.w	r0, @wspr_ram+WSPR_OFF_CFG_MASK:24
	mov.b	@(22:16, er7), r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_TUNE:24

	mov.l	er7, er2
	adds	#2, er2			; call[6] + grid[4] = 10 B
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#10, r0h
.Lei_cp_id:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lei_cp_id:8
	bra	.Lei_finish:8

.Lei_defaults:
	; Factory defaults: 5W (0), 25% duty (1), CENTER (4), AUTO ID (0),
	; CURRENT band (0), SEQ STOP hop (0), TUNE OFF (0), mask 0x02A8 (40/20/15/10m)
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_PWR:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_HOP:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_TUNE:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_DUTY:24
	mov.b	#4, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_FREQ:24
	mov.w	#WSPR_DEFAULT_MASK, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_CFG_MASK:24

.Lei_finish:
	add.l	#28, er7
	mov.w	#WSPR_RAM_MAGIC, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_MAGIC:24
.Lei_done:
	rts

; ---------------------------------------------------------------------------
; wspr_save_fram
;   Persists current RAM config + callsign/grid + band mask + tune to FRAM 0x6000..0x6019.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_save_fram:
	sub.l	#28, er7
	mov.b	#WSPR_FRAM_MAGIC, r0l
	mov.b	r0l, @(0:16, er7)
	mov.b	#WSPR_FRAM_VER, r0l
	mov.b	r0l, @(1:16, er7)

	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
	mov.l	er7, er3
	adds	#2, er3
	mov.b	#10, r0h
.Lsf_cp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsf_cp:8

	mov.b	@wspr_ram+WSPR_OFF_CFG_PWR:24, r0l
	mov.b	r0l, @(12:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r0l
	mov.b	r0l, @(13:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_FREQ:24, r0l
	mov.b	r0l, @(14:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	mov.b	r0l, @(15:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	mov.b	r0l, @(16:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	mov.b	r0l, @(17:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	mov.b	r0l, @(18:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r0l
	mov.b	r0l, @(19:16, er7)
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r0
	mov.w	r0, @(20:16, er7)
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r0l
	mov.b	r0l, @(22:16, er7)
	sub.b	r0l, r0l
	mov.b	r0l, @(23:16, er7)

	mov.l	er7, er3
	bsr	.Lfram_cksum:16
	mov.w	r0, @(24:16, er7)

	mov.w	#WSPR_FRAM_ADDR, r1
	mov.w	#WSPR_FRAM_SIZE, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#28, er7
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callbacks (19-20..19-26). Preserve er4-er6 and SP.
; ---------------------------------------------------------------------------
wspr_pwr_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_PWR, er1
	bra	.Lm_common:8
wspr_duty_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_DUTY, er1
	bra	.Lm_common:8
wspr_freq_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_FREQ, er1
	bra	.Lm_common:8
wspr_id_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_IDSRC, er1
	bra	.Lm_common:8
wspr_bands_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_BANDS, er1
	bra	.Lm_common:8
wspr_hop_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_HOP, er1
	bra	.Lm_common:8
wspr_tune_ops:
	mov.l	#wspr_ram+WSPR_OFF_CFG_TUNE, er1
.Lm_common:
	mov.l	er1, @-er7
	mov.w	r0, @-er7
	bsr	wspr_ensure_init:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lm_edit:8
	bsr	wspr_save_fram:16
	mov.l	@er7+, er1
	bra	.Lm_get:8
.Lm_edit:
	mov.l	@er7+, er1
	cmp.b	#MB_OP_SET, r0l
	bne	.Lm_get:8
	mov.b	r0h, @er1
.Lm_get:
	mov.b	@er1, r0l
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptors & 10-byte space-padded option label tables (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC wspr_pwr_desc,   MB_KIND_ENUM, 0, 0, 1, 1, wspr_pwr_labels,   wspr_pwr_ops,   "WSPR PWR       "
	MENU_BUS_DESC wspr_duty_desc,  MB_KIND_ENUM, 1, 0, 5, 1, wspr_duty_labels,  wspr_duty_ops,  "WSPR DUTY      "
	MENU_BUS_DESC wspr_freq_desc,  MB_KIND_ENUM, 4, 0, 9, 1, wspr_freq_labels,  wspr_freq_ops,  "WSPR FREQ      "
	MENU_BUS_DESC wspr_id_desc,    MB_KIND_ENUM, 0, 0, 2, 1, wspr_id_labels,    wspr_id_ops,    "WSPR ID        "
	MENU_BUS_DESC wspr_bands_desc, MB_KIND_ENUM, 0, 0, 7, 1, wspr_bands_labels, wspr_bands_ops, "WSPR BANDS     "
	MENU_BUS_DESC wspr_hop_desc,   MB_KIND_ENUM, 0, 0, 3, 1, wspr_hop_labels,   wspr_hop_ops,   "WSPR HOP       "
	MENU_BUS_DESC wspr_tune_desc,  MB_KIND_ENUM, 0, 0, 4, 1, wspr_tune_labels,  wspr_tune_ops,  "WSPR TUNE      "

wspr_pwr_labels:
	.ascii	"5W 37dBm  10W 40dBm "
wspr_duty_labels:
	.ascii	"20%       25%       33%       50%       100%      10%       "
wspr_freq_labels:
	.ascii	"-80Hz     -60Hz     -40Hz     -20Hz     CENTER    +20Hz     +40Hz     +60Hz     +80Hz     RANDOM    "
wspr_id_labels:
	.ascii	"AUTO      FRAM ONLY CW CH5    "
wspr_bands_labels:
	.ascii	"CURRENT   40-10 EFHW40-10 ALL 80-10 EFHW80-10 ALL DAY HF    NIGHT HF  CUSTOM    "
wspr_hop_labels:
	.ascii	"SEQ STOP  RAND STOP SEQ SKIP  RAND SKIP "
wspr_tune_labels:
	.ascii	"OFF       FC-50     ATU 5W    ATU 8W    ATU 10W   "
