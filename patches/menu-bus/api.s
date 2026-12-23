; Fixed 20-byte MBH1 helper jump table at 0x51188..0x5119b
; (immediately after "MBB1" at 0x51180 and "MBH1" at 0x51184).
	.h8300sx
	.section .text
	.align 2
	.global mb_api_live_to_slot, mb_api_slot_to_live, mb_api_get_desc
	.global mb_api_step_and_commit, mb_api_format_toast
mb_api_live_to_slot:
	jmp	@_mb_api_live_to_slot:24
mb_api_slot_to_live:
	jmp	@_mb_api_slot_to_live:24
mb_api_get_desc:
	jmp	@_mb_api_get_desc:24
mb_api_step_and_commit:
	jmp	@_mb_api_step_and_commit:24
mb_api_format_toast:
	jmp	@_mb_api_format_toast:24
