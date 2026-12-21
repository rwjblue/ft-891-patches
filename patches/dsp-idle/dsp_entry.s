; FT-891 DSP Idle Sleep & 250 Hz SPI1 Throttle cave (DSP 02-05 / CS4270 only).
; Placed at L2 SRAM 0x1183E000..0x1183E0BF (192 B = 48 words = 6 non-compact
; 32-byte fetch packets; 0 B L2 scratch RAM; 0 stack pushes/pops).
;
; ABI contract:
; - Entered from dsp_main loop back-edge (0x11815170 B.S1 dsp_idle_loop + NOP 5).
; - Uses only caller-saved scratch registers A0..A3 and B3 (via CALLP.S2);
;   never modifies callee-saved registers A10..A15 or B10..B15 (DP/SP).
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
    .align    32
