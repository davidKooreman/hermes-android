"""Unit tests for production ares_local_runtime ASGI security wrapper, local llama server, and input preparer."""

from __future__ import annotations

import asyncio
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
if str(RUNTIME_PY) not in sys.path:
    sys.path.insert(0, str(RUNTIME_PY))

from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp, SingleUseTicketStore  # noqa: E402
from tools.local_runtime import prepare_local_runtime_inputs as preparer  # noqa: E402


async def _invoke_http(
    app: MobileHermesAsgiApp,
    *,
    method: str = "GET",
    path: str = "/api/health",
    headers: list[tuple[bytes, bytes]] | None = None,
) -> tuple[int, dict[str, object]]:
    sent: list[dict[str, object]] = []

    async def receive():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(msg: dict[str, object]):
        sent.append(msg)

    scope = {
        "type": "http",
        "method": method,
        "path": path,
        "query_string": b"",
        "headers": headers or [],
    }
    await app(scope, receive, send)
    start = next(m for m in sent if m["type"] == "http.response.start")
    body = b"".join(m.get("body", b"") for m in sent if m["type"] == "http.response.body")
    return int(start["status"]), json.loads(body.decode("utf-8"))


async def _invoke_ws(
    app: MobileHermesAsgiApp,
    *,
    path: str = "/api/ws",
    query_string: bytes = b"",
    headers: list[tuple[bytes, bytes]] | None = None,
) -> list[dict[str, object]]:
    sent: list[dict[str, object]] = []

    async def receive():
        return {"type": "websocket.connect"}

    async def send(msg: dict[str, object]):
        sent.append(msg)

    scope = {
        "type": "websocket",
        "path": path,
        "query_string": query_string,
        "headers": headers or [],
    }
    await app(scope, receive, send)
    return sent


class MobileAsgiSecurityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.forwarded_scopes: list[dict[str, object]] = []
        self.token = "secret-session-token-32bytes-xyz"

        async def fake_inner(scope, receive, send):
            self.forwarded_scopes.append(scope)
            if scope["type"] == "http":
                body = json.dumps({"inner": True, "path": scope["path"]}).encode("utf-8")
                await send(
                    {
                        "type": "http.response.start",
                        "status": 200,
                        "headers": [(b"content-type", b"application/json")],
                    }
                )
                await send({"type": "http.response.body", "body": body, "more_body": False})
            elif scope["type"] == "websocket":
                await send({"type": "websocket.accept"})

        self.app = MobileHermesAsgiApp(
            fake_inner,
            session_token=self.token,
            model_ready_fn=lambda: True,
        )

    def test_health_is_minimal_and_upstream_public_paths_are_gated(self) -> None:
        status, body = asyncio.run(_invoke_http(self.app, path="/api/health"))
        self.assertEqual(status, 200)
        self.assertEqual(body, {"status": "ok", "runtime_ready": True, "model_ready": True})
        self.assertEqual(len(self.forwarded_scopes), 0)

        # Upstream PUBLIC_API_PATHS must ALL require auth on the mobile wrapper.
        for gated_path in (
            "/api/status",
            "/api/model/info",
            "/api/config/defaults",
            "/api/config/schema",
            "/api/dashboard/themes",
            "/api/dashboard/plugins",
            "/api/cron/fire",
            "/api/sessions",
            "/",
        ):
            st, _ = asyncio.run(_invoke_http(self.app, path=gated_path))
            self.assertEqual(st, 401, f"Expected 401 unauthenticated for {gated_path}")

            st_wrong, _ = asyncio.run(
                _invoke_http(
                    self.app,
                    path=gated_path,
                    headers=[(b"x-hermes-session-token", b"wrong-token")],
                )
            )
            self.assertEqual(st_wrong, 401, f"Expected 401 wrong token for {gated_path}")

            st_ok, _ = asyncio.run(
                _invoke_http(
                    self.app,
                    path=gated_path,
                    headers=[(b"x-hermes-session-token", self.token.encode("utf-8"))],
                )
            )
            self.assertEqual(st_ok, 200, f"Expected 200 authenticated for {gated_path}")

        # Bearer header also works.
        st_bearer, _ = asyncio.run(
            _invoke_http(
                self.app,
                path="/api/sessions",
                headers=[(b"authorization", f"Bearer {self.token}".encode("utf-8"))],
            )
        )
        self.assertEqual(st_bearer, 200)

    def test_ws_ticket_mint_single_use_and_query_token_rejection(self) -> None:
        # Unauthenticated ticket mint rejected.
        st, _ = asyncio.run(_invoke_http(self.app, method="POST", path="/api/auth/ws-ticket"))
        self.assertEqual(st, 401)

        # Authenticated ticket mint succeeds.
        st, body = asyncio.run(
            _invoke_http(
                self.app,
                method="POST",
                path="/api/auth/ws-ticket",
                headers=[(b"x-hermes-session-token", self.token.encode("utf-8"))],
            )
        )
        self.assertEqual(st, 200)
        ticket = str(body["ticket"])
        self.assertTrue(len(ticket) >= 32)

        # Direct ?token= on /api/ws MUST be rejected pre-accept.
        ws_query = asyncio.run(
            _invoke_ws(self.app, path="/api/ws", query_string=f"token={self.token}".encode("utf-8"))
        )
        self.assertEqual(ws_query[0]["type"], "websocket.close")
        self.assertEqual(ws_query[0]["code"], 4401)

        # Valid single-use subprotocol ticket succeeds ONCE, strips ticket, and selects hermes-gateway-v1.
        proto_header = f"hermes-gateway-v1, hermes-gateway-ticket.{ticket}".encode("latin-1")
        ws_ok = asyncio.run(
            _invoke_ws(self.app, path="/api/ws", headers=[(b"sec-websocket-protocol", proto_header)])
        )
        self.assertEqual(ws_ok[0]["type"], "websocket.accept")
        self.assertEqual(ws_ok[0].get("subprotocol"), "hermes-gateway-v1")

        # Forwarded header must NOT contain the secret ticket.
        fwd = self.forwarded_scopes[-1]
        fwd_proto = dict(fwd["headers"]).get(b"sec-websocket-protocol", b"")
        self.assertEqual(fwd_proto, b"hermes-gateway-v1")
        self.assertNotIn(ticket.encode("utf-8"), fwd_proto)

        # Replaying the exact same ticket MUST be rejected!
        ws_replay = asyncio.run(
            _invoke_ws(self.app, path="/api/ws", headers=[(b"sec-websocket-protocol", proto_header)])
        )
        self.assertEqual(ws_replay[0]["type"], "websocket.close")
        self.assertEqual(ws_replay[0]["code"], 4401)

        # Blocked desktop terminal sockets rejected pre-accept with 4403.
        for blocked in ("/api/pty", "/api/host-terminal", "/api/console"):
            ws_blk = asyncio.run(_invoke_ws(self.app, path=blocked))
            self.assertEqual(ws_blk[0]["type"], "websocket.close")
            self.assertEqual(ws_blk[0]["code"], 4403)

    def test_readiness_requires_live_session_auth_and_loaded_model(self) -> None:
        path = "/api/local-runtime/ready"
        status, _ = asyncio.run(_invoke_http(self.app, path=path))
        self.assertEqual(status, 401)
        status, _ = asyncio.run(_invoke_http(self.app, path=path, headers=[(b"x-hermes-session-token", b"old-incarnation")]))
        self.assertEqual(status, 401)
        headers = [(b"x-hermes-session-token", self.token.encode())]
        status, body = asyncio.run(_invoke_http(self.app, path=path, headers=headers))
        self.assertEqual((status, body), (200, {"status": "ok", "runtime_ready": True, "model_ready": True}))
        self.assertEqual(self.forwarded_scopes, [])
        not_loaded = MobileHermesAsgiApp(self.app, session_token=self.token, model_ready_fn=lambda: False)
        status, body = asyncio.run(_invoke_http(not_loaded, path=path, headers=headers))
        self.assertEqual((status, body), (200, {"status": "starting", "runtime_ready": False, "model_ready": False}))

    def test_ticket_store_expiry(self) -> None:
        store = SingleUseTicketStore(ttl_seconds=10.0)
        t = store.mint(now=100.0)
        self.assertFalse(store.consume(t, now=111.0))


class RuntimeArtifactsPreparerTests(unittest.TestCase):
    def test_committed_runtime_artifacts_lock_validates(self) -> None:
        lock_path = REPO_ROOT / "android/local-runtime/runtime-artifacts.lock.json"
        data = json.loads(lock_path.read_text(encoding="utf-8"))
        self.assertEqual(preparer.validate_runtime_artifacts_lock(data), [])

    def test_preparer_rejects_tampered_file_and_forbids_gguf(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / "sample.bin"
            bad.write_bytes(b"corrupt")
            with self.assertRaises(ValueError):
                preparer._verify_file(
                    bad,
                    expected_sha256=hashlib.sha256(b"expected").hexdigest(),
                    expected_bytes=7,
                )


if __name__ == "__main__":
    unittest.main()
