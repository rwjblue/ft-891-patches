/*
 * Shared host behavioral model helpers for live RX Menu edit-and-save
 * (and 28-byte operating-screen Menu/power toasts via include/dynamic_power.h).
 *
 * Original code (MIT). Keep in lockstep with include/menu_live.inc.
 */

#ifndef FT891_SHARED_MENU_LIVE_H
#define FT891_SHARED_MENU_LIVE_H

#include <stdint.h>

#include "include/dynamic_power.h"

#define MENU_LIVE_DIRTY_BIT 0x02u

typedef void (*menu_live_step_fn)(void *ctx, uint8_t menu_idx);
typedef void (*menu_live_save_fn)(void *ctx, uint8_t cursor_at_save);

/*
 * Mirrors MENU_LIVE_DEFINE_EDIT_AND_SAVE:
 *   1. Saves *menu_selected_index
 *   2. Sets *menu_selected_index = menu_idx and clears dirty bit 1
 *   3. Runs step_fn
 *   4. Restores *menu_selected_index BEFORE calling save_fn
 *   5. Runs save_fn and clears dirty bit 1
 */
static inline void menu_live_edit_and_save(
    uint8_t *menu_selected_index,
    uint8_t *radio_mode_flags,
    uint8_t menu_idx,
    menu_live_step_fn step_fn,
    menu_live_save_fn save_fn,
    void *ctx
) {
    uint8_t saved_idx = *menu_selected_index;
    *menu_selected_index = menu_idx;
    *radio_mode_flags &= (uint8_t)~MENU_LIVE_DIRTY_BIT;
    if (step_fn != 0) {
        step_fn(ctx, *menu_selected_index);
    }
    /* Restore cursor before saving so FRAM preserves the operator's Menu cursor. */
    *menu_selected_index = saved_idx;
    if (save_fn != 0) {
        save_fn(ctx, *menu_selected_index);
    }
    *radio_mode_flags &= (uint8_t)~MENU_LIVE_DIRTY_BIT;
}

#endif /* FT891_SHARED_MENU_LIVE_H */
