"""Host TDD unit tests for the authenticated JNI-backed OpenAI loopback server."""

from __future__ import annotations

import json
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

# Make the production runtime package importable without touching Chaquopy.
_RUNTIME_PY = Path(__file__).resolve().parent.parent / "android/local-runtime-android/src/main/python"
if str(_RUNTIME_PY) not in sys.path:
    sys.path.insert(0, str(_RUNTIME_PY))

from ares_local_runtime import local_llama_server  # noqa: E402


class _FakeJniBackend:
    """In-memory stub of the LlamaNative JNI contract for host HTTP/auth/streaming tests."""

    def __init__(self, *, chunks: list[str] | None = None, step_delay_s: float = 0.0,
                 n_ctx: int = 4096, native_final: dict[str, Any] | None = None) -> None:
        self.loaded = True
        self.n_ctx = n_ctx
        self.chunks = list(chunks if chunks is not None else ["Hello ", "café ", "🚀"])
        self.step_delay_s = step_delay_s
        self.native_final = dict(native_final or {})
        self._lock = threading.Lock()
        self._busy = False
        self._idx = 0
        self._cancelled = threading.Event()
        self.cancel_count = 0
        self.last_messages: list[dict] = []
        self.last_template_input: Any = None
        self.last_enable_thinking: bool | None = None

    def model_info(self) -> dict:
        return {
            "ok": True,
            "loaded": self.loaded,
            "model_desc": "qwen3 0.6B Q8_0",
            "n_ctx": self.n_ctx,
            "n_threads": 2,
            "supports_enable_thinking": True,
        }

    def begin_generation(
        self,
        messages_json: str,
        *,
        max_tokens: int,
        output_reserve: int,
        temperature: float,
        top_p: float,
        enable_thinking: bool,
        seed: int,
        stops_json: str,
    ) -> dict:
        with self._lock:
            if not self.loaded:
                return {"ok": False, "error_code": "not_loaded", "error": "Model not loaded"}
            if self._busy:
                return {"ok": False, "error_code": "busy", "error": "Another generation is already in progress"}
            payload = json.loads(messages_json)
            msgs = payload["messages"] if isinstance(payload, dict) else payload
            prompt_tokens = sum(len(str(m.get("content", ""))) for m in msgs) // 2 + 16
            if prompt_tokens + output_reserve > self.n_ctx:
                return {
                    "ok": False,
                    "error_code": "context_length_exceeded",
                    "error": "Prompt exceeds context budget",
                    "prompt_tokens": prompt_tokens,
                    "output_reserve": output_reserve,
                    "n_ctx": self.n_ctx,
                }
            self._busy = True
            self._idx = 0
            self._cancelled.clear()
            self.last_messages = msgs
            self.last_template_input = payload
            self.last_enable_thinking = enable_thinking
            return {
                "ok": True,
                "prompt_tokens": prompt_tokens,
                "n_ctx": self.n_ctx,
                "output_reserve": output_reserve,
                "effective_max_tokens": min(max_tokens, self.n_ctx - prompt_tokens),
                "prefill_ms": 5,
                "supports_enable_thinking": True,
                "enable_thinking": enable_thinking,
            }

    def next_delta(self) -> dict:
        if self.step_delay_s > 0:
            self._cancelled.wait(self.step_delay_s)
        if self._cancelled.is_set():
            return {
                "ok": True,
                "text": "",
                "done": True,
                "finish_reason": "cancelled",
                "cancelled": True,
                "prompt_tokens": 20,
                "completion_tokens": self._idx,
                "decode_ms": 10,
                "total_ms": 15,
            }
        if self._idx < len(self.chunks):
            piece = self.chunks[self._idx]
            self._idx += 1
            done = self._idx >= len(self.chunks)
            result = {
                "ok": True,
                "text": piece,
                "done": done,
                "finish_reason": "stop" if done else "",
                "cancelled": False,
                "prompt_tokens": 20,
                "completion_tokens": self._idx,
                "decode_ms": 10,
                "total_ms": 15,
            }
            if done:
                result.update(self.native_final)
            return result
        return {
            "ok": True,
            "text": "",
            "done": True,
            "finish_reason": "stop",
            "cancelled": False,
            "prompt_tokens": 20,
            "completion_tokens": self._idx,
            "decode_ms": 10,
            "total_ms": 15,
        }

    def end_generation(self) -> dict:
        with self._lock:
            self._busy = False
        return {"ok": True}

    def cancel(self) -> None:
        self.cancel_count += 1
        self._cancelled.set()


class LocalLlamaServerTests(unittest.TestCase):
    def _request(
        self,
        url: str,
        *,
        method: str = "GET",
        headers: dict[str, str] | None = None,
        body: dict | None = None,
    ) -> tuple[int, str]:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=5.0) as resp:
                return resp.status, resp.read().decode("utf-8")
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, exc.read().decode("utf-8")
            finally:
                exc.close()

    def test_auth_requires_bearer_and_rejects_query_token(self) -> None:
        backend = _FakeJniBackend()
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen3-0.6b-q8_0")
        srv.start()
        try:
            base = f"http://127.0.0.1:{srv.port}"
            # Missing auth -> 401
            code, _ = self._request(f"{base}/v1/models")
            self.assertEqual(code, 401)
            # Wrong bearer -> 401
            code, _ = self._request(f"{base}/v1/models", headers={"Authorization": "Bearer wrong"})
            self.assertEqual(code, 401)
            # Query-string token MUST be rejected -> 401
            code, _ = self._request(f"{base}/v1/models?token={srv.token}")
            self.assertEqual(code, 401)
            code, _ = self._request(f"{base}/v1/models?api_key={srv.token}")
            self.assertEqual(code, 401)
            # Valid bearer header -> 200
            code, body = self._request(f"{base}/v1/models", headers={"Authorization": f"Bearer {srv.token}"})
            self.assertEqual(code, 200)
            parsed = json.loads(body)
            self.assertEqual(parsed["data"][0]["id"], "qwen3-0.6b-q8_0")
            self.assertNotIn(srv.token, body)
        finally:
            srv.stop()

    def test_streaming_sse_and_utf8_and_non_thinking_default(self) -> None:
        backend = _FakeJniBackend(chunks=["Salut ", "café ", "日本語 ", "🚀"])
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen3-0.6b-q8_0")
        srv.start()
        try:
            base = f"http://127.0.0.1:{srv.port}"
            code, body = self._request(
                f"{base}/v1/chat/completions",
                method="POST",
                headers={
                    "Authorization": f"Bearer {srv.token}",
                    "Content-Type": "application/json",
                },
                body={
                    "model": "qwen3-0.6b-q8_0",
                    "stream": True,
                    "max_tokens": 64,
                    "messages": [
                        {"role": "system", "content": "Be brief."},
                        {"role": "user", "content": [{"type": "text", "text": "Say hi"}]},
                    ],
                },
            )
            self.assertEqual(code, 200)
            self.assertIn("data: [DONE]", body)
            deltas = []
            for line in body.splitlines():
                if line.startswith("data: ") and line != "data: [DONE]":
                    obj = json.loads(line[6:])
                    delta = obj["choices"][0]["delta"]
                    if "content" in delta:
                        deltas.append(delta["content"])
            self.assertEqual("".join(deltas), "Salut café 日本語 🚀")
            self.assertFalse(backend.last_enable_thinking)
            self.assertEqual(backend.last_messages[1]["content"], "Say hi")
        finally:
            srv.stop()

    def test_qwen4_tools_reach_template_and_return_openai_tool_calls(self) -> None:
        backend = _FakeJniBackend(chunks=[
            "<tool_call>\n",
            '{"name":"get_time","arguments":{"timezone":"UTC"}}',
            "\n</tool_call>",
        ])
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen4-35b-a3b-tarkh-96e")
        srv.start()
        try:
            tool = {"type": "function", "function": {"name": "get_time", "parameters": {"type": "object"}}}
            code, body = self._request(
                f"http://127.0.0.1:{srv.port}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {srv.token}", "Content-Type": "application/json"},
                body={
                    "model": "qwen4-35b-a3b-tarkh-96e",
                    "messages": [{"role": "user", "content": "What time is it?"}],
                    "tools": [tool],
                    "tool_choice": "auto",
                },
            )
            self.assertEqual(code, 200, body)
            response = json.loads(body)
            choice = response["choices"][0]
            self.assertEqual(choice["finish_reason"], "tool_calls")
            self.assertEqual(choice["message"]["content"], "")
            self.assertEqual(choice["message"]["tool_calls"][0]["function"], {
                "name": "get_time", "arguments": '{"timezone": "UTC"}',
            })
            self.assertEqual(backend.last_template_input["tools"], [tool])
            self.assertNotIn("<tool_call>", body)
        finally:
            srv.stop()

    def test_streaming_qwen4_tool_call_is_not_leaked_as_content(self) -> None:
        backend = _FakeJniBackend(chunks=[
            "I will check. ",
            '<tool_call>{"name":"read_file","arguments":{"path":"/tmp/a.txt"}}</tool_call>',
        ])
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen4-35b-a3b-tarkh-96e")
        srv.start()
        try:
            code, body = self._request(
                f"http://127.0.0.1:{srv.port}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {srv.token}", "Content-Type": "application/json"},
                body={
                    "model": "qwen4-35b-a3b-tarkh-96e",
                    "stream": True,
                    "messages": [{"role": "user", "content": "Read it"}],
                    "tools": [{"type": "function", "function": {"name": "read_file", "parameters": {}}}],
                },
            )
            self.assertEqual(code, 200, body)
            self.assertNotIn("<tool_call>", body)
            frames = [json.loads(line[6:]) for line in body.splitlines()
                      if line.startswith("data: ") and line != "data: [DONE]"]
            content = "".join(frame["choices"][0].get("delta", {}).get("content", "") for frame in frames)
            self.assertEqual(content, "I will check.")
            tool_deltas = [tc for frame in frames for tc in frame["choices"][0].get("delta", {}).get("tool_calls", [])]
            self.assertEqual(tool_deltas[0]["function"]["name"], "read_file")
            self.assertEqual(tool_deltas[0]["index"], 0)
            self.assertEqual(frames[-1]["choices"][0]["finish_reason"], "tool_calls")
        finally:
            srv.stop()

    def test_minicpm5_native_xml_parser_returns_typed_openai_arguments(self) -> None:
        raw_xml = (
            '<function name="set_reminder"><param name="label">Water plants</param>'
            '<param name="count">3</param><param name="enabled">true</param></function>'
        )
        backend = _FakeJniBackend(
            chunks=[raw_xml],
            native_final={
                "parsed_content": "I will set it.",
                "tool_calls": [{
                    "id": "call_0",
                    "type": "function",
                    "function": {
                        "name": "set_reminder",
                        "arguments": '{"label":"Water plants","count":3,"enabled":true}',
                    },
                }],
            },
        )
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="minicpm5-15b-a2.5b-q4-k-m")
        srv.start()
        try:
            code, body = self._request(
                f"http://127.0.0.1:{srv.port}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {srv.token}", "Content-Type": "application/json"},
                body={
                    "model": "minicpm5-15b-a2.5b-q4-k-m",
                    "messages": [{"role": "user", "content": "Remind me"}],
                    "tools": [{"type": "function", "function": {
                        "name": "set_reminder",
                        "parameters": {"type": "object", "properties": {
                            "label": {"type": "string"},
                            "count": {"type": "integer"},
                            "enabled": {"type": "boolean"},
                        }},
                    }}],
                },
            )
            self.assertEqual(code, 200, body)
            choice = json.loads(body)["choices"][0]
            self.assertEqual(choice["finish_reason"], "tool_calls")
            self.assertEqual(choice["message"]["content"], "I will set it.")
            call = choice["message"]["tool_calls"][0]
            self.assertEqual(call["function"]["name"], "set_reminder")
            self.assertEqual(json.loads(call["function"]["arguments"]), {
                "label": "Water plants", "count": 3, "enabled": True,
            })
            self.assertNotIn("<function", body)
        finally:
            srv.stop()

    def test_stale_tool_enabled_model_pin_cannot_run_on_basic_qwen3(self) -> None:
        backend = _FakeJniBackend()
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen3-0.6b-q8_0")
        srv.start()
        try:
            code, body = self._request(
                f"http://127.0.0.1:{srv.port}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {srv.token}", "Content-Type": "application/json"},
                body={
                    "model": "qwen4-35b-a3b-tarkh-96e",
                    "messages": [{"role": "user", "content": "Use a tool"}],
                    "tools": [{"type": "function", "function": {"name": "terminal", "parameters": {}}}],
                },
            )
            self.assertEqual(code, 400, body)
            self.assertIn("model_not_loaded", body)
            self.assertEqual(backend.last_messages, [])
        finally:
            srv.stop()

    def test_tool_history_is_preserved_for_the_next_template_round(self) -> None:
        messages = local_llama_server.normalize_openai_messages([
            {"role": "assistant", "content": None, "tool_calls": [{
                "id": "call-1", "type": "function",
                "function": {"name": "get_time", "arguments": "{}"},
            }]},
            {"role": "tool", "tool_call_id": "call-1", "content": "12:00"},
        ])
        self.assertEqual(messages[0]["tool_calls"][0]["id"], "call-1")
        self.assertEqual(messages[1]["tool_call_id"], "call-1")

    def test_overlapping_requests_rejected_with_409_and_context_overflow_with_400(self) -> None:
        backend = _FakeJniBackend(chunks=["a", "b", "c", "d"], step_delay_s=0.15, n_ctx=256)
        srv = local_llama_server.LocalLlamaHttpServer(backend, model_id="qwen3-0.6b-q8_0")
        srv.start()
        try:
            base = f"http://127.0.0.1:{srv.port}"
            headers = {
                "Authorization": f"Bearer {srv.token}",
                "Content-Type": "application/json",
            }
            first_result: dict = {}

            def _run_first() -> None:
                c, b = self._request(
                    f"{base}/v1/chat/completions",
                    method="POST",
                    headers=headers,
                    body={"model": "qwen3-0.6b-q8_0", "stream": False, "max_tokens": 32,
                          "messages": [{"role": "user", "content": "first"}]},
                )
                first_result["code"] = c
                first_result["body"] = b

            t = threading.Thread(target=_run_first)
            t.start()
            time.sleep(0.08)

            # Second overlapping request MUST fail cleanly with 409 busy
            c2, b2 = self._request(
                f"{base}/v1/chat/completions",
                method="POST",
                headers=headers,
                body={"model": "qwen3-0.6b-q8_0", "stream": False, "max_tokens": 32,
                      "messages": [{"role": "user", "content": "second"}]},
            )
            self.assertEqual(c2, 409, b2)
            self.assertIn("busy", b2)
            t.join(timeout=5.0)
            self.assertEqual(first_result.get("code"), 200)

            # Context overflow MUST return 400 context_length_exceeded (never silent truncation)
            c3, b3 = self._request(
                f"{base}/v1/chat/completions",
                method="POST",
                headers=headers,
                body={"model": "qwen3-0.6b-q8_0", "stream": False, "max_tokens": 64,
                      "messages": [{"role": "user", "content": "x" * 1000}]},
            )
            self.assertEqual(c3, 400, b3)
            self.assertIn("context_length_exceeded", b3)
        finally:
            srv.stop()


if __name__ == "__main__":
    unittest.main()
