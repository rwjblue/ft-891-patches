/*
 * Host C unit tests for patches/build-version behavioral model.
 * Compiled and executed by `mise run check` on macOS and Linux.
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "build_version.h"

static void test_default_slots_and_menu_hook(void) {
    bv_slots_t slots;
    bv_slots_init_defaults(&slots);

    /* Non-0x9c menu items must fall through to stock without touching out_field. */
    for (unsigned item = 0; item <= 0x9Eu; item++) {
        if (item == BV_MENU_ITEM_MAIN_VER) {
            continue;
        }
        uint8_t buf[BV_MENU_VALUE_FIELD_LEN];
        memset(buf, ' ', sizeof(buf));
        int handled = bv_menu_format_hook(&slots, (uint8_t)item, buf);
        assert(handled == 0);
        for (size_t i = 0; i < sizeof(buf); i++) {
            assert(buf[i] == ' ');
        }
    }

    /* Menu 18-01 MAIN (0x9c) writes 10 chars and leaves trailing 5 spaces intact. */
    uint8_t field[BV_MENU_VALUE_FIELD_LEN];
    memset(field, ' ', sizeof(field));
    assert(bv_menu_format_hook(&slots, BV_MENU_ITEM_MAIN_VER, field) == 1);
    assert(memcmp(field, "000-000000     ", BV_MENU_VALUE_FIELD_LEN) == 0);

    /* Splicing a real build code updates Menu 18-01 cleanly. */
    assert(bv_splice_ascii(slots.menu_slot, BV_MENU_SLOT_LEN, "0CB-000003", ' ') == 0);
    memset(field, ' ', sizeof(field));
    assert(bv_menu_format_hook(&slots, BV_MENU_ITEM_MAIN_VER, field) == 1);
    assert(memcmp(field, "0CB-000003     ", BV_MENU_VALUE_FIELD_LEN) == 0);
}

static void test_version_info_line1_hook(void) {
    bv_slots_t slots;
    bv_slots_init_defaults(&slots);
    assert(bv_splice_ascii(slots.ver_line1_slot + 5u, BV_VER_CODE_LEN, "0CB-000003+A7F2", ' ') == 0);

    uint8_t payload[100];
    memset(payload, ' ', sizeof(payload));
    memcpy(payload + 0,  "VERSION INFO     ", 17);
    memcpy(payload + 20, "MAIN : V01-10       ", 20);
    memcpy(payload + 40, "DSP  : V02-05       ", 20);
    memcpy(payload + 60, "PANEL: V01-01       ", 20);

    bv_ver_info_overwrite_line1(&slots, payload);

    assert(memcmp(payload + 0,  "VERSION INFO     ", 17) == 0);
    assert(memcmp(payload + 20, "MAIN:0CB-000003+A7F2", 20) == 0);
    assert(memcmp(payload + 40, "DSP  : V02-05       ", 20) == 0);
    assert(memcmp(payload + 60, "PANEL: V01-01       ", 20) == 0);
}

static void test_cat_vs_read_only_and_bounds(void) {
    bv_slots_t slots;
    bv_slots_init_defaults(&slots);

    /* Default VS; query succeeds and arms SCI4 TX. */
    bv_cat_state_t st;
    memset(&st, 0, sizeof(st));
    st.cat_tx_index = 99u;
    st.cat_control_flags = 0x08u; /* AI enabled — must be preserved */
    st.io_scr_4 = 0x30u;
    bv_cat_vs_handle(&slots, &st);
    assert(st.error_sent == 0);
    assert(st.cat_tx_length == 24u);
    assert(st.cat_tx_index == 0u);
    assert(memcmp(st.cat_tx_buffer, "VS000-000000,0000,stock;", 24u) == 0);
    assert(st.cat_control_flags == (0x08u | BV_CAT_FLAG_TX_BUSY));
    assert(st.io_scr_4 == (0x30u | BV_SCI4_TIE));

    /* Any non-zero parameter length (e.g., VS1;) must reject with ?; and leave TX untouched. */
    memset(&st, 0, sizeof(st));
    st.cat_cmd_param_len = 1u;
    bv_cat_vs_handle(&slots, &st);
    assert(st.error_sent == 1);
    assert(st.cat_tx_length == 0u);
    assert(st.cat_control_flags == 0u);
    assert(st.io_scr_4 == 0u);

    /* Empty slot fails closed to ?;. */
    slots.cat_vs_slot[0] = 0u;
    memset(&st, 0, sizeof(st));
    bv_cat_vs_handle(&slots, &st);
    assert(st.error_sent == 1);
    assert(st.cat_tx_length == 0u);

    /* Unterminated 128-byte slot is capped at BV_CAT_VS_MAX_LEN (127). */
    memset(slots.cat_vs_slot, 'X', BV_CAT_VS_SLOT_LEN);
    memset(&st, 0, sizeof(st));
    bv_cat_vs_handle(&slots, &st);
    assert(st.error_sent == 0);
    assert(st.cat_tx_length == BV_CAT_VS_MAX_LEN);
    for (size_t i = 0; i < BV_CAT_VS_MAX_LEN; i++) {
        assert(st.cat_tx_buffer[i] == 'X');
    }

    /* Splice rejects overflow and non-ASCII bytes. */
    assert(bv_splice_ascii(slots.menu_slot, BV_MENU_SLOT_LEN, "01234567890", ' ') == -1);
    assert(bv_splice_ascii(slots.menu_slot, BV_MENU_SLOT_LEN, "bad\x01str", ' ') == -1);
    assert(bv_splice_ascii(slots.cat_vs_slot, BV_CAT_VS_SLOT_LEN, "VS0CB-000003,A7F2,voltmeter,bandupdown;", 0u) == 0);
    memset(&st, 0, sizeof(st));
    bv_cat_vs_handle(&slots, &st);
    assert(st.error_sent == 0);
    assert(st.cat_tx_length == 39u);
    assert(memcmp(st.cat_tx_buffer, "VS0CB-000003,A7F2,voltmeter,bandupdown;", 39u) == 0);
}

int main(void) {
    test_default_slots_and_menu_hook();
    test_version_info_line1_hook();
    test_cat_vs_read_only_and_bounds();
    printf("build-version host tests passed\n");
    return 0;
}
