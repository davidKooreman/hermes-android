"""The built mobile runtime archive on the phone's standalone wire: generation speed + context labels.

Bundles a Hermes source tree with the production ``probe_lock.bundle_hermes_worktree``, extracts it with
the production ``runtime_service.extract_hermes_snapshot``, and runs ``_standalone_runtime_driver.py``
against that snapshot: real ``LocalLlamaHttpServer`` SSE, real ``MobileHermesAsgiApp`` ticket guard,
real standalone ``hermes_cli.web_server.app`` and a real AIAgent turn. The llama backend is SYNTHETIC
(fixed native counters, no model), so this proves wiring and packaging, not inference or speed.

Needs Hermes's dependencies, which this repo's stdlib unittest interpreter does not have:
  ARES_HERMES_SOURCE=<Hermes worktree or extracted git archive>
  ARES_HERMES_PYTHON=<python with Hermes dependencies>
Without both it is skipped with that reason (a skip is not a pass).
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
for entry in (str(REPO_ROOT), str(RUNTIME_PY)):
    if entry not in sys.path:
        sys.path.insert(0, entry)

from ares_local_runtime.runtime_service import extract_hermes_snapshot  # noqa: E402
from tools.local_runtime import probe_lock  # noqa: E402

SOURCE = os.environ.get("ARES_HERMES_SOURCE", "")
PYTHON = os.environ.get("ARES_HERMES_PYTHON", "")
COMMIT = "0" * 40  # snapshot directory name only


@unittest.skipUnless(SOURCE and PYTHON, "set ARES_HERMES_SOURCE and ARES_HERMES_PYTHON (Hermes deps required)")
class StandaloneRuntimeWireTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        root = Path(cls._tmp.name)
        archive = root / "hermes-mobile-runtime.tgz"
        manifest = probe_lock.bundle_hermes_worktree(Path(SOURCE), archive, commit=COMMIT)
        (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        cls.archive_names = __import__("tarfile").open(archive).getnames()
        extracted = json.loads(extract_hermes_snapshot(str(archive), str(root / "manifest.json"),
                                                       str(root / "snapshots")))
        cls.source_dir = extracted["source_dir"]
        env = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
        proc = subprocess.run(
            [PYTHON, str(Path(__file__).with_name("_standalone_runtime_driver.py")),
             "--source", cls.source_dir, "--home", str(root / "home"), "--out", str(root / "result.json")],
            cwd=str(root), env=env, capture_output=True, text=True, timeout=300)
        cls.driver_log = f"driver exit {proc.returncode}\n" + proc.stdout[-3000:] + proc.stderr[-3000:]
        result = root / "result.json"
        cls.result = json.loads(result.read_text(encoding="utf-8")) if proc.returncode == 0 and result.is_file() else None

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def setUp(self) -> None:
        self.assertIsNotNone(self.result, self.driver_log)

    def test_driver_imported_the_extracted_snapshot_without_an_authority(self) -> None:
        self.assertTrue(os.path.realpath(self.result["source_file"]).startswith(os.path.realpath(self.source_dir)),
                        self.result["source_file"])
        self.assertFalse(self.result["authority"])

    def test_ready_advertises_generation_speed_but_not_authority(self) -> None:
        self.assertEqual(self.result["ready"], {"generation_speed_stats": True, "generation_speed_live": True,
                                                "session_authority": None})

    def test_live_native_counters_arrive_before_message_complete(self) -> None:
        binding = self.result["binding"]["result"]["generation_speed"]["live"]
        self.assertTrue(binding["closed"])
        live = self.result["live"]
        self.assertFalse(self.result["complete_before_live"])
        self.assertFalse(live["closed"])
        self.assertGreater(live["generation"], binding["generation"])
        self.assertEqual(live["sample"]["output_tokens"], 4)  # first synthetic native counter
        self.assertEqual(live["sample"]["model"], "qwen3-0.6b-q8_0")
        self.assertGreater(live["sample"]["duration_s"], 0)
        final = self.result["complete_speed"]
        self.assertTrue(final["live"]["closed"])
        self.assertIsNone(final["live"]["sample"])
        self.assertEqual(final["latest"]["output_tokens"], 12)  # terminal standard usage, counted once

    def test_session_stats_returns_persisted_totals_after_restart(self) -> None:
        speed = self.result["restart_stats"]["result"]["generation_speed"]
        self.assertEqual([(m["model"], m["output_tokens"], m["calls"]) for m in speed["models"]],
                         [("qwen3-0.6b-q8_0", 12, 1)])
        self.assertTrue(speed["live"]["closed"])
        self.assertIsNone(speed["live"]["sample"])

    def test_full_profile_turn_uses_named_ares_local_provider_without_openai_env(self) -> None:
        # The phone now writes config through the production merge (mobile_config) and no longer
        # exports the V1 OPENAI_BASE_URL/OPENAI_API_KEY loopback pairing: the completed AIAgent turn
        # (12 native tokens) proves the providers.ares-local bearer reached the llama server. The merge
        # pins model.context_length to the on-device default's window (here the driver's 65536).
        self.assertEqual(self.result["config_model"],
                         {"provider": "ares-local", "default": "qwen3-0.6b-q8_0", "context_length": 65536})
        self.assertNotIn("platform_toolsets", self.result["config_keys"])
        self.assertEqual(self.result["openai_env"], [])
        self.assertEqual(self.result["complete_speed"]["latest"]["output_tokens"], 12)
        # Hermes records named custom endpoints under the canonical runtime provider id "custom".
        self.assertEqual(self.result["turn_provider"], "custom")

    def test_session_stats_refuses_a_foreign_connection(self) -> None:
        foreign = self.result["foreign_stats"]
        self.assertEqual(foreign.get("error", {}).get("code"), 4001, foreign)
        self.assertNotIn("result", foreign)

    def test_archive_ships_locales_and_context_categories_resolve(self) -> None:
        labels = dict(self.result["categories"])
        self.assertEqual(labels.get("system_prompt"), "System prompt")
        self.assertEqual(labels.get("conversation"), "Conversation")
        self.assertFalse([label for label in labels.values() if label.startswith("gateway.")], labels)
        self.assertIn("locales/en.yaml", self.archive_names)


if __name__ == "__main__":
    unittest.main()
