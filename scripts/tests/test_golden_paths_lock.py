"""Golden-path drift lock, exhaustive BFS formal model proofs, and boundary fuzzing for Darvis."""

from collections import deque
import json
from pathlib import Path
import random
import string
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))
sys.path.insert(0, str(REPO / "scripts" / "tests"))

import golden_paths_lock as gp_lock
from test_guard_lock import parse_risk_paths


def explore_model(init_states, actions_fn, invariants, max_states=15000):
    seen = set()
    queue = deque()
    transitions = 0

    for s0 in init_states:
        for inv_name, pred in invariants:
            if not pred(s0, None, "INIT"):
                return {"states": 1, "transitions": 0, "violation": (inv_name, ["INIT"], s0)}
        if s0 not in seen:
            seen.add(s0)
            queue.append((s0, []))

    while queue:
        cur, trace = queue.popleft()
        for label, nxt in actions_fn(cur):
            transitions += 1
            for inv_name, pred in invariants:
                if not pred(nxt, cur, label):
                    return {"states": len(seen), "transitions": transitions, "violation": (inv_name, trace + [label], nxt)}
            if nxt not in seen:
                if len(seen) >= max_states:
                    raise RuntimeError("state space exceeded %d" % max_states)
                seen.add(nxt)
                queue.append((nxt, trace + [label]))
    return {"states": len(seen), "transitions": transitions, "violation": None}


class DarvisGoldenPathsTest(unittest.TestCase):
    def test_owner_hashes_match_and_are_protected_in_risk_paths(self):
        res = gp_lock.verify_lock(REPO)
        self.assertTrue(res["ok"], gp_lock.format_failure(res))

        contract = json.loads((REPO / "contract/golden-paths.json").read_text(encoding="utf-8"))
        risk = parse_risk_paths((REPO / "risk-paths.txt").read_text(encoding="utf-8"))
        unprotected = [f for f in gp_lock.collect_owner_files(contract) if f not in risk]
        self.assertEqual(unprotected, [], "Unprotected golden-path owner files: %r" % unprotected)

    def test_negative_drift_lock_catches_one_byte_mutation(self):
        with tempfile.TemporaryDirectory(prefix="darvis-drift-") as td:
            root = Path(td)
            (root / "src/Sources/DarvisHost").mkdir(parents=True)
            (root / "contract").mkdir(parents=True)
            (root / "scripts/tests").mkdir(parents=True)
            (root / "src/Sources/DarvisHost/Gate.swift").write_text("let v = 1\n", encoding="utf-8")
            (root / "scripts/tests/spec.py").write_text("# spec\n", encoding="utf-8")
            contract = {
                "version": 1,
                "paths": [{
                    "id": "sample",
                    "name": "Sample",
                    "ownerFiles": ["src/Sources/DarvisHost/Gate.swift"],
                    "specTest": "scripts/tests/spec.py",
                }],
                "ownerHashes": {},
            }
            (root / "contract/golden-paths.json").write_text(json.dumps(contract), encoding="utf-8")
            gp_lock.update_lock(root)
            self.assertTrue(gp_lock.verify_lock(root)["ok"])

            (root / "src/Sources/DarvisHost/Gate.swift").write_text("let v = 2\n", encoding="utf-8")
            broken = gp_lock.verify_lock(root)
            self.assertFalse(broken["ok"])
            self.assertEqual(broken["drifted"][0]["file"], "src/Sources/DarvisHost/Gate.swift")
            self.assertIn("golden_paths_lock.py --update", gp_lock.format_failure(broken))

    def test_model_1_approval_and_irreversible_gate(self):
        def run_model(broken_standing_bypasses_irreversible=False, broken_execute_denied=False):
            init = [(False, False, "pending", False), (True, False, "pending", False)]

            def actions(s):
                irrev, standing, dec, executed = s
                out = []
                if not standing:
                    out.append(("grant_standing", (irrev, True, dec, executed)))
                if dec == "pending":
                    out.append(("human_approve", (irrev, standing, "approved", executed)))
                    out.append(("human_deny", (irrev, standing, "denied", executed)))
                    out.append(("expire", (irrev, standing, "expired", executed)))
                if not executed:
                    can_auto = standing and (not irrev or broken_standing_bypasses_irreversible)
                    if dec == "approved" or (dec == "pending" and can_auto) or (dec == "denied" and broken_execute_denied):
                        out.append(("execute", (irrev, standing, dec, True)))
                return out

            invariants = [
                ("IrreversibleRequiresExplicitHumanApproval", lambda s, _p, l: not (l == "execute" and s[0] and s[2] != "approved")),
                ("DeniedOrExpiredNeverExecutes", lambda s, _p, l: not (l == "execute" and s[2] in ("denied", "expired"))),
            ]
            return explore_model(init, actions, invariants)

        self.assertIsNone(run_model()["violation"])
        self.assertEqual(run_model(broken_standing_bypasses_irreversible=True)["violation"][0], "IrreversibleRequiresExplicitHumanApproval")
        self.assertEqual(run_model(broken_execute_denied=True)["violation"][0], "DeniedOrExpiredNeverExecutes")

    def test_model_2_paired_phone_auth_and_secret_filter(self):
        def run_model(broken_allow_revoked=False, broken_leak_secret=False):
            init = [("unpaired", True, False, False), ("unpaired", False, False, False)]

            def actions(s):
                pair, has_sec, leaked, authed = s
                out = []
                if pair == "unpaired":
                    out.append(("pair", ("paired", has_sec, leaked, False)))
                elif pair == "paired":
                    out.append(("auth_phone", ("paired", has_sec, leaked, True)))
                    out.append(("revoke", ("revoked", has_sec, leaked, False)))
                elif pair == "revoked" and broken_allow_revoked:
                    out.append(("auth_revoked_bug", ("revoked", has_sec, leaked, True)))
                if authed:
                    if not has_sec:
                        out.append(("serve_clean_task", (pair, has_sec, False, True)))
                    elif broken_leak_secret:
                        out.append(("leak_secret_bug", (pair, has_sec, True, True)))
                return out

            invariants = [
                ("RevokedDeviceNeverAuthed", lambda s, _p, _l: not (s[0] != "paired" and s[3])),
                ("PhoneNeverReceivesUnredactedSecret", lambda s, _p, _l: not s[2]),
            ]
            return explore_model(init, actions, invariants)

        self.assertIsNone(run_model()["violation"])
        self.assertEqual(run_model(broken_allow_revoked=True)["violation"][0], "RevokedDeviceNeverAuthed")
        self.assertEqual(run_model(broken_leak_secret=True)["violation"][0], "PhoneNeverReceivesUnredactedSecret")

    def test_fuzz_golden_paths_lock_and_risk_parser_boundaries(self):
        rng = random.Random(20261206)
        for _ in range(80):
            seg = "".join(rng.choice(string.ascii_lowercase) for _ in range(rng.randint(2, 10)))
            path_line = "src/Sources/DarvisCore/%s.swift" % seg
            eol = rng.choice(["\n", "\r\n"])
            pad = rng.choice(["", "  ", "\t"])
            comment = rng.choice(["", "  # inline comment", "\t# 한글 주석"])
            text = "# header" + eol + pad + path_line + comment + eol + "   " + eol
            parsed = parse_risk_paths(text)
            self.assertEqual(parsed, {path_line})


if __name__ == "__main__":
    unittest.main()
