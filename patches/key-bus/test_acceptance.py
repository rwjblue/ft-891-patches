"""Acceptance tests for patches/key-bus on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase


class PluginReleaseTests(RadioTestCase):
    patches = ("key-bus", "idle-multi", "profiles")

    def test_consumed_release_suppresses_stock_final_dispatch(self) -> None:
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("MULTI")  # idle-multi short_release
        self.assert_in_menu(editing=True)
        self.assertEqual(self.ram(0xFF200F)[0] & 1, 1)

    def test_modal_release_suppresses_stock_final_dispatch(self) -> None:
        self.chord("F", "QMB")
        self.assert_sub_line("P1", contains=True)
        self.tap("MULTI")  # profiles modal_key
        self.assertEqual(self.ram(0xFF200F)[0] & 1, 1)


class KeyBusAcceptanceTests(RadioTestCase):
    patches = ("key-bus",)

    def test_quick_tap_f_opens_flist_like_stock(self) -> None:
        self.assert_on_operating_screen()
        self.tap("F")
        self.assert_in_flist()

    def test_hold_f_peek_and_cancel_returns_without_opening_flist_or_menu(self) -> None:
        self.assert_on_operating_screen()
        before = self.softkeys()

        # Hold [F] inside the 250 ms .. 2.0 s Shift-preview window, then release.
        with self.hold("F"):
            self.assert_on_operating_screen()
            # With no plugins installed, soft keys stay non-inverted stock labels.
            self.assertEqual(
                [k.label for k in self.softkeys()],
                [k.label for k in before],
            )
            self.assertTrue(all(not k.inverted for k in self.softkeys()[:3]))

        self.assert_on_operating_screen()
        self.assertFalse(self.in_flist())
        self.assertFalse(self.menu_state().open)

    def test_long_hold_f_two_seconds_opens_numbered_menu(self) -> None:
        self.assert_on_operating_screen()
        # 1.2 s (stock hold threshold) should NOT yet open Menu because key-bus extends it to 2.0 s.
        with self.hold("F", hold_ms=1200):
            self.assertFalse(self.menu_state().open)

        # Holding past 2.0 s opens the numbered Menu cleanly.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)

        # Quick-tapping [F] exits Menu back to the operating screen.
        self.tap("F")
        self.assert_on_operating_screen()
