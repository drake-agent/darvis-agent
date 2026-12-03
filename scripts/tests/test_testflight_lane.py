"""Gate tests for the iPhone TestFlight lane (scripts/testflight-ios.sh, card darvis.t-iphone-testflight-internal-release-lane).

xcodebuild, the signed-IPA checker and the uploader are stubs; HOME, TMPDIR and the output folder are a temp dir.
No real build, no real key, nothing uploaded. Run: python3 -m unittest discover -s scripts/tests -p 'test_testflight*.py' -v
"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import stat
import subprocess
import sys
import tempfile
import time
import types
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "testflight-ios.sh"
CHECKER = ROOT / "scripts" / "ios-ipa-evidence.py"
MARKER = "FAKE-P8-MARKER-7f3a9c-not-a-key"
ASC = ("ASC_API_KEY_P8", "ASC_API_KEY_ID", "ASC_API_ISSUER_ID")

XCODEBUILD_STUB = r'''
import json, os, plistlib, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ["STUB_XCODEBUILD_LOG"], "a") as log:
    log.write(json.dumps({"args": args, "asc_seen": [k for k in os.environ if k.startswith("ASC_")]}) + "\n")
def value(flag):
    return args[args.index(flag) + 1]
if "archive" in args:
    build = next(a.split("=", 1)[1] for a in args if a.startswith("CURRENT_PROJECT_VERSION="))
    app = Path(value("-archivePath")) / "Products" / "Applications" / "Darvis.app"
    widget = app / "PlugIns" / "DarvisWidgets.appex"
    widget.mkdir(parents=True)
    for bundle, ident, version in ((app, "app.darvis.phone", os.environ.get("STUB_APP_VERSION", "1.0")),
                                   (widget, "app.darvis.phone.widgets", os.environ.get("STUB_WIDGET_VERSION", "1.0"))):
        with open(bundle / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleIdentifier": ident, "CFBundleShortVersionString": version,
                           "CFBundleVersion": os.environ.get("STUB_WIDGET_BUILD", build) if bundle == widget else build}, f)
elif "-exportArchive" in args:
    out = Path(value("-exportPath"))
    out.mkdir(parents=True)
    (out / "Darvis.ipa").write_bytes(b"fake ipa " + os.urandom(16))
'''

CHECKER_STUB = r'''
import hashlib, json, os, sys
path = sys.argv[1]
report = {"path": path, "passed": True, "errors": [], "version": "1.0", "build": sys.argv[sys.argv.index("--build") + 1]}
if path.endswith(".ipa"):
    report["ipa_sha256"] = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if os.environ.get("STUB_IPA_CHECK_FAILS"):
        report.update(passed=False, errors=["widget signed by 'Apple Development: x', not a distribution certificate"])
print(json.dumps(report))
sys.exit(0 if report["passed"] else 1)
'''

UPLOADER_STUB = r'''
import json, os, stat, sys, time
from pathlib import Path
args = sys.argv[1:]
key_id = args[args.index("--apiKey") + 1]
keydir = Path(os.environ.get("API_PRIVATE_KEYS_DIR", "/nonexistent"))
keyfile = keydir / ("AuthKey_%s.p8" % key_id)
record = {"args": args, "keydir": str(keydir), "key_exists": keyfile.is_file(), "pid": os.getpid(), "ppid": os.getppid()}
if keyfile.is_file():
    record["file_mode"] = oct(stat.S_IMODE(keyfile.stat().st_mode))
    record["dir_mode"] = oct(stat.S_IMODE(keydir.stat().st_mode))
    record["key_matches"] = keyfile.read_text().strip() == os.environ.get("STUB_EXPECT_KEY", "")
with open(os.environ["STUB_UPLOAD_LOG"], "a") as log:
    log.write(json.dumps(record) + "\n")
if os.environ.get("STUB_UPLOAD_SLEEP"):
    Path(os.environ["STUB_UPLOAD_STARTED"]).write_text("started")
    time.sleep(float(os.environ["STUB_UPLOAD_SLEEP"]))
sys.exit(int(os.environ.get("STUB_UPLOAD_EXIT", "0")))
'''


def write_stub(path, body):
    path.write_text("#!%s\n%s" % (sys.executable, body))
    path.chmod(0o755)
    return path


class LaneCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="testflight-lane-"))
        self.addCleanup(subprocess.run, ["rm", "-rf", str(self.tmp)])
        for name in ("home", "tmp", "out", "stubs"):
            (self.tmp / name).mkdir()
        stubs = self.tmp / "stubs"
        self.xcodebuild_log = self.tmp / "xcodebuild.jsonl"
        self.upload_log = self.tmp / "upload.jsonl"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("ASC_", "DARVIS_", "STUB_"))}
        self.env.update(
            HOME=str(self.tmp / "home"), TMPDIR=str(self.tmp / "tmp"), DARVIS_TESTFLIGHT_OUT=str(self.tmp / "out"),
            DARVIS_HEAVY_HELD="1",
            DARVIS_XCODEBUILD=str(write_stub(stubs / "xcodebuild", XCODEBUILD_STUB)),
            DARVIS_TESTFLIGHT_UPLOADER=str(write_stub(stubs / "uploader", UPLOADER_STUB)),
            STUB_XCODEBUILD_LOG=str(self.xcodebuild_log), STUB_UPLOAD_LOG=str(self.upload_log),
            STUB_EXPECT_KEY=MARKER)
        self.signed_checker = str(write_stub(stubs / "checker", CHECKER_STUB))

    def run_lane(self, *args, signed=True, **env):
        full = dict(self.env, **env)
        if signed:
            full["DARVIS_TESTFLIGHT_CHECKER"] = self.signed_checker
        return subprocess.run(["bash", str(SCRIPT), *args], env=full, capture_output=True, text=True, timeout=60)

    def ok_file(self, text):
        path = self.tmp / "home" / ".darvis-release" / "testflight-upload-ok"
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)

    def asc(self, **override):
        values = {"ASC_API_KEY_P8": MARKER, "ASC_API_KEY_ID": "ABC123XYZ9", "ASC_API_ISSUER_ID": "issuer-0001"}
        values.update(override)
        return {k: v for k, v in values.items() if v is not None}

    def lines(self, path):
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def xcodebuild_calls(self):
        return self.lines(self.xcodebuild_log)

    def uploads(self):
        return self.lines(self.upload_log)

    def leftover_keys(self):
        return sorted(str(p) for p in (self.tmp / "tmp").rglob("*")) + \
            sorted(str(p) for p in self.tmp.rglob("AuthKey_*"))

    def stop_lines(self, result):
        return [l for l in (result.stdout + result.stderr).splitlines() if l.startswith("STOP before upload:")]


class TestFlightLane(LaneCase):
    def test_01_no_upload_stops_once_and_exits_0(self):
        for args in (("--unsigned", "--build-number", "3"), ("--export", "--build-number", "4")):
            result = self.run_lane(*args, signed="--unsigned" not in args)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(len(self.stop_lines(result)), 1, result.stdout)
        self.assertEqual(self.uploads(), [])
        archive_calls = [c for c in self.xcodebuild_calls() if "archive" in c["args"]]
        self.assertIn("CODE_SIGNING_ALLOWED=NO", archive_calls[0]["args"])
        self.assertIn("CURRENT_PROJECT_VERSION=3", archive_calls[0]["args"])
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", archive_calls[1]["args"])
        self.assertIn("DEVELOPMENT_TEAM=TEAMID0000", archive_calls[1]["args"])
        self.assertEqual(sum("-exportArchive" in c["args"] for c in self.xcodebuild_calls()), 1)

    def test_02_upload_without_ok_file_stops(self):
        result = self.run_lane("--export", "--upload", "--build-number", "5", **self.asc())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("testflight-upload-ok", "\n".join(self.stop_lines(result)))
        self.assertIn("missing", "\n".join(self.stop_lines(result)))
        self.assertEqual(self.uploads(), [])

    def test_03_ok_file_for_other_version_or_build_stops(self):
        for text in ("1.0 (41)\n", "0.9.0 (42)\n", "1.0 (42) \n", "1.0(42)\n"):
            self.ok_file(text)
            result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
            self.assertNotEqual(result.returncode, 0, text)
            self.assertTrue(self.stop_lines(result), result.stdout)
        self.assertEqual(self.uploads(), [])

    def test_04_missing_or_empty_asc_variable_stops_by_name(self):
        self.ok_file("1.0 (42)\n")
        for name in ASC:
            for value in (None, ""):
                result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc(**{name: value}))
                output = result.stdout + result.stderr
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, "\n".join(self.stop_lines(result)))
                self.assertNotIn(MARKER, output)
        self.assertEqual(self.uploads(), [])

    def test_05_full_gate_uploads_once_with_private_key_then_removes_it(self):
        self.ok_file("1.0 (42)\n")
        result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        uploads = self.uploads()
        self.assertEqual(len(uploads), 1)
        self.assertTrue(uploads[0]["key_exists"])
        self.assertTrue(uploads[0]["key_matches"])
        self.assertEqual(uploads[0]["file_mode"], "0o600")
        self.assertEqual(uploads[0]["dir_mode"], "0o700")
        self.assertFalse(Path(uploads[0]["keydir"]).exists())
        self.assertEqual(self.leftover_keys(), [])
        self.assertNotIn(MARKER, result.stdout + result.stderr)
        self.assertNotIn(MARKER, json.dumps(uploads[0]["args"]))
        self.assertTrue(all(c["asc_seen"] == [] for c in self.xcodebuild_calls()))

    def test_05b_auto_internal_uploads_without_ok_file(self):
        for flag, env in ((("--auto-internal",), {}), ((), {"DARVIS_TESTFLIGHT_AUTO": "1"})):
            with self.subTest(flag=flag, env=env):
                self.upload_log.unlink() if self.upload_log.exists() else None
                build = "43" if flag else "44"
                result = self.run_lane("--export", "--upload", *flag, "--build-number", build, **env, **self.asc())
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("Auto-internal", result.stdout)
                uploads = self.uploads()
                self.assertEqual(len(uploads), 1)
                self.assertTrue(uploads[0]["key_matches"])
                self.assertEqual(uploads[0]["file_mode"], "0o600")
                self.assertFalse(Path(uploads[0]["keydir"]).exists())
                self.assertEqual(self.leftover_keys(), [])
                self.assertNotIn(MARKER, result.stdout + result.stderr)
        self.assertFalse((self.tmp / "home" / ".darvis-release" / "testflight-upload-ok").exists())

    def test_05c_no_key_uploads_through_the_xcode_account(self):
        result = self.run_lane("--export", "--upload", "--auto-internal", "--build-number", "45")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.uploads(), [], "altool ran without a key")
        exports = [c["args"] for c in self.xcodebuild_calls() if "-exportArchive" in c["args"]]
        self.assertEqual(len(exports), 2)
        upload = exports[1]
        self.assertTrue(upload[upload.index("-exportOptionsPlist") + 1].endswith("ExportOptions-TestFlight-Upload.plist"))
        self.assertIn("-allowProvisioningUpdates", upload)
        self.assertIn("Xcode account", result.stdout)
        with open(ROOT / "scripts" / "ExportOptions-TestFlight-Upload.plist", "rb") as f:
            self.assertEqual(plistlib.load(f)["destination"], "upload")

    def test_05c2_partial_key_env_stops_by_name(self):
        for name in ASC:
            result = self.run_lane("--export", "--upload", "--auto-internal", "--build-number", "45",
                                   **self.asc(**{name: None}))
            self.assertNotEqual(result.returncode, 0)
            stop = "\n".join(self.stop_lines(result))
            self.assertIn(name, stop)
            self.assertIn("estate-secret-courier", stop)
            self.assertNotIn(MARKER, result.stdout + result.stderr)
        self.assertEqual(self.uploads(), [])

    def test_05c3_sha_pin_refuses_the_xcode_account_upload(self):
        self.ok_file("1.0 (47)\n")
        self.run_lane("--export", "--build-number", "47")
        sha = hashlib.sha256((self.tmp / "out" / "47" / "export" / "Darvis.ipa").read_bytes()).hexdigest()
        self.ok_file("1.0 (47)\nsha256 %s\n" % sha)
        result = self.run_lane("--export", "--upload", "--build-number", "47")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pins sha256", "\n".join(self.stop_lines(result)))

    def test_05d_auto_internal_without_upload_is_refused(self):
        result = self.run_lane("--export", "--auto-internal", "--build-number", "46")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.xcodebuild_calls(), [])

    def test_06_failed_upload_exits_nonzero_and_removes_key(self):
        self.ok_file("1.0 (42)\n")
        result = self.run_lane("--export", "--upload", "--build-number", "42", STUB_UPLOAD_EXIT="9", **self.asc())
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.uploads()), 1)
        self.assertFalse(Path(self.uploads()[0]["keydir"]).exists())
        self.assertEqual(self.leftover_keys(), [])
        self.assertNotIn(MARKER, result.stdout + result.stderr)

    def test_07_sigterm_during_upload_removes_key(self):
        self.ok_file("1.0 (42)\n")
        started = self.tmp / "started"
        env = dict(self.env, DARVIS_TESTFLIGHT_CHECKER=self.signed_checker, STUB_UPLOAD_SLEEP="30",
                   STUB_UPLOAD_STARTED=str(started), **self.asc())
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            started.unlink(missing_ok=True)
            subprocess.run(["rm", "-rf", str(self.tmp / "out")])
            proc = subprocess.Popen(["bash", str(SCRIPT), "--export", "--upload", "--build-number", "42"], env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
            try:
                deadline = time.time() + 20
                while not started.exists() and time.time() < deadline:
                    time.sleep(0.05)
                self.assertTrue(started.exists(), "uploader stub never started")
                self.assertNotEqual(self.leftover_keys(), [], "key should exist while the upload runs")
                start = time.time()
                proc.send_signal(sig)
                out, err = proc.communicate(timeout=10)
                self.assertLess(time.time() - start, 5, "trap waited for the upload to end")
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(self.leftover_keys(), [], sig)
                self.assertNotIn(MARKER, out + err)
            finally:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def test_08_upload_with_unsigned_is_refused_before_anything(self):
        self.ok_file("1.0 (1)\n")
        for args in (("--upload", "--unsigned", "--build-number", "1"),
                     ("--export", "--upload", "--unsigned", "--build-number", "1")):
            result = self.run_lane(*args, signed=False, **self.asc())
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(self.stop_lines(result), result.stdout)
            self.assertNotIn(MARKER, result.stdout + result.stderr)
        self.assertEqual(self.xcodebuild_calls(), [])
        self.assertEqual(self.uploads(), [])
        self.assertEqual(self.leftover_keys(), [])

    def test_09_archive_check_rejects_wrong_or_mismatched_versions(self):
        cases = ({"STUB_WIDGET_VERSION": "0.1.0"}, {"STUB_APP_VERSION": "2.0.0", "STUB_WIDGET_VERSION": "2.0.0"},
                 {"STUB_APP_VERSION": "0.1.0"}, {"STUB_WIDGET_BUILD": "1"})
        for number, env in enumerate(cases, start=10):
            result = self.run_lane("--unsigned", "--build-number", str(number), signed=False, **env)
            self.assertNotEqual(result.returncode, 0, env)
            self.assertTrue(any(l.startswith("ARCHIVE CHECK FAILED:") for l in result.stderr.splitlines()),
                            result.stderr)
            self.assertEqual(self.stop_lines(result), [])
        good = self.run_lane("--unsigned", "--build-number", "20", signed=False)
        self.assertEqual(good.returncode, 0, good.stderr)

    def test_09b_ipa_checker_rejects_wrong_version(self):
        app = self.tmp / "Payload" / "Darvis.app"
        (app / "PlugIns" / "DarvisWidgets.appex").mkdir(parents=True)
        for bundle, ident, version in ((app, "app.darvis.phone", "2.0.0"),
                                       (app / "PlugIns" / "DarvisWidgets.appex", "app.darvis.phone.widgets", "2.0.0")):
            with open(bundle / "Info.plist", "wb") as f:
                plistlib.dump({"CFBundleIdentifier": ident, "CFBundleShortVersionString": version,
                               "CFBundleVersion": "7"}, f)
        import importlib.util
        spec = importlib.util.spec_from_file_location("ios_ipa_evidence", CHECKER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        errors = module.version_errors(app, "app.darvis.phone", "1.0", "7")
        self.assertEqual(len(errors), 2, errors)
        self.assertEqual(module.version_errors(app, "app.darvis.phone", "2.0.0", "7"), [])

    def test_10_bad_build_number_refused_before_building(self):
        for args in ((), ("--build-number",), ("--build-number", "0"), ("--build-number", "abc"),
                     ("--build-number", "-3"), ("--build-number", "1.5"), ("--build-number", "007"),
                     ("--build-number=",)):
            result = self.run_lane("--unsigned", *args, signed=False)
            self.assertNotEqual(result.returncode, 0, args)
            self.assertIn("REFUSED:", result.stderr, args)
        self.assertEqual(self.xcodebuild_calls(), [])

    def test_11_upload_reuses_the_approved_ipa_without_rebuilding(self):
        first = self.run_lane("--export", "--build-number", "42")
        self.assertEqual(first.returncode, 0, first.stderr)
        sha = next(l.split()[-1] for l in first.stdout.splitlines() if l.startswith("IPA sha256:"))
        builds_before = len(self.xcodebuild_calls())
        self.ok_file("1.0 (42)\nsha256 %s\n" % sha)
        result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(self.xcodebuild_calls()), builds_before)
        ipa = self.tmp / "out" / "42" / "export" / "Darvis.ipa"
        self.assertEqual(hashlib.sha256(ipa.read_bytes()).hexdigest(), sha)
        self.assertEqual(self.uploads()[0]["args"][self.uploads()[0]["args"].index("-f") + 1], str(ipa))

    def test_12_changed_ipa_or_other_sha_is_not_uploaded(self):
        self.assertEqual(self.run_lane("--export", "--build-number", "42").returncode, 0)
        self.ok_file("1.0 (42)\nsha256 %s\n" % ("0" * 64))
        other = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertNotEqual(other.returncode, 0)
        self.assertTrue(self.stop_lines(other))
        self.ok_file("1.0 (42)\n")
        (self.tmp / "out" / "42" / "export" / "Darvis.ipa").write_bytes(b"swapped")
        swapped = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertNotEqual(swapped.returncode, 0)
        self.assertTrue(self.stop_lines(swapped))
        self.assertEqual(self.uploads(), [])
        again = self.run_lane("--export", "--build-number", "42")
        self.assertNotEqual(again.returncode, 0)
        self.assertIn("REFUSED:", again.stderr)


HEAVY_STANDIN = """#!/bin/bash
exec lockf -k "$HOME/heavy-standin.lock" "$@"
"""


def load_checker():
    import importlib.util
    spec = importlib.util.spec_from_file_location("ios_ipa_evidence_under_test", CHECKER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


class TestFlightLaneFixes(LaneCase):
    """darvis.t-testflight-lane-reuse-and-signal-fixes: R1-R5. Each fails on the scripts before that card."""

    def test_r1_signal_under_heavy_stops_uploader_and_removes_key(self):
        heavy = self.tmp / "home" / "grokbot-build" / "bin" / "heavy"
        heavy.parent.mkdir(parents=True)
        write_stub(heavy, "").write_text(HEAVY_STANDIN)
        env = {k: v for k, v in self.env.items() if k != "DARVIS_HEAVY_HELD"}
        env["DARVIS_TESTFLIGHT_CHECKER"] = self.signed_checker
        plain = subprocess.run(["bash", str(SCRIPT), "--export", "--build-number", "4"], env=env, capture_output=True,
                               text=True, timeout=60)
        self.assertEqual(plain.returncode, 0, plain.stdout + plain.stderr)
        self.assertEqual(len(self.stop_lines(plain)), 1, plain.stdout)
        self.ok_file("1.0 (42)\n")
        started = self.tmp / "started"
        env.update(STUB_UPLOAD_SLEEP="30", STUB_UPLOAD_STARTED=str(started), **self.asc())
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            started.unlink(missing_ok=True)
            self.upload_log.unlink(missing_ok=True)
            subprocess.run(["rm", "-rf", str(self.tmp / "out" / "42")])
            out_path, err_path = self.tmp / "lane.out", self.tmp / "lane.err"
            with open(out_path, "w") as out, open(err_path, "w") as err:
                proc = subprocess.Popen(["bash", str(SCRIPT), "--export", "--upload", "--build-number", "42"], env=env,
                                        stdout=out, stderr=err, start_new_session=True)
            try:
                deadline = time.time() + 20
                while not started.exists() and time.time() < deadline:
                    time.sleep(0.05)
                self.assertTrue(started.exists(), "uploader stub never started")
                self.assertNotEqual(self.leftover_keys(), [], "key should exist while the upload runs")
                uploader = self.uploads()[0]
                start = time.time()
                proc.send_signal(sig)
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.fail("%s: the lane did not exit within 5 s" % sig)
                self.assertLess(time.time() - start, 5, sig)
                self.assertNotEqual(proc.returncode, 0, sig)
                self.assertEqual(self.leftover_keys(), [], sig)
                self.assertFalse(alive(uploader["pid"]), "%s: uploader still running" % sig)
                self.assertFalse(alive(uploader["ppid"]), "%s: the wrapped lane is still running" % sig)
                self.assertNotIn(MARKER, out_path.read_text() + err_path.read_text())
            finally:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass

    def test_r2_reuse_needs_evidence_for_this_version_and_build(self):
        self.assertEqual(self.run_lane("--export", "--build-number", "43").returncode, 0)
        src, dst = self.tmp / "out" / "43", self.tmp / "out" / "42"
        (dst / "export").mkdir(parents=True)
        (dst / "export" / "Darvis.ipa").write_bytes((src / "export" / "Darvis.ipa").read_bytes())
        (dst / "evidence.json").write_text((src / "evidence.json").read_text())
        self.ok_file("1.0 (42)\n")
        result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(self.stop_lines(result), result.stdout)
        self.assertEqual(self.uploads(), [])
        sha = hashlib.sha256((dst / "export" / "Darvis.ipa").read_bytes()).hexdigest()
        for record in ({"passed": True, "ipa_sha256": sha, "version": "0.9", "build": "42"},
                       {"passed": True, "ipa_sha256": sha, "build": "42"},
                       {"passed": "yes", "ipa_sha256": sha, "version": "1.0", "build": "42"}):
            (dst / "evidence.json").write_text(json.dumps(record))
            result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
            self.assertNotEqual(result.returncode, 0, record)
            self.assertTrue(self.stop_lines(result), record)
        self.assertEqual(self.uploads(), [])
        (dst / "evidence.json").write_text(json.dumps({"passed": True, "ipa_sha256": sha, "version": "1.0",
                                                       "build": "42"}))
        good = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self.assertEqual(len(self.uploads()), 1)

    def test_r2b_reuse_reruns_todays_ipa_checks(self):
        self.assertEqual(self.run_lane("--export", "--build-number", "42").returncode, 0)
        self.ok_file("1.0 (42)\n")
        result = self.run_lane("--export", "--upload", "--build-number", "42", STUB_IPA_CHECK_FAILS="1", **self.asc())
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(self.stop_lines(result), result.stdout)
        self.assertEqual(self.uploads(), [])
        self.assertTrue((self.tmp / "out" / "42" / "export" / "Darvis.ipa").exists())

    def test_r3_sha_pin_line_must_be_exact(self):
        self.assertEqual(self.run_lane("--export", "--build-number", "42").returncode, 0)
        sha = hashlib.sha256((self.tmp / "out" / "42" / "export" / "Darvis.ipa").read_bytes()).hexdigest()
        for text in ("1.0 (42)\nsha256\t%s\n" % sha, "1.0 (42)\nsha256  %s\n" % sha, "1.0 (42)\nsha256 %s \n" % sha,
                     "1.0 (42)\nsha256 %s\n" % ("0" * 64), "1.0 (42)\nSHA256 %s\n" % sha):
            self.ok_file(text)
            result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
            self.assertNotEqual(result.returncode, 0, repr(text))
            self.assertTrue(self.stop_lines(result), repr(text))
        self.assertEqual(self.uploads(), [])
        for text in ("1.0 (42)\nsha256 %s\n" % sha, "1.0 (42)\n", "1.0 (42)\n\n"):
            self.ok_file(text)
            result = self.run_lane("--export", "--upload", "--build-number", "42", **self.asc())
            self.assertEqual(result.returncode, 0, repr(text) + result.stdout + result.stderr)
        self.assertEqual(len(self.uploads()), 3)

    def ipa_fixture(self):
        root = self.tmp / "ipa"
        app = root / "Payload" / "Darvis.app"
        widget = app / "PlugIns" / "DarvisWidgets.appex"
        widget.mkdir(parents=True, exist_ok=True)
        for bundle, ident in ((app, "app.darvis.phone"), (widget, "app.darvis.phone.widgets")):
            with open(bundle / "Info.plist", "wb") as f:
                plistlib.dump({"CFBundleIdentifier": ident, "CFBundleShortVersionString": "1.0",
                               "CFBundleVersion": "7"}, f)
        ipa = self.tmp / "Darvis.ipa"
        ipa.unlink(missing_ok=True)
        subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", str(root), str(ipa)], check=True)
        return ipa

    def run_evidence(self, widget_signing=None, widget_profile=None, widget_ents=None):
        module = load_checker()
        good_signing = {"Authority": "Apple Distribution: Alex (TEAMID0000)", "TeamIdentifier": "TEAMID0000"}
        good_profile = {"name": "store", "team": "TEAMID0000", "kind": "app-store", "expires": None}
        app_ents = {"aps-environment": "production", "get-task-allow": False}
        widget = {"signing": good_signing if widget_signing is None else widget_signing,
                  "profile": good_profile if widget_profile is None else widget_profile,
                  "ents": {"get-task-allow": False} if widget_ents is None else widget_ents}
        app = {"signing": good_signing, "profile": good_profile, "ents": app_ents}

        def answer(field):
            return lambda bundle: dict((widget if Path(bundle).suffix == ".appex" else app)[field])
        module.signing, module.profile, module.entitlements = answer("signing"), answer("profile"), answer("ents")
        module.verify_ios_signatures.verify = lambda app, team: {"binaries": [], "errors": []}
        return module.evidence(self.ipa_fixture(), "TEAMID0000", "app.darvis.phone", "1.0", "7")

    def test_r4_widget_must_be_distribution_signed_for_the_app_store(self):
        dev_signing = {"Authority": "Apple Development: Alex (XYZ)", "TeamIdentifier": "TEAMID0000"}
        for case in ({"widget_signing": dev_signing},
                     {"widget_profile": {"name": "dev", "team": "TEAMID0000", "kind": "development", "expires": None}},
                     {"widget_profile": {}},
                     {"widget_ents": {"get-task-allow": True}}):
            result = self.run_evidence(**case)
            self.assertFalse(result["passed"], case)
            self.assertTrue(any("widget" in e for e in result["errors"]), (case, result["errors"]))
        good = self.run_evidence()
        self.assertTrue(good["passed"], good["errors"])
        self.assertEqual(good["widget"]["signing"]["Authority"], "Apple Distribution: Alex (TEAMID0000)")
        self.assertEqual(good["widget"]["profile"]["kind"], "app-store")
        self.assertIn("get-task-allow", good["widget"]["entitlements"])

    def test_r5_all_devices_profile_is_never_app_store(self):
        module = load_checker()
        app = self.tmp / "Darvis.app"
        app.mkdir()
        (app / "embedded.mobileprovision").write_bytes(b"signed cms blob")
        cases = ({"ProvisionsAllDevices": True, "Entitlements": {"get-task-allow": False}},
                 {"ProvisionsAllDevices": True, "Entitlements": {}},
                 {"ProvisionsAllDevices": True, "ProvisionedDevices": [], "Entitlements": {"get-task-allow": False}})

        def decoder(data):
            blob = plistlib.dumps(data)
            return types.SimpleNamespace(
                run=lambda *a, **k: subprocess.CompletedProcess(a, 0, stdout=blob, stderr=b""))
        for data in cases:
            module.subprocess = decoder(dict(data, Name="in-house", TeamIdentifier=["TEAMID0000"]))
            self.assertNotEqual(module.profile(app)["kind"], "app-store", data)
        module.subprocess = decoder({"Name": "store", "Entitlements": {"get-task-allow": False}})
        self.assertEqual(module.profile(app)["kind"], "app-store")


if __name__ == "__main__":
    unittest.main()
