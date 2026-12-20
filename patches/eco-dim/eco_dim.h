/*
 * Behavioral model for patches/eco-dim (MAIN 01-10 + PANEL 01-01).
 *
 * Implements:
 *   - FRAM persistence at 0x5b66..0x5b69: ['E', preset(0..4), flags(0), ~preset]
 *   - Timeout presets: OFF (0), 15s (1), 30s (2), 60s (3), 3m (4)
 *   - Two-stage inactivity curve:
 *       * T   idle -> Stage 1 (Dim): LCD & Key = min(user, 1), zero key-swallow
 *       * 2*T idle -> Stage 2 (Off): LCD & Key = 0% (via safe byte 170 bits 0..1),
 *                     TX/BUSY LED = user during TX, min(user, 1) during RX idle
 *   - Safe cross-board wire encoding (never sends nibble 0 to stock PANEL):
 *       * effective == 0 -> wire nibble 1 + matching bit in payload byte 170
 *         (bit 0 = LCD pwm_ch3, bit 1 = Key TMR1, bit 2 = TX/BUSY LED TMR0)
 *       * 02-01 (LCD Contrast) is never modified and remains 1..15
 *   - Smart wake matrix (independent 10 ms idle counter, never piggybacks on APO)
 *   - Stage 2 first-press swallow for front-panel action keys (0..15) only
 *   - Quick Dark/Wake toggle ([F]+[FAST] and TOOL:ECO) with Stage 1 double-toggle guard
 *   - PANEL companion PWM stop/restore keeping io_dadr0 == 0xff
 */
#ifndef FT891_ECO_DIM_H
#define FT891_ECO_DIM_H

#include <stdbool.h>
#include <stdint.h>

#define ECO_FRAM_MAGIC       0x45u /* 'E' */
#define ECO_PRESET_OFF       0u
#define ECO_PRESET_15S       1u
#define ECO_PRESET_30S       2u
#define ECO_PRESET_60S       3u
#define ECO_PRESET_3M        4u
#define ECO_PRESET_COUNT     5u

#define ECO_STAGE_ACTIVE     0u
#define ECO_STAGE_DIM        1u
#define ECO_STAGE_OFF        2u

#define ECO_FLAG_MANUAL_DARK 0x01u
#define ECO_FLAG_WAS_DIMMED  0x02u
#define ECO_FLAG_ENC_SEEDED  0x04u
#define ECO_FLAG_PWR_PREV    0x08u

#define ECO_OFF_BIT_LCD      0x01u
#define ECO_OFF_BIT_KEY      0x02u
#define ECO_OFF_BIT_LED      0x04u

/* Stock MAIN operating_mode (0xff2070 & 0x0f, matching include/mode_class.h):
 *   0=LSB, 1=USB, 2=CW-U, 3=CW-L, 4=AM, 5=FM,
 *   6=RTTY-L, 7=RTTY-U, 8=DATA-L, 9=DATA-U.
 * DATA/RTTY modes (6..9) do not wake on Mic PTT. */
#define ECO_MODE_RTTY_L      6u
#define ECO_MODE_RTTY_U      7u
#define ECO_MODE_DATA_L      8u
#define ECO_MODE_DATA_U      9u

static inline uint16_t eco_stage1_ticks(uint8_t preset) {
    static const uint16_t table[ECO_PRESET_COUNT] = {
        0u,     /* OFF */
        1500u,  /* 15 s @ 10 ms/tick */
        3000u,  /* 30 s */
        6000u,  /* 60 s */
        18000u, /* 3 min */
    };
    return (preset < ECO_PRESET_COUNT) ? table[preset] : 0u;
}

static inline bool eco_mode_is_data(uint8_t op_mode) {
    uint8_t m = (uint8_t)(op_mode & 0x0fu);
    return m >= ECO_MODE_RTTY_L && m <= ECO_MODE_DATA_U;
}

typedef struct {
    uint8_t magic;
    uint8_t preset;
    uint8_t stage;
    uint8_t flags;
    uint16_t idle_ticks;
    uint8_t prev_enc1;
    uint8_t prev_enc2;
    uint8_t prev_enc3;
    uint8_t cursor;
} EcoMainState;

typedef struct {
    uint8_t enc1;
    uint8_t enc2;
    uint8_t enc3;
    uint8_t io_port1;          /* bit 3 active-low: [PWR/LOCK] */
    uint8_t io_port2;          /* bit 7 active-low: MIC PTT; bits 2..3: CW paddles */
    uint8_t mox_flags;         /* bit 7: MIC PTT */
    uint8_t operating_mode;    /* low nibble: mode ID */
    uint8_t swr_display_flags; /* bit 4: HI-SWR */
    uint8_t rx_busy_flags;     /* bits 2..3: TOT warning/expired */
    uint8_t apo_banner_flags;  /* bit 6: APO 1-min warning */
    uint8_t radio_mode_flags;  /* bit 7: alignment/service mode */
    uint8_t key_dispatch_state;
} EcoTickInputs;

typedef struct {
    uint8_t payload_byte4;   /* [contrast(7:4) | lcd_wire(3:0)] */
    uint8_t payload_byte5;   /* [led_wire(7:4) | key_wire(3:0)] */
    uint8_t payload_byte170; /* bits 0=LCD, 1=Key, 2=LED true-off */
} EcoWireFrame;

typedef struct {
    uint8_t ch3_cache;  /* 0xff2d22 */
    uint8_t tmr1_cache; /* 0xff2d23 */
    uint8_t tmr0_cache; /* 0xff2d24 */
    uint8_t ch3_en;     /* 0xfffb00 bit 0 */
    uint8_t ch3_cmp;    /* 0xfffb1a */
    uint8_t ch3_ctl;    /* 0xfffb11 */
    uint8_t tmr1_tcr;   /* 0xffffb1 */
    uint8_t tmr1_tcsr;  /* 0xffffb3 */
    uint8_t tmr1_tcorb; /* 0xffffb7 */
    uint8_t tmr0_tcr;   /* 0xffffb0 */
    uint8_t tmr0_tcsr;  /* 0xffffb2 */
    uint8_t tmr0_tcorb; /* 0xffffb6 */
    uint8_t io_dadr0;   /* 0xffff68 (always kept 0xff) */
} EcoPanelState;

static inline uint8_t eco_fram_decode(const uint8_t raw[4]) {
    if (raw[0] == ECO_FRAM_MAGIC && raw[1] < ECO_PRESET_COUNT &&
        raw[2] == 0u && raw[3] == (uint8_t)~raw[1]) {
        return raw[1];
    }
    return ECO_PRESET_OFF;
}

static inline void eco_fram_encode(uint8_t preset, uint8_t out[4]) {
    uint8_t p = (preset < ECO_PRESET_COUNT) ? preset : ECO_PRESET_OFF;
    out[0] = ECO_FRAM_MAGIC;
    out[1] = p;
    out[2] = 0u;
    out[3] = (uint8_t)~p;
}

static inline void eco_init(EcoMainState *s, const uint8_t fram[4]) {
    s->preset = eco_fram_decode(fram);
    s->stage = ECO_STAGE_ACTIVE;
    s->flags = 0u;
    s->idle_ticks = 0u;
    s->prev_enc1 = 0u;
    s->prev_enc2 = 0u;
    s->prev_enc3 = 0u;
    s->cursor = s->preset;
    s->magic = ECO_FRAM_MAGIC;
}

static inline void eco_wake(EcoMainState *s) {
    s->stage = ECO_STAGE_ACTIVE;
    s->flags &= (uint8_t)~ECO_FLAG_MANUAL_DARK;
    s->idle_ticks = 0u;
}

static inline void eco_toggle_dark(EcoMainState *s) {
    if (s->stage != ECO_STAGE_ACTIVE || (s->flags & ECO_FLAG_WAS_DIMMED) != 0u) {
        s->flags &= (uint8_t)~ECO_FLAG_WAS_DIMMED;
        eco_wake(s);
    } else {
        s->stage = ECO_STAGE_OFF;
        s->flags |= ECO_FLAG_MANUAL_DARK;
        s->idle_ticks = 0u;
    }
}

/*
 * Single-key press handler (runs before key-bus dispatch).
 * Returns true if the press + release must be swallowed (Stage 2 front-panel key).
 */
static inline bool eco_on_key_press(EcoMainState *s, uint8_t key_code) {
    if (s->stage == ECO_STAGE_OFF) {
        eco_wake(s);
        s->flags &= (uint8_t)~ECO_FLAG_WAS_DIMMED;
        /* Front-panel action keys (0..15) swallow first press; mic keys pass through. */
        return key_code < 16u;
    }
    if (s->stage == ECO_STAGE_DIM) {
        eco_wake(s);
        s->flags |= ECO_FLAG_WAS_DIMMED;
        return false;
    }
    s->idle_ticks = 0u;
    s->flags &= (uint8_t)~ECO_FLAG_WAS_DIMMED;
    return false;
}

static inline void eco_tick_10ms(EcoMainState *s, const EcoTickInputs *in) {
    if (s->magic != ECO_FRAM_MAGIC) {
        return;
    }
    if (in->key_dispatch_state == 0u) {
        s->flags &= (uint8_t)~ECO_FLAG_WAS_DIMMED;
    }

    /* Alignment/service mode always stays awake. */
    if ((in->radio_mode_flags & 0x80u) != 0u) {
        eco_wake(s);
        return;
    }

    bool wake_now = false;

    /* 1. Encoders: VFO (enc1), MULTI (enc2), RF/SQL (enc3) */
    if ((s->flags & ECO_FLAG_ENC_SEEDED) == 0u) {
        s->prev_enc1 = in->enc1;
        s->prev_enc2 = in->enc2;
        s->prev_enc3 = in->enc3;
        s->flags |= ECO_FLAG_ENC_SEEDED;
        if ((in->io_port1 & 0x08u) == 0u) {
            s->flags |= ECO_FLAG_PWR_PREV;
        }
    } else {
        if (in->enc1 != s->prev_enc1 || in->enc2 != s->prev_enc2 ||
            in->enc3 != s->prev_enc3) {
            s->prev_enc1 = in->enc1;
            s->prev_enc2 = in->enc2;
            s->prev_enc3 = in->enc3;
            wake_now = true;
        }
    }

    /* 2. [PWR/LOCK] active-low on io_port1 bit 3 */
    bool pwr_down = (in->io_port1 & 0x08u) == 0u;
    if (pwr_down) {
        wake_now = true;
        s->flags |= ECO_FLAG_PWR_PREV;
    } else {
        s->flags &= (uint8_t)~ECO_FLAG_PWR_PREV;
    }

    /* 3. Non-DATA physical Mic PTT (mox_flags bit 7 or io_port2 bit 7 low) */
    bool mic_ptt = ((in->mox_flags & 0x80u) != 0u) || ((in->io_port2 & 0x80u) == 0u);
    if (mic_ptt && !eco_mode_is_data(in->operating_mode)) {
        wake_now = true;
    }

    /* 4. Safety alarms: HI-SWR (0xff2013 b3..4), TOT (0xff2017 b2..3), APO 1-min (0xff2025 b6) */
    if ((in->swr_display_flags & 0x18u) != 0u ||
        (in->rx_busy_flags & 0x0cu) != 0u ||
        (in->apo_banner_flags & 0x40u) != 0u) {
        wake_now = true;
    }

    if (wake_now) {
        eco_wake(s);
        return;
    }

    /* 5. CW paddle/straight key (io_port2 bits 2..3 active-low): reset ONLY if already awake */
    if ((in->io_port2 & 0x0cu) != 0x0cu) {
        if (s->stage == ECO_STAGE_ACTIVE) {
            s->idle_ticks = 0u;
        }
    }

    /* 6. Auto-dim timer progression */
    if (s->stage == ECO_STAGE_OFF) {
        return;
    }
    uint16_t t1 = eco_stage1_ticks(s->preset);
    if (t1 == 0u) {
        return;
    }
    if (s->idle_ticks < 0xffffu) {
        s->idle_ticks++;
    }
    uint16_t t2 = (uint16_t)(t1 * 2u);
    if (s->idle_ticks >= t2) {
        s->stage = ECO_STAGE_OFF;
    } else if (s->idle_ticks >= t1 && s->stage == ECO_STAGE_ACTIVE) {
        s->stage = ECO_STAGE_DIM;
    }
}

static inline EcoWireFrame eco_encode_payload(
    const EcoMainState *s,
    uint8_t contrast_and_lcd,
    uint8_t txled_and_key,
    bool tx_active,
    bool bypass_stock
) {
    EcoWireFrame f;
    uint8_t contrast = (uint8_t)((contrast_and_lcd >> 4) & 0x0fu);
    uint8_t eff_lcd = (uint8_t)(contrast_and_lcd & 0x0fu);
    uint8_t eff_key = (uint8_t)(txled_and_key & 0x0fu);
    uint8_t eff_led = (uint8_t)((txled_and_key >> 4) & 0x0fu);

    /* Bypass automatic dimming in alignment/service or panel test mode,
     * while still running safe zero-to-one wire encoding for saved 00 levels. */
    if (!bypass_stock) {
        if (s->stage == ECO_STAGE_DIM) {
            if (eff_lcd > 1u) eff_lcd = 1u;
            if (eff_key > 1u) eff_key = 1u;
        } else if (s->stage == ECO_STAGE_OFF) {
            eff_lcd = 0u;
            eff_key = 0u;
            if (!tx_active && eff_led > 1u) {
                eff_led = 1u;
            }
        }
    }

    uint8_t off_mask = 0u;
    uint8_t wire_lcd = eff_lcd;
    uint8_t wire_key = eff_key;
    uint8_t wire_led = eff_led;
    if (wire_lcd == 0u) {
        wire_lcd = 1u;
        off_mask |= ECO_OFF_BIT_LCD;
    }
    if (wire_key == 0u) {
        wire_key = 1u;
        off_mask |= ECO_OFF_BIT_KEY;
    }
    if (wire_led == 0u) {
        wire_led = 1u;
        off_mask |= ECO_OFF_BIT_LED;
    }

    f.payload_byte4 = (uint8_t)((contrast << 4) | wire_lcd);
    f.payload_byte5 = (uint8_t)((wire_led << 4) | wire_key);
    f.payload_byte170 = off_mask;
    return f;
}

static inline uint8_t eco_panel_duty(uint8_t level_1_to_15) {
    static const uint8_t tbl[15] = {
        1u, 10u, 20u, 40u, 60u, 80u, 100u, 120u,
        140u, 160u, 180u, 200u, 220u, 240u, 250u
    };
    return tbl[(uint8_t)(level_1_to_15 - 1u) % 15u];
}

static inline void eco_panel_apply(EcoPanelState *p, const EcoWireFrame *f) {
    uint8_t lcd_nib = (uint8_t)(f->payload_byte4 & 0x0fu);
    uint8_t key_nib = (uint8_t)(f->payload_byte5 & 0x0fu);
    uint8_t led_nib = (uint8_t)((f->payload_byte5 >> 4) & 0x0fu);

    /* ch3: LCD backlight (bit 0) */
    if ((f->payload_byte170 & ECO_OFF_BIT_LCD) != 0u) {
        if (p->ch3_cache != 0u) {
            p->ch3_cache = 0u;
            p->ch3_en = 0u;
            p->ch3_cmp = 0u;
            p->ch3_ctl = 0u;
        }
    } else if (lcd_nib != p->ch3_cache) {
        p->ch3_cache = lcd_nib;
        p->io_dadr0 = 0xffu;
        p->ch3_cmp = eco_panel_duty(lcd_nib);
        p->ch3_ctl = 0x02u;
        p->ch3_en = 1u;
    }

    /* TMR1: Key backlight (bit 1) */
    if ((f->payload_byte170 & ECO_OFF_BIT_KEY) != 0u) {
        if (p->tmr1_cache != 0u) {
            p->tmr1_cache = 0u;
            p->tmr1_tcr = 0u;
            p->tmr1_tcsr = 0u;
            p->tmr1_tcorb = 0u;
        }
    } else if (key_nib != p->tmr1_cache) {
        p->tmr1_cache = key_nib;
        p->io_dadr0 = 0xffu;
        p->tmr1_tcorb = eco_panel_duty(key_nib);
        p->tmr1_tcr = 0x09u;
        p->tmr1_tcsr = 0x06u;
    }

    /* TMR0: TX/BUSY LED (bit 2) */
    if ((f->payload_byte170 & ECO_OFF_BIT_LED) != 0u) {
        if (p->tmr0_cache != 0u) {
            p->tmr0_cache = 0u;
            p->tmr0_tcr = 0u;
            p->tmr0_tcsr = 0u;
            p->tmr0_tcorb = 0u;
        }
    } else if (led_nib != p->tmr0_cache) {
        p->tmr0_cache = led_nib;
        p->io_dadr0 = 0xffu;
        p->tmr0_tcorb = eco_panel_duty(led_nib);
        p->tmr0_tcr = 0x09u;
        p->tmr0_tcsr = 0x06u;
    }
}

#endif /* FT891_ECO_DIM_H */
