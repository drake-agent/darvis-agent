"""Regression tests beyond the locked table: spellings that still leaked under the card's literal rule.

Same harness as the locked test (temp wiki, one visible control, all three entry points as a subprocess).
"""
import json
import tempfile
import unittest

import test_darvis_recall_visibility as locked
from test_darvis_recall_visibility import CONTROL, STORE, doc

REGRESS = [
    ("block_list_unindented", lambda m: doc(m, "darvis:", "- hidden"), False, False, "darvis: hidden"),
    ("block_list_two_items", lambda m: doc(m, "darvis:", "  - hidden", "  - hot"), False, False,
     "unparseable darvis tag"),
    ("tab_after_colon", lambda m: doc(m, "darvis:\thidden"), False, False, "darvis: hidden"),
    ("quoted_with_comment", lambda m: doc(m, 'darvis: "hidden" # x'), False, False, "darvis: hidden"),
    ("upper_key_and_value", lambda m: doc(m, "DARVIS: Hidden"), False, False, "darvis: hidden"),
    ("tab_indented_key", lambda m: doc(m, "\tdarvis: hidden"), False, False, "unparseable darvis tag"),
    ("comma_list", lambda m: doc(m, "darvis: [hidden, hot]"), False, False, "unparseable darvis tag: hidden, hot"),
    ("blank_line_before_fence", lambda m: b"\n" + doc(m, "darvis: hidden"), False, False,
     "darvis tag outside frontmatter"),
    ("double_bom", lambda m: b"\xef\xbb\xbf\xef\xbb\xbf" + doc(m, "darvis: hidden"), False, False,
     "darvis tag outside frontmatter"),
    ("four_dash_close", lambda m: doc(m, "darvis: hidden").replace(b"\n---\n", b"\n----\n", 1), False, False,
     "unterminated frontmatter"),
    ("block_list_after_comment", lambda m: doc(m, "darvis:", "  # private", "", "  - hidden"), False, False,
     "darvis: hidden"),
    ("block_list_two_items_after_comment", lambda m: doc(m, "darvis:", "  - hot", "  # x", "  - hidden"), False, False,
     "unparseable darvis tag"),
    ("early_fence_trailing_space", lambda m: doc(m, "--- ", "darvis: hidden"), False, False, "darvis: hidden"),
    ("early_fence_tab_unterminated", lambda m: ("---\ntitle: Fixture " + m + "\n---\t\ndarvis: hidden\nbody " + m + "\n")
     .encode("utf-8"), False, False, "unterminated frontmatter"),
    ("bom_then_bare_tag", lambda m: ("\ufeffdarvis: hidden\nSynthetic body " + m + "\n").encode("utf-8"), False, False,
     "darvis tag outside frontmatter"),
    ("line_separator_value", lambda m: doc(m, "darvis:\u2028hidden"), False, False, "unparseable darvis tag"),
    ("vertical_tab_value", lambda m: doc(m, "darvis:\vhidden"), False, False, "unparseable darvis tag"),
    ("line_separator_before_key", lambda m: doc(m, "note: x\u2028darvis: hidden"), False, False,
     "unparseable darvis tag"),
    ("lone_cr_before_key", lambda m: doc(m, "note: x\rdarvis: hidden"), False, False, "unparseable darvis tag"),
    ("double_cr_fence", lambda m: ("---\ntitle: Fixture " + m + "\n---\r\r\ndarvis: hidden\nbody " + m + "\n")
     .encode("utf-8"), False, False, "unterminated frontmatter"),
    ("hot_upper_with_comment", lambda m: doc(m, "Darvis: HOT # c"), True, True,
     "distilled (all visible; opt-out with darvis: hidden)"),
]


class RecallVisibilityRegressTest(locked.RecallVisibilityTest):
    test_decision_table = None

    def test_regress_table(self):
        for index, (name, builder, visible, in_hot, reason) in enumerate(REGRESS):
            marker = "zregmark%02dq" % index
            with self.subTest(fixture=name), tempfile.TemporaryDirectory() as root:
                self.build(root, name, builder(marker))
                rec_id = STORE + "/" + name
                explained = self.explain(root)
                self.assertEqual(explained[rec_id][0], "VISIBLE" if visible else "hidden")
                self.assertTrue(explained[rec_id][1].startswith(reason), explained[rec_id][1])
                self.assertEqual(explained[STORE + "/" + CONTROL][0], "VISIBLE")
                _, found = self.search(root, marker)
                hot_out, hot = self.hot(root)
                hot_ids = [f["id"] for f in hot["facts"]]
                if visible:
                    self.assertIn(rec_id, [r["id"] for r in found["results"]])
                else:
                    self.assertNotIn(marker, json.dumps(found["results"], ensure_ascii=False))
                    self.assertNotIn(marker, hot_out)
                self.assertEqual(rec_id in hot_ids, in_hot)


if __name__ == "__main__":
    unittest.main()
