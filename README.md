# Darvis

**Code by talking while you and your agents look at the same screen.**

Darvis is a personal agent app for macOS that lives in the notch, with an optional iPhone companion. You open a call,
say what you want, and Darvis hands the work to coding agents (Codex, Claude Code or any ACP agent). Their work shows up
on one shared canvas: the app they are building running live, the diagram of how it fits together, their code, their
answers side by side. You point at any of it with a pen and keep talking. The Mac runs and stores everything; the
phone pairs with it.

The app's own words are Korean, so the screenshots and the labels below are in Korean (with English in brackets). The
code is the source of truth: `AGENTS.md` has the folder map, the checks and where each screen lives.

![The call canvas: a turn card, two coding jobs, a live app frame and the pen's route chips](docs/readme/canvas-pen-route.png)

## The call canvas and the pen

This is what makes Darvis different. Everything below happens inside a call, by voice, with the canvas open.

| Do this | What happens |
|---|---|
| Press **⌃⌥C** (or the call button on the notch) | A hands-free call starts. Darvis listens, answers aloud and keeps talking while work runs. |
| Press **캔버스 열기** (open canvas) in the call window | The call grows into the canvas. With Settings → 통화 → 통화 창 모양 (call window style) set to the lite style, Darvis opens it by itself while parallel work runs and folds back to the notch when it ends. |
| Say what to build: "make a budget app and show me" | A job node appears per agent with its progress. When the agent names a preview, the app it built appears as a frame next to it. |
| Press **⌃⌥L** (or the pen button) and draw on any node | The pen picks the node you drew on (a job, an app frame, a diagram box, a linked task card, a page). |
| Then just say the next line | The line and your marks become exactly one action, shown as a route chip beside the node (see below). |
| Press **⌃⌥S** | Stops everything (전부 멈춤). |

![The pen circling a finished Codex job](docs/readme/canvas-pen-mark.png)

**Where a pen line goes.** One spoken line plus the marks drawn for it becomes one outcome, first match wins
(`DarvisCore/CanvasLineRoute.swift`):

- Circle part of an app frame and ask where it is: Darvis finds the code that draws it (chip `코드 찾는 중`, finding the code).
- Say it is for later ("이것도 나중에 해야 돼", this too needs doing later): it becomes a draft line on the open board (chip `초안 +1`). Saying
  "카드로 정리해" (make these into cards) turns the board's drafts into task cards in one batch.
- Every mark points at one running job: the line goes to that same agent as a follow-up, with a cropped picture
  when you marked its app frame (chip `2번에 이어서`, continuing job 2).
- Every mark points at one linked task card: the card is fixed on its own branch (chip `카드 고치는 중`).
- Anything else goes to Darvis with the marked nodes named in the words, and usually becomes a new job (chip `새 작업 3번`).

**The pen on text.** Open a page or a job's plan and result in its detail window and the pen marks lines of text.
The stroke's shape is the instruction, so no words are needed: a line through text means remove it (빼기), a bracket
in the margin means rewrite it (다시 쓰기), a loop around words means ask about it (질문). **표시 N개 보내기** (send N
marks) sends them.

![The pen on text: a strike, a bracket and a loop on a plan](docs/readme/canvas-text-pen.png)

**Live app frame.** Press an app frame and the agent's app runs live in place. **고르기** (pick) selects one element;
an element card shows its text and CSS values, each change is tried on the page at once, and **코드에 적용** (apply to
code) sends the changes to the job that built the page.

![A live app frame with the element card beside it](docs/readme/canvas-live-app.png)

**Diagrams.** Darvis and the agents draw the structure of what they are building on the canvas (the `canvas_diagram`
tool). Each box shows the newest job linked to it, so you can circle a box and say what to change there.

![A structure diagram on the canvas, one box being changed by Claude Code](docs/readme/canvas-diagram.png)

**Compare and pick.** Ask the same question of two or three agents at once ("ask the designer, the architect and the
reviewer"). Their answers stand side by side with Darvis's recommendation marked; **이걸로** (this one) keeps one.
A coding job can also be run as versions A, B and C, each with its own app frame.

![Three agents' answers to one question, side by side](docs/readme/canvas-compare.png)

**Boards and "since you looked".** A canvas is saved as a board: say "새 캔버스 …" (new canvas) or "전 캔버스"
(previous canvas), or pick one from the top bar. When you come back to a board, a chip at the top says how many nodes
changed while you were away, and **다음 ›** (next) walks you to each one.

**Redline outside a call.** From a coding agent's window (Codex, Claude Code, a terminal), press **⌃⌥L**, go to the
app under review, talk and draw on it with the red pen. Press **⌃⌥L** again and Darvis types your words, with
`[사진 N]` (picture N) markers and the saved pictures, into that agent's input, without pressing Enter. The words are
recognised on this Mac only.

## Everything else Darvis does

**In the notch**

- The notch folds to a one-line answer and opens into the conversation; small bubbles beside it (방울) are things
  waiting for you, and one press handles them.
- After a result, a result card shows what finished; approvals and questions from agents appear as cards you answer
  in place.
- When the Mac wakes, Darvis 홈 (home) shows at most three things worth your attention today, then folds into the notch.

**Voice and screen**

- Hold **⌃⌥** to talk, **⌃⇧** to talk while pointing or drawing on the screen, **⌥⌘** to dictate into whatever text
  field has the cursor. Every shortcut can be changed in Settings → 단축키 (shortcuts).
- Darvis can look at the screen, read its text, point at things, and (after you allow Accessibility) click, type,
  scroll, open apps and files, and arrange windows (**⌃⌘↓** puts the windows you switch between side by side).
- **⌘⇧2** copies the text under a dragged box (OCR, QR codes and links included) into a searchable history.
- **⌃⌥R** records a long thought (생각 녹음); Darvis turns it into memos.
- With the bundled Chrome extension, Darvis reads the open tab.

**One Darvis, many models**

- Every conversation (notch, call, phone) is answered by the same Darvis. Under it, the model session is replaced one
  generation at a time, each new one started from what Darvis keeps (open work, goals, standing instructions, recent
  turns), so changing models or starting fresh loses nothing.
- Say how it should behave from now on, which model order to use, or to start a new generation, and it does (the
  `darvis_self_*` tools). Its personality is written down in `DARVIS-SOUL.md`.
- Conversation runs on Codex (GPT) by default; Claude, or any OpenAI-compatible local model (Ollama, LM Studio,
  llama.cpp, vLLM, MLX) set in Settings → 모델 → 쓸 로컬 모델 (local model), works as well.

**Agents**

- Codex, Claude Code and ACP agents run real coding tasks; their approvals, questions and results come back to you,
  and you can steer a running task by talking.
- Team runs: one agent attacks the plan before the build, another reviews it after, and one fix round follows
  (공격 · 만들기 · 리뷰 · 고치기 · 재리뷰: attack, build, review, fix, re-review).
- Missions go through several websites on their own and fill a table with what they find.
- Irreversible actions (sending, paying, deleting, overwriting) always ask first, with no "always allow" option.

**Memory and proactive work**

- Say "remember …", "what did I say about …", "forget …". Memory is a local SQLite store with full-text search; nothing
  leaves the Mac.
- Routines (scheduled runs), triggers (a folder, a calendar event, a CI run or a task card changes) and goals (Darvis checks on
  them by itself) are all set by talking, and listed in Settings → 루틴 and 트리거.
- Live pages are pages Darvis keeps up to date for you; Halo plugins are small notch plugins Darvis builds when you
  ask for one.

**iPhone**

- The iPhone app pairs with the Mac: answer decisions and approvals, call Darvis, read results. The Mac keeps all the
  data; the phone only relays.

**For developers**

- Each task can be recorded as a redacted run trace and checked, replayed against a fake app-server, branched and
  fuzzed with `darvis-trace` (see `AGENTS.md`).
- A Dasks task board can be linked in Settings so Darvis reads and answers its cards; without one, nothing is sent
  anywhere.

## Requirements

- macOS 26 or later (Apple silicon).
- Swift 6.2 or later: Xcode 26, or the Command Line Tools. With the Command Line Tools only, `scripts/build-mac.sh`
  falls back to the tools' own `swift-build` and the macOS 26.5 SDK.
- For the app bundle only: Homebrew `tesseract` (`brew install tesseract`, or `DARVIS_TESSERACT` pointing at a
  Homebrew-installed binary). `scripts/build-mac.sh` copies it into the app for local screen reading and stops before
  building if it finds none. Missing avatar, scene and voice assets are skipped; tesseract is not.
  `swift build` and `darvis-selftest` do not need it.
- The agent CLIs you want Darvis to drive, installed and signed in on their own:
  [Codex CLI](https://github.com/openai/codex) and/or [Claude Code](https://docs.anthropic.com/en/docs/claude-code).
  Settings → 연결 (connections) shows the install and sign-in lines for both.
- iPhone app (optional): Xcode 26 and an iPhone on iOS 26.

## Build and run

```sh
bash scripts/build-mac.sh
open build/Darvis.app
```

The build signs the app with your one code-signing identity. For a local preview build without one:

```sh
DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=- bash scripts/build-mac.sh
```

Run the build from a git checkout: its last step writes a release manifest from `git`.

The bundle id is set by the export (`app.darvis` by default). To ship your own build, change it consistently in
`src/Sources/DarvisMac/Info.plist`, `src/iOS`, the entitlements and the Chrome native-messaging manifest.

## Check

```sh
swift run --package-path src darvis-selftest              # the default suite; prints DARVIS_SELFTEST_OK
swift run --package-path src darvis-selftest --list-modes # every other mode
python3 scripts/check-design-rules.py                     # UI token rules, no build needed
```

Screens can be shot headless: `build/Darvis.app/Contents/MacOS/darvis --render-call-window <dir> --reduce-transparency`
writes the call window and canvas pictures above (the screen map in `AGENTS.md` lists the other modes).

## First run

1. **Permissions.** macOS asks for them when a feature first needs them: Microphone and Speech Recognition (voice),
   Accessibility (reading and acting on windows), Screen Recording (screen reading), Calendars (schedule questions),
   Local Network (the iPhone link) and Notifications. Each one can be turned on later in System Settings →
   Privacy & Security.
2. **Agents.** Settings → 에이전트 연결 (connect agents) finds the Codex and Claude Code CLIs on your `PATH` and checks
   that they run. Settings → 연결 shows a copyable install line and sign-in line for each one that is missing
   (`brew install --cask codex` then `codex login`; `curl -fsSL https://claude.ai/install.sh | bash` then `claude`).
3. **Chrome (optional).** Load `chrome-extension/` as an unpacked extension in Chrome; Settings → 연결 → Chrome 탭
   registers the bridge for it.
4. **Memory.** Darvis keeps what it learns in a local SQLite store. Nothing to set up.
5. **Task board (optional).** To answer decisions from a Dasks board, enter the board's URL and your token in
   Settings → 컴퓨터 → Dasks 보드. Without one, nothing is sent anywhere.
6. **iPhone (optional).** Open `src/iOS/Darvis.xcodeproj` in Xcode, pick your team and device, and run. On the Mac,
   turn on phone pairing in Settings → 연결 → 휴대폰 연결 (phone link) and scan the code from the iPhone.

Everything above works on one Mac. Speech is recognised by macOS, replies are spoken by the system voice, and
conversation runs on Codex.

## Second Mac (optional)

Another Apple-silicon Mac can take the heavy local models off this one: Whisper speech recognition and a local
conversation model. Darvis reaches it over plain `ssh`; no port is opened to the network.

**1. Add the machine.** Settings → 컴퓨터 (computers) → 컴퓨터 추가 (add computer):

- 이름 (name): any label.
- ssh 주소 (ssh address): a host from your `~/.ssh/config`, or `user@host`.
- Turn on **로컬 모델** (local model). Then fill in **Python 폴더** (Python folder, the `bin` folder of the Python
  environment below, e.g. `/Users/name/.venvs/mlx/bin`) and **홈 폴더** (home folder) on that Mac.

On the other Mac, turn on System Settings → General → Sharing → Remote Login. Darvis uses `ssh` in batch mode, so it
needs key login. Saving the machine runs **연결 확인** (check connection), which runs `ssh <host> echo up`. If it fails,
the page shows the lines to paste into Terminal: `ssh-keygen -t ed25519` (only if this Mac has no key),
`ssh-copy-id <host>`, and `ssh <host>` once to accept the host key.

**2. Whisper speech recognition.** On the other Mac:

```sh
brew install ffmpeg   # mlx-whisper reads the audio file with ffmpeg
python3 -m venv ~/.venvs/mlx
~/.venvs/mlx/bin/pip install mlx mlx-whisper huggingface_hub
~/.venvs/mlx/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/whisper-large-v3-mlx')"
```

Copy `scripts/darvis-whisper-server.py` there and keep it running with that Python:

```sh
~/.venvs/mlx/bin/python darvis-whisper-server.py   # prints DARVIS_WHISPER_READY when the model is warm
```

It listens on the Unix socket `~/Library/Application Support/Darvis/whisper/whisper.sock` (owner-only) and loads the
model offline. Darvis converts each utterance to 16 kHz audio and sends it over `ssh` to that socket. Without the
server running, Darvis loads the model for every utterance instead, which works but is slow. Choose `<machine>
Whisper` in Settings → 음성 → 음성 인식 (speech recognition); with no machine, speech is recognised by macOS.

**3. Local conversation model.** Run any OpenAI-compatible server on the other Mac at `http://127.0.0.1:8093` that
answers `GET /v1/models` and streaming `POST /v1/chat/completions` for the model name `deepseek-chat`. Then set
Settings → 모델 → 대화 모델 (conversation model) to 로컬 모델 and pick `<machine> DS4` under 쓸 로컬 모델. This repository has no server for it; use the
server and model of your choice. Darvis calls it with `curl` over `ssh`, so the port only listens on that Mac's
loopback. If it is down, conversation falls back to Codex. For a model on this Mac or on a URL you can reach directly,
use Settings → 모델 → 쓸 로컬 모델 instead; that needs no second Mac.

**Check it.** Settings → 연결 → 전체 점검 (full check), or `build/Darvis.app/Contents/MacOS/darvis --health-check /tmp/darvis-health.json`
(the report as JSON, a summary line on stdout), checks each machine: ssh, the Whisper socket, the model server on :8093, and whether Codex and Claude Code are
installed there. Each failed row says what to fix.

**What a second Mac does not do.** Coding agents always run on this Mac. The 기억 (memory) role and the Korean Qwen
voice need the author's own services and voice file, which are not in this repository; leave the 기억 toggle off and
memory stays in the local SQLite store, and replies use the system voice.

## Licenses

Third-party code and its notices are listed in `THIRD_PARTY_NOTICES.md`.
