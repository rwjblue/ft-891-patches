; AUTO-GENERATED from patches/menu-favorites/shift-labels.toml.
; Do not edit by hand — run `mise run gen-menu-labels`.
;
; 159 x 3-char original Shift-preview mnemonics for FT-891 menus 01-01..18-03
; (477 bytes + 1 pad byte = 478 bytes even-aligned in .rodata), plus a shared
; 6-byte soft-key label formatter macro.

; Write [hdr, c0, c1, c2, ' ', ' '] to @er2 for menu index r0l (0..158).
; Clobbers: er0, r1h. Preserves: r1l, er2..er6, sp.
.macro MENU_ABBR_WRITE_SOFTKEY hdr
	mov.b	#3, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#fav_menu_abbr_table, er0
	mov.b	#\hdr, r1h
	mov.b	r1h, @er2
	mov.b	@er0+, r1h
	mov.b	r1h, @(1:16, er2)
	mov.b	@er0+, r1h
	mov.b	r1h, @(2:16, er2)
	mov.b	@er0, r1h
	mov.b	r1h, @(3:16, er2)
	mov.w	#0x2020, r0
	mov.w	r0, @(4:16, er2)
.endm

	.section .rodata
	.align 2

	.global fav_menu_abbr_table
fav_menu_abbr_table:
	; 01-01..01-03 (3)
	.ascii "AGFAGMAGS"
	; 02-01..02-07 (7)
	.ascii "CTRBKLDIMDTXPKHZLDPOP"
	; 03-01..03-02 (2)
	.ascii "DVRDVT"
	; 04-01..04-11 (11)
	.ascii "KEYD/DWGTBCNNUMCNOCM1CM2CM3CM4"
	.ascii "CM5"
	; 05-01..05-20 (20)
	.ascii "NBWNBRNBLBEPRFSCATCTORTSMGPFMS"
	.ascii "RECATAQSPTOTMSCMSRREFCLRAPOFAN"
	; 06-01..06-07 (7)
	.ascii "AMLAMSAMHAMKAMMAMOAPT"
	; 07-01..07-13 (13)
	.ascii "CWLCWSCWHCWKCWOCWACWBBKTBKDSHP"
	.ascii "CWFPCKQSK"
	; 08-01..08-12 (12)
	.ascii "DATPSKODSOSHDTLDTSDTHDTKDINDPT"
	.ascii "DTODBF"
	; 09-01..09-06 (6)
	.ascii "FMMFMOPKPR28R50DCP"
	; 10-01..10-11 (11)
	.ascii "RTLRLSRTHRTKRSPRRXRTXRTORSFRMK"
	.ascii "RBF"
	; 11-01..11-09 (9)
	.ascii "SBLSBSSBHSBKSBMSBOBFOSBPBPF"
	; 12-01..12-04 (4)
	.ascii "APWCNLCNWNTW"
	; 13-01..13-02 (2)
	.ascii "SCCSPN"
	; 14-01..14-07 (7)
	.ascii "QDLSSTASTFSTDSTACHFCH"
	; 15-01..15-18 (18)
	.ascii "E1FE1LE1WE2FE2LE2WE3FE3LE3WP1F"
	.ascii "P1LP1WP2FP2LP2WP3FP3LP3W"
	; 16-01..16-23 (23)
	.ascii "HSPAMPHFP6SP6AP6PWMICAMCFMCDMC"
	.ascii "SDGADGFDGDDGTUNVXSVXGVXDAVXDVG"
	.ascii "DVDADVEMG"
	; 17-01 (1)
	.ascii "RST"
	; 18-01..18-03 (3)
	.ascii "VMNVDPVLC"
	.byte 0x00			; pad to even length (478 B)
	.text
