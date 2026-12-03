"""scripts/v2-support-table.py: one table per device from the health check, install identity, voice latency and iPhone.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_v2_support_table.py' -v

Fakes stand in for the real tools: a fake Darvis.app whose executable writes a fixed `--health-check` report, a fake
`log` first on PATH (as in test_voice_latency.py) and a fake devicectl through DARVIS_DEVICECTL (as v2-baseline.py
reads it). PATH is fixed to the fakes' folder, /usr/bin and /bin.
"""
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "v2-support-table.py"
_spec = importlib.util.spec_from_file_location("v2_support_table", SCRIPT)
table = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(table)
FAKE_LOG = """#!/bin/sh
/bin/cat "$FAKE_LOG_OUTPUT" || exit 98
exit "${FAKE_LOG_EXIT:-0}"
"""
FAKE_APP = """#!/bin/sh
# DARVIS_HEALTH_CHECK_OK
[ "$1" = "--health-check" ] || exit 64
if [ -n "$FAKE_HEALTH_HANG" ]; then /bin/sleep 600; fi
/bin/cat "$FAKE_HEALTH_REPORT" > "$2" || exit 97
echo "DARVIS_HEALTH_CHECK_OK items=6"
"""
DEVICECTL_PY = r'''#!/usr/bin/python3 -I
import json, os, sys
if os.environ.get("FAKE_DEVICECTL_FAIL"):
    sys.exit(1)
args = sys.argv[1:]
out = args[args.index("--json-output") + 1]
if args[:2] == ["list", "devices"]:
    data = {"result": {"devices": [{"identifier": "FAKE-1", "deviceProperties": {"name": "Test Phone"},
            "connectionProperties": {"tunnelState": "connected"}, "hardwareProperties": {"platform": "iOS"}}]}}
else:
    data = {"result": {"apps": [{"bundleIdentifier": "app.darvis.phone", "version": "1.2", "bundleVersion": "42"}]}}
with open(out, "w") as stream:
    json.dump(data, stream)
'''


def item(machine, ident, state, detail, fix=None):
    return {"machine": machine, "id": ident, "title": ident, "state": state, "detail": detail, "fix": fix}


REPORT = {"schema": "darvis.health/1", "asOf": "2026-11-25T02:00:00Z", "items": [
    item("local", "local.mic", "ok", "허용됨"),
    item("local", "local.screen", "blocked", "화면 기록 권한이 꺼져 있어요", "시스템 설정에서 켜 주세요"),
    item("local", "local.calendar", "unknown", "확인하지 못했어요", "다시 실행해 주세요"),
    item("studio", "studio.up", "ok", "연결됨"),
    item("studio", "studio.whisper", "blocked", "Whisper 서버가 꺼져 있어요", "Studio에서 켜 주세요"),
    item("studio", "studio.permissions", "unknown", "다른 Mac에서는 Studio의 권한을 읽을 수 없어요"),
]}


def event(message):
    return json.dumps({"subsystem": "app.darvis", "eventMessage": message})


class SupportTable(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        (bin_dir / "log").write_text(FAKE_LOG)
        (bin_dir / "log").chmod(0o755)
        devicectl = self.dir / "devicectl"
        devicectl.write_text(DEVICECTL_PY)
        devicectl.chmod(0o755)
        self.app = self.dir / "Darvis.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        with (self.app / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleExecutable": "darvis", "CFBundleIdentifier": "app.darvis"}, stream)
        exe = self.app / "Contents/MacOS/darvis"
        exe.write_text(FAKE_APP)
        exe.chmod(0o755)
        self.report = self.dir / "health.json"
        self.report.write_text(json.dumps(REPORT))
        self.log = self.dir / "log.ndjson"
        self.log.write_text("".join(event(f"CommandTiming stage=firstSound outcome=succeeded ms={ms}.0") + "\n"
                                    for ms in (700, 900, 1100)))
        self.env = {"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": str(self.dir), "FAKE_LOG_OUTPUT": str(self.log),
                    "FAKE_HEALTH_REPORT": str(self.report), "DARVIS_DEVICECTL": str(devicectl)}

    def run_table(self, *args, timeout=120, **env):
        return subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), "--machine", "studio", *args],
                              capture_output=True, text=True, env=dict(self.env, **env), timeout=timeout)

    def rows(self, path):
        data = json.loads(path.read_text())
        self.assertEqual(data["schema"], "darvis.support-table/1")
        return data, {(r["group"], r["item"]): r for r in data["rows"]}

    def test_three_groups_blocked_detail_latency_identity_and_phone_in_text_and_json(self):
        out = self.dir / "table.json"
        result = self.run_table("--app", str(self.app), "--iphone", "--json", str(out))
        self.assertEqual(result.returncode, 0, result.stderr)
        text = result.stdout
        for label in ("This Mac (", "Mac mini services", "MacBook", "iPhone"):
            self.assertIn(label, text)
        self.assertIn("화면 기록 권한이 꺼져 있어요 — 시스템 설정에서 켜 주세요", text)
        data, rows = self.rows(out)
        self.assertEqual([g["id"] for g in data["groups"]], ["this_mac", "studio", "other", "iphone"])
        self.assertEqual(rows[("this_mac", "local.mic")]["state"], "works")
        self.assertEqual(rows[("this_mac", "local.screen")]["state"], "limited")
        self.assertEqual(rows[("this_mac", "local.calendar")]["state"], "not checked")
        self.assertEqual(rows[("studio", "studio.whisper")],
                         {"group": "studio", "item": "studio.whisper", "state": "limited",
                          "reason": "Whisper 서버가 꺼져 있어요 — Studio에서 켜 주세요"})
        self.assertEqual(rows[("studio", "studio.permissions")]["state"], "not checked")
        first = rows[("this_mac", "voice latency: firstSound")]
        self.assertEqual(first["state"], "works")
        self.assertIn("p50 900 ms, p90 1100 ms", first["reason"])
        self.assertEqual(rows[("this_mac", "voice latency: answerSound")]["state"], "not checked")
        identity = [r for (g, name), r in rows.items() if name.startswith("install identity: ")]
        self.assertEqual(len(identity), 6)
        self.assertTrue(all(r["state"] == "not checked" and r["reason"] == "no_release_manifest_in_bundle" for r in identity))
        phone = rows[("iphone", "iPhone app on Test Phone")]
        self.assertEqual((phone["state"], phone["reason"]), ("works", "version 1.2 (build 42)"))
        self.assertEqual(rows[("other", "support table")]["state"], "not checked")
        for (group, name), r in rows.items():
            self.assertRegex(text, r"\n  %s +%s" % (r["state"], name.replace("(", r"\(").replace(")", r"\)")))

    def test_include_shows_the_other_run_as_its_own_group_under_its_host_name(self):
        earlier = self.dir / "macbook.json"
        earlier.write_text(json.dumps({
            "schema": "darvis.support-table/1", "host": "Alex's MacBook Pro", "machine": "macbook",
            "run_at": "2026-11-25T10:00:00+09:00", "groups": [], "rows": [
                {"group": "this_mac", "item": "local.mic", "state": "limited", "reason": "마이크 권한이 꺼져 있어요"},
                {"group": "studio", "item": "studio.up", "state": "works", "reason": None}]}))
        out = self.dir / "table.json"
        result = self.run_table("--app", str(self.app), "--include", str(earlier), "--json", str(out))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MacBook (Alex's MacBook Pro, run 2026-11-25T10:00:00+09:00)", result.stdout)
        data, rows = self.rows(out)
        self.assertEqual([g["id"] for g in data["groups"]], ["this_mac", "studio", "other_1", "iphone"])
        self.assertEqual(rows[("other_1", "local.mic")]["reason"], "마이크 권한이 꺼져 있어요")
        self.assertNotIn(("other_1", "studio.up"), rows)
        self.assertNotIn("not run on that Mac", result.stdout)
        self.assertEqual(rows[("iphone", "iPhone app")]["reason"], "not asked (run with --iphone)")
        result = self.run_table("--app", str(self.app))
        self.assertIn("MacBook\n  not checked", result.stdout)
        self.assertIn("not run on that Mac", result.stdout)

    def test_missing_app_no_log_lines_and_failing_devicectl_still_print_a_table(self):
        self.log.write_text(event("something else") + "\n")
        out = self.dir / "table.json"
        result = self.run_table("--app", str(self.dir / "Nope.app"), "--iphone", "--json", str(out),
                                FAKE_DEVICECTL_FAIL="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        _, rows = self.rows(out)
        for group in ("this_mac", "studio"):
            self.assertEqual(rows[(group, "health check")]["state"], "not checked")
            self.assertIn("no app at", rows[(group, "health check")]["reason"])
        self.assertEqual(rows[("this_mac", "voice latency: firstSound")]["reason"], "no log lines in the last default window")
        self.assertEqual(rows[("iphone", "iPhone app")]["state"], "not checked")
        self.assertEqual(rows[("iphone", "iPhone app")]["reason"], "devicectl_failed: exit 1")
        identity = [r for (g, name), r in rows.items() if name.startswith("install identity: ")]
        self.assertTrue(identity and all(r["state"] == "not checked" and r["reason"] for r in identity))
        self.assertTrue(all(r["state"] != "works" for (g, _), r in rows.items() if g in ("studio", "iphone")))

    def test_a_health_check_that_never_finishes_is_timed_out_within_the_limit(self):
        started = time.monotonic()
        out = self.dir / "table.json"
        result = self.run_table("--app", str(self.app), "--timeout", "3", "--json", str(out), timeout=60,
                                FAKE_HEALTH_HANG="1")
        elapsed = time.monotonic() - started
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(elapsed, 30)
        _, rows = self.rows(out)
        for group in ("this_mac", "studio"):
            self.assertEqual(rows[(group, "health check")], {"group": group, "item": "health check",
                                                             "state": "not checked", "reason": "timed out after 3 s"})

    def test_a_build_without_the_health_check_mode_is_never_launched(self):
        exe = self.app / "Contents/MacOS/darvis"
        marker = self.dir / "launched"
        exe.write_text(f"#!/bin/sh\ntouch {marker}\n")
        result = self.run_table("--app", str(self.app))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(marker.exists())
        self.assertIn("this build has no --health-check mode; not launched", result.stdout)

    def test_json_refuses_a_symlink_or_a_file_that_is_not_an_earlier_table_and_leaves_it_alone(self):
        store = self.dir / "store.json"
        store.write_text('{"keep": true}')
        link = self.dir / "link.json"
        link.symlink_to(store)
        for target in (store, link):
            result = self.run_table("--app", str(self.app), "--json", str(target))
            self.assertEqual(result.returncode, 2)
            self.assertEqual(store.read_text(), '{"keep": true}')
        self.assertTrue(link.is_symlink())
        out = self.dir / "table.json"
        self.assertEqual(self.run_table("--app", str(self.app), "--json", str(out)).returncode, 0)
        self.assertEqual(self.run_table("--app", str(self.app), "--json", str(out)).returncode, 0)

    def test_text_that_looks_like_a_key_is_hidden(self):
        report = dict(REPORT, items=[item("local", "local.keys", "blocked", "key sk-abcdefghijklmnop1234 rejected")])
        self.report.write_text(json.dumps(report))
        result = self.run_table("--app", str(self.app))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("sk-abcdefghijklmnop1234", result.stdout)
        self.assertIn("(hidden)", result.stdout)


class SafeText(unittest.TestCase):
    def test_a_temp_folder_path_is_shown(self):
        for path in ("/var/folders/fv/4dbg951s1fqc4yb74v65s49w0000gn/T/tmpn3s1deoh/Nope.app",
                     "/Users/runner/work/cards/darvis.t-renewal-python-script-tests-get-a-ci-run/tmp/tmpab12cd/Nope.app"):
            self.assertEqual(table.safe("no app at " + path, "x"), "no app at " + path)

    def test_a_token_with_a_slash_or_inside_a_path_is_still_hidden(self):
        for text in ("rejected wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY9 by the server",
                     "cannot read /Users/me/cache/Ab3dEf9hIj2kLm8nOp4qRs7t/session",
                     "GET //host/api/v1/Zx81QweRty77UioPas0d failed"):
            self.assertEqual(table.safe(text, "x"), "(hidden)", text)


if __name__ == "__main__":
    unittest.main()
