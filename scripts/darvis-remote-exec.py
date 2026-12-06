#!/usr/bin/env python3
"""Launches Darvis agent CLIs (Claude Code, Codex, Antigravity) on a remote Mac (e.g. remote-1).

MacBook Darvis stays a thin UI + screen-capture/recording client while heavy agent execution
runs on the stronger Studio machine.

Invocation:
  python3 darvis-remote-exec.py run <base64-json-spec>
  python3 darvis-remote-exec.py stage <ext>            (reads file bytes from stdin, prints remote path)
  python3 darvis-remote-exec.py resolve-cwd <path>     (prints resolved remote workspace path)

Spec JSON keys:
  kind: "claude" | "codex" | "antigravity"
  mode: "conversation" | "coding" | "acp" | "mission"
  args: [str, ...]
  cwd: optional str (MacBook path; mapped to remote-1 repo if absent)
  workspaceRoot: optional str (default ~/darvis-remote/repos)
  executable: optional str (explicit remote binary override)
  env: optional {str: str} (extra non-secret env vars)
  keepOnStdinEOF: optional bool (true for claude --print where stdin closes after prompt)
"""
from __future__ import annotations

import base64
import io
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid

HOME = os.path.expanduser("~")
SUPPORT = os.path.join(HOME, "Library", "Application Support", "Darvis")
STAGING_DIR = os.path.join(SUPPORT, "remote-staging")
HANDOFF_RUNS_DIR = os.path.join(SUPPORT, "handoff-runs")
HANDOFF_WORKTREES_DIR = os.path.join(SUPPORT, "handoff-worktrees")
DEFAULT_PATH = ":".join([
    os.path.join(HOME, ".local", "bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin",
])
STRIP_ENV = {
    "ANTHROPIC_API_KEY",
    "ANTHROPIC_AUTH_TOKEN",
    "CLAUDECODE",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_CODE_SSE_PORT",
}


def find_executable(kind: str, override: str | None) -> str:
    if override and os.path.isfile(override) and os.access(override, os.X_OK):
        return override
    if kind == "claude":
        candidates = [
            os.path.join(HOME, ".local", "bin", "claude-acct"),
            os.path.join(HOME, ".local", "bin", "claude"),
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
    elif kind == "codex":
        candidates = [
            os.path.join(HOME, ".local", "bin", "codex"),
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ]
    elif kind == "antigravity":
        candidates = [
            "/opt/homebrew/bin/agy",
            os.path.join(HOME, ".local", "bin", "agy"),
            "/usr/local/bin/agy",
        ]
    else:
        raise SystemExit(f"darvis-remote-exec: unknown kind {kind!r}")
    for path in candidates:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    raise SystemExit(f"darvis-remote-exec: executable not found for {kind}")


def resolve_cwd(requested: str | None, mode: str, workspace_root: str | None, kind: str = "") -> tuple[str, bool]:
    """Returns (directory, should_cleanup_temp)."""
    if mode == "conversation":
        folder = "antigravity-conversation" if kind == "antigravity" else "claude-conversation"
        path = os.path.join(SUPPORT, folder)
        os.makedirs(path, mode=0o700, exist_ok=True)
        os.chmod(path, 0o700)
        return path, False
    if mode == "mission":
        os.makedirs(SUPPORT, mode=0o700, exist_ok=True)
        tmp = tempfile.mkdtemp(prefix="darvis-remote-mission-")
        os.chmod(tmp, 0o700)
        return tmp, True
    if requested and os.path.isdir(requested):
        return requested, False
    roots = []
    if workspace_root and os.path.isdir(workspace_root):
        roots.append(workspace_root)
    default_root = os.path.join(HOME, "darvis-remote", "repos")
    if os.path.isdir(default_root) and default_root not in roots:
        roots.append(default_root)
    if requested:
        base = os.path.basename(requested.rstrip("/"))
        if base:
            for root in roots:
                direct = os.path.join(root, base)
                if os.path.isdir(direct):
                    return direct, False
                low = base.lower()
                try:
                    for entry in os.listdir(root):
                        if entry.lower() == low:
                            candidate = os.path.join(root, entry)
                            if os.path.isdir(candidate):
                                return candidate, False
                except OSError:
                    pass
    fallback = os.path.join(SUPPORT, "remote-work")
    os.makedirs(fallback, mode=0o700, exist_ok=True)
    os.chmod(fallback, 0o700)
    return fallback, False


def cmd_stage(ext: str) -> int:
    safe_ext = "".join(ch for ch in ext.lower() if ch.isalnum())[:8] or "png"
    os.makedirs(STAGING_DIR, mode=0o700, exist_ok=True)
    os.chmod(STAGING_DIR, 0o700)
    import time
    cutoff = time.time() - 7200
    try:
        for name in os.listdir(STAGING_DIR):
            p = os.path.join(STAGING_DIR, name)
            try:
                if os.path.isfile(p) and os.path.getmtime(p) < cutoff:
                    os.unlink(p)
            except OSError:
                pass
    except OSError:
        pass
    data = sys.stdin.buffer.read(24 * 1024 * 1024 + 1)
    if not data or len(data) > 24 * 1024 * 1024:
        return 2
    dest = os.path.join(STAGING_DIR, f"img-{uuid.uuid4().hex}.{safe_ext}")
    fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    print(dest, flush=True)
    return 0


def cmd_run(spec_b64: str) -> int:
    spec = json.loads(base64.b64decode(spec_b64).decode("utf-8"))
    kind = spec["kind"]
    mode = spec.get("mode", "conversation")
    args = [str(a) for a in spec.get("args", [])]
    executable = find_executable(kind, spec.get("executable"))
    cwd, cleanup_cwd = resolve_cwd(spec.get("cwd"), mode, spec.get("workspaceRoot"), kind=kind)

    env = dict(os.environ)
    for key in STRIP_ENV:
        env.pop(key, None)
    env["PATH"] = DEFAULT_PATH
    env["HOME"] = HOME
    for key, val in (spec.get("env") or {}).items():
        if isinstance(key, str) and isinstance(val, str):
            env[key] = val

    proc = subprocess.Popen(
        [executable] + args,
        cwd=cwd,
        env=env,
        start_new_session=True,
    )

    def kill_group(*_args):
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass

    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, kill_group)

    try:
        poller = select.poll()
        try:
            poller.register(sys.stdout.fileno(), select.POLLERR | select.POLLHUP)
        except Exception:
            poller = None
        while True:
            rc = proc.poll()
            if rc is not None:
                return rc
            if poller is not None:
                events = poller.poll(250)
                if events:
                    kill_group()
                    try:
                        proc.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        try:
                            os.killpg(proc.pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                    return 143
            else:
                try:
                    return proc.wait(timeout=0.25)
                except subprocess.TimeoutExpired:
                    pass
    finally:
        if proc.poll() is None:
            kill_group()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        if cleanup_cwd:
            shutil.rmtree(cwd, ignore_errors=True)


def _safe_handoff_id(raw: str) -> str:
    clean = re.sub(r"[^A-Za-z0-9._-]", "", str(raw or ""))[:64]
    if not clean or clean.startswith(".") or ".." in clean:
        raise SystemExit("darvis-remote-exec: invalid handoffId")
    return clean


def _claude_slug(directory: str) -> str:
    return re.sub(r"[^A-Za-z0-9]", "-", directory)


def _replace_cwd_value(value, from_norm: str, to_norm: str):
    if isinstance(value, str):
        if value == from_norm:
            return to_norm, True
        if value.startswith(from_norm + "/"):
            return to_norm + value[len(from_norm):], True
        return value, False
    if isinstance(value, list):
        changed = False
        out = []
        for item in value:
            v, c = _replace_cwd_value(item, from_norm, to_norm)
            if c:
                changed = True
            out.append(v)
        return (out if changed else value), changed
    if isinstance(value, dict):
        changed = False
        out = {}
        for k, item in value.items():
            v, c = _replace_cwd_value(item, from_norm, to_norm)
            if c:
                changed = True
            out[k] = v
        return (out if changed else value), changed
    return value, False


def remap_claude_transcript(jsonl_text: str, from_cwd: str, to_cwd: str) -> tuple[str, int]:
    from_norm = from_cwd.rstrip("/")
    to_norm = to_cwd.rstrip("/")
    out_lines: list[str] = []
    for raw in jsonl_text.splitlines():
        line = raw.strip()
        if not line:
            continue
        try:
            parsed = json.loads(line)
        except json.JSONDecodeError:
            continue
        if from_norm and to_norm and from_norm != to_norm:
            parsed, _ = _replace_cwd_value(parsed, from_norm, to_norm)
        out_lines.append(json.dumps(parsed, ensure_ascii=False))
    return ("\n".join(out_lines) + "\n") if out_lines else "", len(out_lines)


def _write_json_atomic(path: str, payload: dict) -> None:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, path)


def _run_git(args: list[str], cwd: str) -> str:
    env = dict(os.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    p = subprocess.run(["git"] + args, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise SystemExit(f"darvis-remote-exec: git {args[0]} failed: {(p.stderr or p.stdout).strip()[:240]}")
    return p.stdout.strip()


def _safe_extract_tar(tar_bytes: bytes, dest: str) -> int:
    count = 0
    real_dest = os.path.realpath(dest)
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:*") as tf:
        for member in tf.getmembers():
            if not member.isfile() and not member.isdir():
                continue
            target = os.path.realpath(os.path.join(real_dest, member.name))
            if target != real_dest and not target.startswith(real_dest + os.sep):
                raise SystemExit(f"darvis-remote-exec: unsafe tar path {member.name!r}")
            if member.isdir():
                os.makedirs(target, exist_ok=True)
            else:
                os.makedirs(os.path.dirname(target), exist_ok=True)
                src = tf.extractfile(member)
                if src is None:
                    continue
                with open(target, "wb") as out:
                    shutil.copyfileobj(src, out)
                count += 1
    return count


def _find_base_clone(repo_name: str, workspace_root: str | None) -> str | None:
    roots = []
    if workspace_root and os.path.isdir(workspace_root):
        roots.append(workspace_root)
    for d in (os.path.join(HOME, "wake-studio", "repos"), os.path.join(HOME, "darvis-remote", "repos")):
        if os.path.isdir(d) and d not in roots:
            roots.append(d)
    low = repo_name.lower()
    for root in roots:
        direct = os.path.join(root, repo_name)
        if os.path.exists(os.path.join(direct, ".git")):
            return direct
        try:
            for entry in os.listdir(root):
                if entry.lower() == low:
                    cand = os.path.join(root, entry)
                    if os.path.exists(os.path.join(cand, ".git")):
                        return cand
        except OSError:
            pass
    return None


def cmd_handoff_restore(spec_b64: str) -> int:
    spec = json.loads(base64.b64decode(spec_b64).decode("utf-8"))
    handoff_id = _safe_handoff_id(spec.get("handoffId", ""))
    repo_name = re.sub(r"[^A-Za-z0-9._-]", "-", str(spec.get("repoName") or "workspace"))[:80] or "workspace"
    branch = str(spec.get("branch") or f"handoff/{handoff_id}")
    head_sha = str(spec.get("headSha") or "")
    wip_sha = str(spec.get("wipSha") or "")
    expected_paths = int(spec.get("expectedPaths") or 0)
    source_cwd = str(spec.get("sourceCwd") or "")
    session_id = str(spec.get("sessionId") or "")
    workspace_root = spec.get("workspaceRoot")

    run_dir = os.path.join(HANDOFF_RUNS_DIR, handoff_id)
    os.makedirs(run_dir, mode=0o700, exist_ok=True)
    os.chmod(run_dir, 0o700)

    payload_bytes = sys.stdin.buffer.read(64 * 1024 * 1024 + 1)
    if len(payload_bytes) > 64 * 1024 * 1024:
        raise SystemExit("darvis-remote-exec: handoff payload exceeds 64 MiB")

    extracted_parts: dict[str, bytes] = {}
    if payload_bytes:
        with tarfile.open(fileobj=io.BytesIO(payload_bytes), mode="r:*") as tf:
            for member in tf.getmembers():
                if not member.isfile():
                    continue
                src = tf.extractfile(member)
                if src is not None:
                    extracted_parts[os.path.basename(member.name)] = src.read()

    wt_dir = os.path.join(HANDOFF_WORKTREES_DIR, handoff_id, repo_name)
    os.makedirs(os.path.dirname(wt_dir), mode=0o700, exist_ok=True)

    actual_head = ""
    dirty_paths = 0
    if "bundle.git" in extracted_parts and head_sha:
        base_clone = _find_base_clone(repo_name, workspace_root)
        has_base_git = base_clone is not None
        bundle_path = os.path.join(run_dir, "incoming.bundle")
        with open(bundle_path, "wb") as bf:
            bf.write(extracted_parts["bundle.git"])
        try:
            if has_base_git and base_clone:
                refs = [f"+refs/heads/{branch}:refs/handoff-in/{handoff_id}-head"]
                if wip_sha:
                    refs.append(f"+refs/handoff/{handoff_id}:refs/handoff-in/{handoff_id}-wip")
                _run_git(["fetch", bundle_path] + refs, cwd=base_clone)
                if not os.path.exists(wt_dir):
                    _run_git(["worktree", "add", "--detach", wt_dir, head_sha], cwd=base_clone)
            else:
                os.makedirs(wt_dir, exist_ok=True)
                if not os.path.exists(os.path.join(wt_dir, ".git")):
                    _run_git(["init", "-b", branch], cwd=wt_dir)
                refs = [f"+refs/heads/{branch}:refs/handoff-in/{handoff_id}-head"]
                if wip_sha:
                    refs.append(f"+refs/handoff/{handoff_id}:refs/handoff-in/{handoff_id}-wip")
                _run_git(["fetch", bundle_path] + refs, cwd=wt_dir)
        finally:
            try:
                os.unlink(bundle_path)
            except OSError:
                pass
        wt_branch = f"handoff/{handoff_id}" if has_base_git else branch
        if wip_sha:
            _run_git(["checkout", "-B", wt_branch, wip_sha], cwd=wt_dir)
            _run_git(["reset", "--mixed", head_sha], cwd=wt_dir)
        else:
            _run_git(["checkout", "-B", wt_branch, head_sha], cwd=wt_dir)
        actual_head = _run_git(["rev-parse", "HEAD"], cwd=wt_dir)
        if actual_head != head_sha:
            raise SystemExit(f"darvis-remote-exec: HEAD mismatch expected {head_sha[:7]} got {actual_head[:7]}")
        st_raw = _run_git(["status", "--porcelain=v1", "--untracked-files=all"], cwd=wt_dir)
        dirty_paths = len([l for l in st_raw.splitlines() if l.strip()])
        if expected_paths > 0 and dirty_paths < expected_paths:
            raise SystemExit(f"darvis-remote-exec: dirty path mismatch expected >= {expected_paths} got {dirty_paths}")
    else:
        os.makedirs(wt_dir, mode=0o700, exist_ok=True)
        if "overlay.tar.gz" in extracted_parts:
            dirty_paths = _safe_extract_tar(extracted_parts["overlay.tar.gz"], wt_dir)
        elif "overlay.tar" in extracted_parts:
            dirty_paths = _safe_extract_tar(extracted_parts["overlay.tar"], wt_dir)

    real_wt = os.path.realpath(wt_dir)
    if "packet.json" in extracted_parts:
        pkt_path = os.path.join(run_dir, "packet.json")
        fd = os.open(pkt_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "wb") as pf:
            pf.write(extracted_parts["packet.json"])

    session_installed = False
    if "transcript.jsonl" in extracted_parts and session_id and re.fullmatch(r"[0-9a-fA-F-]{8,64}", session_id):
        remapped_text, line_count = remap_claude_transcript(
            extracted_parts["transcript.jsonl"].decode("utf-8", errors="replace"),
            source_cwd,
            real_wt,
        )
        if line_count > 0:
            proj_dir = os.path.join(HOME, ".claude", "projects", _claude_slug(real_wt))
            os.makedirs(proj_dir, mode=0o700, exist_ok=True)
            t_dest = os.path.join(proj_dir, f"{session_id}.jsonl")
            tmp = f"{t_dest}.{os.getpid()}.tmp"
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as tf:
                tf.write(remapped_text)
            os.replace(tmp, t_dest)
            session_installed = True

    result = {
        "ok": True,
        "handoffId": handoff_id,
        "worktree": real_wt,
        "head": actual_head,
        "dirtyPaths": dirty_paths,
        "sessionInstalled": session_installed,
    }
    _write_json_atomic(os.path.join(run_dir, "restore.json"), result)
    print(json.dumps(result, ensure_ascii=False), flush=True)
    return 0


def _build_handoff_agent_cmd(kind: str, executable: str, prompt: str, session_id: str | None) -> list[str]:
    if kind == "claude":
        if session_id:
            return [executable, "-p", "--resume", session_id, "--permission-mode", "auto", prompt]
        return [executable, "-p", "--permission-mode", "auto", prompt]
    if kind == "codex":
        return [executable, "exec", prompt]
    return [executable, prompt]


def cmd_handoff_supervise(run_dir: str) -> int:
    spec_path = os.path.join(run_dir, "launch.json")
    status_path = os.path.join(run_dir, "status.json")
    log_path = os.path.join(run_dir, "run.log")
    with open(spec_path, "r", encoding="utf-8") as f:
        spec = json.load(f)

    handoff_id = spec["handoffId"]
    kind = spec["kind"]
    worktree = spec["worktree"]
    prompt = spec["prompt"]
    fallback_prompt = spec.get("fallbackPrompt") or ""
    session_id = spec.get("sessionId") or None
    executable = find_executable(kind, spec.get("executable"))

    env = dict(os.environ)
    for key in STRIP_ENV:
        env.pop(key, None)
    env["PATH"] = DEFAULT_PATH
    env["HOME"] = HOME
    for key, val in (spec.get("env") or {}).items():
        if isinstance(key, str) and isinstance(val, str):
            env[key] = val

    def run_once(cmd: list[str], mode_label: str) -> tuple[int, float]:
        t0 = time.time()
        fd = os.open(log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "ab") as lf:
            lf.write(f"\n[darvis-handoff] start mode={mode_label} at={time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}\n".encode("utf-8"))
            lf.flush()
            proc = subprocess.Popen(cmd, cwd=worktree, env=env, stdin=subprocess.DEVNULL, stdout=lf, stderr=lf, start_new_session=True)
            _write_json_atomic(status_path, {
                "handoffId": handoff_id,
                "state": "running",
                "mode": mode_label,
                "pid": proc.pid,
                "supervisorPid": os.getpid(),
                "worktree": worktree,
                "logPath": log_path,
                "startedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            })
            rc = proc.wait()
        return rc, time.time() - t0

    mode = "native" if (kind == "claude" and session_id) else "fresh"
    rc, elapsed = run_once(_build_handoff_agent_cmd(kind, executable, prompt, session_id if mode == "native" else None), mode)
    if mode == "native" and rc != 0 and elapsed < 25.0 and fallback_prompt:
        mode = "fallback"
        rc, _ = run_once(_build_handoff_agent_cmd(kind, executable, fallback_prompt, None), mode)

    last_line = ""
    try:
        with open(log_path, "r", encoding="utf-8", errors="replace") as lf:
            lines = [l.strip() for l in lf.readlines() if l.strip()]
            if lines:
                last_line = lines[-1][:240]
    except OSError:
        pass

    _write_json_atomic(status_path, {
        "handoffId": handoff_id,
        "state": "completed" if rc == 0 else "failed",
        "mode": mode,
        "exitCode": rc,
        "worktree": worktree,
        "logPath": log_path,
        "finishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "lastLine": last_line,
    })
    return rc


def cmd_handoff_start(spec_b64: str) -> int:
    spec = json.loads(base64.b64decode(spec_b64).decode("utf-8"))
    handoff_id = _safe_handoff_id(spec.get("handoffId", ""))
    worktree = str(spec.get("worktree") or "")
    if not worktree or not os.path.isdir(worktree):
        raise SystemExit(f"darvis-remote-exec: worktree does not exist: {worktree!r}")
    run_dir = os.path.join(HANDOFF_RUNS_DIR, handoff_id)
    os.makedirs(run_dir, mode=0o700, exist_ok=True)
    os.chmod(run_dir, 0o700)
    spec["handoffId"] = handoff_id
    _write_json_atomic(os.path.join(run_dir, "launch.json"), spec)
    _write_json_atomic(os.path.join(run_dir, "status.json"), {
        "handoffId": handoff_id,
        "state": "starting",
        "worktree": worktree,
        "logPath": os.path.join(run_dir, "run.log"),
        "startedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    })
    sup = subprocess.Popen(
        [sys.executable, os.path.abspath(__file__), "_handoff-supervise", run_dir],
        cwd=worktree,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
        close_fds=True,
    )
    status_path = os.path.join(run_dir, "status.json")
    deadline = time.time() + 3.0
    status: dict = {"handoffId": handoff_id, "state": "starting", "supervisorPid": sup.pid}
    while time.time() < deadline:
        try:
            with open(status_path, "r", encoding="utf-8") as f:
                status = json.load(f)
            if status.get("state") != "starting":
                break
        except OSError:
            pass
        time.sleep(0.1)
    print(json.dumps({"ok": True, **status}, ensure_ascii=False), flush=True)
    return 0


def cmd_handoff_status(raw_id: str) -> int:
    handoff_id = _safe_handoff_id(raw_id)
    run_dir = os.path.join(HANDOFF_RUNS_DIR, handoff_id)
    status_path = os.path.join(run_dir, "status.json")
    if not os.path.isfile(status_path):
        print(json.dumps({"ok": False, "error": "not found", "handoffId": handoff_id}), flush=True)
        return 1
    with open(status_path, "r", encoding="utf-8") as f:
        status = json.load(f)
    alive = False
    pid = status.get("pid")
    if isinstance(pid, int) and pid > 0:
        try:
            os.kill(pid, 0)
            alive = True
        except OSError:
            alive = False
    tail: list[str] = []
    log_path = status.get("logPath")
    if isinstance(log_path, str) and os.path.isfile(log_path):
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as lf:
                tail = [l.rstrip("\n")[:240] for l in lf.readlines()[-20:]]
        except OSError:
            pass
    print(json.dumps({"ok": True, **status, "alive": alive, "tail": tail}, ensure_ascii=False), flush=True)
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: darvis-remote-exec.py <run|stage|resolve-cwd|handoff-restore|handoff-start|handoff-status> ...", file=sys.stderr)
        return 2
    action = sys.argv[1]
    if action == "run" and len(sys.argv) >= 3:
        return cmd_run(sys.argv[2])
    if action == "stage":
        ext = sys.argv[2] if len(sys.argv) >= 3 else "png"
        return cmd_stage(ext)
    if action == "resolve-cwd":
        requested = sys.argv[2] if len(sys.argv) >= 3 else ""
        root = sys.argv[3] if len(sys.argv) >= 4 else None
        resolved, _ = resolve_cwd(requested or None, "coding", root)
        print(resolved, flush=True)
        return 0
    if action == "handoff-restore" and len(sys.argv) >= 3:
        return cmd_handoff_restore(sys.argv[2])
    if action == "handoff-start" and len(sys.argv) >= 3:
        return cmd_handoff_start(sys.argv[2])
    if action == "_handoff-supervise" and len(sys.argv) >= 3:
        return cmd_handoff_supervise(sys.argv[2])
    if action == "handoff-status" and len(sys.argv) >= 3:
        return cmd_handoff_status(sys.argv[2])
    return 2


if __name__ == "__main__":
    sys.exit(main())
