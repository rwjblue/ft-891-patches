"""Send-side CW prototype: real MAIN keying and stock PANEL in RadioSim."""

import tempfile
from pathlib import Path

from tools.acceptance import RadioTestCase, _apply_region_checked
from tools.acceptance_contracts import ContractException, ContractOverlaySpec
from tools.patchbuild import ROOT, binutils_dir, link_target, read_spec

FIXTURE = ROOT / "tests/acceptance/cw-decode/fixture.toml"
STATE = 0xFF955C
CONFIG = 0x5B74
KEY = 0xFF2020
TX_SEQ = 0xFF23FC
CALL = "-.-. --.-/-. .---- .-. .-- .---"


class SendFixture(RadioTestCase):
    patches = ("key-bus", "lifecycle-bus", "function-pages", "menu-bus", "display-bus")
    contract_overlays = (
        ContractOverlaySpec(
            name="cw-decode:probe",
            code_ranges=((0x52800, 0x52CB8),),
            ram_ranges=((STATE, STATE + 28),),
            fram_ranges=((CONFIG, CONFIG + 2),),
            lifecycle_slot=4,
            lifecycle_entry=0x52800,
            exceptions=(
                ContractException(
                    id="cw_decode.load_setting",
                    actor="cw-decode:probe",
                    entry_or_phase="INIT",
                    access_kind="call",
                    lo=0x00379C,
                    hi=0x00379E,
                    rationale="Restore the two-byte setting once via stock fram_read_block.",
                    test_ref="SendDecode.test_menu_and_restart",
                ),
            ),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches)
        spec = read_spec(FIXTURE)
        target = spec.targets["main"]
        image, written = bytearray(main), bytearray(len(main))
        with tempfile.TemporaryDirectory() as tmp:
            regions = link_target(
                target, spec.root, binutils_dir(), None, Path(tmp) / "cw"
            )
        for region in [*regions, *target.edits]:
            _apply_region_checked(
                image, written, region, board="main", owner=spec.root.name
            )
        return bytes(image), panel

    def setup_cw(self, *, paddle=False, wpm=20, reverse=False, bkin=False):
        mode = 7 if reverse else 3
        self.cat(f"FA014060000;MD0{mode};", wait_ms=200)
        self.cat(f"BI{int(bkin)};KR{int(paddle)};KS{wpm:03};", wait_ms=180)
        self.assertEqual(self.cat("BI;"), f"BI{int(bkin)};")
        self.assertEqual(self.cat("KR;"), f"KR{int(paddle)};")
        self.assertEqual(self.cat("EX19101;"), "")
        self.assertEqual(self.cat("EX1910;"), "EX19101;")

    def send(self, codes, *, dit=60, paddle=False, jitter=()):
        # Drive IO_PORT2, not keyer RAM. Straight key uses only the tip;
        # a paddle tap is short regardless of which element we request.
        n = 0
        for symbol in codes:
            if symbol == " ":
                self.sim.step_ms(2 * dit)
                continue
            if symbol == "/":
                self.sim.step_ms(6 * dit)
                continue
            mark = dit if symbol == "." else 3 * dit
            delta = jitter[n % len(jitter)] if jitter else 0
            n += 1
            hold = min(20, dit) if paddle else mark + delta
            self.cw_key(
                dot=not paddle or symbol == ".",
                dash=paddle and symbol == "-",
                settle_ms=hold,
            )
            self.cw_key(settle_ms=mark + dit - hold)
        self.sim.step_ms(2 * dit + 140)

    def assert_sent(self, text):
        self.assertEqual(
            self.sub_line(board="panel"), text.rjust(15), self.ram(STATE, 28)
        )
        # The outgoing staging area is transient. Inspect the last completed
        # MAIN 0x20 frame, as well as the stock PANEL's operating buffer.
        self.assertEqual(self.ram(0xFF2A25 + 41, 15), text.rjust(15).encode())


class SendDecode(SendFixture):
    def test_menu_and_restart(self):
        self.assert_cat("EX1910;", "EX19100;")
        self.assert_cat("EX19104;", "?;")
        fram = bytearray(self.sim.fram_bytes())
        fram[0x156:0x158] = bytes([0x9E, 3])  # last stock menu, bottom row
        fram[CONFIG : CONFIG + 2] = bytes([0xD3, 4])  # invalid option
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_cat("EX1910;", "EX19100;")
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("18-03", editing=False)
        self.turn_multi(1)
        self.assert_in_menu(159, editing=False)
        row = 0xFF2A8C + 50 * self.ram(0xFF8CD7)[0]
        self.assertEqual(self.panel_ram(row, 30), b"19-10MODS      CW DECODE      ")
        self.assertEqual(self.panel_ram(row + 35, 10), b"OFF       ")
        self.tap("MULTI")
        for label in (b"SEND", b"RECEIVE", b"BOTH"):
            self.turn_multi(1)
            self.assertEqual(self.panel_ram(row + 35, 10), label.ljust(10))
        self.tap("CLAR")
        self.assertEqual(self.panel_ram(row + 35, 10), b"OFF       ")
        self.turn_multi(1)
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_fram(CONFIG, bytes([0xD3, 1]))
        self.power_cycle()
        self.assert_cat("EX1910;", "EX19101;")
        self.cat("MD03;BI0;KR0;", wait_ms=200)
        self.send(".-")
        self.assert_sent("A")
        self.assert_wdt_healthy()

    def test_receive_preference_is_saved_but_does_not_enable_sending(self):
        self.setup_cw()
        self.send(".")
        self.assert_sent("E")
        self.assert_cat("EX19102;", "")
        self.assert_cat("EX1910;", "EX19102;")
        self.assert_sub_line("RX UNAVAILABLE", board="panel")
        self.advance(1600)
        self.send(".-")
        self.assert_sub_line(None, board="panel")
        self.highlight_mod(b"CWDEC")
        self.tap("MULTI")
        self.assert_cat("EX1910;", "EX19103;")
        self.assert_sub_line("BOTH: SEND ONLY", board="panel")
        self.send(".-")
        self.assert_sent("A")
        self.power_cycle()
        self.assert_cat("EX1910;", "EX19103;")
        self.highlight_mod(b"CWDEC")
        self.tap("MULTI")
        self.assert_cat("EX1910;", "EX19102;")
        self.assert_sub_line("RX UNAVAILABLE", board="panel")
        self.assert_wdt_healthy()

    def test_off_mode_exit_spot_and_idle(self):
        self.cat("MD03;BI0;KR0;", wait_ms=200)
        self.send(".-")
        self.assert_sub_line(None, board="panel")
        self.assert_cat("EX19101;", "")
        self.cat("CS1;", wait_ms=400)
        self.assert_cat("CS;", "CS1;")
        self.cat("CS0;", wait_ms=400)
        self.assert_sub_line(None, board="panel")
        self.send(".-")
        self.assert_sent("A")
        self.cat("MD02;", wait_ms=300)
        self.assert_sub_line(None, board="panel")
        self.cat("MD03;", wait_ms=300)
        self.assert_sub_line(None, board="panel")
        self.send(".")
        self.assert_sent("E")
        self.advance(8100)
        self.assert_sub_line(None, board="panel")
        self.send("-")
        self.assert_sent("T")
        self.assert_cat("EX19100;", "")
        self.advance(200)
        self.assert_sub_line(None, board="panel")

    def test_straight_key_tracks_hand_speed_not_ks(self):
        for wpm, ks in ((12, 45), (16, 10), (20, 35), (25, 8), (28, 15)):
            with self.subTest(wpm=wpm, ks=ks):
                self.setup_cw(wpm=ks, reverse=wpm == 16)
                saved = self.sim.fram_bytes()
                self.send(CALL, dit=1200 // wpm, jitter=(3, -6, 7, -4, 2, -2))
                self.assert_sent("CQ N1RWJ")
                self.assertEqual(self.sim.fram_bytes(), saved)
                self.assert_wdt_healthy()

    def test_straight_key_change_of_pace_with_break_in(self):
        self.setup_cw(bkin=True, wpm=45)
        # Hand-sent SOS: shorten both marks and spaces, without touching KS.
        for held, rest in (
            (88, 79),
            (85, 90),
            (81, 240),
            (223, 72),
            (214, 64),
            (205, 196),
            (65, 59),
            (62, 55),
            (57, 360),
        ):
            self.cw_key(dot=True, settle_ms=held)
            self.assertTrue(self.dsp().tx_active)
            self.cw_key(settle_ms=rest)
        self.assert_sent("SOS")
        self.advance(1300)
        self.assertFalse(self.dsp().tx_active)

    def test_memory_playback_is_not_live_sending(self):
        self.setup_cw(paddle=True)
        self.assert_cat("EX04070;", "")
        self.assert_cat("KM1CQ};", "")
        self.assert_cat("KY6;", "")
        self.wait_until(lambda: self.sim.status().sidetone_hz > 0)
        self.assertTrue(self.ram(0xFF202E)[0] & 0x40)
        self.advance(2200)
        self.assert_sub_line(None, board="panel")
        self.send(".-", paddle=True)
        self.assert_sent("A")

    def test_keyer_type_off_contact_bounce_and_invalid_code(self):
        self.setup_cw(paddle=True, wpm=50)
        self.assert_cat("EX04010;", "")
        self.assert_cat("EX0401;", "EX04010;")
        # One straight-key dah with a 3 ms dropout. Not two dits.
        self.cw_key(dot=True, settle_ms=87)
        self.cw_key(settle_ms=3)
        self.cw_key(dot=True, settle_ms=90)
        self.cw_key(settle_ms=240)
        self.assert_sent("T")
        self.send("....... .")
        self.assert_sent("T?E")

    def test_paddles_generate_timed_elements_and_spaces(self):
        for speed in (15, 20, 25):
            with self.subTest(speed=speed):
                self.setup_cw(paddle=True, wpm=speed, reverse=speed == 25)
                self.send(CALL, dit=1200 // speed, paddle=True)
                self.assert_sent("CQ N1RWJ")
        self.assert_wdt_healthy()

    def test_paddle_repeat_and_break_in(self):
        self.setup_cw(paddle=True, bkin=True)
        self.cw_key(dot=True, settle_ms=280)  # three dits, one press
        self.assertTrue(self.dsp().tx_active)
        self.cw_key(settle_ms=320)
        self.assert_sent("S")
        self.advance(1300)
        self.assertFalse(self.dsp().tx_active)
        self.assert_sent("S")

    def test_practice_stays_in_receive_with_sidetone(self):
        for paddle in (False, True):
            with self.subTest(paddle=paddle):
                self.setup_cw(paddle=paddle)
                down = 0
                heard = False
                for ms in range(500):
                    if ms == 0:
                        self.cw_key(dot=not paddle, dash=paddle, settle_ms=0)
                    if ms == (12 if paddle else 170):
                        self.cw_key(settle_ms=0)
                    self.advance(1)
                    down += self.ram(KEY)[0] & 1
                    heard |= self.sim.status().sidetone_hz > 0
                    self.assertEqual(self.ram(TX_SEQ)[0], 0)
                    self.assertFalse(self.dsp().tx_active)
                    self.assertEqual(self.sim.main_io_shadow(0xFFFBA4) & 4, 0)
                self.assertAlmostEqual(down, 180 if paddle else 170, delta=2)
                self.assertTrue(heard)
                self.assert_sent("T")

    def test_scroll_and_punctuation(self):
        self.setup_cw(paddle=True, wpm=40)
        self.send(CALL + "/" + CALL + " -..-. ..--..", dit=30, paddle=True)
        self.assert_sent("1RWJ CQ N1RWJ/?")


class StackedSendDecode(SendFixture):
    patches = (
        *SendFixture.patches,
        "softkey-pages",
        "menu-favorites",
        "shift-multi",
        "tx-bus",
        "quick-tune",
        "badge-bus",
        "band-badge",
        "swr-meter",
        "swr-tone",
        "dynamic-power",
        "data-wide-default",
    )

    def test_grid_toggle_and_shift_preview(self):
        self.cat("MD03;KR0;BI0;", wait_ms=200)
        self.highlight_mod(b"CWDEC")
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("EX1910;", "EX19101;")
        self.assert_sub_line("CW DECODE SEND", board="panel")
        self.advance(1600)
        self.send(".-")
        self.assert_sent("A")
        with self.hold("F"):
            self.assert_sub_line("MLT:", contains=True, board="panel")
        self.assert_sent("A")
        self.highlight_mod(b"CWDEC")
        self.tap("MULTI")
        self.assert_cat("EX1910;", "EX19100;")
        self.assert_sub_line("CW DECODE OFF", board="panel")
        self.advance(1600)
        self.assert_sub_line(None, board="panel")
        self.assert_wdt_healthy()
