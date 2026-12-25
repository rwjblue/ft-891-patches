; FT-891 Controlled-Envelope SSB (CESSB) Speech Processor (DSP 02-05 / CS4270 only).
;
; Compact single-table Q17 79-tap Kaiser(5.0) FIR + symmetric Q15 64-tap polyphase
; implementation placed at L2 SRAM 0x11836000 (32-byte aligned, non-compact).
; Scratch L2 RAM: 0x11839000..0x11839CFF (3328 B):
;   0x11839000..0x11839BFF : 6 x 512 B (128-float) power-of-2 FIR delay rings
;   0x11839C00..0x11839C3F : 2 x 32 B (8-float) 1:8 polyphase interpolator rings
;   0x11839C40..0x11839CFF : CESSB state struct & callee-saved register save slots
;
; Hooks:
;   1. 0x1180a6cc (dsp_tx_proc_run_main): CALLP.S2 cessb_proc_bypass, B3 ||
;      Skips pre-filter dsp_tx_proc_compress when USB/LSB (mode <= 1), PROC ON
;      (low 12 bits != 0), and bit 14 == 0 (Menu 19-13 CESSB = ON).
;   2. 0x11815c70 (dsp_tx_mod_run): CALLP.S2 cessb_mod_ssb_hook, B3 ||
;      (A4 = I_96k[32], B4 = Q_96k[32], A6 = IF_out_96k[32])
;      Falls back bit-exact to stock dsp_tx_mod_ssb_run when PROC OFF, mode >= 2,
;      or bit 14 == 1 (Menu 19-13 CESSB = OFF).
;      Uses stock DSP math helpers (dsp_memset, dsp_fast_sqrtf, dsp_math_divf,
;      dsp_math_cosf, dsp_math_sinf) to fit all 4 DSP patches (ft891_scope +
;      dsp-idle + cat-dvs-upload + cessb) under the 131,072 B 2-sector NOR ceiling.

; ============================================================================
; Hook 1: cessb_proc_bypass (0x1180a6cc)
; ============================================================================
cessb_proc_bypass:
    MVKL.S1   dsp_reg_tx_mode, A1
    MVKH.S1   dsp_reg_tx_mode, A1
    LDHU.D1T1 *A1, A0              ; tx_mode: USB=0, LSB=1
    LDHU.D1T1 *+A1[5], A2          ; raw 0x56 word (+10 B): bit 14 = CESSB_BYPASS
    MVK.S1    0x0FFF, A1
    NOP       3
    SHRU.S1   A0, 1, A3            ; != 0 if mode >= 2
    AND.L1    A1, A2, A0           ; level = raw & 0x0FFF
    SHRU.S1   A2, 14, A1           ; != 0 if bit 14 set
    OR.L1     A3, A1, A1           ; != 0 if bypassed (predicate reg A1)
    [A1] ZERO.L1 A0
    [A0] BNOP.S2 B3, 5             ; active -> skip stock pre-compressor
    B.S1      dsp_tx_proc_compress ; inactive -> run stock pre-compressor
    NOP       5

; ============================================================================
; Hook 2: cessb_mod_ssb_hook (0x11815c70)
;   Entry: A4 = I_96k[32], B4 = Q_96k[32], A6 = IF_out_96k[32], B3 = return addr
; ============================================================================
cessb_mod_ssb_hook:
    MVKL.S1   dsp_reg_tx_mode, A1
    MVKH.S1   dsp_reg_tx_mode, A1
    LDHU.D1T1 *A1, A0
    LDHU.D1T1 *+A1[5], A2
    MVK.S1    0x0FFF, A1
    NOP       3
    SHRU.S1   A0, 1, A3
    AND.L1    A1, A2, A0
    SHRU.S1   A2, 14, A1
    OR.L1     A3, A1, A1
    [A1] ZERO.L1 A0
    [!A0] BNOP.S1 cessb_fallback_stock, 5

    ; Save callee-saved regs (zero B15 stack used).
    MVKL.S2   cessb_state, B1
    MVKH.S2   cessb_state, B1
    STW.D2T2  B12, *+B1[25]
    MV.L2     B1, B12
    STW.D2T1  A10, *+B12[16]
    STW.D2T1  A11, *+B12[17]
    STW.D2T1  A12, *+B12[18]
    STW.D2T1  A13, *+B12[19]
    STW.D2T1  A14, *+B12[20]
    STW.D2T1  A15, *+B12[21]
    STW.D2T2  B10, *+B12[22]
    STW.D2T2  B11, *+B12[23]
    STW.D2T2  B13, *+B12[24]

    ; Anchor B13 at cessb_weaver_lut; check click-free reset while preserving args.
    MVKL.S2   cessb_weaver_lut, B13
    MVKH.S2   cessb_weaver_lut, B13
    MVKL.S2   dsp_tx_mod_ssb_cached_shift, B1
    MVKH.S2   dsp_tx_mod_ssb_cached_shift, B1
    LDW.D2T1  *+B12[0], A0         ; active_flag
    LDW.D2T2  *+B1[3], B0          ; dsp_tx_mod_ssb_nco_cos_phase (+12 B)
    MV.L2     B3, B10              ; save outer return addr
    MV.L1     A6, A14              ; IF_out_96k
    MV.L1     A4, A15              ; I_96k
    MV.L2     B4, B11              ; Q_96k
    [!A0] BNOP.S1 cessb_do_reset, 5
    [B0] BNOP.S2 cessb_after_reset, 5

cessb_do_reset:
    ; Zero 0x11839000..0x11839C7F (3200 B: rings + cessb_state[0..15], incl. nco_s & cached_inc)
    ; via stock dsp_memset, preserving callee-saved slots cessb_state[16..25] at 0x11839C80+.
    MVKL.S1   cessb_ring_pre_i, A4
    MVKH.S1   cessb_ring_pre_i, A4
    ZERO.L2   B4
    MVK.S1    3200, A6
    CALLP.S2  dsp_memset, B3

    ; Init active_flag(non-zero), nco_c, min_gain, sentinel all = 1.0f (leaves B1=cached_shift).
    LDW.D2T1  *+B13[8], A1         ; 1.0f (0x3f800000 != 0)
    MVKL.S1   dsp_tx_proc_min_gain, A3
    MVKH.S1   dsp_tx_proc_min_gain, A3
    MVKL.S2   dsp_tx_mod_ssb_cached_shift, B1
    MVKH.S2   dsp_tx_mod_ssb_cached_shift, B1
    STW.D2T1  A1, *+B12[0]         ; active_flag != 0
    STW.D2T1  A1, *+B12[8]         ; nco_c = 1.0f
    STW.D1T1  A1, *A3              ; COMP meter min_gain = 1.0f
    STW.D2T1  A1, *+B1[3]          ; nco_cos_phase sentinel = 1.0f

cessb_after_reset:
    ; B1 = dsp_tx_mod_ssb_cached_shift. Compute phase_inc = pi/2 + shift*(pi/4800),
    ; pre-fold scale_Q = sideband_sign * (0.281f / 32768), and update cos/sin on change.
    MVKL.S1   dsp_reg_tx_if_shift, A1
    MVKH.S1   dsp_reg_tx_if_shift, A1
    LDH.D1T1  *A1, A2              ; tx_if_shift
    LDW.D2T1  *+B1[5], A3          ; sideband_sign (+20 B)
    LDW.D2T1  *+B13[15], A1        ; 0.281f / 32768.0f
    LDW.D2T1  *+B13[18], A4        ; pi/4800.0f
    LDW.D2T1  *+B13[19], A5        ; pi/2.0f
    LDW.D2T2  *+B12[12], B0        ; cached_inc
    INTSP.L1  A2, A6               ; A2 ready!
    MPYSP.M1  A3, A1, A3           ; scale_Q = sideband_sign * (0.281f/32768)
    NOP       2
    MPYSP.M1  A6, A4, A6           ; shift * (pi/4800)
    STW.D2T1  A3, *+B12[14]        ; cache scale_Q for phase_loop
    NOP       2
    ADDSP.L1  A6, A5, A4           ; phase_inc = pi/2 + shift * (pi/4800)
    NOP       3
    CMPEQ.L1X A4, B0, A0
    [A0] BNOP.S1 cessb_start_block, 5

    STH.D2T1  A2, *B1              ; keep stock cached_shift synced
    STW.D2T1  A4, *+B1[2]          ; keep stock phase_inc synced
    STW.D2T1  A4, *+B12[12]
    MV.L1     A4, A12
    CALLP.S2  dsp_math_cosf, B3
    STW.D2T1  A4, *+B12[10]
    MV.L1     A12, A4
    CALLP.S2  dsp_math_sinf, B3
    STW.D2T1  A4, *+B12[11]

cessb_start_block:
    LDW.D2T1  *+B12[1], A13        ; wr_idx (always multiple of 4 at block start!)

; ============================================================================
; Outer 12 kHz sample loop (4 samples/block; stops when (wr_idx & 3) == 0)
; ============================================================================
cessb_sample_loop:
    ; 1. Read decimated I/Q sample (advance pointers by 32 B).
    LDW.D1T1  *A15, A10
    LDW.D2T1  *B11, A11
    MVK.S1    32, A1
    ADD.L1    A15, A1, A15
    ADD.L2X   B11, A1, B11

    ; 2. Weaver fold (-1500 Hz -> sin offset = -2).
    MVK.S1    -2, A0
    CALLP.S2  cessb_weaver_rot, B3

    ; 3. Pre-FIR1 (79-tap Q17 Kaiser LP).
    MVKL.S1   cessb_ring_pre_i, A4
    MVKH.S1   cessb_ring_pre_i, A4
    CALLP.S2  cessb_fir_pair, B3

    ; 4. Complex envelope clipper (drive * (If, Qf) clamped to |z| <= 0.106f).
    MVKL.S1   dsp_tx_proc_drive_gain, A1
    MVKH.S1   dsp_tx_proc_drive_gain, A1
    LDW.D1T1  *A1, A2              ; drive_gain
    LDW.D2T1  *+B13[9], A6         ; LIMIT_SQ (preserved across cessb_mag_sq)
    LDW.D2T1  *+B13[10], A5        ; LIMIT (preserved across cessb_mag_sq)
    NOP       2
    MPYSP.M1  A10, A2, A10
    MPYSP.M1  A11, A2, A11
    NOP       3
    CALLP.S2  cessb_mag_sq, B3     ; A4 = A10^2 + A11^2 (clobbers only A3, A4)
    CMPGTSP.S1 A4, A6, A0
    [!A0] BNOP.S1 cessb_no_clip, 5

    CALLP.S2  cessb_scale_mag, B3  ; A4 = LIMIT / sqrt(m2); A10 *= A4; A11 *= A4
    MVKL.S1   dsp_tx_proc_min_gain, A1
    MVKH.S1   dsp_tx_proc_min_gain, A1
    LDW.D1T1  *A1, A2              ; current COMP min_gain
    NOP       4
    CMPLTSP.S1 A4, A2, A0
    [A0] STW.D1T1 A4, *A1

cessb_no_clip:
    ; 5. FIR1 cleanup (79-tap Q17 Kaiser LP).
    MVKL.S1   cessb_ring_f1_i, A4
    MVKH.S1   cessb_ring_f1_i, A4
    CALLP.S2  cessb_fir_pair, B3

    ; 6. W9GR Overshoot Compensator (3-sample centered peak stretcher, g = 1.95f).
    CALLP.S2  cessb_mag_sq, B3     ; A4 = A10^2 + A11^2
    LDW.D2T1  *+B13[13], A7        ; 1e-12f
    NOP       4
    CMPGTSP.S1 A4, A7, A0
    [!A0] ZERO.L1 A4               ; default m_next = 0
    [!A0] BNOP.S1 cessb_have_mnext, 5
    CALLP.S2  dsp_fast_sqrtf, B3   ; A4 = m_next = sqrt(m2)

cessb_have_mnext:
    LDW.D2T1  *+B12[4], A2         ; os_m0
    LDW.D2T1  *+B12[5], A3         ; os_i1
    LDW.D2T1  *+B12[6], A6         ; os_q1
    LDW.D2T1  *+B12[7], A5         ; os_m1
    LDW.D2T1  *+B13[10], A8        ; LIMIT
    STW.D2T1  A10, *+B12[5]
    STW.D2T1  A11, *+B12[6]
    STW.D2T1  A4, *+B12[7]         ; os_m1 = m_next
    STW.D2T1  A5, *+B12[4]
    MV.L1     A3, A10
    MV.L1     A6, A11

    CMPGTSP.S1 A5, A2, A0
    [A0] MV.L1 A5, A2              ; A2 = max(m0, m1)
    CMPGTSP.S1 A4, A2, A0
    [A0] MV.L1 A4, A2              ; A2 = max(m0, m1, m_next)

    CMPGTSP.S1 A2, A8, A0
    [!A0] BNOP.S1 cessb_no_os, 5

    ; denom = 1 + 1.95*(peak/LIMIT - 1) = (1.95/LIMIT)*peak - 0.95
    LDW.D2T1  *+B13[11], A5        ; 1.95f / LIMIT
    LDW.D2T1  *+B13[12], A6        ; 0.95f
    NOP       3
    MPYSP.M1  A2, A5, A5
    LDW.D2T1  *+B13[8], A4         ; 1.0f (overlaps MPYSP latency!)
    NOP       2
    SUBSP.L1  A5, A6, A5           ; denom
    NOP       3
    MV.L2X    A5, B4
    CALLP.S2  cessb_div_scale, B3  ; A10 /= denom; A11 /= denom

cessb_no_os:
    ; 7. Final FIR2 cleanup (shared 79-tap Q17 Kaiser LP).
    MVKL.S1   cessb_ring_f2_i, A4
    MVKH.S1   cessb_ring_f2_i, A4
    CALLP.S2  cessb_fir_pair, B3

    ; 8. Weaver unfold (+1500 Hz -> sin offset = +2, negates sin cleanly!).
    MVK.S1    2, A0
    CALLP.S2  cessb_weaver_rot, B3

    ; 9. Push (Iu, Qu) into 32 B aligned polyphase rings (interp_q = interp_i + 32 = *+A2[8]).
    AND.L1    7, A13, A0
    SHL.S1    A0, 2, A0
    MVKL.S1   cessb_interp_i, A8
    MVKH.S1   cessb_interp_i, A8
    OR.L1     A8, A0, A2
    STW.D1T1  A10, *A2
    STW.D1T1  A11, *+A2[8]

    ; 10. Generate 8 interpolated & quadrature-mixed 96 kHz IF samples (p = 0..7).
    ZERO.L2   B6

cessb_phase_loop:
    SHRU.S2   B6, 2, B0            ; 0 for p=0..3, 1 for p=4..7
    MV.L2     B6, B2
    [B0] SUB.L2 7, B6, B2          ; mirrored phase 7 - p
    SHL.S2    B2, 4, B2            ; * 16 B per phase
    MVK.S2    80, B1               ; offset of cessb_poly_q15 from B13 (32 + 48)
    ADD.L2    B13, B1, B5
    ADD.L2    B5, B2, B5
    [B0] ADD.D2 B5, 14, B5         ; reverse start for p=4..7
    MVK.S2    2, B7
    [B0] MVK.S2 -2, B7

    ZERO.L1   A10
    ZERO.L1   A11
    MV.L1     A13, A3
    MVK.S2    8, B0

cessb_poly_tap_loop:
    LDH.D2T2  *B5, B4              ; h_poly (ready at cycle 5)
    AND.L1    7, A3, A0
    SHL.S1    A0, 2, A0
    OR.L1     A8, A0, A1           ; &interp_i[idx]
    LDW.D1T1  *A1, A4              ; interp_i[idx] (ready at cycle 9)
    LDW.D1T1  *+A1[8], A5          ; interp_q[idx] (ready at cycle 10)
    INTSP.L2  B4, B4               ; B4 ready! (INTSP retires on .L2 at i+3, ready at i+4)
    ADD.L2    B5, B7, B5
    ADD.L2    -1, B0, B0           ; i+2 on .L2 (clears INTSP.L2 write port at i+3)
    ADD.L1    -1, A3, A3           ; i+3 on .L1 (disjoint from .L2 write port)
    MPYSP.M1X A4, B4, A6           ; A4 & B4 both ready!
    MPYSP.M1X A5, B4, A7           ; A5 & B4 both ready!
    NOP       3
    ADDSP.L1  A10, A6, A10
    ADDSP.L1  A11, A7, A11
    NOP       3
    [B0] BNOP.S2 cessb_poly_tap_loop, 5

    ; Advance 24 kHz NCO phasor & quadrature-mix with pre-folded scale_I/scale_Q.
    LDW.D2T1  *+B12[8], A2         ; nco_c
    LDW.D2T1  *+B12[9], A3         ; nco_s
    LDW.D2T2  *+B12[10], B1        ; inc_c
    LDW.D2T2  *+B12[11], B2        ; inc_s
    LDW.D2T1  *+B13[15], A1        ; scale_I = 0.281f / 32768.0f
    LDW.D2T2  *+B12[14], B4        ; scale_Q = sideband_sign * scale_I
    LDW.D2T1  *+B13[16], A6        ; +0.30f
    LDW.D2T1  *+B13[17], A7        ; -0.30f
    MPYSP.M1X A2, B1, A4           ; c*ic
    MPYSP.M1X A3, B2, A5           ; s*is
    MPYSP.M1X A3, B1, A0           ; s*ic
    MPYSP.M1X A2, B2, A2           ; c*is
    MPYSP.M1  A10, A1, A10         ; A10 *= scale_I (overlaps NCO MPYSP latency!)
    MPYSP.M1X A11, B4, A11         ; A11 *= scale_Q (overlaps NCO MPYSP latency!)
    SUBSP.L1  A4, A5, A4           ; new nco_c (A4 & A5 ready!)
    ADDSP.L1  A0, A2, A3           ; new nco_s (A0 & A2 ready!)
    NOP       3
    STW.D2T1  A4, *+B12[8]
    STW.D2T1  A3, *+B12[9]
    MPYSP.M1  A10, A4, A4          ; A10*scale_I * nco_c
    MPYSP.M1  A11, A3, A5          ; A11*scale_Q * nco_s
    NOP       3
    ADDSP.L1  A4, A5, A4           ; final IF sample
    NOP       3
    CMPGTSP.S1 A4, A6, A0
    [A0] MV.L1 A6, A4
    CMPLTSP.S1 A4, A7, A0
    [A0] MV.L1 A7, A4
    STW.D1T1  A4, *A14
    ADD.D1    A14, 4, A14

    ADD.L2    1, B6, B6
    CMPEQ.L2  8, B6, B0
    [!B0] BNOP.S2 cessb_phase_loop, 5

    ; Advance wr_idx; loop until (wr_idx & 3) == 0 (4 samples per block).
    ADD.L1    1, A13, A13
    AND.L1    3, A13, A0
    [A0] BNOP.S1 cessb_sample_loop, 5
    STW.D2T1  A13, *+B12[1]

    ; Once per 32-sample block: renormalize NCO phasor (nco_c, nco_s).
    LDW.D2T1  *+B12[8], A10
    LDW.D2T1  *+B12[9], A11
    LDW.D2T1  *+B13[8], A5         ; 1.0f (preserved across cessb_mag_sq)
    NOP       4
    CALLP.S2  cessb_mag_sq, B3     ; A4 = nco_c^2 + nco_s^2
    CALLP.S2  cessb_scale_mag, B3  ; A10 /= mag; A11 /= mag
    STW.D2T1  A10, *+B12[8]
    STW.D2T1  A11, *+B12[9]

    ; Restore callee-saved regs and return via B3.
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
    BNOP.S2   B3, 5

cessb_fallback_stock:
    ; A0 is guaranteed 0 on entry from [!A0] BNOP cessb_fallback_stock!
    MVKL.S1   cessb_state, A1
    MVKH.S1   cessb_state, A1
    STW.D1T1  A0, *A1
    B.S1      dsp_tx_mod_ssb_run
    NOP       5

; ============================================================================
; Compact math helpers (A12 preserves helper return addr across stock calls)
; ============================================================================
cessb_mag_sq:
    MPYSP.M1  A10, A10, A4
    MPYSP.M1  A11, A11, A3         ; leaves A5, A6, A7 intact for callers!
    NOP       3
    ADDSP.L1  A4, A3, A4
    NOP       3
    BNOP.S2   B3, 5

cessb_scale_mag:
    MV.L1X    B3, A12
    STW.D2T1  A5, *+B12[3]         ; save numerator across dsp_fast_sqrtf
    CALLP.S2  dsp_fast_sqrtf, B3
    MV.L2X    A4, B4
    LDW.D2T1  *+B12[3], A4
    NOP       4
    BNOP.S1   cessb_div_scale_body, 5

cessb_div_scale:
    MV.L1X    B3, A12
cessb_div_scale_body:
    CALLP.S2  dsp_math_divf, B3
    MV.L2X    A12, B3
    MPYSP.M1  A10, A4, A10
    MPYSP.M1  A11, A4, A11
    NOP       3
    BNOP.S2   B3, 5

; ============================================================================
; Leaf helper: cessb_weaver_rot (cessb_weaver_lut anchored directly at B13 + 0)
;   A0 = -2 (fold -1500 Hz) or +2 (unfold +1500 Hz):
;   wc = lut[k & 7], ws = lut[(k + A0) & 7] -> I' = I*wc + Q*ws, Q' = Q*wc - I*ws.
; ============================================================================
cessb_weaver_rot:
    AND.L1    7, A13, A1
    ADD.L1    A13, A0, A2
    AND.L1    7, A2, A2
    SHL.S1    A1, 2, A1
    SHL.S1    A2, 2, A2
    ADD.L2X   B13, A1, B4
    ADD.L2X   B13, A2, B5
    LDW.D2T1  *B4, A2              ; wc
    LDW.D2T1  *B5, A3              ; ws (+sin for fold, -sin for unfold)
    NOP       4
    MPYSP.M1  A10, A2, A4
    MPYSP.M1  A11, A3, A5
    MPYSP.M1  A11, A2, A6
    MPYSP.M1  A10, A3, A7
    NOP       3
    ADDSP.L1  A4, A5, A10
    SUBSP.L1  A6, A7, A11
    NOP       3
    BNOP.S2   B3, 5

; ============================================================================
; Leaf helper: cessb_fir_pair
;   Symmetric 79-tap Q17 Kaiser(5.0) LP FIR (fc = 1380 Hz, -3 dB = 1319 Hz,
;   0.08 dB passband ripple <= 1150 Hz, -53.5 dB single-stage / -107.1 dB cascaded >= 1650 Hz).
;   Center tap h[39] is pre-halved (30126 -> 15063, exact) so k=39 evaluates
;   (x[n-39] + x[n-39]) * (h[39]/2) == x[n-39] * h[39] bit-exact in the loop.
; ============================================================================
cessb_fir_pair:
    MVK.S2    2, B1                ; B1 = channel counter (2 -> 1 -> 0, predicate reg)
    MVK.S2    144, B8              ; offset of cessb_fir_q15 from B13 (32+48+64)
    ADD.L2    B13, B8, B8
    MV.L1     A10, A8
    MVK.S1    127, A9

cessb_fir_chan_loop:
    AND.L1    A9, A13, A0
    SHL.S1    A0, 2, A0
    OR.L1     A4, A0, A1
    STW.D1T1  A8, *A1
    ZERO.L1   A7                   ; acc = 0.0f
    MV.L1     A13, A5              ; n - k
    MVK.S1    78, A2               ; 79 - 1
    SUB.L1    A13, A2, A6          ; n - 78 + k
    MV.L2     B8, B4               ; &cessb_fir_q15[0]
    MVK.S2    40, B0               ; 40 symmetric pairs (k = 0..39)

sym_fir_loop:
    LDH.D2T2  *B4, B2              ; h[k] (ready in 4 cycles)
    AND.L1    A9, A5, A0
    AND.L1    A9, A6, A1
    SHL.S1    A0, 2, A0
    SHL.S1    A1, 2, A1
    OR.L1     A4, A0, A0
    OR.L1     A4, A1, A1
    INTSP.L2  B2, B2               ; ready in 3 cycles
    LDW.D1T1  *A0, A2              ; x[n - k]
    LDW.D1T1  *A1, A3              ; x[n - 78 + k]
    ADD.D2    B4, 2, B4
    ADD.L1    -1, A5, A5
    ADD.L1    1, A6, A6
    ADD.L2    -1, B0, B0
    ADDSP.L1  A2, A3, A8           ; A2 & A3 ready!
    NOP       3
    MPYSP.M1X A8, B2, A8           ; A8 & B2 ready!
    NOP       3
    ADDSP.L1  A7, A8, A7
    NOP       3
    [B0] BNOP.S2 sym_fir_loop, 5

    LDW.D2T2  *+B13[14], B2        ; 1/131072.0f (ready in 4 cycles)
    ADD.L2    -1, B1, B1           ; 2->1 (I done), 1->0 (Q done)
    MVK.S1    0x0200, A2
    MV.L1     A11, A8
    [B1] OR.L1 A4, A2, A4          ; switch ring_i -> ring_q for Q pass
    MPYSP.M1X A7, B2, A7           ; B2 ready!
    NOP       3
    [B1] MV.L1 A7, A10
    [!B1] MV.L1 A7, A11
    [B1] BNOP.S2 cessb_fir_chan_loop, 5
    BNOP.S2   B3, 5

; ============================================================================
; Read-only tables anchored at B13 (224 B total):
;   +0..+28   cessb_weaver_lut     (8 circular float32 cosines = 32 B)
;   +32..+76  cessb_consts[0..11]  (12 float32 constants = 48 B, B13[8..19])
;   +80..+140 cessb_poly_q15       (64-tap phases 0..3, 32 packed int16 = 64 B)
;   +144..+220 cessb_fir_q15       (79-tap Kaiser(5.0) half, h[39] pre-halved = 80 B)
; ============================================================================
cessb_weaver_lut:
    .word 0x3f800000, 0x3f3504f3, 0x00000000, 0xbf3504f3
    .word 0xbf800000, 0xbf3504f3, 0x00000000, 0x3f3504f3

cessb_consts:
    .word 0x3f800000, 0x3c381733, 0x3dd91687, 0x41932b79
    .word 0x3f733333, 0x2b8cbccc, 0x37000000, 0x370fdf3b
    .word 0x3e99999a, 0xbe99999a, 0x3a2b92a6, 0x3fc90fdb

cessb_poly_q15:
    .word 0x0176ffb4, 0x0a65fbda, 0xfcb47bae, 0x0057000e
    .word 0x02cdff8b, 0x1bb5f700, 0xf33d7529, 0xff8d0327
    .word 0x0423ff4c, 0x2f80f237, 0xee0d68d1, 0xff1e04f7
    .word 0x052cff15, 0x4430ee71, 0xecb857ed, 0xfefd058f

cessb_fir_q15:
    .word 0x00270004, 0x00470047, 0xffb40012, 0xff44ff5a
    .word 0x005aff9e, 0x01860126, 0xffdf0119, 0xfd54fe57
    .word 0xff5bfd9a, 0x042501f9, 0x0256047d, 0xfa30fe49
    .word 0xfa7df861, 0x077c004e, 0x0b5a0c4d, 0xf7140380
    .word 0xe811eba4, 0x09e4f1bf, 0x50512c4f, 0x3ad76b8c
    .align 32
