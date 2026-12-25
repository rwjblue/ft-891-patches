; FT-891 DSP 02-05 (CS4270 only): USB CAT DVS Voice-Memory Upload & Readback
;
; Clean-room TMS320C674x cave placed at 0x11836900 (L2 RAM state at 0x11838000).
; Zero EMIFA NOR writes, zero dsp_dvs_state writes, zero direct DVS writer calls:
; all flash erase, 16-word write-buffer programming, and flush execute solely
; through unmodified stock DSP routines via UART0 command 0x47.

	.text
	.global dsp_upload_cmd_hook
	.global dsp_upload_poll_hook
	.global dsp_upload_int5_hook

; ============================================================================
; 1. UART0 3-byte write hook (called from 0x1180EBE0 with A4 = 6, B3 = ret)
;    Preserves A4 (=6), callee-saved regs, and B3; tail-branches to dsp_uart0_tx_push.
; ============================================================================
dsp_upload_cmd_hook:
	MVKL.S1	dsp_cmd_parser_state, A5
	MVKH.S1	dsp_cmd_parser_state, A5
	LDBU.D1T1	*+A5[1], A0		; A0 = opcode
	LDBU.D1T1	*+A5[2], A6		; A6 = lo (shared by 0x78 & 0x79)
	LDBU.D1T1	*+A5[3], A7		; A7 = hi (shared by 0x78 & 0x79)
	MVKL.S2	dvs_up_state, B4
	MVKH.S2	dvs_up_state, B4

	MVK.S1	-0x78, A1
	ADD.L1	A1, A0, A0		; 0 -> 0x78, 1 -> 0x79
	CMPEQ.L1	1, A0, A1
  [A1]	BNOP.S1	cmd_data_79, 5
  [A0]	BNOP.S1	uart_tx_push, 5		; neither 0x78 nor 0x79 -> stock ACK

; ---- 0x78 <lo> <hi>: control & readback seek (A4 is still 6) ----
cmd_ctrl_78:
	SHRU.S1	A7, 4, A0		; A0 = subcmd = hi >> 4

	; subcmd == 0: set upload_mode (0=off, 1=P, 2=R) and reset ring + ADPCM
  [A0]	BNOP.S1	ctrl_chk_seek_hi, 5
	; A0 is guaranteed 0 here!
	STW.D2T1	A0, *+B4[0]		; wr_idx = 0
	STW.D2T1	A0, *+B4[1]		; rd_idx = 0
	STW.D2T1	A6, *+B4[2]		; upload_mode = lo
	STW.D2T1	A0, *+B4[3]		; adpcm_pred = 0
	STW.D2T1	A0, *+B4[4]		; adpcm_idx = 0
	BNOP.S1	uart_tx_push, 5

ctrl_chk_seek_hi:
	MVKL.S1	0x60180000, A8		; shared DVS NOR base for subcmd 1 & 2
	MVKH.S1	0x60180000, A8
	; subcmd == 1: read_ptr = 0x60180000 + (clamp(ch,0..4) << 19) + (lo << 11)
	CMPEQ.L1	1, A0, A1
  [!A1]	BNOP.S1	ctrl_chk_seek_lo, 5
	AND.L1	15, A7, A7		; ch = hi & 0x0F
	CMPLTU.L1	4, A7, A2		; 4 < ch?
  [A2]	MVK.S1	4, A7
	SHL.S1	A7, 19, A7		; ch << 19
	SHL.S1	A6, 11, A6		; lo << 11
	ADD.L1	A8, A7, A8
	ADD.L1	A8, A6, A8
	STW.D2T1	A8, *+B4[5]		; read_ptr
	BNOP.S1	uart_tx_push, 5

ctrl_chk_seek_lo:
	; subcmd == 2: read_ptr = (read_ptr & ~0x7FF) | (((hi & 7) << 8) | (lo & 0xFE))
	CMPEQ.L1	2, A0, A1
  [!A1]	BNOP.S1	uart_tx_push, 5
	LDW.D2T1	*+B4[5], A2		; A2 = read_ptr
	AND.L1	7, A7, A7
	SHL.S1	A7, 8, A7		; (hi & 7) << 8
	AND.L1	-2, A6, A6		; lo & 0xFE (A6 was LDBU 0..255)
	OR.L1	A7, A6, A7		; low11 even offset
	SHRU.S1	A2, 11, A2
	SHL.S1	A2, 11, A2		; clear low 11 bits
	OR.L1	A2, A7, A2
	; Clamp to [0x60180000, 0x603FFFFE] (A8 is already 0x60180000!)
	MVKL.S1	0x603FFFFE, A9
	MVKH.S1	0x603FFFFE, A9
	CMPLTU.L1	A2, A8, A1		; ptr < 0x60180000?
  [A1]	OR.L1	0, A8, A2
	CMPLTU.L1	A9, A2, A1		; 0x603FFFFE < ptr?
  [A1]	OR.L1	0, A8, A2
	STW.D2T1	A2, *+B4[5]
	BNOP.S1	uart_tx_push, 5

; ---- 0x79 <lo> <hi>: decode 4 IMA-ADPCM nibbles into SPSC ring (A4 is still 6) ----
cmd_data_79:
	LDW.D2T2	*+B4[0], B5		; B5 = wr_idx
	LDW.D2T2	*+B4[1], B6		; B6 = rd_idx
	LDW.D2T2	*+B4[3], B7		; B7 = pred (s32)
	LDW.D2T2	*+B4[4], B8		; B8 = idx (0..88)
	MVKL.S2	adpcm_step_table, B2
	MVKH.S2	adpcm_step_table, B2
	MVK.S2	4, B0			; B0 = loop counter (4 nibbles)
	SHL.S1	A7, 8, A7
	OR.L1	A6, A7, A6		; A6 = 16-bit packed word (4 nibbles)

adpcm_loop:
	; Load step = adpcm_step_table[idx], overlapping nibble unpack into delay slots
	SHL.S2	B8, 1, B1
	ADD.L2	B2, B1, B9
	LDHU.D2T1	*B9, A8			; A8 = step
	AND.L1	15, A6, A7		; A7 = nibble (0..15)
	SHRU.S1	A6, 4, A6		; shift to next nibble
	AND.L1	4, A7, A1		; pre-test nibble bits
	AND.L1	2, A7, A2

	; diff = (step >> 3) + ((n&4)?step:0) + ((n&2)?step>>1:0) + ((n&1)?step>>2:0)
	SHRU.S1	A8, 3, A9		; A9 = diff = step >> 3
  [A1]	ADD.L1	A9, A8, A9
	SHRU.S1	A8, 1, A5		; step >> 1
  [A2]	ADD.L1	A9, A5, A9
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

	; Update step index B8 += ((n&7)<4 ? -1 : ((n&7)-3)*2), clamp [0, 88]
	AND.L1	7, A7, A7
	ADD.L1	-3, A7, A1
	CMPLT.L1	0, A1, A2		; 1 iff (n & 7) >= 4
	SHL.S1	A1, 1, A1
  [!A2]	MVK.S1	-1, A1
	ADD.L2X	B8, A1, B8
	CMPGT.L2	0, B8, B1		; 0 > idx?
  [B1]	ZERO.L2	B8
	MVK.S2	88, B9
	CMPLT.L2	B9, B8, B1		; 88 < idx?
  [B1]	OR.L2	0, B9, B8

	; Push sample B7 to ring if (wr_idx - rd_idx) < 512 (i.e. (count >> 9) == 0)
	SUB.L2	B5, B6, B9
	SHRU.S2	B9, 9, B1		; != 0 iff count >= 512
  [B1]	BNOP.S1	adpcm_next, 5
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
	BNOP.S1	uart_tx_push, 5

; ============================================================================
; 2. UART0 1-byte poll hook (called from 0x1180EC70 with A4 = reg_lo, B3 = ret)
;    Handles 0xF8 (status word) and 0xF9 (clamped read-only DVS NOR halfword).
; ============================================================================
dsp_upload_poll_hook:
	MVKL.S1	dsp_cmd_parser_state, A5
	MVKH.S1	dsp_cmd_parser_state, A5
	LDBU.D1T1	*+A5[1], A0		; A0 = poll opcode (0x80..0xFF)
	MVKL.S2	dvs_up_state, B4	; shared by 0xF8 & 0xF9
	MVKH.S2	dvs_up_state, B4
	MVKL.S2	dsp_reg_slot_78, B9	; shared (+2 B for 0xF9)
	MVKH.S2	dsp_reg_slot_78, B9

	MVK.S1	-0xF8, A1
	ADD.L1	A1, A0, A0		; 0 -> 0xF8, 1 -> 0xF9
	CMPEQ.L1	1, A0, A1
  [A1]	BNOP.S1	poll_readback_f9, 5
  [A0]	BNOP.S1	uart_tx_push, 5

; ---- 0xF8: status = 0x8000 | ((mode & 3) << 13) | ((stage & 7) << 10) | (count & 0x3FF) ----
poll_status_f8:
	LDW.D2T2	*+B4[0], B5		; wr_idx
	LDW.D2T2	*+B4[1], B6		; rd_idx
	LDW.D2T2	*+B4[2], B7		; upload_mode
	MVKL.S1	dsp_dvs_stage, A6
	MVKH.S1	dsp_dvs_stage, A6
	LDHU.D1T1	*A6, A7			; dvs_stage (read-only)
	SUB.L2	B5, B6, B5		; ring_count (always 0..512 <= 0x3FF!)
	AND.L2	3, B7, B7		; B7 ready!
	SHL.S2	B7, 13, B7
	MVK.S1	-32768, A8		; low 16 bits = 0x8000 (4th slot after LDHU A7!)
	AND.L1	7, A7, A7		; A7 ready!
	SHL.S1	A7, 10, A7
	OR.L1	A8, A7, A8
	OR.L1X	A8, B7, A8
	OR.L1X	A8, B5, A8		; A8 = 16-bit status word (low 16 bits)
poll_reply:
	STH.D2T1	A8, *B9			; stock high-byte push reads this slot
	MVK.S1	0xFF, A9
	AND.L1	A9, A8, A4		; A4 = low byte (falls through to uart_tx_push!)
uart_tx_push:
	B.S1	dsp_uart0_tx_push
	NOP	5

; ---- 0xF9: strictly clamped read-only LDHU from [0x60180000, 0x60400000) ----
poll_readback_f9:
	LDW.D2T1	*+B4[5], A6		; A6 = read_ptr
	MVKL.S1	0x60180000, A7
	MVKH.S1	0x60180000, A7
	MVKL.S1	0x603FFFFE, A9
	MVKH.S1	0x603FFFFE, A9

	; Clamp A6 into [0x60180000, 0x603FFFFE] even-aligned
	AND.L1	-2, A6, A6
	CMPLTU.L1	A6, A7, A1		; ptr < 0x60180000?
  [A1]	OR.L1	0, A7, A6
	CMPLTU.L1	A9, A6, A1		; 0x603FFFFE < ptr?
  [A1]	OR.L1	0, A7, A6

	; Read-only halfword load from DVS NOR, overlapping ptr advance into delay slots
	LDHU.D1T1	*A6, A8
	ADD.L1	2, A6, A6
	CMPLTU.L1	A9, A6, A1		; 0x603FFFFE < next?
  [A1]	OR.L1	0, A9, A6
	STW.D2T1	A6, *+B4[5]
	ADD.D2	B9, 2, B9		; dsp_reg_slot_79 = dsp_reg_slot_78 + 2
	BNOP.S1	poll_reply, 5

; ============================================================================
; 3. INT5 non-TX DVS recording hook (called from 0x11804064 replacing
;    CALLP.S2 dsp_tx_baseband_run, B3 ||).
; ============================================================================
dsp_upload_int5_hook:
	MVKL.S2	dvs_up_state, B5
	MVKH.S2	dvs_up_state, B5
	LDW.D2T2	*+B5[2], B0		; B0 = upload_mode
	NOP	4
	; Stock mic recording path (A4, B4, A6, B3 completely intact!)
  [!B0]	B.S1	dsp_tx_baseband_run
	NOP	5

int5_upload_active:
	LDW.D2T2	*+B5[0], B6		; B6 = wr_idx
	LDW.D2T2	*+B5[1], B7		; B7 = rd_idx
	MVKL.S2	dvs_up_ring, B9
	MVKH.S2	dvs_up_ring, B9
	MVK.S2	0x1FF, B8
	ZERO.L1	A6			; i = 0 (fills 4th delay slot of LDW B7!)
	SUB.L2	B6, B7, B6		; B6 = ring_count
	CMPLTU.L2	3, B6, B1		; 3 < ring_count (i.e. >= 4)?
  [!B1]	BNOP.S2	B3, 5			; freeze DSP filter state until 4 samples ready

	; Pop 4 samples -> store int16 to raw4[0..3] AND float*(1/32767) to buf4[0..3]
	MVKL.S1	0x38000100, A9		; IEEE-754 1.0f / 32767.0f
	MVKH.S1	0x38000100, A9
	MVKL.S1	dvs_up_buf4, A4		; 0x11838420 (16-byte aligned)
	MVKH.S1	dvs_up_buf4, A4
	ADD.D1	A4, 16, A8		; dvs_up_raw4 = 0x11838430 (16-byte aligned)

int5_pop_loop:
	AND.L2	B8, B7, B6
	SHL.S2	B6, 1, B6
	OR.L2	B9, B6, B6
	LDH.D2T1	*B6, A5			; sample[i] (4 delay slots -> ready at STH)
	AND.L1	3, A6, A7		; i & 3 (proves _AddrRange in [0..3])
	SHL.S1	A7, 1, A2		; (i & 3) * 2
	OR.L1	A8, A2, A2		; raw4 + i*2
	SHL.S1	A7, 2, A3		; (i & 3) * 4
	STH.D1T1	A5, *A2			; raw4[i] = sample[i] (A5 ready!)
	INTSP.L1	A5, A5			; retires on .L1 at i+3, ready at i+4
	OR.L1	A4, A3, A3		; buf4 + i*4
	ADD.L1	1, A6, A6		; i++
	ADD.L2	1, B7, B7		; rd_idx++ (i+3 on .L2, disjoint from .L1 write port)
	MPYSP.M1	A9, A5, A5		; INTSP ready (3 cycles elapsed!)
	CMPEQ.L1	4, A6, A0		; loop exit check (fills slot 1 of MPYSP)
	NOP	2
	STW.D1T1	A5, *A3			; buf4[i] = float(sample[i]) / 32767.0f
  [!A0]	BNOP.S1	int5_pop_loop, 5

	STW.D2T2	B7, *+B5[1]		; commit rd_idx += 4

	; Dispatch Raw (mode == 2) vs Processed (mode == 1)
	CMPEQ.L2	2, B0, B1
  [B1]	MV.L1	A8, A4			; A4 = dvs_up_raw4 for Raw tail-branch
  [B1]	B.S1	dsp_dvs_tx_state_step
	NOP	5

int5_processed_path:
	STW.D2T2	B3, *+B5[6]		; save INT5 return addr B3

	; Run Speech Processor (dsp_tx_proc_run_main) for SSB (0/1) & AM (5), matching stock
	MVKL.S1	dsp_reg_tx_mode, A5
	MVKH.S1	dsp_reg_tx_mode, A5
	LDHU.D1T1	*A5, A6
	NOP	4
	CMPEQ.L1	5, A6, A1
	CMPGTU.L1	2, A6, A2		; 2 > mode (i.e. mode 0 LSB or 1 USB)?
	OR.L1	A1, A2, A1
  [!A1]	BNOP.S1	int5_do_eq, 5

int5_do_proc:
	; A4 is already dvs_up_buf4 on entry!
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
; IMA-ADPCM step table (all words have bit 31 == 0 -> safe on word-7 FP!)
; ============================================================================
	.align 4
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
