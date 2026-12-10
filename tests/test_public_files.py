"""Offline tests for repository guardrails."""

import unittest

from tools.check_public_files import private_path


class PublicFileCheckTests(unittest.TestCase):
    def test_rejects_vendor_and_private_paths(self):
        for bad in (
            "AH065_M_V0110.bin",
            "AH065_M_V0110.SFL",
            "AH065_V0205.dat",
            "private/notes.txt",
            "build/out.elf",
            "decomp/MAIN-01-10/0x00/0x0007c8.c",
            "foo.rep/project.prp",
        ):
            with self.subTest(path=bad):
                self.assertTrue(private_path(bad))

    def test_allows_original_patch_sources_and_docs(self):
        for good in (
            "README.md",
            "patches/README.md",
            "patches/example/patch.toml",
            "patches/example/entry.s",
            "patches/example/feature.c",
            "patches/example/ft891_example.patch.json",
        ):
            with self.subTest(path=good):
                self.assertFalse(private_path(good))


if __name__ == "__main__":
    unittest.main()
