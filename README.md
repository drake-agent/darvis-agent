# Darvis

**Code by talking while you and your agents look at the same screen.**

Darvis is a personal macOS agent app in the notch with an optional iPhone companion. Start a voice call, point at live apps, diagrams, or code with a pen, and steer coding agents (Codex, Claude Code, and ACP workers) side by side on one shared canvas. Your Mac runs and stores everything locally; the iPhone relays.

> [!NOTE]
> Darvis's UI copy is Korean, so screenshots and UI labels use Korean (with English translations in brackets). The code is the source of truth; see [`AGENTS.md`](AGENTS.md) for the folder map, CI lanes, and screen capture commands.

![The call canvas showing a turn card, two coding jobs, a live app frame, and pen route chips](docs/readme/canvas-pen-route.png)

## How Darvis Fits Together

```mermaid
flowchart LR
    You["You (Voice, Pen, Shortcuts)"] --> Mac["Darvis Mac App (Notch and Call Canvas)"]
    Phone["iPhone Companion (TLS 1.2 PSK)"] <--> Mac
    Mac --> Agents["Coding Agents (Codex, Claude Code, ACP)"]
    Mac --> Models["Conversation (Codex, Claude, Local, SSH)"]
    Mac --> Context["Screen OCR, Chrome Tab, SQLite Memory"]
```

## Quick Start

**Requirements:** macOS 26+ (Apple silicon), Swift 6.2+ (Xcode 26 or Command Line Tools), Homebrew `tesseract` (`brew install tesseract`, required only for building `Darvis.app`), and [Codex CLI](https://github.com/openai/codex) and/or [Claude Code](https://docs.anthropic.com/en/docs/claude-code) installed and signed in.

```sh
# Build and launch (use your code-signing identity)
bash scripts/build-mac.sh
open build/Darvis.app

# Local ad-hoc preview build (no signing identity required)
DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=- bash scripts/build-mac.sh
```

Run the verification checks from the repository root:

```sh
swift run --package-path src darvis-selftest              # default suite; prints DARVIS_SELFTEST_OK
swift run --package-path src darvis-selftest --list-modes # list all deterministic modes
python3 scripts/check-design-rules.py                     # check UI token rules without building
```

## Documentation (Diátaxis)

> [!TIP]
> **For AI Agents:** Start with [`llms.txt`](llms.txt) for a structured index, or read [`llms-full.txt`](llms-full.txt) for the self-contained documentation bundle.

| Section | Purpose | Start Here |
|---|---|---|
| **Tutorials** | Step-by-step walkthrough | [Getting Started](docs/tutorials/getting-started.md) — build, permissions, and first voice coding session |
| **How-to Guides** | Task-focused workflows | [Call Canvas & Screen Context](docs/how-to/use-canvas-and-screen-context.md) · [Coding Agents & Second Mac](docs/how-to/connect-coding-agents.md) · [Pair iPhone Companion](docs/how-to/pair-iphone-companion.md) |
| **Reference** | Exact facts & lookups | [Reference Index](docs/reference/index.md) — shortcuts, permissions, CLIs (`darvis-ask`, `darvis-trace`), scripts, Chrome extension |
| **Explanation** | Design & architecture | [Architecture](docs/explanation/architecture.md) — Mac host, voice loop, canvas routing, and trust boundaries |
| **Docs Hub** | Full map & internal docs | [Documentation Hub](docs/README.md) · [`AGENTS.md`](AGENTS.md) · [`DARVIS-SOUL.md`](DARVIS-SOUL.md) · [`design/COPY.md`](design/COPY.md) |

## The Call Canvas and Pen

Inside a hands-free call (**⌃⌥C**), open the canvas (**캔버스 열기**) to see every agent's job node, live app frame, diagram, and comparison side by side.

| Action | Result |
|---|---|
| Press **⌃⌥C** | Start a hands-free voice call with echo cancellation and barge-in |
| Press **⌃⌥L** and draw on a node | Select a job, app frame, diagram box, task card, or page |
| Speak one follow-up line | Route the line and marks to one action (trace code, draft card, continue job, fix card, or start a new job) |
| Press **⌃⌥S** | Stop all active speech and tasks (**전부 멈춤**) |

| Pen on Jobs (`CanvasLineRoute`) | Pen on Text Plans |
|---|---|
| ![The pen circling a finished Codex job](docs/readme/canvas-pen-mark.png) | ![Pen gestures on a plan: strike-through, margin bracket, and loop](docs/readme/canvas-text-pen.png) |

| Live App Frame Element Editing | Live Architecture Diagrams |
|---|---|
| ![A live app frame next to its element editor card](docs/readme/canvas-live-app.png) | ![A structure diagram with one box actively updated by Claude Code](docs/readme/canvas-diagram.png) |

| Compare & Pick Multiple Agents |
|---|
| ![Three agent answers shown side by side with Darvis's recommendation](docs/readme/canvas-compare.png) |

See [How to Use the Call Canvas and Screen Context](docs/how-to/use-canvas-and-screen-context.md) for every pen route, text gesture, live app edit, board view, Redline outside calls, and Chrome tab integration.

## Core Capabilities

| Area | Highlights |
|---|---|
| **Notch & Voice** | Hold **⌃⌥** to talk, **⌃⇧** to point and draw on screen, **⌥⌘** to dictate into any field, **⇧⌘2** for OCR/QR text grab, **⌃⌥R** for thought memos, and **⌃⌘↓** to tile windows side by side. |
| **One Darvis, Many Models** | Runs on Codex (GPT) by default, with Claude or any OpenAI-compatible local model (Ollama, LM Studio, llama.cpp, vLLM, MLX). Generational handoff keeps open work, goals, `soul.md`, and `darvis.md` intact across model switches. |
| **Coding Agents** | Drives Codex CLI, Claude Code, and ACP workers (Gemini CLI, Antigravity, OpenCode, or custom). Supports multi-stage Team Runs (`공격 · 만들기 · 리뷰 · 고치기 · 재리뷰`), external session hooks (`darvis-agent-hook`), and optional Dasks board integration. |
| **Safety & Privacy** | Irreversible actions (sending, paying, deleting, overwriting) always ask with no "always allow" option. Memory stays in local SQLite. Phone traffic uses TLS 1.2 PSK with strict secret filtering. |
| **Optional Extensions** | Pair an iOS 26 iPhone (`src/iOS/Darvis.xcodeproj`), load `chrome-extension/` for tab context, or offload `mlx-whisper` and local models over SSH to a second Apple-silicon Mac. |
| **Developer Tooling** | Automate locally with `darvis-ask`, inspect and replay redacted JSONL traces with `darvis-trace`, and capture screens headless via `darvis --render-*`. |

## Licenses

Third-party code and notices are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
