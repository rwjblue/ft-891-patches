/* Reference model for patches/quick-tune (FT-891 5 W CW Quick Tune carrier). */
#ifndef FT891_QUICK_TUNE_H
#define FT891_QUICK_TUNE_H

#include <stdint.h>

#define QT_REQUEST        1u
#define QT_POWER_LOCK     2u
#define QT_MAGIC          0x5154u /* 'QT' */
#define QT_TIMEOUT_TICKS  1000u   /* 1000 x 10 ms = 10.00 s */
#define QT_POWER_CAP_W    5u      /* hard 5 W CW carrier cap */
#define QT_METER_SWR      2u      /* stock SWR meter scale ID */

typedef struct {
    /* Patch scratch RAM (0xFF9030..0xFF9035) */
    uint16_t ram_magic;
    uint16_t ticks;
    uint8_t active;
    uint8_t enc1_snap;

    /* Relevant stock MAIN RAM / flags */
    uint8_t io_phdr;                  /* 0xfffba4, bit 2 = RF gate */
    uint8_t tx_rx_seq_state;          /* 0xff23fc */
    uint8_t dial_motion_flags;        /* 0xff200d (bit 0 = 10 ms pulse) */
    uint8_t key_event_flags;          /* 0xff200f */
    uint8_t wait_display_flags;       /* 0xff2011 (bit 7 = TX) */
    uint8_t swr_display_flags;        /* 0xff2013 (bit 6 = alarm, bit 4 = Hi-SWR) */
    uint8_t mox_flags;                /* 0xff2018 (bits 7..3 = PTT/MOX/CW/CAT/TX-REQ) */
    uint8_t cw_spot_flags;            /* 0xff2019 (bit 1 = carrier TX source) */
    uint8_t vfo_temp_and_tx_flags;    /* 0xff201a (bit 0 = TX inhibit) */
    uint8_t quick_dial_rounding_flags;/* 0xff201c (bit 7 = TX inhibit) */
    uint8_t radio_mode_flags;         /* 0xff2023 (bits 7,3,0 = align/menu/reset) */
    uint8_t cw_edit_and_list_flags;   /* 0xff2024 (bit 7 = CW edit) */
    uint8_t scan_status_flags;        /* 0xff2026 (bit 7 = scan active) */
    uint8_t wait_tuner_flags;         /* 0xff2027 (bit 7 = FC-50 active) */
    uint8_t panel_popup_screen_flags; /* 0xff2031 (bits 7..4 = popups) */
    uint8_t panel_list_screen_flags;  /* 0xff2032 (bits 7,4 = lists) */
    uint8_t cat_control_flags;        /* 0xff2034 (bit 7 = CAT TX) */
    uint8_t panel_special_mode_flags; /* 0xff2045 (bit 7 = special mode) */
    uint8_t atas_active_and_tx_flags; /* 0xff2054 (bits 6..4 = ATAS active/TX) */
    uint8_t panel_enc1_raw;           /* 0xff241f (main VFO encoder count) */
    uint8_t debounced_key_matrix_1;   /* 0xff2411 (bits 3..4 = BAND/FAST) */
    uint8_t tx_meter_swr_bar;         /* 0xff2448 */
    uint8_t tx_meter_swr;             /* 0xff893d */
    uint8_t panel_meter_mode_byte;    /* 0xff2c2e */
    uint8_t payload_meter_mode_byte;  /* 0xff24a0 (payload + 12) */

    /* Test-only environment inputs / counters */
    uint8_t tx_band_allowed;          /* result of tx_band_check_update() */
    uint8_t ext_data_ptt_active;      /* physical io_port2 bit 4 low */
    uint8_t error_beeps;
} qt_state_t;

static inline void qt_ensure_init(qt_state_t *s) {
    if (s->ram_magic != QT_MAGIC) {
        s->active = 0u;
        s->enc1_snap = 0u;
        s->ticks = 0u;
        s->ram_magic = QT_MAGIC;
    }
}

static inline uint8_t qt_can_start(const qt_state_t *s) {
    if (s->tx_rx_seq_state != 0u) return 0u;
    if ((s->panel_special_mode_flags & 0x80u) != 0u) return 0u;
    if ((s->radio_mode_flags & 0x89u) != 0u) return 0u;
    if ((s->cw_edit_and_list_flags & 0x80u) != 0u) return 0u;
    if ((s->panel_list_screen_flags & 0x90u) != 0u) return 0u;
    if ((s->panel_popup_screen_flags & 0xf0u) != 0u) return 0u;
    if ((s->wait_display_flags & 0x80u) != 0u) return 0u;
    if ((s->atas_active_and_tx_flags & 0x70u) != 0u) return 0u;
    if ((s->wait_tuner_flags & 0x80u) != 0u) return 0u;
    if ((s->scan_status_flags & 0x80u) != 0u) return 0u;
    if ((s->quick_dial_rounding_flags & 0x80u) != 0u) return 0u;
    if ((s->vfo_temp_and_tx_flags & 0x01u) != 0u) return 0u;
    if ((s->mox_flags & 0xf8u) != 0u) return 0u;
    if ((s->cw_spot_flags & 0x02u) != 0u) return 0u;
    if ((s->cat_control_flags & 0x80u) != 0u) return 0u;
    return 1u;
}

static inline uint8_t qt_on_f_chord(qt_state_t *s) {
    qt_ensure_init(s);
    if (s->active != 0u) {
        s->active = QT_POWER_LOCK;
        s->ticks = 0u;
        return 1u;
    }
    if (!qt_can_start(s)) {
        return 0u;
    }
    if (!s->tx_band_allowed) {
        s->error_beeps++;
        return 1u;
    }
    s->enc1_snap = s->panel_enc1_raw;
    s->ticks = QT_TIMEOUT_TICKS;
    s->active = QT_REQUEST | QT_POWER_LOCK;
    return 1u;
}

static inline uint8_t qt_on_modal_key(qt_state_t *s, uint8_t key, uint8_t phase) {
    (void)key;
    qt_ensure_init(s);
    if (!(s->active & QT_REQUEST)) {
        return 0u;
    }
    if (phase == 0u) {
        s->active = QT_POWER_LOCK;
        s->ticks = 0u;
        s->key_event_flags |= 0x01u;
    }
    return 1u;
}

static inline void qt_on_seq_poll(qt_state_t *s) {
    /* Stock tx_poll_data_ptt runs first. */
    if (s->ext_data_ptt_active) {
        s->cat_control_flags &= (uint8_t)~0x80u;
        s->cw_spot_flags |= 0x02u;
    } else {
        s->cw_spot_flags &= (uint8_t)~0x02u;
    }

    qt_ensure_init(s);
    if (!(s->active & QT_REQUEST)) goto unlock;

    if ((s->cw_spot_flags & 0x02u) != 0u ||
        (s->mox_flags & 0xf8u) != 0u ||
        (s->cat_control_flags & 0x80u) != 0u ||
        (s->debounced_key_matrix_1 & 0x18u) != 0u ||
        s->panel_enc1_raw != s->enc1_snap ||
        (s->swr_display_flags & 0x50u) != 0u ||
        (s->atas_active_and_tx_flags & 0x70u) != 0u ||
        (s->wait_tuner_flags & 0x80u) != 0u ||
        (s->radio_mode_flags & 0x80u) != 0u ||
        s->tx_rx_seq_state >= 10u) goto abort_tune;

    if ((s->dial_motion_flags & 1u) && (!s->ticks || !--s->ticks)) goto abort_tune;
    s->cw_spot_flags |= 0x02u;
    return;

abort_tune:
    s->ticks = 0u;
    s->active = QT_POWER_LOCK;
unlock:
    if (!s->tx_rx_seq_state && !(s->io_phdr & 4u) && !(s->wait_display_flags & 0x80u)) {
        s->active = 0u;
    }
}

static inline uint8_t qt_power_cap(qt_state_t *s, uint8_t watts) {
    /* Stock 10 W cap for ATAS / FC-50 runs first. */
    if ((((s->atas_active_and_tx_flags & 0x20u) != 0u) ||
         ((s->wait_tuner_flags & 0x80u) != 0u)) &&
        watts > 10u) {
        watts = 10u;
    }
    qt_ensure_init(s);
    if ((s->active & QT_POWER_LOCK) && watts > QT_POWER_CAP_W) {
        watts = QT_POWER_CAP_W;
    }
    return watts;
}

static inline void qt_meter_bar(qt_state_t *s, uint8_t stock_bar, uint8_t stock_cat,
                                uint8_t *out_bar, uint8_t *out_cat) {
    qt_ensure_init(s);
    if (s->active & QT_REQUEST) {
        *out_bar = s->tx_meter_swr_bar;
        *out_cat = s->tx_meter_swr;
    } else {
        *out_bar = stock_bar;
        *out_cat = stock_cat;
    }
}

static inline void qt_meter_badge(qt_state_t *s) {
    qt_ensure_init(s);
    if ((s->active & QT_REQUEST) && (s->wait_display_flags & 0x80u) != 0u) {
        uint8_t mode = (uint8_t)((s->panel_meter_mode_byte & 0xf0u) | QT_METER_SWR);
        s->panel_meter_mode_byte = mode;
        s->payload_meter_mode_byte = mode;
    }
}

#endif
