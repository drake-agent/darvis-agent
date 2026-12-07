# Getting Started with Darvis

This tutorial walks you from a fresh checkout to your first hands-free voice coding session on macOS.

## Prerequisites

Install these tools on an Apple-silicon Mac running **macOS 26 or later**:

- **Swift 6.2 or later**: Xcode 26 or the macOS Command Line Tools.
- **Homebrew Tesseract** (required to build `Darvis.app`):
  ```sh
  brew install tesseract
  ```
- **At least one coding agent CLI** installed and signed in:
  - Codex CLI: `brew install --cask codex` and then `codex login`
  - Claude Code: `curl -fsSL https://claude.ai/install.sh | bash` and then `claude`

> [!NOTE]
> `swift build` and `darvis-selftest` do not require `tesseract`. Only `scripts/build-mac.sh` bundles it for local screen OCR.

## 1. Build and Launch Darvis

1. Clone the repository and enter the checkout directory.
2. Run the macOS build script from the git checkout:
   ```sh
   bash scripts/build-mac.sh
   ```
   If you do not have a local code-signing identity, build an ad-hoc preview instead:
   ```sh
   DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=- bash scripts/build-mac.sh
   ```
3. Launch the built app:
   ```sh
   open build/Darvis.app
   ```

The build writes a release manifest from `git` and outputs `build/Darvis.app`. Darvis appears in the macOS notch.

## 2. Grant Permissions When Prompted

macOS asks for each permission the first time a feature uses it. Approve the prompts as you try each workflow:

- **Microphone** and **Speech Recognition**: push-to-talk, dictation, and hands-free calls.
- **Screen Recording**: screen reading, point-and-ask, and OCR text grab.
- **Accessibility**: reading windows, clicking, typing, and tiling windows.
- **Calendars**: schedule answers and approved event creation.
- **Local Network**: pairing with the iPhone companion.

If you decline a prompt, enable it later under **System Settings → Privacy & Security**.

## 3. Connect Your Coding Agent

1. Open Darvis Settings.
2. Select **에이전트 연결** (Connect Agents).
3. Verify that Darvis detects `codex` and/or `claude` on your `PATH`.
4. If an agent is missing, copy the install and sign-in commands from **Settings → 연결** (Connections).

All work runs on your Mac by default. Speech uses macOS recognition, replies use the system voice, and memory stores locally in SQLite.

## 4. Try Push-to-Talk and Point-and-Ask

Use push-to-talk to hand Darvis a quick request from any screen:

1. Hold **⌃⌥** and speak a request.
2. Release both keys to send.
3. Read the one-line reply in the notch or listen to the spoken answer.

<p align="center">
  <img src="../../assets/guide/mac-1.png" alt="Mac usage guide showing push-to-talk with Control-Option" width="46%" />
  &nbsp;
  <img src="../../assets/guide/mac-2.png" alt="Mac usage guide showing point-and-ask circle gesture with Control-Shift" width="46%" />
</p>

To ask about something on your screen:

1. Hold **⌃⇧**.
2. Circle the area on your screen with the cursor and ask your question.
3. Release both keys. Darvis reads the circled region and answers.

## 5. Run Your First Voice Coding Session

Start a hands-free call and open the shared call canvas:

1. Press **⌃⌥C** (or click the call button on the notch).
2. Click **캔버스 열기** (Open Canvas) in the call window.
3. Say what to build, for example: *"Make a budget app and show me."*
4. Watch a job node appear per coding agent with live progress. When the agent produces a preview, its app frame appears beside the node.

<p align="center">
  <img src="../../assets/guide/mac-3.png" alt="Mac usage guide showing hands-free call mode with Control-Option-C" width="48%" />
</p>

To steer a running or finished job with the pen:

1. Press **⌃⌥L** (or click the pen button).
2. Circle a job node, app frame, or diagram box.
3. Speak your next instruction. Darvis attaches a route chip showing where the line went.
4. Press **⌃⌥S** at any time to stop all active work.

![The call canvas showing a turn card, two coding jobs, a live app frame, and pen route chips](../../docs/readme/canvas-pen-route.png)

## 6. Capture Screen Text and Thoughts

Darvis includes two fast capture shortcuts outside calls:

- Press **⇧⌘2** and drag across any screen area to copy text, QR codes, or links into a searchable history.
- Press **⌃⌥R** to record a long spoken thought (**생각 녹음**). Darvis organizes the recording into memo cards.

<p align="center">
  <img src="../../assets/guide/mac-5.png" alt="Mac usage guide showing screen text grab and thought recording shortcuts" width="48%" />
</p>

## Verify Your Setup

Run the deterministic check suites from the repository root:

```sh
swift run --package-path src darvis-selftest
python3 scripts/check-design-rules.py
```

The default selftest prints `DARVIS_SELFTEST_OK` on success.

## Next Steps

- Learn every pen gesture, live app frame edit, and Redline workflow in [Use the Call Canvas and Screen Context](../how-to/use-canvas-and-screen-context.md).
- Configure ACP workers, agent hooks, or a second Apple-silicon Mac in [Connect Coding Agents and a Second Mac](../how-to/connect-coding-agents.md).
- Add the iOS app in [Pair the iPhone Companion](../how-to/pair-iphone-companion.md).
- Browse all shortcuts and CLI flags in the [Reference Index](../reference/index.md).
