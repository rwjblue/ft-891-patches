/*
 * Behavioral model for patches/dynamic-power (TOOL:PWR, code 0xa5).
 *
 * Original code (MIT). Keep in lockstep with entry.s.
 */

#ifndef FT891_DYNAMIC_POWER_H
#define FT891_DYNAMIC_POWER_H

#include <stdbool.h>
#include <stdint.h>

#include "include/dynamic_power.h"
#include "include/rx_guards.h"

#define DP_ACTION_CODE DP_SHARED_ACTION_CODE
#define DP_CLOSE_RET 0x5258u /* "RX": close MODS grid and invoke RUN_RX */

#define DP_OP_DRAW 0u
#define DP_OP_SELECT 1u
#define DP_OP_RUN_RX 7u
#define DP_OP_SHORTCUT 8u

#define DP_MENU_HF_SSB DP_SHARED_MENU_HF_SSB /* 16-01 HF SSB PWR */
#define DP_MENU_HF_AM DP_SHARED_MENU_HF_AM   /* 16-02 HF AM PWR */
#define DP_MENU_HF_PWR DP_SHARED_MENU_HF_PWR /* 16-03 HF PWR (CW/FM/RTTY/DATA) */
#define DP_MENU_6M_SSB DP_SHARED_MENU_6M_SSB /* 16-04 50M SSB PWR */
#define DP_MENU_6M_AM DP_SHARED_MENU_6M_AM   /* 16-05 50M AM PWR */
#define DP_MENU_6M_PWR DP_SHARED_MENU_6M_PWR /* 16-06 50M PWR (CW/FM/RTTY/DATA) */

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

    bool has_fdp1;
    bool has_fpw1;

    /* Observability */
    unsigned int aux_close_calls;
    unsigned int fdp1_recall_calls;
    uint8_t last_fdp1_menu;
    unsigned int fpw1_recall_calls;
    uint8_t last_fpw1_menu;
    unsigned int beep_confirm_calls;
} DynamicPowerState;

/*
 * Resolve the active TX VFO's stock power menu index (0x84..0x89).
 * Shared with menu-favorites and shift-multi via include/dynamic_power.h.
 */
static inline uint8_t dp_resolve_tx_pwr(uint8_t band_group, uint8_t tx_mode) {
    return dp_shared_resolve_tx_pwr(band_group, tx_mode);
}

static inline bool dp_rx_ok(const DynamicPowerState *s) {
    return ft891_tx_idle_ok(
               s->wait_display_flags,
               s->tx_rx_seq_state,
               s->mox_flags,
               s->cw_spot_flags,
               s->cat_control_flags,
               s->io_phdr
           ) &&
           ft891_screen_base_ok(
               s->panel_special_mode_flags,
               s->panel_list_screen_flags,
               s->cw_edit_and_list_flags,
               s->tuner_active_flags,
               s->vfo_temp_and_tx_flags
           ) &&
           ((s->radio_mode_flags & FT891_GUARD_RADIO_NORMAL) == 0u) &&
           ((s->panel_popup_screen_flags & FT891_GUARD_POPUP_HIGH) == 0u);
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
    if (s->has_fdp1) {
        s->fdp1_recall_calls++;
        s->last_fdp1_menu = idx;
    } else if (s->has_fpw1) {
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
