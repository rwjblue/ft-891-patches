"""Acceptance tests for patches/menu-favorites on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

FRAM_FAV_BASE = 0x5800


class MenuFavoritesAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "menu-favorites")

    def test_shift_preview_shows_default_inverted_labels_and_restores_on_release(
        self,
    ) -> None:
        self.assert_on_operating_screen()
        stock_labels = tuple(k.label for k in self.softkeys()[:3])

        with self.hold("F"):
            self.assert_softkeys("KEY", "PWR", "BFO", inverted=(True, True, True))
            # PANEL MCU receives the same inverted preview labels over the wire link.
            self.assert_softkeys(
                "KEY", "PWR", "BFO", inverted=(True, True, True), board="panel"
            )

        self.assert_on_operating_screen()
        self.assert_softkeys(*stock_labels, inverted=(False, False, False))

    def test_default_chords_recall_04_01_16_01_and_11_07(self) -> None:
        for key, expected_menu in (("A", "04-01"), ("B", "16-01"), ("C", "11-07")):
            with self.subTest(chord=f"F+{key}", expected=expected_menu):
                self.assert_on_operating_screen()
                self.chord("F", key)
                self.assert_in_menu(expected_menu, editing=False)
                # Exit menu back to operating screen for the next slot.
                self.tap("F")
                self.assert_on_operating_screen()

    def test_rebind_menu_favorite_on_radio_persists_across_power_cycle(self) -> None:
        # Open Menu via 2s [F] hold and scroll from 01-01 to 02-01 (+3 detents).
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("01-01", editing=False)
        self.turn_multi(+3)
        self.assert_in_menu("02-01", editing=False)
        bound = self.menu_state()

        # Long-hold [A] in Menu browse mode to bind slot 0.
        self.long_hold("A")
        # FRAM should now record magic 'F' (0x46) and slot 0 = bound.index.
        self.assert_fram(FRAM_FAV_BASE, bytes([0x46, bound.index]))

        # Exit Menu back to operating screen and power-cycle the radio.
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()

        # After cold boot from FRAM, [F]+[A] recalls 02-01 and previews its abbreviation.
        with self.hold("F"):
            self.assert_softkey(0, "CTR", inverted=True)
        self.chord("F", "A")
        self.assert_in_menu("02-01", editing=False)

    def test_rebind_flist_favorite_and_recall_from_operating_screen(self) -> None:
        # Open F-LIST and bind the highlighted function to slot B via [F] + [B].
        self.tap("F")
        self.assert_in_flist()
        self.chord("F", "B", pre_ms=150, key_ms=150)

        # Binding from F-LIST closes F-LIST automatically and stores 0xC0 + func_id in slot B.
        self.assert_on_operating_screen()
        slot_b = self.fram(FRAM_FAV_BASE + 2, 1)[0]
        self.assertGreaterEqual(slot_b, 0xC0)
        self.assertLessEqual(slot_b, 0xEA)

        # Power cycle and confirm the bound F-LIST label persists on Shift preview.
        self.power_cycle()
        with self.hold("F"):
            sk_b = self.softkeys()[1]
            self.assertTrue(sk_b.inverted)
            self.assertNotEqual(sk_b.label, "PWR")

    def test_recall_adjustable_favorites_and_turn_multi(self):
        for slot, fid in enumerate((3, 8, 10)):  # MON, NB, WDH
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                key = "ABC"[slot]
                self.tap("F")
                self.turn_multi(fid)
                self.chord("F", key, pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE + 1 + slot, bytes([0xC0 + fid]))
                self.assert_on_operating_screen()
                self.chord("F", key)
                self.assert_ram(0xFF2426, bytes([fid]))
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                if fid == 10:
                    self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))
                    before = self.cat("SH0;")
                    self.turn_multi(1)
                    self.assertNotEqual(self.cat("SH0;"), before)
                else:
                    addr = 0xFF8CE6 if fid == 3 else 0xFF8DC5
                    level = self.ram(addr)[0]
                    self.turn_multi(1)
                    self.assertEqual(self.ram(addr)[0], level + 1)
                self.assert_ram(0xFF2426, bytes([fid]))

    def test_momentary_bind_rejected(self):
        for fid in (18, 19):
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                with self.hold("F"):
                    self.assert_softkey(0, "KEY", inverted=True)
                saved = self.fram(FRAM_FAV_BASE, 4)
                self.tap("F")
                self.tap("F")  # second grid starts at function 12
                self.turn_multi(fid - 12)
                self.assert_ram(0xFF8CF3, bytes([fid - 12]))
                self.chord("F", "A", pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE, saved)
                self.assertFalse(self.ram(0xFF2018)[0] & 0x40)
                self.assertFalse(self.dsp().tx_active)

    def test_old_momentary_slots_cannot_key_or_hold_tx_watch(self):
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = bytes([0x46, 0xD2, 0xD3, 0x0C])
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.cat("ST1;")
        for key in ("B", "A"):
            with self.subTest(key=key):
                self.chord("F", key)
                self.assertFalse(self.ram(0xFF2018)[0] & 0x40)
                self.assertFalse(self.ram(0xFF201C)[0] & 0x80)
                self.assertNotIn(self.ram(0xFF241C)[0], (18, 19))
                self.assertFalse(self.dsp().tx_active)
                self.assert_on_operating_screen()

    def test_ptt_after_shift_blocks_recall(self):
        for key in "ABC":
            with self.subTest(key=key):
                self.sim.restore(self._boot_snapshot)
                with self.hold("F", hold_ms=300):
                    self.ptt(True)
                    self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
                    self.tap(key, settle_ms=50)
                    self.assertFalse(self.ram(0xFF2023)[0] & 8)
                self.ptt(False)
                self.assert_on_operating_screen()
