"""Acceptance tests for patches/dual-tx-meter on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# Page 4 LCD strip where dual-tx-meter draws badge (x=21..39) + framed bar (x=41..138).
PAGE4_METER_REGION = (20, 32, 120, 8)


class DualTxMeterAcceptanceTests(RadioTestCase):
    patches = ("dual-tx-meter",)

    def test_rx_keeps_wire_bytes_zero_and_page4_stock(self) -> None:
        self.assert_on_operating_screen()
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)

    def test_tx_pairs_swr_below_po_and_restores_cleanly_on_rx(self) -> None:
        self.assert_on_operating_screen()
        self.cat("FA014200000;")
        rx_lcd = self.lcd()

        # Inject forward + reflected power so both PO and SWR meters read non-zero.
        self.set_meters(fwd_power=0xC0, rev_power=0x10, alc=0x70, id_current=0x60)
        self.ptt(True, settle_ms=350)

        # Stock default TX meter is PO -> dual-tx-meter pairs SWR on Page 4 across MAIN -> PANEL.
        self.assertTrue(self.sim.status().tx_led)
        self.assert_dual_tx_meter("SWR", min_bar=50)
        self.assert_lcd_changed(rx_lcd, region=PAGE4_METER_REGION, min_diff_pixels=20)

        # Returning to RX clears the wire bytes immediately and restores Page 4.
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)

    def test_secondary_swr_bar_tracks_reflected_power_adc(self) -> None:
        self.cat("FA014200000;")
        self.set_meters(fwd_power=0xC0, rev_power=0x04)
        self.ptt(True, settle_ms=350)
        low_swr = self.dual_tx_meter()
        self.assertEqual(low_swr.main_secondary_name, "SWR")
        self.assertEqual(low_swr.panel_secondary_name, "SWR")

        self.set_meters(fwd_power=0xC0, rev_power=0x10, settle_ms=350)
        mid_swr = self.dual_tx_meter()
        self.assertEqual(mid_swr.main_secondary_name, "SWR")
        self.assertEqual(mid_swr.panel_secondary_name, "SWR")
        self.assertGreater(mid_swr.panel_secondary_bar, low_swr.panel_secondary_bar)

        self.set_meters(fwd_power=0xC0, rev_power=0x20, settle_ms=350)
        high_swr = self.dual_tx_meter()
        self.assertGreater(high_swr.panel_secondary_bar, mid_swr.panel_secondary_bar)

        self.ptt(False, settle_ms=250)
