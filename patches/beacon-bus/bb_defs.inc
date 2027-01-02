; Internal RAM layout and constants for patches/beacon-bus (no stock addresses).
; All stock ROM/RAM symbols live in patches/beacon-bus/patch.toml.

; Volatile shared RAM at bb_ram (0xFF9800..0xFF9867, 104 bytes = 0x68):
	.equ BB_RAM_MAGIC,       0x4242	; 'BB'
	.equ BB_OFF_MAGIC,       0x00	; u16
	.equ BB_OFF_ACTIVE,      0x02	; u8: 0=none, 1=wspr-beacon, 2=sotamat
	.equ BB_OFF_SYNCED,      0x03	; u8: 0/1 shared UTC clock synced
	.equ BB_OFF_UTC_H,       0x04	; u8: 0..23
	.equ BB_OFF_UTC_M,       0x05	; u8: 0..59
	.equ BB_OFF_UTC_S,       0x06	; u8: 0..59
	.equ BB_OFF_PREV_TICK,   0x07	; u8: last observed 1 ms TPU0 counter
	.equ BB_OFF_UTC_MS,      0x08	; u16: 0..999
	.equ BB_OFF_DDS2_BASE,   0x0a	; u32: snapshotted dds_2nd_lo_word while modulating
	.equ BB_OFF_SAVED_PH3,   0x0e	; u8: saved io_phdr bit 3 (FSK/FSELECT) before TX_MOD
	.equ BB_OFF_SAVED_VFO,   0x0f	; u8: saved bit 7 of proc_eq_and_split_flags
	.equ BB_OFF_SAVED_FREQ,  0x10	; u32: saved active QSO VFO Hz
	.equ BB_OFF_SAVED_MODE,  0x14	; u8: saved active VFO operating mode byte (+0)
	.equ BB_OFF_SAVED_CLAR,  0x15	; u8: saved vfo_a_record+2 clarifier byte (bit 7 = CLAR)
	.equ BB_OFF_SAVED_BFO,   0x16	; u8: saved Menu 11-07 SSB BFO
	.equ BB_OFF_SAVED_CW_BFO,0x17	; u8: saved Menu 07-07 CW BFO (bits 1..0)
	.equ BB_OFF_ENC1_SNAP,   0x18	; u8: saved panel_enc1_raw
	.equ BB_OFF_SWR3_TICKS,  0x19	; u8: 10 ms ticks of sustained >=3.0:1 SWR in TX_MOD
	.equ BB_OFF_TX_SETTLE,   0x1a	; u8: elapsed 10 ms ticks in TX_MOD
	.equ BB_OFF_TUNE_KIND,   0x1b	; u8: bits 1..0 (1=FC50, 2=ATU), bit 7=manual
	.equ BB_OFF_TUNE_TICKS,  0x1c	; u16: 10 ms ticks elapsed in TUNING
	.equ BB_OFF_SWR_STABLE,  0x1e	; u8: steady <=1.5:1 SWR ticks during ATU tune
	.equ BB_OFF_LAST_SWR,    0x1f	; u8: last SWR tenths (10..99, 0xff invalid)
	.equ BB_OFF_SWR_PEAK,    0x20	; u8: peak forward ADC reading during ATU carrier
	.equ BB_OFF_TUNE_FAILED, 0x21	; u8: 0=ok, 1=bad/SWR, 2=FC50 timeout abort sent
	.equ BB_OFF_TX_OWNED,    0x22	; u8: 1 if TX Bus Owner 3 currently active/owned
	.equ BB_OFF_CUR_TONE,    0x23	; u8: active FSK tone index (0xff unset)
	.equ BB_OFF_LFSR,        0x24	; u16: shared 16-bit Galois PRNG
	.equ BB_OFF_TX_FREQ,     0x26	; u32: active beacon RF TX carrier Hz
	.equ BB_OFF_RX_FREQ,     0x2a	; u32: active beacon USB RX dial Hz
	.equ BB_OFF_SYM_MS,      0x2e	; s16: remaining ms in current FSK symbol
	.equ BB_OFF_SYM_IDX,     0x30	; u8: current FSK symbol index
	.equ BB_OFF_PAD0,        0x31	; u8: alignment pad
	.equ BB_OFF_TONES,       0x32	; 42 B (0x32..0x5b): shared packed tones (41 B WSPR / 40 B FT8)
	.equ BB_OFF_EDIT_BUF,    0x5c	; 10 B (0x5c..0x65): shared Call/Grid/Code edit scratch
	.equ BB_OFF_PAD1,        0x66	; 2 B alignment pad
	.equ BB_RAM_SIZE,        0x68	; 104 bytes

; VFO record offsets
	.equ BB_VFO_OFF_MODE,    0
	.equ BB_VFO_OFF_CLAR,    2
	.equ BB_VFO_OFF_FREQ,    74

; 0x20 operating-frame offsets (ER1 points 1 byte before payload)
	.equ BB_OP_FLAGS,        8
	.equ BB_METER_MODE,      13
	.equ BB_METER_VALUE,     14
	.equ BB_SUB_FREQ_FLAGS,  37
	.equ BB_SUB_TEXT_LINE,   42
	.equ BB_LEFT_BADGES,     57
	.equ BB_SOFTKEYS,        101
	.equ BB_TOAST_LINE1,     125
	.equ BB_TOAST_LINE2,     139
	.equ BB_CW_LINE_FLAG,    173

; TX Bus Owner 3 ABI constants (TX Bus 0.11+)
	.equ BB_TXB_ABI_MAGIC,   0x5401
	.equ BB_TXB_OWN3_STATUS, 0x0300
	.equ BB_TXB_OWN3_START,  0x0301
	.equ BB_TXB_OWN3_CANCEL, 0x0302
	.equ BB_TXB_OWN3_PROBE,  0x0303
	.equ BB_TXB_OWN3_TUNE,   0x0304
	.equ BB_TXB_PROBE_OK,    0x5702
	.equ BB_TUNE_WATCHDOG_S, 6
