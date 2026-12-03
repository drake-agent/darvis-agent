"""scripts/notch-frame-report.py: the numbers an operator recomputes from a `darvis --check-notch-frame-time` frames.csv.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_notch_frame_report.py' -v

Hand-made frames.csv files in the shape NotchFrameTimeCheck writes (`# refresh_hz=` header, then
t_ms,frame_ms,width,height,phase,move), with every expected number worked out by hand in the comments.
The summary line must keep the exact NOTCH_FRAME_TIME format the Swift check prints, so the two can be compared.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "notch-frame-report.py"
HEADER = "t_ms,frame_ms,width,height,phase,move"

SAMPLE = [
    (0.0, 100.0, 100, 30, "rest", 0),
    (16.6, 16.6, 110, 30, "expand", 1), (33.3, 16.7, 120, 30, "expand", 1),
    (73.3, 40.0, 200, 30, "expand", 1), (90.1, 16.8, 210, 30, "expand", 1),
    (106.6, 16.5, 205, 30, "collapse", 2), (123.5, 16.9, 200, 30, "collapse", 2), (140.1, 16.6, 195, 30, "collapse", 2),
    (156.8, 16.7, 190, 30, "collapse", 2), (173.6, 16.8, 185, 30, "collapse", 2),
    (190.6, 17.0, 300, 30, "peek", 3), (207.0, 16.4, 305, 30, "peek", 3), (223.6, 16.6, 310, 30, "peek", 3),
]


class NotchFrameReport(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def csv(self, rows, refresh_hz="60.000"):
        lines = [] if refresh_hz is None else [f"# refresh_hz={refresh_hz} seed=7 cycles=1 load=0 stall_ms=0 leave_open=0"]
        lines.append(HEADER)
        lines += ["%.3f,%.3f,%.2f,%.2f,%s,%d" % row for row in rows]
        path = self.dir / "frames.csv"
        path.write_text("\n".join(lines) + "\n")
        return path

    def report(self, path, *args):
        return subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), str(path), *args],
                              capture_output=True, text=True, timeout=30)

    def test_summary_matches_the_check_format_and_hand_counts(self):
        result = self.report(self.csv(SAMPLE))
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[0], "NOTCH_FRAME_TIME refresh=60 frames=12 p50=16.70 p95=40.00 p99=40.00 hitches=1 worst=40.00")
        self.assertEqual(lines[1], "dropped=1 size_jumps=2 hitch_limit_ms=25.00")

    def test_per_phase_rows_list_rest_frames_outside_the_summary(self):
        lines = self.report(self.csv(SAMPLE)).stdout.splitlines()[2:]
        self.assertEqual([line.split()[0] for line in lines], ["expand", "collapse", "peek", "breath", "spam", "rest"])
        rows = {line.split()[0]: line.split()[1:] for line in lines}
        self.assertEqual(rows["expand"], ["frames=4", "hitches=1", "worst=40.00"])
        self.assertEqual(rows["collapse"], ["frames=5", "hitches=0", "worst=16.90"])
        self.assertEqual(rows["peek"], ["frames=3", "hitches=0", "worst=17.00"])
        self.assertEqual(rows["breath"], ["frames=0", "hitches=0", "worst=0.00"])
        self.assertEqual(rows["rest"], ["frames=1", "hitches=1", "worst=100.00"])

    def test_refresh_flag_overrides_the_csv_header(self):
        lines = self.report(self.csv(SAMPLE), "--refresh", "120").stdout.splitlines()
        self.assertEqual(lines[0], "NOTCH_FRAME_TIME refresh=120 frames=12 p50=16.70 p95=40.00 p99=40.00 hitches=12 worst=40.00")
        self.assertEqual(lines[1], "dropped=15 size_jumps=2 hitch_limit_ms=12.50")

    def test_percentiles_are_nearest_rank(self):
        rows = [(float(i), 10 + i / 10, 50, 30, "breath", 1) for i in range(1, 103)]
        lines = self.report(self.csv(rows)).stdout.splitlines()
        self.assertEqual(lines[0], "NOTCH_FRAME_TIME refresh=60 frames=102 p50=15.10 p95=19.70 p99=20.10 hitches=0 worst=20.20")

    def test_dropped_frames_round_halves_up(self):
        rows = [(0.0, 10.0, 50, 30, "spam", 1), (25.0, 25.0, 50, 30, "spam", 1), (60.0, 35.0, 50, 30, "spam", 1)]
        lines = self.report(self.csv(rows, "100.000")).stdout.splitlines()
        self.assertEqual(lines[1], "dropped=5 size_jumps=0 hitch_limit_ms=15.00")

    def test_a_run_with_only_rest_frames_reports_zeros(self):
        rows = [(0.0, 16.7, 100, 30, "rest", 0), (16.7, 16.7, 100, 30, "rest", 0)]
        result = self.report(self.csv(rows))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[:2], [
            "NOTCH_FRAME_TIME refresh=60 frames=0 p50=0.00 p95=0.00 p99=0.00 hitches=0 worst=0.00",
            "dropped=0 size_jumps=0 hitch_limit_ms=25.00"])

    def test_no_refresh_rate_anywhere_fails_with_the_fix(self):
        path = self.csv(SAMPLE, refresh_hz=None)
        result = self.report(path)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("no refresh rate: pass --refresh HZ (the CSV has no # refresh_hz= line)", result.stderr)
        self.assertEqual(self.report(path, "--refresh", "60").returncode, 0)


if __name__ == "__main__":
    unittest.main()
