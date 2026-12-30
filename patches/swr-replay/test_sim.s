; Direct-call H8SX test. No part of this driver is placed in PANEL flash.
	.h8300sx
	.global grid, framebuffer, layout
layout:
	rts
	.data
	.byte 0
grid: .space 109
	.align 2
record:
	.byte 28,27,25,23,21,20,19,18,16,16,15,14,13,13,13,13,12,13,13,13,13
	.byte 13,14,14,14,15,16,16,17,18,19,20,20,22,23,24,25,26,28,29,30
filled:	.byte 41
cursor:	.byte 30
path:	.byte 1
	.align 2
before:	.word 0x55aa
framebuffer:
screen:	.space 960
after:	.word 0xaa55

	.text
	.global _main
	.macro check page, x, expected
	mov.b @screen+160*\page+\x:24, r0l
	cmp.b #\expected, r0l
	bne .Lfail:16
	.endm
	.macro draw
	mov.l #screen, er0
	mov.l #record, er1
	jsr @_swr_render
	cmp.l er6, er7
	bne .Lfail:16
	cmp.l #0x1234, er5
	bne .Lfail:16
	mov.w @before:24, r0
	cmp.w #0x55aa, r0
	bne .Lfail:16
	mov.w @after:24, r0
	cmp.w #0xaa55, r0
	bne .Lfail:16
	.endm
_main:
	mov.l er7, er6
	mov.l #0x1234, er5
	mov.b #1, r4l
	draw
	check 0, 2, 185		; inverted S in SIM
	check 0, 141, 127	; BYP
	check 1, 119, 46	; cursor over point 30
	check 3, 70, 128	; low point at 1.2, x=70, y=31
	check 4, 70, 112	; marker below point 16
	check 5, 0, 16		; up-triangle next to MIN
	check 5, 2, 28
	check 5, 6, 127		; M in MIN
	check 5, 46, 65		; 14.130
	check 5, 71, 66		; 1.2
	check 5, 79, 255	; left inverted border of [vCUR]
	check 5, 82, 227	; inverted down-triangle in [vCUR]
	check 5, 86, 193	; inverted C in [vCUR]
	check 5, 121, 66	; 14.200
	check 5, 152, 6		; 1.9

	; A tagged manual grid spans a MHz boundary, not the replay base.
	mov.b #10, r0l
	mov.b r0l, @grid+1:24
	mov.l #0x504c5431, er0
	mov.l er0, @grid+3:24
	mov.w #49900, r0
	mov.w r0, @grid+63:24
	mov.l #record, er0
	mov.l #grid+65, er1
	mov.b #11, r2l
.Lcopy_grid:
	mov.l @er0+, er3
	mov.l er3, @er1
	adds #4, er1
	dec.b r2l
	bne .Lcopy_grid
	jsr @_swr_layout:24
	check 0, 2, 128             ; inverted M in MAN
	check 5, 0, 16              ; up-triangle next to LOW
	check 5, 6, 127             ; L in LOW
	check 5, 25, 24             ; 49.980
	check 5, 31, 6
	check 5, 106, 79            ; 50.050
	check 5, 112, 62
	mov.b #0x53, r0l
	mov.b r0l, @grid+2:24
	jsr @_swr_layout:24
	check 0, 2, 129              ; inverted A in AUT
	check 5, 6, 127              ; still LOW
	mov.b #0x54, r0l
	mov.b r0l, @grid+2:24
	jsr @_swr_layout:24
	check 0, 8, 192              ; inverted U in RUN
	check 5, 0, 0                ; no provisional LOW
	check 5, 6, 0
	mov.b #0x55, r0l
	mov.b r0l, @grid+2:24
	jsr @_swr_layout:24
	check 0, 8, 128              ; inverted P in RPT
	check 5, 0, 0
	check 5, 6, 0
	mov.b #0x56, r0l
	mov.b r0l, @grid+2:24
	jsr @_swr_layout:24
	check 5, 6, 127              ; LOW between passes
	check 0, 8, 128              ; still RPT
	check 0, 97, 99              ; X in RX
	mov.b #0x57, r0l
	mov.b r0l, @grid+2:24
	jsr @_swr_layout:24
	check 0, 8, 129              ; inverted A in PAU

	; PLT2: the same samples and cursor at narrower spacings.
	mov.l #0x504c5432, er0
	mov.l er0, @grid+3:24
	mov.b #1, r0l
	mov.b r0l, @grid+7:24
	jsr @_swr_layout:24
	check 0, 49, 24              ; 40KHZ
	check 5, 46, 0               ; LOW 49.916
	check 5, 53, 73
	check 5, 127, 65             ; CUR 49.930
	mov.b #4, r0l
	mov.b r0l, @grid+7:24
	jsr @_swr_layout:24
	check 0, 56, 73              ; 160KHZ
	check 5, 47, 73              ; LOW 49.964
	check 5, 52, 24
	check 5, 106, 79             ; CUR 50.020
	check 5, 127, 66
	; Invalid steps must delegate without drawing over the caller.
	mov.b #6, r0l
	mov.b r0l, @grid+7:24
	mov.b r0l, @screen+49:24
	jsr @_swr_layout:24
	check 0, 49, 6
	cmp.l er6, er7
	bne .Lfail:16

; Inspect the left edge, then coincident CUR == LOW, then hide the cursor.
	sub.b r0l, r0l
	mov.b r0l, @cursor:24
	draw
	check 1, 14, 238	; cursor and 2.8 dot overlap
	check 4, 70, 112
	check 5, 71, 66
	mov.b #16, r0l		; coincident CUR == LOW at index 16 (x=70)
	mov.b r0l, @cursor:24
	draw
	check 1, 70, 46		; top CUR down-triangle and dotted stem
	check 3, 70, 210	; dotted stem (y=25,28) + 3x3 dot (y=30,31) in page 3
	check 4, 70, 113	; bit 0 (dot row y=32) + bits 4..6 (bottom LOW up-triangle)
	check 5, 2, 28		; bottom-left up-triangle next to MIN
	check 5, 82, 227	; bottom-right inverted down-triangle in [vCUR]
	mov.b #255, r0l
	mov.b r0l, @cursor:24
	draw
	check 5, 79, 0
	check 5, 82, 0
	check 5, 159, 0
	check 4, 70, 112

; Invalidate the bottom of the dip. Neither line nor marker survives there.
	mov.b #2, r4l
	mov.b #0, r0l
	mov.b r0l, @record+16:24
	mov.b #16, r0l
	mov.b r0l, @cursor:24
	draw
	check 0, 91, 62		; GAP
	check 3, 69, 0
	check 4, 70, 0
	check 4, 56, 112	; first 1.3 is index 12
	check 5, 82, 227	; [vCUR] still shows its down-triangle on a gap
	check 5, 159, 8		; final stroke of ---

; Equal minima at both ends. First wins. Switch to the largest scale.
	mov.b #3, r4l
	mov.b #10, r0l
	mov.b r0l, @record:24
	mov.b r0l, @record+40:24
	mov.b #99, r0l
	mov.b r0l, @record+16:24
	mov.b #40, r0l
	mov.b r0l, @cursor:24
	draw
	check 0, 91, 1		; TIE
	check 1, 2, 252		; 11
	check 4, 14, 114	; first point and marker
	check 1, 154, 46	; cursor at the other edge

; Check both sides of the middle scale's upper limit and the in-line label.
	mov.b #50, r0l
	mov.b r0l, @record+16:24
	mov.b #2, r0l
	mov.b r0l, @path:24
	draw
	check 1, 0, 60		; 5
	check 0, 142, 65	; IN
	mov.b #51, r0l
	mov.b r0l, @record+16:24
	draw
	check 1, 2, 252		; 11

; Extended tuner path encodings: ATAS (3), TNR OFF (4), and out-of-range fallback (?).
	mov.b #3, r0l
	mov.b r0l, @path:24
	draw
	check 0, 117, 0		; no TNR prefix for ATAS
	check 0, 135, 126	; A in ATAS
	check 0, 141, 1		; T in ATAS
	check 0, 153, 70	; S in ATAS
	mov.b #4, r0l
	mov.b r0l, @path:24
	draw
	check 0, 117, 1		; T in TNR
	check 0, 141, 62	; O in OFF
	check 0, 147, 127	; F in OFF
	check 0, 153, 127	; F in OFF
	mov.b #5, r0l		; unknown future value falls back safely to TNR ?
	mov.b r0l, @path:24
	draw
	check 0, 117, 1		; T in TNR
	check 0, 141, 2		; ?
	mov.b #255, r0l
	mov.b r0l, @path:24
	draw
	check 0, 117, 1
	check 0, 141, 2

; The unfilled suffix must not affect the scale or show a tentative minimum.
	mov.b #4, r4l
	mov.b #10, r0l
	mov.b r0l, @filled:24
	draw
	check 1, 0, 4		; 3
	check 3, 70, 0
	check 4, 14, 2
	check 5, 0, 0
	check 5, 82, 64		; L in REPLAY, not inverted CUR

; A fresh replay with stale data behind count zero must draw no trace.
	sub.b r0l, r0l
	mov.b r0l, @filled:24
	mov.b r0l, @path:24
	draw
	check 0, 141, 2		; unknown path
	check 4, 14, 0
	check 5, 82, 64

; All readings invalid, and then a malformed count. No stale readouts.
	mov.b #5, r4l
	mov.l #record, er1
	mov.b #41, r0l
	mov.b r0l, @filled:24
	mov.b #255, r0h
.Lwipe:
	mov.b r0h, @er1
	adds #1, er1
	dec.b r0l
	bne .Lwipe
	draw
	check 2, 34, 127	; NO VALID SAMPLES
	check 5, 0, 0
	check 5, 82, 0
	mov.b #6, r4l
	mov.b #255, r0l
	mov.b r0l, @filled:24
	draw
	check 2, 34, 127
	sub.l er0, er0
	rts
.Lfail:
	mov.b r4l, r0l
	rts
