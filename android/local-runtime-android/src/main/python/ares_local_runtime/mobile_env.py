"""Process environment contract and standalone CPython home for the embedded Android runtime.

Contract (shared with the Hermes fork and the Dart client; do not change names):

* ``HERMES_MOBILE_PYTHON`` — absolute path of the executable launcher ``libhermes_python.so`` in the
  app's ``nativeLibraryDir`` (the only app-writable-free location Android lets an app ``execve``).
  It behaves like the ``python3`` CLI (``-c``, ``-m``, script path, stdin).
* ``HERMES_MOBILE_SHELL=/system/bin/sh``.
* ``HERMES_HOME`` = app-private Hermes home; workspace = ``$HERMES_HOME/workspace``.

Chaquopy imports its stdlib/requirements from APK asset zips through a Java-backed importer that a
separate process cannot use. :func:`prepare_python_home` therefore extracts the same assets (from the
installed APK, keyed on Chaquopy's ``build.json``) into a conventional CPython prefix::

    <root>/<key>/lib/python3.14/                 bootstrap.imy (minus java/) + stdlib-common.imy
    <root>/<key>/lib/python3.14/lib-dynload/     stdlib-<abi>.imy + bootstrap-native/<abi>/*.so
    <root>/<key>/lib/python3.14/site-packages/   requirements-common.imy + requirements-<abi>.imy
    <root>/<key>/cacert.pem

so the launcher runs the very same interpreter build and packages with ``PYTHONHOME=<root>/<key>``.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any, MutableMapping

LAUNCHER_NAME = "libhermes_python.so"
MOBILE_SHELL = "/system/bin/sh"
PY_VER = "3.14"
ABI = "arm64-v8a"
_ASSET = "assets/chaquopy/"
_HOME_MARKER = ".ares-python-home"
_PYTHON_LINK_NAMES = ("python3", "python", f"python{PY_VER}")


def _safe_member_path(dest: Path, name: str) -> Path | None:
    """Resolve a zip member under ``dest``; directories return None; traversal raises."""
    if name.endswith("/"):
        return None
    pure = PurePosixPath(name)
    if pure.is_absolute() or ".." in pure.parts or not pure.parts:
        raise ValueError(f"Unsafe archive member: {name!r}")
    out = (dest / Path(*pure.parts)).resolve()
    if not out.is_relative_to(dest.resolve()):
        raise ValueError(f"Archive member escaped destination: {name!r}")
    return out


def _extract_zip_bytes(data_zip: zipfile.ZipFile, dest: Path, *, skip_prefixes: tuple[str, ...] = ()) -> int:
    count = 0
    for info in data_zip.infolist():
        if any(info.filename.startswith(p) for p in skip_prefixes):
            continue
        out = _safe_member_path(dest, info.filename)
        if out is None:
            continue
        out.parent.mkdir(parents=True, exist_ok=True)
        with data_zip.open(info) as src, open(out, "wb") as dst:
            shutil.copyfileobj(src, dst, 1024 * 1024)
        count += 1
    return count


def _extract_nested_imy(apk: zipfile.ZipFile, member: str, dest: Path, *, skip_prefixes: tuple[str, ...] = ()) -> int:
    try:
        info = apk.getinfo(member)
    except KeyError:
        return 0
    with apk.open(info) as raw:
        # Stored (noCompress) assets are seekable in place; otherwise spool via a temp file.
        if raw.seekable():
            with zipfile.ZipFile(raw) as inner:
                return _extract_zip_bytes(inner, dest, skip_prefixes=skip_prefixes)
    spool = dest.parent / f".spool-{os.getpid()}.imy"
    try:
        with apk.open(info) as src, open(spool, "wb") as dst:
            shutil.copyfileobj(src, dst, 1024 * 1024)
        with zipfile.ZipFile(spool) as inner:
            return _extract_zip_bytes(inner, dest, skip_prefixes=skip_prefixes)
    finally:
        try:
            spool.unlink()
        except OSError:
            pass


def python_home_key(apk_path: str) -> str:
    """Stable key for one APK build: ``build.json`` lists every Chaquopy asset's SHA-1."""
    with zipfile.ZipFile(apk_path) as apk:
        h = hashlib.sha256()
        h.update(apk.read(_ASSET + "build.json"))
        for name in sorted(n for n in apk.namelist() if n.startswith(_ASSET) and n.endswith(".imy")):
            info = apk.getinfo(name)
            h.update(f"{name}:{info.CRC}:{info.file_size}".encode())
    return h.hexdigest()[:24]


def prepare_python_home(apk_path: str, root_dir: str, *, abi: str = ABI) -> dict[str, Any]:
    """Extract (once per APK build) a standard CPython prefix from the installed APK's Chaquopy assets."""
    key = python_home_key(apk_path)
    root = Path(root_dir)
    root.mkdir(parents=True, exist_ok=True)
    home = root / key
    lib = home / "lib" / f"python{PY_VER}"
    info: dict[str, Any] = {
        "home": str(home),
        "stdlib": str(lib),
        "site_packages": str(lib / "site-packages"),
        "cacert": str(home / "cacert.pem"),
        "key": key,
    }
    marker = home / _HOME_MARKER
    if marker.is_file() and marker.read_text(encoding="utf-8").strip() == key:
        info["cached"] = True
        _prune_stale_homes(root, keep=key)
        return info

    staging = root / f".staging-{key}-{os.getpid()}"
    shutil.rmtree(staging, ignore_errors=True)
    s_lib = staging / "lib" / f"python{PY_VER}"
    dynload = s_lib / "lib-dynload"
    site = s_lib / "site-packages"
    for d in (dynload, site):
        d.mkdir(parents=True, exist_ok=True)
    counts: dict[str, int] = {}
    try:
        with zipfile.ZipFile(apk_path) as apk:
            counts["bootstrap"] = _extract_nested_imy(apk, _ASSET + "bootstrap.imy", s_lib, skip_prefixes=("java/",))
            counts["stdlib"] = _extract_nested_imy(apk, _ASSET + "stdlib-common.imy", s_lib)
            counts["stdlib_native"] = _extract_nested_imy(apk, _ASSET + f"stdlib-{abi}.imy", dynload)
            counts["requirements"] = _extract_nested_imy(apk, _ASSET + "requirements-common.imy", site)
            counts["requirements_native"] = _extract_nested_imy(apk, _ASSET + f"requirements-{abi}.imy", site)
            native_prefix = _ASSET + f"bootstrap-native/{abi}/"
            n = 0
            for member in apk.namelist():
                if not member.startswith(native_prefix) or member.endswith("/"):
                    continue
                rel = member[len(native_prefix):]
                if "/" in rel:  # java/chaquopy.so is the JNI bridge, useless outside the app process
                    continue
                out = _safe_member_path(dynload, rel)
                assert out is not None
                with apk.open(member) as src, open(out, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                n += 1
            counts["bootstrap_native"] = n
            try:
                with apk.open(_ASSET + "cacert.pem") as src, open(staging / "cacert.pem", "wb") as dst:
                    shutil.copyfileobj(src, dst)
            except KeyError:
                pass
        (staging / _HOME_MARKER).write_text(key, encoding="utf-8")
        if home.exists():
            shutil.rmtree(home)
        staging.rename(home)
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    _prune_stale_homes(root, keep=key)
    info["cached"] = False
    info["counts"] = counts
    return info


def _prune_stale_homes(root: Path, *, keep: str) -> None:
    for child in root.iterdir():
        if child.name == keep or not child.is_dir():
            continue
        if (child / _HOME_MARKER).is_file() or child.name.startswith(".staging-"):
            shutil.rmtree(child, ignore_errors=True)


def build_mobile_environment(*, home_dir: str, native_lib_dir: str, tmp_dir: str, hermes_source_dir: str,
                             python_home: dict[str, Any] | None, base_path: str | None = None) -> dict[str, str]:
    """Compute (do not apply) the env contract for the runtime process and every child it spawns."""
    home = Path(home_dir)
    launcher = Path(native_lib_dir) / LAUNCHER_NAME
    system_path = base_path if base_path is not None else os.environ.get("PATH", "/system/bin:/system/xbin")
    path_parts = [str(home / "bin")]
    for part in system_path.split(":") + ["/system/bin", "/system/xbin", "/vendor/bin"]:
        if part and part not in path_parts:
            path_parts.append(part)
    ld_parts = [native_lib_dir] + [p for p in os.environ.get("LD_LIBRARY_PATH", "").split(":") if p and p != native_lib_dir]
    env = {
        "HERMES_HOME": str(home),
        "HOME": str(home),
        "HERMES_MOBILE_PYTHON": str(launcher),
        "HERMES_MOBILE_SHELL": MOBILE_SHELL,
        "SHELL": MOBILE_SHELL,
        "TMPDIR": str(tmp_dir),
        "PATH": ":".join(path_parts),
        "LD_LIBRARY_PATH": ":".join(ld_parts),
        "PYTHONPATH": str(hermes_source_dir),
        "HERMES_MOBILE_PYTHONPATH": str(hermes_source_dir),
        "PYTHONUNBUFFERED": "1",
    }
    if python_home:
        env["PYTHONHOME"] = str(python_home["home"])
        env["HERMES_MOBILE_PYTHONHOME"] = str(python_home["home"])
        cacert = python_home.get("cacert")
        if cacert:
            env["SSL_CERT_FILE"] = str(cacert)
    return env


def apply_mobile_environment(env: dict[str, str], *, environ: MutableMapping[str, str] | None = None,
                             managed_llama_token: str | None = None) -> dict[str, Any]:
    """Apply ``env`` to the live process, drop the V1 OPENAI_* loopback pairing, link ``python3``.

    The V1 profile exported ``OPENAI_BASE_URL``/``OPENAI_API_KEY`` pointing at the local llama
    server; with cloud providers enabled that would hand the loopback bearer to (or shadow the
    user's key for) the real OpenAI provider. Only values equal to the managed token, or a
    loopback base URL, are removed — a user's own key is left alone.
    """
    target = os.environ if environ is None else environ
    removed: list[str] = []
    if managed_llama_token and target.get("OPENAI_API_KEY") == managed_llama_token:
        target.pop("OPENAI_API_KEY", None)
        removed.append("OPENAI_API_KEY")
    base = str(target.get("OPENAI_BASE_URL") or "")
    if base.startswith("http://127.") or base.startswith("http://localhost"):
        target.pop("OPENAI_BASE_URL", None)
        removed.append("OPENAI_BASE_URL")
    for k, v in env.items():
        target[k] = v

    linked: list[str] = []
    launcher = env.get("HERMES_MOBILE_PYTHON")
    home = env.get("HERMES_HOME")
    if home:
        Path(home).mkdir(parents=True, exist_ok=True)
        (Path(home) / "workspace").mkdir(parents=True, exist_ok=True)
        if env.get("HERMES_MOBILE_PYTHONHOME"):
            # Fallback for children whose env was scrubbed: the launcher reads this file.
            (Path(home) / ".python-home").write_text(env["HERMES_MOBILE_PYTHONHOME"], encoding="utf-8")
    if launcher and home:
        bindir = Path(home) / "bin"
        bindir.mkdir(parents=True, exist_ok=True)
        for name in _PYTHON_LINK_NAMES:
            link = bindir / name
            try:
                if link.is_symlink() and os.readlink(link) == launcher:
                    linked.append(name)
                    continue
                if link.is_symlink() or link.exists():
                    link.unlink()
                os.symlink(launcher, link)
                linked.append(name)
            except OSError:
                pass
    tmp = env.get("TMPDIR")
    if tmp:
        Path(tmp).mkdir(parents=True, exist_ok=True)
    return {"removed": removed, "linked": linked, "keys": sorted(env.keys())}
