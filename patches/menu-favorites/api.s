; Optional MODS bind ABI (FBM1 at 0x43ff4). Immediately precedes FPW1 at 0x43ffc.
	.h8300sx
	.section .text
	.align 2
	.global fav_bind_mods_entry
fav_bind_mods_entry:
	jmp	@_fav_bind_mods:24
