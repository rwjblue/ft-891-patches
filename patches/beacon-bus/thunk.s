; High-cave (>= 0x40000) bus callback trampolines for patches/beacon-bus.
; display-bus and key-bus contracts validate callback pointers against
; [0x40000, 0x60000); these 12 bytes at 0x59040..0x5904B jump directly to
; _bb_display, _bb_modal_key, and _bb_turn in the MAIN low cave.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.text
	.align 2
	.global _bb_display_thunk
	.global _bb_modal_key_thunk
	.global _bb_turn_thunk

_bb_display_thunk:
	jmp	@_bb_display:24
_bb_modal_key_thunk:
	jmp	@_bb_modal_key:24
_bb_turn_thunk:
	jmp	@_bb_turn:24
