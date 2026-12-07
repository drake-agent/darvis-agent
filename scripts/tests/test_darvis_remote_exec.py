import base64
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

SCRIPT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "darvis-remote-exec.py"))


def run_git(args, cwd):
    env = dict(os.environ)
    env.update({
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "test@example.com",
    })
    p = subprocess.run(["git"] + args, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=True)
    return p.stdout.strip()


def make_tar(entries: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        for name, data in entries.items():
            info = tarfile.TarInfo(name=name)
            info.size = len(data)
            tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


class DarvisRemoteExecHandoffTests(unittest.TestCase):
    def test_handoff_restore_start_and_resume_fallback(self):
        with tempfile.TemporaryDirectory(prefix="darvis-handoff-test-") as tmp:
            fake_home = os.path.join(tmp, "home")
            os.makedirs(fake_home, exist_ok=True)
            src_repo = os.path.join(tmp, "src-app")
            os.makedirs(src_repo)

            run_git(["init", "-b", "feat/demo"], src_repo)
            with open(os.path.join(src_repo, "hello.txt"), "w", encoding="utf-8") as f:
                f.write("v1\n")
            run_git(["add", "hello.txt"], src_repo)
            run_git(["commit", "-m", "initial"], src_repo)
            head_sha = run_git(["rev-parse", "HEAD"], src_repo)

            with open(os.path.join(src_repo, "hello.txt"), "w", encoding="utf-8") as f:
                f.write("v2 uncommitted\n")
            with open(os.path.join(src_repo, "extra.txt"), "w", encoding="utf-8") as f:
                f.write("untracked\n")
            tmp_idx = os.path.join(tmp, "idx")
            env_idx = dict(os.environ, GIT_INDEX_FILE=tmp_idx)
            subprocess.run(["git", "read-tree", "HEAD"], cwd=src_repo, env=env_idx, check=True)
            subprocess.run(["git", "add", "-A"], cwd=src_repo, env=env_idx, check=True)
            tree = subprocess.run(["git", "write-tree"], cwd=src_repo, env=env_idx, stdout=subprocess.PIPE, text=True, check=True).stdout.strip()
            wip_sha = run_git(["commit-tree", tree, "-p", head_sha, "-m", "handoff snapshot"], src_repo)
            handoff_id = "ho-unit-1"
            run_git(["update-ref", f"refs/handoff/{handoff_id}", wip_sha], src_repo)
            bundle_path = os.path.join(tmp, "b.git")
            run_git(["bundle", "create", bundle_path, "refs/heads/feat/demo", f"refs/handoff/{handoff_id}"], src_repo)
            with open(bundle_path, "rb") as bf:
                bundle_bytes = bf.read()

            session_id = "11111111-2222-3333-4444-555555555555"
            transcript = json.dumps({
                "type": "user",
                "cwd": src_repo,
                "message": {"role": "user", "content": f"Working in {src_repo}/hello.txt"},
            }) + "\n"
            payload = make_tar({
                "bundle.git": bundle_bytes,
                "transcript.jsonl": transcript.encode("utf-8"),
                "packet.json": json.dumps({"handoffId": handoff_id}).encode("utf-8"),
            })
            spec = base64.b64encode(json.dumps({
                "handoffId": handoff_id,
                "repoName": "src-app",
                "branch": "feat/demo",
                "headSha": head_sha,
                "wipSha": wip_sha,
                "expectedPaths": 2,
                "sourceCwd": src_repo,
                "sessionId": session_id,
            }).encode("utf-8")).decode("ascii")

            env = dict(os.environ, HOME=fake_home)
            res = subprocess.run(
                [sys.executable, SCRIPT, "handoff-restore", spec],
                input=payload,
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=True,
            )
            restored = json.loads(res.stdout.decode("utf-8").strip())
            self.assertTrue(restored["ok"])
            self.assertEqual(restored["head"], head_sha)
            self.assertEqual(restored["dirtyPaths"], 2)
            self.assertTrue(restored["sessionInstalled"])

            wt = restored["worktree"]
            with open(os.path.join(wt, "hello.txt"), "r", encoding="utf-8") as f:
                self.assertEqual(f.read(), "v2 uncommitted\n")
            with open(os.path.join(wt, "extra.txt"), "r", encoding="utf-8") as f:
                self.assertEqual(f.read(), "untracked\n")

            proj_root = os.path.join(fake_home, ".claude", "projects")
            slugs = os.listdir(proj_root)
            self.assertEqual(len(slugs), 1)
            t_path = os.path.join(proj_root, slugs[0], f"{session_id}.jsonl")
            with open(t_path, "r", encoding="utf-8") as tf:
                row = json.loads(tf.readline())
            self.assertEqual(row["cwd"], wt)

            fake_claude = os.path.join(tmp, "fake-claude.sh")
            with open(fake_claude, "w", encoding="utf-8") as fc:
                fc.write(
                    "#!/bin/sh\n"
                    "for arg in \"$@\"; do\n"
                    "  if [ \"$arg\" = \"--resume\" ]; then\n"
                    "    echo 'resume failed' >&2\n"
                    "    exit 1\n"
                    "  fi\n"
                    "done\n"
                    "echo \"FALLBACK_OK:$*\"\n"
                    "exit 0\n"
                )
            os.chmod(fake_claude, 0o755)

            start_spec = base64.b64encode(json.dumps({
                "handoffId": handoff_id,
                "kind": "claude",
                "worktree": wt,
                "prompt": "native prompt",
                "fallbackPrompt": "structured fallback prompt",
                "sessionId": session_id,
                "executable": fake_claude,
            }).encode("utf-8")).decode("ascii")
            start_res = subprocess.run(
                [sys.executable, SCRIPT, "handoff-start", start_spec],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=True,
            )
            started = json.loads(start_res.stdout.strip())
            self.assertTrue(started["ok"])

            final_status = None
            for _ in range(40):
                st = subprocess.run(
                    [sys.executable, SCRIPT, "handoff-status", handoff_id],
                    env=env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    check=True,
                )
                final_status = json.loads(st.stdout.strip())
                if final_status.get("state") in ("completed", "failed"):
                    break
                time.sleep(0.1)
            self.assertIsNotNone(final_status)
            self.assertEqual(final_status["state"], "completed")
            self.assertEqual(final_status["mode"], "fallback")
            self.assertTrue(any("FALLBACK_OK" in line for line in final_status["tail"]))


if __name__ == "__main__":
    unittest.main()
