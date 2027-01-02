; FT-891 CW 600 Hz & 700 Hz Receive Filter Widths — DSP 02-05 (CS4270 only)
;
; Clean-room MIT implementation placed in the ft891_eq-reclaimed DSP L2 arena
; (0x1183C400, conflicts = ["eq"], 100% ft891_scope-compatible):
;
;   1. cw_boot_cinit_hook (hooked at 0x11816f28 in dsp_entry_c_int00, p=0):
;      Writes explicit zero terminators at the 3 trimmed .cinit boundaries
;      (cold-SRAM safe), runs stock dsp_auto_init across the 4 retained .cinit
;      segments, and reconstructs all 6 trimmed RX IF filter float tables
;      bit-exact in IEEE-754 float32:
;        - ssb_hi_edge[i]      = lsb_center[i] + usb_center[i]       (i=0..20)
;        - ssb_lo_edge[i]      = 0.5f * ssb_hi_edge[i]               (i=0..20)
;        - usb_center_off[i]   = 0.0f - lsb_center_off[i]            (i=0..20)
;        - cw_bw[i]            = 0.0f                                (i=0..20)
;        - cw_lo_edge[i]       = cw_center[i]                        (i=0..16)
;        - cw_hi_edge[i]       = cw_center[i] + cw_center[i]         (i=0..16)
;
;   2. cw_width_build_hook (hooked at 0x118038cc in dsp_rx_if_filter_run, p=1):
;      - Codes 0..16 and >=19: zero-overhead tail branch to stock
;        dsp_rx_if_filter_cw_rtty_data_build (bit-exact stock behavior).
;      - Code 17 (600 Hz) and Code 18 (700 Hz): temporarily loads {16300, 32600,
;        16300} or {16350, 32700, 16350} into slot 9 of the writable CW tables,
;        calls stock dsp_rx_if_filter_cw_rtty_data_build(A4, 9) so the sharp
;        24-biquad CW prototype bank is configured, immediately restores stock
;        500 Hz slot 9 ({16250, 32500, 16250}), caches code 17/18 in
;        dsp_rx_filter_cached_widths[active_mode] and dsp_rx_if_filter_width_sel,
;        and points dsp_rx_if_filter_desc_ptr to (cw600_ext_lo - 68) so runtime
;        IF-SHIFT changes in dsp_rx_if_filter_apply read 16300.0f / 16350.0f.
;
; Scratch RAM (0x1183C700..0x1183C70F, 16 B):
;   [0] saved B11   [1] saved B4 (orig width code)   [2..3] reserved

; ============================================================================
; Hook 1: cw_boot_cinit_hook (replaces B.S2 B4 @ 0x11816f28, p=0)
;   Keeps outer return address B3 live in callee-saved B11 across CALLPs.
; ============================================================================
cw_boot_cinit_hook:
    MVKL.S2   cw600_scratch, B5
    MVKH.S2   cw600_scratch, B5
    STW.D2T2  B11, *+B5[0]
    MV.L2     B3, B11

    ; Write zero terminators at all 3 trimmed .cinit boundaries (cold-SRAM safe)
    MVKL.S1   cinit_trim0, A5
    MVKH.S1   cinit_trim0, A5
    ZERO.L2   B0
    MVK.S1    272, A6              ; 0x118189b8 - 0x118188a8
    MVK.S1    528, A7              ; 0x11818ab8 - 0x118188a8
    STW.D1T2  B0, *+A5[0]
    ADD.L1    A5, A6, A8
    ADD.L1    A5, A7, A9
    STW.D1T2  B0, *+A8[0]
    STW.D1T2  B0, *+A9[0]

    ; Unpack all 4 retained .cinit segments via stock dsp_auto_init
    MVKL.S1   cinit_chunk0, A4
    MVKH.S1   cinit_chunk0, A4
    CALLP.S2  dsp_auto_init, B3

    MVKL.S1   cinit_chunk1, A4
    MVKH.S1   cinit_chunk1, A4
    CALLP.S2  dsp_auto_init, B3

    MVKL.S1   cinit_chunk2, A4
    MVKH.S1   cinit_chunk2, A4
    CALLP.S2  dsp_auto_init, B3

    MVKL.S1   cinit_chunk3, A4
    MVKH.S1   cinit_chunk3, A4
    CALLP.S2  dsp_auto_init, B3

    ; Precompute constant table bases before the loop so every store inside
    ; the loop uses a single ADD(const_base, bounded_offset) for static CFG proof.
    MVKL.S1   dsp_rx_if_lsb_center_hz_table, A4
    MVKH.S1   dsp_rx_if_lsb_center_hz_table, A4
    MVK.S2    176, B1
    ADD.L2X   B1, A4, B1           ; B1 = ssb_hi_edge (0x1182d090)
    MVK.S2    424, B2
    ADD.L2X   B2, A4, B2           ; B2 = cw_hi_edge  (0x1182d188)
    MVK.S2    656, B3
    ADD.L2X   B3, A4, B3           ; B3 = usb_off     (0x1182d270)
    MVKL.S2   0x3f000000, B6       ; 0.5f
    MVKH.S2   0x3f000000, B6
    ZERO.L1   A5                   ; i = 0..20
    ZERO.L2   B7                   ; 0.0f
    MVK.S2    21, B0

cw600_cinit_loop:
    MVK.S1    31, A6
    AND.L1    A5, A6, A3           ; bounded index in [0, 31]
    SHL.S1    A3, 2, A3            ; byte offset in [0, 124]
    ADD.L1    A4, A3, A7           ; &lsb_center[i]
    ADD.L1X   A3, B1, A0           ; &ssb_hi[i]   (0: ssb_hi, +22: ssb_lo)
    ADD.L1X   A3, B2, A9           ; &cw_hi[i]    (-18: cw_ctr, 0: cw_hi, +18: cw_lo)
    ADD.L2X   B3, A3, B8           ; &usb_off[i]  (-22: lsb_off, 0: usb_off, +22: cw_bw)

    LDW.D1T1  *+A7[0], A8          ; lsb_center[i] (ready +4)
    LDW.D1T2  *+A7[22], B4         ; usb_center[i] (ready +4)
    LDW.D1T1  *-A9[18], A2         ; cw_center[i]  (ready +4)
    LDW.D2T2  *-B8[22], B9         ; lsb_off[i]    (ready +4)
    MVK.S1    17, A7
    CMPGT.L1  A7, A5, A1           ; A1 = (i < 17)
    NOP       1

    ADDSP.L1X A8, B4, A6           ; ssb_hi = lsb + usb (ready +4)
    SUBSP.L2  B7, B9, B9           ; usb_off = 0.0f - lsb_off (ready +4)
    ADDSP.L1  A2, A2, A8           ; cw_hi = 2.0f * cw_center (ready +4)
    STW.D2T2  B7, *+B8[22]         ; cw_bw[i] = 0.0f
    NOP       2

    MPYSP.M2X B6, A6, B5           ; ssb_lo = 0.5f * ssb_hi (ready +4)
    STW.D1T1  A6, *+A0[0]          ; ssb_hi[i]
    STW.D2T2  B9, *+B8[0]          ; usb_off[i]
    [A1] STW.D1T1 A8, *+A9[0]      ; cw_hi[i]
    [A1] STW.D1T1 A2, *+A9[18]     ; cw_lo[i]
    STW.D1T2  B5, *+A0[22]         ; ssb_lo[i]
    ADD.L1    1, A5, A5
    ADD.L2    -1, B0, B0
    [B0] BNOP.S2 cw600_cinit_loop, 5

    MV.L2     B11, B3
    MVKL.S2   cw600_scratch, B5
    MVKH.S2   cw600_scratch, B5
    LDW.D2T2  *+B5[0], B11
    NOP       4
    BNOP.S2   B3, 5

; ============================================================================
; Hook 2: cw_width_build_hook (replaces CALLP @ 0x118038cc, p=1)
;   Entry: A4 = &dsp_rx_filter_active_mode, B4 = width_code, B3 = return addr
; ============================================================================
cw_width_build_hook:
    MVK.S2    -17, B1
    ADD.L2    B4, B1, B1           ; 0 -> 600 Hz, 1 -> 700 Hz
    MVK.S2    1, B2
    CMPGTU.L2 B1, B2, B0
    [B0] B.S2 dsp_rx_if_filter_cw_rtty_data_build
    NOP       5

    ; Save B11 and orig B4 in cw600_scratch[0..1]; keep return B3 live in B11
    MVKL.S2   cw600_scratch, B5
    MVKH.S2   cw600_scratch, B5
    STW.D2T2  B11, *+B5[0]
    STW.D2T2  B4, *+B5[1]
    MV.L2     B3, B11

    ; Load center = cw600_ext_lo[B1] (16300.0f or 16350.0f)
    MVKL.S2   cw600_ext_lo, B6
    MVKH.S2   cw600_ext_lo, B6
    MVK.S2    1, B7
    AND.L2    B1, B7, B1
    SHL.S2    B1, 2, B1
    ADD.L2    B6, B1, B6
    LDW.D2T1  *+B6[0], A6          ; center (ready +4)
    MVKL.S1   dsp_rx_if_cw_hi_slot9, A5
    MVKH.S1   dsp_rx_if_cw_hi_slot9, A5
    NOP       2

    ADDSP.L1  A6, A6, A7           ; hi = 2 * center (ready +3)
    STW.D1T1  A6, *-A5[18]         ; cw_center[9] = center
    STW.D1T1  A6, *+A5[18]         ; cw_lo_edge[9] = center
    NOP       1
    STW.D1T1  A7, *+A5[0]          ; cw_hi_edge[9] = hi

    ; Invoke stock 24-biquad CW builder on slot 9 (A4 unchanged)
    MVK.S2    9, B4
    CALLP.S2  dsp_rx_if_filter_cw_rtty_data_build, B3

    ; Restore stock 500 Hz slot 9 ({16250.0f, 32500.0f, 16250.0f})
    MVKL.S1   dsp_rx_if_cw_hi_slot9, A5
    MVKH.S1   dsp_rx_if_cw_hi_slot9, A5
    MVKL.S1   0x467de800, A6       ; 16250.0f
    MVKH.S1   0x467de800, A6
    MVKL.S1   0x46fde800, A7       ; 32500.0f
    MVKH.S1   0x46fde800, A7
    STW.D1T1  A6, *-A5[18]
    STW.D1T1  A7, *+A5[0]
    STW.D1T1  A6, *+A5[18]

    ; Reload orig code (17 or 18) and restore B11 while keeping return in B3
    MVKL.S2   cw600_scratch, B5
    MVKH.S2   cw600_scratch, B5
    MV.L2     B11, B3
    LDW.D2T2  *+B5[0], B11         ; restore callee-saved B11 (ready +4)
    LDW.D2T2  *+B5[1], B4          ; orig code 17|18 (ready +4)
    MVKL.S1   dsp_rx_filter_active_mode, A5
    MVKH.S1   dsp_rx_filter_active_mode, A5
    LDHU.D1T1 *+A5[0], A6          ; active_mode (ready +4)
    MVKL.S1   dsp_rx_if_filter_width_sel, A8
    MVKH.S1   dsp_rx_if_filter_width_sel, A8
    ADD.L1    2, A5, A7            ; dsp_rx_filter_cached_widths = active_mode + 2

    ; Update width_sel (0x11835e04) and cached_widths[active_mode] with 17|18
    STH.D1T2  B4, *+A8[0]
    MVK.S1    15, A9
    AND.L1    A6, A9, A6
    SHL.S1    A6, 1, A6
    ADD.L1    A7, A6, A7
    STH.D1T2  B4, *+A7[0]

    ; Point dsp_rx_if_filter_desc_ptr (width_sel - 16 = 0x11835df4) to (cw600_ext_lo - 68)
    MVKL.S1   cw600_ext_lo, A6
    MVKH.S1   cw600_ext_lo, A6
    MVK.S1    -68, A7
    ADD.L1    A6, A7, A6
    STW.D1T1  A6, *-A8[4]

    BNOP.S2   B3, 5

cw600_ext_lo:
    .word     0x467eb000           ; 16300.0f (600 Hz)
    .word     0x467f7800           ; 16350.0f (700 Hz)
    .align    32
