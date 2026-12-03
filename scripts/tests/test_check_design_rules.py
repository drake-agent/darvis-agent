"""scripts/check-design-rules.py: the raw-design-value ratchet the default darvis-selftest runs."""
import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location("check_design_rules", ROOT / "scripts" / "check-design-rules.py")
rules = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(rules)


class ScanTextTests(unittest.TestCase):
    def test_flags_each_raw_value_kind(self):
        text = "\n".join([
            "Color(red: 1, green: 0, blue: 0)",
            ".font(.system(size: 13, weight: .bold))",
            "RoundedRectangle(cornerRadius: 12, style: .continuous)",
            ".padding(.horizontal, 16)",
            "VStack(spacing: 8) {",
        ])
        hits = rules.scan_text(text)
        self.assertEqual(hits, {"raw-color": [1], "raw-font-size": [2], "raw-radius": [3],
                                "raw-padding": [4], "raw-spacing": [5]})

    def test_ternary_radius_param_and_line_spacing(self):
        text = "\n".join([
            ".padding(compact ? 12 : 16)",
            ".padding(.bottom, notch ? 0 : 8)",
            "VStack(spacing: wide ? DarvisSpace.loose.value : 10) {",
            ".dasksGlass(radius: 20)",
            ".lineSpacing(3)",
            ".padding(notch ? 0 : DarvisSpace.compact.value)",
            ".blur(radius: 4)",
            ".lineSpacing(DarvisLeading.prose.value)",
        ])
        self.assertEqual(rules.scan_text(text), {"raw-ternary": [1], "raw-ternary-else": [1, 2, 3],
                                                  "raw-radius-param": [4], "raw-line-spacing": [5]})

    def test_retired_text_styles(self):
        text = (".font(.subheadline)\nFont.footnote.weight(.medium)\n.font(.callout)\n// .subheadline in a comment\n"
                ".font(.system(Font.TextStyle.subheadline))")
        self.assertEqual(rules.scan_text(text), {"retired-text-style": [1, 2, 5]})

    def test_tokens_zero_and_computed_sizes_pass(self):
        text = "\n".join([
            ".darvisPadding(.horizontal, .roomy)",
            "VStack(spacing: 0) {",
            ".padding(0)",
            "RoundedRectangle(cornerRadius: DarvisRadius.card.value)",
            ".font(.system(size: diameter * 0.4))",
            "HStack(spacing: DarvisSpace.tight.value) {",
            "VStack(spacing: 10) {",
        ])
        self.assertEqual(rules.scan_text(text), {"raw-spacing": [7]})

    def test_escapes_and_comments(self):
        text = "\n".join([
            ".padding(7) // design-ok: matches the notch cutout",
            "// .padding(12) was here",
            'Text("spacing: 8 // not code")',
            "/* cornerRadius: 12",
            "   still a comment */ .padding(5)",
        ])
        self.assertEqual(rules.scan_text(text), {"raw-padding": [5]})
        self.assertEqual(rules.scan_text("// design-ok-file: character art\n.padding(3)"), {})

    def test_multiline_calls_and_other_call_shapes(self):
        text = "\n".join([
            ".padding(",
            "    12",
            ")",
            "Color(.sRGB, red: 0.1, green: 0.2, blue: 0.3)",
            'Text("Hi").cornerRadius(12)',
            "NSFont.systemFont(ofSize: 13)",
            "NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)",
        ])
        self.assertEqual(rules.scan_text(text), {"raw-padding": [1], "raw-color": [4], "raw-radius": [5],
                                                 "raw-font-size": [6, 7]})

    def test_every_number_spelling_counts_and_zero_is_free(self):
        for literal in ("16", "1_6", "16.0", "1.6e1", "0x10"):
            self.assertEqual(rules.scan_text(f".padding({literal})"), {"raw-padding": [1]}, literal)
        for literal in ("0", "0.0", "0x0", "0_0"):
            self.assertEqual(rules.scan_text(f"VStack(spacing: {literal})"), {}, literal)

    def test_strings_never_count_or_escape(self):
        self.assertEqual(rules.scan_text('Text("Example: .padding(12)")'), {})
        self.assertEqual(rules.scan_text('let s = """\n.padding(9)\n"""\n.padding(6)'), {"raw-padding": [4]})
        self.assertEqual(rules.scan_text('Text(#"a " .padding(9)"#).padding(5)'), {"raw-padding": [1]})
        self.assertEqual(rules.scan_text('Text("// design-ok: x").padding(12)'), {"raw-padding": [1]})
        self.assertEqual(rules.scan_text('Text("// design-ok-file: x")\n.padding(12)'), {"raw-padding": [2]})

    def test_interpolation_is_code_and_raw_escapes_stay_string(self):
        self.assertEqual(rules.scan_text('Text("Example \\(on ? ".padding(12)" : "")")'), {})
        self.assertEqual(rules.scan_text('Text("\\(on ? "// design-ok-file: demo" : "")")\n.padding(12)'),
                         {"raw-padding": [2]})
        self.assertEqual(rules.scan_text('Text("\\(label(font: .system(size: 13)))")'), {"raw-font-size": [1]})
        self.assertEqual(rules.scan_text('Text(#"a \\#"# .padding(12)"#)'), {})
        self.assertEqual(rules.scan_text('Text(#"x \\#(v.padding(7))"#)'), {"raw-padding": [1]})

    def test_block_comments_nest_and_end(self):
        self.assertEqual(rules.scan_text("/* .padding(12) */"), {})
        self.assertEqual(rules.scan_text("// /* example\n.padding(12)"), {"raw-padding": [2]})
        self.assertEqual(rules.scan_text("/* a /* b */ .padding(3) */ .padding(4)"), {"raw-padding": [1]})


class ColorAndHarnessTests(unittest.TestCase):
    def test_colors_built_from_data_pass(self):
        self.assertEqual(rules.scan_text("Color(red: light.red, green: light.green, blue: light.blue)"), {})
        self.assertEqual(rules.scan_text("Color(hue: hue, saturation: 1, brightness: 1)"), {})
        self.assertEqual(rules.scan_text("Color(red: 7 / 255, green: 8 / 255, blue: 15 / 255)"), {"raw-color": [1]})
        self.assertEqual(rules.scan_text("Color(white: 0.4)"), {"raw-color": [1]})

    def test_harness_files_are_skipped(self):
        for name in ("DarvisMac/CallWindowRender.swift", "DarvisMac/PanelChecks.swift", "DarvisMac/ChoreoCheck.swift",
                     "DarvisMac/SettingsRenderCheck.swift"):
            self.assertTrue(rules.is_harness("src/Sources/" + name), name)
        for name in ("DarvisMac/ShortcutRecorder.swift", "DarvisUI/CallWindowView.swift", "DarvisMac/NewRender.swift"):
            self.assertFalse(rules.is_harness("src/Sources/" + name), name)
        for name in rules.HARNESS_FILES:
            self.assertTrue((ROOT / name).is_file(), f"{name} is listed as a harness but does not exist")

    def test_frame_and_opacity_literals(self):
        text = "\n".join([
            ".frame(width: 44, height: 44)",
            ".frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)",
            ".frame(width: DarvisTarget.minimum, height: 0)",
            ".frame(width: notch ? 44 : side)",
            ".frame(width: side * 2).opacity(level * 0.5)",
            ".foregroundStyle(.white.opacity(0.6)).opacity(isEnabled ? 1 : 0.45)",
            ".opacity(0).opacity(1).opacity(shown ? 1 : 0)",
            ".frame(",
            "    width: 30) // design-ok: measured",
            ".opacity(0.5) // design-ok: art",
        ])
        self.assertEqual(rules.scan_text(text), {"raw-frame": [1, 1, 2, 4], "raw-opacity": [6, 6]})

    def test_rgb_tuples_and_palette_file(self):
        text = ("static let x = tone(night: (34, 36, 46), day: (222, 226, 218))\n"
                "let c = DarvisRGB(red: 7 / 255, green: 0, blue: 0)")
        self.assertEqual(rules.scan_text(text), {"raw-color": [1, 1, 2]})
        self.assertEqual(rules.scan_text(text, rules.COLOR_RULES), {})
        self.assertEqual(rules.scan_text("DarvisRGB(red: rgb.red, green: rgb.green, blue: rgb.blue)"), {})


class FixTests(unittest.TestCase):
    SCALE = {"DarvisSpace": {2.0: "hairline", 4.0: "tight", 8.0: "compact", 12.0: "regular"},
             "DarvisRadius": {16.0: "card"}, "DarvisTextSize": {13.0: "body"}}

    def test_fix_swaps_only_exact_steps(self):
        text = "\n".join([
            "VStack(spacing: 8) {",
            '  Text("a .padding(8)").padding(.horizontal, 12)',
            "  .padding(14).padding([.top, .bottom], 4)",
            "  RoundedRectangle(cornerRadius: 16).font(.system(size: 13, weight: .bold))",
            "  .padding(8) // design-ok: keep",
            "}",
        ])
        new, count = rules.fix_text(text, self.SCALE)
        self.assertEqual(count, 5)
        self.assertEqual(new.split("\n"), [
            "VStack(spacing: DarvisSpace.compact.value) {",
            '  Text("a .padding(8)").darvisPadding(.horizontal, .regular)',
            "  .padding(14).darvisPadding([.top, .bottom], .tight)",
            "  RoundedRectangle(cornerRadius: DarvisRadius.card.value).font(.system(size: DarvisTextSize.body.value, weight: .bold))",
            "  .padding(8) // design-ok: keep",
            "}",
        ])

    def test_fix_keeps_file_escapes_and_edge_expressions(self):
        self.assertEqual(rules.fix_text("// design-ok-file: widget\n.padding(8)", self.SCALE), ("// design-ok-file: widget\n.padding(8)", 0))
        new, _ = rules.fix_text('Text("t").padding([side == "left" ? .leading : .trailing], 8)', self.SCALE)
        self.assertEqual(new, 'Text("t").darvisPadding([side == "left" ? .leading : .trailing], .compact)')

    def test_literal_color_wrapped_in_a_cast_still_counts(self):
        self.assertEqual(rules.scan_text("Color(red: Double(7) / 255, green: 8 / 255, blue: 15 / 255)"), {"raw-color": [1]})
        self.assertEqual(rules.scan_text("Color(red: Double(c.0) / 255, green: 0, blue: 0)"), {})

    def test_fix_frame_and_opacity_steps(self):
        scale = {"DarvisTarget": {44.0: "DarvisTarget.minimum"}, "DarvisOpacity": {0.6: "secondary", 0.45: "disabled"}}
        text = (".frame(width: 44, height: 30).opacity(isEnabled ? 1 : 0.45)\n"
                ".foregroundStyle(.white.opacity(0.60)).opacity(0.7)")
        new, count = rules.fix_text(text, scale)
        self.assertEqual(count, 3)
        self.assertEqual(new, ".frame(width: DarvisTarget.minimum, height: 30).opacity(isEnabled ? 1 : DarvisOpacity.disabled.value)\n"
                              ".foregroundStyle(.white.opacity(DarvisOpacity.secondary.value)).opacity(0.7)")

    def test_fix_replaces_the_file_whole(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scale = root / rules.SCALE_FILE
            scale.parent.mkdir(parents=True)
            scale.write_text((ROOT / rules.SCALE_FILE).read_text())
            view = root / "src/Sources/DarvisUI/V.swift"
            view.write_text("x.frame(minHeight: 44).opacity(0.6)\n")
            with contextlib.redirect_stdout(io.StringIO()):
                rules.fix(root, ["src/Sources/DarvisUI/V.swift"])
            self.assertEqual(view.read_text(), "x.frame(minHeight: DarvisTarget.minimum).opacity(DarvisOpacity.secondary.value)\n")
            self.assertEqual(sorted(p.name for p in view.parent.iterdir()), ["DarvisScale.swift", "V.swift"])

    def test_scale_is_read_from_the_swift_file(self):
        scale = rules.read_scale(ROOT)
        self.assertEqual(scale["DarvisSpace"][12.0], "regular")
        self.assertEqual(scale["DarvisRadius"][16.0], "card")
        self.assertEqual(scale["DarvisTextSize"][13.0], "body")
        self.assertEqual(scale["DarvisTarget"][44.0], "DarvisTarget.minimum")
        self.assertEqual(scale["DarvisOpacity"][0.6], "secondary")


class RatchetTests(unittest.TestCase):
    def run_check(self, root, update=False):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = rules.check(root, root / "baseline.json", update=update, init=False)
        return code, out.getvalue()

    def make_repo(self, files, baseline):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for name, text in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        (root / "baseline.json").write_text(json.dumps({"files": baseline}))
        return root

    def test_new_raw_value_fails_and_names_the_line(self):
        root = self.make_repo({"src/Sources/DarvisMac/Card.swift": ".padding(8)\n.padding(12)\n"},
                              {"src/Sources/DarvisMac/Card.swift": {"raw-padding": 1}})
        code, out = self.run_check(root)
        self.assertEqual(code, 1)
        self.assertIn("raw-padding 2 > allowed 1 (lines 1, 2)", out)

    def test_new_file_starts_at_zero(self):
        root = self.make_repo({"src/iOS/New.swift": "Color(white: 0.5)\n"}, {})
        code, out = self.run_check(root)
        self.assertEqual(code, 1)
        self.assertIn("src/iOS/New.swift: raw-color 1 > allowed 0", out)

    def test_token_files_are_exempt(self):
        root = self.make_repo({"src/Sources/DarvisUI/DarvisTheme.swift": "Color(red: 1, green: 1, blue: 1)\n"}, {})
        self.assertEqual(self.run_check(root)[0], 0)

    def test_update_lowers_but_never_raises(self):
        root = self.make_repo({"src/Sources/DarvisUI/A.swift": ".padding(8)\n",
                               "src/Sources/DarvisUI/B.swift": ".padding(8)\n.padding(4)\n"},
                              {"src/Sources/DarvisUI/A.swift": {"raw-padding": 3},
                               "src/Sources/DarvisUI/B.swift": {"raw-padding": 1},
                               "src/Sources/DarvisUI/Gone.swift": {"raw-color": 2}})
        code, _ = self.run_check(root, update=True)
        self.assertEqual(code, 1)
        written = (root / "baseline.json").read_text()
        self.assertIn('    "src/Sources/DarvisUI/A.swift": {"raw-padding": 1},\n', written)
        files = json.loads(written)["files"]
        self.assertEqual(files, {"src/Sources/DarvisUI/A.swift": {"raw-padding": 1},
                                 "src/Sources/DarvisUI/B.swift": {"raw-padding": 1}})

    def test_repo_is_within_its_baseline(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = rules.check(ROOT, rules.BASELINE, update=False, init=False)
        self.assertEqual(code, 0, out.getvalue())


if __name__ == "__main__":
    unittest.main()
