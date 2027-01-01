/*
 * Shared canonical RX / normal-screen / idle safety guard bitmasks and
 * predicates for host C99 behavioral models and unit tests.
 *
 * Original code (MIT). Keep in lockstep with include/rx_guards.inc.
 */

#ifndef FT891_SHARED_RX_GUARDS_H
#define FT891_SHARED_RX_GUARDS_H

#include <stdbool.h>
#include <stdint.h>

/* TX / carrier / PTT idle guards */
#define FT891_GUARD_WAIT_TX 0x80u       /* wait_display_flags bit 7: TX active */
#define FT891_GUARD_MOX 0xf8u           /* mox_flags bits 7..3: MOX/TUNE/DVS/keyer */
#define FT891_GUARD_CW_SPOT_TX 0x02u    /* cw_spot_flags bit 1: TX-Bus/DATA carrier */
#define FT891_GUARD_CW_SPOT_AUD 0x04u   /* cw_spot_flags bit 2: CW Spot active */
#define FT891_GUARD_CAT_TX 0x80u        /* cat_control_flags bit 7: CAT TX */
#define FT891_GUARD_PHDR_TX 0x04u       /* io_phdr bit 2: TX relay / hardware TX */

/* Radio / Menu mode guards (0xff2023):
 * Stock MAIN 01-10 leaves bit 1 (0x02, dirty) sticky until reboot after any
 * Menu edit, and leaves bit 2 (0x04, edit) stale on RX when exiting Menu edit
 * directly via F/BAND. Active Menu edit always has bit 3 set (0x0c/0x0e), so
 * normal RX guards must mask 0x89 only (never 0x8f, 0x8d, or != 0). */
#define FT891_GUARD_RADIO_NORMAL 0x89u      /* bit 7 align, bit 3 menu (browse or edit), bit 0 reset */
#define FT891_GUARD_RADIO_BROWSE_MASK 0x8du /* bits 7, 3, 2, 0 */
#define FT891_GUARD_RADIO_BROWSE_VAL 0x08u  /* menu active, not edit/align/reset */

/* Popup / list / special-screen guards */
#define FT891_GUARD_POPUP_HIGH 0xf0u       /* bits 7..4: F-LIST/Band/Mode/Meter */
#define FT891_GUARD_POPUP_ALL 0xf8u        /* bits 7..3: + aux DSP bar */
#define FT891_GUARD_POPUP_FLIST_ONLY 0x80u /* F-LIST open alone */
#define FT891_GUARD_LIST 0x90u             /* panel_list_screen_flags: Mem/QMB */
#define FT891_GUARD_SPECIAL 0x82u          /* panel_special_mode_flags: special + Version Info */
#define FT891_GUARD_CW_EDIT 0x80u          /* cw_edit_and_list_flags bit 7: CW edit */
#define FT891_GUARD_TUNER_SCOPE 0x02u      /* tuner_active_flags bit 1: scope screen */
#define FT891_GUARD_VFO_MEM_TEMP 0x40u     /* vfo_temp_and_tx_flags bit 6: Mem Temp */
#define FT891_GUARD_PANEL_TEST 0x08u       /* panel_test_mode_flags bit 3: test mode */
#define FT891_GUARD_PANEL_TX_TRIGGER 0x80u /* panel_tx_trigger_flags bit 7: startup msg */
#define FT891_GUARD_DIRECT_FREQ 0x40u      /* quick_dial_rounding_flags bit 6: direct frequency entry */

/* Background activity / tuner / ATAS / SWR fault guards */
#define FT891_GUARD_CW_MEM 0x60u      /* cw_mem_play_rec_flags bits 6..5 */
#define FT891_GUARD_DVS 0xc0u         /* dvs_status_flags bits 7..6 */
#define FT891_GUARD_SCAN 0x80u        /* scan_status_flags bit 7 */
#define FT891_GUARD_WAIT_TUNER 0x80u  /* wait_tuner_flags bit 7 (bit 6 can stick on FC-50 abort/unplug) */
#define FT891_GUARD_ATAS 0xb0u        /* atas_active_and_tx_flags bits 7,5,4 */
#define FT891_GUARD_SWR_HW_FAULT 0x40u
#define FT891_GUARD_SWR_ANY_FAULT 0x58u

static inline bool ft891_tx_idle_ok(
    uint8_t wait_display_flags,
    uint8_t tx_rx_seq_state,
    uint8_t mox_flags,
    uint8_t cw_spot_flags,
    uint8_t cat_control_flags,
    uint8_t io_phdr
) {
    return ((wait_display_flags & FT891_GUARD_WAIT_TX) == 0u) &&
           (tx_rx_seq_state == 0u) &&
           ((mox_flags & FT891_GUARD_MOX) == 0u) &&
           ((cw_spot_flags & FT891_GUARD_CW_SPOT_TX) == 0u) &&
           ((cat_control_flags & FT891_GUARD_CAT_TX) == 0u) &&
           ((io_phdr & FT891_GUARD_PHDR_TX) == 0u);
}

static inline bool ft891_chord_screen_base_ok(
    uint8_t panel_special_mode_flags,
    uint8_t panel_list_screen_flags,
    uint8_t cw_edit_and_list_flags
) {
    return ((panel_special_mode_flags & FT891_GUARD_SPECIAL) == 0u) &&
           ((panel_list_screen_flags & FT891_GUARD_LIST) == 0u) &&
           ((cw_edit_and_list_flags & FT891_GUARD_CW_EDIT) == 0u);
}

static inline bool ft891_screen_base_ok(
    uint8_t panel_special_mode_flags,
    uint8_t panel_list_screen_flags,
    uint8_t cw_edit_and_list_flags,
    uint8_t tuner_active_flags,
    uint8_t vfo_temp_and_tx_flags
) {
    return ft891_chord_screen_base_ok(
               panel_special_mode_flags,
               panel_list_screen_flags,
               cw_edit_and_list_flags
           ) &&
           ((tuner_active_flags & FT891_GUARD_TUNER_SCOPE) == 0u) &&
           ((vfo_temp_and_tx_flags & FT891_GUARD_VFO_MEM_TEMP) == 0u);
}

#endif /* FT891_SHARED_RX_GUARDS_H */
