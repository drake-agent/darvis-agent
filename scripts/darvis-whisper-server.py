"""Keeps Whisper loaded on Studio so each Darvis voice request skips the model load.

Clients connect to a user-only Unix socket and send the recorded audio after an 8-byte big-endian
length; newer clients first send b"DVW2", a 4-byte big-endian length and a JSON header
{"languages": ["ko", "en"]}, with "words": true for word timings. They receive one JSON line: {"text": ...}
(plus "words": [[word, start, end], ...] when asked) or {"error": ...}.
Requests are served one at a time; MLX inference is not shared across threads.
"""
import json, os, socket, struct, sys, tempfile

HOME = os.path.expanduser("~")
DIRECTORY = os.path.join(HOME, "Library/Application Support/Darvis/whisper")
SOCKET = os.path.join(DIRECTORY, "whisper.sock")
MODEL_REPO = "mlx-community/whisper-large-v3-mlx"
LIMIT = 64 * 1024 * 1024

os.environ["HF_HUB_OFFLINE"] = "1"
import mlx.core as mx
import mlx_whisper
from mlx_whisper.audio import N_FRAMES, N_SAMPLES, log_mel_spectrogram, pad_or_trim
from mlx_whisper.tokenizer import LANGUAGES
from mlx_whisper.transcribe import ModelHolder
from huggingface_hub import snapshot_download

MODEL = snapshot_download(MODEL_REPO, local_files_only=True)


DEFAULT_LANGUAGES = ["ko", "en"]


def choose(path, languages):
    if len(languages) == 1:
        return languages[0]
    model = ModelHolder.get_model(MODEL, mx.float16)
    mel = log_mel_spectrogram(path, n_mels=model.dims.n_mels, padding=N_SAMPLES)
    _, probs = model.detect_language(pad_or_trim(mel, N_FRAMES, axis=-2).astype(mx.float16))
    probs = probs[0] if isinstance(probs, list) else probs
    return max(languages, key=lambda code: probs.get(code, 0))


def reply_for(path, languages=DEFAULT_LANGUAGES, words=False):
    extra = {"word_timestamps": True} if words else {}
    result = mlx_whisper.transcribe(path, path_or_hf_repo=MODEL, language=choose(path, languages), task="transcribe",
        temperature=0, condition_on_previous_text=False, verbose=None, hallucination_silence_threshold=2, **extra)
    kept = [segment for segment in result.get("segments", []) if segment.get("no_speech_prob", 0) < 0.6]
    reply = {"text": "".join(segment["text"] for segment in kept).strip()}
    if words:
        reply["words"] = [[word["word"].strip(), float(word["start"]), float(word["end"])]
            for segment in kept for word in segment.get("words", []) if word.get("word", "").strip()]
    return reply


def transcribe(path, languages=DEFAULT_LANGUAGES):
    return reply_for(path, languages)["text"]


def languages_from(header):
    chosen = header.get("languages") if isinstance(header, dict) else None
    if not isinstance(chosen, list) or not 0 < len(chosen) <= 10:
        return DEFAULT_LANGUAGES
    known = [code for code in chosen if isinstance(code, str) and code in LANGUAGES]
    return known or DEFAULT_LANGUAGES


def receive(connection, count):
    data = bytearray()
    while len(data) < count:
        chunk = connection.recv(min(1 << 20, count - len(data)))
        if not chunk:
            raise ConnectionError("closed")
        data.extend(chunk)
    return bytes(data)


def serve(connection):
    connection.settimeout(20)
    first = receive(connection, 8)
    languages = DEFAULT_LANGUAGES
    words = False
    if first[:4] == b"DVW2":
        length = struct.unpack(">I", first[4:])[0]
        if not 0 < length <= 1024:
            raise ValueError("header")
        header = json.loads(receive(connection, length))
        languages = languages_from(header)
        words = isinstance(header, dict) and header.get("words") is True
        first = receive(connection, 8)
    size = struct.unpack(">Q", first)[0]
    if not 0 < size <= LIMIT:
        raise ValueError("size")
    audio = receive(connection, size)
    connection.settimeout(None)
    with tempfile.TemporaryDirectory(prefix="darvis-whisper-") as directory:
        path = os.path.join(directory, "input.caf")
        with open(path, "wb") as stream:
            stream.write(audio)
        return reply_for(path, languages, words)


def main():
    os.makedirs(DIRECTORY, mode=0o700, exist_ok=True)
    os.chmod(DIRECTORY, 0o700)
    warmup = os.path.join(DIRECTORY, "warmup.wav")
    with open(warmup, "wb") as stream:
        rate, samples = 16000, 16000
        stream.write(b"RIFF" + struct.pack("<I", 36 + samples * 2) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
                     + b"data" + struct.pack("<I", samples * 2) + b"\0" * samples * 2)
    transcribe(warmup)
    os.remove(warmup)
    if os.path.exists(SOCKET):
        os.remove(SOCKET)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(SOCKET)
    os.chmod(SOCKET, 0o600)
    server.listen(4)
    print("DARVIS_WHISPER_READY", flush=True)
    while True:
        connection, _ = server.accept()
        with connection:
            try:
                reply = serve(connection)
            except Exception as error:
                reply = {"error": type(error).__name__}
            try:
                connection.sendall((json.dumps(reply, ensure_ascii=False) + "\n").encode("utf-8"))
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
