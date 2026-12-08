"""Cross-worker integration contract for the full on-device Hermes (fork A + runtime B + phone use D).

* (a) The merged ``config.yaml`` declares the on-device Qwen tool-less with its real window
  (``model_overrides.ares-local.<model>: {supports_tools: false, context_window: n_ctx}``) and pins
  ``model.context_length`` only while the default model IS the on-device model, so a local chat runs
  with zero tools while every toolset stays enabled for cloud chats.
* (b) The ``ares_phone`` plugin travels inside the runtime archive (``ares_plugins/ares_phone``), is
  installed as real files at ``$HERMES_HOME/plugins/ares_phone`` and enabled through
  ``plugins.enabled`` (never through ``platform_toolsets`` or the process env).
"""

from __future__ import annotations


import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
for _p in (str(REPO_ROOT), str(RUNTIME_PY)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

from ares_local_runtime import runtime_service  # noqa: E402

try:
    import ruamel.yaml  # noqa: F401

    HAVE_RUAMEL = True
except ImportError:  # pragma: no cover - depends on interpreter
    HAVE_RUAMEL = False

MODEL = "qwen3-0.6b-q8_0"
PLUGIN_SRC = REPO_ROOT / "hermes_plugins" / "ares_phone"


def _yaml_load(path: Path):
    from ruamel.yaml import YAML

    return YAML(typ="safe").load(path.read_text(encoding="utf-8"))


def _bundle_root(tmp: Path) -> Path:
    """The ``ares_plugins`` dir as the runtime archive extracts it on the device."""
    root = tmp / "source" / "ares_plugins"
    dest = root / "ares_phone"
    dest.mkdir(parents=True)
    for f in sorted(PLUGIN_SRC.iterdir()):
        if f.is_file() and f.suffix in (".py", ".yaml"):
            (dest / f.name).write_bytes(f.read_bytes())
    return root


@unittest.skipUnless(HAVE_RUAMEL, "ruamel.yaml required (device/Hermes venv dependency)")
class LocalModelToolGateConfigTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.home = Path(self._tmp.name) / "home"
        self.home.mkdir()
        from ares_local_runtime import mobile_config

        self.mc = mobile_config

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, n_ctx: int = 2048, **kw):
        return self.mc.write_runtime_config(
            self.home, local_base_url="http://127.0.0.1:41000/v1", local_api_key="k",
            model_id=MODEL, context_length=n_ctx, workspace=self.home / "workspace", **kw)

    def _cfg(self):
        return _yaml_load(self.home / "config.yaml")

    def test_fresh_install_declares_local_model_tool_less_with_its_window(self) -> None:
        self._write(2048)
        cfg = self._cfg()
        self.assertEqual(cfg["model_overrides"]["ares-local"][MODEL],
                         {"supports_tools": False, "context_window": 2048})
        self.assertEqual(cfg["model"], {"provider": "ares-local", "default": MODEL, "context_length": 2048})
        self.assertNotIn("platform_toolsets", cfg)

    def test_window_change_updates_the_declaration_and_default_pin(self) -> None:
        self._write(2048)
        self._write(4096)
        cfg = self._cfg()
        self.assertEqual(cfg["model_overrides"]["ares-local"][MODEL]["context_window"], 4096)
        self.assertEqual(cfg["model"]["context_length"], 4096)

    def test_cloud_default_gets_no_local_window_and_a_stale_managed_pin_is_removed(self) -> None:
        self._write(2048)
        path = self.home / "config.yaml"
        text = path.read_text(encoding="utf-8").replace("provider: ares-local", "provider: host-stub", 1)
        text = text.replace(f"default: {MODEL}", "default: stub-cloud", 1)
        path.write_text(text, encoding="utf-8")
        self._write(2048)
        cfg = self._cfg()
        self.assertEqual(cfg["model"], {"provider": "host-stub", "default": "stub-cloud"})
        # The local model stays declared tool-less for per-chat use.
        self.assertIs(cfg["model_overrides"]["ares-local"][MODEL]["supports_tools"], False)

    def test_user_overrides_and_own_cloud_window_are_preserved(self) -> None:
        (self.home / "config.yaml").write_text("\n".join([
            "model:", "  provider: openrouter", "  default: x/y", "  context_length: 200000",
            "model_overrides:", "  openrouter:", "    x/y:", "      context_window: 200000",
            "  ares-local:", f"    {MODEL}:", "      max_output_tokens: 256", ""]), encoding="utf-8")
        self._write(4096)
        cfg = self._cfg()
        self.assertEqual(cfg["model"]["context_length"], 200000)
        self.assertEqual(cfg["model_overrides"]["openrouter"], {"x/y": {"context_window": 200000}})
        self.assertEqual(cfg["model_overrides"]["ares-local"][MODEL],
                         {"max_output_tokens": 256, "supports_tools": False, "context_window": 4096})


@unittest.skipUnless(HAVE_RUAMEL, "ruamel.yaml required (device/Hermes venv dependency)")
class BundledPhonePluginTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.bundle = _bundle_root(self.tmp)
        from ares_local_runtime import mobile_config

        self.mc = mobile_config

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, **kw):
        return self.mc.write_runtime_config(
            self.home, local_base_url="http://127.0.0.1:41000/v1", local_api_key="k",
            model_id=MODEL, context_length=2048, workspace=self.home / "workspace",
            bundled_plugins_root=self.bundle, **kw)

    def test_plugin_is_installed_as_real_files_and_enabled_by_config(self) -> None:
        info = self._write()
        dest = self.home / "plugins" / "ares_phone"
        for name in ("plugin.yaml", "__init__.py", "tools.py"):
            self.assertTrue((dest / name).is_file() and not (dest / name).is_symlink(), name)
            self.assertEqual((dest / name).read_bytes(), (PLUGIN_SRC / name).read_bytes())
        cfg = _yaml_load(self.home / "config.yaml")
        self.assertEqual(cfg["plugins"]["enabled"], ["ares_phone"])
        self.assertNotIn("platform_toolsets", cfg)
        self.assertEqual(info["bundled_plugins"], ["ares_phone"])

    def test_user_plugins_are_kept_and_a_user_disable_wins(self) -> None:
        (self.home / "config.yaml").write_text(
            "plugins:\n  enabled: [my_plugin]\n", encoding="utf-8")
        self._write()
        self.assertEqual(_yaml_load(self.home / "config.yaml")["plugins"]["enabled"], ["my_plugin", "ares_phone"])
        self._write()  # idempotent
        self.assertEqual(_yaml_load(self.home / "config.yaml")["plugins"]["enabled"], ["my_plugin", "ares_phone"])

        (self.home / "config.yaml").write_text(
            "plugins:\n  enabled: []\n  disabled: [ares_phone]\n", encoding="utf-8")
        self._write()
        plugins = _yaml_load(self.home / "config.yaml")["plugins"]
        self.assertEqual(plugins["enabled"], [])
        self.assertEqual(plugins["disabled"], ["ares_phone"])

    def test_stale_installed_copy_is_replaced_and_strays_removed(self) -> None:
        dest = self.home / "plugins" / "ares_phone"
        dest.mkdir(parents=True)
        (dest / "tools.py").write_text("OLD = True\n", encoding="utf-8")
        (dest / "stray.py").write_text("x = 1\n", encoding="utf-8")
        self._write()
        self.assertEqual((dest / "tools.py").read_bytes(), (PLUGIN_SRC / "tools.py").read_bytes())
        self.assertFalse((dest / "stray.py").exists())

    def test_missing_bundle_installs_and_enables_nothing(self) -> None:
        self.mc.write_runtime_config(
            self.home, local_base_url="http://127.0.0.1:41000/v1", local_api_key="k", model_id=MODEL,
            context_length=2048, workspace=self.home / "workspace", bundled_plugins_root=self.tmp / "absent")
        self.assertNotIn("plugins", _yaml_load(self.home / "config.yaml"))
        self.assertFalse((self.home / "plugins").exists())


class StartPathPassesBundledPluginsTests(unittest.TestCase):
    """``start_local_hermes`` installs the plugins shipped in the extracted runtime source."""

    def test_start_writes_config_with_the_source_bundled_plugins_root(self) -> None:
        seen: dict = {}

        class _Backend:
            def init(self):
                pass

            def load_model(self, *a, **k):
                return {"ok": True, "loaded": True, "n_ctx": 2048, "n_threads": 2}

            def unload(self):
                pass

        class _Llama:
            token = "tok"

            def __init__(self, *a, **k):
                pass

            def start(self):
                return 40001

            def stop(self):
                pass

        def _record(home, **kw):
            seen.update(kw)
            raise RuntimeError("stop after config")

        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(runtime_service, "JniLlamaBackend", _Backend), \
                mock.patch.object(runtime_service, "LocalLlamaHttpServer", _Llama), \
                mock.patch.object(runtime_service, "prepare_mobile_environment", lambda *a, **k: {}), \
                mock.patch("ares_local_runtime.mobile_config.write_runtime_config", _record):
            reply = json.loads(runtime_service.start_local_hermes(
                str(Path(tmp) / "home"), str(Path(tmp) / "src"), str(Path(tmp) / "m.gguf")))
        self.assertEqual(reply.get("error"), "stop after config")
        self.assertEqual(Path(seen["bundled_plugins_root"]), Path(tmp) / "src" / "ares_plugins")


def _git(repo: Path, *args: str) -> str:
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], text=True,
        env={"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
             "GIT_COMMITTER_EMAIL": "t@t", "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "HOME": str(repo)}).strip()


class RuntimeArchiveBundlesPluginTests(unittest.TestCase):
    def test_archive_carries_the_phone_plugin_and_records_its_digest(self) -> None:
        from tools.local_runtime import runtime_archive

        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "fork"
            (repo / "agent").mkdir(parents=True)
            (repo / "run_agent.py").write_text("print('agent')\n")
            (repo / "agent/__init__.py").write_text("")
            _git(repo, "init", "-q", "-b", "main")
            _git(repo, "add", "-A")
            _git(repo, "commit", "-q", "-m", "one")
            built = runtime_archive.build_runtime_archive(repo, "HEAD", Path(tmp) / "out")
            again = runtime_archive.build_runtime_archive(repo, "HEAD", Path(tmp) / "out2")
            self.assertEqual(built["archive_sha256"], again["archive_sha256"])
            with tarfile.open(built["archive_path"]) as tf:
                names = set(tf.getnames())
                tools_py = tf.extractfile("ares_plugins/ares_phone/tools.py").read()
            self.assertTrue({"ares_plugins/ares_phone/plugin.yaml", "ares_plugins/ares_phone/__init__.py",
                             "ares_plugins/ares_phone/tools.py"} <= names)
            self.assertEqual(tools_py, (PLUGIN_SRC / "tools.py").read_bytes())
            self.assertFalse(any("__pycache__" in n for n in names))
            manifest = json.loads(Path(built["manifest_path"]).read_text())
            digest = runtime_archive.plugin_tree_digest(PLUGIN_SRC)
            self.assertEqual(manifest["bundled_plugins"], {"ares_phone": digest})

    def test_locked_archive_matches_the_current_plugin_source(self) -> None:
        """A plugin edit without a rebuilt runtime archive would ship stale phone tools."""
        from tools.local_runtime import runtime_archive

        lock = json.loads((REPO_ROOT / "android/local-runtime/runtime-artifacts.lock.json").read_text())
        self.assertEqual(lock["hermes_fork"].get("bundled_plugins"),
                         {"ares_phone": runtime_archive.plugin_tree_digest(PLUGIN_SRC)})


if __name__ == "__main__":
    unittest.main()
