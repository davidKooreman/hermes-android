"""ares_phone Hermes plugin with a fake ctx and a fake client (``tools.ask`` seam). Pure stdlib.

The real-Hermes discovery / session scoping / client.tool round trip is test_ares_phone_plugin_hermes.py.
"""
from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT / "hermes_plugins") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "hermes_plugins"))

import ares_phone as plugin  # noqa: E402
from ares_phone import tools as tools_mod  # noqa: E402

ALL_TOOLS = {
    "phone_status", "phone_screen_read", "phone_screenshot", "phone_tap", "phone_type", "phone_swipe",
    "phone_scroll", "phone_navigate", "phone_open_app", "phone_open_url", "phone_calendar_read",
    "phone_calendar_create", "phone_contacts_search", "phone_sms_draft", "phone_call_draft", "phone_alarm",
    "phone_location", "phone_notifications_read", "phone_clipboard_read", "phone_clipboard_write",
}
STATE_CHANGING = {
    "phone_tap", "phone_type", "phone_swipe", "phone_scroll", "phone_navigate", "phone_open_app",
    "phone_open_url", "phone_calendar_create", "phone_sms_draft", "phone_call_draft", "phone_alarm",
    "phone_clipboard_write",
}


class ClientToolUnavailable(RuntimeError):
    """Same name as agent.client_tools.ClientToolUnavailable (the handler keys on the class name)."""


class FakeCtx:
    def __init__(self):
        self.tools: dict[str, dict] = {}

    def register_tool(self, name, toolset, schema, handler, check_fn=None, requires_env=None, is_async=False,
                      description="", emoji="", override=False, default_platforms=()):
        self.tools[name] = dict(toolset=toolset, schema=schema, handler=handler, check_fn=check_fn,
                                is_async=is_async, default_platforms=tuple(default_platforms))

    def register_hook(self, *_a, **_kw):
        raise AssertionError("the client-executed plugin registers no hooks")


class FakeClient:
    def __init__(self, responses=None, raise_exc=None):
        self.calls: list[tuple] = []
        self.responses = responses or {}
        self.raise_exc = raise_exc

    def __call__(self, toolset, tool, args, timeout):
        self.calls.append((toolset, tool, dict(args), timeout))
        if self.raise_exc:
            raise self.raise_exc
        if tool in self.responses:
            return self.responses[tool]
        if tool == "screenshot":
            return {"ok": True, "image_base64": "QUJD", "mime_type": "image/jpeg", "width": 540, "height": 1200,
                    "package": "com.android.settings"}
        return {"ok": True, "tool": tool}


class AresPhonePluginTest(unittest.TestCase):
    def setUp(self):
        self.client = FakeClient()
        self._orig = tools_mod.ask
        tools_mod.ask = self.client
        self.ctx = FakeCtx()
        plugin.register(self.ctx)

    def tearDown(self):
        tools_mod.ask = self._orig

    def call(self, name, args=None):
        return self.ctx.tools[name]["handler"](args or {}, task_id="t", session_id="s")

    def test_registers_every_tool_in_the_phone_toolset_off_by_default(self):
        self.assertEqual(set(self.ctx.tools), ALL_TOOLS)
        for name, reg in self.ctx.tools.items():
            self.assertEqual(reg["toolset"], "phone")
            self.assertEqual(reg["default_platforms"], ("ares-client",), name)
            schema = reg["schema"]
            self.assertEqual(schema["name"], name)
            self.assertEqual(schema["parameters"]["type"], "object")
            for req in schema["parameters"].get("required", []):
                self.assertIn(req, schema["parameters"]["properties"], name)
            self.assertFalse(reg["is_async"])

    def test_schema_descriptions_never_name_tools_from_other_toolsets(self):
        foreign = ("terminal", "browser_", "web_search", "execute_code", "vision_analyze", "computer_use", "send_message")
        for name, reg in self.ctx.tools.items():
            text = json.dumps(reg["schema"]).lower()
            for f in foreign:
                self.assertNotIn(f, text, f"{name} mentions {f}")

    def test_state_changing_classification_matches_the_kotlin_table(self):
        self.assertEqual({s.name for s in tools_mod.TOOL_SPECS if s.state_changing}, STATE_CHANGING)

    def test_handlers_send_one_client_tool_request_and_return_its_json(self):
        out = self.call("phone_screen_read", {"max_elements": 50, "bogus": 1})
        self.assertIsInstance(out, str)
        self.assertEqual(json.loads(out)["tool"], "screen_read")
        toolset, tool, args, timeout = self.client.calls[-1]
        self.assertEqual((toolset, tool, args["max_elements"]), ("phone", "screen_read", 50))
        self.assertNotIn("bogus", args)
        self.assertEqual(args["_timeout_ms"], 8000)
        self.assertEqual(timeout, tools_mod.READ_TIMEOUT_S)

    def test_state_changing_calls_allow_time_for_on_phone_approval(self):
        self.call("phone_tap", {"element_id": "e3"})
        self.assertEqual(self.client.calls[-1][3], tools_mod.ACTION_TIMEOUT_S)
        self.assertGreaterEqual(tools_mod.ACTION_TIMEOUT_S, 120)

    def test_client_refusals_pass_through(self):
        self.client.responses["tap"] = {"ok": False, "error": "password_field_blocked", "message": "x"}
        self.assertEqual(json.loads(self.call("phone_tap", {"element_id": "e3"}))["error"], "password_field_blocked")
        self.client.responses["type"] = {"ok": False, "error": "user_denied", "message": "Denied in Ares"}
        self.assertEqual(json.loads(self.call("phone_type", {"text": "hi"}))["error"], "user_denied")

    def test_unavailable_client_becomes_json_error_never_raises(self):
        tools_mod.ask = FakeClient(raise_exc=ClientToolUnavailable("the client did not answer"))
        out = json.loads(self.call("phone_status"))
        self.assertEqual(out["error"], "phone_unavailable")
        self.assertIn("did not answer", out["message"])
        tools_mod.ask = FakeClient(raise_exc=KeyError("x"))
        self.assertEqual(json.loads(self.call("phone_status"))["error"], "phone_bridge_error")

    def test_without_the_core_seam_the_real_ask_reports_unavailable(self):
        tools_mod.ask = self._orig  # agent.client_tools is not importable in this interpreter
        out = json.loads(self.call("phone_status"))
        self.assertFalse(out["ok"])
        self.assertFalse(tools_mod.check_client_tools_supported())

    def test_screenshot_returns_multimodal_envelope(self):
        out = self.call("phone_screenshot")
        self.assertIs(out["_multimodal"], True)
        self.assertEqual([c["type"] for c in out["content"]], ["text", "image_url"])
        self.assertTrue(out["content"][1]["image_url"]["url"].startswith("data:image/jpeg;base64,QUJD"))
        self.assertIn("540x1200", out["text_summary"])

    def test_screenshot_failure_is_plain_json(self):
        self.client.responses["screenshot"] = {"ok": False, "error": "self_app_blocked", "message": "no"}
        self.assertEqual(json.loads(self.call("phone_screenshot"))["error"], "self_app_blocked")

    def test_calendar_create_converts_aware_iso_and_keeps_naive_local(self):
        self.call("phone_calendar_create", {"title": "Dentist", "start": "2026-12-07T09:30:00+11:00",
                                            "end": "2026-12-07T10:00:00+11:00"})
        args = self.client.calls[-1][2]
        self.assertEqual((args["start_ms"], args["end_ms"]), (1796596200000, 1796598000000))
        self.call("phone_calendar_create", {"title": "Lunch", "start": "2026-12-07T12:00"})
        self.assertEqual(self.client.calls[-1][2]["start_local"], "2026-12-07T12:00")
        self.call("phone_calendar_create", {"title": "Holiday", "start": "2026-12-25"})
        args = self.client.calls[-1][2]
        self.assertEqual(args["start_local"], "2026-12-25T00:00")
        self.assertTrue(args["all_day"])

    def test_bad_dates_are_rejected_before_any_client_request(self):
        n = len(self.client.calls)
        out = json.loads(self.call("phone_calendar_create", {"title": "x", "start": "next tuesday-ish"}))
        self.assertEqual(out["error"], "invalid_argument")
        self.assertEqual(len(self.client.calls), n)

    def test_manifest_is_a_valid_native_plugin(self):
        manifest = (REPO_ROOT / "hermes_plugins/ares_phone/plugin.yaml").read_text()
        self.assertIn("name: ares_phone", manifest)
        self.assertTrue((REPO_ROOT / "hermes_plugins/ares_phone/__init__.py").is_file())


if __name__ == "__main__":
    unittest.main()
