"""Regression checks for button hit-target bugs and floating-panel click-through on macOS."""
from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
UI_DIRS = (
    ROOT / "src/Sources/DarvisUI",
    ROOT / "src/Sources/DarvisMac",
    ROOT / "src/iOS",
)

OUTSIDE_HIT_MODIFIERS = (
    ".background(",
    ".contentShape(",
    ".frame(minHeight:",
    ".frame(minWidth:",
)


def find_outside_button_modifiers() -> list[str]:
    violations: list[str] = []
    for base in UI_DIRS:
        for path in sorted(base.rglob("*.swift")):
            lines = path.read_text(encoding="utf-8").splitlines()
            for i, line in enumerate(lines):
                if ".buttonStyle(" not in line:
                    continue
                if "DarvisMenuActionStyle" in line:
                    continue
                ctx = "\n".join(lines[max(0, i - 4) : i + 1])
                if not re.search(r"\bButton\s*(\(|\{)", ctx) and not lines[i - 1].strip().endswith("}"):
                    continue
                for j in range(i + 1, min(len(lines), i + 12)):
                    stripped = lines[j].strip()
                    if not stripped or stripped.startswith("//"):
                        continue
                    if not stripped.startswith("."):
                        break
                    if "hit-ok:" in stripped:
                        continue
                    for bad in OUTSIDE_HIT_MODIFIERS:
                        if bad in stripped:
                            rel = path.relative_to(ROOT)
                            violations.append(f"{rel}:{j + 1} `{stripped}` after `{line.strip()}`")
    return violations


class ButtonUXRegressionTests(unittest.TestCase):
    def test_no_hit_target_modifiers_outside_button_style(self) -> None:
        violations = find_outside_button_modifiers()
        self.assertEqual(
            violations,
            [],
            "Put background/contentShape/minHeight inside Button's label: or into ButtonStyle:\n"
            + "\n".join(violations),
        )

    def test_floating_panels_use_click_through_hosting_view(self) -> None:
        required_files = [
            "src/Sources/DarvisMac/CallWindowController.swift",
            "src/Sources/DarvisMac/CallWindowController+Pill.swift",
            "src/Sources/DarvisMac/ResultCardController.swift",
            "src/Sources/DarvisMac/ApprovalAlertController.swift",
            "src/Sources/DarvisMac/RunningSessionsController.swift",
            "src/Sources/DarvisMac/HomeDeckLive.swift",
            "src/Sources/DarvisMac/DetachedConversationController.swift",
            "src/Sources/DarvisMac/RedlineController.swift",
        ]
        for rel in required_files:
            text = (ROOT / rel).read_text(encoding="utf-8")
            self.assertIn("ClickThroughHostingView", text, f"{rel} should use ClickThroughHostingView for first-click reliability")

    def test_call_window_does_not_steal_clicks_with_background_drag(self) -> None:
        text = (ROOT / "src/Sources/DarvisMac/CallWindowController.swift").read_text(encoding="utf-8")
        self.assertNotIn("window.isMovableByWindowBackground = true", text)
        self.assertIn("window.isMovableByWindowBackground = false", text)

    def test_notch_header_tear_excludes_right_wing_buttons(self) -> None:
        text = (ROOT / "src/Sources/DarvisMac/NotchPanelController+Detach.swift").read_text(encoding="utf-8")
        self.assertIn("rightWingReservedWidth", text)


if __name__ == "__main__":
    unittest.main()
