	.h8300sx
	.include "patches/swr-meter/meter.s"
	.global swr_sample
	.set swr_sample, _swr_sample
	.bss
	.align 2
	.global lease, rx_hz, tx_hz, power_group, seq, phdr, wait_flags
	.global swr_flags, atas, tuner, tuner_active, tuner_select, mode_flags, overlays, forward, reflected
	.global scale_low, scale_mid, scale_high
lease: .space 4
rx_hz: .space 4
tx_hz: .space 4
power_group: .space 1
seq: .space 1
phdr: .space 1
wait_flags: .space 1
swr_flags: .space 1
atas: .space 1
tuner: .space 1
tuner_active: .space 1
tuner_select: .space 1
mode_flags: .space 1
overlays: .space 1
forward: .space 1
reflected: .space 1
scale_low: .space 1
scale_mid: .space 1
scale_high: .space 1
	.align 2
buffer: .space 52
grid_buf: .space 110
guard: .space 2
	.text
	.global _main, acquire, inspect, finish, confirm
acquire:
	mov.l #0x104, er0
	rts
inspect:
	mov.l #buffer, er1
	mov.l #2, er0
	rts
finish:
confirm:
	rts
	.macro ticks count
	mov.b #\count, r4l
.Lagain\@:
	mov.w #1, r0
	jsr @_plot_event:24
	dec.b r4l
	bne .Lagain\@
	.endm
_main:
	mov.l er7, er6
	mov.w #0xa55a, r0
	mov.w r0, @guard:24
	mov.l #50100100, er0
	mov.l er0, @rx_hz:24
	mov.b #1, r0l
	jsr @_plot_tool:24
	mov.w @buffer+44:24, r0
	cmp.w #50000, r0
	bne .Lbad:16
	mov.l #50200000, er0
	mov.l er0, @tx_hz:24
	mov.b #0x40, r0l            ; Menu 16-15 = ATAS selected (idle) must still plot
	mov.b r0l, @atas:24
	mov.b #3, r0l
	mov.b r0l, @seq:24
	mov.b #4, r0l
	mov.b r0l, @phdr:24
	mov.b r0l, @power_group:24
	mov.b #128, r0l
	mov.b r0l, @scale_high:24
	mov.b r0l, @wait_flags:24
	mov.b #100, r0l
	mov.b r0l, @forward:24
	mov.b #20, r0l
	mov.b r0l, @reflected:24
	ticks 6
	mov.b @buffer+40:24, r0l
	bne .Lbad:16
	ticks 1
	mov.b @buffer+40:24, r0l
	cmp.b #15, r0l
	bne .Lbad:16
	; New slot, weak detector, then two repeats separated by gate loss.
	mov.l #50000000, er0
	mov.l er0, @tx_hz:24
	mov.b #9, r0l
	mov.b r0l, @forward:24
	ticks 9
	mov.b @buffer:24, r0l
	bne .Lbad:16
	mov.b #100, r0l
	mov.b r0l, @forward:24
	ticks 2
	sub.b r0l, r0l
	mov.b r0l, @phdr:24
	ticks 1
	mov.b #4, r0l
	mov.b r0l, @phdr:24
	ticks 6
	mov.b @buffer:24, r0l
	bne .Lbad
	ticks 1
	mov.b @buffer:24, r0l
	cmp.b #15, r0l
	bne .Lbad
	; Queued ATAS tune (bit 7) must skip recording.
	mov.l #50100000, er0
	mov.l er0, @tx_hz:24
	mov.b #0xc0, r0l
	mov.b r0l, @atas:24
	ticks 9
	mov.b @buffer+20:24, r0l
	bne .Lbad
	sub.b r0l, r0l
	mov.b r0l, @atas:24
	; Verify DRAW_PAGE populates byte 43 (grid+108) from live tuner state.
	mov.b #0, r0l               ; OFF -> 4
	mov.b r0l, @tuner_select:24
	bsr .Lplot_draw_path:16
	cmp.b #4, r0l
	bne .Lbad
	mov.b #2, r0l               ; ATAS -> 3
	mov.b r0l, @tuner_select:24
	bsr .Lplot_draw_path:16
	cmp.b #3, r0l
	bne .Lbad
	mov.b #1, r0l               ; EXT without FC-50 -> 0
	mov.b r0l, @tuner_select:24
	bsr .Lplot_draw_path:16
	cmp.b #0, r0l
	bne .Lbad
	mov.b #0x10, r0l            ; FC-50 detected, bypassed -> 1
	mov.b r0l, @tuner:24
	bsr .Lplot_draw_path:16
	cmp.b #1, r0l
	bne .Lbad
	mov.b #0x01, r0l            ; FC-50 detected, in-line -> 2
	mov.b r0l, @tuner_active:24
	bsr .Lplot_draw_path:16
	cmp.b #2, r0l
	bne .Lbad
	mov.w @guard:24, r0
	cmp.w #0xa55a, r0
	bne .Lbad
	cmp.l er6, er7
	bne .Lbad
	sub.l er0, er0
	rts
.Lplot_draw_path:
	mov.b #2, r0l
	mov.l #grid_buf, er1
	jsr @_plot_tool:24
	mov.b @grid_buf+108:24, r0l
	rts
.Lbad:
	mov.b #1, r0l
	rts
