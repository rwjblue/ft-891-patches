"""Dual-MCU RadioSim acceptance tests for patches/cessb MAIN Menu 19-13 / EX1913 toggle."""

from __future__ import annotations

import unittest

from tools.acceptance import RadioTestCase

MAIN_DSP_LAST_QUEUED_56 = 0xFF2E98
MAIN_CESSB_RAM_MAGIC = 0xFF958C  # 0x4345 ('CE')
MAIN_CESSB_ENABLED = 0xFF958E  # 1 = CESSB ON, 0 = Stock PROC
FRAM_CESSB_BASE = 0x5B7C  # [0xAA, enabled 0|1]
CESSB_FRAM_MAGIC = 0xAA


class CessbMenuToggleAcceptance(RadioTestCase):
    patches = ("menu-bus", "cessb")

    def _enter_usb_tx(self, *, proc_on: bool, proc_level: int = 50) -> None:
        self.cat("FA014200000;")
        self.cat("MD02;")  # USB
        self.cat(f"PL{proc_level:03d};")
        self.cat("PR01;" if proc_on else "PR00;")
        self.cat("TX1;")
        self.advance(120)

    def _exit_tx(self) -> None:
        self.cat("TX0;")
        self.advance(80)

    def test_fresh_boot_default_cat_ex1913_and_0x56_bit14_signaling(self) -> None:
        # Fresh boot defaults ON without writing FRAM until first change.
        self.assertEqual(self.cat("EX1913;"), "EX19131;")
        self.assert_ram(MAIN_CESSB_RAM_MAGIC, b"\x43\x45")
        self.assert_ram(MAIN_CESSB_ENABLED, b"\x01")
        self.assert_fram(FRAM_CESSB_BASE, b"\xff\xff")

        # 1. USB TX with PROC ON (50) and 19-13 CESSB = ON -> bit 14 == 0, non-zero level.
        self._enter_usb_tx(proc_on=True, proc_level=50)
        tx_on = self.sim.dsp_summary().tx_proc_level
        self.assertGreater(tx_on & 0x0FFF, 0)
        self.assertEqual(tx_on & 0xC000, 0x0000)

        # 2. Live mid-TX toggle OFF via CAT EX19130; -> invalidates 0xFF2E98 and pushes bit 14 = 1.
        self.assertEqual(self.cat("EX19130;"), "")
        self.assertEqual(self.cat("EX1913;"), "EX19130;")
        self.assert_fram(FRAM_CESSB_BASE, bytes((CESSB_FRAM_MAGIC, 0)))
        self.wait_until(
            lambda: self.sim.dsp_summary().tx_proc_level == (0x4000 | tx_on),
            timeout_ms=500,
            poll_ms=20,
            description="live mid-TX 0x56 bit-14 bypass word",
        )

        # 3. Live mid-TX toggle back ON via CAT EX19131; -> clears bit 14 immediately.
        self.assertEqual(self.cat("EX19131;"), "")
        self.assertEqual(self.cat("EX1913;"), "EX19131;")
        self.assert_fram(FRAM_CESSB_BASE, bytes((CESSB_FRAM_MAGIC, 1)))
        self.wait_until(
            lambda: self.sim.dsp_summary().tx_proc_level == tx_on,
            timeout_ms=500,
            poll_ms=20,
            description="live mid-TX 0x56 CESSB re-enable word",
        )
        self._exit_tx()

        # 4. With 19-13 CESSB = OFF and PROC OFF -> 0x56 MUST remain exact 0x1000 (never 0x5000).
        self.assertEqual(self.cat("EX19130;"), "")
        self._enter_usb_tx(proc_on=False, proc_level=50)
        self.wait_until(
            lambda: self.sim.dsp_summary().tx_proc_level == 0x1000,
            timeout_ms=500,
            poll_ms=20,
            description="PROC OFF preserves exact 0x1000 stock limiter word",
        )
        self._exit_tx()
        self.assert_wdt_healthy()

    def test_menu_19_13_ui_toggle_and_fram_persistence_across_reboot(self) -> None:
        # Position stock Menu cursor at 18-03 (0x9E) so +1 turn lands on 19-13 CESSB.
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()

        self.long_hold("F", hold_ms=1250)
        self.turn_multi(1)  # 19-13 CESSB (only Menu 19 item installed here)
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-13")
        self.assertEqual(raw[5:15], b"MODS      ")
        self.assertEqual(raw[15:30], b"CESSB          ")
        self.assertEqual(raw[35:45], b"ON        ")

        # Toggle ON -> OFF via MULTI, save, exit Menu, and verify persistence across power cycle.
        self.tap("MULTI")
        self.turn_multi(-1)
        self.assertEqual(self.panel_ram(0xFF2A8C + row * 50 + 35, 10), b"OFF       ")
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()

        self.power_cycle()
        self.assertEqual(self.cat("EX1913;"), "EX19130;")
        self.assert_ram(MAIN_CESSB_ENABLED, b"\x00")
        self.assert_fram(FRAM_CESSB_BASE, bytes((CESSB_FRAM_MAGIC, 0)))

        # Verify persisted OFF sends bit 14 = 1 on first TX after cold boot.
        self._enter_usb_tx(proc_on=True, proc_level=50)
        tx_off = self.sim.dsp_summary().tx_proc_level
        self.assertGreater(tx_off & 0x0FFF, 0)
        self.assertEqual(tx_off & 0xC000, 0x4000)
        self._exit_tx()
        self.assert_wdt_healthy()


if __name__ == "__main__":
    unittest.main()
