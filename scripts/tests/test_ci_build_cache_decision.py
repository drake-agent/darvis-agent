"""Tests for scripts/ci-build-cache-decision.sh, the reuse-or-cold rule of both CI build steps.

Run from the repo root: python3 -m unittest scripts.tests.test_ci_build_cache_decision
Each test drives the script on its own temp folder; no network.
"""

import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci-build-cache-decision.sh"
WANT = "swift-driver version: 1.0 Apple Swift version 6.2 | /Applications/Xcode_26.app/Contents/Developer"
REUSE, COLD = 0, 1


class CacheDecisionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ci-cache-decision-"))
        self.cache_root = self.tmp / "cache"
        self.scratch = self.cache_root / "build"
        self.cache_root.mkdir()
        (self.cache_root / "toolchain").write_text(WANT + "\n")

    def tearDown(self):
        for root, dirs, _ in os.walk(self.tmp):
            for d in dirs:
                os.chmod(os.path.join(root, d), stat.S_IRWXU)
        shutil.rmtree(self.tmp)

    def kept_folder(self):
        (self.scratch / "debug").mkdir(parents=True)
        (self.scratch / "debug" / "darvis.o").write_bytes(b"x" * 4096)

    def fake_du(self, size_mb):
        """Put a `du` on PATH that reports size_mb for any folder, standing in for a huge build folder."""
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir(exist_ok=True)
        du = bin_dir / "du"
        du.write_text(f'#!/bin/sh\nfor a; do last="$a"; done\nprintf "%s\\t%s\\n" "{size_mb}" "$last"\n')
        du.chmod(0o755)
        return str(bin_dir) + os.pathsep + os.environ["PATH"]

    def decide(self, clean_build="false", want=WANT, path=None):
        env = dict(os.environ)
        if path:
            env["PATH"] = path
        r = subprocess.run(
            ["bash", str(SCRIPT), clean_build, str(self.cache_root), want],
            capture_output=True, text=True, env=env, timeout=30,
        )
        return r.returncode, r.stdout.strip()

    @unittest.skipIf(os.geteuid() == 0, "root reads a chmod 000 folder; run as the normal Studio or MacBook user")
    def test_unreadable_subfolder_builds_cold(self):
        self.kept_folder()
        locked = self.scratch / "debug" / "locked"
        locked.mkdir()
        (locked / "big.o").write_bytes(b"x" * 4096)
        locked.chmod(0)
        rc, out = self.decide()
        self.assertEqual(rc, COLD, out)
        self.assertIn("size check failed", out)

    def test_small_readable_folder_is_reused(self):
        self.kept_folder()
        rc, out = self.decide()
        self.assertEqual(rc, REUSE, out)
        self.assertRegex(out, r"^reusing build folder \(\d+ MB\)$")

    def test_oversized_folder_builds_cold(self):
        self.kept_folder()
        rc, out = self.decide(path=self.fake_du(8193))
        self.assertEqual((rc, out), (COLD, "build folder is 8193 MB (> 8 GB): cold build"))
        rc, out = self.decide(path=self.fake_du(8192))
        self.assertEqual((rc, out), (REUSE, "reusing build folder (8192 MB)"))

    def test_toolchain_change_builds_cold(self):
        self.kept_folder()
        rc, out = self.decide(want=WANT.replace("6.2", "6.3"))
        self.assertEqual((rc, out), (COLD, "toolchain changed: cold build"))

    def test_clean_build_flag_builds_cold(self):
        self.kept_folder()
        rc, out = self.decide(clean_build="true", path=self.fake_du("garbage"))
        self.assertEqual((rc, out), (COLD, "clean_build input: cold build"))

    def test_missing_folder_takes_todays_path(self):
        rc, out = self.decide()
        self.assertEqual((rc, out), (REUSE, "reusing build folder (0 MB)"))
        self.assertFalse(self.scratch.exists())


if __name__ == "__main__":
    unittest.main()
