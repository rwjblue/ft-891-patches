"""Dual-MCU RadioSim acceptance tests for FT-891 Band Scope Auto Level (scope-auto-level)."""

from __future__ import annotations

import json
import unittest

from tools.acceptance import (
    UPSTREAM_RECOMMENDED,
    RadioTestCase,
    _apply_region_checked,
    patch_regions,
    read_upstream_patch,
)

# MAIN 01-10 RAM & FRAM addresses
MAIN_TUNER_ACTIVE_FLAGS = 0xFF202B  # bit 1 = band scope screen active
MAIN_PANEL_SCOPE_TX_BUF = 0xFF2745  # 368-byte 0x21 frame buffer
MAIN_PANEL_SCOPE_LEVEL = 0xFF27FC  # scope_level_offset in 0x21 frame
MAIN_PANEL_SCOPE_BINS = 0xFF280B  # 151 outgoing scope bins in 0x21 frame
MAIN_PANEL_SCOPE_SOFTKEY_C = 0xFF28AE  # 6-byte [C] softkey in 0x21 frame
MAIN_STARTUP_FRAME_BUF = 0xFF2A24  # 381-byte 0x70 startup message buffer
MAIN_STARTUP_SCOPE_BLOCK = 0xFF2AE8  # 184-byte scope block inside 0x70 frame
MAIN_SCOPE_WINDOW_OFFSET = 0xFF8A58  # window offset into scope_bins_buf (+20)
MAIN_SCOPE_BINS_BUF = 0xFF8A59  # 191-byte raw sweep buffer
MAIN_SCOPE_AND_PANEL_FLAGS = 0xFF8D04  # bits 1..0: 2=LV1, 1=LV2, 0=LV3; bit 2=SWP
MAIN_SAL_RAM_MAGIC = 0xFF8FF0  # 0x5341 ('SA')
MAIN_SAL_ENABLED = 0xFF8FF2  # 1 = AUT, 0 = manual LV1..LV3

FRAM_SCOPE_FLAGS = 0x0184
FRAM_SAL_BASE = 0x5B62
SAL_FRAM_MAGIC = 0xA9

# PANEL 01-01 RAM addresses
PANEL_LCD_FB = 0xFF24F6  # 6 pages x 160 columns = 960 B
PANEL_SCOPE_LEVEL = 0xFF2B8F
PANEL_SCOPE_BINS = 0xFF2B9E  # 151 received scope bins
PANEL_SCOPE_SOFTKEY_C = 0xFF2C41  # 6-byte [C] softkey

SAL_PX_LUT = (
    0,
    52,
    57,
    65,
    73,
    81,
    89,
    97,
    105,
    113,
    121,
    129,
    137,
    147,
    157,
    165,
    173,
    181,
    189,
    197,
    205,
    213,
    221,
    229,
    237,
    250,
)


def _panel_bar_height(bin_val: int, level_offset: int = 0) -> int:
    if bin_val >= 0xFA:
        h = 25
    elif bin_val >= 0x96:
        d = bin_val - 0x96
        h = (d // 8) + (1 if (d % 8) > 3 else 0) + 13
    elif bin_val >= 0x33:
        d = bin_val - 0x32
        h = (d // 8) + (1 if (d % 8) > 3 else 0) + 1
    else:
        h = 0
    if level_offset == 1:
        return max(0, h - 8)
    if level_offset >= 2:
        return max(0, h - 16)
    return h


class ScopeAutoLevelAcceptance(RadioTestCase):
    patches = ("menu-bus", "scope-auto-level")

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        # Locate MAIN RAM inside the in-memory simulator snapshot by unique block content.
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def _enter_scope(self) -> None:
        if not (self.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02):
            self.assert_softkey(1, "SCP")
            self.tap("B", settle_ms=400)
        self.wait_until(
            lambda: bool(self.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02),
            timeout_ms=1000,
            poll_ms=20,
            description="band scope screen active",
        )
        # Wait for PANEL to receive and render the 0x21 scope frame.
        self.wait_until(
            lambda: (
                self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6)[1:4]
                in (b"AUT", b"LV1", b"LV2", b"LV3")
            ),
            timeout_ms=1000,
            poll_ms=20,
            description="PANEL scope softkey [C] received",
        )

    def _inject_frozen_sweep(self, bins_151: bytes) -> None:
        """Write 151 synthetic bins into the visible window of MAIN scope_bins_buf."""
        self.assertEqual(len(bins_151), 151)
        win_off = self.ram(MAIN_SCOPE_WINDOW_OFFSET, 1)[0]
        dst = MAIN_SCOPE_BINS_BUF + ((win_off + 20) & 0xFF)
        self._set_main_ram(dst, bins_151)
        # Allow MAIN to build/diff/send 0x21 and PANEL to render it.
        self.advance(350)

    def _lcd_col_lit_count(
        self, col_x: int, *, pages: tuple[int, ...] = (1, 2, 3, 4)
    ) -> int:
        fb = self.panel_ram(PANEL_LCD_FB, 960)
        return sum(bin(fb[p * 160 + col_x]).count("1") for p in pages)

    def _softkey_c_lit_pixels(self) -> int:
        """Count lit pixels inside softkey [C] box (page 5, x = 103..129)."""
        fb = self.panel_ram(PANEL_LCD_FB, 960)
        page5 = fb[5 * 160 : 6 * 160]
        return sum(bin(page5[x]).count("1") for x in range(103, 130))

    def test_fresh_boot_defaults_to_aut_and_startup_0x70_hook(self) -> None:
        # On fresh boot (blank FRAM), startup 0x70 message already ran _sal_startup_scope
        # and initialized RAM cache to ON (AUT) without touching FRAM yet.
        self.assert_ram(MAIN_SAL_RAM_MAGIC, b"\x53\x41")
        self.assert_ram(MAIN_SAL_ENABLED, b"\x01")
        self.assert_fram(FRAM_SAL_BASE, b"\xff\xff")

        # Verify startup 0x70 scope block had offset=0 and inverted AUT softkey [C].
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK, b"\x00")
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK + 178, b"\x83AUT  ")

        # Enter Band Scope: PANEL receives inverted AUT (attr 0x83, non-blinking).
        self._enter_scope()
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x00")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        # All-zero pre-sweep buffer stays 0 (0 px) in AUT mode.
        self._inject_frozen_sweep(bytes(151))
        self.assertEqual(self.panel_ram(PANEL_SCOPE_BINS, 151), bytes(151))
        self.assert_wdt_healthy()

    def test_four_way_cycle_ab_toggle_inverted_lcd_and_rollback_invariants(
        self,
    ) -> None:
        self._enter_scope()
        # Inject a noisy band with weak + medium signals + 3 strong 255 spikes + 10 out-of-band zeros
        raw = bytes([0] * 10 + [110] * 120 + [135] * 10 + [174] * 8 + [255] * 3)
        self._inject_frozen_sweep(raw)

        # In AUT: outgoing bins rescaled, raw scope_bins_buf completely untouched!
        win_off = self.ram(MAIN_SCOPE_WINDOW_OFFSET, 1)[0]
        raw_addr = MAIN_SCOPE_BINS_BUF + ((win_off + 20) & 0xFF)
        self.assert_ram(raw_addr, raw)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x00")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        aut_bins = self.panel_ram(PANEL_SCOPE_BINS, 151)
        self.assertEqual(aut_bins[0], 0)  # out-of-band zero -> 0 px
        self.assertEqual(aut_bins[10], SAL_PX_LUT[1])  # noise floor -> 1 px
        self.assertEqual(aut_bins[130], SAL_PX_LUT[10])  # weak signal 135 -> 10 px
        self.assertEqual(aut_bins[140], SAL_PX_LUT[25])  # medium 174 -> 25 px
        self.assertEqual(aut_bins[148], SAL_PX_LUT[25])  # strong adjacent 255 -> 25 px
        aut_softkey_lit = self._softkey_c_lit_pixels()

        # Verify actual PANEL LCD pixels reflect the rescaled signal height above noise grass.
        # Pick non-grid-line columns inside each region (x = 4 + i):
        noise_col_lit = self._lcd_col_lit_count(4 + 12)
        weak_col_lit = self._lcd_col_lit_count(4 + 132)
        strong_col_lit = self._lcd_col_lit_count(4 + 149)
        self.assertGreater(weak_col_lit, noise_col_lit + 5)
        self.assertGreater(strong_col_lit, weak_col_lit + 10)

        # Tap [C] -> LV1: instant A/B toggle on frozen trace, raw bins sent unmodified!
        self.tap("C", settle_ms=350)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV1  ")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x02")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_BINS, 151), raw)
        self.assert_ram(raw_addr, raw)
        self.assert_fram(FRAM_SAL_BASE, bytes([SAL_FRAM_MAGIC, 0]))
        self.assertEqual(self.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 2)
        # Inverted AUT box has substantially more lit LCD pixels than uninverted LV1 box.
        lv1_softkey_lit = self._softkey_c_lit_pixels()
        self.assertGreater(aut_softkey_lit, lv1_softkey_lit + 40)

        # Tap [C] -> LV2
        self.tap("C", settle_ms=350)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV2  ")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x01")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_BINS, 151), raw)
        self.assertEqual(self.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 1)

        # Tap [C] -> LV3
        self.tap("C", settle_ms=350)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV3  ")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x00")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_BINS, 151), raw)
        self.assertEqual(self.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 0)

        # Tap [C] -> AUT: back to auto-scaled trace instantly, stock FRAM stays 0 (LV3 fallback)!
        self.tap("C", settle_ms=350)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x00")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_BINS, 151), aut_bins)
        self.assert_ram(raw_addr, raw)
        self.assert_fram(FRAM_SAL_BASE, bytes([SAL_FRAM_MAGIC, 1]))
        self.assertEqual(self.fram(FRAM_SCOPE_FLAGS, 1)[0] & 3, 0)
        self.assert_wdt_healthy()

    def test_quiet_band_min_span_clamp_and_exact_26_level_lcd_staircase(self) -> None:
        self._enter_scope()

        # Quiet band (10 m / 6 m): noise 25..30, weak pip 45 -> clamped to MIN_SPAN = 64
        quiet = bytes([25] * 120 + [30] * 20 + [45] * 11)
        self._inject_frozen_sweep(quiet)
        out = self.panel_ram(PANEL_SCOPE_BINS, 151)
        self.assertEqual(_panel_bar_height(out[0]), 1)
        self.assertEqual(_panel_bar_height(out[125]), 3)
        self.assertEqual(_panel_bar_height(out[145]), 9)
        self.assertLess(_panel_bar_height(out[125]), 6)

        # Verify every single LUT entry 0..25 renders strictly monotonically on PANEL LCD!
        # Construct a 151-bin sweep hitting floor=100, span=24*4=96 -> delta = 4*k gives px = 1+k
        staircase = bytearray([100] * 151)
        staircase[0] = 0  # 0 px
        for px in range(1, 26):
            # delta = (px - 1) * 4 with span = 96 -> exact integer 1 + (px-1)*4*24/96 = px
            staircase[px] = 100 + (px - 1) * 4
        # Ensure p98 (rank 148) is 196 so span = 96: put 4 bins at 196 at indices 147..150
        for idx in range(147, 151):
            staircase[idx] = 196
        self._inject_frozen_sweep(bytes(staircase))
        out_stair = self.panel_ram(PANEL_SCOPE_BINS, 151)
        for px in range(26):
            self.assertEqual(
                out_stair[px],
                SAL_PX_LUT[px],
                f"px={px}: expected LUT {SAL_PX_LUT[px]}, got {out_stair[px]}",
            )
            self.assertEqual(_panel_bar_height(out_stair[px]), px)
        self.assert_wdt_healthy()

    def test_fram_persistence_across_power_cycle(self) -> None:
        self._enter_scope()
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")

        # Switch to LV2 (AUT -> LV1 -> LV2) and power-cycle: must restore LV2 (manual)!
        self.tap("C", settle_ms=300)  # LV1
        self.tap("C", settle_ms=300)  # LV2
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV2  ")
        self.assert_fram(FRAM_SAL_BASE, bytes([SAL_FRAM_MAGIC, 0]))

        self.power_cycle()
        # Startup 0x70 scope block must respect persisted manual LV2!
        self.assert_ram(MAIN_SAL_ENABLED, b"\x00")
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK, b"\x01")
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK + 178, b"\x03LV2  ")

        self._enter_scope()
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV2  ")
        self.assertEqual(self.panel_ram(PANEL_SCOPE_LEVEL, 1), b"\x01")

        # Advance LV2 -> LV3 -> AUT and power-cycle again: must restore AUT!
        self.tap("C", settle_ms=300)  # LV3
        self.tap("C", settle_ms=300)  # AUT
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        self.assert_fram(FRAM_SAL_BASE, bytes([SAL_FRAM_MAGIC, 1]))

        self.power_cycle()
        self.assert_ram(MAIN_SAL_ENABLED, b"\x01")
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK, b"\x00")
        self.assert_ram(MAIN_STARTUP_SCOPE_BLOCK + 178, b"\x83AUT  ")

        self._enter_scope()
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        self.assert_wdt_healthy()

    def test_menu_1903_and_cat_ex1903_sync_with_scope_softkey_and_persist(self) -> None:
        # Cold boot default: 1 (ON / AUT)
        self.assertEqual(self.cat("EX1903;"), "EX19031;")
        self.assertEqual(self.cat("EX19032;"), "?;")

        # Turn OFF via CAT EX19030; -> Band Scope opens in manual mode, persists across reboot
        self.assertEqual(self.cat("EX19030;"), "")
        self.assertEqual(self.cat("EX1903;"), "EX19030;")
        self.assert_ram(MAIN_SAL_ENABLED, b"\x00")
        self.assert_fram(FRAM_SAL_BASE, bytes([SAL_FRAM_MAGIC, 0]))
        self._enter_scope()
        self.assertNotEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")

        # Cycle [C] back to AUT -> CAT EX1903; reports 1
        for _ in range(4):
            if self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6) == b"\x83AUT  ":
                break
            self.tap("C", settle_ms=300)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x83AUT  ")
        self.assertEqual(self.cat("EX1903;"), "EX19031;")

        # Exit Scope, open Menu 19-03, toggle OFF via Menu UI, commit, and verify persistence
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.long_hold("F", hold_ms=1250)
        self.turn_multi(1)  # 19-03
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-03")
        self.assertEqual(raw[5:15], b"MODS      ")
        self.assertEqual(raw[15:30], b"SCOPE AUTO LVL ")
        self.assertEqual(raw[35:45], b"ON        ")
        self.tap("MULTI")
        self.turn_multi(-1)
        self.assertEqual(self.panel_ram(0xFF2A8C + row * 50 + 35, 10), b"OFF       ")
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assertEqual(self.cat("EX1903;"), "EX19030;")
        self.assert_ram(MAIN_SAL_ENABLED, b"\x00")
        self.assert_wdt_healthy()


class ScopeAutoLevelStackingAcceptance(RadioTestCase):
    patches = ("menu-bus", "scope-auto-level")
    upstream_patches = UPSTREAM_RECOMMENDED

    @classmethod
    def stack_images(cls, session):
        # Stack scope-auto-level with UPSTREAM_RECOMMENDED + ft891_scope's MAIN target
        # (ft891_scope also patches DSP, which RadioSim does not execute).
        path = session.flash_patches_dir / "ft891_scope.patch.json"
        if not path.exists():
            raise unittest.SkipTest(
                "needs ft891_scope from the pinned 891flash revision"
            )
        raw = read_upstream_patch(path)
        scope = {"targets": {"main": json.loads(raw)["targets"]["main"]}}
        regions = patch_regions(scope, {"main": session.stock_main}, "scope")["main"]
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image = bytearray(main)
        written = bytearray(
            a != b for a, b in zip(image, session.stock_main, strict=True)
        )
        for region in regions:
            _apply_region_checked(image, written, region, board="main", owner="scope")
        return bytes(image), panel

    def test_stacks_cleanly_with_recommended_pack_and_ft891_scope(self) -> None:
        # Both ft891_scope CAT ZS and scope-auto-level LCD scope work cleanly together.
        self.assertEqual(self.cat("ID;"), "ID0650;")
        self.assertEqual(self.cat("ZS300;"), "ZS00;")

        # Enter Band Scope and verify AUT softkey + [C] toggle work cleanly in the full stack.
        self.assert_softkey(1, "SCP")
        self.tap("B", settle_ms=400)
        self.wait_until(
            lambda: self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6) == b"\x83AUT  ",
            timeout_ms=1000,
            poll_ms=20,
            description="AUT softkey active under Recommended Pack + ft891_scope",
        )
        self.tap("C", settle_ms=350)
        self.assertEqual(self.panel_ram(PANEL_SCOPE_SOFTKEY_C, 6), b"\x03LV1  ")
        self.assert_wdt_healthy()
