"""A renderer without a tagged frame must delegate to stock."""

from tools.acceptance import RadioTestCase


class ReplayIsolation(RadioTestCase):
    patches = ("swr-replay",)

    def test_only_renderer_and_layout_call_change(self):
        main, panel = self._session.build_stack(self.patches)
        self.assertEqual(main, self._session.stock_main)
        stock = self._session.stock_panel
        start, end = 0x10200, 0x10902
        self.assertEqual(stock[start:end], b"\xff" * (end - start))
        self.assertNotEqual(panel[start:end], stock[start:end])
        self.assertEqual(panel[:0x28F0], stock[:0x28F0])
        self.assertEqual(panel[0x28F4:start], stock[0x28F4:start])
        self.assertEqual(panel[end:], stock[end:])

    def test_boot_and_function_list_match_stock(self):
        def state():
            status = self.sim.status()
            self.assertFalse(status.tx_led)
            self.assertFalse(self.dsp().tx_active)
            return self.lcd(), status.fram_write_count, self.sim.fram_bytes()

        def exercise():
            self.assert_on_operating_screen()
            yield state()
            self.tap("F")
            self.assert_in_flist()
            yield state()
            self.turn_multi(1)
            self.assert_in_flist()
            yield state()
            self.power_cycle()
            self.assert_on_operating_screen()
            yield state()

        patched = list(exercise())
        stock, _ = self._session.boot_snapshot((), ())
        self.restore_baseline(stock)
        self.assertEqual(patched, list(exercise()))
