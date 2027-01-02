; Shared internal definitions for patches/sotamat (no stock addresses).
; All stock ROM/RAM and beacon-bus API symbols live in patches/sotamat/patch.toml.

; Volatile RAM layout at smat_ram (0xFF98AC..0xFF98EF, 68 bytes = 0x44):
; Shared UTC clock, DDS2 base/PH3, VFO/BFO/clarifier snapshot, TX/tune/SWR state,
; LFSR, active TX/RX frequencies, FSK symbol timing, 42 B tones, and 10 B edit_buf
; live in beacon-bus (bb_ram, 0xFF9800..0xFF9867).
	.equ SMAT_RAM_MAGIC,       0x534D	; 'SM'
	.equ SMAT_CLIENT_ID,       2		; beacon-bus session owner ID
	.equ SMAT_OFF_MAGIC,       0x00		; u16
	.equ SMAT_OFF_STATE,       0x02		; u8: 0=IDLE, 1=ARMED, 2=TX_WAIT, 3=TX_MOD, 4=TX_DRAIN, 5=TUNING
	.equ SMAT_OFF_SPOT_ACTIVE, 0x03		; u8: 0=standby cockpit, 1=actively firing spot bursts
	.equ SMAT_OFF_LAST_SLOT,   0x04		; u8: last 15s slot index (0..3) TX fired on (0xff none)
	.equ SMAT_OFF_NOTICE_CODE, 0x05		; u8: notice ID
	.equ SMAT_OFF_NOTICE_TICKS,0x06		; u8: 10 ms ticks remaining (0xff sticky until key)
	.equ SMAT_OFF_ARM_FLAGS,   0x07		; u8: bit0=wait_key_rel, bit1=drain_rearm, bit3=reencode, bit4=custom_msg, bit5=pend_tune
	.equ SMAT_OFF_CFG_PWR,     0x08		; u8: 0=5W, 1=10W (Menu 19-27)
	.equ SMAT_OFF_CFG_RPTS,    0x09		; u8: 0=3x, 1=2x, 2=4x, 3=1x (Menu 19-28)
	.equ SMAT_OFF_CFG_FREQ,    0x0a		; u8: 0=RAND, 1=1000, 2=1500, 3=2000, 4=2500 Hz (Menu 19-29)
	.equ SMAT_OFF_CFG_TUNE,    0x0b		; u8: 0=OFF, 1=FC-50, 2=ATU 5W, 3=ATU 8W, 4=ATU 10W (Menu 19-30)
	.equ SMAT_OFF_CALL_VALID,  0x0c		; u8: 0/1 FRAM callsign valid
	.equ SMAT_OFF_CALL_LEN,    0x0d		; u8: 3..6
	.equ SMAT_OFF_SUF_LEN,     0x0e		; u8: 1..4
	.equ SMAT_OFF_CUR_BAND,    0x0f		; u8: 0..9 active FT8 band (80m..6m)
	.equ SMAT_OFF_CALL,        0x10		; 6 B ASCII space-padded (0x10..0x15)
	.equ SMAT_OFF_SUFFIX,      0x16		; 4 B ASCII active SOTAmāt suffix (0x16..0x19)
	.equ SMAT_OFF_PRESETS,     0x1a		; 16 B: 4 x 4 B favorite suffixes (0x1a..0x29)
	.equ SMAT_OFF_MSG13,       0x2a		; 13 B: formatted 13-char FT8 Free Text (0x2a..0x36)
	.equ SMAT_OFF_MSG_VALID,   0x37		; u8: 1 if beacon-bus tone buffer holds valid encoded tones
	.equ SMAT_OFF_BURST_DONE,  0x38		; u8: completed bursts in current spot sequence
	.equ SMAT_OFF_BURST_TOT,   0x39		; u8: target bursts (1..4)
	.equ SMAT_OFF_EFF_PWR,     0x3a		; u8: effective TX watts (5 or 10, clamped)
	.equ SMAT_OFF_BAND_LEGAL,  0x3b		; u8: 1 if CUR_BAND is TX-legal in CW-U
	.equ SMAT_OFF_TUNED_CUR,   0x3c		; u8: 1 if current band already tuned this session
	.equ SMAT_OFF_UI_MODE,     0x3d		; u8: 0=LIVE, 1=SET_MENU, 2=EDIT_CALL, 3=EDIT_CODE, 4=EDIT_TIME
	.equ SMAT_OFF_SET_IDX,     0x3e		; u8: active row in SET_MENU (0..6)
	.equ SMAT_OFF_EDIT_POS,    0x3f		; u8: cursor pos in CALL (0..5) or CODE (0..3)
	.equ SMAT_OFF_EDIT_FLAGS,  0x40		; u8: bit 0=first-time setup, bit 1=sticky notice
	.equ SMAT_OFF_FAV_IDX,     0x41		; u8: 0..3 favorite cycle index
	.equ SMAT_OFF_CUR_OFF_IDX, 0x42		; u8: active 100 Hz offset step (10..25)
	.equ SMAT_OFF_SAVED_BAND,  0x43		; u8: band index for tune toast
	.equ SMAT_OFF_RAM_SIZE,    0x44		; 68 bytes

; ARM_FLAGS bits
	.equ SMAT_AF_WAIT_REL,     0
	.equ SMAT_AF_DRAIN_REARM,  1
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
	.equ SMAT_FRAM_SEED,       0x5a3c

; FT8 protocol constants
	.equ SMAT_SYM_COUNT,       79
	.equ SMAT_SYM_MS,          160
	.equ SMAT_BAND_COUNT,      10
	.equ SMAT_TX_WATCHDOG_S,   15		; 15 s > 12.640 s FT8 burst
