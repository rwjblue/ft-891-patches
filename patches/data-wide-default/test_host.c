/*
 * Host behavioral unit tests for patches/data-wide-default (MAIN 01-10).
 *
 * Models stock vs. patched data_width_selector (0x01f5fe), filter_reset
 * (0x0033f9), function_reset_to_default (0x004867), and the factory-reset
 * VFO template (0x001e75), verifying all (wdh, nar, normal, narrow)
 * combinations and width-to-Hz mappings.
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>

#define CODE_NARROW_300HZ   5u
#define CODE_STOCK_500HZ    9u
#define CODE_WIDE_3000HZ    16u

static const uint16_t DATA_WIDTH_HZ[17] = {
    50, 100, 150, 200, 250, 300, 350, 400, 450, 500,
    800, 1200, 1400, 1700, 2000, 2400, 3000
};

typedef struct {
    uint8_t data_filter_flags; /* bit 1 = WDH enabled */
    uint8_t cw_narrow_flags;   /* bit 2 = DATA NAR enabled */
    uint8_t data_narrow_code;  /* 0xff209e */
    uint8_t data_normal_code;  /* 0xff209f */
    uint8_t selector_status;   /* 0xff204b */
} DataFilterState;

static uint8_t select_data_width(DataFilterState *s, uint8_t default_normal_code) {
    if ((s->data_filter_flags & 0x02u) == 0u) {
        if ((s->cw_narrow_flags & 0x04u) != 0u) {
            return CODE_NARROW_300HZ;
        }
        return default_normal_code;
    }
    if ((s->cw_narrow_flags & 0x04u) != 0u) {
        s->selector_status |= 0x80u;
        return (uint8_t)(s->data_narrow_code & 0x1fu);
    }
    return (uint8_t)(s->data_normal_code & 0x1fu);
}

static void reset_data_defaults(DataFilterState *s, uint8_t default_normal_code) {
    s->data_filter_flags &= (uint8_t)~0x02u;
    s->data_narrow_code = CODE_NARROW_300HZ;
    s->data_normal_code = default_normal_code;
}

static void test_stock_vs_patched_wdh_off_defaults(void) {
    DataFilterState stock = {0, 0, CODE_NARROW_300HZ, CODE_STOCK_500HZ, 0};
    DataFilterState patched = {0, 0, CODE_NARROW_300HZ, CODE_WIDE_3000HZ, 0};

    /* Stock WDH-off returns 500 Hz even if data_normal_code was changed via CAT. */
    stock.data_normal_code = CODE_WIDE_3000HZ;
    assert(select_data_width(&stock, CODE_STOCK_500HZ) == CODE_STOCK_500HZ);
    assert(DATA_WIDTH_HZ[CODE_STOCK_500HZ] == 500u);

    /* Patched WDH-off returns 3000 Hz even on un-reset FRAM containing 9 (500 Hz). */
    patched.data_normal_code = CODE_STOCK_500HZ;
    assert(select_data_width(&patched, CODE_WIDE_3000HZ) == CODE_WIDE_3000HZ);
    assert(DATA_WIDTH_HZ[CODE_WIDE_3000HZ] == 3000u);
    assert(patched.selector_status == 0u);
}

static void test_nar_fallback_remains_300hz(void) {
    DataFilterState s = {0, 0x04u, CODE_NARROW_300HZ, CODE_WIDE_3000HZ, 0};
    uint8_t code = select_data_width(&s, CODE_WIDE_3000HZ);
    assert(code == CODE_NARROW_300HZ);
    assert(DATA_WIDTH_HZ[code] == 300u);
    assert(s.selector_status == 0u);
}

static void test_manual_wdh_and_narrow_preserved(void) {
    for (uint8_t norm = 0; norm <= 16; norm++) {
        for (uint8_t nar = 0; nar <= 16; nar++) {
            DataFilterState s = {0x02u, 0x00u, nar, norm, 0x12u};
            assert(select_data_width(&s, CODE_WIDE_3000HZ) == norm);
            assert(s.selector_status == 0x12u);

            s.cw_narrow_flags = 0x04u;
            assert(select_data_width(&s, CODE_WIDE_3000HZ) == nar);
            assert(s.selector_status == (0x12u | 0x80u));
        }
    }
}

static void test_reset_restores_3000hz_normal_and_300hz_narrow(void) {
    DataFilterState s = {0x02u, 0x00u, 2u, 11u, 0};
    reset_data_defaults(&s, CODE_WIDE_3000HZ);
    assert((s.data_filter_flags & 0x02u) == 0u);
    assert(s.data_normal_code == CODE_WIDE_3000HZ);
    assert(s.data_narrow_code == CODE_NARROW_300HZ);
    assert(select_data_width(&s, CODE_WIDE_3000HZ) == CODE_WIDE_3000HZ);
}

int main(void) {
    test_stock_vs_patched_wdh_off_defaults();
    test_nar_fallback_remains_300hz();
    test_manual_wdh_and_narrow_preserved();
    test_reset_restores_3000hz_normal_and_300hz_narrow();
    printf("PASS data-wide-default host tests (4/4)\n");
    return 0;
}
