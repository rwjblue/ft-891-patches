; FT-891 Controlled-Envelope SSB (CESSB) Speech Processor (DSP 02-05 / CS4270 only).
;
; Placed at L2 SRAM 0x1183D000..0x1183DA7F (2688 B, 32-byte aligned, non-compact).
; Scratch L2 RAM: 0x11839000..0x11839CFF (3328 B):
;   0x11839000..0x11839BFF : 6 x 512 B (128-float) power-of-2 FIR delay rings
;   0x11839C00..0x11839C3F : 2 x 32 B (8-float) 1:8 polyphase interpolator rings
;   0x11839C40..0x11839CFF : CESSB state struct & callee-saved register save slots
;
; Hooks:
;   1. 0x1180a6cc (dsp_tx_proc_run_main): CALLP.S2 cessb_proc_bypass, B3 ||
;      Runs after stock PROC level/drive math (0x11832b5a/0x11832b5c).
;      Skips pre-filter dsp_tx_proc_compress when USB/LSB (mode 0/1) & PROC ON;
;      tail-branches to stock dsp_tx_proc_compress otherwise.
;   2. 0x11815c70 (dsp_tx_mod_run): CALLP.S2 cessb_mod_ssb_hook, B3 ||
;      (A4 = I_96k[32], B4 = Q_96k[32], A6 = IF_out_96k[32])
;      Falls back bit-exact to stock dsp_tx_mod_ssb_run when PROC OFF or mode >= 2.
;      When USB/LSB & PROC ON, runs:
;        8:1 decimate (already <4.8 kHz, >72 dB down above 6 kHz)
;        -> Weaver -1500 Hz fold (exact 8-pt LUT)
;        -> 95-tap symmetric linear-phase FIR1 pre-bandlimit (280-2720 Hz)
;        -> complex envelope clipper (drive from 0x11832b5c, limit 0.106f, COMP meter 0x11832b74)
;        -> 95-tap symmetric linear-phase FIR1 cleanup
;        -> 3-sample centered W9GR overshoot compensator (g = 1.95f)
;        -> 95-tap symmetric linear-phase FIR2 final cleanup (200-2800 Hz)
;        -> Weaver +1500 Hz unfold
;        -> 64-tap (8x8) linear-phase 1:8 polyphase FIR interpolator
;        -> 24 kHz quadrature NCO upconverter (tracks 0x59 shift) + [-0.30f, +0.30f] clamp.
;
; ABI contract:
;   - Uses 0 bytes of B15 stack; preserves A10..A15, B10..B15 across all paths.
;   - Zero EMIFA (0x60000000..0x603FFFFF) or DVS state writes; all stores statically
;     bounded to cessb_l2_ram (0x11839000..0x11839D00), stock SSB/COMP globals, or A6.

; ============================================================================
; Hook 1: cessb_proc_bypass (0x1180a6cc -> skips pre-filter compressor in SSB+PROC)
;   Checks USB/LSB (mode <= 1), PROC ON (low 12 bits != 0), and bit 14 == 0
;   (CESSB_BYPASS clear; bit 14 = 1 from Menu 19-13 OFF forces stock PROC).
; ============================================================================
cessb_proc_bypass:
    ; Load dsp_reg_tx_mode (0x118320ae) and dsp_reg_tx_proc_level (+5 halfwords).
    MVKL.S1   dsp_reg_tx_mode, A1
    MVKH.S1   dsp_reg_tx_mode, A1
    LDHU.D1T1 *A1, A0              ; tx_mode: USB=0, LSB=1 -> (mode >> 1) == 0
    LDHU.D1T1 *+A1[5], A2          ; raw 0x56 word: bit 14 = CESSB_BYPASS, low 12 = level
    MVK.S1    0x0FFF, A1
    NOP       3
    SHRU.S1   A0, 1, A0
    [A0] B.S1 dsp_tx_proc_compress
    NOP       5
    AND.L1    A1, A2, A0           ; level = raw & 0x0FFF (0 if PROC OFF 0x1000)
    SHRU.S1   A2, 14, A2           ; bit 14 = CESSB_BYPASS (1 = stock PROC)
    [A2] ZERO.L1 A0
    [!A0] B.S1 dsp_tx_proc_compress
    NOP       5

    ; USB/LSB with PROC ON & CESSB enabled: bypass stock pre-filter compressor cleanly.
    B.S2      B3
    NOP       5

; ============================================================================
; Hook 2: cessb_mod_ssb_hook (0x11815c70 -> Weaver-folded CESSB + polyphase IF)
;   Entry: A4 = I_96k[32], B4 = Q_96k[32], A6 = IF_out_96k[32], B3 = return addr
; ============================================================================
cessb_mod_ssb_hook:
    ; Load dsp_reg_tx_mode (0x118320ae) and dsp_reg_tx_proc_level (+5 halfwords).
    MVKL.S1   dsp_reg_tx_mode, A1
    MVKH.S1   dsp_reg_tx_mode, A1
    LDHU.D1T1 *A1, A0              ; tx_mode <= 1 (USB=0, LSB=1; skip DATA-L=4/DATA-U=9)
    LDHU.D1T1 *+A1[5], A2          ; raw 0x56 word: bit 14 = CESSB_BYPASS, low 12 = level
    MVK.S1    0x0FFF, A1
    NOP       3
    SHRU.S1   A0, 1, A0
    [A0] B.S1 cessb_fallback_stock
    NOP       5
    AND.L1    A1, A2, A0           ; level = raw & 0x0FFF (0 if PROC OFF 0x1000)
    SHRU.S1   A2, 14, A2           ; bit 14 = CESSB_BYPASS (1 = stock PROC)
    [A2] ZERO.L1 A0
    [!A0] B.S1 cessb_fallback_stock
    NOP       5

    ; ---- Active CESSB path: save callee-saved regs (zero B15 stack used) ----
    MVKL.S2   cessb_save_b12, B1
    MVKH.S2   cessb_save_b12, B1
    STW.D2T2  B12, *B1
    MVKL.S2   cessb_state, B12
    MVKH.S2   cessb_state, B12
    STW.D2T1  A10, *+B12[16]
    STW.D2T1  A11, *+B12[17]
    STW.D2T1  A12, *+B12[18]
    STW.D2T1  A13, *+B12[19]
    STW.D2T1  A14, *+B12[20]
    STW.D2T1  A15, *+B12[21]
    STW.D2T2  B10, *+B12[22]
    STW.D2T2  B11, *+B12[23]
    STW.D2T2  B13, *+B12[24]

    ; Preserve return address in B10, output arg buf in A14, I/Q ptrs in A15/B11.
    MV.L2     B3, B10
    MV.L1     A6, A14
    MV.L1     A4, A15
    MV.L2     B4, B11

    ; ---- Check click-free reset trigger (active_flag == 0 OR stock nco_cos_phase == 0) ----
    LDW.D2T1  *+B12[0], A0
    MVKL.S1   dsp_tx_mod_ssb_nco_cos_phase, A1
    MVKH.S1   dsp_tx_mod_ssb_nco_cos_phase, A1
    LDW.D1T2  *A1, B0
    NOP       4
    [!A0] B.S1 cessb_do_reset
    NOP       5
    [B0] B.S2 cessb_after_reset
    NOP       5

cessb_do_reset:
    ; Zero 0x11839000..0x11839C5F (792 words = 6 FIR rings + 2 interp rings + wr_idx + os_*).
    ; Mask offset with 0x3FF (1024 words = 4096 B aligned at 0x11839000) for sound CFG proof.
    MVKL.S1   cessb_ring_pre_i, A5
    MVKH.S1   cessb_ring_pre_i, A5
    MVK.S1    0x03FF, A6
    MVK.S2    792, B0
    ZERO.L1   A2
    ZERO.L1   A3
cessb_zero_loop:
    AND.L1    A6, A3, A7
    SHL.S1    A7, 2, A7
    OR.L1     A5, A7, A8
    STW.D1T1  A2, *A8
    ADD.L1    1, A3, A3
    ADD.L2    -1, B0, B0
    [B0] B.S2 cessb_zero_loop
    NOP       5

    ; Initialize active_flag=1, nco_c=1.0f, nco_s=0.0f, cached_inc=0, min_gain=1.0f, sentinel=1.0f.
    MVK.S1    1, A0
    STW.D2T1  A0, *+B12[0]
    MVKL.S1   0x3F800000, A1
    MVKH.S1   0x3F800000, A1
    STW.D2T1  A1, *+B12[8]         ; nco_c = 1.0f
    ZERO.L1   A2
    STW.D2T1  A2, *+B12[9]         ; nco_s = 0.0f
    STW.D2T1  A2, *+B12[12]        ; cached_inc = 0 (forces cos/sin refresh)
    MVKL.S1   dsp_tx_proc_min_gain, A3
    MVKH.S1   dsp_tx_proc_min_gain, A3
    STW.D1T1  A1, *A3              ; COMP meter min_gain = 1.0f
    MVKL.S1   dsp_tx_mod_ssb_nco_cos_phase, A3
    MVKH.S1   dsp_tx_mod_ssb_nco_cos_phase, A3
    STW.D1T1  A1, *A3              ; non-zero sentinel (cleared by stock ssb_init on re-key)

cessb_after_reset:
    ; ---- Sync TX IF shift (0x59) if changed mid-TX ----
    MVKL.S1   dsp_reg_tx_if_shift, A1
    MVKH.S1   dsp_reg_tx_if_shift, A1
    LDH.D1T1  *A1, A2
    MVKL.S2   dsp_tx_mod_ssb_cached_shift, B1
    MVKH.S2   dsp_tx_mod_ssb_cached_shift, B1
    LDH.D2T2  *B1, B2
    NOP       4
    CMPEQ.L1X A2, B2, A0
    [A0] B.S1 cessb_check_nco_inc
    NOP       5

    ; Shift changed: update cached_shift and phase_inc = (24000 + 10*shift) * (2*pi/96000).
    STH.D2T1  A2, *B1
    INTSP.L1  A2, A3
    MVKL.S1   0x41200000, A4       ; 10.0f
    MVKH.S1   0x41200000, A4
    NOP       1
    MPYSP.M1  A3, A4, A3
    MVKL.S1   0x46BB8000, A4       ; 24000.0f
    MVKH.S1   0x46BB8000, A4
    NOP       1
    ADDSP.L1  A3, A4, A3
    MVKL.S1   0x3889421E, A4       ; 2*pi / 96000.0f
    MVKH.S1   0x3889421E, A4
    NOP       1
    MPYSP.M1  A3, A4, A3
    MVKL.S1   dsp_tx_mod_ssb_phase_inc, A1
    MVKH.S1   dsp_tx_mod_ssb_phase_inc, A1
    NOP       1
    STW.D1T1  A3, *A1

cessb_check_nco_inc:
    ; ---- Refresh (step_c, step_s) via stock cosf/sinf if phase_inc changed ----
    MVKL.S1   dsp_tx_mod_ssb_phase_inc, A1
    MVKH.S1   dsp_tx_mod_ssb_phase_inc, A1
    LDW.D1T1  *A1, A4
    LDW.D2T2  *+B12[12], B0
    NOP       4
    CMPEQ.L1X A4, B0, A0
    [A0] B.S1 cessb_start_block
    NOP       5

    STW.D2T1  A4, *+B12[12]        ; cached_inc = phase_inc
    MV.L1     A4, A12              ; save phase_inc in callee-saved A12
    CALLP.S2  dsp_math_cosf, B3
    STW.D2T1  A4, *+B12[10]        ; step_c = cos(phase_inc)
    MV.L1     A12, A4
    CALLP.S2  dsp_math_sinf, B3
    STW.D2T1  A4, *+B12[11]        ; step_s = sin(phase_inc)

cessb_start_block:
    ; Load PROC drive gain (10^(0.12*lvl/20)) into A12, wr_idx into A13, loop count 4 into B13.
    MVKL.S1   dsp_tx_proc_drive_gain, A1
    MVKH.S1   dsp_tx_proc_drive_gain, A1
    LDW.D1T1  *A1, A12
    LDW.D2T1  *+B12[1], A13
    MVK.S2    4, B13
    NOP       3

; ============================================================================
; Outer 12 kHz sample loop (4 samples/block, indices 0, 8, 16, 24 of I_96k/Q_96k)
;   Live callee-saved across loop:
;     A12 = drive, A13 = wr_idx (0..127), A14 = IF_out ptr (_ARG_BUF),
;     A15 = I_96k ptr, B10 = return addr, B11 = Q_96k ptr, B12 = cessb_state, B13 = count
; ============================================================================
cessb_sample_loop:
    ; 1. Read decimated I/Q sample (advance pointers by 8 floats = 32 bytes; 2x ADD +16).
    LDW.D1T1  *A15, A10
    LDW.D2T1  *B11, A11
    ADD.D1    A15, 16, A15
    ADD.D2    B11, 16, B11
    ADD.D1    A15, 16, A15
    ADD.D2    B11, 16, B11

    ; 2. Weaver fold down by -1500 Hz using cessb_weaver_lut[(wr_idx & 7)*2]:
    ;    If = I*wc + Q*ws,  Qf = Q*wc - I*ws.
    AND.L1    7, A13, A0
    SHL.S1    A0, 3, A0            ; byte offset = (wr_idx & 7) * 8
    MVKL.S1   cessb_weaver_lut, A1
    MVKH.S1   cessb_weaver_lut, A1
    ADD.L1    A1, A0, A1
    LDW.D1T1  *+A1[0], A2          ; wc
    LDW.D1T1  *+A1[1], A3          ; ws
    NOP       4
    MPYSP.M1  A10, A2, A4          ; I*wc
    MPYSP.M1  A11, A3, A5          ; Q*ws
    MPYSP.M1  A11, A2, A6          ; Q*wc
    MPYSP.M1  A10, A3, A7          ; I*ws
    NOP       3
    ADDSP.L1  A4, A5, A10          ; If = I*wc + Q*ws
    SUBSP.L1  A6, A7, A11          ; Qf = Q*wc - I*ws
    NOP       3

    ; 3. Pre-FIR1 (95-tap linear-phase bandlimit 280-2720 Hz on folded I & Q).
    MVKL.S1   cessb_ring_pre_i, A4
    MVKH.S1   cessb_ring_pre_i, A4
    MVKL.S2   cessb_fir1_half, B4
    MVKH.S2   cessb_fir1_half, B4
    CALLP.S2  cessb_fir_pair, B3

    ; 4. Stage 2: Complex envelope clipper (drive * (If, Qf) clamped to |z| <= 0.106f).
    MPYSP.M1  A10, A12, A10        ; I_d = If * drive
    MPYSP.M1  A11, A12, A11        ; Q_d = Qf * drive
    NOP       3
    MPYSP.M1  A10, A10, A4         ; I_d^2
    MPYSP.M1  A11, A11, A5         ; Q_d^2
    NOP       3
    ADDSP.L1  A4, A5, A4           ; m2 = I_d^2 + Q_d^2
    MVKL.S1   0x3C381733, A5       ; LIMIT_SQ = 0.106f^2
    MVKH.S1   0x3C381733, A5
    NOP       1
    CMPGTSP.S1 A4, A5, A0
    [!A0] B.S1 cessb_no_clip
    NOP       5

    ; Clip: scale = LIMIT * rsqrt_nr(m2); update COMP meter min_gain (0x11832b74).
    CALLP.S2  rsqrt_nr, B3         ; A4 = 1 / sqrt(m2)
    MVKL.S1   0x3DD91687, A5       ; LIMIT = 0.106f
    MVKH.S1   0x3DD91687, A5
    MPYSP.M1  A4, A5, A6           ; scale = LIMIT / mag1
    NOP       3
    MPYSP.M1  A10, A6, A10
    MPYSP.M1  A11, A6, A11
    MVKL.S1   dsp_tx_proc_min_gain, A1
    MVKH.S1   dsp_tx_proc_min_gain, A1
    LDW.D1T1  *A1, A2              ; current min_gain
    NOP       4
    CMPLTSP.S1 A6, A2, A0
    [A0] STW.D1T1 A6, *A1

cessb_no_clip:
    ; 5. FIR1 cleanup (95-tap linear-phase LPF removes clipping IMD).
    MVKL.S1   cessb_ring_f1_i, A4
    MVKH.S1   cessb_ring_f1_i, A4
    MVKL.S2   cessb_fir1_half, B4
    MVKH.S2   cessb_fir1_half, B4
    CALLP.S2  cessb_fir_pair, B3

    ; 6. Stage 3: W9GR Overshoot Compensator (3-sample centered peak stretcher, g=1.95f).
    ;    Compute m_next = sqrt(I1^2 + Q1^2) = m2 * rsqrt_nr(m2) if m2 > 1e-12 else 0.
    MPYSP.M1  A10, A10, A4
    MPYSP.M1  A11, A11, A5
    NOP       3
    ADDSP.L1  A4, A5, A4           ; m2
    MVKL.S1   0x2B8CBCCC, A5       ; 1e-12f
    MVKH.S1   0x2B8CBCCC, A5
    NOP       1
    CMPGTSP.S1 A4, A5, A0
    ZERO.L1   A6                   ; default m_next = 0.0f
    [!A0] B.S1 cessb_have_mnext
    NOP       5

    STW.D2T1  A4, *+B12[13]
    CALLP.S2  rsqrt_nr, B3         ; A4 = 1 / sqrt(m2)
    LDW.D2T1  *+B12[13], A5        ; m2
    NOP       4
    MPYSP.M1  A4, A5, A6           ; m_next = sqrt(m2)
    NOP       3

cessb_have_mnext:
    ; Load (os_m0, os_i1, os_q1, os_m1) from state, shift pipeline, compute e_st = max(m0, m1, m_next).
    LDW.D2T1  *+B12[4], A2         ; os_m0
    LDW.D2T1  *+B12[5], A3         ; os_i1 (center sample to compensate)
    LDW.D2T1  *+B12[6], A4         ; os_q1 (center sample to compensate)
    LDW.D2T1  *+B12[7], A5         ; os_m1
    NOP       4
    ; Shift pipeline: 0 <- 1, 1 <- (A10, A11, A6)
    STW.D2T1  A3, *+B12[2]         ; os_i0 = os_i1
    STW.D2T1  A4, *+B12[3]         ; os_q0 = os_q1
    STW.D2T1  A5, *+B12[4]         ; os_m0 = os_m1
    STW.D2T1  A10, *+B12[5]        ; os_i1 = I1
    STW.D2T1  A11, *+B12[6]        ; os_q1 = Q1
    STW.D2T1  A6, *+B12[7]         ; os_m1 = m_next

    ; Move center sample (os_i1, os_q1) into A10, A11 for compensation & FIR2.
    MV.L1     A3, A10
    MV.L1     A4, A11

    ; e_st = max(A2, A5, A6) -> A7
    CMPGTSP.S1 A5, A2, A0
    MV.L1     A2, A7
    [A0] MV.L1 A5, A7
    CMPGTSP.S1 A6, A7, A0
    [A0] MV.L1 A6, A7

    ; If e_st > LIMIT (0.106f): denom = 1.0f + 1.95f * (e_st * INV_LIMIT - 1.0f); z /= denom.
    MVKL.S1   0x3DD91687, A5       ; LIMIT = 0.106f
    MVKH.S1   0x3DD91687, A5
    CMPGTSP.S1 A7, A5, A0
    [!A0] B.S1 cessb_no_os
    NOP       5

    MVKL.S1   0x4116F182, A5       ; INV_LIMIT = 1/0.106f
    MVKH.S1   0x4116F182, A5
    MPYSP.M1  A7, A5, A4           ; e_st / LIMIT
    MVKL.S1   0x3F800000, A5       ; 1.0f
    MVKH.S1   0x3F800000, A5
    NOP       1
    SUBSP.L1  A4, A5, A4           ; over = e_st/LIMIT - 1.0f
    MVKL.S1   0x3FF9999A, A6       ; os_gain = 1.95f
    MVKH.S1   0x3FF9999A, A6
    NOP       1
    MPYSP.M1  A4, A6, A4           ; 1.95f * over
    NOP       3
    ADDSP.L1  A4, A5, A4           ; denom = 1.0f + 1.95f * over
    NOP       3
    CALLP.S2  rcp_nr, B3           ; A4 = 1 / denom
    MPYSP.M1  A10, A4, A10
    MPYSP.M1  A11, A4, A11
    NOP       3

cessb_no_os:
    ; 7. Final FIR2 cleanup (95-tap linear-phase LPF, 200-2800 Hz).
    MVKL.S1   cessb_ring_f2_i, A4
    MVKH.S1   cessb_ring_f2_i, A4
    MVKL.S2   cessb_fir2_half, B4
    MVKH.S2   cessb_fir2_half, B4
    CALLP.S2  cessb_fir_pair, B3

    ; 8. Weaver unfold up by +1500 Hz (same wr_idx & 7):
    ;    Iu = I2*wc - Q2*ws,  Qu = Q2*wc + I2*ws.
    AND.L1    7, A13, A0
    SHL.S1    A0, 3, A0
    MVKL.S1   cessb_weaver_lut, A1
    MVKH.S1   cessb_weaver_lut, A1
    ADD.L1    A1, A0, A1
    LDW.D1T1  *+A1[0], A2          ; wc
    LDW.D1T1  *+A1[1], A3          ; ws
    NOP       4
    MPYSP.M1  A10, A2, A4          ; I2*wc
    MPYSP.M1  A11, A3, A5          ; Q2*ws
    MPYSP.M1  A11, A2, A6          ; Q2*wc
    MPYSP.M1  A10, A3, A7          ; I2*ws
    NOP       3
    SUBSP.L1  A4, A5, A10          ; Iu
    ADDSP.L1  A6, A7, A11          ; Qu
    NOP       3

    ; 9. Push (Iu, Qu) into 8-sample 32-byte-aligned polyphase rings (0x11839C00 / 0x11839C20).
    AND.L1    7, A13, A0
    SHL.S1    A0, 2, A0            ; byte offset in [0, 28]
    MVKL.S1   cessb_interp_i, A1
    MVKH.S1   cessb_interp_i, A1
    OR.L1     A1, A0, A2
    STW.D1T1  A10, *A2
    MVKL.S1   cessb_interp_q, A1
    MVKH.S1   cessb_interp_q, A1
    OR.L1     A1, A0, A2
    STW.D1T1  A11, *A2

    ; 10. Generate 8 interpolated & quadrature-mixed 96 kHz IF samples (p = 0..7).
    ;     B5 = phase ptr into cessb_poly_phases, B6 = phase count (8..1).
    MVKL.S2   cessb_poly_phases, B5
    MVKH.S2   cessb_poly_phases, B5
    MVK.S2    8, B6

cessb_phase_loop:
    ; 8-tap polyphase dot product on I & Q rings -> A10 = I_96, A11 = Q_96.
    ZERO.L1   A10
    ZERO.L1   A11
    MV.L1     A13, A3              ; ring tap idx = wr_idx (decrements mod 8)
    MVK.S2    8, B0                ; 8 taps per phase
    MVKL.S1   cessb_interp_i, A8
    MVKH.S1   cessb_interp_i, A8
    MVKL.S1   cessb_interp_q, A9
    MVKH.S1   cessb_interp_q, A9

cessb_poly_tap_loop:
    LDW.D2T2  *B5, B4              ; h_poly[p][m]
    AND.L1    7, A3, A0
    SHL.S1    A0, 2, A0
    OR.L1     A8, A0, A1
    OR.L1     A9, A0, A2
    LDW.D1T1  *A1, A4              ; ring_i[(wr_idx - m) & 7]
    LDW.D1T1  *A2, A5              ; ring_q[(wr_idx - m) & 7]
    ADD.D2    B5, 4, B5
    ADD.L1    -1, A3, A3
    ADD.L2    -1, B0, B0
    NOP       1
    MPYSP.M1X A4, B4, A6
    MPYSP.M1X A5, B4, A7
    NOP       3
    ADDSP.L1  A10, A6, A10
    ADDSP.L1  A11, A7, A11
    NOP       3
    [B0] B.S2 cessb_poly_tap_loop
    NOP       5

    ; Advance 24 kHz NCO phasor:
    ;   c_new = c*step_c - s*step_s
    ;   s_new = s*step_c + c*step_s
    LDW.D2T1  *+B12[8], A2         ; nco_c
    LDW.D2T1  *+B12[9], A3         ; nco_s
    LDW.D2T2  *+B12[10], B1        ; step_c
    LDW.D2T2  *+B12[11], B2        ; step_s
    NOP       4
    MPYSP.M1X A2, B1, A4           ; c*step_c
    MPYSP.M1X A3, B2, A5           ; s*step_s
    MPYSP.M1X A3, B1, A6           ; s*step_c
    MPYSP.M1X A2, B2, A7           ; c*step_s
    NOP       3
    SUBSP.L1  A4, A5, A2           ; c_new
    ADDSP.L1  A6, A7, A3           ; s_new
    NOP       3
    STW.D2T1  A2, *+B12[8]
    STW.D2T1  A3, *+B12[9]

    ; Quadrature mix: out = 0.281f * (I_96*c_new + sideband_sign*Q_96*s_new)
    MVKL.S2   dsp_tx_mod_ssb_sideband_sign, B1
    MVKH.S2   dsp_tx_mod_ssb_sideband_sign, B1
    LDW.D2T2  *B1, B2              ; sideband_sign (+1.0f USB, -1.0f LSB)
    MPYSP.M1  A10, A2, A4          ; I_96 * c_new
    MPYSP.M1  A11, A3, A5          ; Q_96 * s_new
    NOP       3
    MPYSP.M1X A5, B2, A5           ; sign * Q_96 * s_new
    NOP       3
    ADDSP.L1  A4, A5, A4           ; I*c + sign*Q*s
    MVKL.S1   0x3E8FDF3B, A5       ; 0.281f
    MVKH.S1   0x3E8FDF3B, A5
    NOP       1
    MPYSP.M1  A4, A5, A4           ; out
    MVKL.S1   0x3E99999A, A6       ; +0.30f DAC-safe clamp
    MVKH.S1   0x3E99999A, A6
    MVKL.S1   0xBE99999A, A7       ; -0.30f DAC-safe clamp
    MVKH.S1   0xBE99999A, A7
    CMPGTSP.S1 A4, A6, A0
    [A0] MV.L1 A6, A4
    CMPLTSP.S1 A4, A7, A0
    [A0] MV.L1 A7, A4
    STW.D1T1  A4, *A14             ; write IF_out[j]
    ADD.D1    A14, 4, A14          ; advance _ARG_BUF pointer

    ADD.L2    -1, B6, B6
    MV.L2     B6, B0
    [B0] B.S2 cessb_phase_loop
    NOP       5

    ; Advance wr_idx = (wr_idx + 1) & 127 and continue 4-sample outer loop.
    ADD.L1    1, A13, A13
    MVK.S1    127, A1
    AND.L1    A1, A13, A13
    STW.D2T1  A13, *+B12[1]
    ADD.L2    -1, B13, B13
    MV.L2     B13, B0
    [B0] B.S2 cessb_sample_loop
    NOP       5

    ; ---- Once per 32-sample block: renormalize NCO phasor (nco_c, nco_s) ----
    LDW.D2T1  *+B12[8], A10
    LDW.D2T1  *+B12[9], A11
    NOP       4
    MPYSP.M1  A10, A10, A4
    MPYSP.M1  A11, A11, A5
    NOP       3
    ADDSP.L1  A4, A5, A4
    NOP       3
    CALLP.S2  rsqrt_nr, B3         ; A4 = 1 / sqrt(c^2 + s^2)
    MPYSP.M1  A10, A4, A10
    MPYSP.M1  A11, A4, A11
    NOP       3
    STW.D2T1  A10, *+B12[8]
    STW.D2T1  A11, *+B12[9]

    ; ---- Restore callee-saved regs and return via B3 ----
    MV.L2     B10, B3
    LDW.D2T1  *+B12[16], A10
    LDW.D2T1  *+B12[17], A11
    LDW.D2T1  *+B12[18], A12
    LDW.D2T1  *+B12[19], A13
    LDW.D2T1  *+B12[20], A14
    LDW.D2T1  *+B12[21], A15
    LDW.D2T2  *+B12[22], B10
    LDW.D2T2  *+B12[23], B11
    LDW.D2T2  *+B12[24], B13
    LDW.D2T2  *+B12[25], B12
    NOP       4
    B.S2      B3
    NOP       5

cessb_fallback_stock:
    ; PROC OFF or DATA/CW/AM/FM: arm click-free reset for next CESSB enable and
    ; tail-branch directly to stock dsp_tx_mod_ssb_run with A4, B4, A6, B3 intact.
    MVKL.S1   cessb_state, A1
    MVKH.S1   cessb_state, A1
    ZERO.L1   A2
    STW.D1T1  A2, *A1
    B.S1      dsp_tx_mod_ssb_run
    NOP       5

; ============================================================================
; Leaf helper: cessb_fir_pair
;   Runs symmetric 95-tap FIR (48 unique taps at B4) on complex (A10, A11)
;   using ring_i = A4 and ring_q = A4 + 0x200 (both 512 B aligned, 128 floats)
;   at wr_idx = A13. Updates A10 (filtered I) and A11 (filtered Q) in place.
;   Zero nested calls; clobbers only caller-saved A0..A9, B0..B2, B4..B8.
; ============================================================================
cessb_fir_pair:
    MVK.S2    2, B6                ; 2 passes: pass 2 = I (A10), pass 1 = Q (A11)
    MV.L2     B4, B8               ; save coeff base for pass 2
    MV.L1     A10, A8              ; x_new = I
    MVK.S1    127, A9              ; ring mask = 127

cessb_fir_chan_loop:
    ; Push x_new (A8) at ring[wr_idx & 127]
    AND.L1    A9, A13, A0
    SHL.S1    A0, 2, A0
    OR.L1     A4, A0, A1
    STW.D1T1  A8, *A1

    ; Center tap k = 47: acc = h[47] * ring[(wr_idx - 47) & 127]
    MVK.S1    47, A2
    SUB.L1    A13, A2, A0
    AND.L1    A9, A0, A0
    SHL.S1    A0, 2, A0
    OR.L1     A4, A0, A1
    LDW.D1T1  *A1, A3              ; ring[center]
    MVK.S2    188, B1              ; 47 * 4
    ADD.L2    B8, B1, B1
    LDW.D2T2  *B1, B2              ; h[47]
    NOP       4
    MPYSP.M1X A3, B2, A7           ; acc = h[47] * ring[center]

    ; Symmetric pair loop: k = 0..46 (i_a = wr_idx - k, i_b = wr_idx - 94 + k)
    MV.L1     A13, A5              ; i_a = wr_idx
    MVK.S1    94, A2
    SUB.L1    A13, A2, A6          ; i_b = wr_idx - 94
    MV.L2     B8, B4               ; reset coeff ptr to h[0]
    MVK.S2    47, B0

sym_fir_loop:
    AND.L1    A9, A5, A0
    AND.L1    A9, A6, A1
    SHL.S1    A0, 2, A0
    SHL.S1    A1, 2, A1
    OR.L1     A4, A0, A0
    OR.L1     A4, A1, A1
    LDW.D1T1  *A0, A2              ; ring[i_a]
    LDW.D1T1  *A1, A3              ; ring[i_b]
    LDW.D2T2  *B4, B2              ; h[k]
    ADD.D2    B4, 4, B4
    ADD.L1    -1, A5, A5           ; i_a--
    ADD.L1    1, A6, A6            ; i_b++
    ADD.L2    -1, B0, B0
    ADDSP.L1  A2, A3, A8           ; sum = ring[i_a] + ring[i_b]
    NOP       3
    MPYSP.M1X A8, B2, A8           ; prod = h[k] * sum
    NOP       3
    ADDSP.L1  A7, A8, A7           ; acc += prod
    NOP       3
    [B0] B.S2 sym_fir_loop
    NOP       5

    ; Pass 2 (B6 == 2): store filtered I in A10, switch to ring_q = A4 + 0x200 & x_new = A11.
    ; Pass 1 (B6 == 1): store filtered Q in A11 and return.
    ADD.L2    -1, B6, B6
    MV.L2     B6, B0
    [B0] MV.L1 A7, A10
    [!B0] MV.L1 A7, A11
    [B0] MV.L1 A11, A8
    MVK.S1    0x0200, A2
    [B0] OR.L1 A4, A2, A4
    [B0] B.S2 cessb_fir_chan_loop
    NOP       5

    B.S2      B3
    NOP       5

; ============================================================================
; Leaf helper: rsqrt_nr
;   Input: A4 = x > 0 (float32). Output: A4 = 1 / sqrt(x) (24-bit accurate).
;   1x RSQRSP + 2x Newton-Raphson: y = y * (1.5 - 0.5*x*y*y).
; ============================================================================
rsqrt_nr:
    RSQRSP.S1 A4, A5               ; y0 (~8-bit)
    MVKL.S1   0x3F000000, A6       ; 0.5f
    MVKH.S1   0x3F000000, A6
    MPYSP.M1  A4, A6, A6           ; half_x = 0.5f * x
    MVKL.S1   0x3FC00000, A7       ; 1.5f
    MVKH.S1   0x3FC00000, A7
    NOP       1
    ; NR iter 1
    MPYSP.M1  A5, A5, A8           ; y^2
    NOP       3
    MPYSP.M1  A6, A8, A8           ; half_x * y^2
    NOP       3
    SUBSP.L1  A7, A8, A8           ; 1.5 - half_x * y^2
    NOP       3
    MPYSP.M1  A5, A8, A5           ; y1 (~16-bit)
    NOP       3
    ; NR iter 2
    MPYSP.M1  A5, A5, A8
    NOP       3
    MPYSP.M1  A6, A8, A8
    NOP       3
    SUBSP.L1  A7, A8, A8
    NOP       3
    MPYSP.M1  A5, A8, A4           ; y2 (~24-bit)
    NOP       3
    B.S2      B3
    NOP       5

; ============================================================================
; Leaf helper: rcp_nr
;   Input: A4 = x > 0 (float32). Output: A4 = 1 / x (24-bit accurate).
;   1x RCPSP + 2x Newton-Raphson: y = y * (2.0 - x*y).
; ============================================================================
rcp_nr:
    RCPSP.S1  A4, A5               ; y0 (~8-bit)
    MVKL.S1   0x40000000, A7       ; 2.0f
    MVKH.S1   0x40000000, A7
    ; NR iter 1
    MPYSP.M1  A4, A5, A8           ; x * y
    NOP       3
    SUBSP.L1  A7, A8, A8           ; 2.0 - x * y
    NOP       3
    MPYSP.M1  A5, A8, A5           ; y1 (~16-bit)
    NOP       3
    ; NR iter 2
    MPYSP.M1  A4, A5, A8
    NOP       3
    SUBSP.L1  A7, A8, A8
    NOP       3
    MPYSP.M1  A5, A8, A4           ; y2 (~24-bit)
    NOP       3
    B.S2      B3
    NOP       5

; ============================================================================
; Read-only IEEE-754 float32 filter & LUT tables (704 B total)
; Original Parks-McClellan linear-phase designs (MIT).
; ============================================================================
cessb_fir1_half:
    .word 0x39433dc0, 0xba82a8fc, 0xbad71cd2, 0xbb17e883
    .word 0xbb25a528, 0xbb01a301, 0xba32e967, 0x3a7effde
    .word 0x3b184a0a, 0x3b30e88f, 0x3ae6fc07, 0xb9800beb
    .word 0xbb239b8c, 0xbb7f26b7, 0xbb69a406, 0xbab29a33
    .word 0x3afcf197, 0x3b9e3b2a, 0x3bbd93e6, 0x3b821e1d
    .word 0xb9351b2e, 0xbba1c3ab, 0xbc031e65, 0xbbf673ef
    .word 0xbb4d66f7, 0x3b6b3a08, 0x3c1db52f, 0x3c412077
    .word 0x3c081c1b, 0xb7d29481, 0xbc20fe0a, 0xbc861364
    .word 0xbc80afad, 0xbbdf5c41, 0x3bf24023, 0x3ca9f330
    .word 0x3cd6b94f, 0x3c9cf1e2, 0x38d6d910, 0xbcc7b911
    .word 0xbd3139de, 0xbd37d45e, 0xbcb05da2, 0x3cdb6b1e
    .word 0x3dbadf4f, 0x3e201542, 0x3e517d8d, 0x3e63b60a

cessb_fir2_half:
    .word 0x3a913665, 0x3ab4fed3, 0x3ac7756f, 0x3a839af8
    .word 0xb93e99c7, 0xbadae724, 0xbb387d59, 0xbb4345dd
    .word 0xbaf94d4f, 0x38848988, 0x3b035a84, 0x3b3af21b
    .word 0x3b00223e, 0xb9f709be, 0xbb5824b2, 0xbba29848
    .word 0xbb8c6827, 0xba9f1439, 0x3b40ad1f, 0x3bc522e8
    .word 0x3bc7a121, 0x3b2be9bf, 0xbb453a4c, 0xbc026e89
    .word 0xbc184598, 0xbbb8a2b4, 0x3aea4be9, 0x3c19fcd9
    .word 0x3c5383c2, 0x3c1d99e4, 0x39595fb8, 0xbc35375a
    .word 0xbc9442d5, 0xbc83c0ff, 0xbb8f9244, 0x3c498e12
    .word 0x3cd0b0fc, 0x3cdb26ac, 0x3c4be3de, 0xbc5b466c
    .word 0xbd208559, 0xbd4c8106, 0xbd089c4d, 0x3c653989
    .word 0x3dabbc1a, 0x3e21dda8, 0x3e5bc8f8, 0x3e7169d4

cessb_poly_phases:
    .word 0xbabe1b75, 0x3c879aaf, 0xbd45ca8d, 0x3ddf78f3
    .word 0x3f6eab0a, 0x3b6b5184, 0xbc8e8c33, 0x3c17c26a
    .word 0xbb045a22, 0x3cc7391e, 0xbda72ba8, 0x3e74a14d
    .word 0x3f62ceef, 0xbd953fe2, 0x3bf2124a, 0x3b61a0da
    .word 0xbb39b16f, 0x3cfde54d, 0xbde58a7c, 0x3ec4e679
    .word 0x3f4c493a, 0xbdf41985, 0x3cc686ba, 0xb9fe0cfd
    .word 0xbb50b900, 0x3d0da1f3, 0xbe0848f5, 0x3f08f165
    .word 0x3f2d5647, 0xbe0cee90, 0x3d06ed9e, 0xbb2885db
    .word 0xbb2885db, 0x3d06ed9e, 0xbe0cee90, 0x3f2d5647
    .word 0x3f08f165, 0xbe0848f5, 0x3d0da1f3, 0xbb50b900
    .word 0xb9fe0cfd, 0x3cc686ba, 0xbdf41985, 0x3f4c493a
    .word 0x3ec4e679, 0xbde58a7c, 0x3cfde54d, 0xbb39b16f
    .word 0x3b61a0da, 0x3bf2124a, 0xbd953fe2, 0x3f62ceef
    .word 0x3e74a14d, 0xbda72ba8, 0x3cc7391e, 0xbb045a22
    .word 0x3c17c26a, 0xbc8e8c33, 0x3b6b5184, 0x3f6eab0a
    .word 0x3ddf78f3, 0xbd45ca8d, 0x3c879aaf, 0xbabe1b75

cessb_weaver_lut:
    .word 0x3f800000, 0x00000000
    .word 0x3f3504f3, 0x3f3504f3
    .word 0x00000000, 0x3f800000
    .word 0xbf3504f3, 0x3f3504f3
    .word 0xbf800000, 0x00000000
    .word 0xbf3504f3, 0xbf3504f3
    .word 0x00000000, 0xbf800000
    .word 0x3f3504f3, 0xbf3504f3
    .align 32
