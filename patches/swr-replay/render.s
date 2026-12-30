; Shared PANEL renderer. Direct replay calls use the fixed synthetic grid.
; Layout 10: PLT1 = fixed 5 kHz; PLT2 adds the step in whole kHz at +7.
; er0 = LCD, er1 = 44-byte record, er4..er6 preserved.
	.h8300sx
	.text
	.global _swr_render

	.macro label offset, name
	mov.l er6, er0
	add.l #\offset, er0
	mov.l #\name, er1
	bsr .Ltext:16
	.endm

	.global _swr_layout
_swr_layout:
	mov.b @grid+1:24, r0l
	cmp.b #10, r0l
	bne .Lstock
	mov.l @grid+3:24, er0
	cmp.l #0x53494d31, er0       ; SIM1
	beq .Lsim_grid
	mov.w #5, r3
	cmp.l #0x504c5431, er0       ; PLT1
	beq .Lcheck_base
	cmp.l #0x504c5432, er0       ; PLT2
	bne .Lstock
	mov.b @grid+7:24, r3l
	cmp.b #1, r3l
	blo .Lstock
	cmp.b #5, r3l
	bhi .Lstock
.Lcheck_base:
	mov.w @grid+63:24, r2
	cmp.w #1000, r2
	blo .Lstock
	cmp.w #56000, r2
	bhi .Lstock
	mov.l #framebuffer, er0
	mov.l #grid+65, er1
	bra .Lrender
.Lstock:
	jmp @layout:24
.Lsim_grid:
	mov.l #framebuffer, er0
	mov.l #grid+65, er1
_swr_render:
	mov.w #5, r3
	sub.w r2, r2
.Lrender:
	mov.l er4, @-er7
	mov.l er5, @-er7
	mov.l er6, @-er7
	mov.w r3, @-er7            ; kHz per slot, also selects the span label
	mov.w r2, @-er7            ; zero only for replay
	mov.l er0, er6
	mov.l er1, er5
	sub.l er1, er1
	; Keep the per-frame cost down so PANEL can service display ACKs
	; while a sweep is updating the graph.
	mov.b #60, r2l
.Lclear:
	.rept 4
	mov.l er1, @er0+
	.endr
	dec.b r2l
	bne .Lclear
	mov.w @er7, r0
	beq .Lsim_header
	; grid+2 selects the source label
	mov.b @grid+2:24, r0l
	cmp.b #0x54, r0l
	beq .Lrunning
	cmp.b #0x55, r0l
	beq .Lloop
	cmp.b #0x56, r0l
	beq .Lloop
	cmp.b #0x57, r0l
	beq .Lpaused
	cmp.b #0x53, r0l
	bne .Lman_header
	label 2, .Lauto
	bra .Lheader
.Lrunning:
	label 2, .Lrun
	bra .Lheader
.Lloop:
	label 2, .Lrpt
	bra .Lheader
.Lpaused:
	label 2, .Lpause
	bra .Lheader
.Lman_header:
	label 2, .Lmanual
	bra .Lheader
.Lsim_header:
	label 2, .Lsim
.Lheader:
	mov.l er6, er0
	mov.b #21, r1l
	bsr .Linvert:16
	label 25, .Lswr
	mov.w @(2,er7), r1
	mov.b #8, r1h
	mulxu.b r1h, r1
	extu.l er1
	add.l #.Lspans-8, er1
	mov.l er6, er0
	add.l #49, er0
	bsr .Ltext:16
	mov.b @(43,er5), r0l
	cmp.b #3, r0l
	bne .Ltuner_prefix
	label 135, .Latas
	bra .Lscan
.Ltuner_prefix:
	cmp.b #4, r0l
	bls .Lpath_ok
	sub.b r0l, r0l
.Lpath_ok:
	mov.b r0l, r3l
	label 117, .Ltuner
	mov.b r3l, r1l
	extu.w r1
	shll.w #2, r1
	extu.l er1
	add.l #.Lpaths, er1
	mov.l er6, er0
	add.l #141, er0
	bsr .Ltext:16

; Highest valid sample selects the scale. Keep the first minimum on ties.
.Lscan:
	mov.b @(41,er5), r3h
	cmp.b #41, r3h
	bhi .Lempty:16
	mov.w #0xff00, r0	; best value / max
	sub.w r1, r1		; flags: bit 0 gap, bit 1 tie
	mov.b #0xff, r3l	; best index
	sub.b r4l, r4l
	mov.l er5, er2
.Lfind:
	cmp.b r3h, r4l
	beq .Lfound
	mov.b @er2+, r1l
	cmp.b #10, r1l
	blo .Lgap
	cmp.b #99, r1l
	bhi .Lgap
	cmp.b r0l, r1l
	bls .Lmin
	mov.b r1l, r0l
.Lmin:
	cmp.b r0h, r1l
	bhi .Ladvance
	beq .Ltie
	mov.b r1l, r0h
	mov.b r4l, r3l
	bclr #1, r1h
	bra .Ladvance
.Ltie:
	bset #1, r1h
	bra .Ladvance
.Lgap:
	bset #0, r1h
.Ladvance:
	inc.b r4l
	bra .Lfind
.Lfound:
	mov.b #1, r3h
	cmp.b #30, r0l
	bls .Lstatus
	mov.b #2, r3h
	cmp.b #50, r0l
	bls .Lstatus
	mov.b #5, r3h
.Lstatus:
	; A moving sweep mixes new points with the previous pass. Don't
	; advertise a minimum until MAIN reports a complete pass.
	mov.w @er7, r2
	beq .Lnormal_status
	mov.b @grid+2:24, r2l
	cmp.b #0x54, r2l
	beq .Laxes
	cmp.b #0x55, r2l
	beq .Laxes
	cmp.b #0x56, r2l
	bne .Lnormal_status
	label 91, .Lrx              ; still armed for repeat, not frozen
	cmp.b #0xff, r3l
	beq .Lempty:16
	bra .Laxes
.Lnormal_status:
	cmp.b #41, r4l
	bne .Lpartial
	cmp.b #0xff, r3l
	beq .Lempty:16
	btst #0, r1h
	beq .Lchecktie
	label 91, .Lgaps
	bra .Laxes
.Lchecktie:
	btst #1, r1h
	beq .Laxes
	label 91, .Lties
	bra .Laxes
.Lpartial:
	label 91, .Lrun
	label 862, .Lreplay

; Four page strips at the left edge and a dotted mid-scale reference.
.Laxes:
	mov.l #.Laxis1, er1
	cmp.b #1, r3h
	beq .Lcopy
	mov.l #.Laxis2, er1
	cmp.b #2, r3h
	beq .Lcopy
	mov.l #.Laxis5, er1
.Lcopy:
	mov.l er6, er0
	add.l #160, er0
	mov.b #4, r2h
.Lpage:
	mov.b #12, r2l
.Lcol:
	mov.b @er1+, r4l
	mov.b r4l, @er0
	adds #1, er0
	dec.b r2l
	bne .Lcol
	add.l #148, er0
	dec.b r2h
	bne .Lpage
	mov.w #0x170e, r0	; y=23, x=14
.Lguide:
	bsr .Lpixel:16
	add.b #4, r0l
	cmp.b #154, r0l
	bls .Lguide

; 41 columns spread over 140 intervals. A missing value breaks the line.
	mov.w #0xff00, r4	; previous row / index
.Lpoint:
	mov.b @(41,er5), r0l
	cmp.b r0l, r4l
	beq .Lmarkers:16
	mov.b r4l, r0l
	bsr .Lcoord:16		; r0l = x, r0h = raw sample
	cmp.b #10, r0h
	blo .Lbreak
	cmp.b #99, r0h
	bhi .Lbreak
	mov.b r0h, r1l
	add.b #-10, r1l
	mov.b r3h, r1h
	shlr.b r1h
	add.b r1h, r1l
	extu.w r1
	divxu.b r3h, r1
	mov.b #33, r0h
	sub.b r1l, r0h
	cmp.b #0xff, r4h
	beq .Lsingle
; Fill to the midpoint of each interval, then bridge any vertical jump.
	mov.w r0, r1
	add.b #-3, r0l
	btst #0, r4l
	bne .Lbridge
	mov.b r4h, r0h
	bsr .Lpixel:16
	inc.b r0l
.Lbridge:
	mov.b r4h, r0h
	bsr .Lpixel:16
	inc.b r0l
.Lvertical:
	bsr .Lpixel:16
	cmp.b r1h, r0h
	beq .Ltail
	blo .Ldown
	dec.b r0h
	bra .Lvertical
.Ldown:
	inc.b r0h
	bra .Lvertical
.Ltail:
	inc.b r0l
	cmp.b r1l, r0l
	bhi .Lnext
	bsr .Lpixel:16
	bra .Ltail
.Lsingle:
	bsr .Lpixel:16
	bra .Lnext
.Lbreak:
	mov.b #0xff, r0h
.Lnext:
	mov.b r0h, r4h
; Mark only a completed, valid cursor sample. The dashed line alone can
; point into a gap, but must not suggest a reading there.
	cmp.b #0xff, r4h
	beq .Lstep
	mov.b @(42,er5), r1l
	cmp.b r4l, r1l
	bne .Lstep
	mov.b @(41,er5), r1l
	cmp.b #41, r1l
	bne .Lstep
	mov.b r4l, r0l
	bsr .Lcoord:16
	mov.b r4h, r0h
	dec.b r0h
	dec.b r0l
	mov.b #3, r1l
.Ldot:
	bsr .Lpixel:16
	inc.b r0l
	bsr .Lpixel:16
	inc.b r0l
	bsr .Lpixel:16
	add.b #-2, r0l
	inc.b r0h
	dec.b r1l
	bne .Ldot
.Lstep:
	inc.b r4l
	bra .Lpoint:16

.Lmarkers:
	cmp.b #41, r4l
	bne .Ldone:16
	mov.w @er7, r0
	beq .Llow_marker
	mov.b @grid+2:24, r0l
	cmp.b #0x54, r0l
	beq .Lmarker
	cmp.b #0x55, r0l
	beq .Lmarker
.Llow_marker:
	mov.b r3l, r0l
	bsr .Lcoord:16
	mov.b #36, r0h
	mov.b #1, r1l
	bsr .Ltriangle:16
	mov.w @er7, r0
	beq .Lsim_min
	label 800, .Llow
	bra .Lbest
.Lsim_min:
	label 800, .Lminimum
.Lbest:
	mov.b r3l, r0l
	mov.l #825, er1
	bsr .Lreading:16
.Lmarker:
	mov.b @(42,er5), r4l
	cmp.b #40, r4l
	bhi .Ldone:16
	mov.b r4l, r0l
	bsr .Lcoord:16
	mov.b #11, r0h
	mov.b #0xff, r1l
	bsr .Ltriangle:16
	mov.b #13, r0h
.Lcursor:
	bsr .Lpixel:16
	add.b #3, r0h
	cmp.b #34, r0h
	blo .Lcursor
.Lcursor_label:
	label 880, .Lcur
	mov.l er6, er0
	add.l #879, er0
	mov.b #25, r1l
	bsr .Linvert:16
	mov.b r4l, r0l
	mov.l #906, er1
	bsr .Lreading:16
	bra .Ldone
.Lempty:
	label 354, .Lnone
	mov.w @er7, r0
	beq .Ldone
	mov.b @(42,er5), r4l
	cmp.b #40, r4l
	bls .Lcursor_label:16
.Ldone:
	adds #4, er7
	mov.l @er7+, er6
	mov.l @er7+, er5
	mov.l @er7+, er4
	rts

.Lcoord:
	extu.w r0
	extu.l er0
	mov.l er0, er1
	add.l er5, er1
	mov.b #7, r0h
	mulxu.b r0h, r0
	shlr.w r0
	add.b #14, r0l
	mov.b @er1, r0h
	rts

; Draw a triangle from its tip. r1l is the row direction (+1 or -1).
.Ltriangle:
	mov.b #1, r1h
.Lstripe:
	mov.w r1, @-er7
	mov.w r0, @-er7
.Lstripepixel:
	bsr .Lpixel:16
	inc.b r0l
	dec.b r1h
	bne .Lstripepixel
	mov.w @er7+, r0
	mov.w @er7+, r1
	cmp.b #5, r1h
	beq .Lreturn
	add.b #2, r1h
	dec.b r0l
	add.b r1l, r0h
	bra .Lstripe
.Lreturn:
	add.b #2, r0l
	rts

; Set (r0l, r0h); preserve the coordinates and r1.
.Lpixel:
	mov.l er1, @-er7
	mov.b r0h, r2l
	shlr.b #2, r2l
	shlr.b r2l
	mov.b #160, r2h
	mulxu.b r2h, r2
	extu.l er2
	mov.b r0l, r1l
	extu.w r1
	add.w r1, r2
	add.l er6, er2
	mov.b @er2, r1l
	bset r0h, r1l
	mov.b r1l, @er2
	mov.l @er7+, er1
	rts

; Format the selected frequency and the exact indicated ratio, not a
; conversion back from screen coordinates. Leave rejected samples as ---.
.Lreading:
	add.l er6, er1
	mov.l er1, @-er7
	sub.l #12, er7
	mov.b r0l, r2l
	extu.w r2
	extu.l er2
	add.l er5, er2
	mov.b @(23,er7), r0h       ; low byte of saved step word
	mulxu.b r0h, r0
	mov.w @(20,er7), r1       ; locals + saved dest + return PC
	bne .Lbase
	mov.w #14050, r1
.Lbase:
	add.w r1, r0
	mov.w #10, r1
	; Use word division: 56,200 / 10 doesn't fit a byte.
	.macro digit position
	extu.l er0
	divxu.w r1, er0
	mov.w e0, r1
	add.b #48, r1l
	mov.b r1l, @(\position,er7)
	mov.w #10, r1
	.endm
	digit 5
	digit 4
	digit 3
	digit 1
	digit 0
	mov.b #46, r0l
	mov.b r0l, @(2,er7)
	mov.l #0x202d2d2d, er0
	mov.l er0, @(6,er7)
	sub.b r0l, r0l
	mov.b r0l, @(10,er7)
	mov.b @er2, r0l
	cmp.b #10, r0l
	blo .Lprint
	cmp.b #99, r0l
	bhi .Lprint
	extu.w r0
	divxu.b r1l, r0
	add.w #0x3030, r0
	mov.b r0l, @(7,er7)
	mov.b r0h, @(9,er7)
	mov.b #46, r0l
	mov.b r0l, @(8,er7)
.Lprint:
	mov.l @(12,er7), er0
	mov.l er7, er1
	bsr .Ltext:16
	add.l #16, er7
	rts

.Linvert:
.Lflip:
	mov.b @er0, r1h
	not.b r1h
	mov.b r1h, @er0
	adds #1, er0
	dec.b r1l
	bne .Lflip
	rts

; Page-aligned text. Only internal strings and decimal digits reach here.
.Ltext:
	mov.l er3, @-er7
.Lchar:
	mov.b @er1+, r2l
	beq .Lendtext
	cmp.b #32, r2l
	beq .Lspace
	mov.b #5, r3h
	cmp.b #46, r2l
	bne .Lglyph
	mov.b #2, r3h
.Lglyph:
	add.b #-45, r2l
	mov.b #5, r2h
	mulxu.b r2h, r2
	extu.l er2
	add.l #.Lfont, er2
.Lstroke:
	mov.b @er2+, r3l
	mov.b r3l, @er0
	adds #1, er0
	dec.b r3h
	bne .Lstroke
	adds #1, er0
	bra .Lchar
.Lspace:
	adds #4, er0
	bra .Lchar
.Lendtext:
	mov.l @er7+, er3
	rts

	.section .rodata
.Lauto: .asciz "AUT"
.Lrpt: .asciz "RPT"
.Lmanual: .asciz "MAN"
.Llow: .asciz "<LOW"
.Lsim:	.asciz "SIM"
.Lswr:	.asciz "SWR"
.Lrx:	.asciz "RX"
.Lpause: .asciz "PAU"
.Lspans:                         ; 8 bytes per label
	.ascii "40KHZ\0\0\0"
	.ascii "80KHZ\0\0\0"
	.ascii "120KHZ\0\0"
	.ascii "160KHZ\0\0"
	.ascii "200KHZ\0\0"
.Ltuner:	.asciz "TNR"
.Latas:	.asciz "ATAS"
.Lpaths:                         ; 4 bytes per label (path 3 renders ATAS above)
	.ascii "?\0\0\0"
	.ascii "BYP\0"
	.ascii "IN\0\0"
	.ascii "?\0\0\0"
	.ascii "OFF\0"
.Lgaps:	.asciz "GAP"
.Lties:	.asciz "TIE"
.Lrun:	.asciz "RUN"
.Lreplay:	.asciz "REPLAY"
.Lminimum:	.asciz "<MIN"
.Lcur:	.asciz ">CUR"
.Lnone:	.asciz "NO VALID SAMPLES"

; Original sketch font, vertical columns (bit 0 at top), ASCII '-' to 'Z'.
.Lfont:
	.byte 8,8,8,8,8	; -
	.byte 96,96,0,0,0	; .
	.byte 0,0,0,0,0	; /
	.byte 62,65,65,65,62	; 0
	.byte 0,66,127,64,0	; 1
	.byte 66,97,81,73,70	; 2
	.byte 65,73,73,73,54	; 3
	.byte 24,20,18,127,16	; 4
	.byte 79,73,73,73,49	; 5
	.byte 62,73,73,73,48	; 6
	.byte 1,113,9,5,3	; 7
	.byte 54,73,73,73,54	; 8
	.byte 6,73,73,73,62	; 9
	.byte 0,0,0,0,0	; :
	.byte 0,0,0,0,0	; ;
	.byte 16,24,28,24,16	; < (up triangle, matches LOW marker)
	.byte 0,0,0,0,0	; =
	.byte 4,12,28,12,4	; > (down triangle, matches CUR marker)
	.byte 2,1,81,9,6	; ?
	.byte 0,0,0,0,0	; @
	.byte 126,9,9,9,126	; A
	.byte 127,73,73,73,54	; B
	.byte 62,65,65,65,65	; C
	.byte 127,65,65,65,62	; D
	.byte 127,73,73,73,65	; E
	.byte 127,9,9,9,1	; F
	.byte 62,65,65,73,121	; G
	.byte 127,8,8,8,127	; H
	.byte 0,65,127,65,0	; I
	.byte 48,64,65,63,1	; J
	.byte 127,8,20,34,65	; K
	.byte 127,64,64,64,64	; L
	.byte 127,2,12,2,127	; M
	.byte 127,2,4,8,127	; N
	.byte 62,65,65,65,62	; O
	.byte 127,9,9,9,6	; P
	.byte 62,65,81,33,94	; Q
	.byte 127,9,25,41,70	; R
	.byte 70,73,73,73,49	; S
	.byte 1,1,127,1,1	; T
	.byte 63,64,64,64,63	; U
	.byte 31,32,64,32,31	; V
	.byte 63,64,56,64,63	; W
	.byte 99,20,8,20,99	; X
	.byte 3,4,120,4,3	; Y
	.byte 97,81,73,69,67	; Z

; Labels 3/2/1, 5/3/1 and 11/6/1, 12 columns x 4 LCD pages.
.Laxis1:
	.byte 4,36,36,36,216,0,0,0,0,0,0,0
	.byte 33,17,17,145,96,0,0,0,0,0,0,0
	.byte 4,134,197,4,4,0,0,0,0,0,0,0
	.byte 0,16,31,16,0,0,0,0,0,0,0,0
.Laxis2:
	.byte 60,36,36,36,196,0,0,0,0,0,0,0
	.byte 17,145,145,145,96,0,0,0,0,0,0,0
	.byte 4,132,196,4,3,0,0,0,0,0,0,0
	.byte 0,16,31,16,0,0,0,0,0,0,0,0
.Laxis5:
	.byte 0,8,252,0,0,0,0,8,252,0,0,0
	.byte 224,145,145,145,0,0,0,1,1,1,0,0
	.byte 3,132,196,4,3,0,0,0,0,0,0,0
	.byte 0,16,31,16,0,0,0,0,0,0,0,0
