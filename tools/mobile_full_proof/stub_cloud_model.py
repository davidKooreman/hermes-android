"""Scripted OpenAI-compatible cloud model for the full-runtime emulator proof (NO inference).

Serves ``/v1/models`` and ``/v1/chat/completions`` (stream and non-stream) on the host; the emulator
reaches it at ``http://10.0.2.2:<port>/v1``. Keyword-driven on the typed first line of the latest user
message, emitting real ``tool_calls`` so a real on-device Hermes AIAgent turn dispatches them:

  "terminal demo"  -> terminal {"command": "echo $((6*7)); uname -a"}
  "python demo"    -> terminal {"command": "python3 -c 'print(2**10)'"}
  "phone status"   -> phone_status
  "open clock"     -> phone_open_app {"app": "Clock"}
  "read screen"    -> phone_screen_read {"max_elements": 40}
  "slow demo"      -> streams ~60 s of text in small chunks, ending with SLOW-DONE
After a tool result it answers with text quoting that result. Hermes's smart-approval reviewer
(system prompt "security reviewer") always gets ESCALATE, so flagged commands reach the human
approval card on the phone. Other auxiliary calls (titles) get a short text.

Usage: python3 stub_cloud_model.py --port 18799 --log /path/requests.jsonl
"""
from __future__ import annotations

import argparse
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "stub-cloud"
LOG = ""
SLOW_CHUNKS = 30
SLOW_DELAY_S = 2.0


def _text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(p.get("text", "") for p in content if isinstance(p, dict))
    return ""


def _call(name: str, args: dict) -> dict:
    return {"index": 0, "id": f"call_{name}_{int(time.time() * 1000) % 100000}", "type": "function",
            "function": {"name": name, "arguments": json.dumps(args)}}


def decide(body: dict):
    """(tool_call | None, text, slow)"""
    msgs = body.get("messages") or []
    system = " ".join(_text(m.get("content")) for m in msgs if m.get("role") == "system")
    if "security reviewer" in system:
        return None, "ESCALATE", False
    offered = {t.get("function", {}).get("name") for t in body.get("tools") or []}
    last = msgs[-1] if msgs else {}
    user = next((_text(m.get("content")) for m in reversed(msgs) if m.get("role") == "user"), "")
    user = user.strip().split("\n", 1)[0].lower()
    if last.get("role") == "tool":
        return None, "Tool result: " + _text(last.get("content"))[:700], False
    if "slow demo" in user:
        return None, "", True
    table = (
        ("terminal demo", "terminal", {"command": "echo $((6*7)); uname -a"}),
        ("python demo", "terminal", {"command": "python3 -c 'print(2**10)'"}),
        ("phone status", "phone_status", {}),
        ("open clock", "phone_open_app", {"app": "Clock"}),
        ("read screen", "phone_screen_read", {"max_elements": 40}),
    )
    for key, tool, args in table:
        if key in user:
            if tool not in offered:
                return None, f"The {tool} tool is not offered in this session ({len(offered)} tools).", False
            return _call(tool, args), "", False
    if not body.get("tools"):
        return None, "ok", False  # auxiliary call (title etc.)
    return None, f"stub-cloud here with {len(offered)} tools. Say: terminal demo, python demo, phone status, " \
                 "open clock, read screen, slow demo.", False


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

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
        self._json({"error": "not found"}, 404)

    def _chunk(self, delta: dict, finish=None, usage=None):
        chunk = {"id": "c1", "object": "chat.completion.chunk", "created": int(time.time()), "model": MODEL,
                 "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
        if usage:
            chunk["usage"] = usage
        data = f"data: {json.dumps(chunk)}\n\n".encode()
        self.wfile.write(f"{len(data):x}\r\n".encode() + data + b"\r\n")
        self.wfile.flush()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        tool_call, text, slow = decide(body)
        if LOG:
            with open(LOG, "a") as fh:
                fh.write(json.dumps({
                    "t": time.time(), "auth": bool(self.headers.get("Authorization")), "stream": bool(body.get("stream")),
                    "n_tools": len(body.get("tools") or []),
                    "tools_sample": sorted(t.get("function", {}).get("name", "") for t in body.get("tools") or [])[:60],
                    "last": [{"role": m.get("role"), "content": _text(m.get("content"))[:400]}
                             for m in (body.get("messages") or [])[-2:]],
                    "reply_tool": (tool_call or {}).get("function"), "reply_text": text[:200], "slow": slow}) + "\n")
        finish = "tool_calls" if tool_call else "stop"
        usage = {"prompt_tokens": 50, "completion_tokens": SLOW_CHUNKS * 3 if slow else 8,
                 "total_tokens": 50 + (SLOW_CHUNKS * 3 if slow else 8)}
        if not body.get("stream"):
            if slow:
                time.sleep(SLOW_CHUNKS * SLOW_DELAY_S)
                text = " ".join(f"part{i}" for i in range(SLOW_CHUNKS)) + " SLOW-DONE"
            msg = {"role": "assistant", "content": text or None}
            if tool_call:
                msg["tool_calls"] = [{k: v for k, v in tool_call.items() if k != "index"}]
            return self._json({"id": "c1", "object": "chat.completion", "created": 0, "model": MODEL,
                               "choices": [{"index": 0, "message": msg, "finish_reason": finish}], "usage": usage})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        if slow:
            self._chunk({"role": "assistant", "content": "Working slowly: "})
            for i in range(SLOW_CHUNKS):
                time.sleep(SLOW_DELAY_S)
                self._chunk({"content": f"part{i} "})
            self._chunk({"content": "SLOW-DONE"})
        elif tool_call:
            self._chunk({"role": "assistant", "tool_calls": [tool_call]})
        else:
            self._chunk({"role": "assistant", "content": text})
        self._chunk({}, finish=finish, usage=usage)
        data = b"data: [DONE]\n\n"
        self.wfile.write(f"{len(data):x}\r\n".encode() + data + b"\r\n0\r\n\r\n")
        self.wfile.flush()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18799)
    ap.add_argument("--log", default="")
    args = ap.parse_args()
    LOG = args.log
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
