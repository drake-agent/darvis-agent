"""scripts/build-mac.sh leaves no darvis-* temp folder in TMPDIR and keeps no copy of the old OCR bundle.

Runs the real build-mac.sh with stand-in swift, OCR bundling, codesign, otool and install_name_tool on PATH (no Xcode,
tesseract, signing identity or network). TMPDIR and DARVIS_APP_OUTPUT live under the test's own temporary directory.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "scripts" / "build-mac.sh"
MARKER = "old-ocr-bundle-marker"

SWIFT = """#!/bin/bash
printf '%s\\n' "$*" >> "$FAKE_SWIFT_LOG"
for arg in "$@"; do
  if [[ "$arg" == "--show-bin-path" ]]; then printf '%s\\n' "$FAKE_SWIFT_BIN"; exit 0; fi
  if [[ "$arg" == "--version" ]]; then printf '%s\\n' "Swift version 0.0 (stand-in)"; exit 0; fi
done
exit 0
"""

PYTHON3 = """#!/bin/bash
if [[ "${1:-}" == */bundle-ocr.py && "${2:-}" == "--which" ]]; then
  if [[ -n "${DARVIS_TESSERACT+set}" && ( -z "$DARVIS_TESSERACT" || ! -f "$DARVIS_TESSERACT" || ! -x "$DARVIS_TESSERACT" ) ]]; then
    printf "bundle-ocr: DARVIS_TESSERACT='%s' is not an executable tesseract file\\n" "$DARVIS_TESSERACT" >&2
    exit 1
  fi
  printf '%s\\n' 'tesseract /stand-in/Cellar/tesseract/0/bin/tesseract (prefix /stand-in)'
  exit 0
fi
if [[ "${1:-}" == */bundle-ocr.py ]]; then
  [[ ! -e "$2" ]] || { printf 'target exists: %s\\n' "$2" >&2; exit 1; }
  mkdir -p "$2/lib" "$2/bin"
  printf 'new\\n' > "$2/lib/libstandin.dylib"
  printf 'new\\n' > "$2/bin/tesseract"
  exit 0
fi
exec "$FAKE_REAL_PYTHON" "$@"
"""

CODESIGN = """#!/bin/bash
[[ "${FAKE_CODESIGN_FAIL:-0}" != "1" ]] || { printf '%s\\n' 'stand-in codesign failure' >&2; exit 1; }
exit 0
"""

OK = "#!/bin/bash\nexit 0\n"


@unittest.skipUnless(sys.platform == "darwin", "build-mac.sh uses macOS tools (PlistBuddy, ditto)")
class BuildMacTempCleanupCase(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.base = Path(self._dir.name)
        self.tmpdir = self.base / "tmp"
        self.tmpdir.mkdir()
        self.app = self.base / "out" / "Darvis.app"
        tools = self.base / "tools"
        tools.mkdir()
        for name, body in {"swift": SWIFT, "python3": PYTHON3, "codesign": CODESIGN,
                           "otool": OK, "install_name_tool": OK}.items():
            path = tools / name
            path.write_text(body)
            path.chmod(0o755)
        fake_bin = self.base / "swiftbin"
        (fake_bin / "Sparkle.framework" / "Versions" / "B").mkdir(parents=True)
        (fake_bin / "darvis").write_text("binary\n")
        (fake_bin / "darvis-chrome-bridge").write_text("binary\n")
        (fake_bin / "darvis-agent-hook").write_text("binary\n")
        (fake_bin / "darvis-ask").write_text("binary\n")
        self.swift_log = self.base / "swift.log"
        self.env = dict(os.environ, PATH="%s:%s" % (tools, os.environ.get("PATH", "")), TMPDIR=str(self.tmpdir),
                        DARVIS_APP_OUTPUT=str(self.app), DARVIS_SIGNING_IDENTITY="-",
                        DARVIS_ALLOW_ADHOC_SIGNING="1", FAKE_SWIFT_BIN=str(fake_bin),
                        FAKE_SWIFT_LOG=str(self.swift_log), FAKE_REAL_PYTHON=sys.executable)
        for key in ("DARVIS_PROFILE", "DARVIS_RELEASE_VERSION", "DARVIS_RELEASE_CHANNEL", "RHUBARB_DIR", "DARVIS_TESSERACT"):
            self.env.pop(key, None)

    def tearDown(self):
        self._dir.cleanup()

    def build(self, **extra):
        return subprocess.run(["bash", str(BUILD)], cwd=ROOT, env=dict(self.env, **extra), capture_output=True,
                              text=True)

    def old_bundle(self):
        ocr = self.app / "Contents" / "Resources" / "OCR"
        ocr.mkdir(parents=True)
        (ocr / MARKER).write_text("old\n")

    def app_files(self):
        return {str(p.relative_to(self.app)): p.read_bytes() if p.is_file() else None for p in self.app.rglob("*")}

    def leftovers(self):
        return sorted(p.name for p in self.tmpdir.iterdir() if p.name.startswith("darvis-"))

    def marker_copies(self):
        return [p for root in (self.base / "out", self.tmpdir) for p in root.rglob(MARKER)]

    def test_rebuild_leaves_no_temp_folder_and_no_old_bundle(self):
        self.old_bundle()
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.leftovers(), [])
        ocr = self.app / "Contents" / "Resources" / "OCR"
        self.assertTrue((ocr / "bin" / "tesseract").is_file())
        self.assertTrue((ocr / "darvis-ocr-server.py").is_file())
        self.assertEqual(self.marker_copies(), [])

    def test_build_ships_darvis_ask(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--product darvis-ask", self.swift_log.read_text())
        self.assertTrue((self.app / "Contents" / "MacOS" / "darvis-ask").is_file())

    def test_failed_codesign_leaves_no_temp_folder(self):
        self.old_bundle()
        result = self.build(FAKE_CODESIGN_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("stand-in codesign failure", result.stderr)
        self.assertEqual(self.leftovers(), [])

    def test_guest_build_leaves_no_temp_folder(self):
        result = self.build(DARVIS_PROFILE="guest")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.leftovers(), [])

    def test_empty_tesseract_input_leaves_the_app_untouched(self):
        self.old_bundle()
        before = self.app_files()
        result = self.build(DARVIS_TESSERACT="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DARVIS_TESSERACT", result.stderr)
        self.assertTrue((self.app / "Contents" / "Resources" / "OCR" / MARKER).is_file())
        self.assertFalse((self.app / "Contents" / "MacOS").exists())
        self.assertEqual(self.app_files(), before)
        self.assertFalse(self.swift_log.exists(), "swift ran before the refusal")
        self.assertEqual(self.leftovers(), [])


if __name__ == "__main__":
    unittest.main()
