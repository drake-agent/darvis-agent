# How to Use the Call Canvas and Screen Context

This guide covers steering agents on the Call Canvas, marking text plans, editing live app frames, redlining external apps, and sharing Chrome tabs.

## Steer Nodes with the Canvas Pen

Inside an active call (`⌃⌥C`), open the canvas with **캔버스 열기** (Open Canvas).

> [!TIP]
> Set **Settings → 통화 → 통화 창 모양** (Call Window Style) to the lite style to open the canvas automatically during parallel work and fold back to the notch when work ends.

1. Press **⌃⌥L** (or click the pen button).
2. Draw on one or more nodes: a coding job, an app frame, a diagram box, a linked task card, or a page.
3. Speak one line.

![The pen circling a finished Codex job on the canvas](../../docs/readme/canvas-pen-mark.png)

Darvis evaluates your spoken line and pen marks in fixed priority order (`DarvisCore/CanvasLineRoute.swift`). First match wins:

| Priority | Condition | Outcome | Route Chip |
|---|---|---|---|
| 1 | You circle part of an app frame and ask where it is | Darvis traces the source code that draws that UI | `코드 찾는 중` (finding code) |
| 2 | You say the item is for later (for example, *"이것도 나중에 해야 돼"*) | Darvis adds a draft line to the open board; say *"카드로 정리해"* to batch drafts into task cards | `초안 +1` (draft +1) |
| 3 | Every mark points at one running job | Darvis sends a follow-up to that agent, attaching a cropped image if you marked its app frame | `2번에 이어서` (continuing job 2) |
| 4 | Every mark points at one linked Dasks task card | Darvis runs a fix on that card's own git worktree and branch | `카드 고치는 중` (fixing card) |
| 5 | Any other combination | Darvis receives the marked node names and usually starts a new job | `새 작업 3번` (new job 3) |

## Mark Text Plans Without Speaking

Open any page or a job's plan and result in its detail window, then activate the pen:

1. **Strike through** a line to remove it (**빼기**).
2. **Draw a bracket** in the margin to rewrite it (**다시 쓰기**).
3. **Draw a loop** around words to ask a question about them (**질문**).
4. Click **표시 N개 보내기** (Send N Marks) to submit all marks together.

![Pen gestures on a plan: strike-through, margin bracket, and loop](../../docs/readme/canvas-text-pen.png)

## Edit a Live App Frame in Place

When a coding agent reports a live preview, Darvis renders the running app directly inside a canvas frame:

1. Click the app frame to interact with the live app.
2. Click **고르기** (Pick) and select an element on the page.
3. Edit the element's text or CSS values in the element card. Each change updates the live page immediately.
4. Click **코드에 적용** (Apply to Code) to send the edits back to the coding job that built the page.

![A live app frame next to its interactive element editor card](../../docs/readme/canvas-live-app.png)

## Work with Diagrams, Comparisons, and Boards

- **Structure diagrams**: Darvis and agents draw system diagrams on the canvas using the `canvas_diagram` tool. Each box displays the latest linked job. Circle any box and describe what to change there.

![A structure diagram on the canvas with one box actively updated by Claude Code](../../docs/readme/canvas-diagram.png)

- **Compare and pick**: Ask two or three agents the same question (for example, *"ask the designer, the architect, and the reviewer"*). Darvis places their answers side by side and marks a recommendation. Click **이걸로** (This One) to keep a choice. You can also run a coding task as variants A, B, and C, each with its own app frame.

![Three agent answers shown side by side for comparison](../../docs/readme/canvas-compare.png)

- **Boards and changes while away**: Every canvas saves as a board. Say *"새 캔버스 …"* (new canvas), *"전 캔버스"* (previous canvas), or pick a board from the top bar. When you return to a board, a top chip counts nodes that changed while you were away. Click **다음 ›** (Next) to step through each change.

## Redline Outside a Call

Use Redline to send spoken notes and annotated screenshots to any external coding agent window without starting a Darvis call:

1. Focus your coding agent's window (Codex, Claude Code, or a terminal).
2. Press **⌃⌥L**.
3. Switch to the app or web page you are reviewing.
4. Speak your feedback and draw on the screen with the red pen. Speech recognition runs locally on your Mac.
5. Press **⌃⌥L** again. Darvis types your transcript, `[사진 N]` (picture N) markers, and saved image references into the target agent's input box without pressing Enter.

## Share the Active Chrome Tab

To let Darvis read or interact with an open Chrome tab (Chrome 120 or later):

1. Open `chrome://extensions` in Google Chrome and enable **Developer mode**.
2. Click **Load unpacked** and select the `chrome-extension/` folder from this repository.
3. Open Darvis **Settings → 연결 → Chrome 탭** (Chrome Tab) to register the native messaging bridge (`app.darvis.chrome` backed by `darvis-chrome-bridge`).
4. Click the **Darvis · 이 탭 연결** extension icon on any standard tab to connect it.

> [!NOTE]
> The extension disables Incognito mode (`"incognito": "not_allowed"` in `chrome-extension/manifest.json`). Actions that click, type, or read private page content require confirmation in Darvis.
