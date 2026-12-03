"""Review pass 1 (Codex sol): a device list that succeeds while every app query fails is not an observation."""
import os
from pathlib import Path
import shlex
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from scripts.tests.test_release_manifest import FIXTURES, baseline


class AppQueryFailure(unittest.TestCase):
    def test_every_app_query_failing_is_unverified(self):
        with tempfile.TemporaryDirectory() as tmp:
            for name in ("devicectl-list-devices.json", "devicectl-info-apps.json", "fake_devicectl.py"):
                shutil.copyfile(FIXTURES / name, Path(tmp) / name)
            listed = Path(tmp) / "devicectl-list-devices.json"
            listed.write_text(listed.read_text().replace('"FAKE-CORE-DEVICE-ID-A001"', '"FAKE-CORE-DEVICE-ID-OTHER"'))
            fake = shlex.join([sys.executable, str(Path(tmp) / "fake_devicectl.py")])
            with mock.patch.dict(os.environ, {"DARVIS_DEVICECTL": fake}):
                result = baseline.observe_iphone()
        self.assertEqual(result["status"], "unverified")
        self.assertEqual(result["reason"], "app_query_failed: devicectl_failed: exit 1")
        self.assertNotIn("devices", result)


if __name__ == "__main__":
    unittest.main()
