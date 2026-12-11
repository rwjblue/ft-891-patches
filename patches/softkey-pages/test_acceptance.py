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

    def test_tx_started_while_f_held_blocks_page_flip(self) -> None:
        self.cat("FA014200000;MD02;")
        before = self.fram(FRAM_SKP_BASE, 8), self.fram(0x16E, 3)
        with self.hold("F"):
            self.ptt()
            self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
            self.tap("CLAR")
        self.ptt(False)
        self.assertEqual((self.fram(FRAM_SKP_BASE, 8), self.fram(0x16E, 3)), before)

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        # RadioSim has no RAM setter. Locate MAIN RAM by content, not by offsets
        # into the simulator's private snapshot layout. Never persist the snapshot.
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def test_version_info_blocks_key_bus_preview_and_chord(self) -> None:
        # Isolate Version Info from the normal menu guard (which also blocks Shift).
        before = self.fram(FRAM_SKP_BASE, 8)
        self._set_main_ram(0xFF2045, bytes([self.ram(0xFF2045)[0] | 2]))
        with self.hold("F"):
            self.assertTrue(self.ram(0xFF2045)[0] & 2)
            self.assertNotEqual(self.softkeys()[3].label, "PG2")
            self.tap("CLAR")
        self.assertEqual(self.fram(FRAM_SKP_BASE, 8), before)

    def test_page_flip_closes_width_bar(self) -> None:
        self.chord("F", "CLAR")
        self.assert_softkey(0, "WDH")
        self.tap("A")
        self.assertTrue(self.ram(0xFF2031)[0] & 8)
        self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))
        timer = self.ram(0xFF247E, 2)
        self.tap("F")  # stock dismisses the bar on the first press
        with self.hold("F"):
            self.assert_softkey(3, "PG1", inverted=True)
            # Re-arm the auxiliary bar between the two keys of the chord.
            self._set_main_ram(0xFF247E, timer)
            self._set_main_ram(0xFF2031, bytes([self.ram(0xFF2031)[0] | 8]))
            self.tap("CLAR")
        self.assert_fram(FRAM_SKP_BASE, bytes([0x50, 0]))
        self.assertFalse(self.ram(0xFF2031)[0] & 8)
        self.assert_ram(0xFF247E, bytes(2))

    def test_plain_clar_remains_stock_and_does_not_flip_pages(self) -> None:
        page1_labels = tuple(k.label for k in self.softkeys()[:3])
        self.tap("CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys(*page1_labels)
