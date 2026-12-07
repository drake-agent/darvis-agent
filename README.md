# Darvis

**Talk to your Mac, point at your screen with a pen, and steer coding agents side by side.**

Darvis is a personal macOS assistant that lives in your MacBook notch, with an optional iPhone companion. Instead of bouncing between terminal tabs and typing out descriptions of UI bugs, you talk to Darvis, circle what you mean on a shared canvas, and let coding agents like Codex, Claude Code, and ACP workers carry the work in parallel. Your Mac runs and stores everything locally; the iPhone is an encrypted companion for voice, calls, and approvals.

> [!NOTE]
> Darvis's app interface is in Korean, so screenshots and button labels below appear in Korean with English translations in brackets. Everything else—docs, code, and CLI tooling—is documented in English.

![The Darvis call canvas showing a turn card, two coding jobs, a live app frame, and pen route chips](docs/readme/canvas-pen-route.png)

## Why Darvis Feels Different

Most coding-agent tools make you manage one chat window per task and describe visual changes in plain text. Darvis flips that workflow around three ideas:

- **One place in your notch, always ready.** Hold **`⌃⌥`** from any app to ask a quick question, hold **`⌃⇧`** to circle something on screen, or press **`⌃⌥C`** to open a hands-free voice call.
- **One shared canvas for you and your agents.** Open the Call Canvas to see every agent's progress, live running app previews, architecture diagrams, and side-by-side comparisons on a single board.
- **Point instead of explaining pixels.** Press **`⌃⌥L`**, circle a button, job card, diagram box, or paragraph with the red pen, and say what you want changed.

## Quick Start (4 Steps)

**What you need:** an Apple-silicon Mac running **macOS 26 or later**, **Swift 6.2+** (Xcode 26 or Apple Command Line Tools), Homebrew `tesseract` (for building `Darvis.app`), and at least one coding agent CLI installed and signed in ([Codex CLI](https://github.com/openai/codex) or [Claude Code](https://docs.anthropic.com/en/docs/claude-code)).

### 1. Install Tesseract and build the Mac app

```sh
brew install tesseract
bash scripts/build-mac.sh
```

No local code-signing certificate yet? Build a local preview with ad-hoc signing instead:

```sh
DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=- bash scripts/build-mac.sh
```

### 2. Launch Darvis and approve permissions

```sh
open build/Darvis.app
```

Darvis appears in your Mac's notch. macOS will ask for **Microphone**, **Speech Recognition**, **Screen Recording**, **Accessibility**, **Calendars**, and **Local Network** only when you first use a feature that needs them.

### 3. Connect your coding agents

Move your pointer over the notch to open it, open **Settings → 에이전트 연결** (Connect Agents), and confirm Darvis detects your `codex`, `claude`, or ACP worker CLIs (`gemini`, `agy`, `opencode`). If anything is missing, **Settings → 연결** (Connections) gives you copy-ready install and login commands.

### 4. Try your first 30 seconds

1. **Hold `⌃⌥`**, say *"Summarize what's on my screen,"* and release.
2. **Hold `⌃⇧`**, draw a circle around anything on screen, ask a question about it, and release.
3. **Press `⌃⌥C`** to start a hands-free voice call, click **캔버스 열기** (Open Canvas), and say *"Build a simple budget app and show me."*

For a guided walkthrough with screenshots, see the [Getting Started Tutorial](docs/tutorials/getting-started.md).

## Everyday Workflows

Here is how each mode fits into a normal day—start with the first two and add the rest as you go.

### 1. Quick Voice & Screen Asks (From Any App)

- **Push-to-talk (`⌃⌥`):** Hold, speak, release. Great for quick questions, calendar lookups, kicking off a background coding task, or triaging waiting agent approvals in the notch hub.
- **Point-and-ask (`⌃⇧`):** Hold, circle an error message, chart, or UI element on your screen, and ask about it. Darvis crops the region you circled and answers directly.
- **Dictate anywhere (`⌥⌘`):** Hold and speak to type straight into whichever text field your cursor is in (never sent to Darvis as a command).
- **Screen text grab (`⇧⌘2`):** Drag over any text, QR code, or link on screen to copy it via local OCR into a searchable history.

### 2. Hands-Free Voice Coding on the Shared Canvas (`⌃⌥C` + `⌃⌥L`)

Press **`⌃⌥C`** to start a hands-free call (built-in echo cancellation lets you interrupt Darvis mid-sentence), then click **캔버스 열기** (Open Canvas). Ask Darvis to build, compare, or fix code—each agent appears as a live node on the board.

Press **`⌃⌥L`** (or click the pen button), draw on any node, and speak one line. Darvis routes your pen marks and words automatically into one clear action:

- **Circle a live app preview and ask where it is** → Darvis traces the source code behind that UI (`코드 찾는 중`).
- **Say it is for later** (for example, *"save this for later"*) → Darvis adds a draft to the open board (`초안 +1`); later, say *"turn these into cards"* to convert them in one batch.
- **Circle one running job or its preview** → Sends your follow-up directly to that same agent with a cropped screenshot (`2번에 이어서`).
- **Circle a linked task card** → Fixes that card on its own isolated git branch (`카드 고치는 중`).
- **Anything else** → Starts a new job or answers with the marked nodes attached (`새 작업 3번`).

| Steer Jobs With the Pen | Mark Up Text Plans Without Speaking |
|---|---|
| ![The pen circling a finished Codex job](docs/readme/canvas-pen-mark.png) | ![Pen gestures on a plan: strike-through, margin bracket, and loop](docs/readme/canvas-text-pen.png) |
| Circle any job card or preview and speak your next tweak. | Draw right on a plan: **strike through** to remove, **margin bracket** to rewrite, **loop** to ask, then click **표시 N개 보내기** (Send Marks). |

| Edit Live App Previews in Place | Steer Live Architecture Diagrams |
|---|---|
| ![A live app frame next to its element editor card](docs/readme/canvas-live-app.png) | ![A structure diagram with one box actively updated by Claude Code](docs/readme/canvas-diagram.png) |
| Click a running app frame, pick an element (**고르기**), tweak its text or CSS live, and click **코드에 적용** (Apply to Code) to send the exact diff back to the agent. | Agents draw live structure diagrams on the canvas. Circle any box with **`⌃⌥L`** and say what to change in that component. |

| Compare Multiple Agents Side by Side |
|---|
| ![Three agent answers shown side by side with Darvis's recommendation](docs/readme/canvas-compare.png) |
| Ask two or three agents the same question—or generate A/B/C prototypes with their own live previews—and click **이걸로** (This One) to keep the winner. |

### 3. Redline Any External Editor or Terminal (`⌃⌥L` Outside a Call)

Even when you are not in a Darvis call, you can use the red pen with your existing Codex, Claude Code, or terminal window:

1. Focus your coding agent's window and press **`⌃⌥L`**.
2. Switch to the app or website you are reviewing, draw with the red pen, and speak your notes.
3. Press **`⌃⌥L`** again. Darvis pastes your transcript and cropped `[사진 N]` screenshots straight into the agent's input box without pressing Enter, so you can review and send when ready.

### 4. Stay on Top of Agents, Meetings, and Your iPhone

- **Unified notch hub & external sessions (`⌃⌥A`):** Watch Claude Code and Codex sessions running in Terminal, get notified when an agent is waiting for input, and approve or batch-triage decisions in one tap.
- **Silent Active Meeting Copilot:** Open the floating Meeting HUD during calls to keep live context and trigger read-only helper actions quietly without interrupting the conversation.
- **Thought memos (`⌃⌥R`) & window tiling (`⌃⌘↓`):** Record long voice thoughts that Darvis organizes into memos, or snap recent windows side by side.
- **Optional iPhone companion:** Build `src/iOS/Darvis.xcodeproj`, scan the `DARVIS1:` QR code in **Settings → 연결 → 휴대폰 연결** (Phone Link), and use your iPhone for push-to-talk, lock-screen calls, one-tap agent approvals, or landscape desk stand mode.

## How to Use Darvis Well

A few habits make Darvis dramatically more useful from day one:

1. **Start simple before going multi-agent.** Connect just one CLI (`codex` or `claude`) and use **`⌃⌥`** (talk) and **`⌃⇧`** (point-and-ask) for a day. Once voice feels natural, open **`⌃⌥C`** + the Call Canvas for parallel coding.
2. **Let the pen replace long explanations.** Whenever you catch yourself describing *"the small button in the top-right corner of the card,"* stop—press **`⌃⌥L`**, circle it, and say *"make this larger and align it right."*
3. **Turn on auto-canvas for hands-free flow.** In **Settings → 통화 → 통화 창 모양** (Call Window Style), choosing the lite style lets Darvis expand the canvas automatically when parallel work starts and fold neatly back into the notch when it finishes.
4. **Use parallel runs and comparisons for tough decisions.** Ask Darvis to run independent tasks in parallel (using the built-in Instant Orchestrator or Team Runs: `공격 · 만들기 · 리뷰 · 고치기 · 재리뷰`), or compare 2–3 agents side by side before committing to an approach.
5. **Tailor Darvis to your style—and switch models freely.** Edit `soul.md` (voice and personality) and `darvis.md` (working habits) inside `~/Library/Application Support/Darvis/`. You can switch conversation brains anytime between Codex, Claude, Antigravity (`agy`), or local OpenAI-compatible servers (Ollama, LM Studio, llama.cpp, vLLM, MLX)—Darvis hands off your open work and local SQLite memory cleanly between models.
6. **Keep `⌃⌥S` in muscle memory.** It is your universal emergency brake: one press immediately stops speech, screen control, and running jobs (**전부 멈춤**).
7. **Trust the built-in safety net.** Irreversible actions (sending messages, paying, deleting, overwriting) always pause for explicit confirmation with no "always allow" bypass. Sensitive paths (like `.git/hooks/*` or agent configs) are protected, and secrets are filtered before leaving your Mac for the iPhone or external voices.

## Essential Shortcuts at a Glance

Customize any shortcut in **Settings → 단축키** (Shortcuts).

| Shortcut | Action |
|---|---|
| **Hold `⌃⌥`** | Push-to-talk to Darvis from any app |
| **Hold `⌃⇧`** | Point-and-ask: circle anything on screen and ask |
| **Hold `⌥⌘`** | Dictate straight into the active text field |
| **`⌃⌥C`** | Start or toggle a hands-free voice call |
| **`⌃⌥L`** | Toggle Canvas Pen (in a call) or Redline (outside a call) |
| **`⌃⌥S`** | Stop all active speech, screen control, and tasks (**전부 멈춤**) |
| **`⌃⌥A`** | Toggle the running coding sessions panel |
| **`⇧⌘2`** | Grab screen text, QR codes, or links via local OCR |
| **`⌃⌥R`** | Record a long spoken thought (**생각 녹음**) |
| **`⌃⌘↓`** | Tile recent windows side by side |

## How Darvis Fits Together

Everything runs and stays on your Mac by default. Optional extensions—Chrome tab reading (`chrome-extension/`), iPhone companion (`src/iOS`), external connectors (Webhooks, Slack, Google), or a second Apple-silicon Mac over SSH for `mlx-whisper` and local models—are opt-in.

```mermaid
flowchart LR
    You["You (Voice, Pen, Shortcuts)"] --> Mac["Darvis Mac App (Notch and Call Canvas)"]
    Phone["iPhone Companion (TLS 1.2 PSK)"] <--> Mac
    Mac --> Agents["Coding Agents (Codex, Claude Code, ACP)"]
    Mac --> Models["Conversation (Codex, Claude, Antigravity, Local/SSH)"]
    Mac --> Context["Screen OCR, Background AX, Chrome Tab, SQLite Memory"]
```

## Documentation & Guides

Read the guides in order or jump straight to what you need:

| Section | Best For | Start Here |
|---|---|---|
| **Tutorials** | First-time setup and walkthrough | [Getting Started](docs/tutorials/getting-started.md) — build, permissions, and your first voice coding session |
| **How-to Guides** | Mastering daily workflows | [Call Canvas, Pen & Redline](docs/how-to/use-canvas-and-screen-context.md) · [Coding Agents & Second Mac](docs/how-to/connect-coding-agents.md) · [Pair the iPhone Companion](docs/how-to/pair-iphone-companion.md) |
| **Reference** | Exact shortcuts, flags & CLIs | [Reference Index](docs/reference/index.md) — every shortcut, macOS permission, `darvis-ask`, `darvis-trace`, Chrome extension, and runtime paths |
| **Explanation** | Understanding how it works | [Architecture](docs/explanation/architecture.md) — Mac host design, voice loop, canvas routing, and security boundaries |
| **Docs Hub** | Full map & contributor guides | [Documentation Hub](docs/README.md) · [`AGENTS.md`](AGENTS.md) · [`DARVIS-SOUL.md`](DARVIS-SOUL.md) · [`design/COPY.md`](design/COPY.md) |

> [!TIP]
> **Using an AI coding agent on this repo?** Point it to [`llms.txt`](llms.txt) for a compact index or [`llms-full.txt`](llms-full.txt) for the full self-contained documentation bundle.

## Verifying Your Checkout (Developers)

Run the deterministic checks from the repository root:

```sh
swift run --package-path src darvis-selftest              # default suite; prints DARVIS_SELFTEST_OK
swift run --package-path src darvis-selftest --list-modes # list all deterministic check modes
python3 scripts/check-design-rules.py                     # check UI token rules without building
bash scripts/check-widget-contracts.sh                    # check iPhone widget contracts
```

## Licenses

Third-party code and notices are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
