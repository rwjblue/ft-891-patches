/* Host C unit tests for patches/scope-band-switch.
 *
 * Models the RX BPF and 1st-LO VCO shift-register assembly performed by stock
 * rf_shift_reg_update (0x027e1c) during synth_tune_scope_freq (0x028648),
 * verifying boundary crossings at 1.7, 9.9, 13.9, 20.9, and 33.0 MHz, zero
 * redundant Port A latch-6 writes on in-band bins, preservation of TX LPF bits,
 * and clean operating-VFO restoration in sweep state 4.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    uint8_t tx_lpf_mask;       /* pre-shifted TX LPF bits (bits 7..1 of byte 0) */
    uint8_t rx_bpf_mask;       /* 5-bit one-hot RX BPF select: 1, 2, 4, 8, 16 */
    uint8_t vco_band_sel;      /* 1: <=13.9 MHz, 2: 13.9..33.0, 3: 33.0..56.0 */
    uint8_t ctrl_byte2;        /* byte 2 (TX/RX/tuner/band map, untouched by scope) */
    uint8_t last_bytes[3];     /* rf_shift_reg_last_bytes (0xff23b4..0xff23b6) */
    uint8_t latched_bytes[3];  /* hardware shift register on Port A latch 6 */
    unsigned latch_count;
} rf_shift_model_t;

static uint8_t rx_bpf_mask_for_hz(uint32_t hz) {
    if (hz <= 1700000u) return 0x01u;
    if (hz <= 9900000u) return 0x02u;
    if (hz <= 20900000u) return 0x04u;
    if (hz <= 33000000u) return 0x08u;
    return 0x10u;
}

static uint8_t vco_band_for_hz(uint32_t hz) {
    if (hz <= 13900000u) return 1u;
    if (hz <= 33000000u) return 2u;
    return 3u;
}

static uint8_t vco_bits(uint8_t vco_band_sel) {
    if (vco_band_sel == 1u) return 0x01u;
    if (vco_band_sel == 2u) return 0x02u;
    if (vco_band_sel == 3u) return 0x04u;
    return 0x08u;
}

static void rf_shift_reg_update(rf_shift_model_t *m, bool force_sync) {
    uint8_t bytes[3];
    bytes[0] = (uint8_t)((m->tx_lpf_mask & 0xfeu) | ((m->rx_bpf_mask >> 4) & 0x01u));
    bytes[1] = (uint8_t)(((m->rx_bpf_mask << 4) & 0xf0u) | vco_bits(m->vco_band_sel));
    bytes[2] = m->ctrl_byte2;

    bool changed = memcmp(bytes, m->last_bytes, 3) != 0;
    memcpy(m->last_bytes, bytes, 3);
    if (changed || force_sync) {
        memcpy(m->latched_bytes, bytes, 3);
        m->latch_count++;
    }
}

static void scope_bin_tune(rf_shift_model_t *m, uint32_t bin_hz, bool patched) {
    m->rx_bpf_mask = rx_bpf_mask_for_hz(bin_hz);
    m->vco_band_sel = vco_band_for_hz(bin_hz);
    if (patched) {
        rf_shift_reg_update(m, false);
    }
}

static void vfo_restore_state4(rf_shift_model_t *m, uint32_t vfo_hz) {
    m->rx_bpf_mask = rx_bpf_mask_for_hz(vfo_hz);
    m->vco_band_sel = vco_band_for_hz(vfo_hz);
    rf_shift_reg_update(m, true);
}

static void test_vco_boundary_13_9_mhz_and_restore(void) {
    /* Operating VFO at 13.880 MHz (VCO 1, BPF 9.9-20.9 -> byte1 = 0x41). */
    rf_shift_model_t m = {
        .tx_lpf_mask = 0x10u,
        .ctrl_byte2 = 0x05u,
    };
    vfo_restore_state4(&m, 13880000u);
    assert(m.latched_bytes[0] == 0x10u);
    assert(m.latched_bytes[1] == 0x41u);
    assert(m.latched_bytes[2] == 0x05u);
    assert(m.latch_count == 1u);

    /* Sweep 13.850 -> 13.950 MHz: in-band bins below 13.9 MHz add 0 latches. */
    scope_bin_tune(&m, 13850000u, true);
    scope_bin_tune(&m, 13895000u, true);
    assert(m.latch_count == 1u);

    /* Crossing 13.9 MHz switches VCO 1 -> 2 (byte1 = 0x42) and keeps TX LPF/byte2. */
    scope_bin_tune(&m, 13905000u, true);
    assert(m.latch_count == 2u);
    assert(m.latched_bytes[0] == 0x10u);
    assert(m.latched_bytes[1] == 0x42u);
    assert(m.latched_bytes[2] == 0x05u);

    /* Further bins above 13.9 MHz stay cached (0 extra latches). */
    scope_bin_tune(&m, 13950000u, true);
    assert(m.latch_count == 2u);

    /* State 4 restores operating VFO (13.880 MHz -> byte1 = 0x41). */
    vfo_restore_state4(&m, 13880000u);
    assert(m.latch_count == 3u);
    assert(m.latched_bytes[1] == 0x41u);
}

static void test_rx_bpf_and_combined_boundaries(void) {
    const struct {
        uint32_t below_hz;
        uint32_t above_hz;
        uint8_t below_b0_lo;
        uint8_t below_b1;
        uint8_t above_b0_lo;
        uint8_t above_b1;
    } cases[] = {
        {1650000u, 1750000u, 0u, 0x11u, 0u, 0x21u},   /* 1.7 MHz RX BPF */
        {9850000u, 9950000u, 0u, 0x21u, 0u, 0x41u},   /* 9.9 MHz RX BPF */
        {13850000u, 13950000u, 0u, 0x41u, 0u, 0x42u}, /* 13.9 MHz VCO */
        {20850000u, 20950000u, 0u, 0x42u, 0u, 0x82u}, /* 20.9 MHz RX BPF */
        {32950000u, 33050000u, 0u, 0x82u, 1u, 0x04u}, /* 33.0 MHz BPF + VCO */
    };

    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        rf_shift_model_t stock = { .tx_lpf_mask = 0x20u, .ctrl_byte2 = 0x07u };
        rf_shift_model_t patched = { .tx_lpf_mask = 0x20u, .ctrl_byte2 = 0x07u };
        vfo_restore_state4(&stock, cases[i].below_hz);
        vfo_restore_state4(&patched, cases[i].below_hz);

        /* Stock leaves latched_bytes stale across the boundary. */
        scope_bin_tune(&stock, cases[i].above_hz, false);
        assert((stock.latched_bytes[0] & 0x01u) == cases[i].below_b0_lo);
        assert(stock.latched_bytes[1] == cases[i].below_b1);
        assert(stock.latch_count == 1u);

        /* Patched immediately updates latched_bytes across the boundary. */
        scope_bin_tune(&patched, cases[i].above_hz, true);
        assert(patched.latched_bytes[0] == (uint8_t)(0x20u | cases[i].above_b0_lo));
        assert(patched.latched_bytes[1] == cases[i].above_b1);
        assert(patched.latched_bytes[2] == 0x07u);
        assert(patched.latch_count == 2u);
    }
}

int main(void) {
    test_vco_boundary_13_9_mhz_and_restore();
    test_rx_bpf_and_combined_boundaries();
    puts("scope-band-switch host tests passed");
    return 0;
}
