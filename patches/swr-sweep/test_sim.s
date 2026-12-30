	.h8300sx
	.include "include/swr_math.inc"
	.bss
	.align 2
	.global frozen_a
frozen_a: .space 16
	.global frozen_b
frozen_b: .space 16
	.global frozen_c
frozen_c: .space 12
	.global lease
lease: .space 4
	.global phase, ticks
phase: .space 1
ticks: .space 1
	.global abort_scan
abort_scan: .space 1
	.global dial
dial: .space 1
	.global txb_active
txb_active: .space 1
	.global fp_active
fp_active: .space 1
	.global fp_cursor
fp_cursor: .space 1
	.global tx_abi
tx_abi: .space 4
	.global popup
popup: .space 1
	.global key_flags
key_flags: .space 1
	.global held
held: .space 4
	.global encoder
encoder: .space 1
	.global link_flags
link_flags: .space 1
	.global retries
retries: .space 1
	.global trigger
trigger: .space 1
	.global panel_test
panel_test: .space 1
	.global special
special: .space 1
	.global lists
lists: .space 1
	.global cw_edit
cw_edit: .space 1
	.global scan_flags
scan_flags: .space 1
	.global scope_state
scope_state: .space 1
	.global memory
memory: .space 1
	.global split
split: .space 1
	.global mode
mode: .space 74
	.global vfo
vfo: .space 106
	.global motion
motion: .space 1
	.global synth
synth: .space 1
	.global rx_hz
rx_hz: .space 4
	.global tx_hz
tx_hz: .space 4
	.global seq
seq: .space 1
	.global io_porti
io_porti: .space 1
	.global phdr
phdr: .space 1
	.global wait_flags
wait_flags: .space 1
	.global swr_flags
swr_flags: .space 1
	.global atas
atas: .space 1
	.global tuner
tuner: .space 1
	.global tuner_active
tuner_active: .space 1
	.global tuner_select
tuner_select: .space 1
	.global mode_flags
mode_flags: .space 1
	.global mox
mox: .space 1
	.global cat_flags
cat_flags: .space 1
	.global spot
spot: .space 1
	.global temp
temp: .space 1
	.global quick
quick: .space 1
	.global forward
forward: .space 1
	.global reflected
reflected: .space 1
	.global vco_band, lpf_band, power_group, cal_band
vco_band: .space 1
lpf_band: .space 1
power_group: .space 1
cal_band: .space 1
	.global scale_low, scale_mid, scale_high
scale_low: .space 1
scale_mid: .space 1
scale_high: .space 1
	.align 2
record: .space 64
provider_token: .space 4
provider_phase: .space 1
tx_owned: .space 1
tx_blanked: .space 1
tx_last_op: .space 2
loaded_vfo: .space 1
saved_a: .space 1
saved_b: .space 1
	.align 2
notice_buf: .space 110
	.text
	.global build_frame, acquire, inspect, finish, confirm, swr_sample
	.global tx_call, mark_dirty, beep_error, _main
acquire:
	mov.b @provider_phase:24, r3l
	bne .Lno_lease
	cmp.l #4000, er2
	bne .Lno_lease
	mov.l @provider_token:24, er0
	add.l #0x100, er0
	mov.b #5, r0l
	mov.l er0, @provider_token:24
	mov.b #2, r3l
	mov.b r3l, @provider_phase:24
	rts
inspect:
	mov.l @provider_token:24, er3
	cmp.l er3, er0
	bne .Lno_lease
	mov.l #record, er1
	sub.l er0, er0
	mov.b @provider_phase:24, r0l
	rts
.Lno_lease:
	sub.l er0, er0
	rts
finish:
	mov.b #3, r3l
	mov.b r3l, @provider_phase:24
	rts
confirm:
	; The real provider is checked in dual-MCU tests. Here require the
	; consumer to have wiped its old record before confirming teardown.
	mov.l @record:24, er3
	bne .Lno_lease
	mov.l @record+60:24, er3
	bne .Lno_lease
	mov.b r3l, @provider_phase:24
	mov.l #1, er0
	rts
	.global tx_ranges
tx_ranges:
	mov.w #5, r4
	mov.l #ranges, er2
	rts
ranges:
	.long 1800000,1819999, 7000000,7199999, 10100000,10149999
	.long 14000000,14349999, 18000000,55999999
	.global load_rx, load_a, load_b, flush_vfo, save_vfo
load_rx:
	btst #7, @split:24
	bne load_b
load_a:
	sub.b r0l, r0l
	mov.b r0l, @loaded_vfo:24
	rts
load_b:
	mov.b #1, r0l
	mov.b r0l, @loaded_vfo:24
	rts
save_vfo:
	mov.b @loaded_vfo:24, r0l
	bne .Lsave_b
	mov.b @saved_a:24, r0l
	inc.b r0l
	mov.b r0l, @saved_a:24
	bra .Lclobber_vfo
.Lsave_b:
	mov.b @saved_b:24, r0l
	inc.b r0l
	mov.b r0l, @saved_b:24
	bra .Lclobber_vfo
flush_vfo:
	; Model stock vfo_flush_to_fram: full-record flush clears BOTH 0x80 and 0x20.
	mov.b @loaded_vfo:24, r0l
	bne .Lflush_b
	btst #7, @motion:24
	bne .Lflush_full_a
	btst #6, @motion:24
	beq .Lclobber_vfo
	mov.b @motion:24, r0l
	and.b #0x3f, r0l
	mov.b r0l, @motion:24
	bra .Lmark_a
.Lflush_full_a:
	mov.b @motion:24, r0l
	and.b #0x5f, r0l
	mov.b r0l, @motion:24
.Lmark_a:
	mov.b @saved_a:24, r0l
	inc.b r0l
	mov.b r0l, @saved_a:24
	bra .Lclobber_vfo
.Lflush_b:
	btst #5, @motion:24
	bne .Lflush_full_b
	btst #4, @motion:24
	beq .Lclobber_vfo
	mov.b @motion:24, r0l
	and.b #0xcf, r0l
	mov.b r0l, @motion:24
	bra .Lmark_b
.Lflush_full_b:
	mov.b @motion:24, r0l
	and.b #0x5f, r0l
	mov.b r0l, @motion:24
.Lmark_b:
	mov.b @saved_b:24, r0l
	inc.b r0l
	mov.b r0l, @saved_b:24
.Lclobber_vfo:
	mov.l #0x000409ac, er4      ; model stock flush_vfo/save_vfo clobbering ER4-ER6
	mov.l #0xdead0005, er5
	mov.l #0xdead0006, er6
	rts
build_frame:
mark_dirty:
	rts
tx_call:
	mov.w r0, @tx_last_op:24
	cmp.w #0x0201, r0
	beq .Ltx_start
	cmp.w #0x0208, r0
	beq .Ltx_start
	cmp.w #0x0209, r0
	beq .Ltx_blank
	cmp.w #0x020a, r0
	beq .Ltx_unblank
	cmp.w #0x0202, r0
	beq .Ltx_stop
	cmp.w #0x0200, r0
	bne .Ltx_none
	mov.b @tx_owned:24, r0l
	beq .Ltx_none
	mov.b #3, r0l
	rts
.Ltx_start:
	mov.b #1, r0l
	mov.b r0l, @tx_owned:24
	sub.b r0h, r0h
	mov.b r0h, @tx_blanked:24
	rts
.Ltx_blank:
	mov.b @tx_owned:24, r0l
	beq .Ltx_none
	mov.b #1, r0l
	mov.b r0l, @tx_blanked:24
	rts
.Ltx_unblank:
	mov.b @tx_owned:24, r0l
	beq .Ltx_none
	mov.b @tx_blanked:24, r0l
	beq .Ltx_none
	sub.b r0l, r0l
	mov.b r0l, @tx_blanked:24
	mov.b #1, r0l
	rts
.Ltx_stop:
	sub.b r0l, r0l
	mov.b r0l, @tx_owned:24
	mov.b r0l, @tx_blanked:24
.Ltx_none:
	sub.b r0l, r0l
	rts
swr_sample:
	cmp.b #1, r2h
	bne .Lswr_bad
	cmp.b #10, r0l
	blo .Lswr_bad
	cmp.b #255, r0l
	beq .Lswr_bad
	cmp.b #255, r1l
	beq .Lswr_bad
	cmp.b #0, r2l
	beq .Lswr_bad
	cmp.b #255, r2l
	beq .Lswr_bad
	mulxu.b r2l, r1
	mov.b #128, r2l
	mulxu.b r2l, r0
	SWR_DEFINE_RATIO_10 .Lsim_swr_ratio
.Lswr_bad:
	mov.w #0xffff, r0
	rts
beep_error:
	mov.l #0xdead0004, er4      ; model stock beep_error clobbering ER4-ER6
	mov.l #0xdead0005, er5
	mov.l #0xdead0006, er6
	rts
	.macro plan hz, low, step=0, cursor=20
	mov.l #\hz, er0
	jsr @_scan_plan:24
	cmp.w #\low, r0
	bne .Lbad:16
	.if \low
	cmp.b #\step, r1h
	bne .Lbad:16
	cmp.b #\cursor, r1l
	bne .Lbad:16
	.endif
	.endm
_main:
	mov.l er7, er6
	; Narrow regional segment, band edges, wide hardware, raw Hz vs rounding.
	plan 1810000, 0
	plan 6999999, 0
	plan 7000000, 7001, 1, 0
	plan 7100000, 7020, 4
	plan 7150000, 7110, 2
	plan 7199999, 7159, 1, 40
	plan 7200000, 0
	plan 10118500, 10101, 1, 18
	plan 14100499, 14020, 4
	plan 14100500, 14001, 5
	plan 18118000, 18078, 2
	plan 24990000, 0
	plan 30000000, 0
	plan 53999999, 53959, 1, 40
	plan 54000000, 0
	plan 0xffffffff, 0
	mov.b #0x80, r0l
	mov.b r0l, @memory:24
	mov.b r0l, @link_flags:24
	mov.b r0l, @scale_mid:24
	mov.b #2, r0l
	mov.b r0l, @power_group:24
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	mov.b #4, r0l
	mov.b r0l, @lpf_band:24
	mov.b #2, r0l
	mov.b r0l, @vco_band:24
	mov.b #4, r0l
	mov.b r0l, @cal_band:24
	mov.l #14200370, er0
	mov.l er0, @vfo:24
	mov.l er0, @rx_hz:24
	mov.l er0, @tx_hz:24
	mov.l #0x01000000, er0
	mov.l er0, @held:24
	; Legacy Quick Tune-only provider: RUN_RX must fail closed.
	mov.l #0x54010000, er0
	mov.l er0, @tx_abi:24
	mov.b #7, r0l
	jsr @_scan_tool:24
	mov.l @lease:24, er0
	bne .Lbad:16
	bset #6, @motion:24
	mov.l #0x54015301, er0
	mov.l er0, @tx_abi:24
	; Busy workspace: both starts return synchronously with no lease and
	; render layout 10 with centered BACK in slot 1 (grid + 25).
	mov.b #2, r0l
	mov.b r0l, @provider_phase:24
	mov.l #4, er0
	mov.l er0, @provider_token:24
	mov.b #7, r0l
	jsr @_scan_tool:24
	bsr .Lcheck_busy_notice:16
	bsr .Ldismiss_busy:16
	mov.b #4, r0l
	mov.b r0l, @held:24
	mov.b #8, r0l
	jsr @_scan_tool:24
	bsr .Lcheck_busy_notice:16
	bsr .Ldismiss_busy:16
	mov.b @phase:24, r0l
	bne .Lbad:16
	mov.l @lease:24, er0
	bne .Lbad:16
	mov.b r0l, @provider_phase:24
	mov.l er0, @provider_token:24
	; Dual full-record dirty flags (0xf0 on VFO-A, then 0xf0 on VFO-B) flush
	; BOTH VFO records cleanly without SWEEP BUSY and preserve inactive freq bit.
	mov.b #1, r0l
	mov.b r0l, @held:24
	mov.b #0xf0, r0l
	mov.b r0l, @motion:24
	sub.b r0l, r0l
	mov.b r0l, @saved_a:24
	mov.b r0l, @saved_b:24
	mov.l #0x000402c0, er4
	mov.l #0x00329300, er5
	mov.l er6, @-er7
	mov.l #0x00d80400, er6
	mov.b #7, r0l
	jsr @_scan_tool:24
	cmp.l #0x000402c0, er4
	bne .Lbad_pop:16
	cmp.l #0x00329300, er5
	bne .Lbad_pop:16
	cmp.l #0x00d80400, er6
	bne .Lbad_pop:16
	mov.l @er7+, er6
	mov.b @phase:24, r0l
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b @motion:24, r0l
	cmp.b #0x10, r0l            ; inactive VFO-B freq bit preserved; A cleared
	bne .Lbad:16
	mov.b @saved_a:24, r0l
	cmp.b #2, r0l               ; full save_vfo + freq flush_vfo
	bne .Lbad:16
	mov.b @saved_b:24, r0l
	cmp.b #1, r0l               ; inactive VFO-B full record saved before A
	bne .Lbad:16
	mov.b @loaded_vfo:24, r0l
	bne .Lbad:16                ; active VFO-A left loaded
	; Cancel the armed pass cleanly via STOP -> Ldrop -> Ldiscard, then repeat on VFO-B.
	mov.b #2, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b @phase:24, r0l
	bne .Lbad:16
	mov.b @provider_phase:24, r0l
	bne .Lbad:16                ; lease returned cleanly to free
	; Now exercise dual full-record dirty (0xf0) with VFO-B active (split bit 7 = 1).
	mov.b #0x80, r0l
	mov.b r0l, @split:24
	mov.l #14200370, er0
	mov.l er0, @vfo+90:24
	mov.b #0xf0, r0l
	mov.b r0l, @motion:24
	sub.b r0l, r0l
	mov.b r0l, @saved_a:24
	mov.b r0l, @saved_b:24
	mov.b #7, r0l
	jsr @_scan_tool:24
	mov.b @phase:24, r0l
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b @motion:24, r0l
	cmp.b #0x40, r0l            ; inactive VFO-A freq bit preserved; B cleared
	bne .Lbad:16
	mov.b @saved_a:24, r0l
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b @saved_b:24, r0l
	cmp.b #2, r0l
	bne .Lbad:16
	mov.b @loaded_vfo:24, r0l
	cmp.b #1, r0l               ; active VFO-B left loaded
	bne .Lbad:16
	; Tear down VFO-B armed pass and restore VFO-A + fresh token state for remaining checks.
	mov.b #2, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b @phase:24, r0l
	bne .Lbad:16
	mov.b @provider_phase:24, r0l
	bne .Lbad:16
	sub.l er0, er0
	mov.b r0l, @split:24
	mov.b r0l, @motion:24
	mov.l er0, @provider_token:24
	bset #6, @motion:24
	; Queued ATAS start (bit 7) blocks sweep; ATAS selected idle (bit 6) allows it.
	mov.b #1, r0l
	mov.b r0l, @held:24
	mov.b #0xc0, r0l
	mov.b r0l, @atas:24
	mov.b #7, r0l
	jsr @_scan_tool:24
	mov.b @phase:24, r0l
	bne .Lbad:16
	mov.l @lease:24, er0
	bne .Lbad:16
	mov.b #0x40, r0l
	mov.b r0l, @atas:24
	; Verify ER4-ER6 preservation across stock flush_vfo during arming.
	mov.l #0x000402c0, er4
	mov.l #0x00329300, er5
	mov.l er6, @-er7
	mov.l #0x00d80400, er6
	mov.b #7, r0l
	jsr @_scan_tool:24
	cmp.l #0x000402c0, er4
	bne .Lbad_pop:16
	cmp.l #0x00329300, er5
	bne .Lbad_pop:16
	cmp.l #0x00d80400, er6
	bne .Lbad_pop:16
	mov.l @er7+, er6
	mov.b @phase:24, r0l
	cmp.b #1, r0l
	bne .Lbad:16
	mov.w @record+44:24, r0
	cmp.w #14100, r0
	bne .Lbad:16
	mov.l @record+48:24, er0
	cmp.l #14200370, er0
	bne .Lbad:16
	; A tick while held does not move the frequency.
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.l @vfo:24, er0
	cmp.l #14200370, er0
	bne .Lbad
	sub.l er0, er0
	mov.l er0, @held:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.l @vfo:24, er0
	cmp.l #14100000, er0
	bne .Lbad:16
	; A completed repeat can rotate its token only once the pass is home.
	mov.l #14200370, er0
	mov.l er0, @vfo:24
	mov.l er0, @record+52:24
	mov.b #3, r0l
	mov.b r0l, @retries:24
	mov.b #10, r0l
	mov.b r0l, @phase:24
	mov.b #1, r0l
	mov.b r0l, @ticks:24
	mov.b r0l, @record+60:24
	mov.b #41, r0l
	mov.b r0l, @record+41:24
	mov.b #17, r0l
	mov.b r0l, @record:24
	mov.b r0l, @record+40:24
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b @phase:24, r0l
	cmp.b #11, r0l
	bne .Lbad
	mov.l @lease:24, er0
	cmp.l #0x205, er0
	bne .Lbad
	mov.b @record:24, r0l
	cmp.b #17, r0l
	bne .Lbad
	mov.w @record+40:24, r0
	cmp.w #0x1129, r0
	bne .Lbad
	mov.l @vfo:24, er0
	cmp.l #14200370, er0
	bne .Lbad
	mov.b #1, r0l
	jsr @_scan_event:24
	mov.b @phase:24, r0l
	cmp.b #2, r0l
	bne .Lbad
	mov.l @vfo:24, er0
	cmp.l #14100000, er0
	bne .Lbad
	; Exercise settled-sample window, jitter tolerance, floor rounding, and trips.
	; Point 0: +/-1 LSB jitter toggling 2.1 <-> 2.2 ([21, 22, 21, 22, 21]) -> 21.
	mov.l #.Lseq_jitter_21_22, er5
	bsr .Lrun_point:16
	mov.b @record:24, r0l
	cmp.b #21, r0l
	bne .Lbad:16
	; Point 1: single downward glitch 1.3 <-> 1.2 ([13, 12, 13, 13, 13]) -> 13.
	mov.l #.Lseq_jitter_12_13, er5
	bsr .Lrun_point:16
	mov.b @record+1:24, r0l
	cmp.b #13, r0l
	bne .Lbad:16
	; Point 2: late settle + 4-sample tie ([18, 12, 13, 12, 13]) -> 13.
	mov.l #.Lseq_late_tie, er5
	bsr .Lrun_point:16
	mov.b @record+2:24, r0l
	cmp.b #13, r0l
	bne .Lbad:16
	; Point 3: floor vs ceiling (F=100, R=8 -> 1.1739 -> floor 11, not ceil 12).
	mov.l #.Lseq_floor_11, er5
	bsr .Lrun_point:16
	mov.b @record+3:24, r0l
	cmp.b #11, r0l
	bne .Lbad:16
	; Point 4: wild swing (1.2 <-> 2.5) -> GAP (0).
	mov.l #.Lseq_wild, er5
	bsr .Lrun_point:16
	mov.b @record+4:24, r0l
	bne .Lbad:16
	; Point 5: monotonic rising ramp (1.5 -> 1.9) -> GAP (0).
	mov.l #.Lseq_ramp, er5
	bsr .Lrun_point:16
	mov.b @record+5:24, r0l
	bne .Lbad:16
	; Point 6: reflected == 0 with healthy forward -> GAP (0).
	mov.l #.Lseq_rev_zero, er5
	bsr .Lrun_point:16
	mov.b @record+6:24, r0l
	bne .Lbad:16
	; Point 7: window shift down preserving suffix ([21, 22, 21, 20, 21]) -> 21.
	mov.l #.Lseq_shift_down, er5
	bsr .Lrun_point:16
	mov.b @record+7:24, r0l
	cmp.b #21, r0l
	bne .Lbad:16
	; Point 8: window shift up preserving suffix ([21, 20, 21, 22, 21]) -> 21.
	mov.l #.Lseq_shift_up, er5
	bsr .Lrun_point:16
	mov.b @record+8:24, r0l
	cmp.b #21, r0l
	bne .Lbad:16
	; Point 9: 2.92:1 (F=100, R=49, floor=29, ceiling=30) plots 29 without aborting.
	mov.l #.Lseq_high_29, er5
	bsr .Lrun_point:16
	mov.b @record+9:24, r0l
	cmp.b #29, r0l
	bne .Lbad:16
	; Point 10: 4.0:1 (F=100, R=60) plots 40 without aborting.
	mov.l #.Lseq_high_40, er5
	bsr .Lrun_point:16
	mov.b @record+10:24, r0l
	cmp.b #40, r0l
	bne .Lbad:16
	; Point 11: >= 5.0:1 (F=100, R=72 -> 61) with stock swr_flags bits 4..3 (0x18)
	; set does NOT abort and plots 61 cleanly.
	mov.b #0x18, r0l
	mov.b r0l, @swr_flags:24
	mov.l #.Lseq_high_61, er5
	bsr .Lrun_point:16
	mov.b @record+11:24, r0l
	cmp.b #61, r0l
	bne .Lbad:16
	; Point 12: overrange > 9.9:1 (F=100, R=95 -> SWR_HIGH=254) clamps to 99.
	mov.l #.Lseq_overrange, er5
	bsr .Lrun_point:16
	mov.b @record+12:24, r0l
	cmp.b #99, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_flags:24
	; Reflected == 255 during first settle tick aborts immediately with DETECTOR CLIP code.
	sub.b r0l, r0l
	mov.b r0l, @abort_scan:24
	bsr .Lenter_sample:16
	mov.b #255, r0l
	mov.b r0l, @reflected:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #9, r0l               ; STOP
	bne .Lbad:16
	mov.b @abort_scan:24, r0l
	cmp.b #0x05, r0l            ; code 1 (DETECTOR CLIP) | abort
	bne .Lbad:16

	; Raw PLL unlock (io_porti bit 0 == 0) during SAMPLE aborts with PLL UNLOCKED code.
	sub.b r0l, r0l
	mov.b r0l, @abort_scan:24
	bsr .Lenter_sample:16
	mov.b #0xfc, r0l
	mov.b r0l, @io_porti:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #9, r0l               ; STOP
	bne .Lbad:16
	mov.b @abort_scan:24, r0l
	cmp.b #0x09, r0l            ; code 2 (PLL UNLOCKED) | abort
	bne .Lbad:16
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24

	; Debounced hardware PLL alarm (swr_flags bit 6 = 0x40) aborts with PLL UNLOCKED code.
	sub.b r0l, r0l
	mov.b r0l, @abort_scan:24
	bsr .Lenter_sample:16
	mov.b #0x40, r0l
	mov.b r0l, @swr_flags:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #9, r0l               ; STOP
	bne .Lbad:16
	mov.b @abort_scan:24, r0l
	cmp.b #0x09, r0l            ; code 2 (PLL UNLOCKED) | abort
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_flags:24

	; Option C relay-held blanked step: BLANK -> confirm gate=0 -> VFO step ->
	; STEP_SETTLE -> segment invariant & PLL lock -> unblank (0x020a) -> KEYING.
	sub.b r0l, r0l
	mov.b r0l, @abort_scan:24
	mov.b #1, r0l
	mov.b r0l, @record+41:24    ; progress = 1 (next point = 14,105,000 Hz)
	mov.l #14100000, er0
	mov.l er0, @vfo:24
	mov.l er0, @tx_hz:24
	mov.l er0, @record+52:24
	mov.w #500, r0
	mov.w r0, @record+58:24
	mov.b #1, r0l
	mov.b r0l, @tx_owned:24
	mov.b r0l, @tx_blanked:24
	mov.b #3, r0l
	mov.b r0l, @seq:24
	mov.b #0x80, r0l
	mov.b r0l, @wait_flags:24
	mov.b #0x06, r0l            ; gate STILL high: BLANK must NOT step VFO!
	mov.b r0l, @phdr:24
	mov.b #4, r0l
	mov.b r0l, @record+46:24    ; lpf_band snapshot
	mov.b #2, r0l
	mov.b r0l, @record+47:24    ; vco_band snapshot
	mov.b #2, r0l
	mov.b r0l, @record+62:24    ; power_group snapshot
	mov.b #4, r0l
	mov.b r0l, @record+63:24    ; cal_band snapshot
	mov.b #12, r0l              ; BLANK
	mov.b r0l, @phase:24
	mov.b #4, r0l
	mov.b r0l, @ticks:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #12, r0l              ; still waiting in BLANK while gate is high
	bne .Lbad:16
	mov.l @vfo:24, er0
	cmp.l #14100000, er0        ; VFO unchanged while gate high
	bne .Lbad:16
	; Now RF gate drops while relay bit 1 stays high (phdr = 0x02).
	mov.b #0x02, r0l
	mov.b r0l, @phdr:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #13, r0l              ; STEP_SETTLE
	bne .Lbad:16
	mov.l @vfo:24, er0
	cmp.l #14105000, er0        ; stepped to point 1 while RF gate low
	bne .Lbad:16
	mov.l er0, @tx_hz:24        ; model vfo_frequency_synth_task updating tx_hz
	bsr .Lsample_tick:16        ; tick 2 -> 1
	mov.b @phase:24, r0l
	cmp.b #13, r0l
	bne .Lbad:16
	bsr .Lsample_tick:16        ; tick 1 -> 0 -> unblank (0x020a) -> KEYING
	mov.b @phase:24, r0l
	cmp.b #3, r0l               ; KEYING
	bne .Lbad:16
	mov.w @tx_last_op:24, r0
	cmp.w #0x020a, r0
	bne .Lbad:16

	; Segment boundary change during STEP_SETTLE must tear down to DRAIN (0x0202)
	; rather than unblanking across an LPF/VCO boundary.
	mov.b #13, r0l              ; STEP_SETTLE
	mov.b r0l, @phase:24
	mov.b #1, r0l
	mov.b r0l, @ticks:24
	mov.b r0l, @tx_blanked:24
	mov.b #5, r0l               ; changed lpf_band (was 4)
	mov.b r0l, @lpf_band:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #5, r0l               ; DRAIN (full RX teardown, NOT KEYING!)
	bne .Lbad:16
	mov.w @tx_last_op:24, r0
	cmp.w #0x0202, r0
	bne .Lbad:16
	mov.b #4, r0l
	mov.b r0l, @lpf_band:24

	; Raw PLL unlock before unblanking in STEP_SETTLE aborts with PLL UNLOCKED notice.
	sub.b r0l, r0l
	mov.b r0l, @abort_scan:24
	mov.b #13, r0l              ; STEP_SETTLE
	mov.b r0l, @phase:24
	mov.b #1, r0l
	mov.b r0l, @ticks:24
	mov.b r0l, @tx_owned:24
	mov.b r0l, @tx_blanked:24
	mov.b #0xfc, r0l            ; PLL unlocked
	mov.b r0l, @io_porti:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #9, r0l               ; STOP
	bne .Lbad:16
	mov.b @abort_scan:24, r0l
	cmp.b #0x09, r0l            ; code 2 (PLL UNLOCKED) | abort
	bne .Lbad:16
	; Recover cleanly to RX at home VFO and verify PLL UNLOCKED notice renders.
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	sub.b r0l, r0l
	mov.b r0l, @seq:24
	mov.b r0l, @wait_flags:24
	mov.b r0l, @phdr:24
	mov.b r0l, @tx_owned:24
	bsr .Lsample_tick:16        ; ticks 4->3
	bsr .Lsample_tick:16        ; ticks 3->2
	bsr .Lsample_tick:16        ; ticks 2->1
	bsr .Lsample_tick:16        ; ticks 1->0 -> restores vfo to home 14,200,370
	mov.l #14200370, er0
	mov.l er0, @rx_hz:24
	mov.l er0, @tx_hz:24
	bsr .Lsample_tick:16        ; ticks 4->3
	bsr .Lsample_tick:16        ; ticks 3->2
	bsr .Lsample_tick:16        ; ticks 2->1
	bsr .Lsample_tick:16        ; ticks 1->0 -> verify -> .Ldiscard + .Lreason("PLL UNLOCKED    ")
	mov.b @phase:24, r0l
	bne .Lbad:16
	mov.b @provider_phase:24, r0l
	bne .Lbad:16                ; lease released
	mov.b @fp_active:24, r0l
	cmp.b #4, r0l
	bne .Lbad:16
	btst #7, @popup:24
	beq .Lbad:16
	mov.l @frozen_a:24, er0
	cmp.l #0x504c4c20, er0      ; "PLL "
	bne .Lbad:16
	bsr .Ldismiss_busy:16

	; Verify DRAW_PAGE byte 43 (tuner path) in frozen review across all 16-15 states.
	mov.b #8, r0l               ; RESULT
	mov.b r0l, @phase:24
	mov.b #41, r0l
	mov.b r0l, @dial:24
	mov.b #5, r0l
	mov.b r0l, @ticks:24
	sub.b r0l, r0l              ; 0 = OFF -> path 4
	mov.b r0l, @tuner_select:24
	mov.b r0l, @tuner:24
	mov.b r0l, @tuner_active:24
	bsr .Ldraw_check_path:16
	cmp.b #4, r0l
	bne .Lbad:16
	mov.b #3, r0l               ; 3 = LAMP -> path 4
	mov.b r0l, @tuner_select:24
	bsr .Ldraw_check_path:16
	cmp.b #4, r0l
	bne .Lbad:16
	mov.b #2, r0l               ; 2 = ATAS -> path 3
	mov.b r0l, @tuner_select:24
	bsr .Ldraw_check_path:16
	cmp.b #3, r0l
	bne .Lbad:16
	mov.b #1, r0l               ; 1 = EXT, no FC-50 (tuner bit 4 == 0) -> path 0
	mov.b r0l, @tuner_select:24
	bsr .Ldraw_check_path:16
	cmp.b #0, r0l
	bne .Lbad:16
	mov.b #0x10, r0l            ; 1 = EXT, FC-50 detected, bypassed -> path 1
	mov.b r0l, @tuner:24
	bsr .Ldraw_check_path:16
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b #0x01, r0l            ; 1 = EXT, FC-50 detected, in-line -> path 2
	mov.b r0l, @tuner_active:24
	bsr .Ldraw_check_path:16
	cmp.b #2, r0l
	bne .Lbad:16
	mov.b #7, r0l               ; invalid enum -> path 0
	mov.b r0l, @tuner_select:24
	bsr .Ldraw_check_path:16
	cmp.b #0, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @phase:24

	cmp.l er6, er7
	bne .Lbad
	sub.l er0, er0
	rts
.Ldraw_check_path:
	mov.b #2, r0l               ; DRAW_PAGE
	mov.l #notice_buf, er1
	jsr @_scan_tool:24
	mov.b @notice_buf+108:24, r0l
	rts
.Lenter_sample:
	mov.l #14100000, er0
	mov.l er0, @vfo:24
	mov.l er0, @rx_hz:24
	mov.l er0, @tx_hz:24
	mov.l er0, @record+52:24
	mov.w #500, r0
	mov.w r0, @record+58:24
	mov.b #1, r0l
	mov.b r0l, @tx_owned:24
	mov.b #3, r0l
	mov.b r0l, @seq:24
	mov.b #0x80, r0l
	mov.b r0l, @wait_flags:24
	mov.b #0x06, r0l            ; relay bit 1 + RF gate bit 2 both asserted
	mov.b r0l, @phdr:24
	mov.b #3, r0l               ; KEYING
	mov.b r0l, @phase:24
	mov.b #12, r0l
	mov.b r0l, @ticks:24
	mov.b #20, r0l
	mov.b r0l, @reflected:24
	mov.b #100, r0l
	mov.b r0l, @forward:24
	bsr .Lsample_tick:16
	mov.b @phase:24, r0l
	cmp.b #4, r0l               ; SAMPLE
	bne .Lbad:16
	mov.b @ticks:24, r0l
	cmp.b #8, r0l               ; 3 settle + 5 sample ticks
	bne .Lbad:16
	rts
.Lsample_tick:
	mov.b #1, r0l
	jmp @_scan_event:24
.Lrun_point:
	bsr .Lenter_sample:16
	mov.b #8, r4l
.Lpt_loop:
	mov.b @er5+, r0l
	mov.b r0l, @forward:24
	mov.b @er5+, r0l
	mov.b r0l, @reflected:24
	bsr .Lsample_tick:16
	dec.b r4l
	bne .Lpt_loop
	mov.b @phase:24, r0l
	cmp.b #12, r0l              ; BLANK (mid-pass points blank RF, hold relay)
	bne .Lbad:16
	mov.w @tx_last_op:24, r0
	cmp.w #0x0209, r0
	bne .Lbad:16
	rts
.Lcheck_busy_notice:
	mov.b #2, r0l               ; DRAW_PAGE
	mov.l #notice_buf, er1
	jsr @_scan_tool:24
	cmp.w #0, r0
	bne .Lbad:16
	mov.b @notice_buf:24, r0l
	cmp.b #1, r0l               ; cursor 1 (centered cell)
	bne .Lbad:16
	mov.b @notice_buf+1:24, r0l
	cmp.b #10, r0l              ; layout 10 (3-cell single row)
	bne .Lbad:16
	mov.l @notice_buf+3:24, er0
	cmp.l #0x53574545, er0      ; "SWEE"
	bne .Lbad:16
	mov.b @notice_buf+19:24, r0l
	bne .Lbad:16                ; slot 0 empty
	mov.b @notice_buf+25:24, r0l
	cmp.b #4, r0l               ; slot 1 len = 4
	bne .Lbad:16
	mov.l @notice_buf+26:24, er0
	cmp.l #0x4241434b, er0      ; "BACK"
	bne .Lbad:16
	mov.b @notice_buf+30:24, r0l
	cmp.b #0x20, r0l
	bne .Lbad:16
	mov.b @notice_buf+31:24, r0l
	bne .Lbad:16                ; slot 2 empty
	rts
.Ldismiss_busy:
	mov.b @fp_active:24, r0l
	cmp.b #4, r0l
	bne .Lbad
	sub.b r0l, r0l
	mov.b r0l, @fp_active:24
	mov.b r0l, @popup:24
	rts
.Lbad_pop:
	mov.l @er7+, er6
.Lbad:
	mov.l #1, er0
	rts
	.section .rodata
.Lseq_jitter_21_22:
	.byte 25,9, 25,9, 25,9, 25,9, 24,9, 25,9, 24,9, 25,9
.Lseq_jitter_12_13:
	.byte 30,4, 30,4, 30,4, 30,4, 31,4, 30,4, 30,4, 30,4
.Lseq_late_tie:
	.byte 100,10, 100,10, 100,10, 100,29, 31,4, 30,4, 31,4, 30,4
.Lseq_floor_11:
	.byte 100,8, 100,8, 100,8, 100,8, 100,8, 100,8, 100,8, 100,8
.Lseq_wild:
	.byte 100,10, 100,10, 100,10, 100,10, 100,43, 100,10, 100,43, 100,10
.Lseq_ramp:
	.byte 100,20, 100,20, 100,20, 100,20, 100,24, 100,27, 100,29, 100,32
.Lseq_rev_zero:
	.byte 100,0, 100,0, 100,0, 100,0, 100,0, 100,0, 100,0, 100,0
.Lseq_shift_down:
	.byte 100,36, 100,36, 100,36, 100,36, 100,38, 100,36, 100,34, 100,36
.Lseq_shift_up:
	.byte 100,36, 100,36, 100,36, 100,36, 100,34, 100,36, 100,38, 100,36
.Lseq_high_29:
	.byte 100,49, 100,49, 100,49, 100,49, 100,49, 100,49, 100,49, 100,49
.Lseq_high_40:
	.byte 100,60, 100,60, 100,60, 100,60, 100,60, 100,60, 100,60, 100,60
.Lseq_high_61:
	.byte 100,72, 100,72, 100,72, 100,72, 100,72, 100,72, 100,72, 100,72
.Lseq_overrange:
	.byte 100,95, 100,95, 100,95, 100,95, 100,95, 100,95, 100,95, 100,95
