/*
 * FT-891 MAIN 01-10: Build Version Identity & CAT VS; patch (patches/build-version).
 *
 * Clean-room MIT specification and host behavioral model matching slots.s and
 * entry.s. Zero scratch RAM, zero FRAM, zero collision with fventuri/891flash
 * or other experimental patches.
 *
 * Fixed ROM slot layout at 0x43000..0x4309F (160 bytes in .rodata):
 *   0x43000 (10 B) : _bv_menu_slot       Menu 18-01 MAIN (DDD-MMMMMM, space-padded)
 *   0x4300A ( 2 B) : alignment pad       0x00, 0x00
 *   0x4300C (20 B) : _bv_ver_line1_slot  "MAIN:" + 15-byte 0x71 code (DDD-MMMMMM+SSSS)
 *                    (15-byte spliceable code starts at 0x43011)
 *   0x43020 (128 B): _bv_cat_vs_slot     NUL-terminated CAT VS; reply (max 127 B + '\0')
 */

#ifndef FT891_BUILD_VERSION_H
#define FT891_BUILD_VERSION_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define BV_SLOT_BASE_ADDR       0x43000u
#define BV_MENU_SLOT_ADDR       0x43000u
#define BV_MENU_SLOT_LEN        10u
#define BV_VER_LINE1_SLOT_ADDR  0x4300Cu
#define BV_VER_LINE1_LEN        20u
#define BV_VER_CODE_SLOT_ADDR   0x43011u
#define BV_VER_CODE_LEN         15u
#define BV_CAT_VS_SLOT_ADDR     0x43020u
#define BV_CAT_VS_SLOT_LEN      128u
#define BV_CAT_VS_MAX_LEN       127u

#define BV_MENU_ITEM_MAIN_VER   0x9Cu
#define BV_MENU_VALUE_FIELD_LEN 15u
#define BV_VER_INFO_LINE1_OFF   20u

#define BV_CAT_FLAG_TX_BUSY     0x20u
#define BV_SCI4_TIE             0x80u

typedef struct {
    uint8_t menu_slot[BV_MENU_SLOT_LEN];
    uint8_t ver_line1_slot[BV_VER_LINE1_LEN];
    uint8_t cat_vs_slot[BV_CAT_VS_SLOT_LEN];
} bv_slots_t;

typedef struct {
    uint8_t  cat_cmd_param_len;
    uint8_t  cat_tx_buffer[BV_CAT_VS_SLOT_LEN];
    uint16_t cat_tx_length;
    uint16_t cat_tx_index;
    uint8_t  cat_control_flags;
    uint8_t  io_scr_4;
    int      error_sent;
} bv_cat_state_t;

static inline void bv_slots_init_defaults(bv_slots_t *s) {
    memset(s, 0, sizeof(*s));
    memcpy(s->menu_slot, "000-000000", BV_MENU_SLOT_LEN);
    memcpy(s->ver_line1_slot, "MAIN:000-000000+0000", BV_VER_LINE1_LEN);
    memcpy(s->cat_vs_slot, "VS000-000000,0000,stock;", 24u);
}

/*
 * Splice an ASCII string into a fixed-length slot, mirroring spliceAsciiSlot()
 * in the ft891.n1rwj.com web flasher. Returns 0 on success, -1 on overflow or
 * non-ASCII characters.
 */
static inline int bv_splice_ascii(uint8_t *dst, size_t max_len, const char *text, uint8_t pad_byte) {
    size_t n = strlen(text);
    if (n > max_len) {
        return -1;
    }
    for (size_t i = 0; i < n; i++) {
        uint8_t ch = (uint8_t)text[i];
        if (ch < 0x20u || ch > 0x7Eu) {
            return -1;
        }
        dst[i] = ch;
    }
    for (size_t i = n; i < max_len; i++) {
        dst[i] = pad_byte;
    }
    return 0;
}

/*
 * Host model of _bv_menu_hook: returns 1 if handled (item 0x9c), 0 if caller
 * should fall through to stock menu_item_format_value.
 */
static inline int bv_menu_format_hook(
    const bv_slots_t *slots,
    uint8_t menu_item,
    uint8_t out_field[BV_MENU_VALUE_FIELD_LEN]
) {
    if (menu_item != BV_MENU_ITEM_MAIN_VER) {
        return 0;
    }
    memcpy(out_field, slots->menu_slot, BV_MENU_SLOT_LEN);
    return 1;
}

/*
 * Host model of _bv_ver_info_hook: overwrites Line 1 (payload offsets 20..39)
 * of the 100-byte 0x71 Version Info screen payload without touching header,
 * Line 2 (DSP), or Line 3 (PANEL).
 */
static inline void bv_ver_info_overwrite_line1(
    const bv_slots_t *slots,
    uint8_t payload_100[100]
) {
    memcpy(payload_100 + BV_VER_INFO_LINE1_OFF, slots->ver_line1_slot, BV_VER_LINE1_LEN);
}

/*
 * Host model of _bv_cat_vs: strictly read-only CAT VS; handler.
 * Any non-zero parameter length or empty slot delegates to cat_send_error (?;).
 */
static inline void bv_cat_vs_handle(const bv_slots_t *slots, bv_cat_state_t *st) {
    if (st->cat_cmd_param_len != 0u) {
        st->error_sent = 1;
        return;
    }
    uint16_t len = 0u;
    while (len < BV_CAT_VS_MAX_LEN) {
        uint8_t ch = slots->cat_vs_slot[len];
        if (ch == 0u) {
            break;
        }
        st->cat_tx_buffer[len] = ch;
        len++;
    }
    if (len == 0u) {
        st->error_sent = 1;
        return;
    }
    st->cat_tx_length = len;
    st->cat_tx_index = 0u;
    st->cat_control_flags |= BV_CAT_FLAG_TX_BUSY;
    st->io_scr_4 |= BV_SCI4_TIE;
    st->error_sent = 0;
}

#endif /* FT891_BUILD_VERSION_H */
