"""Real-firmware dual-MCU acceptance tests for patches/cat-atas-tune."""

from __future__ import annotations

import shutil
import subprocess
import unittest

from tools.acceptance import RadioTestCase
from tools.cat_pty import POSIX_ONLY, CatPty

ATAS_FLAGS = 0xFF2054  # bit 7 queued start, bit 5 busy
ATAS_SEQ = 0xFF8B7F
ATAS_DELAY = 0xFF8B86
ATAS_TARGET_HZ = 0xFF8B82
ATAS_PERSISTED = 0xFF8CFD  # bit 6 tuned-valid
ATAS_LAST_HZ = 0xFF8CFE
ATAS_MOTOR_DAC = 0xFF245F
TX_RX_SEQ = 0xFF23FC
BEEP_SEQ = 0xFF2464  # beep_seq_table_ptr, beep_next_tone_ptr
BEEP_FLAGS = 0xFF2043
AT_TARGET_IDX = 0xFF9038  # atas-tune preset index
FRAM_ATAS_FLAGS = 0x17D
FRAM_ATAS_FREQ = 0x17E
TUNE_LIMIT_MS = 90000

# The same requests, in order, for every tuner selection.
SEQUENCE = (
    "AC;",
    "AC001;",
    "AC;",
    "AC021;",
    "AC;",
    "AC020;",
    "AC;",
    "AC023;",
    "AC;",
    "AC0234;",
    "AC012;",
    "AC;",
    "AC000;",
    "AC;",
)

# Stock MAIN 01-10 replies ("" = accepted without a reply). P1/P2 are ignored,
# so with a detected FC-50, AC021/AC020/AC012 act as on/off/tune.
STOCK_REJECTS = tuple("AC000;" if cmd == "AC;" else "?;" for cmd in SEQUENCE)
STOCK_REPLIES = {
    "off": STOCK_REJECTS,
    "external, no tuner": STOCK_REJECTS,
    "external, FC-50": (
        "AC000;",
        "",
        "AC001;",
        "",
        "AC001;",
        "",
        "AC000;",
        "?;",
        "AC000;",
        "?;",
        "",
        "AC002;",
        "",
        "AC000;",
    ),
    "lamp": STOCK_REJECTS,
}


class _AtasHelpers:
    """Shared setup and probes. Mixed into RadioTestCase subclasses."""

    def _u8(self, addr: int) -> int:
        return self.sim.read_main_ram_bytes(addr, 1)[0]

    def _u32(self, addr: int) -> int:
        return int.from_bytes(self.sim.read_main_ram_bytes(addr, 4), "big")

    def _select(self, case: str) -> None:
        selection = {"off": 0, "lamp": 3, "atas": 2}.get(case, 1)
        self.cat(f"EX1615{selection};", wait_ms=150)
        if case == "external, FC-50":
            # The radio detects an FC-50 only at power-on.
            self.set_fc50(attached=True)
            self.power_cycle()
            self.advance(400)

    def _ready(self, frequency: str = "FA014200000;") -> None:
        self._select("atas")
        # 100 ms CAT TOT avoids RadioSim's 11.5 ms SCI5 0x20 TX starving SCI4 RX
        # past the stock 10 ms default when a CAT read straddles a panel refresh.
        self.cat("EX05071;", wait_ms=150)
        self.sim.set_atas(attached=True, pos_um=250000, min_swr10=12, coast_ms=45)
        self.cat(frequency, wait_ms=150)
        self.assertEqual(self._u8(ATAS_SEQ), 0)
        self.assertFalse(self._u8(ATAS_FLAGS) & 0xA0)

    def _bind_tnr_to_a(self) -> None:
        # F-LIST slot 0 is TNR; a long hold on A assigns it to soft key A.
        self.tap("F")
        self.assert_in_flist()
        self.long_hold("A")
        self.assert_on_operating_screen()
        self.assert_softkey(0, "TNR")

    def _assert_started(self) -> None:
        self.assertTrue(self._u8(ATAS_FLAGS) & 0xA0, "no ATAS start queued")
        self.wait_until(lambda: self._u8(ATAS_SEQ) == 1, timeout_ms=200, poll_ms=10)
        self.assertTrue(self._u8(ATAS_FLAGS) & 0x20)
        self.assert_cat("AC;", "AC002;")

    def _idle(self) -> bool:
        return self._u8(ATAS_SEQ) == 0 and not self._u8(ATAS_FLAGS) & 0xA0

    def _wait_idle(self, timeout_ms: int) -> None:
        self.wait_until(
            self._idle, timeout_ms=timeout_ms, description="ATAS sequencer idle"
        )

    def _wait_transmitting(self) -> None:
        self.wait_until(
            lambda: self._u8(TX_RX_SEQ) == 3 and self._u8(ATAS_SEQ) >= 4,
            timeout_ms=70000,
            description="ATAS tune transmitting",
        )
        self.assertTrue(self.dsp().tx_active)

    def _assert_carrier_drops(self, *, within_ms: int = 30) -> None:
        self.wait_until(
            lambda: not self.dsp().tx_active and self._u8(TX_RX_SEQ) == 0,
            timeout_ms=within_ms,
            poll_ms=5,
            description="carrier off",
        )

    def _beep_state(self) -> bytes:
        return self.ram(BEEP_SEQ, 8) + self.ram(BEEP_FLAGS, 1)

    def _beeps(self, action: object, window_ms: int = 400) -> bool:
        """Run ``action`` and report whether any beep starts within the window."""
        before = self._beep_state()
        action()
        for _ in range(0, window_ms, 5):
            if self._beep_state() != before:
                return True
            self.advance(5)
        return False

    def _replies(self) -> tuple[str, ...]:
        return tuple(self.cat(cmd, wait_ms=120) for cmd in SEQUENCE)

    def _assert_non_atas_selections_are_stock(self) -> None:
        initial = self.sim.snapshot()
        for case, expected in STOCK_REPLIES.items():
            with self.subTest(selection=case):
                self.sim.restore(initial)
                self._select(case)
                self.assertEqual(self._replies(), expected)
                self.assertEqual(self._u8(ATAS_SEQ), 0)
                self.assertFalse(self._u8(ATAS_FLAGS) & 0xA0)

    def _trace(
        self, start: object, limit_ms: int = TUNE_LIMIT_MS
    ) -> tuple[list[tuple], int]:
        """Run ``start`` and record ATAS/TX state changes until idle again.

        Returns the timed state transitions and how many 10 ms polls saw the
        DSP carrier. The carrier is kept out of the transitions: it drops
        partway through one poll, so which side of that poll it lands on
        depends only on the sampling phase.

        Time zero is the first poll that sees the start request, so a key
        press and a CAT command are compared from the same point.
        """
        start()
        steps: list[tuple] = []
        carrier = 0
        began = None
        for ms in range(0, limit_ms, 10):
            flags = self._u8(ATAS_FLAGS)
            state = (
                self._u8(ATAS_SEQ),
                flags & 0xB0,
                self._u8(TX_RX_SEQ),
                self._u8(ATAS_MOTOR_DAC),
            )
            if began is not None and self.dsp().tx_active:
                carrier += 1
            if began is None and flags & 0xA0:
                began = ms
            if began is not None and (not steps or steps[-1][1] != state):
                steps.append((ms - began, state))
            if began is not None and ms - began > 400 and self._idle():
                return steps, carrier
            self.advance(10)
        self.fail(f"tune did not finish within {limit_ms} ms")


class StockAcReferenceTests(_AtasHelpers, RadioTestCase):
    """Pins the stock replies that the patch must reproduce."""

    patches = ()

    def test_non_atas_selections(self) -> None:
        self._assert_non_atas_selections_are_stock()

    def test_atas_rejects_every_write(self) -> None:
        self._ready()
        self.assertEqual(self._replies(), STOCK_REJECTS)
        self.assertEqual(self._u8(ATAS_SEQ), 0)


class CatAtasTuneAcceptanceTests(_AtasHelpers, RadioTestCase):
    patches = ("cat-atas-tune",)

    def test_non_atas_selections_are_stock(self) -> None:
        self._assert_non_atas_selections_are_stock()

    def test_ac002_runs_a_stock_tune_and_reports_progress(self) -> None:
        self._ready()
        self.assert_cat("AC;", "AC000;")
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()

        self._wait_idle(timeout_ms=TUNE_LIMIT_MS)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assertTrue(self._u8(ATAS_PERSISTED) & 0x40, "tune not marked valid")
        self.assertTrue(self.fram(FRAM_ATAS_FLAGS)[0] & 0x40)
        self.assert_fram(FRAM_ATAS_FREQ, (14200000).to_bytes(4, "big"))
        self.assertLessEqual(self.sim.status().atas_swr10, 15)
        self.assert_cat("AC;", "AC000;")

        # Already tuned here: stock consumes the request without transmitting.
        self.assert_cat("AC002;", "", wait_ms=20)
        self.advance(300)
        self.assertEqual(self._u8(ATAS_SEQ), 0)
        self.assertEqual(self._u8(TX_RX_SEQ), 0)
        self.assert_cat("AC;", "AC000;")
        self.assert_wdt_healthy()

    def test_cat_start_matches_a_tnr_press(self) -> None:
        """The whole tune, step by step, is the one the TNR key produces."""
        self._bind_tnr_to_a()
        self._ready()
        ready = self.sim.snapshot()

        panel, panel_carrier = self._trace(lambda: self.tap("A", settle_ms=0))
        panel_result = (
            self._u8(ATAS_PERSISTED) & 0x40,
            self.fram(FRAM_ATAS_FLAGS, 5),
            self.sim.status().atas_swr10,
        )

        self.sim.restore(ready)
        cat, cat_carrier = self._trace(lambda: self.cat("AC002;", wait_ms=0))
        cat_result = (
            self._u8(ATAS_PERSISTED) & 0x40,
            self.fram(FRAM_ATAS_FLAGS, 5),
            self.sim.status().atas_swr10,
        )

        self.assertEqual([s for _, s in cat], [s for _, s in panel])
        self.assertLessEqual(abs(cat_carrier - panel_carrier), 1)
        self.assertGreater(cat_carrier, 1000)  # about 16.8 s on the air
        for (cat_ms, state), (panel_ms, _) in zip(cat, panel, strict=True):
            self.assertLessEqual(abs(cat_ms - panel_ms), 50, f"timing of {state}")
        self.assertEqual(cat_result, panel_result)
        self.assertTrue(cat_result[0], "tune not marked valid")

    def test_stock_client_forms_start_a_tune(self) -> None:
        self._ready()
        ready = self.sim.snapshot()
        for command in ("AC002;", "AC012;", "AC122;", "ac002;"):
            with self.subTest(command=command):
                self.sim.restore(ready)
                self.assert_cat(command, "", wait_ms=20)
                self._assert_started()

        # Hamlib vfo_op TUNE: AC002; then ID; with nothing in between.
        self.sim.restore(ready)
        self.assert_cat("AC002;ID;", "ID0650;", wait_ms=150)
        self._assert_started()

    def test_abort_and_cooldown(self) -> None:
        self._ready()
        before = self._u8(ATAS_PERSISTED) & 0x40
        ready = self.sim.snapshot()
        for command in ("AC000;", "AC010;"):
            with self.subTest(command=command):
                self.sim.restore(ready)
                self.assert_cat("AC002;", "", wait_ms=20)
                self._assert_started()
                self.advance(2000)
                self.assertEqual(self._u8(ATAS_SEQ), 1)

                self.assert_cat(command, "", wait_ms=20)
                self.assertEqual(self._u8(ATAS_SEQ), 8)
                self.assertFalse(self._u8(ATAS_FLAGS) & 0x30)
                self.assertEqual(self._u8(ATAS_MOTOR_DAC), 0x60)
                self.assert_cat("AC;", "AC000;")
                self.assert_cat("AC002;", "?;", wait_ms=20)  # still cooling down

                self._wait_idle(timeout_ms=3000)
                self.assertFalse(self.dsp().tx_active)
                self.assertEqual(self._u8(ATAS_PERSISTED) & 0x40, before)
                self.assert_cat("AC002;", "", wait_ms=20)
                self._assert_started()

        # Stop with nothing running is accepted and changes nothing.
        self.sim.restore(ready)
        self.assert_cat("AC000;", "", wait_ms=20)
        self.assertEqual(self._u8(ATAS_SEQ), 0)
        self.assertFalse(self._u8(ATAS_FLAGS) & 0xA0)

    def test_interruptions_while_transmitting(self) -> None:
        """Every way to stop a tune works once the carrier is up."""
        self._bind_tnr_to_a()
        self._ready()
        before_valid = self._u8(ATAS_PERSISTED) & 0x40
        before_freq = self.fram(FRAM_ATAS_FREQ, 4)
        self.assert_cat("AC002;", "", wait_ms=20)
        self._wait_transmitting()
        self.assert_cat("AC;", "AC002;")
        keyed = self.sim.snapshot()

        def cat_stop(command: str) -> None:
            self.assert_cat(command, "", wait_ms=0)

        stops = {
            "AC000;": lambda: cat_stop("AC000;"),
            "AC010;": lambda: cat_stop("AC010;"),
            "TNR key": lambda: self.tap("A", settle_ms=0),
            "overcurrent": lambda: self.sim.set_atas(
                attached=True, pos_um=-1, min_swr10=12, coast_ms=45, overcurrent=True
            ),
        }
        for name, stop in stops.items():
            with self.subTest(stop=name):
                self.sim.restore(keyed)
                stop()
                # A key press takes a scan cycle and its hold time to register.
                self._assert_carrier_drops(within_ms=200 if name == "TNR key" else 30)
                self.assertEqual(self._u8(ATAS_SEQ), 8)
                self.assertFalse(self._u8(ATAS_FLAGS) & 0x30)
                self.assert_cat("AC;", "AC000;")
                self.sim.set_atas(attached=True, pos_um=-1, min_swr10=12, coast_ms=45)
                self._wait_idle(timeout_ms=3000)
                self.assertEqual(self._u8(ATAS_MOTOR_DAC), 0)
                self.assertEqual(self._u8(ATAS_PERSISTED) & 0x40, before_valid)
                self.assert_fram(FRAM_ATAS_FREQ, before_freq)
                self.assert_cat("AC002;", "", wait_ms=20)
                self._assert_started()

        with self.subTest(stop="power loss"):
            self.sim.restore(keyed)
            self.power_cycle()
            self.assertFalse(self.dsp().tx_active)
            self.assertTrue(self._idle())
            self.assert_cat("AC;", "AC000;")
            self.assert_cat("AC002;", "", wait_ms=20)
            self._assert_started()
        self.assert_wdt_healthy()

    def test_panel_and_cat_share_one_tune(self) -> None:
        self._bind_tnr_to_a()
        self._ready()
        ready = self.sim.snapshot()

        with self.subTest("CAT start, TNR abort"):
            self.assert_cat("AC002;", "", wait_ms=20)
            self._assert_started()
            self.tap("A")
            self.assertEqual(self._u8(ATAS_SEQ), 8)
            self.assert_cat("AC;", "AC000;")

        with self.subTest("TNR start, CAT reads and aborts"):
            self.sim.restore(ready)
            self.tap("A", settle_ms=100)
            self.assertTrue(self._u8(ATAS_FLAGS) & 0x20)
            self.assert_cat("AC;", "AC002;")
            # A CAT start must not toggle the panel's tune off.
            self.assert_cat("AC002;", "", wait_ms=20)
            self.assert_cat("AC012;", "", wait_ms=20)
            self.assertEqual(self._u8(ATAS_SEQ), 1)
            self.assert_cat("AC000;", "", wait_ms=20)
            self.assertEqual(self._u8(ATAS_SEQ), 8)

    def test_transmit_sources_refuse_a_start(self) -> None:
        self._ready()
        ready = self.sim.snapshot()
        sources = {
            "CAT TX1": (
                lambda: self.cat("TX1;", wait_ms=200),
                lambda: self.cat("TX0;"),
            ),
            "mic PTT": (lambda: self.ptt(True), lambda: self.ptt(False)),
            "data PTT": (
                lambda: self.ptt(True, data=True),
                lambda: self.ptt(False, data=True),
            ),
        }
        for name, (key, unkey) in sources.items():
            with self.subTest(source=name):
                self.sim.restore(ready)
                key()
                self.assertNotEqual(self._u8(TX_RX_SEQ), 0)
                self.assert_cat("AC002;", "?;", wait_ms=20)
                self.assert_cat("AC012;", "?;", wait_ms=20)
                self.assertFalse(self._u8(ATAS_FLAGS) & 0xA0)
                unkey()
                self.wait_until(lambda: self._u8(TX_RX_SEQ) == 0, timeout_ms=1000)
                self.assertEqual(self._u8(ATAS_SEQ), 0)
                self.assert_cat("AC002;", "", wait_ms=20)
                self._assert_started()

    def test_split_tunes_the_transmit_vfo(self) -> None:
        self._ready("FA014200000;FB014250000;ST1;")
        self.assert_cat("ST;", "ST1;")
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()
        self.assertEqual(self._u32(ATAS_TARGET_HZ), 14250000)

    def test_cat_requests_never_beep(self) -> None:
        """No key click or long-hold beep for CAT, unlike the panel key."""
        self._ready()
        ready = self.sim.snapshot()
        self.assertTrue(self._beeps(lambda: self.sim.key_tap("multi")))  # control
        self.sim.restore(ready)
        for command in (
            "AC;",
            "AC001;",
            "AC000;",
            "AC002;",
            "AC002;",
            "AC012;",
            "AC000;",
            "AC002;",  # cooldown: ?;
        ):
            with self.subTest(command=command):
                self.assertFalse(self._beeps(lambda c=command: self.sim.cat_write(c)))

    def test_refusals_change_nothing(self) -> None:
        self._ready()
        ready = self.sim.snapshot()
        for command in ("AC001;", "AC021;", "AC023;", "AC003;", "AC0024;", "AC00;"):
            with self.subTest(command=command):
                self.sim.restore(ready)
                self.assert_cat(command, "?;", wait_ms=20)
                self.advance(200)
                self.assertEqual(self._u8(ATAS_SEQ), 0)
                self.assertFalse(self._u8(ATAS_FLAGS) & 0xA0)
                self.assertEqual(self._u8(TX_RX_SEQ), 0)

        # A second start while one runs neither restarts nor toggles it.
        self.sim.restore(ready)
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()
        self.advance(1000)
        delay = int.from_bytes(self.ram(ATAS_DELAY, 2), "big")
        self.assert_cat("AC002;", "", wait_ms=20)
        self.assert_cat("AC012;", "", wait_ms=20)
        self.assertEqual(self._u8(ATAS_SEQ), 1)
        self.assertLess(int.from_bytes(self.ram(ATAS_DELAY, 2), "big"), delay)
        self.assert_cat("AC;", "AC002;")


class CatAtasTuneWithAtasTuneTests(_AtasHelpers, RadioTestCase):
    """CAT starts the same sequencer that ATAS Tune refines."""

    patches = ("menu-bus", "atas-tune", "cat-atas-tune")

    def test_ac002_tune_completes_with_atas_tune(self) -> None:
        self._ready()
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()
        self._wait_idle(timeout_ms=TUNE_LIMIT_MS)
        self.assertTrue(self._u8(ATAS_PERSISTED) & 0x40, "tune not marked valid")
        self.assert_fram(FRAM_ATAS_FREQ, (14200000).to_bytes(4, "big"))
        self.assertLessEqual(self.sim.status().atas_swr10, 15)
        self.assertFalse(self.dsp().tx_active)
        self.assert_cat("AC;", "AC000;")
        self.assert_wdt_healthy()

    def test_ex1901_target_persists_through_cat_tune(self) -> None:
        self._ready()
        self.assertEqual(self._u8(AT_TARGET_IDX), 0)
        self.assert_cat("EX1901;", "EX19010;")
        self.assert_cat("EX19011;", "", wait_ms=150)
        self.assert_cat("EX1901;", "EX19011;")
        self.assertEqual(self._u8(AT_TARGET_IDX), 1)
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()
        self.assertEqual(self._u8(AT_TARGET_IDX), 1)


class CatAtasTuneWithFavoritesTests(_AtasHelpers, RadioTestCase):
    """Menu Favorites also replaces a CAT table entry (FK); both must work."""

    patches = ("key-bus", "display-bus", "menu-favorites", "cat-atas-tune")

    def test_fk_and_ac_coexist(self) -> None:
        self.advance(500)
        self.assert_cat("AI;", "AI0;")
        self.assert_cat("FK01C,00;", "FK01C,00,FAV,", prefix=True)
        self._ready()
        # Menu 16-15 = ATAS sets 0xFF2054 bit 6 while idle; FK must still succeed.
        self.assertTrue(self._u8(ATAS_FLAGS) & 0x40)
        self.assert_cat("FK01C,00;", "FK01C,00,FAV,", prefix=True)
        self.assert_cat("AC002;", "", wait_ms=20)
        self._assert_started()
        # While an ATAS tune is active (bit 5), FK must refuse as BUSY.
        self.assert_cat("FK01C,00;", "FK01E,BUSY;")
        self.assert_cat("AC000;", "", wait_ms=20)
        self.assertEqual(self._u8(ATAS_SEQ), 8)
        self._wait_idle(timeout_ms=3000)
        self.assertTrue(self._u8(ATAS_FLAGS) & 0x40)
        self.assert_cat("FK01C,00;", "FK01C,00,FAV,", prefix=True)
        self.assert_cat("AC;", "AC000;")
        self.assert_wdt_healthy()


RIGCTL = shutil.which("rigctl")


def _rigctl(port: CatPty, *args: str, model: int = 1036) -> subprocess.CompletedProcess:
    return subprocess.run(
        [
            RIGCTL,
            "-m",
            str(model),
            "-r",
            port.path,
            "-s",
            "38400",
            "--set-conf=serial_handshake=None,timeout=500",
            *args,
        ],
        check=False,
        capture_output=True,
        text=True,
        timeout=60,
    )


@unittest.skipUnless(RIGCTL and POSIX_ONLY, "Hamlib rigctl not installed")
class HamlibStockTests(_AtasHelpers, RadioTestCase):
    """Real Hamlib against stock firmware: the Hamlib #2079 symptom."""

    patches = ()

    def test_tune_does_not_start_atas(self) -> None:
        self._ready()
        with CatPty(self.sim) as port:
            _rigctl(port, "G", "TUNE")
            self.assertEqual(_rigctl(port, "f").stdout.strip(), "14200000")
        self.assertIn(b"AC002;", bytes(port.sent))
        self.assertIn(b"?;", bytes(port.received))
        self.assertTrue(self._idle())


@unittest.skipUnless(RIGCTL and POSIX_ONLY, "Hamlib rigctl not installed")
class HamlibCatAtasTuneTests(_AtasHelpers, RadioTestCase):
    """Real Hamlib (model 1036) drives the patched radio over a PTY."""

    patches = ("cat-atas-tune",)

    def test_tune_button_and_tuner_off(self) -> None:
        self._ready()
        with CatPty(self.sim) as port:
            tune = _rigctl(port, "G", "TUNE")
            self.assertEqual(tune.returncode, 0, tune.stderr)
            started = port.read_main_ram_bytes(ATAS_FLAGS, 1)[0] & 0x20
            # Hamlib reports the tuner as on only for P3 '1'.
            self.assertEqual(_rigctl(port, "u", "TUNER").stdout.strip(), "0")
            off = _rigctl(port, "U", "TUNER", "0")
            self.assertEqual(off.returncode, 0, off.stderr)
            stopped = port.read_main_ram_bytes(ATAS_SEQ, 1)[0]
            self.assertEqual(_rigctl(port, "f").stdout.strip(), "14200000")
        self.assertTrue(started, "Tune did not start ATAS")
        self.assertEqual(stopped, 8)
        self.assertIn(b"AC002;", bytes(port.sent))
        self.assertIn(b"AC000;", bytes(port.sent))
        self.assertNotIn(b"?;", bytes(port.received))
