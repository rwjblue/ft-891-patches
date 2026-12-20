"""End-user front-panel control journeys on the latest published distribution stacks.

Exercises multi-turn focus lifecycles, direct overlay transitions, human chord
timing, front-panel Hybrid Soft Keys + Quick Dial, multi-slot Profiles, live
CAT FK rebinding without reboot, and the frozen Per-Mode (modekeys) stack.
"""

from __future__ import annotations

from tools.acceptance import (
    RadioTestCase,
    RecommendedDistStack,
    RecommendedModeKeysStack,
)


def _parse_int_cat(reply: str, prefix: str) -> int:
    if not reply.startswith(prefix) or not reply.endswith(";"):
        raise AssertionError(f"unexpected CAT reply {reply!r} for prefix {prefix!r}")
    return int(reply[len(prefix) : -1])


class RecommendedOperatorControlJourneys(RecommendedDistStack, RadioTestCase):
    """Realistic multi-step operator control flows on the latest Recommended stack."""

    def test_flist_favorite_multi_turn_timeout_and_plain_handback(self) -> None:
        # Operate on 20m CW with plain [A] = SFT (IF shift) focused.
        self.assertEqual(self.cat("FA014060000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD03;", wait_ms=200), "")
        self.assertEqual(self.cat("KS020;", wait_ms=150), "")
        self.assertEqual(self.cat("IS00+0000;", wait_ms=150), "")

        # 0. Bound [F]+[B] (16-01 HF SSB PWR) live overlay: multi-turn + 3-second
        # live_ticks auto-dismiss timeout, guarding plain SFT untouched!
        self.assert_cat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;")
        self.assert_cat("FK01W,MODEKEYS,CWA,FUNC:09;", "FK01V,MODEKEYS,CWA,FUNC:09;")
        self.tap("A")
        self.tap("F")  # dismiss SFT bar if opened while keeping [A]=SFT focused
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("EX1601050;", wait_ms=150), "")
        self.chord("F", "B")
        self.assert_toast("HF SSB PWR", board="panel")
        pwr_vals = self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("EX1601;"), "EX1601"),
            steps=(-1, -1, 1),
            guard=lambda: self.cat("IS0;"),
            toast_substr="HF SSB PWR",
            dismiss="timeout",
        )
        self.assertEqual(pwr_vals, [50, 49, 48, 49])

        # Bind [F]+[A] = SPD (toast F-LIST), [F]+[B] = SPL (toggle), [F]+[C] = DNR (DSP bar)
        # via CAT FK v1, then immediately exercise them from the front panel.
        self.assert_cat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;")
        self.assert_cat("FK01W,FAV,B,FUNC:04;", "FK01V,FAV,B,FUNC:04;")
        self.assert_cat("FK01W,FAV,C,FUNC:15;", "FK01V,FAV,C,FUNC:15;")

        # 1. Recall [F]+[A] (SPD — stock F-LIST toast stays open until MULTI/F),
        # turn MULTI +1,+1,+1,-1, guard IS0; unchanged, dismiss with MULTI, and
        # verify plain MULTI returns cleanly to SFT.
        self.chord("F", "A")
        self.assert_toast("SPEED", board="panel")

        def verify_plain_multi_drives_sft() -> None:
            before_is = self.cat("IS0;")
            self.turn_multi(2, step_ms=50, settle_ms=200)
            after_is = self.cat("IS0;")
            self.assertNotEqual(after_is, before_is, "plain MULTI should resume SFT")
            # Stock long-hold MULTI resets SFT offset back to +0000 (leaving IF shift active).
            self.long_hold("MULTI", hold_ms=1200, settle_ms=260)
            self.assertEqual(self.cat("IS0;"), "IS01+0000;")
            self.tap("F")
            self.assert_on_operating_screen()

        speeds = self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("KS;"), "KS"),
            steps=(1, 1, 1, -1),
            guard=lambda: self.cat("IS0;"),
            toast_substr="SPEED",
            dismiss="multi",
            after_dismiss_check=verify_plain_multi_drives_sft,
        )
        self.assertEqual(speeds, [20, 21, 22, 23, 22])

        # 2. Toggle favorite [F]+[B] (SPL) toggles Split ON and OFF without disturbing plain [A/B/C].
        before_keys = tuple(k.label for k in self.softkeys(board="panel")[:3])
        self.assertEqual(self.cat("ST;"), "ST0;")
        self.chord("F", "B")
        self.assertEqual(self.cat("ST;"), "ST1;")
        self.chord("F", "B")
        self.assertEqual(self.cat("ST;"), "ST0;")
        self.assertEqual(
            tuple(k.label for k in self.softkeys(board="panel")[:3]), before_keys
        )

        # 3. Recall DSP-bar favorite [F]+[C] (DNR, starting OFF so recall toggles DNR ON
        # and opens the DSP bar), turn multiple clicks, dismiss via F, and confirm
        # plain MULTI still adjusts SFT cleanly.
        self.assertEqual(self.cat("NR00;", wait_ms=150), "")
        self.assertEqual(self.cat("RL005;", wait_ms=150), "")
        self.chord("F", "C")
        self.assert_cat("NR0;", "NR01;")
        dnr_vals = self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("RL0;"), "RL0"),
            steps=(1, 1, -1),
            guard=lambda: self.cat("IS0;"),
            dismiss="f",
            after_dismiss_check=lambda: self.assertNotEqual(
                (self.turn_multi(1, settle_ms=200), self.cat("IS0;"))[1],
                "IS01+0000;",
            ),
        )
        self.assertEqual(dnr_vals, [5, 6, 7, 6])
        self.assert_wdt_healthy()

    def test_direct_overlay_transitions_human_chord_timing_and_popup_guards(
        self,
    ) -> None:
        self.assertEqual(self.cat("FA014200000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD02;", wait_ms=200), "")
        self.assertEqual(self.cat("PC050;", wait_ms=150), "")

        # 1. Roll-off chord ([F] released BEFORE [CLAR]) flips P1 <-> P2 cleanly.
        self.chord_rolloff("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
        self.fast_chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assertNotEqual(
            tuple(k.label for k in self.softkeys(board="panel")[:3]),
            ("SPL", "SCP", "MODS"),
        )

        # 2. Fast human chord (< 250 ms before Shift preview renders) still recalls [F]+[B] (16-01).
        self.assert_cat("FK01W,FAV,A,MENU:0401;", "FK01V,FAV,A,MENU:0401;")
        self.assert_cat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;")
        self.fast_chord("F", "B")
        self.assert_toast("HF SSB PWR", board="panel")
        self.turn_multi(-2, step_ms=50, settle_ms=180)
        self.assertLess(_parse_int_cat(self.cat("PC;"), "PC"), 50)

        # 3. Direct overlay transition WITHOUT manual [F] pre-dismiss:
        # While HF SSB PWR live overlay is open, directly press [F]+[A] (KEYER TYPE) or [F]+[CLAR].
        self.chord("F", "A")
        self.assert_on_operating_screen()
        # Either the active overlay dismissed cleanly or switched to KEYER TYPE — never stuck in F-LIST/Menu.
        self.assertFalse(self.in_flist())
        self.assertFalse(self.menu_state().open)
        if self.toast(board="panel") is not None:
            self.tap("F")
        self.assert_on_operating_screen()

        # 4. Popup guard: while MODE SELECT is open, [F]+[CLAR] must NOT flip page to P2.
        self.long_hold("BAND")
        self.assertFalse(self.on_operating_screen())
        self.chord("F", "CLAR")
        if not self.on_operating_screen():
            self.tap("F")
        self.assert_on_operating_screen()
        # Still on Page 1 (not flipped to P2 SPL/SCP/MODS).
        self.assertNotEqual(
            tuple(k.label for k in self.softkeys(board="panel")[:3]),
            ("SPL", "SCP", "MODS"),
        )
        self.assert_wdt_healthy()

    def test_front_panel_hybrid_softkeys_band_hopping_and_quickdial(self) -> None:
        # Start on 40m USB; switch to CW via front-panel MODE SELECT (hold BAND) and bind CW P1 [C] via F-LIST.
        self.assertEqual(self.cat("FA007074000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD02;", wait_ms=200), "")

        # Verify P2 stays universal across mode-select and [A/B] VFO swap.
        self.assertEqual(self.cat("FB014060000;", wait_ms=150), "")
        # Put VFO-B on CW via SV; MD03; SV;
        self.assertEqual(self.cat("SV;", wait_ms=200), "")
        self.assertEqual(self.cat("MD03;", wait_ms=200), "")
        self.assertEqual(self.cat("SV;", wait_ms=200), "")
        self.assert_cat("MD0;", "MD02;")

        # Bind distinct P1 [A] keys for SSB (MON=3) and CW (SPD=30) so mode switches are unmistakable.
        self.assert_cat("FK01W,MODEKEYS,SSBA,FUNC:03;", "FK01V,MODEKEYS,SSBA,FUNC:03;")
        self.assert_cat("FK01W,MODEKEYS,CWA,FUNC:30;", "FK01V,MODEKEYS,CWA,FUNC:30;")
        self.assert_softkey(0, "MON", board="panel")

        # Front-panel [A/B] swap from 40m USB -> 20m CW updates BOTH P1 bank AND Shift MULTI TOOL:PWR preview.
        self.tap("AB")
        self.assert_cat("MD0;", "MD03;")
        self.assert_softkey(0, "SPD", board="panel")
        with self.hold("F"):
            self.assert_sub_line("MLT:HF PWR", board="panel")

        # Flip to P2, swap back to 40m USB via [A/B] -> P2 stays active; flip back to P1 -> loads SSB bank!
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
        self.tap("AB")
        self.assert_cat("MD0;", "MD02;")
        self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
        self.chord("F", "CLAR")
        self.assert_softkey(0, "MON", board="panel")
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # Exercise Quick Dial, interrupt with Shift MULTI (TOOL:PWR), and verify clean recovery.
        self.assertEqual(self.cat("FA014200000;", wait_ms=150), "")
        self.assertEqual(self.cat("PC050;", wait_ms=150), "")
        self.tap("MULTI")  # enable Quick Dial
        self.turn_multi(1, step_ms=50, settle_ms=200)
        freq_after_qd = _parse_int_cat(self.cat("FA;"), "FA")
        self.assertEqual(
            freq_after_qd,
            14210000,
            "default Menu 14-01 value (10 kHz) step on Quick Dial",
        )
        if "smart-quick-dial" in self.resolved_patches:
            # Smart Quick Dial adds AUTO (EX14016; = 1 kHz on SSB) and stays sticky across Main VFO fine-tuning.
            self.assertEqual(self.cat("EX14016;", wait_ms=150), "")
            self.turn_vfo(1, step_ms=50, settle_ms=200)
            freq_after_vfo = _parse_int_cat(self.cat("FA;"), "FA")
            self.assertNotEqual(freq_after_vfo, freq_after_qd)
            self.turn_multi(1, step_ms=50, settle_ms=200)
            freq_after_qd = _parse_int_cat(self.cat("FA;"), "FA")
            self.assertEqual(
                freq_after_qd,
                ((freq_after_vfo // 1000) + 1) * 1000,
                "smart-quick-dial AUTO 1 kHz SSB step stays sticky and snaps to 1 kHz grid after Main VFO fine-tuning",
            )
        # Shift MULTI while Quick Dial is active must adjust TX power (not frequency),
        # and releasing [F] immediately dismisses the Shift MULTI toast.
        with self.hold("F"):
            self.turn_multi(-2, step_ms=50, settle_ms=180)
        self.assertLess(_parse_int_cat(self.cat("PC;"), "PC"), 50)
        self.assertEqual(_parse_int_cat(self.cat("FA;"), "FA"), freq_after_qd)
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")
        self.assert_wdt_healthy()

    def test_multi_slot_profiles_and_live_cat_fk_without_reboot(self) -> None:
        # Leave VFO-B on 6m FM and custom favorite [F]+[A]=SPD to verify profiles never clobber them.
        self.assertEqual(self.cat("FB050125000;", wait_ms=150), "")
        self.assert_cat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;")

        # Save P1: 20m USB 45W
        for cmd in ("FA014230000;", "MD02;", "PC045;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.open_profiles()
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        self.assert_on_operating_screen()

        # Save P2: 40m CW 25W 24wpm
        for cmd in ("FA007030000;", "MD03;", "PC025;", "KS024;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.open_profiles()
        self.turn_multi(1)
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P2:CW", board="panel")
        self.assert_on_operating_screen()

        # Save P3: 20m DATA-U 30W (3000 Hz wide via data-wide-default)
        # Note: open_profiles() remembers last cursor (slot 1 = P2), so +1 moves to P3.
        for cmd in ("FA014074000;", "MD0C;", "PC030;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.open_profiles()
        self.turn_multi(1)
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P3:FT8", board="panel")
        self.assert_on_operating_screen()

        # Power-cycle and recall P2 (CW), then P1 (SSB): verify mode, power, CW speed,
        # TOOL:PWR preview, untouched VFO-B, and untouched custom favorite [F]+[A]=SPD.
        self.power_cycle()
        self.open_profiles()
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_sub_line("LOADED P2:CW", board="panel")
        self.assert_cat("MD0;", "MD03;")
        self.assert_cat("PC;", "PC025;")
        self.assert_cat("KS;", "KS024;")
        self.assert_cat("FB;", "FB050125000;")
        # Wait for the 2-second LOADED P2:CW confirmation banner to expire before previewing MLT:.
        self.advance(2500)
        with self.hold("F"):
            self.assert_sub_line("MLT:HF PWR", board="panel")

        self.open_profiles()
        self.turn_multi(-1)
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")
        self.assert_cat("MD0;", "MD02;")
        self.assert_cat("PC;", "PC045;")
        self.advance(2500)
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # Live CAT FK01W without reboot: write FAV,B=TOOL:PWR, MODEKEYS,SSBC=MENU:1601,
        # PAGES,P2A=FUNC:30, MULTI,SHIFT=FUNC:03 (MON), then immediately press/turn them!
        self.assert_cat("FK01W,FAV,B,TOOL:PWR;", "FK01V,FAV,B,TOOL:PWR;")
        self.assert_cat(
            "FK01W,MODEKEYS,SSBC,MENU:1601;", "FK01V,MODEKEYS,SSBC,MENU:1601;"
        )
        self.assert_cat("FK01W,PAGES,P2A,FUNC:30;", "FK01V,PAGES,P2A,FUNC:30;")
        self.assert_cat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;")

        # Immediately tap plain [C] (newly written MENU:1601) -> live HF SSB PWR overlay.
        self.tap("C")
        self.assert_toast("HF SSB PWR", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        # Enable Monitor (ML0001; ML1050;) and immediately use Shift MULTI (newly written
        # via CAT FK01W WITHOUT reboot) across multiple turns!
        self.assertEqual(self.cat("ML0001;", wait_ms=150), "")
        self.assertEqual(self.cat("ML1050;", wait_ms=150), "")
        self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("ML1;"), "ML1"),
            steps=(1, 1, -1),
            toast_substr="MONI",
            hold_modifier="F",
            dismiss="release",
        )
        self.assert_wdt_healthy()


class RecommendedModeKeysJourneys(RecommendedModeKeysStack, RadioTestCase):
    """End-user front-panel workflow on the latest Recommended (Per-Mode) stack."""

    def test_modekeys_panel_workflow_persistence_and_live_cat_fk(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("VS;", self.vs_reply)

        # Assign a custom SSB soft key [A] = MON (3) via CAT FK01W, immediately verify live label,
        # and verify modekeys 1.1 persists an in-mode edit across power-cycle WITHOUT mode change!
        self.assertEqual(self.cat("FA014200000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD02;", wait_ms=200), "")
        self.assert_cat("FK01W,MODEKEYS,SSBA,FUNC:03;", "FK01V,MODEKEYS,SSBA,FUNC:03;")
        self.assert_cat("FK01W,MODEKEYS,CWA,FUNC:30;", "FK01V,MODEKEYS,CWA,FUNC:30;")
        self.assert_softkey(0, "MON", board="panel")

        # Power-cycle without switching modes -> SSB [A] stays MON (modekeys 1.1 fix).
        self.power_cycle()
        self.assert_softkey(0, "MON", board="panel")

        # Switch to CW via CAT/VFO swap and verify CW bank loads SPD + Shift MULTI TOOL:PWR works across multi-turn.
        self.assertEqual(self.cat("MD03;", wait_ms=200), "")
        self.assertEqual(self.cat("PC050;", wait_ms=150), "")
        self.assert_softkey(0, "SPD", board="panel")
        with self.hold("F"):
            self.assert_sub_line("MLT:HF PWR", board="panel")
        self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("PC;"), "PC"),
            steps=(-1, -1, 1),
            toast_substr="AUTO:HF OTHER",
            hold_modifier="F",
            dismiss="release",
        )

        # Favorite [F]+[A] = SPD multi-turn on modekeys stack while plain [A] is NOT SPD (switch back to SSB).
        self.assertEqual(self.cat("MD02;", wait_ms=200), "")
        self.assertEqual(self.cat("KS020;", wait_ms=150), "")
        self.assert_cat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;")
        self.chord("F", "A")
        self.assert_multi_focus_lifecycle(
            read_target=lambda: _parse_int_cat(self.cat("KS;"), "KS"),
            steps=(1, 1, -1),
            toast_substr="SPEED",
            dismiss="multi",
        )
        self.assert_wdt_healthy()
