; Shared Menu Bus ABI 1 constants and descriptor macro (MAIN 01-10).
;
; Slot k (0..95) at 0x51000 + 4*k corresponds permanently to Menu 19-(k+1)
; and CAT EX19(k+1). Consumers place a 32-byte MENU_BUS_DESC in .rodata
; (2-byte aligned inside [0x40000, 0x60000)) and register its address with
; [[target.main.ptr]] over = "erased".

.equ MENU_BUS_SLOTS_ADDR,          0x051000
.equ MENU_BUS_MAX_SLOTS,           96
.equ MENU_BUS_BITMAP_BYTES,        12
.equ MENU_BUS_ABI_ADDR,            0x051180
.equ MENU_BUS_ABI_MAGIC,           0x4d424231
.equ MENU_BUS_HELPER_ABI_ADDR,     0x051184
.equ MENU_BUS_HELPER_MAGIC,        0x4d424831
.equ MENU_BUS_API_LIVE_TO_SLOT,    0x051188
.equ MENU_BUS_API_SLOT_TO_LIVE,    0x05118c
.equ MENU_BUS_API_GET_DESC,        0x051190
.equ MENU_BUS_API_STEP_AND_COMMIT, 0x051194
.equ MENU_BUS_API_FORMAT_TOAST,    0x051198
.equ MENU_BUS_ABI_VERSION,         1
.equ MENU_BUS_STOCK_COUNT,         159

.equ MB_EDIT_NONE,                 0
.equ MB_EDIT_DIRTY,                1
.equ MB_EDIT_CLAR_RESET,           2
.equ MB_EDIT_SUBSCREEN,            3

.equ MB_KIND_MASK,          0x03
.equ MB_KIND_BOOL,          0x00
.equ MB_KIND_ENUM,          0x01
.equ MB_KIND_INT,           0x02
.equ MB_KIND_CALLBACK,      0x03

.equ MB_FLAG_READ_ONLY,     0x10
.equ MB_FLAG_VFO_REFRESH,   0x20
.equ MB_FLAG_SUBSCREEN,     0x40

.equ MB_OP_GET,             0
.equ MB_OP_SET,             1
.equ MB_OP_COMMIT,          2
.equ MB_OP_FORMAT,          3
.equ MB_OP_SUBSCREEN_ENTER, 4
.equ MB_OP_SUBSCREEN_TURN,  5
.equ MB_OP_SUBSCREEN_KEY,   6
.equ MB_OP_SUBSCREEN_RENDER, 7

.equ MB_KEY_MULTI,          0
.equ MB_KEY_F,              1
.equ MB_KEY_CLAR,           2
.equ MB_KEY_ABORT,          3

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
