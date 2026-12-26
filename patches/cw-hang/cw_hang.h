/*
 * FT-891 CW Auto Hang Delay — pure C99 reference model for host unit tests.
 *
 * Original code (MIT). Mirrors patches/cw-hang/entry.s without any vendor
 * code or firmware-derived tables.
 */

#ifndef FT891_CW_HANG_H
#define FT891_CW_HANG_H

#include <stdbool.h>
#include <stdint.h>

#define CH_FRAM_TAG        0x48u /* 'H' */
#define CH_FRAM_VERSION    0x01u
#define CH_MODE_FIXED      0u
#define CH_MODE_AUTO       1u
#define CH_LOADED_MAGIC    0xa5u

#define CH_MIN_WPM         4u
#define CH_MAX_WPM         60u
#define CH_MAX_HANG_MS     1500u

typedef struct {
    uint8_t tag;
    uint8_t version;
    uint8_t mode;
    uint8_t comp;
    uint8_t loaded;
    uint8_t live;
    uint8_t veto;
    uint8_t pre_ok;
} ch_state_t;

typedef struct {
    uint8_t operating_mode;
    uint8_t proc_eq_and_split_flags;
    uint8_t menu_cw_data_rtty_ssb_ptt;
    uint8_t menu_cw_weight_bkin_disp;
    uint8_t cw_bkin_and_apf_flags;
    uint8_t vox_and_keyer_flags;
    uint8_t menu_cw_keyer_type;
    uint8_t active_cw_speed_wpm;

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
    uint16_t stock_bkin_delay_ms;
} ch_radio_t;

static inline bool ch_record_valid(const uint8_t rec[4]) {
    return rec[0] == CH_FRAM_TAG &&
           rec[1] == CH_FRAM_VERSION &&
           rec[2] <= CH_MODE_AUTO &&
           rec[3] == (uint8_t)(~rec[2]);
}

static inline void ch_set_record(ch_state_t *st, uint8_t mode) {
    uint8_t m = (mode <= CH_MODE_AUTO) ? mode : CH_MODE_FIXED;
    st->tag = CH_FRAM_TAG;
    st->version = CH_FRAM_VERSION;
    st->mode = m;
    st->comp = (uint8_t)(~m);
}

static inline uint8_t ch_get_mode(const ch_state_t *st) {
    uint8_t rec[4] = { st->tag, st->version, st->mode, st->comp };
    if (st->loaded != CH_LOADED_MAGIC || !ch_record_valid(rec)) {
        return CH_MODE_FIXED;
    }
    return st->mode;
}

static inline uint16_t ch_calc_auto_hang_ms(uint8_t wpm) {
    if (wpm < CH_MIN_WPM || wpm > CH_MAX_WPM) {
        return 0u;
    }
    uint16_t dit_ms = (uint16_t)(1200u / (uint16_t)wpm);
    uint16_t hang_ms = (uint16_t)(dit_ms * 8u);
    return (hang_ms > CH_MAX_HANG_MS) ? CH_MAX_HANG_MS : hang_ms;
}

static inline bool ch_has_competing(const ch_radio_t *r) {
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

static inline bool ch_is_eligible_config(const ch_radio_t *r) {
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

static inline bool ch_is_clean_rx(const ch_radio_t *r) {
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
    if (ch_has_competing(r)) return false;
    return true;
}

static inline void ch_keyer_pre(ch_state_t *st, const ch_radio_t *r) {
    st->pre_ok = 0u;
    if (ch_has_competing(r) || r->tx_rx_seq_state >= 10u) {
        st->veto = 1u;
        st->live = 0u;
        return;
    }
    if (r->cw_keyer_state == 0u) {
        st->pre_ok = 0x80u; /* mark idle-before-call */
        if (st->veto == 0u &&
            (r->cw_keyer_ctrl_flags & 0x01u) == 0u &&
            (r->io_port2 & 0x0cu) != 0x0cu &&
            ch_is_eligible_config(r)) {
            st->pre_ok = 0x81u; /* idle + eligible physical paddle start */
        }
    }
}

static inline void ch_keyer_post(ch_state_t *st, const ch_radio_t *r) {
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
        ch_is_eligible_config(r)) {
        if ((pre & 0x01u) != 0u && st->veto == 0u) {
            st->live = 1u;
        }
    } else {
        st->veto = 1u;
        st->live = 0u;
    }
}

static inline void ch_tx_poll_observe(ch_state_t *st, const ch_radio_t *r, const uint8_t fram[4]) {
    if (ch_has_competing(r) || r->tx_rx_seq_state >= 10u) {
        st->veto = 1u;
        st->live = 0u;
        return;
    }
    if (r->tx_rx_seq_state != 0u) {
        if (!ch_is_eligible_config(r)) {
            st->veto = 1u;
            st->live = 0u;
        }
        return;
    }
    if (ch_is_clean_rx(r)) {
        st->live = 0u;
        st->veto = 0u;
        if (st->loaded != CH_LOADED_MAGIC) {
            if (ch_record_valid(fram)) {
                ch_set_record(st, fram[2]);
            } else {
                ch_set_record(st, CH_MODE_FIXED);
            }
            st->loaded = CH_LOADED_MAGIC;
        }
    }
}

static inline uint16_t ch_hang_select(const ch_state_t *st, const ch_radio_t *r) {
    uint16_t stock = ((r->menu_cw_weight_bkin_disp & 0x40u) != 0u) ? 0u : r->stock_bkin_delay_ms;
    if (ch_get_mode(st) != CH_MODE_AUTO) return stock;
    if (st->live != 1u || st->veto != 0u) return stock;
    if ((r->cw_spot_flags & 0x20u) == 0u) return stock;
    if (ch_has_competing(r)) return stock;
    if (!ch_is_eligible_config(r)) return stock;
    uint16_t auto_ms = ch_calc_auto_hang_ms(r->active_cw_speed_wpm);
    if (auto_ms == 0u) return stock;
    return auto_ms;
}

static inline uint8_t ch_menu_set(ch_state_t *st, const ch_radio_t *r, uint8_t val) {
    if (val <= CH_MODE_AUTO && st->loaded == CH_LOADED_MAGIC && ch_is_clean_rx(r)) {
        ch_set_record(st, val);
    }
    return ch_get_mode(st);
}

static inline bool ch_menu_commit(const ch_state_t *st, const ch_radio_t *r, uint8_t fram_out[4]) {
    uint8_t rec[4] = { st->tag, st->version, st->mode, st->comp };
    if (st->loaded != CH_LOADED_MAGIC || !ch_is_clean_rx(r) || !ch_record_valid(rec)) {
        return false;
    }
    fram_out[0] = rec[0];
    fram_out[1] = rec[1];
    fram_out[2] = rec[2];
    fram_out[3] = rec[3];
    return true;
}

#endif
