; Optional Menu Bus live recall ABI (FMB1 at 0x43fe4). Immediately precedes FDP1 at 0x43fec.
	.h8300sx
	.section .text
	.align 2
	.global fav_recall_menubus_entry
fav_recall_menubus_entry:
	jmp	@_fav_recall_menubus:24
