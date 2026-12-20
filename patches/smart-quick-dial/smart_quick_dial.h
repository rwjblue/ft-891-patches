/* Pure C99 host reference model mirroring patches/smart-quick-dial/entry.s. */
#ifndef SMART_QUICK_DIAL_H
#define SMART_QUICK_DIAL_H

#include <stdint.h>
#include <string.h>

typedef struct {
    uint8_t menu_quick_dial;           /* 0xFF8DAA: bits 2..0 = setting, bits 7..3 preserved */
    uint8_t quick_dial_rounding_flags; /* 0xFF201C: bits 2..0 = rounding mode, bits 7..3 preserved */
    uint8_t operating_mode;            /* 0xFF2070: bits 3..0 = mode id 0..10 */
    uint8_t vfo_memory_mode_flags;     /* 0xFF8CD0: bits 6..1 == 0 -> plain VFO */
    uint8_t cat_cmd_param_0;           /* 0xFF81CE */
    uint8_t cat_cmd_param_1;           /* 0xFF81CF */
} sqd_state_t;

static inline uint8_t sqd_clamp_val(uint8_t raw) {
    uint8_t v = raw & 0x07u;
    return (v == 7u) ? 6u : v;
}

static inline void sqd_menu_inc(sqd_state_t *s) {
    static const uint8_t inc_tbl[8] = {1u, 2u, 3u, 4u, 5u, 5u, 0u, 0u};
    uint8_t v = s->menu_quick_dial & 0x07u;
    s->menu_quick_dial = (uint8_t)((s->menu_quick_dial & 0xF8u) | inc_tbl[v]);
}

static inline void sqd_menu_dec(sqd_state_t *s) {
    static const uint8_t dec_tbl[8] = {6u, 0u, 1u, 2u, 3u, 4u, 6u, 6u};
    uint8_t v = s->menu_quick_dial & 0x07u;
    s->menu_quick_dial = (uint8_t)((s->menu_quick_dial & 0xF8u) | dec_tbl[v]);
}

static inline int sqd_menu_is_default(const sqd_state_t *s) {
    return (s->menu_quick_dial & 0x07u) == 6u;
}

static inline void sqd_menu_reset_default(sqd_state_t *s) {
    s->menu_quick_dial = (uint8_t)((s->menu_quick_dial & 0xF8u) | 6u);
}

static inline void sqd_menu_format_value(const sqd_state_t *s, char out[15]) {
    static const char labels[7][16] = {
        "1kHz           ",
        "5kHz           ",
        "10kHz          ",
        "50kHz          ",
        "100kHz         ",
        "500kHz         ",
        "AUTO           ",
    };
    uint8_t v = sqd_clamp_val(s->menu_quick_dial);
    memcpy(out, labels[v], 15u);
}

static inline int sqd_cat_ex_write(sqd_state_t *s) {
    uint8_t d = (uint8_t)(s->cat_cmd_param_0 - (uint8_t)'0');
    if (d >= 7u) {
        return 0;
    }
    s->menu_quick_dial = (uint8_t)((s->menu_quick_dial & 0xF8u) | d);
    return 1;
}

static inline uint8_t sqd_cat_ex_read(sqd_state_t *s) {
    uint8_t v = sqd_clamp_val(s->menu_quick_dial);
    s->cat_cmd_param_0 = (uint8_t)('0' + v);
    s->cat_cmd_param_1 = (uint8_t)';';
    return 8u;
}

/* Returns Quick Dial step in Hz for SSB/CW/RTTY/DATA modes (AM=4 and FM=5/10 stay stock). */
static inline uint32_t sqd_get_step(sqd_state_t *s) {
    static const uint32_t fixed_steps[4] = {1000u, 5000u, 10000u, 50000u};
    uint8_t v = s->menu_quick_dial & 0x07u;
    s->quick_dial_rounding_flags &= (uint8_t)~0x07u;
    if (v >= 6u) {
        s->quick_dial_rounding_flags |= 0x01u;
        uint8_t mode = s->operating_mode & 0x0Fu;
        return (mode < 2u) ? 1000u : 500u;
    }
    if (v == 4u) {
        s->quick_dial_rounding_flags |= 0x02u;
        return 100000u;
    }
    if (v == 5u) {
        s->quick_dial_rounding_flags |= 0x04u;
        return 500000u;
    }
    s->quick_dial_rounding_flags |= 0x01u;
    return fixed_steps[v];
}

/* Returns 1 if main-dial turn should clear focus (non-VFO), 0 if Quick Dial stays sticky. */
static inline int sqd_dial_should_clear_focus(const sqd_state_t *s) {
    return (s->vfo_memory_mode_flags & 0x7Eu) != 0u;
}

#endif
