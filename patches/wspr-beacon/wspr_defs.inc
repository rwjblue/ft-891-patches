; Shared internal definitions for patches/wspr-beacon (no stock addresses).
; All stock ROM/RAM and beacon-bus API symbols live in patches/wspr-beacon/patch.toml.

; Volatile RAM layout at wspr_ram (0xFF9868..0xFF98AB, 68 bytes = 0x44):
; Shared UTC clock, DDS2 base/PH3, VFO/BFO/clarifier snapshot, TX/tune/SWR state,
; LFSR, active TX/RX frequencies, FSK symbol timing, 42 B tones, and 10 B edit_buf
; live in beacon-bus (bb_ram, 0xFF9800..0xFF9867).
	.equ WSPR_RAM_MAGIC,       0x5753	; 'WS'
	.equ WSPR_CLIENT_ID,       1		; beacon-bus session owner ID
	.equ WSPR_OFF_MAGIC,       0x00		; u16
	.equ WSPR_OFF_STATE,       0x02		; u8: 0=IDLE, 1=ARMED, 2=TX_WAIT, 3=TX_MOD, 4=TX_DRAIN, 5=TUNING
	.equ WSPR_OFF_BRES,        0x03		; u8: 0..2 (0->682, 1/2->683)
	.equ WSPR_OFF_SLOT_REM,    0x04		; u8: even-min slots to skip before TX
	.equ WSPR_OFF_MULTI_HELD,  0x05		; u8: MULTI press tracked while armed
	.equ WSPR_OFF_NOTICE_CODE, 0x06		; u8: notice ID
	.equ WSPR_OFF_NOTICE_TICKS,0x07		; u8: 10 ms ticks remaining (0xff = sticky until key)
	.equ WSPR_OFF_TX_MIN,      0x08		; u8: last even minute TX fired (0xff none)
	.equ WSPR_OFF_ARM_FLAGS,   0x09		; u8: bit0=wait_rel, bit1=drain_rearm, bit2=pend_man_tune, bit3=reencode
	.equ WSPR_OFF_CFG_PWR,     0x0a		; u8: 0=5W/37dBm, 1=10W/40dBm
	.equ WSPR_OFF_CFG_DUTY,    0x0b		; u8: 0=20%, 1=25%, 2=33%, 3=50%, 4=100%, 5=10%
	.equ WSPR_OFF_CFG_FREQ,    0x0c		; u8: 0..8 (-80..+80 Hz, 4=CENTER), 9=RANDOM
	.equ WSPR_OFF_CFG_IDSRC,   0x0d		; u8: 0=AUTO, 1=FRAM ONLY, 2=CW CH5
	.equ WSPR_OFF_CALL_VALID,  0x0e		; u8: 0/1 FRAM callsign+grid valid
	.equ WSPR_OFF_CALL_LEN,    0x0f		; u8: 3..6
	.equ WSPR_OFF_CALL,        0x10		; 6 B ASCII space-padded (0x10..0x15)
	.equ WSPR_OFF_GRID,        0x16		; 4 B ASCII Maidenhead (0x16..0x19)
	.equ WSPR_OFF_CFG_BANDS,   0x1a		; u8: 0..7 band-hop preset (Menu 19-24)
	.equ WSPR_OFF_CFG_HOP,     0x1b		; u8: 0..3 hop order & SWR policy (Menu 19-25)
	.equ WSPR_OFF_CUR_BAND,    0x1c		; u8: 0..10 active/next band index
	.equ WSPR_OFF_CFG_TUNE,    0x1d		; u8: Menu 19-26 (0=OFF, 1=FC-50, 2..4=ATU 5/8/10W)
	.equ WSPR_OFF_DISP_CALL,   0x1e		; 6 B ASCII resolved callsign (0x1e..0x23)
	.equ WSPR_OFF_DISP_GRID,   0x24		; 4 B ASCII resolved 4-char grid (0x24..0x27)
	.equ WSPR_OFF_DISP_CLEN,   0x28		; u8: resolved callsign length (3..6)
	.equ WSPR_OFF_HOP_ACTIVE,  0x29		; u8: 1 if multi-band session (>=2 bands), else 0
	.equ WSPR_OFF_CFG_MASK,    0x2a		; u16: custom 11-bit band mask (0x001..0x7FF)
	.equ WSPR_OFF_RUN_MASK,    0x2c		; u16: active session eligible band mask
	.equ WSPR_OFF_SKIP_MASK,   0x2e		; u16: bands skipped by HI-SWR/TUNE FAIL this session
	.equ WSPR_OFF_TUNED_MASK,  0x30		; u16: bands already FC-50 tuned this session
	.equ WSPR_OFF_EDIT_MASK,   0x32		; u16: working 11-bit mask in UI_EDIT_BANDS
	.equ WSPR_OFF_SWR_BAND,    0x34		; u8: band index (0..10) that tripped HI-SWR skip
	.equ WSPR_OFF_INIT_COUNT,  0x35		; u8: initial eligible band count at arm
	.equ WSPR_OFF_TX_COUNT,    0x36		; u8: completed TX frames this session
	.equ WSPR_OFF_UI_MODE,     0x37		; u8: 0=LIVE, 1=SET_MENU, 2=EDIT_CALL, 3=EDIT_GRID, 4=EDIT_BANDS, 5=EDIT_TIME
	.equ WSPR_OFF_SET_IDX,     0x38		; u8: active row in UI_SET_MENU (0..8)
	.equ WSPR_OFF_EDIT_POS,    0x39		; u8: cursor pos in CALL (0..5), GRID (0..3), BANDS (0..10)
	.equ WSPR_OFF_EDIT_FLAGS,  0x3a		; u8: bit0=first-setup, bit1=sticky, bit2=band-preview, bit3=call-just-saved
	.equ WSPR_OFF_TUNE_BAND,   0x3b		; u8: band index for tune result toast
	.equ WSPR_OFF_EFF_PWR,     0x3c		; u8: effective TX watts (5 or 10, clamped honestly)
	.equ WSPR_OFF_PRETUNE_MIN, 0x3d		; u8: last odd minute quiet-gap auto-tune ran (0xff none)
	.equ WSPR_OFF_EDIT_PRST,   0x3e		; u8: preset template cycle index in UI_EDIT_BANDS
	.equ WSPR_OFF_TUNED_CUR,   0x3f		; u8: 1 if current band already ATU-tuned since hop
	.equ WSPR_OFF_EDIT_LEGAL,  0x40		; u8: 1 if EDIT_POS band is TX-legal in this region
	.equ WSPR_OFF_RAM_SIZE,    0x44		; 68 bytes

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
	.equ WSPR_FRAM_SEED,       0xa55a
	.equ WSPR_DEFAULT_MASK,    0x02a8	; 40m, 20m, 15m, 10m (EFHW default custom mask)

; Stock CW keyer memory slot 5 (CH5) in FRAM: 0x05a6 + 4*0x34 = 0x0676
	.equ WSPR_CW_CH5_FRAM,     0x0676

	.equ WSPR_TX_WATCHDOG_S,   115		; 115 s > 110.592 s WSPR-2 frame
