"""Keeps PaddleOCR-VL loaded so a screen grab (Darvis text grab, ⌘⇧2) reads in a fraction of a second.

Open source only: PaddleOCR-VL-1.5 (Apache-2.0) through mlx-vlm (MIT) on Apple Silicon.
Benchmarked 2026-10-05 on 132 Korean/English screen images: 0.11–0.13 % character errors, ~0.15–0.3 s per
region. Order-independent re-scoring puts Apple Vision at 1.6 % (not the original 2.1 %) and PP-OCRv5
Korean at 1.2–2.0 % (the order-independent scoring is the correction).

Darvis starts this process itself when the text grab shortcut goes down and talks to it over a user-only Unix
socket. A client sends b"DVO1", a 4-byte big-endian length and a PNG; it receives one JSON line:
{"text": ..., "ms": ...} or {"error": ...}. Requests are served one at a time. The process exits after
IDLE_SECONDS without a request, so the ~2 GB model does not stay in memory all day.
"""
import fcntl, json, os, re, socket, struct, sys, tempfile, threading, time

HOME = os.path.expanduser("~")
DIRECTORY = os.environ.get("DARVIS_OCR_HOME") or os.path.join(HOME, "Library/Application Support/Darvis/ocr")
SOCKET = os.path.join(DIRECTORY, "ocr.sock")
MODEL_REPO = os.environ.get("DARVIS_OCR_MODEL", "mlx-community/PaddleOCR-VL-1.5-bf16")
LIMIT = 24 * 1024 * 1024
IDLE_SECONDS = int(os.environ.get("DARVIS_OCR_IDLE", "900"))

os.makedirs(DIRECTORY, mode=0o700, exist_ok=True)
LOCK = open(os.path.join(DIRECTORY, "ocr.lock"), "a")
try:
    fcntl.flock(LOCK, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    print("another OCR server is running", file=sys.stderr, flush=True)
    sys.exit(0)

os.environ.setdefault("HF_HOME", os.path.join(DIRECTORY, "hf"))
os.environ["HF_HUB_OFFLINE"] = "1"
import warnings
warnings.filterwarnings("ignore")
from mlx_vlm import load, generate
from mlx_vlm.prompt_utils import apply_chat_template

MODEL, PROCESSOR = load(MODEL_REPO)
PROMPT = apply_chat_template(PROCESSOR, MODEL.config, "OCR:", num_images=1)
last_used = time.monotonic()


def max_tokens(path):
    from PIL import Image
    with Image.open(path) as image:
        pixels = image.width * image.height
    return int(min(4096, max(256, pixels / 600)))


def without_loops(text):
    match = re.search(r"(.{6,80}?)(?:\s*\1){4,}", text, flags=re.S)
    return text[:match.start()] + match.group(1) if match else text


def read(path):
    started = time.monotonic()
    result = generate(MODEL, PROCESSOR, PROMPT, [path], max_tokens=max_tokens(path), temperature=0.0, verbose=False)
    text = result.text if hasattr(result, "text") else str(result)
    return {"text": without_loops(text).strip(), "ms": int((time.monotonic() - started) * 1000)}


def receive(connection, count):
    data = bytearray()
    while len(data) < count:
        chunk = connection.recv(min(1 << 20, count - len(data)))
        if not chunk:
            raise ConnectionError("closed")
        data.extend(chunk)
    return bytes(data)


def serve(connection):
    connection.settimeout(10)
    header = receive(connection, 8)
    if header[:4] != b"DVO1":
        raise ValueError("protocol")
    size = struct.unpack(">I", header[4:])[0]
    if not 0 < size <= LIMIT:
        raise ValueError("size")
    png = receive(connection, size)
    connection.settimeout(None)
    with tempfile.TemporaryDirectory(prefix="darvis-ocr-") as directory:
        path = os.path.join(directory, "region.png")
        with open(path, "wb") as stream:
            stream.write(png)
        return read(path)


def idle_watch(server, bound):
    while True:
        time.sleep(15)
        if time.monotonic() - last_used > IDLE_SECONDS:
            try:
                if (os.stat(SOCKET).st_dev, os.stat(SOCKET).st_ino) == bound:
                    os.remove(SOCKET)
            except OSError:
                pass
            os._exit(0)


def main():
    global last_used
    os.makedirs(DIRECTORY, mode=0o700, exist_ok=True)
    os.chmod(DIRECTORY, 0o700)
    from PIL import Image, ImageDraw
    with tempfile.TemporaryDirectory(prefix="darvis-ocr-") as directory:
        path = os.path.join(directory, "warmup.png")
        image = Image.new("RGB", (160, 40), "white")
        ImageDraw.Draw(image).text((8, 12), "Darvis 123", fill="black")
        image.save(path)
        read(path)
    if os.path.exists(SOCKET):
        os.remove(SOCKET)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(SOCKET)
    os.chmod(SOCKET, 0o600)
    bound = (os.stat(SOCKET).st_dev, os.stat(SOCKET).st_ino)
    server.listen(4)
    last_used = time.monotonic()
    threading.Thread(target=idle_watch, args=(server, bound), daemon=True).start()
    print("DARVIS_OCR_READY", flush=True)
    while True:
        connection, _ = server.accept()
        with connection:
            try:
                reply = serve(connection)
            except Exception as error:
                reply = {"error": type(error).__name__}
            last_used = time.monotonic()
            try:
                connection.sendall((json.dumps(reply, ensure_ascii=False) + "\n").encode("utf-8"))
            except OSError:
                pass


if __name__ == "__main__":
    main()
