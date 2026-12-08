"""Reproducible iOS ARM64 CPython 3.14 wheel builder and Mach-O/tag/RECORD auditor.

Builds the 4 native wheels missing from PyPI / BeeWare for iOS (both
``ios_13_0_arm64_iphonesimulator`` and ``ios_13_0_arm64_iphoneos``):
  - pydantic-core==2.50.1 (Rust / PyO3 / maturin)
  - jiter==0.17.0         (Rust / PyO3 / maturin)
  - rpds-py==2026.9.1     (Rust / PyO3 / maturin)
  - psutil==8.0.0         (pinned commit + public-SDK iOS backend _psutil_ios)

Uses the isolated Rust 1.99.1 toolchain (with aarch64-apple-ios-sim and
aarch64-apple-ios stdlibs), BeeWare Python-Apple-support Python.xcframework
(3.14.10-b14), and maturin in the cache directory.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import zipfile
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
PSUTIL_IOS_DIR = SCRIPT_DIR / "psutil_ios"

DEFAULT_CACHE = Path("/Volumes/Storage/Hermes/workspace/ares-ios-local-cache")
DEFAULT_MIN_IOS = "13.0"
DEFAULT_PYTHON = "3.14"

SOURCES: dict[str, dict[str, str]] = {
    "pydantic-core": {
        "name": "pydantic_core",
        "version": "2.50.1",
        "filename": "pydantic_core-2.50.1.tar.gz",
        "url": "https://files.pythonhosted.org/packages/a6/24/af4ec4be49fbc810f35b0bdcacc3d433b56bbfa469fd3bfd4ae116cd9bf1/pydantic_core-2.50.1.tar.gz",
        "sha256": "e50d7b94baac6c7d09927fa5ca5800a0c7ee5015c7fcff65beb3a1931b5a6e09",
        "license": "MIT",
    },
    "jiter": {
        "name": "jiter",
        "version": "0.17.0",
        "filename": "jiter-0.17.0.tar.gz",
        "url": "https://files.pythonhosted.org/packages/9c/1f/8176d92e001f86505424b41664032ae26a882bc9ca41a32c803f373f9195/jiter-0.17.0.tar.gz",
        "sha256": "03e432f226a453851079fb84cd17c6da9991eab723e28d716f14ae3d906e0c12",
        "license": "MIT",
    },
    "rpds-py": {
        "name": "rpds_py",
        "version": "2026.9.1",
        "filename": "rpds_py-2026.9.1.tar.gz",
        "url": "https://files.pythonhosted.org/packages/42/68/3bd46b8a5e01d3c2ebdf9c5e9497912e3fe0cde02bac21a7130ca866e403/rpds_py-2026.9.1.tar.gz",
        "sha256": "4793ef7f78268b124b73fa933440f01d258bbae01de9fa53e9080c9ab0425a12",
        "license": "MIT",
    },
    "psutil": {
        "name": "psutil",
        "version": "8.0.0",
        "commit": "380bd2b59c67b0e1b04bbf3a90b11744f4f96644",
        "filename": "psutil-380bd2b59c67b0e1b04bbf3a90b11744f4f96644.tar.gz",
        "url": "https://codeload.github.com/giampaolo/psutil/tar.gz/380bd2b59c67b0e1b04bbf3a90b11744f4f96644",
        "sha256": "81edb4d4fc8eed2fbaedaf776061104edf9c902722c59628b0149c0712c1ddc8",
        "license": "BSD-3-Clause",
    },
}

TARGETS: dict[str, dict[str, str]] = {
    "iphonesimulator": {
        "rust_triple": "aarch64-apple-ios-sim",
        "rust_env_triple": "AARCH64_APPLE_IOS_SIM",
        "cc_env_triple": "aarch64_apple_ios_sim",
        "xcfw_slice": "ios-arm64_x86_64-simulator",
        "clang_name": "arm64-apple-ios-simulator-clang",
        "clangxx_name": "arm64-apple-ios-simulator-clang++",
        "ar_name": "arm64-apple-ios-simulator-ar",
        "min_flag": f"-mios-simulator-version-min={DEFAULT_MIN_IOS}",
        "so_suffix": ".cpython-314-iphonesimulator.so",
        "plat_tag": "ios_13_0_arm64_iphonesimulator",
        "vtool_platform": "IOSSIMULATOR",
    },
    "iphoneos": {
        "rust_triple": "aarch64-apple-ios",
        "rust_env_triple": "AARCH64_APPLE_IOS",
        "cc_env_triple": "aarch64_apple_ios",
        "xcfw_slice": "ios-arm64",
        "clang_name": "arm64-apple-ios-clang",
        "clangxx_name": "arm64-apple-ios-clang++",
        "ar_name": "arm64-apple-ios-ar",
        "min_flag": f"-mios-version-min={DEFAULT_MIN_IOS}",
        "so_suffix": ".cpython-314-iphoneos.so",
        "plat_tag": "ios_13_0_arm64_iphoneos",
        "vtool_platform": "IOS",
    },
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _record_digest(data: bytes) -> str:
    digest = hashlib.sha256(data).digest()
    return "sha256=" + base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")


def _safe_extract_tar(archive: Path, dest: Path) -> Path:
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, "r:*") as tf:
        tf.extractall(dest, filter="data")
    children = [p for p in dest.iterdir() if p.is_dir()]
    if len(children) != 1:
        raise ValueError(f"Expected 1 top-level dir in {archive}, got {children}")
    return children[0]


def _rewrite_wheel(
    raw_whl: Path,
    out_dir: Path,
    *,
    pkg_name: str,
    version: str,
    plat_tag: str,
    so_suffix: str,
) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / f"{pkg_name}-{version}-cp314-cp314-{plat_tag}.whl"
    entries: list[tuple[str, bytes]] = []
    dist_info = ""
    with zipfile.ZipFile(raw_whl, "r") as zf:
        for name in zf.namelist():
            if name.endswith("/"):
                continue
            if not dist_info and ".dist-info/" in name:
                dist_info = name.split("/", 1)[0]
            if name.endswith("/RECORD"):
                continue
            data = zf.read(name)
            if name.endswith("/WHEEL"):
                lines = [ln for ln in data.decode("utf-8").splitlines() if not ln.startswith("Tag:")]
                lines.append(f"Tag: cp314-cp314-{plat_tag}")
                data = ("\n".join(lines) + "\n").encode("utf-8")
            new_name = name
            if name.endswith(".so") and not name.endswith(so_suffix):
                new_name = re.sub(r"\.cpython-314-[^/]+\.so$", so_suffix, name)
                if new_name == name:
                    new_name = re.sub(r"\.so$", so_suffix, name)
            entries.append((new_name, data))

    if not dist_info:
        raise RuntimeError(f"No .dist-info directory found in {raw_whl}")

    record_name = f"{dist_info}/RECORD"
    record_rows: list[str] = []
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as out_zf:
        for name, data in sorted(entries, key=lambda x: x[0]):
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = (0o755 if name.endswith(".so") else 0o644) << 16
            out_zf.writestr(zi, data)
            record_rows.append(f"{name},{_record_digest(data)},{len(data)}")
        record_rows.append(f"{record_name},,")
        rec_zi = zipfile.ZipInfo(record_name, date_time=(2026, 1, 1, 0, 0, 0))
        rec_zi.compress_type = zipfile.ZIP_DEFLATED
        rec_zi.external_attr = 0o644 << 16
        out_zf.writestr(rec_zi, ("\n".join(record_rows) + "\n").encode("utf-8"))
    return dest


def audit_ios_wheel(whl: Path, *, expected_platform: str) -> dict[str, Any]:
    """Verify Mach-O arch (arm64), platform (IOSSIMULATOR/IOS), and Python.framework linkage."""
    tmp = whl.parent / f".audit-{whl.stem}"
    if tmp.exists():
        shutil.rmtree(tmp)
    tmp.mkdir(parents=True)
    audited_sos: list[dict[str, Any]] = []
    try:
        with zipfile.ZipFile(whl, "r") as zf:
            for member in zf.namelist():
                if not member.endswith(".so"):
                    continue
                out = tmp / Path(member).name
                out.write_bytes(zf.read(member))
                otool = subprocess.check_output(["otool", "-L", str(out)], text=True)
                vtool = subprocess.check_output(["xcrun", "vtool", "-show", str(out)], text=True)
                file_out = subprocess.check_output(["file", str(out)], text=True).strip()
                if "arm64" not in file_out:
                    raise RuntimeError(f"{member} is not arm64: {file_out}")
                if f"platform {expected_platform}" not in vtool:
                    raise RuntimeError(f"{member} platform mismatch (want {expected_platform}):\n{vtool}")
                if "@rpath/Python.framework/Python" not in otool:
                    raise RuntimeError(f"{member} missing @rpath/Python.framework/Python linkage:\n{otool}")
                audited_sos.append({"member": member, "file": file_out})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if not audited_sos:
        raise RuntimeError(f"No .so extensions found in {whl}")
    return {
        "filename": whl.name,
        "bytes": whl.stat().st_size,
        "sha256": sha256_file(whl),
        "extensions": audited_sos,
    }


def build_maturin_ios_wheel(pkg_key: str, target_name: str, *, cache_dir: Path) -> Path:
    spec = SOURCES[pkg_key]
    tgt = TARGETS[target_name]
    src_archive = cache_dir / "sources" / spec["filename"]
    if not src_archive.is_file():
        raise FileNotFoundError(f"Missing cached source archive: {src_archive}")
    if sha256_file(src_archive) != spec["sha256"]:
        raise ValueError(f"SHA-256 mismatch on {src_archive}")

    work_dir = cache_dir / "wheels-build" / f"ios-{pkg_key}-{target_name}"
    src_dir = _safe_extract_tar(src_archive, work_dir / "src")
    raw_out = work_dir / "raw-wheels"
    if raw_out.exists():
        shutil.rmtree(raw_out)
    raw_out.mkdir(parents=True)

    python_xcfw = cache_dir / "python" / "ios-b14" / "Python.xcframework"
    slice_dir = python_xcfw / tgt["xcfw_slice"]
    clang = slice_dir / "bin" / tgt["clang_name"]
    clangxx = slice_dir / "bin" / tgt["clangxx_name"]
    ar = slice_dir / "bin" / tgt["ar_name"]

    pyo3_cfg = work_dir / f"pyo3-ios-{target_name}.cfg"
    pyo3_cfg.write_text(
        "\n".join([
            "implementation=CPython",
            f"version={DEFAULT_PYTHON}",
            "shared=true",
            "abi3=false",
            "lib_name=",
            "lib_dir=",
            "executable=",
            "pointer_width=64",
            "build_flags=",
            f"ext_suffix={tgt['so_suffix']}",
            "suppress_build_script_link_lines=true",
            "",
        ]),
        encoding="utf-8",
    )

    rust_toolchain = cache_dir / "rust" / "toolchain-1.99.1"
    rust_bin = rust_toolchain / "bin"
    maturin_bin = cache_dir / "wheels-build" / "maturin-venv" / "bin" / "maturin"

    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    env.pop("RUSTFLAGS", None)
    env["PATH"] = f"{rust_bin}:{slice_dir / 'bin'}:{env.get('PATH', '')}"
    env["RUSTC"] = str(rust_bin / "rustc")
    env["CARGO"] = str(rust_bin / "cargo")
    env["DYLD_FALLBACK_LIBRARY_PATH"] = str(rust_toolchain / "lib")
    env["CARGO_HOME"] = str(cache_dir / "wheels-build" / "cargo")
    env["CARGO_TARGET_DIR"] = str(work_dir / "target")
    env["IPHONEOS_DEPLOYMENT_TARGET"] = DEFAULT_MIN_IOS
    env["IOS_SDK_VERSION"] = ""
    env["PYO3_CONFIG_FILE"] = str(pyo3_cfg)
    env["PYO3_CROSS_PYTHON_VERSION"] = DEFAULT_PYTHON
    env["PYO3_CROSS_LIB_DIR"] = str(slice_dir)
    env[f"CARGO_TARGET_{tgt['rust_env_triple']}_LINKER"] = str(clang)
    env[f"CARGO_TARGET_{tgt['rust_env_triple']}_AR"] = str(ar)
    env[f"CC_{tgt['cc_env_triple']}"] = str(clang)
    env[f"CXX_{tgt['cc_env_triple']}"] = str(clangxx)
    env[f"AR_{tgt['cc_env_triple']}"] = str(ar)
    env[f"CARGO_TARGET_{tgt['rust_env_triple']}_RUSTFLAGS"] = " ".join([
        "-C", f"link-arg=-F{slice_dir}",
        "-C", "link-arg=-framework",
        "-C", "link-arg=Python",
        "-C", f"link-arg={tgt['min_flag']}",
    ])

    cmd = [
        str(maturin_bin),
        "build",
        "--release",
        "--locked",
        "--target", tgt["rust_triple"],
        "--compatibility", "off",
        "--out", str(raw_out),
    ]
    print(f"==> Building {pkg_key} for {target_name} ({tgt['rust_triple']})...")
    subprocess.run(cmd, cwd=src_dir, env=env, check=True)

    built = sorted(raw_out.glob("*.whl"))
    if len(built) != 1:
        raise RuntimeError(f"Expected 1 wheel from maturin for {pkg_key}, got {built}")
    return _rewrite_wheel(
        built[0],
        cache_dir / "wheels" / target_name,
        pkg_name=spec["name"],
        version=spec["version"],
        plat_tag=tgt["plat_tag"],
        so_suffix=tgt["so_suffix"],
    )


def build_psutil_ios_wheel(target_name: str, *, cache_dir: Path) -> Path:
    spec = SOURCES["psutil"]
    tgt = TARGETS[target_name]
    src_archive = cache_dir / "sources" / spec["filename"]
    if not src_archive.is_file():
        raise FileNotFoundError(f"Missing cached psutil archive: {src_archive}")
    if sha256_file(src_archive) != spec["sha256"]:
        raise ValueError(f"SHA-256 mismatch on {src_archive}")

    work_dir = cache_dir / "wheels-build" / f"ios-psutil-{target_name}"
    src_dir = _safe_extract_tar(src_archive, work_dir / "src")

    python_xcfw = cache_dir / "python" / "ios-b14" / "Python.xcframework"
    slice_dir = python_xcfw / tgt["xcfw_slice"]
    clang = slice_dir / "bin" / tgt["clang_name"]

    so_name = f"_psutil{tgt['so_suffix']}"
    so_out = work_dir / so_name
    env = os.environ.copy()
    env["IPHONEOS_DEPLOYMENT_TARGET"] = DEFAULT_MIN_IOS
    env["IOS_SDK_VERSION"] = ""

    print(f"==> Building psutil (_psutil_ios) for {target_name}...")
    subprocess.run(
        [
            str(clang),
            "-O2",
            "-fPIC",
            "-dynamiclib",
            f"-F{slice_dir}",
            "-framework", "Python",
            tgt["min_flag"],
            "-o", str(so_out),
            str(PSUTIL_IOS_DIR / "_psutil_ios.c"),
        ],
        env=env,
        check=True,
    )

    # Patch psutil/_common.py and psutil/__init__.py to recognize sys.platform == "ios"
    pkg_dir = src_dir / "psutil"
    common_py = (pkg_dir / "_common.py").read_text(encoding="utf-8")
    if "IOS = sys.platform == \"ios\"" not in common_py:
        common_py = common_py.replace(
            'MACOS = sys.platform.startswith("darwin")',
            'MACOS = sys.platform.startswith("darwin")\nIOS = sys.platform == "ios"',
            1,
        )
        (pkg_dir / "_common.py").write_text(common_py, encoding="utf-8")

    init_py = (pkg_dir / "__init__.py").read_text(encoding="utf-8")
    if "elif _common.IOS:" not in init_py:
        init_py = init_py.replace(
            "elif MACOS:\n    from . import _psosx as _psplatform",
            "elif MACOS:\n    from . import _psosx as _psplatform\nelif _common.IOS:\n    from . import _psios as _psplatform",
            1,
        )
        (pkg_dir / "__init__.py").write_text(init_py, encoding="utf-8")

    shutil.copy2(PSUTIL_IOS_DIR / "_psios.py", pkg_dir / "_psios.py")

    # Assemble clean PEP 730 wheel
    out_dir = cache_dir / "wheels" / target_name
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / f"psutil-{spec['version']}-cp314-cp314-{tgt['plat_tag']}.whl"
    dist_info = f"psutil-{spec['version']}.dist-info"

    entries: list[tuple[str, bytes]] = []
    for py_file in sorted(pkg_dir.glob("*.py")):
        entries.append((f"psutil/{py_file.name}", py_file.read_bytes()))
    entries.append((f"psutil/{so_name}", so_out.read_bytes()))

    metadata = "\n".join([
        "Metadata-Version: 2.1",
        "Name: psutil",
        f"Version: {spec['version']}",
        "Summary: Cross-platform lib for process and system monitoring in Python (with Ares iOS backend).",
        "License: BSD-3-Clause",
        "",
    ]).encode("utf-8")
    wheel_meta = "\n".join([
        "Wheel-Version: 1.0",
        "Generator: ares-ios-wheel-builder",
        "Root-Is-Purelib: false",
        f"Tag: cp314-cp314-{tgt['plat_tag']}",
        "",
    ]).encode("utf-8")
    entries.append((f"{dist_info}/METADATA", metadata))
    entries.append((f"{dist_info}/WHEEL", wheel_meta))
    entries.append((f"{dist_info}/top_level.txt", b"psutil\n"))
    license_file = src_dir / "LICENSE"
    if license_file.is_file():
        entries.append((f"{dist_info}/LICENSE", license_file.read_bytes()))

    record_name = f"{dist_info}/RECORD"
    record_rows: list[str] = []
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as out_zf:
        for name, data in sorted(entries, key=lambda x: x[0]):
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = (0o755 if name.endswith(".so") else 0o644) << 16
            out_zf.writestr(zi, data)
            record_rows.append(f"{name},{_record_digest(data)},{len(data)}")
        record_rows.append(f"{record_name},,")
        rec_zi = zipfile.ZipInfo(record_name, date_time=(2026, 1, 1, 0, 0, 0))
        rec_zi.compress_type = zipfile.ZIP_DEFLATED
        rec_zi.external_attr = 0o644 << 16
        out_zf.writestr(rec_zi, ("\n".join(record_rows) + "\n").encode("utf-8"))
    return dest


def main() -> int:
    parser = argparse.ArgumentParser(description="Build missing iOS cp314 wheels for Local Hermes")
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE)
    parser.add_argument("--targets", nargs="+", choices=list(TARGETS.keys()), default=list(TARGETS.keys()))
    parser.add_argument("--packages", nargs="+", choices=list(SOURCES.keys()), default=list(SOURCES.keys()))
    args = parser.parse_args()

    ev_dir = args.cache_dir / "evidence" / "wheels"
    ev_dir.mkdir(parents=True, exist_ok=True)
    out_json = ev_dir / "ios-custom-wheels-report.json"

    existing: dict[str, list[dict[str, Any]]] = {}
    if out_json.is_file():
        try:
            existing = json.loads(out_json.read_text(encoding="utf-8"))
        except Exception:
            existing = {}

    report: dict[str, list[dict[str, Any]]] = {k: list(v) for k, v in existing.items()}
    for target in args.targets:
        by_pkg = {e["package"]: e for e in report.get(target, []) if isinstance(e, dict) and "package" in e}
        for pkg in args.packages:
            if pkg == "psutil":
                whl = build_psutil_ios_wheel(target, cache_dir=args.cache_dir)
            else:
                whl = build_maturin_ios_wheel(pkg, target, cache_dir=args.cache_dir)
            audit = audit_ios_wheel(whl, expected_platform=TARGETS[target]["vtool_platform"])
            audit["package"] = pkg
            audit["version"] = SOURCES[pkg]["version"]
            audit["license"] = SOURCES[pkg]["license"]
            audit["source_url"] = SOURCES[pkg]["url"]
            audit["source_sha256"] = SOURCES[pkg]["sha256"]
            by_pkg[pkg] = audit
            print(f"    OK {audit['filename']} ({audit['bytes']} B, sha256={audit['sha256'][:12]}...)")
        report[target] = [by_pkg[p] for p in sorted(by_pkg.keys())]

    out_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"==> Wrote {out_json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
