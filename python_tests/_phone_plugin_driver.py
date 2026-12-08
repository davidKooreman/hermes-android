"""Driver for test_ares_phone_plugin_hermes: real Hermes standalone dashboard + the ares_phone plugin.

Runs under an interpreter with Hermes's dependencies, ``--source`` = a Hermes tree. A scripted
OpenAI-compatible model (no inference) asks for ``phone_screen_read`` whenever that tool is offered;
real ``hermes_cli.web_server.app`` /api/ws (legacy tui_gateway path, as on the phone and on a remote
``hermes dashboard``), real plugin discovery from ``$HERMES_HOME/plugins/ares_phone``, a real AIAgent
turn, and a fake Ares client answering the ``client.tool`` server request. Writes observations to
``--out``; asserts nothing.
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

PLUGIN_SRC = Path(__file__).resolve().parents[1] / "hermes_plugins" / "ares_phone"
RUNTIME_PY = Path(__file__).resolve().parents[1] / "android/local-runtime-android/src/main/python"
MODEL = "scripted-phone-model"
WAIT = 90.0


class ScriptedModel:
    """Chat-completions stand-in: calls phone_screen_read once per conversation if offered, else answers text."""

    def __init__(self):
        self.requests: list[dict] = []

    def handle(self, body: dict) -> tuple[list[dict], str]:
        self.requests.append(body)
        names = [t.get("function", {}).get("name") for t in body.get("tools") or []]
        msgs = body.get("messages") or []
        tool_msgs = [m for m in msgs if m.get("role") == "tool"]
        if "phone_screen_read" in names and not tool_msgs:
            return ([{"index": 0, "id": "call_phone_1", "type": "function",
                      "function": {"name": "phone_screen_read", "arguments": "{\"max_elements\": 40}"}}], "tool_calls")
        text = "done: " + (str(tool_msgs[-1].get("content"))[:300] if tool_msgs else "no tools")
        return ([{"text": text}], "stop")


def serve_model(model: ScriptedModel) -> tuple[ThreadingHTTPServer, str]:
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
                return self._json({"object": "list", "data": [{"id": MODEL, "object": "model", "context_length": 131072}]})
            self._json({"error": "nf"}, 404)

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
            parts, finish = model.handle(body)
            tool_calls = [p for p in parts if "function" in p]
            text = "".join(p.get("text", "") for p in parts if "text" in p)
            if not body.get("stream"):
                msg = {"role": "assistant", "content": text or None}
                if tool_calls:
                    msg["tool_calls"] = [{k: v for k, v in tc.items() if k != "index"} for tc in tool_calls]
                return self._json({"id": "c1", "object": "chat.completion", "created": 0, "model": MODEL,
                                   "choices": [{"index": 0, "message": msg, "finish_reason": finish}],
                                   "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}})
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            delta = {"role": "assistant"}
            if tool_calls:
                delta["tool_calls"] = tool_calls
            else:
                delta["content"] = text
            for chunk in (
                {"choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": finish}],
                 "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}},
            ):
                chunk.update({"id": "c1", "object": "chat.completion.chunk", "created": 0, "model": MODEL})
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}/v1"


class Peer:
    def __init__(self, client, token, answer=None):
        resp = client.post("/api/auth/ws-ticket", headers={"Authorization": f"Bearer {token}"})
        try:
            ticket = resp.json()["ticket"]
        except Exception:
            raise RuntimeError(f"ws-ticket failed: {resp.status_code} {resp.text[:300]}") from None
        self._cm = client.websocket_connect(
            "ws://127.0.0.1/api/ws", subprotocols=["hermes-gateway-v1", f"hermes-gateway-ticket.{ticket}"])
        self.ws = self._cm.__enter__()
        self.frames: queue.Queue = queue.Queue()
        self.events: list[dict] = []
        self.client_tool_requests: list[dict] = []
        self.answer = answer  # callable(params) -> ("result", value) | ("error", (code, msg))
        self._n = 0
        threading.Thread(target=self._read, daemon=True).start()
        self.wait_event(lambda e: e["type"] == "gateway.ready")

    def _read(self):
        try:
            while True:
                for line in self.ws.receive_text().splitlines():
                    if line.strip():
                        self.frames.put(json.loads(line))
        except Exception:
            self.frames.put(None)

    def _pump(self, until, what):
        deadline = time.monotonic() + WAIT
        while time.monotonic() < deadline:
            try:
                frame = self.frames.get(timeout=0.1)
            except queue.Empty:
                continue
            if frame is None:
                raise RuntimeError(f"socket closed waiting for {what}")
            if frame.get("method") == "event":
                self.events.append(frame["params"])
            elif frame.get("method") == "client.tool" and "id" in frame:
                self.client_tool_requests.append(frame["params"])
                kind, value = self.answer(frame["params"]) if self.answer else ("error", (-32601, "no handler"))
                reply = {"jsonrpc": "2.0", "id": frame["id"]}
                if kind == "result":
                    reply["result"] = {"value": value}
                else:
                    reply["error"] = {"code": value[0], "message": value[1]}
                self.ws.send_text(json.dumps(reply))
            if (found := until(frame)) is not None:
                return found
        raise RuntimeError(f"timed out waiting for {what}")

    def wait_event(self, predicate):
        return self._pump(lambda f: f["params"] if f.get("method") == "event" and predicate(f["params"]) else None,
                          "event")

    def call(self, method, **params):
        self._n += 1
        rid = f"r{self._n}"
        self.ws.send_text(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}))
        return self._pump(lambda f: f if f.get("id") == rid else None, method)

    def turn(self, sid, text):
        self.call("prompt.submit", session_id=sid, text=text)
        return self.wait_event(lambda e: e["type"] == "message.complete" and e.get("session_id") == sid)

    def close(self):
        self._cm.__exit__(None, None, None)


def _offered(body: dict) -> list[str]:
    return sorted(n for n in (t.get("function", {}).get("name") for t in body.get("tools") or [])
                  if n and n.startswith("phone_"))


def _last_tool_content(body: dict) -> str:
    tools = [m for m in body.get("messages") or [] if m.get("role") == "tool"]
    return str(tools[-1].get("content")) if tools else ""


def _turn_tool_content(bodies: list[dict]) -> str:
    """The phone tool result the model saw during a turn (auxiliary calls such as titling carry none)."""
    for body in reversed(bodies):
        if content := _last_tool_content(body):
            return content
    return ""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", required=True)
    ap.add_argument("--home", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    sys.path[:0] = [args.source, str(RUNTIME_PY)]
    home = Path(args.home)
    (home / "workspace").mkdir(parents=True, exist_ok=True)
    shutil.copytree(PLUGIN_SRC, home / "plugins" / "ares_phone",
                    ignore=shutil.ignore_patterns("__pycache__"), dirs_exist_ok=True)
    os.environ.update(HERMES_HOME=str(home), HOME=str(home))
    model = ScriptedModel()
    srv, base_url = serve_model(model)
    os.environ.update(OPENAI_BASE_URL=base_url, OPENAI_API_KEY="scripted")
    # No platform_toolsets: "all toolsets" is the leak case a non-declaring session must not inherit.
    (home / "config.yaml").write_text("\n".join([
        "model:", "  provider: custom", f"  default: {MODEL}", f"  base_url: {base_url}", "  context_length: 131072",
        "plugins:", "  enabled: [ares_phone]",
        "terminal:", f"  cwd: {home / 'workspace'}", "dashboard:", "  turn_isolation: false", ""]), encoding="utf-8")

    import hermes_cli.web_server as web_server
    from starlette.testclient import TestClient
    from tui_gateway import server

    token = "phone-test-token"
    web_server._SESSION_TOKEN = token
    web_server.app.state.bound_host = "127.0.0.1"
    web_server.app.state.auth_required = False
    web_server.app.state.initial_profile = ""
    from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp
    guarded = MobileHermesAsgiApp(web_server.app, session_token=token, model_ready_fn=lambda: True)
    out: dict = {"source_file": server.__file__}
    screen = {"ok": True, "package": "com.android.settings", "elements": [{"id": "e1", "text": "Network & internet"}]}
    try:
        with TestClient(guarded, base_url="http://127.0.0.1") as client:
            # 1) Ares-like client: answers server requests and declares the phone toolset (separate call).
            ares = Peer(client, token, answer=lambda p: ("result", json.dumps(screen)))
            out["caps_server_requests"] = ares.call("client.capabilities", server_requests=True).get("result")
            decl = ares.call("client.capabilities", client_toolsets=["phone"])
            out["caps_declare"] = decl.get("result") or decl.get("error")
            sid = ares.call("session.create", cols=80)["result"]["session_id"]
            n0 = len(model.requests)
            done = ares.turn(sid, "what is on my screen?")
            reqs = model.requests[n0:]
            out["ares_offered"] = _offered(reqs[0]) if reqs else []
            out["ares_client_tool_requests"] = list(ares.client_tool_requests)
            out["ares_tool_result"] = _turn_tool_content(reqs)
            out["ares_complete_text"] = (done.get("payload") or {}).get("text", "")[:400]
            try:
                with server._sessions_lock:
                    agent = (server._sessions.get(sid) or {}).get("agent")
                from tools.registry import registry
                from hermes_cli.plugins import get_plugin_manager
                entry = registry.get_entry("phone_status")
                out["debug"] = {
                    "agent_enabled": getattr(agent, "enabled_toolsets", "?"),
                    "agent_disabled": getattr(agent, "disabled_toolsets", "?"),
                    "granted": sorted(getattr(agent, "client_toolsets_granted", ()) or ()),
                    "has_cb": getattr(agent, "client_tool_callback", None) is not None,
                    "agent_tool_names": sorted(t.get("function", {}).get("name") for t in (getattr(agent, "tools", None) or []))[:200],
                    "registry_entry": bool(entry), "registry_toolset": getattr(entry, "toolset", None),
                    "plugins": {k: getattr(v, "enabled", None) for k, v in get_plugin_manager()._plugins.items()},
                    "transport_decl": [sorted(getattr(t, "client_toolsets", ()) or ()) for t in (
                        (server._sessions.get(sid) or {}).get("transport").transports()
                        if hasattr((server._sessions.get(sid) or {}).get("transport"), "transports")
                        else [(server._sessions.get(sid) or {}).get("transport")])],
                }
            except Exception as exc:
                out["debug"] = f"{type(exc).__name__}: {exc}"

            # 2) Deny: the client answers an error -> the tool reports phone_unavailable (no hang).
            ares.answer = lambda p: ("error", (4403, "user denied"))
            sid2 = ares.call("session.create", cols=80)["result"]["session_id"]
            n1 = len(model.requests)
            t0 = time.monotonic()
            ares.turn(sid2, "read the screen again")
            out["deny_seconds"] = round(time.monotonic() - t0, 2)
            out["deny_tool_result"] = _turn_tool_content(model.requests[n1:])
            out["deny_client_tool_requests"] = len(ares.client_tool_requests) - len(out["ares_client_tool_requests"])
            ares.close()

            # 3) A client that never declared phone (TUI/Desktop/other): no phone tools at all.
            plain = Peer(client, token)
            plain.call("client.capabilities", server_requests=True)
            psid = plain.call("session.create", cols=80)["result"]["session_id"]
            n2 = len(model.requests)
            plain.turn(psid, "hello")
            out["plain_offered"] = _offered(model.requests[n2]) if len(model.requests) > n2 else ["<no request>"]
            out["plain_total_tools"] = len(model.requests[n2].get("tools") or []) if len(model.requests) > n2 else 0
            out["plain_client_tool_requests"] = plain.client_tool_requests
            plain.close()
            with server._sessions_lock:
                survivors = list(server._sessions.values())
                server._sessions.clear()
            for session in survivors:
                server._teardown_session(session, end_reason="test_end")
    except Exception as exc:  # report, the test asserts
        out["error"] = f"{type(exc).__name__}: {exc}"
    finally:
        srv.shutdown()
    Path(args.out).write_text(json.dumps(out), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
