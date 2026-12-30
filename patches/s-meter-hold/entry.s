	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/meter_observer.inc"
	.text
	.global _meter, _observe, _badge, _sm_menu_ops, smeter_hold_menu_desc
_meter:
	OBS_WRAP stock_meter, state, .Lsample
_observe:
	jsr @stock_task:24
	stm.l er0-er1, @-er7
	stc ccr, r0l
	mov.w r0, @-er7

	; Fast path on quiet RX: already loaded, enabled, listening (phase == 2),
	; and on RX. On 1 ms ticks (elapsed_ms == 1), age TIME immediately and run
	; the full UI-flag + RX-identity check every 8 ms (125 Hz, faster than
	; stock's 10 ms UI/key/meter cadence) as well as on every bucket roll,
	; multi-ms tick, non-listening phase, or TX transition.
	mov.w @sm_cfg:24, r0
	cmp.w #SM_RAM_MAGIC, r0
	bne .Lobs_slow:16
	mov.b @sm_cfg+2:24, r0l
	beq .Lobs_slow:16
	mov.b @state:24, r0l
	cmp.b #2, r0l
	bne .Lobs_slow:16
	btst #7, @wait_flags:24
	bne .Lobs_slow:16

	mov.b @elapsed_ms:24, r1l
	cmp.b #1, r1l
	bne .Lobs_slow:16
	mov.w @state+TIME:24, r0
	dec.w #1, r0
	ble .Lobs_slow:16
	mov.w r0, @state+TIME:24
	and.b #7, r0l
	bne .Lobs_ret:16
	; Every 8 ms (TIME = 96, 88, ..., 8): validate UI flags, RX ready, and RX ID.
	mov.b @mode_flags:24, r0l
	and.b #0x88, r0l
	bne .Lobs_reset:16
	mov.b @popup:24, r0l
	and.b #0xf8, r0l
	bne .Lobs_reset:16
	mov.b @list_flags:24, r0l
	and.b #0x90, r0l
	bne .Lobs_reset:16
	mov.b @special:24, r0l
	and.b #0x82, r0l
	bne .Lobs_reset:16
	btst #7, @cw_list:24
	bne .Lobs_reset:16
	btst #1, @scope:24
	bne .Lobs_reset:16
	btst #7, @scan:24
	bne .Lobs_reset:16
	mov.w @boot_mute:24, r0
	bne .Lobs_reset:16
	mov.b @seq:24, r0l
	bne .Lobs_reset:16
	btst #2, @phdr:24
	bne .Lobs_reset:16
	mov.l @rx_hz:24, er0
	mov.l @state+HZ:24, er1
	cmp.l er1, er0
	bne .Lobs_reset:16
	mov.b @rx_mode:24, r0l
	mov.b @state+MODE:24, r1l
	cmp.b r1l, r0l
	bne .Lobs_reset:16
	mov.b @vfo:24, r0l
	mov.b @state+VFO_ID:24, r1l
	cmp.b r1l, r0l
	bne .Lobs_reset:16
.Lobs_ret:
	mov.w @er7+, r0
	ldc r0l, ccr
	ldm.l @er7+, er0-er1
	rts

.Lobs_reset:
	sub.l er0, er0
	mov.l er0, @state:24
	mov.b r0l, @state+FROZEN:24
	bra .Lobs_ret:8

.Lobs_slow:
	stm.l er2-er3, @-er7
	mov.l #state, er3
	bsr .Ltick:16
	ldm.l @er7+, er2-er3
	bra .Lobs_ret:8

; 0 idle, 1 RX settling, 2 listening, 3 keyed (including expired).
	.equ INDEX, 1
	.equ TIME, 2
	.equ HZ, 4
	.equ MODE, 8
	.equ VFO_ID, 9
	.equ FROZEN, 10
	.equ RING, 12
	.equ BUCKETS, 50
	.equ STEP_MS, 100
	.equ RECOVER_MS, 100
	.equ SM_RAM_MAGIC, 0x534d     ; 'SM'
	.equ SM_FRAM_ADDR, 0x5b72
	.equ SM_FRAM_MAGIC, 0xa4
	.equ SM_DEFAULT_PRESET, 2     ; 5s

; Load persisted Menu 19-09 preset into sm_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
sm_ensure_loaded:
	mov.w @sm_cfg:24, r0
	cmp.w #SM_RAM_MAGIC, r0
	beq .Lsm_el_done
	mov.l er3, @-er7
	sub.l #4, er7
	mov.w #SM_FRAM_ADDR, r1
	mov.w #2, r2
	mov.l er7, er3
	jsr @fram_read_block:24
	mov.b @er7, r0l
	cmp.b #SM_FRAM_MAGIC, r0l
	bne .Lsm_el_def
	mov.b @(1:16, er7), r0l
	cmp.b #4, r0l
	blo .Lsm_el_store
.Lsm_el_def:
	mov.b #SM_DEFAULT_PRESET, r0l
.Lsm_el_store:
	add.l #4, er7
	mov.l @er7+, er3
	mov.b r0l, @sm_cfg+2:24
	mov.w #SM_RAM_MAGIC, r0
	mov.w r0, @sm_cfg:24
.Lsm_el_done:
	rts

sm_save_fram:
	mov.l er2, @-er7
	mov.l er3, @-er7
	sub.l #4, er7
	mov.b #SM_FRAM_MAGIC, r0l
	mov.b r0l, @er7
	mov.b @sm_cfg+2:24, r0l
	mov.b r0l, @(1:16, er7)
	mov.w #SM_FRAM_ADDR, r1
	mov.w #2, r2
	mov.l er7, er3
	jsr @fram_write_block:24
	add.l #4, er7
	mov.l @er7+, er3
	mov.l @er7+, er2
	rts

; Stock has updated the RX display byte (including the FM path).
; Store columns + 1 so valid no-signal and no sample stay distinct.
.Lsample:
	mov.b @er3, r0l
	cmp.b #2, r0l
	bne .Ldone
	btst #7, @wait_flags:24
	bne .Ldone
	mov.b @rx_bar:24, r0l
	mov.b #98, r1l
	mulxu.b r1l, r0
	add.w #128, r0
	inc.b r0h
	mov.b @(INDEX,er3), r1l
	extu.w r1
	extu.l er1
	add.l er3, er1
	mov.b @(RING,er1), r0l
	cmp.b r0l, r0h
	bls .Ldone
	mov.b r0h, @(RING,er1)
.Ldone:
	rts

; Run after synth refresh, once per normal pass. Check the stable RX
; identity, not the frequency chosen by split for the transmission.
.Ltick:
	bsr sm_ensure_loaded:16
	mov.b @sm_cfg+2:24, r0l
	beq .Lreset:16
	mov.b @mode_flags:24, r0l
	and.b #0x88, r0l
	bne .Lreset
	mov.b @popup:24, r0l
	and.b #0xf8, r0l
	bne .Lreset
	mov.b @list_flags:24, r0l
	and.b #0x90, r0l
	bne .Lreset
	mov.b @special:24, r0l
	and.b #0x82, r0l
	bne .Lreset
	btst #7, @cw_list:24
	bne .Lreset
	btst #1, @scope:24
	bne .Lreset
	btst #7, @scan:24
	bne .Lreset
	mov.w @boot_mute:24, r0
	bne .Lreset
	mov.b @er3, r2l
	beq .Lstart
	bsr smeter_rx_id_matches:16
	beq .Lvalid
.Lreset:
	sub.l er0, er0
	mov.l er0, @er3
	mov.b r0l, @(FROZEN,er3)
	rts
.Lvalid:
	btst #7, @wait_flags:24
	bne .Ltx:16
	cmp.b #3, r2l
	beq .Lstart
	bsr .Lready:16
	bne .Lreset
	bsr .Lage:16
	bhi .Lsave:16
	cmp.b #2, r2l
	beq .Lroll:16
	mov.b #2, r2l
	mov.b r2l, @er3
	mov.w #STEP_MS, r0
	bra .Lsave:16
.Lstart:
	btst #7, @wait_flags:24
	bne .Lreset
	bsr .Lready:16
	bne .Lreset
	mov.l #0x01000000+RECOVER_MS, er0
	mov.l er0, @er3
	RX_ID_SNAPSHOT HZ, MODE, VFO_ID
	sub.l er0, er0
	mov.w r0, @(FROZEN,er3)
	mov.l #state+RING, er1
	mov.b #13, r2l               ; 50 slots and two pad bytes
.Lwipe:
	mov.l er0, @er1
	adds #4, er1
	dec.b r2l
	bne .Lwipe
	rts
.Lready:
	mov.b @seq:24, r0l
	bne .Lret
	btst #2, @phdr:24
.Lret:
	rts
.Lage:
	mov.w @(TIME,er3), r0
	TIMER_AGE_MS_SUB
	rts

; Carry lateness to the next bucket. The 8-bit delta can cross at most
; three boundaries; no loop depends on the age of an old sample.
.Lroll:
	sub.l er1, er1
	mov.b @(INDEX,er3), r1l
.Ladvance:
	inc.b r1l
	cmp.b #BUCKETS, r1l
	blo .Lempty
	sub.b r1l, r1l
.Lempty:
	sub.b r2l, r2l
	mov.b r2l, @(state+RING:32,er1)
	add.w #STEP_MS, r0
	ble .Ladvance
	mov.b r1l, @(INDEX,er3)
.Lsave:
	mov.w r0, @(TIME,er3)
	rts

.Ltx:
	cmp.b #3, r2l
	beq .Lheld
	cmp.b #2, r2l
	bne .Lreset:16
	mov.l #state+RING, er1
	sub.b r0l, r0l
	mov.b #BUCKETS, r2l
.Lmax:
	mov.b @er1+, r0h
	cmp.b r0h, r0l
	bhs .Lnext
	mov.b r0h, r0l
.Lnext:
	dec.b r2l
	bne .Lmax
	mov.b r0l, @(FROZEN,er3)
	mov.b #3, r0l
	mov.b r0l, @er3
	sub.l er0, er0
	mov.b @sm_cfg+2:24, r0l
	cmp.b #4, r0l
	blo .Lsm_hold_ok
	mov.b #SM_DEFAULT_PRESET, r0l
.Lsm_hold_ok:
	shll.l #1, er0
	add.l #sm_hold_ms_table, er0
	mov.w @er0, r0
	bra .Lsave
.Lheld:
	bsr .Lage:16
	bhi .Lsave
	sub.w r0, r0
	mov.b r0l, @(FROZEN,er3)
	bra .Lsave

; S1, S3, S5, S7, S9 centers at 2,14,26,38,50 columns, then
; 6 columns per 10 dB. Round midpoint ties up, cap at +60.
; Single-row non-inverted badge: 0xA0 "S0 ".."S9 " or 0x80 "+10".."+60".
_badge:
	mov.b r0l, r0l
	beq .Loff
	mov.b @state:24, r0l
	cmp.b #3, r0l
	bne .Loff
	mov.b @state+FROZEN:24, r0l
	beq .Loff
	cmp.b #1, r0l
	beq .Lzero
	extu.w r0
	mov.b #6, r1l
	divxu.b r1l, r0
	inc.b r0l
	cmp.b #9, r0l
	bls .Lunit
	cmp.b #15, r0l
	bls .Lover
	mov.b #15, r0l
.Lover:
	add.b #-9, r0l
	mov.l #0x802b3030, er1
	add.b r0l, r1h
	bra .Lsingle
.Lzero:
	sub.b r0l, r0l
.Lunit:
	mov.l #0xa0533020, er1
	add.b r0l, r1h
.Lsingle:
	mov.l er1, er0
	sub.l er1, er1
	rts
.Loff:
	sub.l er0, er0
	rts

_sm_menu_ops:
	mov.l er2, @-er7
	mov.l er3, @-er7
	mov.w r0, @-er7
	bsr sm_ensure_loaded:16
	mov.w @er7+, r0
	cmp.b #MB_OP_GET, r0l
	beq .Lsm_mo_get
	cmp.b #MB_OP_SET, r0l
	beq .Lsm_mo_set
	cmp.b #MB_OP_COMMIT, r0l
	bne .Lsm_mo_get
	bsr sm_save_fram:16
	bra .Lsm_mo_get
.Lsm_mo_set:
	cmp.b #4, r0h
	bhs .Lsm_mo_get
	mov.b r0h, @sm_cfg+2:24
	mov.b r0h, r0h
	bne .Lsm_mo_get
	sub.l er0, er0
	mov.l er0, @state:24
	mov.b r0l, @state+FROZEN:24
.Lsm_mo_get:
	mov.b @sm_cfg+2:24, r0l
	mov.l @er7+, er3
	mov.l @er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC smeter_hold_menu_desc, MB_KIND_ENUM, 2, 0, 3, 1, sm_menu_labels, _sm_menu_ops, "SMETER HOLD    "
	.align 2
sm_menu_labels:
	.ascii "OFF       "
	.ascii "3s        "
	.ascii "5s        "
	.ascii "10s       "
	.align 2
sm_hold_ms_table:
	.word 0, 3000, 5000, 10000

	RX_ID_DEFINE_MATCHES smeter_rx_id_matches, HZ, MODE, VFO_ID
