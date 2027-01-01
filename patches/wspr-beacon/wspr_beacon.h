/*
 * Standalone WSPR-2 Beacon host C99 reference model (patches/wspr-beacon).
 *
 * Original clean-room implementation (MIT). Mirrors the H8SX assembly
 * firmware for:
 *   - Standard Type 1 WSPR-2 encoding (callsign + 4-char Maidenhead + dBm -> 162 symbols)
 *   - 3-step Bresenham symbol timing (682 / 683 / 683 ms = exact 8192/12000 s)
 *   - AD9834 DDS2 28-bit tuning word delta magnitudes (0 / 11 / 23 / 34 LSBs at
 *     34.5 MHz, subtracted from DDS2_BASE for upright +1.4648 Hz RF steps across
 *     the high-side 1st TX mixer)
 *   - Band lookup table (160m..6m) and CW CH5 "CALL GRID" parser
 *   - Duty-cycle scheduler and beacon state machine
 */
#ifndef FT891_WSPR_BEACON_H
#define FT891_WSPR_BEACON_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define WSPR_NUM_SYMBOLS      162u
#define WSPR_PACKED_BYTES     41u   /* ceil(162 * 2 / 8) */
#define WSPR_POLY1            0xF2D05351u
#define WSPR_POLY2            0xE4613C47u
#define WSPR_DDS2_CLK_HZ      34500000.0
#define WSPR_DDS2_BASE_WORD   0x003293A2u /* 426,000 Hz @ 34.5 MHz 28-bit AD9834 */

/* AD9834 DDS2 LSB delta magnitudes subtracted from DDS2_BASE (high-side 1st TX
 * mixer inverts 1st IF: DDS2_BASE - delta -> +0, +1.4648, +2.9297, +4.3945 Hz RF). */
static const uint8_t WSPR_TONE_DELTAS[4] = { 0u, 11u, 23u, 34u };

/* Official 162-bit WSPR-2 sync vector (packed LSB-first per byte, 21 bytes). */
static const uint8_t WSPR_SYNC_BITS[162] = {
    1,1,0,0,0,0,0,0,1,0,0,0,1,1,1,0,0,0,1,0,0,1,0,1,1,1,1,0,0,0,0,0,
    0,0,1,0,0,1,0,1,0,0,0,0,0,0,1,0,1,1,0,0,1,1,0,1,0,0,0,1,1,0,1,0,
    0,0,0,1,1,0,1,0,1,0,1,0,1,0,0,1,0,0,1,0,1,1,0,0,0,1,1,0,1,0,1,0,
    0,0,1,0,0,0,0,0,1,0,0,1,0,0,1,1,1,0,1,1,0,0,1,1,0,1,0,0,0,1,1,1,
    0,0,0,0,0,1,0,1,0,0,1,1,0,0,0,0,0,0,0,1,1,0,1,0,1,1,0,0,0,1,1,0,
    0,0
};

typedef struct {
    uint32_t low_hz;
    uint32_t high_hz;
    uint32_t tx_center_hz; /* USB dial + 1500 Hz */
    const char *name;
} wspr_band_t;

static const wspr_band_t WSPR_BANDS[11] = {
    {  1800000u,  2000000u,  1838100u, "160m" },
    {  3500000u,  4000000u,  3570100u, "80m"  },
    {  5250000u,  5410000u,  5366200u, "60m"  },
    {  7000000u,  7300000u,  7040100u, "40m"  },
    { 10100000u, 10150000u, 10140200u, "30m"  },
    { 14000000u, 14350000u, 14097100u, "20m"  },
    { 18068000u, 18168000u, 18106100u, "17m"  },
    { 21000000u, 21450000u, 21096100u, "15m"  },
    { 24890000u, 24990000u, 24926100u, "12m"  },
    { 28000000u, 29700000u, 28126100u, "10m"  },
    { 50000000u, 54000000u, 50294500u, "6m"   },
};

/* Duty-cycle slot periods (1 TX every N 2-minute slots). */
static const uint8_t WSPR_DUTY_PERIODS[5] = { 5u, 4u, 3u, 2u, 1u };

/* Menu 19-20 power enum -> watts / WSPR dBm. */
static const uint8_t WSPR_PWR_WATTS[2] = { 5u, 10u };
static const uint8_t WSPR_PWR_DBM[2]   = { 37u, 40u };

/* Menu 19-22 frequency offset enum (0..8) -> signed Hz around center (+1500 Hz); 9 = RANDOM. */
#define WSPR_FREQ_OFFSET_RANDOM 9u
static const int8_t WSPR_FREQ_OFFSETS_HZ[9] = {
    -80, -60, -40, -20, 0, 20, 40, 60, 80
};

/* Menu 19-24 band-hop presets (11-bit masks: bits 0..10 = 160m..6m). */
#define WSPR_BAND_MASK_ALL      0x07FFu
#define WSPR_DEFAULT_CUSTOM_MASK 0x02A8u /* 40m, 20m, 15m, 10m */
static const uint16_t WSPR_BAND_PRESET_MASKS[8] = {
    0x0000u, /* 0: CURRENT (single-band active VFO) */
    0x02A8u, /* 1: 40-10 EFHW (40, 20, 15, 10m) */
    0x03F8u, /* 2: 40-10 ALL  (40, 30, 20, 17, 15, 12, 10m) */
    0x02AAu, /* 3: 80-10 EFHW (80, 40, 20, 15, 10m) */
    0x03FAu, /* 4: 80-10 ALL  (80, 40, 30, 20, 17, 15, 12, 10m) */
    0x03E0u, /* 5: DAY HF     (20, 17, 15, 12, 10m) */
    0x003Au, /* 6: NIGHT HF   (80, 40, 30, 20m) */
    0x02A8u, /* 7: CUSTOM     (uses persisted cfg_mask) */
};

/* 4-character band labels for multi-band top-center banners ("W20M 0:45 ", "W20M TX004"). */
static const char WSPR_BAND_TAGS[11][4] = {
    {'W','1','6','0'}, {'W','8','0','M'}, {'W','6','0','M'}, {'W','4','0','M'},
    {'W','3','0','M'}, {'W','2','0','M'}, {'W','1','7','M'}, {'W','1','5','M'},
    {'W','1','2','M'}, {'W','1','0','M'}, {'W','6','M',' '},
};

static inline uint16_t wspr_lfsr_next(uint16_t *state) {
    uint16_t x = *state;
    if (x == 0u) x = 0xACE1u;
    uint16_t lsb = x & 1u;
    x >>= 1;
    if (lsb) x ^= 0xB400u;
    *state = x;
    return x;
}

static inline uint8_t wspr_popcount11(uint16_t mask) {
    mask &= WSPR_BAND_MASK_ALL;
    uint8_t c = 0u;
    while (mask != 0u) {
        c += (uint8_t)(mask & 1u);
        mask >>= 1;
    }
    return c;
}

/*
 * Select next band index (0..10) from eligible 11-bit mask, or 0xFF if empty.
 *   rand_mode == 0: sequential ascending from (cur_band + 1) % 11 (or 0 if cur_band >= 11)
 *   rand_mode != 0: LFSR random across eligible mask, avoiding back-to-back repeat when popcount >= 2
 */
static inline uint8_t wspr_select_next_band(uint16_t mask, uint8_t cur_band, bool rand_mode, uint16_t *lfsr) {
    mask &= WSPR_BAND_MASK_ALL;
    if (mask == 0u) return 0xFFu;
    if (!rand_mode) {
        uint8_t b = (cur_band < 11u) ? (uint8_t)((cur_band + 1u) % 11u) : 0u;
        for (uint8_t tries = 0u; tries < 11u; ++tries) {
            if (mask & (uint16_t)(1u << b)) return b;
            b = (uint8_t)((b + 1u) % 11u);
        }
        return 0xFFu;
    }
    uint16_t cand = mask;
    if (cur_band < 11u && wspr_popcount11(mask) >= 2u) {
        cand = (uint16_t)(mask & ~(uint16_t)(1u << cur_band));
    }
    uint8_t pop = wspr_popcount11(cand);
    uint8_t pick = (uint8_t)(wspr_lfsr_next(lfsr) % pop);
    for (uint8_t b = 0u; b < 11u; ++b) {
        if (cand & (uint16_t)(1u << b)) {
            if (pick == 0u) return b;
            pick--;
        }
    }
    return 0xFFu;
}

static inline int8_t wspr_pick_freq_offset_hz(uint8_t cfg_freq, uint16_t *lfsr) {
    if (cfg_freq == WSPR_FREQ_OFFSET_RANDOM) {
        return WSPR_FREQ_OFFSETS_HZ[wspr_lfsr_next(lfsr) % 9u];
    }
    if (cfg_freq > 8u) cfg_freq = 4u;
    return WSPR_FREQ_OFFSETS_HZ[cfg_freq];
}

static inline uint8_t wspr_char_code(char c) {
    if (c >= '0' && c <= '9') return (uint8_t)(c - '0');
    if (c >= 'A' && c <= 'Z') return (uint8_t)(c - 'A' + 10);
    if (c == ' ') return 36u;
    return 0xFFu;
}

static inline uint8_t wspr_parity32(uint32_t x) {
    x ^= x >> 16;
    x ^= x >> 8;
    x ^= x >> 4;
    x ^= x >> 2;
    x ^= x >> 1;
    return (uint8_t)(x & 1u);
}

static inline uint8_t wspr_bitrev8(uint8_t x) {
    uint8_t r = 0u;
    for (int i = 0; i < 8; ++i) {
        r = (uint8_t)((r << 1) | (x & 1u));
        x >>= 1;
    }
    return r;
}

/*
 * Normalize raw callsign (1..6 chars, already upper-cased, trimmed) into a
 * 6-char WSPR buffer with the callsign digit aligned to index 2.
 * Returns true if valid Type 1 WSPR callsign.
 */
static inline bool wspr_normalize_callsign(const char *raw, size_t len, char out6[6]) {
    if (len < 3u || len > 6u) return false;
    char tmp[6];
    for (size_t i = 0; i < len; ++i) {
        char c = raw[i];
        if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
        if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z'))) return false;
        tmp[i] = c;
    }
    /* Standard WSPR Type 1 callsign has a digit at index 1 or index 2 (if both
     * index 1 and index 2 are digits, e.g., "2E0ABC" has digit at 0 and 2,
     * "K12ABC" isn't standard; check index 2 first when len >= 3, wait:
     * for "3DA0..." digit is at 3 (not Type 1); for "A1B" len=3 digit is at 1;
     * for "K1JT" len=4 digit is at 1; for "KD2ABC" len=6 digit is at 2;
     * for "2E0ABC" len=6 digit at 0 & 2 -> index 2!
     * Rule matching WSJT-X packcall: if tmp[2] is a digit AND (len == 6 || tmp[1] is not a digit),
     * wait: exact WSJT-X packcall rule:
     *   if tmp[1] is a digit (and tmp[2] is NOT a digit): shift right by 1 (leading space)!
     *   else if tmp[2] is a digit: keep at index 2 (no leading space)!
     *   else invalid Type 1 callsign.
     */
    int shift = -1;
    if (tmp[1] >= '0' && tmp[1] <= '9' && !(tmp[2] >= '0' && tmp[2] <= '9')) {
        shift = 1;
    } else if (tmp[2] >= '0' && tmp[2] <= '9') {
        shift = 0;
    } else {
        return false;
    }
    if ((size_t)shift + len > 6u) return false;
    for (int i = 0; i < 6; ++i) out6[i] = ' ';
    for (size_t i = 0; i < len; ++i) out6[(size_t)shift + i] = tmp[i];

    /* Validate all 6 positions per WSPR Type 1 rules:
     * [0]: '0'..'9', 'A'..'Z', or ' '
     * [1]: '0'..'9' or 'A'..'Z'
     * [2]: '0'..'9'
     * [3..5]: 'A'..'Z' or ' '
     */
    if (wspr_char_code(out6[0]) > 36u) return false;
    if (wspr_char_code(out6[1]) > 35u) return false;
    if (wspr_char_code(out6[2]) > 9u)  return false;
    for (int i = 3; i < 6; ++i) {
        if (!(out6[i] == ' ' || (out6[i] >= 'A' && out6[i] <= 'Z'))) return false;
    }
    return true;
}

static inline bool wspr_validate_grid(const char grid4[4], char out4[4]) {
    for (int i = 0; i < 4; ++i) {
        char c = grid4[i];
        if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
        out4[i] = c;
    }
    if (out4[0] < 'A' || out4[0] > 'R') return false;
    if (out4[1] < 'A' || out4[1] > 'R') return false;
    if (out4[2] < '0' || out4[2] > '9') return false;
    if (out4[3] < '0' || out4[3] > '9') return false;
    return true;
}

static inline bool wspr_validate_dbm(uint8_t dbm) {
    if (dbm > 60u) return false;
    uint8_t r = dbm % 10u;
    return (r == 0u || r == 3u || r == 7u);
}

/*
 * Pack Type 1 WSPR-2 message into N (28 bits) and M (22 bits), then run
 * K=32 rate-1/2 convolutional coding, bit-reversal interleaving, and sync merge.
 * Writes 162 symbols (0..3) into `symbols_out` and optionally 41 packed bytes.
 */
static inline bool wspr_encode(
    const char *call_raw, size_t call_len,
    const char grid_raw[4],
    uint8_t power_dbm,
    uint8_t symbols_out[WSPR_NUM_SYMBOLS],
    uint8_t packed_out[WSPR_PACKED_BYTES]
) {
    char c6[6];
    char g4[4];
    if (!wspr_normalize_callsign(call_raw, call_len, c6)) return false;
    if (!wspr_validate_grid(grid_raw, g4)) return false;
    if (!wspr_validate_dbm(power_dbm)) return false;

    uint32_t n = wspr_char_code(c6[0]);
    n = n * 36u + wspr_char_code(c6[1]);
    n = n * 10u + wspr_char_code(c6[2]);
    n = n * 27u + (uint32_t)(wspr_char_code(c6[3]) - 10u);
    n = n * 27u + (uint32_t)(wspr_char_code(c6[4]) - 10u);
    n = n * 27u + (uint32_t)(wspr_char_code(c6[5]) - 10u);

    uint32_t m1 = (179u - 10u * (uint32_t)(g4[0] - 'A') - (uint32_t)(g4[2] - '0')) * 180u
                + 10u * (uint32_t)(g4[1] - 'A') + (uint32_t)(g4[3] - '0');
    uint32_t m = m1 * 128u + (uint32_t)power_dbm + 64u;

    /* 81 input bits -> 162 convolutional channel bits */
    uint8_t conv[WSPR_NUM_SYMBOLS];
    uint32_t reg = 0u;
    for (uint32_t i = 0; i < 81u; ++i) {
        uint32_t bit = 0u;
        if (i < 28u) {
            bit = (n >> (27u - i)) & 1u;
        } else if (i < 50u) {
            bit = (m >> (21u - (i - 28u))) & 1u;
        }
        reg = (reg << 1) | bit;
        conv[2u * i]      = wspr_parity32(reg & WSPR_POLY1);
        conv[2u * i + 1u] = wspr_parity32(reg & WSPR_POLY2);
    }

    /* Bit-reversal interleave into 162 channel symbols */
    uint8_t inter[WSPR_NUM_SYMBOLS];
    uint32_t p = 0u;
    for (uint32_t i = 0; i < 256u && p < WSPR_NUM_SYMBOLS; ++i) {
        uint8_t j = wspr_bitrev8((uint8_t)i);
        if (j < WSPR_NUM_SYMBOLS) {
            inter[j] = conv[p++];
        }
    }

    if (packed_out) memset(packed_out, 0, WSPR_PACKED_BYTES);
    for (uint32_t k = 0; k < WSPR_NUM_SYMBOLS; ++k) {
        uint8_t sym = (uint8_t)(WSPR_SYNC_BITS[k] + 2u * inter[k]);
        if (symbols_out) symbols_out[k] = sym;
        if (packed_out) {
            packed_out[k >> 2] |= (uint8_t)((sym & 3u) << ((k & 3u) * 2u));
        }
    }
    return true;
}

static inline uint8_t wspr_unpack_symbol(const uint8_t packed[WSPR_PACKED_BYTES], uint8_t idx) {
    return (uint8_t)((packed[idx >> 2] >> ((idx & 3u) * 2u)) & 3u);
}

/* 3-step Bresenham symbol duration in ms: 682, 683, 683 -> 2048 ms / 3 symbols. */
static inline uint16_t wspr_symbol_duration_ms(uint8_t phase) {
    return (phase == 0u) ? 682u : 683u;
}

/* Look up band index (0..10) for a given VFO frequency in Hz, or -1 if out of bands. */
static inline int wspr_find_band(uint32_t freq_hz) {
    for (int i = 0; i < 11; ++i) {
        if (freq_hz >= WSPR_BANDS[i].low_hz && freq_hz <= WSPR_BANDS[i].high_hz) {
            return i;
        }
    }
    return -1;
}

/* Parse "CALL GRID" (e.g. from CW CH5 text memory or CAT BMC) into trimmed call+grid. */
static inline bool wspr_parse_call_grid(
    const char *text, size_t max_len,
    char call_out[6], size_t *call_len_out,
    char grid_out[4]
) {
    size_t pos = 0u;
    while (pos < max_len && (text[pos] == ' ' || text[pos] == '\0')) pos++;
    size_t cstart = pos;
    while (pos < max_len && text[pos] != ' ' && text[pos] != ',' && text[pos] != '\0' && text[pos] != '}' && text[pos] != ';') {
        pos++;
    }
    size_t clen = pos - cstart;
    if (clen < 3u || clen > 6u) return false;
    while (pos < max_len && (text[pos] == ' ' || text[pos] == ',')) pos++;
    if (pos + 4u > max_len) return false;
    char norm6[6];
    char g4[4];
    if (!wspr_normalize_callsign(text + cstart, clen, norm6)) return false;
    if (!wspr_validate_grid(text + pos, g4)) return false;
    /* Ensure no trailing garbage right after grid4 (must be space/NUL/}/; or end) */
    if (pos + 4u < max_len) {
        char trail = text[pos + 4u];
        if (trail != ' ' && trail != '\0' && trail != '}' && trail != ';') return false;
    }
    for (size_t i = 0; i < clen; ++i) {
        char c = text[cstart + i];
        if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
        call_out[i] = c;
    }
    for (size_t i = clen; i < 6u; ++i) call_out[i] = ' ';
    *call_len_out = clen;
    memcpy(grid_out, g4, 4u);
    return true;
}

#endif
