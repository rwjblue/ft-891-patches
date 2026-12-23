; Fixed 4-byte FKB1 entry trampoline at 0x4620c (after FKB1 marker at 0x46208).
	.h8300sx
	.text
	.align 2
	.global fk_pages_menubus_binding
fk_pages_menubus_binding:
	jmp @fk_pages_menubus_binding_impl:24
