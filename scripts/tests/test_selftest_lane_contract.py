"""The selftest lane lists and the mode table's `ci:` tags must agree.

Run from the repo root: python3 -m unittest scripts.tests.test_selftest_lane_contract
Reads .github/workflows/ci.yml, scripts/check-selftest-trace-isolation.sh and the DarvisSelfTest sources; no build.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CI_YML = ROOT / ".github/workflows/ci.yml"
TRACE_ISOLATION = ROOT / "scripts/check-selftest-trace-isolation.sh"
MODES_SWIFT = sorted((ROOT / "src/Sources/DarvisSelfTest").glob("SelfTestModes*.swift"))
SELFTEST_SWIFT = ROOT / "src/Sources/DarvisSelfTest/SelfTest.swift"

TAG_LIST = {
    "laneB": "lane_b_modes",
    "pinsC": "pins",
    "laneD": "lane_d_modes",
    "laneE": "lane_e_modes",
    "traceIsolation": "trace-isolation modes",
}

INLINE_WITH_VALUES = {
    "--approval-rules-protection",
    "--barge-fuzz",
    "--trace-branch",
    "--trace-replay",
    "--swarm-child",
}
UNKNOWN_ON_PURPOSE = {"--spec-unknown-flag"}


def bash_array(text, name):
    match = re.search(r"(?m)^\s*" + re.escape(name) + r"=\(([^)]*)\)", text)
    if not match:
        raise AssertionError(f"no bash array {name}=( ... ) found")
    return match.group(1).split()


def lane_lists():
    ci = CI_YML.read_text()
    lists = {name: bash_array(ci, name) for name in ("lane_b_modes", "lane_d_modes", "lane_e_modes", "pins")}
    lists["trace-isolation modes"] = [m for m in bash_array(TRACE_ISOLATION.read_text(), "modes") if m != "default"]
    return lists


def table_tags():
    rows = re.findall(r'SelfTestMode\("(--[\w-]+)",\s*ci:\s*\[([^\]]*)\]', "\n".join(f.read_text() for f in MODES_SWIFT))
    table = {}
    for flag, tags in rows:
        if flag in table:
            raise AssertionError(f"{flag} has two table rows")
        table[flag] = {t.strip().lstrip(".") for t in tags.split(",") if t.strip()}
    return table


class SelfTestLaneContractTest(unittest.TestCase):
    def test_lanes_and_tags_agree(self):
        lists = lane_lists()
        table = table_tags()
        for name, modes in lists.items():
            self.assertTrue(modes, f"{name} parsed empty")
            dupes = sorted({m for m in modes if modes.count(m) > 1})
            self.assertFalse(dupes, f"{name} names a mode twice: {dupes}")
        self.assertGreater(len(table), 100, "mode table parse found too few rows")
        unknown = sorted({t for tags in table.values() for t in tags} - set(TAG_LIST))
        self.assertFalse(unknown, f"ci tags with no lane list in this test: {unknown}")

        listed = {}
        for name, modes in lists.items():
            for mode in modes:
                listed.setdefault(mode, set()).add(name)
        problems = []
        for mode in sorted(set(listed) | set(table)):
            in_lists = listed.get(mode, set())
            if mode not in table:
                if mode not in INLINE_WITH_VALUES | UNKNOWN_ON_PURPOSE:
                    problems.append(f"{mode}: in {sorted(in_lists)} but has no SelfTestModes*.swift row")
                continue
            tagged = {TAG_LIST[t] for t in table[mode]}
            if tagged != in_lists:
                problems.append(f"{mode}: tagged {sorted(tagged) or 'none'} but listed in {sorted(in_lists) or 'none'}")
        self.assertFalse(problems, "lane lists and ci tags disagree:\n" + "\n".join(problems))

    def test_exceptions_are_still_true(self):
        table = table_tags()
        main = SELFTEST_SWIFT.read_text()
        for flag in INLINE_WITH_VALUES:
            self.assertNotIn(flag, table, f"{flag} now has a table row; drop it from INLINE_WITH_VALUES")
            self.assertIn(f'"{flag}"', main, f"{flag} is no longer an inline branch in SelfTest.swift")
        for flag in UNKNOWN_ON_PURPOSE:
            self.assertNotIn(flag, table)
            self.assertNotIn(f'"{flag}"', main, f"{flag} must stay unknown to darvis-selftest")


if __name__ == "__main__":
    unittest.main()
