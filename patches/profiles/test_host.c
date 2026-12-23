/*
 * Host behavioral unit tests for patches/profiles (MAIN 01-10).
 *
 * Models the 4-slot FRAM profile layout (0x5810..0x5b5f, 4 x 212 B),
 * 12 whole-byte protected menu-block offsets plus protected 02-01 LCD contrast
 * (high nibble of offset 38), bit-masked runtime toggles, safe empty-slot
 * handling and mode switching. Grid input is tested in RadioSim.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define PROFILE_SLOTS 4u
#define PROFILE_MENU_LEN 200u
#define PROFILE_HDR_LEN 10u
#define PROFILE_CRC_OFFSET (PROFILE_HDR_LEN + PROFILE_MENU_LEN)
#define PROFILE_SLOT_LEN (PROFILE_CRC_OFFSET + 2u)
#define PROFILE_V2 0xa2u

static uint16_t profile_crc(const uint8_t *slot) {
    uint16_t crc = 0xffffu;
    for (size_t i = 0; i < PROFILE_CRC_OFFSET; i++) {
        crc ^= (uint16_t)slot[i] << 8;
        for (int bit = 0; bit < 8; bit++) {
            crc = (uint16_t)((crc << 1) ^ ((crc & 0x8000u) ? 0x1021u : 0u));
        }
    }
    return crc;
}

static void seal(uint8_t *slot) {
    uint16_t crc = profile_crc(slot);
    slot[PROFILE_CRC_OFFSET] = (uint8_t)(crc >> 8);
    slot[PROFILE_CRC_OFFSET + 1] = (uint8_t)crc;
}

static const uint8_t PROTECTED_OFFSETS[12] = {
    0, 1, 2, 3, 4, 24, 30, 36, 39, 53, 91, 144
};

typedef struct {
    uint8_t fram[PROFILE_SLOTS][PROFILE_SLOT_LEN];
    uint8_t menu[PROFILE_MENU_LEN];
    uint8_t operating_mode;
    uint8_t proc_eq_and_split_flags; /* 0xff8cd3 */
    uint8_t vox_and_keyer_flags;     /* 0xff8cd4 */
    uint8_t monitor_level_voice;
    uint8_t monitor_level_cw;
    uint8_t cw_pitch_setting;
    uint8_t cw_key_speed_wpm;
    uint8_t speech_proc_level;
    uint8_t tx_meter_select;

    uint8_t ui_mode; /* 0=idle, 2=LOADED, 3=SAVED, 4=EMPTY */
    uint8_t cursor;
    uint8_t pop_mask;
    bool tx;
    uint8_t seq;
    unsigned int mode_switch_calls;
    unsigned int refresh_calls;
} Radio;

static void scan_populated(Radio *r) {
    uint8_t mask = 0u;
    for (uint8_t i = 0u; i < PROFILE_SLOTS; i++) {
        if (r->fram[i][0] == PROFILE_V2) {
            mask |= (uint8_t)(1u << i);
        }
    }
    r->pop_mask = mask;
}

static void save_profile(Radio *r) {
    if (r->tx || r->seq) {
        r->ui_mode = 0u;
        return;
    }
    uint8_t slot[PROFILE_SLOT_LEN];
    slot[0] = PROFILE_V2;
    slot[1] = (uint8_t)(r->operating_mode & 0x0fu);
    slot[2] = (uint8_t)(r->proc_eq_and_split_flags & 0x05u);
    slot[3] = (uint8_t)(r->vox_and_keyer_flags & 0xc0u);
    slot[4] = r->monitor_level_voice;
    slot[5] = r->monitor_level_cw;
    slot[6] = r->cw_pitch_setting;
    slot[7] = r->cw_key_speed_wpm;
    slot[8] = r->speech_proc_level;
    slot[9] = (uint8_t)(r->tx_meter_select & 0x0fu);
    memcpy(slot + PROFILE_HDR_LEN, r->menu, PROFILE_MENU_LEN);
    seal(slot);
    uint8_t *dest = r->fram[r->cursor & 3u];
    dest[0] = 0;
    memcpy(dest + 1, slot + 1, PROFILE_SLOT_LEN - 1);
    dest[0] = PROFILE_V2;
    scan_populated(r);
    r->ui_mode = 3u;
}

static uint8_t clamp(uint8_t value, uint8_t min, uint8_t max) {
    return value < min ? min : value > max ? max : value;
}

static bool load_profile(Radio *r) {
    if (r->tx || r->seq) {
        r->ui_mode = 0u;
        return false;
    }
    const uint8_t *slot = r->fram[r->cursor & 3u];
    uint16_t crc = profile_crc(slot);
    if (slot[0] != PROFILE_V2 || slot[1] >= 11u ||
        slot[PROFILE_CRC_OFFSET] != (uint8_t)(crc >> 8) ||
        slot[PROFILE_CRC_OFFSET + 1] != (uint8_t)crc) {
        r->ui_mode = 4u;
        return false;
    }

    uint8_t saved_prot[12];
    for (size_t i = 0; i < 12; i++) {
        saved_prot[i] = r->menu[PROTECTED_OFFSETS[i]];
    }
    uint8_t saved_contrast = (uint8_t)(r->menu[38] & 0xf0u);
    memcpy(r->menu, slot + PROFILE_HDR_LEN, PROFILE_MENU_LEN);
    for (size_t i = 0; i < 12; i++) {
        r->menu[PROTECTED_OFFSETS[i]] = saved_prot[i];
    }
    r->menu[38] = (uint8_t)(saved_contrast | (r->menu[38] & 0x0fu));

    r->proc_eq_and_split_flags = (uint8_t)((r->proc_eq_and_split_flags & 0xfau) | (slot[2] & 0x05u));
    r->vox_and_keyer_flags = (uint8_t)((r->vox_and_keyer_flags & 0x3fu) | (slot[3] & 0xc0u));
    r->monitor_level_voice = clamp(slot[4], 0u, 100u);
    r->monitor_level_cw = clamp(slot[5], 0u, 100u);
    r->cw_pitch_setting = clamp(slot[6], 0u, 75u);
    r->cw_key_speed_wpm = clamp(slot[7], 4u, 60u);
    r->speech_proc_level = clamp(slot[8], 0u, 100u);
    r->tx_meter_select = (uint8_t)((r->tx_meter_select & 0xf0u) | clamp(slot[9] & 0x0fu, 0u, 4u));

    if (slot[1] != (r->operating_mode & 0x0fu)) {
        r->operating_mode = (uint8_t)((r->operating_mode & 0xf0u) | slot[1]);
        r->mode_switch_calls++;
    }
    r->refresh_calls++;
    r->ui_mode = 2u;
    return true;
}

static void test_empty_slots_do_not_modify_radio(void) {
    Radio r;
    memset(&r, 0, sizeof(r));
    memset(r.fram, 0xff, sizeof(r.fram));
    r.operating_mode = 0u; /* USB */
    r.menu[104] = 100u;    /* 16-03 HF PWR */

    scan_populated(&r);
    assert(r.pop_mask == 0u);

    r.cursor = 2u; /* P3:FT8 */
    assert(!load_profile(&r));
    assert(r.ui_mode == 4u);
    assert(r.operating_mode == 0u);
    assert(r.menu[104] == 100u);
    assert(r.mode_switch_calls == 0u);
    assert(r.refresh_calls == 0u);
}

static void test_save_and_load_ft8_vs_cw_roundtrip(void) {
    Radio r;
    memset(&r, 0, sizeof(r));
    memset(r.fram, 0xff, sizeof(r.fram));

    /* Configure CW (P2) */
    r.operating_mode = 2u; /* CW */
    r.proc_eq_and_split_flags = 0x10u; /* SPLIT ON, PROC/MEQ OFF */
    r.vox_and_keyer_flags = 0x40u;     /* KEYER ON, VOX OFF */
    r.cw_key_speed_wpm = 22u;
    r.cw_pitch_setting = 40u;
    r.tx_meter_select = 0x00u; /* PO */
    r.menu[104] = 50u;         /* 16-03 HF PWR = 50 W */
    r.menu[43] = 0x00u;        /* 11-05 SSB MIC = MIC */
    r.cursor = 1u;
    save_profile(&r);
    assert(r.pop_mask == 0x02u);

    /* Configure FT8 (P3) */
    r.operating_mode = 9u; /* DATA-U */
    r.proc_eq_and_split_flags = 0x90u; /* VFO-B + SPLIT */
    r.vox_and_keyer_flags = 0x00u;     /* KEYER OFF, VOX OFF */
    r.tx_meter_select = 0x01u;         /* ALC */
    r.menu[104] = 30u;                 /* 16-03 HF PWR = 30 W */
    r.menu[43] = 0x44u;                /* REAR */
    r.cursor = 2u;
    save_profile(&r);
    assert(r.pop_mask == 0x06u);

    /* Switch back to CW (P2) while VFO-B + SPLIT are active -> SPLIT & VFO-B stay intact! */
    r.cursor = 1u;
    assert(load_profile(&r));
    assert(r.operating_mode == 2u);
    assert(r.menu[104] == 50u);
    assert(r.menu[43] == 0x00u);
    assert(r.vox_and_keyer_flags == 0x40u);
    assert(r.tx_meter_select == 0x00u);
    assert((r.proc_eq_and_split_flags & 0x90u) == 0x90u); /* VFO-B & SPLIT preserved! */
    assert(r.mode_switch_calls == 1u);

    /* Switch back to FT8 (P3) */
    r.cursor = 2u;
    assert(load_profile(&r));
    assert(r.operating_mode == 9u);
    assert(r.menu[104] == 30u);
    assert(r.menu[43] == 0x44u);
    assert(r.tx_meter_select == 0x01u);
    assert(r.mode_switch_calls == 2u);
}

static void test_protected_menu_bytes_never_overwritten(void) {
    Radio r;
    memset(&r, 0, sizeof(r));
    memset(r.fram, 0xff, sizeof(r.fram));

    /* Save P1 with old values in all 200 menu bytes */
    for (size_t i = 0; i < PROFILE_MENU_LEN; i++) {
        r.menu[i] = 0x11u;
    }
    r.cursor = 0u;
    save_profile(&r);

    /* Change every byte in live RAM to 0xaa (including calibration, CAT, display, mem groups) */
    for (size_t i = 0; i < PROFILE_MENU_LEN; i++) {
        r.menu[i] = 0xaau;
    }

    /* Load P1: all 12 whole-byte protected offsets stay 0xaa; offset 38 keeps
       live 02-01 contrast (0xa0) with saved 02-03 LCD dimmer (0x01) -> 0xa1;
       offset 37 (02-02/02-04 dimmers) and all other 187 bytes become 0x11. */
    assert(load_profile(&r));
    for (size_t i = 0; i < PROFILE_MENU_LEN; i++) {
        bool prot = false;
        for (size_t j = 0; j < 12; j++) {
            if (PROTECTED_OFFSETS[j] == i) {
                prot = true;
                break;
            }
        }
        if (i == 38u) {
            assert(r.menu[i] == 0xa1u);
        } else {
            assert(r.menu[i] == (prot ? 0xaau : 0x11u));
        }
    }
}

static void test_day_night_dimmers_switch_while_contrast_stays_global(void) {
    Radio r;
    memset(&r, 0, sizeof(r));
    memset(r.fram, 0xff, sizeof(r.fram));

    /* Save Day profile in P1: 02-01 contrast=8, 02-03 LCD=12, 02-02 key=2, 02-04 LED=10 */
    r.menu[38] = (uint8_t)((8u << 4) | 12u);
    r.menu[37] = (uint8_t)((10u << 4) | 2u);
    r.cursor = 0u;
    save_profile(&r);

    /* Save Night profile in P2 with updated global contrast=11, LCD=3, key=1, LED=2 */
    r.menu[38] = (uint8_t)((11u << 4) | 3u);
    r.menu[37] = (uint8_t)((2u << 4) | 1u);
    r.cursor = 1u;
    save_profile(&r);

    /* Load Day (P1): dimmers restore to Day, global 02-01 contrast stays 11! */
    r.cursor = 0u;
    assert(load_profile(&r));
    assert(r.menu[38] == (uint8_t)((11u << 4) | 12u));
    assert(r.menu[37] == (uint8_t)((10u << 4) | 2u));

    /* Load Night (P2): dimmers restore to Night, global 02-01 contrast stays 11! */
    r.cursor = 1u;
    assert(load_profile(&r));
    assert(r.menu[38] == (uint8_t)((11u << 4) | 3u));
    assert(r.menu[37] == (uint8_t)((2u << 4) | 1u));
}

static void test_same_mode_skips_redundant_mode_switch(void) {
    Radio r;
    memset(&r, 0, sizeof(r));
    memset(r.fram, 0xff, sizeof(r.fram));
    r.operating_mode = 0u;
    r.cursor = 0u;
    save_profile(&r);
    assert(load_profile(&r));
    assert(r.mode_switch_calls == 0u);
    assert(r.refresh_calls == 1u);
}

static void test_mode_and_runtime_limits(void) {
    Radio r = {0};
    r.operating_mode = 10u;
    save_profile(&r);
    r.operating_mode = 1u;
    r.tx_meter_select = 0xa0u;
    r.fram[0][9] = 0xffu;
    seal(r.fram[0]);
    assert(load_profile(&r));
    assert(r.operating_mode == 10u && r.tx_meter_select == 0xa4u);
    assert(r.cw_key_speed_wpm == 4u);
    r.fram[0][7] = 255u;
    seal(r.fram[0]);
    assert(load_profile(&r));
    assert(r.operating_mode == 10u && r.cw_key_speed_wpm == 60u);
    r.fram[0][1] = 11u;
    seal(r.fram[0]);
    assert(!load_profile(&r));
}

static void test_reject_every_single_bit_and_incomplete_save(void) {
    Radio r = {0};
    r.menu[102] = 50u;
    save_profile(&r);
    r.menu[102] = 37u;
    for (size_t i = 0; i < PROFILE_SLOT_LEN * 8; i++) {
        uint8_t mask = (uint8_t)(1u << (i % 8));
        r.fram[0][i / 8] ^= mask;
        assert(!load_profile(&r));
        r.fram[0][i / 8] ^= mask;
    }
    r.fram[0][0] = 0;
    assert(!load_profile(&r));
    assert(r.menu[102] == 37u && !r.refresh_calls);
    r.fram[0][0] = PROFILE_V2;
    r.seq = 1u;
    save_profile(&r);
    assert(!load_profile(&r));
    r.seq = 0u;
    r.tx = true;
    save_profile(&r);
    assert(!load_profile(&r));
    assert(r.menu[102] == 37u && r.fram[0][PROFILE_HDR_LEN + 102] == 50u);
}

int main(void) {
    test_reject_every_single_bit_and_incomplete_save();
    test_mode_and_runtime_limits();
    test_empty_slots_do_not_modify_radio();
    test_save_and_load_ft8_vs_cw_roundtrip();
    test_protected_menu_bytes_never_overwritten();
    test_day_night_dimmers_switch_while_contrast_stays_global();
    test_same_mode_skips_redundant_mode_switch();
    puts("profiles host C tests: 7/7 passed");
    return 0;
}
