; Shared Menu Bus ABI 1 constants and descriptor macro (MAIN 01-10).
;
; Slot k (0..95) at 0x51000 + 4*k corresponds permanently to Menu 19-(k+1)
; and CAT EX19(k+1). Consumers place a 32-byte MENU_BUS_DESC in .rodata
; (2-byte aligned inside [0x40000, 0x60000)) and register its address with
; [[target.main.ptr]] over = "erased".

.equ MENU_BUS_SLOTS_ADDR,   0x051000
.equ MENU_BUS_MAX_SLOTS,    96
.equ MENU_BUS_ABI_ADDR,     0x051180
.equ MENU_BUS_ABI_VERSION,  1
.equ MENU_BUS_STOCK_COUNT,  159

.equ MB_KIND_MASK,          0x03
.equ MB_KIND_BOOL,          0x00
.equ MB_KIND_ENUM,          0x01
.equ MB_KIND_INT,           0x02
.equ MB_KIND_CALLBACK,      0x03

.equ MB_FLAG_READ_ONLY,     0x10
.equ MB_FLAG_VFO_REFRESH,   0x20

.equ MB_OP_GET,             0
.equ MB_OP_SET,             1
.equ MB_OP_COMMIT,          2
.equ MB_OP_FORMAT,          3

; Descriptor field offsets (32 bytes total, 4-byte aligned pointers)
.equ MB_OFF_ABI,            0
.equ MB_OFF_KIND_FLAGS,     1
.equ MB_OFF_DEFAULT,        2
.equ MB_OFF_MIN,            3
.equ MB_OFF_MAX,            4
.equ MB_OFF_STEP,           5
.equ MB_OFF_GROUP_ID,       6
.equ MB_OFF_RESERVED,       7
.equ MB_OFF_OPTIONS_PTR,    8
.equ MB_OFF_OPS_PTR,        12
.equ MB_OFF_TITLE,          16
.equ MB_OFF_PAD,            31
.equ MB_DESC_SIZE,          32

; Emit one 32-byte Menu Bus ABI 1 descriptor in .rodata.
; `title15` must be exactly 15 ASCII bytes (space-padded).
.macro MENU_BUS_DESC label, kind_flags, default_val, min_val, max_val, step_val, options_ptr, ops_ptr, title15
	.align 2
\label:
	.byte MENU_BUS_ABI_VERSION
	.byte \kind_flags
	.byte \default_val
	.byte \min_val
	.byte \max_val
	.byte \step_val
	.byte 0
	.byte 0
	.long \options_ptr
	.long \ops_ptr
	.ascii "\title15"
	.byte 0
.endm
