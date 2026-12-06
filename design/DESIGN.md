# Darvis UI Design Rules (Subtraction Standard)

Use this guide alongside `design/COPY.md` (strings) and `src/Sources/DarvisUI/DarvisScale.swift` + `DarvisTheme.swift` (tokens).

## 1. Hardware-Black Notch Fusion (No Stacked Liquid Glass)
- The open notch shell stays seamless `#000` across its upper ~72% so it extends naturally from the physical MacBook camera housing; only the bottom skirt may soften subtly toward the desktop.
- Outer rim stays at a single whisper hairline (`DarvisOpacity.edge`, `0.08`) — never `0.22+` white outlines or glowing rings around the shell.
- Never nest `.darvisGlass(...)` controls inside an already-dark notch panel. Controls inside the notch use matte `DarvisTheme.notchSurface` with `DarvisOpacity.edge` hairlines.

## 2. One Elevated Surface per Panel
- Conversation turns, agent progress lines, and work receipts sit directly on the hardware-black canvas with typography and `1px` dividers (`DarvisOpacity.wash` / `edge`) — no nested card boxes around every section.
- Reserve an elevated matte surface (`DarvisTheme.notchSurface`, `DarvisRadius.card`, `DarvisOpacity.edge` stroke) strictly for the single interactive focal point:
  - Active **결재함** (`NotchDecisionTray`) when something waits on Alex
  - The unified **Composer** container at the bottom

## 3. Restrained Signal Color
- Default chrome is monochrome (pure white primary, `DarvisOpacity.secondary` secondary, `DarvisOpacity.disabled` tertiary, tabular monospaced digits for timers and diffs).
- Never wrap the open notch or decision card in loud full-perimeter amber outlines (`NotchActivityTrack` / amber borders).
- Semantic color appears only as a surgical signal:
  - **Amber** (`DarvisTheme.attention`): 6–8pt status dot for waiting decisions (`결재함`, history badge)
  - **Sky blue** (`DarvisTheme.work`): `work` mode toggle fill and composer hairline while targeting a coding agent
  - **Red** (`DarvisTheme.redline` / `redlineSoft`): Redline pen accent and call hang-up control
  - **Green** (`DarvisTheme.success`): verified / completed checkmarks and `+diff` counts

## 4. Chrome Budgets & Unified Mode Grammar
- **Open Notch Header (right wing)**: 4 compact circular ghost controls (`통화`, `기록` with dot badge, `···` menu containing `설정…` and `창으로 떼어내기`, `접기`). Avoid adding standalone icon buttons to the header; secondary actions live in `···` or direct gestures (drag header to detach).
- **Folded Notch**: Keep status inside the hardware-black wings (`NotchLiveLine` left wing = compact task/file context up to 150pt; right wing = `+diff −diff` + tabular timer). Floating side bubbles (`NotchSatellites`) stay off by default so the menu bar remains uncluttered.
- **Unified Composer**: Field + send on top, model/depth picker (`ConversationEngineChip`, borderless inside the notch) and `chat | work` pill (`ComposerModeSwitch`) inside the same matte card separated by a `1px` hairline.
- **Call Window**:
  - Top bar owns window/mode chrome: live screen context (left), **`chat | work`** segmented toggle (center, matching the notch composer and `⌘⇧W`), timer + **`노치로`** button (right).
  - Stage stays uncluttered: Darvis orb + live caption only — no redundant idle `"듣는 중"` / listening hint below the caption.
  - Bottom dock is a single dark capsule (`CallCapsuleDock`) with 3 groups separated by hairlines: `[mic, screen, keyboard] | [red pen icon-only, canvas(rectangle.3.group + badge)] | [red hang-up]`.
- **Call Redline Pen**: Turning on the pen shrinks the call into one floating Dock-top mini bar (`RedlineCallLayout.barFrame`, `visibleFrame.minY + 16`) with orb, `사진 N` chip, live line (plus fixed non-truncating countdown/`취소` badge during undo windows), `펜 | 커서` toggle, `통화로` restore, and end — with **no `보내기` button** (in-call voice auto-attaches marks live; `⌃⌥L` toggles).

## 5. Token Discipline
- Never add raw color, spacing, radius, font size, or opacity literals in UI views; use `DarvisTheme`, `DarvisSpace`, `DarvisRadius`, `DarvisTextSize`, and `DarvisOpacity`.
- Verify every UI change with `python3 scripts/check-design-rules.py` and keep `scripts/design-rules-baseline.json` flat or lower.
