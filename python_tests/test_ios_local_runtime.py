"""Unit and host integration tests for the iOS/ctypes llama backend and JSON entrypoints."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
if str(RUNTIME_PY) not in sys.path:
    sys.path.insert(0, str(RUNTIME_PY))

from ares_local_runtime import ctypes_llama_backend, ios_entrypoint, runtime_service  # noqa: E402
from ares_local_runtime.local_llama_server import LocalLlamaHttpServer  # noqa: E402

CACHED_MACOS_DYLIB = Path("/Volumes/Storage/Hermes/workspace/ares-ios-local-cache/llama/build/macos-arm64/libares_llama.dylib")
CACHED_QWEN_GGUF = Path("/Volumes/Storage/Hermes/workspace/ares-native-feasibility/Qwen3-0.6B-Q8_0.gguf")


class BackendSelectionTests(unittest.TestCase):
    def test_android_always_uses_jni_even_if_ctypes_env_set(self) -> None:
        sentinel = object()
        with mock.patch.object(sys, "platform", "android"), \
             mock.patch.dict(os.environ, {"ARES_LLAMA_LIBRARY": "/tmp/fake.dylib"}), \
             mock.patch.object(runtime_service, "JniLlamaBackend", return_value=sentinel) as jni_cls:
            got = runtime_service._create_llama_backend()
            self.assertIs(got, sentinel)
            jni_cls.assert_called_once_with()

    def test_non_android_without_env_uses_jni_default(self) -> None:
        sentinel = object()
        env = dict(os.environ)
        env.pop("ARES_LLAMA_LIBRARY", None)
        with mock.patch.object(sys, "platform", "darwin"), \
             mock.patch.dict(os.environ, env, clear=True), \
             mock.patch.object(runtime_service, "JniLlamaBackend", return_value=sentinel) as jni_cls:
            got = runtime_service._create_llama_backend()
            self.assertIs(got, sentinel)
            jni_cls.assert_called_once_with()

    def test_ios_or_library_env_uses_ctypes_backend(self) -> None:
        with mock.patch.object(sys, "platform", "ios"), \
             mock.patch.dict(os.environ, {"ARES_LLAMA_LIBRARY": "/tmp/AresLlama", "ARES_LLAMA_GPU_LAYERS": "-1"}):
            got = runtime_service._create_llama_backend()
            self.assertIsInstance(got, ctypes_llama_backend.CtypesLlamaBackend)
            self.assertEqual(got.library_path, "/tmp/AresLlama")
            self.assertEqual(got.n_gpu_layers, -1)

    def test_ios_prepare_mobile_environment_sets_no_android_shell(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            home = Path(td) / "hermes-home"
            src = Path(td) / "hermes-src"
            src.mkdir()
            with mock.patch.object(sys, "platform", "ios"), \
                 mock.patch.dict(os.environ, {}, clear=True):
                info = runtime_service.prepare_mobile_environment(str(home), str(src), tmp_dir=str(home / "tmp"))
                self.assertFalse(info["python_cli_ready"])
                self.assertEqual(info["python_cli_error"], "ios_no_subprocess")
                self.assertEqual(os.environ.get("HERMES_HOME"), str(home))
                self.assertNotIn("HERMES_MOBILE_PYTHON", os.environ)
                self.assertNotIn("HERMES_MOBILE_SHELL", os.environ)


class IosEntrypointTests(unittest.TestCase):
    def test_status_and_stop_json_wrappers(self) -> None:
        status = json.loads(ios_entrypoint.get_runtime_status_json("{}"))
        self.assertTrue(status["ok"])
        self.assertFalse(status["running"])
        stopped = json.loads(ios_entrypoint.stop_local_hermes_json("{}"))
        self.assertTrue(stopped["ok"])
        self.assertFalse(stopped["was_running"])

    def test_encode_rejects_nul_byte(self) -> None:
        with self.assertRaises(ValueError):
            ctypes_llama_backend._encode("bad\x00string")


@unittest.skipUnless(CACHED_MACOS_DYLIB.is_file(), "cached macOS libares_llama.dylib not built")
class LiveCtypesLlamaTests(unittest.TestCase):
    def test_init_build_info_and_not_loaded(self) -> None:
        backend = ctypes_llama_backend.CtypesLlamaBackend(library_path=str(CACHED_MACOS_DYLIB), n_gpu_layers=0)
        binfo = backend.build_info()
        self.assertTrue(binfo["ok"])
        self.assertEqual(binfo["engine"], "ares_llama_c")
        self.assertTrue(binfo["metal"])
        init_res = backend.init()
        self.assertTrue(init_res["ok"])
        minfo = backend.model_info()
        self.assertTrue(minfo["ok"])
        self.assertFalse(minfo["loaded"])

    @unittest.skipUnless(CACHED_QWEN_GGUF.is_file(), "cached Qwen3-0.6B-Q8_0.gguf not present")
    def test_live_qwen3_stream_via_local_llama_http_server(self) -> None:
        backend = ctypes_llama_backend.CtypesLlamaBackend(library_path=str(CACHED_MACOS_DYLIB), n_gpu_layers=-1)
        self.assertTrue(backend.init()["ok"])
        loaded = backend.load_model(str(CACHED_QWEN_GGUF), n_ctx=2048, n_batch=256, n_threads=4)
        self.assertTrue(loaded.get("ok"), loaded)
        self.assertTrue(loaded.get("loaded"), loaded)
        self.assertEqual(loaded.get("backend"), "llama.cpp-metal")
        srv = LocalLlamaHttpServer(backend, model_id="qwen3-0.6b-q8_0", default_max_tokens=24)
        port = srv.start()
        try:
            body = json.dumps({
                "model": "qwen3-0.6b-q8_0",
                "messages": [{"role": "user", "content": "Reply with exactly one word: PINEAPPLE"}],
                "max_tokens": 16,
                "temperature": 0.0,
                "seed": 42,
                "stream": True,
            }).encode("utf-8")
            req = urllib.request.Request(
                f"http://127.0.0.1:{port}/v1/chat/completions",
                data=body,
                headers={
                    "Authorization": f"Bearer {srv.token}",
                    "Content-Type": "application/json",
                },
                method="POST",
            )
            chunks: list[str] = []
            with urllib.request.urlopen(req, timeout=30) as resp:
                self.assertEqual(resp.status, 200)
                for raw_line in resp:
                    line = raw_line.decode("utf-8").strip()
                    if not line.startswith("data: "):
                        continue
                    data = line[6:]
                    if data == "[DONE]":
                        break
                    evt = json.loads(data)
                    delta = evt["choices"][0]["delta"].get("content")
                    if delta:
                        chunks.append(delta)
            text = "".join(chunks).strip()
            self.assertTrue(len(text) > 0, "Expected non-empty streamed reply from Qwen3")
        finally:
            srv.stop()
            unloaded = backend.unload()
            self.assertTrue(unloaded["ok"])
            self.assertFalse(unloaded["loaded"])


if __name__ == "__main__":
    unittest.main()
