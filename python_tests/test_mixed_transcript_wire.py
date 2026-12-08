"""Real legacy wire: local text, switched cloud tool, then long plain cloud text."""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE = os.environ.get("ARES_HERMES_SOURCE", "")
PYTHON = os.environ.get("ARES_HERMES_PYTHON", "")
LONG_TEXT = "Working slowly: " + "".join(f"part{i} " for i in range(30)) + "SLOW-DONE"


@unittest.skipUnless(SOURCE and PYTHON, "set ARES_HERMES_SOURCE and ARES_HERMES_PYTHON (Hermes deps required)")
class MixedTranscriptRealWireTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        root = Path(cls._tmp.name)
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "HERMES_HOME")}
        proc = subprocess.run(
            [
                PYTHON,
                str(Path(__file__).with_name("_mixed_transcript_wire_driver.py")),
                "--source", SOURCE,
                "--home", str(root / "home"),
                "--out", str(root / "out.json"),
            ],
            cwd=str(root), env=env, capture_output=True, text=True, timeout=180,
        )
        cls.log = f"driver exit {proc.returncode}\n{proc.stdout[-2000:]}\n{proc.stderr[-4000:]}"
        out = root / "out.json"
        cls.out = json.loads(out.read_text()) if out.is_file() else {"error": "no output"}

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def _ctx(self) -> str:
        return self.log + "\n" + json.dumps(self.out)[:8000]

    def test_driver_and_real_tool_turn_completed(self) -> None:
        self.assertNotIn("error", self.out, self._ctx())
        complete = self.out["cloud_complete"]
        self.assertEqual(complete["status"], "complete", self._ctx())
        self.assertEqual(complete["text"], "Tool result: 1024", self._ctx())
        self.assertEqual(
            [row["role"] for row in self.out["cloud_history"]],
            ["user", "assistant", "user", "user", "assistant", "tool", "assistant"],
            self._ctx(),
        )
        self.assertEqual(self.out["cloud_history"][-1]["finish_reason"], "stop", self._ctx())

    def test_switch_preserves_session_and_local_rows(self) -> None:
        created = self.out["created"]
        identities = self.out["identities"]
        self.assertEqual(identities["runtime_before_after"], created["session_id"], self._ctx())
        self.assertEqual(identities["stored"], created["stored_session_id"], self._ctx())
        self.assertEqual(identities["session_key"], created["stored_session_id"], self._ctx())
        self.assertEqual(identities["agent_session_id"], created["stored_session_id"], self._ctx())
        self.assertEqual(
            [row["id"] for row in self.out["local_history"]], [1, 2], self._ctx(),
        )
        self.assertEqual(
            [row["id"] for row in self.out["switch_history"]], [1, 2, 3], self._ctx(),
        )
        self.assertEqual(self.out["switch_history"][-1]["display_kind"], "model_switch", self._ctx())

    def test_local_turn_has_its_own_complete_receipt(self) -> None:
        completes = [e for e in self.out["local_events"] if e["type"] == "message.complete"]
        self.assertEqual(len(completes), 1, self._ctx())
        self.assertEqual(completes[0]["persisted_turn"], {
            "row_ids": [1, 2], "complete": True, "user_row_id": 1,
            "user_row_ids": [1], "final_assistant_row_id": 2,
        }, self._ctx())

    def test_switched_cloud_tool_turn_has_only_its_complete_suffix_receipt(self) -> None:
        self.assertEqual(self.out["cloud_complete"]["persisted_turn"], {
            "row_ids": [4, 5, 6, 7], "complete": True, "user_row_id": 4,
            "user_row_ids": [4], "final_assistant_row_id": 7,
        }, self._ctx())

    def test_later_long_plain_turn_has_complete_receipt_and_exact_content(self) -> None:
        complete = self.out["long_complete"]
        self.assertEqual(complete["status"], "complete", self._ctx())
        self.assertEqual(complete["text"], LONG_TEXT, self._ctx())
        deltas = [event for event in self.out["long_events"] if event["type"] == "message.delta"]
        self.assertEqual(len(deltas), 32, self._ctx())
        streamed = "".join(event["text"] for event in deltas)
        self.assertEqual(len(streamed.encode()), 225, self._ctx())
        self.assertEqual(streamed, complete["text"], self._ctx())
        self.assertEqual(complete["persisted_turn"], {
            "row_ids": [8, 9], "complete": True, "user_row_id": 8,
            "user_row_ids": [8], "final_assistant_row_id": 9,
        }, self._ctx())
        self.assertEqual(
            [row["id"] for row in self.out["long_history"]],
            [1, 2, 3, 4, 5, 6, 7, 8, 9],
            self._ctx(),
        )
        self.assertEqual(self.out["long_history"][-1]["content"], LONG_TEXT, self._ctx())
        self.assertEqual(self.out["long_history"][-1]["finish_reason"], "stop", self._ctx())


if __name__ == "__main__":
    unittest.main()
