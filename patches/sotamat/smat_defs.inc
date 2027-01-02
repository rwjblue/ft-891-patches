; Shared internal definitions for patches/sotamat (no stock addresses).
; All stock ROM/RAM symbols live in patches/sotamat/patch.toml.

; Volatile RAM layout at smat_ram (0xFF98C0..0xFF997F, 192 bytes):
	.equ SMAT_RAM_MAGIC,       0x534D	; 'SM'
	.equ SMAT_OFF_MAGIC,       0x00		; u16
	.equ SMAT_OFF_STATE,       0x02		; u8: 0=IDLE, 1=ARMED, 2=TX_WAIT, 3=TX_MOD, 4=TX_DRAIN, 5=TUNING
	.equ SMAT_OFF_SYNCED,      0x03		; u8: 0/1 (15s UTC slot synced)
	.equ SMAT_OFF_UTC_H,       0x04		; u8: 0..23
	.equ SMAT_OFF_UTC_M,       0x05		; u8: 0..59
	.equ SMAT_OFF_UTC_S,       0x06		; u8: 0..59
	.equ SMAT_OFF_PREV_TICK,   0x07		; u8: last observed 1 ms TPU0 counter
	.equ SMAT_OFF_UTC_MS,      0x08		; u16: 0..999
	.equ SMAT_OFF_SYM_MS,      0x0a		; s16: remaining ms in current 160 ms symbol
	.equ SMAT_OFF_SYM_IDX,     0x0c		; u8: 0..79
	.equ SMAT_OFF_CUR_TONE,    0x0d		; u8: 0..7, 0xff unset
	.equ SMAT_OFF_SPOT_ACTIVE, 0x0e		; u8: 0=standby cockpit, 1=actively firing spot bursts
	.equ SMAT_OFF_LAST_SLOT,   0x0f		; u8: last 15s slot index (0..3) TX fired on (0xff none)
	.equ SMAT_OFF_DDS2_BASE,   0x10		; u32: snapshotted dds_2nd_lo_word
	.equ SMAT_OFF_SAVED_FREQ,  0x14		; u32: saved active QSO VFO Hz
	.equ SMAT_OFF_TX_FREQ,     0x18		; u32: active FT8 RF carrier Hz (dial + audio_offset)
	.equ SMAT_OFF_RX_FREQ,     0x1c		; u32: active FT8 USB dial Hz
	.equ SMAT_OFF_SAVED_VFO,   0x20		; u8: saved bit 7 of proc_eq_and_split_flags
	.equ SMAT_OFF_SAVED_MODE,  0x21		; u8: saved active VFO operating mode byte (+0)
	.equ SMAT_OFF_SAVED_CLAR,  0x22		; u8: saved vfo_a_record+2 clarifier_flags byte (bit 7 = CLAR ON/OFF)
	.equ SMAT_OFF_SAVED_BFO,   0x23		; u8: saved Menu 11-07 SSB BFO
	.equ SMAT_OFF_ENC1_SNAP,   0x24		; u8: saved panel_enc1_raw
	.equ SMAT_OFF_NOTICE_CODE, 0x25		; u8: notice ID
	.equ SMAT_OFF_NOTICE_TICKS,0x26		; u8: 10 ms ticks remaining (0xff sticky until key)
	.equ SMAT_OFF_ARM_FLAGS,   0x27		; u8: bit0=wait_key_rel, bit1=drain_rearm, bit2=tx_owned, bit3=reencode, bit4=custom_msg
	.equ SMAT_OFF_CFG_PWR,     0x28		; u8: 0=5W, 1=10W (Menu 19-27)
	.equ SMAT_OFF_CFG_RPTS,    0x29		; u8: 0=3x, 1=2x, 2=4x, 3=1x (Menu 19-28)
	.equ SMAT_OFF_CFG_FREQ,    0x2a		; u8: 0=RAND, 1=1000, 2=1500, 3=2000, 4=2500 Hz (Menu 19-29)
	.equ SMAT_OFF_CFG_TUNE,    0x2b		; u8: 0=OFF, 1=FC-50, 2=ATU 5W, 3=ATU 8W, 4=ATU 10W (Menu 19-30)
	.equ SMAT_OFF_CALL_VALID,  0x2c		; u8: 0/1 FRAM callsign valid
	.equ SMAT_OFF_CALL_LEN,    0x2d		; u8: 3..6
	.equ SMAT_OFF_SUF_LEN,     0x2e		; u8: 1..4
	.equ SMAT_OFF_CUR_BAND,    0x2f		; u8: 0..9 active FT8 band (80m..6m)
	.equ SMAT_OFF_CALL,        0x30		; 6 B ASCII space-padded
	.equ SMAT_OFF_SUFFIX,      0x36		; 4 B ASCII active SOTAmāt suffix (space-padded)
	.equ SMAT_OFF_PRESETS,     0x3a		; 16 B: 4 x 4 B favorite suffixes (0x3a..0x49)
	.equ SMAT_OFF_MSG13,       0x4a		; 13 B: formatted 13-char FT8 Free Text message (0x4a..0x56)
	.equ SMAT_OFF_MSG_VALID,   0x57		; u8: 1 if TONES holds valid encoded FT8 symbols
	.equ SMAT_OFF_TONES,       0x58		; 40 B (0x58..0x7f): 79 tones nibble-packed (even=lo, odd=hi)
	.equ SMAT_OFF_BURST_DONE,  0x80		; u8: completed bursts in current spot sequence
	.equ SMAT_OFF_BURST_TOT,   0x81		; u8: target bursts (1..4)
	.equ SMAT_OFF_LFSR,        0x82		; u16: 16-bit Galois PRNG for random audio offset
	.equ SMAT_OFF_EFF_PWR,     0x84		; u8: effective TX watts (5 or 10, clamped)
	.equ SMAT_OFF_BAND_LEGAL,  0x85		; u8: 1 if CUR_BAND is TX-legal in CW-U
	.equ SMAT_OFF_SWR3_TICKS,  0x86		; u8: 10 ms ticks of sustained >=3.0:1 SWR during TX_MOD
	.equ SMAT_OFF_TX_SETTLE,   0x87		; u8: elapsed 10 ms ticks in TX_MOD
	.equ SMAT_OFF_TUNE_KIND,   0x88		; u8: bits 1..0 (1=FC50, 2=ATU), bit 7=manual pre-tune
	.equ SMAT_OFF_TUNED_CUR,   0x89		; u8: 1 if current band already tuned this session
	.equ SMAT_OFF_TUNE_TICKS,  0x8a		; u16: 10 ms ticks elapsed in TUNING
	.equ SMAT_OFF_SWR_STABLE,  0x8c		; u8: steady <=1.5:1 ticks during ATU tune
	.equ SMAT_OFF_LAST_SWR,    0x8d		; u8: last SWR tenths (10..99, 0xff invalid)
	.equ SMAT_OFF_SWR_PEAK,    0x8e		; u8: peak forward ADC reading during ATU carrier
	.equ SMAT_OFF_TUNE_FAILED, 0x8f		; u8: 1 if tune ended with SWR > 2.5:1 or fault
	.equ SMAT_OFF_UI_MODE,     0x90		; u8: 0=LIVE, 1=SET_MENU, 2=EDIT_CALL, 3=EDIT_CODE, 4=EDIT_TIME
	.equ SMAT_OFF_SET_IDX,     0x91		; u8: active row in SET_MENU (0..6)
	.equ SMAT_OFF_EDIT_POS,    0x92		; u8: cursor pos in CALL (0..5) or CODE (0..3)
	.equ SMAT_OFF_EDIT_FLAGS,  0x93		; u8: bit 0=first-time setup, bit 1=sticky notice, bit 2=save-fav picker
	.equ SMAT_OFF_EDIT_BUF,    0x94		; 6 B (0x94..0x99): call[6] or code[4] edit scratch
	.equ SMAT_OFF_FAV_IDX,     0x9a		; u8: 0..3 favorite cycle index in EDIT_CODE / SAVE FAV
	.equ SMAT_OFF_CUR_OFF_IDX, 0x9b		; u8: active 100 Hz offset step (10..25 -> 1000..2500 Hz)
	.equ SMAT_OFF_TOAST_MSG,   0x9c		; 13 B (0x9c..0xa8): last sent FT8 message for SPOT SENT toast
	.equ SMAT_OFF_SAVED_BAND,  0xa9		; u8: band index for tune toast
	.equ SMAT_OFF_SAVED_CW_BFO,0xaa		; u8: saved Menu 07-07 CW BFO (bits 1..0 forced USB while active)
	.equ SMAT_OFF_SAVED_PH3,   0xab		; u8: saved io_phdr bit 3 (FSK/FSELECT) before TX_MOD
	.equ SMAT_OFF_RAM_SIZE,    0xc0		; 192 bytes

; ARM_FLAGS bits
	.equ SMAT_AF_WAIT_REL,     0
	.equ SMAT_AF_DRAIN_REARM,  1
	.equ SMAT_AF_TX_OWNED,     2
	.equ SMAT_AF_REENCODE,     3
	.equ SMAT_AF_CUSTOM_MSG,   4
	.equ SMAT_AF_PEND_TUNE,    5

; FSM states
	.equ SMAT_ST_IDLE,         0
	.equ SMAT_ST_ARMED,        1
	.equ SMAT_ST_TX_WAIT,      2
	.equ SMAT_ST_TX_MOD,       3
	.equ SMAT_ST_TX_DRAIN,     4
	.equ SMAT_ST_TUNING,       5

; Interactive UI sub-modes (while SMAT_ST_ARMED)
	.equ SMAT_UI_LIVE,         0
	.equ SMAT_UI_SET_MENU,     1
	.equ SMAT_UI_EDIT_CALL,    2
	.equ SMAT_UI_EDIT_CODE,    3
	.equ SMAT_UI_EDIT_TIME,    4

; Notice codes
	.equ SMAT_N_NONE,          0
	.equ SMAT_N_STOP,          1		; "SMAT STOPPED / VFO RESTORED"
	.equ SMAT_N_SENT,          2		; "SPOT SENT! / <MSG13>"
	.equ SMAT_N_SWR,           3		; sticky: "SMAT HI-SWR! / TX ABORTED"
	.equ SMAT_N_PLL,           4		; sticky: "SMAT PLL ERR / TX ABORTED"
	.equ SMAT_N_INT,           5		; "SMAT ABORTED / VFO RESTORED"
	.equ SMAT_N_NOID,          6		; "NO CALL/CODE / SET IN SMAT"
	.equ SMAT_N_OOB,           7		; "BAND OOB! / PICK LEGAL BND"
	.equ SMAT_N_SYNC,          8		; "SYNCED :15! / SPOTTING..."
	.equ SMAT_N_BUSY,          9		; "SMAT BUSY / TX IN USE"
	.equ SMAT_N_TUNE_OK,       10		; "<BND> SWR x.x OK / READY TO SPOT"
	.equ SMAT_N_TUNE_BAD,      11		; "<BND> SWR x.x! / CHECK ANTENNA"
	.equ SMAT_N_SAVED,         12		; "SMAT SAVED / SETTINGS OK"
	.equ SMAT_N_BAD_ID,        13		; "INVALID CALL! / NEED 3-6 CHARS"
	.equ SMAT_N_BAD_CODE,      14		; "INVALID CODE! / NEED 1-4 CHARS"

; Persistent FRAM record (0x6020..0x6047, 40 bytes, version 1)
	.equ SMAT_FRAM_ADDR,       0x6020
	.equ SMAT_FRAM_SIZE,       40
	.equ SMAT_FRAM_MAGIC_HI,   0x53		; 'S'
	.equ SMAT_FRAM_MAGIC_LO,   0x4D		; 'M'
	.equ SMAT_FRAM_VER,        0x01

; FT8 protocol & TX-bus constants (reuses TX Bus 0.11+ Owner 3)
	.equ SMAT_SYM_COUNT,       79
	.equ SMAT_SYM_MS,          160
	.equ SMAT_BAND_COUNT,      10
	.equ TXB_ABI_MAGIC,        0x5401
	.equ TXB_OWN3_PROBE,       0x0303
	.equ TXB_OWN3_PROBE_OK,    0x5702
	.equ TXB_OWN3_STATUS,      0x0300
	.equ TXB_OWN3_START,       0x0301
	.equ TXB_OWN3_CANCEL,      0x0302
	.equ TXB_OWN3_TUNE_START,  0x0304
	.equ SMAT_TX_WATCHDOG_S,   15		; 15 s > 12.640 s FT8 burst
	.equ SMAT_TUNE_WATCHDOG_S, 6		; 6 s pre-flight / pre-spot ATU tune
