"""Protect the non-shipping boundary without firmware or cross tools."""

import unittest

from tools.bench_kit import BENCH_STAGES, LOCAL_PATCH_ORDER
from tools.patchbuild import ROOT, Allocations, read_spec


class PanelRelaySpec(unittest.TestCase):
    def test_standalone_main_experiment(self):
        name = "panel-relay"
        spec = read_spec(ROOT / "patches" / name / "patch.toml")
        self.assertEqual(spec.version, "0.1.0")
        self.assertEqual(spec.targets.keys(), {"main"})
        self.assertEqual(spec.allocations, Allocations())
        self.assertFalse(spec.requires)
        main = spec.targets["main"]
        self.assertFalse(main.edits or main.ptrs)
        (hook,) = main.hooks
        self.assertEqual((hook.address, hook.insn), (0x26330, "jmp"))
        (place,) = main.places
        self.assertEqual(
            (place.address, place.size, place.over), (0x48000, 258, "erased")
        )
        self.assertNotIn(name, LOCAL_PATCH_ORDER)
        for stage in BENCH_STAGES:
            self.assertNotIn(name, stage.main_patches + stage.panel_patches)
        for path in (ROOT / "patches").glob("*/patch.toml"):
            self.assertNotIn(name, read_spec(path).requires)
