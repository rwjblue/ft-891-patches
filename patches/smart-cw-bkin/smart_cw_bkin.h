/*
 * FT-891 Smart CW Break-In Delay — pure C99 reference model for host unit tests.
 *
 * Original code (MIT). Mirrors patches/smart-cw-bkin/entry.s without any vendor
 * code or firmware-derived tables.
 */

#ifndef FT891_SMART_CW_BKIN_H
#define FT891_SMART_CW_BKIN_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define SCB_MODE_8D        0u /* default: 8 dits */
#define SCB_MODE_4D        1u /* 4 dits */
#define SCB_MODE_7D        2u /* 7 dits */
#define SCB_MODE_10D       3u /* 10 dits */
#define SCB_MODE_14D       4u /* 14 dits */
#define SCB_MODE_21D       5u /* 21 dits */
#define SCB_MODE_FIXED     6u /* stock cw_bkin_delay_setting_ms (30..3000 ms) */

#define SCB_MIN_WPM        4u
#define SCB_MAX_WPM        60u
#define SCB_MIN_AUTO_MS    120u
#define SCB_MAX_AUTO_MS    1500u
#define SCB_STOCK_MIN_MS   30u
#define SCB_STOCK_DEF_MS   200u
#define SCB_STOCK_MAX_MS   3000u

typedef struct {
    uint8_t live;
    uint8_t veto;
    uint8_t pre_ok;
} scb_state_t;

typedef struct {
    uint8_t operating_mode;
    uint8_t proc_eq_and_split_flags;
    uint8_t menu_cw_data_rtty_ssb_ptt;
    uint8_t menu_cw_weight_bkin_disp;
    uint8_t cw_bkin_and_apf_flags;
    uint8_t vox_and_keyer_flags;
    uint8_t menu_cw_qsk_delay;         /* 0xff8d6b: bits 7..6 = 07-13, bits 2..0 = 07-09 mode */
    uint8_t menu_cw_keyer_type;
    uint8_t active_cw_speed_wpm;
    uint16_t cw_bkin_delay_setting_ms; /* 0xff8dfc: 30..3000 ms */

    uint8_t tx_rx_seq_state;
    uint8_t wait_display_flags;
    uint8_t io_phdr;
    uint8_t io_port2;
    uint8_t mox_flags;
    uint8_t cw_spot_flags;
    uint8_t cat_control_flags;
    uint8_t tx_band_and_1750_flags;
    uint8_t key_dial_action_flags;
    uint8_t vfo_temp_and_tx_flags;
    uint8_t cw_mem_play_rec_flags;
    uint8_t cw_paddle_play_state;
    uint8_t cw_text_play_state;
    uint8_t cw_paddle_rec_state;
    uint8_t dvs_status_flags;
    uint8_t wait_tuner_flags;
    uint8_t atas_active_and_tx_flags;
    uint8_t cw_keyer_state;
    uint8_t cw_keying_state;
    uint8_t cw_breakin_state;
    uint8_t cw_breakin_timer_flags;
    uint8_t cw_keyer_ctrl_flags;
    uint8_t cw_paddle_state_flags;
    uint8_t tx_bus_busy;
} scb_radio_t;

static inline uint8_t scb_get_mode(const scb_radio_t *r) {
    uint8_t code = (uint8_t)(r->menu_cw_qsk_delay & 0x07u);
    return (code == 7u) ? SCB_MODE_8D : code;
}

static inline void scb_set_mode(scb_radio_t *r, uint8_t mode) {
    r->menu_cw_qsk_delay = (uint8_t)((r->menu_cw_qsk_delay & 0xf8u) | (mode & 0x07u));
}

static inline void scb_ensure_valid_fixed_ms(scb_radio_t *r) {
    if (r->cw_bkin_delay_setting_ms < SCB_STOCK_MIN_MS ||
        r->cw_bkin_delay_setting_ms > SCB_STOCK_MAX_MS) {
        r->cw_bkin_delay_setting_ms = SCB_STOCK_DEF_MS;
    }
}

static inline uint8_t scb_mode_dits(uint8_t mode) {
    static const uint8_t dits[6] = { 8u, 4u, 7u, 10u, 14u, 21u };
    return (mode < 6u) ? dits[mode] : 0u;
}

static inline uint16_t scb_calc_auto_ms(uint8_t mode, uint8_t wpm) {
    if (mode >= 6u || wpm < SCB_MIN_WPM || wpm > SCB_MAX_WPM) {
        return 0u;
    }
    uint16_t dit_ms = (uint16_t)(1200u / (uint16_t)wpm);
    uint16_t ms = (uint16_t)(dit_ms * (uint16_t)scb_mode_dits(mode));
    if (ms < SCB_MIN_AUTO_MS) return SCB_MIN_AUTO_MS;
    if (ms > SCB_MAX_AUTO_MS) return SCB_MAX_AUTO_MS;
    return ms;
}

static inline void scb_menu_inc(scb_radio_t *r) {
    static const uint8_t inc_tbl[5] = {
        SCB_MODE_10D, SCB_MODE_7D, SCB_MODE_8D, SCB_MODE_14D, SCB_MODE_21D
    };
    uint8_t m = scb_get_mode(r);
    if (m == SCB_MODE_FIXED) {
        uint16_t next = (uint16_t)(r->cw_bkin_delay_setting_ms + 10u);
        r->cw_bkin_delay_setting_ms = (next > SCB_STOCK_MAX_MS) ? SCB_STOCK_MAX_MS : next;
        return;
    }
    if (m == SCB_MODE_21D) {
        scb_set_mode(r, SCB_MODE_FIXED);
        r->cw_bkin_delay_setting_ms = SCB_STOCK_MIN_MS;
        return;
    }
    scb_set_mode(r, inc_tbl[m]);
    scb_ensure_valid_fixed_ms(r);
}

static inline void scb_menu_dec(scb_radio_t *r) {
    static const uint8_t dec_tbl[6] = {
        SCB_MODE_7D, SCB_MODE_4D, SCB_MODE_4D, SCB_MODE_8D, SCB_MODE_10D, SCB_MODE_14D
    };
    uint8_t m = scb_get_mode(r);
    if (m == SCB_MODE_FIXED) {
        if (r->cw_bkin_delay_setting_ms <= SCB_STOCK_MIN_MS) {
            scb_set_mode(r, SCB_MODE_21D);
            r->cw_bkin_delay_setting_ms = SCB_STOCK_DEF_MS;
        } else {
            uint16_t next = (uint16_t)(r->cw_bkin_delay_setting_ms - 10u);
            r->cw_bkin_delay_setting_ms = (next < SCB_STOCK_MIN_MS) ? SCB_STOCK_MIN_MS : next;
        }
        return;
    }
    scb_set_mode(r, dec_tbl[m]);
    scb_ensure_valid_fixed_ms(r);
}

static inline bool scb_menu_is_default(const scb_radio_t *r) {
    return scb_get_mode(r) == SCB_MODE_8D;
}

static inline void scb_menu_reset_default(scb_radio_t *r) {
    scb_set_mode(r, SCB_MODE_8D);
    r->cw_bkin_delay_setting_ms = SCB_STOCK_DEF_MS;
}

static inline void scb_menu_format_value(const scb_radio_t *r, char out[16]) {
    uint8_t m = scb_get_mode(r);
    char tmp[24];
    memset(out, ' ', 15u);
    out[15] = '\0';
    int n = 0;
    if (m == SCB_MODE_FIXED) {
        n = snprintf(tmp, sizeof(tmp), "%umsec", (unsigned)r->cw_bkin_delay_setting_ms);
    } else {
        uint8_t dits = scb_mode_dits(m);
        uint16_t ms = scb_calc_auto_ms(m, r->active_cw_speed_wpm);
        if (ms == 0u) {
            n = snprintf(tmp, sizeof(tmp), "A%ud", (unsigned)dits);
        } else if (dits >= 10u && ms >= 1000u) {
            n = snprintf(tmp, sizeof(tmp), "A%ud%ums", (unsigned)dits, (unsigned)ms);
        } else {
            n = snprintf(tmp, sizeof(tmp), "A%ud %ums", (unsigned)dits, (unsigned)ms);
        }
    }
    if (n > 0) {
        size_t len = (size_t)n > 15u ? 15u : (size_t)n;
        memcpy(out, tmp, len);
    }
}

static inline bool scb_parse_4digits(const char s[4], uint16_t *out) {
    uint16_t v = 0u;
    for (int i = 0; i < 4; ++i) {
        if (s[i] < '0' || s[i] > '9') return false;
        v = (uint16_t)(v * 10u + (uint16_t)(s[i] - '0'));
    }
    *out = v;
    return true;
}

static inline bool scb_cat_ex_write(scb_radio_t *r, const char param[4]) {
    uint16_t val = 0u;
    if (!scb_parse_4digits(param, &val)) return false;
    for (uint8_t m = 0u; m < 6u; ++m) {
        if (val == scb_mode_dits(m)) {
            scb_set_mode(r, m);
            scb_ensure_valid_fixed_ms(r);
            return true;
        }
    }
    if (val < SCB_STOCK_MIN_MS || val > SCB_STOCK_MAX_MS || (val % 10u) != 0u) {
        return false;
    }
    r->cw_bkin_delay_setting_ms = val;
    scb_set_mode(r, SCB_MODE_FIXED);
    return true;
}

static inline void scb_cat_ex_read(const scb_radio_t *r, char out[12]) {
    uint8_t m = scb_get_mode(r);
    unsigned val = (m == SCB_MODE_FIXED) ? (unsigned)(r->cw_bkin_delay_setting_ms % 10000u)
                                         : (unsigned)(scb_mode_dits(m) % 10000u);
    snprintf(out, 12u, "EX0709%04u;", val);
}

static inline bool scb_cat_sd_write(scb_radio_t *r, const char param[4], bool *wrote_qsk_fram) {
    *wrote_qsk_fram = false;
    uint16_t val = 0u;
    if (!scb_parse_4digits(param, &val)) return false;
    if (val < SCB_STOCK_MIN_MS || val > SCB_STOCK_MAX_MS) return false;
    if (scb_get_mode(r) != SCB_MODE_FIXED) {
        scb_set_mode(r, SCB_MODE_FIXED);
        *wrote_qsk_fram = true;
    }
    r->cw_bkin_delay_setting_ms = (uint16_t)((val / 10u) * 10u);
    return true;
}

static inline bool scb_has_competing(const scb_radio_t *r) {
    if ((r->io_port2 & 0xd0u) != 0xd0u) return true;
    if ((r->mox_flags & 0xdfu) != 0u) return true;
    if ((r->cw_spot_flags & 0x0eu) != 0u) return true;
    if ((r->cat_control_flags & 0x80u) != 0u) return true;
    if ((r->tx_band_and_1750_flags & 0x02u) != 0u) return true;
    if ((r->key_dial_action_flags & 0xc0u) != 0u) return true;
    if ((r->vfo_temp_and_tx_flags & 0x30u) != 0u) return true;
    if ((r->cw_mem_play_rec_flags & 0xf0u) != 0u) return true;
    if (r->cw_paddle_play_state != 0u) return true;
    if (r->cw_text_play_state != 0u) return true;
    if (r->cw_paddle_rec_state != 0u) return true;
    if ((r->dvs_status_flags & 0xc0u) != 0u) return true;
    if ((r->wait_tuner_flags & 0xe0u) != 0u) return true;
    if ((r->atas_active_and_tx_flags & 0xb0u) != 0u) return true;
    if (r->tx_bus_busy != 0u) return true;
    return false;
}

static inline bool scb_is_eligible_config(const scb_radio_t *r) {
    if ((r->operating_mode & 0x0eu) != 0x02u) return false;
    if ((r->proc_eq_and_split_flags & 0x10u) != 0u) return false;
    if ((r->menu_cw_data_rtty_ssb_ptt & 0x0cu) != 0u) return false;
    if ((r->menu_cw_weight_bkin_disp & 0x40u) != 0u) return false;
    if ((r->cw_bkin_and_apf_flags & 0x02u) == 0u) return false;
    if ((r->vox_and_keyer_flags & 0x40u) == 0u) return false;
    uint8_t ktype = (uint8_t)(r->menu_cw_keyer_type & 0x70u);
    if (ktype < 0x20u || ktype > 0x50u) return false;
    return true;
}

static inline bool scb_is_clean_rx(const scb_radio_t *r) {
    if (r->tx_rx_seq_state != 0u) return false;
    if ((r->wait_display_flags & 0xc0u) != 0u) return false;
    if ((r->io_phdr & 0x06u) != 0u) return false;
    if ((r->io_port2 & 0x0cu) != 0x0cu) return false;
    if (r->cw_keyer_state != 0u) return false;
    if (r->cw_keying_state != 0u) return false;
    if (r->cw_breakin_state != 0u) return false;
    if ((r->cw_breakin_timer_flags & 0xf0u) != 0u) return false;
    if ((r->cw_keyer_ctrl_flags & 0xdfu) != 0u) return false;
    if ((r->cw_paddle_state_flags & 0x0cu) != 0u) return false;
    if ((r->mox_flags & 0x20u) != 0u) return false;
    if (scb_has_competing(r)) return false;
    return true;
}

static inline void scb_keyer_pre(scb_state_t *st, const scb_radio_t *r) {
    st->pre_ok = 0u;
    if (scb_has_competing(r) || r->tx_rx_seq_state >= 10u) {
        st->veto = 1u;
        st->live = 0u;
        return;
    }
    if (r->cw_keyer_state == 0u) {
        st->pre_ok = 0x80u;
        if (st->veto == 0u &&
            (r->cw_keyer_ctrl_flags & 0x01u) == 0u &&
            (r->io_port2 & 0x0cu) != 0x0cu &&
            scb_is_eligible_config(r)) {
            st->pre_ok = 0x81u;
        }
    }
}

static inline void scb_keyer_post(scb_state_t *st, const scb_radio_t *r) {
    if ((st->pre_ok & 0x80u) == 0u) {
        st->pre_ok = 0u;
        return;
    }
    uint8_t pre = st->pre_ok;
    st->pre_ok = 0u;
    if (r->cw_keyer_state == 0u) {
        return;
    }
    if (r->cw_keyer_state == 1u &&
        (r->cw_keyer_ctrl_flags & 0x01u) != 0u &&
        scb_is_eligible_config(r)) {
        if ((pre & 0x01u) != 0u && st->veto == 0u) {
            st->live = 1u;
        }
    } else {
        st->veto = 1u;
        st->live = 0u;
    }
}

static inline void scb_tx_poll_observe(scb_state_t *st, const scb_radio_t *r) {
    if (scb_has_competing(r) || r->tx_rx_seq_state >= 10u) {
        st->veto = 1u;
        st->live = 0u;
        return;
    }
    if (r->tx_rx_seq_state != 0u) {
        if (!scb_is_eligible_config(r)) {
            st->veto = 1u;
            st->live = 0u;
        }
        return;
    }
    if (scb_is_clean_rx(r)) {
        st->live = 0u;
        st->veto = 0u;
    }
}

static inline uint16_t scb_hang_select(const scb_state_t *st, const scb_radio_t *r) {
    uint16_t stock = ((r->menu_cw_weight_bkin_disp & 0x40u) != 0u) ? 0u : r->cw_bkin_delay_setting_ms;
    uint8_t mode = scb_get_mode(r);
    if (mode == SCB_MODE_FIXED) return stock;
    if (st->live != 1u || st->veto != 0u) return stock;
    if ((r->cw_spot_flags & 0x20u) == 0u) return stock;
    if (scb_has_competing(r)) return stock;
    if (!scb_is_eligible_config(r)) return stock;
    uint16_t auto_ms = scb_calc_auto_ms(mode, r->active_cw_speed_wpm);
    if (auto_ms == 0u) return stock;
    return auto_ms;
}

#endif
