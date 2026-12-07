import asyncio
import importlib.util
import json
import os
import pathlib
import struct
import sys
import tempfile
import threading
import types
import unittest
from unittest import mock

REPO = pathlib.Path(__file__).resolve().parents[2]


def _load_cortexd():
    """Loads scripts/darvis-cortexd.py without requiring MLX/httpx/soundfile installed in test venv."""
    for mod_name in ("httpx", "numpy", "soundfile", "scipy", "scipy.signal"):
        if mod_name not in sys.modules:
            stub = types.ModuleType(mod_name)
            if mod_name == "httpx":
                stub.AsyncClient = object
                stub.Limits = object
            elif mod_name == "numpy":
                stub.ndarray = object
            elif mod_name == "scipy.signal":
                stub.resample_poly = lambda *a, **k: a[0]
            sys.modules[mod_name] = stub
    path = pathlib.Path(__file__).resolve().parents[1] / "darvis-cortexd.py"
    spec = importlib.util.spec_from_file_location("darvis_cortexd", path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules["darvis_cortexd"] = mod
    spec.loader.exec_module(mod)
    return mod


MOD = _load_cortexd()


class FakeChunk:
    def __init__(self, pcm: bytes) -> None:
        self.pcm = pcm


class FakeModel:
    """Fake Fish-Audio model: yields one chunk per script entry. A gated text waits on `gate` before every chunk
    after the first, so a test can preempt or cancel it mid-stream; `gate_after_last` waits after yielding the
    final chunk so a test can preempt before the generator exits."""

    def __init__(self, scripts, gated=(), gate_after_last=(), fail_after=None) -> None:
        self.scripts = scripts
        self.gated = set(gated)
        self.gate_after_last = set(gate_after_last)
        self.gate = threading.Event()
        self.fail_after = fail_after or {}
        self.calls = []

    def generate(self, text, **kwargs):
        self.calls.append((text, kwargs))
        for i, pcm in enumerate(self.scripts.get(text, [b"xx"])):
            if i > 0 and text in self.gated:
                self.gate.wait(5)
            if self.fail_after.get(text) == i:
                raise RuntimeError("fake model failure")
            yield FakeChunk(pcm)
        if text in self.gate_after_last:
            self.gate.wait(5)


class FakeTTSEngine(MOD.DramaTTSEngine):
    def __init__(self, model) -> None:
        super().__init__("fake-tts")
        self.model = model
        self.loaded = True

    def chunk_to_pcm(self, chunk) -> bytes:
        return chunk.pcm


class FakeWriter:
    def __init__(self) -> None:
        self.buf = bytearray()
        self.closed = False

    def write(self, data: bytes) -> None:
        if self.closed:
            raise ConnectionResetError("closed")
        self.buf += data

    async def drain(self) -> None:
        await asyncio.sleep(0)

    def close(self) -> None:
        self.closed = True

    async def wait_closed(self) -> None:
        return None


class FakeSTT:
    loaded = False
    model_id = "fake-stt"


def make_state(model=None, http=None):
    engine = FakeTTSEngine(model or FakeModel({}))
    return MOD.CortexState(tts=engine, stt=FakeSTT(), http=http, started_at=0.0)


async def wait_until(pred, timeout=5.0):
    async def loop():
        while not pred():
            await asyncio.sleep(0.005)

    await asyncio.wait_for(loop(), timeout)


def http_body(buf: bytes) -> bytes:
    head, _, body = bytes(buf).partition(b"\r\n\r\n")
    return body


def masked_text_frame(obj) -> bytes:
    payload = json.dumps(obj).encode()
    mask = b"\x01\x02\x03\x04"
    masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
    n = len(payload)
    hdr = bytes([0x81])
    if n < 126:
        hdr += bytes([0x80 | n])
    else:
        hdr += bytes([0x80 | 126]) + struct.pack("!H", n)
    return hdr + mask + masked


def server_frames(buf: bytes):
    """Decodes unmasked server frames written after the 101 handshake."""
    _, _, data = bytes(buf).partition(b"\r\n\r\n")
    out = []
    i = 0
    while i < len(data):
        opcode = data[i] & 0x0F
        n = data[i + 1] & 0x7F
        i += 2
        if n == 126:
            n = struct.unpack("!H", data[i : i + 2])[0]
            i += 2
        elif n == 127:
            n = struct.unpack("!Q", data[i : i + 8])[0]
            i += 8
        out.append((opcode, data[i : i + n]))
        i += n
    return out


class _AsyncTestCase(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        asyncio.get_running_loop().slow_callback_duration = 10.0


class _ProducerTestCase(_AsyncTestCase):
    """Tracks every producer thread started during a test and joins it before the event loop closes."""

    models: list
    _threads: list
    _thread_patch = None

    def setUp(self) -> None:
        self.models = []
        self._threads = []
        real_thread = threading.Thread

        def tracked_thread(*args, **kwargs):
            t = real_thread(*args, **kwargs)
            if getattr(kwargs.get("target"), "__name__", None) == "stream_into_queue":
                self._threads.append(t)
            return t

        self._thread_patch = mock.patch.object(MOD.threading, "Thread", side_effect=tracked_thread)
        self._thread_patch.start()

    def model(self, *args, **kwargs) -> FakeModel:
        m = FakeModel(*args, **kwargs)
        self.models.append(m)
        return m

    async def asyncTearDown(self) -> None:
        try:
            self._thread_patch.stop()
            for m in self.models:
                m.gate.set()
            for t in self._threads:
                await asyncio.to_thread(t.join, 5.0)
                self.assertFalse(t.is_alive(), "a producer thread did not exit before teardown")
            got = await asyncio.to_thread(MOD.MLX_GPU_LOCK.acquire, True, 5)
            self.assertTrue(got, "a producer thread still holds MLX_GPU_LOCK")
            MOD.MLX_GPU_LOCK.release()
        finally:
            self._thread_patch.stop()


class CortexdVoiceResponsivenessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = MOD

    def test_router_prompt_requests_specific_echo(self):
        prompt = self.mod.ROUTER_SYSTEM_PROMPT
        self.assertIn("되풀이·요약", prompt)
        self.assertIn("Plaud", prompt)

    def test_fast_route_echoes_specific_topic(self):
        r = self.mod.fast_route("페이블한테 런칭 스토리 잡아줘")
        self.assertIsNotNone(r)
        self.assertEqual(r["model"], "fable")
        self.assertIn("런칭 스토리", r["reflex_say"])
        self.assertIn("바로 진행할게요.", r["reflex_say"])

    def test_normalize_route_terminates_sentence(self):
        parsed = self.mod.parse_compact_route("opus|medium|Plaud 원본 음성에서 목소리 재구성 가능한지 확인해볼게요")
        norm = self.mod.normalize_route(parsed)
        self.assertEqual(norm["tier"], "frontier")
        self.assertEqual(norm["model"], "opus")
        self.assertTrue(norm["reflex_say"].endswith("."))
        self.assertIn("Plaud", norm["reflex_say"])

    def test_local_route_keeps_empty_reflex_say(self):
        parsed = self.mod.parse_compact_route("local|low|안녕")
        norm = self.mod.normalize_route(parsed)
        self.assertEqual(norm["tier"], "local")
        self.assertEqual(norm["reflex_say"], "")

    def test_is_ambient_query_filters_normal_prompts(self):
        self.assertTrue(self.mod.is_ambient_query("방금 빌드 왜 깨졌어?"))
        self.assertTrue(self.mod.is_ambient_query("지금 결재 대기 있어?"))
        self.assertTrue(self.mod.is_ambient_query("what broke in CI?"))
        self.assertFalse(self.mod.is_ambient_query("Plaud 원본 음성으로 목소리 가이드 만들어줘"))
        self.assertFalse(self.mod.is_ambient_query("안녕"))


class RequestDataclassTests(unittest.TestCase):
    def test_tts_parse_http_keeps_error_strings(self):
        self.assertEqual(MOD.TTSRequest.parse_http({"text": 3}), (None, "invalid text"))
        self.assertEqual(MOD.TTSRequest.parse_http({"text": "   "}), (None, "invalid text"))
        self.assertEqual(MOD.TTSRequest.parse_http({"text": "x" * 2001}), (None, "invalid text"))
        self.assertEqual(MOD.TTSRequest.parse_http({"text": "hi", "emotion": 1}), (None, "invalid emotion"))
        self.assertEqual(MOD.TTSRequest.parse_http({"text": "hi", "voice": ["a"]}), (None, "invalid voice"))
        req, err = MOD.TTSRequest.parse_http({"text": "  hi  ", "emotion": "calm", "voice": "alex", "background": 1})
        self.assertIsNone(err)
        self.assertEqual(req, MOD.TTSRequest(text="hi", emotion="calm", voice="alex", background=True))

    def test_tts_from_ws_is_foreground_and_voiceless(self):
        req = MOD.TTSRequest.from_ws({"text": " 네 ", "emotion": "happy", "voice": "alex", "background": True})
        self.assertEqual(req.text, "네")
        self.assertIsNone(req.voice)
        self.assertFalse(req.background)

    def test_route_request_defaults_and_raw_active_jobs(self):
        req = MOD.RouteRequest.from_body({})
        self.assertEqual((req.prompt, req.has_images, req.force_llm, req.active_jobs), ("", False, False, []))
        jobs = [{"id": "t1", "title": "build"}]
        self.assertEqual(MOD.RouteRequest.from_body({"prompt": " a ", "active_jobs": jobs}).active_jobs, jobs)

    def test_frontdesk_and_synthesize_coercion(self):
        self.assertEqual(MOD.FrontdeskRequest.from_body({"max_tokens": "64"}).max_tokens, 64)
        with self.assertRaises(ValueError):
            MOD.FrontdeskRequest.from_body({"max_tokens": "lots"})
        self.assertEqual(MOD.SynthesizeRequest.from_body({"answers": "nope"}).answers, [])

    def test_ambient_push_topic_is_sanitized(self):
        req = MOD.AmbientPushRequest.from_body({"topic": "CI/Build!!", "event": " e "})
        self.assertEqual((req.topic, req.event), ("cibuild", "e"))
        self.assertEqual(MOD.AmbientPushRequest.from_body({"topic": "###"}).topic, "urgent")


class GenerationTokenTests(unittest.TestCase):
    def test_new_foreground_preempts_older_foreground(self):
        counter = MOD.TTSGenerationCounter()
        first = MOD.TTSGenerationToken.foreground(counter)
        self.assertFalse(first.stopped)
        second = MOD.TTSGenerationToken.foreground(counter)
        self.assertTrue(first.stopped)
        self.assertFalse(second.stopped)

    def test_background_is_never_preempted_and_never_preempts(self):
        counter = MOD.TTSGenerationCounter()
        fg = MOD.TTSGenerationToken.foreground(counter)
        bg = MOD.TTSGenerationToken.background(counter)
        self.assertIsNone(bg.gen)
        self.assertTrue(bg.is_background)
        self.assertEqual(counter.current, 1)
        self.assertFalse(fg.stopped)
        MOD.TTSGenerationToken.foreground(counter)
        self.assertFalse(bg.stopped)
        bg.cancel()
        self.assertTrue(bg.stopped)

    def test_engine_token_for_request(self):
        engine = FakeTTSEngine(FakeModel({}))
        self.assertIsNone(engine.token_for(MOD.TTSRequest(text="a", background=True)).gen)
        self.assertEqual(engine.token_for(MOD.TTSRequest(text="a")).gen, 1)
        self.assertEqual(engine.next_generation(), 2)
        self.assertTrue(engine.is_current(2))


class HttpTTSStreamTests(_ProducerTestCase):
    async def test_final_chunk_only_on_normal_completion(self):
        state = make_state(self.model({"hello": [b"ab", b"cde"]}))
        w = FakeWriter()
        await MOD.handle_tts_http_stream(state, w, {"text": "hello"}, True)
        self.assertTrue(bytes(w.buf).startswith(b"HTTP/1.1 200 OK\r\n"))
        self.assertIn(b"Transfer-Encoding: chunked", bytes(w.buf))
        self.assertEqual(http_body(w.buf), b"2\r\nab\r\n3\r\ncde\r\n0\r\n\r\n")
        self.assertFalse(w.closed)

    async def test_new_foreground_preempts_and_old_stream_has_no_final_chunk(self):
        model = self.model({"one": [b"o1", b"o2", b"o3"], "two": [b"t1", b"t2"]}, gated={"one"})
        state = make_state(model)
        wa, wb = FakeWriter(), FakeWriter()
        task_a = asyncio.create_task(MOD.handle_tts_http_stream(state, wa, {"text": "one"}, True))
        await wait_until(lambda: b"o1" in wa.buf)
        task_b = asyncio.create_task(MOD.handle_tts_http_stream(state, wb, {"text": "two"}, True))
        await wait_until(lambda: state.tts.generations.current == 2)
        model.gate.set()
        await asyncio.wait_for(task_a, 5)
        await asyncio.wait_for(task_b, 5)
        self.assertEqual(http_body(wa.buf), b"2\r\no1\r\n")
        self.assertNotIn(MOD.CHUNKED_TERMINATOR, bytes(wa.buf))
        self.assertTrue(wa.closed, "a preempted stream must be closed, not cleanly terminated")
        self.assertEqual(http_body(wb.buf), b"2\r\nt1\r\n2\r\nt2\r\n0\r\n\r\n")
        self.assertFalse(wb.closed)

    async def test_preemption_after_last_pcm_has_no_final_chunk(self):
        model = self.model({"one": [b"o1"], "two": [b"t1"]}, gate_after_last={"one"})
        state = make_state(model)
        wa, wb = FakeWriter(), FakeWriter()
        task_a = asyncio.create_task(MOD.handle_tts_http_stream(state, wa, {"text": "one"}, True))
        await wait_until(lambda: b"o1" in wa.buf)
        task_b = asyncio.create_task(MOD.handle_tts_http_stream(state, wb, {"text": "two"}, True))
        await wait_until(lambda: state.tts.generations.current == 2)
        model.gate.set()
        await asyncio.wait_for(task_a, 5)
        await asyncio.wait_for(task_b, 5)
        self.assertEqual(http_body(wa.buf), b"2\r\no1\r\n")
        self.assertNotIn(MOD.CHUNKED_TERMINATOR, bytes(wa.buf))
        self.assertTrue(wa.closed, "preemption after the final PCM chunk must still abort without 0-chunk")
        self.assertEqual(http_body(wb.buf), b"2\r\nt1\r\n0\r\n\r\n")
        self.assertFalse(wb.closed)

    async def test_background_is_not_preempted_by_foreground(self):
        model = self.model({"bg": [b"b1", b"b2"], "fg": [b"f1"]}, gated={"bg"})
        state = make_state(model)
        wbg, wfg = FakeWriter(), FakeWriter()
        task_bg = asyncio.create_task(MOD.handle_tts_http_stream(state, wbg, {"text": "bg", "background": True}, True))
        await wait_until(lambda: b"b1" in wbg.buf)
        self.assertEqual(state.tts.generations.current, 0, "background must not take a foreground generation")
        task_fg = asyncio.create_task(MOD.handle_tts_http_stream(state, wfg, {"text": "fg"}, True))
        await wait_until(lambda: state.tts.generations.current == 1)
        model.gate.set()
        await asyncio.wait_for(task_bg, 5)
        await asyncio.wait_for(task_fg, 5)
        self.assertEqual(http_body(wbg.buf), b"2\r\nb1\r\n2\r\nb2\r\n0\r\n\r\n")
        self.assertFalse(wbg.closed)
        self.assertEqual(http_body(wfg.buf), b"2\r\nf1\r\n0\r\n\r\n")

    async def test_producer_failure_has_no_final_chunk(self):
        state = make_state(self.model({"boom": [b"a1", b"a2"]}, fail_after={"boom": 1}))
        w = FakeWriter()
        with mock.patch("builtins.print"):
            await MOD.handle_tts_http_stream(state, w, {"text": "boom"}, True)
        self.assertEqual(http_body(w.buf), b"2\r\na1\r\n")
        self.assertTrue(w.closed)

    async def test_bad_requests_answer_json_without_streaming(self):
        state = make_state(self.model({}))
        w = FakeWriter()
        await MOD.handle_tts_http_stream(state, w, {"text": "hi", "voice": 7}, True)
        self.assertIn(b"400 Bad Request", bytes(w.buf))
        self.assertEqual(json.loads(http_body(w.buf)), {"error": "invalid voice"})
        state.tts.loaded = False
        w2 = FakeWriter()
        await MOD.handle_tts_http_stream(state, w2, {"text": "hi"}, False)
        self.assertIn(b"503 Service Unavailable", bytes(w2.buf))
        self.assertIn(b"Connection: close", bytes(w2.buf))

    async def test_chunk_helpers(self):
        self.assertEqual(MOD.encode_chunk(b"x" * 17), b"11\r\n" + b"x" * 17 + b"\r\n")
        self.assertEqual(MOD.CHUNKED_TERMINATOR, b"0\r\n\r\n")
        w = FakeWriter()
        await MOD.finish_chunked(w, False)
        self.assertEqual(bytes(w.buf), b"")
        self.assertTrue(w.closed)


class VoiceRefTests(_ProducerTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.voices = root / "voices"
        self.voices.mkdir()
        (self.voices / "alex.wav").write_bytes(b"RIFF")
        (self.voices / "alex.txt").write_text(" 안녕하세요 \n", encoding="utf-8")
        (self.voices / "notxt.flac").write_bytes(b"fLaC")
        (root / "secret.wav").write_bytes(b"RIFF")
        self.default_ref = root / "default.wav"
        self.default_ref.write_bytes(b"RIFF")
        self.patches = [
            mock.patch.object(MOD, "TTS_VOICES_DIR", str(self.voices)),
            mock.patch.object(MOD, "TTS_REF_AUDIO", str(self.default_ref)),
            mock.patch.object(MOD, "TTS_REF_TEXT", "기본 목소리"),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self) -> None:
        for p in self.patches:
            p.stop()
        self.tmp.cleanup()

    def engine(self):
        return FakeTTSEngine(self.model({}))

    def test_named_voice_with_transcript(self):
        audio, text = self.engine().resolve_voice_ref("alex")
        self.assertEqual(audio, os.path.realpath(self.voices / "alex.wav"))
        self.assertEqual(text, "안녕하세요")

    def test_named_voice_without_transcript(self):
        audio, text = self.engine().resolve_voice_ref("notxt")
        self.assertEqual(audio, os.path.realpath(self.voices / "notxt.flac"))
        self.assertIsNone(text)

    def test_unknown_default_and_unsafe_names_fall_back_to_default_ref(self):
        expected = (str(self.default_ref), "기본 목소리")
        for name in (None, "", "default", "nobody", "../secret", "a/b", "x" * 41):
            self.assertEqual(self.engine().resolve_voice_ref(name), expected, name)

    def test_no_default_ref_means_model_voice(self):
        with mock.patch.object(MOD, "TTS_REF_AUDIO", None):
            self.assertEqual(self.engine().resolve_voice_ref("nobody"), (None, None))
            self.assertNotIn("ref_audio", self.engine().generate_kwargs("nobody"))

    async def test_http_voice_reaches_model_kwargs(self):
        model = self.model({"hi": [b"pp"]})
        state = make_state(model)
        await MOD.handle_tts_http_stream(state, FakeWriter(), {"text": "hi", "voice": "alex", "emotion": "calm"}, True)
        await MOD.handle_tts_http_stream(state, FakeWriter(), {"text": "hi"}, True)
        (spoken1, kw1), (spoken2, kw2) = model.calls
        self.assertEqual(spoken1, "[calm] hi")
        self.assertEqual(kw1["ref_audio"], os.path.realpath(self.voices / "alex.wav"))
        self.assertEqual(kw1["ref_text"], "안녕하세요")
        self.assertTrue(kw1["stream"])
        self.assertEqual(spoken2, "hi")
        self.assertEqual(kw2["ref_audio"], str(self.default_ref))
        self.assertEqual(kw2["ref_text"], "기본 목소리")


class WebSocketTests(_ProducerTestCase):
    async def run_ws(self, state, frames):
        reader = asyncio.StreamReader()
        for f in frames:
            reader.feed_data(f)
        reader.feed_eof()
        w = FakeWriter()
        await asyncio.wait_for(MOD.handle_websocket(state, reader, w, "dGhlIHNhbXBsZSBub25jZQ=="), 5)
        return w

    async def test_handshake_accept_key(self):
        w = await self.run_ws(make_state(self.model({})), [])
        self.assertIn(b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n", bytes(w.buf))

    async def test_cancel_reply_echoes_request_id(self):
        w = await self.run_ws(make_state(self.model({})), [masked_text_frame({"type": "cancel", "id": "req-42"})])
        texts = [json.loads(p) for op, p in server_frames(w.buf) if op == 0x1]
        self.assertEqual(texts, [{"type": "cancelled", "id": "req-42"}])

    async def test_cancel_stops_inflight_tts_and_replies_with_cancel_id(self):
        model = self.model({"long": [b"l1", b"l2", b"l3"]}, gated={"long"})
        state = make_state(model)
        reader = asyncio.StreamReader()
        w = FakeWriter()
        ws = asyncio.create_task(MOD.handle_websocket(state, reader, w, "k"))
        reader.feed_data(masked_text_frame({"type": "tts", "id": "t-1", "text": "long"}))
        await wait_until(lambda: any(op == 0x2 for op, _ in server_frames(w.buf)))
        reader.feed_data(masked_text_frame({"type": "cancel", "id": "c-9"}))
        await wait_until(lambda: any(op == 0x1 for op, _ in server_frames(w.buf)))
        reader.feed_eof()
        await asyncio.wait_for(ws, 5)
        frames = server_frames(w.buf)
        texts = [json.loads(p) for op, p in frames if op == 0x1]
        self.assertEqual(texts, [{"type": "cancelled", "id": "c-9"}], "a cancelled tts must not report done")
        self.assertEqual([p for op, p in frames if op == 0x2], [b"l1"])
        self.assertEqual(state.tts.generations.current, 1)

    async def test_tts_done_carries_request_id(self):
        model = self.model({"ok": [b"a", b"bc"]})
        state = make_state(model)
        reader = asyncio.StreamReader()
        w = FakeWriter()
        ws = asyncio.create_task(MOD.handle_websocket(state, reader, w, "k"))
        reader.feed_data(masked_text_frame({"type": "tts", "id": "t-7", "text": "ok"}))
        await wait_until(lambda: any(op == 0x1 for op, _ in server_frames(w.buf)))
        reader.feed_eof()
        await asyncio.wait_for(ws, 5)
        frames = server_frames(w.buf)
        done = [json.loads(p) for op, p in frames if op == 0x1]
        self.assertEqual(len(done), 1)
        self.assertEqual((done[0]["type"], done[0]["id"], done[0]["bytes"]), ("done", "t-7", 3))

    async def test_empty_tts_text_is_done_with_zero_bytes(self):
        w = await self.run_ws(make_state(self.model({})), [masked_text_frame({"type": "tts", "id": "e", "text": " "})])
        texts = [json.loads(p) for op, p in server_frames(w.buf) if op == 0x1]
        self.assertEqual(texts, [{"type": "done", "id": "e", "bytes": 0}])


class FailingHTTP:
    async def post(self, *a, **k):
        raise RuntimeError("llm down")


class SurrogateHTTP:
    """Fake upstream LLM response whose content includes a lone UTF-16 surrogate that fails UTF-8 JSON encoding."""

    class _Resp:
        def raise_for_status(self) -> None:
            return None

        def json(self):
            return {"choices": [{"message": {"content": "\ud800"}}]}

    async def post(self, *a, **k):
        return self._Resp()


async def http_roundtrip(state, raw: bytes) -> bytes:
    reader = asyncio.StreamReader()
    reader.feed_data(raw)
    reader.feed_eof()
    w = FakeWriter()
    await asyncio.wait_for(MOD.handle_client(state, reader, w), 5)
    return bytes(w.buf)


def post(path: str, body: bytes, extra: str = "") -> bytes:
    return (
        f"POST {path} HTTP/1.1\r\nContent-Length: {len(body)}\r\nConnection: close\r\n{extra}\r\n"
    ).encode() + body


class DispatchTests(_AsyncTestCase):
    async def test_invalid_json_is_400(self):
        out = await http_roundtrip(make_state(), post("/v1/route", b"[1]"))
        self.assertIn(b"400 Bad Request", out)
        self.assertEqual(json.loads(http_body(out)), {"error": "invalid json"})

    async def test_frontdesk_upstream_failure_is_502(self):
        body = json.dumps({"system": "s", "prompt": "p"}).encode()
        out = await http_roundtrip(make_state(http=FailingHTTP()), post("/v1/frontdesk", body))
        self.assertIn(b"502 Bad Gateway", out)
        self.assertIn("llm down", json.loads(http_body(out))["error"])

    async def test_frontdesk_and_synthesize_response_encoding_failure_are_502(self):
        frontdesk_body = json.dumps({"system": "s", "prompt": "p"}).encode()
        out_fd = await http_roundtrip(make_state(http=SurrogateHTTP()), post("/v1/frontdesk", frontdesk_body))
        self.assertIn(b"502 Bad Gateway", out_fd)
        self.assertIn("UnicodeEncodeError", json.loads(http_body(out_fd))["error"])

        synth_body = json.dumps({"prompt": "p", "answers": ["a1"]}).encode()
        out_sy = await http_roundtrip(make_state(http=SurrogateHTTP()), post("/v1/synthesize", synth_body))
        self.assertIn(b"502 Bad Gateway", out_sy)
        self.assertIn("UnicodeEncodeError", json.loads(http_body(out_sy))["error"])

    async def test_route_fast_path_and_ambient_query_sync_handler(self):
        out = await http_roundtrip(make_state(), post("/v1/route", json.dumps({"prompt": "안녕"}).encode()))
        self.assertEqual(json.loads(http_body(out))["source"], "fast")
        out = await http_roundtrip(make_state(), post("/v1/ambient/query", json.dumps({"prompt": "ci 어때"}).encode()))
        self.assertFalse(json.loads(http_body(out))["hit"])

    async def test_unknown_path_is_404(self):
        out = await http_roundtrip(make_state(), b"GET /nope HTTP/1.1\r\nConnection: close\r\n\r\n")
        self.assertIn(b"404 Not Found", out)

    def test_json_routes_cover_every_handler_and_tts(self):
        self.assertEqual(MOD.JSON_ROUTES, set(MOD.JSON_HANDLERS) | {"/v1/tts/stream"})
        self.assertTrue(MOD.JSON_HANDLERS["/v1/frontdesk"].bad_gateway_on_error)
        self.assertTrue(MOD.JSON_HANDLERS["/v1/synthesize"].bad_gateway_on_error)
        self.assertFalse(MOD.JSON_HANDLERS["/v1/route"].bad_gateway_on_error)


class MeetingCopilotContractTests(_AsyncTestCase):
    """Cortexd-side checks for the #1025/#1029 meeting copilot contract (Swift silence-by-default and 1-tap draft
    approval behavior are verified directly by `darvis-selftest --meeting-copilot`)."""

    async def test_stt_not_loaded_is_503_so_the_mac_falls_back(self):
        pcm = b"\x00\x00" * 160
        out = await http_roundtrip(
            make_state(), post("/v1/stt", pcm, "Content-Type: audio/pcm\r\nX-Sample-Rate: 16000\r\n")
        )
        self.assertIn(b"503 Service Unavailable", out)
        self.assertEqual(json.loads(http_body(out))["text"], "")

    def test_meeting_chatter_is_not_an_ambient_status_ask(self):
        for line in ("다음 분기 런칭 일정 얘기해보죠", "그 카드 하나 만들어놔", "follow-up 메일 초안 써놔"):
            self.assertFalse(MOD.is_ambient_query(line), line)


if __name__ == "__main__":
    unittest.main()
