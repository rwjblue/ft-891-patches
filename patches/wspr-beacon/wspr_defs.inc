; Shared internal definitions for patches/wspr-beacon (no stock addresses).
; All stock ROM/RAM symbols live in patches/wspr-beacon/patch.toml.

; Volatile RAM layout at wspr_ram (0xFF9800..0xFF98BF, 192 bytes):
	.equ WSPR_RAM_MAGIC,       0x5753	; 'WS'
	.equ WSPR_OFF_MAGIC,       0x00		; u16
	.equ WSPR_OFF_STATE,       0x02		; u8: 0=IDLE, 1=ARMED, 2=TX_WAIT, 3=TX_MOD, 4=TX_DRAIN, 5=TUNING
	.equ WSPR_OFF_SYNCED,      0x03		; u8: 0/1
	.equ WSPR_OFF_UTC_H,       0x04		; u8: 0..23
	.equ WSPR_OFF_UTC_M,       0x05		; u8: 0..59
	.equ WSPR_OFF_UTC_S,       0x06		; u8: 0..59
	.equ WSPR_OFF_PREV_TICK,   0x07		; u8: last observed 1 ms TPU0 counter
	.equ WSPR_OFF_UTC_MS,      0x08		; u16: 0..999
	.equ WSPR_OFF_SYM_MS,      0x0a		; s16: remaining ms in current symbol
	.equ WSPR_OFF_SYM_IDX,     0x0c		; u8: 0..162
	.equ WSPR_OFF_BRES,        0x0d		; u8: 0..2 (0->682, 1/2->683)
	.equ WSPR_OFF_CUR_TONE,    0x0e		; u8: 0..3, 0xff unset
	.equ WSPR_OFF_SLOT_REM,    0x0f		; u8: even-min slots to skip before TX
	.equ WSPR_OFF_DDS2_BASE,   0x10		; u32: snapshotted dds_2nd_lo_word
	.equ WSPR_OFF_SAVED_FREQ,  0x14		; u32: saved active VFO Hz
	.equ WSPR_OFF_TX_FREQ,     0x18		; u32: active WSPR RF carrier Hz (center + offset)
	.equ WSPR_OFF_SAVED_VFO,   0x1c		; u8: saved bit 7 of proc_eq_and_split_flags
	.equ WSPR_OFF_SAVED_CLAR,  0x1d		; u8: saved vfo_a_record+2 clarifier_flags byte (bit 7 = CLAR ON/OFF)
	.equ WSPR_OFF_ENC1_SNAP,   0x1e		; u8: saved panel_enc1_raw
	.equ WSPR_OFF_MULTI_HELD,  0x1f		; u8: MULTI press tracked while armed
	.equ WSPR_OFF_NOTICE_CODE, 0x20		; u8: notice ID
	.equ WSPR_OFF_NOTICE_TICKS,0x21		; u8: 10 ms ticks remaining (0xff = sticky until key)
	.equ WSPR_OFF_TX_MIN,      0x22		; u8: last even minute TX fired (0xff none)
	.equ WSPR_OFF_ARM_FLAGS,   0x23		; u8: bit 0=wait_key_rel, bit 1=drain_rearm
	.equ WSPR_OFF_CFG_PWR,     0x24		; u8: 0=5W/37dBm, 1=10W/40dBm
	.equ WSPR_OFF_CFG_DUTY,    0x25		; u8: 0=20%, 1=25%, 2=33%, 3=50%, 4=100%, 5=10%
	.equ WSPR_OFF_CFG_FREQ,    0x26		; u8: 0..8 (-80..+80 Hz, 4=CENTER), 9=RANDOM
	.equ WSPR_OFF_CFG_IDSRC,   0x27		; u8: 0=AUTO, 1=FRAM ONLY, 2=CW CH5
	.equ WSPR_OFF_CALL_VALID,  0x28		; u8: 0/1 FRAM callsign+grid valid
	.equ WSPR_OFF_CALL_LEN,    0x29		; u8: 3..6
	.equ WSPR_OFF_CALL,        0x2a		; 6 B ASCII space-padded
	.equ WSPR_OFF_GRID,        0x30		; 4 B ASCII Maidenhead
	.equ WSPR_OFF_PACKED,      0x34		; 41 B (0x34..0x5c): 162 packed 2-bit symbols
	.equ WSPR_OFF_CFG_BANDS,   0x5d		; u8: 0..7 band-hop preset (Menu 19-24)
	.equ WSPR_OFF_CFG_HOP,     0x5e		; u8: 0..3 hop order & SWR policy (Menu 19-25)
	.equ WSPR_OFF_CUR_BAND,    0x5f		; u8: 0..10 active/next band index
	.equ WSPR_OFF_CONV_TMP,    0x60		; 21 B (0x60..0x74): 162-bit conv scratch during encode
	; Post-encode display cache (reuses idle CONV_TMP bytes 0x60..0x6a between encodes):
	.equ WSPR_OFF_DISP_CALL,   0x60		; 6 B ASCII resolved callsign (FRAM or CH5)
	.equ WSPR_OFF_DISP_GRID,   0x66		; 4 B ASCII resolved 4-char grid
	.equ WSPR_OFF_DISP_CLEN,   0x6a		; u8: resolved callsign length (3..6)
	; 0x75: 1 B pad
	.equ WSPR_OFF_CFG_MASK,    0x76		; u16: custom 11-bit band mask (0x001..0x7FF)
	.equ WSPR_OFF_RUN_MASK,    0x78		; u16: active session eligible band mask
	.equ WSPR_OFF_LFSR,        0x7a		; u16: 16-bit Galois PRNG state
	.equ WSPR_OFF_HOP_ACTIVE,  0x7c		; u8: 1 if multi-band session (>=2 bands), else 0
	.equ WSPR_OFF_SWR_BAND,    0x7d		; u8: band index (0..10) that tripped HI-SWR skip
	.equ WSPR_OFF_SAVED_MODE,  0x7e		; u8: saved active VFO operating mode byte (+0)
	.equ WSPR_OFF_CFG_TUNE,    0x7f		; u8: Menu 19-26 (0=OFF, 1=FC-50, 2=ATU 5W, 3=ATU 8W, 4=ATU 10W)
	.equ WSPR_OFF_RX_FREQ,     0x80		; u32: active WSPR USB RX dial Hz (center - 1500)
	.equ WSPR_OFF_SKIP_MASK,   0x84		; u16: bands skipped by HI-SWR/TUNE FAIL this session
	.equ WSPR_OFF_TUNED_MASK,  0x86		; u16: bands already FC-50 tuned this session
	.equ WSPR_OFF_INIT_COUNT,  0x88		; u8: initial eligible band count at arm
	.equ WSPR_OFF_TX_COUNT,    0x89		; u8: completed TX frames this session
	.equ WSPR_OFF_SWR3_TICKS,  0x8a		; u8: 10 ms ticks of sustained >=3.0:1 SWR during TX_MOD
	.equ WSPR_OFF_TUNE_KIND,   0x8b		; u8: bits 1..0 (1=FC50, 2=ATU), bit 7=manual [TUNE]
	.equ WSPR_OFF_TUNE_TICKS,  0x8c		; u16: 10 ms ticks elapsed in WSPR_ST_TUNING
	.equ WSPR_OFF_SWR_STABLE,  0x8e		; u8: steady <=1.5:1 SWR ticks during ATU tune
	.equ WSPR_OFF_LAST_SWR,    0x8f		; u8: last measured SWR tenths (10..99, 0xff invalid)
	.equ WSPR_OFF_UI_MODE,     0x90		; u8: 0=LIVE, 1=SET_MENU, 2=EDIT_CALL, 3=EDIT_GRID, 4=EDIT_BANDS, 5=EDIT_TIME
	.equ WSPR_OFF_SET_IDX,     0x91		; u8: active row in UI_SET_MENU (0..8)
	.equ WSPR_OFF_EDIT_POS,    0x92		; u8: cursor pos in CALL (0..5), GRID (0..3), BANDS (0..10)
	.equ WSPR_OFF_EDIT_FLAGS,  0x93		; u8: bit 0=first-time setup, bit 1=sticky notice, bit 2=band-preview active
	.equ WSPR_OFF_EDIT_BUF,    0x94		; 10 B (0x94..0x9d): call[6] + grid[4] edit scratch
	.equ WSPR_OFF_EDIT_MASK,   0x9e		; u16: working 11-bit mask in UI_EDIT_BANDS
	.equ WSPR_OFF_TUNE_BAND,   0xa0		; u8: band index for tune result toast
	.equ WSPR_OFF_EFF_PWR,     0xa1		; u8: effective TX watts (5 or 10, clamped honestly)
	.equ WSPR_OFF_SWR_PEAK,    0xa2		; u8: peak forward ADC reading during ATU carrier
	.equ WSPR_OFF_TX_SETTLE,   0xa3		; u8: elapsed 10 ms ticks in TX_MOD (clamped 255)
	.equ WSPR_OFF_PRETUNE_MIN, 0xa4		; u8: last odd minute quiet-gap auto-tune ran (0xff none)
	.equ WSPR_OFF_EDIT_PRST,   0xa5		; u8: preset template cycle index in UI_EDIT_BANDS
	.equ WSPR_OFF_TUNED_CUR,   0xa6		; u8: 1 if current band already ATU-tuned since hop
	.equ WSPR_OFF_TUNE_FAILED, 0xa7		; u8: 1 if tune ended with SWR > 2.5:1 or fault
	.equ WSPR_OFF_EDIT_LEGAL,  0xa8		; u8: 1 if EDIT_POS band is TX-legal in this region
	.equ WSPR_OFF_SAVED_BFO,   0xa9		; u8: saved Menu 11-07 SSB BFO (forced USB while armed)
	.equ WSPR_OFF_SAVED_CW_BFO,0xaa		; u8: saved Menu 07-07 CW BFO (bits 1..0 forced USB while active)
	.equ WSPR_OFF_SAVED_PH3,   0xab		; u8: saved io_phdr bit 3 (FSK/FSELECT) before TX_MOD
	.equ WSPR_OFF_RAM_SIZE,    0xc0		; 192 bytes

; FSM states
	.equ WSPR_ST_IDLE,         0
	.equ WSPR_ST_ARMED,        1
	.equ WSPR_ST_TX_WAIT,      2
	.equ WSPR_ST_TX_MOD,       3
	.equ WSPR_ST_TX_DRAIN,     4
	.equ WSPR_ST_TUNING,       5

; Interactive UI sub-modes (while WSPR_ST_ARMED)
	.equ WSPR_UI_LIVE,         0
	.equ WSPR_UI_SET_MENU,     1
	.equ WSPR_UI_EDIT_CALL,    2
	.equ WSPR_UI_EDIT_GRID,    3
	.equ WSPR_UI_EDIT_BANDS,   4
	.equ WSPR_UI_EDIT_TIME,    5

; Notice codes
	.equ WSPR_N_NONE,          0
	.equ WSPR_N_STOP,          1
	.equ WSPR_N_SWR,           2		; sticky
	.equ WSPR_N_PLL,           3		; sticky
	.equ WSPR_N_INT,           4
	.equ WSPR_N_NOID,          5
	.equ WSPR_N_BAND,          6
	.equ WSPR_N_SYNC,          7
	.equ WSPR_N_BUSY,          8
	.equ WSPR_N_BAND_SWR,      9		; "<BND> HI-SWR! / SKIP TO NEXT"
	.equ WSPR_N_TOT,           10		; sticky: "TX TOT = 1 MIN / SET 05-10 >=2M"
	.equ WSPR_N_ATAS,          11		; sticky: "ATAS: 1-BAND! / SET 19-24 CUR"
	.equ WSPR_N_TUNE_OK,       12		; "<BND> SWR x.x OK / READY FOR WSPR"
	.equ WSPR_N_TUNE_BAD,      13		; "<BND> SWR x.x! / CHECK ANTENNA"
	.equ WSPR_N_SAVED,         14		; "WSPR SAVED / SETTINGS OK"
	.equ WSPR_N_BAD_ID,        15		; "INVALID CALL! / NEED 3-6 CHARS"

; Persistent FRAM record (0x6000..0x6019, 26 bytes, version 3)
	.equ WSPR_FRAM_ADDR,       0x6000
	.equ WSPR_FRAM_SIZE,       26
	.equ WSPR_FRAM_MAGIC,      0x57		; 'W'
	.equ WSPR_FRAM_VER,        0x03
	.equ WSPR_DEFAULT_MASK,    0x02a8	; 40m, 20m, 15m, 10m (EFHW default custom mask)

; Stock CW keyer memory slot 5 (CH5) in FRAM: 0x05a6 + 4*0x34 = 0x0676
	.equ WSPR_CW_CH5_FRAM,     0x0676

; TX Bus Owner 3 constants (TX Bus 0.11+)
	.equ TXB_ABI_MAGIC,        0x5401
	.equ TXB_WSPR_PROBE,       0x0303
	.equ TXB_WSPR_PROBE_OK,    0x5702
	.equ TXB_WSPR_STATUS,      0x0300
	.equ TXB_WSPR_START,       0x0301
	.equ TXB_WSPR_CANCEL,      0x0302
	.equ TXB_WSPR_TUNE_START,  0x0304
	.equ WSPR_TX_WATCHDOG_S,   115		; 115 s > 110.592 s WSPR-2 frame
	.equ WSPR_TUNE_WATCHDOG_S, 6		; 6 s quiet-gap (:52..:58) / manual ATU tune
