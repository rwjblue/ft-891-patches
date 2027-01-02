; Permanent CAT FK v1 identities for MODS pages and tools (code -> ",KIND:ID;").
; Never recycle or renumber a code, even after retiring a provider (e.g. 0xa6 TOOL:ECO).
; Shared by softkey-pages (FKA1/FKH1) and menu-favorites (FAV and MULTI,SHIFT).
	.macro MODS_IDENTITIES_TABLE label
\label:
	.byte 0xa0
	.asciz ",PAGE:MODS;"
	.byte 0xa1
	.asciz ",TOOL:QTUNE;"
	.byte 0xa2
	.asciz ",TOOL:SWEEP;"
	.byte 0xa3
	.asciz ",TOOL:PROFL;"
	.byte 0xa4
	.asciz ",TOOL:PLOT;"
	.byte 0xa5
	.asciz ",TOOL:PWR;"
	.byte 0xa6
	.asciz ",TOOL:ECO;"
	.byte 0xa7
	.asciz ",TOOL:CWDEC;"
	.byte 0xa8
	.asciz ",TOOL:MODE;"
	.byte 0xa9
	.asciz ",TOOL:WSPR;"
	.byte 0xaa
	.asciz ",TOOL:SMAT;"
	.byte 0xab
	.asciz ",TOOL:EQ;"
	.byte 0xac
	.asciz ",TOOL:PARK;"
	.byte 0
	.endm
