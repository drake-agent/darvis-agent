"""W01 release manifest (FR-163): scripts/release_manifest.py writer and scripts/v2-baseline.py comparison."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from scripts import release_manifest

ROOT = Path(__file__).resolve().parents[2]
WRITER = ROOT / "scripts" / "release_manifest.py"
FIXTURES = Path(__file__).parent / "fixtures" / "release_manifest"
STORES = ["src/Sources/DarvisCore/TaskStore.swift", "src/Sources/DarvisCore/SwarmStore.swift",
          "src/Sources/DarvisCore/CallJobPool.swift"]
FIELDS = {"source.commit", "source.dirty", "schema.fingerprint", "runtime.swift", "bundle.id", "channel"}
SWIFT = "swift-driver version: 1.0 Apple Swift version 6.3 (test)"

_spec = importlib.util.spec_from_file_location("v2_baseline", ROOT / "scripts" / "v2-baseline.py")
baseline = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(baseline)


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@example.com",
                                    "-c", "commit.gpgsign=false", *args], text=True).strip()


def make_repo(root):
    repo = Path(root) / "repo"
    for path in STORES:
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text("// " + path + "\n")
    (repo / "README.md").write_text("darvis\n")
    git(repo.parent, "init", "-q", str(repo))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "init")
    return repo


def make_app(root, bundle_id="app.darvis", guest=False):
    app = Path(root) / "out" / "Darvis.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir(parents=True)
    (app / "Contents/MacOS/darvis").write_bytes(b"binary")
    info = {"CFBundleExecutable": "darvis", "CFBundleIdentifier": bundle_id,
            "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "202610251200"}
    if guest:
        info["DarvisProfile"] = "guest"
    with (app / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump(info, stream)
    return app


def manifest_path(app):
    return app / "Contents/Resources/release-manifest.json"


def run_writer(*args, cwd=None):
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=tempfile.gettempdir())
    return subprocess.run([sys.executable, str(WRITER), "write", *map(str, args)], capture_output=True, text=True,
                          cwd=cwd, env=env)


class WriterCases(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = make_repo(self.tmp.name)
        self.app = make_app(self.tmp.name)

    def write(self, profile="alex"):
        result = run_writer(self.app, "--profile", profile, "--repo", self.repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        text = manifest_path(self.app).read_text(encoding="utf-8")
        data = json.loads(text)
        self.assertEqual(text, json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
        return data

    def test_1_write_keys_commit_dirty_and_fingerprint(self):
        data = self.write()
        self.assertEqual(set(data), {"manifest_version", "source", "schema", "runtime", "bundle", "channel", "built_at"})
        self.assertEqual(data["manifest_version"], 1)
        self.assertEqual(set(data["source"]), {"commit", "branch", "dirty"})
        self.assertEqual(data["source"]["commit"], git(self.repo, "rev-parse", "HEAD"))
        self.assertRegex(data["source"]["commit"], r"^[0-9a-f]{40}$")
        self.assertEqual(data["source"]["branch"], git(self.repo, "branch", "--show-current"))
        self.assertIs(data["source"]["dirty"], False)
        self.assertEqual(set(data["schema"]), {"files", "fingerprint"})
        self.assertEqual(set(data["schema"]["files"]), set(STORES))
        for path, blob in data["schema"]["files"].items():
            self.assertEqual(blob, git(self.repo, "hash-object", path))
        self.assertRegex(data["schema"]["fingerprint"], r"^[0-9a-f]{64}$")
        self.assertEqual(set(data["runtime"]), {"swift", "agent_runtimes"})
        self.assertEqual(data["runtime"]["agent_runtimes"], "unverified: no RuntimeAdapter before W07")
        self.assertEqual(data["bundle"], {"id": "app.darvis", "version": "0.1.0", "build": "202610251200"})
        self.assertEqual(data["channel"], "alex-local")
        self.assertRegex(data["built_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d")

        (self.repo / "README.md").write_text("changed\n")
        touched = self.write()
        self.assertIs(touched["source"]["dirty"], True)
        self.assertEqual(touched["schema"]["fingerprint"], data["schema"]["fingerprint"])

        (self.repo / STORES[0]).write_text("// new task store format\n")
        changed = self.write()
        self.assertNotEqual(changed["schema"]["fingerprint"], data["schema"]["fingerprint"])

    def test_2_write_outside_git_exits_1_and_writes_nothing(self):
        plain = Path(self.tmp.name) / "plain"
        for path in STORES:
            (plain / path).parent.mkdir(parents=True, exist_ok=True)
            (plain / path).write_text("x\n")
        result = run_writer(self.app, "--profile", "alex", "--repo", plain)
        self.assertEqual(result.returncode, 1)
        self.assertFalse(manifest_path(self.app).exists())

    def test_2b_export_nested_in_another_checkout_exits_1(self):
        nested = self.repo / "build" / "x-install" / "source"
        for path in STORES:
            (nested / path).parent.mkdir(parents=True, exist_ok=True)
            (nested / path).write_text("x\n")
        result = run_writer(self.app, "--profile", "alex", "--repo", nested)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not the top of a git work tree", result.stderr)
        self.assertFalse(manifest_path(self.app).exists())

    def test_2c_detached_worktree_records_its_own_commit(self):
        first = git(self.repo, "rev-parse", "HEAD")
        (self.repo / "README.md").write_text("ahead\n")
        git(self.repo, "commit", "-q", "-am", "ahead")
        tree = Path(self.tmp.name) / "wt"
        git(self.repo, "worktree", "add", "-q", "--detach", str(tree), first)
        result = run_writer(self.app, "--profile", "alex", "--repo", tree)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(manifest_path(self.app).read_text(encoding="utf-8"))
        self.assertEqual(data["source"]["commit"], first)
        self.assertIsNone(data["source"]["branch"])

    def test_3_guest_profile_channel(self):
        self.assertEqual(self.write("guest")["channel"], "guest")

    def test_3b_stable_profile_channel(self):
        data = self.write("stable")
        self.assertEqual(data["channel"], "stable")
        self.assertEqual(data["bundle"]["id"], "app.darvis")


class BaselineCases(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = make_repo(self.tmp.name)
        self.app = make_app(self.tmp.name)
        patcher = mock.patch.object(baseline.release_manifest, "swift_version", return_value=SWIFT)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.signature_ok = True
        patcher = mock.patch.object(baseline, "codesign_verify", side_effect=lambda app: self.signature_ok)
        patcher.start()
        self.addCleanup(patcher.stop)

    def write_manifest(self, profile="alex"):
        baseline.release_manifest.write(self.app, profile, self.repo)

    def run_baseline(self, *extra, env=None):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), mock.patch.dict(os.environ, env or {}):
            code = baseline.main(["--app", str(self.app), "--source", str(self.repo), *extra])
        return code, json.loads(out.getvalue()), out.getvalue()

    def states(self, report):
        fields = report["release_manifest"]["fields"]
        self.assertEqual(set(fields), FIELDS)
        return {name: field["state"] for name, field in fields.items()}

    def test_4_matching_manifest_is_all_same(self):
        self.write_manifest()
        code, report, _ = self.run_baseline()
        self.assertEqual(code, 0)
        self.assertEqual(report["release_manifest"]["status"], "observed")
        self.assertEqual(set(self.states(report).values()), {"same"})
        self.assertEqual(report["installed_mac"]["source_binding"], "signed_release_manifest")
        self.assertEqual(report["installed_mac"]["source_commit"], git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(report["source"]["commit"], git(self.repo, "rev-parse", "HEAD"))
        for key in ("observed_at", "source", "installed_mac", "iphone", "runtime", "data"):
            self.assertIn(key, report)

    def test_4b_stable_manifest_compares_as_stable(self):
        self.write_manifest("stable")
        code, report, _ = self.run_baseline()
        self.assertEqual(code, 0)
        self.assertEqual(report["release_manifest"]["profile"], "stable")
        self.assertEqual(set(self.states(report).values()), {"same"})

    def test_5_checkout_one_commit_ahead_is_different_exit_3(self):
        self.write_manifest()
        (self.repo / "README.md").write_text("ahead\n")
        git(self.repo, "commit", "-q", "-am", "ahead")
        code, report, _ = self.run_baseline()
        self.assertEqual(code, 3)
        field = report["release_manifest"]["fields"]["source.commit"]
        self.assertEqual(field["state"], "different")
        self.assertEqual(field["source"], git(self.repo, "rev-parse", "HEAD"))
        self.assertNotEqual(field["installed"], field["source"])

    def test_6_bad_signature_makes_every_field_unverified(self):
        self.write_manifest()
        self.signature_ok = False
        code, report, _ = self.run_baseline()
        self.assertEqual(code, 0)
        self.assertEqual(set(self.states(report).values()), {"unverified"})
        reasons = {field["reason"] for field in report["release_manifest"]["fields"].values()}
        self.assertEqual(reasons, {"manifest_signature_invalid"})
        self.assertNotEqual(report["installed_mac"]["source_binding"], "signed_release_manifest")
        self.assertIsNone(report["installed_mac"]["source_commit"])

    def test_7_no_manifest_is_missing_never_same(self):
        code, report, _ = self.run_baseline()
        self.assertEqual(code, 0)
        self.assertEqual(report["release_manifest"]["status"], "missing")
        self.assertEqual(set(self.states(report).values()), {"unverified"})
        reasons = {field["reason"] for field in report["release_manifest"]["fields"].values()}
        self.assertEqual(reasons, {"no_release_manifest_in_bundle"})

    def test_8_manifest_version_2_is_invalid(self):
        self.write_manifest()
        data = json.loads(manifest_path(self.app).read_text())
        data["manifest_version"] = 2
        manifest_path(self.app).write_text(json.dumps(data))
        code, report, _ = self.run_baseline()
        self.assertEqual(report["release_manifest"]["status"], "invalid")
        self.assertEqual(set(self.states(report).values()), {"unverified"})
        reasons = {field["reason"] for field in report["release_manifest"]["fields"].values()}
        self.assertEqual(reasons, {"release_manifest_invalid"})
        self.assertEqual(code, 0)

    def test_9_expected_binary_mismatch_still_exits_2(self):
        self.write_manifest()
        (self.repo / "README.md").write_text("ahead\n")
        git(self.repo, "commit", "-q", "-am", "ahead")
        code, report, _ = self.run_baseline("--expect-binary-sha256", "0" * 64)
        self.assertEqual(code, 2)
        self.assertIs(report["installed_mac"]["expected_binary_match"], False)
        self.assertEqual(report["release_manifest"]["fields"]["source.commit"]["state"], "different")

    def test_10_iphone_lists_devices_without_identifiers_and_tolerates_failure(self):
        self.write_manifest()
        fake = shlex.join([sys.executable, str(FIXTURES / "fake_devicectl.py")])
        code, report, text = self.run_baseline("--iphone", env={"DARVIS_DEVICECTL": fake})
        self.assertEqual(code, 0)
        self.assertEqual(report["iphone"]["status"], "observed")
        self.assertEqual(report["iphone"]["devices"],
                         [{"name": "iPhone (redacted)", "version": "0.1.0", "build": "202610211959"}])
        self.assertEqual(report["iphone"]["source_binding"], "unverified: iphone bundle has no manifest")
        for secret in ("FAKEUDID", "FAKE-CORE-DEVICE-ID", "FAKE-CONTAINER-UUID"):
            self.assertNotIn(secret, text)

        for broken in ("/usr/bin/false", str(Path(self.tmp.name) / "no-such-devicectl")):
            code, report, _ = self.run_baseline("--iphone", env={"DARVIS_DEVICECTL": broken})
            self.assertEqual(code, 0)
            self.assertEqual(report["iphone"]["status"], "unverified")
            self.assertTrue(report["iphone"]["reason"])


class BuildScriptCase(unittest.TestCase):
    def test_11_writer_runs_after_plist_edits_and_before_first_codesign(self):
        lines = (ROOT / "scripts" / "build-mac.sh").read_text().splitlines()
        last_plist = max(i for i, line in enumerate(lines) if "PlistBuddy" in line)
        first_sign = min(i for i, line in enumerate(lines) if "codesign --force" in line)
        writers = [i for i, line in enumerate(lines) if "release_manifest.py" in line and " write " in line]
        self.assertEqual(len(writers), 1)
        self.assertLess(last_plist, writers[0])
        self.assertLess(writers[0], first_sign)
        self.assertIn('--repo "$darvis_root"', lines[writers[0]])

    def test_12_release_prepare_builds_the_stable_channel(self):
        text = (ROOT / "scripts" / "build-release.sh").read_text()
        self.assertIn("DARVIS_RELEASE_CHANNEL=stable", text)
        self.assertIn('manifest_profile="stable"', (ROOT / "scripts" / "build-mac.sh").read_text())


if __name__ == "__main__":
    unittest.main()
