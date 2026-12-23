/*
 * Behavioral model for patches/softkey-pages 2.0.0
 * (FT-891 MAIN 01-10 hybrid per-mode Page 1 + universal Page 2 soft keys).
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s /
 * plain.s / mods.s / fk-pages.s so host C unit tests exhaustively verify:
 *   - 4 per-mode Page 1 classes (SSB, CW, DATA/RTTY, FM/AM) -> slots 0..11
 *   - 1 universal Page 2 toggled on [F]+[CLAR]              -> slots 12..14
 *   - 15 independent Menu ('K') / MODS ('M') override records
 *   - TX / CW-in-SSB / alignment guards on mode polling and page toggle
 *   - non-destructive first-boot migration from 1.x ('P') and modekeys ('M')
 */

#ifndef FT891_SOFTKEY_PAGES_H
#define FT891_SOFTKEY_PAGES_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "include/mode_class.h"
#include "include/rx_guards.h"

#define SKP_KEY_CLAR 4u
#define SKP_FLIST_MAX_ID 0x2au /* 42 */
#define SKP_SLOTS 15u
#define SKP_P2_BASE 12u

#define SKP_RAM_MAGIC 0x4832u /* 'H2' */
#define SKP_FRAM_MAGIC 0x48u  /* 'H' */
#define SKP_LEGACY_V1_MAGIC 0x50u /* 'P' */
#define SKP_LEGACY_MK_MAGIC 0x4du /* 'M' */

/* Default Page 1 per-mode banks when FRAM is uninitialized (fresh stock boot) */
#define SKP_DEFAULT_SSB_A 10u /* WDH */
#define SKP_DEFAULT_SSB_B 9u  /* SFT */
#define SKP_DEFAULT_SSB_C 16u /* DNF */
#define SKP_DEFAULT_CW_A 30u  /* SPD */
#define SKP_DEFAULT_CW_B 31u  /* ZIN */
#define SKP_DEFAULT_CW_C 32u  /* APF */
#define SKP_DEFAULT_DATA_A 6u /* ATT */
#define SKP_DEFAULT_DATA_B 12u /* MTR */
#define SKP_DEFAULT_DATA_C 9u /* SFT */
#define SKP_DEFAULT_FM_A 39u  /* RPT */
#define SKP_DEFAULT_FM_B 36u  /* T/D */
#define SKP_DEFAULT_FM_C 37u  /* TNE */

/* Default Page 2 soft keys when FRAM is first initialized: SPL, SCP, NAR (or MODS via FPA1) */
#define SKP_DEFAULT_P2_A 4u  /* SPL */
#define SKP_DEFAULT_P2_B 13u /* SCP */
#define SKP_DEFAULT_P2_C 7u  /* NAR (stock fallback when PAGE:MODS unavailable) */
#define SKP_MODS_PAGE_CODE 0xa0u
#define SKP_MENUBUS_MAX_SLOTS 96u
#define SKP_FK_TOKEN_MENUBUS 0xf0u

#define SKP_SPECIAL_GUARD FT891_GUARD_SPECIAL
#define SKP_RADIO_NORMAL_GUARD FT891_GUARD_RADIO_NORMAL
#define SKP_POPUP_GUARD FT891_GUARD_POPUP_HIGH
#define SKP_CW_EDIT_GUARD FT891_GUARD_CW_EDIT
#define SKP_CW_TEMP_FUNC_BIT 0x02u
#define SKP_LIST_GUARD FT891_GUARD_LIST
#define SKP_KEY_SUPPRESS_BIT 0x01u

typedef struct {
    uint8_t operating_mode; /* 0xff2070 low nibble */
    uint8_t wait_display_flags;
    uint8_t tx_rx_seq_state;
    uint8_t vfo_temp_and_tx_flags;
    uint8_t tuner_active_flags;
    uint8_t panel_special_mode_flags;
    uint8_t panel_test_mode_flags;
    uint8_t radio_mode_flags;
    uint8_t panel_popup_screen_flags;
    uint8_t cw_edit_and_list_flags;
    uint8_t panel_list_screen_flags;
    uint8_t key_event_flags;
    uint8_t soft_key_assignments[3]; /* live 0xff8cee..0xff8cf0 */
    uint16_t softkey_focus_timer;
    bool fpa1_mods_available; /* FPA1 resolves 0xa0 (PAGE:MODS) */

    /* Scratch RAM (0xff8f94..0xff8fef) */
    uint16_t ram_magic;
    uint8_t current_class; /* 0..3 */
    bool migrated;         /* true until first write persists 0x5ba0..0x5bef */
    uint8_t ram_buf[20];   /* [0]='H', [1]=active_page, [2..16]=15 IDs, [17..19]=pad */
    uint8_t records[SKP_SLOTS][4];

    /* Persistent FRAM (0x5ba0..0x5bef) + read-only legacy sources */
    uint8_t fram[80];
    uint8_t legacy_v1_bank[8];     /* 0x5807..0x580e */
    uint8_t legacy_v1_records[24]; /* 0x5b80..0x5b97 */
    uint8_t legacy_mk_bank[14];    /* 0x5600..0x560d */

    uint8_t pending_slot;
    uint8_t pending_menu;
    uint8_t pending_ticks;
    bool prompt_shown;

    /* Observability */
    unsigned int fram_read_calls;
    unsigned int fram_write_calls;
    unsigned int save_16e_calls;
    unsigned int save_170_calls;
    unsigned int beep_confirm_calls;
} SoftkeyPagesState;

static inline uint8_t skp_mode_class(uint8_t operating_mode) {
    return ft891_mode_class(operating_mode);
}

static inline bool skp_buf_is_valid(const uint8_t buf[20]) {
    if (buf[0] != SKP_FRAM_MAGIC || buf[1] > 1u) {
        return false;
    }
    for (unsigned int i = 2u; i < 2u + SKP_SLOTS; ++i) {
        if (buf[i] > SKP_FLIST_MAX_ID) {
            return false;
        }
    }
    return true;
}

static inline bool skp_legacy_v1_valid(const uint8_t buf[8]) {
    if (buf[0] != SKP_LEGACY_V1_MAGIC || buf[1] > 1u) {
        return false;
    }
    for (unsigned int i = 2u; i < 8u; ++i) {
        if (buf[i] > SKP_FLIST_MAX_ID) {
            return false;
        }
    }
    return true;
}

static inline bool skp_legacy_mk_valid(const uint8_t buf[14]) {
    if (buf[0] != SKP_LEGACY_MK_MAGIC) {
        return false;
    }
    for (unsigned int i = 2u; i < 14u; ++i) {
        if (buf[i] > SKP_FLIST_MAX_ID) {
            return false;
        }
    }
    return true;
}

static inline uint8_t skp_sanitize_func(uint8_t val, uint8_t fallback) {
    return (val <= SKP_FLIST_MAX_ID) ? val : fallback;
}

typedef struct {
    uint8_t tag;  /* 'K' (0x4b), 'M' (0x4d), 'B' (0x42), or 0x00 if absent */
    uint8_t code; /* 0..158 ('K'), 0xa0..0xfe or 0x9f inert ('M'), 0..95 ('B'), 0xff absent */
} SkpDecodedRecord;

static inline SkpDecodedRecord skp_decode_record_ex(const uint8_t r[4], unsigned int slot) {
    SkpDecodedRecord out = {0u, 0xffu};
    if (r[0] == 'M') {
        out.tag = 'M';
        if (r[1] != slot || r[2] < 0xa0u || r[2] == 0xffu || (uint8_t)(r[2] ^ r[3]) != 0xffu) {
            out.code = 0x9fu; /* inert, not a stock fallback */
            return out;
        }
        out.code = r[2];
        return out;
    }
    if (r[0] == 'B') {
        if (r[1] != slot || r[2] >= SKP_MENUBUS_MAX_SLOTS || (uint8_t)(r[2] ^ r[3]) != 0xffu) {
            out.tag = 'M';
            out.code = 0x9fu; /* damaged 'B' stays inert, never falls back to stock */
            return out;
        }
        out.tag = 'B';
        out.code = r[2];
        return out;
    }
    if (r[0] != 'K' || r[1] != slot || r[2] > 158u || (uint8_t)(r[2] ^ r[3]) != 0xffu) {
        return out;
    }
    out.tag = 'K';
    out.code = r[2];
    return out;
}

static inline uint8_t skp_decode_record(const uint8_t r[4], unsigned int slot) {
    return skp_decode_record_ex(r, slot).code;
}

static inline unsigned int skp_active_bank_base(const SoftkeyPagesState *s) {
    return (s->ram_buf[1] == 0u) ? (unsigned int)(s->current_class * 3u) : SKP_P2_BASE;
}

static inline void skp_flush_all(SoftkeyPagesState *s) {
    memcpy(s->fram, s->ram_buf, 20u);
    memcpy(s->fram + 20u, s->records, 60u);
    s->migrated = false;
    s->fram_write_calls++;
}

static inline void skp_ensure_loaded(SoftkeyPagesState *s) {
    if (s->ram_magic == SKP_RAM_MAGIC) {
        return;
    }
    s->fram_read_calls++;
    memcpy(s->ram_buf, s->fram, 20u);
    memcpy(s->records, s->fram + 20u, 60u);

    bool sync_live = true;
    if (skp_buf_is_valid(s->ram_buf)) {
        s->migrated = false;
    } else {
        s->migrated = true;
        memset(s->ram_buf, 0xff, sizeof(s->ram_buf));
        memset(s->records, 0xff, sizeof(s->records));
        s->ram_buf[0] = SKP_FRAM_MAGIC;
        s->ram_buf[1] = 0u;
        s->ram_buf[2 + SKP_P2_BASE + 0] = SKP_DEFAULT_P2_A;
        s->ram_buf[2 + SKP_P2_BASE + 1] = SKP_DEFAULT_P2_B;
        s->ram_buf[2 + SKP_P2_BASE + 2] = SKP_DEFAULT_P2_C;

        bool migrate_v1_recs = false;
        if (skp_legacy_v1_valid(s->legacy_v1_bank)) {
            uint8_t v1_p1[3] = {
                s->legacy_v1_bank[2], s->legacy_v1_bank[3], s->legacy_v1_bank[4],
            };
            uint8_t v1_p2[3] = {
                s->legacy_v1_bank[5], s->legacy_v1_bank[6], s->legacy_v1_bank[7],
            };
            uint8_t *active = (s->legacy_v1_bank[1] == 0u) ? v1_p1 : v1_p2;
            for (unsigned int k = 0u; k < 3u; ++k) {
                if (s->soft_key_assignments[k] <= SKP_FLIST_MAX_ID) {
                    active[k] = s->soft_key_assignments[k];
                }
            }
            s->ram_buf[1] = s->legacy_v1_bank[1];
            for (unsigned int c = 0u; c < 4u; ++c) {
                for (unsigned int k = 0u; k < 3u; ++k) {
                    s->ram_buf[2u + c * 3u + k] = v1_p1[k];
                }
            }
            for (unsigned int k = 0u; k < 3u; ++k) {
                s->ram_buf[2u + SKP_P2_BASE + k] = v1_p2[k];
            }
            migrate_v1_recs = true;
        } else if (skp_legacy_mk_valid(s->legacy_mk_bank)) {
            memcpy(&s->ram_buf[2], &s->legacy_mk_bank[2], 12u);
            if (s->fpa1_mods_available) {
                s->records[14][0] = 'M';
                s->records[14][1] = 14u;
                s->records[14][2] = SKP_MODS_PAGE_CODE;
                s->records[14][3] = (uint8_t)~SKP_MODS_PAGE_CODE;
            }
        } else {
            static const uint8_t default_p1[12] = {
                SKP_DEFAULT_SSB_A,  SKP_DEFAULT_SSB_B,  SKP_DEFAULT_SSB_C,
                SKP_DEFAULT_CW_A,   SKP_DEFAULT_CW_B,   SKP_DEFAULT_CW_C,
                SKP_DEFAULT_DATA_A, SKP_DEFAULT_DATA_B, SKP_DEFAULT_DATA_C,
                SKP_DEFAULT_FM_A,   SKP_DEFAULT_FM_B,   SKP_DEFAULT_FM_C,
            };
            memcpy(&s->ram_buf[2], default_p1, 12u);
            if (s->fpa1_mods_available) {
                s->records[14][0] = 'M';
                s->records[14][1] = 14u;
                s->records[14][2] = SKP_MODS_PAGE_CODE;
                s->records[14][3] = (uint8_t)~SKP_MODS_PAGE_CODE;
            }
            migrate_v1_recs = true;
        }
        if (migrate_v1_recs) {
            for (unsigned int k = 0u; k < 3u; ++k) {
                uint8_t code = skp_decode_record(&s->legacy_v1_records[4u * (3u + k)], 3u + k);
                if (code != 0xffu && code != 0x9fu) {
                    uint8_t *dst = s->records[SKP_P2_BASE + k];
                    dst[0] = s->legacy_v1_records[4u * (3u + k)];
                    dst[1] = (uint8_t)(SKP_P2_BASE + k);
                    dst[2] = code;
                    dst[3] = (uint8_t)~code;
                }
                uint8_t p1code = skp_decode_record(&s->legacy_v1_records[4u * k], k);
                if (p1code != 0xffu && p1code != 0x9fu) {
                    for (unsigned int c = 0u; c < 4u; ++c) {
                        unsigned int slot = c * 3u + k;
                        uint8_t *dst = s->records[slot];
                        dst[0] = s->legacy_v1_records[4u * k];
                        dst[1] = (uint8_t)slot;
                        dst[2] = p1code;
                        dst[3] = (uint8_t)~p1code;
                    }
                }
            }
        }
    }

    s->current_class = skp_mode_class(s->operating_mode);
    if (sync_live) {
        unsigned int base = skp_active_bank_base(s);
        for (unsigned int k = 0u; k < 3u; ++k) {
            s->soft_key_assignments[k] = s->ram_buf[2u + base + k];
        }
    }
    s->pending_ticks = 0u;
    s->prompt_shown = false;
    s->ram_magic = SKP_RAM_MAGIC;
}

static inline bool skp_mode_poll(SoftkeyPagesState *s) {
    if ((s->wait_display_flags & 0x80u) != 0u || s->tx_rx_seq_state != 0u ||
        (s->vfo_temp_and_tx_flags & 0x20u) != 0u ||
        (s->radio_mode_flags & 0x80u) != 0u ||
        (s->panel_special_mode_flags & 0x80u) != 0u ||
        (s->panel_test_mode_flags & 0x08u) != 0u) {
        return false;
    }
    if (s->ram_magic != SKP_RAM_MAGIC) {
        skp_ensure_loaded(s);
        return false;
    }
    uint8_t next_class = skp_mode_class(s->operating_mode);
    uint8_t old_class = s->current_class;
    if (next_class == old_class) {
        return false;
    }
    s->current_class = next_class;
    if (s->ram_buf[1] != 0u) {
        /* Page 2 is universal: track class for future flip, never touch live keys. */
        return true;
    }
    bool bank_changed = false;
    for (unsigned int k = 0u; k < 3u; ++k) {
        uint8_t live = s->soft_key_assignments[k];
        if (live <= SKP_FLIST_MAX_ID && s->ram_buf[2u + old_class * 3u + k] != live) {
            s->ram_buf[2u + old_class * 3u + k] = live;
            bank_changed = true;
        }
    }
    if (bank_changed) {
        if (s->migrated) {
            skp_flush_all(s);
        } else {
            memcpy(&s->fram[2u + old_class * 3u], &s->ram_buf[2u + old_class * 3u], 3u);
            s->fram_write_calls++;
        }
    }
    bool live_changed = false;
    for (unsigned int k = 0u; k < 3u; ++k) {
        uint8_t want = s->ram_buf[2u + next_class * 3u + k];
        if (s->soft_key_assignments[k] != want) {
            s->soft_key_assignments[k] = want;
            live_changed = true;
        }
    }
    if (live_changed) {
        s->save_16e_calls++;
        s->save_170_calls++;
    }
    s->pending_ticks = 0u;
    return true;
}

static inline SkpDecodedRecord skp_slot_override_ex(const SoftkeyPagesState *s, unsigned int n) {
    SkpDecodedRecord absent = {0u, 0xffu};
    if (n >= SKP_SLOTS) {
        return absent;
    }
    return skp_decode_record_ex(s->records[n], n);
}

static inline uint8_t skp_slot_override(const SoftkeyPagesState *s, unsigned int n) {
    return skp_slot_override_ex(s, n).code;
}

static inline uint8_t skp_override(const SoftkeyPagesState *s, unsigned int key) {
    if (key >= 3u || s->ram_buf[1] > 1u || s->current_class > 3u) {
        return 0xffu;
    }
    return skp_slot_override(s, skp_active_bank_base(s) + key);
}

static inline uint8_t skp_fk_read_ex(const SoftkeyPagesState *s, unsigned int slot,
                                     uint8_t *mb_slot_out) {
    if (mb_slot_out) {
        *mb_slot_out = 0xffu;
    }
    if (slot >= SKP_SLOTS || !skp_buf_is_valid(s->ram_buf)) {
        return 0xffu;
    }
    SkpDecodedRecord rec = skp_slot_override_ex(s, slot);
    if (rec.tag == 'B') {
        if (mb_slot_out) {
            *mb_slot_out = rec.code;
        }
        return SKP_FK_TOKEN_MENUBUS;
    }
    if (rec.code != 0xffu) {
        return (rec.code == 0x9fu || rec.code > 0xa6u) ? 0xffu : rec.code;
    }
    unsigned int active_base = skp_active_bank_base(s);
    uint8_t id = (slot >= active_base && slot < active_base + 3u)
                     ? s->soft_key_assignments[slot - active_base]
                     : s->ram_buf[2u + slot];
    return id <= SKP_FLIST_MAX_ID ? (uint8_t)(0xc0u + id) : 0xffu;
}

static inline uint8_t skp_fk_read(const SoftkeyPagesState *s, unsigned int slot) {
    return skp_fk_read_ex(s, slot, NULL);
}

static inline bool skp_browse_tap_menubus(SoftkeyPagesState *s, unsigned int key,
                                          uint8_t live_index, uint8_t slot_k) {
    if (key >= 3u || live_index < 159u || slot_k >= SKP_MENUBUS_MAX_SLOTS || s->ram_buf[1] > 1u ||
        s->current_class > 3u || (s->radio_mode_flags & 0x8du) != 8u ||
        (s->wait_display_flags & 0x80u)) {
        s->pending_ticks = 0u;
        return false;
    }
    uint8_t n = (uint8_t)(skp_active_bank_base(s) + key);
    if (s->pending_slot != n || s->pending_menu != live_index || !s->prompt_shown ||
        !s->pending_ticks || s->pending_ticks > 225u) {
        s->pending_slot = n;
        s->pending_menu = live_index;
        s->prompt_shown = false;
        s->pending_ticks = 250u;
        return false;
    }
    uint8_t *r = s->records[n];
    r[0] = 'B';
    r[1] = n;
    r[2] = slot_k;
    r[3] = (uint8_t)~slot_k;
    if (s->migrated) {
        skp_flush_all(s);
    } else {
        memcpy(&s->fram[20u + 4u * n], r, 4u);
        s->fram_write_calls++;
    }
    s->pending_ticks = 0u;
    return true;
}

static inline bool skp_browse_tap(SoftkeyPagesState *s, unsigned int key, uint8_t menu) {
    if (key >= 3u || menu > 158u || s->ram_buf[1] > 1u || s->current_class > 3u ||
        (s->radio_mode_flags & 0x8du) != 8u || (s->wait_display_flags & 0x80u)) {
        s->pending_ticks = 0u;
        return false;
    }
    uint8_t n = (uint8_t)(skp_active_bank_base(s) + key);
    if (s->pending_slot != n || s->pending_menu != menu || !s->prompt_shown ||
        !s->pending_ticks || s->pending_ticks > 225u) {
        s->pending_slot = n;
        s->pending_menu = menu;
        s->prompt_shown = false;
        s->pending_ticks = 250u;
        return false;
    }
    uint8_t *r = s->records[n];
    r[0] = 'K';
    r[1] = n;
    r[2] = menu;
    r[3] = (uint8_t)~menu;
    if (s->migrated) {
        skp_flush_all(s);
    } else {
        memcpy(&s->fram[20u + 4u * n], r, 4u);
        s->fram_write_calls++;
    }
    s->pending_ticks = 0u;
    return true;
}

static inline bool skp_f_chord(SoftkeyPagesState *s, uint8_t second_key) {
    if (second_key != SKP_KEY_CLAR) {
        return false;
    }
    if ((s->wait_display_flags & 0x80u) != 0u ||
        (s->panel_special_mode_flags & SKP_SPECIAL_GUARD) != 0u ||
        (s->radio_mode_flags & SKP_RADIO_NORMAL_GUARD) != 0u ||
        (s->cw_edit_and_list_flags & SKP_CW_EDIT_GUARD) != 0u ||
        (s->panel_list_screen_flags & SKP_LIST_GUARD) != 0u ||
        (s->panel_popup_screen_flags & SKP_POPUP_GUARD) != 0u) {
        return false;
    }

    skp_ensure_loaded(s);

    unsigned int cur_base = skp_active_bank_base(s);
    for (unsigned int k = 0u; k < 3u; ++k) {
        if (s->soft_key_assignments[k] <= SKP_FLIST_MAX_ID) {
            s->ram_buf[2u + cur_base + k] = s->soft_key_assignments[k];
        }
    }

    uint8_t next_page = (uint8_t)(s->ram_buf[1] ^ 1u);
    s->ram_buf[0] = SKP_FRAM_MAGIC;
    s->ram_buf[1] = next_page;
    s->current_class = skp_mode_class(s->operating_mode);
    unsigned int next_base = skp_active_bank_base(s);
    for (unsigned int k = 0u; k < 3u; ++k) {
        s->soft_key_assignments[k] = s->ram_buf[2u + next_base + k];
    }

    if (s->migrated) {
        skp_flush_all(s);
    } else {
        memcpy(s->fram, s->ram_buf, 17u);
        s->fram_write_calls++;
    }
    s->save_16e_calls++;
    s->save_170_calls++;

    s->panel_popup_screen_flags &= (uint8_t)~0x08u;
    s->softkey_focus_timer = 0u;
    s->cw_edit_and_list_flags =
        (uint8_t)(s->cw_edit_and_list_flags & (uint8_t)~SKP_CW_TEMP_FUNC_BIT);
    s->key_event_flags = (uint8_t)(s->key_event_flags | SKP_KEY_SUPPRESS_BIT);
    s->beep_confirm_calls++;
    return true;
}

static inline void skp_current_page(SoftkeyPagesState *s, uint8_t opcode, uint8_t *payload) {
    if (opcode != 0x20u || (s->tuner_active_flags & 2u) || (s->wait_display_flags & 0x80u)) {
        return;
    }
    for (int off = 72; off >= 56; off -= 4) {
        if (!(payload[off] & 0x80u)) {
            skp_ensure_loaded(s);
            payload[off] = 0xa0u; /* visible, two centered characters */
            payload[off + 1] = 'P';
            payload[off + 2] = (uint8_t)('1' + s->ram_buf[1]);
            payload[off + 3] = ' ';
            return;
        }
    }
}

static inline void skp_f_preview(SoftkeyPagesState *s, uint8_t *payload) {
    skp_ensure_loaded(s);
    payload[118] = 0x83u; /* 3 chars, inverted */
    payload[119] = 'P';
    payload[120] = 'G';
    payload[121] = (s->ram_buf[1] == 0u) ? '2' : '1';
    payload[122] = ' ';
    payload[123] = ' ';
}

#endif
