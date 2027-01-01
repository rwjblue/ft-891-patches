; FT-891 Spectral Digital Noise Reduction (NR2) for DSP 02-05 (CS4270 only).
;
; Clean-room MIT implementation of:
;   - 128-pt radix-2 STFT / 64-sample hop / symmetric sqrt-Hann OLA at 12 kHz
;     reusing stock dsp_fft_radix2 (0x11816200), dsp_fft_bitrev (0x11816ac0),
;     and the exact first 64 entries of dsp_fft_twiddles_512 (0x1181e090).
;   - Gerkmann & Hendriks (2012) unbiased MMSE-SPP noise PSD estimator
;     (xi_H1 = 15 dB, P(H1) = 0.5, stagnation guard).
;   - Ephraim & Malah (1985) MMSE-LSA gain with decision-directed a-priori SNR
;     and analytic Abramowitz & Stegun 5.1.53/54 E1(v) approximation (0 B LUT).
;   - 3-bin frequency smoothing + asymmetric temporal smoothing (0.65 open /
;     0.25 close) + wet/dry blend across DNR levels 1..15 + [-0.98f, +0.98f]
;     clip guard.
;
; Persistent L2 SRAM (0x11838480..0x11838FDF, 2912 B, strictly inside
; experimental_dsp_l2_ram and disjoint from cat-dvs-upload & cessb):
;   0x11838480 (+0x000,  64 B): sd_hdr (16 words: active, inited, inW, acc,
;                               outW, outR, lastMode, curLevel, gMin, alphaDD,
;                               oneMinusAlphaDD, wet, oneMinusWet, samplesPtr,
;                               tmp0, tmp1)
;   0x118384C0 (+0x040, 256 B): sd_win[64]        (half sqrt-Hann window)
;   0x118385C0 (+0x140, 256 B): sd_ola[64]        (overlap-add tail)
;   0x118386C0 (+0x240, 512 B): sd_in_ring[128]   (128-sample input ring)
;   0x118388C0 (+0x440, 512 B): sd_out_ring[128]  (128-sample output ring)
;   0x11838AC0 (+0x640, 260 B): sd_noise_psd[65]
;   0x11838BC4 (+0x744, 260 B): sd_spp_bar[65]
;   0x11838CC8 (+0x848, 260 B): sd_prev_gain[65]
;   0x11838DCC (+0x94C, 260 B): sd_prev_gamma[65]
;   0x11838ED0 (+0xA50, 260 B): sd_g_smooth[65]
;
; Per-hop scratch in stock dsp_fft_work_buf (0x118288A0, CW/FM-only, idle in SSB):
;   0x118288A0 (1024 B): fft_buf[128] complex {re, im}
;   0x11828CA0 ( 260 B): power[65]
;   0x11828DB0 ( 260 B): raw_gain[65]
;
; Hooks (non-compact 32-bit fetch packets, zero collision with dsp-idle):
;   1. 0x11815114 (dsp_main): CALLP.S2 spectral_dnr_boot_init, B3
;      Calls stock dsp_dnr_init, enables dsp_reg_valid_mask[0x48] = 1,
;      defaults dsp_reg_table[0x48] = 1 (SPECTRAL ON), and fills sd_win[0..63].
;   2. 0x1180da40 (dsp_dnr_update, after c6xabi_push_rts):
;      CALLP.S2 spectral_dnr_hook, B3 (A13 = 48-float AF buffer).
;      Fallback path executes displaced B15 -= 392 and returns to 0x1180da44.
;      Active path runs Spectral NR and exits via stock c6xabi_pop_rts.

; ============================================================================
; Hook 1: spectral_dnr_boot_init (0x11815114)
;   Preserves callee-saved registers A10..A15, B10..B14, B15, and return B3.
; ============================================================================
spectral_dnr_boot_init:
    ; Save return B3 in B11 (dsp_main init sequence has no live callee-saved regs here).
    MV.L2     B3, B11

    ; 1. Run stock dsp_dnr_init first.
    CALLP.S2  dsp_dnr_init, B3

    ; 2. Enable UART0 opcode 0x48 in dsp_reg_valid_mask (0x1183219C)
    ;    and default dsp_reg_spectral_dnr (0x1183209C) = 1 (SPECTRAL ON).
    MVK.S1    1, A0
    MVKL.S1   dsp_reg_valid_mask_48, A1
    MVKH.S1   dsp_reg_valid_mask_48, A1
    MVKL.S1   dsp_reg_spectral_dnr, A2
    MVKH.S1   dsp_reg_spectral_dnr, A2
    STH.D1T1  A0, *A1
    STH.D1T1  A0, *A2

    ; 3. Clear sd_hdr[0] (active = 0).
    MVKL.S2   sd_hdr, B12
    MVKH.S2   sd_hdr, B12
    ZERO.L1   A0
    STW.D2T1  A0, *+B12[0]

    ; 4. Precompute symmetric half sqrt-Hann window sd_win[0..63]:
    ;    sd_win[i] = sqrt(0.5 * (1.0 - cos((i + 0.5) * 2*pi/128)))
    MVKL.S2   sdnr_consts, B13
    MVKH.S2   sdnr_consts, B13
    MVKL.S1   sd_win, A10
    MVKH.S1   sd_win, A10
    ZERO.L1   A11                  ; i = 0..63
    MVK.S2    64, B10

boot_win_loop:
    INTSP.L1  A11, A4              ; float(i) (ready in 3)
    LDW.D2T2  *+B13[0], B4         ; 0.5f (ready in 4)
    LDW.D2T2  *+B13[2], B5         ; 2*pi/128 (ready in 4)
    NOP       3
    ADDSP.L1X A4, B4, A4           ; i + 0.5f
    NOP       3
    MPYSP.M1X A4, B5, A4           ; (i + 0.5f) * 2*pi/128
    NOP       3
    CALLP.S2  dsp_math_cosf, B3    ; A4 = cos(angle)
    LDW.D2T1  *+B13[1], A5         ; 1.0f
    LDW.D2T2  *+B13[0], B5         ; 0.5f
    NOP       4
    SUBSP.L1  A5, A4, A4           ; 1.0 - cos(angle)
    NOP       3
    MPYSP.M1X A4, B5, A4           ; 0.5 * (1.0 - cos)
    NOP       3
    CALLP.S2  dsp_fast_sqrtf, B3   ; A4 = sqrt(...)
    MVK.S1    63, A1
    AND.L1    A11, A1, A1
    SHL.S1    A1, 2, A1
    ADD.L1    A10, A1, A1
    STW.D1T1  A4, *A1
    ADD.L1    1, A11, A11
    ADD.L2    -1, B10, B10
    MV.L2     B10, B0
    [B0] BNOP.S2 boot_win_loop, 5

    ; 5. Reconstruct trimmed stock FFT twiddle tables at boot (reclaims 6,144 B of .dat flash):
    ;    dsp_fft_twiddles_1024[k] = (cos(ang), sin(ang)), ang = bitrev9(k) * pi/512  (k = 0..511)
    ;    dsp_fft_twiddles_512[k]  = dsp_fft_twiddles_1024[k]                         (k = 0..255)
    MVKL.S1   dsp_fft_twiddles_1024, A10
    MVKH.S1   dsp_fft_twiddles_1024, A10
    MVKL.S2   dsp_fft_twiddles_512, B12
    MVKH.S2   dsp_fft_twiddles_512, B12
    MVKL.S1   0x3bc90fdb, A12      ; 2*pi/1024 (pi/512)
    MVKH.S1   0x3bc90fdb, A12
    ZERO.L1   A11                  ; k = 0..511
    MVK.S2    512, B10

boot_tw_loop:
    MV.L1     A11, A1              ; x = k
    ZERO.L1   A4                   ; r = 0
    MVK.S2    9, B0
boot_bitrev_loop:
    AND.L1    1, A1, A2            ; x & 1
    SHL.S1    A4, 1, A4            ; r <<= 1
    OR.L1     A4, A2, A4           ; r |= (x & 1)
    SHRU.S1   A1, 1, A1            ; x >>= 1
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 boot_bitrev_loop, 5

    INTSP.L1  A4, A4               ; float(bitrev9(k))
    NOP       3
    MPYSP.M1  A4, A12, A13         ; A13 = ang = bitrev9(k) * pi/512
    NOP       3
    MV.L1     A13, A4
    CALLP.S2  dsp_math_cosf, B3    ; A4 = cos(ang)
    MV.L1     A4, A14              ; A14 = cos(ang)
    MV.L1     A13, A4
    CALLP.S2  dsp_math_sinf, B3    ; A4 = sin(ang)

    MVK.S1    511, A1
    AND.L1    A11, A1, A1
    SHL.S1    A1, 3, A1
    ADD.L1    A10, A1, A1
    STW.D1T1  A14, *+A1[0]         ; dsp_fft_twiddles_1024[k].re
    STW.D1T1  A4,  *+A1[1]         ; dsp_fft_twiddles_1024[k].im

    MVK.S1    256, A2
    CMPLT.L1  A11, A2, A0
    [!A0] BNOP.S1 boot_tw_next, 5
    MVK.S1    255, A1
    AND.L1    A11, A1, A1
    SHL.S1    A1, 3, A1
    ADD.L2X   B12, A1, B1
    STW.D2T1  A14, *+B1[0]         ; dsp_fft_twiddles_512[k].re
    STW.D2T1  A4,  *+B1[1]         ; dsp_fft_twiddles_512[k].im

boot_tw_next:
    ADD.L1    1, A11, A11
    ADD.L2    -1, B10, B10
    MV.L2     B10, B0
    [B0] BNOP.S2 boot_tw_loop, 5

    BNOP.S2   B11, 5

; ============================================================================
; Hook 2: spectral_dnr_hook (0x1180da40 inside dsp_dnr_update)
;   Entered after c6xabi_push_rts with A13 = 48-float AF buffer, B3 = 0x1180da44.
;   Fallback path MUST preserve A0, A4, A10, A11, A13, B0, B4, B14, B15!
; ============================================================================
spectral_dnr_hook:
    ; Gate check using ONLY scratch regs A1, A2, A5..A7, B2, B5, B6 (preserves A0, A4, A10..A13, B0, B4, B14, B15).
    MVKL.S1   dsp_reg_rx_mode, A5
    MVKH.S1   dsp_reg_rx_mode, A5
    LDHU.D1T1 *A5, A6              ; rx_mode: USB=0, LSB=1
    MVKL.S1   dsp_reg_spectral_dnr, A7
    MVKH.S1   dsp_reg_spectral_dnr, A7
    LDHU.D1T1 *A7, A1              ; opcode 0x48: 0=YAESU, 1=SPECTRAL
    LDHU.D2T2 *B4, B6              ; B4 is already dsp_reg_dnr_level (0x11832096)!
    MVKL.S2   sd_hdr, B5
    MVKH.S2   sd_hdr, B5
    NOP       2                    ; wait for LDHU *B4, B6
    SHRU.S1   A6, 1, A2            ; != 0 if mode >= 2 (non-SSB)
    [A2] ZERO.L1 A1                ; non-SSB -> force stock fallback
    CMPEQ.L2  0, B6, B2            ; B2 = 1 if dnr_level == 0
    [B2] ZERO.L1 A1                ; DNR OFF -> force stock fallback
    [A1] BNOP.S1 sdnr_run_active, 5

    ; Fallback to stock leaky-LMS DNR: mark spectral inactive, run B15 -= 392, return.
    ZERO.L1   A5
    STW.D2T1  A5, *+B5[0]          ; sd_hdr.active = 0
    MVK.S2    -392, B5
    ADD.L2    B15, B5, B15
    BNOP.S2   B3, 5

; ----------------------------------------------------------------------------
; Active Spectral NR path: we own A0..A15 and B0..B13 freely (saved on stack
; by c6xabi_push_rts; we exit through c6xabi_pop_rts). Keep B14 & B15 intact!
; ----------------------------------------------------------------------------
sdnr_run_active:
    MV.L2     B5, B12              ; B12 = sd_hdr (0x11838480)
    MVKL.S2   sdnr_consts, B13
    MVKH.S2   sdnr_consts, B13
    MV.L2X    A13, B11             ; B11 = samplesPtr (callee-saved, preserved across CALLPs!)

    ; Clamp dnr_level (B6) to 15 and sync dsp_dnr_prev_level (0x1182f5c6) for dsp-idle.
    MVK.S2    15, B5
    CMPGT.L2  B6, B5, B0
    [B0] MV.L2 B5, B6              ; B6 = clamped level (1..15)
    MV.L1X    B6, A14              ; A14 = clamped level (1..15)
    MV.L1     A6, A15              ; A15 = rx_mode (0 or 1)

    MVKL.S1   dsp_dnr_prev_level, A1
    MVKH.S1   dsp_dnr_prev_level, A1
    LDHU.D1T1 *A1, A2              ; prev_level (0 if dsp-idle reset DNR on OFF!)
    LDW.D2T1  *+B12[0], A3         ; sd_hdr.active
    LDW.D2T2  *+B12[6], B1         ; sd_hdr.lastMode
    NOP       4
    STH.D1T1  A14, *A1             ; update dsp_dnr_prev_level = level

    ; Trigger clean reset if active == 0, prev_level == 0, or rx_mode changed.
    CMPEQ.L1  0, A3, A0
    [A0] BNOP.S1 sdnr_do_reset, 5
    CMPEQ.L1  0, A2, A0
    [A0] BNOP.S1 sdnr_do_reset, 5
    CMPEQ.L1X A15, B1, A0
    [!A0] BNOP.S1 sdnr_do_reset, 5
    BNOP.S1   sdnr_check_level, 5

sdnr_do_reset:
    ; Zero sd_ola (256 B) + sd_in_ring (512 B) + sd_out_ring (512 B) = 1280 B.
    MVKL.S1   sd_ola, A4
    MVKH.S1   sd_ola, A4
    ZERO.L2   B4
    MVK.S1    1280, A6
    CALLP.S2  dsp_memset, B3

    ; Initialize scalar state: active=1, inited=0, inW=0, acc=0, outW=64, outR=0, lastMode=A15, curLevel=0.
    MVK.S1    1, A0
    ZERO.L1   A1
    MVK.S1    64, A2
    STW.D2T1  A0,  *+B12[0]        ; active = 1
    STW.D2T1  A1,  *+B12[1]        ; inited = 0
    STW.D2T1  A1,  *+B12[2]        ; inW = 0
    STW.D2T1  A1,  *+B12[3]        ; acc = 0
    STW.D2T1  A2,  *+B12[4]        ; outW = 64 (1-hop latency)
    STW.D2T1  A1,  *+B12[5]        ; outR = 0
    STW.D2T1  A15, *+B12[6]        ; lastMode = rx_mode
    STW.D2T1  A1,  *+B12[7]        ; curLevel = 0 (force level param compute)

    ; Seed per-bin arrays (65 bins): sppBar=0.5f, prevGain=1.0f, prevGamma=1.0f, gSmooth=1.0f.
    LDW.D2T1  *+B13[0], A5         ; 0.5f
    LDW.D2T1  *+B13[1], A6         ; 1.0f
    MVKL.S1   sd_spp_bar, A7
    MVKH.S1   sd_spp_bar, A7
    MVKL.S1   sd_prev_gain, A8
    MVKH.S1   sd_prev_gain, A8
    MVKL.S2   sd_prev_gamma, B4
    MVKH.S2   sd_prev_gamma, B4
    MVKL.S2   sd_g_smooth, B5
    MVKH.S2   sd_g_smooth, B5
    MVK.S1    127, A9
    ZERO.L1   A3
    MVK.S2    65, B2

sdnr_reset_bins:
    AND.L1    A3, A9, A4
    SHL.S1    A4, 2, A4
    ADD.L1    A7, A4, A0
    ADD.L1    A8, A4, A1
    ADD.L2X   B4, A4, B0
    ADD.L2X   B5, A4, B1
    STW.D1T1  A5, *A0
    STW.D1T1  A6, *A1
    STW.D2T1  A6, *B0
    STW.D2T1  A6, *B1
    ADD.L1    1, A3, A3
    ADD.L2    -1, B2, B2
    [B2] BNOP.S2 sdnr_reset_bins, 5

; ----------------------------------------------------------------------------
; Update level-dependent parameters only when level (A14) changes:
;   t = (level - 1) / 14
;   gMin = expf(-0.921034 - 2.0723266 * t)   [-8 dB .. -26 dB]
;   alphaDD = 0.96 + 0.025 * t
;   wet = 0.45 + 0.55 * t
; ----------------------------------------------------------------------------
sdnr_check_level:
    LDW.D2T1  *+B12[7], A0         ; curLevel
    NOP       4
    CMPEQ.L1  A0, A14, A0
    [A0] BNOP.S1 sdnr_push_in, 5

    STW.D2T1  A14, *+B12[7]        ; curLevel = level
    ADD.L1    -1, A14, A4
    INTSP.L1  A4, A4               ; float(level - 1)
    LDW.D2T2  *+B13[3], B4         ; 1/14
    NOP       4
    MPYSP.M1X A4, B4, A10          ; A10 = t (0.0 .. 1.0)
    NOP       3

    ; gMin = expf(c[4] + c[5] * t)
    LDW.D2T2  *+B13[5], B4         ; ln(10^(-18/20))
    LDW.D2T2  *+B13[4], B5         ; ln(10^(-8/20))
    NOP       4
    MPYSP.M1X A10, B4, A4
    NOP       3
    ADDSP.L1X A4, B5, A4
    NOP       3
    CALLP.S2  c6xabi_expf, B3
    STW.D2T1  A4, *+B12[8]         ; gMin

    ; alphaDD = 0.96 + 0.025*t, wet = 0.45 + 0.55*t (interleaved to hide FP latency)
    LDW.D2T2  *+B13[7], B4         ; 0.025f
    LDW.D2T2  *+B13[6], B5         ; 0.96f
    LDW.D2T2  *+B13[9], B6         ; 0.55f
    LDW.D2T2  *+B13[8], B7         ; 0.45f
    LDW.D2T1  *+B13[1], A6         ; 1.0f
    NOP       4
    MPYSP.M1X A10, B4, A4          ; 0.025 * t
    MPYSP.M1X A10, B6, A5          ; 0.55 * t
    NOP       3
    ADDSP.L1X A4, B5, A4           ; alphaDD
    ADDSP.L1X A5, B7, A5           ; wet
    NOP       3
    SUBSP.L1  A6, A4, A2           ; 1 - alphaDD
    SUBSP.L1  A6, A5, A3           ; 1 - wet
    STW.D2T1  A4, *+B12[9]         ; alphaDD
    STW.D2T1  A5, *+B12[11]        ; wet
    NOP       2
    STW.D2T1  A2, *+B12[10]        ; oneMinusAlphaDD
    STW.D2T1  A3, *+B12[12]        ; oneMinusWet

; ----------------------------------------------------------------------------
; Step A: Split-push 48 input samples into sd_in_ring[inW & 127] so the
;         128-sample STFT window ALWAYS sees 128 contiguous history samples
;         with zero ring wraparound overwrite (acc stays in [0, 63]).
; ----------------------------------------------------------------------------
sdnr_push_in:
    MV.L1X    B11, A4              ; samplesPtr
    LDW.D2T1  *+B12[2], A5         ; inW (0..127)
    LDW.D2T2  *+B12[3], B5         ; acc (0..63)
    MVKL.S1   sd_in_ring, A6
    MVKH.S1   sd_in_ring, A6
    MVK.S1    127, A7
    MVK.S2    64, B1
    MVK.S2    48, B4
    SUB.L2    B1, B5, B0           ; need = 64 - acc (1..64)
    CMPGT.L2  B0, B4, B2           ; need > 48? (no hop this block)
    [B2] MV.L2 B4, B0              ; push1 = min(48, 64 - acc)
    STW.D2T2  B0, *+B12[15]        ; tmp1 = push1 (1..48)
    ADD.L2    B5, B0, B5           ; acc += push1

sdnr_push_loop:
    LDW.D1T1  *A4, A1              ; sample
    AND.L1    A5, A7, A2           ; idx = inW & 127
    SHL.S1    A2, 2, A2
    ADD.L1    A6, A2, A2
    ADD.D1    A4, 4, A4
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    STW.D1T1  A1, *A2
    [B0] BNOP.S2 sdnr_push_loop, 5

    AND.L1    A5, A7, A5           ; inW &= 127
    STW.D2T1  A5, *+B12[2]         ; save inW
    STW.D2T2  B5, *+B12[3]         ; save acc

    ; Run STFT hop only when acc == 64 (3 of every 4 blocks = 187.5 Hz).
    CMPLT.L2  B5, B1, B0
    [B0] BNOP.S2 sdnr_pop_out, 5

; ----------------------------------------------------------------------------
; Step B: 128-point STFT hop. Since acc == 64, sd_in_ring[(inW + i) & 127]
;         (i = 0..127) is the exact contiguous 128-sample frame ending at inW-1!
; ----------------------------------------------------------------------------
    ZERO.L2   B5
    STW.D2T2  B5, *+B12[3]         ; acc = 0
    MV.L1     A5, A10              ; A10 = hopStart = inW (0..127)
    STW.D2T1  A10, *+B12[14]       ; save hopStart in tmp0

    ; B1. Window 128 samples from sd_in_ring into fft_buf (0x118288A0) using symmetric sd_win[0..63].
    MVKL.S1   sd_in_ring, A11
    MVKH.S1   sd_in_ring, A11
    MVKL.S2   sd_win, B10
    MVKH.S2   sd_win, B10
    MVKL.S2   dsp_fft_work_buf, B9
    MVKH.S2   dsp_fft_work_buf, B9
    ZERO.L1   A12                  ; i = 0..127
    MVK.S2    128, B0
    MVK.S1    63, A8
    MVK.S1    127, A9
    ZERO.L2   B8                   ; 0.0f for imag

sdnr_win_loop:
    ADD.L1    A10, A12, A0
    AND.L1    A0, A9, A0
    SHL.S1    A0, 2, A0
    ADD.L1    A11, A0, A0
    LDW.D1T1  *A0, A1              ; x = inRing[(hopStart + i) & 127]
    CMPGT.L1  A12, A8, A2          ; i > 63?
    SUB.L1    A9, A12, A3          ; 127 - i
    [!A2] MV.L1 A12, A3            ; winIdx = (i <= 63) ? i : (127 - i)
    SHL.S1    A3, 2, A3
    ADD.L2X   B10, A3, B1
    LDW.D2T2  *B1, B2              ; w = sd_win[winIdx]
    AND.L1    A12, A9, A4          ; i & 127
    SHL.S1    A4, 3, A4            ; i * 8 (0..1016)
    ADD.L2X   B9, A4, B4           ; &fft_buf[i]
    NOP       1
    MPYSP.M1X A1, B2, A1           ; x * w
    ADD.L1    1, A12, A12
    ADD.L2    -1, B0, B0
    NOP       1
    STW.D2T1  A1, *+B4[0]          ; fft_buf[i].re
    STW.D2T2  B8, *+B4[1]          ; fft_buf[i].im = 0.0f
    [B0] BNOP.S2 sdnr_win_loop, 5

    ; B2. Forward 128-pt FFT via stock dsp_fft_radix2 + dsp_fft_bitrev.
    MV.L1X    B9, A10              ; A10 = dsp_fft_work_buf (callee-saved across CALLPs!)
    MV.L1     A10, A4
    MVKL.S2   dsp_fft_twiddles_512, B4
    MVKH.S2   dsp_fft_twiddles_512, B4
    MVK.S1    128, A6
    CALLP.S2  dsp_fft_radix2, B3

    MV.L1     A10, A4
    MVK.S2    128, B4
    CALLP.S2  dsp_fft_bitrev, B3

    ; B3. Compute power[0..64] = re^2 + im^2 + 1e-12f at sd_power (0x11828CA0).
    ; A10 already holds dsp_fft_work_buf!
    MVKL.S2   sd_power, B9
    MVKH.S2   sd_power, B9
    LDW.D2T2  *+B13[10], B8        ; 1e-12f
    ZERO.L1   A11                  ; k = 0..64
    MVK.S1    127, A9
    MVK.S2    65, B0
    NOP       1

sdnr_pwr_loop:
    LDW.D1T1  *+A10[0], A1         ; re
    LDW.D1T1  *+A10[1], A2         ; im
    NOP       4
    MPYSP.M1  A1, A1, A1           ; re^2
    MPYSP.M1  A2, A2, A2           ; im^2
    NOP       3
    ADDSP.L1  A1, A2, A1
    NOP       3
    ADDSP.L1X A1, B8, A1           ; + 1e-12f
    ADD.D1    A10, 8, A10
    AND.L1    A11, A9, A4
    SHL.S1    A4, 2, A4
    ADD.L2X   B9, A4, B4
    STW.D2T1  A1, *B4
    ADD.L1    1, A11, A11
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 sdnr_pwr_loop, 5

    ; B4. Noise PSD tracker: first hop seeds noisePsd = power; steady-state runs
    ;     Gerkmann-Hendriks (2012) unbiased MMSE-SPP (k = 0..64).
    LDW.D2T1  *+B12[1], A0         ; inited
    NOP       4
    [A0] BNOP.S1 sdnr_spp_init, 5

    ; First hop: copy power[0..64] -> sd_noise_psd[0..64], set inited = 1.
    MVK.S1    1, A0
    STW.D2T1  A0, *+B12[1]
    MVKL.S1   sd_power, A4
    MVKH.S1   sd_power, A4
    MVKL.S2   sd_noise_psd, B9
    MVKH.S2   sd_noise_psd, B9
    ZERO.L1   A5
    MVK.S1    127, A6
    MVK.S2    65, B0

sdnr_seed_noise_loop:
    LDW.D1T1  *A4, A1
    ADD.D1    A4, 4, A4
    AND.L1    A5, A6, A2
    SHL.S1    A2, 2, A2
    ADD.L2X   B9, A2, B4
    STW.D2T1  A1, *B4
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 sdnr_seed_noise_loop, 5
    BNOP.S1   sdnr_lsa_init, 5

sdnr_spp_init:
    ; Register map across CALLPs:
    ;   A10 = k*4 byte offset (0..256), A11 = loop counter (65..1)
    ;   A12 = power[k], A13 = noisePsd[k], A14 = spp, A15 = scratch
    ZERO.L1   A10
    MVK.S1    65, A11

sdnr_spp_loop:
    MVK.S1    511, A4
    AND.L1    A10, A4, A10         ; prove A10 in [0, 511] across CALLPs!
    MVKL.S1   sd_power, A1
    MVKH.S1   sd_power, A1
    MVKL.S2   sd_noise_psd, B1
    MVKH.S2   sd_noise_psd, B1
    ADD.L1    A1, A10, A1
    ADD.L2X   B1, A10, B10         ; B10 = bounded &sd_noise_psd[k] (callee-saved!)
    LDW.D1T1  *A1, A12             ; power[k]
    LDW.D2T1  *B10, A13            ; noisePsd[k]
    LDW.D2T2  *+B13[10], B5        ; 1e-12f
    NOP       4
    ADDSP.L2X B5, A13, B4          ; den = noisePsd + 1e-12
    MV.L1     A12, A4              ; num = power
    NOP       3
    CALLP.S2  c6xabi_divf, B3      ; A4 = gamma

    ; gamma = min(40.0f, gamma)
    LDW.D2T2  *+B13[11], B4        ; 40.0f
    LDW.D2T2  *+B13[13], B5        ; -kExp (-0.9693466f)
    NOP       4
    CMPGTSP.S1X A4, B4, A0
    [A0] MV.L1X B4, A4
    MPYSP.M1X A4, B5, A4           ; -gamma * kExp
    NOP       3
    CALLP.S2  c6xabi_expf, B3      ; A4 = exp(-gamma * kExp)

    ; spp = 1.0 / (1.0 + qRatio * exp(-gamma * kExp))
    LDW.D2T2  *+B13[12], B4        ; qRatio (32.622776f)
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    NOP       4
    MPYSP.M1X A4, B4, A4
    NOP       3
    ADDSP.L2X B5, A4, B4           ; den = 1.0 + qRatio * exp(...)
    MV.L1X    B5, A4               ; num = 1.0f
    NOP       3
    CALLP.S2  c6xabi_divf, B3      ; A4 = spp
    MV.L1     A4, A14

    ; sppBar[k] = 0.90 * sppBar[k] + 0.10 * spp; if (sppBar > 0.99) spp = min(spp, 0.99)
    MVKL.S1   sd_spp_bar, A1
    MVKH.S1   sd_spp_bar, A1
    ADD.L1    A1, A10, A1
    LDW.D1T1  *A1, A2              ; old sppBar
    LDW.D2T2  *+B13[14], B4        ; 0.90f
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    LDW.D2T2  *+B13[15], B6        ; 0.99f
    NOP       4
    SUBSP.L2  B5, B4, B7           ; 0.10f
    MPYSP.M1X A2, B4, A2           ; 0.90 * sppBar
    NOP       3
    MPYSP.M1X A14, B7, A3          ; 0.10 * spp
    NOP       3
    ADDSP.L1  A2, A3, A2           ; new sppBar
    NOP       3
    STW.D1T1  A2, *A1
    CMPGTSP.S1X A2, B6, A0         ; sppBar > 0.99?
    [!A0] BNOP.S1 sdnr_spp_no_cap, 5
    CMPGTSP.S1X A14, B6, A0        ; spp > 0.99?
    [A0] MV.L1X B6, A14

sdnr_spp_no_cap:
    ; estNoise = (1 - spp) * power + spp * noisePsd
    ; noisePsd = 0.85 * noisePsd + 0.15 * estNoise
    ; Note: B5 still holds 1.0f from above!
    LDW.D2T2  *+B13[16], B6        ; 0.85f
    MV.L1X    B5, A2               ; 1.0f
    SUBSP.L1  A2, A14, A2          ; 1 - spp
    MPYSP.M1  A14, A13, A3         ; spp * noisePsd
    NOP       2                    ; wait for LDW B6 (ready at +4)
    SUBSP.L2  B5, B6, B7           ; 0.15f
    MPYSP.M1  A2, A12, A2          ; (1 - spp) * power
    NOP       3
    ADDSP.L1  A2, A3, A2           ; estNoise
    MPYSP.M1X A13, B6, A3          ; 0.85 * noisePsd
    NOP       3
    MPYSP.M1X A2, B7, A2           ; 0.15 * estNoise
    NOP       3
    ADDSP.L1  A3, A2, A2           ; new noisePsd (retires +3)
    NOP       3
    STW.D2T1  A2, *B10

    ADD.L1    4, A10, A10
    ADD.L1    -1, A11, A11
    MV.L1     A11, A0
    [A0] BNOP.S1 sdnr_spp_loop, 5

; ----------------------------------------------------------------------------
; B5. Ephraim-Malah MMSE-LSA gain loop (k = 0..64):
;   gamma = min(40, power / (noisePsd + 1e-12))
;   xi = max(0.002, alphaDD * prevGain^2 * prevGamma + (1-alphaDD) * max(0, gamma-1))
;   ratio = xi / (1 + xi); v = ratio * gamma
;   g = clamp(ratio * expf(0.5 * E1(v)), gMin, 1.0)
;   raw_gain[k] = prevGain[k] = g; prevGamma[k] = gamma
; ----------------------------------------------------------------------------
sdnr_lsa_init:
    ZERO.L1   A10                  ; byte offset k*4 (0..256)
    MVK.S1    65, A11              ; loop count

sdnr_lsa_loop:
    MVK.S1    511, A4
    AND.L1    A10, A4, A10         ; prove A10 in [0, 511] across CALLPs!
    MVKL.S1   sd_power, A1
    MVKH.S1   sd_power, A1
    MVKL.S2   sd_noise_psd, B1
    MVKH.S2   sd_noise_psd, B1
    ADD.L1    A1, A10, A1
    ADD.L2X   B1, A10, B1
    LDW.D1T1  *A1, A4              ; power[k]
    LDW.D2T1  *B1, A2              ; noisePsd[k]
    LDW.D2T2  *+B13[10], B5        ; 1e-12f
    NOP       4
    ADDSP.L2X B5, A2, B4           ; noisePsd + 1e-12
    NOP       3
    CALLP.S2  c6xabi_divf, B3      ; A4 = gamma

    LDW.D2T2  *+B13[11], B4        ; 40.0f
    NOP       4
    CMPGTSP.S1X A4, B4, A0
    [A0] MV.L1X B4, A4
    MV.L1     A4, A12              ; A12 = gamma

    ; Load prevGain[k] & prevGamma[k], compute DD xi.
    MVKL.S2   sd_prev_gain, B10
    MVKH.S2   sd_prev_gain, B10
    MVKL.S2   sd_prev_gamma, B1
    MVKH.S2   sd_prev_gamma, B1
    ADD.L2X   B10, A10, B10        ; B10 = bounded &sd_prev_gain[k] (callee-saved!)
    ADD.L2X   B1, A10, B1
    LDW.D2T1  *B10, A2             ; prevGain[k]
    LDW.D2T1  *B1, A3              ; prevGamma[k]
    LDW.D2T2  *+B12[9], B4         ; alphaDD
    LDW.D2T2  *+B12[10], B5        ; oneMinusAlphaDD
    LDW.D2T2  *+B13[1], B6         ; 1.0f
    NOP       4
    STW.D2T1  A12, *B1             ; store prevGamma[k] = gamma

    MPYSP.M1  A2, A2, A2           ; prevGain^2
    SUBSP.L1X A12, B6, A5          ; gamma - 1.0
    NOP       3
    ZERO.L2   B7
    CMPLTSP.S1X A5, B7, A0         ; (gamma - 1) < 0?
    [A0] ZERO.L1 A5                ; xiPost = max(0, gamma - 1)
    MPYSP.M1  A2, A3, A2           ; prevGain^2 * prevGamma
    MPYSP.M1X A5, B5, A5           ; (1 - alphaDD) * xiPost
    NOP       3
    MPYSP.M1X A2, B4, A2           ; alphaDD * prevGain^2 * prevGamma
    LDW.D2T2  *+B13[17], B4        ; xi_min = 0.002f
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    NOP       1
    ADDSP.L1  A2, A5, A4           ; xi (B4/B5 ready before CMPLTSP!)
    NOP       3
    CMPLTSP.S1X A4, B4, A0
    [A0] MV.L1X B4, A4             ; xi = max(0.002, xi)

    ; ratio = xi / (1 + xi) -> A13; v = max(1e-6, ratio * gamma) -> A14
    ADDSP.L2X B5, A4, B4           ; 1 + xi
    NOP       3
    CALLP.S2  c6xabi_divf, B3      ; A4 = ratio
    MV.L1     A4, A13              ; A13 = ratio
    MPYSP.M1  A13, A12, A14        ; v = ratio * gamma
    LDW.D2T2  *+B13[18], B4        ; v_min = 1e-6f
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    NOP       4
    CMPLTSP.S1X A14, B4, A0
    [A0] MV.L1X B4, A14            ; A14 = v >= 1e-6

    ; Analytic E1(v) (A&S 5.1.53 / 5.1.54): branch on v > 1.0f.
    CMPGTSP.S1X A14, B5, A0
    [A0] BNOP.S1 sdnr_e1_large, 5

    ; Small branch (v <= 1.0):
    ;   E1(v) = -ln(10)*log10f(v) + c0 + v*(c1 + v*(c2 + v*(c3 + v*c4)))
    MV.L1     A14, A4
    CALLP.S2  c6xabi_log10f, B3    ; A4 = log10f(v)
    LDW.D2T2  *+B13[19], B4        ; -ln(10)
    LDW.D2T2  *+B13[24], B5        ; c4
    LDW.D2T2  *+B13[23], B6        ; c3
    LDW.D2T2  *+B13[22], B7        ; c2
    LDW.D2T2  *+B13[21], B8        ; c1
    NOP       2
    MPYSP.M1X A4, B4, A15          ; A15 = -ln(v)
    MPYSP.M1X A14, B5, A2          ; v * c4
    NOP       3
    ADDSP.L1X A2, B6, A2           ; c3 + v*c4
    LDW.D2T2  *+B13[20], B5        ; c0 (-0.57721566f)
    NOP       2
    MPYSP.M1  A2, A14, A2
    NOP       3
    ADDSP.L1X A2, B7, A2           ; c2 + v*(...)
    NOP       3
    MPYSP.M1  A2, A14, A2
    NOP       3
    ADDSP.L1X A2, B8, A2           ; c1 + v*(...)
    NOP       3
    MPYSP.M1  A2, A14, A2
    NOP       3
    ADDSP.L1X A2, B5, A2           ; c0 + v*(...)
    NOP       3
    ADDSP.L1  A15, A2, A4          ; A4 = E1(v)
    NOP       3
    BNOP.S1   sdnr_e1_done, 5

sdnr_e1_large:
    ; Large branch (v > 1.0):
    ;   E1(v) = (exp(-v) / v) * (v*(v + a1) + a0) / (v*(v + b1) + b0)
    ZERO.L1   A1
    SUBSP.L1  A1, A14, A4          ; -v
    NOP       3
    CALLP.S2  c6xabi_expf, B3      ; A4 = exp(-v)
    MV.L2X    A14, B4              ; v
    CALLP.S2  c6xabi_divf, B3      ; A4 = exp(-v) / v
    MV.L1     A4, A15              ; A15 = exp(-v) / v

    LDW.D2T2  *+B13[25], B4        ; a1
    LDW.D2T2  *+B13[26], B5        ; a0
    LDW.D2T2  *+B13[27], B6        ; b1
    LDW.D2T2  *+B13[28], B7        ; b0
    NOP       4
    ADDSP.L1X A14, B4, A2          ; v + a1
    ADDSP.L1X A14, B6, A3          ; v + b1
    NOP       3
    MPYSP.M1  A2, A14, A2          ; v*(v + a1)
    MPYSP.M1  A3, A14, A3          ; v*(v + b1)
    NOP       3
    ADDSP.L1X A2, B5, A4           ; num = v*(v+a1) + a0
    ADDSP.L2X B7, A3, B4           ; den = v*(v+b1) + b0
    NOP       3
    CALLP.S2  c6xabi_divf, B3      ; A4 = num / den
    MPYSP.M1  A15, A4, A4          ; A4 = E1(v)
    NOP       3

sdnr_e1_done:
    ; g = clamp(ratio * expf(0.5 * E1(v)), gMin, 1.0)
    LDW.D2T2  *+B13[0], B4         ; 0.5f
    NOP       4
    MPYSP.M1X A4, B4, A4           ; 0.5 * E1(v)
    NOP       3
    CALLP.S2  c6xabi_expf, B3      ; A4 = exp(0.5 * E1)
    MPYSP.M1  A13, A4, A4          ; g = ratio * exp(...)
    LDW.D2T2  *+B12[8], B4         ; gMin
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    MVKL.S1   sd_raw_gain, A1
    MVKH.S1   sd_raw_gain, A1
    ADD.L1    A1, A10, A1
    NOP       1
    CMPLTSP.S1X A4, B4, A0
    [A0] MV.L1X B4, A4             ; clamp >= gMin
    CMPGTSP.S1X A4, B5, A0
    [A0] MV.L1X B5, A4             ; clamp <= 1.0f

    STW.D1T1  A4, *A1              ; raw_gain[k] = g
    STW.D2T1  A4, *B10             ; prevGain[k] = g (unsmoothed DD feedback!)

    ADD.L1    4, A10, A10
    ADD.L1    -1, A11, A11
    MV.L1     A11, A0
    [A0] BNOP.S1 sdnr_lsa_loop, 5

; ----------------------------------------------------------------------------
; B6. 3-bin frequency smoothing (0.18, 0.64, 0.18 for 2 <= k <= 63)
;     + asymmetric temporal smoothing (0.65 open / 0.25 close) -> sd_g_smooth[0..64].
; ----------------------------------------------------------------------------
    MVKL.S1   sd_raw_gain, A10
    MVKH.S1   sd_raw_gain, A10
    MVKL.S2   sd_g_smooth, B9
    MVKH.S2   sd_g_smooth, B9
    LDW.D2T2  *+B13[29], B4        ; 0.18f
    LDW.D2T2  *+B13[1], B5         ; 1.0f
    LDW.D2T2  *+B13[30], B6        ; 0.65f
    LDW.D2T2  *+B13[31], B7        ; 0.25f
    ZERO.L1   A11                  ; k = 0..64
    MVK.S1    65, A12
    NOP       2
    ADDSP.L2  B4, B4, B8           ; 0.36f
    NOP       3
    SUBSP.L2  B5, B8, B8           ; B8 = 0.64f

sdnr_smooth_loop:
    MVK.S1    127, A3
    AND.L1    A11, A3, A3
    SHL.S1    A3, 2, A3
    ADD.L2X   B9, A3, B10          ; bounded &sd_g_smooth[k]
    LDW.D1T1  *A10, A4             ; gC = raw_gain[k]
    LDW.D2T1  *B10, A5             ; old gSmooth[k]
    MVK.S1    2, A1
    MVK.S1    63, A2
    CMPLT.L1  A11, A1, A0          ; k < 2?
    CMPGT.L1  A11, A2, A3          ; k > 63?
    OR.L1     A0, A3, A0           ; edge bin?
    [A0] BNOP.S1 sdnr_smooth_time, 5

    ; Interior bin 2..63: gF = 0.18*(raw[k-1] + raw[k+1]) + 0.64*raw[k]
    LDW.D1T1  *-A10[1], A1
    LDW.D1T1  *+A10[1], A2
    NOP       4
    ADDSP.L1  A1, A2, A1
    MPYSP.M1X A4, B8, A4           ; 0.64 * gC
    NOP       3
    MPYSP.M1X A1, B4, A1           ; 0.18 * (gL + gR)
    NOP       3
    ADDSP.L1  A4, A1, A4           ; A4 = gF
    NOP       3

sdnr_smooth_time:
    ; a = (gF > gSmooth) ? 0.65f : 0.25f; gSmooth += a * (gF - gSmooth)
    CMPGTSP.S1 A4, A5, A0
    SUBSP.L1  A4, A5, A1           ; gF - gSmooth
    [A0]  MV.L2 B6, B1
    [!A0] MV.L2 B7, B1
    NOP       2
    MPYSP.M1X A1, B1, A1
    NOP       3
    ADDSP.L1  A5, A1, A5           ; new gSmooth (retires +3)
    ADD.D1    A10, 4, A10
    ADD.L1    1, A11, A11
    NOP       2                    ; avoid .L1 write-port collision with ADDSP!
    ADD.L1    -1, A12, A12
    STW.D2T1  A5, *B10
    MV.L1     A12, A0
    [A0] BNOP.S1 sdnr_smooth_loop, 5

; ----------------------------------------------------------------------------
; B7. Apply symmetric gain & conjugate spectrum for IFFT, then run 128-pt IFFT.
; ----------------------------------------------------------------------------
    MVKL.S1   dsp_fft_work_buf, A10
    MVKH.S1   dsp_fft_work_buf, A10
    MVKL.S2   sd_g_smooth, B10
    MVKH.S2   sd_g_smooth, B10
    ZERO.L2   B8                   ; 0.0f

    ; DC (k=0) and Nyquist (k=64)
    LDW.D1T1  *+A10[0], A1
    LDW.D2T2  *+B10[0], B1
    MVK.S1    512, A2              ; offset of k=64 (64 * 8)
    ADD.L1    A10, A2, A2
    MVK.S2    256, B2              ; offset of gSmooth[64] (64 * 4)
    ADD.L2    B10, B2, B2
    MPYSP.M1X A1, B1, A1
    LDW.D1T1  *+A2[0], A4
    LDW.D2T2  *B2, B4
    NOP       1
    STW.D1T1  A1, *+A10[0]
    STW.D1T2  B8, *+A10[1]
    NOP       1
    MPYSP.M1X A4, B4, A4
    MVK.S1    1, A11               ; k = 1..63
    MVK.S1    127, A8
    MVK.S1    128, A9
    STW.D1T1  A4, *+A2[0]
    STW.D1T2  B8, *+A2[1]

    ; Conjugate-symmetric bins k = 1..63 (mirror 128-k = 127..65):
    ;   fft_buf[k]     = {  re*g, -im*g }  (conjugated for forward-FFT IFFT!)
    ;   fft_buf[128-k] = {  re*g, +im*g }
    ADD.D2    B10, 4, B10          ; &gSmooth[1]
    MVK.S2    63, B0

sdnr_apply_loop:
    AND.L1    A11, A8, A5          ; k & 127
    SHL.S1    A5, 3, A5            ; k * 8 (0..1016)
    ADD.L1    A10, A5, A5          ; &fft[k]
    LDW.D1T1  *+A5[0], A1          ; re
    LDW.D1T1  *+A5[1], A2          ; im
    LDW.D2T2  *B10, B1             ; g
    SUB.L1    A9, A11, A6          ; 128 - k
    AND.L1    A6, A8, A6           ; (128 - k) & 127
    SHL.S1    A6, 3, A6            ; (128 - k) * 8 (0..1016)
    ADD.L1    A10, A6, A6          ; &fft[128-k]
    MPYSP.M1X A1, B1, A1           ; re * g
    MPYSP.M1X A2, B1, A2           ; im * g
    ZERO.L1   A3
    ADD.L1    1, A11, A11
    ADD.D2    B10, 4, B10
    SUBSP.L1  A3, A2, A3           ; -im * g
    NOP       3
    STW.D1T1  A1, *+A5[0]          ; fft[k].re
    STW.D1T1  A3, *+A5[1]          ; fft[k].im = -im*g
    STW.D1T1  A1, *+A6[0]          ; fft[128-k].re
    STW.D1T1  A2, *+A6[1]          ; fft[128-k].im = +im*g
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 sdnr_apply_loop, 5

    ; Inverse 128-pt FFT via forward FFT on conjugated spectrum (A10 = dsp_fft_work_buf!).
    MV.L1     A10, A4
    MVKL.S2   dsp_fft_twiddles_512, B4
    MVKH.S2   dsp_fft_twiddles_512, B4
    MVK.S1    128, A6
    CALLP.S2  dsp_fft_radix2, B3

    MV.L1     A10, A4
    MVK.S2    128, B4
    CALLP.S2  dsp_fft_bitrev, B3

; ----------------------------------------------------------------------------
; B8. Overlap-add (1/128 * win), wet/dry blend, [-0.98f, +0.98f] clamp -> sd_out_ring.
; ----------------------------------------------------------------------------
    LDW.D2T1  *+B12[14], A10       ; hopStart (0..127)
    LDW.D2T2  *+B12[4], B10        ; outW (0..127)
    LDW.D2T2  *+B12[11], B6        ; wet
    LDW.D2T2  *+B12[12], B7        ; oneMinusWet
    MVKL.S1   dsp_fft_work_buf, A11
    MVKH.S1   dsp_fft_work_buf, A11
    MVKL.S1   sd_ola, A12
    MVKH.S1   sd_ola, A12
    MVKL.S2   sd_win, B9
    MVKH.S2   sd_win, B9
    MVKL.S1   0x3f7ae148, A14      ; +0.98f
    MVKH.S1   0x3f7ae148, A14
    MVKL.S1   0xbf7ae148, A15      ; -0.98f
    MVKH.S1   0xbf7ae148, A15
    ZERO.L2   B8
    MVKH.S2   0x3c000000, B8       ; 1/128.0f (0x3c000000)
    ZERO.L1   A9                   ; i = 0..63
    MVK.S2    64, B0

sdnr_ola_loop:
    ; First half (0..63): yWet = sd_ola[i] + fft[i].re * (1/128) * sd_win[i]
    MVK.S1    63, A7
    AND.L1    A9, A7, A7
    SHL.S1    A7, 2, A7
    ADD.L1    A12, A7, A7          ; bounded &sd_ola[i]
    LDW.D1T1  *A11, A1             ; fft[i].re
    LDW.D2T2  *B9, B1              ; sd_win[i]
    LDW.D1T1  *A7, A2              ; sd_ola[i]
    ; dry = sd_in_ring[(hopStart + i) & 127]
    ADD.L1    A10, A9, A3
    MVK.S1    127, A5
    AND.L1    A3, A5, A3
    SHL.S1    A3, 2, A3
    MVKL.S1   sd_in_ring, A6
    MVKH.S1   sd_in_ring, A6
    ADD.L1    A6, A3, A3
    LDW.D1T1  *A3, A3              ; dry (ready in 4)
    MPYSP.M1X A1, B8, A1           ; fft[i].re / 128
    NOP       3
    MPYSP.M1X A1, B1, A1           ; * sd_win[i]
    MPYSP.M1X A3, B7, A3           ; oneMinusWet * dry
    NOP       3
    ADDSP.L1  A2, A1, A1           ; yWet
    NOP       3
    MPYSP.M1X A1, B6, A1           ; wet * yWet
    NOP       3
    ADDSP.L1  A1, A3, A1           ; mixed
    NOP       3
    CMPGTSP.S1 A1, A14, A0
    [A0] MV.L1 A14, A1
    CMPLTSP.S1 A1, A15, A0
    [A0] MV.L1 A15, A1

    ; Store to sd_out_ring[(outW + i) & 127]
    ADD.L2X   B10, A9, B2
    MVK.S2    127, B3
    AND.L2    B2, B3, B2
    SHL.S2    B2, 2, B2
    MVKL.S2   sd_out_ring, B3
    MVKH.S2   sd_out_ring, B3
    ADD.L2    B3, B2, B2
    STW.D2T1  A1, *B2

    ; Second half (64..127): sd_ola[i] = fft[64 + i].re * (1/128) * sd_win[63 - i]
    MVK.S1    512, A5              ; +64 complex pairs = +512 B
    ADD.L1    A11, A5, A5
    LDW.D1T1  *A5, A1              ; fft[64 + i].re
    MVK.S1    63, A6
    SUB.L1    A6, A9, A6           ; 63 - i
    SHL.S1    A6, 2, A6
    MVKL.S2   sd_win, B2
    MVKH.S2   sd_win, B2
    ADD.L2X   B2, A6, B2
    LDW.D2T2  *B2, B1              ; sd_win[63 - i]
    MPYSP.M1X A1, B8, A1
    NOP       3
    MPYSP.M1X A1, B1, A1
    ADD.D1    A11, 8, A11
    ADD.D2    B9, 4, B9
    ADD.L1    1, A9, A9
    STW.D1T1  A1, *A7
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 sdnr_ola_loop, 5

    MVK.S2    64, B1
    MVK.S2    127, B2
    ADD.L2    B10, B1, B10
    AND.L2    B10, B2, B10
    STW.D2T2  B10, *+B12[4]        ; outW = (outW + 64) & 127

    ; Step B9: Push any remaining (48 - push1) samples from current 48-sample block.
    LDW.D2T1  *+B12[15], A3        ; push1 (16, 32, or 48)
    LDW.D2T1  *+B12[2], A5         ; inW
    MVKL.S1   sd_in_ring, A6
    MVKH.S1   sd_in_ring, A6
    MVK.S1    127, A7
    MVK.S2    48, B0
    SUB.L2X   B0, A3, B0           ; rem = 48 - push1 (0, 16, or 32)
    [!B0] BNOP.S2 sdnr_pop_out, 5
    STW.D2T2  B0, *+B12[3]         ; acc = rem
    SHL.S1    A3, 2, A3
    ADD.L1X   A3, B11, A4          ; samplesPtr + push1 * 4

sdnr_push_tail:
    LDW.D1T1  *A4, A1
    AND.L1    A5, A7, A2
    SHL.S1    A2, 2, A2
    ADD.L1    A6, A2, A2
    ADD.D1    A4, 4, A4
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    STW.D1T1  A1, *A2
    [B0] BNOP.S2 sdnr_push_tail, 5

    AND.L1    A5, A7, A5
    STW.D2T1  A5, *+B12[2]         ; save updated inW

; ----------------------------------------------------------------------------
; Step C: Pop 48 output samples from sd_out_ring[outR & 127] -> samplesPtr[0..47]
;         and return via stock c6xabi_pop_rts.
; ----------------------------------------------------------------------------
sdnr_pop_out:
    MV.L1X    B11, A4              ; samplesPtr (VAL_ARG_BUF preserved!)
    LDW.D2T1  *+B12[5], A5         ; outR
    MVKL.S1   sd_out_ring, A6
    MVKH.S1   sd_out_ring, A6
    MVK.S1    127, A7
    MVK.S2    48, B0
    NOP       2

sdnr_pop_loop:
    AND.L1    A5, A7, A2
    SHL.S1    A2, 2, A2
    ADD.L1    A6, A2, A2
    LDW.D1T1  *A2, A1
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    NOP       2
    STW.D1T1  A1, *A4
    ADD.D1    A4, 4, A4
    [B0] BNOP.S2 sdnr_pop_loop, 5

    AND.L1    A5, A7, A5
    STW.D2T1  A5, *+B12[5]         ; save outR
    B.S1      c6xabi_pop_rts       ; restore A10..A15, B10..B14, B2..B3, B15 += 56 and return!
    NOP       5

; ============================================================================
; Read-only IEEE-754 float32 constants anchored at B13 (32 words = 128 B)
; ============================================================================
    .align 32
sdnr_consts:
    .word 0x3f000000, 0x3f800000, 0x3d490fdb, 0x3d924925  ; [0..3]   0.5, 1.0, 2pi/128, 1/14
    .word 0xbf6bc8e3, 0xc004a100, 0x3f75c28f, 0x3ccccccd  ; [4..7]   ln(-8dB), ln(-18dB), 0.96, 0.025
    .word 0x3ee66666, 0x3f0ccccd, 0x2b8cbccc, 0x42200000  ; [8..11]  0.45, 0.55, 1e-12, 40.0
    .word 0x42027db9, 0xbf782719, 0x3f666666, 0x3f7d70a4  ; [12..15] 32.622776, -0.9693466, 0.90, 0.99
    .word 0x3f59999a, 0x3b03126f, 0x358637bd, 0xc0135d8e  ; [16..19] 0.85, 0.002, 1e-6, -ln(10)
    .word 0xbf13c468, 0x3f7fff79, 0xbe7fe88d, 0x3d62190f  ; [20..23] e1_c0..c3
    .word 0xbc1fe893, 0x40156c44, 0x3e805165, 0x4055297c  ; [24..27] e1_c4, e1_a1, e1_a0, e1_b1
    .word 0x3fd73c82, 0x3e3851ec, 0x3f266666, 0x3e800000  ; [28..31] e1_b0, 0.18, 0.65, 0.25
    .align 32
