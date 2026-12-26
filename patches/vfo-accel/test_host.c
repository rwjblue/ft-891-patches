/*
 * Host behavioral unit tests for patches/vfo-accel (Menu 19-15 VFO ACCEL).
 * Original code (MIT).
 */
#include <assert.h>
#include <stdio.h>
#include "vfo_accel.h"

static void test_fram_record(void) {
    uint8_t rec[4];
    uint8_t out = 99;

    va_fram_encode(0, rec);
    assert(rec[0] == 0x56 && rec[1] == 0x01 && rec[2] == 0x00 && rec[3] == 0xff);
    assert(va_fram_decode(rec, &out) && out == 0);

    va_fram_encode(1, rec);
    assert(rec[0] == 0x56 && rec[1] == 0x01 && rec[2] == 0x01 && rec[3] == 0xfe);
    assert(va_fram_decode(rec, &out) && out == 1);

    /* Erased / corrupt records fall back cleanly to OFF (0). */
    uint8_t erased[4] = {0xff, 0xff, 0xff, 0xff};
    assert(!va_fram_decode(erased, &out) && out == 0);

    uint8_t bad_ver[4] = {0x56, 0x02, 0x01, 0xfe};
    assert(!va_fram_decode(bad_ver, &out) && out == 0);

    uint8_t bad_val[4] = {0x56, 0x01, 0x02, 0xfd};
    assert(!va_fram_decode(bad_val, &out) && out == 0);

    uint8_t bad_comp[4] = {0x56, 0x01, 0x01, 0xff};
    assert(!va_fram_decode(bad_comp, &out) && out == 0);
}

static void test_reference_vectors(void) {
    va_model_t m;
    va_context_t ctx = {.omode = 1, .vfo_sel = 0, .band_indices = 0x05, .rx_hz = 14200000};

    /* Vector A: four +5 reports 20 ms apart -> 5, 5, 10, 10 (+300 Hz vs +200 Hz OFF). */
    va_model_init(&m, 1);
    uint8_t seq_a[4];
    for (int i = 0; i < 4; i++) {
        if (i > 0) va_model_tick(&m, 20, true, &ctx);
        seq_a[i] = va_model_step(&m, 5, 1, true, &ctx);
        ctx.rx_hz += (uint32_t)seq_a[i] * 10u;
        va_snapshot_context(&m, &ctx);
    }
    assert(seq_a[0] == 5 && seq_a[1] == 5 && seq_a[2] == 10 && seq_a[3] == 10);
    assert(ctx.rx_hz == 14200300u);

    /* Same sequence with OFF gives exact 5, 5, 5, 5 (+200 Hz). */
    ctx.rx_hz = 14200000u;
    va_model_init(&m, 0);
    for (int i = 0; i < 4; i++) {
        if (i > 0) va_model_tick(&m, 20, true, &ctx);
        uint8_t s = va_model_step(&m, 5, 1, true, &ctx);
        assert(s == 5);
        ctx.rx_hz += (uint32_t)s * 10u;
    }
    assert(ctx.rx_hz == 14200200u);

    /* Vector B: four +10 reports 20 ms apart -> 10, 10, 26, 26 (4x capped at +16 extra). */
    ctx.rx_hz = 7030000u;
    va_model_init(&m, 1);
    uint8_t seq_b[4];
    for (int i = 0; i < 4; i++) {
        if (i > 0) va_model_tick(&m, 20, true, &ctx);
        seq_b[i] = va_model_step(&m, 10, 2, true, &ctx);
        ctx.rx_hz -= (uint32_t)seq_b[i] * 10u;
        va_snapshot_context(&m, &ctx);
    }
    assert(seq_b[0] == 10 && seq_b[1] == 10 && seq_b[2] == 26 && seq_b[3] == 26);
    assert(ctx.rx_hz == 7030000u - 720u);
}

static void test_thresholds_hysteresis_and_caps(void) {
    va_model_t m;
    va_model_init(&m, 1);

    /* Slow turn: 2 counts per 20 ms = 100 counts/s (< 160) -> always 1x. */
    for (int i = 0; i < 8; i++) {
        if (i > 0) va_model_tick(&m, 20, true, NULL);
        assert(va_model_step(&m, 2, 1, true, NULL) == 2);
        assert(m.tier == 0);
    }

    /* Exact 160 counts/s boundary: 4 counts in 25 ms = 160.0 counts/s (4*100 == 16*25). */
    va_model_init(&m, 1);
    assert(va_model_step(&m, 4, 1, true, NULL) == 4); /* first */
    va_model_tick(&m, 25, true, NULL);
    assert(va_model_step(&m, 4, 1, true, NULL) == 4); /* 1st interval >= 160 -> still 1x */
    assert(m.tier == 0 && m.hi2 == 1);
    va_model_tick(&m, 25, true, NULL);
    assert(va_model_step(&m, 4, 1, true, NULL) == 8); /* 2nd interval >= 160 -> 2x */
    assert(m.tier == 1);

    /* Hold 2x at exact 120 counts/s: 3 counts in 25 ms = 120.0 (3*100 == 12*25). */
    va_model_tick(&m, 25, true, NULL);
    assert(va_model_step(&m, 3, 1, true, NULL) == 6);
    assert(m.tier == 1);

    /* Drop 2x -> 1x just below 120 counts/s: 3 counts in 26 ms = 115.4 (< 120). */
    va_model_tick(&m, 26, true, NULL);
    assert(va_model_step(&m, 3, 1, true, NULL) == 3);
    assert(m.tier == 0);

    /* Single fast interval interrupted by medium must NOT promote to 4x. */
    va_model_init(&m, 1);
    assert(va_model_step(&m, 4, 1, true, NULL) == 4);
    va_model_tick(&m, 10, true, NULL); /* 400 counts/s -> hi4=1, hi2=1 */
    assert(va_model_step(&m, 4, 1, true, NULL) == 4);
    va_model_tick(&m, 20, true, NULL); /* 200 counts/s -> hi4=0, hi2=2 -> 2x */
    assert(va_model_step(&m, 4, 1, true, NULL) == 8);
    assert(m.tier == 1 && m.hi4 == 0);
    va_model_tick(&m, 10, true, NULL); /* 400 counts/s -> hi4=1 -> still 2x */
    assert(va_model_step(&m, 4, 1, true, NULL) == 8);
    assert(m.tier == 1 && m.hi4 == 1);
    va_model_tick(&m, 10, true, NULL); /* 400 counts/s -> hi4=2 -> 4x */
    assert(va_model_step(&m, 4, 1, true, NULL) == 16);
    assert(m.tier == 2);

    /* Hold 4x at exact 270 counts/s: 27 counts in 100? Use 27*10=270: 27 counts in 100ms >= 80 idle;
       use 8 counts in 29 ms = 275.9 counts/s (800 >= 27*29=783) -> hold 4x. */
    va_model_tick(&m, 29, true, NULL);
    assert(va_model_step(&m, 8, 1, true, NULL) == 24); /* 8 + 16 cap */
    assert(m.tier == 2);

    /* Drop 4x -> 2x below 270 counts/s: 8 counts in 30 ms = 266.7 (800 < 810) -> 2x! */
    va_model_tick(&m, 30, true, NULL);
    assert(va_model_step(&m, 8, 1, true, NULL) == 16);
    assert(m.tier == 1);

    /* Sharp drop from 4x directly to 1x below 120 counts/s. */
    va_model_tick(&m, 10, true, NULL);
    (void)va_model_step(&m, 5, 1, true, NULL); /* 500 -> hi4=1 */
    va_model_tick(&m, 10, true, NULL);
    assert(va_model_step(&m, 5, 1, true, NULL) == 20); /* 500 -> 4x */
    assert(m.tier == 2);
    va_model_tick(&m, 50, true, NULL); /* 2 counts in 50 ms = 40 counts/s < 120 -> 1x */
    assert(va_model_step(&m, 2, 1, true, NULL) == 2);
    assert(m.tier == 0);

    /* Total cap at 127 without truncating unboosted counts, and ambiguous 128 untouched. */
    va_model_init(&m, 1);
    assert(va_model_step(&m, 120, 1, true, NULL) == 120);
    va_model_tick(&m, 20, true, NULL);
    assert(va_model_step(&m, 120, 1, true, NULL) == 120);
    va_model_tick(&m, 20, true, NULL);
    assert(va_model_step(&m, 120, 1, true, NULL) == 127); /* 120 + 16 capped to 127 */
    va_model_tick(&m, 20, true, NULL);
    assert(va_model_step(&m, 127, 1, true, NULL) == 127); /* never drops below stock 127 */
    va_model_tick(&m, 20, true, NULL);
    assert(va_model_step(&m, 128, 1, true, NULL) == 128); /* ambiguous 0x80 left stock + reset */
    assert(m.tier == 0 && m.dir == 0);
}

static void test_resets_idle_reversal_zero_dt_and_context(void) {
    va_model_t m;
    va_context_t ctx = {.omode = 2, .vfo_sel = 0, .band_indices = 0x03, .rx_hz = 7030000};

    /* Reach 2x, then reverse direction -> immediate 1x and history restarted. */
    va_model_init(&m, 1);
    (void)va_model_step(&m, 5, 1, true, &ctx);
    va_snapshot_context(&m, &ctx);
    va_model_tick(&m, 20, true, &ctx);
    (void)va_model_step(&m, 5, 1, true, &ctx);
    va_model_tick(&m, 20, true, &ctx);
    assert(va_model_step(&m, 5, 1, true, &ctx) == 10);
    assert(m.tier == 1);

    va_model_tick(&m, 20, true, &ctx);
    assert(va_model_step(&m, 5, 2, true, &ctx) == 5); /* reversal -> immediate 1x */
    assert(m.tier == 0 && m.dir == 2 && m.dt_ms == 0);

    /* Zero dt interval -> stock count and restart history. */
    va_model_tick(&m, 20, true, &ctx);
    (void)va_model_step(&m, 5, 2, true, &ctx);
    va_model_tick(&m, 20, true, &ctx);
    assert(va_model_step(&m, 5, 2, true, &ctx) == 10);
    assert(m.tier == 1);
    assert(va_model_step(&m, 5, 2, true, &ctx) == 5); /* dt == 0 -> stock & reset */
    assert(m.tier == 0);

    /* 79 ms stays active, 80 ms resets history even without dial movement. */
    va_model_init(&m, 1);
    (void)va_model_step(&m, 15, 1, true, &ctx);
    va_model_tick(&m, 79, true, &ctx);
    assert(m.dir == 1 && m.dt_ms == 79);
    assert(va_model_step(&m, 15, 1, true, &ctx) == 15); /* 15/0.079 = 189.8 >= 160 -> hi2=1 */
    assert(m.hi2 == 1);
    va_model_tick(&m, 40, true, &ctx);
    va_model_tick(&m, 40, true, &ctx); /* reaches 80 ms idle */
    assert(m.dt_ms == 80 && m.dir == 0 && m.tier == 0 && m.hi2 == 0);

    /* External retune (ctx_hz changes) resets history on tick. */
    va_model_init(&m, 1);
    (void)va_model_step(&m, 5, 1, true, &ctx);
    va_snapshot_context(&m, &ctx);
    va_model_tick(&m, 20, true, &ctx);
    (void)va_model_step(&m, 5, 1, true, &ctx);
    va_model_tick(&m, 20, true, &ctx);
    assert(va_model_step(&m, 5, 1, true, &ctx) == 10);
    assert(m.tier == 1);

    ctx.rx_hz += 50u; /* simulated CAT EU005; */
    va_model_tick(&m, 10, true, &ctx);
    assert(m.tier == 0 && m.dir == 0);
}

int main(void) {
    test_fram_record();
    test_reference_vectors();
    test_thresholds_hysteresis_and_caps();
    test_resets_idle_reversal_zero_dt_and_context();
    puts("PASS host C test: patches/vfo-accel/test_host.c");
    return 0;
}
