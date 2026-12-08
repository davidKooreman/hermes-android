"""Driver for test_standalone_runtime_wire: the phone's standalone runtime stack, minus JNI.

Runs under an interpreter that has Hermes's dependencies, with ``--source`` = a Hermes snapshot
extracted from the bundled runtime archive (exactly what the phone imports). It wires the production
``ares_local_runtime`` modules as ``runtime_service.start_local_hermes`` does: the real
``LocalLlamaHttpServer`` SSE stream, the real ``MobileHermesAsgiApp`` ticket guard and the real
``hermes_cli.web_server.app`` (no session authority), driven over its ``/api/ws``.

The llama backend is SYNTHETIC: fixed cumulative ``completion_tokens`` per step, no model. It stands
in for ``JniLlamaBackend`` only. Writes one JSON object of observations to ``--out``; asserts nothing.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import queue
import sys
import threading
import time

RUNTIME_PY = Path(__file__).resolve().parents[1] / "android/local-runtime-android/src/main/python"
MODEL = "qwen3-0.6b-q8_0"
STEPS = (("Hello", 4), (" from", 7), (" the phone", 12))  # (text, cumulative native tokens) — synthetic
WAIT = 60.0


class SyntheticNativeBackend:
    """Synthetic JniLlamaBackend stand-in: holds the first generation after its first step."""

    def __init__(self):
        self.release = threading.Event()
        self._held_once = False
        self._step = 0

    def model_info(self):
        # 65536: the desktop host has no embedded-mobile context floor relaxation (the phone uses 2048).
        return {"loaded": True, "n_ctx": 65536, "n_threads": 2, "model_desc": "synthetic"}

    def begin_generation(self, messages_json, **_kwargs):
        self._step = 0
        return {"ok": True, "prompt_tokens": 21}

    def next_delta(self):
        self._step += 1
        if self._step == 2 and not self._held_once:
            self._held_once = True
            self.release.wait(WAIT)
        text, tokens = STEPS[self._step - 1]
        done = self._step == len(STEPS)
        return {"ok": True, "text": text, "completion_tokens": tokens, "done": done,
                **({"finish_reason": "stop"} if done else {})}

    def end_generation(self):
        return {"ok": True}

    def cancel(self):
        self.release.set()


class Peer:
    def __init__(self, client, token):
        ticket = client.post("/api/auth/ws-ticket", headers={"Authorization": f"Bearer {token}"}).json()["ticket"]
        self._cm = client.websocket_connect(
            "ws://127.0.0.1/api/ws", subprotocols=["hermes-gateway-v1", f"hermes-gateway-ticket.{ticket}"])
        from starlette.websockets import WebSocketDisconnect
        try:
            self.ws = self._cm.__enter__()
        except WebSocketDisconnect as exc:
            raise RuntimeError(f"/api/ws refused before accept: code={exc.code} reason={exc.reason!r}") from None
        self.frames: queue.Queue = queue.Queue()
        self.events: list[dict] = []
        self._n = 0
        threading.Thread(target=self._read, daemon=True).start()
        self.ready = self.wait_event(lambda e: e["type"] == "gateway.ready")["payload"]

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

    def close(self):
        self._cm.__exit__(None, None, None)


def _speed(event):
    return ((event.get("payload") or {}).get("usage") or {}).get("generation_speed") or {}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", required=True)
    parser.add_argument("--home", required=True)
    parser.add_argument("--out", required=True)  # tui_gateway redirects stdout, so results go to a file
    args = parser.parse_args()
    sys.path[:0] = [args.source, str(RUNTIME_PY)]
    home = Path(args.home)
    (home / "workspace").mkdir(parents=True, exist_ok=True)
    os.environ.update(HERMES_HOME=str(home), HOME=str(home))

    from ares_local_runtime.local_llama_server import LocalLlamaHttpServer
    from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp

    backend = SyntheticNativeBackend()
    llama = LocalLlamaHttpServer(backend, model_id=MODEL, default_max_tokens=256, max_tokens_cap=512,
                                 min_output_reserve=64, default_enable_thinking=False)
    base_url = f"http://127.0.0.1:{llama.start()}/v1"
    # Production path (runtime_service.start_local_hermes): env contract, then merged config with the
    # named providers.ares-local entry. No OPENAI_* loopback pairing (V1) is exported any more.
    from ares_local_runtime.mobile_config import write_runtime_config
    from ares_local_runtime.runtime_service import prepare_mobile_environment

    prepare_mobile_environment(str(home), args.source, "", "", str(home / "tmp"), llama_token=llama.token)
    # 65536: the desktop host has no embedded-mobile context floor relaxation (the phone uses 2048).
    write_runtime_config(home, local_base_url=base_url, local_api_key=llama.token, model_id=MODEL,
                         context_length=65536, workspace=home / "workspace")

    import hermes_cli.web_server as web_server
    from starlette.testclient import TestClient
    from tui_gateway import server

    token = "synthetic-session-token"
    web_server._SESSION_TOKEN = token
    web_server.app.state.bound_host = "127.0.0.1"
    web_server.app.state.auth_required = False
    web_server.app.state.initial_profile = ""
    guarded = MobileHermesAsgiApp(web_server.app, session_token=token, model_ready_fn=lambda: True)
    from ruamel.yaml import YAML

    written = YAML(typ="safe").load((home / "config.yaml").read_text(encoding="utf-8"))
    out: dict = {"source_file": server.__file__,
                 "authority": getattr(web_server.app.state, "session_authority", None) is not None,
                 "config_model": written.get("model"), "config_keys": sorted(written),
                 "openai_env": sorted(k for k in os.environ if k.startswith("OPENAI_"))}
    try:
        with TestClient(guarded, base_url="http://127.0.0.1") as client:
            peer = Peer(client, token)
            out["ready"] = {k: peer.ready.get(k) for k in
                            ("generation_speed_stats", "generation_speed_live", "session_authority")}
            created = peer.call("session.create", cols=80)["result"]
            sid, stored = created["session_id"], created["stored_session_id"]
            out["binding"] = peer.call("session.stats", session_id=sid, generation_live=True)
            peer.call("prompt.submit", session_id=sid, text="hello")
            live = peer.wait_event(lambda e: e["type"] == "session.usage" and e.get("session_id") == sid
                                   and ((_speed(e).get("live") or {}).get("sample") or {}).get("output_tokens"))
            out["live"] = _speed(live)["live"]
            out["complete_before_live"] = any(e["type"] == "message.complete" for e in peer.events)
            backend.release.set()
            done = peer.wait_event(lambda e: e["type"] == "message.complete" and e.get("session_id") == sid)
            out["complete_speed"] = _speed(done)
            out["turn_provider"] = ((out["complete_speed"].get("latest") or {}).get("provider")
                                    or next((m.get("provider") for m in out["complete_speed"].get("models") or []), None))
            breakdown = peer.call("session.context_breakdown", session_id=sid)
            out["categories"] = [(c.get("id"), c.get("label")) for c in
                                 (breakdown.get("result") or {}).get("categories") or []]
            other = Peer(client, token)
            out["foreign_stats"] = other.call("session.stats", session_id=sid, generation_live=True)
            other.close()
            peer.close()

            with server._sessions_lock:  # process-exit equivalent: no live record or agent survives
                survivors = list(server._sessions.values())
                server._sessions.clear()
            for session in survivors:
                server._teardown_session(session, end_reason="test_restart")

            peer = Peer(client, token)
            resumed = peer.call("session.resume", session_id=stored, cols=80)["result"]
            out["restart_stats"] = peer.call("session.stats", session_id=resumed["session_id"], generation_live=True)
            peer.close()
    finally:
        backend.release.set()
        llama.stop()
    Path(args.out).write_text(json.dumps(out), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
