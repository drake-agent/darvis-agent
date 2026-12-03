"""scripts/prepare-chrome-bridge.py: the operator's native-messaging registration for the Chrome extension.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_prepare_chrome_bridge.py' -v

The script finds its repo from its own path, so each case runs a copy under a temp root with a fake
build/Darvis.app and HOME pointed at a temp folder: the real Chrome settings and this checkout's build/ are never touched.
The temp root is resolved first (macOS TMPDIR /var/folders is a symlink to /private/var/folders and the script prints
resolved paths). An explicit --app lives outside the copy's build/, so a script that ignored the flag would point the
manifest at the default app's bridge and fail.
The manifest shape must stay equal to ChromeRegistration.manifestData (darvis-selftest --chrome-connect checks that side).
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "prepare-chrome-bridge.py"
EXTENSION_ID = "abcdefghijklmnopabcdefghijklmnop"
HOSTS = Path("Library/Application Support/Google/Chrome/NativeMessagingHosts")
NAME = "app.darvis.chrome.json"


class PrepareChromeBridge(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.root = base / "repo"
        (self.root / "scripts").mkdir(parents=True)
        shutil.copy2(SCRIPT, self.root / "scripts" / SCRIPT.name)
        self.default_bridge = self.make_bridge(self.root / "build" / "Darvis.app")
        self.app = base / "elsewhere" / "Darvis Explicit.app"
        self.bridge = self.make_bridge(self.app)
        self.home = base / "home"
        self.home.mkdir()
        self.prepared = self.root / "build" / "chrome-bridge" / NAME
        self.registered = self.home / HOSTS / NAME

    @staticmethod
    def make_bridge(app):
        bridge = app / "Contents" / "MacOS" / "darvis-chrome-bridge"
        bridge.parent.mkdir(parents=True)
        bridge.write_text("#!/bin/sh\n")
        bridge.chmod(0o755)
        return bridge

    def run_script(self, *args):
        env = {"HOME": str(self.home), "PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        return subprocess.run([sys.executable, "-I", "-B", str(self.root / "scripts" / SCRIPT.name), *args],
                              capture_output=True, encoding="utf-8", env=env, timeout=30)

    def expected(self, bridge=None):
        return {"name": "app.darvis.chrome", "description": "Darvis selected Chrome tab reader",
                "path": str((bridge or self.bridge).resolve()), "type": "stdio",
                "allowed_origins": [f"chrome-extension://{EXTENSION_ID}/"]}

    def test_prepares_the_manifest_and_leaves_chrome_alone_without_install(self):
        result = self.run_script(EXTENSION_ID, "--app", str(self.app))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.prepared.read_text()), self.expected())
        self.assertTrue(self.prepared.read_text().endswith("}\n"))
        self.assertIn(f"Prepared: {self.prepared}", result.stdout)
        self.assertIn("Chrome settings unchanged. Registration requires --install.", result.stdout)
        self.assertFalse((self.home / "Library").exists(), "no Chrome folder is created without --install")

    def test_default_app_is_the_checkout_build(self):
        result = self.run_script(EXTENSION_ID)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.prepared.read_text()), self.expected(self.default_bridge))

    def test_refuses_an_id_that_chrome_would_never_assign(self):
        for bad in ["ABCDEFGHIJKLMNOPABCDEFGHIJKLMNOP", EXTENSION_ID[:-1], EXTENSION_ID + "a",
                    "qbcdefghijklmnopabcdefghijklmnop", "", "../../../../etc/passwd"]:
            with self.subTest(bad=bad):
                result = self.run_script(bad, "--app", str(self.app), "--install")
                self.assertEqual(result.returncode, 2)
                self.assertIn("extension_id must contain 32 lowercase letters a–p", result.stderr)
                self.assertFalse(self.prepared.exists())
                self.assertFalse(self.registered.exists())

    def test_refuses_an_app_without_a_runnable_bridge(self):
        self.bridge.chmod(0o644)
        result = self.run_script(EXTENSION_ID, "--app", str(self.app), "--install")
        self.assertEqual(result.returncode, 2)
        self.assertIn("Build the Darvis Mac app first.", result.stderr)
        self.bridge.unlink()
        result = self.run_script(EXTENSION_ID, "--app", str(self.app), "--install")
        self.assertEqual(result.returncode, 2)
        self.assertIn("Build the Darvis Mac app first.", result.stderr)
        self.assertFalse(self.prepared.exists())
        self.assertFalse(self.registered.exists())

    def test_install_registers_the_same_manifest(self):
        result = self.run_script(EXTENSION_ID, "--app", str(self.app), "--install")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.registered.read_text()), self.expected())
        self.assertEqual(self.registered.read_text(), self.prepared.read_text())
        self.assertIn(f"Registered: {self.registered}", result.stdout)
        self.assertNotIn("Previous registration", result.stdout)
        self.assertEqual([p.name for p in self.registered.parent.iterdir()], [NAME], "no temporary file is left behind")

    def test_install_keeps_a_copy_of_the_previous_registration(self):
        self.registered.parent.mkdir(parents=True)
        previous = '{"name": "app.darvis.chrome", "path": "/old/darvis-chrome-bridge"}\n'
        self.registered.write_text(previous)
        result = self.run_script(EXTENSION_ID, "--app", str(self.app), "--install")
        self.assertEqual(result.returncode, 0, result.stderr)
        backups = sorted(self.prepared.parent.glob("previous-*.json"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), previous, "the old registration can be put back by hand")
        self.assertIn(f"Previous registration: {backups[0]}", result.stdout)
        self.assertEqual(json.loads(self.registered.read_text()), self.expected())

    def test_install_refuses_to_replace_a_symlink(self):
        self.registered.parent.mkdir(parents=True)
        elsewhere = self.home / "elsewhere.json"
        elsewhere.write_text("keep me\n")
        self.registered.symlink_to(elsewhere)
        result = self.run_script(EXTENSION_ID, "--app", str(self.app), "--install")
        self.assertEqual(result.returncode, 2)
        self.assertIn("Refusing to replace a symlink.", result.stderr)
        self.assertTrue(self.registered.is_symlink())
        self.assertEqual(elsewhere.read_text(), "keep me\n", "the symlink's target is not written")


if __name__ == "__main__":
    unittest.main()
