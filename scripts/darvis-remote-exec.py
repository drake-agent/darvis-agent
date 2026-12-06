#!/usr/bin/env python3
"""Launches Darvis agent CLIs (Claude Code, Codex, Antigravity) on a remote Mac (e.g. machine-1).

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
  cwd: optional str (MacBook path; mapped to machine-1 repo if absent)
  workspaceRoot: optional str (default ~/darvis-remote/repos)
  executable: optional str (explicit remote binary override)
  env: optional {str: str} (extra non-secret env vars)
  keepOnStdinEOF: optional bool (true for claude --print where stdin closes after prompt)
"""
from __future__ import annotations

import base64
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import uuid

HOME = os.path.expanduser("~")
SUPPORT = os.path.join(HOME, "Library", "Application Support", "Darvis")
STAGING_DIR = os.path.join(SUPPORT, "remote-staging")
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


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: darvis-remote-exec.py <run|stage|resolve-cwd> ...", file=sys.stderr)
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
    return 2


if __name__ == "__main__":
    sys.exit(main())
