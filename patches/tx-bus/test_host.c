#include <assert.h>
#include "tx_bus.h"

int main(void) {
    txb_state_t s = { .held_keys = 1, .panel_link = 0x80, .tx_band_allowed = 1 };
    for (unsigned mask = 0; mask <= 255; ++mask) {
        s.held_keys = mask;
        assert(txb_can_start(&s, TXB_QUICK_TUNE, 1) == (mask == 4 || mask == 8 || mask == 32));
        assert(!txb_can_start(&s, TXB_SCAN, 1));
        assert(txb_can_start(&s, TXB_QUICK_TUNE, 0) == (mask == 1));
        assert(txb_can_start(&s, TXB_SCAN, 0) == (mask == 0));
    }
    s.held_keys = 1;
    for (unsigned owner = 0; owner <= 255; ++owner) {
        if (owner == TXB_QUICK_TUNE) continue;
        txb_run_rx(&s, owner);
        assert(!s.active);
    }
    txb_run_rx(&s, TXB_QUICK_TUNE);
    for (unsigned owner = 0; owner <= 255; ++owner) {
        if (owner == TXB_QUICK_TUNE) continue;
        txb_cancel(&s, owner);
        assert(!txb_status(&s, owner));
        assert(s.active == (TXB_REQUEST | TXB_POWER_LOCK));
    }
    txb_cancel(&s, TXB_QUICK_TUNE);
    assert(s.active == TXB_POWER_LOCK && !s.ticks);
    txb_run_rx(&s, TXB_QUICK_TUNE);
    assert(s.active == TXB_POWER_LOCK && !s.ticks);
    txb_on_seq_poll(&s);
    assert(!s.active);
    txb_run_rx(&s, TXB_SCAN); /* opening push still held */
    assert(!s.active);
    s.held_keys = 0;
    txb_run_rx(&s, TXB_SCAN);
    assert(txb_status(&s, TXB_SCAN) == 3 && s.ticks == TXB_POINT_TIMEOUT);
    assert(!txb_status(&s, TXB_QUICK_TUNE));
    txb_cancel(&s, TXB_QUICK_TUNE);
    assert(txb_status(&s, TXB_SCAN) == 3 && txb_power_cap(&s, 50) == 5);
    s.tx_rx_seq_state = 3;
    s.dial_motion_flags = 1;
    for (unsigned i = 0; i < TXB_POINT_TIMEOUT; i++) txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 2 && txb_power_cap(&s, 50) == 5);
    s.tx_rx_seq_state = 0;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* 0xFF2054 bit 6 = Menu 16-15 ATAS selected (idle); bits 7/5/4 = queued/active/TX. */
    s.held_keys = 1;
    s.atas_active_and_tx_flags = 0x40u;
    assert(txb_can_start(&s, TXB_QUICK_TUNE, 0) == 1u);
    txb_run_rx(&s, TXB_QUICK_TUNE);
    assert(txb_status(&s, TXB_QUICK_TUNE) == (TXB_REQUEST | TXB_POWER_LOCK));
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_QUICK_TUNE) == (TXB_REQUEST | TXB_POWER_LOCK));
    for (unsigned i = 0; i < 3; ++i) {
        static const uint8_t busy_bits[3] = { 0x80u, 0x20u, 0x10u };
        s.atas_active_and_tx_flags = (uint8_t)(0x40u | busy_bits[i]);
        s.tx_rx_seq_state = 3;
        txb_on_seq_poll(&s);
        assert(txb_status(&s, TXB_QUICK_TUNE) == TXB_POWER_LOCK);
        s.tx_rx_seq_state = 0;
        txb_on_seq_poll(&s);
        assert(!s.active);
        assert(txb_can_start(&s, TXB_QUICK_TUNE, 0) == 0u);
        s.atas_active_and_tx_flags = 0x40u;
        txb_run_rx(&s, TXB_QUICK_TUNE);
        assert(txb_status(&s, TXB_QUICK_TUNE) == (TXB_REQUEST | TXB_POWER_LOCK));
    }
    txb_cancel(&s, TXB_QUICK_TUNE);
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* Relay-held sweep pass (0x0208 / 0x0209 / 0x020a) with dual watchdogs and raw PLL lock. */
    s.held_keys = 0;
    s.atas_active_and_tx_flags = 0;
    s.dial_motion_flags = 1;
    s.io_porti = 0xfcu; /* bit 0 = 0 (PLL unlocked): start must refuse */
    assert(txb_start_scan_hold(&s) == 0u && !s.active);
    s.io_porti = 0xfdu; /* bit 0 = 1 (PLL locked) */
    s.io_phdr = 0x02u;  /* relay still asserted: start must refuse */
    assert(txb_start_scan_hold(&s) == 0u && !s.active);
    s.io_phdr = 0x00u;
    assert(txb_start_scan_hold(&s) == 1u);
    assert(txb_status(&s, TXB_SCAN) == 3u);
    assert(s.ticks == TXB_PASS_TIMEOUT && s.burst_ticks == TXB_POINT_TIMEOUT);
    assert(s.scan_flags == TXB_SCAN_HOLD);

    /* Blank holds relay while asserting cw_spot_flags bit 6 and blank timer. */
    assert(txb_scan_blank(&s) == 1u);
    assert((s.scan_flags & TXB_SCAN_BLANKED) != 0u);
    assert(s.burst_ticks == TXB_BLANK_TIMEOUT);
    assert((s.cw_spot_flags & 0x40u) != 0u && s.tx_carrier_blank_timer == 255u);
    s.tx_rx_seq_state = 3u;
    s.io_phdr = 0x02u; /* relay closed, RF gate blanked */
    /* Transient PLL unlock while blanked does NOT abort, but unblank refuses until locked. */
    s.io_porti = 0xfcu;
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 3u && (s.cw_spot_flags & 0x42u) == 0x42u);
    assert(txb_scan_unblank(&s) == 0u && txb_status(&s, TXB_SCAN) == 3u);
    /* Once locked, unblank reloads per-point burst cap and clears blanking. */
    s.io_porti = 0xfdu;
    assert(txb_scan_unblank(&s) == 1u);
    assert(s.burst_ticks == TXB_POINT_TIMEOUT);
    assert((s.scan_flags & TXB_SCAN_BLANKED) == 0u);
    assert((s.cw_spot_flags & 0x40u) == 0u && s.tx_carrier_blank_timer == 0u);
    /* Raw PLL unlock while unblanked aborts immediately on seq poll. */
    s.io_porti = 0xfcu;
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 2u);
    /* Power lock stays held until BOTH relay bit 1 and RF gate bit 2 clear. */
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 0x02u;
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 2u);
    s.io_phdr = 0x00u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* Per-point RF burst timeout still stops at TXB_POINT_TIMEOUT even inside 750-tick pass. */
    s.io_porti = 0xfdu;
    assert(txb_start_scan_hold(&s) == 1u);
    s.tx_rx_seq_state = 3u;
    s.io_phdr = 0x06u;
    for (unsigned i = 0; i < TXB_POINT_TIMEOUT; ++i) txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 2u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 0x00u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* Unblank out-of-band drops relay & clears blanking immediately. */
    assert(txb_start_scan_hold(&s) == 1u);
    assert(txb_scan_blank(&s) == 1u);
    s.tx_rx_seq_state = 3u;
    s.io_phdr = 0x02u;
    s.tx_band_allowed = 0u;
    assert(txb_scan_unblank(&s) == 0u);
    assert(txb_status(&s, TXB_SCAN) == 2u);
    assert((s.cw_spot_flags & 0x40u) == 0u && s.tx_carrier_blank_timer == 0u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 0x00u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* Both Quick Tune (Owner 1, 5-10 W) and SWR Sweep (Owner 2, 5 W) tolerate
     * stock Hi-SWR bits 3..4 (at start and during TX) so ATU tuning hunts and
     * high-SWR sweep points complete, while still rejecting and aborting on
     * bit 6 hardware PLL/SWR alarm. */
    s.tx_band_allowed = 1u;
    s.held_keys = 1u;
    s.swr_display_flags = 0x40u; /* hardware alarm blocks start */
    assert(txb_can_start(&s, TXB_QUICK_TUNE, 0) == 0u);
    s.swr_display_flags = 0x10u; /* latched Hi-SWR does not block start */
    assert(txb_can_start(&s, TXB_QUICK_TUNE, 0) == 1u);
    txb_run_rx(&s, TXB_QUICK_TUNE);
    assert(txb_status(&s, TXB_QUICK_TUNE) == 3u);
    s.tx_rx_seq_state = 3u;
    s.swr_display_flags = 0x18u; /* stock >= 5.0:1 bits 4..3 */
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_QUICK_TUNE) == 3u);
    s.swr_display_flags = 0x40u; /* hardware PLL/SWR alarm bit 6 */
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_QUICK_TUNE) == 2u);
    s.tx_rx_seq_state = 0u;
    s.swr_display_flags = 0u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    s.held_keys = 0u;
    s.io_porti = 0xfdu;
    s.swr_display_flags = 0x40u;
    assert(txb_start_scan_hold(&s) == 0u);
    s.swr_display_flags = 0x10u;
    assert(txb_start_scan_hold(&s) == 1u);
    s.tx_rx_seq_state = 3u;
    s.io_phdr = 0x06u;
    s.swr_display_flags = 0x18u; /* stock >= 5.0:1 bits 4..3 */
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 3u);
    s.swr_display_flags = 0x40u; /* hardware PLL/SWR alarm bit 6 */
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_SCAN) == 2u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 0x00u;
    s.swr_display_flags = 0u;
    txb_on_seq_poll(&s);
    assert(!s.active);

    /* Configured Quick Tune accepts 2..30 s (0.9) and rejects 31 s. */
    s.held_keys = 1u;
    txb_start(&s, TXB_QUICK_TUNE, 0, 10u, 31u);
    assert(!s.active);
    txb_start(&s, TXB_QUICK_TUNE, 0, 10u, 30u);
    assert(txb_status(&s, TXB_QUICK_TUNE) == 3u && s.ticks == 3000u);
    txb_cancel(&s, TXB_QUICK_TUNE);
    txb_on_seq_poll(&s);
    assert(!s.active);
    /* Owner 3 (WSPR Beacon, 0.10): 5..10 W, 1..120 s, strict Hi-SWR & PLL lock. */
    s.held_keys = 0u;
    s.io_porti = 0xfdu;
    s.io_phdr = 0x00u;
    s.swr_display_flags = 0x00u;
    assert(txb_start_wspr(&s, 4u, 115u) == 0u);
    assert(txb_start_wspr(&s, 11u, 115u) == 0u);
    assert(txb_start_wspr(&s, 5u, 0u) == 0u);
    assert(txb_start_wspr(&s, 5u, 121u) == 0u);
    s.swr_display_flags = 0x10u; /* latched Hi-SWR refuses WSPR start */
    assert(txb_start_wspr(&s, 5u, 115u) == 0u);
    s.swr_display_flags = 0x00u;
    assert(txb_start_wspr(&s, 5u, 115u) == 1u);
    assert(txb_status(&s, TXB_WSPR) == 3u && s.ticks == 11500u);
    assert(txb_status(&s, TXB_QUICK_TUNE) == 0u && txb_status(&s, TXB_SCAN) == 0u);
    assert(txb_power_cap(&s, 50u) == 5u);
    s.tx_rx_seq_state = 3u;
    s.io_phdr = 0x06u;
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_WSPR) == 3u);
    /* Hi-SWR bit 4 aborts WSPR immediately. */
    s.swr_display_flags = 0x10u;
    txb_on_seq_poll(&s);
    assert(txb_status(&s, TXB_WSPR) == 2u && txb_power_cap(&s, 50u) == 5u);
    s.tx_rx_seq_state = 0u;
    s.io_phdr = 0x00u;
    s.swr_display_flags = 0x00u;
    txb_on_seq_poll(&s);
    assert(!s.active);
    return 0;
}
