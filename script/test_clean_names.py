"""Synthetic fixtures for the filename cleaner's real JSON CLI."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CLEANER = Path(__file__).with_name("clean_names.py")


class FilenameCleanupTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)

    def clean(self, path):
        result = subprocess.run(
            [sys.executable, str(CLEANER), "--json", str(path)],
            check=True, capture_output=True, text=True,
        )
        return json.loads(result.stdout)[0]

    def test_dangling_target_symlink_is_not_replaced(self):
        source = self.directory / "Example.Show.S01E01.mkv"
        source.write_bytes(b"synthetic content")
        target = self.directory / "Example Show S01E01.mkv"
        target.symlink_to(self.directory / "currently-missing.mkv")
        result = self.clean(source)
        self.assertFalse(result["renamed"])
        self.assertEqual(result["reason"], "target already exists")
        self.assertEqual(source.read_bytes(), b"synthetic content")
        self.assertTrue(target.is_symlink())

    def test_existing_target_file_is_not_replaced(self):
        source = self.directory / "Example.Show.S01E01.mkv"
        source.write_bytes(b"source content")
        target = self.directory / "Example Show S01E01.mkv"
        target.write_bytes(b"other content")
        self.assertFalse(self.clean(source)["renamed"])
        self.assertEqual(target.read_bytes(), b"other content")
        self.assertEqual(source.read_bytes(), b"source content")

    def test_selected_symlink_is_not_a_regular_file(self):
        real = self.directory / "original.mkv"
        real.write_bytes(b"synthetic content")
        source = self.directory / "Example.Show.S01E01.mkv"
        source.symlink_to(real)
        self.assertFalse(self.clean(source)["renamed"])
        self.assertTrue(source.is_symlink())
        self.assertEqual(real.read_bytes(), b"synthetic content")

    def test_free_target_regular_file_still_renames(self):
        source = self.directory / "Example.Show.S01E01.mkv"
        source.write_bytes(b"synthetic content")
        result = self.clean(source)
        self.assertTrue(result["renamed"])
        self.assertEqual(Path(result["target_path"]).read_bytes(), b"synthetic content")
        self.assertFalse(source.exists())


if __name__ == "__main__":
    unittest.main()
