; FT-891 MAIN 01-10: Shared 32-key dispatch bus (patches/key-bus).
;
; Hooks the 4 verified key_dispatch_hook call sites (0x00cf28, 0x00cf72,
; 0x00cf8c, 0x00cfa2) and dispatches through five 32-entry erased (0xFF)
; 4-byte handler pointer tables at 0x40000..0x4027f:
;   0x40000..0x4007f  press[0..31]          (key_press_dispatch)
;   0x40080..0x400ff  short_release[0..31]  (key_short_release_dispatch)
;   0x40100..0x4017f  long_hold[0..31]      (key_long_hold_dispatch)
;   0x40180..0x401ff  multi_press[0..31]    (key_multi_press_dispatch)
;   0x40200..0x4027f  f_chord[0..31]        ([F] + second key 0..31)
;
; Handler ABI:
;   Input:  r0l = key index (0..31; second key index for f_chord).
;   Scratch: er0..er3 are saved/restored by key-bus; preserve er4..er6.
;   Return: r0l != 0 if event was handled; r0l == 0 to fall through to stock.
;
; Resource footprint: 0 B RAM, 0 B FRAM, 640 B reserved erased slot tables,
; ~220 B flash cave at 0x40280.

	.h8300sx
	.section .text
	.align 2

	.global _kb_key_press
	.global _kb_short_release
	.global _kb_long_hold
	.global _kb_multi_press

; ---------------------------------------------------------------------------
; Internal helper: kb_call_slot
;   Input:  r0l = key index (0..31), er1 = pointer table base
;   Output: r0l != 0 if slot populated and handler handled event, else 0.
; ---------------------------------------------------------------------------
kb_call_slot:
	cmp.b	#32, r0l
	bhs	.Lcs_miss:16

	mov.b	r0l, r2l		; save key index
	extu.w	r0
	extu.l	er0
	shll.l	#2, er0			; key * 4
	add.l	er0, er1		; &table[key]
	mov.l	@er1, er1		; handler pointer

	mov.l	er1, er0
	beq	.Lcs_miss:16		; 0x00000000 -> empty
	inc.l	#1, er0
	beq	.Lcs_miss:16		; 0xffffffff -> erased

	mov.b	r2l, r0l		; pass key index to handler
	jsr	@er1
	rts

.Lcs_miss:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: kb_decode_f_chord
;   If active_key_code == 1 ([F]) and debounced_key_matrix has [F] (byte 0
;   bit 1) plus exactly one other key bit across bytes 0..3, returns that
;   second key index (0..31) in r0l. Otherwise returns 0xff.
; ---------------------------------------------------------------------------
kb_decode_f_chord:
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lfc_none:16

	mov.b	@debounced_key_matrix:24, r0l
	btst	#1, r0l
	beq	.Lfc_none:16

	sub.b	r1l, r1l		; byte_idx = 0..3
	sub.b	r1h, r1h		; found_count = 0
	mov.b	#0xff, r2l		; found_key = 0xff
	mov.l	#debounced_key_matrix, er3

.Lfc_byte_loop:
	mov.b	@er3+, r0l
	cmp.b	#0, r1l
	bne	.Lfc_not_b0:16
	and.b	#0xfd, r0l		; mask off [F] bit in byte 0
.Lfc_not_b0:
	cmp.b	#0, r0l
	beq	.Lfc_next_byte:16

	cmp.b	#0, r1h
	bne	.Lfc_none:16		; more than one byte had a key bit

	mov.b	r0l, r0h
	dec.b	r0h
	and.b	r0l, r0h
	bne	.Lfc_none:16		; more than one bit set in this byte

	mov.b	r1l, r2l
	shll.b	#2, r2l
	shll.b	#1, r2l			; byte_idx * 8
.Lfc_bit_loop:
	btst	#0, r0l
	bne	.Lfc_bit_found:16
	shlr.b	r0l
	inc.b	r2l
	bra	.Lfc_bit_loop:16

.Lfc_bit_found:
	mov.b	#1, r1h

.Lfc_next_byte:
	inc.b	r1l
	cmp.b	#4, r1l
	blo	.Lfc_byte_loop:16

	cmp.b	#1, r1h
	bne	.Lfc_none:16
	mov.b	r2l, r0l
	rts

.Lfc_none:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x00cf28, jmp): _kb_key_press
; ---------------------------------------------------------------------------
_kb_key_press:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_press_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_press_dispatch:24

; ---------------------------------------------------------------------------
; Hook 2 (0x00cfa2, jsr): _kb_short_release
; ---------------------------------------------------------------------------
_kb_short_release:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_short_release_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_short_release_dispatch:24

; ---------------------------------------------------------------------------
; Hook 3 (0x00cf72, jmp): _kb_long_hold
; ---------------------------------------------------------------------------
_kb_long_hold:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_long_hold_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_long_hold_dispatch:24

; ---------------------------------------------------------------------------
; Hook 4 (0x00cf8c, jmp): _kb_multi_press
; ---------------------------------------------------------------------------
_kb_multi_press:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	jsr	@kb_decode_f_chord:24
	cmp.b	#0xff, r0l
	beq	.Lmp_try_multi:16
	mov.l	#key_bus_f_chord_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16

.Lmp_try_multi:
	mov.b	@active_key_code:24, r0l
	mov.l	#key_bus_multi_press_table, er1
	jsr	@kb_call_slot:24
	cmp.b	#0, r0l
	bne	.Lkb_handled:16

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@key_multi_press_dispatch:24

.Lkb_handled:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts
