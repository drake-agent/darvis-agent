"""Locked gate-p1 V5 rows (darvis.t-darvis-approval-and-runtime-p1s-from-the): a quoted `darvis` key and an empty tag hide.

Same harness as the locked test (temp wiki, one visible control, all three entry points as a subprocess). Every failure
message starts with `gate-p1: V5`.
"""
import json
import tempfile
import unittest

import test_darvis_recall_visibility as locked
from test_darvis_recall_visibility import CONTROL, STORE, VISIBLE_REASON, doc

GATE_P1 = [
    ("quoted_key_double", lambda m: doc(m, '"darvis": hidden'), False, False, "darvis: hidden"),
    ("quoted_key_single", lambda m: doc(m, "'darvis': hidden"), False, False, "darvis: hidden"),
    ("quoted_key_and_value", lambda m: doc(m, "\"Darvis\" : 'HIDDEN'"), False, False, "darvis: hidden"),
    ("empty_value", lambda m: doc(m, "darvis:"), False, False, "empty darvis tag"),
    ("empty_double_quotes", lambda m: doc(m, 'darvis: ""'), False, False, "empty darvis tag"),
    ("empty_single_quotes", lambda m: doc(m, "darvis: ''"), False, False, "empty darvis tag"),
    ("empty_flow_list", lambda m: doc(m, "darvis: []"), False, False, "empty darvis tag"),
    ("empty_with_comment", lambda m: doc(m, "darvis: # note"), False, False, "empty darvis tag"),
    ("control_visible", lambda m: doc(m, "darvis: visible"), True, False, VISIBLE_REASON),
    ("control_quoted_key_hot", lambda m: doc(m, '"darvis": hot'), True, True, VISIBLE_REASON),
    ("control_unpaired_quote_key", lambda m: doc(m, "darvis': hidden"), True, False, VISIBLE_REASON),
]


class RecallGateP1Test(locked.RecallVisibilityTest):
    test_decision_table = None

    def test_gate_p1_table(self):
        for index, (name, builder, visible, in_hot, reason) in enumerate(GATE_P1):
            marker = "zgatemark%02dq" % index
            label = "gate-p1: V5 %s" % name
            with self.subTest(fixture=name), tempfile.TemporaryDirectory() as root:
                self.build(root, name, builder(marker))
                rec_id = STORE + "/" + name
                explained = self.explain(root)
                self.assertEqual(explained[rec_id][0], "VISIBLE" if visible else "hidden", label + ": visibility")
                self.assertTrue(explained[rec_id][1].startswith(reason), "%s: reason %r" % (label, explained[rec_id][1]))
                self.assertEqual(explained[STORE + "/" + CONTROL][0], "VISIBLE", label + ": control record visible")
                _, control = self.search(root, locked.CONTROL_MARKER)
                self.assertIn(STORE + "/" + CONTROL, [r["id"] for r in control["results"]], label + ": control found by search")
                _, found = self.search(root, marker)
                hot_out, hot = self.hot(root)
                hot_ids = [f["id"] for f in hot["facts"]]
                if visible:
                    self.assertIn(rec_id, [r["id"] for r in found["results"]], label + ": found by search")
                else:
                    self.assertNotIn(marker, json.dumps(found["results"], ensure_ascii=False), label + ": marker leaked to search")
                    self.assertNotIn(marker, hot_out, label + ": marker leaked to --hot")
                self.assertEqual(rec_id in hot_ids, in_hot, label + ": in --hot")


if __name__ == "__main__":
    unittest.main()
