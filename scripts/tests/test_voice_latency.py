"""scripts/voice-latency.py: the per-stage p50 / p90 / max table an operator reads from this Mac's unified log.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_voice_latency.py' -v

A fake `log` first on PATH records its arguments and prints a fixed ndjson stream in the shape `log show --style ndjson`
writes (one object per line, the text in `eventMessage`), so this runs anywhere without the macOS log.
PATH is fixed (the fake's folder, /usr/bin, /bin) and the fake exits non-zero when it cannot record or read its fixture,
so a broken fixture fails the case instead of passing as an empty log.
"""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "voice-latency.py"
PREDICATE = 'subsystem == "app.darvis" AND (category == "command-timing" OR category == "CallLatency")'
FAKE_LOG = """#!/bin/sh
printf '%s\\n' "$@" > "$FAKE_LOG_ARGS" || exit 97
/bin/cat "$FAKE_LOG_OUTPUT" || exit 98
exit "${FAKE_LOG_EXIT:-0}"
"""


def event(message):
    return json.dumps({"timestamp": "2026-11-21 09:00:00.000000+0900", "subsystem": "app.darvis", "eventMessage": message})


class VoiceLatency(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        (bin_dir / "log").write_text(FAKE_LOG)
        (bin_dir / "log").chmod(0o755)
        self.output = self.dir / "log-output.ndjson"
        self.args = self.dir / "log-args.txt"
        self.env = {"PATH": f"{bin_dir}:/usr/bin:/bin",
                    "FAKE_LOG_OUTPUT": str(self.output), "FAKE_LOG_ARGS": str(self.args)}

    def run_script(self, lines, *args, exit_code=0):
        self.output.write_text("".join(line + "\n" for line in lines))
        env = dict(self.env, FAKE_LOG_EXIT=str(exit_code))
        return subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), *args], capture_output=True, text=True,
                              env=env, timeout=30)

    def table(self, stdout):
        """stage -> (n, p50, p90, max, other outcomes) from the printed table."""
        lines = stdout.splitlines()
        self.assertEqual(lines[0].split(), ["stage", "n", "p50", "ms", "p90", "ms", "max", "ms", "other", "outcomes"])
        rows = {}
        for line in lines[1:]:
            parts = line[:55].split()
            rows[parts[0]] = (parts[1:5], line[55:].strip())
        return list(rows), rows

    def test_succeeded_spans_give_the_percentiles_and_other_outcomes_are_counted(self):
        lines = [event(f"CommandTiming stage=firstToken outcome=succeeded ms={ms}.0")
                 for ms in (500, 1100, 100, 900, 400, 700, 200, 1000, 300, 600, 800)]
        lines += [event("CommandTiming stage=firstToken outcome=cancelled ms=50.0"),
                  event("CommandTiming stage=firstToken outcome=failed ms=10.0"),
                  event("CommandTiming stage=firstToken outcome=failed ms=12.5")]
        result = self.run_script(lines)
        self.assertEqual(result.returncode, 0, result.stderr)
        order, rows = self.table(result.stdout)
        self.assertEqual(rows["firstToken"], (["11", "600", "1000", "1100"], "cancelled 1, failed 2"))

    def test_a_stage_with_no_success_shows_dashes_and_its_outcomes(self):
        result = self.run_script([event("CommandTiming stage=submission outcome=timedOut ms=9000.0")])
        self.assertEqual(result.returncode, 0, result.stderr)
        _, rows = self.table(result.stdout)
        self.assertEqual(rows["submission"], (["0", "-", "-", "-"], "timedOut 1"))

    def test_call_latency_lines_count_one_measurement_each_the_last_one(self):
        lines = [event("CallLatency speech-text 120ms speech-text 900ms"), event("CallLatency speech-text 100ms"),
                 event("CallLatency decision-card 40ms")]
        _, rows = self.table(self.run_script(lines).stdout)
        self.assertEqual(rows["speech-text"][0], ["2", "100", "900", "900"])
        self.assertEqual(rows["decision-card"][0], ["1", "40", "40", "40"])

    def test_stages_follow_the_pipeline_order_then_unknown_stages_alphabetically(self):
        lines = [event("CallLatency decision-card 40ms"),
                 event("CommandTiming stage=zetaStage outcome=succeeded ms=1.0"),
                 event("CommandTiming stage=firstSound outcome=succeeded ms=700.0"),
                 event("CommandTiming stage=alphaStage outcome=succeeded ms=2.0"),
                 event("CommandTiming stage=speechPreparation outcome=succeeded ms=80.0"),
                 event("CommandTiming stage=submission outcome=failed ms=5.0")]
        order, _ = self.table(self.run_script(lines).stdout)
        self.assertEqual(order, ["speechPreparation", "submission", "firstSound", "decision-card", "alphaStage", "zetaStage"])

    def test_lines_that_are_not_json_or_not_timing_are_skipped(self):
        lines = ["Filtering the log data using \"subsystem == ...\"", "{not json", event("call started"),
                 event("CommandTiming stage=firstToken outcome=succeeded ms=250.0")]
        result = self.run_script(lines)
        self.assertEqual(result.returncode, 0, result.stderr)
        order, rows = self.table(result.stdout)
        self.assertEqual(order, ["firstToken"])
        self.assertEqual(rows["firstToken"][0], ["1", "250", "250", "250"])

    def test_no_timing_lines_says_so_for_the_asked_window_and_asks_log_for_darvis_only(self):
        result = self.run_script([event("something else")], "--last", "2h")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "No Darvis timing lines in the last 2h.\n")
        self.assertEqual(self.args.read_text().splitlines(),
                         ["show", "--last", "2h", "--style", "ndjson", "--predicate", PREDICATE])
        self.run_script([])
        self.assertEqual(self.args.read_text().splitlines()[1:3], ["--last", "24h"], "the default window is 24 hours")

    def test_a_failing_log_command_is_an_error_not_an_empty_report(self):
        result = self.run_script([event("CommandTiming stage=firstToken outcome=succeeded ms=250.0")], exit_code=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("No Darvis timing lines", result.stdout)
        self.assertNotIn("firstToken", result.stdout)


if __name__ == "__main__":
    unittest.main()
