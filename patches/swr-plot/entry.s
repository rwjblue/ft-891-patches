; Passive manual SWR history. No stock calls, TX, VFO or settings writes.
; Scratch: 44-byte plot record, lower kHz word, previous index+1,
; consecutive ticks, previous ceiling, consecutive matches, two pad bytes.
	.h8300sx
	.include "include/scratch_lease.inc"
	.include "include/swr_math.inc"
	.include "include/swr_tuner_path.inc"
	.text
	.global _plot_event, _plot_tool
_plot_tool:
	cmp.b #0, r0l
	beq .Llabel:16
	cmp.b #2, r0l
	beq .Ldraw:16
	cmp.b #3, r0l
	beq .Lturn:16
	cmp.b #5, r0l               ; fresh hold: discard after grid closes
	beq .Lfinish:16
	cmp.b #1, r0l
	beq .Lopen_req
	cmp.b #8, r0l               ; SHORTCUT: open/resume plot directly
	bne .Lno
.Lopen_req:
	mov.l @lease:24, er0
	bne .Lresume
	mov.l #4, er0
	mov.l #52, er1
	mov.l #30000, er2           ; five minutes of foreground pulses
	jsr @acquire:24
	mov.l er0, @lease:24
	beq .Lno
	jsr @inspect:24
	cmp.l #2, er0
	bne .Lno
	mov.l @rx_hz:24, er0
	cmp.l #1100000, er0
	blo .Lfinish:16
	cmp.l #56000000, er0
	bhi .Lfinish:16
	add.l #500, er0
	mov.w #1000, r2
	divxu.w r2, er0
	sub.w #100, r0
	mov.w r0, @(44,er1)
	mov.b #41, r0l              ; inspect the whole grid, including gaps
	mov.b r0l, @(41,er1)
	mov.b #20, r0l
	mov.b r0l, @(42,er1)
	bra .Lopen
.Lresume:
	jsr @inspect:24
	cmp.l #2, er0
	bne .Lno
.Lopen:
	mov.w #0x5047, r0           ; picker: tap closes, hold clears
	rts
.Lno:
	sub.w r0, r0
	rts
.Llabel:
	mov.l #label, er2
	mov.b #6, r0l
.Lcopy:
	mov.b @er2+, r0h
	mov.b r0h, @er1
	adds #1, er1
	dec.b r0l
	bne .Lcopy
	rts

.Lturn:
	mov.w r0, @-er7
	mov.l @lease:24, er0
	jsr @inspect:24
	mov.w @er7+, r2
	cmp.l #2, er0
	bne .Lno
	mov.b @(42,er1), r0l
	btst #2, r2h
	bne .Lback
	cmp.b #40, r0l
	bhs .Lno
	inc.b r0l
	bra .Lsave
.Lback:
	cmp.b #0, r0l
	beq .Lno
	dec.b r0l
.Lsave:
	mov.b r0l, @(42,er1)
	rts

.Ldraw:
	mov.b @overlays:24, r0l
	and.b #0x67, r0l
	bne .Lno
	mov.l er1, @-er7
	mov.l @lease:24, er0
	jsr @inspect:24
	mov.l @er7+, er2
	cmp.l #2, er0
	bne .Lno
	mov.b #65, r0l
	sub.b r0h, r0h
.Lpad:
	mov.b r0h, @er2
	adds #1, er2
	dec.b r0l
	bne .Lpad
	mov.b #10, r0l
	mov.b r0l, @(-64,er2)
	mov.l #0x504c5431, er0       ; PLT1
	mov.l er0, @(-62,er2)
	mov.w @(44,er1), r0
	mov.w r0, @(-2,er2)
	mov.b #11, r0l
.Lsend:
	mov.l @er1+, er3
	mov.l er3, @er2
	adds #4, er2
	dec.b r0l
	bne .Lsend
	bsr plot_tuner_path:16
	mov.b r0h, @(-1,er2)
	sub.w r0, r0
	rts

.Lfinish:
	bsr plot_lease_close:16
	bra .Lforget:8
.Ldiscard:
	bsr plot_lease_discard:16
.Lforget:
	sub.l er0, er0
	mov.l er0, @lease:24
	rts

_plot_event:
	cmp.b #0, r0l
	beq .Lforget
	cmp.b #2, r0l
	beq .Lreturn:16             ; wait for CLEANUP
	mov.l @lease:24, er0
	beq .Lreturn:16
	jsr @inspect:24
	cmp.l #3, er0
	beq .Ldiscard
	cmp.l #2, er0
	bne .Lforget
	btst #7, @wait_flags:24
	beq .Lreset
	mov.b @seq:24, r0l
	cmp.b #3, r0l
	bne .Lreset
	btst #2, @phdr:24
	beq .Lreset
	mov.l @tx_hz:24, er0
	cmp.l #56000000, er0
	bhi .Lreset
	mov.w #1000, r2
	divxu.w r2, er0
	mov.w e0, r2
	bne .Lreset                 ; never round a sample onto the grid
	mov.w @(44,er1), r2
	sub.w r2, r0
	cmp.w #200, r0
	bhi .Lreset
	mov.b #5, r2l
	divxu.b r2l, r0
	cmp.b #0, r0h
	bne .Lreset
	inc.b r0l
	mov.b @(46,er1), r2l
	cmp.b r2l, r0l
	beq .Lsame
	mov.b r0l, @(46,er1)
	bra .Lwarm
.Lreset:
	sub.b r0l, r0l
	mov.b r0l, @(46,er1)
.Lwarm:
	sub.w r0, r0
	mov.b r0l, @(47,er1)
	mov.w r0, @(48,er1)
.Lreturn:
	rts
.Lsame:
	mov.b @(47,er1), r2l
	cmp.b #255, r2l             ; keep first stable reading through key-up
	beq .Lreturn
	cmp.b #3, r2l
	bhs .Lsample
	inc.b r2l
	mov.b r2l, @(47,er1)
	rts
.Lsample:
	dec.b r0l
	extu.l er0
	mov.l er1, er3
	add.l er0, er3              ; slot address survives the ratio helper
	mov.b @swr_flags:24, r0l
	and.b #0x58, r0l
	bne .Lgap:16
	mov.b @atas:24, r0l
	and.b #0xb0, r0l
	bne .Lgap:16
	btst #7, @tuner:24
	bne .Lgap:16
	btst #7, @mode_flags:24
	bne .Lgap:16
	bsr plot_lookup_scale:16
	beq .Lgap:16
.Lratio:
	mov.b @reflected:24, r0l
	beq .Lgap                   ; indistinguishable from detector floor
	mov.l er1, @-er7
	mov.b r0l, r1l
	mov.b @forward:24, r0l
	mov.b #1, r2h
	jsr @swr_sample:24
	mov.l @er7+, er1
	cmp.b #99, r0h
	bhi .Lgap
	cmp.b #10, r0h
	blo .Lgap
	mov.b @(48,er1), r2l
	cmp.b r0h, r2l
	beq .Lrepeat
	mov.b r0h, @(48,er1)
	mov.b #1, r2l
	mov.b r2l, @(49,er1)
	bra .Lblank
.Lrepeat:
	mov.b @(49,er1), r2l
	cmp.b #3, r2l
	bhs .Lreturn:16
	inc.b r2l
	mov.b r2l, @(49,er1)
	cmp.b #3, r2l
	blo .Lblank
	mov.b r0h, @er3
	mov.b #255, r2l
	mov.b r2l, @(47,er1)
	mov.b @(46,er1), r0l
	dec.b r0l
	mov.b r0l, @(42,er1)
	rts
.Lgap:
	sub.w r0, r0
	mov.w r0, @(48,er1)
.Lblank:
	sub.b r0l, r0l
	mov.b r0l, @er3
	rts

	SCRATCH_LEASE_DEFINE_CLOSE plot_lease_close, plot_lease_discard, lease, 13
	SWR_DEFINE_LOOKUP_SCALE plot_lookup_scale
	SWR_DEFINE_TUNER_PATH plot_tuner_path
	.section .rodata
label:
	.byte 4
	.ascii "PLOT "
