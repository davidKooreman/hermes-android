#!/usr/bin/env python3
"""Scripted Nous device-authorization and OpenAI-compatible inference server.

Synthetic grants only. Approval requires the browser's Approve link. No request
headers, form bodies, tokens, or credentials are logged. Use --cert/--key for the
HTTPS loopback proof; the CA certificate (never the private key) may be supplied
to Hermes through its documented SSL_CERT_FILE override.
"""
from __future__ import annotations

import argparse
import base64
import json
import ssl
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs

DEVICE_GRANT = "urn:ietf:params:oauth:grant-type:device_code"
USER_CODE = "NOUS-LOOP-42"
DEVICE_CODE = "scripted-device-code"


def jwt(tag: str) -> str:
    def segment(value: dict) -> str:
        return base64.urlsafe_b64encode(json.dumps(value).encode()).rstrip(b"=").decode()

    claims = {
        "sub": "scripted-loopback-user",
        "scope": "inference:invoke",
        "exp": int(time.time()) + 3600,
        "tag": tag,
    }
    return f"{segment({'alg': 'none', 'typ': 'JWT'})}.{segment(claims)}.scripted"


class State:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.approved = False
        self.device_requests = 0
        self.device_polls = 0
        self.refreshes = 0
        self.inference_calls = 0
        self.model_reads = 0
        self.issues = 0
        self.valid_refresh: set[str] = set()

    def issue(self) -> dict[str, object]:
        with self.lock:
            self.issues += 1
            refresh = f"scripted-refresh-{self.issues}"
            self.valid_refresh.add(refresh)
            return {
                "access_token": jwt(f"scripted-{self.issues}"),
                "refresh_token": refresh,
                "token_type": "Bearer",
                "expires_in": 3600,
                "scope": "inference:invoke",
            }

    def status(self) -> dict[str, object]:
        with self.lock:
            return {
                "approved": self.approved,
                "device_requests": self.device_requests,
                "device_polls": self.device_polls,
                "refreshes": self.refreshes,
                "inference_calls": self.inference_calls,
                "model_reads": self.model_reads,
                "user_code": USER_CODE,
                "reply": "NOUS-SCRIPTED-CLOUD-OK",
            }


def handler_for(state: State, origin: str) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: object) -> None:
            pass

        def send_bytes(self, status: int, body: bytes, content_type: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def json_response(self, status: int, value: object) -> None:
            self.send_bytes(status, json.dumps(value).encode(), "application/json")

        def html(self, body: str) -> None:
            page = f"""<!doctype html><html><head><meta name=viewport content='width=device-width,initial-scale=1'>
<title>Scripted Nous sign-in</title></head><body style='font-family:sans-serif;max-width:36rem;margin:3rem auto;padding:1rem'>
<h1>Scripted Nous sign-in</h1>{body}</body></html>"""
            self.send_bytes(200, page.encode(), "text/html; charset=utf-8")

        def do_GET(self) -> None:
            path = self.path.split("?", 1)[0].rstrip("/")
            if path == "/device":
                self.html(
                    f"<p>Device code: <strong style='font-family:monospace;font-size:2rem'>{USER_CODE}</strong></p>"
                    "<p>This is a local scripted authorization server.</p>"
                    "<a style='display:inline-block;padding:1rem;background:#274c77;color:white' "
                    "href='/approve'>Approve scripted sign-in</a>"
                )
                return
            if path == "/approve":
                with state.lock:
                    state.approved = True
                self.html("<p>Scripted sign-in approved.</p><p>Return to Ares Local Test.</p>")
                return
            if path == "/proof/status":
                self.json_response(200, state.status())
                return
            if path.endswith("/models"):
                with state.lock:
                    state.model_reads += 1
                self.json_response(200, {
                    "object": "list",
                    "data": [{"id": "oauth-e2e/model", "object": "model"}],
                })
                return
            self.json_response(404, {"error": "not_found"})

        def do_POST(self) -> None:
            raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            path = self.path.split("?", 1)[0].rstrip("/")
            content_type = self.headers.get("Content-Type", "")
            form = ({key: values[0] for key, values in parse_qs(raw.decode()).items()}
                    if "application/x-www-form-urlencoded" in content_type else {})
            if path == "/api/oauth/device/code":
                with state.lock:
                    state.device_requests += 1
                self.json_response(200, {
                    "device_code": DEVICE_CODE,
                    "user_code": USER_CODE,
                    "verification_uri": f"{origin}/device",
                    "verification_uri_complete": f"{origin}/device?user_code={USER_CODE}",
                    "expires_in": 300,
                    "interval": 1,
                })
                return
            if path == "/api/oauth/token":
                grant = form.get("grant_type", "")
                if grant == DEVICE_GRANT:
                    if form.get("device_code") != DEVICE_CODE:
                        self.json_response(400, {"error": "invalid_grant"})
                        return
                    with state.lock:
                        state.device_polls += 1
                        approved = state.approved
                    if not approved:
                        self.json_response(400, {
                            "error": "authorization_pending",
                            "error_description": "Waiting for scripted browser approval",
                        })
                        return
                    self.json_response(200, state.issue())
                    return
                if grant == "refresh_token":
                    presented = self.headers.get("x-nous-refresh-token", "")
                    with state.lock:
                        valid = presented in state.valid_refresh
                        state.valid_refresh.discard(presented)
                        if valid:
                            state.refreshes += 1
                    if not valid:
                        self.json_response(400, {"error": "invalid_grant"})
                        return
                    self.json_response(200, state.issue())
                    return
                self.json_response(400, {"error": "unsupported_grant_type"})
                return
            if path.endswith("/chat/completions"):
                with state.lock:
                    state.inference_calls += 1
                try:
                    body = json.loads(raw or b"{}")
                except json.JSONDecodeError:
                    body = {}
                model = body.get("model") or "oauth-e2e/model"
                reply = "NOUS-SCRIPTED-CLOUD-OK"
                if body.get("stream"):
                    chunk = {
                        "id": "chatcmpl-scripted", "created": int(time.time()),
                        "model": model, "object": "chat.completion.chunk",
                    }
                    frames = [
                        {"choices": [{"index": 0, "delta": {"role": "assistant", "content": reply}, "finish_reason": None}]},
                        {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                         "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}},
                    ]
                    payload = b"".join(
                        f"data: {json.dumps({**chunk, **frame})}\n\n".encode() for frame in frames
                    ) + b"data: [DONE]\n\n"
                    self.send_bytes(200, payload, "text/event-stream")
                    return
                self.json_response(200, {
                    "id": "chatcmpl-scripted", "created": int(time.time()), "model": model,
                    "object": "chat.completion",
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
                })
                return
            self.json_response(404, {"error": "not_found"})

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=18443)
    parser.add_argument("--cert", type=Path)
    parser.add_argument("--key", type=Path)
    parser.add_argument("--status", type=Path, help="Write the initial non-secret listening status")
    parser.add_argument("--public-origin", help="Phone-visible origin when adb reverse changes the port")
    args = parser.parse_args()
    state = State()
    origin = args.public_origin or (
        f"https://127.0.0.1:{args.port}" if args.cert else f"http://127.0.0.1:{args.port}"
    )
    server = ThreadingHTTPServer(("127.0.0.1", args.port), handler_for(state, origin))
    server.daemon_threads = True
    if args.cert:
        if not args.key:
            parser.error("--key is required with --cert")
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(args.cert, args.key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    if args.status:
        args.status.write_text(json.dumps({"origin": origin, **state.status()}))
    print(json.dumps({"origin": origin, "user_code": USER_CODE}), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
