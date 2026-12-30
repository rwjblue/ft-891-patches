; Shared H8SX helper to resolve byte 43 (tuner path) of the 44-byte SWR record.
;
; Original code (MIT). Included via `.include "include/swr_tuner_path.inc"`
; (assembled with `-I <repo_root>`). Keep in lockstep with
; include/swr_tuner_path.h.
;
; ---------------------------------------------------------------------------
; SWR_DEFINE_TUNER_PATH [label]
;   Maps live MAIN 01-10 tuner state to the 44-byte plot record path byte:
;     menu_tuner_select & 7 == 0 (OFF) or 3 (LAMP) -> 4 (TNR OFF)
;     menu_tuner_select & 7 == 2 (ATAS)            -> 3 (ATAS)
;     menu_tuner_select & 7 == 1 (EXTERNAL):
;       tuner bit 4 == 0 (no FC-50 detected)       -> 0 (TNR ?)
;       tuner bit 4 == 1, tuner_active bit 0 == 0  -> 1 (TNR BYP)
;       tuner bit 4 == 1, tuner_active bit 0 == 1  -> 2 (TNR IN)
;     other values (4..7)                          -> 0 (TNR ?)
;
;   Output:    r0h = 0..4
;   Clobbers:  r0h
;   Preserves: r0l, e0, er1..er6, sp
;   Symbols:   tuner_select (0xff8e09), tuner (0xff2027), tuner_active (0xff202b)
; ---------------------------------------------------------------------------
.macro SWR_DEFINE_TUNER_PATH label=swr_tuner_path
	.text
	.align 2
\label:
	mov.b	@tuner_select:24, r0h
	and.b	#0x07, r0h
	beq	.Lstp_off_\@:8
	cmp.b	#3, r0h
	beq	.Lstp_off_\@:8
	cmp.b	#2, r0h
	beq	.Lstp_atas_\@:8
	cmp.b	#1, r0h
	bne	.Lstp_unk_\@:8
	btst	#4, @tuner:24
	beq	.Lstp_unk_\@:8
	mov.b	#1, r0h
	btst	#0, @tuner_active:24
	beq	.Lstp_done_\@:8
	inc.b	r0h
	rts
.Lstp_atas_\@:
	mov.b	#3, r0h
	rts
.Lstp_off_\@:
	mov.b	#4, r0h
	rts
.Lstp_unk_\@:
	sub.b	r0h, r0h
.Lstp_done_\@:
	rts
.endm
