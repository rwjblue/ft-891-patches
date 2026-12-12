; FT-891 MAIN 01-10: Fixed-address ASCII slots for patches/build-version.
;
; Placed in its own pure-.rodata region at 0x43000..0x4309F (160 bytes) so the
; byte offsets remain permanent and immune to code-size changes in entry.s:
;
;   0x43000 (10 B) : _bv_menu_slot       Menu 18-01 MAIN (DDD-MMMMMM, space-padded)
;   0x4300A ( 2 B) : padding             0x00, 0x00
;   0x4300C (20 B) : _bv_ver_line1_slot  "MAIN:" + 15-byte 0x71 code (0x43011..0x4301F)
;   0x43020 (128 B): _bv_cat_vs_slot     NUL-terminated CAT VS; reply (max 127 B + NUL)

	.h8300sx
	.section .rodata
	.align 2

	.global _bv_menu_slot
_bv_menu_slot:
	.ascii	"000-000000"		; 10 bytes (0x43000..0x43009)
	.byte	0x00, 0x00		;  2 bytes alignment pad (0x4300A..0x4300B)

	.global _bv_ver_line1_slot
_bv_ver_line1_slot:
	.ascii	"MAIN:"			;  5 bytes prefix (0x4300C..0x43010)
	.global _bv_ver_code_slot
_bv_ver_code_slot:
	.ascii	"000-000000+0000"	; 15 bytes spliceable code (0x43011..0x4301F)

	.global _bv_cat_vs_slot
_bv_cat_vs_slot:
	.ascii	"VS000-000000,0000,stock;" ; 24 bytes default reply (0x43020..0x43037)
	.space	128 - 24, 0x00		; NUL-padded to 128 bytes (0x43020..0x4309F)
