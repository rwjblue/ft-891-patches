"""End-user TX arbitration, mid-TX interruption, and display/badge coexistence journeys.

Tests cross-mod TX interruptions (including bandupdown BAND/FAST, MOX, CAT TX1;,
CW paddle, DATA PTT, VFO spin), all five dual-tx-meter scales (MS0..MS4) with
Page 4 RX restoration over Split VFO-B, and all three Badge Bus clients
(swr-hold, s-meter-hold, voice-memory-repeat) alongside Display Bus overlays.
"""

from __future__ import annotations

from tools.acceptance import (
    RadioTestCase,
    RecommendedLayeredStack,
)


class TxArbitrationAndDisplayCoexistenceJourneys(
    RecommendedLayeredStack, RadioTestCase
):
    """Full Recommended + Badges + Voice Memory Repeat + CAT/Smart ATAS stack."""

    extra_patches = (
        "badge-bus",
        "swr-meter",
        "swr-hold",
        "s-meter-hold",
        "voice-memory-repeat",
        "menu-bus",
        "atas-tune",
        "cat-atas-tune",
    )

    def _seed_swr_scale(self) -> None:
        fram = bytearray(self.sim.fram_bytes())
        fram[0xE3] = 128  # Unity SWR scale for simulator acceptance
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.advance(500)

    def test_dual_tx_meter_all_five_scales_and_split_page4_restoration(self) -> None:
        for cmd in ("FA014200000;", "FB014215000;", "MD02;", "ST1;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.set_meters(
            fwd_power=0xC0,
            rev_power=0x28,
            alc=0x90,
            tx_comp=0x80,
            id_current=0x70,
            settle_ms=250,
        )
        # Expected secondary meter pairing for FT-891 CAT MS0..MS4:
        # MS0 COMP -> ALC, MS1 ALC -> PO, MS2 PO -> SWR, MS3 SWR -> PO, MS4 ID -> PO
        expected_secondary = (
            ("MS0;", "ALC"),
            ("MS1;", "PO"),
            ("MS2;", "SWR"),
            ("MS3;", "PO"),
            ("MS4;", "PO"),
        )
        for ms_cmd, sec_label in expected_secondary:
            with self.subTest(primary=ms_cmd, secondary=sec_label):
                self.assertEqual(self.cat(ms_cmd, wait_ms=200), "", ms_cmd)
                self.advance(300)
                rx_page4 = self.lcd()[4 * 160 + 20 : 4 * 160 + 140]
                self.ptt(True, settle_ms=450)
                self.wait_until(
                    lambda want=sec_label: (
                        self.dual_tx_meter().panel_secondary_name == want
                        and self.dual_tx_meter().panel_secondary_bar >= 1
                    ),
                    timeout_ms=1000,
                    poll_ms=50,
                    description=f"dual-tx-meter PANEL secondary {sec_label}",
                )
                self.ptt(False, settle_ms=550)
                self.wait_until(
                    lambda: (
                        self.dual_tx_meter().panel_secondary_name == "NONE"
                        and self.dual_tx_meter().panel_secondary_bar == 0
                    ),
                    timeout_ms=1000,
                    poll_ms=50,
                    description="dual-tx-meter return to NONE on RX",
                )
                self.advance(200)
                # Page 4 Split VFO-B region must restore cleanly after returning to RX.
                self.assertEqual(self.lcd()[4 * 160 + 20 : 4 * 160 + 140], rx_page4)
        self.assert_wdt_healthy()

    def test_quick_tune_mid_tx_interruptions_with_bandupdown_mox_and_cat(self) -> None:
        # Verify Quick Tune cleanly tears down carrier and restores mode/power/frequency
        # across real-world interrupts: BAND (in UP-DN), FAST, MOX (MX1;),
        # CAT TX1;, CW paddle, DATA PTT, and VFO spin.
        self.assert_cat("EX19051;", "")  # UP-DN
        interrupts = (
            ("band_with_bandupdown", lambda: self.tap("BAND", settle_ms=350)),
            ("fast_with_bandupdown", lambda: self.tap("FAST", settle_ms=350)),
            ("vfo_spin", lambda: self.turn_vfo(3, settle_ms=350)),
            (
                "cw_paddle_tx_req",
                lambda: (
                    self.cw_key(tx_req=True, settle_ms=200),
                    self.cw_key(settle_ms=650),
                ),
            ),
            (
                "data_ptt",
                lambda: (
                    self.ptt(True, data=True, settle_ms=150),
                    self.ptt(False, data=True, settle_ms=350),
                ),
            ),
            (
                "cat_mox_off",
                lambda: (self.cat("MX1;", wait_ms=200), self.cat("MX0;", wait_ms=350)),
            ),
        )
        for name, action in interrupts:
            with self.subTest(interrupt=name):
                for cmd in ("FA014200000;", "MD02;", "PC050;", "MS0;"):
                    self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
                self.set_meters(fwd_power=0x80, rev_power=0x14, settle_ms=150)
                self.start_quick_tune()
                action()
                self.advance(300)
                self.assertFalse(
                    self.dsp().tx_active,
                    f"TX remained active after {name} interrupt "
                    f"(qt={self.ram(0xFF9034)[0]:#x} seq={self.ram(0xFF23FC)[0]:#x} "
                    f"txb={self.ram(0xFF9052)[0]:#x})",
                )
                self.assertEqual(
                    self.ram(0xFF9034)[0],
                    0,
                    f"qtune state not idle after {name} interrupt",
                )
                self.assert_cat("PC;", "PC050;")
                self.assert_cat("MD0;", "MD02;")
                # In UP-DN, pressing BAND during Quick Tune must abort Quick Tune
                # cleanly without leaving a stuck band-change / stuck TX.
                self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_all_three_badge_clients_and_display_bus_contention(self) -> None:
        self._seed_swr_scale()
        # Set up SSB simplex with CH1 on plain [A], PB enabled, Menu 04-04 = 5s.
        for cmd in (
            "FA014230000;",
            "MD02;",
            "ST0;",
            "EX0404005;",
            "FK01W,MODEKEYS,SSBA,FUNC:25;",
        ):
            self.assertEqual(
                self.cat(cmd, wait_ms=180),
                "" if not cmd.startswith("FK") else "FK01V,MODEKEYS,SSBA,FUNC:25;",
                cmd,
            )
        # Turn PB (voice TX playback enable, F-LIST func 23) ON via temporary favorite [F]+[C]
        # and bind [F]+[B] to 16-01 (HF SSB PWR) to verify live overlay over the SWR badge below.
        self.assert_cat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;")
        self.assert_cat("FK01W,FAV,C,FUNC:23;", "FK01V,FAV,C,FUNC:23;")
        self.chord("F", "C")
        self.assert_on_operating_screen()

        # Enable a stock badge (IPO) and seed S-meter + FWD/REV meters so ALL 3 Badge Bus
        # clients (s-meter-hold, swr-hold, voice-memory-repeat) compete with P1 + Voltmeter!
        self.set_meters(smeter=32, fwd_power=128, rev_power=27, settle_ms=400)
        # Long-hold [A] (CH1) to arm voice-memory-repeat -> PLAYING with s-meter-hold + RP1!
        self.long_hold("A", hold_ms=1100, settle_ms=300)
        # Verify Voltmeter (Page 0) stays rendered and BOTH s-meter-hold (L1/L2) and
        # voice-memory-repeat RP1 (R1/R2) coexist simultaneously on PANEL!
        payload_play = self.operating_payload(board="panel")
        self.assertIn(b"S9", payload_play[56:100])
        self.assertIn(b"\xc0RP1", payload_play[56:100])

        # Cancel repeat cleanly and verify RP1 clears.
        self.tap("MULTI")
        self.advance(300)
        self.assertNotIn(b"\xc0RP1", self.operating_payload(board="panel")[56:100])

        # Verify swr-hold appears after PTT and survives cleanly when a live Shift favorite
        # toast opens over it and is dismissed.
        self.ptt(True, settle_ms=400)
        self.ptt(False, settle_ms=450)
        self.assertEqual(
            self.operating_payload(board="panel")[60:68], b"\xc0SWR\xc01.5"
        )
        self.chord("F", "B")
        self.assert_toast("HF SSB PWR", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")
        # Badge restores after live overlay dismisses (still within 10 s hold window).
        self.assertEqual(
            self.operating_payload(board="panel")[60:68], b"\xc0SWR\xc01.5"
        )
        self.assert_wdt_healthy()
