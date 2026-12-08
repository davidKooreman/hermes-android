"""Scripted OpenAI-compatible model for the phone-use emulator proof (NO inference).

Emits real `tool_calls` for phone tools so a real Hermes AIAgent turn dispatches them through the
`client.tool` bridge to Ares. Keyword-driven on the latest user message:

  "status"        -> phone_status
  "open clock"    -> phone_open_app {"app": "Clock"}
  "read"          -> phone_screen_read {"max_elements": 40}
  "tap <label>"   -> phone_tap on the element whose text/desc contains <label>, taken from the last
                     phone_screen_read result in the conversation
  "home"          -> phone_navigate {"action": "home"}
After a tool result it answers with a short text quoting that result. Only offers tools when Hermes
offered them (i.e. the session's client declared the phone toolset).

Usage: python scripted_model.py --port 18741   (serves /v1/models and /v1/chat/completions)
"""
from __future__ import annotations

import argparse
import json
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "scripted-phone-model"
LOG = __import__("os").environ.get("ARES_PROOF_MODEL_LOG", "")


def _text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(p.get("text", "") for p in content if isinstance(p, dict))
    return ""


def decide(body: dict):
    offered = {t.get("function", {}).get("name") for t in body.get("tools") or []}
    msgs = body.get("messages") or []
    last = msgs[-1] if msgs else {}
    user = next((_text(m.get("content")) for m in reversed(msgs) if m.get("role") == "user"), "").lower()
    # Ares appends Android prompt context after the typed text: key on the typed first line only.
    user = user.strip().split("\n", 1)[0]
    if "phone_status" not in offered:
        if last.get("role") == "tool":
            return None, "Phone result: " + _text(last.get("content"))[:600]
        return None, "No phone tools are available in this session."

    def call(name, args):
        return {"index": 0, "id": f"call_{name}", "type": "function",
                "function": {"name": name, "arguments": json.dumps(args)}}

    if "clock demo" in user:
        # One agentic turn: open Clock (approval while Ares is visible), then read, tap Timer, read.
        last_user = max(i for i, m in enumerate(msgs) if m.get("role") == "user")
        results = [m for m in msgs[last_user + 1:] if m.get("role") == "tool"]
        step = len(results)
        if step == 0:
            return call("phone_open_app", {"app": "Clock"}), ""
        if step in (1, 3):
            return call("phone_screen_read", {"max_elements": 40}), ""
        if step == 2:
            try:
                screen = json.loads(_text(results[-1].get("content")))
            except ValueError:
                screen = {}
            for el in screen.get("elements") or []:
                hay = f"{el.get('text', '')} {el.get('desc', '')}".lower()
                if "timer" in hay and "click" in (el.get("actions") or []):
                    return call("phone_tap", {"element_id": el["id"]}), ""
            return None, "Timer not found: " + _text(results[-1].get("content"))[:300]
        return None, "Clock demo done. Last screen: " + _text(results[-1].get("content"))[:500]
    if last.get("role") == "tool":
        return None, "Phone result: " + _text(last.get("content"))[:600]
    if "open clock" in user:
        return call("phone_open_app", {"app": "Clock"}), ""
    if m := re.search(r"tap ([\w ]+)", user):
        label = m.group(1).strip()
        for msg in reversed(msgs):
            if msg.get("role") != "tool":
                continue
            try:
                screen = json.loads(_text(msg.get("content")))
            except ValueError:
                continue
            for el in screen.get("elements") or []:
                hay = f"{el.get('text', '')} {el.get('desc', '')}".lower()
                if label in hay and "click" in (el.get("actions") or []):
                    return call("phone_tap", {"element_id": el["id"]}), ""
        return None, f"I could not find '{label}' on the last screen read."
    if "read" in user:
        return call("phone_screen_read", {"max_elements": 40}), ""
    if "home" in user:
        return call("phone_navigate", {"action": "home"}), ""
    if "status" in user:
        return call("phone_status", {}), ""
    return None, "Say: status, open clock, read the screen, tap <label>, or home."


class Handler(BaseHTTPRequestHandler):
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

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        if LOG:
            with open(LOG, "a") as fh:
                fh.write(json.dumps({"tools": sorted(t.get("function", {}).get("name", "") for t in body.get("tools") or []),
                                     "messages": [{"role": m.get("role"), "content": _text(m.get("content"))[:800]}
                                                  for m in (body.get("messages") or [])[-4:]]}) + "\n")
        tool_call, text = decide(body)
        finish = "tool_calls" if tool_call else "stop"
        usage = {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}
        if not body.get("stream"):
            msg = {"role": "assistant", "content": text or None}
            if tool_call:
                msg["tool_calls"] = [{k: v for k, v in tool_call.items() if k != "index"}]
            return self._json({"id": "c1", "object": "chat.completion", "created": 0, "model": MODEL,
                               "choices": [{"index": 0, "message": msg, "finish_reason": finish}], "usage": usage})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        delta = {"role": "assistant", **({"tool_calls": [tool_call]} if tool_call else {"content": text})}
        for chunk in ({"choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                      {"choices": [{"index": 0, "delta": {}, "finish_reason": finish}], "usage": usage}):
            chunk.update({"id": "c1", "object": "chat.completion.chunk", "created": 0, "model": MODEL})
            self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18741)
    args = ap.parse_args()
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
