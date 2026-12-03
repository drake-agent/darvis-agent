"""scripts/darvis-whisper-server.py: the words reply for 생각 녹음 and the unchanged talk-hold reply.

The server is imported with stub `mlx`, `mlx_whisper` and `huggingface_hub` modules (no model, no Studio), and
`serve` is driven over a socket pair with the same bytes the Darvis client sends.
"""
import importlib.util
import json
from pathlib import Path
import socket
import struct
import sys
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "scripts" / "darvis-whisper-server.py"

CALLS = []
SEGMENTS = [
    {"text": " 안녕하세요", "no_speech_prob": 0.1,
     "words": [{"word": " 안녕하세요", "start": 0.0, "end": 0.62, "probability": 0.9}]},
    {"text": " 노치 앱", "no_speech_prob": 0.2,
     "words": [{"word": " 노치", "start": 0.8, "end": 1.1, "probability": 0.9},
               {"word": " 앱", "start": 1.1, "end": 1.4, "probability": 0.8}]},
    {"text": " 잡음", "no_speech_prob": 0.9,
     "words": [{"word": " 잡음", "start": 2.0, "end": 2.2, "probability": 0.1}]},
]


def _fake_transcribe(path, **options):
    CALLS.append(options)
    segments = [dict(segment) for segment in SEGMENTS]
    if not options.get("word_timestamps"):
        for segment in segments:
            segment.pop("words")
    return {"language": options.get("language"), "segments": segments}


def _load_server():
    mlx = types.ModuleType("mlx")
    core = types.ModuleType("mlx.core")
    core.float16 = "float16"
    mlx.core = core
    whisper = types.ModuleType("mlx_whisper")
    whisper.transcribe = _fake_transcribe
    audio = types.ModuleType("mlx_whisper.audio")
    audio.N_FRAMES, audio.N_SAMPLES = 3000, 480000
    audio.log_mel_spectrogram = lambda *a, **k: None
    audio.pad_or_trim = lambda *a, **k: None
    tokenizer = types.ModuleType("mlx_whisper.tokenizer")
    tokenizer.LANGUAGES = {"ko": "korean", "en": "english"}
    holder = types.ModuleType("mlx_whisper.transcribe")
    holder.ModelHolder = type("ModelHolder", (), {})
    hub = types.ModuleType("huggingface_hub")
    hub.snapshot_download = lambda *a, **k: "/nonexistent/model"
    stubs = {"mlx": mlx, "mlx.core": core, "mlx_whisper": whisper, "mlx_whisper.audio": audio,
             "mlx_whisper.tokenizer": tokenizer, "mlx_whisper.transcribe": holder, "huggingface_hub": hub}
    saved = {name: sys.modules.get(name) for name in stubs}
    sys.modules.update(stubs)
    try:
        spec = importlib.util.spec_from_file_location("darvis_whisper_server", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    finally:
        for name, old in saved.items():
            if old is None:
                sys.modules.pop(name, None)
            else:
                sys.modules[name] = old
    return module


server = _load_server()


def _ask(header, audio=b"caff-audio"):
    """Sends one request as the client does and returns the reply `serve` builds (and the wire line it would send)."""
    client, connection = socket.socketpair()
    with client, connection:
        request = b""
        if header is not None:
            body = json.dumps(header).encode()
            request += b"DVW2" + struct.pack(">I", len(body)) + body
        request += struct.pack(">Q", len(audio)) + audio
        client.sendall(request)
        reply = server.serve(connection)
    return reply, (json.dumps(reply, ensure_ascii=False) + "\n").encode("utf-8")


class WhisperWordsTest(unittest.TestCase):
    def setUp(self):
        CALLS.clear()

    def test_words_reply_shape(self):
        reply, _ = _ask({"languages": ["ko"], "words": True})
        self.assertEqual(reply["text"], "안녕하세요 노치 앱")
        self.assertEqual(reply["words"], [["안녕하세요", 0.0, 0.62], ["노치", 0.8, 1.1], ["앱", 1.1, 1.4]])
        self.assertIs(CALLS[-1].get("word_timestamps"), True)

    def test_words_keep_the_no_speech_filter(self):
        reply, _ = _ask({"languages": ["ko"], "words": True})
        self.assertNotIn("잡음", reply["text"])
        self.assertNotIn("잡음", [word for word, _, _ in reply["words"]])

    def test_talk_hold_reply_unchanged(self):
        reply, line = _ask({"languages": ["ko"]})
        self.assertEqual(reply, {"text": "안녕하세요 노치 앱"})
        self.assertEqual(line, '{"text": "안녕하세요 노치 앱"}\n'.encode("utf-8"))
        self.assertFalse(CALLS[-1].get("word_timestamps", False))

    def test_old_client_without_header_unchanged(self):
        with mock.patch.object(server, "choose", return_value="ko"):
            reply, _ = _ask(None)
        self.assertEqual(reply, {"text": "안녕하세요 노치 앱"})
        self.assertFalse(CALLS[-1].get("word_timestamps", False))

    def test_words_only_when_true(self):
        reply, _ = _ask({"languages": ["ko"], "words": "yes"})
        self.assertNotIn("words", reply)


if __name__ == "__main__":
    unittest.main()
