"""Merged on-device config on REAL Hermes: local Qwen tool-less, cloud chat gets every tool + phone.

This is the integration blocker worker B reported: with every toolset enabled globally, a chat on the
2-4K on-device model failed the 64K minimum-context rule. With fork A's per-model gate and the merged
``model_overrides.ares-local.<model>.supports_tools: false`` declaration, the same session runs the
local model with zero tools, a cloud model with the full tool surface (plus the client-declared
``phone`` toolset from the bundled plugin), and the local model again with zero tools.

Needs Hermes's dependencies and the integrated fork (client-toolsets + mobile v2):
  ARES_HERMES_SOURCE=<fork tree>   ARES_HERMES_PYTHON=<python with Hermes deps>
Skipped without both (a skip is not a pass).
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


@unittest.skipUnless(SOURCE and PYTHON, "set ARES_HERMES_SOURCE and ARES_HERMES_PYTHON (Hermes deps required)")
class MergedConfigRealHermesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        root = Path(cls._tmp.name)
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "HERMES_HOME")}
        proc = subprocess.run(
            [PYTHON, str(Path(__file__).with_name("_integration_wire_driver.py")),
             "--source", SOURCE, "--home", str(root / "home"), "--out", str(root / "out.json")],
            cwd=str(root), env=env, capture_output=True, text=True, timeout=600)
        cls.log = f"driver exit {proc.returncode}\n{proc.stdout[-2000:]}\n{proc.stderr[-4000:]}"
        out = root / "out.json"
        cls.out = json.loads(out.read_text()) if out.is_file() else {"error": "no output"}

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def _ctx(self) -> str:
        return self.log + "\n" + json.dumps(self.out)[:4000]

    def test_driver_ran(self):
        self.assertNotIn("error", self.out, self._ctx())

    def test_local_model_turn_succeeds_with_zero_tools(self):
        self.assertIn("qwen3-0.6b-q8_0 saw 0 tools", self.out.get("local_turn", {}).get("text", ""), self._ctx())
        self.assertTrue(self.out.get("local_tools"), self._ctx())
        self.assertTrue(all(names == [] for names in self.out["local_tools"]), self._ctx())

    def test_cloud_switch_gets_terminal_and_phone_tools(self):
        tools = (self.out.get("cloud_tools") or [[]])[0]
        self.assertIn("terminal", tools, self._ctx())
        self.assertIn("execute_code", tools, self._ctx())
        self.assertIn("phone_open_app", tools, self._ctx())
        self.assertIn("stub-cloud saw", self.out.get("cloud_turn", {}).get("text", ""), self._ctx())

    def test_switching_back_to_local_gates_tools_again(self):
        self.assertIn("qwen3-0.6b-q8_0 saw 0 tools", self.out.get("local_turn_2", {}).get("text", ""), self._ctx())
        self.assertTrue(all(names == [] for names in self.out.get("local_tools_2") or [["x"]]), self._ctx())

    def test_plugin_enabled_by_config_not_by_toolsets(self):
        text = self.out.get("config_text", "")
        self.assertIn("ares_phone", text, self._ctx())
        self.assertNotIn("platform_toolsets", text, self._ctx())
        self.assertEqual(self.out.get("config_info", {}).get("bundled_plugins"), ["ares_phone"], self._ctx())


if __name__ == "__main__":
    unittest.main()
