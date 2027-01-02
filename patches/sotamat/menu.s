; Cold-boot init, FRAM persistence (0x6020..0x6047, 40 B v1), and Menu Bus 19-27..19-30.
; Delegates checksum calculation & shared UTC init to patches/beacon-bus.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "include/menu_bus.inc"
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global smat_ensure_init
	.global smat_save_fram
	.global smat_pwr_desc
	.global smat_rpts_desc
	.global smat_freq_desc
	.global smat_tune_desc

smat_ensure_init:
	jsr	@bb_ensure_init:24
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r0
	cmp.w	#SMAT_RAM_MAGIC, r0
	beq	.Lei_done:16

	mov.l	#smat_ram, er2
	mov.b	#SMAT_OFF_RAM_SIZE, r0h
	sub.b	r0l, r0l
.Lei_zero:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lei_zero:8

	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	mov.b	#15, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_OFF_IDX:24

	sub.l	#40, er7
	mov.w	#SMAT_FRAM_ADDR, r1
	mov.w	#SMAT_FRAM_SIZE, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@(0:16, er7), r0l
	cmp.b	#SMAT_FRAM_MAGIC_HI, r0l
	bne	.Lei_defaults:16
	mov.b	@(1:16, er7), r0l
	cmp.b	#SMAT_FRAM_MAGIC_LO, r0l
	bne	.Lei_defaults:16
	mov.b	@(2:16, er7), r0l
	cmp.b	#SMAT_FRAM_VER, r0l
	bne	.Lei_defaults:16

	mov.l	er7, er3
	mov.b	#38, r0l
	mov.w	#SMAT_FRAM_SEED, r1
	jsr	@bb_fram_cksum:24
	mov.w	@(38:16, er7), r1
	cmp.w	r1, r0
	bne	.Lei_defaults:16

	mov.b	@(3:16, er7), r0l
	cmp.b	#1, r0l
	bhi	.Lei_defaults:16
	mov.b	@(4:16, er7), r0l
	cmp.b	#3, r0l
	bhi	.Lei_defaults:16
	mov.b	@(5:16, er7), r0l
	cmp.b	#4, r0l
	bhi	.Lei_defaults:16
	mov.b	@(6:16, er7), r0l
	cmp.b	#4, r0l
	bhi	.Lei_defaults:16
	mov.b	@(7:16, er7), r0l
	cmp.b	#1, r0l
	bhi	.Lei_defaults:16

	mov.b	@(3:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_PWR:24
	mov.b	@(4:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_RPTS:24
	mov.b	@(5:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_FREQ:24
	mov.b	@(6:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_TUNE:24
	mov.b	@(7:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CALL_VALID:24
	mov.b	@(8:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CALL_LEN:24
	mov.b	@(9:16, er7), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SUF_LEN:24

	mov.l	er7, er0
	add.l	#10, er0
	mov.l	#smat_ram+SMAT_OFF_CALL, er3
	mov.b	#26, r2l
	jsr	@bb_disp_copy:24
	bra	.Lei_finish:8

.Lei_defaults:
	mov.l	#smat_ram+SMAT_OFF_CALL, er3
	mov.b	#26, r2l
	jsr	@bb_disp_spaces:24

.Lei_finish:
	add.l	#40, er7
	mov.w	#SMAT_RAM_MAGIC, r0
	mov.w	r0, @smat_ram+SMAT_OFF_MAGIC:24
.Lei_done:
	rts

smat_save_fram:
	sub.l	#40, er7
	mov.b	#SMAT_FRAM_MAGIC_HI, r0l
	mov.b	r0l, @(0:16, er7)
	mov.b	#SMAT_FRAM_MAGIC_LO, r0l
	mov.b	r0l, @(1:16, er7)
	mov.b	#SMAT_FRAM_VER, r0l
	mov.b	r0l, @(2:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	mov.b	r0l, @(3:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	mov.b	r0l, @(4:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	mov.b	r0l, @(5:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	mov.b	r0l, @(6:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	mov.b	r0l, @(7:16, er7)
	mov.b	@smat_ram+SMAT_OFF_CALL_LEN:24, r0l
	mov.b	r0l, @(8:16, er7)
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	mov.b	r0l, @(9:16, er7)

	mov.l	#smat_ram+SMAT_OFF_CALL, er0
	mov.l	er7, er3
	add.l	#10, er3
	mov.b	#26, r2l
	jsr	@bb_disp_copy:24

	sub.w	r0, r0
	mov.w	r0, @(36:16, er7)
	mov.l	er7, er3
	mov.b	#38, r0l
	mov.w	#SMAT_FRAM_SEED, r1
	jsr	@bb_fram_cksum:24
	mov.w	r0, @(38:16, er7)

	mov.w	#SMAT_FRAM_ADDR, r1
	mov.w	#SMAT_FRAM_SIZE, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#40, er7
	rts

smat_pwr_ops:
	mov.l	#smat_ram+SMAT_OFF_CFG_PWR, er1
	bra	.Lm_common:8
smat_rpts_ops:
	mov.l	#smat_ram+SMAT_OFF_CFG_RPTS, er1
	bra	.Lm_common:8
smat_freq_ops:
	mov.l	#smat_ram+SMAT_OFF_CFG_FREQ, er1
	bra	.Lm_common:8
smat_tune_ops:
	mov.l	#smat_ram+SMAT_OFF_CFG_TUNE, er1
.Lm_common:
	mov.l	er1, @-er7
	mov.w	r0, @-er7
	bsr	smat_ensure_init:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lm_edit:8
	bsr	smat_save_fram:16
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

	.section .rodata
	.align 2
	MENU_BUS_DESC smat_pwr_desc,  MB_KIND_ENUM, 0, 0, 1, 1, smat_pwr_labels,  smat_pwr_ops,  "SMAT PWR       "
	MENU_BUS_DESC smat_rpts_desc, MB_KIND_ENUM, 0, 0, 3, 1, smat_rpts_labels, smat_rpts_ops, "SMAT RPTS      "
	MENU_BUS_DESC smat_freq_desc, MB_KIND_ENUM, 0, 0, 4, 1, smat_freq_labels, smat_freq_ops, "SMAT FREQ      "
	MENU_BUS_DESC smat_tune_desc, MB_KIND_ENUM, 0, 0, 4, 1, smat_tune_labels, smat_tune_ops, "SMAT TUNE      "

smat_pwr_labels:
	.ascii	"5W        10W       "
smat_rpts_labels:
	.ascii	"3 BURSTS  2 BURSTS  4 BURSTS  1 BURST   "
smat_freq_labels:
	.ascii	"RANDOM    1000Hz    1500Hz    2000Hz    2500Hz    "
smat_tune_labels:
	.ascii	"OFF       FC-50     ATU 5W    ATU 8W    ATU 10W   "
