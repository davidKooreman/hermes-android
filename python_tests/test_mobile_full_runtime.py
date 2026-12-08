"""Mobile full-runtime contract: persistent merged config, env contract, network, Python home.

Config round-trip tests need ``ruamel.yaml`` (present on the device and in the Hermes test venv,
absent from a bare stdlib interpreter). Run this file with an interpreter that has it, e.g.
``ares-mobile-native-wheels/build/local-runtime/hermes-test-venv/bin/python``; under a bare
interpreter those cases are skipped with that reason (a skip is not a pass).
"""

from __future__ import annotations

import io
import json
import os
import socket
import stat
import sys
import tempfile
import threading
import unittest
import zipfile
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
for _p in (str(REPO_ROOT), str(RUNTIME_PY)):
    if _p not in sys.path:
        sys.path.insert(0, _p)
if str(RUNTIME_PY) not in sys.path:
    sys.path.insert(0, str(RUNTIME_PY))

from ares_local_runtime import mobile_env  # noqa: E402
from ares_local_runtime import runtime_service  # noqa: E402

try:
    import ruamel.yaml  # noqa: F401

    HAVE_RUAMEL = True
except ImportError:  # pragma: no cover - depends on interpreter
    HAVE_RUAMEL = False

MODEL = "qwen3-0.6b-q8_0"


def _yaml_load(path: Path):
    from ruamel.yaml import YAML

    return YAML(typ="safe").load(path.read_text(encoding="utf-8"))


@unittest.skipUnless(HAVE_RUAMEL, "ruamel.yaml required (device/Hermes venv dependency)")
class MergedConfigTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.home = Path(self._tmp.name) / "home"
        self.home.mkdir()
        self.workspace = self.home / "workspace"
        from ares_local_runtime import mobile_config

        self.mc = mobile_config

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, port: int, key: str, n_ctx: int = 2048):
        return self.mc.write_runtime_config(
            self.home,
            local_base_url=f"http://127.0.0.1:{port}/v1",
            local_api_key=key,
            model_id=MODEL,
            context_length=n_ctx,
            workspace=self.workspace,
        )

    def test_fresh_install_defaults_to_local_qwen_with_all_tools(self) -> None:
        info = self._write(41000, "k1")
        self.assertTrue(info["created"])
        cfg = _yaml_load(self.home / "config.yaml")
        # model.context_length pins the on-device default's real window (fork per-model tool gate).
        self.assertEqual(cfg["model"], {"provider": "ares-local", "default": MODEL, "context_length": 2048})
        provider = cfg["providers"]["ares-local"]
        self.assertEqual(provider["base_url"], "http://127.0.0.1:41000/v1")
        self.assertEqual(provider["api_key"], "k1")
        self.assertEqual(provider["model"], MODEL)
        self.assertEqual(provider["context_length"], 2048)
        self.assertEqual(provider["api_mode"], "chat_completions")
        self.assertEqual(cfg["terminal"]["cwd"], str(self.workspace))
        self.assertIs(cfg["dashboard"]["turn_isolation"], False)
        self.assertIs(cfg["local_runtime"]["enabled"], False)
        # Full Hermes: no zero-tool restriction, no cloud fallback suppression.
        self.assertNotIn("platform_toolsets", cfg)
        mode = stat.S_IMODE((self.home / "config.yaml").stat().st_mode)
        self.assertEqual(mode, 0o600)

    def test_restart_merges_only_managed_keys_and_preserves_user_choices(self) -> None:
        self._write(41000, "k1")
        path = self.home / "config.yaml"
        user_text = "\n".join(
            [
                "# my notes survive",
                "model:",
                "  provider: anthropic  # cloud default chosen by the user",
                "  default: claude-sonnet-4-6",
                "providers:",
                "  ares-local:",
                "    base_url: http://127.0.0.1:41000/v1",
                "    api_key: k1",
                "    model: qwen3-0.6b-q8_0",
                "    context_length: 2048",
                "    api_mode: chat_completions",
                "  my-gateway:",
                "    base_url: https://gateway.example.com/v1",
                "    key_env: MY_GATEWAY_KEY",
                "platform_toolsets:",
                "  cli: [web, terminal]",
                "toolsets: [hermes-cli]",
                "terminal:",
                "  cwd: /somewhere/else",
                "  backend: local",
                "  timeout: 99",
                "dashboard:",
                "  turn_isolation: true",
                "  theme: dark",
                "fallback_model:",
                "  provider: openrouter",
                "  model: x/y",
                "",
            ]
        )
        path.write_text(user_text, encoding="utf-8")

        info = self._write(42999, "k2", n_ctx=4096)
        self.assertFalse(info["created"])
        raw = path.read_text(encoding="utf-8")
        self.assertIn("# my notes survive", raw)
        self.assertIn("# cloud default chosen by the user", raw)
        cfg = _yaml_load(path)
        self.assertEqual(cfg["model"], {"provider": "anthropic", "default": "claude-sonnet-4-6"})
        self.assertEqual(cfg["providers"]["my-gateway"]["key_env"], "MY_GATEWAY_KEY")
        self.assertEqual(cfg["providers"]["ares-local"]["base_url"], "http://127.0.0.1:42999/v1")
        self.assertEqual(cfg["providers"]["ares-local"]["api_key"], "k2")
        self.assertEqual(cfg["providers"]["ares-local"]["context_length"], 4096)
        self.assertEqual(cfg["platform_toolsets"], {"cli": ["web", "terminal"]})
        self.assertEqual(cfg["toolsets"], ["hermes-cli"])
        self.assertEqual(cfg["terminal"], {"cwd": str(self.workspace), "backend": "local", "timeout": 99})
        self.assertEqual(cfg["dashboard"], {"turn_isolation": False, "theme": "dark"})
        self.assertEqual(cfg["fallback_model"], {"provider": "openrouter", "model": "x/y"})

    def test_legacy_v1_rewritten_profile_migrates_to_named_provider_with_tools(self) -> None:
        legacy = "\n".join(
            [
                "model:",
                "  provider: custom",
                f"  default: {MODEL}",
                "  base_url: http://127.0.0.1:40807/v1",
                "platform_toolsets:",
                "  cli: []",
                "terminal:",
                f"  cwd: {self.workspace}",
                "dashboard:",
                "  turn_isolation: false",
                "local_runtime:",
                "  enabled: false",
                "",
            ]
        )
        (self.home / "config.yaml").write_text(legacy, encoding="utf-8")
        info = self._write(43000, "k3")
        self.assertTrue(info["migrated_legacy_v1"])
        cfg = _yaml_load(self.home / "config.yaml")
        self.assertEqual(cfg["model"], {"provider": "ares-local", "default": MODEL, "context_length": 2048})
        self.assertNotIn("platform_toolsets", cfg)
        self.assertEqual(cfg["providers"]["ares-local"]["base_url"], "http://127.0.0.1:43000/v1")

    def test_user_custom_loopback_with_tools_is_not_treated_as_legacy(self) -> None:
        text = "\n".join(
            [
                "model:",
                "  provider: custom",
                "  default: my-model",
                "  base_url: http://127.0.0.1:8080/v1",
                "platform_toolsets:",
                "  cli: [terminal]",
                "",
            ]
        )
        (self.home / "config.yaml").write_text(text, encoding="utf-8")
        info = self._write(43001, "k4")
        self.assertFalse(info["migrated_legacy_v1"])
        cfg = _yaml_load(self.home / "config.yaml")
        self.assertEqual(cfg["model"]["provider"], "custom")
        self.assertEqual(cfg["model"]["default"], "my-model")
        self.assertEqual(cfg["platform_toolsets"], {"cli": ["terminal"]})

    def test_unparseable_config_is_preserved_aside_and_recreated(self) -> None:
        (self.home / "config.yaml").write_text("model: [unclosed\n", encoding="utf-8")
        info = self._write(43002, "k5")
        self.assertTrue(info["created"])
        self.assertTrue(info["backup_path"])
        self.assertEqual(Path(info["backup_path"]).read_text(encoding="utf-8"), "model: [unclosed\n")
        cfg = _yaml_load(self.home / "config.yaml")
        self.assertEqual(cfg["model"]["provider"], "ares-local")

    def test_info_never_contains_the_api_key(self) -> None:
        info = self._write(41000, "very-secret-key")
        self.assertNotIn("very-secret-key", json.dumps(info))


class MobileEnvironmentContractTests(unittest.TestCase):
    def test_environment_contract(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, native, tmpdir = root / "home", root / "lib/arm64", root / "cache/hermes-tmp"
            native.mkdir(parents=True)
            (native / "libhermes_python.so").write_bytes(b"\x7fELF")
            pyhome = {"home": str(root / "py/abc"), "site_packages": str(root / "py/abc/lib/python3.14/site-packages"),
                      "cacert": str(root / "py/abc/cacert.pem")}
            env = mobile_env.build_mobile_environment(
                home_dir=str(home), native_lib_dir=str(native), tmp_dir=str(tmpdir),
                hermes_source_dir="/src/hermes", python_home=pyhome, base_path="/system/bin:/system/xbin")
            self.assertEqual(env["HERMES_MOBILE_PYTHON"], str(native / "libhermes_python.so"))
            self.assertEqual(env["HERMES_MOBILE_SHELL"], "/system/bin/sh")
            self.assertEqual(env["HERMES_HOME"], str(home))
            self.assertEqual(env["HOME"], str(home))
            self.assertEqual(env["TMPDIR"], str(tmpdir))
            self.assertEqual(env["PYTHONHOME"], pyhome["home"])
            self.assertEqual(env["HERMES_MOBILE_PYTHONHOME"], pyhome["home"])
            self.assertEqual(env["PYTHONPATH"], "/src/hermes")
            self.assertEqual(env["SSL_CERT_FILE"], pyhome["cacert"])
            path_parts = env["PATH"].split(":")
            self.assertEqual(path_parts[0], str(home / "bin"))
            self.assertIn("/system/bin", path_parts)
            self.assertEqual(env["LD_LIBRARY_PATH"].split(":")[0], str(native))
            self.assertEqual(env["SHELL"], "/system/bin/sh")

    def test_apply_sets_env_removes_v1_openai_pairing_and_links_python(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            launcher = root / "lib/libhermes_python.so"
            launcher.parent.mkdir(parents=True)
            launcher.write_bytes(b"\x7fELF")
            fake_environ = {"OPENAI_BASE_URL": "http://127.0.0.1:1/v1", "OPENAI_API_KEY": "llama-token", "KEEP": "1"}
            env = {"HERMES_HOME": str(home), "HERMES_MOBILE_PYTHON": str(launcher), "PATH": f"{home / 'bin'}:/system/bin",
                   "TMPDIR": str(root / "tmp")}
            applied = mobile_env.apply_mobile_environment(env, environ=fake_environ, managed_llama_token="llama-token")
            self.assertNotIn("OPENAI_BASE_URL", fake_environ)
            self.assertNotIn("OPENAI_API_KEY", fake_environ)
            self.assertEqual(fake_environ["KEEP"], "1")
            self.assertEqual(fake_environ["HERMES_MOBILE_PYTHON"], str(launcher))
            for name in ("python3", "python", "python3.14"):
                link = home / "bin" / name
                self.assertTrue(link.is_symlink(), name)
                self.assertEqual(os.readlink(link), str(launcher))
            self.assertTrue((root / "tmp").is_dir())
            self.assertNotIn("llama-token", json.dumps(applied))

    def test_user_openai_key_is_not_removed(self) -> None:
        fake_environ = {"OPENAI_API_KEY": "sk-user-cloud-key"}
        with tempfile.TemporaryDirectory() as tmp:
            mobile_env.apply_mobile_environment({"HERMES_HOME": tmp}, environ=fake_environ,
                                                managed_llama_token="llama-token")
        self.assertEqual(fake_environ["OPENAI_API_KEY"], "sk-user-cloud-key")


def _imy(files: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in files.items():
            zf.writestr(name, data)
    return buf.getvalue()


def _fake_apk(path: Path, *, marker: bytes = b"1") -> None:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as apk:
        apk.writestr("assets/chaquopy/build.json", json.dumps({"python_version": "3.14", "m": marker.decode()}))
        apk.writestr("assets/chaquopy/bootstrap.imy", _imy({
            "java/__init__.pyc": b"java", "pkg_resources/__init__.pyc": b"pr", "importlib/x.pyc": b"x"}))
        apk.writestr("assets/chaquopy/stdlib-common.imy", _imy({"os.pyc": b"os" + marker, "encodings/__init__.pyc": b"e"}))
        apk.writestr("assets/chaquopy/stdlib-arm64-v8a.imy", _imy({"_ssl.cpython-314-aarch64-linux-android.so": b"ssl"}))
        apk.writestr("assets/chaquopy/bootstrap-native/arm64-v8a/math.cpython-314-aarch64-linux-android.so", b"math")
        apk.writestr("assets/chaquopy/bootstrap-native/arm64-v8a/java/chaquopy.so", b"chaquopy")
        apk.writestr("assets/chaquopy/requirements-common.imy", _imy({"openai/__init__.pyc": b"oa", "x.pth": b"import os"}))
        apk.writestr("assets/chaquopy/requirements-arm64-v8a.imy", _imy({}))
        apk.writestr("assets/chaquopy/app.imy", _imy({"ares_local_runtime/__init__.py": b""}))
        apk.writestr("assets/chaquopy/cacert.pem", b"-----BEGIN CERTIFICATE-----\n")
        apk.writestr("assets/chaquopy/../../evil.pyc", b"")  # never extracted: not a chaquopy asset member


class PythonHomeExtractionTests(unittest.TestCase):
    def test_extracts_standard_cpython_layout_from_chaquopy_assets(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk = root / "base.apk"
            _fake_apk(apk)
            info = mobile_env.prepare_python_home(str(apk), str(root / "pyhome"))
            home = Path(info["home"])
            lib = home / "lib/python3.14"
            self.assertEqual((lib / "os.pyc").read_bytes(), b"os1")
            self.assertTrue((lib / "importlib/x.pyc").is_file())
            self.assertTrue((lib / "pkg_resources/__init__.pyc").is_file())
            self.assertFalse((lib / "java").exists(), "Chaquopy Java bridge must not enter the CLI stdlib")
            self.assertTrue((lib / "lib-dynload/_ssl.cpython-314-aarch64-linux-android.so").is_file())
            self.assertTrue((lib / "lib-dynload/math.cpython-314-aarch64-linux-android.so").is_file())
            self.assertFalse((lib / "lib-dynload/chaquopy.so").exists())
            self.assertTrue((lib / "site-packages/openai/__init__.pyc").is_file())
            self.assertEqual(info["site_packages"], str(lib / "site-packages"))
            self.assertTrue(Path(info["cacert"]).is_file())
            self.assertFalse(info["cached"])
            self.assertFalse((root / "evil.pyc").exists())

            again = mobile_env.prepare_python_home(str(apk), str(root / "pyhome"))
            self.assertTrue(again["cached"])
            self.assertEqual(again["home"], info["home"])

            # A new APK build gets a new home and the stale one is pruned.
            _fake_apk(apk, marker=b"2")
            new = mobile_env.prepare_python_home(str(apk), str(root / "pyhome"))
            self.assertNotEqual(new["home"], info["home"])
            self.assertFalse(Path(info["home"]).exists())
            self.assertEqual((Path(new["home"]) / "lib/python3.14/os.pyc").read_bytes(), b"os2")

    def test_rejects_traversal_inside_imy(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk = root / "base.apk"
            with zipfile.ZipFile(apk, "w") as z:
                z.writestr("assets/chaquopy/build.json", "{}")
                z.writestr("assets/chaquopy/stdlib-common.imy", _imy({"../../escape.pyc": b"x"}))
            with self.assertRaises(ValueError):
                mobile_env.prepare_python_home(str(apk), str(root / "pyhome"))
            self.assertFalse((root / "escape.pyc").exists())


class NetworkEnabledTests(unittest.TestCase):
    def test_offline_guard_is_gone_and_status_reports_network_enabled(self) -> None:
        self.assertFalse(hasattr(runtime_service, "install_offline_network_guard"))
        status = json.loads(runtime_service.get_runtime_status())
        self.assertIs(status["offline_guard_active"], False)
        self.assertIs(status["network_enabled"], True)

    def test_start_path_never_patches_socket_apis(self) -> None:
        src = (RUNTIME_PY / "ares_local_runtime/runtime_service.py").read_text(encoding="utf-8")
        for patched in ("socket.getaddrinfo =", "socket.create_connection =", "socket.socket.connect =",
                        "socket.socket.connect_ex ="):
            self.assertNotIn(patched, src)


class ModelForegroundOnlyTests(unittest.TestCase):
    def test_unload_model_keeps_hermes_and_llama_server_running(self) -> None:
        backend = mock.Mock()
        backend.model_info.return_value = {"loaded": True, "n_ctx": 2048, "n_threads": 2}
        server = mock.Mock()
        llama = mock.Mock()
        with mock.patch.dict(runtime_service._RUNTIME_STATE, {
            "server": server, "backend": backend, "llama_srv": llama, "port": 1234, "token": "t",
            "model_id": MODEL, "model_path": "/m.gguf", "n_ctx": 2048, "n_threads": 2}, clear=True):
            result = json.loads(runtime_service.unload_local_model("background"))
            self.assertTrue(result["ok"])
            self.assertEqual(result["reason"], "background")
            backend.unload.assert_called_once()
            llama.stop.assert_not_called()
            self.assertFalse(server.should_exit is True)
            self.assertIs(runtime_service._RUNTIME_STATE.get("server"), server)

            backend.model_info.return_value = {"loaded": False}
            backend.load_model.return_value = {"ok": True, "loaded": True, "n_ctx": 2048, "n_threads": 2}
            reloaded = json.loads(runtime_service.ensure_local_model_loaded())
            self.assertTrue(reloaded["ok"])
            backend.load_model.assert_called_once_with(
                "/m.gguf", draft_model_path="", n_ctx=2048, n_batch=256, n_threads=2,
            )

    def test_hermes_readiness_is_independent_of_local_model(self) -> None:
        backend = mock.Mock()
        backend.model_info.return_value = {"loaded": False}
        with mock.patch.dict(runtime_service._RUNTIME_STATE, {
            "server": mock.Mock(), "backend": backend, "llama_srv": mock.Mock(), "port": 1234,
            "model_id": MODEL}, clear=True):
            status = json.loads(runtime_service.get_runtime_status())
        self.assertTrue(status["running"])
        self.assertTrue(status["hermes_running"])
        self.assertFalse(status["model_loaded"])
        self.assertEqual(status["port"], 1234)


class PythonCliSelfTestTests(unittest.TestCase):
    def test_selftest_spawns_the_launcher_from_the_runtime_and_records_result(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            env = {"HERMES_MOBILE_PYTHON": sys.executable, "PATH": os.environ.get("PATH", "")}
            result = runtime_service.run_python_cli_selftest(str(home), environ=env, timeout=60)
            self.assertTrue(result["ok"], result)
            self.assertEqual(result["returncode"], 0)
            self.assertIn("3.", result["version"])
            self.assertTrue(result["ssl"])
            self.assertTrue(result["sqlite3"])
            saved = json.loads((home / "logs/ares-python-cli-selftest.json").read_text())
            self.assertEqual(saved["returncode"], 0)

    def test_selftest_reports_missing_launcher(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            result = runtime_service.run_python_cli_selftest(tmp, environ={}, timeout=5)
            self.assertFalse(result["ok"])
            self.assertEqual(result["error"], "HERMES_MOBILE_PYTHON not set")


class ProviderDependencyLockTests(unittest.TestCase):
    LOCK = REPO_ROOT / "android/local-runtime/requirements-hermes-mobile-android-314.lock"

    def _pins(self) -> dict[str, str]:
        from tools.local_runtime import probe_lock

        lines = self.LOCK.read_text(encoding="utf-8").splitlines()
        self.assertEqual(probe_lock.validate_requirements_lock(lines), [])
        pins = {}
        for entry in probe_lock._join_continuation_lines(lines):
            name, _, ver = entry.split()[0].partition("==")
            pins[name.lower().replace("_", "-")] = ver
        return pins

    def test_cloud_provider_sdks_are_locked_for_android(self) -> None:
        pins = self._pins()
        # Fork pyproject extras: anthropic (native Anthropic), mistral, bedrock; versions = fork uv.lock.
        self.assertEqual(pins.get("anthropic"), "0.125.0")
        self.assertEqual(pins.get("mistralai"), "2.10.1")
        self.assertEqual(pins.get("boto3"), "1.43.115")
        self.assertEqual(pins.get("botocore"), "1.43.115")
        self.assertEqual(pins.get("openai"), "2.54.0")
        self.assertEqual(pins.get("google-auth"), "2.62.0")
        self.assertEqual(pins.get("azure-identity"), "1.26.0")
        self.assertEqual(pins.get("msal"), "1.39.0")
        self.assertEqual(pins.get("cryptography"), "50.0.2")
        self.assertEqual(pins.get("cffi"), "2.1.1")
        self.assertEqual(pins.get("rpds-py"), "2026.9.1")
        # botocore requires python-dateutil<3; the fork's uv.lock pins 2.9.0.post0.
        self.assertEqual(pins.get("python-dateutil"), "2.9.0.post0")

    def test_native_crypto_and_mcp_wheels_match_artifact_lock(self) -> None:
        pins = self._pins()
        artifact_lock = json.loads(
            (REPO_ROOT / "android/local-runtime/runtime-artifacts.lock.json").read_text(encoding="utf-8")
        )
        wheels = {entry["filename"]: entry for entry in artifact_lock["native_wheels"]}
        self.assertEqual(len(wheels), 6)
        expected = {
            "cffi": "cffi-2.1.1-cp314-cp314-android_24_arm64_v8a.whl",
            "cryptography": "cryptography-50.0.2-cp314-abi3-android_24_arm64_v8a.whl",
            "rpds-py": "rpds_py-2026.9.1-cp314-cp314-android_24_arm64_v8a.whl",
        }
        for package, filename in expected.items():
            self.assertIn(filename, wheels)
            self.assertGreater(wheels[filename]["bytes"], 0)
            self.assertEqual(len(wheels[filename]["sha256"]), 64)
            self.assertEqual(pins[package], filename.split("-", 1)[1].split("-cp314", 1)[0])


if __name__ == "__main__":
    unittest.main()
