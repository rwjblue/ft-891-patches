/* Host C unit tests for patches/mem-repeater-offset. */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "mem_repeater_offset.h"

static void init_radio(mro_radio_t *r, uint8_t fram_fill) {
    memset(r, 0, sizeof(*r));
    memset(r->fram, fram_fill, sizeof(r->fram));
    r->menu_shift_28m_khz = 100u;
    r->menu_shift_50m_khz = 1000u;
}

static void simulate_cold_boot(mro_radio_t *r) {
    memset(&r->cache, 0, sizeof(r->cache));
    r->fram_reads = 0;
    r->fram_writes = 0;
}

static void test_fresh_fram_00_and_ff_zero_writes_until_needed(void) {
    const uint8_t fills[2] = {0x00u, 0xffu};
    for (size_t i = 0; i < 2; i++) {
        mro_radio_t r;
        init_radio(&r, fills[i]);
        r.vfo_memory_mode_flags = 0x40u;
        r.active_mem_ch = 0u;
        r.working.operating_mode = MRO_MODE_FM;
        r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
        r.synth_work_freq_hz = 53010000u;

        /* Uninitialized FRAM falls back to Menu 09-05 (1000 kHz) with 1 header read and 0 writes. */
        mro_apply_fm_repeater_shift(&r);
        assert(r.synth_work_freq_hz == 52010000u);
        assert((r.repeater_rev_flags & 0x03u) == 0x02u);
        assert(r.fram_reads == 1u);
        assert(r.fram_writes == 0u);

        /* Saving a non-FM memory on fresh FRAM performs 0 FRAM writes. */
        r.working.operating_mode = 1u; /* USB */
        r.working.freq_hz = 14200000u;
        mro_on_save_memory(&r, true);
        assert(r.fram_writes == 0u);
    }
}

static void test_6m_distinct_menu_snapshots_and_odd_split(void) {
    mro_radio_t r;
    init_radio(&r, 0xffu);

    /* Save M-01: 53.010 MHz FM '-' while Menu 09-05 = 1000 kHz. */
    r.menu_shift_50m_khz = 1000u;
    r.active_mem_ch = 0u;
    r.working.operating_mode = MRO_MODE_FM;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.working.freq_hz = 53010000u;
    mro_on_save_memory(&r, true);

    /* Change Menu 09-05 to 500 kHz and save M-02: 52.890 MHz FM '-'. */
    r.menu_shift_50m_khz = 500u;
    r.active_mem_ch = 1u;
    r.working.freq_hz = 52890000u;
    mro_on_save_memory(&r, true);

    /* Save M-03 via Kenwood SPL + A->M: Colorado Springs 53.130 RX / 51.430 TX (-1.700 MHz). */
    r.active_mem_ch = 2u;
    r.proc_eq_and_split_flags = 0x10u; /* SPL ON, VFO-A active */
    r.vfo_synth_flags = 0x00u;
    r.working.operating_mode = MRO_MODE_FM;
    r.working.vfo_rx_option_flags = MRO_SHIFT_SIMP;
    r.working.freq_hz = 53130000u;
    r.vfo_b.operating_mode = MRO_MODE_FM;
    r.vfo_b.freq_hz = 51430000u;
    mro_on_save_memory(&r, true);
    /* SPL + A->M sets '-' shift in saved working buffer. */
    assert((r.working.vfo_rx_option_flags & MRO_SHIFT_MASK) == MRO_SHIFT_MINUS);

    /* Save M-04 via SPL + A->M with '+' odd split: 51.200 RX / 52.950 TX (+1.750 MHz). */
    r.active_mem_ch = 3u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_SIMP;
    r.working.freq_hz = 51200000u;
    r.vfo_b.freq_hz = 52950000u;
    mro_on_save_memory(&r, true);
    assert((r.working.vfo_rx_option_flags & MRO_SHIFT_MASK) == MRO_SHIFT_PLUS);

    /* Change Menu 09-05 to 2000 kHz and reboot; every channel keeps its own split! */
    r.menu_shift_50m_khz = 2000u;
    r.proc_eq_and_split_flags = 0x00u;
    r.vfo_memory_mode_flags = 0x40u; /* plain memory mode */
    simulate_cold_boot(&r);

    /* M-01 -> 53.010 - 1.000 = 52.010 MHz */
    r.active_mem_ch = 0u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 53010000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 52010000u);
    assert((r.repeater_rev_flags & 0x03u) == 0x02u);

    /* Repeat call hits RAM cache with zero additional FRAM reads. */
    uint32_t reads_before = r.fram_reads;
    r.synth_work_freq_hz = 53010000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 52010000u);
    assert(r.fram_reads == reads_before);

    /* M-02 -> 52.890 - 0.500 = 52.390 MHz */
    r.active_mem_ch = 1u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 52890000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 52390000u);

    /* M-03 -> 53.130 - 1.700 = 51.430 MHz */
    r.active_mem_ch = 2u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 53130000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 51430000u);

    /* M-04 -> 51.200 + 1.750 = 52.950 MHz */
    r.active_mem_ch = 3u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_PLUS;
    r.synth_work_freq_hz = 51200000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 52950000u);
    assert((r.repeater_rev_flags & 0x03u) == 0x03u);

    /* M-TUNE (bit 5 set) reverts to global Menu 09-05 (2000 kHz). */
    r.vfo_memory_mode_flags = 0x60u;
    r.active_mem_ch = 2u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 53130000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 51130000u);

    /* Direct frequency check (band_step_flags bit 5) uses global Menu 09-05. */
    r.vfo_memory_mode_flags = 0x40u;
    r.band_step_flags = 0x20u;
    r.synth_work_freq_hz = 53130000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 51130000u);
    r.band_step_flags = 0x00u;
}

static void test_10m_offsets_and_non_fm_and_clear_hygiene(void) {
    mro_radio_t r;
    init_radio(&r, 0x00u);

    /* M-10: 10m 29.620 MHz FM '-' with 100 kHz shift */
    r.menu_shift_28m_khz = 100u;
    r.active_mem_ch = 9u;
    r.working.operating_mode = MRO_MODE_FM;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.working.freq_hz = 29620000u;
    mro_on_save_memory(&r, true);

    /* M-11: 10m odd-split 29.680 RX / 29.500 TX (-180 kHz) via SPL + A->M */
    r.active_mem_ch = 10u;
    r.proc_eq_and_split_flags = 0x10u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_SIMP;
    r.working.freq_hz = 29680000u;
    r.vfo_b.operating_mode = MRO_MODE_FM;
    r.vfo_b.freq_hz = 29500000u;
    mro_on_save_memory(&r, true);

    /* Change Menu 09-04 to 300 kHz; verify M-10 and M-11 stay independent. */
    r.menu_shift_28m_khz = 300u;
    r.proc_eq_and_split_flags = 0x00u;
    r.vfo_memory_mode_flags = 0x40u;

    r.active_mem_ch = 9u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 29620000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 29520000u);

    r.active_mem_ch = 10u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 29680000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 29500000u);

    /* Non-FM mode (USB) is untouched even on M-10. */
    r.working.operating_mode = 1u; /* USB */
    r.synth_work_freq_hz = 29620000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 29620000u);

    /* Overwriting M-10 with USB clears its sidecar entry. */
    r.active_mem_ch = 9u;
    r.working.operating_mode = 1u;
    r.working.freq_hz = 28400000u;
    mro_on_save_memory(&r, true);
    uint32_t off = 123u;
    assert(!mro_load_slot(&r, 9u, &off));

    /* Explicit clear (channel mask/delete) clears M-11's sidecar entry. */
    mro_clear_slot(&r, 10u);
    assert(!mro_load_slot(&r, 10u, &off));

    /* PMS channel index >= 99 never touches sidecar. */
    r.active_mem_ch = 99u;
    r.working.operating_mode = MRO_MODE_FM;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.working.freq_hz = 53010000u;
    uint32_t w_before = r.fram_writes;
    mro_on_save_memory(&r, true);
    assert(r.fram_writes == w_before);
}

static void test_m_to_a_roundtrip_and_checksum_corruption(void) {
    mro_radio_t r;
    init_radio(&r, 0x00u);

    /* Store M-01 with -1.700 MHz odd split, Menu 09-05 = 1000 kHz. */
    r.menu_shift_50m_khz = 1000u;
    mro_store_slot(&r, 0u, MRO_FLAG_ODD_SPLIT, 1700000u);

    r.active_mem_ch = 0u;
    r.vfo_synth_flags = 0x00u;
    r.proc_eq_and_split_flags = 0x00u;
    r.working.operating_mode = MRO_MODE_FM;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.working.freq_hz = 53130000u;

    assert(mro_on_m_to_a(&r));
    assert((r.proc_eq_and_split_flags & 0x10u) != 0u);
    assert(r.vfo_a.freq_hz == 53130000u);
    assert((r.vfo_a.vfo_rx_option_flags & MRO_SHIFT_MASK) == MRO_SHIFT_SIMP);
    assert(r.vfo_b.freq_hz == 51430000u);
    assert((r.vfo_b.vfo_rx_option_flags & MRO_SHIFT_MASK) == MRO_SHIFT_SIMP);

    /* If Menu 09-05 matches sidecar (1700 kHz), M->A keeps standard shift without SPL. */
    r.menu_shift_50m_khz = 1700u;
    r.proc_eq_and_split_flags = 0x00u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.working.freq_hz = 53130000u;
    assert(!mro_on_m_to_a(&r));
    assert((r.proc_eq_and_split_flags & 0x10u) == 0u);

    /* Corrupt 1 bit in FRAM slot 0 -> checksum rejects entry, falls back to stock Menu 09-05. */
    r.fram[MRO_FRAM_SLOTS_BASE + 5u] ^= 0x01u;
    simulate_cold_boot(&r);
    uint32_t off = 0u;
    assert(!mro_load_slot(&r, 0u, &off));
    r.vfo_memory_mode_flags = 0x40u;
    r.menu_shift_50m_khz = 1000u;
    r.working.vfo_rx_option_flags = MRO_SHIFT_MINUS;
    r.synth_work_freq_hz = 53130000u;
    mro_apply_fm_repeater_shift(&r);
    assert(r.synth_work_freq_hz == 52130000u);
}

int main(void) {
    test_fresh_fram_00_and_ff_zero_writes_until_needed();
    test_6m_distinct_menu_snapshots_and_odd_split();
    test_10m_offsets_and_non_fm_and_clear_hygiene();
    test_m_to_a_roundtrip_and_checksum_corruption();
    puts("mem-repeater-offset host tests passed");
    return 0;
}
