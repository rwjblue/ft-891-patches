"""FK handler fixtures from rwjblue/ft-891-firmware-study/data/configuration/v1
at 0f6151ddead0fea2de11650362de6c0d0751f483. No network or study checkout.
"""

import hashlib
import json
import re
import tomllib
import unittest
from pathlib import Path

FIXTURES = Path(__file__).parent / "fixtures/fk-v1"
FAVORITES = Path(__file__).parents[1] / "patches/menu-favorites"


class FKTests(unittest.TestCase):
    def test_multi_optional_abi_and_shared_allocations(self):
        dial = tomllib.loads((FAVORITES.parent / "shift-multi/patch.toml").read_text())
        main = dial["target"]["main"]
        handler = tomllib.loads((FAVORITES / "patch.toml").read_text())["target"][
            "main"
        ]
        symbols = handler["symbols"]
        marker = symbols["fk_multi_marker"]
        self.assertIn(
            {"address": marker, "hex": b"FKM2".hex(), "expect": "ffffffff"},
            main["bytes"],
        )
        owners = {p["address"]: p["symbol"] for p in main["ptr"] + main["hook"]}
        # No press, release, hold or simultaneous-key slot for bare MULTI.
        self.assertFalse(set(owners) & {0x40000, 0x40080, 0x40100, 0x40180})
        for offset, slot in (
            (8, "key_bus_f_multi"),
            (4, "multi_turn_call"),
        ):
            self.assertEqual(owners[marker - offset], owners[symbols[slot]])
        api = next(p for p in main["place"] if "fk-multi.s" in p["sources"])
        self.assertEqual(api["address"], symbols["fk_multi_valid"])
        self.assertEqual(api["address"] + 4, symbols["fk_multi_owner"])
        grid = tomllib.loads(
            (FAVORITES.parent / "function-pages/patch.toml").read_text()
        )["target"]["main"]["symbols"]
        self.assertEqual(grid["fk_multi_marker"], marker)
        self.assertEqual(grid["fk_multi_valid"], api["address"])
        self.assertEqual(grid["fk_multi_bind"], api["address"] + 8)
        fbm_marker = grid["fav_bind_marker"]
        self.assertIn(
            {"address": fbm_marker, "hex": b"FBM1".hex(), "expect": "ffffffff"},
            handler["bytes"],
        )
        fbm_api = next(p for p in handler["place"] if "api.s" in p["sources"])
        self.assertEqual(fbm_api["address"], fbm_marker + 4)
        self.assertEqual(grid["fav_bind_mods"], fbm_api["address"])
        self.assertEqual(
            main["symbols"]["fk_idle"],
            next(p["address"] for p in handler["place"] if "fk-keys.s" in p["sources"]),
        )
        self.assertEqual(main["symbols"]["cat_cmd_buffer"], symbols["cat_cmd_buffer"])
        self.assertEqual(symbols["cat_cmd_param_len"] - symbols["cat_cmd_buffer"], 60)
        self.assertEqual(
            [(a["start"], a["end"]) for a in dial["allocations"]["fram"]],
            [(0x5804, 0x5807)],
        )

    def test_dynamic_extension_matches_installed_page_and_grid_abis(self):
        def main(patch):
            path = FAVORITES.parent / patch / "patch.toml"
            return tomllib.loads(path.read_text())["target"]["main"]

        handler = main("menu-favorites")["symbols"]
        pages = main("softkey-pages")
        grid = main("function-pages")
        marker = handler["fk_actions_marker"]
        self.assertIn(
            {"address": marker, "hex": b"FKA1".hex(), "expect": "ffffffff"},
            pages["bytes"],
        )
        self.assertIn(
            {
                "address": handler["fk_pages_marker"],
                "hex": b"FKH1".hex(),
                "expect": "ffffffff",
            },
            pages["bytes"],
        )
        owners = {p["address"]: p["symbol"] for p in pages["ptr"] + pages["hook"]}
        for address in (marker, handler["fk_pages_marker"]):
            self.assertEqual(owners[address - 4], owners[handler["key_bus_f_clar"]])
        self.assertEqual(
            owners[handler["fk_pages_marker"] - 8],
            owners[handler["mode_task_call"]],
        )
        pages_entry = next(p for p in pages["place"] if "fk-entry.s" in p["sources"])
        self.assertEqual(handler["fk_pages_binding"], pages_entry["address"])
        self.assertEqual(handler["fk_hybrid_stable"], pages_entry["address"] + 4)
        entry = next(p for p in pages["place"] if "fk-actions.s" in p["sources"])
        self.assertEqual(handler["fk_page_actions"], entry["address"])
        self.assertEqual(handler["fk_action_binding"], entry["address"] + 4)
        for name in (
            "fp_count",
            "fp_tools",
            "fp_tools_ext",
            "fp_descriptors",
            "fp_descriptors_ext",
        ):
            self.assertEqual(pages["symbols"][name], grid["symbols"][name])
            self.assertEqual(handler[name], grid["symbols"][name])
        self.assertEqual(pages["symbols"]["fp_action"], grid["place"][0]["address"])
        self.assertEqual(pages["symbols"]["cat_cmd_buffer"], handler["cat_cmd_buffer"])

    def test_pages_permanent_read_ids_match_action_owners(self):
        # An unavailable action must retain its public identity. This table
        # decodes old records, not picker availability or assignment policy.
        inc = (FAVORITES.parents[1] / "include/mods_identities.inc").read_text()
        self.assertIn(
            "MODS_IDENTITIES_TABLE fk_identities",
            (FAVORITES.parent / "softkey-pages/fk-pages.s").read_text(),
        )
        self.assertIn(
            "MODS_IDENTITIES_TABLE fav_mods_identities",
            (FAVORITES / "menubus.s").read_text(),
        )
        identities = re.findall(
            r'\.byte (0x[0-9a-f]+)\s+\.asciz ",([A-Z]+:[A-Z0-9]+);"', inc
        )
        retired_identities = [(0xA6, "TOOL:ECO")]
        self.assertCountEqual(
            [(int(code, 16), value) for code, value in identities],
            [
                (entry["code"], f"{entry['type'].upper()}:{entry['id']}")
                for path in FAVORITES.parent.glob("*/patch.toml")
                for entry in tomllib.loads(path.read_text()).get("actions", [])
            ]
            + retired_identities,
        )

    def test_pinned_inputs(self):
        for name, expected in {
            "actions.toml": "844a514e37bfb378994129d30906ce547b45240275450f26657b508cc50f5cbb",
            "cw-power.json": "0f4875962eb383af55464c9ce0ec7e206e508c9e154fe11b7d4671f8f25855b3",
            "vectors.json": "da588e435571a36e9171cb1dc84f6d92a9406f6046de8c016ab7ee717f8e8c0a",
        }.items():
            self.assertEqual(
                hashlib.sha256((FIXTURES / name).read_bytes()).hexdigest(),
                expected,
                name,
            )

    def test_wire_positions_match_panel_order(self):
        stock = tomllib.loads((FIXTURES / "actions.toml").read_text())["stock"]
        panel = tomllib.loads((FAVORITES / "shift-labels.toml").read_text())
        counts = stock["menu_counts"]
        table = (FAVORITES / "fk.s").read_text().split(".Lcounts:\n")[1].splitlines()[0]
        self.assertEqual([int(n) for n in table.split(".byte")[1].split(",")], counts)
        self.assertEqual(
            [row["id"] for row in panel["menu"]],
            [
                f"{section:02}-{row:02}"
                for section, count in enumerate(counts, 1)
                for row in range(1, count + 1)
            ],
        )
        self.assertCountEqual(
            stock["functions"].values(),
            [row["id"] for row in panel["flist"] if row["id"] != 43],
        )

    def test_cpu_harness_exercises_shared_handler_cases(self):
        vectors = json.loads((FIXTURES / "vectors.json").read_text())
        example = vectors["exchange"]
        preset = json.loads((FIXTURES / example["preset"]).read_text())
        menu = preset["configuration"]["favorites"]["B"]["id"].replace("-", "")
        self.assertEqual(example["change"][0], f"FK01W,FAV,B,MENU:{menu};")
        pairs = re.findall(
            r'\.asciz "(FK[^";]+;)", "(FK[^";]+;)"',
            (FAVORITES / "test_fk.s").read_text(),
        )
        self.assertEqual(
            pairs[:2],
            [(f"FK01C,{i:02};", reply) for i, reply in enumerate(example["resources"])],
        )
        self.assertEqual(
            pairs[3:7],
            [tuple(example[key]) for key in ("probe", "before", "change", "verify")],
        )
        for *_, request, reply in vectors["bindings"]:
            self.assertIn((request, reply), pairs)
        blocked = vectors["blocked"]
        for reply in blocked["probes"]:
            self.assertIn((reply[:-3] + ";", reply), pairs)
        self.assertIn((blocked["request"], blocked["error"]), pairs)
        for kind in ("write", "request"):
            self.assertIn((vectors["limits"][kind], "FK01E,RESOURCE;"), pairs)
        # Case folding, framing and the 55-byte rejection happen before dispatch.
        for direction, request, code in vectors["reject"]:
            if (
                direction == "request"
                and request.isupper()
                and request.endswith(";")
                and request.count(";") == 1
            ):
                self.assertIn((request, f"FK01E,{code};"), pairs)
        for request, reply in vectors["transport"]:
            if len(request) <= 54:
                self.assertIn((request.upper(), reply), pairs)
