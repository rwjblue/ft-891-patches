"""Acceptance tests for patches/softkey-pages on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

FRAM_SKP_BASE = 0x5807


class SoftkeyPagesAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "softkey-pages")

    def test_shift_preview_and_page_toggle_between_page1_and_page2(self) -> None:
        self.assert_on_operating_screen()
        page1_labels = tuple(k.label for k in self.softkeys()[:3])

        # On Page 1, holding [F] previews inverted "PG2" above [CLAR].
        with self.hold("F"):
            self.assert_softkey(3, "PG2", inverted=True)
            self.assert_softkey(3, "PG2", inverted=True, board="panel")

        # [F] + [CLAR] flips to Page 2 default soft keys: WDH, DNR, MON.
        self.chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys("WDH", "DNR", "MON")
        self.assert_softkeys("WDH", "DNR", "MON", board="panel")

        # On Page 2, holding [F] previews inverted "PG1" above [CLAR].
        with self.hold("F"):
            self.assert_softkey(3, "PG1", inverted=True)

        # Flipping back restores the original Page 1 soft keys.
        self.chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys(*page1_labels)

    def test_active_page_persists_across_power_cycle(self) -> None:
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON")
        # FRAM header: magic 'P' (0x50), active_page = 1.
        self.assert_fram(FRAM_SKP_BASE, bytes([0x50, 0x01]))

        self.power_cycle()
        self.assert_softkeys("WDH", "DNR", "MON")
        with self.hold("F"):
            self.assert_softkey(3, "PG1", inverted=True)

    def test_plain_clar_remains_stock_and_does_not_flip_pages(self) -> None:
        page1_labels = tuple(k.label for k in self.softkeys()[:3])
        self.tap("CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys(*page1_labels)
