/*
 * Host C99 unit tests for patches/sotamat.
 *
 * Verifies:
 *   1. SOTAmāt 13-char Free Text formatting across 3..6 char callsigns & 1..4 char suffixes
 *   2. Bit-exact 79-symbol FT8 Type 0.0 Free Text output against WSJT-X `ft8code`
 *      reference vectors ("SM N1RWJ/1FDG", "S KA2VYS/1FDG", "STM AB6D/14CL", "S N1RWJ/1FDG")
 *   3. AD9834 DDS2 8-FSK tone quantization accuracy (<= 0.06 Hz on 6.25 Hz bins)
 *   4. Band lookup and FRAM checksum stability
 *   5. Optional --wav <path> mode to synthesize a 12 kHz PCM WAV using the exact
 *      AD9834 quantized frequencies & 160 ms symbols for end-to-end WSJT-X `jt9 --ft8` decode
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sotamat.h"

/* Zero-libm sin(x) for x in [0, 2*pi), accurate to < 1e-12 (no -lm needed). */
static double smat_sin(double x) {
    const double pi = 3.14159265358979323846;
    const double two_pi = 6.28318530717958647692;
    while (x > pi) x -= two_pi;
    while (x < -pi) x += two_pi;
    double sign = 1.0;
    if (x < 0.0) {
        x = -x;
        sign = -1.0;
    }
    if (x > 0.5 * pi) x = pi - x;
    double x2 = x * x;
    double term = x;
    double sum = x;
    for (int k = 1; k <= 7; k++) {
        term = -term * x2 / (double)((2 * k) * (2 * k + 1));
        sum += term;
    }
    return sign * sum;
}

static void assert_tones_match(const char *msg, const char *expected79) {
    char padded[13];
    memset(padded, ' ', sizeof(padded));
    size_t n = strlen(msg);
    assert(n <= 13u);
    memcpy(padded, msg, n);

    uint8_t tones[SMAT_SYMBOL_COUNT];
    assert(smat_encode_freetext(padded, tones));

    char actual[SMAT_SYMBOL_COUNT + 1];
    for (int i = 0; i < (int)SMAT_SYMBOL_COUNT; i++) {
        assert(tones[i] < 8u);
        actual[i] = (char)('0' + tones[i]);
    }
    actual[SMAT_SYMBOL_COUNT] = '\0';

    if (strcmp(actual, expected79) != 0) {
        fprintf(stderr, "FT8 tone mismatch for \"%s\":\n  actual:   %s\n  expected: %s\n",
                msg, actual, expected79);
        abort();
    }
}

static void write_ad9834_ft8_wav(const char *wav_path, const char *msg) {
    char padded[13];
    memset(padded, ' ', sizeof(padded));
    size_t n = strlen(msg);
    assert(n <= 13u);
    memcpy(padded, msg, n);

    uint8_t tones[SMAT_SYMBOL_COUNT];
    assert(smat_encode_freetext(padded, tones));

    const uint32_t sample_rate = 12000u;
    const uint32_t total_sec = 15u;
    const uint32_t total_samples = sample_rate * total_sec;
    const uint32_t lead_samples = sample_rate / 2u; /* 0.5 s offset inside 15 s slot */
    const uint32_t sym_samples = (sample_rate * SMAT_SYMBOL_MS) / 1000u; /* 1920 samples */
    const double lsb_hz = 34500000.0 / 268435456.0; /* 0.12852251529693604 Hz/LSB */
    const double base_hz = 1500.0;

    int16_t *pcm = (int16_t *)calloc(total_samples, sizeof(int16_t));
    assert(pcm != NULL);

    double phase = 0.0;
    const double two_pi = 6.28318530717958647692;
    const uint32_t ramp = 48u; /* 4 ms edge taper */

    for (uint32_t s = 0; s < SMAT_SYMBOL_COUNT; s++) {
        double freq = base_hz + (double)smat_dds2_tone_deltas[tones[s]] * lsb_hz;
        double dphase = two_pi * freq / (double)sample_rate;
        for (uint32_t i = 0; i < sym_samples; i++) {
            uint32_t idx = lead_samples + s * sym_samples + i;
            phase += dphase;
            if (phase >= two_pi) phase -= two_pi;
            double env = 1.0;
            if (s == 0 && i < ramp) env = (double)i / (double)ramp;
            if (s == SMAT_SYMBOL_COUNT - 1u && i >= sym_samples - ramp) {
                env = (double)(sym_samples - 1u - i) / (double)ramp;
            }
            pcm[idx] = (int16_t)(smat_sin(phase) * 20000.0 * env);
        }
    }

    FILE *fp = fopen(wav_path, "wb");
    assert(fp != NULL);
    uint32_t data_bytes = total_samples * 2u;
    uint32_t riff_size = 36u + data_bytes;
    uint8_t hdr[44] = {
        'R','I','F','F',
        (uint8_t)(riff_size), (uint8_t)(riff_size >> 8),
        (uint8_t)(riff_size >> 16), (uint8_t)(riff_size >> 24),
        'W','A','V','E',
        'f','m','t',' ', 16,0,0,0, 1,0, 1,0,
        (uint8_t)(sample_rate), (uint8_t)(sample_rate >> 8),
        (uint8_t)(sample_rate >> 16), (uint8_t)(sample_rate >> 24),
        (uint8_t)(sample_rate * 2u), (uint8_t)((sample_rate * 2u) >> 8),
        (uint8_t)((sample_rate * 2u) >> 16), (uint8_t)((sample_rate * 2u) >> 24),
        2,0, 16,0,
        'd','a','t','a',
        (uint8_t)(data_bytes), (uint8_t)(data_bytes >> 8),
        (uint8_t)(data_bytes >> 16), (uint8_t)(data_bytes >> 24),
    };
    assert(fwrite(hdr, 1, sizeof(hdr), fp) == sizeof(hdr));
    assert(fwrite(pcm, sizeof(int16_t), total_samples, fp) == total_samples);
    fclose(fp);
    free(pcm);
}

int main(int argc, char **argv) {
    if (argc == 3 && strcmp(argv[1], "--wav") == 0) {
        write_ad9834_ft8_wav(argv[2], "SM N1RWJ/1FDG");
        return 0;
    }

    /* 1. SOTAmāt formatting rules */
    char msg[14];
    msg[13] = '\0';
    assert(smat_format_message("N1RWJ", 5, "1FDG", 4, msg));
    assert(memcmp(msg, "SM N1RWJ/1FDG", 13) == 0);

    assert(smat_format_message("AB6D", 4, "14CL", 4, msg));
    assert(memcmp(msg, "STM AB6D/14CL", 13) == 0);

    assert(smat_format_message("KA2VYS", 6, "1FDG", 4, msg));
    assert(memcmp(msg, "S KA2VYS/1FDG", 13) == 0);

    assert(smat_format_message("K6A", 3, "9Z", 2, msg));
    assert(memcmp(msg, "STM K6A/9Z   ", 13) == 0);

    assert(!smat_format_message("AB", 2, "1FDG", 4, msg));     /* call too short */
    assert(!smat_format_message("ABCDEF", 6, "1FDG", 4, msg)); /* no digit */
    assert(!smat_format_message("N1RWJ", 5, "", 0, msg));      /* empty suffix */

    /* 2. Exact WSJT-X ft8code 79-symbol vectors */
    assert_tones_match(
        "SM N1RWJ/1FDG",
        "3140652201037113163347715665623003603140652005160627073154745270232660323140652");
    assert_tones_match(
        "S KA2VYS/1FDG",
        "3140652376534555410247733462423007263140652630770546332476511316340463243140652");
    assert_tones_match(
        "STM AB6D/14CL",
        "3140652203167153256652705247270006323140652254517773160257707155261471563140652");
    assert_tones_match(
        "S N1RWJ/1FDG",
        "3140652005504405612335454515623013273140652130234554257431063042210207143140652");
    assert_tones_match(
        "STM K6A/9Z",
        "3140652000001367152577226515750013763140652027030737041600750561651023723140652");

    /* 3. AD9834 DDS2 8-FSK tone polarity & accuracy (<= 0.5 LSB = 0.0643 Hz on +6.25 Hz RF bins):
     *    High-side 1st TX mixer: f_RF = f_1stLO - (69.000 MHz + 24 kHz + f_DDS2).
     *    Subtracting smat_dds2_tone_deltas[t] from DDS2_BASE steps RF upward by +6.25 Hz * t. */
    const double lsb_hz = 34500000.0 / 268435456.0;
    const uint32_t dds2_base = 0x003293a2u;
    const double rf_base_hz = 14075500.0;
    const double lo1_hz = rf_base_hz + 69000000.0 + 24000.0 + (double)dds2_base * lsb_hz;
    for (int t = 0; t < 8; t++) {
        uint32_t dds2_word = dds2_base - (uint32_t)smat_dds2_tone_deltas[t];
        if (t > 0) assert(dds2_word < dds2_base - (uint32_t)smat_dds2_tone_deltas[t - 1]);
        double f_if1 = 69000000.0 + 24000.0 + (double)dds2_word * lsb_hz;
        double f_rf = lo1_hz - f_if1;
        double want = rf_base_hz + (double)t * 6.25;
        double diff = f_rf - want;
        if (diff < 0.0) diff = -diff;
        assert(diff < 0.065);
    }

    /* 4. Band lookup */
    assert(smat_band_for_freq(14285000u) == 4); /* 20M */
    assert(smat_band_for_freq(7032000u) == 2);  /* 40M */
    assert(smat_band_for_freq(5357000u) == 1);  /* 60M */
    assert(smat_band_for_freq(1836600u) == -1); /* 160M not in 10-band table */

    /* 5. FRAM checksum stability */
    uint8_t rec[SMAT_FRAM_SIZE];
    memset(rec, 0, sizeof(rec));
    rec[0] = SMAT_FRAM_MAGIC_HI;
    rec[1] = SMAT_FRAM_MAGIC_LO;
    rec[2] = SMAT_FRAM_VERSION;
    uint16_t c1 = smat_fram_checksum(rec);
    rec[3] = 'N';
    uint16_t c2 = smat_fram_checksum(rec);
    assert(c1 != c2);

    printf("sotamat host C tests passed\n");
    return 0;
}
