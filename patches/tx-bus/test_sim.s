	.include "patches/tx-bus/test_stubs.s"
	.global _main
_main:
	mov.b #0x80, r0l
	mov.b r0l, @panel_link:24
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.b r0l, @stub_band_ok:24
	; Feedback is read-only, even before initialization. The normal poll
	; discards a tagged countdown and reason on cold boot.
	mov.w #0x8096, r0
	mov.w r0, @txb_ticks:24
	mov.b #-1, r0l
	mov.b r0l, @txb_enc1_snap:24
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad:16
	mov.w @txb_ticks:24, r0
	cmp.w #0x8096, r0
	bne .Lbad:16
	jsr @_txb_seq_poll:24
	mov.w @txb_ticks:24, r0
	bne .Lbad:16
	mov.b @txb_enc1_snap:24, r0l
	bne .Lbad:16
	; Unknown owner or operation cannot start or even run the band check.
	mov.w #0x0401, r0
	jsr @tx_call:24
	mov.w #0x01ff, r0
	jsr @tx_call:24
	mov.b @rx_restores:24, r0l
	bne .Lbad:16
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.w #0x0202, r0
	jsr @tx_call:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #1000, r0
	bne .Lbad:16
	mov.w #0x0203, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad:16
	; An external request cancels only our own request. Preserve stock
	; DATA PTT even as the sequencer retains the power lock.
	mov.w #0x0107, r0          ; pending stable stop must lose to DATA PTT
	jsr @tx_call:24
	mov.b #1, r0l
	mov.b r0l, @stub_ext_ptt:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.w #1, r0
	mov.w r0, @txb_ticks:24    ; a competing trigger wins over imminent expiry
	mov.b r0l, @dial_motion_flags:24
	jsr @_txb_seq_poll:24
	btst #1, @cw_spot_flags:24
	beq .Lbad
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #-3, r0
	bne .Lbad:16
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad
	mov.b @rx_restores:24, r0l
	cmp.b #1, r0l
	bne .Lbad
	; A point cannot steal the draining lock. Quick Tune cannot cancel it.
	sub.b r0l, r0l
	mov.b r0l, @stub_ext_ptt:24
	mov.b r0l, @held_keys:24
	mov.w #0x0201, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.b r0l, @tx_rx_seq_state:24
	jsr @_txb_seq_poll:24
	mov.w #0x0201, r0
	jsr @tx_call:24
	mov.w #0x0102, r0
	jsr @tx_call:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad
	mov.w @txb_ticks:24, r0
	cmp.w #25, r0
	bne .Lbad:16
	mov.w #0x0107, r0          ; cannot stop Sweep
	jsr @tx_call:24
	mov.b @txb_stable:24, r0l
	bne .Lbad:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad
	mov.w #0x0203, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad
	mov.w #0x0202, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad
	jsr @_txb_seq_poll:24
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad

	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	mov.w #0x0102, r0
	jsr @tx_call:24
	mov.b #149, r2l
.Lage:
	jsr @_txb_seq_poll:24
	dec.b r2l
	bne .Lage
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #-2, r0
	bne .Lbad
	jsr @_txb_seq_poll:24
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #0, r0
	bne .Lbad

	; 0xFF2054 bit 6 (ATAS selected, idle) allows start and poll; bit 7 (queued) aborts/blocks.
	mov.b #0x40, r0l
	mov.b r0l, @atas_active_and_tx_flags:24
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad
	mov.b #0xc0, r0l
	mov.b r0l, @atas_active_and_tx_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad
	sub.b r0l, r0l
	mov.b r0l, @atas_active_and_tx_flags:24

	; Preserve callee-saved ER4..ER6 across both in-band and out-of-band starts.
	mov.l #0x000402c0, er4
	mov.l #0x00329300, er5
	mov.l #0x00390401, er6
	sub.b r0l, r0l
	mov.b r0l, @stub_band_ok:24
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad
	cmp.l #0x000402c0, er4
	bne .Lbad
	cmp.l #0x00329300, er5
	bne .Lbad
	cmp.l #0x00390401, er6
	bne .Lbad

	mov.b #1, r0l
	mov.b r0l, @stub_band_ok:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad
	cmp.l #0x000402c0, er4
	bne .Lbad
	cmp.l #0x00329300, er5
	bne .Lbad
	cmp.l #0x00390401, er6
	bne .Lbad
	mov.w #0x0102, r0
	jsr @tx_call:24

	jsr @_txb_seq_poll:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	mov.w #0x0107, r0
	jsr @tx_call:24
	mov.w #1, r0
	mov.w r0, @txb_ticks:24
	mov.b r0l, @dial_motion_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #-1, r0              ; expiry beats stability
	bne .Lbad

	; F+A chord start (0x0106) latches opening mask 0x06, survives monotonic
	; release (F+A -> F -> 0), and cancels if a released key is pressed again
	; or a third key is pressed.
	jsr @_txb_seq_poll:24
	mov.l #0x06000000, er0     ; F + A held
	mov.l er0, @held_keys:24
	mov.w #0x050a, r1          ; 5 W, 10 s
	mov.w #0x0106, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad
	jsr @_txb_seq_poll:24      ; both F and A still held: stays active!
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad
	mov.l #0x02000000, er0     ; A released, F still held -> narrows mask to 0x02
	mov.l er0, @held_keys:24
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad
	mov.l #0x06000000, er0     ; re-pressing A while F held cancels immediately!
	mov.l er0, @held_keys:24
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad

	; F+MULTI chord start (0x0106) also works and clears mask once released.
	mov.l #0x03000000, er0     ; F + MULTI held
	mov.l er0, @held_keys:24
	mov.w #0x050a, r1
	mov.w #0x0106, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad
	sub.l er0, er0             ; both released
	mov.l er0, @held_keys:24
	jsr @_txb_seq_poll:24
	mov.b @txb_stable:24, r0l
	bne .Lbad
	mov.w #0x0102, r0
	jsr @tx_call:24
	jsr @_txb_seq_poll:24

	; Owner 2 relay-held sweep (0x0208 start, 0x0209 blank, 0x020a unblank).
	mov.b #0xfc, r0l           ; io_porti bit 0 = 0 (PLL unlocked): start refused
	mov.b r0l, @io_porti:24
	mov.w #0x0208, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.b #0xfd, r0l           ; PLL locked
	mov.b r0l, @io_porti:24
	mov.b #0x02, r0l           ; relay still closed: start refused
	mov.b r0l, @io_phdr:24
	mov.w #0x0208, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @io_phdr:24
	mov.w #0x0208, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.w @txb_ticks:24, r0
	cmp.w #750, r0
	bne .Lbad:16
	mov.b @txb_burst_ticks:24, r0l
	cmp.b #25, r0l
	bne .Lbad:16
	mov.b @txb_scan_flags:24, r0l
	cmp.b #2, r0l
	bne .Lbad:16
	; Blank RF gate (0x0209): holds relay, sets cw_spot_flags bit 6 + timer=255.
	mov.w #0x0209, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b @txb_burst_ticks:24, r0l
	cmp.b #60, r0l
	bne .Lbad:16
	btst #6, @cw_spot_flags:24
	beq .Lbad:16
	mov.b @tx_carrier_blank_timer:24, r0l
	cmp.b #255, r0l
	bne .Lbad:16
	mov.b #3, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b #0x02, r0l           ; relay closed, RF gate blanked
	mov.b r0l, @io_phdr:24
	; Transient PLL unlock while blanked stays alive, but unblank refuses.
	mov.b #0xfc, r0l
	mov.b r0l, @io_porti:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	mov.w #0x020a, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	; Once PLL locks, unblank reloads 25-tick burst cap & clears blanking.
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	mov.w #0x020a, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b @txb_burst_ticks:24, r0l
	cmp.b #25, r0l
	bne .Lbad:16
	btst #6, @cw_spot_flags:24
	bne .Lbad:16
	mov.b @tx_carrier_blank_timer:24, r0l
	bne .Lbad:16
	; Raw PLL unlock while unblanked aborts immediately on _txb_seq_poll.
	mov.b #0xfc, r0l
	mov.b r0l, @io_porti:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	; Power lock stays held while io_phdr bit 1 (relay) is still high.
	sub.b r0l, r0l
	mov.b r0l, @tx_rx_seq_state:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	; Unblank out-of-band drops relay and clears blanking immediately.
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	mov.w #0x0208, r0
	jsr @tx_call:24
	mov.w #0x0209, r0
	jsr @tx_call:24
	mov.b #3, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b #0x02, r0l
	mov.b r0l, @io_phdr:24
	sub.b r0l, r0l
	mov.b r0l, @stub_band_ok:24
	mov.w #0x020a, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	btst #6, @cw_spot_flags:24
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	; Both Owner 1 (Quick Tune) and Owner 2 (5 W SWR Sweep) survive stock
	; Hi-SWR bits 4..3 (0x18) at start and during TX, while refusing start
	; and aborting immediately on bit 6 hardware PLL/SWR alarm (0x40).
	mov.b #1, r0l
	mov.b r0l, @stub_band_ok:24
	mov.b r0l, @held_keys:24
	mov.b #0x40, r0l           ; hardware alarm blocks Quick Tune start
	mov.b r0l, @swr_display_flags:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.b #0x10, r0l           ; latched Hi-SWR does not block start
	mov.b r0l, @swr_display_flags:24
	mov.w #0x0101, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b #0x18, r0l           ; stock >= 5.0:1 Hi-SWR bits 4..3 stay keyed
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	mov.b #0x40, r0l           ; hardware PLL/SWR alarm bit 6 aborts -> STOPPED
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #-4, r0
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_display_flags:24
	mov.b r0l, @held_keys:24
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	mov.w #0x0208, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b #3, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b #0x06, r0l
	mov.b r0l, @io_phdr:24
	mov.b #0x18, r0l           ; stock >= 5.0:1 Hi-SWR bits 4..3
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	mov.b #0x40, r0l           ; hardware PLL/SWR alarm bit 6
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_display_flags:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	; Configured Quick Tune (0.9) accepts up to 30 s (3000 ticks) and rejects 31 s.
	mov.b #1, r0l
	mov.b r0l, @held_keys:24
	mov.w #0x0a1f, r1          ; 10 W, 31 s -> rejected
	mov.w #0x0105, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0a1e, r1          ; 10 W, 30 s -> 3000 ticks
	mov.w #0x0105, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.w #0x0103, r0
	jsr @tx_call:24
	cmp.w #3000, r0
	bne .Lbad:16
	mov.w #0x0102, r0
	jsr @tx_call:24
	jsr @_txb_seq_poll:24

	; Owner 3 (WSPR Beacon, 0.11): probe 0x0303 -> 0x5702, 5..10 W, 1..120 s,
	; strict Hi-SWR (bit 4) + raw PLL lock + key/dial abort + power cap,
	; plus 0x0304 pre-tune burst (1..10 s, tolerates transient Hi-SWR bit 4).
	mov.w #0x0303, r0
	jsr @tx_call:24
	cmp.w #0x5702, r0
	bne .Lbad:16
	sub.l er0, er0
	mov.l er0, @held_keys:24
	mov.b #0xfd, r0l
	mov.b r0l, @io_porti:24
	; Reject out-of-range watts (4, 11) and seconds (0, 121)
	mov.w #0x0473, r1          ; 4 W, 115 s
	mov.w #0x0301, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0579, r1          ; 5 W, 121 s
	mov.w #0x0301, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	; Start 5 W, 115 s -> 11500 ticks, txb_active = 0x0b
	mov.w #0x0573, r1
	mov.w #0x0301, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	mov.w @txb_ticks:24, r0
	cmp.w #11500, r0
	bne .Lbad:16
	; Owner isolation: Owner 1 and Owner 2 see idle and cannot cancel Owner 3
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0200, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.w #0x0102, r0
	jsr @tx_call:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lbad:16
	; Power cap enforces 5 W
	mov.b #50, r0l
	jsr @_txb_power_cap:24
	cmp.b #5, r0l
	bne .Lbad:16
	; Hi-SWR bit 4 aborts Owner 3 immediately on seq poll
	mov.b #3, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b #0x06, r0l
	mov.b r0l, @io_phdr:24
	mov.b #0x10, r0l
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #2, r0l              ; draining with power lock intact
	bne .Lbad:16
	mov.b #50, r0l
	jsr @_txb_power_cap:24
	cmp.b #5, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_display_flags:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16

	; 0x0304 pre-tune burst: tolerates Hi-SWR bit 4, still aborts on bit 6!
	mov.w #0x080b, r1          ; 8 W, 11 s -> rejected (> 10 s)
	mov.w #0x0304, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	mov.b #0x10, r0l
	mov.b r0l, @swr_display_flags:24
	mov.w #0x0806, r1          ; 8 W, 6 s -> accepted even with bit 4 set
	mov.w #0x0304, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Lbad:16
	mov.b #3, r0l
	mov.b r0l, @tx_rx_seq_state:24
	mov.b #0x06, r0l
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #3, r0l              ; stays active despite Hi-SWR bit 4!
	bne .Lbad:16
	mov.b #0x40, r0l           ; hardware alarm bit 6 still aborts immediately!
	mov.b r0l, @swr_display_flags:24
	jsr @_txb_seq_poll:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #2, r0l
	bne .Lbad:16
	sub.b r0l, r0l
	mov.b r0l, @swr_display_flags:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @io_phdr:24
	jsr @_txb_seq_poll:24
	mov.w #0x0300, r0
	jsr @tx_call:24
	cmp.b #0, r0l
	bne .Lbad:16
	sub.l er0, er0
	rts
.Lbad:
	mov.b #1, r0l
	rts
