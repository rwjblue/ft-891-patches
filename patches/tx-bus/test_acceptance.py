"""Without a client the bus must not request TX or cap stock PTT."""

from tools.acceptance import RadioTestCase


class TxBusAlone(RadioTestCase):
    patches = ("tx-bus",)

    def test_stock_ptt_without_client(self):
        def exercise():
            for _ in range(5):
                self.cat("MD02;", wait_ms=150)
                self.cat("FA014200000;", wait_ms=150)
                self.cat("PC050;", wait_ms=150)
                if self.cat("FA;MD0;PC;") == "FA014200000;MD02;PC050;":
                    break
            else:
                self.fail("Could not establish FA014200000;MD02;PC050;")
            for active in (False, True, False):
                self.ptt(active, settle_ms=400)
                self.assert_ram(0xFF9034, b"\0")
                self.assertEqual(bool(self.sim.main_io_shadow(0xFFFBA4) & 4), active)
                self.assertEqual(self.dsp().tx_active, active)
                self.assert_wdt_healthy()
                yield (
                    self.ram(0xFF2401, 3),
                    self.lcd(),
                    self.cat("PC;"),
                    self.sim.fram_bytes(),
                )

        observed = list(exercise())
        self.restore_baseline(self._session.boot_snapshot((), ())[0])
        self.assertEqual(observed, list(exercise()))
