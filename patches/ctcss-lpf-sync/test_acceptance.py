"""Dual-MCU RadioSim acceptance tests for FT-891 CTCSS/DCS RX LPF Select (PD2) Sync Fix."""

from __future__ import annotations

from tools.acceptance import RadioTestCase, RecommendedLayeredStack

# Stock MAIN 01-10 RAM & I/O addresses.
MAIN_CTCSS_ISR_FLAGS = 0xFF2052  # bit 4: RX CTCSS/DCS LPF select (1 = low cutoff / DCS)
MAIN_CTCSS_TONE_INDEX = 0xFF20B6  # 0..49 (0x13 = 127.3 Hz, 0x14 = 131.8 Hz)
MAIN_DCS_CODE_INDEX = 0xFF20B7  # 0..103
MAIN_FUNC_SELECTED_ROW_ID = 0xFF8CEC  # bit 4 = TONE active, bit 3 = DCS active
MAIN_IO_PDDDR = 0xFFFB8C  # Port D direction (bit 2 = PD2 output)
MAIN_IO_PDDR = 0xFFFF5C  # Port D data (bit 2 = PD2 CTCSS/DCS RX LPF, bit 5 = FM)

TONE_ARMED_MASK = 0x10
DCS_ARMED_MASK = 0x08
PD2_MASK = 0x04
FM_MASK = 0x20
CTCSS_FLAG_LPF_LOW = 0x10


class _CtcssLpfSyncHelpers:
    def _pd2(self) -> int:
        return 1 if (self.sim.main_io_shadow(MAIN_IO_PDDR) & PD2_MASK) else 0

    def _ctcss_flag_bit4(self) -> int:
        return 1 if (self.ram(MAIN_CTCSS_ISR_FLAGS, 1)[0] & CTCSS_FLAG_LPF_LOW) else 0

    def _assert_pd2_matches_flag(self, expected: int) -> None:
        self.assertEqual(
            self.sim.main_io_shadow(MAIN_IO_PDDDR) & PD2_MASK,
            PD2_MASK,
            "PD2 direction must be output",
        )
        self.assertEqual(self._ctcss_flag_bit4(), expected)
        self.assertEqual(
            self._pd2(),
            expected,
            f"io_pddr bit 2 (PD2) must match ctcss_isr_flags bit 4 ({expected})",
        )

    def _flist_cell_label(self, slot: int) -> str:
        raw = self.panel_ram(0xFF2A19 + 20 + 6 * slot, 5)
        return raw.decode("ascii", errors="replace").strip("\x00 ")

    def _arm_fm_flist_item(self, target_label: str, armed_mask: int) -> None:
        """Open FM SETTING in F-LIST, highlight TONE or DCS, and tap MULTI to arm it."""
        # Menu 05-10 FM SETTING must be ENABLE (1) for the FM SETTING page to appear.
        if self.on_operating_screen():
            self.assertEqual(self.cat("EX05101;", wait_ms=160), "")
            self.tap("F", settle_ms=180)
        self.assert_in_flist()
        for _ in range(10):
            if self.flist_selected_label() == "FM SETTING":
                break
            self.tap("F", settle_ms=180)
        self.assertEqual(
            self.flist_selected_label(),
            "FM SETTING",
            "Could not reach FM SETTING F-LIST page",
        )
        for _ in range(10):
            cursor = self.panel_ram(0xFF2A19, 1)[0]
            if cursor < 10 and self._flist_cell_label(cursor) == target_label:
                break
            self.turn_multi(1, step_ms=40, settle_ms=120)
        cursor = self.panel_ram(0xFF2A19, 1)[0]
        self.assertEqual(
            self._flist_cell_label(cursor),
            target_label,
            f"Could not highlight F-LIST item {target_label!r} (cursor={cursor})",
        )
        # Tap MULTI to arm live MULTI-knob adjustment (case 0x25 TONE or 0x26 DCS).
        self.tap("MULTI", settle_ms=200)
        self.assertTrue(
            bool(self.ram(MAIN_FUNC_SELECTED_ROW_ID, 1)[0] & armed_mask),
            f"Expected func_selected_row_id mask {armed_mask:#x} armed after tapping MULTI",
        )


class CtcssLpfSyncAcceptance(_CtcssLpfSyncHelpers, RadioTestCase):
    patches = ("ctcss-lpf-sync",)

    def test_cold_boot_in_fm_tsql_low_high_and_dcs_sets_pd2_immediately(self) -> None:
        # 1. FM TSQL (CT01; = CTCSS ENC/DEC) at 127.3 Hz (index 19 = 0x13 <= 0x13):
        #    Send CN00019; after CT01; so stock vfo_flush_to_fram commits both to FRAM.
        #    Cold boot must set PD2 = 1 without any subsequent tune, mode change, or PTT.
        self.assertEqual(self.cat("FA029600000;MD04;CT01;CN00019;", wait_ms=250), "")
        self.assert_cat("CT0;", "CT01;")
        self.assert_cat("CN00;", "CN00019;")
        self._assert_pd2_matches_flag(1)

        self.power_cycle()
        self.assert_cat("MD0;", "MD04;")
        self.assert_cat("CT0;", "CT01;")
        self.assert_cat("CN00;", "CN00019;")
        self._assert_pd2_matches_flag(1)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_PDDR) & FM_MASK, FM_MASK)

        # 2. FM TSQL at 131.8 Hz (index 20 = 0x14 >= 0x14): cold boot must keep PD2 = 0.
        self.assertEqual(self.cat("CT01;CN00020;", wait_ms=250), "")
        self._assert_pd2_matches_flag(0)

        self.power_cycle()
        self.assert_cat("CT0;", "CT01;")
        self.assert_cat("CN00;", "CN00020;")
        self._assert_pd2_matches_flag(0)

        # 3. FM DCS (CT03;): cold boot must set PD2 = 1 immediately.
        self.assertEqual(self.cat("CT03;", wait_ms=160), "")
        self.assertEqual(self.cat("CN01005;", wait_ms=200), "")
        self._assert_pd2_matches_flag(1)

        self.power_cycle()
        self.assert_cat("CT0;", "CT03;")
        self.assert_cat("CN01;", "CN01005;")
        self._assert_pd2_matches_flag(1)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_PDDR) & FM_MASK, FM_MASK)
        self.assert_wdt_healthy()

    def test_multi_knob_scroll_across_127_3_and_131_8_hz_and_dcs_updates_pd2(
        self,
    ) -> None:
        # Configure FM TSQL (CT01;) at 127.3 Hz (index 19 = 0x13 -> PD2 = 1).
        self.assertEqual(self.cat("FA029600000;MD04;CT01;CN00019;", wait_ms=250), "")
        self._assert_pd2_matches_flag(1)
        other_pd_before = self.sim.main_io_shadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xFF)

        # Activate F-LIST TNE (case 0x25) on MULTI without tuning or touching VFO.
        self._arm_fm_flist_item("TONE", TONE_ARMED_MASK)
        self._assert_pd2_matches_flag(1)

        # Turn MULTI +1: 127.3 Hz (0x13) -> 131.8 Hz (0x14) must clear PD2 immediately.
        self.turn_multi(1, step_ms=40, settle_ms=120)
        self.assertEqual(self.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x14)
        self._assert_pd2_matches_flag(0)
        self.assertEqual(
            self.sim.main_io_shadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xFF),
            other_pd_before,
        )

        # Turn MULTI -1: 131.8 Hz (0x14) -> 127.3 Hz (0x13) must set PD2 immediately.
        self.turn_multi(-1, step_ms=40, settle_ms=120)
        self.assertEqual(self.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x13)
        self._assert_pd2_matches_flag(1)
        self.assertEqual(
            self.sim.main_io_shadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xFF),
            other_pd_before,
        )

        # Dismiss TNE focus, switch to FM DCS (CT03;) and exercise MULTI case 0x26.
        self.tap("MULTI", settle_ms=150)
        self.assertEqual(self.cat("CT03;", wait_ms=160), "")
        self.assertEqual(self.cat("CN01005;", wait_ms=200), "")
        self._assert_pd2_matches_flag(1)

        self._arm_fm_flist_item("DCS", DCS_ARMED_MASK)
        self.turn_multi(1, step_ms=40, settle_ms=120)
        self.assertEqual(self.ram(MAIN_DCS_CODE_INDEX, 1)[0], 6)
        self._assert_pd2_matches_flag(1)
        self.assert_wdt_healthy()


class CtcssLpfSyncRecommendedStackAcceptance(
    _CtcssLpfSyncHelpers, RecommendedLayeredStack, RadioTestCase
):
    """Coexistence of ctcss-lpf-sync with the full Recommended stack."""

    extra_patches = ("ctcss-lpf-sync",)

    def test_stacks_cleanly_with_recommended_pack(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("FA029600000;MD04;CT01;CN00019;", wait_ms=250), "")
        self._assert_pd2_matches_flag(1)

        self.power_cycle()
        self._assert_pd2_matches_flag(1)

        self._arm_fm_flist_item("TONE", TONE_ARMED_MASK)
        self.turn_multi(1, step_ms=40, settle_ms=120)
        self.assertEqual(self.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x14)
        self._assert_pd2_matches_flag(0)
        self.turn_multi(-1, step_ms=40, settle_ms=120)
        self.assertEqual(self.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x13)
        self._assert_pd2_matches_flag(1)
        self.assert_wdt_healthy()
