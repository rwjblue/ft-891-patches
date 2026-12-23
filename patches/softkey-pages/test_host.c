/*
 * Host C99 unit tests for patches/softkey-pages 2.0.0 (hybrid per-mode P1 + universal P2).
 */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "softkey_pages.h"

static SoftkeyPagesState make_state(void) {
    SoftkeyPagesState s;
    memset(&s, 0, sizeof(s));
    memset(s.fram, 0xff, sizeof(s.fram));
    memset(s.legacy_v1_bank, 0xff, sizeof(s.legacy_v1_bank));
    memset(s.legacy_v1_records, 0xff, sizeof(s.legacy_v1_records));
    memset(s.legacy_mk_bank, 0xff, sizeof(s.legacy_mk_bank));
    s.operating_mode = 0u; /* LSB -> class 0 (SSB) */
    s.soft_key_assignments[0] = 4u; /* SPL */
    s.soft_key_assignments[1] = 7u; /* NAR */
    s.soft_key_assignments[2] = 0u; /* TNR */
    s.softkey_focus_timer = 150u;
    s.cw_edit_and_list_flags = SKP_CW_TEMP_FUNC_BIT;
    return s;
}

static void test_mode_classification(void) {
    const uint8_t expected[16] = {0, 0, 1, 1, 3, 3, 2, 2, 2, 2, 0, 0, 0, 0, 0, 0};
    for (unsigned m = 0; m < 16; ++m) {
        assert(skp_mode_class((uint8_t)m) == expected[m]);
        assert(skp_mode_class((uint8_t)(0xf0u | m)) == expected[m]);
    }
}

static void test_first_boot_and_page_toggle(void) {
    SoftkeyPagesState s = make_state();

    /* Fresh boot seeds curated per-mode P1 defaults and syncs SSB (WDH/SFT/DNF) immediately. */
    skp_ensure_loaded(&s);
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 0u);
    assert(s.migrated);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_SSB_A);
    assert(s.soft_key_assignments[1] == SKP_DEFAULT_SSB_B);
    assert(s.soft_key_assignments[2] == SKP_DEFAULT_SSB_C);
    assert(s.ram_buf[5] == SKP_DEFAULT_CW_A && s.ram_buf[6] == SKP_DEFAULT_CW_B &&
           s.ram_buf[7] == SKP_DEFAULT_CW_C);
    assert(s.ram_buf[8] == SKP_DEFAULT_DATA_A && s.ram_buf[9] == SKP_DEFAULT_DATA_B &&
           s.ram_buf[10] == SKP_DEFAULT_DATA_C);
    assert(s.ram_buf[11] == SKP_DEFAULT_FM_A && s.ram_buf[12] == SKP_DEFAULT_FM_B &&
           s.ram_buf[13] == SKP_DEFAULT_FM_C);
    assert(skp_slot_override(&s, 14) == 0xffu); /* FPA1 absent -> NAR fallback */

    /* First [F]+[CLAR] persists 'H' and activates P2 defaults (SPL/SCP/NAR) */
    assert(skp_f_chord(&s, SKP_KEY_CLAR));
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 1u);
    assert(!s.migrated);
    assert(s.save_16e_calls == 1u && s.save_170_calls == 1u);
    assert(s.beep_confirm_calls == 1u);
    assert(s.softkey_focus_timer == 0u);
    assert((s.cw_edit_and_list_flags & SKP_CW_TEMP_FUNC_BIT) == 0u);
    assert((s.key_event_flags & SKP_KEY_SUPPRESS_BIT) != 0u);

    assert(s.soft_key_assignments[0] == SKP_DEFAULT_P2_A);
    assert(s.soft_key_assignments[1] == SKP_DEFAULT_P2_B);
    assert(s.soft_key_assignments[2] == SKP_DEFAULT_P2_C);
    assert(s.fram[0] == SKP_FRAM_MAGIC && s.fram[1] == 1u);
    assert(s.fram[2] == SKP_DEFAULT_SSB_A && s.fram[3] == SKP_DEFAULT_SSB_B &&
           s.fram[4] == SKP_DEFAULT_SSB_C);

    /* Edit P2 [B] to 30 (SPD) and flip back to P1 */
    s.soft_key_assignments[1] = 30u;
    assert(skp_f_chord(&s, SKP_KEY_CLAR));
    assert(s.fram_read_calls == 1u);
    assert(s.fram_write_calls == 2u);
    assert(s.fram[1] == 0u);
    assert(s.fram[2 + SKP_P2_BASE + 1] == 30u);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_SSB_A &&
           s.soft_key_assignments[1] == SKP_DEFAULT_SSB_B &&
           s.soft_key_assignments[2] == SKP_DEFAULT_SSB_C);

    /* Fresh boot with FPA1 available seeds P2C with PAGE:MODS (0xa0) lazily */
    s = make_state();
    s.fpa1_mods_available = true;
    skp_ensure_loaded(&s);
    assert(s.fram_write_calls == 0u);
    assert(skp_slot_override(&s, 14) == SKP_MODS_PAGE_CODE);
    assert(skp_fk_read(&s, 14) == SKP_MODS_PAGE_CODE);
}

static void test_per_mode_p1_and_universal_p2(void) {
    SoftkeyPagesState s = make_state();
    skp_ensure_loaded(&s);

    /* Customize SSB live keys, then switch to CW (mode 2 -> class 1) */
    s.soft_key_assignments[0] = 9u;  /* SFT */
    s.soft_key_assignments[1] = 13u; /* SCP */
    s.soft_key_assignments[2] = 8u;  /* NB */
    s.operating_mode = 2u; /* CW-U */
    assert(skp_mode_poll(&s));
    assert(s.current_class == 1u);
    /* SSB edit saved, CW loads curated CW defaults (SPD/ZIN/APF) */
    assert(s.ram_buf[2] == 9u && s.ram_buf[3] == 13u && s.ram_buf[4] == 8u);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_CW_A &&
           s.soft_key_assignments[1] == SKP_DEFAULT_CW_B &&
           s.soft_key_assignments[2] == SKP_DEFAULT_CW_C);

    /* Customize CW keys, then switch to DATA-U (mode 9 -> class 2) */
    s.soft_key_assignments[0] = 30u; /* SPD */
    s.soft_key_assignments[1] = 10u; /* WDH */
    s.soft_key_assignments[2] = 31u; /* ZIN */
    s.operating_mode = 9u; /* DATA-U */
    assert(skp_mode_poll(&s));
    assert(s.current_class == 2u);
    assert(s.ram_buf[5] == 30u && s.ram_buf[6] == 10u && s.ram_buf[7] == 31u);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_DATA_A &&
           s.soft_key_assignments[1] == SKP_DEFAULT_DATA_B &&
           s.soft_key_assignments[2] == SKP_DEFAULT_DATA_C);

    /* Flip to Page 2 while in DATA; switch mode DATA -> CW -> FM -> SSB on P2 */
    assert(skp_f_chord(&s, SKP_KEY_CLAR));
    assert(s.ram_buf[1] == 1u);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_P2_A);
    unsigned int writes_before = s.fram_write_calls;

    s.operating_mode = 2u; /* CW */
    assert(skp_mode_poll(&s));
    assert(s.current_class == 1u);
    assert(s.soft_key_assignments[0] == SKP_DEFAULT_P2_A); /* P2 untouched! */
    assert(s.fram_write_calls == writes_before);

    /* Flip back to Page 1 while in CW -> must load CW bank, NOT DATA or SSB! */
    assert(skp_f_chord(&s, SKP_KEY_CLAR));
    assert(s.ram_buf[1] == 0u);
    assert(s.soft_key_assignments[0] == 30u && s.soft_key_assignments[1] == 10u &&
           s.soft_key_assignments[2] == 31u);

    /* Cold reboot while in SSB -> loads SSB bank automatically */
    s.ram_magic = 0u;
    s.operating_mode = 1u; /* USB -> SSB */
    skp_ensure_loaded(&s);
    assert(s.current_class == 0u);
    assert(s.soft_key_assignments[0] == 9u && s.soft_key_assignments[1] == 13u &&
           s.soft_key_assignments[2] == 8u);
}

static void test_tx_and_cw_in_ssb_guards_block_mode_swap(void) {
    SoftkeyPagesState s = make_state();
    skp_ensure_loaded(&s);
    s.ram_buf[5] = 30u; /* CW [A] = SPD */

    /* CW-in-SSB temp TX flag (bit 5) must NOT swap to CW */
    s.operating_mode = 2u;
    s.vfo_temp_and_tx_flags = 0x20u;
    assert(!skp_mode_poll(&s));
    assert(s.current_class == 0u && s.soft_key_assignments[0] == SKP_DEFAULT_SSB_A);

    /* Active TX / sequencer / alignment / special / test also block swap */
    s.vfo_temp_and_tx_flags = 0u;
    s.wait_display_flags = 0x80u;
    assert(!skp_mode_poll(&s));
    s.wait_display_flags = 0u;
    s.tx_rx_seq_state = 1u;
    assert(!skp_mode_poll(&s));
    s.tx_rx_seq_state = 0u;
    s.radio_mode_flags = 0x80u;
    assert(!skp_mode_poll(&s));
    s.radio_mode_flags = 0u;

    /* Once back on normal RX, swap succeeds */
    assert(skp_mode_poll(&s));
    assert(s.current_class == 1u && s.soft_key_assignments[0] == 30u);
}

static void test_non_destructive_migration(void) {
    /* 1) Migrate from softkey-pages 1.x ('P') + overrides, preserving live
     *    active-page F-LIST edits made after the last page flip (and falling
     *    back to the legacy byte if a live slot is out of range). */
    SoftkeyPagesState s = make_state();
    memcpy(s.legacy_v1_bank, "P\x01\x09\x0d\x08\x0a\x0f\x03", 8);
    s.soft_key_assignments[0] = 0xffu; /* invalid -> keeps legacy P2 A (10) */
    s.soft_key_assignments[1] = 18u;   /* unflipped F-LIST edit on P2 B */
    s.soft_key_assignments[2] = 3u;
    uint8_t old_p1_rec[4] = {'K', 0, 0x84, (uint8_t)~0x84};
    uint8_t old_p2_rec[4] = {'M', 5, 0xa1, (uint8_t)~0xa1};
    memcpy(&s.legacy_v1_records[0], old_p1_rec, 4);
    memcpy(&s.legacy_v1_records[20], old_p2_rec, 4);

    skp_ensure_loaded(&s);
    assert(s.migrated);
    assert(!s.fram_write_calls); /* read-only until mutation */
    assert(s.ram_buf[1] == 1u);  /* preserved active_page = P2 */
    assert(s.soft_key_assignments[0] == 10u && s.soft_key_assignments[1] == 18u &&
           s.soft_key_assignments[2] == 3u);
    assert(skp_slot_override(&s, 14) == 0xa1u); /* old slot 5 -> new slot 14 */
    for (unsigned c = 0; c < 4; ++c) {
        assert(skp_slot_override(&s, c * 3u) == 0x84u);
        assert(s.ram_buf[2 + c * 3u] == 9u);
    }

    /* 1b) Active page P1 live edit merges before replicating across 4 classes,
     *     and FPA1 does NOT overwrite legacy 1.x P2C with PAGE:MODS. */
    s = make_state();
    s.fpa1_mods_available = true;
    memcpy(s.legacy_v1_bank, "P\x00\x09\x0d\x08\x0a\x0f\x03", 8);
    s.soft_key_assignments[0] = 9u;
    s.soft_key_assignments[1] = 0u; /* unflipped F-LIST edit on P1 B -> TNR */
    s.soft_key_assignments[2] = 8u;
    skp_ensure_loaded(&s);
    assert(s.ram_buf[1] == 0u);
    assert(s.soft_key_assignments[1] == 0u);
    for (unsigned c = 0; c < 4; ++c) {
        assert(s.ram_buf[2 + c * 3u + 1] == 0u);
    }
    assert(s.ram_buf[2 + SKP_P2_BASE + 1] == 15u);
    assert(s.ram_buf[2 + SKP_P2_BASE + 2] == 3u);
    assert(skp_slot_override(&s, 14) == 0xffu);

    /* 2) Migrate from upstream modekeys 1.0 ('M') when 1.x is absent:
     *    keeps all 4 P1 banks and seeds universal P2 (including PAGE:MODS when FPA1 present). */
    s = make_state();
    s.fpa1_mods_available = true;
    s.legacy_mk_bank[0] = 'M';
    s.legacy_mk_bank[1] = 0xffu;
    for (unsigned i = 0; i < 12; ++i) {
        s.legacy_mk_bank[2 + i] = (uint8_t)(i + 1u);
    }
    s.operating_mode = 2u; /* CW */
    skp_ensure_loaded(&s);
    assert(s.migrated);
    assert(!s.fram_write_calls);
    assert(s.ram_buf[1] == 0u);
    assert(s.soft_key_assignments[0] == 4u && s.soft_key_assignments[1] == 5u &&
           s.soft_key_assignments[2] == 6u);
    assert(s.ram_buf[2 + SKP_P2_BASE] == SKP_DEFAULT_P2_A);
    assert(s.ram_buf[2 + SKP_P2_BASE + 1] == SKP_DEFAULT_P2_B);
    assert(s.ram_buf[2 + SKP_P2_BASE + 2] == SKP_DEFAULT_P2_C);
    assert(skp_slot_override(&s, 14) == SKP_MODS_PAGE_CODE);
}

static void test_guards_and_preview_and_badge(void) {
    SoftkeyPagesState s = make_state();
    assert(!skp_f_chord(&s, 2u));

    s.wait_display_flags = 0x80u;
    assert(!skp_f_chord(&s, SKP_KEY_CLAR));
    assert(!s.fram_write_calls);

    uint8_t payload[182];
    memset(payload, 0, sizeof(payload));
    s = make_state();
    skp_f_preview(&s, payload);
    assert(payload[118] == 0x83u && payload[119] == 'P' && payload[120] == 'G' &&
           payload[121] == '2');
    assert(skp_f_chord(&s, SKP_KEY_CLAR));
    skp_f_preview(&s, payload);
    assert(payload[121] == '1');

    memset(payload, 0x55, sizeof(payload));
    for (int slot = 0; slot < 5; ++slot) {
        payload[56 + 4 * slot] &= 0x7fu;
    }
    skp_current_page(&s, 0x20u, payload);
    assert(!memcmp(&payload[72], "\xa0P2 ", 4));
}

static void test_all_fifteen_overrides_and_fk_read(void) {
    SoftkeyPagesState s = make_state();
    skp_ensure_loaded(&s);
    s.radio_mode_flags = 8u;

    for (unsigned slot = 0; slot < SKP_SLOTS; ++slot) {
        if (slot < SKP_P2_BASE) {
            s.ram_buf[1] = 0u;
            s.current_class = (uint8_t)(slot / 3u);
        } else {
            s.ram_buf[1] = 1u;
        }
        unsigned key = slot % 3u;
        uint8_t menu = (uint8_t)(0x80u + slot);
        assert(!skp_browse_tap(&s, key, menu));
        s.prompt_shown = true;
        s.pending_ticks = 200u;
        assert(skp_browse_tap(&s, key, menu));
        assert(skp_override(&s, key) == menu);
        assert(skp_fk_read(&s, slot) == menu);

        /* Damaged MODS record stays inert (0x9f on panel, 0xff on FK) */
        s.records[slot][0] = 'M';
        s.records[slot][1] = (uint8_t)slot;
        s.records[slot][2] = 0xa1u;
        s.records[slot][3] = (uint8_t)(~0xa1u ^ 1u);
        assert(skp_override(&s, key) == 0x9fu);
        assert(skp_fk_read(&s, slot) == 0xffu);

        s.records[slot][3] = (uint8_t)~0xa1u;
        assert(skp_override(&s, key) == 0xa1u);
        assert(skp_fk_read(&s, slot) == 0xa1u);

        /* TOOL:ECO (0xa6) is valid; 0xa7 is above the v1 permanent code table */
        s.records[slot][2] = 0xa6u;
        s.records[slot][3] = (uint8_t)~0xa6u;
        assert(skp_override(&s, key) == 0xa6u);
        assert(skp_fk_read(&s, slot) == 0xa6u);
        s.records[slot][2] = 0xa7u;
        s.records[slot][3] = (uint8_t)~0xa7u;
        assert(skp_fk_read(&s, slot) == 0xffu);
    }
    assert(skp_fk_read(&s, SKP_SLOTS) == 0xffu);
}

static void test_menubus_records_and_damaged_inert(void) {
    SoftkeyPagesState s = make_state();
    skp_ensure_loaded(&s);
    s.radio_mode_flags = 8u;

    /* Double-tap Menu 19-08 (live_index=160, slot_k=7) onto SSB [B] (slot 1) */
    assert(!skp_browse_tap_menubus(&s, 1u, 160u, 7u));
    s.prompt_shown = true;
    s.pending_ticks = 200u;
    assert(skp_browse_tap_menubus(&s, 1u, 160u, 7u));

    SkpDecodedRecord rec = skp_slot_override_ex(&s, 1u);
    assert(rec.tag == 'B' && rec.code == 7u);
    uint8_t mb_slot = 0xffu;
    assert(skp_fk_read_ex(&s, 1u, &mb_slot) == SKP_FK_TOKEN_MENUBUS);
    assert(mb_slot == 7u);

    /* 'K' code 7 (02-05) vs 'B' code 7 (19-08) have distinct tags */
    uint8_t k_rec[4] = {'K', 1u, 7u, (uint8_t)~7u};
    SkpDecodedRecord kd = skp_decode_record_ex(k_rec, 1u);
    assert(kd.tag == 'K' && kd.code == 7u);

    /* Damaged 'B' records (bad complement, wrong slot, slot_k >= 96) stay inert (0x9f / FK 0xff) */
    s.records[1][3] ^= 1u;
    rec = skp_slot_override_ex(&s, 1u);
    assert(rec.tag == 'M' && rec.code == 0x9fu);
    assert(skp_fk_read(&s, 1u) == 0xffu);

    s.records[1][2] = 96u;
    s.records[1][3] = (uint8_t)~96u;
    rec = skp_slot_override_ex(&s, 1u);
    assert(rec.tag == 'M' && rec.code == 0x9fu);
    assert(skp_fk_read(&s, 1u) == 0xffu);

    s.records[1][1] = 2u;
    s.records[1][2] = 7u;
    s.records[1][3] = (uint8_t)~7u;
    rec = skp_slot_override_ex(&s, 1u);
    assert(rec.tag == 'M' && rec.code == 0x9fu);
    assert(skp_fk_read(&s, 1u) == 0xffu);
}

int main(void) {
    test_mode_classification();
    test_first_boot_and_page_toggle();
    test_per_mode_p1_and_universal_p2();
    test_tx_and_cw_in_ssb_guards_block_mode_swap();
    test_non_destructive_migration();
    test_guards_and_preview_and_badge();
    test_all_fifteen_overrides_and_fk_read();
    test_menubus_records_and_damaged_inert();
    puts("softkey-pages host C tests: 8/8 passed");
    return 0;
}
