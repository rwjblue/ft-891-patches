; FKM2 fixed 12-byte jump table at 0x46a00 (after FKM2 marker at 0x469fc).
; Implementations live in menubus.s so 0x46a00 stays within the 0x46a00..0x46bf4 gap.
;   +0 (0x46a00): fk_multi_valid — R0L = encoded entry (R0H = slot_k if 0xf0), Z set if denied.
;   +4 (0x46a04): fk_multi_owner — R1H = validated entry, 0xf0 (R1L = slot_k), or 0xff (read).
;   +8 (0x46a08): fk_multi_bind  — R1H = validated MODS code (0xa5).
	.h8300sx
	.text
	.align 2
	.global fk_multi_valid, fk_multi_owner, fk_multi_bind
fk_multi_valid:
	jmp @fk_multi_valid_impl:24
fk_multi_owner:
	jmp @fk_multi_owner_impl:24
fk_multi_bind:
	jmp @fk_multi_bind_impl:24
