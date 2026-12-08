"""Cloud-only embedded Hermes startup and optional local-model contracts."""

from __future__ import annotations

import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
for _p in (str(REPO_ROOT), str(RUNTIME_PY)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

from ares_local_runtime import runtime_service  # noqa: E402
from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp  # noqa: E402
from python_tests.test_ares_local_runtime import _invoke_http  # noqa: E402

MODEL = "qwen3-0.6b-q8_0"


class CloudOnlyReadinessTests(unittest.TestCase):
    def test_runtime_ready_does_not_require_local_model(self) -> None:
        async def inner(scope, receive, send):
            raise AssertionError("health/readiness must be handled by the wrapper")

        app = MobileHermesAsgiApp(
            inner,
            session_token="session",
            runtime_ready_fn=lambda: True,
            model_ready_fn=lambda: False,
        )
        for path in ("/api/health", "/api/local-runtime/ready"):
            status, body = asyncio.run(
                _invoke_http(
                    app,
                    path=path,
                    headers=[(b"x-hermes-session-token", b"session")],
                )
            )
            self.assertEqual(status, 200)
            self.assertEqual(body["status"], "ok")
            self.assertIs(body["runtime_ready"], True)
            self.assertIs(body["model_ready"], False)


class CloudOnlyConfigTests(unittest.TestCase):
    def test_fresh_cloud_only_config_has_no_default_or_local_provider(self) -> None:
        from ares_local_runtime.mobile_config import merge_managed_config

        cfg, info = merge_managed_config(
            None,
            local_base_url="",
            local_api_key="",
            model_id=MODEL,
            context_length=2048,
            workspace="/home/workspace",
            local_model_available=False,
        )
        self.assertNotIn("model", cfg)
        self.assertNotIn("ares-local", cfg.get("providers", {}))
        self.assertEqual(info["default_provider"], "")
        self.assertEqual(info["default_model"], "")

    def test_cloud_default_and_providers_survive_local_provider_removal(self) -> None:
        from ares_local_runtime.mobile_config import merge_managed_config

        original = {
            "model": {"provider": "host-stub", "default": "stub-cloud"},
            "providers": {
                "host-stub": {"base_url": "http://127.0.0.1:18799/v1"},
                "ares-local": {"base_url": "http://127.0.0.1:40001/v1", "api_key": "old"},
            },
        }
        cfg, info = merge_managed_config(
            original,
            local_base_url="",
            local_api_key="",
            model_id=MODEL,
            context_length=2048,
            workspace="/home/workspace",
            local_model_available=False,
        )
        self.assertEqual(cfg["model"], original["model"])
        self.assertIn("host-stub", cfg["providers"])
        self.assertNotIn("ares-local", cfg["providers"])
        self.assertEqual(info["default_provider"], "host-stub")


class CloudOnlyStartTests(unittest.TestCase):
    def test_start_without_gguf_never_initializes_llama(self) -> None:
        seen = {}

        class ForbiddenLlama:
            def __init__(self, *args, **kwargs):
                raise AssertionError("llama must not be initialized without a GGUF")

        def stop_after_config(home, **kwargs):
            seen.update(kwargs)
            raise RuntimeError("stop after config")

        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(runtime_service, "JniLlamaBackend", ForbiddenLlama), \
                mock.patch.object(runtime_service, "LocalLlamaHttpServer", ForbiddenLlama), \
                mock.patch.object(runtime_service, "prepare_mobile_environment", lambda *a, **k: {}), \
                mock.patch("ares_local_runtime.mobile_config.write_runtime_config", stop_after_config):
            reply = json.loads(runtime_service.start_local_hermes(
                str(Path(tmp) / "home"), str(Path(tmp) / "src"), model_path=""))
        self.assertEqual(reply.get("error"), "stop after config")
        self.assertIs(seen.get("local_model_available"), False)
        self.assertEqual(seen.get("local_base_url"), "")
        self.assertEqual(seen.get("local_api_key"), "")

    def test_local_model_loads_later_and_registers_provider(self) -> None:
        backend = mock.Mock()
        backend.model_info.return_value = {"loaded": False}
        backend.load_model.return_value = {
            "ok": True, "loaded": True, "n_ctx": 2048, "n_threads": 2,
        }
        llama = mock.Mock()
        llama.token = "new-llama-token"
        llama.start.return_value = 45678
        seen = {}
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(runtime_service, "JniLlamaBackend", return_value=backend) as backend_type, \
                mock.patch.object(runtime_service, "LocalLlamaHttpServer", return_value=llama), \
                mock.patch("ares_local_runtime.mobile_config.write_runtime_config", side_effect=lambda home, **kw: seen.update(kw) or {}), \
                mock.patch.dict(runtime_service._RUNTIME_STATE, {
                    "server": mock.Mock(), "backend": None, "llama_srv": None,
                    "port": 41234, "token": "dashboard-token", "model_id": MODEL,
                    "model_path": str(Path(tmp) / "model.gguf"), "home_dir": str(Path(tmp) / "home"),
                    "source_dir": str(Path(tmp) / "src"), "n_ctx": 2048, "n_threads": 2,
                }, clear=True):
            reply = json.loads(runtime_service.ensure_local_model_loaded())
            self.assertIs(runtime_service._RUNTIME_STATE["backend"], backend)
            self.assertIs(runtime_service._RUNTIME_STATE["llama_srv"], llama)
        self.assertTrue(reply["ok"], reply)
        backend_type.assert_called_once_with()
        backend.init.assert_called_once_with()
        llama.start.assert_called_once_with()
        self.assertEqual(seen["local_base_url"], "http://127.0.0.1:45678/v1")
        self.assertEqual(seen["local_api_key"], "new-llama-token")
        self.assertIs(seen["local_model_available"], True)


if __name__ == "__main__":
    unittest.main()
