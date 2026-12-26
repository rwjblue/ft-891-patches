/*
 * FT-891 Rolling Average Meter (Ghost Meter) — pure C99 reference model.
 *
 * Original code (MIT). Mirrors patches/meter-avg/main_entry.s and panel_entry.s.
 */

#ifndef FT891_METER_AVG_H
#define FT891_METER_AVG_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define MA_FRAM_TAG      0x4du /* 'M' */
#define MA_FRAM_VERSION  0x01u
#define MA_LOADED_MAGIC  0xa5u

#define MA_MODE_OFF      0u
#define MA_MODE_RX       1u
#define MA_MODE_RX_PO    2u

#define MA_RING_LEN      100u
#define MA_SETTLE_MS     100u
#define MA_MIN_SAMPLES   10u
#define MA_STALE_MS      150u
#define MA_BAR_COLS      98u
#define MA_NOTCH_MASK    0x38u /* y=27..29 (3 px centered inside 0x7c bar) */

typedef struct {
    uint8_t tag;
    uint8_t ver;
    uint8_t mode;
    uint8_t comp;
    uint8_t loaded;
    uint8_t active_dir; /* 0=idle, 1=RX, 2=TX PO */
    uint8_t settle_ms;
    uint8_t stale_ms;
    uint8_t head;
    uint8_t count;
    uint16_t sum;
    uint32_t ctx_hz;
    uint8_t ctx_mode;
    uint8_t ctx_vfo;
    uint8_t ctx_split;
    uint8_t ctx_mtr;
    uint8_t accum_ms;
    uint8_t pub_byte; /* 0=hidden, 1..99 = cols 0..98 */
    uint8_t valid[13];
    uint8_t ring[MA_RING_LEN];
} ma_state_t;

typedef struct {
    uint8_t dial_motion_flags;
    uint8_t tick_elapsed_delta;
    uint8_t panel_meter_value;
    uint8_t wait_display_flags;
    uint8_t tx_rx_seq_state;
    uint8_t io_phdr;
    uint8_t radio_mode_flags;
    uint8_t panel_test_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t panel_list_screen_flags;
    uint8_t panel_special_mode_flags;
    uint8_t cw_edit_and_list_flags;
    uint8_t tuner_active_flags;
    uint8_t scan_status_flags;
    uint8_t vfo_temp_and_tx_flags;
    uint16_t boot_mute;
    uint8_t wait_tuner_flags;
    uint8_t atas_active_and_tx_flags;
    uint8_t swr_display_flags;
    uint8_t rx_busy_flags;
    uint8_t tx_band_and_1750_flags;
    uint8_t tx_meter_select;
    uint32_t rx_hz;
    uint8_t operating_mode;
    uint8_t vfo_memory_mode_flags;
    uint8_t proc_eq_and_split_flags;
    uint8_t tx_bus_busy;
} ma_radio_t;

static inline bool ma_record_valid(const uint8_t rec[4]) {
    return rec[0] == MA_FRAM_TAG &&
           rec[1] == MA_FRAM_VERSION &&
           rec[2] <= MA_MODE_RX_PO &&
           rec[3] == (uint8_t)(~rec[2]);
}

static inline void ma_set_record(ma_state_t *st, uint8_t mode) {
    uint8_t m = (mode <= MA_MODE_RX_PO) ? mode : MA_MODE_OFF;
    st->tag = MA_FRAM_TAG;
    st->ver = MA_FRAM_VERSION;
    st->mode = m;
    st->comp = (uint8_t)(~m);
}

static inline uint8_t ma_get_mode(const ma_state_t *st) {
    uint8_t rec[4] = { st->tag, st->ver, st->mode, st->comp };
    if (st->loaded != MA_LOADED_MAGIC || !ma_record_valid(rec)) {
        return MA_MODE_OFF;
    }
    return st->mode;
}

static inline void ma_clear_window(ma_state_t *st) {
    st->head = 0u;
    st->count = 0u;
    st->sum = 0u;
    st->accum_ms = 0u;
    st->stale_ms = 0u;
    st->pub_byte = 0u;
    memset(st->valid, 0, sizeof(st->valid));
}

static inline void ma_reset(ma_state_t *st) {
    st->active_dir = 0u;
    st->settle_ms = MA_SETTLE_MS;
    ma_clear_window(st);
}

static inline uint8_t ma_round_cols(uint32_t sum, uint32_t count) {
    if (count == 0u) return 0u;
    uint32_t num = sum * 98u + count * 128u;
    uint32_t den = count * 256u;
    uint32_t cols = num / den;
    return (cols > MA_BAR_COLS) ? MA_BAR_COLS : (uint8_t)cols;
}

static inline bool ma_screen_blocked(const ma_radio_t *r) {
    if ((r->radio_mode_flags & 0x89u) != 0u) return true;
    if ((r->panel_test_mode_flags & 0x08u) != 0u) return true;
    if ((r->panel_popup_screen_flags & 0xf8u) != 0u) return true;
    if ((r->panel_list_screen_flags & 0x90u) != 0u) return true;
    if ((r->panel_special_mode_flags & 0x82u) != 0u) return true;
    if ((r->cw_edit_and_list_flags & 0x80u) != 0u) return true;
    if ((r->tuner_active_flags & 0x02u) != 0u) return true;
    if ((r->scan_status_flags & 0x80u) != 0u) return true;
    if ((r->vfo_temp_and_tx_flags & 0x40u) != 0u) return true;
    if (r->boot_mute != 0u) return true;
    if ((r->wait_tuner_flags & 0xe0u) != 0u) return true;
    if ((r->atas_active_and_tx_flags & 0xb0u) != 0u) return true;
    if ((r->swr_display_flags & 0x40u) != 0u) return true;
    if ((r->rx_busy_flags & 0x18u) != 0u) return true;
    if (r->tx_bus_busy != 0u) return true;
    return false;
}

static inline uint8_t ma_eligible_dir(const ma_radio_t *r, uint8_t mode) {
    if (mode == MA_MODE_OFF || ma_screen_blocked(r)) return 0u;
    if ((r->wait_display_flags & 0x80u) == 0u) {
        if (r->tx_rx_seq_state != 0u || (r->io_phdr & 0x04u) != 0u) return 0u;
        return 1u; /* RX */
    }
    if (mode != MA_MODE_RX_PO) return 0u;
    if (r->tx_rx_seq_state != 3u) return 0u;
    if ((r->io_phdr & 0x04u) == 0u) return 0u;
    if ((r->tx_band_and_1750_flags & 0x80u) != 0u) return 0u;
    if ((r->tx_meter_select & 0x0fu) != 0u) return 0u;
    return 2u; /* TX PO */
}

static inline void ma_observe_tick(ma_state_t *st, const ma_radio_t *r, const uint8_t fram[4]) {
    if (st->loaded != MA_LOADED_MAGIC) {
        if (r->tx_rx_seq_state == 0u &&
            (r->wait_display_flags & 0xc0u) == 0u &&
            (r->io_phdr & 0x06u) == 0u &&
            (r->radio_mode_flags & 0x89u) == 0u &&
            r->boot_mute == 0u) {
            if (ma_record_valid(fram)) {
                ma_set_record(st, fram[2]);
            } else {
                ma_set_record(st, MA_MODE_OFF);
            }
            st->loaded = MA_LOADED_MAGIC;
        } else {
            ma_reset(st);
            return;
        }
    }

    uint8_t mode = ma_get_mode(st);
    uint8_t cur_dir = ma_eligible_dir(r, mode);
    if (cur_dir == 0u) {
        ma_reset(st);
        return;
    }

    uint8_t split_sig = (uint8_t)(r->proc_eq_and_split_flags & 0x90u);
    uint8_t mtr_sig = (uint8_t)(r->tx_meter_select & 0x0fu);
    if (cur_dir != st->active_dir ||
        r->rx_hz != st->ctx_hz ||
        r->operating_mode != st->ctx_mode ||
        r->vfo_memory_mode_flags != st->ctx_vfo ||
        split_sig != st->ctx_split ||
        mtr_sig != st->ctx_mtr) {
        ma_clear_window(st);
        st->active_dir = cur_dir;
        st->settle_ms = MA_SETTLE_MS;
        st->ctx_hz = r->rx_hz;
        st->ctx_mode = r->operating_mode;
        st->ctx_vfo = r->vfo_memory_mode_flags;
        st->ctx_split = split_sig;
        st->ctx_mtr = mtr_sig;
        return;
    }

    uint8_t dt = r->tick_elapsed_delta;
    bool has_sample = (r->dial_motion_flags & 0x01u) != 0u;

    if (st->settle_ms > 0u) {
        if (dt >= st->settle_ms) {
            st->settle_ms = 0u;
        } else {
            st->settle_ms = (uint8_t)(st->settle_ms - dt);
            return;
        }
    }

    uint16_t next_stale = (uint16_t)st->stale_ms + (uint16_t)dt;
    if (next_stale >= MA_STALE_MS) {
        ma_clear_window(st);
        st->settle_ms = MA_SETTLE_MS;
        return;
    }
    st->stale_ms = (uint8_t)next_stale;

    if (st->count > 0u) {
        uint16_t acc = (uint16_t)st->accum_ms + (uint16_t)dt;
        while (acc >= 10u) {
            acc -= 10u;
            st->head = (uint8_t)((st->head + 1u) % MA_RING_LEN);
            uint8_t bi = (uint8_t)(st->head >> 3);
            uint8_t bm = (uint8_t)(1u << (st->head & 7u));
            if ((st->valid[bi] & bm) != 0u) {
                st->valid[bi] = (uint8_t)(st->valid[bi] & ~bm);
                st->sum = (uint16_t)(st->sum - st->ring[st->head]);
                st->count = (uint8_t)(st->count - 1u);
            }
        }
        st->accum_ms = (uint8_t)acc;
    }

    if (has_sample) {
        if (st->count == 0u) {
            st->accum_ms = 0u;
        }
        uint8_t bi = (uint8_t)(st->head >> 3);
        uint8_t bm = (uint8_t)(1u << (st->head & 7u));
        if ((st->valid[bi] & bm) != 0u) {
            st->sum = (uint16_t)(st->sum - st->ring[st->head]);
        } else {
            st->valid[bi] = (uint8_t)(st->valid[bi] | bm);
            st->count = (uint8_t)(st->count + 1u);
        }
        st->ring[st->head] = r->panel_meter_value;
        st->sum = (uint16_t)(st->sum + r->panel_meter_value);
        st->stale_ms = 0u;
    }

    if (st->count >= MA_MIN_SAMPLES) {
        st->pub_byte = (uint8_t)(ma_round_cols(st->sum, st->count) + 1u);
    } else {
        st->pub_byte = 0u;
    }
}

static inline uint8_t ma_publish_byte(const ma_state_t *st, const ma_radio_t *r, uint8_t op_meter_mode) {
    uint8_t mode = ma_get_mode(st);
    uint8_t cur_dir = ma_eligible_dir(r, mode);
    if (cur_dir == 0u || cur_dir != st->active_dir) return 0u;
    if (st->pub_byte == 0u || st->pub_byte > 99u) return 0u;
    if (cur_dir == 1u) {
        if ((op_meter_mode & 0x10u) != 0u) return 0u;
    } else {
        if ((op_meter_mode & 0x17u) != 0x10u) return 0u;
    }
    return st->pub_byte;
}

static inline void ma_panel_compose(
    uint8_t bar_page3[MA_BAR_COLS],
    uint8_t screen_tag,
    uint8_t op_meter_avg,
    uint8_t op_meter_mode,
    uint8_t meter_and_bcd_flags,
    uint8_t display_state,
    uint8_t meter_peak_value
) {
    if (screen_tag != 0x20u) return;
    if (op_meter_avg == 0u || op_meter_avg > 99u) return;

    uint8_t avg_cols = (uint8_t)(op_meter_avg - 1u);
    uint8_t c0 = (avg_cols >= 2u) ? (uint8_t)(avg_cols - 2u) : 0u;
    if (c0 > 96u) c0 = 96u;
    uint8_t c1 = (uint8_t)(c0 + 1u);

    if ((meter_and_bcd_flags & 0x04u) == 0u &&
        (op_meter_mode & 0xc0u) != 0u &&
        (display_state & 0x40u) != 0u &&
        meter_peak_value != 0u) {
        uint16_t prod = (uint16_t)meter_peak_value * 98u + 128u;
        uint8_t pk = (uint8_t)(prod >> 8);
        if (pk > MA_BAR_COLS) pk = MA_BAR_COLS;
        if (pk > 0u) {
            uint8_t pk_hi = (uint8_t)(pk - 1u);
            uint8_t pk_lo = (pk >= 2u) ? (uint8_t)(pk - 2u) : 0u;
            /* Skip if average marker would overlap or touch the stock peak marker. */
            if (c0 <= (uint8_t)(pk_hi + 1u) && (uint8_t)(c1 + 1u) >= pk_lo) {
                return;
            }
        }
    }

    bar_page3[c0] ^= MA_NOTCH_MASK;
    bar_page3[c1] ^= MA_NOTCH_MASK;
}

#endif
