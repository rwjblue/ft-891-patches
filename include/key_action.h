/*
 * Shared physical-key -> F-LIST action resolution and 32-key debounced
 * hold-mask helpers for host C99 behavioral models and unit tests.
 *
 * Original code (MIT). Keep in lockstep with include/key_action.inc.
 */

#ifndef FT891_SHARED_KEY_ACTION_H
#define FT891_SHARED_KEY_ACTION_H

#include <stdint.h>

#include "include/rx_guards.h"

/* Physical key codes (debounced_key_matrix bit indices 0..31) */
#define FT891_KEY_MULTI   0u
#define FT891_KEY_F       1u
#define FT891_KEY_A       2u
#define FT891_KEY_B       3u
#define FT891_KEY_CLAR    4u
#define FT891_KEY_C       5u
#define FT891_KEY_FH2_1   0x10u
#define FT891_KEY_FH2_2   0x11u
#define FT891_KEY_FH2_3   0x12u
#define FT891_KEY_FH2_4   0x13u
#define FT891_KEY_FH2_5   0x14u
#define FT891_KEY_FH2_MEM 0x15u
#define FT891_KEY_FH2_ENT 0x1au
#define FT891_KEY_FH2_DEC 0x1bu

/* Stock F-LIST function IDs for voice/CW memory channels */
#define FT891_FLIST_CH1   25u
#define FT891_FLIST_CH5   29u
#define FT891_FLIST_NONE  0xffu

/*
 * Resolve a physical key code (0..31) on a clean operating screen (after any
 * earlier modal_key overrides such as softkey-pages) to a stock F-LIST
 * function ID (0..42), or FT891_FLIST_NONE (0xff) if none.
 *   - Front-panel [A]/[B]/[C] (2/3/5) -> soft_key_assignments[0..2]
 *   - FH-2 keypad 1..5 (0x10..0x14)   -> CH1..CH5 (25..29) when not in
 *     direct frequency entry (quick_dial_rounding_flags bit 6 == 0).
 */
static inline uint8_t ft891_key_resolve_flist_id(
    uint8_t key,
    const uint8_t soft_key_assignments[3],
    uint8_t quick_dial_rounding_flags
) {
    if (key == FT891_KEY_A) return soft_key_assignments[0];
    if (key == FT891_KEY_B) return soft_key_assignments[1];
    if (key == FT891_KEY_C) return soft_key_assignments[2];
    if (key >= FT891_KEY_FH2_1 && key <= FT891_KEY_FH2_5) {
        if ((quick_dial_rounding_flags & FT891_GUARD_DIRECT_FREQ) != 0u) {
            return FT891_FLIST_NONE;
        }
        return (uint8_t)(FT891_FLIST_CH1 + (key - FT891_KEY_FH2_1));
    }
    return FT891_FLIST_NONE;
}

/*
 * Return non-zero if any debounced key across debounced_key_matrix[0..3]
 * (keys 0..31) other than the optionally still-held arming key is currently
 * down. Clears *hold_active to 0 once the arming key releases (or if
 * held_key >= 32).
 */
static inline uint8_t ft891_key_any_other_down_32(
    const uint8_t debounced_key_matrix[4],
    uint8_t held_key,
    uint8_t *hold_active
) {
    uint8_t mask_byte = 0xffu;
    uint8_t keep_mask = 0xffu;

    if (*hold_active != 0u) {
        if (held_key < 32u) {
            uint8_t bidx = (uint8_t)(held_key >> 3);
            uint8_t bit = (uint8_t)(1u << (held_key & 7u));
            if ((debounced_key_matrix[bidx] & bit) != 0u) {
                mask_byte = bidx;
                keep_mask = (uint8_t)~bit;
            } else {
                *hold_active = 0u;
            }
        } else {
            *hold_active = 0u;
        }
    }

    uint8_t acc = 0u;
    for (uint8_t i = 0u; i < 4u; ++i) {
        uint8_t v = debounced_key_matrix[i];
        if (i == mask_byte) {
            v &= keep_mask;
        }
        acc |= v;
    }
    return acc;
}

#endif /* FT891_SHARED_KEY_ACTION_H */
