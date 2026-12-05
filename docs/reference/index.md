# Darvis Reference

This page lists verified keyboard shortcuts, macOS permissions, Swift executables, CLI flags, build scripts, Chrome extension settings, and runtime paths.

## Global Keyboard Shortcuts

Default shortcuts are registered in `HotKeyRegistry.swift`, `TalkShortcut.swift`, `ThoughtMemo.swift`, `CallWindowChrome.swift`, `RedlineController.swift`, `TextGrabController.swift`, `RunningSessionsController.swift`, and `WindowTilingHotKeys.swift`. Customize them in **Settings → 단축키** (Shortcuts).

| Default Shortcut | Trigger | Action |
|---|---|---|
| **⌃⌥** | Hold & release | Push-to-talk voice turn |
| **⌃⇧** | Hold, draw & release | Point-and-ask on screen |
| **⌥⌘** | Hold & release | Dictate into the active text field |
| **⌃⌥C** | Press | Start or toggle hands-free voice call |
| **⌃⌥L** | Press | Toggle canvas pen (in call) or Redline capture (outside call) |
| **⌃⌥S** | Press | Stop all active speech and tasks (**전부 멈춤**) |
| **⌃⌥R** | Press | Start or stop long thought recording (**생각 녹음**) |
| **⇧⌘2** | Press & drag | Screen text grab (OCR, QR codes, and links) |
| **⌃⌥A** | Press | Toggle running Codex / Claude Code sessions panel |
| **⌃⌘↓** | Press | Tile recently switched windows side by side |
| **⌃⌘←** | Press | Focus previous tiled window |
| **⌃⌘→** | Press | Focus next tiled window |

## macOS Permissions

Permissions declared in `src/Sources/DarvisMac/Info.plist` and requested on first use:

| Permission | macOS Key / Privacy Pane | Used For |
|---|---|---|
| Microphone | `NSMicrophoneUsageDescription` | Voice input, dictation, calls, and thought memos |
| Speech Recognition | `NSSpeechRecognitionUsageDescription` | On-device macOS speech-to-text |
| Screen Recording | Privacy & Security → Screen Recording | Screen reading, point-and-ask, Redline, OCR text grab |
| Accessibility | Privacy & Security → Accessibility | Reading windows, clicking, typing, scrolling, window tiling |
| Calendars | `NSCalendarsFullAccessUsageDescription` | Reading upcoming events and adding approved events |
| Local Network | `NSLocalNetworkUsageDescription` | Local TLS pairing and relay with the iPhone companion |
| Notifications | System Settings → Notifications | Agent questions, approvals, and Dasks decision alerts |

## Swift Package Targets and Executables

Defined in [`src/Package.swift`](../../src/Package.swift) (Swift 6.2, macOS 26 / iOS 26):

| Product | Type | Purpose |
|---|---|---|
| `darvis` | Executable (`DarvisMac`) | macOS notch app, call canvas, settings, and headless render modes |
| `darvis-selftest` | Executable (`DarvisSelfTest`) | Default test suite and deterministic CI verification modes |
| `darvis-ask` | Executable (`DarvisAsk`) | Local Unix-socket CLI to send turns and query tasks, inbox, and usage |
| `darvis-trace` | Executable (`DarvisTrace`) | Run-trace inspector, rule checker, replayer, brancher, and fuzzer |
| `darvis-chrome-bridge` | Executable (`DarvisChromeBridge`) | Native-messaging bridge between Chrome and Darvis |
| `darvis-agent-hook` | Executable (`DarvisAgentHook`) | Hook sender installed into Claude Code and Codex configs |
| `DarvisCore` | Library | Shared models, stores, pairing, routing, and secret filtering |
| `DarvisUI` | Library | Shared SwiftUI views, call canvas, voice engines, and design tokens |
| `AmbientContextKit` | Library | Ambient screen and browser context models |

## CLI Reference

### `darvis` (macOS App Flags)

Run the binary inside the built bundle (`build/Darvis.app/Contents/MacOS/darvis`):

| Flag | Purpose |
|---|---|
| `--health-check <json_path>` | Run SSH, Whisper, `:8093` model, and agent CLI checks; write JSON report and print summary |
| `--render-call-window <dir>` | Render call window and canvas screenshots headless (add `--reduce-transparency` for glass screens) |
| `--render-panel <dir>` | Check and render folded/open notch panel screenshots |
| `--render-settings <dir>` | Render all settings and onboarding pages headless |
| `--render-guide <dir>` | Render Mac usage guide pages headless |
| `--check-notch-frame-time` | Measure notch animation frame timing |

See [`AGENTS.md`](../../AGENTS.md) for the complete screen-to-`--render-*` table.

### `darvis-ask` (Local Automation CLI)

Sends requests to the running Darvis Mac app over its local Unix socket (`src/Sources/DarvisCore/LocalAskCLI.swift`):

```sh
darvis-ask "말" [--wait] [--timeout <seconds>]   # send a turn (shorthand for ask)
darvis-ask ask "말" [--wait] [--timeout <seconds>]
darvis-ask task <id>                              # check status and result of a task
darvis-ask status                                 # check whether Darvis is running and its version
darvis-ask tasks [--limit N]                      # list recent tasks (N: 1–100, default 20)
darvis-ask inbox                                  # list Claude Code / Codex sessions waiting for input
darvis-ask usage                                  # show Claude / Codex plan usage windows
```

Common options: `--json` (machine-readable single-line JSON envelope), `--socket <path>`, `--`, `-h` / `--help`.

Exit codes: `0` finished, `1` refused or failed/cancelled on `--wait`, `2` bad input, `3` waiting on person (`needsPerson: true`), `4` wait timeout, `5` Darvis not running, `6` incompatible protocol version, `7` busy.

### `darvis-trace` (Run-Trace Debugger)

Inspects redacted JSONL run traces under `~/Library/Application Support/Darvis/traces/` (`src/Sources/DarvisTrace/DarvisTraceCLI.swift`):

```sh
darvis-trace list   [--dir D] [--since 2h|1d|<ISO>] [--status S]
darvis-trace check  <trace|dir>
darvis-trace show   <trace> [--from N] [--to M]
darvis-trace wire   <trace>
darvis-trace replay <trace>
darvis-trace branch <trace> <N> decline|<lines.jsonl>
darvis-trace fuzz   <trace> [seeds]
```

Exit codes: `0` OK, `1` rule broken (`TraceCheck`) or replay differs, `2` unreadable or cannot replay.

Enable trace recording before launching Darvis:

```sh
defaults write app.darvis darvis.trace.enabled -bool YES   # or launch with DARVIS_TRACE=1
defaults delete app.darvis darvis.trace.enabled            # disable recording
```

### `darvis-selftest` (Test Runner)

```sh
swift run --package-path src darvis-selftest              # default suite; prints DARVIS_SELFTEST_OK
swift run --package-path src darvis-selftest --list-modes # list every deterministic mode
swift run --package-path src darvis-selftest --copy-lint  # verify Korean UI copy rules
```

## Build and Verification Scripts

| Script | Purpose | Key Environment Variables |
|---|---|---|
| `bash scripts/build-mac.sh` | Build and sign `build/Darvis.app`, bundle `tesseract`, write release manifest | `DARVIS_SIGNING_IDENTITY`, `DARVIS_ALLOW_ADHOC_SIGNING=1`, `DARVIS_TESSERACT`, `DARVIS_APP_OUTPUT`, `DARVIS_PROFILE=guest`, `DARVIS_RELEASE_VERSION`, `DARVIS_RELEASE_CHANNEL=stable` |
| `python3 scripts/check-design-rules.py` | Verify SwiftUI design token rules without compiling | — |
| `bash scripts/check-widget-contracts.sh` | Verify widget contract invariants | — |
| `python3 scripts/darvis-whisper-server.py` | Keep `mlx-whisper` warm on a second Mac over Unix socket | — |
| `bash scripts/check-selftest-trace-isolation.sh` | Verify trace isolation across selftests (`ci-heavy`) | — |

## Chrome Extension

Located in [`chrome-extension/`](../../chrome-extension/manifest.json):

| Field | Value |
|---|---|
| Manifest Version | 3 (`version`: `0.5.0`, `minimum_chrome_version`: `120`) |
| Permissions | `activeTab`, `scripting`, `nativeMessaging`, `tabs`, `storage` |
| Native Messaging Host | `app.darvis.chrome` (bridged by `darvis-chrome-bridge`) |
| Incognito | `not_allowed` |

## Runtime Data and Configuration Paths

Default bundle identifier: `app.darvis` (guest builds use `Darvis Guest`).

| Path | Purpose |
|---|---|
| `~/Library/Application Support/Darvis/soul.md` | Editable Darvis personality and voice rules (see [`DARVIS-SOUL.md`](../../DARVIS-SOUL.md)) |
| `~/Library/Application Support/Darvis/darvis.md` | Editable Darvis working harness (reply order, tool priority, coding handoff) |
| `~/Library/Application Support/Darvis/traces/<task-id>.jsonl` | Redacted run traces when `DARVIS_TRACE=1` or `darvis.trace.enabled` is enabled |
| `~/Library/Application Support/Darvis/agent-inbox/backups/` | Backups of `~/.claude/settings.json` and `~/.codex/config.toml` before hook install |
| `~/Library/Application Support/Darvis/whisper/whisper.sock` | Owner-only Unix socket for `scripts/darvis-whisper-server.py` on a second Mac |

## Related Internal References

- Contributor map, CI lanes, UI tokens, and headless screen capture: [`AGENTS.md`](../../AGENTS.md)
- Voice persona and direct weather response rules: [`DARVIS-SOUL.md`](../../DARVIS-SOUL.md)
- Korean UI copy lexicon and width rules: [`design/COPY.md`](../../design/COPY.md)
