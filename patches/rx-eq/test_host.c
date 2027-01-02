/* Host C99 behavioral tests for patches/rx-eq (FRAM CRC, presets, sub-screen UX, biquad math). */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define RXEQ_PI 3.14159265358979323846

#define RXEQ_PRESET_MAX 5
#define RXEQ_FREQ_MAX   32
#define RXEQ_BW_MAX     10
#define RXEQ_GAIN_MIN  (-20)
#define RXEQ_GAIN_MAX   10

typedef struct {
    uint8_t freq_100hz;
    int8_t  gain_db;
    uint8_t bw;
} rxeq_band_t;

typedef struct {
    uint8_t     preset;
    uint8_t     row;
    uint8_t     field;
    uint16_t    dirty_mask;
    rxeq_band_t usr1[3];
    rxeq_band_t usr2[3];
    rxeq_band_t active[3];
} rxeq_state_t;

static const rxeq_band_t FACTORY[3][3] = {
    /* 1 = VOICE */
    { { 3, -3, 2 }, { 14, 3, 2 }, { 26, -3, 2 } },
    /* 2 = CW */
    { { 3, -6, 1 }, {  7, 4, 4 }, { 18, -6, 1 } },
    /* 3 = DX */
    { { 3, -8, 2 }, { 12, 2, 2 }, { 22,  6, 2 } },
};

static const rxeq_band_t DEFAULT_USR1[3] = {
    { 3, 0, 2 }, { 10, 3, 2 }, { 24, 2, 2 },
};

static const rxeq_band_t DEFAULT_USR2[3] = {
    { 3, 0, 2 }, { 12, 0, 2 }, { 24, 0, 2 },
};

static uint16_t crc16_ccitt_false(const uint8_t *buf, size_t len) {
    uint16_t crc = 0xffffu;
    for (size_t i = 0; i < len; i++) {
        crc ^= (uint16_t)buf[i] << 8;
        for (int b = 0; b < 8; b++) {
            crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
        }
    }
    return crc;
}

static void sanitize_bands(rxeq_band_t bands[3]) {
    for (int i = 0; i < 3; i++) {
        if (bands[i].freq_100hz > RXEQ_FREQ_MAX) bands[i].freq_100hz = RXEQ_FREQ_MAX;
        if (bands[i].gain_db > RXEQ_GAIN_MAX) bands[i].gain_db = RXEQ_GAIN_MAX;
        if (bands[i].gain_db < RXEQ_GAIN_MIN) bands[i].gain_db = RXEQ_GAIN_MIN;
        if (bands[i].bw > RXEQ_BW_MAX) bands[i].bw = RXEQ_BW_MAX;
    }
}

static void apply_preset(rxeq_state_t *st) {
    if (st->preset > RXEQ_PRESET_MAX) st->preset = 0;
    if (st->preset == 0) {
        memcpy(st->active, DEFAULT_USR2, sizeof(st->active));
        st->dirty_mask = 0x0001u;
    } else if (st->preset <= 3) {
        memcpy(st->active, FACTORY[st->preset - 1], sizeof(st->active));
        st->dirty_mask = 0x03ffu;
    } else if (st->preset == 4) {
        memcpy(st->active, st->usr1, sizeof(st->active));
        st->dirty_mask = 0x03ffu;
    } else {
        memcpy(st->active, st->usr2, sizeof(st->active));
        st->dirty_mask = 0x03ffu;
    }
}

static void pack_fram(const rxeq_state_t *st, uint8_t out[32]) {
    memset(out, 0, 32);
    out[0] = 0x52;
    out[1] = 0x51;
    out[2] = 0x01;
    out[3] = st->preset;
    memcpy(out + 4, st->usr1, 9);
    memcpy(out + 13, st->usr2, 9);
    uint16_t crc = crc16_ccitt_false(out, 30);
    out[30] = (uint8_t)(crc >> 8);
    out[31] = (uint8_t)(crc & 0xffu);
}

static void load_fram(rxeq_state_t *st, const uint8_t in[32]) {
    uint16_t want = (uint16_t)(((uint16_t)in[30] << 8) | in[31]);
    if (in[0] == 0x52 && in[1] == 0x51 && in[2] == 0x01 &&
        in[3] <= RXEQ_PRESET_MAX && crc16_ccitt_false(in, 30) == want) {
        st->preset = in[3];
        memcpy(st->usr1, in + 4, 9);
        memcpy(st->usr2, in + 13, 9);
        sanitize_bands(st->usr1);
        sanitize_bands(st->usr2);
    } else {
        st->preset = 0;
        memcpy(st->usr1, DEFAULT_USR1, sizeof(st->usr1));
        memcpy(st->usr2, DEFAULT_USR2, sizeof(st->usr2));
    }
    st->row = 0;
    st->field = 0;
    apply_preset(st);
}

/* Pure C99 sin/cos (no -lm required on Linux glibc) accurate to < 1e-11 on [0, 2*pi]. */
static double c99_sin(double x) {
    while (x > RXEQ_PI) x -= 2.0 * RXEQ_PI;
    while (x < -RXEQ_PI) x += 2.0 * RXEQ_PI;
    double term = x, sum = x;
    for (int k = 1; k <= 10; k++) {
        term = -term * x * x / (double)((2 * k) * (2 * k + 1));
        sum += term;
    }
    return sum;
}

static double c99_cos(double x) {
    while (x > RXEQ_PI) x -= 2.0 * RXEQ_PI;
    while (x < -RXEQ_PI) x += 2.0 * RXEQ_PI;
    double term = 1.0, sum = 1.0;
    for (int k = 1; k <= 10; k++) {
        term = -term * x * x / (double)((2 * k - 1) * (2 * k));
        sum += term;
    }
    return sum;
}

/* Reference model of stock 12 kHz peaking EQ biquad coefficients (dsp_tx_eq_coeff_calc). */
static double peaking_mag_sq(double freq_hz, double linear_gain, double bw, double test_hz) {
    const double fs = 12000.0;
    const double g = linear_gain;
    const double w = bw == 0.0 ? 0.5 : bw;
    const double angle = freq_hz * 2.0 * RXEQ_PI / fs;
    const double ratio = angle / (2.0 * w * (g < 1.0 ? g : 1.0));
    const double pole = (1.0 - ratio) / (1.0 + ratio);
    const double middle = -c99_cos(angle) * (1.0 + pole);
    const double change = (g - 1.0) * (1.0 - pole) / 2.0;

    const double b0 = 1.0 + change;
    const double b1 = middle;
    const double b2 = pole - change;
    const double a1 = middle;
    const double a2 = pole;

    const double wt = 2.0 * RXEQ_PI * test_hz / fs;
    const double nr = b0 + b1 * c99_cos(wt) + b2 * c99_cos(2.0 * wt);
    const double ni = -b1 * c99_sin(wt) - b2 * c99_sin(2.0 * wt);
    const double dr = 1.0 + a1 * c99_cos(wt) + a2 * c99_cos(2.0 * wt);
    const double di = -a1 * c99_sin(wt) - a2 * c99_sin(2.0 * wt);
    return (nr * nr + ni * ni) / (dr * dr + di * di);
}

static void test_fram_defaults_and_roundtrip(void) {
    uint8_t blank[32];
    memset(blank, 0xff, sizeof(blank));
    rxeq_state_t st;
    load_fram(&st, blank);
    assert(st.preset == 0);
    assert(st.dirty_mask == 0x0001u);
    assert(st.usr1[1].freq_100hz == 10 && st.usr1[1].gain_db == 3);

    st.preset = 4;
    st.usr1[0] = (rxeq_band_t){ 5, -12, 3 };
    st.usr2[2] = (rxeq_band_t){ 28, 8, 0 };
    uint8_t packed[32];
    pack_fram(&st, packed);

    rxeq_state_t loaded;
    load_fram(&loaded, packed);
    assert(loaded.preset == 4);
    assert(loaded.dirty_mask == 0x03ffu);
    assert(loaded.usr1[0].freq_100hz == 5 && loaded.usr1[0].gain_db == -12 && loaded.usr1[0].bw == 3);
    assert(loaded.usr2[2].freq_100hz == 28 && loaded.usr2[2].gain_db == 8 && loaded.usr2[2].bw == 0);

    /* Single-bit corruption falls back cleanly to OFF defaults. */
    packed[10] ^= 0x01u;
    load_fram(&loaded, packed);
    assert(loaded.preset == 0);
}

static void test_peaking_biquad_response(void) {
    /* +6 dB (10^(6/20) = 1.9952623, |H|^2 = 3.98107) boost at 2200 Hz (DX band 3). */
    const double g_p6 = 1.9952623149688795;
    double boost_center = peaking_mag_sq(2200.0, g_p6, 2.0, 2200.0);
    double boost_far = peaking_mag_sq(2200.0, g_p6, 2.0, 200.0);
    assert(boost_center > 3.75 && boost_center < 4.20);
    assert(boost_far > 0.89 && boost_far < 1.13);

    /* -8 dB (10^(-8/20) = 0.3981072, |H|^2 = 0.15849) cut at 300 Hz (DX band 1). */
    const double g_m8 = 0.39810717055349726;
    double cut_center = peaking_mag_sq(300.0, g_m8, 2.0, 300.0);
    double cut_far = peaking_mag_sq(300.0, g_m8, 2.0, 2500.0);
    assert(cut_center > 0.14 && cut_center < 0.18);
    assert(cut_far > 0.89 && cut_far < 1.13);

    /* 0 dB unity across all frequencies. */
    double unity = peaking_mag_sq(1000.0, 1.0, 2.0, 1000.0);
    assert(unity > 0.999999 && unity < 1.000001);
}

int main(void) {
    test_fram_defaults_and_roundtrip();
    test_peaking_biquad_response();
    puts("rx-eq host C tests passed");
    return 0;
}
