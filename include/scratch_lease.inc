; Shared H8SX helper for Scratch-Bus lease finish/wipe/confirm teardown.
;
; Original code (MIT). Included via `.include "include/scratch_lease.inc"`
; (assembled with `-I <repo_root>`).

; ---------------------------------------------------------------------------
; SCRATCH_LEASE_DEFINE_CLOSE close_label, discard_label, lease_sym, words_count
;   `close_label`:
;     Loads @\lease_sym:24; if 0 returns er0 = 0 (Z set).
;     Calls finish(lease, r1l=0), then inspect(lease). If state != 3,
;     returns er0 = 0 (Z set). Otherwise falls through to `discard_label`.
;   `discard_label`:
;     Input: er1 = lease buffer pointer returned by inspect(lease) == 3.
;     Zeroes `words_count` 32-bit longs at @er1 and tail-calls confirm(lease).
;
;   Clobbers:  er0..er2 (plus finish/inspect/confirm contract)
;   Preserves: er4..er6, sp
;   Symbols:   \lease_sym, finish, inspect, confirm
; ---------------------------------------------------------------------------
.macro SCRATCH_LEASE_DEFINE_CLOSE close_label=scratch_lease_close, discard_label=scratch_lease_discard, lease_sym=lease, words_count=13
	.text
	.align 2
\close_label:
	mov.l	@\lease_sym:24, er0
	beq	.Lslc_fail_\@:8
	sub.b	r1l, r1l
	jsr	@finish:24
	mov.l	@\lease_sym:24, er0
	jsr	@inspect:24
	cmp.l	#3, er0
	bne	.Lslc_fail_\@:8
\discard_label:
	sub.l	er0, er0
	mov.b	#\words_count, r2l
.Lslc_wipe_\@:
	mov.l	er0, @er1
	adds	#4, er1
	dec.b	r2l
	bne	.Lslc_wipe_\@:8
	mov.l	@\lease_sym:24, er0
	jmp	@confirm:24
.Lslc_fail_\@:
	sub.l	er0, er0
	rts
.endm
