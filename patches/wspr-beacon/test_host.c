/* Host C99 unit tests for patches/wspr-beacon (WSPR-2 protocol, timing, DDS2, parser). */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#include "patches/wspr-beacon/wspr_beacon.h"

/* Packed 41-byte (162 x 2-bit) reference vectors verified against WSJT-X wsprd. */
static const uint8_t REF_N1RWJ_FN41_37[WSPR_PACKED_BYTES] = {
    0x2f, 0x88, 0x89, 0x9d, 0x3a, 0x4c, 0x9f, 0x20, 0xb8, 0xee,
    0x82, 0xb8, 0xad, 0x6f, 0x62, 0x91, 0x6a, 0x19, 0x9b, 0x69,
    0x1a, 0x2d, 0x94, 0x91, 0x32, 0x80, 0xe9, 0x72, 0x79, 0x58,
    0x26, 0xfc, 0x2a, 0x66, 0x5a, 0xa8, 0x4a, 0xb9, 0x85, 0xb4,
    0x02
};

static const uint8_t REF_K1JT_FN20_30[WSPR_PACKED_BYTES] = {
    0x2f, 0xa2, 0xa9, 0x1f, 0xba, 0x4c, 0x9d, 0x28, 0x98, 0xe4,
    0x2a, 0xb0, 0x2d, 0xcf, 0x40, 0x31, 0xc2, 0xb3, 0x13, 0xc1,
    0x1a, 0x85, 0x94, 0xb3, 0xba, 0xaa, 0x41, 0x72, 0xd9, 0x52,
    0x26, 0x56, 0xa2, 0xec, 0x72, 0xa0, 0xca, 0x9b, 0x87, 0xb6,
    0x0a
};

static const uint8_t REF_KD2ABC_EM73_40[WSPR_PACKED_BYTES] = {
    0x07, 0x20, 0x8b, 0x9d, 0x10, 0xcc, 0x9f, 0x00, 0xb2, 0x6e,
    0xa2, 0x98, 0x0f, 0x4d, 0xe0, 0x11, 0xc8, 0x39, 0x19, 0xc9,
    0xb0, 0x2f, 0x1e, 0x11, 0x32, 0x88, 0xeb, 0x70, 0xf1, 0x50,
    0x8c, 0x7e, 0x2a, 0x46, 0x7a, 0x80, 0x68, 0xb1, 0x25, 0x36,
    0x08
};

static const uint8_t REF_2E0ABC_IO91_37[WSPR_PACKED_BYTES] = {
    0x25, 0x02, 0xa3, 0xb5, 0x9a, 0x4e, 0x9d, 0x20, 0x38, 0x4e,
    0x0a, 0x90, 0x2f, 0x45, 0xe2, 0x9b, 0x48, 0x93, 0x99, 0x6b,
    0x10, 0x2f, 0x36, 0xb9, 0x18, 0x82, 0xc1, 0x7a, 0x79, 0x7a,
    0xae, 0xd4, 0x28, 0xe6, 0x58, 0xa8, 0x42, 0x99, 0x85, 0x94,
    0x00
};

static void assert_vector(const char *call, const char *grid, uint8_t dbm, const uint8_t ref[WSPR_PACKED_BYTES]) {
    uint8_t syms[WSPR_NUM_SYMBOLS];
    uint8_t packed[WSPR_PACKED_BYTES];
    assert(wspr_encode(call, strlen(call), grid, dbm, syms, packed));
    assert(memcmp(packed, ref, WSPR_PACKED_BYTES) == 0);
    for (uint8_t i = 0; i < WSPR_NUM_SYMBOLS; ++i) {
        assert(syms[i] <= 3u);
        assert((syms[i] & 1u) == WSPR_SYNC_BITS[i]);
        assert(wspr_unpack_symbol(packed, i) == syms[i]);
    }
}

static void test_wspr_vectors(void) {
    assert_vector("N1RWJ", "FN41", 37, REF_N1RWJ_FN41_37);
    assert_vector("n1rwj", "fn41", 37, REF_N1RWJ_FN41_37);
    assert_vector("K1JT", "FN20", 30, REF_K1JT_FN20_30);
    assert_vector("KD2ABC", "EM73", 40, REF_KD2ABC_EM73_40);
    assert_vector("2E0ABC", "IO91", 37, REF_2E0ABC_IO91_37);

    /* Reject malformed callsigns, grids, and power codes */
    uint8_t syms[WSPR_NUM_SYMBOLS];
    assert(!wspr_encode("AB", 2, "FN41", 37, syms, NULL));      /* too short */
    assert(!wspr_encode("N1RWJXX", 7, "FN41", 37, syms, NULL)); /* too long */
    assert(!wspr_encode("N1RW1", 5, "FN41", 37, syms, NULL));   /* digit in suffix */
    assert(!wspr_encode("ABCDE", 5, "FN41", 37, syms, NULL));   /* no digit */
    assert(!wspr_encode("N1RWJ", 5, "ZN41", 37, syms, NULL));   /* grid > R */
    assert(!wspr_encode("N1RWJ", 5, "FN4A", 37, syms, NULL));   /* non-digit grid */
    assert(!wspr_encode("N1RWJ", 5, "FN41", 38, syms, NULL));   /* invalid dBm */
    assert(!wspr_encode("N1RWJ", 5, "FN41", 63, syms, NULL));   /* dBm > 60 */
}

static void test_bresenham_and_dds2(void) {
    /* 162 symbols using 3-step Bresenham (682, 683, 683 ms) = exact 110,592 ms */
    uint32_t total_ms = 0;
    uint8_t phase = 0;
    for (uint32_t i = 0; i < WSPR_NUM_SYMBOLS; ++i) {
        total_ms += wspr_symbol_duration_ms(phase);
        phase = (uint8_t)((phase + 1u) % 3u);
    }
    assert(total_ms == 110592u);
    assert(phase == 0u);

    /* AD9834 DDS2 tone polarity & error <= 0.052 Hz (<= 3.55% of 1.46484375 Hz bin):
     * High-side 1st TX mixer: f_RF = f_1stLO - (69.000 MHz + 24 kHz + f_DDS2).
     * Subtracting WSPR_TONE_DELTAS[t] from DDS2_BASE steps RF upward by +1.4648 Hz * t. */
    const double bin_hz = 12000.0 / 8192.0;
    const double lsb_hz = WSPR_DDS2_CLK_HZ / 268435456.0;
    const double rf_base_hz = 14097100.0;
    const double lo1_hz = rf_base_hz + 69000000.0 + 24000.0 + (double)WSPR_DDS2_BASE_WORD * lsb_hz;
    for (unsigned t = 0; t < 4u; ++t) {
        uint32_t dds2_word = WSPR_DDS2_BASE_WORD - (uint32_t)WSPR_TONE_DELTAS[t];
        if (t > 0u) assert(dds2_word < WSPR_DDS2_BASE_WORD - (uint32_t)WSPR_TONE_DELTAS[t - 1u]);
        double f_if1 = 69000000.0 + 24000.0 + (double)dds2_word * lsb_hz;
        double f_rf = lo1_hz - f_if1;
        double ideal = rf_base_hz + (double)t * bin_hz;
        assert(fabs(f_rf - ideal) < 0.052);
    }
}

static void test_bands_and_parser(void) {
    assert(wspr_find_band(1836600u) == 0 && WSPR_BANDS[0].tx_center_hz == 1838100u);
    assert(wspr_find_band(3573000u) == 1 && WSPR_BANDS[1].tx_center_hz == 3570100u);
    assert(wspr_find_band(7074000u) == 3 && WSPR_BANDS[3].tx_center_hz == 7040100u);
    assert(wspr_find_band(10136000u) == 4 && WSPR_BANDS[4].tx_center_hz == 10140200u);
    assert(wspr_find_band(14074000u) == 5 && WSPR_BANDS[5].tx_center_hz == 14097100u);
    assert(wspr_find_band(50313000u) == 10 && WSPR_BANDS[10].tx_center_hz == 50294500u);
    assert(wspr_find_band(15000000u) == -1);
    assert(wspr_find_band(500000u) == -1);

    char c6[6], g4[4];
    size_t clen = 0;
    assert(wspr_parse_call_grid("N1RWJ FN41   }", 14, c6, &clen, g4));
    assert(clen == 5 && memcmp(c6, "N1RWJ ", 6) == 0 && memcmp(g4, "FN41", 4) == 0);

    assert(wspr_parse_call_grid("  k1jt,fn20", 11, c6, &clen, g4));
    assert(clen == 4 && memcmp(c6, "K1JT  ", 6) == 0 && memcmp(g4, "FN20", 4) == 0);

    assert(!wspr_parse_call_grid("N1RWJ FN41AB", 12, c6, &clen, g4)); /* 6-char grid rejected */
    assert(!wspr_parse_call_grid("CQ CQ DE N1RWJ", 14, c6, &clen, g4));
    assert(!wspr_parse_call_grid("   ", 3, c6, &clen, g4));
}

static void test_band_hopping_and_random_offset(void) {
    /* Preset bitmasks match documented bands */
    assert(WSPR_BAND_PRESET_MASKS[1] == ((1u << 3) | (1u << 5) | (1u << 7) | (1u << 9))); /* 40/20/15/10 */
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[1]) == 4u);
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[2]) == 7u); /* 40..10 ALL */
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[3]) == 5u); /* 80/40/20/15/10 */
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[4]) == 8u); /* 80..10 ALL */
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[5]) == 5u); /* DAY HF */
    assert(wspr_popcount11(WSPR_BAND_PRESET_MASKS[6]) == 4u); /* NIGHT HF */

    /* Sequential hopping cycles ascending across 40 -> 20 -> 15 -> 10 -> 40 */
    uint16_t lfsr = 0xACE1u;
    uint16_t efhw = WSPR_BAND_PRESET_MASKS[1];
    uint8_t b = wspr_select_next_band(efhw, 0xFFu, false, &lfsr);
    assert(b == 3u);
    b = wspr_select_next_band(efhw, b, false, &lfsr);
    assert(b == 5u);
    b = wspr_select_next_band(efhw, b, false, &lfsr);
    assert(b == 7u);
    b = wspr_select_next_band(efhw, b, false, &lfsr);
    assert(b == 9u);
    b = wspr_select_next_band(efhw, b, false, &lfsr);
    assert(b == 3u);

    /* Random hopping never repeats back-to-back and visits all enabled bands */
    uint16_t seen = 0u;
    uint8_t prev = 0xFFu;
    for (int i = 0; i < 64; ++i) {
        uint8_t nb = wspr_select_next_band(efhw, prev, true, &lfsr);
        assert(nb < 11u && (efhw & (1u << nb)));
        assert(nb != prev);
        seen |= (uint16_t)(1u << nb);
        prev = nb;
    }
    assert(seen == efhw);

    /* Single-band mask stays on that band even in RAND mode; empty returns 0xFF */
    assert(wspr_select_next_band(1u << 5, 5u, true, &lfsr) == 5u);
    assert(wspr_select_next_band(0u, 5u, false, &lfsr) == 0xFFu);

    /* Random TX frequency offset covers all 9 slots (-80..+80 Hz in 20 Hz steps) */
    uint16_t off_seen = 0u;
    for (int i = 0; i < 128; ++i) {
        int8_t hz = wspr_pick_freq_offset_hz(WSPR_FREQ_OFFSET_RANDOM, &lfsr);
        assert(hz >= -80 && hz <= 80 && (hz % 20 == 0));
        off_seen |= (uint16_t)(1u << ((hz + 80) / 20));
    }
    assert(off_seen == 0x01FFu);
    assert(wspr_pick_freq_offset_hz(4u, &lfsr) == 0);
}

int main(void) {
    test_wspr_vectors();
    test_bresenham_and_dds2();
    test_bands_and_parser();
    test_band_hopping_and_random_offset();
    printf("wspr-beacon host C tests passed\n");
    return 0;
}
