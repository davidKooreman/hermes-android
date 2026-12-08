#!/usr/bin/env python3
"""Scripted OAuth/PKCE + OpenAI-compatible provider for Ares emulator verification.

No real provider or credentials are contacted. OAuth codes, verifier and tokens stay in this
process's memory. The state file intentionally contains counters and public loopback URLs only.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import secrets
import signal
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

PROVIDER = "ares-oauth-fixture"
MODEL = "fixture-cloud"


class Fixture:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.codes: dict[str, str] = {}
        self.access_token = ""
        self.token_exchanges = 0
        self.chat_requests = 0
        self.state_path: Path | None = None

    def state(self, idp: str, inference: str) -> dict:
        with self.lock:
            return {
                "provider": PROVIDER,
                "model": MODEL,
                "idp_base": idp,
                "inference_base": inference,
                "token_exchanges": self.token_exchanges,
                "chat_requests": self.chat_requests,
            }

    def write_state(self, idp: str, inference: str) -> None:
        if self.state_path is not None:
            self.state_path.write_text(json.dumps(self.state(idp, inference), indent=2) + "\n")


def handler(fixture: Fixture, kind: str):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            return

        def json_response(self, value, status=200):
            data = json.dumps(value).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            parsed = urlparse(self.path)
            if kind == "oauth" and parsed.path == "/authorize":
                query = parse_qs(parsed.query)
                if query.get("code_challenge_method") != ["S256"] or not query.get("code_challenge"):
                    return self.json_response({"error": "pkce_required"}, 400)
                code = secrets.token_urlsafe(16)
                with fixture.lock:
                    fixture.codes[code] = query["code_challenge"][0]
                self.send_response(302)
                self.send_header("Location", query["redirect_uri"][0] + "?" + urlencode({
                    "code": code, "state": query.get("state", [""])[0]
                }))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                return
            if kind == "inference" and parsed.path == "/v1/models":
                if self.headers.get("Authorization") != f"Bearer {fixture.access_token}":
                    return self.json_response({"error": "unauthorized"}, 401)
                return self.json_response({"object": "list", "data": [{
                    "id": MODEL, "object": "model", "context_length": 131072
                }]})
            return self.json_response({"error": "not_found"}, 404)

        def do_POST(self):
            parsed = urlparse(self.path)
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length)
            if kind == "oauth" and parsed.path == "/token":
                form = {key: values[0] for key, values in parse_qs(raw.decode()).items()}
                challenge = fixture.codes.pop(form.get("code", ""), None)
                digest = hashlib.sha256(form.get("code_verifier", "").encode()).digest()
                expected = base64.urlsafe_b64encode(digest).decode().rstrip("=")
                if challenge is None or not secrets.compare_digest(challenge, expected):
                    return self.json_response({"error": "invalid_grant"}, 400)
                with fixture.lock:
                    fixture.access_token = "fixture-" + secrets.token_urlsafe(18)
                    fixture.token_exchanges += 1
                return self.json_response({
                    "access_token": fixture.access_token,
                    "refresh_token": "fixture-refresh",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                })
            if kind == "inference" and parsed.path == "/v1/chat/completions":
                if self.headers.get("Authorization") != f"Bearer {fixture.access_token}":
                    return self.json_response({"error": "unauthorized"}, 401)
                with fixture.lock:
                    fixture.chat_requests += 1
                try:
                    body = json.loads(raw or b"{}")
                except ValueError:
                    body = {}
                if body.get("stream"):
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Cache-Control", "no-store")
                    self.end_headers()
                    chunks = [
                        {"choices": [{"index": 0, "delta": {"role": "assistant", "content": "PHONE-OAUTH-OK."}, "finish_reason": None}]},
                        {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6}},
                    ]
                    for chunk in chunks:
                        chunk.update({"id": "fixture-chat", "object": "chat.completion.chunk", "created": 0, "model": MODEL})
                        self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
                    self.wfile.write(b"data: [DONE]\n\n")
                    self.wfile.flush()
                    return
                return self.json_response({
                    "id": "fixture-chat", "object": "chat.completion", "created": 0, "model": MODEL,
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "PHONE-OAUTH-OK."}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6},
                })
            return self.json_response({"error": "not_found"}, 404)

    return Handler


def write_plugin(root: Path, idp_base: str, inference_base: str) -> None:
    root.mkdir(parents=True, exist_ok=True)
    (root / "plugin.yaml").write_text(
        "name: ares-oauth-fixture\nkind: model-provider\nversion: 1.0.0\n"
        "description: Scripted phone OAuth verification provider (no real service)\nauthor: Ares tests\n",
        encoding="utf-8",
    )
    (root / "__init__.py").write_text(f'''from hermes_cli.auth_oauth_pkce_plugin import OAuthPKCEConfig, start_pkce_session
from providers import register_provider
from providers.base import ProviderProfile

CFG = OAuthPKCEConfig(client_id="ares-phone-fixture", authorize_url={idp_base!r} + "/authorize",
                      token_url={idp_base!r} + "/token", scopes=("inference",), timeout_seconds=300)

def start_pkce():
    session = start_pkce_session({PROVIDER!r}, CFG)
    # Test-only: lets the host drive the paste fallback without exposing the callback in logs.
    from pathlib import Path
    from hermes_constants import get_hermes_home
    handoff = Path(get_hermes_home()) / "ares-oauth-fixture-session"
    handoff.write_text(session.auth_url, encoding="utf-8")
    handoff.chmod(0o600)
    def on_complete(tokens):
        import uuid
        from agent.credential_pool import AUTH_TYPE_OAUTH, PooledCredential, load_pool
        load_pool({PROVIDER!r}).add_entry(PooledCredential(
            provider={PROVIDER!r}, id=uuid.uuid4().hex[:6], label="Scripted phone OAuth",
            auth_type=AUTH_TYPE_OAUTH, priority=0, source="manual:loopback_pkce",
            access_token=tokens["access_token"], refresh_token=tokens.get("refresh_token"),
            expires_at_ms=tokens.get("expires_at_ms"), base_url={inference_base!r} + "/v1"))
        return {{}}
    return {{"session": session, "on_complete": on_complete}}

def account_status():
    from agent.credential_pool import load_pool
    entries = load_pool({PROVIDER!r}).entries()
    return {{"logged_in": bool(entries), "source": "manual:loopback_pkce",
             "source_label": "Scripted phone OAuth", "has_refresh_token": bool(entries)}}

register_provider(ProviderProfile(
    name={PROVIDER!r}, display_name="Ares OAuth Fixture", description="Scripted on-device OAuth test",
    auth_type="oauth_external", base_url={inference_base!r} + "/v1", fallback_models=({MODEL!r},),
    account_card={{"name": "Ares OAuth Fixture", "flow": "pkce"}}, account_status=account_status,
    start_pkce_login=start_pkce))
''', encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, required=True)
    args = parser.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    fixture = Fixture()
    fixture.state_path = args.work / "state.json"
    oauth = ThreadingHTTPServer(("127.0.0.1", 0), handler(fixture, "oauth"))
    inference = ThreadingHTTPServer(("127.0.0.1", 0), handler(fixture, "inference"))
    idp_base = f"http://127.0.0.1:{oauth.server_address[1]}"
    inference_base = f"http://127.0.0.1:{inference.server_address[1]}"
    write_plugin(args.work / "plugin", idp_base, inference_base)
    threads = [threading.Thread(target=server.serve_forever, daemon=True) for server in (oauth, inference)]
    for thread in threads:
        thread.start()
    fixture.write_state(idp_base, inference_base)
    print(json.dumps(fixture.state(idp_base, inference_base)), flush=True)
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    try:
        while not stop.wait(0.2):
            fixture.write_state(idp_base, inference_base)
    finally:
        for server in (oauth, inference):
            server.shutdown()
            server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
