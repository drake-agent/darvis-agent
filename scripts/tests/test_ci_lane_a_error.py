"""Tests for scripts/ci-lane-a-error.py, the annotation a red lane A (default selftest suite) prints in CI.

Run from the repo root: python3 -m unittest scripts.tests.test_ci_lane_a_error
Feeds lane-A log text to the script and reads the annotation; no build, no runner.
"""

import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/ci-lane-a-error.py"
CI_YML = ROOT / ".github/workflows/ci.yml"

FILE_LENGTH_LOG = """PASS: something earlier
FAIL: file length: src/Sources/DarvisUI/XAIRealtime.swift has 1097 lines, limit 1000. Split it.
Swift/ErrorType.swift:254: Fatal error: Error raised at top level: DarvisSelfTest.CheckError.failed("file length: 1 failed: src/Sources/DarvisUI/XAIRealtime.swift has 1097 lines, limit 1000. Split it.")
"""

PATTERN_GUARD_LOG = """PASS: pattern guard: sources readable
FAIL: pattern guard wallclock-deadline: src/Sources/DarvisCore/SessionClock.swift:42 let deadline = Date() — use the monotonic clock
FAIL: pattern guard wallclock-deadline: src/Sources/DarvisCore/SessionClock.swift:57 Date().addingTimeInterval(5) — use the monotonic clock
Fatal error: Error raised at top level: DarvisSelfTest.CheckError.failed("pattern guard: 4 failed")
"""


def run(log_text, rc):
    with tempfile.TemporaryDirectory(prefix="ci-lane-a-") as tmp:
        log = Path(tmp) / "a.log"
        if log_text is not None:
            log.write_text(log_text)
        out = subprocess.run([sys.executable, "-B", str(SCRIPT), str(log), rc], capture_output=True, text=True)
    return out.returncode, out.stdout


class LaneAErrorTest(unittest.TestCase):
    def test_file_length_message(self):
        rc, out = run(FILE_LENGTH_LOG, "133")
        self.assertEqual(rc, 0)
        lines = out.splitlines()
        self.assertEqual(len(lines), 1, out)
        self.assertTrue(lines[0].startswith("::error::default suite failed: file length: 1 failed: "), lines[0])
        self.assertIn("file length: 1 failed: src/Sources/DarvisUI/XAIRealtime.swift has 1097 lines", lines[0])
        self.assertTrue(lines[0].endswith("(rc=133)"), lines[0])

    def test_count_only_message_gets_first_detail(self):
        _, out = run(PATTERN_GUARD_LOG, "133")
        line = out.strip()
        self.assertIn("pattern guard: 4 failed — first: pattern guard wallclock-deadline: "
                      "src/Sources/DarvisCore/SessionClock.swift:42", line)
        self.assertNotIn(":57", line)

    def test_no_message_names_rc(self):
        _, out = run("Segmentation fault\n", "133")
        self.assertEqual(out.strip(), "::error::default suite failed with no failure message (rc=133)")

    def test_missing_log_and_rc(self):
        _, out = run(None, "")
        self.assertEqual(out.strip(), "::error::default suite failed with no log (rc=none)")

    def test_green_prints_nothing(self):
        rc, out = run(FILE_LENGTH_LOG, "0")
        self.assertEqual((rc, out), (0, ""))

    def test_escapes_and_length(self):
        long = "x" * 900
        log = f'Fatal error: Error raised at top level: DarvisSelfTest.CheckError.failed("disk: 100% \\"full\\"\\nnext {long}")\n'
        _, out = run(log, "133")
        line = out.strip()
        self.assertEqual(len(out.splitlines()), 1)
        self.assertIn('disk: 100%25 "full" next x', line)
        self.assertLess(len(line), 500)

    def test_other_top_level_error(self):
        log = ('Swift/ErrorType.swift:254: Fatal error: Error raised at top level: Error Domain=NSCocoaErrorDomain '
               'Code=512 "The file could not be saved."\n')
        _, out = run(log, "133")
        self.assertEqual(out.strip(), '::error::default suite failed: Error Domain=NSCocoaErrorDomain Code=512 '
                                      '"The file could not be saved." (rc=133)')

    def run_ci_block(self, cwd, rc_a, rc_b):
        """Runs ci.yml's result lines for lanes A and B (as written in the file) on fake lanes; returns the output
        lines and the summary entries."""
        ci = CI_YML.read_text().splitlines()
        start = ci.index('          failed=""')
        end = next(i for i in range(start, len(ci)) if 'wait "$lane_c"' in ci[i])
        block = "\n".join(line[10:] for line in ci[start:end])
        with tempfile.TemporaryDirectory(prefix="ci-lane-a-block-") as tmp:
            lanes = Path(tmp)
            (lanes / "a.log").write_text(FILE_LENGTH_LOG)
            (lanes / "a.rc").write_text(f"{rc_a}\n")
            (lanes / "b.log").write_text("::error::mode failed: --call-stop (rc=1)\n" if rc_b else "")
            (lanes / "out-b").mkdir()
            (lanes / "out-b/reading-focus.log").write_text("DARVIS_READING_FOCUS_RULES_OK\n")
            script = (f"set +e -uo pipefail\nlanes={lanes}\ntrue & lane_a=$!\n(exit {rc_b}) & lane_b=$!\n"
                      f"{block}\necho \"SUMMARY:$failed\"\n")
            out = subprocess.run(["bash", "-c", script], cwd=cwd, capture_output=True, text=True).stdout
        return out.splitlines()

    def test_ci_block_lane_a_first_summary_unchanged(self):
        lines = self.run_ci_block(ROOT, 133, 1)
        errors = [line for line in lines if line.startswith("::error::")]
        self.assertTrue(errors[0].startswith("::error::default suite failed: file length: 1 failed: "), lines)
        self.assertEqual(errors[1], "::error::mode failed: --call-stop (rc=1)")
        self.assertEqual(lines[-1], "SUMMARY: lane-b(rc=1) default(rc=133)")

    def test_ci_block_without_reader_script(self):
        with tempfile.TemporaryDirectory(prefix="ci-lane-a-old-ref-") as old_checkout:
            lines = self.run_ci_block(old_checkout, 133, 0)
        self.assertTrue(lines[0].startswith("::error::default suite failed: file length: 1 failed: "
                                            "src/Sources/DarvisUI/XAIRealtime.swift has 1097 lines"), lines)
        self.assertTrue(lines[0].endswith("(rc=133)"), lines[0])
        self.assertEqual(lines[-1], "SUMMARY: default(rc=133)")

    def test_ci_block_green(self):
        lines = self.run_ci_block(ROOT, 0, 0)
        self.assertFalse([line for line in lines if line.startswith("::error::")], lines)
        self.assertEqual(lines[-1], "SUMMARY:")

    def test_ci_prints_lane_a_first_and_keeps_summary(self):
        ci = CI_YML.read_text()
        call = ci.index("scripts/ci-lane-a-error.py")
        for later in ('cat "$lanes/a.log"', 'cat "$lanes/b.log"', 'cat "$lanes/c.log"', 'cat "$lanes/d.log"',
                      'cat "$lanes/e.log"', 'cat "$lanes/f.log"', '"::error::selftests failed:$failed"'):
            self.assertLess(call, ci.index(later), f"lane A's annotation must come before {later}")
        self.assertIn('failed="$failed default(rc=${rc_a:-none})"', ci)
        self.assertEqual(len(re.findall(r"::error::selftests failed:\$failed", ci)), 1)


if __name__ == "__main__":
    unittest.main()
