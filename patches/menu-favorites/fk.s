; MAIN 01-10, FK v1. Stock owns framing, case folding, queue and transmission.
; Parse the counted parameters, never a sentinel in the 60-byte staging slot.
; ER6 walks up to ER5 (exclusive). R4L = operation, R4H = slot (0..2 FAV,
; 21 MULTI SHIFT, 40..45 PAGES, 80..82 KEYS, c0..cb MODEKEYS) or pending
; destination error. R2L = cursor or proposed entry (ff means ineligible).
	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"
	.text
	.align 2
	.global _fav_fk, fk_idle
_fav_fk:
	stm.l er4-er6, @-er7
	mov.b @cat_cmd_param_len:24, r0l
	cmp.b #2, r0l
	blo .Lversion:16
	mov.w @cat_cmd_buffer+2:24, r1
	cmp.w #0x3031, r1
	bne .Lversion:16
	cmp.b #43, r0l                 ; 46 including FK and ';'
	bhi .Lformat:16
	cmp.b #6, r0l
	blo .Lformat:16
	extu.w r0
	extu.l er0
	mov.l #cat_cmd_buffer+2, er5
	add.l er0, er5
	mov.l #cat_cmd_buffer+4, er6
	mov.b @er6+, r4l
	mov.b @er6+, r0l
	cmp.b #',', r0l
	bne .Lformat:16
	cmp.b #'C', r4l
	bne .Ldestination
	bsr .Lpair:16
	bcs .Lformat:16
	mov.b r0l, r2l
	bra .Lcomplete:16

.Ldestination:
	mov.b #8, r1h
	bsr .Lidentifier:16
	bcs .Lformat:16
	bsr .Lcomma:16
	bne .Lformat:16
	mov.b r1l, r3h
	mov.b #6, r1h
	bsr .Lidentifier:16
	bcs .Lformat:16
	mov.b #0xfe, r4h              ; RESOURCE before SLOT, both after BUSY
	cmp.b #3, r3h
	blo .Loperation
	sub.b r3l, r3l
	mov.l @cat_cmd_buffer+6:24, er0
	cmp.l #0x4641562c, er0         ; FAV, including the delimiter
	beq .Lletter
	cmp.b #8, r3h
	bne .Lfive
	jsr @fk_modekeys_slot:24
	bra .Loperation
.Lfive:
	cmp.b #5, r3h
	bne .Lkeys
	cmp.l #0x4d554c54, er0        ; MULT
	bne .Lpages
	jsr @fk_multi_slot:24
	bra .Loperation
.Lpages:
	jsr @fk_pages_slot:24
	bra .Loperation
.Lkeys:
	cmp.b #4, r3h
	bne .Loperation
	cmp.l #0x4b455953, er0         ; KEYS
	bne .Loperation
	jsr @fk_keys_available:24
	bne .Loperation
	mov.b #0x80, r3l
.Lletter:
	mov.b #0xff, r4h
	cmp.b #1, r1l
	bne .Loperation
	mov.b @(-1:16, er6), r0l
	add.b #-'A', r0l
	cmp.b #2, r0l
	bhi .Loperation
	or.b r3l, r0l
	mov.b r0l, r4h
.Loperation:
	cmp.b #'R', r4l
	beq .Lcomplete:16
	bsr .Lcomma:16
	bne .Lformat:16
	cmp.b #'A', r4l
	bne .Lvalue
	mov.b @er6+, r2l
	add.b #-'0', r2l
	cmp.b #9, r2l
	bhi .Lformat:16
	bsr .Lpair:16
	bcs .Lformat:16
	mov.b r2l, r2l               ; at most seven rows; never alias 100 to 000
	beq .Lcursor_pair
	mov.b #0xff, r0l
.Lcursor_pair:
	mov.b r0l, r2l
	bra .Lcomplete:16

.Lvalue:
	cmp.b #'W', r4l
	beq .Lkind
	cmp.b #'Q', r4l
	bne .Lformat:16
.Lkind:
	mov.b #0xff, r2l
	mov.l er5, er0
	sub.l er6, er0
	cmp.b #6, r0l
	blo .Lformat:16
	; Match four letters bytewise: the field can start at an odd address.
	mov.b @er6+, r0h
	mov.b @er6+, r0l
	mov.b @er6+, r1h
	mov.b @er6+, r1l
	mov.b @er6+, r3l
	cmp.b #':', r3l
	bne .Lformat:16
	cmp.w #0x4d45, r0             ; MENU
	bne .Lfunc
	cmp.w #0x4e55, r1
	bne .Lformat:16
	bsr .Lpair:16
	bcs .Lformat:16
	mov.b r0l, r3h
	bsr .Lpair:16
	bcs .Lformat:16
	btst #7, r4h                  ; no numbered Menu on KEYS or legacy MODEKEYS
	bne .Lcomplete:16
	cmp.b #19, r3h                ; Group 19 (menu-bus, 19-01..19-96)
	bne .Lstock_menu
	jsr @fav_fk_parse_mb:24
	bra .Lcomplete:16
.Lstock_menu:
	dec.b r3h
	cmp.b #18, r3h
	bhs .Lcomplete:16
	dec.b r0l
	mov.l #.Lcounts, er1
	sub.b r3l, r3l
.Lsection:
	mov.b @er1+, r0h
	dec.b r3h
	bmi .Lrow
	add.b r0h, r3l
	bra .Lsection
.Lrow:
	cmp.b r0h, r0l
	bhs .Lcomplete
	add.b r0l, r3l
	mov.b r3l, r2l
	bra .Lcomplete
.Lfunc:
	cmp.w #0x4655, r0             ; FUNC
	bne .Ldynamic
	cmp.w #0x4e43, r1
	bne .Lformat:16
	bsr .Lpair:16
	bcs .Lformat:16
	cmp.b #0x20, r4h
	blo .Lfav_func
	cmp.b #42, r0l                ; F-LIST saves before checking mode validity
	bhi .Lcomplete
	btst #7, r4h
	bne .Leligible
	bra .Ltag_func
.Lfav_func:
	jsr @fav_function_allowed:24
	bcc .Lcomplete
.Ltag_func:
	add.b #0xc0, r0l
.Leligible:
	mov.b r0l, r2l
	bra .Lcomplete
.Ldynamic:
	cmp.w #0x5041, r0             ; PAGE or TOOL: defer eligibility until after idle
	bne .Ltool
	cmp.w #0x4745, r1
	bne .Lformat:16
	bra .Lid
.Ltool:
	cmp.w #0x544f, r0
	bne .Lformat:16
	cmp.w #0x4f4c, r1
	bne .Lformat:16
.Lid:
	mov.b #18, r1h
	bsr .Lidentifier:16
	bcs .Lformat:16
.Lcomplete:
	cmp.l er5, er6
	bne .Lformat:16
	jsr @fk_modekeys_layout:24    ; ER3 = verified row or zero, Z = transition
	beq .Lbusy:16
	bsr fk_idle:16
	beq .Lbusy:16
	mov.l er5, er1                ; append to the validated request
	cmp.b #'C', r4l
	bne .Lslot
	mov.l #.Lresource_row, er0
	cmp.b #0, r2l
	beq .Lappend:16
	jsr @fk_extra_row:24
	mov.l er0, er0
	bne .Lappend:16
	mov.b r2l, r2l
	bne .Lcursor:16
	bra .Lend
.Lslot:
	cmp.b #0xfe, r4h
	beq .Lresource:16
	cmp.b #0xff, r4h
	beq .Lbad_slot:16
	jsr @fk_actions:24            ; Z clear only for a completed A row
	bne .Lsend:16
	cmp.b #'A', r4l
	bne .Lbinding
	cmp.b #0, r2l
	bne .Lcursor:16
.Lend:
	mov.l #.Llist_end, er0
	bra .Lappend:16
.Lbinding:
	btst #5, r4h
	beq .Lprobe
	cmp.b #'R', r4l
	beq .Lread_write
	jsr @fk_multi_allowed:24
.Lprobe:
	cmp.b #'Q', r4l
	bne .Lread_write
	mov.l #.Lyes, er0
	cmp.b #0xff, r2l
	bne .Lappend:16
	mov.l #.Lno, er0
	bra .Lappend:16

.Lread_write:
	mov.b r4h, r1l
	mov.b #0xff, r1h              ; read only
	cmp.b #'R', r4l
	beq .Lowner
	cmp.b #0xff, r2l
	beq .Ldenied:16
	mov.b r2l, r1h
.Lowner:
	btst #7, r1l
	bne .Lplain:16
	btst #6, r1l
	bne .Lpage
	btst #5, r1l
	beq .Lload:16
	cmp.b #0xf0, r1h              ; pass Menu Bus slot_k in r1l for FKM2 write
	bne .Lmulti_call
	mov.b r2h, r1l
.Lmulti_call:
	jsr @fk_multi_binding:24
	cmp.b #0xfe, r0l
	beq .Lbusy:16
	cmp.b #0xff, r0l
	beq .Lsave_error:16
	bra .Lreport_key:16
.Lpage:
	and.b #0x3f, r1l
	mov.l er5, @-er7
	cmp.b #0x9f, r1h              ; issued only by the checked FKA1 extension
	bne .Lpage_chk_mb
	mov.b r2h, r1h
	jsr @fk_action_binding:24
	bra .Lpage_result
.Lpage_chk_mb:
	cmp.b #0xf0, r1h              ; issued only by the checked FKB1 extension
	bne .Lpage_stock
	mov.b r2h, r1h                ; r1l = abs_slot (0..14), r1h = slot_k (0..95)
	jsr @fk_pages_menubus_binding:24
	bra .Lpage_result
.Lpage_stock:
	jsr @fk_pages_binding:24
.Lpage_result:
	mov.l @er7+, er5
	; Find the end of "FK01x,res,slot" dynamically (PAGES=+15, MODEKEYS=+18..+20).
	; Preserve r0h (Menu Bus slot_k when r0l == 0xf0) by using r3l as scratch.
	mov.l #cat_cmd_buffer+6, er1
.Lpr_c1:
	mov.b @er1+, r3l
	cmp.b #',', r3l
	bne .Lpr_c1
.Lpr_c2:
	cmp.l er5, er1
	beq .Ltagged_result
	mov.b @er1+, r3l
	cmp.b #',', r3l
	bne .Lpr_c2
	subs #1, er1
.Ltagged_result:
	cmp.b #0xfe, r0l
	beq .Lbusy:16
	cmp.b #0xff, r0l
	beq .Lsave_error:16
	cmp.b #0xa0, r0l
	bne .Lreport_key:16
	mov.b #'V', r0h
	mov.b r0h, @cat_cmd_buffer+4:24
	mov.l er2, er0                ; PAGES supplied the typed dynamic suffix
	bra .Lappend:16
.Lplain:
	btst #6, r1l
	beq .Lglobal
	and.b #0x3f, r1l
	; The mode prefix varies. A validated W ends in exactly ,FUNC:dd.
	cmp.b #'W', r4l
	bne .Lslot_end
	sub.l #8, er5
.Lslot_end:
	mov.l er5, @-er7
	jsr @fk_modekeys_binding:24
	mov.l @er7+, er1
	bra .Lplain_result
.Lglobal:
	and.b #0x7f, r1l
	jsr @fk_keys_binding:24
	mov.l #cat_cmd_buffer+12, er1
.Lplain_result:
	cmp.b #0xfe, r0l
	beq .Lbusy:16
	cmp.b #42, r0l
	bhi .Lsave_error:16
	add.b #0xc0, r0l              ; use FAV's function tag only for formatting
	bra .Lreport_key:16
.Lload:
	jsr @fav_read_slot:24
	cmp.b #0xff, r1h
	beq .Lload_read
	cmp.b #0xf0, r1h
	bne .Lload_stock_w
	jsr @fav_fk_write_mb:24
	cmp.b #0xfe, r0l
	beq .Lbusy:16
	cmp.b #0xff, r0l
	beq .Lsave_error:16
	bra .Lreport:16
.Lload_read:
	cmp.b #0x9f, r0l
	bne .Lreport:16
	jsr @fav_fk_read_mb:24
	bra .Lreport:16
.Lload_stock_w:
	cmp.b r1h, r0l
	beq .Lreport                  ; including an unpersisted default
	bsr fk_idle:16                ; recheck after any SPI load
	beq .Lbusy:16
	mov.w r1, @-er7
	jsr @save_slot:24
	; Read the entire record into unused staging bytes, not the live cache.
	mov.w #0x5800, r1
	mov.w #4, r2
	mov.l #cat_cmd_buffer+48, er3
	mov.l @fav_ram_buf:24, er0
	not.l er0
	mov.l er0, @er3               ; even a partial read must not reuse old bytes
	jsr @fram_read_block:24
	mov.w @er7+, r1
	mov.l @cat_cmd_buffer+48:24, er0
	mov.l @fav_ram_buf:24, er2
	cmp.l er2, er0
	bne .Luncertain:16
	jsr @fav_read_slot:24
	cmp.b r1h, r0l
	bne .Luncertain:16
.Lreport:
	; R and W share one formatter, starting from the effective slot byte.
	mov.l #cat_cmd_buffer+11, er1
.Lreport_key:
	mov.b #'V', r3l
	mov.b r3l, @cat_cmd_buffer+4:24
	mov.b #',', r3l
	mov.b r3l, @er1+
	mov.b r0l, r2l
	cmp.b #0x9e, r2l
	bhi .Lcheck_pwr
	mov.l #.Lmenu_name, er0
	bsr .Lcopy:16
	mov.l #.Lcounts, er3
	sub.b r0l, r0l
.Lsplit:
	inc.b r0l
	mov.b @er3+, r2h
	cmp.b r2h, r2l
	blo .Lmenu_pair
	sub.b r2h, r2l
	bra .Lsplit
.Lmenu_pair:
	bsr .Ldigits:16
	inc.b r2l
	bra .Llast_pair
.Lcheck_pwr:
	cmp.b #0xa0, r2l
	blo .Lcheck_mb
	cmp.b #0xbf, r2l
	bhi .Lcheck_mb
	jsr @fav_fk_format_mods:24
	mov.l er0, er0
	beq .Luncertain:16
	bra .Lappend:16
.Lcheck_mb:
	cmp.b #0xf0, r2l
	bne .Lfunction
	cmp.b #96, r0h
	bhs .Luncertain:16
	mov.b r0h, r2l
	inc.b r2l                     ; 1..96
	mov.l #.Lmenu_name, er0
	bsr .Lcopy:16
	mov.b #'1', r0l
	mov.b r0l, @er1+
	mov.b #'9', r0l
	mov.b r0l, @er1+
	bra .Llast_pair
.Lfunction:
	add.b #0x40, r2l
	cmp.b #42, r2l
	bhi .Luncertain
	mov.l #.Lfunc_name, er0
	bsr .Lcopy:16
.Llast_pair:
	mov.b r2l, r0l
	bsr .Ldigits:16
	mov.b #';', r0l
	mov.b r0l, @er1+
	bra .Lsend:16

.Luncertain:
	sub.w r0, r0                  ; next access must load, not trust this cache
	mov.w r0, @fav_ram_magic:24
.Lsave_error:
	mov.l #.Lsave_msg, er0
	bra .Lerror
.Lversion:
	mov.l #.Lversion_msg, er0
	bra .Lerror
.Lformat:
	mov.l #.Lformat_msg, er0
	bra .Lerror
.Lbusy:
	mov.l #.Lbusy_msg, er0
	bra .Lerror
.Lresource:
	mov.l #.Lresource_msg, er0
	bra .Lerror
.Lbad_slot:
	mov.l #.Lslot_msg, er0
	bra .Lerror
.Lcursor:
	mov.l #.Lcursor_msg, er0
	bra .Lerror
.Ldenied:
	mov.l #.Lvalue_msg, er0
.Lerror:
	mov.l #0x464b3031, er1         ; always FK01, even on VERSION
	mov.l er1, @cat_cmd_buffer:24
	mov.l #cat_cmd_buffer+4, er1
.Lappend:
	bsr .Lcopy
.Lsend:
	mov.l er1, er0
	sub.l #cat_cmd_buffer, er0     ; R0L = length including semicolon
	ldm.l @er7+, er4-er6
	jmp @cat_send_reply:24

.Lcopy:
	mov.b @er0+, r3l
	beq .Ldone
	mov.b r3l, @er1+
	bra .Lcopy
.Ldigits:
	extu.w r0                     ; dividend is 0..99
	mov.b #10, r3l
	divxu.b r3l, r0
	add.b #'0', r0l
	add.b #'0', r0h
	mov.b r0l, @er1+
	mov.b r0h, @er1+
.Ldone:
	rts

; Consume comma with at least one byte following. Z = success.
.Lcomma:
	cmp.l er5, er6
	beq .Lmissing
	mov.b @er6+, r0l
	cmp.l er5, er6
	beq .Lmissing
	cmp.b #',', r0l
	rts
.Lmissing:
	mov.b #1, r0l
	rts

; Exactly two decimal digits, carry set on error.
.Lpair:
	mov.l er5, er0
	sub.l er6, er0
	cmp.b #2, r0l
	blo .Linvalid
	mov.b @er6+, r0l
	add.b #-'0', r0l
	cmp.b #9, r0l
	bhi .Linvalid
	mov.b #10, r0h
	mulxu.b r0h, r0
	mov.b @er6+, r0h
	add.b #-'0', r0h
	cmp.b #9, r0h
	bhi .Linvalid
	add.b r0h, r0l                ; cannot carry
	rts

; Identifier until comma or end. R1H = limit, R1L = length, carry = error.
.Lidentifier:
	sub.b r1l, r1l
.Lnext:
	mov.b @er6, r0l
	cmp.b #',', r0l
	beq .Lfinish_id
	cmp.b #'A', r0l
	blo .Lnumber
	cmp.b #'Z', r0l
	bhi .Linvalid
	bra .Laccept
.Lnumber:
	cmp.b #0, r1l
	beq .Linvalid
	add.b #-'0', r0l
	cmp.b #9, r0l
	bhi .Linvalid
.Laccept:
	inc.b r1l
	cmp.b r1h, r1l
	bhi .Linvalid
	adds #1, er6
	cmp.l er5, er6
	blo .Lnext
.Lfinish_id:
	cmp.b #1, r1l
	rts
.Linvalid:
	orc #1, ccr
	rts

; Same RX and modal-screen policy as the live editor. Also reject its own
; focus, stock adjustments, competing keys and pending requests before TX.
; Preserve R1..R6; Z set means busy.
fk_idle:
	jsr @live_rx:24
	beq .Lnot_idle:16
	jsr @live_active:24
	bne .Lnot_idle:16
	mov.b @key_dispatch_state:24, r0l
	bne .Lnot_idle:16
	mov.l @debounced_key_matrix:24, er0
	bne .Lnot_idle:16
	mov.b @io_port2:24, r0l       ; MIC/DATA PTT or TX-REQ before stock poll
	and.b #0xd0, r0l
	cmp.b #0xd0, r0l
	bne .Lnot_idle:16
	mov.w @softkey_focus_timer:24, r0
	bne .Lnot_idle:16
	; The TX sequencer may be idle during keyer gaps, DVS arming or Spot.
	RX_GUARD_CALL_PRESERVE_ER23 fk_bg_guards, fk_rx_guard_walk
	beq .Lnot_idle
	bsr fk_tx_bus_is_busy:8
	bne .Lnot_idle
.Lready:
	mov.b #1, r0l
	rts
.Lnot_idle:
	sub.b r0l, r0l
	rts

	RX_GUARD_DEFINE_WALKER fk_rx_guard_walk
	TX_BUS_DEFINE_IS_BUSY fk_tx_bus_is_busy

	.section .rodata
	.align 2
fk_bg_guards:
	RX_GUARDS_BG_BUSY
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x01
	RX_GUARD_END
; Section sizes in the pinned v1 registry. Both directions use this order.
.Lcounts:
	.byte 3,7,2,11,20,7,13,12,6,11,9,4,2,7,18,23,1,3
.Lmenu_name:    .asciz "MENU:"
.Lfunc_name:    .asciz "FUNC:"
.Lresource_row: .asciz ",FAV,007,01;"
.Llist_end:     .asciz ",END;"
.Lyes:          .asciz ",Y;"
.Lno:           .asciz ",N;"
.Lversion_msg:  .asciz "E,VERSION;"
.Lformat_msg:   .asciz "E,FORMAT;"
.Lbusy_msg:     .asciz "E,BUSY;"
.Lresource_msg: .asciz "E,RESOURCE;"
.Lslot_msg:     .asciz "E,SLOT;"
.Lcursor_msg:   .asciz "E,CURSOR;"
.Lvalue_msg:    .asciz "E,VALUE;"
.Lsave_msg:     .asciz "E,SAVE;"
