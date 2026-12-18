/*
 * Behavioral model for patches/dynamic-power (TOOL:PWR, code 0xa5).
 *
 * Original code (MIT). Keep in lockstep with entry.s.
 */

#ifndef FT891_DYNAMIC_POWER_H
#define FT891_DYNAMIC_POWER_H

#include <stdbool.h>
#include <stdint.h>

#define DP_ACTION_CODE 0xa5u
#define DP_CLOSE_RET 0x5258u /* "RX": close MODS grid and invoke RUN_RX */

#define DP_OP_DRAW 0u
#define DP_OP_SELECT 1u
#define DP_OP_RUN_RX 7u
#define DP_OP_SHORTCUT 8u

#define DP_MENU_HF_SSB 0x84u /* 16-01 HF SSB PWR */
#define DP_MENU_HF_AM 0x85u  /* 16-02 HF AM PWR */
#define DP_MENU_HF_PWR 0x86u /* 16-03 HF PWR (CW/FM/RTTY/DATA) */
#define DP_MENU_6M_SSB 0x87u /* 16-04 50M SSB PWR */
#define DP_MENU_6M_AM 0x88u  /* 16-05 50M AM PWR */
#define DP_MENU_6M_PWR 0x89u /* 16-06 50M PWR (CW/FM/RTTY/DATA) */

typedef struct {
    uint8_t synth_tx_pwr_band_group; /* 0xff23af: 0..3 HF, 4..5 50 MHz */
    uint8_t synth_tx_mode_id;        /* 0xff23ab: 0/1 SSB, 4 AM, else CW/FM/RTTY/DATA */

    uint8_t wait_display_flags;
    uint8_t tx_rx_seq_state;
    uint8_t mox_flags;
    uint8_t cw_spot_flags;
    uint8_t cat_control_flags;
    uint8_t io_phdr;
    uint8_t tuner_active_flags;
    uint8_t vfo_temp_and_tx_flags;
    uint8_t radio_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t panel_list_screen_flags;
    uint8_t panel_special_mode_flags;
    uint8_t cw_edit_and_list_flags;

    uint8_t menu_selected_index;
    uint8_t menu_cursor_row;

    bool has_fpw1;

    /* Observability */
    unsigned int aux_close_calls;
    unsigned int fpw1_recall_calls;
    uint8_t last_fpw1_menu;
    unsigned int beep_confirm_calls;
} DynamicPowerState;

/*
 * Resolve the active TX VFO's stock power menu index (0x84..0x89).
 * Bit-identical to power_slot_for_mode in ft-891-firmware-study/c/menu_items.c.
 */
static inline uint8_t dp_resolve_tx_pwr(uint8_t band_group, uint8_t tx_mode) {
    uint8_t idx = (band_group < 4u) ? DP_MENU_HF_SSB : DP_MENU_6M_SSB;
    if (tx_mode < 2u) {
        return idx; /* LSB / USB */
    }
    if (tx_mode == 4u) {
        return (uint8_t)(idx + 1u); /* AM */
    }
    return (uint8_t)(idx + 2u); /* CW / FM / RTTY / DATA */
}

static inline bool dp_rx_ok(const DynamicPowerState *s) {
    if ((s->wait_display_flags & 0x80u) != 0u ||
        s->tx_rx_seq_state != 0u ||
        (s->mox_flags & 0xf8u) != 0u ||
        (s->cw_spot_flags & 0x02u) != 0u ||
        (s->cat_control_flags & 0x80u) != 0u ||
        (s->io_phdr & 0x04u) != 0u ||
        (s->tuner_active_flags & 0x02u) != 0u ||
        (s->vfo_temp_and_tx_flags & 0x40u) != 0u ||
        (s->radio_mode_flags & 0x8fu) != 0u ||
        (s->panel_popup_screen_flags & 0xf0u) != 0u ||
        (s->panel_list_screen_flags & 0x90u) != 0u ||
        (s->panel_special_mode_flags & 0x82u) != 0u ||
        (s->cw_edit_and_list_flags & 0x80u) != 0u) {
        return false;
    }
    return true;
}

static inline uint16_t dp_tool_call(DynamicPowerState *s, uint8_t op, uint8_t cell[6]) {
    if (op == DP_OP_DRAW) {
        if (cell != 0) {
            cell[0] = 0x03u;
            cell[1] = 'P';
            cell[2] = 'W';
            cell[3] = 'R';
            cell[4] = ' ';
            cell[5] = ' ';
        }
        return 0u;
    }
    if (op == DP_OP_SELECT) {
        return DP_CLOSE_RET;
    }
    if (op != DP_OP_RUN_RX && op != DP_OP_SHORTCUT) {
        return 0u;
    }
    if (!dp_rx_ok(s)) {
        return 0u;
    }
    s->aux_close_calls++;
    s->panel_popup_screen_flags &= (uint8_t)~0x08u;

    uint8_t idx = dp_resolve_tx_pwr(s->synth_tx_pwr_band_group, s->synth_tx_mode_id);
    if (s->has_fpw1) {
        s->fpw1_recall_calls++;
        s->last_fpw1_menu = idx;
    } else {
        s->menu_selected_index = idx;
        s->menu_cursor_row = 0u;
        s->radio_mode_flags = (uint8_t)((s->radio_mode_flags & 0xfbu) | 0x08u);
    }
    s->beep_confirm_calls++;
    return 0u;
}

#endif
