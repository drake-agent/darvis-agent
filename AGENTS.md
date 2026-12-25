# Darvis — agent guide

Darvis is a superagent: a persistent agent system that orchestrates coding agents (Codex, Claude Code, ACP workers),
with a work board (Dasks) and a pen and an endless canvas that make coding projects easier to steer. New work fits that
shape: the canvas (`DarvisUI/CallCanvas*.swift`, `WorkCanvas.swift`, `CanvasScroll.swift`) and the pen
(`CallCanvasPen.swift`, Redline) are where the user points at work. Its faces are a macOS notch app and an iPhone
companion that take work by voice or text and keep tasks, approvals and results. The Mac runs and stores everything;
the phone pairs with it. The code is the source of truth (see "No spec, design or status docs" below).

## Folder map

```text
src/Package.swift          the Swift package: every target below
src/Sources/DarvisCore     task model, stores (TaskStore, SwarmStore), pairing, secrets, rules shared by Mac and phone
src/Sources/DarvisHost     the Mac host: runs Codex/Claude/ACP sessions, conversation tools, phone relay, settings registry
src/Sources/DarvisUI       SwiftUI screens and view models shared by Mac and phone, voice/call engines, design tokens
src/Sources/DarvisMac      the Mac app (executable `darvis`): app setup, notch, call window, settings, --render-* modes
src/Sources/DarvisSelfTest the checks (executable `darvis-selftest`): mode table, default suite, fixtures
src/Sources/DarvisChrome   Chrome bridge protocol; DarvisChromeBridge is its native-messaging executable
src/Sources/DarvisTraceKit run-trace replay; DarvisTrace is the `darvis-trace` CLI
src/Sources/AmbientContextKit, SpeexDSP                  small libraries (ambient context, echo cancel)
src/Sources/DarvisAsk, DarvisAgentHook                    tiny CLIs (`darvis-ask`, the agent hook sender)
src/Tests                  run-trace fixtures
src/iOS                    the iPhone app and its Xcode project (not built by CI)
scripts                    build, release, CI helpers and their python tests (scripts/tests)
design                     COPY.md (app copy standard), copy baseline, statecharts
assets, chrome-extension   the sphere character, the app icon, the call background, the Chrome extension
```

## Build and check

- Mac app: `bash scripts/build-mac.sh` (details under "Where things are"). iPhone: Xcode.
- All default checks: `swift run --package-path src darvis-selftest` (prints `DARVIS_SELFTEST_OK`). One mode:
  `swift run --package-path src darvis-selftest --<mode>` (after a build, the binary is also at
  `src/.build/debug/darvis-selftest`). The mode table: `swift run --package-path src darvis-selftest --list-modes`.
  What CI runs is decided by the lane lists in ci.yml, not by the table.
- Design rules alone, no build: `python3 scripts/check-design-rules.py`. Widget contract: `bash scripts/check-widget-contracts.sh`.
- CI (.github/workflows/ci.yml): job `mac` (required) builds `darvis` and `darvis-selftest` and runs the
  "Selftests" lanes one after another, each with one worker per core (`hw.ncpu`): A the default suite, B, D and E the other deterministic modes (each worker one mode at a time
  in its own fake home; a mode whose log shows DARVIS_SELFTEST_OK fell through and fails), C stored-data compatibility
  pins, F the python script tests (scripts/tests, eve). No lane takes a lock: checks use free ports. Job
  `ci-heavy` runs on ready PRs: trace isolation (scripts/check-selftest-trace-isolation.sh).

## Where a change goes

- A new check: a function in its own file in src/Sources/DarvisSelfTest, plus one row in a
  `SelfTestModes+Slot<NN>.swift` (plain modes) or an inline branch in `SelfTest.swift` (modes that take values or start child processes). To run it in
  CI, add the flag to one lane list in ci.yml (B, D or E; a listener takes a free port, `startOnFreePort`) and give
  its table row that lane's `ci` tag, so `--list-modes` shows where it runs. A check for the default suite is a call in the default suite at the
  end of `SelfTest.main`.
- A new `TaskRecord` field: list it in `PhoneTaskFilter.recordFields` (src/Sources/DarvisHost/PhoneTaskFilter.swift)
  with whether the phone may see it. A `.filtered` field must also be removed or masked in `PhoneTaskFilter.record(_:)`
  and get a case in `DarvisSelfTest/PhoneSecretCheck.swift`; `--phone-secret` fails otherwise.
- A new settings row: its page in `DarvisMac/DarvisSettingsView.swift` and its search entry in
  `SettingsIndexEntry.all` (`DarvisMac/SettingsSidebar.swift`).
- A new conversation tool: `DarvisHost/ConversationTools*.swift` and its entry in
  `DarvisCore/ConversationToolCatalog.swift` with a deliberate undo mark; `--irreversible-gate` lists the irreversible ones.
- Screens: the screen map below. UI numbers: the token rules below. App strings: design/COPY.md.
- Files on risk-paths.txt (stores, pairing, keychain, secrets, relay, Chrome manifest) get a stricter review.

## App copy (Korean UI strings)

App copy follows `design/COPY.md` (copy standard v3: labels for chrome, 해요체 only for Darvis's own speech and confirm questions, one lexicon word per state). `darvis-selftest --copy-lint` checks it; `design/copy-baseline.tsv` may only shrink.

## UI tokens (colors, spacing, radius, text size)

UI code never writes a raw design number; `darvis-selftest` (CI) fails when a file gains one.
- Colors: a `DarvisTheme` role (`canvas`, `cardFill`, `accent`, `onAccent`, `attention`, `success`, `error`, `statusColor`), never `Color(red:)`/`Color(white:)`.
- Spacing: `.darvisPadding(.regular)`, `.darvisPadding(.horizontal, .roomy)`, `VStack(spacing: DarvisSpace.tight.value)`. Steps by role: `hairline` 2, `tight` 4, `compact` 8, `regular` 12, `roomy` 16, `loose` 20, `section` 24. `0` is fine.
- Corners: `DarvisRadius` `.chip` 4, `.control` 8, `.field` 12, `.card` 16, `.panel` 20 (`.darvisCorner(.card)`).
- Text: a system text style (`.body`, `.caption`) first; else `.darvisFont(.body)` (`DarvisTextSize`).
- A step you need is missing: add it to `src/Sources/DarvisUI/DarvisScale.swift` (or a color role to `DarvisTheme.swift`) with a one-line comment on its role, then use it.
- Truly not a token (character art, a measured notch cutout): end the line with `// design-ok: <why>`.
- Check alone, no build: `python3 scripts/check-design-rules.py`. `scripts/design-rules-baseline.json` only goes down (`--update` after a cleanup); never raise a count to pass.

## Run traces (debugging an agent run)

Darvis can record each task as a redacted run trace: `~/Library/Application Support/Darvis/traces/<task id>.jsonl`. A trace holds store changes, approvals, tool calls, and Codex/Claude wire lines. Secrets, pictures and streaming deltas are cut out. Recording is off by default.

- To turn it on, run `defaults write app.darvis darvis.trace.enabled -bool YES` and relaunch. You can also start Darvis with `DARVIS_TRACE=1`.
- To turn it off, run `defaults delete app.darvis darvis.trace.enabled`.

Investigate a failure yourself with `darvis-trace` (built with `swift build`, next to `darvis-selftest`):

1. `darvis-trace list --since 2h --status unknown`: find the run.
2. `darvis-trace check <trace>`: see which rule broke and at which line. The rules are the approval and acceptance rules in `src/Sources/DarvisCore/TraceCheck.swift`.
3. `darvis-trace show <trace> --from N --to M`: read the lines around that point.
4. `darvis-trace replay <trace>`: run it again against a fake Codex app-server, with no model, and compare. This works for Codex coding tasks only.
5. `darvis-trace wire <trace>`, then `darvis-trace branch <trace> <N> decline|<lines.jsonl>`: replay up to wire line N and try a different decision or different app-server answers. The branch is written next to the trace, and the original is never changed.
6. `darvis-trace fuzz <trace> 50`: replay under seeded timing faults to shake out races.

Exit codes: 0 means fine, 1 means a rule broke or the replay differs, 2 means the trace could not be read or replayed.

Keep a fixed failure as a regression: copy its trace into `src/Tests/TraceFixtures/` and replay it with `darvis-selftest --trace-replay <file>`.

## Where things are (screen map)

Build: `bash scripts/build-mac.sh` (a Mac with only the Command Line Tools falls back to CLT `swift-build` + the 26.5 SDK by itself; add `DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=-` for a preview build). iPhone: `xcodebuild -project src/iOS/Darvis.xcodeproj -scheme Darvis -sdk iphonesimulator` (Xcode).

Shoot a screen headless: `build/Darvis.app/Contents/MacOS/darvis --render-<name> <dir>` writes PNGs (some modes also assert and exit 1). Offscreen capture (`cacheDisplay`, `ImageRenderer`) cannot composite Liquid Glass: the open notch's `.glassEffect` shell comes out as colour wedges and a rainbow rim, and `.glassProminent` buttons come out blank. Neither is on the real screen, where the open notch is black and white. Shoot glass screens with `--reduce-transparency` added (solid surface, same layout and motion), and judge the glass itself from a real screen capture of the running app.

| On screen | Code | Shoot |
|---|---|---|
| Notch, folded / open panel | `DarvisMac/NotchPanelController.swift`, `DarvisUI/DarvisNotchWorkspace.swift`, `DarvisUI/DarvisPanelHeader.swift` | `--render-panel`, `--render-panel-motion` |
| Conversation (empty, turns, composer) | `DarvisUI/DarvisConversationView.swift`, `DarvisUI/ConversationTaskCard.swift`, `DarvisUI/ConversationComposer.swift` | `--render`, `--render-main-convo` |
| Torn-off conversation window (header dragged down, 떼어내기) | `DarvisUI/DetachedConversation.swift`, `DarvisMac/DetachedConversationController.swift`, `DarvisMac/NotchPanelController+Detach.swift` | `--render-detached` |
| Approval card | `DarvisUI/CodexApprovalForm.swift` | `--render-approval` |
| Run outputs (strip under the answer, result card thumbnails) | `DarvisUI/TaskOutputStrip.swift`, `DarvisUI/ResultCard.swift`, `DarvisMac/ResultCardController.swift` | `--render-result-strip` |
| Codex question | `DarvisUI/CodexQuestionForm.swift` | `--render-question` |
| Outside agent ask (permission, decision card, receipt) | `DarvisUI/AgentAskRow.swift`, `DarvisUI/AgentInboxModel.swift` | `--render-agent-ask` |
| Call window | `DarvisUI/CallWindowView.swift`, `DarvisUI/CallHeardColumn.swift`, `DarvisMac/CallWindowController.swift` | `--render-call-window`, `--render-call-lite` |
| Settings (all pages) | `DarvisMac/DarvisSettingsView.swift`, `DarvisMac/SettingsSidebar.swift` (search index) | `--render-settings` |
| 에이전트 연결 | `DarvisMac/AgentConnectView.swift` | `--render-agent-connect` |
| 처음 설정 (onboarding) | `DarvisMac/DarvisOnboardingView.swift` | `--render-settings` (`onboarding-*`), `--render-guest-onboarding` |
| 사용 가이드 | `DarvisMac/UsageGuide.swift`, phone `DarvisUI/PhoneUsageGuide.swift` | `--render-guide` |
| Mission, 생각 녹음, text grab, point-ask | `DarvisUI/MissionCard.swift`, `DarvisMac/ThoughtMemoScreen.swift`, `DarvisMac/TextGrabController.swift`, `DarvisMac/PointingController.swift` | `--render-mission`, `--render-thought-memo`, `--render-text-grab`, `--render-point-ask` |
| iPhone screens | `src/iOS/DarvisPhoneApp.swift`, `DarvisUI/Phone*.swift` | simulator env: `DARVIS_PHONE_PREVIEW=<idle\|running\|result\|question\|approval>`, `DARVIS_PHONE_OPEN=<settings\|guide\|thoughts\|thought>`, `DARVIS_PHONE_GUIDE=1` (no preview chips) |

Design tokens: `src/Sources/DarvisUI/DarvisTheme.swift` (canvas, accent, attention, success, `fieldRadius`, `notchInset`, `sectionSpacing`). Use them instead of literal colours and radii.

Screen words vs code names: 노치 옆 방울 = `satellites` / `NotchSatellites.swift`; 방울을 누르면 바로 처리 = `bubbleBar` / `BubbleBar.swift`; 조작부 = `NotchControlBar.swift`; 접힌 노치의 답 한 줄 = `AnswerStrip.swift`; 결과 카드 = `ResultCardController.swift`.

## No spec, design or status docs

The code is the source of truth. Do not add ADRs, specs, design notes, plans, impact maps, feature docs or status/deploy logs to this repo; they drift and mislead agents. Put the why in the PR text or a short code comment, and live state in your issue tracker. `design/COPY.md`, `design/DESIGN.md` and `DARVIS-SOUL.md` stay.
