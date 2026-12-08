"""Model-specific local tool policy and selected-model persistence tests."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

RUNTIME = Path(__file__).resolve().parent.parent / "android/local-runtime-android/src/main/python"
if str(RUNTIME) not in sys.path:
    sys.path.insert(0, str(RUNTIME))

from ares_local_runtime.mobile_config import merge_managed_config  # noqa: E402


class LocalModelSelectionConfigTests(unittest.TestCase):
    @staticmethod
    def _merge(cfg=None, *, model_id="qwen3-0.6b-q8_0", context_length=2048,
               supports_tools=False):
        merged, _ = merge_managed_config(
            cfg,
            local_base_url="http://127.0.0.1:41234/v1",
            local_api_key="unit-test-token",
            model_id=model_id,
            context_length=context_length,
            supports_tools=supports_tools,
            workspace="/data/user/0/app/files/workspace",
        )
        return merged

    def test_qwen3_is_basic_chat_only(self) -> None:
        cfg = self._merge()
        self.assertEqual(cfg["model"]["default"], "qwen3-0.6b-q8_0")
        entry = cfg["model_overrides"]["ares-local"]["qwen3-0.6b-q8_0"]
        self.assertIs(entry["supports_tools"], False)
        self.assertEqual(entry["context_window"], 2048)

    def test_qwen4_enables_tools_at_the_full_64k_window(self) -> None:
        cfg = self._merge()
        cfg = self._merge(
            cfg,
            model_id="qwen4-35b-a3b-tarkh-96e",
            context_length=65536,
            supports_tools=True,
        )
        self.assertEqual(cfg["model"]["provider"], "ares-local")
        self.assertEqual(cfg["model"]["default"], "qwen4-35b-a3b-tarkh-96e")
        self.assertEqual(cfg["model"]["context_length"], 65536)
        qwen4 = cfg["model_overrides"]["ares-local"]["qwen4-35b-a3b-tarkh-96e"]
        self.assertIs(qwen4["supports_tools"], True)
        self.assertEqual(qwen4["context_window"], 65536)
        # Switching back restores Qwen3's zero-tool declaration and default pin.
        cfg = self._merge(cfg, context_length=4096)
        self.assertEqual(cfg["model"]["default"], "qwen3-0.6b-q8_0")
        self.assertEqual(cfg["model"]["context_length"], 4096)
        self.assertIs(qwen4["supports_tools"], True)
        basic = cfg["model_overrides"]["ares-local"]["qwen3-0.6b-q8_0"]
        self.assertIs(basic["supports_tools"], False)
        self.assertEqual(basic["context_window"], 4096)

    def test_minicpm5_is_tool_capable_without_changing_qwen3_policy(self) -> None:
        cfg = self._merge()
        cfg = self._merge(
            cfg,
            model_id="minicpm5-15b-a2.5b-q4-k-m",
            context_length=65536,
            supports_tools=True,
        )
        self.assertEqual(cfg["model"]["default"], "minicpm5-15b-a2.5b-q4-k-m")
        mini = cfg["model_overrides"]["ares-local"]["minicpm5-15b-a2.5b-q4-k-m"]
        self.assertEqual(mini, {"supports_tools": True, "context_window": 65536})
        basic = cfg["model_overrides"]["ares-local"]["qwen3-0.6b-q8_0"]
        self.assertIs(basic["supports_tools"], False)

    def test_local_selection_does_not_replace_a_cloud_default(self) -> None:
        cfg = self._merge()
        cfg["model"] = {"provider": "openrouter", "default": "anthropic/test"}
        cfg = self._merge(
            cfg,
            model_id="qwen4-35b-a3b-tarkh-96e",
            context_length=65536,
            supports_tools=True,
        )
        self.assertEqual(cfg["model"], {"provider": "openrouter", "default": "anthropic/test"})
        self.assertIs(
            cfg["model_overrides"]["ares-local"]["qwen4-35b-a3b-tarkh-96e"]["supports_tools"],
            True,
        )


if __name__ == "__main__":
    unittest.main()
