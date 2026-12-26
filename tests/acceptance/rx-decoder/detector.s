; Simulator fixture only, DSP 02-05. Observe one 4 ms AF frame before
; Contour. Keep A4 (48 floats), B3 (return link) and all callee saves intact.
; No stack, no calls, no writes to AF. UART command processing is in the
; same foreground loop, so it cannot see a partially updated status pair.
rx_detect:
    MVKL.S1   dsp_tx_active_flag, A3
    MVKH.S1   dsp_tx_active_flag, A3
    LDHU      *A3, A0
    MVKL.S1   dsp_reg_rx_mode, A3
    MVKH.S1   dsp_reg_rx_mode, A3
    LDHU      *A3, A5
    NOP       4
    [A0] B.S1 inactive
    NOP       5
    CMPEQ     2, A5, A1
    CMPEQ     7, A5, A2
    OR        A1, A2, A1
    [A1] B.S1 cw
    NOP       5
    CMPEQ     3, A5, A0
    CMPEQ     8, A5, A2
    OR        A0, A2, A0
    [!A0] B.S1 inactive
    NOP       5

    ; RTTY 2125/2295 Hz. A1 = 0 for RTTY, 1 for CW.
    MVKL      0x3f6273aa, A8
    MVKH      0x3f6273aa, A8
    MVKL      0x3f38bc32, A9
    MVKH      0x3f38bc32, A9
    B.S1      begin_frame
    NOP       5
cw:
    MVKL      dsp_reg_cw_pitch, A3
    MVKH      dsp_reg_cw_pitch, A3
    LDHU      *A3, A5
    MVK       30, A6
    MVK       75, A7
    NOP       2
    SUB       A5, A6, A5
    CMPGTU    A5, A7, A0
    [A0] B.S1 inactive
    NOP       5
    MVKL      pitches, A3
    MVKH      pitches, A3
    ADD       A5, A5, A5
    ADD       A5, A5, A5
    ADD       A3, A5, A3
    LDW       *A3, A8
    ZERO      A9
    NOP       3

begin_frame:
    ADD       0, A4, A3
    MVK       48, B0
    ZERO      A7
    ZERO      A16
    ZERO      A17
    ZERO      A18
    ZERO      A19
    ; Two Goertzel recurrences: q = x + c*q1 - q2. For CW ignore bin 2.
    ; A7 accumulates total energy, to reject strong off-frequency tones.
sample:
    LDW       *A3, A5
    MPYSP     A8, A16, A20
    MPYSP     A9, A18, A21
    ADD       -1, B0, B0
    ADD       4, A3, A3
    MPYSP     A5, A5, A6
    SUBSP     A20, A17, A20
    SUBSP     A21, A19, A21
    ADD       0, A16, A17
    ADDSP     A6, A7, A7
    ADDSP     A5, A20, A16
    ADD       0, A18, A19
    ADDSP     A5, A21, A18
    NOP       3
    [B0] B.S1 sample
    NOP       5

    ; Power = q1^2 + q2^2 - c*q1*q2. Require at least 2/3 of total
    ; energy in the winning tone (48/2 * 2/3 = 16) and a fixed floor.
    MPYSP     A16, A17, A20
    MPYSP     A18, A19, A21
    MPYSP     A16, A16, A22
    MPYSP     A17, A17, A23
    MPYSP     A18, A18, A24
    MPYSP     A19, A19, A25
    MPYSP     A8, A20, A20
    MPYSP     A9, A21, A21
    ADDSP     A22, A23, A22
    ADDSP     A24, A25, A24
    MVKL      0x41800000, A6
    MVKH      0x41800000, A6
    SUBSP     A22, A20, A22
    SUBSP     A24, A21, A24
    MPYSP     A6, A7, A7
    MVKL      0x3a83126f, A6     ; bin power floor 0.001
    MVKH      0x3a83126f, A6
    ZERO      A5
    CMPLTSP   A7, A6, A0
    [A0] ADD  0, A6, A7
    CMPGTSP   A22, A7, A0
    ; Both CW key-down and RTTY mark use 2. Never emit decision 1:
    ; a history cannot begin a reply with ACK, NAK or the DVS prefix.
    [A0] MVK  2, A5
    [A1] B.S1 publish
    NOP       5
    CMPGTSP   A24, A7, A0
    CMPGTSP   A24, A22, A2
    [!A2] ZERO A0
    [A0] MVK  3, A5

publish:
    ; Low byte: four decisions, newest in bits 1:0. High: frame mod 256.
    MVKL      rx_status, A3
    MVKH      rx_status, A3
    LDBU      *A3, A6
    LDBU      *+A3[1], A7
    NOP       4
    ADD       A6, A6, A6
    ADD       A6, A6, A6
    ADD       A5, A6, A6
    ADD       1, A7, A7
    STB       A6, *A3
    STB       A7, *+A3[1]
    B.S1      dsp_contour_run
    NOP       5
inactive:
    MVKL      rx_status, A3
    MVKH      rx_status, A3
    ZERO      A5
    STH       A5, *A3
    B.S1      dsp_contour_run
    NOP       5

    ; IEEE binary32 2*cos(2*pi*f/12000), f = 300..1050 Hz, step 10 Hz.
pitches:
    .word 0x3ffcd925, 0x3ffca294, 0x3ffc6a3c, 0x3ffc3020
    .word 0x3ffbf43e, 0x3ffbb698, 0x3ffb772d, 0x3ffb35ff
    .word 0x3ffaf30d, 0x3ffaae59, 0x3ffa67e2, 0x3ffa1fa9
    .word 0x3ff9d5ae, 0x3ff989f3, 0x3ff93c78, 0x3ff8ed3c
    .word 0x3ff89c42, 0x3ff84988, 0x3ff7f511, 0x3ff79edc
    .word 0x3ff746ea, 0x3ff6ed3c, 0x3ff691d2, 0x3ff634ae
    .word 0x3ff5d5cf, 0x3ff57536, 0x3ff512e4, 0x3ff4aeda
    .word 0x3ff44918, 0x3ff3e19f, 0x3ff37871, 0x3ff30d8c
    .word 0x3ff2a0f3, 0x3ff232a6, 0x3ff1c2a6, 0x3ff150f4
    .word 0x3ff0dd90, 0x3ff0687b, 0x3feff1b6, 0x3fef7943
    .word 0x3feeff20, 0x3fee8351, 0x3fee05d5, 0x3fed86ad
    .word 0x3fed05db, 0x3fec835e, 0x3febff39, 0x3feb796c
    .word 0x3feaf1f8, 0x3fea68dd, 0x3fe9de1d, 0x3fe951ba
    .word 0x3fe8c3b3, 0x3fe83409, 0x3fe7a2bf, 0x3fe70fd4
    .word 0x3fe67b4a, 0x3fe5e523, 0x3fe54d5e, 0x3fe4b3fd
    .word 0x3fe41901, 0x3fe37c6b, 0x3fe2de3d, 0x3fe23e77
    .word 0x3fe19d1a, 0x3fe0fa29, 0x3fe055a2, 0x3fdfaf89
    .word 0x3fdf07de, 0x3fde5ea3, 0x3fddb3d7, 0x3fdd077e
    .word 0x3fdc5997, 0x3fdbaa24, 0x3fdaf927, 0x3fda46a0
    .align    32
