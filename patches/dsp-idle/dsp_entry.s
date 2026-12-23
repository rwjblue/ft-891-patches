; FT-891 DSP Idle Sleep, 250 Hz SPI1 Throttle & DNR/DNF Gating cave
; (DSP 02-05 / CS4270 only).
; Placed at L2 SRAM 0x1183E000..0x1183E11F (288 B = 72 words = 9 non-compact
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

    ; 2. Read dsp_audio_frame_ready (0x11825c9c) and dsp_tx_active_flag (0x11825c86 = -22 B).
    MVKL.S1   dsp_audio_frame_ready, A1
    MVKH.S1   dsp_audio_frame_ready, A1
    LDHU.D1T1 *A1, A0              ; dsp_audio_frame_ready
    LDHU.D1T1 *-A1[11], A5         ; dsp_tx_active_flag (-11 halfwords = -22 B)
    MVKL.S1   spidat0, A3
    MVKH.S1   spidat0, A3
    ZERO.L1   A6                   ; 0 for SPIDAT0 AND low-half of 0x00010000 in check_idle
    NOP       1                    ; 4 full delay slots after second LDHU
    [!A0] BNOP.S1 check_idle, 5

    ; 3. Audio frame ready (250 Hz): trigger one SPI1 S-meter sample (SPIDAT0 = 0)
    ;    immediately before dsp_main_process_task so the ~20.8 us SPI1 conversion
    ;    finishes while the CPU is already awake (zero extra INT7 wakeups from IDLE).
    STW.D1T1  A6, *A3
    CALLP.S2  dsp_main_process_task, B3
    BNOP.S1   dsp_idle_loop, 5

check_idle:
    ; 4-6. Skip IDLE if UART0 RX backlog != 0, active TX (A5), or DVS active != 0.
    MVKL.S1   dsp_uart0_rx_count, A1
    MVKH.S1   dsp_uart0_rx_count, A1
    LDHU.D1T1 *A1, A0              ; dsp_uart0_rx_count
    MVKL.S1   dsp_dvs_stage, A2
    MVKH.S1   dsp_dvs_stage, A2
    LDHU.D1T1 *A2, A1              ; dsp_dvs_stage
    MVKL.S1   pdccmd, A3
    MVKH.S1   pdccmd, A3
    OR.L1     A0, A5, A0           ; rx_count | tx_active (A0 & A5 ready!)
    NOP       1                    ; 4 full delay slots after LDHU *A2, A1
    OR.L1     A0, A1, A0           ; | dvs_stage (A1 ready!)
    [A0] BNOP.S1 dsp_idle_loop, 5

    ; 7. Arm C674x megamodule power-down (PDCCMD.MEGPD = bit 16 @ 0x01810000),
    ;    wait 2 cycles for PDC write propagation, enter IDLE until next interrupt.
    LDW.D1T1  *A3, A2
    MVKH.S1   0x00010000, A6       ; A6 was 0 -> now 0x00010000 (PDCCMD.MEGPD)
    NOP       3
    OR.L1     A2, A6, A2
    STW.D1T1  A2, *A3
    NOP       2
    IDLE
    BNOP.S1   dsp_idle_loop, 5

dsp_dnr_gate:
    ; 8. Phase 2 DNR gate (hooked at 0x11809294 CALLP.S2 dsp_dnr_gate, B3 ||).
    ;    Check dsp_reg_dnr_level (0x11832096); when ON -> dsp_dnr_update.
    ;    When OFF & prev_level (0x1182f5c6) != 0 -> dsp_dnr_init; else return.
    MVKL.S1   dsp_reg_dnr_level, A1
    MVKH.S1   dsp_reg_dnr_level, A1
    LDHU.D1T1 *A1, A0
    MVKL.S1   dsp_dnr_prev_level, A2
    MVKH.S1   dsp_dnr_prev_level, A2
    LDHU.D1T1 *A2, A1
    NOP       4                    ; 4 full delay slots after second LDHU
    [A0] B.S1 dsp_dnr_update
    NOP       5
    [A1] B.S1 dsp_dnr_init
    NOP       5
    BNOP.S2   B3, 5

dsp_auto_notch_gate:
    ; 9. Phase 2 DNF gate (hooked at 0x1180928c CALLP.S2 dsp_auto_notch_gate, B3 ||).
    ;    When ON -> dsp_auto_notch_run; when OFF -> clear cached cmd & clamp [-0.9f, +0.9f].
    MVKL.S1   dsp_reg_auto_notch, A1
    MVKH.S1   dsp_reg_auto_notch, A1
    LDHU.D1T1 *A1, A0
    MVKL.S1   dsp_auto_notch_cached_command, A2
    MVKH.S1   dsp_auto_notch_cached_command, A2
    MVKL.S1   0x3f666666, A5
    MVKH.S1   0x3f666666, A5
    [A0] B.S1 dsp_auto_notch_run
    [!A0] STH.D1T1 A0, *A2
    MVKL.S1   0xbf666666, A6
    MVKH.S1   0xbf666666, A6
    MVK.S2    48, B0
    NOP       1

dnf_clamp_loop:
    LDW.D1T1  *A4, A7
    ADD.L2    -1, B0, B0
    NOP       3
    CMPGTSP.S1 A7, A5, A1
    CMPLTSP.S1 A7, A6, A2
    [A1] STW.D1T1 A5, *A4
    [A2] STW.D1T1 A6, *A4
    ADD.D1    A4, 4, A4
    [B0] BNOP.S2 dnf_clamp_loop, 5
    BNOP.S2   B3, 5
    .align    32
