"""scripts/darvis-ocr-server.py never takes over or deletes another OCR server's socket.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_ocr_server_socket.py' -v

The real server script runs as a child with stub mlx_vlm and PIL packages (no model, no network) in a temp dir.
Real case (darvis.t-ocr-server-unlinks-foreign-socket): Darvis restarts while server A is still loading the model and
starts server B. Before the fix B unlinked A's socket and bound its own, and A's idle exit then deleted B's socket.
"""
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "scripts" / "darvis-ocr-server.py"

STUBS = {
    "mlx_vlm/__init__.py": """
        import os, time
        class _Model:
            config = {}
        def load(repo):
            time.sleep(float(os.environ.get("STUB_LOAD_SECONDS", "0")))
            return _Model(), object()
        def generate(*args, **kwargs):
            return "stub"
    """,
    "mlx_vlm/prompt_utils.py": """
        def apply_chat_template(*args, **kwargs):
            return "OCR:"
    """,
    "PIL/__init__.py": "",
    "PIL/Image.py": """
        import builtins
        class _Image:
            width, height = 160, 40
            def save(self, path):
                with builtins.open(path, "wb") as stream:
                    stream.write(b"png")
            def __enter__(self):
                return self
            def __exit__(self, *args):
                return False
        def new(*args, **kwargs):
            return _Image()
        def open(path):
            return _Image()
    """,
    "PIL/ImageDraw.py": """
        class Draw:
            def __init__(self, image):
                pass
            def text(self, *args, **kwargs):
                pass
    """,
}


def connects(path):
    probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        probe.connect(path)
        return True
    except OSError:
        return False
    finally:
        probe.close()


def wait_for(condition, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if condition():
            return True
        time.sleep(0.05)
    return condition()


class OCRServerSocketTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="dvo-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.root, True)
        stubs = os.path.join(self.root, "stubs")
        for name, body in STUBS.items():
            path = os.path.join(stubs, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as stream:
                stream.write(textwrap.dedent(body))
        self.home = os.path.join(self.root, "ocr")
        self.socket = os.path.join(self.home, "ocr.sock")
        self.stubs = stubs
        self.children = []
        self.addCleanup(self.stop_children)

    def stop_children(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait()

    def start(self, load_seconds=0.0, idle=900):
        environment = dict(os.environ, PYTHONPATH=self.stubs, DARVIS_OCR_HOME=self.home,
                           STUB_LOAD_SECONDS=str(load_seconds), DARVIS_OCR_IDLE=str(idle))
        child = subprocess.Popen([sys.executable, "-B", str(SERVER)], env=environment,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.children.append(child)
        return child

    def test_second_server_while_first_loads_exits_and_keeps_first_socket(self):
        first = self.start(load_seconds=2)
        time.sleep(0.5)
        second = self.start()
        try:
            code = second.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.fail("a second server started while the first loads keeps running (and takes over the socket)")
        self.assertEqual(code, 0)
        self.assertTrue(wait_for(lambda: connects(self.socket), 10), "the first server serves the socket")
        self.assertIsNone(first.poll(), "the first server stays up")

    def test_idle_exit_leaves_another_servers_socket(self):
        first = self.start(idle=0)
        self.assertTrue(wait_for(lambda: connects(self.socket), 10), "fixture: the server is listening")
        os.remove(self.socket)
        other = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.addCleanup(other.close)
        other.bind(self.socket)
        other.listen(1)
        first.wait(timeout=25)
        self.assertTrue(os.path.exists(self.socket), "an idle exit deletes only the socket it bound")
        self.assertTrue(connects(self.socket))


if __name__ == "__main__":
    unittest.main()
