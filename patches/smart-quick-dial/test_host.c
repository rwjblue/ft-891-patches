#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "smart_quick_dial.h"

static void test_menu_scroll_and_upper_bits(void) {
    /* Ascending non-wrapping order: AUTO(6) -> 1kHz(0) -> 5kHz(1) -> 10kHz(2)
     * -> 50kHz(3) -> 100kHz(4) -> 500kHz(5). Upper bits 7..3 (0xA8) must survive. */
    const uint8_t order[7] = {6u, 0u, 1u, 2u, 3u, 4u, 5u};
    const char *expected[7] = {
        "AUTO           ",
        "1kHz           ",
        "5kHz           ",
        "10kHz          ",
        "50kHz          ",
        "100kHz         ",
        "500kHz         ",
    };

    sqd_state_t s;
    memset(&s, 0, sizeof(s));
    s.menu_quick_dial = 0xA8u | 6u; /* AUTO + upper bits 0xA8 */

    char buf[15];
    for (int i = 0; i < 7; i++) {
        assert((s.menu_quick_dial & 0xF8u) == 0xA8u);
        assert((s.menu_quick_dial & 0x07u) == order[i]);
        sqd_menu_format_value(&s, buf);
        assert(memcmp(buf, expected[i], 15u) == 0);
        assert(sqd_menu_is_default(&s) == (order[i] == 6u));
        sqd_menu_inc(&s);
    }
    /* Clamped at top (500kHz = 5) */
    assert((s.menu_quick_dial & 0x07u) == 5u);
    assert((s.menu_quick_dial & 0xF8u) == 0xA8u);
    sqd_menu_inc(&s);
    assert((s.menu_quick_dial & 0x07u) == 5u);

    /* Walk back down to AUTO(6) and clamp at bottom */
    for (int i = 6; i >= 0; i--) {
        assert((s.menu_quick_dial & 0x07u) == order[i]);
        assert((s.menu_quick_dial & 0xF8u) == 0xA8u);
        sqd_menu_dec(&s);
    }
    assert((s.menu_quick_dial & 0x07u) == 6u);
    assert((s.menu_quick_dial & 0xF8u) == 0xA8u);
    sqd_menu_dec(&s);
    assert((s.menu_quick_dial & 0x07u) == 6u);
}

static void test_reset_default_and_invalid_7(void) {
    sqd_state_t s;
    memset(&s, 0, sizeof(s));

    /* [CLAR] reset from every 3-bit value (including 4..7 with bit 2 set) -> 6 (AUTO) */
    for (uint8_t v = 0; v < 8u; v++) {
        s.menu_quick_dial = (uint8_t)(0x58u | v);
        sqd_menu_reset_default(&s);
        assert(s.menu_quick_dial == (0x58u | 6u));
        assert(sqd_menu_is_default(&s) == 1);
    }

    /* Invalid stored value 7 clamps to AUTO (6) in format, CAT read, step, and scroll */
    s.menu_quick_dial = 0xD8u | 7u;
    assert(sqd_menu_is_default(&s) == 0);
    char buf[15];
    sqd_menu_format_value(&s, buf);
    assert(memcmp(buf, "AUTO           ", 15u) == 0);
    assert(sqd_cat_ex_read(&s) == 8u);
    assert(s.cat_cmd_param_0 == '6');
    assert(s.cat_cmd_param_1 == ';');

    /* dec from invalid 7 writes valid 6 (AUTO); inc from invalid 7 steps to 0 (1kHz) */
    sqd_menu_dec(&s);
    assert(s.menu_quick_dial == (0xD8u | 6u));
    s.menu_quick_dial = 0xD8u | 7u;
    sqd_menu_inc(&s);
    assert(s.menu_quick_dial == (0xD8u | 0u));
}

static void test_cat_ex1401(void) {
    sqd_state_t s;
    memset(&s, 0, sizeof(s));
    s.menu_quick_dial = 0xC8u | 2u;

    /* Valid '0'..'6' accepted and round-tripped; upper bits preserved */
    for (uint8_t d = 0; d <= 6u; d++) {
        s.cat_cmd_param_0 = (uint8_t)('0' + d);
        assert(sqd_cat_ex_write(&s) == 1);
        assert(s.menu_quick_dial == (uint8_t)(0xC8u | d));
        assert(sqd_cat_ex_read(&s) == 8u);
        assert(s.cat_cmd_param_0 == (uint8_t)('0' + d));
        assert(s.cat_cmd_param_1 == ';');
    }

    /* Invalid '7'..'9' and non-digits rejected without mutating setting */
    s.menu_quick_dial = 0xC8u | 6u;
    const uint8_t bad[] = {'7', '8', '9', '/', ':', ';', 'A', 0x00u, 0xFFu};
    for (size_t i = 0; i < sizeof(bad); i++) {
        s.cat_cmd_param_0 = bad[i];
        assert(sqd_cat_ex_write(&s) == 0);
        assert(s.menu_quick_dial == (0xC8u | 6u));
    }
}

static void test_step_selection_and_rounding_flags(void) {
    sqd_state_t s;
    memset(&s, 0, sizeof(s));
    s.quick_dial_rounding_flags = 0xF8u | 0x04u; /* upper bits 0xF8 + stale bit 2 */

    /* Fixed steps 0..5 across modes */
    const uint32_t expected_hz[6] = {1000u, 5000u, 10000u, 50000u, 100000u, 500000u};
    const uint8_t expected_rbit[6] = {0x01u, 0x01u, 0x01u, 0x01u, 0x02u, 0x04u};
    for (uint8_t v = 0; v < 6u; v++) {
        s.menu_quick_dial = (uint8_t)(0x30u | v);
        s.operating_mode = 2u; /* CW-U */
        assert(sqd_get_step(&s) == expected_hz[v]);
        assert(s.quick_dial_rounding_flags == (uint8_t)(0xF8u | expected_rbit[v]));
    }

    /* AUTO (6) and invalid 7 across all SSB/CW/RTTY/DATA operating modes */
    const uint8_t modes[] = {0u, 1u, 2u, 3u, 6u, 7u, 8u, 9u};
    const uint32_t auto_hz[] = {1000u, 1000u, 500u, 500u, 500u, 500u, 500u, 500u};
    for (uint8_t setting = 6u; setting <= 7u; setting++) {
        s.menu_quick_dial = (uint8_t)(0x20u | setting);
        for (size_t i = 0; i < sizeof(modes); i++) {
            s.quick_dial_rounding_flags = 0xA8u | 0x06u; /* stale bits 2 & 1 */
            s.operating_mode = (uint8_t)(0x80u | modes[i]); /* upper bits ignored */
            assert(sqd_get_step(&s) == auto_hz[i]);
            assert(s.quick_dial_rounding_flags == (0xA8u | 0x01u));
        }
    }

    /* Stock rollback compatibility: AUTO(6) & 3 == 2 (stock 500kHz, valid 0..2),
     * quickdial_fine rollback clamps 6 to valid option without out-of-range 7. */
    assert((6u & 0x03u) == 2u);
}

static void test_sticky_quick_dial_gating(void) {
    sqd_state_t s;
    memset(&s, 0, sizeof(s));

    /* Plain VFO: bits 6..1 all clear (bit 7 and bit 0 don't disqualify plain VFO) */
    const uint8_t plain_vfo[] = {0x00u, 0x01u, 0x80u, 0x81u};
    for (size_t i = 0; i < sizeof(plain_vfo); i++) {
        s.vfo_memory_mode_flags = plain_vfo[i];
        assert(sqd_dial_should_clear_focus(&s) == 0);
    }

    /* Memory / MT / HOME / PMS / QMB / QMB-MT: any bit in 6..1 set -> clear focus */
    for (int bit = 1; bit <= 6; bit++) {
        s.vfo_memory_mode_flags = (uint8_t)(1u << bit);
        assert(sqd_dial_should_clear_focus(&s) == 1);
    }
    s.vfo_memory_mode_flags = 0xC0u; /* Memory + bit 7 */
    assert(sqd_dial_should_clear_focus(&s) == 1);
}

int main(void) {
    test_menu_scroll_and_upper_bits();
    test_reset_default_and_invalid_7();
    test_cat_ex1401();
    test_step_selection_and_rounding_flags();
    test_sticky_quick_dial_gating();
    puts("smart-quick-dial host tests: PASS");
    return 0;
}
