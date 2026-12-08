"""Driver for test_mobile_full_integration_wire: the merged on-device config on REAL Hermes.

Runs under an interpreter with Hermes's dependencies, ``--source`` = the integrated fork tree. The home
is produced by the production ``ares_local_runtime.mobile_config.write_runtime_config`` (with the
``ares_phone`` plugin installed from an ``ares_plugins`` bundle exactly as the runtime archive ships it),
then one Ares-like client drives a real ``hermes_cli.web_server`` ``/api/ws`` session:

1. a turn on the on-device model (``providers.ares-local``, a 2048-token loopback stub) with every
   toolset enabled globally;
2. the same session switched to a cloud provider (``config.set model --provider host-stub --session``);
3. switched back to the on-device model.

The embedded-platform seam is the fork's ``hermes_platform.mobile_runtime.runtime_platform`` (never
``sys.platform``), with the host contract variables pointing at real executables. Writes observations
to ``--out``; asserts nothing.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
PLUGIN_SRC = REPO / "hermes_plugins" / "ares_phone"
RUNTIME_PY = REPO / "android/local-runtime-android/src/main/python"
LOCAL_MODEL = "qwen3-0.6b-q8_0"
CLOUD_MODEL = "stub-cloud"


def serve(model_id: str, ctx: int, requests: list[dict]) -> tuple[ThreadingHTTPServer, str]:
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _json(self, obj, code=200):
            data = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path.rstrip("/").endswith("/models"):
                return self._json({"object": "list", "data": [{"id": model_id, "object": "model", "context_length": ctx}]})
            self._json({"error": "nf"}, 404)

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
            requests.append(body)
            text = f"{model_id} saw {len(body.get('tools') or [])} tools"
            if not body.get("stream"):
                return self._json({"id": "c", "object": "chat.completion", "created": 0, "model": model_id,
                                   "choices": [{"index": 0, "message": {"role": "assistant", "content": text},
                                                "finish_reason": "stop"}],
                                   "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}})
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for chunk in ({"choices": [{"index": 0, "delta": {"role": "assistant", "content": text}, "finish_reason": None}]},
                          {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                           "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}}):
                chunk.update({"id": "c", "object": "chat.completion.chunk", "created": 0, "model": model_id})
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}/v1"


def _names(body: dict) -> list[str]:
    return sorted(t.get("function", {}).get("name") for t in body.get("tools") or [])


def _turn_bodies(reqs: list[dict]) -> list[dict]:
    """Main-turn requests (auxiliary titling calls carry no user prompt marker we sent)."""
    return [b for b in reqs if any("PROMPT-" in str(m.get("content")) for m in b.get("messages") or [])]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", required=True)
    ap.add_argument("--home", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    sys.path[:0] = [args.source, str(RUNTIME_PY), str(HERE)]
    home = Path(args.home)
    home.mkdir(parents=True, exist_ok=True)
    os.environ.update(HERMES_HOME=str(home), HOME=str(home),
                      HERMES_MOBILE_SHELL=shutil.which("sh") or "/bin/sh",
                      HERMES_MOBILE_PYTHON=sys.executable)
    for k in ("OPENAI_BASE_URL", "OPENAI_API_KEY"):
        os.environ.pop(k, None)

    local_reqs: list[dict] = []
    cloud_reqs: list[dict] = []
    local_srv, local_url = serve(LOCAL_MODEL, 2048, local_reqs)
    cloud_srv, cloud_url = serve(CLOUD_MODEL, 131072, cloud_reqs)
    out: dict = {}
    try:
        bundle = home.parent / "runtime-source" / "ares_plugins" / "ares_phone"
        bundle.mkdir(parents=True, exist_ok=True)
        for f in PLUGIN_SRC.iterdir():
            if f.is_file() and f.suffix in (".py", ".yaml"):
                (bundle / f.name).write_bytes(f.read_bytes())
        from ares_local_runtime.mobile_config import write_runtime_config

        info = write_runtime_config(home, local_base_url=local_url, local_api_key="local-token",
                                    model_id=LOCAL_MODEL, context_length=2048, workspace=home / "workspace",
                                    bundled_plugins_root=bundle.parent)
        out["config_info"] = {k: v for k, v in info.items() if k != "path"}
        # The user adds a cloud provider (as Settings → Cloud providers → named endpoint does).
        with (home / "config.yaml").open("a", encoding="utf-8") as fh:
            fh.write(f"custom_providers:\n- name: host-stub\n  base_url: {cloud_url}\n  api_key: cloud-key\n"
                     f"  model: {CLOUD_MODEL}\n")
        out["config_text"] = (home / "config.yaml").read_text(encoding="utf-8").replace("local-token", "<redacted>")

        from hermes_platform import mobile_runtime

        mobile_runtime.runtime_platform = lambda: "android"

        import hermes_cli.web_server as web_server
        from starlette.testclient import TestClient
        from tui_gateway import server
        from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp
        from _phone_plugin_driver import Peer

        token = "integration-token"
        web_server._SESSION_TOKEN = token
        web_server.app.state.bound_host = "127.0.0.1"
        web_server.app.state.auth_required = False
        web_server.app.state.initial_profile = ""
        guarded = MobileHermesAsgiApp(web_server.app, session_token=token, model_ready_fn=lambda: True)
        with TestClient(guarded, base_url="http://127.0.0.1") as client:
            ares = Peer(client, token, answer=lambda p: ("result", json.dumps({"ok": True})))
            ares.call("client.capabilities", server_requests=True)
            out["declare"] = ares.call("client.capabilities", client_toolsets=["phone"]).get("result")
            sid = ares.call("session.create", cols=80)["result"]["session_id"]

            def turn(tag: str) -> dict:
                done = ares.turn(sid, f"PROMPT-{tag} say hi")
                payload = done.get("payload") or {}
                return {"text": str(payload.get("text", ""))[:300], "status": payload.get("status"),
                        "error": [e for e in ares.events if e.get("type") == "error"][-1:]}

            n_local = len(local_reqs)
            out["local_turn"] = turn("local1")
            bodies = _turn_bodies(local_reqs[n_local:])
            out["local_tools"] = [_names(b) for b in bodies]

            sw = ares.call("config.set", session_id=sid, key="model",
                           value=f"{CLOUD_MODEL} --provider host-stub --session")
            out["switch_cloud"] = sw.get("result") or sw.get("error")
            n_cloud = len(cloud_reqs)
            out["cloud_turn"] = turn("cloud1")
            bodies = _turn_bodies(cloud_reqs[n_cloud:])
            out["cloud_tools"] = [_names(b) for b in bodies]

            sw = ares.call("config.set", session_id=sid, key="model",
                           value=f"{LOCAL_MODEL} --provider ares-local --session")
            out["switch_local"] = sw.get("result") or sw.get("error")
            n_local = len(local_reqs)
            out["local_turn_2"] = turn("local2")
            bodies = _turn_bodies(local_reqs[n_local:])
            out["local_tools_2"] = [_names(b) for b in bodies]
            ares.close()
            with server._sessions_lock:
                survivors = list(server._sessions.values())
                server._sessions.clear()
            for session in survivors:
                server._teardown_session(session, end_reason="test_end")
    except Exception as exc:  # report; the test asserts
        import traceback

        out["error"] = f"{type(exc).__name__}: {exc}"
        out["traceback"] = traceback.format_exc()[-3000:]
    finally:
        local_srv.shutdown()
        cloud_srv.shutdown()
    Path(args.out).write_text(json.dumps(out, default=str), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
