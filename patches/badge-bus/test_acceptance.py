"""Exercise stock comparison, transport and PANEL rendering, not just RAM hints."""

import tempfile
from pathlib import Path

from tools.acceptance import (
    UPSTREAM_RECOMMENDED,
    RadioTestCase,
    _apply_region_checked,
    lcd_region_diff_count,
)
from tools.acceptance_contracts import ContractOverlaySpec
from tools.patchbuild import ROOT, binutils_dir, link_target, read_spec

BUS = ("display-bus", "badge-bus")
PROBE = ROOT / "tests/acceptance/badge-probe/fixture.toml"


class EmptyBadgeBus(RadioTestCase):
    patches = BUS

    def test_empty_bus_matches_stock(self):
        def exercise():
            self.cat("FA014200000;MD02;")
            for tx in (False, True, False):
                self.ptt(tx, settle_ms=350)
                yield self.lcd(), self.operating_payload(board="panel")
            self.assert_wdt_healthy()
            yield self.sim.fram_bytes(), self.sim.status().fram_write_count

        frames = list(exercise())
        self.restore_baseline(self._session.boot_snapshot()[0])
        self.assertEqual(frames, list(exercise()))


class BadgeProbe(RadioTestCase):
    patches = (*BUS, "lifecycle-bus")
    contract_overlays = (
        ContractOverlaySpec(
            name="badge-bus:probe",
            code_ranges=((0x4DF00, 0x4DF58),),
            ram_ranges=((0xFF8FFC, 0xFF8FFD),),
            lifecycle_slot=7,
            symbols=((0x4DF00, "_clock"),),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image, written = bytearray(main), bytearray(len(main))
        spec = read_spec(PROBE)
        with tempfile.TemporaryDirectory() as tmp:
            for region in link_target(
                spec.targets["main"],
                spec.root,
                binutils_dir(),
                None,
                Path(tmp) / "probe",
            ):
                _apply_region_checked(
                    image, written, region, board="main", owner=spec.root.name
                )
        return bytes(image), panel

    def test_compact_then_upgrade_beside_split_and_lock(self):
        for cmd in (
            "FA014200000;MD02;FB014210000;ST1;VX1;PR01;LK1;",
            "PA00;",
            "RA01;",
            "NA01;",
            "NB01;",
            "FS1;",
        ):
            self.assertEqual(self.cat(cmd), "")
        self.advance(200)
        base = self.operating_payload(board="panel")
        self.assertEqual(base[60:68], b"\xc0VOX\xc0PRC")
        self.assertEqual(
            base[72:100], b"\xc0SPL\xc0LCK\xc0IPO\xc0ATT\xc0NAR\xe0NB \xc0FST"
        )
        self.ptt(True, settle_ms=300)
        self.ptt(False, settle_ms=250)
        compact = self.operating_payload(board="panel")
        self.assertIn(b"\xc01.5", compact[56:76])
        self.assertNotIn(b"\xc0SWR", compact[56:76])
        for off in range(56, 100, 4):
            if base[off] & 0x80:
                self.assertEqual(compact[off : off + 4], base[off : off + 4])
        self.assertEqual(self.cat("NA00;"), "")
        self.assertEqual(self.cat("NB00;", wait_ms=250), "")
        expanded = self.operating_payload(board="panel")
        self.assertEqual(expanded[88:100], b"\xc0SWR\xc01.5\xc0FST")
        self.assertNotIn(b"1.5", expanded[56:76])
        self.advance(900)
        self.assertEqual(self.operating_payload(board="panel")[88:96], bytes(8))
        self.assert_wdt_healthy()

    def test_hidden_expiry_in_function_list(self):
        self.cat("FA014200000;MD02;")
        self.ptt(True)
        self.ptt(False, settle_ms=250)
        self.assertIn(b"\xc0SWR", self.operating_payload(board="panel"))
        self.tap("F")
        self.assertFalse(self.on_operating_screen())
        self.advance(1250)
        self.tap("CLAR")
        self.assert_on_operating_screen()
        shown = self.operating_payload(board="panel")
        self.assertNotIn(b"\xc0SWR", shown)
        self.assertNotIn(b"\xc0TST", shown)
        self.assert_wdt_healthy()

    def test_two_requests_expire_on_stationary_screen(self):
        self.cat("FA014200000;MD02;", wait_ms=400)
        self.ptt(True, settle_ms=350)
        self.assertNotIn(b"TST", self.operating_payload(board="panel"))
        self.ptt(False, settle_ms=450)
        shown = self.operating_payload(board="panel")
        pixels = self.lcd()
        self.assertEqual(shown[60:68], b"\xc0SWR\xc01.5")
        self.assertEqual(shown[88:92], b"\xc0TST")
        self.advance(900)
        cleared = self.operating_payload(board="panel")
        self.assertEqual(cleared[60:68] + cleared[88:92], bytes(12))
        self.assertEqual(
            shown[:60] + shown[68:88] + shown[92:182],
            cleared[:60] + cleared[68:88] + cleared[92:182],
        )
        after = self.lcd()
        delta = lcd_region_diff_count(pixels, after)
        self.assertGreater(delta, 0)
        self.assertEqual(
            delta,
            sum(
                lcd_region_diff_count(pixels, after, region=box)
                for box in ((0, 8, 19, 15), (141, 16, 19, 7))
            ),
        )
        self.assert_wdt_healthy()


class StackedBadgeProbe(BadgeProbe):
    patches = (
        *BadgeProbe.patches,
        "key-bus",
        "softkey-pages",
        "menu-bus",
        "dual-tx-meter",
    )
    upstream_patches = UPSTREAM_RECOMMENDED
