; FT-891 DSP 02-05 (CS4270 only): USB CAT DVS Voice-Memory Upload & Readback
;
; Clean-room TMS320C674x cave placed at 0x1183E200 (L2 RAM state at 0x11838000).
; Zero EMIFA NOR writes, zero dsp_dvs_state writes, zero direct DVS writer calls:
; all flash erase, 16-word write-buffer programming, and flush execute solely
; through unmodified stock DSP routines via UART0 command 0x47.
;
; L2 RAM layout [0x11838000, 0x11838480):
;   0x11838000..0x118383FE  512 x int16_t lock-free SPSC PCM ring (1024 B)
;   0x11838400  [+0x00] u32 wr_idx      (producer: UART0 main thread)
;   0x11838404  [+0x04] u32 rd_idx      (consumer: INT5 ISR)
;   0x11838408  [+0x08] u32 upload_mode (0=stock mic, 1=Processed P, 2=Raw R)
;   0x1183840C  [+0x0C] s32 adpcm_pred  (IMA-ADPCM predictor [-32768..32767])
;   0x11838410  [+0x10] u32 adpcm_idx   (IMA-ADPCM step index [0..88])
;   0x11838414  [+0x14] u32 read_ptr    (clamped DVS NOR read addr [0x60180000..0x603FFFFE])
;   0x11838418  [+0x18] u32 saved_b3    (INT5 return address across Processed calls)
;   0x1183841C  [+0x1C] u32 reserved
;   0x11838420  [+0x20] float[4] buf4   (16 B scratch for Processed TX chain)
;   0x11838430  [+0x30] int16_t[4] raw4 (8 B scratch for Raw dsp_dvs_tx_state_step)
;
; UART0 hooks (disjoint from ft891_scope @ 0x1180EB24 and dsp-idle):
;   0x1180EBE0 (CALLP.S2 ||) -> dsp_upload_cmd_hook
;     Handles 3-byte writes 0x78 (ctrl) and 0x79 (4 IMA-ADPCM nibbles),
;     then tail-branches to dsp_uart0_tx_push (A4 = 6 ACK).
;   0x1180EC70 (CALLP.S2 ||) -> dsp_upload_poll_hook
;     Handles 1-byte polls 0xF8 (status + 0x8000 signature) and 0xF9
;     (strictly clamped read-only LDHU from [0x60180000, 0x60400000)),
;     updates dsp_reg_table[0x78/0x79], sets A4 = lo byte, tail-branches to
;     dsp_uart0_tx_push.
;   0x11804064 (CALLP.S2 ||) -> dsp_upload_int5_hook
;     Non-TX DVS recording dsp_tx_baseband_run call in dsp_isr_int5:
;       upload_mode == 0 -> tail-branch to stock dsp_tx_baseband_run
;       ring_count < 4   -> return immediately (freezes PROC/EQ/Passband state)
;       upload_mode == 1 -> pop 4 samples -> float * (1/32767) ->
;                           dsp_tx_proc_run_main (SSB/AM) -> dsp_tx_eq_run ->
;                           dsp_tx_passband_run -> dsp_dvs_tx_run
;       upload_mode == 2 -> pop 4 samples -> tail-branch dsp_dvs_tx_state_step

	.text
	.global dsp_upload_cmd_hook
	.global dsp_upload_poll_hook
	.global dsp_upload_int5_hook

; ============================================================================
; 1. UART0 3-byte write hook (called from 0x1180EBE0 with A4 = 6, B3 = ret)
;    Preserves callee-saved regs and B3; always tail-branches to dsp_uart0_tx_push.
; ============================================================================
dsp_upload_cmd_hook:
	MVKL.S1	dsp_cmd_parser_state, A5
	MVKH.S1	dsp_cmd_parser_state, A5
	LDBU.D1T1	*+A5[1], A0		; A0 = opcode
	NOP	4

	MVK.S1	0x78, A1
	CMPEQ.L1	A1, A0, A1
  [A1]	BNOP.S1	cmd_ctrl_78, 5

	MVK.S1	0x79, A1
	CMPEQ.L1	A1, A0, A1
  [A1]	BNOP.S1	cmd_data_79, 5

	B.S1	dsp_uart0_tx_push
	NOP	5

; ---- 0x78 <lo> <hi>: control & readback seek ----
cmd_ctrl_78:
	LDBU.D1T1	*+A5[2], A6		; A6 = lo
	LDBU.D1T1	*+A5[3], A7		; A7 = hi
	MVKL.S2	dvs_up_state, B4
	MVKH.S2	dvs_up_state, B4
	NOP	2
	SHRU.S1	A7, 4, A0		; A0 = subcmd = hi >> 4

	; subcmd == 0: set upload_mode (0=off, 1=P, 2=R) and reset ring + ADPCM
	CMPEQ.L1	0, A0, A1
  [!A1]	BNOP.S1	ctrl_chk_seek_hi, 5
	ZERO.L1	A8
	STW.D2T1	A8, *+B4[0]		; wr_idx = 0
	STW.D2T1	A8, *+B4[1]		; rd_idx = 0
	STW.D2T1	A6, *+B4[2]		; upload_mode = lo
	STW.D2T1	A8, *+B4[3]		; adpcm_pred = 0
	STW.D2T1	A8, *+B4[4]		; adpcm_idx = 0
	MVK.S1	6, A4
	B.S1	dsp_uart0_tx_push
	NOP	5

ctrl_chk_seek_hi:
	; subcmd == 1: read_ptr = 0x60180000 + (clamp(ch,0..4) << 19) + (lo << 11)
	CMPEQ.L1	1, A0, A1
  [!A1]	BNOP.S1	ctrl_chk_seek_lo, 5
	AND.L1	15, A7, A7		; ch = hi & 0x0F
	CMPLTU.L1	4, A7, A2		; 4 < ch?
  [A2]	MVK.S1	4, A7
	SHL.S1	A7, 19, A7		; ch << 19
	SHL.S1	A6, 11, A6		; lo << 11
	MVKL.S1	0x60180000, A8
	MVKH.S1	0x60180000, A8
	ADD.L1	A8, A7, A8
	ADD.L1	A8, A6, A8
	STW.D2T1	A8, *+B4[5]		; read_ptr
	MVK.S1	6, A4
	B.S1	dsp_uart0_tx_push
	NOP	5

ctrl_chk_seek_lo:
	; subcmd == 2: read_ptr = (read_ptr & ~0x7FF) | (((hi & 7) << 8) | (lo & 0xFE))
	CMPEQ.L1	2, A0, A1
  [!A1]	BNOP.S1	ctrl_done, 5
	LDW.D2T1	*+B4[5], A8		; A8 = read_ptr
	AND.L1	7, A7, A7
	SHL.S1	A7, 8, A7		; (hi & 7) << 8
	MVK.S1	0xFE, A9
	AND.L1	A9, A6, A6		; lo & 0xFE
	OR.L1	A7, A6, A7		; low11 even offset
	SHRU.S1	A8, 11, A8
	SHL.S1	A8, 11, A8		; clear low 11 bits
	OR.L1	A8, A7, A8
	; Clamp to [0x60180000, 0x603FFFFE]
	MVKL.S1	0x60180000, A6
	MVKH.S1	0x60180000, A6
	MVKL.S1	0x603FFFFE, A9
	MVKH.S1	0x603FFFFE, A9
	CMPLTU.L1	A8, A6, A2		; ptr < 0x60180000?
  [A2]	OR.L1	0, A6, A8
	CMPLTU.L1	A9, A8, A2		; 0x603FFFFE < ptr?
  [A2]	OR.L1	0, A6, A8
	STW.D2T1	A8, *+B4[5]
ctrl_done:
	MVK.S1	6, A4
	B.S1	dsp_uart0_tx_push
	NOP	5

; ---- 0x79 <lo> <hi>: decode 4 IMA-ADPCM nibbles into SPSC ring ----
cmd_data_79:
	LDBU.D1T1	*+A5[2], A6		; lo byte (nibbles 0, 1)
	LDBU.D1T1	*+A5[3], A7		; hi byte (nibbles 2, 3)
	MVKL.S2	dvs_up_state, B4
	MVKH.S2	dvs_up_state, B4
	LDW.D2T2	*+B4[0], B5		; B5 = wr_idx
	LDW.D2T2	*+B4[1], B6		; B6 = rd_idx
	LDW.D2T2	*+B4[3], B7		; B7 = pred (s32)
	LDW.D2T2	*+B4[4], B8		; B8 = idx (0..88)
	NOP	3
	SHL.S1	A7, 8, A7
	OR.L1	A6, A7, A6		; A6 = 16-bit packed word (4 nibbles)
	MVK.S2	4, B0			; B0 = loop counter (4 nibbles)

adpcm_loop:
	AND.L1	15, A6, A7		; A7 = nibble (0..15)
	SHRU.S1	A6, 4, A6		; shift to next nibble

	; Load step = adpcm_step_table[idx]
	MVKL.S2	adpcm_step_table, B9
	MVKH.S2	adpcm_step_table, B9
	SHL.S2	B8, 1, B1
	ADD.L2	B9, B1, B9
	LDHU.D2T1	*B9, A8			; A8 = step
	NOP	4

	; diff = (step >> 3) + ((n&4)?step:0) + ((n&2)?step>>1:0) + ((n&1)?step>>2:0)
	SHRU.S1	A8, 3, A9		; A9 = diff = step >> 3
	AND.L1	4, A7, A1
  [A1]	ADD.L1	A9, A8, A9
	SHRU.S1	A8, 1, A5		; step >> 1
	AND.L1	2, A7, A1
  [A1]	ADD.L1	A9, A5, A9
	SHRU.S1	A8, 2, A5		; step >> 2
	AND.L1	1, A7, A1
  [A1]	ADD.L1	A9, A5, A9

	; Apply sign bit (nibble & 8) to predictor B7
	AND.L1	8, A7, A1
  [A1]	SUB.L2X	B7, A9, B7
  [!A1]	ADD.L2X	B7, A9, B7

	; Clamp pred B7 to [-32768, 32767]
	MVK.S2	32767, B9
	CMPLT.L2	B9, B7, B1		; 32767 < pred?
  [B1]	OR.L2	0, B9, B7
	MVK.S2	-32768, B9
	CMPGT.L2	B9, B7, B1		; -32768 > pred?
  [B1]	OR.L2	0, B9, B7

	; Update step index B8 += adpcm_idx_table[nibble & 7], clamp [0, 88]
	AND.L1	7, A7, A7
	MVKL.S2	adpcm_idx_table, B9
	MVKH.S2	adpcm_idx_table, B9
	SHL.S1	A7, 1, A7
	ADD.L2X	B9, A7, B9
	LDH.D2T2	*B9, B1			; B1 = signed delta
	NOP	4
	ADD.L2	B8, B1, B8
	CMPGT.L2	0, B8, B1		; 0 > idx?
  [B1]	ZERO.L2	B8
	MVK.S2	88, B9
	CMPLT.L2	B9, B8, B1		; 88 < idx?
  [B1]	OR.L2	0, B9, B8

	; Push sample B7 to ring if (wr_idx - rd_idx) < 512
	SUB.L2	B5, B6, B9
	MVK.S2	512, B1
	CMPLTU.L2	B9, B1, B1		; count < 512?
  [!B1]	BNOP.S1	adpcm_next, 5
	MVK.S2	0x1FF, B9
	AND.L2	B9, B5, B9		; [0..511]
	SHL.S2	B9, 1, B9		; [0..1022]
	MVKL.S2	dvs_up_ring, B1
	MVKH.S2	dvs_up_ring, B1
	OR.L2	B1, B9, B9		; provably [0x11838000..0x118383FE]
	STH.D2T2	B7, *B9
	ADD.L2	1, B5, B5		; wr_idx++

adpcm_next:
	ADD.L2	-1, B0, B0
  [B0]	BNOP.S1	adpcm_loop, 5

	; Commit updated ADPCM state and wr_idx (producer publish)
	STW.D2T2	B7, *+B4[3]		; adpcm_pred
	STW.D2T2	B8, *+B4[4]		; adpcm_idx
	STW.D2T2	B5, *+B4[0]		; wr_idx
	MVK.S1	6, A4
	B.S1	dsp_uart0_tx_push
	NOP	5

; ============================================================================
; 2. UART0 1-byte poll hook (called from 0x1180EC70 with A4 = reg_lo, B3 = ret)
;    Handles 0xF8 (status word) and 0xF9 (clamped read-only DVS NOR halfword).
; ============================================================================
dsp_upload_poll_hook:
	MVKL.S1	dsp_cmd_parser_state, A5
	MVKH.S1	dsp_cmd_parser_state, A5
	LDBU.D1T1	*+A5[1], A0		; A0 = poll opcode (0x80..0xFF)
	NOP	4

	MVK.S1	0xF8, A1
	CMPEQ.L1	A1, A0, A1
  [A1]	BNOP.S1	poll_status_f8, 5

	MVK.S1	0xF9, A1
	CMPEQ.L1	A1, A0, A1
  [A1]	BNOP.S1	poll_readback_f9, 5

	B.S1	dsp_uart0_tx_push
	NOP	5

; ---- 0xF8: status = 0x8000 | ((mode & 3) << 13) | ((stage & 7) << 10) | (count & 0x3FF) ----
poll_status_f8:
	MVKL.S2	dvs_up_state, B4
	MVKH.S2	dvs_up_state, B4
	LDW.D2T2	*+B4[0], B5		; wr_idx
	LDW.D2T2	*+B4[1], B6		; rd_idx
	LDW.D2T2	*+B4[2], B7		; upload_mode
	MVKL.S1	dsp_dvs_stage, A6
	MVKH.S1	dsp_dvs_stage, A6
	LDHU.D1T1	*A6, A7			; dvs_stage (read-only)
	NOP	4

	SUB.L2	B5, B6, B5		; ring_count
	MVK.S2	0x3FF, B8
	AND.L2	B8, B5, B5
	AND.L1	7, A7, A7
	SHL.S1	A7, 10, A7
	AND.L2	3, B7, B7
	SHL.S2	B7, 13, B7
	MVKL.S1	0x8000, A8
	MVKH.S1	0x8000, A8
	OR.L1	A8, A7, A8
	OR.L1X	A8, B7, A8
	OR.L1X	A8, B5, A8		; A8 = 16-bit status word

	MVKL.S2	dsp_reg_slot_78, B9
	MVKH.S2	dsp_reg_slot_78, B9
	STH.D2T1	A8, *B9			; stock high-byte push reads this slot
	MVK.S1	0xFF, A9
	AND.L1	A9, A8, A4		; A4 = low byte
	B.S1	dsp_uart0_tx_push
	NOP	5

; ---- 0xF9: strictly clamped read-only LDHU from [0x60180000, 0x60400000) ----
poll_readback_f9:
	MVKL.S2	dvs_up_state, B4
	MVKH.S2	dvs_up_state, B4
	LDW.D2T1	*+B4[5], A6		; A6 = read_ptr
	NOP	4

	; Clamp A6 into [0x60180000, 0x603FFFFE] even-aligned
	MVK.S1	-2, A7
	AND.L1	A7, A6, A6
	MVKL.S1	0x60180000, A7
	MVKH.S1	0x60180000, A7
	MVKL.S1	0x603FFFFE, A8
	MVKH.S1	0x603FFFFE, A8
	CMPLTU.L1	A6, A7, A1		; ptr < 0x60180000?
  [A1]	OR.L1	0, A7, A6
	CMPLTU.L1	A8, A6, A1		; 0x603FFFFE < ptr?
  [A1]	OR.L1	0, A7, A6

	; Read-only halfword load from DVS NOR
	LDHU.D1T1	*A6, A9
	NOP	4

	; Advance read_ptr by 2, clamped <= 0x603FFFFE
	ADD.L1	2, A6, A6
	CMPLTU.L1	A8, A6, A1		; 0x603FFFFE < next?
  [A1]	OR.L1	0, A8, A6
	STW.D2T1	A6, *+B4[5]

	MVKL.S2	dsp_reg_slot_79, B9
	MVKH.S2	dsp_reg_slot_79, B9
	STH.D2T1	A9, *B9			; stock high-byte push reads this slot
	MVK.S1	0xFF, A7
	AND.L1	A7, A9, A4		; A4 = low byte
	B.S1	dsp_uart0_tx_push
	NOP	5

; ============================================================================
; 3. INT5 non-TX DVS recording hook (called from 0x11804064 replacing
;    CALLP.S2 dsp_tx_baseband_run, B3 ||).
;    upload_mode == 0 -> stock dsp_tx_baseband_run (untouched A4/B4/A6/B3)
;    upload_mode != 0 & ring_count < 4 -> return immediately (freezes DSP state)
;    upload_mode == 1 (Processed P) -> PROC (SSB/AM) -> EQ -> Passband -> DVS TX
;    upload_mode == 2 (Raw R) -> direct dsp_dvs_tx_state_step(raw4)
; ============================================================================
dsp_upload_int5_hook:
	MVKL.S2	dvs_up_state, B5
	MVKH.S2	dvs_up_state, B5
	LDW.D2T2	*+B5[2], B0		; B0 = upload_mode
	NOP	4
  [B0]	BNOP.S1	int5_upload_active, 5

	; Stock mic recording path (A4, B4, A6, B3 completely intact!)
	B.S1	dsp_tx_baseband_run
	NOP	5

int5_upload_active:
	LDW.D2T2	*+B5[0], B6		; B6 = wr_idx
	LDW.D2T2	*+B5[1], B7		; B7 = rd_idx
	NOP	4
	SUB.L2	B6, B7, B8		; B8 = ring_count
	CMPLTU.L2	3, B8, B1		; 3 < ring_count (i.e. >= 4)?
  [!B1]	BNOP.S2	B3, 5			; freeze DSP filter state until 4 samples ready

	; Pop 4 signed int16_t samples into A5, A6, A7, A8 and advance rd_idx += 4
	MVKL.S2	dvs_up_ring, B9
	MVKH.S2	dvs_up_ring, B9
	MVK.S2	0x1FF, B6

	AND.L2	B6, B7, B8
	SHL.S2	B8, 1, B8
	OR.L2	B9, B8, B8
	LDH.D2T1	*B8, A5			; sample 0
	ADD.L2	1, B7, B7

	AND.L2	B6, B7, B8
	SHL.S2	B8, 1, B8
	OR.L2	B9, B8, B8
	LDH.D2T1	*B8, A6			; sample 1
	ADD.L2	1, B7, B7

	AND.L2	B6, B7, B8
	SHL.S2	B8, 1, B8
	OR.L2	B9, B8, B8
	LDH.D2T1	*B8, A7			; sample 2
	ADD.L2	1, B7, B7

	AND.L2	B6, B7, B8
	SHL.S2	B8, 1, B8
	OR.L2	B9, B8, B8
	LDH.D2T1	*B8, A8			; sample 3
	ADD.L2	1, B7, B7
	STW.D2T2	B7, *+B5[1]		; commit rd_idx += 4
	NOP	3			; ensure A5..A8 load latency complete

	; Dispatch Raw (mode == 2) vs Processed (mode == 1)
	CMPEQ.L2	2, B0, B1
  [!B1]	BNOP.S1	int5_processed_path, 5

	; ---- Raw mode (R): store 4 int16_t to raw4 (0x11838430), tail-branch dsp_dvs_tx_state_step ----
	STH.D2T1	A5, *+B5[24]		; +0x30
	STH.D2T1	A6, *+B5[25]		; +0x32
	STH.D2T1	A7, *+B5[26]		; +0x34
	STH.D2T1	A8, *+B5[27]		; +0x36
	MVKL.S1	dvs_up_raw4, A4
	MVKH.S1	dvs_up_raw4, A4
	B.S1	dsp_dvs_tx_state_step
	NOP	5

int5_processed_path:
	; ---- Processed mode (P): convert 4 x int16_t -> float * (1/32767.0f) ----
	; IEEE-754 binary32 1.0f / 32767.0f = 0x38000100 (matching stock dsp_dvs_rx_run)
	INTSP.L1	A5, A5
	INTSP.L1	A6, A6
	INTSP.L1	A7, A7
	INTSP.L1	A8, A8
	MVKL.S1	0x38000100, A9
	MVKH.S1	0x38000100, A9
	NOP	1			; A5..A8 INTSP (3 delay slots) complete
	MPYSP.M1	A9, A5, A5
	MPYSP.M1	A9, A6, A6
	MPYSP.M1	A9, A7, A7
	MPYSP.M1	A9, A8, A8
	STW.D2T2	B3, *+B5[6]		; save INT5 return addr B3
	NOP	2			; A5..A8 MPYSP (3 delay slots) complete
	STW.D2T1	A5, *+B5[8]		; buf4[0] (+0x20)
	STW.D2T1	A6, *+B5[9]		; buf4[1] (+0x24)
	STW.D2T1	A7, *+B5[10]		; buf4[2] (+0x28)
	STW.D2T1	A8, *+B5[11]		; buf4[3] (+0x2C)

	; Run Speech Processor (dsp_tx_proc_run_main) for SSB (0/1) & AM (5), matching stock
	MVKL.S1	dsp_reg_tx_mode, A5
	MVKH.S1	dsp_reg_tx_mode, A5
	LDHU.D1T1	*A5, A6
	NOP	4
	CMPEQ.L1	5, A6, A1
  [A1]	BNOP.S1	int5_do_proc, 5
	CMPGTU.L1	2, A6, A1		; 2 > mode (i.e. mode 0 LSB or 1 USB)?
  [!A1]	BNOP.S1	int5_do_eq, 5

int5_do_proc:
	MVKL.S1	dvs_up_buf4, A4
	MVKH.S1	dvs_up_buf4, A4
	CALLP.S2	dsp_tx_proc_run_main, B3

int5_do_eq:
	MVKL.S1	dvs_up_buf4, A4
	MVKH.S1	dvs_up_buf4, A4
	CALLP.S2	dsp_tx_eq_run, B3

	MVKL.S1	dvs_up_buf4, A4
	MVKH.S1	dvs_up_buf4, A4
	CALLP.S2	dsp_tx_passband_run, B3

	; Restore B3 and tail-branch to stock dsp_dvs_tx_run(buf4)
	MVKL.S2	dvs_up_state, B5
	MVKH.S2	dvs_up_state, B5
	LDW.D2T2	*+B5[6], B3
	MVKL.S1	dvs_up_buf4, A4
	MVKH.S1	dvs_up_buf4, A4
	NOP	2
	B.S1	dsp_dvs_tx_run
	NOP	5

; ============================================================================
; IMA-ADPCM lookup tables (all words have bit 31 == 0 -> safe on word-7 FP!)
; ============================================================================
	.align 4
adpcm_idx_table:
	; 8 signed int16_t deltas: -1, -1, -1, -1, 2, 4, 6, 8
	; Stored as pairs of 16-bit halfwords (note 0xFFFF is word-7-safe only if not 0xE...,
	; and 0xFFFFFFFF has top nibble 0xF != 0xE -> safe on every fetch-packet slot!)
	.word 0xFFFFFFFF, 0xFFFFFFFF, 0x00040002, 0x00080006

adpcm_step_table:
	; 89 standard IMA-ADPCM step sizes (7..32767) packed 2 per 32-bit LE word (90 halfwords = 45 words)
	.word 0x00080007, 0x000A0009, 0x000C000B, 0x000E000D, 0x00110010
	.word 0x00150013, 0x00190017, 0x001F001C, 0x00250022, 0x002D0029
	.word 0x00370032, 0x0042003C, 0x00500049, 0x00610058, 0x0076006B
	.word 0x008F0082, 0x00AD009D, 0x00D100BE, 0x00FD00E6, 0x01330117
	.word 0x01730151, 0x01C10198, 0x022001EE, 0x02920256, 0x031C02D4
	.word 0x03C3036C, 0x048E0424, 0x05830502, 0x06AB0610, 0x08120756
	.word 0x09C308E0, 0x0BD00ABD, 0x0E4C0CFF, 0x114C0FBA, 0x14EE1307
	.word 0x19541706, 0x1EA51BDC, 0x251521B6, 0x2CDF28CA, 0x364B315B
	.word 0x41B23BB9, 0x4F7E4844, 0x602F5771, 0x746269CE, 0x7FFF7FFF
	.align 32
