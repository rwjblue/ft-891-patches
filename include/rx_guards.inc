; Shared table-driven H8SX RX / normal-screen / idle safety guard walker
; and composable .rodata guard-table fragments.
;
; Original code (MIT). Included via `.include "include/rx_guards.inc"`
; (assembled with `-I <repo_root>`). Patches stay independently installable at
; runtime while sharing one audited walker and canonical guard bitmasks.

; ---------------------------------------------------------------------------
; RX_GUARD_ENTRY sym, mask
;   Emit one 4-byte packed table entry: top byte = bitmask, low 24 bits = sym.
;   Terminate every table with RX_GUARD_END (.byte 0).
; ---------------------------------------------------------------------------
.macro RX_GUARD_ENTRY sym, mask
	.long	\sym + ((\mask) << 24)
.endm

.macro RX_GUARD_END
	.byte	0
.endm

; ---------------------------------------------------------------------------
; RX_GUARD_DEFINE_WALKER [label]
;   Walk a 0-terminated table of RX_GUARD_ENTRY records at er2.
;
;   Input:     er2 = pointer to .rodata guard table
;   Output:    r0l = 1 (Z clear) iff (mem[addr] & mask) == 0 for every entry,
;              else r0l = 0 (Z set).
;   Clobbers:  er0, er2, er3
;   Preserves: er1, er4..er6, sp
; ---------------------------------------------------------------------------
.macro RX_GUARD_DEFINE_WALKER label=rx_guard_walk
	.text
	.align 2
\label:
	mov.b	@er2, r0l
	beq	.Lrxg_ok_\@:8
	mov.l	@er2+, er3
	and.l	#0x00ffffff, er3
	mov.b	@er3, r0h
	and.b	r0l, r0h
	beq	\label:8
	sub.b	r0l, r0l
	rts
.Lrxg_ok_\@:
	mov.b	#1, r0l
	rts
.endm

; ---------------------------------------------------------------------------
; RX_GUARD_CALL_PRESERVE_ER23 table, [walker]
;   Invoke walker on `table` while preserving er1..er6 (only clobbers er0).
;   Sets Z according to r0l (Z clear = 1 safe, Z set = 0 blocked).
; ---------------------------------------------------------------------------
.macro RX_GUARD_CALL_PRESERVE_ER23 table, walker=rx_guard_walk
	stm.l	er2-er3, @-er7
	mov.l	#\table, er2
	bsr	\walker:16
	ldm.l	@er7+, er2-er3
	mov.b	r0l, r0l
.endm

; ---------------------------------------------------------------------------
; Composable .rodata guard fragments (canonical stock symbol names):
; ---------------------------------------------------------------------------

; 6-entry TX / carrier / PTT idle block:
.macro RX_GUARDS_TX_IDLE
	RX_GUARD_ENTRY wait_display_flags, 0x80
	RX_GUARD_ENTRY tx_rx_seq_state, 0xff
	RX_GUARD_ENTRY mox_flags, 0xf8
	RX_GUARD_ENTRY cw_spot_flags, 0x02
	RX_GUARD_ENTRY cat_control_flags, 0x80
	RX_GUARD_ENTRY io_phdr, 0x04
.endm

; 3-entry core modal-screen block (special/Version Info, Mem/QMB list, CW edit):
.macro RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY panel_special_mode_flags, 0x82
	RX_GUARD_ENTRY panel_list_screen_flags, 0x90
	RX_GUARD_ENTRY cw_edit_and_list_flags, 0x80
.endm

; 5-entry full normal-screen base (chord base + scope + Memory Temp list):
.macro RX_GUARDS_SCREEN_BASE
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY tuner_active_flags, 0x02
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x40
.endm

; 7-entry background activity / test / tuner / ATAS busy block:
.macro RX_GUARDS_BG_BUSY
	RX_GUARD_ENTRY cw_mem_play_rec_flags, 0x60
	RX_GUARD_ENTRY dvs_status_flags, 0xc0
	RX_GUARD_ENTRY cw_spot_flags, 0x04
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY scan_status_flags, 0x80
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
.endm

; Direct frequency entry guard (quick_dial_rounding_flags bit 6 = 0x40):
; Stock direct-frequency entry sets bit 6 without setting panel_popup_screen_flags.
.macro RX_GUARD_DIRECT_FREQ
	RX_GUARD_ENTRY quick_dial_rounding_flags, 0x40
.endm
