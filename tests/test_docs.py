"""Check the rendered patch reference and links with the offline suite."""

import re
import unittest
from urllib.parse import unquote, urlsplit

from tools.gen_catalog import render_catalog
from tools.verify_patches import CATALOG_PATH, ROOT


class DocumentationTests(unittest.TestCase):
    def test_catalog_matches_specs(self):
        current = CATALOG_PATH.read_text(encoding="utf-8")
        self.assertEqual(
            current,
            render_catalog(current),
            "Run mise exec -- python -m tools.gen_catalog",
        )

    def test_markdown(self):
        for page in [*ROOT.glob("*.md"), *CATALOG_PATH.parent.rglob("*.md")]:
            text = page.read_text(encoding="utf-8")
            with self.subTest(page=str(page.relative_to(ROOT))):
                fences = re.findall(r"^ *```", text, re.MULTILINE)
                self.assertEqual(len(fences) % 2, 0, "Unclosed code block")
            for href in re.findall(r"\]\(([^)\s]+)\)", text):
                link = urlsplit(href)
                if link.scheme or link.netloc:
                    continue
                target = page.parent / unquote(link.path) if link.path else page
                with self.subTest(page=str(page.relative_to(ROOT)), href=href):
                    self.assertTrue(target.exists())
                    if link.fragment and target.suffix == ".md":
                        titles = re.findall(
                            r"^#+ (.+)$",
                            target.read_text(encoding="utf-8"),
                            re.MULTILINE,
                        )
                        anchors = {
                            re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-")
                            for h in titles
                        }
                        self.assertIn(unquote(link.fragment), anchors)
