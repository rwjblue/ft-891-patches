/* Host C unit tests for patches/ctcss-lpf-sync.
 *
 * Models ctcss_isr_flags (0xff2052) bit 4 and Port D bit 2 (io_pddr 0xffff5c
 * bit 2, PD2) across all 50 CTCSS tone indices (0..49, boundary at 0x13 127.3 Hz
 * <-> 0x14 131.8 Hz), DCS mode, cold boot ordering, and MULTI-knob scrolling,
 * verifying that non-PD2 Port D bits stay untouched.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#define CTCSS_FLAG_LPF_LOW 0x10u
#define PD2_MASK           0x04u
#define CTCSS_HIGH_CUTOFF  0x14u /* index 20 = 131.8 Hz; 0..19 = 67.0..127.3 Hz */

typedef struct {
    uint8_t ctcss_isr_flags; /* 0xff2052 */
    uint8_t io_pddr;         /* 0xffff5c */
} lpf_state_t;

static void apply_pd2(lpf_state_t *st) {
    if (st->ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) {
        st->io_pddr |= PD2_MASK;
    } else {
        st->io_pddr &= (uint8_t)~PD2_MASK;
    }
}

static void stock_ctcss_rx_load_filter_coeffs(lpf_state_t *st, uint8_t tone_idx) {
    st->ctcss_isr_flags &= (uint8_t)~0xe0u;
    if (tone_idx < CTCSS_HIGH_CUTOFF) {
        st->ctcss_isr_flags |= CTCSS_FLAG_LPF_LOW;
    } else {
        st->ctcss_isr_flags &= (uint8_t)~CTCSS_FLAG_LPF_LOW;
    }
}

static void stock_dcs_rx_tpu4_start(lpf_state_t *st) {
    st->ctcss_isr_flags |= 0x80u | CTCSS_FLAG_LPF_LOW;
}

static void patched_ctcss_sync(lpf_state_t *st, uint8_t tone_idx) {
    stock_ctcss_rx_load_filter_coeffs(st, tone_idx);
    apply_pd2(st);
}

static void patched_dcs_sync(lpf_state_t *st) {
    stock_dcs_rx_tpu4_start(st);
    apply_pd2(st);
}

static void test_all_50_ctcss_tones_and_boundary(void) {
    for (uint8_t tone = 0; tone < 50u; tone++) {
        for (uint8_t seed_pd = 0; seed_pd < 2u; seed_pd++) {
            /* Non-PD2 Port D bits (FM PD5=0x20, AMP PD7=0x80, etc.) must survive. */
            uint8_t other_bits = 0xa9u;
            lpf_state_t st = {
                .ctcss_isr_flags = seed_pd ? 0x00u : CTCSS_FLAG_LPF_LOW,
                .io_pddr = (uint8_t)(other_bits | (seed_pd ? PD2_MASK : 0u)),
            };

            patched_ctcss_sync(&st, tone);

            bool expect_low = (tone < CTCSS_HIGH_CUTOFF);
            assert(((st.ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) != 0) == expect_low);
            assert(((st.io_pddr & PD2_MASK) != 0) == expect_low);
            assert((st.io_pddr & (uint8_t)~PD2_MASK) == other_bits);
        }
    }
}

static void test_cold_boot_tsql_and_dcs(void) {
    /* On cold boot, vfo_frequency_synth_task runs first while ctcss_isr_flags == 0,
     * leaving PD2 = 0 (FM PD5 = 1, AMP PD7 = 1 -> io_pddr = 0xa0). */
    lpf_state_t stock_tsql = { .ctcss_isr_flags = 0x00u, .io_pddr = 0xa0u };
    stock_ctcss_rx_load_filter_coeffs(&stock_tsql, 0x13u); /* 127.3 Hz */
    assert((stock_tsql.ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) != 0);
    assert((stock_tsql.io_pddr & PD2_MASK) == 0); /* stock bug: stale PD2 = 0 */

    lpf_state_t patched_tsql = { .ctcss_isr_flags = 0x00u, .io_pddr = 0xa0u };
    patched_ctcss_sync(&patched_tsql, 0x13u);
    assert((patched_tsql.ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) != 0);
    assert(patched_tsql.io_pddr == 0xa4u); /* PD2 = 1 immediately */

    lpf_state_t stock_dcs = { .ctcss_isr_flags = 0x00u, .io_pddr = 0xa0u };
    stock_dcs_rx_tpu4_start(&stock_dcs);
    assert((stock_dcs.ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) != 0);
    assert((stock_dcs.io_pddr & PD2_MASK) == 0); /* stock bug: stale PD2 = 0 */

    lpf_state_t patched_dcs = { .ctcss_isr_flags = 0x00u, .io_pddr = 0xa0u };
    patched_dcs_sync(&patched_dcs);
    assert((patched_dcs.ctcss_isr_flags & CTCSS_FLAG_LPF_LOW) != 0);
    assert(patched_dcs.io_pddr == 0xa4u); /* PD2 = 1 immediately */
}

static void test_multi_knob_scroll_boundary(void) {
    lpf_state_t st = { .ctcss_isr_flags = 0x00u, .io_pddr = 0xa0u };

    /* Start at 127.3 Hz (0x13) -> PD2 = 1. */
    patched_ctcss_sync(&st, 0x13u);
    assert(st.io_pddr == 0xa4u);

    /* Scroll MULTI +1 to 131.8 Hz (0x14) -> PD2 clears to 0 immediately. */
    patched_ctcss_sync(&st, 0x14u);
    assert(st.io_pddr == 0xa0u);

    /* Scroll MULTI -1 back to 127.3 Hz (0x13) -> PD2 sets to 1 immediately. */
    patched_ctcss_sync(&st, 0x13u);
    assert(st.io_pddr == 0xa4u);
}

int main(void) {
    test_all_50_ctcss_tones_and_boundary();
    test_cold_boot_tsql_and_dcs();
    test_multi_knob_scroll_boundary();
    puts("ctcss-lpf-sync host tests passed");
    return 0;
}
