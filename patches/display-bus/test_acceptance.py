"""Stock MAIN/PANEL operating display with the Display Bus and no clients."""

from tools.acceptance import RadioTestCase


class EmptyDisplayBusAcceptanceTests(RadioTestCase):
    patches = ("display-bus",)

    def test_empty_bus_preserves_stock_operating_frames(self):
        def exercise():
            self.cat("FA014200000;MD02;", wait_ms=250)
            yield self.lcd(), self.operating_payload(board="panel")
            self.turn_vfo(2)
            yield self.lcd(), self.operating_payload(board="panel")
            self.ptt(True, settle_ms=300)
            yield self.lcd(), self.operating_payload(board="panel")
            self.ptt(False, settle_ms=300)
            yield self.lcd(), self.operating_payload(board="panel")
            self.assert_wdt_healthy()
            yield self.sim.fram_bytes(), self.sim.status().fram_write_count

        patched = list(exercise())
        self.restore_baseline(self._session.boot_snapshot()[0])
        self.assertEqual(patched, list(exercise()))
