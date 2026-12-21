; FT-891 DSP Idle Sleep, 250 Hz SPI1 Throttle & DNR/DNF Gating cave
; (DSP 02-05 / CS4270 only).
; Placed at L2 SRAM 0x1183E000..0x1183E15F (352 B = 88 words = 11 non-compact
; 32-byte fetch packets; 0 B L2 scratch RAM; 0 stack pushes/pops).
;
; ABI contract:
; - dsp_idle_loop: entered from dsp_main loop back-edge (0x11815170 B.S1 + NOP 5).
; - dsp_dnr_gate: entered via CALLP.S2 dsp_dnr_gate, B3 || at 0x11809294
;   (with A4 = 48-float AF buffer, B3 = 0x1180929c).
; - dsp_auto_notch_gate: entered via CALLP.S2 dsp_auto_notch_gate, B3 || at 0x1180928c
;   (with A4 = 48-float AF buffer, B3 = 0x11809294).
; - Uses only caller-saved scratch registers (A0..A7, B0, B3);
;   never modifies callee-saved registers A10..A15 or B10..B15 (DP/SP).
; - Preserves A4 and B3 across all tail-branches to stock routines.
; - Zero EMIFA (0x60000000..0x603FFFFF) NOR flash references.

dsp_idle_loop:
    ; 1. Always service pending UART0 commands (matches stock dsp_main).
    CALLP.S2  dsp_uart0_cmd_task, B3

    ; 2. Check dsp_audio_frame_ready (0x11825c9c, uint16, set at 250 Hz by INT5).
    MVKL.S1   dsp_audio_frame_ready, A1
    MVKH.S1   dsp_audio_frame_ready, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [!A0] B.S1 check_idle
    NOP       5

    ; 3. Audio frame ready (250 Hz): trigger one SPI1 S-meter sample (SPIDAT0 = 0)
    ;    immediately before dsp_main_process_task so the ~20.8 us SPI1 conversion
    ;    finishes while the CPU is already awake (zero extra INT7 wakeups from IDLE).
    MVKL.S1   spidat0, A1
    MVKH.S1   spidat0, A1
    ZERO.L1   A2
    STW.D1T1  A2, *A1
    CALLP.S2  dsp_main_process_task, B3
    B.S1      dsp_idle_loop
    NOP       5

check_idle:
    ; 4. Skip IDLE if UART0 RX backlog != 0 (0x11833246, uint16).
    MVKL.S1   dsp_uart0_rx_count, A1
    MVKH.S1   dsp_uart0_rx_count, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_idle_loop
    NOP       5

    ; 5. Skip IDLE during active TX (0x11825c86, uint16).
    MVKL.S1   dsp_tx_active_flag, A1
    MVKH.S1   dsp_tx_active_flag, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_idle_loop
    NOP       5

    ; 6. Skip IDLE while DVS voice-memory / NOR flash state machine is active (0x11833310).
    MVKL.S1   dsp_dvs_stage, A1
    MVKH.S1   dsp_dvs_stage, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_idle_loop
    NOP       5

    ; 7. Arm C674x megamodule power-down (PDCCMD.MEGPD = bit 16 @ 0x01810000),
    ;    wait 2 cycles for PDC write propagation, enter IDLE until next interrupt,
    ;    then loop back to service UART0 and audio work.
    MVKL.S1   pdccmd, A1
    MVKH.S1   pdccmd, A1
    LDW.D1T1  *A1, A2
    MVKL.S1   0x00010000, A3
    MVKH.S1   0x00010000, A3
    NOP       2
    OR.L1     A2, A3, A2
    STW.D1T1  A2, *A1
    NOP       2
    IDLE
    B.S1      dsp_idle_loop
    NOP       5

dsp_dnr_gate:
    ; 8. Phase 2 DNR gate (hooked at 0x11809294 CALLP.S2 dsp_dnr_gate, B3 ||).
    ;    Check dsp_reg_dnr_level (0x11832096, uint16; 0 = OFF, 1..15 = ON).
    ;    When ON, tail-branch to stock dsp_dnr_update with A4 & B3 intact.
    MVKL.S1   dsp_reg_dnr_level, A1
    MVKH.S1   dsp_reg_dnr_level, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_dnr_update
    NOP       5

    ; DNR is OFF: if previous-active-level latch (0x1182f5c6) != 0, tail-jump
    ; once to leaf dsp_dnr_init (0x1180d800) to zero adaptive weights, biquads,
    ; and crossfade ramp for a zero-transient future 0 -> N re-enable.
    MVKL.S1   dsp_dnr_prev_level, A1
    MVKH.S1   dsp_dnr_prev_level, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_dnr_init
    NOP       5

    ; Steady-state DNR OFF: leave *A4 untouched (bit-exact with stock) and return.
    B.S2      B3
    NOP       5

dsp_auto_notch_gate:
    ; 9. Phase 2 DNF gate (hooked at 0x1180928c CALLP.S2 dsp_auto_notch_gate, B3 ||).
    ;    Check dsp_reg_auto_notch (0x11832098, uint16; 0 = OFF, nonzero = ON).
    ;    When ON, tail-branch to stock dsp_auto_notch_run with A4 & B3 intact.
    MVKL.S1   dsp_reg_auto_notch, A1
    MVKH.S1   dsp_reg_auto_notch, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] B.S1 dsp_auto_notch_run
    NOP       5

    ; DNF is OFF: clear cached command halfword (0x11822006) so the next
    ; 0 -> 1 enable triggers stock full LMS reset in dsp_auto_notch_update.
    ; (A0 is guaranteed 0 here.)
    MVKL.S1   dsp_auto_notch_cached_command, A1
    MVKH.S1   dsp_auto_notch_cached_command, A1
    STH.D1T1  A0, *A1

    ; In-place 48-sample [-0.9f, +0.9f] float limiter on *A4, matching stock
    ; dsp_auto_notch_run's unconditional clamp before the 24-bit McASP0 DAC.
    MVKL.S1   0x3f666666, A5
    MVKH.S1   0x3f666666, A5
    MVKL.S1   0xbf666666, A6
    MVKH.S1   0xbf666666, A6
    MVK.S2    48, B0

dnf_clamp_loop:
    LDW.D1T1  *A4, A7
    ADD.L2    -1, B0, B0
    NOP       3
    CMPGTSP.S1 A7, A5, A1
    CMPLTSP.S1 A7, A6, A2
    [A1] STW.D1T1 A5, *A4
    [A2] STW.D1T1 A6, *A4
    [B0] B.S2 dnf_clamp_loop
    ADD.D1    A4, 4, A4
    NOP       4

    B.S2      B3
    NOP       5
    .align    32
