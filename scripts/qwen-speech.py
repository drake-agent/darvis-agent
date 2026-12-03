import base64
import contextlib
import io
import json
import os
import signal
import sys
import wave


def stop(*_):
    raise SystemExit(1)


for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGALRM):
    signal.signal(sig, stop)
os.environ["HF_HUB_OFFLINE"] = "1"
wire = sys.stdout


def send(message):
    wire.write(json.dumps(message, separators=(",", ":")) + "\n")
    wire.flush()


signal.alarm(40)
with contextlib.redirect_stdout(sys.stderr):
    import mlx.core as mx
    import numpy as np
    from huggingface_hub import snapshot_download
    from mlx_audio.tts.utils import load_model

    model = load_model(snapshot_download(
        "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16", local_files_only=True))
    mx.eval(model.parameters())

send({"event": "ready"})
reference_key = None
ref = None
while True:
    signal.alarm(600)
    line = sys.stdin.buffer.readline(800_001)
    if not line:
        break
    signal.alarm(35)
    request_id = None
    try:
        if len(line) > 800_000 or not line.endswith(b"\n"):
            raise ValueError("request size")
        request = json.loads(line)
        request_id = request["id"]
        text = request["text"]
        if not isinstance(request_id, str) or len(request_id) > 64:
            raise ValueError("request id")
        if not isinstance(text, str) or not text.strip() or len(text) > 2000:
            raise ValueError("text")
        if request.get("reference") is not None and request["reference"] != reference_key:
            reference = base64.b64decode(request["reference"], validate=True)
            with wave.open(io.BytesIO(reference)) as wav:
                if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, 24000):
                    raise ValueError("reference format")
                reference_pcm = wav.readframes(wav.getnframes())
            ref = mx.array(np.frombuffer(reference_pcm, dtype="<i2").astype(np.float32) / 32768)
            reference_key = request["reference"]
        if ref is None:
            raise ValueError("missing reference")
        frames = 0
        with contextlib.redirect_stdout(sys.stderr):
            mx.random.seed(20260930)
            for result in model.generate(
                text=text, ref_audio=ref,
                ref_text="오늘은 오후부터 비가 와요. 나갈 때 작은 우산 하나 챙기세요. 돌아오는 길에는 바람도 조금 차겠네요.",
                lang_code="Korean", stream=True, streaming_interval=0.32, max_tokens=1500,
            ):
                mx.eval(result.audio)
                samples = np.array(result.audio, dtype=np.float32).reshape(-1)
                frames += len(samples)
                if frames > 24000 * 120 or result.sample_rate != 24000 or not np.isfinite(samples).all():
                    raise ValueError("audio format")
                if len(samples):
                    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
                    send({"id": request_id, "event": "audio", "pcm": base64.b64encode(pcm).decode("ascii")})
        if not frames:
            raise ValueError("empty audio")
        send({"id": request_id, "event": "done"})
    except Exception:
        send({"id": request_id, "event": "error"})
        break
