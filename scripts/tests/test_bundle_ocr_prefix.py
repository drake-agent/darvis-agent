"""Which tesseract scripts/bundle-ocr.py bundles, and from which Homebrew prefix.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_*ocr*.py' -v

Order: DARVIS_TESSERACT (must be an executable file, no fallback), then /opt/homebrew/bin/tesseract, then the user
prefix scripts/setup-studio-tesseract.sh installs. No network, no real tesseract: fake Homebrew-shaped trees in a temp dir.
"""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("bundle_ocr", ROOT / "scripts" / "bundle-ocr.py")
bundle_ocr = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bundle_ocr)
SETUP = "scripts/setup-studio-tesseract.sh"


def fake_prefix(root, name):
    """<root>/<name>/bin/tesseract -> ../Cellar/tesseract/9.9.9/bin/tesseract, the shape Homebrew links."""
    prefix = Path(root) / name
    keg_binary = prefix / "Cellar" / "tesseract" / "9.9.9" / "bin" / "tesseract"
    keg_binary.parent.mkdir(parents=True)
    keg_binary.write_text("#!/bin/sh\n")
    keg_binary.chmod(0o755)
    (prefix / "bin").mkdir()
    (prefix / "bin" / "tesseract").symlink_to(Path("..") / "Cellar" / "tesseract" / "9.9.9" / "bin" / "tesseract")
    return prefix


class FindTesseract(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.homebrew = fake_prefix(self.tmp.name, "homebrew")
        self.user = fake_prefix(self.tmp.name, "user")
        self.env_prefix = fake_prefix(self.tmp.name, "env")
        self.missing = Path(self.tmp.name) / "nowhere" / "bin" / "tesseract"

    def find(self, environ, *candidates):
        return bundle_ocr.find_tesseract(environ, candidates)

    def assert_one_line_error(self, environ, *candidates):
        with self.assertRaises(SystemExit) as caught:
            self.find(environ, *candidates)
        message = str(caught.exception.code)
        self.assertEqual(len(message.splitlines()), 1, message)
        return message

    def test_env_var_wins_over_both_prefixes(self):
        binary = self.env_prefix / "bin" / "tesseract"
        found = self.find({"DARVIS_TESSERACT": str(binary)}, self.homebrew / "bin/tesseract", self.user / "bin/tesseract")
        self.assertEqual(found, binary)

    def test_opt_homebrew_before_user_prefix(self):
        found = self.find({}, self.homebrew / "bin/tesseract", self.user / "bin/tesseract")
        self.assertEqual(found, self.homebrew / "bin/tesseract")

    def test_user_prefix_when_no_opt_homebrew(self):
        found = self.find({}, self.missing, self.user / "bin/tesseract")
        self.assertEqual(found, self.user / "bin/tesseract")

    def test_default_candidates_are_opt_homebrew_then_user_prefix(self):
        self.assertEqual(bundle_ocr.CANDIDATES[0], Path("/opt/homebrew/bin/tesseract"))
        self.assertEqual(bundle_ocr.CANDIDATES[1], Path.home() / ".local/darvis-homebrew/bin/tesseract")
        self.assertIn('"$HOME/.local/darvis-homebrew"', (ROOT / SETUP).read_text(encoding="utf-8"))

    def test_missing_tesseract_is_one_line_naming_setup_script(self):
        message = self.assert_one_line_error({}, self.missing, Path(self.tmp.name) / "also-missing")
        self.assertIn(SETUP, message)

    def test_bad_env_var_fails_without_fallback(self):
        not_executable = Path(self.tmp.name) / "tesseract.txt"
        not_executable.write_text("")
        for value in ("", str(self.missing), str(not_executable), self.tmp.name):
            with self.subTest(value=value):
                message = self.assert_one_line_error({"DARVIS_TESSERACT": value}, self.homebrew / "bin/tesseract")
                self.assertIn("DARVIS_TESSERACT", message)


class HomebrewPrefix(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def test_prefix_is_the_folder_above_cellar(self):
        prefix = fake_prefix(self.tmp.name, "brew")
        self.assertEqual(bundle_ocr.homebrew_prefix(prefix / "bin" / "tesseract"), prefix.resolve())
        self.assertEqual(bundle_ocr.homebrew_prefix(prefix / "Cellar/tesseract/9.9.9/bin/tesseract"), prefix.resolve())

    def test_opt_homebrew_prefix_string_is_unchanged(self):
        if not Path("/opt/homebrew/bin/tesseract").exists():
            self.skipTest("no /opt/homebrew/bin/tesseract on this Mac")
        self.assertEqual(str(bundle_ocr.homebrew_prefix(Path("/opt/homebrew/bin/tesseract"))), "/opt/homebrew")

    def test_binary_outside_a_cellar_is_one_line_error(self):
        loose = Path(self.tmp.name) / "bin" / "tesseract"
        loose.parent.mkdir()
        loose.write_text("#!/bin/sh\n")
        loose.chmod(0o755)
        with self.assertRaises(SystemExit) as caught:
            bundle_ocr.homebrew_prefix(loose)
        self.assertEqual(len(str(caught.exception.code).splitlines()), 1)

    def test_keg_folder_is_cellar_package_version(self):
        prefix = fake_prefix(self.tmp.name, "brew").resolve()
        lib = prefix / "Cellar" / "leptonica" / "1.2.3" / "lib" / "libleptonica.6.dylib"
        self.assertEqual(bundle_ocr.keg(lib, prefix), prefix / "Cellar" / "leptonica" / "1.2.3")


if __name__ == "__main__":
    unittest.main()
