"""End-user POTA portable hopping and WSJT-X/Hamlib digital CAT journeys.

Exercises band/VFO/Split/Memory transitions with band-filters, data-wide-default,
mode-select, softkey-pages, bandupdown, and dynamic-power, plus continuous
WSJT-X/Hamlib CAT polling (IF;, FA;, MD0;, PC;, SM0;, RM1..RM6;, AC;) during
DATA PTT, CAT TX1;, and Quick Tune.
"""

from __future__ import annotations

from tools.acceptance import (
    RadioTestCase,
    RecommendedDistStack,
    RecommendedLayeredStack,
)


def _parse_int_cat(reply: str, prefix: str) -> int:
    if not reply.startswith(prefix) or not reply.endswith(";"):
        raise AssertionError(f"unexpected CAT reply {reply!r} for prefix {prefix!r}")
    return int(reply[len(prefix) : -1])


class PotaAndDigitalJourneys(RecommendedDistStack, RadioTestCase):
    """POTA band/VFO/Split/Memory hopping on the latest Recommended stack."""

    def test_pota_band_vfo_split_and_memory_hopping(self) -> None:
        # 1. Start on 40m (BS03) CW, set narrow filter / DNR / IF shift; hop to
        # 20m (BS05) USB, configure distinct USB filter/DNR, return to 40m (BS03) CW.
        for cmd in ("BS03;", "FA007035000;", "MD03;", "NR01;", "RL004;", "IS01+0100;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)

        # Hop to 20m USB via CAT BS05 (20m) and verify per-band isolation + distinct USB settings.
        for cmd in ("BS05;", "MD02;", "NR00;", "IS01-0200;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.assert_cat("NR0;", "NR00;")
        self.assert_cat("IS0;", "IS01-0200;")

        # Hop back to 40m via BS03 -> 40m CW DNR + IF shift preserved!
        self.assertEqual(self.cat("BS03;", wait_ms=200), "")
        self.assert_cat("MD0;", "MD03;")
        self.assert_cat("NR0;", "NR01;")
        self.assert_cat("IS0;", "IS01+0100;")

        # 2. Select UP-DN for front-panel stepping ([BAND] up / [FAST]+[BAND] down).
        self.assert_cat("EX19051;", "")
        before_fa = self.cat("FA;")
        self.tap("BAND")
        after_up = self.cat("FA;")
        self.assertNotEqual(after_up, before_fa)
        self.chord("FAST", "BAND")
        self.assertEqual(self.cat("FA;"), before_fa)
        self.assert_cat("NR0;", "NR01;")

        # 3. Exercise A=B (AB;) and [A/B] swap, then cross-band/cross-mode Split
        # (40m CW RX on VFO-A, 6m USB TX on VFO-B): Shift MULTI TOOL:PWR must target
        # 50M SSB PWR (16-04), NOT HF CW PWR (16-03)!
        self.assertEqual(self.cat("AB;", wait_ms=150), "")
        self.assert_cat("FB;", before_fa.replace("FA", "FB", 1))
        # Set VFO-B to 6m USB via SV; FA050125000; MD02; SV;
        for cmd in ("SV;", "FA050125000;", "MD02;", "PC050;", "SV;"):
            self.assertEqual(self.cat(cmd, wait_ms=180), "", cmd)
        self.assertEqual(self.cat("ST1;", wait_ms=150), "")
        self.assert_cat("ST;", "ST1;")
        with self.hold("F"):
            self.assert_sub_line("MLT:50M SSB PWR", board="panel")
        before_50m_ssb = _parse_int_cat(self.cat("EX1604;"), "EX1604")
        before_hf_cw = _parse_int_cat(self.cat("EX1603;"), "EX1603")
        self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("EX1604;"), "EX1604"),
            steps=(-1, -1, 1),
            guard=lambda: _parse_int_cat(self.cat("EX1603;"), "EX1603"),
            toast_substr="AUTO:50M SSB",
            hold_modifier="F",
            dismiss="f",
        )
        self.assertEqual(
            _parse_int_cat(self.cat("EX1604;"), "EX1604"), before_50m_ssb - 1
        )
        self.assertEqual(_parse_int_cat(self.cat("EX1603;"), "EX1603"), before_hf_cw)
        self.assertEqual(self.cat("ST0;", wait_ms=150), "")

        # 4. DATA-U 3000 Hz wide default + NAR toggle + persistence across band hop & power cycle.
        for cmd in ("FA014074000;", "MD0C;"):
            self.assertEqual(self.cat(cmd, wait_ms=180), "", cmd)
        self.assert_cat("SH0;", "SH0017;")
        self.assertEqual(self.cat("NA01;", wait_ms=150), "")
        self.assert_cat("NA0;", "NA01;")
        self.assertEqual(self.cat("NA00;", wait_ms=150), "")
        self.assert_cat("SH0;", "SH0017;")

        # 5. Memory channel recall (V/M) and QMB toggle return cleanly to VFO without clobbering
        # filters or soft keys.
        self.tap("QMB")
        self.advance(250)
        self.tap("VM")
        self.advance(250)
        self.tap("VM")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD0C;")
        self.assert_cat("SH0;", "SH0017;")
        self.assert_wdt_healthy()


class DigitalCatPollingJourneys(RecommendedLayeredStack, RadioTestCase):
    """WSJT-X/Hamlib CAT polling loop on Recommended + Badges + CAT ATAS stack."""

    extra_patches = (
        "badge-bus",
        "swr-meter",
        "menu-bus",
        "swr-hold",
        "s-meter-hold",
        "cat-atas-tune",
    )

    def _poll_hamlib_cycle(self) -> dict[str, str]:
        replies: dict[str, str] = {}
        for cmd in ("IF;", "FA;", "MD0;", "PC;", "SM0;", "RM1;", "RM5;", "RM6;", "AC;"):
            reply = self.cat(cmd, wait_ms=120)
            self.assertTrue(
                reply.startswith(cmd[:-1]) and reply.endswith(";"),
                f"CAT poll {cmd!r} returned {reply!r}",
            )
            replies[cmd] = reply
        return replies

    def test_wsjtx_hamlib_cat_polling_during_data_ptt_and_qtune(self) -> None:
        fram = bytearray(self.sim.fram_bytes())
        fram[0xE3] = 128  # Unity SWR scale so swr-hold is live
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.advance(500)

        for cmd in ("FA014074000;", "MD0C;", "PC035;"):
            self.assertEqual(self.cat(cmd, wait_ms=180), "", cmd)
        self.assert_cat("SH0;", "SH0017;")

        # 1. RX polling loop: RM1..RM6 queries must NEVER trigger a false swr-hold badge on RX!
        self.set_meters(smeter=40, fwd_power=0, rev_power=0, settle_ms=250)
        rx_poll = self._poll_hamlib_cycle()
        # DATA-U applies the stock 700 Hz display offset in IF; (14.074.700).
        self.assertIn("014074", rx_poll["IF;"])
        # Distribution 10+ includes momentary band-badge (~2 s on 40m->20m);
        # confirm swr-hold never false-triggers and the badge slots clear cleanly.
        self.assertNotIn(b"SWR", self.operating_payload(board="panel")[60:68])
        self.wait_until(
            lambda: self.operating_payload(board="panel")[60:68] == bytes(8),
            timeout_ms=2500,
            description="momentary band badge to clear",
        )
        self._poll_hamlib_cycle()
        self.assertEqual(self.operating_payload(board="panel")[60:68], bytes(8))

        # 2. Key DATA PTT while polling IF;, RM1;, RM6;, AC; continuously.
        self.set_meters(smeter=40, fwd_power=128, rev_power=27, settle_ms=250)
        self.ptt(True, data=True, settle_ms=350)
        self.assertTrue(self.dsp().tx_active)
        tx_poll = self._poll_hamlib_cycle()
        self.assertTrue(tx_poll["IF;"].startswith("IF"))
        self.assert_dual_tx_meter("SWR", min_bar=1)
        self.ptt(False, data=True, settle_ms=450)
        self.assertFalse(self.dsp().tx_active)
        # swr-hold badge appeared from real TX, and post-TX CAT polling remains clean.
        self.assertEqual(
            self.operating_payload(board="panel")[60:68], b"\xc0SWR\xc01.5"
        )
        self._poll_hamlib_cycle()

        # 3. CAT TX1; / TX0; cycle (used by WSJT-X when CAT PTT is selected).
        self.assertEqual(self.cat("TX1;", wait_ms=300), "")
        self.assertTrue(self.dsp().tx_active)
        self._poll_hamlib_cycle()
        self.assertEqual(self.cat("TX0;", wait_ms=350), "")
        self.assertFalse(self.dsp().tx_active)

        # 4. Poll IF;/RM6;/AC; during Quick Tune and verify clean restore after abort.
        self.set_cat_paced("FA014200000;", "MD02;", "PC050;", "MS0;")
        self.start_quick_tune()
        qt_poll = self._poll_hamlib_cycle()
        self.assertTrue(qt_poll["RM6;"].startswith("RM6"))
        self.tap("CLAR", settle_ms=350)
        self.assertFalse(self.dsp().tx_active)
        self.assert_cat("PC;", "PC050;")
        self.assert_cat("MD0;", "MD02;")
        self.assert_wdt_healthy()

    def set_cat_paced(self, *commands: str) -> None:
        for cmd in commands:
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
