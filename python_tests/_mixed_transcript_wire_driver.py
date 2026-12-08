"""Capture real legacy local-text -> cloud-tool -> long-cloud-text turns.

Runs with the isolated Hermes interpreter. All model endpoints are loopback stubs;
no real credentials, inference account, or remote server is used.
"""
from __future__ import annotations

import argparse
import json
import os
import queue
import shutil
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
PLUGIN_SRC = REPO / "hermes_plugins" / "ares_phone"
RUNTIME_PY = REPO / "android/local-runtime-android/src/main/python"
LOCAL_MODEL = "qwen3-0.6b-q8_0"
CLOUD_MODEL = "stub-cloud"


class Model:
    def __init__(self, name: str, context: int, tool: bool):
        self.name = name
        self.context = context
        self.tool = tool
        self.requests: list[dict] = []

    def reply(self, body: dict) -> tuple[str, list[dict] | None, str, list[str] | None]:
        self.requests.append(body)
        messages = body.get("messages") or []
        latest_user = next(
            (str(m.get("content") or "") for m in reversed(messages) if m.get("role") == "user"),
            "",
        )
        has_tool_result = any(m.get("role") == "tool" for m in messages)
        if self.tool and "MIXED-long" in latest_user:
            parts = ["Working slowly: ", *(f"part{i} " for i in range(30)), "SLOW-DONE"]
            return "".join(parts), None, "stop", parts
        if self.tool and "MIXED-cloud" in latest_user and not has_tool_result:
            return "", [{
                "index": 0,
                "id": "call_terminal_python",
                "type": "function",
                "function": {
                    "name": "terminal",
                    "arguments": json.dumps({"command": "python3 -c 'print(2**10)'"}),
                },
            }], "tool_calls", None
        if self.tool and "MIXED-cloud" in latest_user and has_tool_result:
            return "\n\nTool result: 1024", None, "stop", None
        return f"{self.name} text response", None, "stop", None


def serve(model: Model) -> tuple[ThreadingHTTPServer, str]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def json_response(self, value, status=200):
            data = json.dumps(value).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path.rstrip("/").endswith("/models"):
                return self.json_response({"object": "list", "data": [{
                    "id": model.name, "object": "model", "context_length": model.context,
                }]})
            self.json_response({"error": "not found"}, 404)

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
            text, calls, finish, parts = model.reply(body)
            message = {"role": "assistant", "content": text or None}
            if calls:
                message["tool_calls"] = [{k: v for k, v in call.items() if k != "index"} for call in calls]
            if not body.get("stream"):
                return self.json_response({
                    "id": "mixed", "object": "chat.completion", "created": 0, "model": model.name,
                    "choices": [{"index": 0, "message": message, "finish_reason": finish}],
                    "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15},
                })
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            chunks = []
            for index, part in enumerate(parts or [text]):
                delta = {"role": "assistant"} if index == 0 else {}
                if calls:
                    delta["tool_calls"] = calls
                else:
                    delta["content"] = part
                chunks.append({"choices": [{"index": 0, "delta": delta, "finish_reason": None}]})
                if parts is not None:
                    time.sleep(0.005)
            chunks.append(
                {"choices": [{"index": 0, "delta": {}, "finish_reason": finish}],
                 "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}},
            )
            for chunk in chunks:
                chunk.update({"id": "mixed", "object": "chat.completion.chunk", "created": 0, "model": model.name})
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_address[1]}/v1"


def event_view(event: dict) -> dict:
    """Keep the identity/receipt/text evidence, not prompts, secrets, or huge info maps."""
    payload = event.get("payload") or {}
    return {
        "type": event.get("type"),
        "session_id": event.get("session_id"),
        "turn_id": event.get("turn_id"),
        "payload_turn_id": payload.get("turn_id"),
        "text": payload.get("text") if event.get("type") in {
            "message.delta", "message.interim", "message.complete",
        } else None,
        "status": payload.get("status"),
        "persisted_turn": payload.get("persisted_turn"),
        "stored_session_id": payload.get("stored_session_id"),
        "model": payload.get("model"),
        "provider": payload.get("provider"),
    }


def row_view(row: dict) -> dict:
    return {key: row.get(key) for key in (
        "id", "role", "content", "finish_reason", "tool_call_id", "tool_calls", "display_kind",
    ) if key in row}


def main() -> int:
    from _phone_plugin_driver import Peer

    class ApprovalPeer(Peer):
        def _pump(self, until, what):
            deadline = time.monotonic() + 90.0
            while time.monotonic() < deadline:
                try:
                    frame = self.frames.get(timeout=0.1)
                except queue.Empty:
                    continue
                if frame is None:
                    raise RuntimeError(f"socket closed waiting for {what}")
                if frame.get("method") == "event":
                    self.events.append(frame["params"])
                elif frame.get("method") == "approval" and "id" in frame:
                    self.ws.send_text(json.dumps({
                        "jsonrpc": "2.0", "id": frame["id"], "result": {"choice": "once"},
                    }))
                if (found := until(frame)) is not None:
                    return found
            raise RuntimeError(f"timed out waiting for {what}")

    parser = argparse.ArgumentParser()
    parser.add_argument("--source", required=True)
    parser.add_argument("--home", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    sys.path[:0] = [args.source, str(RUNTIME_PY), str(HERE)]
    home = Path(args.home)
    home.mkdir(parents=True, exist_ok=True)
    os.environ.update(
        HERMES_HOME=str(home), HOME=str(home),
        HERMES_MOBILE_SHELL=shutil.which("sh") or "/bin/sh",
        HERMES_MOBILE_PYTHON=sys.executable,
    )
    for key in ("OPENAI_BASE_URL", "OPENAI_API_KEY"):
        os.environ.pop(key, None)
    local = Model(LOCAL_MODEL, 2048, False)
    cloud = Model(CLOUD_MODEL, 131072, True)
    local_server, local_url = serve(local)
    cloud_server, cloud_url = serve(cloud)
    out: dict = {}
    try:
        bundle = home.parent / "runtime-source" / "ares_plugins" / "ares_phone"
        bundle.mkdir(parents=True, exist_ok=True)
        for source in PLUGIN_SRC.iterdir():
            if source.is_file() and source.suffix in (".py", ".yaml"):
                (bundle / source.name).write_bytes(source.read_bytes())
        from ares_local_runtime.mobile_config import write_runtime_config
        write_runtime_config(
            home, local_base_url=local_url, local_api_key="local-token", model_id=LOCAL_MODEL,
            context_length=2048, workspace=home / "workspace", bundled_plugins_root=bundle.parent,
        )
        with (home / "config.yaml").open("a", encoding="utf-8") as config:
            config.write(
                f"custom_providers:\n- name: host-stub\n  base_url: {cloud_url}\n"
                f"  api_key: cloud-key\n  model: {CLOUD_MODEL}\n"
            )
        from hermes_platform import mobile_runtime
        mobile_runtime.runtime_platform = lambda: "android"
        import hermes_cli.web_server as web_server
        from starlette.testclient import TestClient
        from tui_gateway import server
        from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp
        from agent import persisted_turn_receipt as receipt_module

        original_receipt = receipt_module.persisted_turn_receipt
        receipt_diagnostics = []

        def capture_receipt(messages, start, history, raw, status, **kwargs):
            committed = receipt_module.committed_row_id
            receipt_diagnostics.append({
                "start": start,
                "history_ids": [committed(row) for row in history],
                "history_rows": [{
                    "role": row.get("role"), "id": committed(row),
                    "display_kind": row.get("display_kind"),
                    "content": str(row.get("content") or "")[:100],
                } for row in history],
                "message_count": len(messages) if isinstance(messages, list) else None,
                "prefix_ids": [committed(row) for row in messages[:start]] if isinstance(start, int) else None,
                "prefix_rows": [{
                    "role": row.get("role"), "id": committed(row),
                    "display_kind": row.get("display_kind"),
                    "content": str(row.get("content") or "")[:100],
                } for row in messages[:start]] if isinstance(start, int) else None,
                "tail": [{
                    "role": row.get("role"), "id": committed(row),
                    "keys": sorted(key for key in row if key in ("_row_id", "_db_persisted")),
                } for row in messages[start:]] if isinstance(start, int) else None,
                "compression_unchanged": kwargs.get("compression_unchanged"),
                "status": status,
            })
            return original_receipt(messages, start, history, raw, status, **kwargs)

        receipt_module.persisted_turn_receipt = capture_receipt
        out["receipt_diagnostics"] = receipt_diagnostics
        original_server_receipt = server._persisted_turn_receipt
        raw_histories = []

        def capture_raw_history(st, raw, status):
            raw_histories.append([{
                "role": row.get("role"),
                "id": receipt_module.committed_row_id(row),
                "display_kind": row.get("display_kind"),
                "content": str(row.get("content") or "")[:100],
            } for row in st.history])
            return original_server_receipt(st, raw, status)

        server._persisted_turn_receipt = capture_raw_history
        out["raw_receipt_histories"] = raw_histories

        token = "mixed-transcript-token"
        web_server._SESSION_TOKEN = token
        web_server.app.state.bound_host = "127.0.0.1"
        web_server.app.state.auth_required = False
        web_server.app.state.initial_profile = ""
        guarded = MobileHermesAsgiApp(web_server.app, session_token=token, model_ready_fn=lambda: True)
        with TestClient(guarded, base_url="http://127.0.0.1") as client:
            def history():
                response = client.get(
                    f"/api/sessions/{stored}/messages",
                    params={"limit": 60, "order": "latest", "inline_images": "false"},
                    headers={"Authorization": f"Bearer {token}"},
                )
                payload = response.json()
                return response.status_code, payload

            peer = ApprovalPeer(client, token)
            peer.call("client.capabilities", server_requests=True)
            created = peer.call("session.create", cols=80)["result"]
            sid = created["session_id"]
            stored = created["stored_session_id"]
            out["created"] = {key: created.get(key) for key in (
                "session_id", "stored_session_id", "message_count",
            )}
            start = len(peer.events)
            local_done = peer.turn(sid, "MIXED-local say hello")
            out["local_events"] = [event_view(e) for e in peer.events[start:]]
            local_status, local_history = history()
            out["local_history_status"] = local_status
            out["local_history_envelope"] = {k: v for k, v in local_history.items() if k not in ("messages", "data")}
            out["local_history"] = [row_view(r) for r in local_history.get("messages", local_history.get("data", []))]

            start = len(peer.events)
            switched = peer.call(
                "config.set", session_id=sid, key="model",
                value=f"{CLOUD_MODEL} --provider host-stub --session",
            )
            out["switch_result"] = switched.get("result") or switched.get("error")
            out["switch_events"] = [event_view(e) for e in peer.events[start:]]
            switch_status, switch_history = history()
            out["switch_history_status"] = switch_status
            out["switch_history_envelope"] = {k: v for k, v in switch_history.items() if k not in ("messages", "data")}
            out["switch_history"] = [row_view(r) for r in switch_history.get("messages", switch_history.get("data", []))]

            start = len(peer.events)
            cloud_done = peer.turn(sid, "MIXED-cloud run python")
            out["cloud_events"] = [event_view(e) for e in peer.events[start:]]
            out["cloud_complete"] = event_view(cloud_done)
            cloud_status, cloud_history = history()
            out["cloud_history_status"] = cloud_status
            out["cloud_history_envelope"] = {k: v for k, v in cloud_history.items() if k not in ("messages", "data")}
            out["cloud_history"] = [row_view(r) for r in cloud_history.get("messages", cloud_history.get("data", []))]

            # Same mixed chat, immediately after the approved tool turn: this is
            # the emulator stub's 32-part non-tool response, with delay shortened.
            start = len(peer.events)
            long_done = peer.turn(sid, "MIXED-long slow demo")
            out["long_events"] = [event_view(e) for e in peer.events[start:]]
            out["long_complete"] = event_view(long_done)
            long_status, long_history = history()
            out["long_history_status"] = long_status
            out["long_history_envelope"] = {k: v for k, v in long_history.items() if k not in ("messages", "data")}
            out["long_history"] = [row_view(r) for r in long_history.get("messages", long_history.get("data", []))]

            resumed = peer.call("session.resume", session_id=stored, source="desktop", omit_messages=True, defer_history=True)
            resumed_result = resumed.get("result") or {}
            out["resume"] = {
                key: resumed_result.get(key) for key in (
                    "session_id", "session_key", "resumed", "message_count", "running", "status",
                    "messages_omitted",
                )
            }
            out["resume_info"] = {
                key: (resumed_result.get("info") or {}).get(key) for key in (
                    "stored_session_id", "model", "provider", "running",
                )
            }
            out["resume_error"] = resumed.get("error")
            with server._sessions_lock:
                session = server._sessions.get(sid) or {}
                agent = session.get("agent")
                out["identities"] = {
                    "runtime_before_after": sid,
                    "stored": stored,
                    "session_key": session.get("session_key"),
                    "agent_session_id": getattr(agent, "session_id", None),
                    "model": getattr(agent, "model", None),
                    "provider": getattr(agent, "provider", None),
                }
            peer.close()
            with server._sessions_lock:
                survivors = list(server._sessions.values())
                server._sessions.clear()
            for session in survivors:
                server._teardown_session(session, end_reason="test_end")
    except Exception as exc:
        import traceback
        out["error"] = f"{type(exc).__name__}: {exc}"
        out["traceback"] = traceback.format_exc()
    finally:
        local_server.shutdown()
        cloud_server.shutdown()
    Path(args.out).write_text(json.dumps(out, indent=2, default=str), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
