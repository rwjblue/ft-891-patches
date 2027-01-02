; FT-891 Native 3-Band RX Parametric EQ for DSP 02-05 (CS4270 only).
;
; Clean-room MIT implementation hooking the 12 kHz baseband RX AF chain across
; all 10 RX modes (USB, LSB, CW-U/L, RTTY-U/L, DATA-U/L, AM, FM):
;   - Reuses stock 12 kHz peaking EQ coefficient calculator (dsp_tx_eq_band_update
;     0x118110b0 -> dsp_tx_eq_coeff_calc 0x11810f60 + 81-float dB table 0x118327d0)
;     and stock 2nd-order floating-point biquad kernel (dsp_biquad_iir_section
;     0x11811aa8) across 3 independent bands in-place on 48-sample AF blocks.
;   - Controlled via 10 contiguous unused 3-byte UART0 opcodes 0x26..0x2f (< 0x80):
;       0x26 (0x11832058): rx_eq_enable (0 = OFF / bit-exact bypass, 1 = ON)
;       0x27..0x29:        Band 1 {freq (0..32 x100Hz), level (-20..+10 dB), bw (0..10)}
;       0x2a..0x2c:        Band 2 {freq, level, bw}
;       0x2d..0x2f:        Band 3 {freq, level, bw}
;   - Mixed-flash safe: boots with rx_eq_enable = 0 (bit-exact stock RX audio);
;     unmodified stock DSP 02-05 ACKs and ignores opcodes 0x26..0x2f.
;   - Click-free history flush on OFF transition, mode change, or per-band bypass,
;     plus [-0.95f, +0.95f] output safety limiter and 0 B of B15 stack.
;   - Reconstructs trimmed stock dsp_fft_twiddles_512 (2,048 B at 0x1181e090)
;     bit-exact from the identical first 2,048 B of dsp_fft_twiddles_1024
;     (0x1181d090) at boot so all 6 DSP mods stack under 131,072 B.
;
; Persistent L2 SRAM (0x11839D00..0x11839DFF, 256 B, strictly inside
; experimental_dsp_l2_ram and disjoint from cat-dvs-upload, spectral-dnr, cessb):
;   0x11839D00 (+0x00, 72 B): rxeq_b0 (stock 72-byte band state)
;   0x11839D48 (+0x48, 72 B): rxeq_b1
;   0x11839D90 (+0x90, 72 B): rxeq_b2
;   0x11839DD8 (+0xD8, 40 B): rxeq_meta[0..9]:
;       [0] prev_active (0|1)   [1] prev_mode (u32)
;       [2] save B3             [3] save A10
;       [4] save A11            [5] save A12
;       [6] save B10            [7] save B11
;       [8] save B12            [9] reserved

; ============================================================================
; Hook 1: rx_eq_boot_init (0x11815120 in dsp_main, replaces CALLP dsp_contour_init)
;   Preserves return B3 in B11 (runs after spectral_dnr_boot_init @ 0x11815114).
; ============================================================================
rx_eq_boot_init:
    MV.L2     B3, B11

    ; 1. Run displaced stock dsp_contour_init first.
    CALLP.S2  dsp_contour_init, B3

    ; 2. Bit-exact copy of trimmed dsp_fft_twiddles_512 (512 words = 2,048 B)
    ;    from the identical prefix of dsp_fft_twiddles_1024 (0x1181d090 -> 0x1181e090).
    MVKL.S1   dsp_fft_twiddles_1024, A4
    MVKH.S1   dsp_fft_twiddles_1024, A4
    MVKL.S2   dsp_fft_twiddles_512, B4
    MVKH.S2   dsp_fft_twiddles_512, B4
    ZERO.L1   A5
    MVK.S1    511, A6
    MVK.S2    512, B0

rxeq_tw_loop:
    AND.L1    A5, A6, A1
    SHL.S1    A1, 2, A1
    ADD.L1    A4, A1, A2
    ADD.L2X   B4, A1, B2
    LDW.D1T1  *A2, A3
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    NOP       2
    STW.D2T1  A3, *B2
    [B0] BNOP.S2 rxeq_tw_loop, 5

    ; 3. Enable 10 UART0 opcodes 0x26..0x2f in dsp_reg_valid_mask (0x11832158)
    ;    and zero dsp_reg_table[0x26..0x2f] (0x11832058) so DSP boots bypassed.
    MVKL.S1   dsp_reg_valid_mask_26, A4
    MVKH.S1   dsp_reg_valid_mask_26, A4
    MVKL.S2   dsp_reg_rx_eq_enable, B4
    MVKH.S2   dsp_reg_rx_eq_enable, B4
    MVK.S1    1, A3
    ZERO.L2   B3
    ZERO.L1   A5
    MVK.S1    15, A6
    MVK.S2    10, B0

rxeq_op_loop:
    AND.L1    A5, A6, A1
    SHL.S1    A1, 1, A1
    ADD.L1    A4, A1, A2
    ADD.L2X   B4, A1, B2
    STH.D1T1  A3, *A2
    STH.D2T2  B3, *B2
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 rxeq_op_loop, 5

    ; 4. Zero 256 B L2 state (0x11839d00..0x11839dff) via stock dsp_memset.
    MVKL.S1   rxeq_b0, A4
    MVKH.S1   rxeq_b0, A4
    ZERO.L2   B4
    MVK.S1    256, A6
    CALLP.S2  dsp_memset, B3

    ; 5. Seed the 3 stock-compatible band records (+0/+2/+4 = 9999 cache miss,
    ;    +8 = 1000.0f, +12 = 1.0f, +16 = 1.0f safe non-zero defaults) and
    ;    rxeq_meta[1] (prev_mode) = 0xFFFF.
    MVKL.S1   rxeq_b0, A4
    MVKH.S1   rxeq_b0, A4
    MVK.S1    9999, A1
    MVKL.S1   0x447a0000, A2       ; 1000.0f
    MVKH.S1   0x447a0000, A2
    MVKL.S2   0x3f800000, B2       ; 1.0f
    MVKH.S2   0x3f800000, B2
    ZERO.L1   A5
    MVK.S1    3, A6
    MVK.S2    3, B0

rxeq_seed_loop:
    AND.L1    A5, A6, A7
    SHL.S1    A7, 6, A8            ; band * 64
    SHL.S1    A7, 3, A7            ; band * 8
    ADD.L1    A8, A7, A7           ; band * 72
    MVK.S1    255, A8
    AND.L1    A7, A8, A7           ; prove offset in [0, 255]
    ADD.L1    A4, A7, A3           ; bounded &rxeq_b[band]
    STH.D1T1  A1, *+A3[0]          ; cached freq = 9999
    STH.D1T1  A1, *+A3[1]          ; cached level = 9999
    STH.D1T1  A1, *+A3[2]          ; cached bw = 9999
    STW.D1T1  A2, *+A3[2]          ; +8: freq_hz = 1000.0f
    STW.D1T2  B2, *+A3[3]          ; +12: gain = 1.0f
    STW.D1T2  B2, *+A3[4]          ; +16: width = 1.0f
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 rxeq_seed_loop, 5

    MVKL.S2   rxeq_meta, B4
    MVKH.S2   rxeq_meta, B4
    MVK.S1    -1, A1
    STW.D2T1  A1, *+B4[1]          ; prev_mode = 0xFFFFFFFF

    BNOP.S2   B11, 5

; ============================================================================
; Hook 2: rx_eq_lcut_hook (0x118092b8 in dsp_af_filter_chain_run, p=1 preserved)
;   Entry: A4 = src_48f, B4 = dst_48f (writable_args = ["B4"]), B3 = return addr
; ============================================================================
rx_eq_lcut_hook:
    ; Fast-path: when rx_eq_enable == 0 and prev_active == 0, tail-call stock
    ; dsp_rx_lcut_run with zero overhead and bit-exact stock RX audio.
    MVKL.S1   dsp_reg_rx_eq_enable, A1
    MVKH.S1   dsp_reg_rx_eq_enable, A1
    LDHU.D1T1 *A1, A0
    MVKL.S2   rxeq_meta, B1
    MVKH.S2   rxeq_meta, B1
    LDW.D2T2  *+B1[0], B0
    NOP       4
    OR.L1X    A0, B0, A1
    [A1] BNOP.S1 rxeq_slow_path, 5
    B.S1      dsp_rx_lcut_run
    NOP       5

rxeq_slow_path:
    ; Save callee-saved registers in L2 RAM (0 B of B15 stack used).
    ; Keep outer return address B3 live in callee-saved B11 across all CALLPs
    ; (so CFG auditor proves exact return target without memory reload).
    STW.D2T2  B12, *+B1[8]
    MV.L2     B1, B12              ; B12 = rxeq_meta
    STW.D2T1  A10, *+B12[3]
    STW.D2T1  A11, *+B12[4]
    STW.D2T1  A12, *+B12[5]
    STW.D2T2  B10, *+B12[6]
    STW.D2T2  B11, *+B12[7]
    MV.L2     B3, B11              ; B11 = outer return address!

    ; Preserve AF output buffer pointer (B4) in callee-saved A10, then run stock L-Cut.
    MV.L1X    B4, A10
    CALLP.S2  dsp_rx_lcut_run, B3

    ; Re-check rx_eq_enable (0 -> flush biquad histories cleanly & return).
    MVKL.S1   dsp_reg_rx_eq_enable, A1
    MVKH.S1   dsp_reg_rx_eq_enable, A1
    LDHU.D1T1 *A1, A0
    NOP       4
    [A0] BNOP.S1 rxeq_check_mode, 5

    ; Transition ON -> OFF: clear prev_active and flush all 3 biquad histories.
    ZERO.L1   A1
    STW.D2T1  A1, *+B12[0]
    CALLP.S2  rxeq_flush_all, B3
    BNOP.S1   rxeq_epilog, 5

rxeq_check_mode:
    MVKL.S1   dsp_reg_rx_mode, A1
    MVKH.S1   dsp_reg_rx_mode, A1
    LDHU.D1T1 *A1, A11             ; current rx_mode
    LDW.D2T1  *+B12[0], A2         ; prev_active
    LDW.D2T2  *+B12[1], B2         ; prev_mode
    NOP       4
    CMPEQ.L1  0, A2, A0
    [A0] BNOP.S1 rxeq_do_flush, 5
    CMPEQ.L1X A11, B2, A0
    [A0] BNOP.S1 rxeq_clamp_regs, 5

rxeq_do_flush:
    MVK.S1    1, A1
    STW.D2T1  A1,  *+B12[0]        ; prev_active = 1
    STW.D2T1  A11, *+B12[1]        ; prev_mode = rx_mode
    CALLP.S2  rxeq_flush_all, B3

rxeq_clamp_regs:
    ; Clamp UART0 band registers 0x27..0x2f in-place so arbitrary packets can never
    ; index outside stock 0x118327d0 ([-40,+40] dB) or destabilize the biquads:
    ;   freq  in [0, 32] (0=off, 100..3200 Hz < Nyquist/2)
    ;   level in [-20, +10] dB (signed 16-bit)
    ;   bw    in [0, 10]
    MVKL.S1   dsp_reg_rx_eq1_freq, A4
    MVKH.S1   dsp_reg_rx_eq1_freq, A4
    ZERO.L1   A5
    MVK.S1    3, A6
    MVK.S2    3, B0

rxeq_clamp_loop:
    AND.L1    A5, A6, A1           ; band = 0..2
    SHL.S1    A1, 1, A2            ; band * 2
    ADD.L1    A1, A2, A2           ; band * 3
    SHL.S1    A2, 1, A2            ; band * 6 bytes
    MVK.S1    15, A1
    AND.L1    A2, A1, A2           ; prove offset in [0, 15]
    ADD.L1    A4, A2, A3           ; &dsp_reg_table[0x27 + 3*band]

    LDHU.D1T1 *+A3[0], A7          ; freq (u16)
    LDH.D1T1  *+A3[1], A8          ; level (s16)
    LDHU.D1T2 *+A3[2], B7          ; bw (u16)
    MVK.S1    32, A9
    MVK.S1    10, A1
    MVK.S1    -20, A2
    MVK.S2    10, B8
    NOP       1

    CMPGTU.L1 A7, A9, A0
    [A0] MV.L1 A9, A7
    STH.D1T1  A7, *+A3[0]

    CMPGT.L1  A8, A1, A0
    [A0] MV.L1 A1, A8
    CMPLT.L1  A8, A2, A0
    [A0] MV.L1 A2, A8
    STH.D1T1  A8, *+A3[1]

    CMPGTU.L2 B7, B8, B1
    [B1] MV.L2 B8, B7
    STH.D1T2  B7, *+A3[2]

    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 rxeq_clamp_loop, 5

    ; Update all 3 bands via stock dsp_tx_eq_band_update(state_ptr, first_opcode).
    MVKL.S1   rxeq_b0, A4
    MVKH.S1   rxeq_b0, A4
    MVK.S2    0x27, B4
    CALLP.S2  dsp_tx_eq_band_update, B3

    MVKL.S1   rxeq_b1, A4
    MVKH.S1   rxeq_b1, A4
    MVK.S2    0x2a, B4
    CALLP.S2  dsp_tx_eq_band_update, B3

    MVKL.S1   rxeq_b2, A4
    MVKH.S1   rxeq_b2, A4
    MVK.S2    0x2d, B4
    CALLP.S2  dsp_tx_eq_band_update, B3

    ; Run each enabled non-zero-gain band in-place on A10 (48 samples @ 12 kHz).
    ; If a band is bypassed (gate == 0 or level == 0), flush its 16 B history.
    ZERO.L1   A12                  ; band index 0..2 (preserved across CALLPs)
    MVK.S2    3, B10

rxeq_band_loop:
    MVK.S1    3, A1
    AND.L1    A12, A1, A1
    SHL.S1    A1, 6, A2            ; band * 64
    SHL.S1    A1, 3, A1            ; band * 8
    ADD.L1    A2, A1, A1           ; band * 72
    MVK.S1    255, A2
    AND.L1    A1, A2, A1           ; prove offset in [0, 255]
    MVKL.S1   rxeq_b0, A11
    MVKH.S1   rxeq_b0, A11
    ADD.L1    A11, A1, A11         ; bounded &rxeq_b[band]

    LDHU.D1T1 *+A11[10], A0        ; +20: gate (u16)
    LDH.D1T2  *+A11[1], B1         ; +2: cached level (s16)
    NOP       4
    [!A0] BNOP.S1 rxeq_band_bypass, 5
    [!B1] BNOP.S2 rxeq_band_bypass, 5

    ; dsp_biquad_iir_section(A4=src, B4=b[3], A6=a[2], B6=hist[2], A8=dst, B8=48)
    MV.L1     A10, A4
    MVK.S2    40, B4
    ADD.L2X   B4, A11, B4          ; band + 40 (b0,b1,b2)
    MVK.S1    60, A6
    ADD.L1    A11, A6, A6          ; band + 60 (a1,a2)
    MVK.S2    24, B6
    ADD.L2X   B6, A11, B6          ; band + 24 (history)
    MV.L1     A10, A8              ; dst = src (in-place)
    MVK.S2    48, B8               ; 48 samples
    CALLP.S2  dsp_biquad_iir_section, B3
    BNOP.S1   rxeq_band_next, 5

rxeq_band_bypass:
    ZERO.L2   B1
    STW.D1T2  B1, *+A11[6]         ; +24
    STW.D1T2  B1, *+A11[7]         ; +28
    STW.D1T2  B1, *+A11[8]         ; +32
    STW.D1T2  B1, *+A11[9]         ; +36

rxeq_band_next:
    ADD.L1    1, A12, A12
    ADD.L2    -1, B10, B10
    MV.L2     B10, B0
    [B0] BNOP.S2 rxeq_band_loop, 5

    ; Output safety limiter: clamp A10[0..47] to [-0.95f, +0.95f] (NaN-preserving).
    MV.L1     A10, A4
    MVKL.S2   0x3f733333, B4       ; +0.95f
    MVKH.S2   0x3f733333, B4
    MVKL.S2   0xbf733333, B5       ; -0.95f
    MVKH.S2   0xbf733333, B5
    MVK.S2    48, B0

rxeq_limit_loop:
    LDW.D1T1  *A4, A1
    NOP       4
    CMPGTSP.S1X A1, B4, A0
    [A0] MV.L1X B4, A1
    CMPLTSP.S1X A1, B5, A0
    [A0] MV.L1X B5, A1
    STW.D1T1  A1, *A4
    ADD.D1    A4, 4, A4
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 rxeq_limit_loop, 5

rxeq_epilog:
    MV.L2     B11, B3
    LDW.D2T1  *+B12[3], A10
    LDW.D2T1  *+B12[4], A11
    LDW.D2T1  *+B12[5], A12
    LDW.D2T2  *+B12[6], B10
    LDW.D2T2  *+B12[7], B11
    LDW.D2T2  *+B12[8], B12
    NOP       4
    BNOP.S2   B3, 5

; ----------------------------------------------------------------------------
; Internal helper: rxeq_flush_all
;   Clears the 16-byte biquad delay history (+24..+39) of all 3 bands.
;   Preserves A10..A12, B10..B12. Clobbers A1..A6, B0, B1.
; ----------------------------------------------------------------------------
rxeq_flush_all:
    MVKL.S1   rxeq_b0, A4
    MVKH.S1   rxeq_b0, A4
    ZERO.L2   B1
    ZERO.L1   A5
    MVK.S1    3, A6
    MVK.S2    3, B0
rxeq_flush_loop:
    AND.L1    A5, A6, A1
    SHL.S1    A1, 6, A2
    SHL.S1    A1, 3, A1
    ADD.L1    A2, A1, A1
    MVK.S1    255, A2
    AND.L1    A1, A2, A1           ; prove offset in [0, 255]
    ADD.L1    A4, A1, A3
    STW.D1T2  B1, *+A3[6]
    STW.D1T2  B1, *+A3[7]
    STW.D1T2  B1, *+A3[8]
    STW.D1T2  B1, *+A3[9]
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 rxeq_flush_loop, 5
    BNOP.S2   B3, 5
    .align 32
