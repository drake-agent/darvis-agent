import importlib.util
import pathlib
import sys
import types
import unittest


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


class CortexdVoiceResponsivenessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_cortexd()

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


if __name__ == "__main__":
    unittest.main()
