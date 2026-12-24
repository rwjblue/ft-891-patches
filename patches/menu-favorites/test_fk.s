; Counted stock dispatch and reply stub. Exercise the real handler, not a
; second parser. tests/test_fk.py checks these pairs against the pinned v1 data.
	.section .bss
	.align 4
	.global cat_cmd_buffer, cat_cmd_param_len, debounced_key_matrix
	.global io_port2
cat_cmd_buffer: .space 60
cat_cmd_param_len: .space 1
	.align 4
debounced_key_matrix: .space 4
	.global tx_abi, tx_call
tx_abi: .space 4
	.global cw_mem_play_rec_flags, dvs_status_flags
cw_mem_play_rec_flags: .space 1
dvs_status_flags: .space 1
pending_owner: .space 1
bad_operation: .space 1
	.global panel_test_mode_flags, key_dispatch_state, scan_status_flags
	.global wait_tuner_flags, atas_active_and_tx_flags
panel_test_mode_flags: .space 1
key_dispatch_state: .space 1
scan_status_flags: .space 1
wait_tuner_flags: .space 1
atas_active_and_tx_flags: .space 1
busy_during_load: .space 1
drop_write: .space 1
io_port2: .space 1

keys_saves: .space 1
	.align 4
	.global key_bus_f_clar, soft_key_assignments, mode_task_call, mode_task
key_bus_f_clar: .space 4
mode_task_call: .space 4
soft_key_assignments: .space 4
keys_fram: .space 4
	.global fk_pages_marker, fk_pages_binding, fk_hybrid_stable
	.global fk_pages_menubus_marker, fk_pages_menubus_binding
	.global fk_actions_marker
action_owner: .space 4
fk_actions_marker: .space 4
page_mode_owner: .space 4
page_owner: .space 4
fk_pages_marker: .space 4
fk_pages_menubus_marker: .space 4
hybrid_stable_flag: .space 1
	.global modekeys_cave, modekeys_magic, modekeys_class, modekeys_current, modekeys_shadow, operating_mode
modekeys_cave: .space 436
modekeys_magic: .space 2
modekeys_class: .space 1
modekeys_current: .space 1
modekeys_shadow: .space 3
operating_mode: .space 1
mode_saves: .space 1
mode_fault: .space 1
	.align 4
mode_fram: .space 14
	.align 4
	.global fk_multi_marker, multi_turn_call, key_bus_f_multi
multi_chord: .space 4
multi_turn: .space 4
fk_multi_marker: .space 4
multi_turn_call: .space 4
key_bus_f_multi: .space 4
	.global multi_allow_pwr
multi_allow_pwr: .space 1
multi_allow_mb: .space 1
multi_allow_mods: .space 1
sim_allow_fp_recall: .space 1
fp_recall_calls: .space 1
fp_last_recall_code: .space 1

	.section .rodata
fk_pairs:
	.asciz "FK01C,00;", "FK01C,00,FAV,007,01;"
	.asciz "FK01C,01;", "FK01C,01,END;"
	.asciz "FK01A,FAV,A,000;", "FK01A,FAV,A,000,TOOL:PWR,Y,001;"
	.asciz "FK01Q,FAV,B,MENU:1603;", "FK01Q,FAV,B,MENU:1603,Y;"
	.asciz "FK01R,FAV,B;", "FK01V,FAV,B,MENU:1601;"
	.asciz "FK01W,FAV,B,MENU:1603;", "FK01V,FAV,B,MENU:1603;"
	.asciz "FK01R,FAV,B;", "FK01V,FAV,B,MENU:1603;"
	.asciz "FK01W,FAV,B,MENU:1603;", "FK01V,FAV,B,MENU:1603;"
	.asciz "FK01A,FAV,A,001;", "FK01A,FAV,A,001,END;"
	.asciz "FK01A,FAV,A,002;", "FK01E,CURSOR;"
	.asciz "FK01Q,FAV,B,TOOL:PWR;", "FK01Q,FAV,B,TOOL:PWR,Y;"
	.asciz "FK01Q,FAV,B,PAGE:PWR;", "FK01Q,FAV,B,PAGE:PWR,N;"
	.asciz "FK01Q,FAV,B,TOOL:PW;", "FK01Q,FAV,B,TOOL:PW,N;"
	.asciz "FK01Q,FAV,B,TOOL:PWR1;", "FK01Q,FAV,B,TOOL:PWR1,N;"
	.asciz "FK01W,FAV,A,FUNC:10;", "FK01V,FAV,A,FUNC:10;"
	.asciz "FK01W,FAV,C,FUNC:36;", "FK01V,FAV,C,FUNC:36;"
	.asciz "FK01W,FAV,B,FUNC:41;", "FK01E,VALUE;"
	.asciz "FK01Q,FAV,B,FUNC:42;", "FK01Q,FAV,B,FUNC:42,N;"
	.asciz "FK01Q,FAV,C,MENU:1624;", "FK01Q,FAV,C,MENU:1624,N;"
	.asciz "FK01W,PAGES,P1B,TOOL:PROFL;", "FK01E,RESOURCE;"
	.asciz "FK01W,ABCDEFGH,ABCDEF,TOOL:ABCDEFGHIJKLMNOPQR;", "FK01E,RESOURCE;"
	.asciz "FK01A,ABCDEFGH,ABCDEF,998;", "FK01E,RESOURCE;"
	.asciz "FK01W,FAV,A,MENU:16-03;", "FK01E,FORMAT;"
	.asciz "FK01W,ABCDEFGH,ABCDEF,TOOL:ABCDEFGHIJKLMNOPQRS;", "FK01E,FORMAT;"
	.asciz "FK01W,ABCDEFGH,ABCDEF,TOOL:ABCDEFGHIJKLMNOPQRSTUVWXYZ;", "FK01E,FORMAT;"
	.asciz "FK01V,FAV,A,FUNC:10;", "FK01E,FORMAT;"
	.asciz "FK02W,INVALID;", "FK01E,VERSION;"
	.asciz "FKW,FAV,A,FUNC:10;", "FK01E,VERSION;"
	.asciz "FK00C,00;", "FK01E,VERSION;"
	.byte 0
fk_owned:
	.asciz "FK01W,MODEKEYS,CWA,FUNC:09;", "FK01E,RESOURCE;"
	.asciz "FK01C,01;", "FK01C,01,END;"
	.asciz "FK01C,02;", "FK01E,CURSOR;"
	.asciz "FK01W,KEYS,B,FUNC:00;", "FK01E,RESOURCE;"
	.asciz "FK01W,PAGES,P1B,MENU:1603;", "FK01E,RESOURCE;"
	.byte 0
fk_modes:
	.asciz "FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;"
	.asciz "FK01C,02;", "FK01C,02,END;"
	.asciz "FK01W,KEYS,A,FUNC:00;", "FK01E,RESOURCE;"
	.asciz "FK01W,PAGES,P1B,MENU:1603;", "FK01E,RESOURCE;"
	.asciz "FK01A,MODEKEYS,DATAC,000;", "FK01A,MODEKEYS,DATAC,000,END;"
	.asciz "FK01Q,MODEKEYS,DATAC,TOOL:ABCDEFGHIJKLMNOPQR;", "FK01Q,MODEKEYS,DATAC,TOOL:ABCDEFGHIJKLMNOPQR,N;"
	.asciz "FK01Q,MODEKEYS,FMC,FUNC:42;", "FK01Q,MODEKEYS,FMC,FUNC:42,Y;"
	.asciz "FK01W,MODEKEYS,CWA,FUNC:09;", "FK01V,MODEKEYS,CWA,FUNC:09;"
	.asciz "FK01R,MODEKEYS,CWA;", "FK01V,MODEKEYS,CWA,FUNC:09;"
	.asciz "FK01W,MODEKEYS,CWA,FUNC:09;", "FK01V,MODEKEYS,CWA,FUNC:09;"
	.asciz "FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,FUNC:09;"
	.asciz "FK01W,MODEKEYS,SSBA,FUNC:09;", "FK01E,SAVE;"
	.byte 0
fk_transition:
	.asciz "FK01C,01;", "FK01E,BUSY;"
	.asciz "FK01A,MODEKEYS,CWA,001;", "FK01E,BUSY;"
	.asciz "FK01W,MODEKEYS,AAA,FUNC:43;", "FK01E,BUSY;"
	.asciz "FK01Q,MODEKEYS,FMA,FUNC:43;", "FK01E,BUSY;"
	.asciz "FK01R,MODEKEYS,SSBA;", "FK01E,BUSY;"
	.asciz "FK01W,MODEKEYS,SSBC,FUNC:1;", "FK01E,FORMAT;"
	.byte 0
fk_mode_busy:
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01E,BUSY;"
	.byte 0
fk_mode_invalid:
	.asciz "FK01R,MODEKEYS,SSBA;", "FK01E,SAVE;"
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01E,SAVE;"
	.byte 0
fk_mode_failed:
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01E,SAVE;"
	.asciz "FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:13;"
	.byte 0
fk_mode_live_invalidated:
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:13;", "FK01E,SAVE;"
	.asciz "FK01R,MODEKEYS,SSBB;", "FK01E,SAVE;"
	.byte 0
fk_mode_changed:
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01V,MODEKEYS,SSBB,FUNC:10;"
	.asciz "FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01V,MODEKEYS,SSBB,FUNC:10;"
	.byte 0
fk_paged:
	.asciz "FK01C,01;", "FK01C,01,PAGES,03F,02;"
	.asciz "FK01C,02;", "FK01C,02,END;"
	.asciz "FK01C,03;", "FK01E,CURSOR;"
	.asciz "FK01W,KEYS,B,FUNC:00;", "FK01E,RESOURCE;"
	.asciz "FK01Q,PAGES,P1A,FUNC:18;", "FK01Q,PAGES,P1A,FUNC:18,Y;"
	.asciz "FK01Q,PAGES,P1B,TOOL:PROFL;", "FK01Q,PAGES,P1B,TOOL:PROFL,N;"
	.asciz "FK01W,PAGES,P1B,TOOL:PROFL;", "FK01E,VALUE;"
	.asciz "FK01A,PAGES,P1A,000;", "FK01A,PAGES,P1A,000,END;"
	.asciz "FK01A,PAGES,P2B,001;", "FK01E,CURSOR;"
	.asciz "FK01W,PAGES,P1B,MENU:1603;", "FK01V,PAGES,P1B,MENU:1603;"
	.asciz "FK01W,PAGES,P2C,FUNC:42;", "FK01V,PAGES,P2C,FUNC:42;"
	.asciz "FK01R,PAGES,P2D;", "FK01E,SLOT;"
	.asciz "FK01R,PAGEX,P2A;", "FK01E,RESOURCE;"
	.byte 0
fk_dynamic:
	.asciz "FK01A,PAGES,P1A,000;", "FK01A,PAGES,P1A,000,PAGE:MODS,Y,001;"
	.asciz "FK01A,PAGES,P1B,001;", "FK01A,PAGES,P1B,001,TOOL:QTUNE,Y,002;"
	.asciz "FK01A,PAGES,P2B,002;", "FK01A,PAGES,P2B,002,TOOL:SWEEP,Y,003;"
	.asciz "FK01A,PAGES,P1B,003;", "FK01A,PAGES,P1B,003,TOOL:PROFL,N,004;"
	.asciz "FK01A,PAGES,P2C,004;", "FK01A,PAGES,P2C,004,TOOL:ABCDEFGHIJKLMNOPQR,Y,005;"
	.asciz "FK01A,PAGES,P2C,005;", "FK01A,PAGES,P2C,005,END;"
	.asciz "FK01A,PAGES,P2C,006;", "FK01E,CURSOR;"
	.asciz "FK01A,PAGES,P2C,100;", "FK01E,CURSOR;"
	.asciz "FK01A,PAGES,P2C,101;", "FK01E,CURSOR;"
	.asciz "FK01A,PAGES,P2C,999;", "FK01E,CURSOR;"
	.asciz "FK01A,PAGES,P2C,-01;", "FK01E,FORMAT;"
	.asciz "FK01A,PAGES,P2X,999;", "FK01E,SLOT;"
	.asciz "FK01A,FAV,A,000;", "FK01A,FAV,A,000,PAGE:MODS,Y,001;"
	.asciz "FK01A,FAV,A,001;", "FK01A,FAV,A,001,TOOL:QTUNE,Y,002;"
	.asciz "FK01A,FAV,A,002;", "FK01A,FAV,A,002,TOOL:SWEEP,Y,003;"
	.asciz "FK01A,FAV,A,003;", "FK01A,FAV,A,003,TOOL:PROFL,N,004;"
	.asciz "FK01A,FAV,A,004;", "FK01A,FAV,A,004,TOOL:PWR,Y,005;"
	.asciz "FK01A,FAV,A,005;", "FK01A,FAV,A,005,END;"
	.asciz "FK01Q,FAV,A,PAGE:MODS;", "FK01Q,FAV,A,PAGE:MODS,Y;"
	.asciz "FK01Q,FAV,A,TOOL:QTUNE;", "FK01Q,FAV,A,TOOL:QTUNE,Y;"
	.asciz "FK01Q,FAV,A,TOOL:PROFL;", "FK01Q,FAV,A,TOOL:PROFL,N;"
	.asciz "FK01W,FAV,A,TOOL:PROFL;", "FK01E,VALUE;"
	.asciz "FK01W,FAV,A,TOOL:QTUNE;", "FK01V,FAV,A,TOOL:QTUNE;"
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,TOOL:QTUNE;"
	.asciz "FK01W,FAV,A,PAGE:MODS;", "FK01V,FAV,A,PAGE:MODS;"
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,PAGE:MODS;"
	.asciz "FK01W,FAV,A,FUNC:10;", "FK01V,FAV,A,FUNC:10;"
	.asciz "FK01Q,PAGES,P1A,PAGE:MODS;", "FK01Q,PAGES,P1A,PAGE:MODS,Y;"
	.asciz "FK01Q,PAGES,P1B,TOOL:PROFL;", "FK01Q,PAGES,P1B,TOOL:PROFL,N;"
	.asciz "FK01Q,PAGES,P1B,TOOL:QTUN;", "FK01Q,PAGES,P1B,TOOL:QTUN,N;"
	.asciz "FK01Q,PAGES,P1B,TOOL:QTUNE1;", "FK01Q,PAGES,P1B,TOOL:QTUNE1,N;"
	.asciz "FK01Q,PAGES,P2B,TOOL:ABCDEFGHIJKLMNOPQR;", "FK01Q,PAGES,P2B,TOOL:ABCDEFGHIJKLMNOPQR,Y;"
	.asciz "FK01W,PAGES,P1B,PAGE:QTUNE;", "FK01E,VALUE;"
	.asciz "FK01W,PAGES,P1B,TOOL:MODS;", "FK01E,VALUE;"
	.asciz "FK01W,PAGES,P1B,TOOL:PROFL;", "FK01E,VALUE;"
	.asciz "FK01W,PAGES,P2A,PAGE:MODS;", "FK01V,PAGES,P2A,PAGE:MODS;"
	.asciz "FK01W,PAGES,P2B,TOOL:QTUNE;", "FK01V,PAGES,P2B,TOOL:QTUNE;"
	.asciz "FK01W,PAGES,P2C,TOOL:SWEEP;", "FK01V,PAGES,P2C,TOOL:SWEEP;"
	.byte 0
fk_plain:
	.asciz "FK01C,00;", "FK01C,00,FAV,007,01;"
	.asciz "FK01C,01;", "FK01C,01,KEYS,007,02;"
	.asciz "FK01C,02;", "FK01C,02,END;"
	.asciz "FK01C,03;", "FK01E,CURSOR;"
	.asciz "FK01A,KEYS,A,000;", "FK01A,KEYS,A,000,END;"
	.asciz "FK01A,KEYS,C,001;", "FK01E,CURSOR;"
	.asciz "FK01Q,KEYS,B,FUNC:00;", "FK01Q,KEYS,B,FUNC:00,Y;"
	.asciz "FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:13;"
	.asciz "FK01W,KEYS,B,FUNC:00;", "FK01V,KEYS,B,FUNC:00;"
	.asciz "FK01W,KEYS,B,FUNC:00;", "FK01V,KEYS,B,FUNC:00;"
	.asciz "FK01W,KEYS,A,FUNC:18;", "FK01V,KEYS,A,FUNC:18;"
	.asciz "FK01W,KEYS,C,FUNC:42;", "FK01V,KEYS,C,FUNC:42;"
	.asciz "FK01W,KEYS,C,FUNC:43;", "FK01E,VALUE;"
	.asciz "FK01W,KEYS,A,MENU:1603;", "FK01E,VALUE;"
	.asciz "FK01W,KEYS,P1A,FUNC:10;", "FK01E,SLOT;"
	.asciz "FK01R,K,A;", "FK01E,RESOURCE;"
	.asciz "FK01R,FAVX,A;", "FK01E,RESOURCE;"
	.asciz "FK01W,KEYS,A,FUNC:10X;", "FK01E,FORMAT;"
	.asciz "FK01Q,KEYS,B,TOOL:QTUNE;", "FK01Q,KEYS,B,TOOL:QTUNE,N;"
	.asciz "FK01R,FAV,B;", "FK01V,FAV,B,MENU:1603;"
	.byte 0
fk_missing_multi:
	.asciz "FK01C,02;", "FK01C,02,END;"
	.asciz "FK01W,MULTI,NORMAL,FUNC:10;", "FK01E,RESOURCE;"
	.asciz "FK01A,MULTI,BAD,001;", "FK01E,RESOURCE;"
	.byte 0
fk_multi:
	.asciz "FK01C,01;", "FK01C,01,KEYS,007,02;"
	.asciz "FK01C,02;", "FK01C,02,MULTI,002,03;"
	.asciz "FK01C,03;", "FK01C,03,END;"
	.asciz "FK01C,04;", "FK01E,CURSOR;"
	.asciz "FK01A,MULTI,NORMAL,000;", "FK01E,SLOT;"
	.asciz "FK01A,MULTI,SHIFT,000;", "FK01A,MULTI,SHIFT,000,END;"
	.asciz "FK01A,MULTI,SHIFT,001;", "FK01E,CURSOR;"
	.asciz "FK01Q,MULTI,SHIFT,TOOL:PWR;", "FK01Q,MULTI,SHIFT,TOOL:PWR,N;"
	.asciz "FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01E,VALUE;"
	.asciz "FK01Q,MULTI,SHIFT,TOOL:ABCDEFGHIJKLMNOPQR;", "FK01Q,MULTI,SHIFT,TOOL:ABCDEFGHIJKLMNOPQR,N;"
	.asciz "FK01Q,MULTI,SHIFT,FUNC:10;", "FK01Q,MULTI,SHIFT,FUNC:10,Y;"
	.asciz "FK01W,MULTI,SHIFT,FUNC:04;", "FK01E,VALUE;"
	.asciz "FK01W,MULTI,SHIFT,MENU:1701;", "FK01E,VALUE;"
	.asciz "FK01W,MULTI,SHIFT,MENU:1601;", "FK01V,MULTI,SHIFT,MENU:1601;"
	.asciz "FK01R,MULTI,NORMAL;", "FK01E,SLOT;"
	.asciz "FK01W,MULTI,NORMAL,FUNC:10;", "FK01E,SLOT;"
	.asciz "FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:10;"
	.asciz "FK01W,MULTI,SHIFT,FUNC:03;", "FK01E,SAVE;"
	.asciz "FK01W,MULTI,SHIFT,FUNC:10;", "FK01E,BUSY;"
	.asciz "FK01W,MULTI,SHIFTT,FUNC:43;", "FK01E,SLOT;"
	.asciz "FK01R,MULTX,SHIFT;", "FK01E,RESOURCE;"
	.byte 0
fk_multi_only:
	.asciz "FK01C,01;", "FK01C,01,MULTI,002,02;"
	.asciz "FK01C,02;", "FK01C,02,END;"
	.asciz "FK01C,03;", "FK01E,CURSOR;"
	.byte 0
fk_multi_pwr:
	.asciz "FK01A,MULTI,SHIFT,000;", "FK01A,MULTI,SHIFT,000,TOOL:PWR,Y,001;"
	.asciz "FK01A,MULTI,SHIFT,001;", "FK01A,MULTI,SHIFT,001,END;"
	.asciz "FK01A,MULTI,SHIFT,002;", "FK01E,CURSOR;"
	.asciz "FK01Q,MULTI,SHIFT,TOOL:PWR;", "FK01Q,MULTI,SHIFT,TOOL:PWR,Y;"
	.asciz "FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;"
	.asciz "FK01W,FAV,B,TOOL:PWR;", "FK01V,FAV,B,TOOL:PWR;"
	.asciz "FK01R,FAV,B;", "FK01V,FAV,B,TOOL:PWR;"
	.asciz "FK01W,FAV,B,MENU:1603;", "FK01V,FAV,B,MENU:1603;"
	.byte 0
fk_multi_mods:
	.asciz "FK01A,MULTI,SHIFT,000;", "FK01A,MULTI,SHIFT,000,PAGE:MODS,Y,001;"
	.asciz "FK01A,MULTI,SHIFT,001;", "FK01A,MULTI,SHIFT,001,TOOL:QTUNE,Y,002;"
	.asciz "FK01A,MULTI,SHIFT,002;", "FK01A,MULTI,SHIFT,002,TOOL:SWEEP,Y,003;"
	.asciz "FK01A,MULTI,SHIFT,003;", "FK01A,MULTI,SHIFT,003,TOOL:PROFL,N,004;"
	.asciz "FK01A,MULTI,SHIFT,004;", "FK01A,MULTI,SHIFT,004,TOOL:PWR,Y,005;"
	.asciz "FK01A,MULTI,SHIFT,005;", "FK01A,MULTI,SHIFT,005,END;"
	.asciz "FK01Q,MULTI,SHIFT,TOOL:QTUNE;", "FK01Q,MULTI,SHIFT,TOOL:QTUNE,Y;"
	.asciz "FK01Q,MULTI,SHIFT,TOOL:PROFL;", "FK01Q,MULTI,SHIFT,TOOL:PROFL,N;"
	.asciz "FK01W,MULTI,SHIFT,TOOL:PROFL;", "FK01E,VALUE;"
	.asciz "FK01W,MULTI,SHIFT,TOOL:QTUNE;", "FK01V,MULTI,SHIFT,TOOL:QTUNE;"
	.asciz "FK01W,MULTI,SHIFT,PAGE:MODS;", "FK01V,MULTI,SHIFT,PAGE:MODS;"
	.byte 0
fk_plain_invalid:
	.asciz "FK01R,KEYS,A;", "FK01E,SAVE;"
	.asciz "FK01W,KEYS,A,FUNC:10;", "FK01E,SAVE;"
	.byte 0
fk_plain_busy:
	.asciz "FK01W,KEYS,C,FUNC:10;", "FK01E,BUSY;"
	.byte 0
fk_plain_failed:
	.asciz "FK01W,KEYS,C,FUNC:10;", "FK01E,SAVE;"
	.asciz "FK01R,KEYS,C;", "FK01V,KEYS,C,FUNC:42;"
	.byte 0
fk_busy:
	.asciz "FK01W,FAV,A,FUNC:00;", "FK01E,BUSY;"
	.byte 0
fk_failed:
	.asciz "FK01W,FAV,A,FUNC:00;", "FK01E,SAVE;"
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,FUNC:10;"
	.byte 0
fk_atas_idle:
	.asciz "FK01C,00;", "FK01C,00,FAV,007,01;"
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,FUNC:10;"
	.byte 0
fk_default_fav:
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,FUNC:15;"
	.asciz "FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;"
	.asciz "FK01R,FAV,C;", "FK01V,FAV,C,FUNC:10;"
	.byte 0

	.text
	.align 2
	.global cat_send_reply
cat_send_reply:                     ; R0L is the stock send length
	rts

tx_call:
	cmp.b #0, r0l                 ; status only, never start or cancel
	bne .Lbad_operation
	mov.b @pending_owner:24, r0l
	cmp.b r0h, r0l
	beq .Lpending
	sub.b r0l, r0l
	rts
.Lpending:
	mov.b #3, r0l
	rts
.Lbad_operation:
	bset #0, @bad_operation:24
	rts

; mode_fault bits: 0 class drift, 1 short read, 2 short verification,
; 3 dropped sibling, 4 live B invalidated during save. Model stock
; clobbers even on a failed transfer.
.Lseed_read:
	cmp.w #1, r2
	bne .Lstub_bad_fram:16
	mov.b @mode_fram:24, r0l
	mov.b r0l, @er3
	bra .Lread_clobber:16
.Lmode_read:
	btst #0, @mode_fault:24
	beq .Lmode_address
	bset #1, @operating_mode:24
.Lmode_address:
	bsr .Ltriple:16
	mov.b @er1+, r0l
	mov.b r0l, @er3+
	mov.b @er1+, r0l
	mov.b r0l, @er3+
	btst #1, @mode_fault:24
	bne .Lread_clobber:16
	mov.b @er1, r0l
	mov.b r0l, @er3
	bra .Lread_clobber:16
.Lmode_write:
	bsr .Ltriple
	mov.b @mode_saves:24, r0l
	inc.b r0l
	mov.b r0l, @mode_saves:24
	btst #0, @drop_write:24
	bne .Ldrop:16
	btst #2, @mode_fault:24
	beq .Lwrite_triple
	bset #1, @mode_fault:24
.Lwrite_triple:
	mov.b @er3+, r0l
	btst #3, @mode_fault:24
	bne .Lskip_first
	mov.b r0l, @er1
.Lskip_first:
	adds #1, er1
	mov.b @er3+, r0l
	mov.b r0l, @er1+
	mov.b @er3+, r0l
	mov.b r0l, @er1
	btst #4, @mode_fault:24
	beq .Ldrop:16
	mov.b #0xfe, r0l
	mov.b r0l, @soft_key_assignments+1:24
	bra .Ldrop:16
.Ltriple:
	sub.w #0x5602, r1
	cmp.w #9, r1
	bls .Laddress
	mov.b #99, r0l
	mov.b r0l, @mode_saves:24
	sub.w r1, r1
.Laddress:
	extu.l er1
	add.l #mode_fram+2, er1
	rts

.Lkeys_read:
	mov.w @keys_fram:24, r0
	cmp.w #0x16e, r1
	beq .Lkeys_copy
	cmp.w #0x170, r1
	bne .Lstub_bad_fram:16
	mov.w @keys_fram+2:24, r0
.Lkeys_copy:
	mov.w r0, @er3
	bra .Lread_clobber:16

	.global fram_save_setting_16e, fram_save_setting_170
fram_save_setting_16e:
	mov.l #soft_key_assignments, er1
	mov.l #keys_fram, er2
	bra .Lkeys_save
fram_save_setting_170:
	mov.l #soft_key_assignments+2, er1
	mov.l #keys_fram+2, er2
.Lkeys_save:
	mov.b @keys_saves:24, r0l
	inc.b r0l
	mov.b r0l, @keys_saves:24
	btst #0, @drop_write:24
	bne .Lread_clobber:16
	mov.w @er1, r0
	mov.w r0, @er2
	bra .Lread_clobber:16

mode_task:
	rts

; Check the parser passed absolute slots and tagged values. Storage and
; faults exercise the real owner in softkey-pages/test_sim.s.
fk_pages_binding:
	cmp.w #0x8601, r1
	beq .Lpage_ok
	cmp.w #0xea05, r1
	beq .Lpage_ok
	cmp.w #0x8404, r1             ; hybrid MODEKEYS CWB MENU:1601
	beq .Lpage_ok
	cmp.w #0xea0e, r1             ; hybrid PAGES P2C FUNC:42
	beq .Lpage_ok
	cmp.w #0xff06, r1             ; hybrid MODEKEYS DATAA read -> FUNC:00
	beq .Lpage_read_data
	mov.b #0xff, r0l
	rts
.Lpage_read_data:
	mov.b #0xc0, r0l
	rts
.Lpage_ok:
	mov.b r1h, r0l
	rts

fk_pages_menubus_binding:
	; r1l = abs_slot (0..14), r1h = slot_k (0..95) -> return (r0l=0xf0, r0h=slot_k)
	cmp.b #15, r1l
	bhs .Lpmb_err
	cmp.b #96, r1h
	bhs .Lpmb_err
	mov.b r1h, r0h
	mov.b #0xf0, r0l
	rts
.Lpmb_err:
	mov.b #0xff, r0l
	rts

fk_hybrid_stable:
	mov.b @hybrid_stable_flag:24, r0l
	rts

; Exercise the parser ABI here; shift-multi/test_sim.s runs the real owner.
	.global fk_multi_valid, fk_multi_owner
fk_multi_valid:
	mov.l #0xdead0001, er1
	cmp.b #0xc3, r0l
	beq .Lvalid_dial
	cmp.b #0x84, r0l
	beq .Lvalid_dial
	cmp.b #0xca, r0l
	beq .Lvalid_dial
	cmp.b #0xf0, r0l
	bne .Lchk_pwr_dial
	mov.b @multi_allow_mb:24, r0l
	beq .Ldeny_dial
	cmp.b #95, r0h                ; reject READ_ONLY slot 95 on MULTI,SHIFT
	beq .Ldeny_dial
	bra .Lvalid_dial
.Lchk_pwr_dial:
	cmp.b #0xa5, r0l
	bne .Lchk_mods_dial
	mov.b @multi_allow_pwr:24, r0l
	bne .Lvalid_dial
	bra .Ldeny_dial
.Lchk_mods_dial:
	cmp.b #0xa0, r0l
	blo .Ldeny_dial
	cmp.b #0xbf, r0l
	bhi .Ldeny_dial
	mov.b @multi_allow_mods:24, r0l
	bne .Lvalid_dial
.Ldeny_dial:
	sub.b r0l, r0l
	rts
.Lvalid_dial:
	mov.b #1, r0l
	rts
fk_multi_owner:
	mov.b #0xca, r0l
	cmp.w #0xff21, r1
	beq .Lreturn_dial
	cmp.b #0xf0, r1h
	bne .Lmulti_stock_owner
	mov.b r1l, r0h                ; return (r0l=0xf0, r0h=slot_k)
	mov.b #0xf0, r0l
	rts
.Lmulti_stock_owner:
	mov.b #0x84, r0l
	cmp.w #0x8421, r1
	beq .Lreturn_dial
	mov.b #0xa5, r0l
	cmp.w #0xa521, r1
	beq .Lreturn_dial
	mov.b #0xa1, r0l
	cmp.w #0xa121, r1
	beq .Lreturn_dial
	mov.b #0xa0, r0l
	cmp.w #0xa021, r1
	beq .Lreturn_dial
	mov.b #0xfe, r0l
	cmp.w #0xca21, r1
	beq .Lreturn_dial
	mov.b #0xff, r0l
.Lreturn_dial:
	rts

test_fk:
	mov.l #0xffffffff, er0
	mov.l er0, @fp_marker:24
	mov.l #0x5e000000+mode_task, er0
	mov.l er0, @mode_task_call:24
	mov.b #0xff, r0l
	mov.b r0l, @io_port2:24
	mov.b #18, r6l                 ; return failing case number
	; Uninitialized FRAM reports default FAV bindings (DNR/IPO/WDH) with 0 writes.
	mov.l #fk_default_fav, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	mov.b @fram_write_calls:24, r0l
	bne .Lfk_bad:16
	; Seed prior saved FAV (04-01 / 16-01 / 11-07) for the pinned v1 conformance fixture.
	mov.l #0x460c8462, er0
	mov.l er0, @sim_fram:24
	sub.w r0, r0
	mov.w r0, @fav_ram_magic:24
	mov.l #fk_pairs, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	mov.b @fram_write_calls:24, r0l
	cmp.b #3, r0l
	bne .Lfk_bad:16
	mov.l @sim_fram:24, er0
	cmp.l #0x46ca86e4, er0
	bne .Lfk_bad:16
	; Simulate the sequencer leaving idle during the initial SPI read.
	sub.w r0, r0
	mov.w r0, @fav_ram_magic:24
	bset #0, @busy_during_load:24
	mov.l #fk_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bclr #0, @busy_during_load:24
	bclr #0, @tx_rx_seq_state:24
	mov.b @fram_write_calls:24, r0l
	cmp.b #3, r0l
	bne .Lfk_bad:16
	; No other busy flags set: each individual bit must block a write.
	.macro reject_busy addr, bit
	bset #\bit, @\addr:24
	mov.l #fk_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bclr #\bit, @\addr:24
	.endm
	reject_busy cw_mem_play_rec_flags, 5
	reject_busy cw_mem_play_rec_flags, 6
	reject_busy dvs_status_flags, 6
	reject_busy dvs_status_flags, 7
	reject_busy cw_spot_flags, 2
	reject_busy atas_active_and_tx_flags, 4
	reject_busy atas_active_and_tx_flags, 5
	reject_busy atas_active_and_tx_flags, 7
	; Bit 6 is Menu 16-15 = ATAS selected while idle; must not block FK.
	bset #6, @atas_active_and_tx_flags:24
	mov.l #fk_atas_idle, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bclr #6, @atas_active_and_tx_flags:24
	; Pending mod request, before the next sequencer poll.
	mov.l #0x54015301, er0
	mov.l er0, @tx_abi:24
	bset #0, @pending_owner:24
	mov.l #fk_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad
	bclr #0, @pending_owner:24
	bset #1, @pending_owner:24
	mov.l #fk_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad
	bclr #1, @pending_owner:24
	bclr #7, @io_port2:24
	mov.l #fk_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad
	bset #7, @io_port2:24
	bset #0, @drop_write:24
	mov.l #fk_failed, er4
	bsr .Lcases:16
	bne .Lfk_bad
	bclr #0, @drop_write:24
	mov.b @bad_operation:24, r0l
	bne .Lfk_bad
	bra .Ltest_keys
.Lfk_bad:
	mov.b r6l, r0l
	rts

.Ltest_keys:
	; Legacy pages, wrong owner, unknown ABI and a redirected mode task
	; must suppress BOTH layouts. Only the exact owner can expose PAGES.
	mov.l #0x40d88, er0
	mov.l er0, @key_bus_f_clar:24
	.macro no_layout
	mov.l #fk_owned, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	.endm
	no_layout
	mov.l #0x464b5031, er0
	mov.l er0, @fk_pages_marker:24
	no_layout
	mov.l @key_bus_f_clar:24, er0
	mov.l er0, @page_owner:24
	bset #1, @fk_pages_marker+3:24
	no_layout
	bclr #1, @fk_pages_marker+3:24
	bset #0, @mode_task_call:24
	no_layout
	bclr #0, @mode_task_call:24
	.macro page_cases table
	mov.l #\table, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	.endm
	mov.l #0x46504131, er0        ; "FPA1"
	mov.l er0, @fp_marker:24
	page_cases fk_paged           ; FKP1 without FKA1
	mov.l #0x464b4131, er0
	mov.l er0, @fk_actions_marker:24
	page_cases fk_paged           ; wrong FKA1 owner
	mov.l @page_owner:24, er0
	mov.l er0, @action_owner:24
	bset #1, @fk_actions_marker+3:24
	page_cases fk_paged           ; incompatible extension
	bclr #1, @fk_actions_marker+3:24
	bset #0, @fp_count:24        ; stale count, despite a compatible marker
	page_cases fk_paged
	bclr #0, @fp_count:24
	page_cases fk_dynamic
	mov.l #0xffffffff, er0
	mov.l er0, @fp_marker:24
	mov.b @bad_operation:24, r0l
	bne .Lfk_bad:16
	mov.l #0xffffffff, er0
	mov.l er0, @mode_task_call:24
	no_layout
	mov.l #0xffffffff, er0
	mov.l er0, @fk_pages_marker:24
	mov.l er0, @key_bus_f_clar:24
	mov.l er0, @mode_task_call:24
	mov.l #fk_owned, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	mov.l #0x5e000000+mode_task, er0
	mov.l er0, @mode_task_call:24
	mov.l #0x090d0803, er0
	mov.l er0, @soft_key_assignments:24
	mov.l er0, @keys_fram:24
	mov.l #fk_plain, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bset #0, @busy_during_load:24
	mov.l #fk_plain_busy, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bclr #0, @busy_during_load:24
	bclr #0, @tx_rx_seq_state:24
	; Stale neighbor: no save. Dropped write: no phantom live binding.
	bclr #0, @keys_fram+3:24
	mov.l #fk_plain_failed, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bset #0, @keys_fram+3:24
	bset #0, @drop_write:24
	mov.l #fk_plain_failed, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	bclr #0, @drop_write:24
	mov.b @keys_saves:24, r0l
	cmp.b #4, r0l
	bne .Lfk_bad:16
	mov.l @keys_fram:24, er0
	cmp.l #0x12002a03, er0
	bne .Lfk_bad:16
	mov.l @soft_key_assignments:24, er1
	cmp.l er1, er0
	bne .Lfk_bad:16
	mov.b #0xff, r0l
	mov.b r0l, @soft_key_assignments:24
	mov.l #fk_plain_invalid, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #0xff, r0l
	bne .Lfk_bad:16

	; A redirect to the exact cave without its code must still fail.
	mov.l #0x5e000000+modekeys_cave, er0
	mov.l er0, @mode_task_call:24
	mov.w #0xa55a, r0
	mov.w r0, @modekeys_magic:24
	mov.b #0x4d, r0l
	mov.b r0l, @mode_fram:24
	mov.l #0x090d0803, er0
	mov.l er0, @soft_key_assignments:24
	no_layout
	; Synthetic CRC fixture, not executable code. RadioSim runs the owner.
	; Leave byte +320 erased (0xFF) as in flash for modekeys 1.0.
	mov.b #0xff, r0l
	mov.b r0l, @modekeys_cave+320:24
	mov.l #0x008035c1, er0
	mov.l er0, @modekeys_cave+316:24
	bset #0, @modekeys_cave+121:24
	no_layout
	bclr #0, @modekeys_cave+121:24
	bclr #0, @key_bus_f_clar:24
	no_layout
	bset #0, @key_bus_f_clar:24
	.macro run_cases name
	mov.l #\name, er4
	bsr .Lcases:16
	bne .Lfk_bad:16
	.endm
	bclr #0, @modekeys_magic:24
	run_cases fk_transition
	bset #0, @modekeys_magic:24
	bset #1, @operating_mode:24
	run_cases fk_transition
	bclr #1, @operating_mode:24
	mov.b #0xfe, r0l
	mov.b r0l, @soft_key_assignments:24
	run_cases fk_mode_invalid
	mov.b #9, r0l
	mov.b r0l, @soft_key_assignments:24
	run_cases fk_modes
	bset #0, @busy_during_load:24
	run_cases fk_mode_busy
	bclr #0, @busy_during_load:24
	bclr #0, @tx_rx_seq_state:24
	bset #0, @mode_fault:24
	run_cases fk_mode_busy
	bclr #0, @mode_fault:24
	bclr #1, @operating_mode:24
	bset #1, @mode_fault:24
	run_cases fk_mode_failed
	bclr #1, @mode_fault:24
	mov.b @mode_saves:24, r0l
	cmp.b #1, r0l
	bne .Lfk_bad:16
	bset #0, @drop_write:24
	run_cases fk_mode_failed
	bclr #0, @drop_write:24
	bset #3, @mode_fault:24
	run_cases fk_mode_failed
	bclr #3, @mode_fault:24
	bset #2, @mode_fault:24
	run_cases fk_mode_failed
	bclr #2, @mode_fault:24
	bclr #1, @mode_fault:24
	run_cases fk_mode_changed
	mov.b @mode_saves:24, r0l
	cmp.b #5, r0l
	bne .Lfk_bad:16
	mov.l @soft_key_assignments:24, er0
	cmp.l #0x090a0803, er0
	bne .Lfk_bad:16
	mov.l @mode_fram+2:24, er0
	cmp.l #0x090a0809, er0
	bne .Lfk_bad:16
	; Verification succeeds in FRAM, but an invalid live target must
	; abort publication rather than replace the bad byte and report OK.
	bset #4, @mode_fault:24
	run_cases fk_mode_live_invalidated
	bclr #4, @mode_fault:24
	mov.l @soft_key_assignments:24, er0
	cmp.l #0x09fe0803, er0
	bne .Lfk_bad:16
	mov.l @mode_fram+2:24, er0
	cmp.l #0x090d0809, er0
	bne .Lfk_bad:16
	mov.b @keys_saves:24, r0l
	cmp.b #4, r0l
	bne .Lfk_bad:16
	; Verify modekeys 1.0 did not touch modekeys_shadow.
	mov.b @modekeys_shadow+1:24, r0l
	bne .Lfk_bad:16
	; Synthetic CRC fixture for modekeys 1.1 (436 B, CRC-32 0xAA4A49AD).
	sub.l er0, er0
	mov.l er0, @modekeys_cave+316:24
	mov.b #0x01, r0l
	mov.b r0l, @modekeys_cave+320:24
	mov.l #0x35cd5052, er0
	mov.l er0, @modekeys_cave+432:24
	bset #0, @modekeys_cave+400:24
	no_layout
	bclr #0, @modekeys_cave+400:24
	mov.l #0x090d0803, er0
	mov.l er0, @soft_key_assignments:24
	mov.l #0x090d0809, er0
	mov.l er0, @mode_fram+2:24
	mov.b #9, r0l
	mov.b r0l, @modekeys_shadow:24
	mov.b #13, r0l
	mov.b r0l, @modekeys_shadow+1:24
	mov.b #8, r0l
	mov.b r0l, @modekeys_shadow+2:24
	run_cases fk_mode_changed
	mov.l @soft_key_assignments:24, er0
	cmp.l #0x090a0803, er0
	bne .Lfk_bad:16
	mov.b @modekeys_shadow+1:24, r0l
	cmp.b #10, r0l
	bne .Lfk_bad:16
	mov.l #0x5e000000+mode_task, er0
	mov.l er0, @mode_task_call:24
	mov.l #0x41280, er0
	mov.l er0, @multi_chord:24
	mov.l er0, @key_bus_f_multi:24
	mov.l #0x41400, er0
	mov.l er0, @multi_turn:24
	mov.l #0x5e041400, er0
	mov.l er0, @multi_turn_call:24
	run_cases fk_missing_multi
	mov.l #0x464b4d32, er0
	mov.l er0, @fk_multi_marker:24
	.macro mismatch address
	bnot #0, @\address:24
	run_cases fk_missing_multi
	bnot #0, @\address:24
	.endm
	mismatch fk_multi_marker+3
	mismatch key_bus_f_multi
	mismatch multi_turn_call
	run_cases fk_multi
	bset #0, @multi_allow_pwr:24
	run_cases fk_multi_pwr
	mov.l #0x46504131, er0
	mov.l er0, @fp_marker:24
	bset #0, @multi_allow_mods:24
	run_cases fk_multi_mods
	bclr #0, @multi_allow_mods:24
	bclr #0, @multi_allow_pwr:24
	bclr #0, @key_bus_f_clar:24
	run_cases fk_multi_only
	; Hybrid FKH1: MODEKEYS (0..11) + PAGES P2 (12..14), with and without MULTI.
	mov.l #0x46e00, er0
	mov.l er0, @page_mode_owner:24
	or.l #0x5e000000, er0
	mov.l er0, @mode_task_call:24
	mov.l #0x46e40, er0
	mov.l er0, @page_owner:24
	mov.l er0, @key_bus_f_clar:24
	mov.l er0, @action_owner:24
	mov.l #0x464b4831, er0        ; FKH1
	mov.l er0, @fk_pages_marker:24
	mov.l #0x464b4131, er0        ; FKA1
	mov.l er0, @fk_actions_marker:24
	; Transition pending -> BUSY even for SLOT/RESOURCE/C.
	sub.b r0l, r0l
	mov.b r0l, @hybrid_stable_flag:24
	run_cases fk_hybrid_busy
	mov.b #1, r0l
	mov.b r0l, @hybrid_stable_flag:24
	; With MULTI installed: C goes 00->01(MODEKEYS)->02(PAGES)->03(MULTI)->04(END).
	run_cases fk_hybrid_multi
	; Without MULTI: C goes 00->01(MODEKEYS)->02(PAGES)->03(END).
	mov.l #0xffffffff, er0
	mov.l er0, @fk_multi_marker:24
	run_cases fk_hybrid

	; --- Menu Bus (19-xx) FK v1 coverage ---
	; 1. Absent MBH1: MENU:1902 rejected on FAV, hybrid PAGES/MODEKEYS, and MULTI.
	mov.l #0x464b4d32, er0        ; restore FKM2
	mov.l er0, @fk_multi_marker:24
	mov.l #0xffffffff, er0
	mov.l er0, @menu_bus_abi:24
	mov.l er0, @menu_bus_helper_abi:24
	mov.l er0, @fk_pages_menubus_marker:24
	mov.b #1, r0l
	mov.b r0l, @sim_mb_slot7_installed:24
	mov.b r0l, @multi_allow_mb:24
	run_cases fk_mb_absent

	; 2. Enable MBH1 (slots 1=19-02, 7=19-08, 95=19-96 RO), FKH1 WITHOUT FKB1:
	;    FAV and MULTI accept installed 19-xx (MULTI rejects RO 19-96); PAGES/MODEKEYS reject without FKB1.
	mov.l #0x4d424231, er0        ; "MBB1"
	mov.l er0, @menu_bus_abi:24
	mov.l #0x4d424831, er0        ; "MBH1"
	mov.l er0, @menu_bus_helper_abi:24
	mov.l #0x460c8462, er0
	mov.l er0, @sim_fram:24
	mov.l #0xffffffff, er0
	mov.l er0, @sim_fram_mb:24
	sub.w r0, r0
	mov.w r0, @fav_ram_magic:24
	sub.b r0l, r0l
	mov.b r0l, @fram_write_calls:24
	mov.b r0l, @sim_fram_mb_write_calls:24
	run_cases fk_mb_no_fkb1
	; Confirm repeat W on FAV A MENU:1908 performed exactly 1 primary + 1 sidecar write (zero-write no-op).
	mov.b @fram_write_calls:24, r0l
	cmp.b #2, r0l                 ; 1 write for 1908 + 1 write for 1996
	bne .Lfk_bad:16
	mov.b @sim_fram_mb_write_calls:24, r0l
	cmp.b #2, r0l
	bne .Lfk_bad:16

	; 3. Enable FKB1: hybrid PAGES & MODEKEYS accept installed MENU:19XX.
	mov.l #0x464b4231, er0        ; "FKB1"
	mov.l er0, @fk_pages_menubus_marker:24
	run_cases fk_mb_with_fkb1

	; 4. Uninstall slot 7 (19-08): FAV R still reports MENU:1908, Q returns N, W returns E,VALUE.
	sub.b r0l, r0l
	mov.b r0l, @sim_mb_slot7_installed:24
	run_cases fk_mb_uninstalled

	; 5. Dropped FRAM write on FAV MENU:1902 returns E,SAVE and invalidates cache.
	bset #0, @drop_write:24
	run_cases fk_mb_save_err
	bclr #0, @drop_write:24
	sub.b r0l, r0l
	mov.b r0l, @multi_allow_mb:24
	sub.b r0l, r0l
	rts

.Lcases:
	mov.b @er4, r0l
	beq .Lreturn_case
	mov.l #cat_cmd_buffer, er1
	mov.b #-2, r0l
.Lstage:
	mov.b @er4+, r0h
	cmp.b #';', r0h
	beq .Lcall
	mov.b r0h, @er1+
	inc.b r0l
	bra .Lstage
.Lcall:
	adds #1, er4
	mov.b r0l, @cat_cmd_param_len:24
	mov.l er7, er5
	mov.l #0x01234567, er1
	mov.l er1, @(-52:16,er7)      ; 48 bytes, with stubbed stock calls
	jsr @_fav_fk
	mov.l @(-52:16,er7), er1
	cmp.l #0x01234567, er1
	bne .Lreturn_case
	cmp.b #56, r0l
	bhi .Lreturn_case
	cmp.l er7, er5
	bne .Lreturn_case
	mov.l #cat_cmd_buffer, er1
.Lcompare:
	mov.b @er4+, r0h
	beq .Llength
	mov.b @er1+, r2l
	cmp.b r0h, r2l
	bne .Lreturn_case
	dec.b r0l
	bra .Lcompare
.Llength:
	mov.b r0l, r0l
	bne .Lreturn_case
	inc.b r6l
	bra .Lcases
.Lreturn_case:
	rts

; Exercise real FKA1 matching, formatting and stack use, including a
; synthetic maximum-length ID. The page harness checks the actual saves.
	.include "patches/softkey-pages/fk-actions.s"
	.data
	.align 4
	.global fp_marker, fp_tools, fp_tools_ext, fp_count
	.global fp_descriptors, fp_descriptors_ext, fp_action
fp_marker: .ascii "FPA1"
fp_tools: .long -1, 0x41000, 0x42000, 0x43000, -1, 0x44000
fp_tools_ext: .long -1, -1, -1, -1, -1, -1
fp_count: .byte 4
fp_descriptors:
	.space 8
	.byte 0xa3, 0, 5
	.ascii "PROFL"
	.byte 0xfe, 1, 1
	.ascii "X    "
	.byte 0xa2, 1, 5
	.ascii "SWEEP"
	.space 8
	.byte 0xa1, 1, 3
	.ascii "NEW  "
	.byte 0xa0, 1, 4
	.ascii "MODS "
fp_descriptors_ext:
	.space 48
fk_identities:
	.byte 0xa0
page_suffix: .asciz ",PAGE:MODS;"
	.byte 0xa1
quick_suffix: .asciz ",TOOL:QTUNE;"
	.byte 0xa2
sweep_suffix: .asciz ",TOOL:SWEEP;"
	.byte 0xa3
	.asciz ",TOOL:PROFL;"
	.byte 0xfe
	.asciz ",TOOL:ABCDEFGHIJKLMNOPQR;"
	.byte 0
	.text
	.align 2
fp_action:
	cmp.b #0, r0h
	beq .Lfp_do_resolve:8
	cmp.b #1, r0h
	bne .Lbad_operation:16
	mov.b @sim_allow_fp_recall:24, r3l
	beq .Lbad_operation:16
	mov.b r0l, @fp_last_recall_code:24
	mov.b @fp_recall_calls:24, r3l
	inc.b r3l
	mov.b r3l, @fp_recall_calls:24
.Lfp_do_resolve:
	mov.l #fp_descriptors, er1
.Lresolve:
	mov.b @er1, r3l
	cmp.b r0l, r3l
	beq .Lresolved
	add.l #8, er1
	cmp.l #fp_descriptors_ext+48, er1
	blo .Lresolve
	bra .Lbad_operation:16
.Lresolved:
	adds #2, er1
	rts
fk_save_action:
	mov.b #0xa0, r0l
	mov.l #page_suffix, er2
	cmp.w #0xa003, r1
	beq .Lsaved_action
	cmp.w #0xa000, r1             ; hybrid MODEKEYS SSBA PAGE:MODS
	beq .Lsaved_action
	mov.l #quick_suffix, er2
	cmp.w #0xa104, r1
	beq .Lsaved_action
	cmp.w #0xa10c, r1             ; hybrid PAGES P2A TOOL:QTUNE
	beq .Lsaved_action
	mov.l #sweep_suffix, er2
	cmp.w #0xa205, r1
	beq .Lsaved_action
	mov.b #0xff, r0l
.Lsaved_action:
	rts

	.section .rodata
fk_hybrid_busy:
	.asciz "FK01C,01;", "FK01E,BUSY;"
	.asciz "FK01R,MODEKEYS,SSBA;", "FK01E,BUSY;"
	.asciz "FK01R,PAGES,P1A;", "FK01E,BUSY;"
	.byte 0
fk_hybrid_multi:
	.asciz "FK01C,00;", "FK01C,00,FAV,007,01;"
	.asciz "FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;"
	.asciz "FK01C,02;", "FK01C,02,PAGES,038,03;"
	.asciz "FK01C,03;", "FK01C,03,MULTI,002,04;"
	.asciz "FK01C,04;", "FK01C,04,END;"
	.asciz "FK01C,05;", "FK01E,CURSOR;"
	.byte 0
fk_hybrid:
	.asciz "FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;"
	.asciz "FK01C,02;", "FK01C,02,PAGES,038,03;"
	.asciz "FK01C,03;", "FK01C,03,END;"
	.asciz "FK01C,04;", "FK01E,CURSOR;"
	.asciz "FK01R,KEYS,A;", "FK01E,RESOURCE;"
	.asciz "FK01R,PAGES,P1A;", "FK01E,SLOT;"
	.asciz "FK01R,MODEKEYS,FOO;", "FK01E,SLOT;"
	.asciz "FK01R,MODEKEYS,SSBD;", "FK01E,SLOT;"
	.asciz "FK01R,MODEKEYS,DATAA;", "FK01V,MODEKEYS,DATAA,FUNC:00;"
	.asciz "FK01W,MODEKEYS,CWB,MENU:1601;", "FK01V,MODEKEYS,CWB,MENU:1601;"
	.asciz "FK01W,PAGES,P2C,FUNC:42;", "FK01V,PAGES,P2C,FUNC:42;"
	.asciz "FK01A,MODEKEYS,SSBA,000;", "FK01A,MODEKEYS,SSBA,000,PAGE:MODS,Y,001;"
	.asciz "FK01W,MODEKEYS,SSBA,PAGE:MODS;", "FK01V,MODEKEYS,SSBA,PAGE:MODS;"
	.asciz "FK01W,PAGES,P2A,TOOL:QTUNE;", "FK01V,PAGES,P2A,TOOL:QTUNE;"
	.asciz "FK01Q,MODEKEYS,CWB,MENU:1601;", "FK01Q,MODEKEYS,CWB,MENU:1601,Y;"
	.asciz "FK01Q,PAGES,P2A,TOOL:QTUNE;", "FK01Q,PAGES,P2A,TOOL:QTUNE,Y;"
	.byte 0
fk_mb_absent:
	.asciz "FK01Q,FAV,A,MENU:1902;", "FK01Q,FAV,A,MENU:1902,N;"
	.asciz "FK01W,FAV,A,MENU:1902;", "FK01E,VALUE;"
	.asciz "FK01Q,PAGES,P2A,MENU:1902;", "FK01Q,PAGES,P2A,MENU:1902,N;"
	.asciz "FK01Q,MULTI,SHIFT,MENU:1902;", "FK01Q,MULTI,SHIFT,MENU:1902,N;"
	.byte 0
fk_mb_no_fkb1:
	.asciz "FK01Q,FAV,A,MENU:1900;", "FK01Q,FAV,A,MENU:1900,N;"
	.asciz "FK01Q,FAV,A,MENU:1997;", "FK01Q,FAV,A,MENU:1997,N;"
	.asciz "FK01Q,FAV,A,MENU:1901;", "FK01Q,FAV,A,MENU:1901,N;"
	.asciz "FK01Q,FAV,A,MENU:1908;", "FK01Q,FAV,A,MENU:1908,Y;"
	.asciz "FK01Q,FAV,B,MENU:1996;", "FK01Q,FAV,B,MENU:1996,Y;"
	.asciz "FK01W,FAV,A,MENU:1908;", "FK01V,FAV,A,MENU:1908;"
	.asciz "FK01W,FAV,A,MENU:1908;", "FK01V,FAV,A,MENU:1908;"
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;"
	.asciz "FK01W,FAV,B,MENU:1996;", "FK01V,FAV,B,MENU:1996;"
	.asciz "FK01Q,PAGES,P2A,MENU:1902;", "FK01Q,PAGES,P2A,MENU:1902,N;"
	.asciz "FK01Q,MODEKEYS,SSBA,MENU:1902;", "FK01Q,MODEKEYS,SSBA,MENU:1902,N;"
	.asciz "FK01Q,MULTI,SHIFT,MENU:1902;", "FK01Q,MULTI,SHIFT,MENU:1902,Y;"
	.asciz "FK01W,MULTI,SHIFT,MENU:1902;", "FK01V,MULTI,SHIFT,MENU:1902;"
	.asciz "FK01Q,MULTI,SHIFT,MENU:1996;", "FK01Q,MULTI,SHIFT,MENU:1996,N;"
	.asciz "FK01W,MULTI,SHIFT,MENU:1996;", "FK01E,VALUE;"
	.byte 0
fk_mb_with_fkb1:
	.asciz "FK01Q,PAGES,P2A,MENU:1902;", "FK01Q,PAGES,P2A,MENU:1902,Y;"
	.asciz "FK01W,PAGES,P2A,MENU:1902;", "FK01V,PAGES,P2A,MENU:1902;"
	.asciz "FK01Q,MODEKEYS,SSBA,MENU:1996;", "FK01Q,MODEKEYS,SSBA,MENU:1996,Y;"
	.asciz "FK01W,MODEKEYS,SSBA,MENU:1996;", "FK01V,MODEKEYS,SSBA,MENU:1996;"
	.byte 0
fk_mb_uninstalled:
	.asciz "FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;"
	.asciz "FK01Q,FAV,A,MENU:1908;", "FK01Q,FAV,A,MENU:1908,N;"
	.asciz "FK01W,FAV,A,MENU:1908;", "FK01E,VALUE;"
	.byte 0
fk_mb_save_err:
	.asciz "FK01W,FAV,A,MENU:1902;", "FK01E,SAVE;"
	.byte 0
