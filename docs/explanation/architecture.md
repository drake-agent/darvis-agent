# Darvis Architecture

This document explains how Darvis structures its macOS host, voice call loop, canvas routing, coding-agent bridge, iPhone companion, and safety boundaries.

## Mac-First Architecture

Darvis uses a single-host design. Your Mac runs every model session, coding agent, OCR pass, browser bridge, and local SQLite store. The iPhone app holds no primary state; it relays voice, displays filtered task status, and sends approvals back to the Mac.

```mermaid
flowchart TD
    User["User (Voice, Pen, Shortcuts)"] --> MacUI["DarvisMac and DarvisUI (Notch and Call Canvas)"]
    Phone["iPhone Companion (src/iOS)"] -->|"TLS 1.2 PSK or Relay"| Host["DarvisHost (Session and Tool Engine)"]
    MacUI --> Host
    Host --> Core["DarvisCore (TaskStore, Routing, Security)"]
    Host --> Agents["Coding Agents (Codex, Claude Code, ACP)"]
    Host --> Models["Conversation Models (Codex, Claude, Local, SSH)"]
    Host --> Chrome["Chrome Bridge (darvis-chrome-bridge)"]
    Host --> Local["Local Data (SQLite, soul.md, Traces)"]
```

### Swift Package Layers

The Swift package in [`src/Package.swift`](../../src/Package.swift) enforces clean boundaries across platforms:

- **`DarvisCore`**: Platform-agnostic task state (`TaskStore`, `SwarmStore`), canvas routing (`CanvasLineRoute`, `CanvasTextMark`), pairing (`PairingEndpoint`), and strict secret filtering (`SecretText`). Shared by Mac and iPhone.
- **`DarvisHost`**: Mac-only orchestrator. Runs Codex RPC sessions, Claude Code sessions, direct Antigravity (`agy`) conversations, ACP workers (`ACPSession`), Instant Orchestrator DAG runs (`InstantRunEngine`), conversation tools, background-first macOS AX control (`BackgroundAX`), agent hooks (`AgentInboxServer`), optional external connectors (Webhook HMAC, Slack Socket Mode, Google OAuth), and phone filtering (`PhoneTaskFilter`).
- **`DarvisUI`**: Shared SwiftUI screens, Call Canvas views, design tokens (`DarvisTheme`, `DarvisScale`), and audio/call engines with `SpeexDSP` acoustic echo cancellation.
- **`DarvisMac`**: macOS entry point (`darvis`), notch windowing, global Carbon hotkeys (`HotKeyRegistry`), Accessibility automation, OCR text grab, Redline overlay, and headless `--render-*` modes.
- **`DarvisChrome` & `DarvisChromeBridge`**: Native messaging protocol connecting the MV3 Chrome extension (`app.darvis.chrome`) to `DarvisHost`.
- **`DarvisTraceKit` & `DarvisTrace`**: Offline deterministic replay, branching, and timing-fault fuzzing for redacted Codex run traces.

## One Darvis, Generational Model Handoff

Every surface (notch, hands-free call, and paired iPhone) talks to the same Darvis identity. Instead of binding user context to a single provider thread, Darvis replaces the underlying model session one generation at a time. Each new generation initializes from Darvis's own state:

- Open coding tasks and recent turns
- Active goals, routines, and standing instructions
- Editable personality (`soul.md`) and working harness (`darvis.md`)

Because state lives in Darvis rather than in a single vendor thread, switching between Codex, Claude, or a local OpenAI-compatible model preserves continuity.

## Voice, Echo Cancellation, and Canvas Routing

Hands-free calls (`⌃⌥C`) combine continuous speech listening with visual pointing:

1. **Audio & Barge-in**: `SpeexDSP` cancels playback echo so you can interrupt Darvis mid-sentence. Addressee filtering ignores side conversations with people near you.
2. **Speech Recognition**: Uses on-device macOS Speech Recognition by default, or sends 16 kHz audio over SSH to `scripts/darvis-whisper-server.py` on a second Apple-silicon Mac.
3. **Deterministic Pen Routing**: When you draw on canvas nodes (`⌃⌥L`) and speak one line, `CanvasLineRoute.decide` evaluates fixed rules (code trace → board draft → follow-up to one running job → fix one linked Dasks card → new job) before invoking the host.

```mermaid
sequenceDiagram
    actor User
    participant Canvas as Call Canvas (DarvisUI)
    participant Route as CanvasLineRoute (DarvisCore)
    participant Host as DarvisHost
    participant Agent as Coding Agent (Codex/Claude/ACP)

    User->>Canvas: Draw pen mark and speak instruction
    Canvas->>Route: Send transcript and marked node IDs
    Route-->>Canvas: Return route outcome and chip
    Canvas->>Host: Dispatch follow-up or new job with crop
    Host->>Agent: Send turn or steer active session
    Agent-->>Host: Stream steps, live preview, or approval request
    Host-->>Canvas: Update job node, app frame, or approval card
    Canvas-->>User: Speak concise status and show visual update
```

## Coding Task Lifecycle

Every coding task tracked by `TaskStore` moves through explicit statuses (`TaskStatus.swift`, reflected in `darvis-ask` and UI badges):

```mermaid
stateDiagram-v2
    [*] --> queued
    queued --> running: Worker starts
    running --> awaitingApproval: Command or file edit gate
    running --> awaitingInput: Agent asks user question
    awaitingApproval --> running: User allows
    awaitingInput --> running: User answers
    running --> completed: Work succeeds
    running --> failed: Worker error
    running --> cancelling: User presses Stop
    awaitingApproval --> cancelling: User denies or stops
    cancelling --> cancelled: Process group exits
    completed --> [*]
    failed --> [*]
    cancelled --> [*]
```

## Screen, Canvas, and Browser Context

- **Bundled local OCR**: `scripts/build-mac.sh` bundles Homebrew `tesseract` into `Darvis.app` so screen reading and `⇧⌘2` text grab work offline.
- **Live app frames**: When an agent serves a local preview, the canvas hosts it interactively. The element picker (`고르기`) previews CSS and text edits live, then sends a structured code-change instruction back to the originating job (`코드에 적용`).
- **Redline outside calls**: Pressing `⌃⌥L` from an external editor or terminal captures speech locally and saves cropped images, then pastes transcript + `[사진 N]` markers into that window without pressing Enter.
- **Chrome tab bridge**: The Chrome extension (`chrome-extension/`) talks to `darvis-chrome-bridge` over native messaging (`app.darvis.chrome`) so Darvis can read or interact with an explicitly connected non-incognito tab.

## Safety and Trust Boundaries

Darvis enforces guardrails in code (`DarvisCore` and `DarvisHost`); user edits to `soul.md` or `darvis.md` cannot override them:

1. **Irreversible action gate**: Actions that send messages, pay, delete, or overwrite always require explicit confirmation and offer no "always allow" option (verified by `darvis-selftest --irreversible-gate`).
2. **Protected paths**: Coding agents cannot silently modify sensitive repository or config targets such as `.git/hooks/*`, `.codex/config.toml`, or `AGENTS.md` without explicit approval (`ProtectedPathsCheck`).
3. **Phone secret filtering**: `PhoneTaskFilter` checks every `TaskRecord` field against `SecretText.Strict` before relaying data to the iPhone (`--phone-secret` fails if any new field is unclassified).
4. **Authenticated local transport**: Direct Mac–iPhone traffic uses TLS 1.2 PSK (`0xCCAC`) restricted to private addresses and `.local` hosts.
5. **Redacted run traces**: Optional debugging traces strip secrets, images, and streaming deltas before writing JSONL files for `darvis-trace`.
