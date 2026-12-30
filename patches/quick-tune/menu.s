; Menu 19-11/12. The live cache and the TX Bus request are separate:
; setting a preference (even via CAT during a tune) never changes the lock.
	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.global qt_settings, qt_power_desc, qt_time_desc
	.equ CACHE_MAGIC, 0x514d
	.equ RECORD, 0x5b78
	.equ VERSION, 0xa7
	.equ LEGACY_VERSION, 0xa6
	.equ LEGACY_LAST_TIME, 6
	.equ DEFAULT_TIME, 8
	.equ LAST_TIME, 8

; Integrity byte covers both nibbles uniquely for all legal pairs.
; r0h = watts, r0l = preset, result in r1l.
.Lcheck:
	mov.b r0h, r1l
	shll.b #2, r1l
	shll.b #2, r1l
	or.b r0l, r1l
	not.b r1l
	rts

.Lload:
	mov.w @qt_cfg:24, r0
	cmp.w #CACHE_MAGIC, r0
	beq .Lloaded
	sub.l #4, er7
	mov.w #RECORD, r1
	mov.w #4, r2
	mov.l er7, er3
	jsr @fram_read_block:24
	mov.b @er7, r1h
	mov.b #LAST_TIME, r2l
	cmp.b #VERSION, r1h
	beq .Lvalidate
	cmp.b #LEGACY_VERSION, r1h
	bne .Ldefault
	mov.b #LEGACY_LAST_TIME, r2l
.Lvalidate:
	mov.b @(1:16, er7), r0h
	mov.b @(2:16, er7), r0l
	cmp.b #5, r0h
	blo .Ldefault
	cmp.b #10, r0h
	bhi .Ldefault
	cmp.b r2l, r0l
	bhi .Ldefault
	bsr .Lcheck:16
	mov.b @(3:16, er7), r2h
	cmp.b r1l, r2h
	bne .Ldefault
	cmp.b #LEGACY_VERSION, r1h
	bne .Lstore
	cmp.b #LEGACY_LAST_TIME, r0l
	bne .Lstore
	mov.b #DEFAULT_TIME, r0l
	bra .Lstore
.Ldefault:
	mov.w #0x0500+DEFAULT_TIME, r0
.Lstore:
	adds #4, er7
	mov.w r0, @qt_cfg+2:24
	mov.w #CACHE_MAGIC, r0
	mov.w r0, @qt_cfg:24
.Lloaded:
	rts

.Lsave:
	sub.l #4, er7
	mov.b #VERSION, r0l
	mov.b r0l, @er7
	mov.w @qt_cfg+2:24, r0
	mov.b r0h, @(1:16, er7)
	mov.b r0l, @(2:16, er7)
	bsr .Lcheck:16
	mov.b r1l, @(3:16, er7)
	mov.w #RECORD, r1
	mov.w #4, r2
	mov.l er7, er3
	jsr @fram_write_block:24
	adds #4, er7
	rts

; Return R1H = cap in watts, R1L = seconds for the guarded start.
qt_settings:
	bsr .Lload:16
	mov.w @qt_cfg+2:24, r1
	cmp.b #LAST_TIME, r1l
	bhi .Linvalid
	sub.l er2, er2
	mov.b r1l, r2l
	add.l #qt_seconds, er2
	mov.b @er2, r1l
	rts
.Linvalid:
	sub.w r1, r1
	rts

qt_power_ops:
	mov.l #qt_cfg+2, er1
	bra .Lops
qt_time_ops:
	mov.l #qt_cfg+3, er1
.Lops:
	mov.l er1, @-er7
	mov.w r0, @-er7
	bsr .Lload:16
	mov.w @er7+, r0
	cmp.b #MB_OP_COMMIT, r0l
	bne .Ledit
	bsr .Lsave:16
	mov.l @er7+, er1
	bra .Lget
.Ledit:
	mov.l @er7+, er1
	cmp.b #MB_OP_SET, r0l
	bne .Lget
	; Menu Bus validates both panel and CAT edits against the descriptors.
	mov.b r0h, @er1
.Lget:
	mov.b @er1, r0l
	rts

	.section .rodata
	MENU_BUS_DESC qt_power_desc, MB_KIND_INT, 5, 5, 10, 1, 0, qt_power_ops, "QTUNE PWR (W)  "
	MENU_BUS_DESC qt_time_desc, MB_KIND_ENUM, DEFAULT_TIME, 0, LAST_TIME, 1, qt_labels, qt_time_ops, "QTUNE TIME     "
qt_labels:
	.ascii "2s        3s        5s        10s       15s       20s       25s       30s       AUTO      "
qt_seconds:
	.byte 2, 3, 5, 10, 15, 20, 25, 30, 30, 0  ; AUTO has a 30 s limit; pad to even size
