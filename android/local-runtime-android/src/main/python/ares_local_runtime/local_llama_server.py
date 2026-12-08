"""Authenticated loopback OpenAI-compatible HTTP server backed by in-process LlamaNative JNI.

Security & contract invariants:
- Binds strictly to ``127.0.0.1:0`` (OS-assigned ephemeral port on retained listening socket).
- Requires ``Authorization: Bearer <token>`` on EVERY endpoint using constant-time comparison.
- Rejects query-string tokens (``?token=``, ``?api_key=``, ``?access_token=``) with HTTP 401.
- Never logs bearer tokens or writes them into responses or telemetry.
- Delegates chat templating, tokenization, KV-cache prefill, and token generation to
  ``com.hermesagent.ares.localprobe.LlamaNative`` JNI (matching the verified ``libares_llama.so``
  JNI export symbols).
- Never silently truncates prompts: returns HTTP 400 ``context_length_exceeded`` if
  ``prompt_tokens + output_reserve > n_ctx``.
- Rejects overlapping inference calls cleanly with HTTP 409 ``busy``.
"""

from __future__ import annotations

import hmac
import http.server
import json
import re
import secrets
import select
import socket
import socketserver
import threading
import time
import urllib.parse
from typing import Any, Protocol


class LlamaBackend(Protocol):
    def model_info(self) -> dict[str, Any]: ...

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
    ) -> dict[str, Any]: ...

    def next_delta(self) -> dict[str, Any]: ...

    def end_generation(self) -> dict[str, Any]: ...

    def cancel(self) -> None: ...


class JniLlamaBackend:
    """In-process adapter calling ``com.hermesagent.ares.localprobe.LlamaNative`` via Chaquopy JNI."""

    def __init__(self) -> None:
        from java import jclass  # type: ignore[import-not-found]

        self._native = jclass("com.hermesagent.ares.localprobe.LlamaNative")

    def init(self) -> dict[str, Any]:
        return json.loads(str(self._native.init()))

    def load_model(
        self,
        model_path: str,
        *,
        draft_model_path: str = "",
        n_ctx: int = 2048,
        n_batch: int = 256,
        n_threads: int = 2,
    ) -> dict[str, Any]:
        return json.loads(
            str(self._native.loadModel(
                model_path,
                draft_model_path,
                int(n_ctx),
                int(n_batch),
                int(n_threads),
            ))
        )

    def model_info(self) -> dict[str, Any]:
        return json.loads(str(self._native.modelInfo()))

    def format_chat(self, messages_json: str, *, enable_thinking: bool = False) -> dict[str, Any]:
        return json.loads(str(self._native.formatChat(messages_json, bool(enable_thinking))))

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
    ) -> dict[str, Any]:
        raw = self._native.beginGeneration(
            messages_json,
            int(max_tokens),
            int(output_reserve),
            float(temperature),
            float(top_p),
            bool(enable_thinking),
            int(seed),
            stops_json,
        )
        return json.loads(str(raw))

    def next_delta(self) -> dict[str, Any]:
        return json.loads(str(self._native.nextDelta()))

    def end_generation(self) -> dict[str, Any]:
        return json.loads(str(self._native.endGeneration()))

    def cancel(self) -> None:
        self._native.cancel()

    def unload(self) -> dict[str, Any]:
        return json.loads(str(self._native.unload()))


def normalize_openai_messages(raw_messages: Any) -> list[dict[str, Any]]:
    """Normalize OpenAI chat messages (flattening structured text content arrays for llama.cpp)."""
    if not isinstance(raw_messages, list):
        return []
    out: list[dict[str, Any]] = []
    for msg in raw_messages:
        if not isinstance(msg, dict):
            continue
        role = str(msg.get("role") or "user")
        content = msg.get("content")
        if isinstance(content, list):
            parts: list[str] = []
            for part in content:
                if isinstance(part, dict) and part.get("type") == "text":
                    parts.append(str(part.get("text") or ""))
                elif isinstance(part, str):
                    parts.append(part)
            content_str = "\n".join(parts)
        elif content is None:
            content_str = ""
        else:
            content_str = str(content)
        normalized: dict[str, Any] = {"role": role, "content": content_str}
        if msg.get("name"):
            normalized["name"] = str(msg["name"])
        if msg.get("tool_call_id"):
            normalized["tool_call_id"] = str(msg["tool_call_id"])
        if isinstance(msg.get("tool_calls"), list):
            normalized["tool_calls"] = msg["tool_calls"]
        if msg.get("reasoning_content") is not None:
            normalized["reasoning_content"] = str(msg["reasoning_content"])
        out.append(normalized)
    return out


_QWEN_TOOL_CALL_RE = re.compile(r"<tool_call>\s*(.*?)\s*</tool_call>", re.DOTALL)


def parse_qwen_tool_response(text: str, completion_id: str) -> tuple[str, list[dict[str, Any]]]:
    """Convert Qwen4's templated tool-call blocks to OpenAI response objects.

    Malformed blocks remain ordinary content instead of being turned into a
    partially valid tool invocation.
    """
    matches = list(_QWEN_TOOL_CALL_RE.finditer(text))
    if not matches:
        return text, []
    calls: list[dict[str, Any]] = []
    for index, match in enumerate(matches):
        try:
            payload = json.loads(match.group(1))
            name = payload.get("name")
            if not isinstance(name, str) or not name:
                return text, []
            arguments = payload.get("arguments", {})
            if not isinstance(arguments, (dict, list, str)):
                return text, []
        except (ValueError, TypeError, AttributeError):
            return text, []
        calls.append({
            "id": f"{completion_id}-tool-{index}",
            "type": "function",
            "function": {
                "name": name,
                "arguments": arguments if isinstance(arguments, str) else json.dumps(arguments, ensure_ascii=False),
            },
        })
    return _QWEN_TOOL_CALL_RE.sub("", text).strip(), calls


def parse_tool_response(step: dict[str, Any], text: str, completion_id: str) -> tuple[str, list[dict[str, Any]]]:
    """Prefer llama.cpp's schema-aware parser, retaining Qwen's legacy fallback for fakes."""
    if "parsed_content" not in step:
        return parse_qwen_tool_response(text, completion_id)
    calls: list[dict[str, Any]] = []
    for index, raw_call in enumerate(step.get("tool_calls") or []):
        if not isinstance(raw_call, dict) or not isinstance(raw_call.get("function"), dict):
            continue
        function = raw_call["function"]
        name = function.get("name")
        if not isinstance(name, str) or not name:
            continue
        arguments = function.get("arguments", "{}")
        if not isinstance(arguments, (str, dict, list)):
            arguments = {}
        calls.append({
            "id": f"{completion_id}-tool-{index}",
            "type": "function",
            "function": {
                "name": name,
                "arguments": arguments if isinstance(arguments, str) else json.dumps(arguments, ensure_ascii=False),
            },
        })
    return str(step.get("parsed_content") or ""), calls


class _ThreadingLoopbackHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class LocalLlamaHttpServer:
    """Scoped, thread-safe authenticated OpenAI-compatible loopback HTTP server."""

    def __init__(
        self,
        backend: LlamaBackend,
        *,
        model_id: str = "qwen3-0.6b-q8_0",
        token: str | None = None,
        default_max_tokens: int = 256,
        max_tokens_cap: int = 512,
        min_output_reserve: int = 64,
        default_enable_thinking: bool = False,
    ) -> None:
        self.backend = backend
        self.model_id = model_id
        self.token = token or secrets.token_urlsafe(32)
        self.default_max_tokens = default_max_tokens
        self.max_tokens_cap = max_tokens_cap
        self.min_output_reserve = min_output_reserve
        self.default_enable_thinking = default_enable_thinking

        self._httpd: _ThreadingLoopbackHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self._port: int = 0
        self._req_counter = 0
        self._stats_lock = threading.Lock()
        self.last_generation_stats: dict[str, Any] = {}

    @property
    def port(self) -> int:
        return self._port

    def _next_completion_id(self) -> str:
        with self._stats_lock:
            self._req_counter += 1
            return f"chatcmpl-local-llama-{secrets.token_hex(12)}-{self._req_counter}"

    def _verify_bearer(self, auth_header: str, raw_path: str) -> bool:
        parsed = urllib.parse.urlsplit(raw_path)
        if parsed.query:
            qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            if "token" in qs or "api_key" in qs or "access_token" in qs:
                return False
        expected = f"Bearer {self.token}".encode("utf-8")
        return hmac.compare_digest(auth_header.encode("utf-8"), expected)

    def _build_handler_cls(self) -> type[http.server.BaseHTTPRequestHandler]:
        owner = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: Any) -> None:
                return

            def _send_json(self, status: int, payload: dict[str, Any]) -> None:
                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)
                self.wfile.flush()

            def _require_auth(self) -> bool:
                auth = self.headers.get("Authorization", "")
                if not owner._verify_bearer(auth, self.path):
                    self._send_json(
                        401,
                        {
                            "error": {
                                "message": "Unauthorized",
                                "type": "authentication_error",
                                "code": "unauthorized",
                            }
                        },
                    )
                    return False
                return True

            def _client_disconnected(self) -> bool:
                try:
                    readable, _, _ = select.select([self.connection], [], [], 0.0)
                    if readable:
                        peek = self.connection.recv(1, socket.MSG_PEEK)
                        if peek == b"":
                            return True
                except OSError:
                    return True
                return False

            def do_GET(self) -> None:
                if not self._require_auth():
                    return
                route = urllib.parse.urlsplit(self.path).path.rstrip("/")
                if route in ("/v1/models", "/models"):
                    info = owner.backend.model_info()
                    if not info.get("loaded"):
                        self._send_json(
                            503,
                            {
                                "error": {
                                    "message": "No local model loaded",
                                    "type": "service_unavailable",
                                    "code": "not_loaded",
                                }
                            },
                        )
                        return
                    self._send_json(
                        200,
                        {
                            "object": "list",
                            "data": [
                                {
                                    "id": owner.model_id,
                                    "object": "model",
                                    "created": int(time.time()),
                                    "owned_by": "ares-local-llama-jni",
                                    "meta": {
                                        "model_desc": info.get("model_desc", ""),
                                        "n_ctx": info.get("n_ctx", 0),
                                        "n_threads": info.get("n_threads", 0),
                                        "supports_enable_thinking": bool(
                                            info.get("supports_enable_thinking", False)
                                        ),
                                    },
                                }
                            ],
                        },
                    )
                    return
                self._send_json(404, {"error": {"message": "Not found", "type": "not_found_error"}})

            def do_POST(self) -> None:
                if not self._require_auth():
                    return
                route = urllib.parse.urlsplit(self.path).path.rstrip("/")
                if route not in ("/v1/chat/completions", "/chat/completions"):
                    self._send_json(404, {"error": {"message": "Not found", "type": "not_found_error"}})
                    return

                length = int(self.headers.get("Content-Length", "0") or "0")
                raw = self.rfile.read(length) if length > 0 else b"{}"
                try:
                    body = json.loads(raw.decode("utf-8"))
                except Exception as exc:
                    self._send_json(
                        400,
                        {"error": {"message": f"Invalid JSON body: {exc}", "type": "invalid_request_error"}},
                    )
                    return

                requested_model = str(body.get("model") or owner.model_id)
                if requested_model != owner.model_id:
                    self._send_json(
                        400,
                        {
                            "error": {
                                "message": f"Requested model '{requested_model}' is not loaded; select {owner.model_id} in Ares.",
                                "type": "invalid_request_error",
                                "code": "model_not_loaded",
                            }
                        },
                    )
                    return

                messages = normalize_openai_messages(body.get("messages"))
                if not messages:
                    self._send_json(
                        400,
                        {
                            "error": {
                                "message": "messages must be a non-empty array",
                                "type": "invalid_request_error",
                            }
                        },
                    )
                    return

                req_max_raw = body.get("max_completion_tokens") or body.get("max_tokens")
                if isinstance(req_max_raw, int) and req_max_raw > 0:
                    max_tokens = min(req_max_raw, owner.max_tokens_cap)
                else:
                    max_tokens = owner.default_max_tokens

                output_reserve = min(max_tokens, owner.min_output_reserve)
                temperature = float(body.get("temperature", 0.2) if body.get("temperature") is not None else 0.2)
                top_p = float(body.get("top_p", 0.9) if body.get("top_p") is not None else 0.9)
                seed_raw = body.get("seed")
                seed = int(seed_raw) if isinstance(seed_raw, int) else -1
                stream = bool(body.get("stream", False))

                # Basic-chat local profile uses non-thinking mode by default.
                enable_thinking = owner.default_enable_thinking
                ctk = body.get("chat_template_kwargs")
                if isinstance(ctk, dict) and "enable_thinking" in ctk:
                    enable_thinking = bool(ctk["enable_thinking"])

                stop_raw = body.get("stop")
                stops: list[str] = []
                if isinstance(stop_raw, str) and stop_raw:
                    stops = [stop_raw]
                elif isinstance(stop_raw, list):
                    stops = [str(s) for s in stop_raw if isinstance(s, str) and s]

                measurement_start = time.monotonic()
                tools = body.get("tools") if isinstance(body.get("tools"), list) else []
                tools_enabled = bool(tools)
                template_input: Any = messages
                if tools_enabled:
                    template_input = {
                        "messages": messages,
                        "tools": tools,
                        "tool_choice": body.get("tool_choice", "auto"),
                        "parallel_tool_calls": bool(body.get("parallel_tool_calls", False)),
                    }
                begin = owner.backend.begin_generation(
                    json.dumps(template_input, ensure_ascii=False),
                    max_tokens=max_tokens,
                    output_reserve=output_reserve,
                    temperature=temperature,
                    top_p=top_p,
                    enable_thinking=enable_thinking,
                    seed=seed,
                    stops_json=json.dumps(stops, ensure_ascii=False),
                )
                if not begin.get("ok"):
                    code = str(begin.get("error_code") or "engine_error")
                    if code == "busy":
                        status = 409
                    elif code in ("context_length_exceeded", "empty_prompt", "template_error"):
                        status = 400
                    elif code == "not_loaded":
                        status = 503
                    else:
                        status = 500
                    self._send_json(
                        status,
                        {
                            "error": {
                                "message": str(begin.get("error") or code),
                                "type": "invalid_request_error" if status == 400 else "server_error",
                                "code": code,
                                "prompt_tokens": begin.get("prompt_tokens"),
                                "output_reserve": begin.get("output_reserve"),
                                "n_ctx": begin.get("n_ctx"),
                            }
                        },
                    )
                    return

                cid = owner._next_completion_id()
                created = int(time.time())
                model_name = requested_model
                prompt_tokens = int(begin.get("prompt_tokens", 0))
                prefill_ms = int(begin.get("prefill_ms", 0))
                completion_tokens = 0
                decode_ms = 0
                total_ms = 0
                finish_reason = "stop"
                cancelled = False
                generated_pieces: list[str] = []
                step: dict[str, Any] = {}

                try:
                    if stream:
                        self.send_response(200)
                        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                        self.send_header("Cache-Control", "no-cache")
                        self.send_header("Connection", "close")
                        self.end_headers()

                        def _emit_sse(obj: dict[str, Any]) -> bool:
                            frame = f"data: {json.dumps(obj, ensure_ascii=False)}\n\n".encode("utf-8")
                            try:
                                self.wfile.write(frame)
                                self.wfile.flush()
                                return True
                            except OSError:
                                owner.backend.cancel()
                                return False

                        if not _emit_sse(
                            {
                                "id": cid,
                                "object": "chat.completion.chunk",
                                "created": created,
                                "model": model_name,
                                "choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": None}],
                            }
                        ):
                            return

                        observation_sequence = 0
                        while True:
                            if self._client_disconnected():
                                owner.backend.cancel()
                                break
                            step = owner.backend.next_delta()
                            if not step.get("ok"):
                                break
                            text = str(step.get("text") or "")
                            if text:
                                generated_pieces.append(text)
                            if tools_enabled:
                                text = ""  # never leak tool markup as assistant content
                            completion_tokens = int(step.get("completion_tokens", completion_tokens))
                            observation_sequence += 1
                            numeric_tokens = step.get("completion_tokens")
                            observation = None
                            if isinstance(numeric_tokens, int) and not isinstance(numeric_tokens, bool) and numeric_tokens >= 0:
                                observation = {
                                    "version": 1, "call_id": cid, "sequence": observation_sequence,
                                    "output_tokens": numeric_tokens,
                                    "elapsed_s": time.monotonic() - measurement_start,
                                    "terminal": bool(step.get("done")),
                                }
                            if text or observation is not None:
                                if not _emit_sse(
                                    {
                                        "id": cid,
                                        "object": "chat.completion.chunk",
                                        "created": created,
                                        "model": model_name,
                                        **({"ares_generation": observation} if observation is not None else {}),
                                        "choices": [
                                            {"index": 0, "delta": {"content": text}, "finish_reason": None}
                                        ],
                                    }
                                ):
                                    break
                            if step.get("done"):
                                finish_reason = str(step.get("finish_reason") or "stop")
                                decode_ms = int(step.get("decode_ms", 0))
                                total_ms = int(step.get("total_ms", 0))
                                if tools_enabled:
                                    response_content, response_tool_calls = parse_tool_response(
                                        step, "".join(generated_pieces), cid,
                                    )
                                    if response_tool_calls:
                                        finish_reason = "tool_calls"
                                    _emit_sse({
                                        "id": cid,
                                        "object": "chat.completion.chunk",
                                        "created": created,
                                        "model": model_name,
                                        "choices": [{
                                            "index": 0,
                                            "delta": {
                                                "content": response_content,
                                                **({"tool_calls": [
                                                    {**call, "index": index}
                                                    for index, call in enumerate(response_tool_calls)
                                                ]} if response_tool_calls else {}),
                                            },
                                            "finish_reason": None,
                                        }],
                                    })
                                _emit_sse(
                                    {
                                        "id": cid,
                                        "object": "chat.completion.chunk",
                                        "created": created,
                                        "model": model_name,
                                        "choices": [{"index": 0, "delta": {}, "finish_reason": finish_reason}],
                                        "usage": {
                                            "prompt_tokens": prompt_tokens,
                                            "completion_tokens": completion_tokens,
                                            "total_tokens": prompt_tokens + completion_tokens,
                                        },
                                    }
                                )
                                try:
                                    self.wfile.write(b"data: [DONE]\n\n")
                                    self.wfile.flush()
                                except OSError:
                                    pass
                                break
                    else:
                        while True:
                            if self._client_disconnected():
                                owner.backend.cancel()
                                cancelled = True
                                break
                            step = owner.backend.next_delta()
                            if not step.get("ok"):
                                self._send_json(
                                    500,
                                    {
                                        "error": {
                                            "message": str(step.get("error") or "decode error"),
                                            "type": "server_error",
                                        }
                                    },
                                )
                                return
                            text = str(step.get("text") or "")
                            if text:
                                generated_pieces.append(text)
                            completion_tokens = int(step.get("completion_tokens", completion_tokens))
                            if step.get("done"):
                                finish_reason = str(step.get("finish_reason") or "stop")
                                decode_ms = int(step.get("decode_ms", 0))
                                total_ms = int(step.get("total_ms", 0))
                                cancelled = bool(step.get("cancelled", False))
                                break

                        response_content = "".join(generated_pieces)
                        response_tool_calls: list[dict[str, Any]] = []
                        if tools_enabled:
                            response_content, response_tool_calls = parse_tool_response(step, response_content, cid)
                            if response_tool_calls:
                                finish_reason = "tool_calls"
                        if not cancelled:
                            self._send_json(
                                200,
                                {
                                    "id": cid,
                                    "object": "chat.completion",
                                    "created": created,
                                    "model": model_name,
                                    "choices": [
                                        {
                                            "index": 0,
                                            "message": {
                                                "role": "assistant",
                                                "content": response_content,
                                                **({"tool_calls": response_tool_calls} if response_tool_calls else {}),
                                            },
                                            "finish_reason": finish_reason,
                                        }
                                    ],
                                    "usage": {
                                        "prompt_tokens": prompt_tokens,
                                        "completion_tokens": completion_tokens,
                                        "total_tokens": prompt_tokens + completion_tokens,
                                    },
                                },
                            )
                finally:
                    with owner._stats_lock:
                        tok_s = (completion_tokens / (decode_ms / 1000.0)) if decode_ms > 0 else 0.0
                        owner.last_generation_stats = {
                            "prompt_tokens": prompt_tokens,
                            "completion_tokens": completion_tokens,
                            "prefill_ms": prefill_ms,
                            "decode_ms": decode_ms,
                            "total_ms": total_ms,
                            "decode_tok_s": round(tok_s, 2),
                            "finish_reason": finish_reason,
                        }
                    owner.backend.end_generation()

        return _Handler

    def start(self) -> int:
        if self._httpd is not None:
            return self._port
        httpd = _ThreadingLoopbackHTTPServer(("127.0.0.1", 0), self._build_handler_cls())
        self._port = int(httpd.server_address[1])
        self._httpd = httpd
        self._thread = threading.Thread(
            target=httpd.serve_forever,
            name="ares-local-llama-http",
            daemon=True,
        )
        self._thread.start()
        return self._port

    def stop(self) -> None:
        self.backend.cancel()
        if self._httpd is not None:
            try:
                self._httpd.shutdown()
                self._httpd.server_close()
            except Exception:
                pass
            self._httpd = None
        if self._thread is not None:
            self._thread.join(timeout=5.0)
            self._thread = None
        self._port = 0
