#!/usr/bin/env python3
"""
darvis-cortexd: Persistent zero-SSH local reflex + auto-model router + streaming TTS + streaming STT + ambient pre-cognition daemon.

Designed to stay resident in Apple Silicon unified memory (Mac mini M5 Ultra 256 GB):
  - GET  /v1/health        -> server status, loaded models (LLM, TTS, STT, ambient), RSS
  - POST /v1/route         -> ~280 ms (or 0 ms fast-path) auto-model router (local | neon | opus | fable | sol | astra | council)
  - POST /v1/frontdesk     -> fused CallFrontDesk + Addressee judge (strict JSON, replaces 1.5 s Codex call)
  - POST /v1/synthesize    -> merges parallel council frontier answers into one seamless Jarvis voice reply
  - POST /v1/prefill       -> speculative partial-transcript KV prefill while the user is still speaking (Phase 2)
  - POST /v1/stt           -> zero-SSH raw 16 kHz PCM16 transcription via resident Qwen3-ASR-0.6B (~30-130 ms) (Phase 2)
  - POST /v1/tts/stream    -> chunked raw 24 kHz mono Int16 PCM stream from Fish-Audio Drama-3 (~98 ms TTFA on host)
  - POST /v1/ambient/push  -> ingests live Mac/Dasks/CI events and pre-computes 1-sentence Korean briefs in RAM (Phase 4)
  - POST /v1/ambient/query -> 0 ms RAM lookup of fresh pre-computed ambient briefs on urgency/status asks (Phase 4)
  - WS   /v1/ws            -> persistent RFC 6455 WebSocket for zero-handshake clause->PCM streaming & routing
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import io
import json
import os
import re
import resource
import signal
import struct
import threading
import time
import traceback
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable, Optional

import httpx
import numpy as np
import soundfile as sf
from scipy.signal import resample_poly


HOST = os.environ.get("CORTEX_HOST", "0.0.0.0")
PORT = int(os.environ.get("CORTEX_PORT", "18090"))
LLM_BASE = os.environ.get("CORTEX_LLM_URL", "http://127.0.0.1:18080/v1").rstrip("/")
LLM_MODEL = os.environ.get("CORTEX_LLM_MODEL", "qwen4-35b-a3b-q8")
ROUTER_LLM_BASE = os.environ.get("CORTEX_ROUTER_URL", LLM_BASE).rstrip("/")
ROUTER_LLM_MODEL = os.environ.get("CORTEX_ROUTER_MODEL", LLM_MODEL)
TTS_MODEL = os.environ.get("CORTEX_TTS_MODEL", "mlx-community/fish-audio-drama-3-4bit")
TTS_ENABLED = os.environ.get("CORTEX_TTS_ENABLED", "1") != "0"
TTS_REF_AUDIO = os.environ.get("CORTEX_TTS_REF_AUDIO", "").strip() or None
TTS_REF_TEXT = os.environ.get("CORTEX_TTS_REF_TEXT", "").strip() or None
TTS_VOICES_DIR = os.environ.get("CORTEX_TTS_VOICES_DIR", os.path.expanduser("~/.darvis/voices")).strip()
TTS_FIRST_CHUNK_FRAMES = int(os.environ.get("CORTEX_TTS_FIRST_CHUNK_FRAMES", "4"))
TTS_STREAMING_INTERVAL = float(os.environ.get("CORTEX_TTS_STREAMING_INTERVAL", "0.35"))
STT_MODEL = os.environ.get("CORTEX_STT_MODEL", "Qwen/Qwen3-ASR-0.6B")
STT_ENABLED = os.environ.get("CORTEX_STT_ENABLED", "1") != "0"
AMBIENT_TTL_S = float(os.environ.get("CORTEX_AMBIENT_TTL_S", "180"))
OUT_SR = 24_000
STT_SR = 16_000

VALID_MODELS = {"local", "neon", "opus", "fable", "sol", "astra"}
VALID_TIERS = {"local", "frontier", "council"}
VALID_EFFORTS = {"low", "medium", "high", "max"}

EMOTION_TAGS = {
    "excited": "[excited] ",
    "happy": "[excited] ",
    "worried": "[worried] ",
    "calm": "[calm] ",
}

ROUTER_SYSTEM_PROMPT = """Darvis 모델 라우터. 정확히 한 줄로만 답해: MODEL[+MODEL2]|EFFORT|SAY
MODEL:
- local: 일상대화, 인사, 날씨, 시간, 간단한 질문/요약/번역, 앱 실행, 볼륨
- sol: 화면 보기/조작, 클릭/입력, 브라우저 제어
- opus: 코딩, 버그 수정, 리팩토링, 구현, 디버깅
- neon: 대규모 코드베이스 전체 분석, 다중 파일 종합, UI/디자인 평가
- fable: 기획, 제품 감각, 글쓰기, 카피, 스토리, 창의 아이디어
- astra: 수학/알고리즘, 보안/코드 검증, 깐깐한 리뷰
병렬 필요시 MODEL+MODEL2 (예: opus+astra, opus+neon).
EFFORT: low, medium, high, max 중 하나.
SAY: local이면 비워두고, 나머지는 사용자가 방금 말한 구체적 요청을 12단어 이내의 자연스러운 한 문장으로 되풀이·요약하며 지금 처리 중임을 알려줘(사용자 언어에 맞춰 한국어 또는 영어, 모델명 금지, 마침표로 끝내기, '잠깐만요' 같은 빈 말 금지).
예시:
local|low|
sol|medium|지금 열린 화면에서 오류 부분 바로 확인해볼게요.
opus+astra|high|음성 지연 원인 파악하고 수정 방향 같이 검증해볼게요.
opus|medium|Plaud 원본 음성에서 목소리 재구성 가능한지 확인해볼게요.
neon|high|전체 코드 구조랑 UI 흐름 한 번에 훑어볼게요.
fable|medium|런칭 카피 방향 몇 가지 바로 잡아볼게요."""

SYNTH_SYSTEM_PROMPT = """너는 Darvis(자비스)의 통합 목소리야. 뒤에서 여러 전문 일꾼이 분석한 결과를 받아 Alex에게 한 사람의 자연스러운 한국어로 핵심만 정리해서 전해줘.
규칙:
1. 모델 이름이나 "일꾼 A/B가 말했다" 같은 내부 표현을 쓰지 마.
2. 서로 동의하는 핵심 결론을 먼저 말하고, 주의점이나 반론이 있으면 짧게 덧붙여.
3. 음성 모드면 2~4문장 이내로 구어체로 간결하게 말해."""

AMBIENT_SYSTEM_PROMPT = """너는 Darvis의 백그라운드 브리핑 작성기야. 들어온 시스템/빌드/작업 이벤트를 Alex에게 들려줄 아주 자연스럽고 간결한 한국어 한 문장(25단어 이내)으로 요약해.
핵심 원인이나 지금 필요한 결정만 담아. 인사말이나 마크다운 없이 평문 한 문장만 출력해."""

EXPLICIT_MODEL_PATTERNS: list[tuple[re.Pattern[str], str, str]] = [
    (re.compile(r"(?:^|\s)(?:네온|neon)(?:으로|로|한테|에게|\s*:)", re.I), "neon", "직접 지정: Neon"),
    (re.compile(r"(?:^|\s)(?:오퍼스|opus|클로드|claude)(?:으로|로|한테|에게|\s*:)", re.I), "opus", "직접 지정: Opus"),
    (re.compile(r"(?:^|\s)(?:페이블|fable)(?:으로|로|한테|에게|\s*:)", re.I), "fable", "직접 지정: Fable"),
    (re.compile(r"(?:^|\s)(?:솔|sol)(?:으로|로|한테|에게|\s*:)", re.I), "sol", "직접 지정: Sol"),
    (re.compile(r"(?:^|\s)(?:아스트라|astra)(?:으로|로|한테|에게|\s*:)", re.I), "astra", "직접 지정: Astra"),
    (re.compile(r"(?:^|\s)(?:로컬|local|큐웬|qwen)(?:으로|로|한테|에게|\s*:)", re.I), "local", "직접 지정: Local"),
]

TRIVIAL_LOCAL_RE = re.compile(
    r"^\s*(?:안녕|하이|헬로|hello|hi|hey|야|다비스|자비스|darvis|jarvis|고마워|감사|응|어|네|알겠어|오케이|ok|okay|잠깐|멈춰|스톱|stop|몇\s*시|오늘\s*며칠|볼륨|소리|음악|재생|일시정지)[\s!?.~]*$",
    re.I,
)

SCREEN_CUE_RE = re.compile(
    r"(?:화면\s*(?:봐|보고|클릭|눌러|조작|캡처)|여기\s*(?:클릭|눌러|봐)|이거\s*뭐야|지금\s*보고\s*있는|브라우저에서\s*(?:열고|클릭|눌러))",
    re.I,
)

AMBIENT_QUERY_TOPICS: list[tuple[re.Pattern[str], list[str]]] = [
    (re.compile(r"(?:왜\s*깨졌|빌드\s*(?:어때|실패|왜)|ci\s*(?:어때|왜|실패)|테스트\s*(?:어때|왜|깨졌)|what\s+broke|build\s+(?:status|fail)|ci\s+(?:status|fail))", re.I), ["ci", "build"]),
    (re.compile(r"(?:급한\s*거|결재|승인\s*(?:대기|있어|할)|뭐\s*(?:밀렸|기다리|해야)|any\s+urgent|pending\s+approval)", re.I), ["urgent", "dasks", "ci", "build"]),
    (re.compile(r"(?:지금\s*(?:상태|진행|상황)|무슨\s*일\s*(?:있어|돌아가)|what(?:'s| is)\s+(?:going on|running|happening))", re.I), ["urgent", "tasks", "dasks", "ci", "build"]),
]


def is_ambient_query(prompt: str) -> bool:
    text = prompt.strip()
    if not text:
        return False
    return any(pat.search(text) for pat, _ in AMBIENT_QUERY_TOPICS)


def _summarize_topic_echo(prompt: str, fallback: str, strip_pattern: Optional[re.Pattern[str]] = None) -> str:
    """Produces a crisp Alexman-style 1-sentence echo naming the specific request subject."""
    cleaned = prompt.strip()
    if strip_pattern is not None:
        cleaned = strip_pattern.sub("", cleaned, count=1).strip(" ,:·-")
    cleaned = re.sub(r"\s+", " ", cleaned)
    cleaned = re.sub(r"(?:해\s*줘|해줘|해주세요|해\s*주세요|봐\s*줘|봐줘|알려\s*줘|알려줘|맡겨\s*줘|맡겨줘|진행시켜\s*줘|진행해\s*줘)[.!?~]*$", "", cleaned).strip()
    if not cleaned or len(cleaned) < 2:
        return fallback
    words = cleaned.split(" ")
    if len(words) > 6:
        cleaned = " ".join(words[:6])
    if len(cleaned) > 28:
        cleaned = cleaned[:28].rstrip()
    return f"{cleaned}, {fallback}"


def _terminate_sentence(text: str) -> str:
    cleaned = text.strip()
    if not cleaned:
        return ""
    if cleaned[-1] in ".!?。！？":
        return cleaned
    return cleaned + "."

MODEL_REASONS = {
    "local": "빠른 로컬 즉답",
    "sol": "화면/조작 특화",
    "opus": "깊은 코딩·디버깅",
    "neon": "전체 분석·UI 종합",
    "fable": "기획·창의·글쓰기",
    "astra": "엄밀 검증·리뷰",
}


def rss_gb() -> float:
    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e9, 2)


def fast_route(prompt: str, has_images: bool = False) -> Optional[dict[str, Any]]:
    text = prompt.strip()
    if not text:
        return {
            "tier": "local",
            "model": "local",
            "parallel": [],
            "effort": "low",
            "reason": "빈 입력",
            "reflex_say": "",
            "source": "fast",
        }
    for pat, model, reason in EXPLICIT_MODEL_PATTERNS:
        if pat.search(text):
            tier = "local" if model == "local" else "frontier"
            return {
                "tier": tier,
                "model": model,
                "parallel": [],
                "effort": "low" if tier == "local" else "high",
                "reason": reason,
                "reflex_say": "" if tier == "local" else _summarize_topic_echo(text, "바로 진행할게요.", pat),
                "source": "fast",
            }
    if has_images or SCREEN_CUE_RE.search(text):
        return {
            "tier": "frontier",
            "model": "sol",
            "parallel": [],
            "effort": "medium",
            "reason": "화면 작업",
            "reflex_say": _summarize_topic_echo(text, "화면 바로 보고 있어요."),
            "source": "fast",
        }
    if TRIVIAL_LOCAL_RE.match(text):
        return {
            "tier": "local",
            "model": "local",
            "parallel": [],
            "effort": "low",
            "reason": "즉답 요청",
            "reflex_say": "",
            "source": "fast",
        }
    return None


def parse_json_object(raw: str) -> Optional[dict[str, Any]]:
    text = raw.strip()
    if not text:
        return None
    if text.startswith("```"):
        text = re.sub(r"^```[a-zA-Z]*\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    start = text.find("{")
    end = text.rfind("}")
    if start < 0 or end <= start:
        return None
    try:
        obj = json.loads(text[start : end + 1])
        return obj if isinstance(obj, dict) else None
    except Exception:
        return None


def parse_compact_route(raw: str) -> Optional[dict[str, Any]]:
    text = raw.strip().splitlines()[0].strip() if raw.strip() else ""
    if not text:
        return None
    if text.startswith("{"):
        return parse_json_object(raw)
    parts = text.split("|", 2)
    models_raw = re.split(r"[+,/\s]+", parts[0].strip().lower())
    models = [m for m in models_raw if m in VALID_MODELS]
    if not models:
        return None
    primary = models[0]
    parallel = [m for m in models[1:] if m != "local" and m != primary]
    if primary == "local" and parallel:
        primary = parallel.pop(0)
    tier = "local" if primary == "local" else ("council" if parallel else "frontier")
    effort = parts[1].strip().lower() if len(parts) > 1 else ("low" if tier == "local" else "medium")
    if effort not in VALID_EFFORTS:
        effort = "low" if tier == "local" else "medium"
    say = "" if tier == "local" else (parts[2].strip() if len(parts) > 2 else "")
    reason = MODEL_REASONS.get(primary, "자동 선택")
    if parallel:
        reason = f"{primary.capitalize()}+{parallel[0].capitalize()} 병렬"
    return {
        "tier": tier,
        "model": primary,
        "parallel": parallel,
        "effort": effort,
        "reason": reason,
        "reflex_say": say[:120],
    }


def normalize_route(obj: Optional[dict[str, Any]]) -> dict[str, Any]:
    if not obj:
        return {
            "tier": "local",
            "model": "local",
            "parallel": [],
            "effort": "low",
            "reason": "기본 로컬 응답",
            "reflex_say": "",
        }
    raw_parallel = obj.get("parallel") or []
    parallel: list[str] = []
    if isinstance(raw_parallel, list):
        for item in raw_parallel:
            name = str(item).strip().lower()
            if name in VALID_MODELS and name != "local" and name not in parallel:
                parallel.append(name)
    model = str(obj.get("model", "local")).strip().lower()
    if model not in VALID_MODELS:
        model = parallel.pop(0) if parallel else "local"
    parallel = [m for m in parallel if m != model]
    tier = str(obj.get("tier", "local" if model == "local" else "frontier")).strip().lower()
    if tier not in VALID_TIERS:
        tier = "local" if model == "local" else "frontier"
    if model == "local":
        if parallel:
            model = parallel.pop(0)
            tier = "council" if parallel else "frontier"
        else:
            tier = "local"
    if parallel and tier == "frontier":
        tier = "council"
    if tier == "council" and not parallel:
        tier = "frontier"
    effort = str(obj.get("effort", "low" if tier == "local" else "medium")).strip().lower()
    if effort not in VALID_EFFORTS:
        effort = "low" if tier == "local" else "medium"
    reason = str(obj.get("reason", "")).strip()[:80] or MODEL_REASONS.get(model, "자동 선택")
    reflex_say = "" if tier == "local" else _terminate_sentence(str(obj.get("reflex_say", "")).strip()[:120])
    return {
        "tier": tier,
        "model": model,
        "parallel": parallel,
        "effort": effort,
        "reason": reason,
        "reflex_say": reflex_say,
    }


def float_to_pcm16_24k(audio: np.ndarray, src_sr: int) -> bytes:
    if audio.ndim > 1:
        audio = audio.mean(axis=1)
    audio = audio.astype(np.float32, copy=False).reshape(-1)
    if len(audio) == 0:
        return b""
    if src_sr == 44_100:
        audio = resample_poly(audio, 80, 147).astype(np.float32, copy=False)
    elif src_sr != OUT_SR and src_sr > 0:
        g = int(np.gcd(OUT_SR, src_sr))
        audio = resample_poly(audio, OUT_SR // g, src_sr // g).astype(np.float32, copy=False)
    clipped = np.clip(audio, -1.0, 1.0)
    return (clipped * 32767.0).astype("<i2").tobytes()


MLX_GPU_LOCK = threading.Lock()


@dataclass(frozen=True)
class RouteRequest:
    prompt: str
    has_images: bool = False
    force_llm: bool = False
    active_jobs: Any = field(default_factory=list)

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> RouteRequest:
        return cls(
            prompt=str(body.get("prompt", "")).strip(),
            has_images=bool(body.get("has_images", False)),
            force_llm=bool(body.get("force_llm", False)),
            active_jobs=body.get("active_jobs") or [],
        )


@dataclass(frozen=True)
class FrontdeskRequest:
    system: str
    prompt: str
    max_tokens: int = 160

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> FrontdeskRequest:
        return cls(
            system=str(body.get("system", "")).strip(),
            prompt=str(body.get("prompt", "")).strip(),
            max_tokens=int(body.get("max_tokens", 160)),
        )


@dataclass(frozen=True)
class SynthesizeRequest:
    prompt: str
    answers: list[Any]
    voice: bool = False

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> SynthesizeRequest:
        answers = body.get("answers") or []
        return cls(
            prompt=str(body.get("prompt", "")).strip(),
            answers=answers if isinstance(answers, list) else [],
            voice=bool(body.get("voice", False)),
        )


@dataclass(frozen=True)
class PrefillRequest:
    partial: str

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> PrefillRequest:
        return cls(partial=str(body.get("partial", "")).strip())


@dataclass(frozen=True)
class AmbientPushRequest:
    topic: str
    event: str

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> AmbientPushRequest:
        topic = re.sub(r"[^a-z0-9_-]+", "", str(body.get("topic", "urgent")).lower()) or "urgent"
        return cls(topic=topic, event=str(body.get("event", "")).strip()[:2000])


@dataclass(frozen=True)
class AmbientQueryRequest:
    prompt: str

    @classmethod
    def from_body(cls, body: dict[str, Any]) -> AmbientQueryRequest:
        return cls(prompt=str(body.get("prompt", "")).strip())


TTS_MAX_TEXT_CHARS = 2000


@dataclass(frozen=True)
class TTSRequest:
    """One TTS ask. `background` jobs (prefetch/offline) never take a foreground generation."""

    text: str
    emotion: Optional[str] = None
    voice: Optional[str] = None
    background: bool = False

    @classmethod
    def parse_http(cls, body: dict[str, Any]) -> tuple[Optional[TTSRequest], Optional[str]]:
        """Returns (request, None) or (None, error) with the exact 400 error strings clients already handle."""
        raw_text = body.get("text", "")
        emotion = body.get("emotion")
        voice = body.get("voice")
        if not isinstance(raw_text, str):
            return None, "invalid text"
        text = raw_text.strip()
        if not text or len(text) > TTS_MAX_TEXT_CHARS:
            return None, "invalid text"
        if emotion is not None and not isinstance(emotion, str):
            return None, "invalid emotion"
        if voice is not None and not isinstance(voice, str):
            return None, "invalid voice"
        return cls(text=text, emotion=emotion, voice=voice, background=bool(body.get("background", False))), None

    @classmethod
    def from_ws(cls, msg: dict[str, Any]) -> TTSRequest:
        return cls(text=str(msg.get("text", "")).strip(), emotion=msg.get("emotion"))


class TTSGenerationCounter:
    """Monotonic foreground generation number. Starting a foreground job bumps it, which preempts every older
    foreground job at its next chunk boundary. Background jobs never bump it and are never preempted by it."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._value = 0

    def bump(self) -> int:
        with self._lock:
            self._value += 1
            return self._value

    @property
    def current(self) -> int:
        with self._lock:
            return self._value

    def is_current(self, gen: Optional[int]) -> bool:
        if gen is None:
            return True
        with self._lock:
            return self._value == gen


@dataclass
class TTSGenerationToken:
    """Per-job stop signal: an explicit cancel (client gone, WS `cancel`) or, for foreground jobs, a newer
    foreground generation. `gen is None` marks a background job."""

    counter: TTSGenerationCounter
    gen: Optional[int]
    cancel_event: threading.Event = field(default_factory=threading.Event)

    @classmethod
    def foreground(cls, counter: TTSGenerationCounter) -> TTSGenerationToken:
        return cls(counter=counter, gen=counter.bump())

    @classmethod
    def background(cls, counter: TTSGenerationCounter) -> TTSGenerationToken:
        return cls(counter=counter, gen=None)

    @property
    def is_background(self) -> bool:
        return self.gen is None

    def cancel(self) -> None:
        self.cancel_event.set()

    @property
    def stopped(self) -> bool:
        return self.cancel_event.is_set() or not self.counter.is_current(self.gen)


PCMQueueItem = tuple[Optional[bytes], bool]


class DramaTTSEngine:
    def __init__(self, model_id: str) -> None:
        self.model_id = model_id
        self.model: Any = None
        self.sample_rate = 44_100
        self.loaded = False
        self.load_seconds = 0.0
        self.error: Optional[str] = None
        self.generations = TTSGenerationCounter()

    def load_and_warmup(self) -> None:
        t0 = time.perf_counter()
        try:
            from mlx_audio.tts.utils import load_model

            print(f"[cortexd] loading TTS model {self.model_id} ...", flush=True)
            with MLX_GPU_LOCK:
                self.model = load_model(self.model_id)
                self.sample_rate = int(getattr(self.model, "sample_rate", 44_100) or 44_100)
                kwargs: dict[str, Any] = {
                    "stream": True,
                    "streaming_interval": TTS_STREAMING_INTERVAL,
                    "first_chunk_frames": TTS_FIRST_CHUNK_FRAMES,
                }
                if TTS_REF_AUDIO and os.path.exists(TTS_REF_AUDIO):
                    kwargs["ref_audio"] = TTS_REF_AUDIO
                    if TTS_REF_TEXT:
                        kwargs["ref_text"] = TTS_REF_TEXT
                for _ in self.model.generate(text="네.", **kwargs):
                    pass
            self.load_seconds = round(time.perf_counter() - t0, 2)
            self.loaded = True
            print(
                f"[cortexd] TTS ready in {self.load_seconds}s (sr={self.sample_rate}, rss={rss_gb()}GB)",
                flush=True,
            )
        except Exception as exc:
            self.error = repr(exc)
            print(f"[cortexd] TTS load failed: {self.error}", flush=True)
            traceback.print_exc()

    def foreground_token(self) -> TTSGenerationToken:
        return TTSGenerationToken.foreground(self.generations)

    def background_token(self) -> TTSGenerationToken:
        return TTSGenerationToken.background(self.generations)

    def token_for(self, request: TTSRequest) -> TTSGenerationToken:
        return self.background_token() if request.background else self.foreground_token()

    def next_generation(self) -> int:
        return self.generations.bump()

    def is_current(self, gen: int) -> bool:
        return self.generations.is_current(gen)

    def resolve_voice_ref(self, voice: Optional[str]) -> tuple[Optional[str], Optional[str]]:
        name = (voice or "").strip()
        if name and name != "default" and re.fullmatch(r"[A-Za-z0-9_-]{1,40}", name) and TTS_VOICES_DIR:
            root = os.path.realpath(TTS_VOICES_DIR)
            for ext in (".wav", ".mp3", ".m4a", ".flac"):
                candidate = os.path.realpath(os.path.join(root, name + ext))
                if candidate.startswith(root + os.sep) and os.path.isfile(candidate):
                    txt_path = os.path.realpath(os.path.join(root, name + ".txt"))
                    ref_txt: Optional[str] = None
                    if txt_path.startswith(root + os.sep) and os.path.isfile(txt_path):
                        try:
                            with open(txt_path, encoding="utf-8", errors="replace") as fh:
                                ref_txt = fh.read().strip() or None
                        except OSError:
                            ref_txt = None
                    return candidate, ref_txt
        if TTS_REF_AUDIO and os.path.exists(TTS_REF_AUDIO):
            return TTS_REF_AUDIO, TTS_REF_TEXT
        return None, None

    def generate_kwargs(self, voice: Optional[str]) -> dict[str, Any]:
        kwargs: dict[str, Any] = {
            "stream": True,
            "streaming_interval": TTS_STREAMING_INTERVAL,
            "first_chunk_frames": TTS_FIRST_CHUNK_FRAMES,
        }
        ref_audio, ref_text = self.resolve_voice_ref(voice)
        if ref_audio:
            kwargs["ref_audio"] = ref_audio
            if ref_text:
                kwargs["ref_text"] = ref_text
        return kwargs

    def chunk_to_pcm(self, chunk: Any) -> bytes:
        """One model chunk -> 24 kHz mono Int16 PCM (b"" when the chunk carries no audio)."""
        arr = getattr(chunk, "audio", None)
        if arr is None:
            return b""
        np_audio = np.array(arr, dtype=np.float32).reshape(-1)
        if len(np_audio) == 0:
            return b""
        sr = int(getattr(chunk, "sample_rate", self.sample_rate) or self.sample_rate)
        return float_to_pcm16_24k(np_audio, sr)

    def stream_into_queue(
        self,
        text: str,
        emotion: Optional[str],
        token: TTSGenerationToken,
        loop: asyncio.AbstractEventLoop,
        queue: asyncio.Queue[PCMQueueItem],
        voice: Optional[str] = None,
    ) -> None:
        """Producer thread body. Always ends with exactly one (None, completed) marker; `completed` is True only
        when the model ran to its end without a cancel or a newer foreground generation."""
        completed = False
        try:
            if not self.loaded or self.model is None:
                return
            prefix = EMOTION_TAGS.get((emotion or "").strip().lower(), "")
            spoken = f"{prefix}{text.strip()}"
            kwargs = self.generate_kwargs(voice)

            with MLX_GPU_LOCK:
                if token.stopped:
                    return
                for chunk in self.model.generate(text=spoken, **kwargs):
                    if token.stopped:
                        return
                    pcm = self.chunk_to_pcm(chunk)
                    if pcm:
                        loop.call_soon_threadsafe(queue.put_nowait, (pcm, False))
                completed = not token.stopped
        except Exception as exc:
            print(f"[cortexd] TTS error: {exc!r}", flush=True)
        finally:
            loop.call_soon_threadsafe(queue.put_nowait, (None, completed))

    def start_stream(
        self,
        request: TTSRequest,
        token: TTSGenerationToken,
        loop: asyncio.AbstractEventLoop,
    ) -> asyncio.Queue[PCMQueueItem]:
        """Starts the producer thread and returns the queue it fills."""
        queue: asyncio.Queue[PCMQueueItem] = asyncio.Queue()
        threading.Thread(
            target=self.stream_into_queue,
            args=(request.text, request.emotion, token, loop, queue, request.voice),
            daemon=True,
        ).start()
        return queue


class QwenSTTEngine:
    """Resident MLX Qwen3-ASR-0.6B transcriber (~28-130 ms, zero ffmpeg when fed 16 kHz PCM16)."""

    def __init__(self, model_id: str) -> None:
        self.model_id = model_id
        self.session: Any = None
        self.loaded = False
        self.load_seconds = 0.0
        self.error: Optional[str] = None

    def load_and_warmup(self) -> None:
        t0 = time.perf_counter()
        try:
            from mlx_qwen3_asr import Session

            print(f"[cortexd] loading STT model {self.model_id} ...", flush=True)
            with MLX_GPU_LOCK:
                self.session = Session(model=self.model_id)
                warm = np.zeros(STT_SR // 4, dtype=np.float32)
                self.session.transcribe((warm, STT_SR))
            self.load_seconds = round(time.perf_counter() - t0, 2)
            self.loaded = True
            print(f"[cortexd] STT ready in {self.load_seconds}s (rss={rss_gb()}GB)", flush=True)
        except Exception as exc:
            self.error = repr(exc)
            print(f"[cortexd] STT load failed: {self.error}", flush=True)

    def transcribe_bytes(self, raw: bytes, content_type: str, sample_rate: int = STT_SR) -> str:
        if not self.loaded or self.session is None or not raw:
            return ""
        if "pcm" in content_type or content_type == "application/octet-stream":
            even = len(raw) - (len(raw) % 2)
            if even == 0:
                return ""
            samples = np.frombuffer(raw[:even], dtype="<i2").astype(np.float32) / 32768.0
            sr = sample_rate
        else:
            samples, sr = sf.read(io.BytesIO(raw), dtype="float32")
            if samples.ndim > 1:
                samples = samples.mean(axis=1)
        if sr != STT_SR and sr > 0:
            g = int(np.gcd(STT_SR, sr))
            samples = resample_poly(samples, STT_SR // g, sr // g).astype(np.float32, copy=False)
        with MLX_GPU_LOCK:
            res = self.session.transcribe((samples, STT_SR))
        return str(getattr(res, "text", res) or "").strip()


@dataclass
class AmbientEntry:
    topic: str
    raw_event: str
    summary: str
    updated_at: float


@dataclass
class CortexState:
    tts: DramaTTSEngine
    stt: QwenSTTEngine
    http: httpx.AsyncClient
    started_at: float
    ambient: dict[str, AmbientEntry] = field(default_factory=dict)
    prefill_inflight: bool = False
    last_prefill_text: str = ""
    last_prefill_at: float = 0.0


async def llm_complete(
    http: httpx.AsyncClient,
    base_url: str,
    model: str,
    system: str,
    user: str,
    max_tokens: int = 128,
    timeout: float = 4.0,
    json_object: bool = False,
) -> str:
    payload: dict[str, Any] = {
        "model": model,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "max_tokens": max_tokens,
        "temperature": 0.0,
        "stream": False,
        "chat_template_kwargs": {"enable_thinking": False},
    }
    if json_object:
        payload["response_format"] = {"type": "json_object"}
    resp = await http.post(f"{base_url}/chat/completions", json=payload, timeout=timeout)
    resp.raise_for_status()
    data = resp.json()
    return data["choices"][0]["message"]["content"] or ""


async def handle_route(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()
    req = RouteRequest.from_body(body)

    if not req.force_llm:
        fast = fast_route(req.prompt, has_images=req.has_images)
        if fast is not None:
            fast["latency_ms"] = round((time.perf_counter() - t0) * 1000, 1)
            return fast

    user_msg = req.prompt
    if req.active_jobs:
        user_msg = f"[진행 중 작업: {json.dumps(req.active_jobs, ensure_ascii=False)}]\n요청: {req.prompt}"
    try:
        raw = await llm_complete(
            state.http,
            ROUTER_LLM_BASE,
            ROUTER_LLM_MODEL,
            ROUTER_SYSTEM_PROMPT,
            user_msg,
            max_tokens=48,
            timeout=2.0,
        )
        route = normalize_route(parse_compact_route(raw))
        route["source"] = "llm"
    except Exception as exc:
        route = normalize_route(None)
        route["source"] = "fallback"
        route["error"] = repr(exc)[:120]
    route["latency_ms"] = round((time.perf_counter() - t0) * 1000, 1)
    return route


async def handle_frontdesk(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()
    req = FrontdeskRequest.from_body(body)
    if not req.system or not req.prompt:
        return {"error": "missing system or prompt", "latency_ms": 0.0}
    raw = await llm_complete(
        state.http,
        LLM_BASE,
        LLM_MODEL,
        req.system,
        req.prompt,
        max_tokens=req.max_tokens,
        timeout=2.5,
        json_object=True,
    )
    cleaned = raw.strip()
    if cleaned.startswith("```"):
        cleaned = re.sub(r"^```[a-zA-Z]*\s*", "", cleaned)
        cleaned = re.sub(r"\s*```$", "", cleaned).strip()
    return {
        "text": cleaned,
        "model": LLM_MODEL,
        "latency_ms": round((time.perf_counter() - t0) * 1000, 1),
    }


async def handle_synthesize(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()
    req = SynthesizeRequest.from_body(body)
    if not req.prompt or not req.answers:
        return {"error": "missing prompt or answers", "latency_ms": 0.0}
    voice = req.voice
    prompt = req.prompt
    blocks = []
    for i, item in enumerate(req.answers[:3], 1):
        txt = str(item.get("text", "")).strip()[:3000] if isinstance(item, dict) else str(item)[:3000]
        if txt:
            blocks.append(f"[분석 {i}]\n{txt}")
    mode_note = "음성 답변(2~4문장, 구어체)" if voice else "텍스트 답변(명확하고 간결하게)"
    user_msg = f"요청: {prompt}\n모드: {mode_note}\n\n" + "\n\n".join(blocks)
    merged = await llm_complete(
        state.http,
        LLM_BASE,
        LLM_MODEL,
        SYNTH_SYSTEM_PROMPT,
        user_msg,
        max_tokens=240 if voice else 500,
        timeout=6.0,
    )
    return {"text": merged.strip(), "latency_ms": round((time.perf_counter() - t0) * 1000, 1)}


async def handle_prefill(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    """Speculatively warms Qwen4's KV prefix cache while the user is still talking (Phase 2)."""
    partial = PrefillRequest.from_body(body).partial
    now = time.monotonic()
    if len(partial) < 4 or state.prefill_inflight or (partial == state.last_prefill_text and now - state.last_prefill_at < 2.0):
        return {"ok": True, "skipped": True}
    state.last_prefill_text = partial
    state.last_prefill_at = now
    state.prefill_inflight = True

    async def warm() -> None:
        try:
            await llm_complete(
                state.http,
                ROUTER_LLM_BASE,
                ROUTER_LLM_MODEL,
                ROUTER_SYSTEM_PROMPT,
                partial,
                max_tokens=1,
                timeout=1.0,
            )
        except Exception:
            pass
        finally:
            state.prefill_inflight = False

    asyncio.create_task(warm())
    return {"ok": True, "skipped": False}


async def handle_ambient_push(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    """Ingests a live Mac/CI/Dasks event and pre-synthesizes a 1-sentence brief in hot RAM (Phase 4)."""
    t0 = time.perf_counter()
    req = AmbientPushRequest.from_body(body)
    topic, event = req.topic, req.event
    if not event:
        return {"error": "empty event"}
    summary = event if len(event) <= 100 else event[:100] + "…"
    try:
        gen = await llm_complete(
            state.http,
            LLM_BASE,
            LLM_MODEL,
            AMBIENT_SYSTEM_PROMPT,
            f"주제: {topic}\n내용: {event}",
            max_tokens=80,
            timeout=3.0,
        )
        if gen.strip():
            summary = gen.strip()
    except Exception:
        pass
    state.ambient[topic] = AmbientEntry(topic=topic, raw_event=event, summary=summary, updated_at=time.monotonic())
    return {
        "ok": True,
        "topic": topic,
        "summary": summary,
        "latency_ms": round((time.perf_counter() - t0) * 1000, 1),
    }


def handle_ambient_query(state: CortexState, body: dict[str, Any]) -> dict[str, Any]:
    """0 ms RAM lookup for urgency/status questions against fresh pre-computed ambient briefs (Phase 4)."""
    t0 = time.perf_counter()
    prompt = AmbientQueryRequest.from_body(body).prompt
    if not prompt or not state.ambient:
        return {"hit": False, "latency_ms": round((time.perf_counter() - t0) * 1000, 2)}
    now = time.monotonic()
    for pat, topics in AMBIENT_QUERY_TOPICS:
        if pat.search(prompt):
            best: Optional[AmbientEntry] = None
            for t in topics:
                entry = state.ambient.get(t)
                if entry and (now - entry.updated_at) <= AMBIENT_TTL_S:
                    if best is None or entry.updated_at > best.updated_at:
                        best = entry
            if best is not None:
                return {
                    "hit": True,
                    "brief": {
                        "topic": best.topic,
                        "summary": best.summary,
                        "age_s": round(now - best.updated_at, 1),
                    },
                    "latency_ms": round((time.perf_counter() - t0) * 1000, 2),
                }
    return {"hit": False, "latency_ms": round((time.perf_counter() - t0) * 1000, 2)}


async def handle_stt(
    state: CortexState, raw_body: bytes, content_type: str, sample_rate: int
) -> dict[str, Any]:
    t0 = time.perf_counter()
    if not state.stt.loaded:
        return {"error": "stt not loaded", "text": "", "latency_ms": 0.0}
    text = await asyncio.to_thread(state.stt.transcribe_bytes, raw_body, content_type, sample_rate)
    return {
        "text": text,
        "model": state.stt.model_id,
        "latency_ms": round((time.perf_counter() - t0) * 1000, 1),
    }


async def handle_health(state: CortexState) -> dict[str, Any]:
    llm_ok = False
    try:
        r = await state.http.get(f"{LLM_BASE}/models", timeout=1.0)
        llm_ok = r.status_code == 200
    except Exception:
        llm_ok = False
    now = time.monotonic()
    fresh_ambient = [k for k, v in state.ambient.items() if now - v.updated_at <= AMBIENT_TTL_S]
    return {
        "ok": True,
        "uptime_s": round(now - state.started_at, 1),
        "rss_gb": rss_gb(),
        "llm_ok": llm_ok,
        "llm_model": LLM_MODEL,
        "router_model": ROUTER_LLM_MODEL,
        "tts_loaded": state.tts.loaded,
        "tts_model": state.tts.model_id,
        "tts_load_s": state.tts.load_seconds,
        "stt_loaded": state.stt.loaded,
        "stt_model": state.stt.model_id,
        "stt_load_s": state.stt.load_seconds,
        "ambient_topics": fresh_ambient,
        "sample_rate": OUT_SR,
    }


WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def ws_encode_frame(opcode: int, payload: bytes) -> bytes:
    n = len(payload)
    header = bytearray([0x80 | (opcode & 0x0F)])
    if n < 126:
        header.append(n)
    elif n < 65536:
        header.append(126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", n))
    return bytes(header) + payload


async def ws_read_frame(reader: asyncio.StreamReader) -> Optional[tuple[int, bytes]]:
    try:
        hdr = await reader.readexactly(2)
    except asyncio.IncompleteReadError:
        return None
    b1, b2 = hdr[0], hdr[1]
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", await reader.readexactly(8))[0]
    if length > 4 * 1024 * 1024:
        return None
    mask = await reader.readexactly(4) if masked else None
    data = await reader.readexactly(length)
    if mask is not None:
        arr = bytearray(data)
        for i in range(len(arr)):
            arr[i] ^= mask[i & 3]
        data = bytes(arr)
    return opcode, data


def ws_handshake_response(ws_key: str) -> bytes:
    accept = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode()).digest()).decode()
    return (
        "HTTP/1.1 101 Switching Protocols\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
    ).encode()


def ws_json(obj: dict[str, Any]) -> bytes:
    return json.dumps(obj, ensure_ascii=False).encode()


async def pump_ws_tts(
    queue: asyncio.Queue[PCMQueueItem],
    rid: str,
    send: Callable[[int, bytes], Awaitable[None]],
) -> None:
    """Forwards PCM as binary frames, then one `done` text frame carrying the request id."""
    total = 0
    t_start = time.perf_counter()
    first_ms: Optional[float] = None
    while True:
        pcm, _ = await queue.get()
        if pcm is None:
            break
        if first_ms is None:
            first_ms = round((time.perf_counter() - t_start) * 1000, 1)
        total += len(pcm)
        await send(0x2, pcm)
    await send(
        0x1,
        json.dumps(
            {
                "type": "done",
                "id": rid,
                "bytes": total,
                "first_ms": first_ms,
                "total_ms": round((time.perf_counter() - t_start) * 1000, 1),
            }
        ).encode(),
    )


async def handle_websocket(
    state: CortexState,
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
    ws_key: str,
) -> None:
    writer.write(ws_handshake_response(ws_key))
    await writer.drain()

    active_token: Optional[TTSGenerationToken] = None
    active_task: Optional[asyncio.Task[None]] = None
    send_lock = asyncio.Lock()

    async def ws_send(opcode: int, payload: bytes) -> None:
        async with send_lock:
            writer.write(ws_encode_frame(opcode, payload))
            await writer.drain()

    async def cancel_active() -> None:
        nonlocal active_token, active_task
        if active_token is not None:
            active_token.cancel()
            active_token = None
        if active_task is not None:
            active_task.cancel()
            try:
                await active_task
            except asyncio.CancelledError:
                pass
            except Exception:
                pass
            active_task = None

    try:
        while True:
            frame = await ws_read_frame(reader)
            if frame is None:
                break
            opcode, payload = frame
            if opcode == 0x8:
                break
            if opcode == 0x9:
                await ws_send(0xA, payload)
                continue
            if opcode != 0x1:
                continue
            try:
                msg = json.loads(payload.decode("utf-8"))
            except Exception:
                continue
            kind = msg.get("type")
            req_id = str(msg.get("id", ""))

            if kind == "cancel":
                await cancel_active()
                await ws_send(0x1, json.dumps({"type": "cancelled", "id": req_id}).encode())
            elif kind == "route":
                res = await handle_route(state, msg)
                res["type"] = "route"
                res["id"] = req_id
                await ws_send(0x1, ws_json(res))
            elif kind == "frontdesk":
                res = await handle_frontdesk(state, msg)
                res["type"] = "frontdesk"
                res["id"] = req_id
                await ws_send(0x1, ws_json(res))
            elif kind == "tts":
                await cancel_active()
                request = TTSRequest.from_ws(msg)
                if not request.text:
                    await ws_send(0x1, json.dumps({"type": "done", "id": req_id, "bytes": 0}).encode())
                    continue
                active_token = state.tts.foreground_token()
                queue = state.tts.start_stream(request, active_token, asyncio.get_running_loop())
                active_task = asyncio.create_task(pump_ws_tts(queue, req_id, ws_send))
    finally:
        await cancel_active()


CHUNKED_TERMINATOR = b"0\r\n\r\n"


def encode_chunk(data: bytes) -> bytes:
    return f"{len(data):x}\r\n".encode() + data + b"\r\n"


def pcm_stream_headers(keep_alive: bool) -> bytes:
    conn = "keep-alive" if keep_alive else "close"
    return (
        "HTTP/1.1 200 OK\r\n"
        "Content-Type: application/octet-stream\r\n"
        f"X-Sample-Rate: {OUT_SR}\r\n"
        "X-Channels: 1\r\n"
        "X-Format: pcm_s16le\r\n"
        "Transfer-Encoding: chunked\r\n"
        f"Connection: {conn}\r\n\r\n"
    ).encode()


async def write_json(
    writer: asyncio.StreamWriter, status: int, reason: str, obj: dict[str, Any], keep_alive: bool
) -> None:
    raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
    conn = "keep-alive" if keep_alive else "close"
    hdr = (
        f"HTTP/1.1 {status} {reason}\r\n"
        f"Content-Type: application/json; charset=utf-8\r\n"
        f"Content-Length: {len(raw)}\r\n"
        f"Connection: {conn}\r\n\r\n"
    ).encode()
    writer.write(hdr + raw)
    await writer.drain()


async def pump_chunked_pcm(writer: asyncio.StreamWriter, queue: asyncio.Queue[PCMQueueItem]) -> bool:
    """Writes each PCM item as one HTTP chunk until the end marker; returns the producer's `completed` flag."""
    while True:
        pcm, done_ok = await queue.get()
        if pcm is None:
            return done_ok
        writer.write(encode_chunk(pcm))
        await writer.drain()


async def finish_chunked(writer: asyncio.StreamWriter, completed: bool) -> None:
    if completed:
        writer.write(CHUNKED_TERMINATOR)
        await writer.drain()
    else:
        writer.close()


async def handle_tts_http_stream(
    state: CortexState, writer: asyncio.StreamWriter, body: dict[str, Any], keep_alive: bool
) -> None:
    request, error = TTSRequest.parse_http(body)
    if request is None:
        await write_json(writer, 400, "Bad Request", {"error": error or "invalid text"}, keep_alive)
        return
    if not state.tts.loaded:
        await write_json(writer, 503, "Service Unavailable", {"error": "tts not loaded"}, keep_alive)
        return

    writer.write(pcm_stream_headers(keep_alive))
    await writer.drain()

    token = state.tts.token_for(request)
    queue = state.tts.start_stream(request, token, asyncio.get_running_loop())

    try:
        completed = await pump_chunked_pcm(writer, queue)
        await finish_chunked(writer, completed and not token.stopped)
    except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
        token.cancel()
        raise
    finally:
        token.cancel()


JsonHandler = Callable[[CortexState, dict[str, Any]], Any]


@dataclass(frozen=True)
class JsonRoute:
    handler: JsonHandler
    bad_gateway_on_error: bool = False


JSON_HANDLERS: dict[str, JsonRoute] = {
    "/v1/route": JsonRoute(handle_route),
    "/v1/frontdesk": JsonRoute(handle_frontdesk, bad_gateway_on_error=True),
    "/v1/synthesize": JsonRoute(handle_synthesize, bad_gateway_on_error=True),
    "/v1/prefill": JsonRoute(handle_prefill),
    "/v1/ambient/push": JsonRoute(handle_ambient_push),
    "/v1/ambient/query": JsonRoute(handle_ambient_query),
}

JSON_ROUTES = set(JSON_HANDLERS) | {"/v1/tts/stream"}


def parse_json_body(raw_body: bytes) -> Optional[dict[str, Any]]:
    try:
        body = json.loads(raw_body.decode("utf-8")) if raw_body else {}
    except Exception:
        return None
    return body if isinstance(body, dict) else None


async def dispatch_json(
    state: CortexState, writer: asyncio.StreamWriter, path: str, body: dict[str, Any], keep_alive: bool
) -> None:
    if path == "/v1/tts/stream":
        await handle_tts_http_stream(state, writer, body, keep_alive)
        return
    route = JSON_HANDLERS[path]
    try:
        res = route.handler(state, body)
        if asyncio.iscoroutine(res):
            res = await res
        await write_json(writer, 200, "OK", res, keep_alive)
    except Exception as exc:
        if not route.bad_gateway_on_error:
            raise
        await write_json(writer, 502, "Bad Gateway", {"error": repr(exc)[:160]}, keep_alive)


async def handle_client(
    state: CortexState, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
) -> None:
    try:
        while True:
            req_line = await reader.readline()
            if not req_line:
                return
            parts = req_line.decode("latin-1").strip().split(" ")
            if len(parts) < 3:
                return
            method, path, _version = parts[0], parts[1].split("?", 1)[0], parts[2]

            headers: dict[str, str] = {}
            while True:
                line = await reader.readline()
                if not line or line in (b"\r\n", b"\n"):
                    break
                if b":" in line:
                    k, v = line.decode("latin-1").split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            if headers.get("upgrade", "").lower() == "websocket" and path == "/v1/ws":
                ws_key = headers.get("sec-websocket-key", "")
                if ws_key:
                    await handle_websocket(state, reader, writer, ws_key)
                return

            keep_alive = headers.get("connection", "").lower() != "close"
            content_len = int(headers.get("content-length", "0") or "0")
            limit = 32 * 1024 * 1024 if path == "/v1/stt" else 2 * 1024 * 1024
            if content_len > limit:
                await write_json(writer, 413, "Payload Too Large", {"error": "too large"}, False)
                return
            raw_body = await reader.readexactly(content_len) if content_len > 0 else b""

            if method == "GET" and path == "/v1/health":
                await write_json(writer, 200, "OK", await handle_health(state), keep_alive)
            elif method == "POST" and path == "/v1/stt":
                ct = headers.get("content-type", "application/octet-stream").lower()
                sr = int(headers.get("x-sample-rate", str(STT_SR)) or str(STT_SR))
                res = await handle_stt(state, raw_body, ct, sr)
                code = 200 if "error" not in res else 503
                await write_json(writer, code, "OK" if code == 200 else "Service Unavailable", res, keep_alive)
            elif method == "POST" and path in JSON_ROUTES:
                body = parse_json_body(raw_body)
                if body is None:
                    await write_json(writer, 400, "Bad Request", {"error": "invalid json"}, keep_alive)
                    if not keep_alive:
                        return
                    continue
                await dispatch_json(state, writer, path, body, keep_alive)
            else:
                await write_json(writer, 404, "Not Found", {"error": "not found"}, keep_alive)

            if not keep_alive:
                return
    except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError, asyncio.CancelledError):
        pass
    except Exception as exc:
        print(f"[cortexd] client error: {exc!r}", flush=True)
    finally:
        try:
            writer.close()
            await writer.wait_closed()
        except Exception:
            pass


async def main() -> None:
    tts = DramaTTSEngine(TTS_MODEL)
    stt = QwenSTTEngine(STT_MODEL)
    if TTS_ENABLED:
        await asyncio.to_thread(tts.load_and_warmup)
    if STT_ENABLED:
        await asyncio.to_thread(stt.load_and_warmup)

    limits = httpx.Limits(max_connections=16, max_keepalive_connections=8, keepalive_expiry=120.0)
    async with httpx.AsyncClient(limits=limits) as http:
        state = CortexState(tts=tts, stt=stt, http=http, started_at=time.monotonic())
        server = await asyncio.start_server(
            lambda r, w: handle_client(state, r, w), HOST, PORT, reuse_address=True
        )
        print(
            f"[cortexd] listening on http://{HOST}:{PORT} (llm={LLM_MODEL} tts={TTS_MODEL} stt={STT_MODEL})",
            flush=True,
        )
        stop_ev = asyncio.Event()
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, stop_ev.set)
            except NotImplementedError:
                pass
        async with server:
            await stop_ev.wait()


if __name__ == "__main__":
    asyncio.run(main())
