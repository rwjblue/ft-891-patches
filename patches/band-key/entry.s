; FT-891 MAIN 01-10: Runtime-Selectable [BAND] Key (patches/band-key).
;
; Menu 19-05 BAND KEY (CAT EX1905):
;   0 = PICKER  Stock BAND SELECT popup (enhanced if mode-select is installed)
;   1 = UP-DN   (default) Tap [BAND] = Band Up, [FAST]+[BAND] = Band Down
;               (repeatable while [FAST] held, either press/release order),
;               hold [BAND] = MODE SELECT, tap [FAST] alone = FAST toggle.
;
; Hooks key_dispatch_hook entry at 0x00ce82 (replacing jsr 0xd014; jsr 0xd0bc);
; declares conflicts = ["bandupdown"].

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global _bk_hook, _bk_menu_ops, bk_menu_desc

	.equ BK_RAM_MAGIC, 0x424b      ; 'BK'
	.equ BK_FRAM_ADDR, 0x5b6a
	.equ BK_FRAM_MAGIC, 0xa8
	.equ BK_DEFAULT_MODE, 1        ; UP-DN

; Load persisted mode (0=PICKER, 1=UP-DN) into bk_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
bk_ensure_loaded:
	mov.w	@bk_cfg:24, r0
	cmp.w	#BK_RAM_MAGIC, r0
	beq	.Lel_done:8
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.w	#BK_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#BK_FRAM_MAGIC, r0l
	bne	.Lel_def:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_def:
	mov.b	#BK_DEFAULT_MODE, r0l
.Lel_store:
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.b	r0l, @bk_cfg+2:24
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
	mov.w	#BK_RAM_MAGIC, r0
	mov.w	r0, @bk_cfg:24
.Lel_done:
	rts

bk_save_fram:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.b	#BK_FRAM_MAGIC, r0l
	mov.b	r0l, @er7
	mov.b	@bk_cfg+2:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.w	#BK_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

_bk_hook:
	jsr	@key_debounce:24	; stock debounce & edge scan, once
	jsr	@key_edge_scan:24
	bsr	bk_ensure_loaded:16
	mov.b	@bk_cfg+2:24, r0l
	bne	.Lupdn:16
	; Mode 0 = PICKER: run stock key dispatch (BAND SELECT / MODE SELECT)
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
	jmp	@key_dispatch_body:24

.Lupdn:
	mov.b	@key_matrix:24, r0l
	and.b	#0x18, r0l		; bit 3 = BAND, bit 4 = FAST
	mov.l	#bk_phase, er3
	mov.b	@er3, r1l
	cmp.b	#2, r1l
	beq	.Lpending:16
	cmp.b	#0, r1l
	bne	.Lfast:8

	; Leave other active keys (including [F] Shift) to stock/key-bus dispatcher.
	mov.w	@key_dispatch_state:24, r2
	cmp.b	#0, r2h
	beq	.Lidle:8
	cmp.w	#0x010b, r2		; state=1 (single key), key=0x0b (BAND)
	bne	.Lstock:8
	mov.b	@key_hold_timer:24, r2l
	beq	.Lstock:8		; hold already expired -> MODE SELECT
	mov.b	@key_event_flags:24, r2l
	btst	#0, r2l
	bne	.Lstock:8		; respect press suppression / popup confirm
	cmp.b	#0x18, r0l
	beq	.Lconsume:8
	btst	#2, r2l			; all keys released?
	beq	.Lstock:8
.Lconsume:
	bset	#0, @key_event_flags:24	; skip BAND SELECT, keep stock teardown
	cmp.b	#0x18, r0l
	beq	.Lchord:8
	jsr	@tx_ready_gate:24
	bne	.Lstock:8
	bclr	#2, @band_step_flags:24	; UP
	bra	.Lstep:8
.Lstock:
	mov.b	@bk_phase:24, r0l
	bne	.Lwait:8		; FAST still held after DOWN
	jmp	@key_dispatch_body:24

.Lidle:
	btst	#4, r0l
	beq	.Lstock:8
	mov.b	#1, r1l
.Lfast:
	btst	#4, r0l
	beq	.Lfast_up:8
	btst	#3, r0l
	beq	.Lsave:8
.Lchord:
	mov.b	#2, r1l
.Lsave:
	mov.b	r1l, @er3
.Lwait:
	rts
.Lfast_up:
	sub.b	r2l, r2l
	mov.b	r2l, @er3
	cmp.b	#1, r1l
	bne	.Lstock:8
	jsr	@fast_toggle:24
	bra	.Lstock:8

.Lpending:
	btst	#3, r0l
	bne	.Lwait:8		; wait for BAND release even if FAST released first
	mov.b	r0l, @er3		; 0 or 0x10 (spent FAST: repeatable DOWN, no toggle)
	jsr	@tx_ready_gate:24
	bne	.Lstock:8
	bset	#2, @band_step_flags:24	; DOWN
.Lstep:
	mov.b	#1, r0l
	jsr	@band_step_worker:24
	bra	.Lstock:8

_bk_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	bk_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8
	bsr	bk_save_fram:16
	bra	.Lmo_get:8
.Lmo_set:
	cmp.b	#2, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @bk_cfg+2:24
	sub.b	r0l, r0l
	mov.b	r0l, @bk_phase:24
.Lmo_get:
	mov.b	@bk_cfg+2:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC bk_menu_desc, MB_KIND_ENUM, 1, 0, 1, 1, bk_menu_labels, _bk_menu_ops, "BAND KEY       "
	.align 2
bk_menu_labels:
	.ascii	"PICKER    "
	.ascii	"UP-DN     "
