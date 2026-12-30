/* Reference for TX control only. The H8 tests exercise the inactive
 * feedback overlay in these otherwise idle timer/snapshot fields. */
#ifndef FT891_TX_BUS_H
#define FT891_TX_BUS_H

#include <stdint.h>

#include "include/rx_guards.h"

#define TXB_REQUEST        1u
#define TXB_POWER_LOCK     2u
#define TXB_MAGIC          0x5154u /* 'QT' */
#define TXB_TIMEOUT_TICKS  1000u   /* 1000 x 10 ms = 10.00 s */
#define TXB_POWER_CAP_W    5u      /* legacy and Sweep limit */
#define TXB_QUICK_TUNE     1u
#define TXB_SCAN           2u
#define TXB_WSPR           3u
#define TXB_SCAN_FLAG      4u
#define TXB_WSPR_FLAG      8u
#define TXB_OWNER_MASK     0x0cu
#define TXB_POINT_TIMEOUT  25u
#define TXB_PASS_TIMEOUT   750u
#define TXB_BLANK_TIMEOUT  60u
#define TXB_SCAN_BLANKED   1u
#define TXB_SCAN_HOLD      2u

typedef struct {
    /* Patch scratch RAM (0xFF9030..0xFF9035) */
    uint16_t ram_magic;
    uint16_t ticks;
    uint8_t active;
    uint8_t enc1_snap;

    uint8_t cap_w; /* per-request limit through teardown */
    uint8_t scan_flags; /* Owner 2 hold/blank state */
    uint8_t burst_ticks; /* Owner 2 per-point / per-blank timeout */

    /* Relevant stock MAIN RAM / flags */
    uint8_t io_porti;                 /* 0xfffba1, bit 0 = active-low PLL/SWR fault (1 = OK) */
    uint8_t io_phdr;                  /* 0xfffba4, bit 1 = TX/RX relay, bit 2 = RF gate */
    uint8_t tx_rx_seq_state;          /* 0xff23fc */
    uint8_t tx_carrier_blank_timer;   /* 0xff23fe */
    uint8_t dial_motion_flags;        /* 0xff200d (bit 0 = 10 ms pulse) */
    uint8_t key_event_flags;          /* 0xff200f */
    uint8_t wait_display_flags;       /* 0xff2011 (bit 7 = TX) */
    uint8_t swr_display_flags;        /* 0xff2013 (bit 6 = alarm, bit 4 = Hi-SWR) */
    uint8_t mox_flags;                /* 0xff2018 (bits 7..3 = PTT/MOX/CW/CAT/TX-REQ) */
    uint8_t cw_spot_flags;            /* 0xff2019 (bit 1 = carrier TX source) */
    uint8_t vfo_temp_and_tx_flags;    /* 0xff201a (bit 0 TX inhibit, 6 temp list) */
    uint8_t quick_dial_rounding_flags;/* 0xff201c (bit 7 = TX inhibit) */
    uint8_t radio_mode_flags;         /* 0xff2023 (bits 7,3,0 = align/menu/reset) */
    uint8_t cw_edit_and_list_flags;   /* 0xff2024 (bit 7 = CW edit) */
    uint8_t scan_status_flags;        /* 0xff2026 (bit 7 = scan active) */
    uint8_t wait_tuner_flags;         /* 0xff2027 (bit 7 = FC-50 active) */
    uint8_t panel_popup_screen_flags; /* 0xff2031 (bits 7..4 = popups) */
    uint8_t panel_list_screen_flags;  /* 0xff2032 (bits 7,4 = lists) */
    uint8_t cat_control_flags;        /* 0xff2034 (bit 7 = CAT TX) */
    uint8_t panel_special_mode_flags; /* 0xff2045 (bit 7 special, 1 version) */
    uint8_t atas_active_and_tx_flags; /* 0xff2054 (bits 7,5,4 = ATAS queued/active/TX; bit 6 = selected) */
    uint8_t panel_enc1_raw;           /* 0xff241f (main VFO encoder count) */
    uint8_t debounced_key_matrix_1;   /* 0xff2411 (bits 3..4 = BAND/FAST) */
    uint8_t tx_meter_swr_bar;         /* 0xff2448 */
    uint8_t tx_meter_swr;             /* 0xff893d */
    uint8_t panel_meter_mode_byte;    /* 0xff2c2e */
    uint8_t payload_meter_mode_byte;  /* 0xff24a0 (payload + 12) */

    uint32_t held_keys;              /* Host mask: bit n = key n (MULTI is 0) */
    uint8_t panel_link, panel_test_mode_flags, panel_tx_trigger_flags;

    /* Test-only environment inputs / counters */
    uint8_t tx_band_allowed;          /* result of tx_band_check_update() */
    uint8_t ext_data_ptt_active;      /* physical io_port2 bit 4 low */
    uint8_t error_beeps;
} txb_state_t;

static inline void txb_ensure_init(txb_state_t *s) {
    if (s->ram_magic != TXB_MAGIC) {
        s->active = 0u;
        s->enc1_snap = 0u;
        s->ticks = 0u;
        s->scan_flags = 0u;
        s->burst_ticks = 0u;
        s->ram_magic = TXB_MAGIC;
    }
}

static inline uint8_t txb_can_start(const txb_state_t *s, uint8_t owner, int shortcut) {
    if (shortcut) {
        if (owner != TXB_QUICK_TUNE || (s->held_keys != 4u && s->held_keys != 8u &&
                                        s->held_keys != 32u)) return 0u;
    } else if (s->held_keys != (owner == TXB_QUICK_TUNE ? 1u : 0u)) return 0u;
    if (s->active ||
        (s->panel_link & 0x90u) != 0x80u) return 0u;
    if ((s->panel_test_mode_flags & FT891_GUARD_PANEL_TEST) ||
        (s->panel_tx_trigger_flags & FT891_GUARD_PANEL_TX_TRIGGER)) return 0u;
    if ((s->swr_display_flags & FT891_GUARD_SWR_HW_FAULT) != 0u) return 0u;
    if (!ft891_tx_idle_ok(
            s->wait_display_flags,
            s->tx_rx_seq_state,
            s->mox_flags,
            s->cw_spot_flags,
            s->cat_control_flags,
            s->io_phdr
        )) return 0u;
    if (!ft891_chord_screen_base_ok(
            s->panel_special_mode_flags,
            s->panel_list_screen_flags,
            s->cw_edit_and_list_flags
        )) return 0u;
    if ((s->radio_mode_flags & FT891_GUARD_RADIO_NORMAL) != 0u) return 0u;
    if ((s->panel_popup_screen_flags & FT891_GUARD_POPUP_ALL) != 0u) return 0u;
    if ((s->atas_active_and_tx_flags & FT891_GUARD_ATAS) != 0u) return 0u;
    if ((s->wait_tuner_flags & 0x80u) != 0u) return 0u;
    if ((s->scan_status_flags & FT891_GUARD_SCAN) != 0u) return 0u;
    if ((s->quick_dial_rounding_flags & 0x80u) != 0u) return 0u;
    if ((s->vfo_temp_and_tx_flags & 0x41u) != 0u) return 0u;
    return 1u;
}

/* Function Pages calls RUN_RX synchronously after closing the grid. */
static inline void txb_start(txb_state_t *s, uint8_t owner, int shortcut,
                             uint8_t watts, uint8_t seconds) {
    if (watts < 5 || watts > 10 || seconds < 2 || seconds > 30) return;
    if (owner != TXB_QUICK_TUNE && owner != TXB_SCAN) return;
    txb_ensure_init(s);
    if (!txb_can_start(s, owner, shortcut)) return;
    if (!s->tx_band_allowed) {
        s->error_beeps++;
        return;
    }
    s->enc1_snap = s->panel_enc1_raw;
    s->cap_w = owner == TXB_SCAN ? TXB_POWER_CAP_W : watts;
    s->scan_flags = 0u;
    s->burst_ticks = 0u;
    s->ticks = owner == TXB_SCAN ? TXB_POINT_TIMEOUT : seconds * 100u;
    s->active = TXB_REQUEST | TXB_POWER_LOCK | (owner == TXB_SCAN ? TXB_SCAN_FLAG : 0);
}

static inline uint8_t txb_start_scan_hold(txb_state_t *s) {
    txb_ensure_init(s);
    if (!txb_can_start(s, TXB_SCAN, 0)) return 0u;
    if ((s->io_phdr & 0x06u) != 0u || (s->io_porti & 0x01u) == 0u) return 0u;
    if (!s->tx_band_allowed) {
        s->error_beeps++;
        return 1u;
    }
    s->enc1_snap = s->panel_enc1_raw;
    s->cap_w = TXB_POWER_CAP_W;
    s->scan_flags = TXB_SCAN_HOLD;
    s->burst_ticks = TXB_POINT_TIMEOUT;
    s->ticks = TXB_PASS_TIMEOUT;
    s->active = TXB_REQUEST | TXB_POWER_LOCK | TXB_SCAN_FLAG;
    return 1u;
}

static inline uint8_t txb_scan_blank(txb_state_t *s) {
    txb_ensure_init(s);
    if (s->active != (TXB_SCAN_FLAG | TXB_REQUEST | TXB_POWER_LOCK)) return 0u;
    if ((s->scan_flags & TXB_SCAN_HOLD) == 0u) return 0u;
    s->scan_flags |= TXB_SCAN_BLANKED;
    s->burst_ticks = TXB_BLANK_TIMEOUT;
    s->cw_spot_flags |= 0x40u;
    s->tx_carrier_blank_timer = 255u;
    return 1u;
}

static inline uint8_t txb_scan_unblank(txb_state_t *s) {
    txb_ensure_init(s);
    if (s->active != (TXB_SCAN_FLAG | TXB_REQUEST | TXB_POWER_LOCK)) return 0u;
    if ((s->scan_flags & (TXB_SCAN_HOLD | TXB_SCAN_BLANKED)) != (TXB_SCAN_HOLD | TXB_SCAN_BLANKED)) return 0u;
    if (s->tx_rx_seq_state != 3u || (s->io_phdr & 0x06u) != 0x02u) return 0u;
    if ((s->io_porti & 0x01u) == 0u) return 0u;
    if (!s->tx_band_allowed) {
        s->cw_spot_flags &= (uint8_t)~0x40u;
        s->tx_carrier_blank_timer = 0u;
        s->scan_flags = 0u;
        s->burst_ticks = 0u;
        s->ticks = 0u;
        s->active &= TXB_POWER_LOCK | TXB_SCAN_FLAG;
        return 0u;
    }
    s->burst_ticks = TXB_POINT_TIMEOUT;
    s->scan_flags &= (uint8_t)~TXB_SCAN_BLANKED;
    s->cw_spot_flags &= (uint8_t)~0x40u;
    s->tx_carrier_blank_timer = 0u;
    return 1u;
}

static inline uint8_t txb_start_wspr(txb_state_t *s, uint8_t watts, uint8_t seconds) {
    if (watts < 5u || watts > 10u || seconds < 1u || seconds > 120u) return 0u;
    txb_ensure_init(s);
    if (!txb_can_start(s, TXB_WSPR, 0)) return 0u;
    if ((s->io_phdr & 0x06u) != 0u || (s->io_porti & 0x01u) == 0u) return 0u;
    if ((s->swr_display_flags & 0x50u) != 0u) return 0u;
    if (!s->tx_band_allowed) {
        s->error_beeps++;
        return 1u;
    }
    s->enc1_snap = s->panel_enc1_raw;
    s->cap_w = watts;
    s->scan_flags = 0u;
    s->burst_ticks = 0u;
    s->ticks = (uint16_t)seconds * 100u;
    s->active = TXB_REQUEST | TXB_POWER_LOCK | TXB_WSPR_FLAG;
    return 1u;
}

static inline void txb_run_rx(txb_state_t *s, uint8_t owner) {
    txb_start(s, owner, 0, TXB_POWER_CAP_W, TXB_TIMEOUT_TICKS / 100u);
}

static inline void txb_on_seq_poll(txb_state_t *s) {
    /* Stock tx_poll_data_ptt runs first. */
    if (s->ext_data_ptt_active) {
        s->cat_control_flags &= (uint8_t)~0x80u;
        s->cw_spot_flags |= 0x02u;
    } else {
        s->cw_spot_flags &= (uint8_t)~0x02u;
    }

    txb_ensure_init(s);
    if (s->active == (TXB_SCAN_FLAG | TXB_REQUEST | TXB_POWER_LOCK)) {
        if (s->held_keys || !(s->panel_link & 0x80u)) goto abort_tune;
        if ((s->scan_flags & (TXB_SCAN_HOLD | TXB_SCAN_BLANKED)) == TXB_SCAN_HOLD &&
            (s->io_porti & 0x01u) == 0u) goto abort_tune;
    } else if (s->active == (TXB_WSPR_FLAG | TXB_REQUEST | TXB_POWER_LOCK)) {
        if (s->held_keys || !(s->panel_link & 0x80u)) goto abort_tune;
        if ((s->io_porti & 0x01u) == 0u) goto abort_tune;
        if ((s->swr_display_flags & 0x50u) != 0u) goto abort_tune;
    } else if (s->active != (TXB_REQUEST | TXB_POWER_LOCK)) goto unlock;

    if ((s->cw_spot_flags & 0x02u) != 0u ||
        (s->mox_flags & 0xf8u) != 0u ||
        (s->cat_control_flags & 0x80u) != 0u ||
        (s->held_keys & (s->held_keys - 1u)) ||
        (s->debounced_key_matrix_1 & 0x18u) != 0u ||
        s->panel_enc1_raw != s->enc1_snap ||
        (s->swr_display_flags & FT891_GUARD_SWR_HW_FAULT) != 0u ||
        (s->atas_active_and_tx_flags & 0xb0u) != 0u ||
        (s->wait_tuner_flags & 0x80u) != 0u ||
        (s->radio_mode_flags & 0x80u) != 0u ||
        s->tx_rx_seq_state >= 10u) goto abort_tune;

    if (s->dial_motion_flags & 1u) {
        if (!s->ticks || !--s->ticks) goto abort_tune;
        if ((s->scan_flags & TXB_SCAN_HOLD) && (!s->burst_ticks || !--s->burst_ticks)) goto abort_tune;
    }
    s->cw_spot_flags |= 0x02u;
    if (s->scan_flags & TXB_SCAN_BLANKED) {
        s->cw_spot_flags |= 0x40u;
        s->tx_carrier_blank_timer = 255u;
    }
    return;

abort_tune:
    if ((s->active & TXB_SCAN_FLAG) && (s->scan_flags & TXB_SCAN_BLANKED)) {
        s->cw_spot_flags &= (uint8_t)~0x40u;
        s->tx_carrier_blank_timer = 0u;
    }
    s->scan_flags = 0u;
    s->burst_ticks = 0u;
    s->ticks = 0u;
    s->active &= TXB_POWER_LOCK | TXB_OWNER_MASK;
unlock:
    if (!s->tx_rx_seq_state && !(s->io_phdr & 0x06u) && !(s->wait_display_flags & 0x80u)) {
        s->active = 0u;
        s->scan_flags = 0u;
        s->burst_ticks = 0u;
    }
}

static inline uint8_t txb_power_cap(txb_state_t *s, uint8_t watts) {
    /* Stock 10 W cap for ATAS / FC-50 runs first. */
    if ((((s->atas_active_and_tx_flags & 0x20u) != 0u) ||
         ((s->wait_tuner_flags & 0x80u) != 0u)) &&
        watts > 10u) {
        watts = 10u;
    }
    txb_ensure_init(s);
    uint8_t limit = s->cap_w >= 5 && s->cap_w <= 10 ? s->cap_w : TXB_POWER_CAP_W;
    if ((s->active & TXB_POWER_LOCK) && watts > limit) {
        watts = limit;
    }
    return watts;
}

static inline uint8_t txb_status(txb_state_t *s, uint8_t owner) {
    if (owner != TXB_QUICK_TUNE && owner != TXB_SCAN && owner != TXB_WSPR) return 0u;
    txb_ensure_init(s);
    uint8_t want = owner == TXB_SCAN ? TXB_SCAN_FLAG : (owner == TXB_WSPR ? TXB_WSPR_FLAG : 0u);
    if ((s->active & TXB_OWNER_MASK) != want) return 0u;
    return s->active & (TXB_REQUEST | TXB_POWER_LOCK);
}

static inline void txb_cancel(txb_state_t *s, uint8_t owner) {
    if (txb_status(s, owner) != (TXB_REQUEST | TXB_POWER_LOCK)) return;
    if (owner == TXB_SCAN && (s->scan_flags & TXB_SCAN_BLANKED)) {
        s->cw_spot_flags &= (uint8_t)~0x40u;
        s->tx_carrier_blank_timer = 0u;
    }
    if (owner == TXB_SCAN) {
        s->scan_flags = 0u;
        s->burst_ticks = 0u;
    }
    s->ticks = 0u;
    s->active &= TXB_POWER_LOCK | TXB_OWNER_MASK;
}

#endif
