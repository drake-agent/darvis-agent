# How to Connect Coding Agents and a Second Mac

This guide explains how to connect Codex CLI, Claude Code, ACP workers, external session hooks, a Dasks board, and an optional second Apple-silicon Mac.

## Connect Codex CLI and Claude Code

Darvis drives locally installed agent CLIs directly on your Mac.

1. Install and sign in to the agents you want to use:
   - **Codex CLI**:
     ```sh
     brew install --cask codex
     codex login
     ```
   - **Claude Code**:
     ```sh
     curl -fsSL https://claude.ai/install.sh | bash
     claude
     ```
2. Open Darvis **Settings → 에이전트 연결** (Connect Agents).
3. Verify that Darvis finds each binary on your login shell `PATH` (including Homebrew, `nvm`, `fnm`, `volta`, `bun`, and `~/.npm-global/bin`) and passes its health check.

## Add ACP Workers

Darvis supports any Agent Client Protocol (ACP) executable through `ACPSession` (`src/Sources/DarvisCore/ACPWorker.swift`). Built-in presets include:

| Preset Name | Executable | Arguments |
|---|---|---|
| **Gemini CLI** | `gemini` | `--acp` |
| **Antigravity** | `agy` | `acp` |
| **OpenCode** | `opencode` | `acp` |

To use an ACP worker:

1. Install the worker CLI and confirm it runs in Terminal.
2. Add the preset or custom executable and arguments in Darvis Settings.
3. Ask Darvis to assign work to that worker by name during a call or notch turn.

## Connect External Sessions with Agent Hooks

If you also run Codex or Claude Code directly in Terminal, Darvis can watch those sessions and show waiting questions or approvals in the notch and on your iPhone.

1. Open **Settings → 에이전트 연결** and enable the agent hook for Claude Code and/or Codex.
2. Confirm the prompt. Darvis backs up existing config files to `~/Library/Application Support/Darvis/agent-inbox/backups/` and installs `darvis-agent-hook` into:
   - `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json`) for Claude Code
   - `~/.codex/config.toml` (or `$CODEX_HOME/config.toml`) for Codex
3. Press **⌃⌥A** at any time to toggle the running sessions window, or query waiting sessions from the CLI:
   ```sh
   darvis-ask inbox
   ```

## Run Parallel Work, Team Runs, and Link a Dasks Board

- **Instant parallel runs**: Ask Darvis to split independent subtasks across parallel coding workers without queuing them on an external board. Darvis tracks dependencies in a lightweight DAG (`InstantOrchestration`) and lets you promote or review results directly in the notch hub or canvas.
- **Team runs**: Ask Darvis to run a multi-stage coding team on a task. One agent attacks the plan before implementation, another reviews the result, and a fix-and-rereview round follows (`공격 · 만들기 · 리뷰 · 고치기 · 재리뷰`).
- **Direct Antigravity conversation**: If `agy` is installed and signed in, Darvis can also talk directly through Antigravity in addition to using it as an ACP worker.
- **Dasks board (optional)**: Open **Settings → 컴퓨터 → Dasks 보드** and enter your board URL and token. Darvis then reads cards, surfaces decision requests, supports 1-tap batch triage in the main chat, and fixes linked cards on isolated git branches. Without a configured board, Darvis sends no board data anywhere.

## Offload Speech and Local Models to a Second Mac (Optional)

A second Apple-silicon Mac can run `mlx-whisper` speech recognition and a local OpenAI-compatible conversation model over SSH. Darvis opens no network ports on the second Mac.

### 1. Register the Second Mac

1. On the second Mac, turn on **System Settings → General → Sharing → Remote Login**.
2. On your primary Mac, set up key-based SSH login (Darvis runs `ssh` in batch mode):
   ```sh
   ssh-keygen -t ed25519   # run only if this Mac has no SSH key
   ssh-copy-id <host>
   ssh <host>              # run once to accept the host key
   ```
3. In Darvis, open **Settings → 컴퓨터 → 컴퓨터 추가** (Add Computer).
4. Enter a label (**이름**) and SSH host (**ssh 주소**, matching `~/.ssh/config` or `user@host`).
5. Turn on **로컬 모델** (Local Model), then set **Python 폴더** (for example `/Users/name/.venvs/mlx/bin`) and **홈 폴더** (home folder on that Mac).
6. Save to run **연결 확인** (`ssh <host> echo up`).

### 2. Start the Whisper Socket Server

On the second Mac:

```sh
brew install ffmpeg
python3 -m venv ~/.venvs/mlx
~/.venvs/mlx/bin/pip install mlx mlx-whisper huggingface_hub
~/.venvs/mlx/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/whisper-large-v3-mlx')"
```

Copy `scripts/darvis-whisper-server.py` to the second Mac and start it:

```sh
~/.venvs/mlx/bin/python darvis-whisper-server.py
```

The server prints `DARVIS_WHISPER_READY` when warm and listens on the owner-only Unix socket `~/Library/Application Support/Darvis/whisper/whisper.sock`. In Darvis, select `<machine> Whisper` under **Settings → 음성 → 음성 인식**.

### 3. Connect a Local Conversation Model

1. On the second Mac, run any OpenAI-compatible server on `http://127.0.0.1:8093` serving `GET /v1/models` and streaming `POST /v1/chat/completions` for model name `deepseek-chat`.
2. In Darvis, set **Settings → 모델 → 대화 모델** to **로컬 모델** and pick `<machine> DS4` under **쓸 로컬 모델**.
3. If the remote server is unreachable, Darvis falls back to Codex. To use Ollama, LM Studio, llama.cpp, vLLM, or MLX directly on your primary Mac, configure **Settings → 모델 → 쓸 로컬 모델** without adding a second Mac.

### 4. Run a Full Health Check

Run **Settings → 연결 → 전체 점검** (Full Check), or run from Terminal:

```sh
build/Darvis.app/Contents/MacOS/darvis --health-check /tmp/darvis-health.json
```

This checks SSH connectivity, the Whisper socket, the `:8093` model endpoint, and whether `codex` and `claude` exist.

> [!NOTE]
> Coding agents always execute on your primary Mac. Leave the **기억** (memory) remote toggle off so memory remains in your local SQLite database and speech replies use the system voice.
