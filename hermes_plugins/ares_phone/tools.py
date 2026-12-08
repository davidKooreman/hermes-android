"""Tool specs, JSON schemas and handlers for the Hermes ``phone`` toolset (plugin ``ares_phone``).

Every tool is CLIENT-EXECUTED: the handler sends one ``client.tool`` request to the Ares app attached
to the calling session (core seam ``agent.client_tools``) and returns its JSON answer. Ares then checks
its in-app toggles, asks the user to approve state-changing actions (unless they allowed that category
without asking), and runs the action through its Android AccessibilityService / intents. Ares's Kotlin
policy is authoritative for safety (password fields, Ares itself, draft-only SMS/calls). The same plugin
serves the on-device runtime and any remote Hermes server.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Callable, Optional

TOOLSET = "phone"
READ_TIMEOUT_S = 30.0
#: State-changing calls wait for the user's approval on the phone.
ACTION_TIMEOUT_S = 150.0


@dataclass(frozen=True)
class ToolSpec:
    name: str
    wire: str
    category: Optional[str]
    state_changing: bool
    description: str
    properties: dict = field(default_factory=dict)
    required: tuple = ()
    timeout_ms: int = 5000  # Android-side execution budget (the client applies it)
    prepare: Optional[Callable[[dict], dict]] = None

    @property
    def timeout_s(self) -> float:
        return ACTION_TIMEOUT_S if self.state_changing else READ_TIMEOUT_S

    def schema(self) -> dict:
        params: dict[str, Any] = {"type": "object", "properties": self.properties}
        if self.required:
            params["required"] = list(self.required)
        return {"name": self.name, "description": self.description, "parameters": params}


# ---------------------------------------------------------------- argument shaping

_LOCAL_MINUTE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}")
_DATE_ONLY = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def _parse_when(value: Any, key: str) -> tuple[str, Any, bool]:
    """-> ("ms", epoch_ms, all_day) for zone-aware/epoch input, ("local", "YYYY-MM-DDTHH:MM", all_day)
    for naive input (Kotlin applies the phone's time zone)."""
    if isinstance(value, bool):
        raise ValueError(f"'{key}' must be an ISO 8601 date/time")
    if isinstance(value, (int, float)):
        return ("ms", int(value), False)
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"'{key}' must be an ISO 8601 date/time")
    text = value.strip()
    if _DATE_ONLY.match(text):
        datetime.fromisoformat(text)  # validates the calendar date
        return ("local", f"{text}T00:00", True)
    try:
        dt = datetime.fromisoformat(text.replace("Z", "+00:00") if text.endswith("Z") else text)
    except ValueError:
        raise ValueError(f"'{key}' is not ISO 8601 (e.g. 2026-12-07T09:30 or 2026-12-07T09:30+11:00)") from None
    if dt.tzinfo is not None:
        return ("ms", int(dt.timestamp() * 1000), False)
    return ("local", dt.strftime("%Y-%m-%dT%H:%M"), False)


def _prepare_calendar_create(args: dict) -> dict:
    out: dict[str, Any] = {"title": str(args.get("title") or "").strip()}
    if not out["title"]:
        raise ValueError("'title' is required")
    if "start" not in args:
        raise ValueError("'start' is required")
    kind, start, all_day = _parse_when(args["start"], "start")
    out["start_ms" if kind == "ms" else "start_local"] = start
    if args.get("end") not in (None, ""):
        ekind, end, _ = _parse_when(args["end"], "end")
        out["end_ms" if ekind == "ms" else "end_local"] = end
    out["all_day"] = bool(args.get("all_day", all_day))
    for k in ("location", "description"):
        if args.get(k):
            out[k] = str(args[k])
    return out


def _clean(spec: ToolSpec) -> Callable[[dict], dict]:
    def prepare(args: dict) -> dict:
        return {k: v for k, v in args.items() if k in spec.properties and v is not None}
    return prepare


# ---------------------------------------------------------------- specs

_ELEMENT = {"type": "string", "description": "Element id from the latest phone_screen_read, e.g. 'e12'."}
_INT = {"type": "integer"}

TOOL_SPECS: tuple[ToolSpec, ...] = (
    ToolSpec("phone_status", "status", None, False,
             "Report phone-use state on this Android phone: master switch, enabled categories, whether the Ares "
             "accessibility service and notification access are on, Android version and the foreground app.",
             timeout_ms=3000),
    ToolSpec("phone_screen_read", "screen_read", "screen_read", False,
             "Read the phone's current screen through accessibility: foreground app package, visible text and "
             "actionable elements with ids (e.g. 'e12'), bounds and centre coordinates. Call it before phone_tap or "
             "phone_type and again after the screen changes; ids are only valid for the latest read. Password "
             "fields are hidden and Ares itself cannot be read.",
             {"max_elements": {"type": "integer", "description": "Cap on listed elements (10-300, default 120)."}},
             timeout_ms=8000),
    ToolSpec("phone_screenshot", "screenshot", "screen_read", False,
             "Take a downscaled JPEG screenshot of the phone screen (Android 11+) and attach it as an image. "
             "Prefer phone_screen_read to find elements; use this when the visual layout matters.",
             {"max_dimension": {"type": "integer", "description": "Longest side in pixels (256-1280, default 1024)."}},
             timeout_ms=10000),
    ToolSpec("phone_tap", "tap", "screen_control", True,
             "Tap (or long-press) an element by element_id from the latest phone_screen_read, or at screen "
             "coordinates x,y. The user approves it in Ares unless they allowed screen control without asking. "
             "Refused on password fields and on Ares's own windows.",
             {"element_id": _ELEMENT, "x": _INT, "y": _INT,
              "long_press": {"type": "boolean", "description": "Long-press instead of tap."}},
             timeout_ms=6000),
    ToolSpec("phone_type", "type", "screen_control", True,
             "Type text into the focused text field, or into element_id (replaces the field's text). Never use "
             "it for passwords or other secrets: password fields are refused, so ask the user to type those.",
             {"text": {"type": "string", "description": "Text to enter (max 2000 chars)."}, "element_id": _ELEMENT},
             ("text",), timeout_ms=5000),
    ToolSpec("phone_swipe", "swipe", "screen_control", True,
             "Swipe from (x1,y1) to (x2,y2) in screen pixels over duration_ms (default 300).",
             {"x1": _INT, "y1": _INT, "x2": _INT, "y2": _INT, "duration_ms": _INT},
             ("x1", "y1", "x2", "y2"), timeout_ms=8000),
    ToolSpec("phone_scroll", "scroll", "screen_control", True,
             "Scroll the current screen, or a scrollable element_id, up/down/left/right. 'down' reveals content "
             "further down the page.",
             {"direction": {"type": "string", "enum": ["up", "down", "left", "right"]}, "element_id": _ELEMENT},
             ("direction",), timeout_ms=6000),
    ToolSpec("phone_navigate", "navigate", "screen_control", True,
             "System navigation on the phone: back, home, recents, the notification shade or quick settings.",
             {"action": {"type": "string", "enum": ["back", "home", "recents", "notifications", "quick_settings"]}},
             ("action",), timeout_ms=4000),
    ToolSpec("phone_open_app", "open_app", "apps", True,
             "Launch an installed app by its label (e.g. 'Clock') or package name (e.g. 'com.android.settings').",
             {"app": {"type": "string", "description": "App label or package name."}}, ("app",), timeout_ms=6000),
    ToolSpec("phone_open_url", "open_url", "apps", True,
             "Open an http(s) URL in the phone's default browser or handling app.",
             {"url": {"type": "string", "description": "http:// or https:// URL."}}, ("url",), timeout_ms=5000),
    ToolSpec("phone_calendar_read", "calendar_read", "calendar", False,
             "List the phone's calendar events from now for the next days_ahead days (default 7). Needs the "
             "Calendar permission granted in Ares settings.",
             {"days_ahead": {"type": "integer", "description": "1-366, default 7."},
              "limit": {"type": "integer", "description": "Max events (1-100, default 25)."}},
             timeout_ms=8000),
    ToolSpec("phone_calendar_create", "calendar_create", "calendar", True,
             "Open the phone's Calendar app with a new event pre-filled; the user must tap Save, nothing is "
             "written silently. start/end are ISO 8601 ('2026-12-07T09:30' in phone local time, or with an "
             "offset like '2026-12-07T09:30+11:00'); a bare date makes an all-day event.",
             {"title": {"type": "string"}, "start": {"type": "string"}, "end": {"type": "string"},
              "all_day": {"type": "boolean"}, "location": {"type": "string"}, "description": {"type": "string"}},
             ("title", "start"), timeout_ms=6000, prepare=_prepare_calendar_create),
    ToolSpec("phone_contacts_search", "contacts_search", "contacts", False,
             "Search the phone's contacts by name, number or email; returns names with phone numbers and emails. "
             "Needs the Contacts permission granted in Ares settings.",
             {"query": {"type": "string"}, "limit": {"type": "integer", "description": "1-25, default 10."}},
             ("query",), timeout_ms=8000),
    ToolSpec("phone_sms_draft", "sms_draft", "messaging", True,
             "Open the messaging app with an SMS draft (recipients and body pre-filled). It never sends: the "
             "user must press Send themselves.",
             {"to": {"type": "string", "description": "Phone number(s), comma separated."},
              "body": {"type": "string", "description": "Message text (max 2000 chars)."}},
             timeout_ms=5000),
    ToolSpec("phone_call_draft", "call_draft", "messaging", True,
             "Open the dialer with a phone number pre-filled. It never places the call: the user must press Call.",
             {"number": {"type": "string"}}, ("number",), timeout_ms=5000),
    ToolSpec("phone_alarm", "alarm", "alarms", True,
             "In the phone's Clock app: set an alarm (kind=alarm with hour 0-23 and minute), start a countdown "
             "timer (kind=timer with seconds), or show alarms (kind=show). The Clock UI is always shown.",
             {"kind": {"type": "string", "enum": ["alarm", "timer", "show"]}, "hour": _INT, "minute": _INT,
              "seconds": _INT, "label": {"type": "string"}},
             ("kind",), timeout_ms=5000),
    ToolSpec("phone_location", "location", "location", False,
             "The phone's last known location (latitude, longitude, accuracy, age). Coarse (~1 km) if only "
             "approximate location was granted. It does not switch on GPS.",
             timeout_ms=5000),
    ToolSpec("phone_notifications_read", "notifications_read", "notifications", False,
             "Read current notifications from other apps (app, title, text). Requires notification access "
             "granted to Ares.",
             {"limit": {"type": "integer", "description": "1-50, default 20."}}, timeout_ms=5000),
    ToolSpec("phone_clipboard_read", "clipboard_read", "clipboard", False,
             "Read the phone clipboard text. Android only allows this while Ares is in the foreground.",
             timeout_ms=4000),
    ToolSpec("phone_clipboard_write", "clipboard_write", "clipboard", True,
             "Put text on the phone clipboard.",
             {"text": {"type": "string", "description": "Max 10000 chars."}}, ("text",), timeout_ms=4000),
)

SPECS_BY_NAME: dict[str, ToolSpec] = {s.name: s for s in TOOL_SPECS}



# ---------------------------------------------------------------- handlers

def _err(code: str, message: str) -> str:
    return json.dumps({"ok": False, "error": code, "message": message})


def _screenshot_envelope(result: dict) -> dict:
    w, h = result.get("width"), result.get("height")
    summary = (f"Screenshot of the phone ({w}x{h}, app {result.get('package') or 'unknown'}). "
               "Coordinates for phone_tap are in full-resolution screen pixels; prefer element centres "
               "from phone_screen_read.")
    mime = result.get("mime_type") or "image/jpeg"
    return {
        "_multimodal": True,
        "content": [
            {"type": "text", "text": summary},
            {"type": "image_url", "image_url": {"url": f"data:{mime};base64,{result['image_base64']}"}},
        ],
        "text_summary": summary,
        "meta": {"width": w, "height": h, "package": result.get("package"), "source": "ares_phone_screenshot"},
    }


def _default_ask(toolset: str, tool: str, args: dict, timeout: float) -> dict:
    from agent.client_tools import ask_client_tool
    return ask_client_tool(toolset, tool, args, timeout=timeout)


#: Seam for tests: ``(toolset, tool, args, timeout) -> dict``; raises when no client can answer.
ask: Callable[[str, str, dict, float], dict] = _default_ask


def make_handler(spec: ToolSpec):
    prepare = spec.prepare or _clean(spec)

    def handler(args: Optional[dict] = None, **_kwargs: Any):
        try:
            payload = prepare(dict(args or {}))
        except ValueError as exc:
            return _err("invalid_argument", str(exc))
        payload["_timeout_ms"] = spec.timeout_ms
        try:
            result = ask(TOOLSET, spec.wire, payload, spec.timeout_s)
        except Exception as exc:  # ClientToolUnavailable, or anything else: never raise into the agent loop
            name = type(exc).__name__
            if name == "ClientToolUnavailable":
                return _err("phone_unavailable", f"The Ares phone app did not run this: {exc}")
            return _err("phone_bridge_error", name)
        if not isinstance(result, dict):
            return _err("phone_bad_answer", "The Ares app returned an unexpected answer.")
        if spec.name == "phone_screenshot" and result.get("ok") and result.get("image_base64"):
            return _screenshot_envelope(result)
        return json.dumps(result, ensure_ascii=False)

    handler.__name__ = f"handle_{spec.name}"
    return handler


def check_client_tools_supported() -> bool:
    """check_fn: this Hermes has the client-executed toolset seam. Which SESSIONS get the toolset is
    decided per session by core (only those whose connected client declared ``phone``)."""
    try:
        import agent.client_tools  # noqa: F401
        return True
    except Exception:
        return False
