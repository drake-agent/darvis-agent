"""scripts/setup-studio-tesseract.sh only says "already installed" when eng.traineddata has the pinned sha256.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_*ocr*.py' -v

A fake HOME holds ~/.local/darvis-homebrew with a stub tesseract that answers --version; a stub curl on PATH either
fails (no download possible) or serves a fixture model. No network, no brew, no cmake. The healthy-install and repair
cases run a copy of the script whose eng_sha256 pin is the fixture's hash; the truncated-model case runs the shipped
script as is.
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SETUP = ROOT / "scripts" / "setup-studio-tesseract.sh"
VERSION = "5.5.4"
GOOD_MODEL = b"fixture eng.traineddata\n" * 64


def write_exe(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


class SetupTesseractModelCheck(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.home = root / "home"
        prefix = self.home / ".local" / "darvis-homebrew"
        keg = prefix / "Cellar" / "tesseract" / VERSION
        write_exe(keg / "bin" / "tesseract", "#!/bin/sh\necho 'tesseract 5.5.4'\n")
        (prefix / "bin").mkdir()
        (prefix / "bin" / "tesseract").symlink_to(Path("..") / "Cellar" / "tesseract" / VERSION / "bin" / "tesseract")
        self.model = keg / "share" / "tessdata" / "eng.traineddata"
        self.model.parent.mkdir(parents=True)
        self.stubs = root / "stubs"
        self.served = root / "served.traineddata"
        self.served.write_bytes(GOOD_MODEL)
        self.stub_curl("echo 'curl: stub: no network in tests' >&2\nexit 7\n")
        for tool in ("brew", "cmake", "git"):
            write_exe(self.stubs / tool, f"#!/bin/sh\necho '{tool}: stub must not run' >&2\nexit 9\n")
        self.tmpdir = root / "tmp"
        self.tmpdir.mkdir()

    def stub_curl(self, body):
        write_exe(self.stubs / "curl", "#!/bin/bash\n" + body)

    def serve_good_model(self):
        """curl -fsSL <url> -o <file> copies the fixture model to <file>."""
        self.stub_curl(f'while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && {{ cp "{self.served}" "$2"; exit 0; }}; shift; done\nexit 7\n')

    def script_pinned_to(self, sha256):
        text = SETUP.read_text()
        patched, count = re.subn(r"^eng_sha256=[0-9a-f]{64}$", f"eng_sha256={sha256}", text, flags=re.M)
        self.assertEqual(count, 1, "the script should pin eng_sha256 on one line")
        copy = Path(self.tmp.name) / "setup-studio-tesseract.sh"
        write_exe(copy, patched)
        return copy

    def run_setup(self, script=SETUP):
        env = {"HOME": str(self.home), "PATH": f"{self.stubs}:/usr/bin:/bin", "TMPDIR": str(self.tmpdir)}
        result = subprocess.run(["/bin/bash", str(script)], env=env, capture_output=True, text=True, timeout=60)
        return result, result.stdout + result.stderr

    def assert_no_work_left(self):
        self.assertEqual(list(self.tmpdir.iterdir()), [], "the script should remove its $TMPDIR folder")

    def test_truncated_model_is_not_already_installed(self):
        self.model.write_bytes(b"\x00" * 1000)
        result, output = self.run_setup()
        self.assertNotIn("already installed", output)
        pinned = re.search(r"^eng_sha256=([0-9a-f]{64})$", SETUP.read_text(), flags=re.M).group(1)
        if result.returncode == 0:
            self.assertEqual(hashlib.sha256(self.model.read_bytes()).hexdigest(), pinned, output)
        self.assertNotIn("stub must not run", output, "a model repair should not reach brew or cmake")
        self.assert_no_work_left()

    def test_missing_model_without_network_fails(self):
        result, output = self.run_setup()
        self.assertNotIn("already installed", output)
        self.assertNotEqual(result.returncode, 0, output)
        self.assertNotIn("stub must not run", output)
        self.assert_no_work_left()

    def test_pinned_model_is_already_installed_and_unchanged(self):
        self.model.write_bytes(GOOD_MODEL)
        before = self.model.stat()
        script = self.script_pinned_to(hashlib.sha256(GOOD_MODEL).hexdigest())
        result, output = self.run_setup(script)
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("tesseract already installed:", result.stdout)
        self.assertEqual(self.model.read_bytes(), GOOD_MODEL)
        after = self.model.stat()
        self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))
        self.assert_no_work_left()

    def test_wrong_model_is_downloaded_again_and_verified(self):
        self.model.write_bytes(GOOD_MODEL[:100])
        self.serve_good_model()
        script = self.script_pinned_to(hashlib.sha256(GOOD_MODEL).hexdigest())
        result, output = self.run_setup(script)
        self.assertEqual(result.returncode, 0, output)
        self.assertNotIn("already installed", output)
        self.assertEqual(self.model.read_bytes(), GOOD_MODEL)
        self.assertNotIn("stub must not run", output)
        self.assert_no_work_left()

    def test_download_with_wrong_checksum_fails_and_keeps_no_partial(self):
        self.model.write_bytes(b"\x00" * 1000)
        self.serve_good_model()
        result, output = self.run_setup()
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("checksum mismatch", output)
        self.assertNotIn("already installed", output)
        self.assertNotEqual(self.model.read_bytes(), GOOD_MODEL)
        self.assert_no_work_left()


if __name__ == "__main__":
    unittest.main()
