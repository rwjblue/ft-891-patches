/*
 * FT-891 MAIN 01-10: Progressive Main VFO Dial Acceleration (patches/vfo-accel)
 *
 * Original reference model (MIT). Mirrors the exact integer arithmetic,
 * hysteresis state machine, caps, context invalidation, and FRAM record
 * encoding implemented in entry.s for Menu 19-15 (VFO ACCEL / CAT EX1915).
 */
#ifndef FT891_VFO_ACCEL_H
#define FT891_VFO_ACCEL_H

#include <stdbool.h>
#include <stdint.h>

#define VA_TAG_MAGIC      0x56u /* 'V' */
#define VA_VER_CUR        0x01u
#define VA_IDLE_MS        80u
#define VA_MAX_EXTRA      16u
#define VA_MAX_BOOSTED    127u

/*
 * Cross-multiplied speed thresholds (all divided by 10 for exact 16-bit math):
 *   count / (dt / 1000) >= T  <=>  count * 100 >= (T / 10) * dt
 */
#define VA_SCALE_NUM      100u
#define VA_ENTER_2X_NUM   16u   /* 160 counts/s */
#define VA_ENTER_4X_NUM   36u   /* 360 counts/s */
#define VA_DROP_4X_NUM    27u   /* 270 counts/s */
#define VA_DROP_2X_NUM    12u   /* 120 counts/s */

typedef struct {
    uint8_t enabled;       /* 0 = OFF, 1 = ON */
    uint8_t tier;          /* 0 = 1x, 1 = 2x, 2 = 4x */
    uint8_t dir;           /* 0 = none, 1 = up, 2 = down */
    uint8_t hi2;           /* consecutive intervals >= 160 counts/s (0..2) */
    uint8_t hi4;           /* consecutive intervals >= 360 counts/s (0..2) */
    uint8_t dt_ms;         /* elapsed ms since last accepted report (0..80) */
    uint8_t ctx_valid;     /* 1 once post-step context snapshot is armed */
    uint8_t ctx_omode;     /* operating_mode & 0x0f */
    uint8_t ctx_vfo;       /* proc_eq_and_split_flags & 0x80 */
    uint8_t ctx_band;      /* vfo_band_indices */
    uint32_t ctx_hz;       /* active RX VFO frequency in Hz */
} va_model_t;

typedef struct {
    uint8_t omode;         /* RX VFO operating_mode & 0x0f */
    uint8_t vfo_sel;       /* proc_eq_and_split_flags & 0x80 */
    uint8_t band_indices;  /* vfo_band_indices */
    uint32_t rx_hz;        /* RX VFO frequency in Hz */
} va_context_t;

static inline void va_fram_encode(uint8_t enabled, uint8_t out[4]) {
    uint8_t val = enabled ? 1u : 0u;
    out[0] = VA_TAG_MAGIC;
    out[1] = VA_VER_CUR;
    out[2] = val;
    out[3] = (uint8_t)(~val);
}

static inline bool va_fram_decode(const uint8_t in[4], uint8_t *out_enabled) {
    if (in[0] != VA_TAG_MAGIC || in[1] != VA_VER_CUR || in[2] > 1u ||
        in[3] != (uint8_t)(~in[2])) {
        *out_enabled = 0u;
        return false;
    }
    *out_enabled = in[2];
    return true;
}

static inline void va_model_reset_history(va_model_t *m) {
    m->tier = 0u;
    m->dir = 0u;
    m->hi2 = 0u;
    m->hi4 = 0u;
    m->dt_ms = VA_IDLE_MS;
    m->ctx_valid = 0u;
}

static inline void va_model_init(va_model_t *m, uint8_t enabled) {
    m->enabled = enabled ? 1u : 0u;
    m->ctx_omode = 0u;
    m->ctx_vfo = 0u;
    m->ctx_band = 0u;
    m->ctx_hz = 0u;
    va_model_reset_history(m);
}

static inline bool va_context_matches(const va_model_t *m, const va_context_t *ctx) {
    if (!m->ctx_valid) return true;
    return m->ctx_omode == ctx->omode &&
           m->ctx_vfo == ctx->vfo_sel &&
           m->ctx_band == ctx->band_indices &&
           m->ctx_hz == ctx->rx_hz;
}

static inline void va_snapshot_context(va_model_t *m, const va_context_t *ctx) {
    m->ctx_omode = ctx->omode;
    m->ctx_vfo = ctx->vfo_sel;
    m->ctx_band = ctx->band_indices;
    m->ctx_hz = ctx->rx_hz;
    m->ctx_valid = 1u;
}

/* Accumulate one main-loop pass's scheduler elapsed ms (0..255), saturating at 80 ms. */
static inline void va_model_tick(va_model_t *m, uint8_t elapsed_ms, bool eligible, const va_context_t *ctx) {
    uint16_t sum = (uint16_t)m->dt_ms + (uint16_t)elapsed_ms;
    if (sum >= VA_IDLE_MS) {
        m->dt_ms = VA_IDLE_MS;
        va_model_reset_history(m);
    } else {
        m->dt_ms = (uint8_t)sum;
    }
    if (!m->enabled || !eligible || (ctx && !va_context_matches(m, ctx))) {
        va_model_reset_history(m);
    }
}

/*
 * Process one accepted physical main-dial report of magnitude `count` (1..255)
 * and direction `dir` (1 = up, 2 = down). Returns the step magnitude to pass
 * to vfo_rx_step_by_dial. Never truncates an unboosted count or ambiguous 0x80.
 */
static inline uint8_t va_model_step(va_model_t *m, uint8_t count, uint8_t dir,
                                    bool eligible, const va_context_t *ctx) {
    if (!m->enabled || !eligible || (dir != 1u && dir != 2u)) {
        va_model_reset_history(m);
        return count;
    }
    if (ctx && !va_context_matches(m, ctx)) {
        va_model_reset_history(m);
    }
    /* Zero or ambiguous 8-bit encoder delta (>= 128): leave stock untouched and reset. */
    if (count == 0u || count >= 128u) {
        va_model_reset_history(m);
        return count;
    }

    uint8_t dt = m->dt_ms;
    /* First movement, reversal, zero/invalid interval, or >= 80 ms idle: 1x & restart history. */
    if (m->dir == 0u || m->dir != dir || dt == 0u || dt >= VA_IDLE_MS) {
        m->tier = 0u;
        m->hi2 = 0u;
        m->hi4 = 0u;
        m->dir = dir;
        m->dt_ms = 0u;
        return count;
    }

    uint16_t rate_lhs = (uint16_t)count * VA_SCALE_NUM;
    uint16_t th_enter_2x = (uint16_t)dt * VA_ENTER_2X_NUM;
    uint16_t th_enter_4x = (uint16_t)dt * VA_ENTER_4X_NUM;
    uint16_t th_drop_4x  = (uint16_t)dt * VA_DROP_4X_NUM;
    uint16_t th_drop_2x  = (uint16_t)dt * VA_DROP_2X_NUM;

    if (rate_lhs >= th_enter_2x) {
        if (m->hi2 < 2u) m->hi2++;
    } else {
        m->hi2 = 0u;
    }
    if (rate_lhs >= th_enter_4x) {
        if (m->hi4 < 2u) m->hi4++;
    } else {
        m->hi4 = 0u;
    }

    if (m->tier == 0u) {
        if (m->hi4 >= 2u) {
            m->tier = 2u;
        } else if (m->hi2 >= 2u) {
            m->tier = 1u;
        }
    } else if (m->tier == 1u) {
        if (rate_lhs < th_drop_2x) {
            m->tier = 0u;
        } else if (m->hi4 >= 2u) {
            m->tier = 2u;
        }
    } else { /* tier == 2 (4x) */
        if (rate_lhs < th_drop_2x) {
            m->tier = 0u;
        } else if (rate_lhs < th_drop_4x) {
            m->tier = 1u;
        }
    }

    m->dt_ms = 0u;

    uint16_t extra = 0u;
    if (m->tier == 1u) {
        extra = count;
    } else if (m->tier == 2u) {
        extra = (uint16_t)count * 3u;
    }
    if (extra > VA_MAX_EXTRA) {
        extra = VA_MAX_EXTRA;
    }
    uint16_t total = (uint16_t)count + extra;
    if (total > VA_MAX_BOOSTED) {
        total = VA_MAX_BOOSTED;
    }
    return (uint8_t)total;
}

#endif /* FT891_VFO_ACCEL_H */
