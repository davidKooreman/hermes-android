"""ares_phone plugin through REAL Hermes: discovery, session-scoped toolset, client.tool round trip.

Drives ``_phone_plugin_driver.py`` (real hermes_cli.web_server /api/ws, real AIAgent turn, scripted
model, fake Ares client). Needs a Hermes tree WITH the client-toolsets seam
(docs/patches/hermes-client-toolsets.patch) and an interpreter with Hermes's dependencies:
  ARES_HERMES_SOURCE=<patched Hermes tree>   ARES_HERMES_PYTHON=<python with Hermes deps>
Skipped without both (a skip is not a pass). Against an UNPATCHED Hermes it fails (the RED).
"""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE = os.environ.get("ARES_HERMES_SOURCE", "")
PYTHON = os.environ.get("ARES_HERMES_PYTHON", "")
EXPECTED = {
    "phone_alarm", "phone_calendar_create", "phone_calendar_read", "phone_call_draft", "phone_clipboard_read",
    "phone_clipboard_write", "phone_contacts_search", "phone_location", "phone_navigate",
    "phone_notifications_read", "phone_open_app", "phone_open_url", "phone_screen_read", "phone_screenshot",
    "phone_scroll", "phone_sms_draft", "phone_status", "phone_swipe", "phone_tap", "phone_type",
}


@unittest.skipUnless(SOURCE and PYTHON, "set ARES_HERMES_SOURCE and ARES_HERMES_PYTHON (Hermes deps required)")
class PhonePluginRealHermesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        root = Path(cls._tmp.name)
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "HERMES_HOME")}
        proc = subprocess.run(
            [PYTHON, str(Path(__file__).with_name("_phone_plugin_driver.py")),
             "--source", SOURCE, "--home", str(root / "home"), "--out", str(root / "out.json")],
            cwd=str(root), env=env, capture_output=True, text=True, timeout=600)
        cls.log = f"driver exit {proc.returncode}\n{proc.stdout[-2000:]}\n{proc.stderr[-4000:]}"
        out = root / "out.json"
        cls.out = json.loads(out.read_text()) if out.is_file() else {"error": "no output"}

    def test_driver_ran(self):
        self.assertNotIn("error", self.out, self.log + json.dumps(self.out)[:2000])

    def test_backend_accepts_the_phone_declaration(self):
        self.assertEqual(self.out.get("caps_declare", {}).get("client_toolsets"), True, self.out.get("caps_declare"))
        self.assertIn("client.tool", (self.out.get("caps_server_requests") or {}).get("server_requests", []))

    def test_declaring_ares_session_gets_every_phone_tool(self):
        self.assertEqual(set(self.out.get("ares_offered") or []), EXPECTED)

    def test_tool_call_round_trips_through_the_client(self):
        reqs = self.out.get("ares_client_tool_requests") or []
        self.assertEqual(len(reqs), 1, reqs)
        self.assertEqual((reqs[0]["toolset"], reqs[0]["tool"]), ("phone", "screen_read"))
        self.assertEqual(reqs[0]["args"].get("max_elements"), 40)
        self.assertTrue(reqs[0].get("session_id"))
        self.assertIn("com.android.settings", self.out.get("ares_tool_result", ""))
        self.assertIn("Network & internet", self.out.get("ares_complete_text", ""))

    def test_denied_request_is_a_refusal_not_a_hang(self):
        self.assertEqual(self.out.get("deny_client_tool_requests"), 1)
        self.assertIn("phone_unavailable", self.out.get("deny_tool_result", ""))
        self.assertLess(self.out.get("deny_seconds", 999), 60)

    def test_non_declaring_client_never_gets_phone_tools(self):
        self.assertGreater(self.out.get("plain_total_tools", 0), 0)  # it did get the normal tools
        self.assertEqual(self.out.get("plain_offered"), [])
        self.assertEqual(self.out.get("plain_client_tool_requests"), [])


if __name__ == "__main__":
    unittest.main()
