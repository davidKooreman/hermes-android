"""Reproducible Android ARM64 NDK 28.2 build & ELF/licence auditor for embedded llama.cpp JNI."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Mapping, Sequence

from tools.local_runtime import android_wheels, probe_lock

DEFAULT_NDK_VERSION = "28.2.13676358"
DEFAULT_ABI = "arm64-v8a"
DEFAULT_MIN_API = 24
DEFAULT_STL = "c++_static"
MIN_16KB_ALIGN = 0x4000
MAX_PARALLEL_JOBS = 4

ALLOWED_LLAMA_ANDROID_NEEDED: frozenset[str] = frozenset({
    "libc.so",
    "libm.so",
    "libdl.so",
    "liblog.so",
    "libandroid.so",
})

_COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_NEEDED_RE = re.compile(r"\(NEEDED\)\s+Shared library:\s+\[([^\]]+)\]")
_LOAD_ALIGN_RE = re.compile(r"^\s*LOAD\s+.*\s+(0x[0-9a-fA-F]+|\d+)\s*$")


def validate_llama_lock(data: Mapping[str, Any]) -> list[str]:
    """Validate android/local-runtime/llama.lock.json pins, hashes, 16KB config, and licences."""
    errors: list[str] = []
    if data.get("schema") != 1:
        errors.append("schema must equal 1")

    llama_cfg = data.get("llama_cpp")
    if not isinstance(llama_cfg, Mapping):
        errors.append("llama_cpp section missing")
    else:
        commit = str(llama_cfg.get("commit", ""))
        if not _COMMIT_RE.fullmatch(commit):
            errors.append(f"llama_cpp.commit must be 40-hex SHA, got {commit!r}")
        url = str(llama_cfg.get("archive_url", ""))
        if not url.startswith("https://") or (commit and commit not in url):
            errors.append(f"llama_cpp.archive_url must be HTTPS pinning commit {commit!r}")
        sha = str(llama_cfg.get("archive_sha256", ""))
        if not _SHA256_RE.fullmatch(sha):
            errors.append(f"llama_cpp.archive_sha256 must be 64-hex SHA-256, got {sha!r}")

        lic_entries: list[dict[str, str]] = [
            {"name": "llama.cpp", "license": str(llama_cfg.get("license", ""))}
        ]
        vendored = llama_cfg.get("vendored_licenses")
        if isinstance(vendored, Mapping):
            for dep_name, dep_lic in vendored.items():
                lic_entries.append({"name": str(dep_name), "license": str(dep_lic)})
        for flag in probe_lock.find_copyleft_flags(lic_entries):
            if flag["severity"] == "GPL/AGPL_BLOCK":
                errors.append(f"Disallowed copyleft dependency {flag['name']}: {flag['license']}")

    model_cfg = data.get("model")
    if not isinstance(model_cfg, Mapping):
        errors.append("model section missing")
    else:
        m_sha = str(model_cfg.get("sha256", ""))
        if not _SHA256_RE.fullmatch(m_sha):
            errors.append(f"model.sha256 must be 64-hex SHA-256, got {m_sha!r}")
        m_url = str(model_cfg.get("url", ""))
        if not m_url.startswith("https://"):
            errors.append(f"model.url must be HTTPS, got {m_url!r}")
        for flag in probe_lock.find_copyleft_flags(
            [{"name": str(model_cfg.get("name", "model")), "license": str(model_cfg.get("license", ""))}]
        ):
            if flag["severity"] == "GPL/AGPL_BLOCK":
                errors.append(f"Disallowed copyleft model license: {flag['license']}")

    build_cfg = data.get("android_build")
    if not isinstance(build_cfg, Mapping):
        errors.append("android_build section missing")
    else:
        if str(build_cfg.get("abi", "")) != DEFAULT_ABI:
            errors.append(f"android_build.abi must be {DEFAULT_ABI!r}")
        if int(build_cfg.get("page_size_bytes", 0) or 0) < 16384:
            errors.append("android_build.page_size_bytes must be >= 16384 (16 KB)")
        if str(build_cfg.get("ndk_version", "")) != DEFAULT_NDK_VERSION:
            errors.append(f"android_build.ndk_version must be {DEFAULT_NDK_VERSION!r}")

    return errors


def find_android_sdk() -> Path:
    env_sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if env_sdk and Path(env_sdk).is_dir():
        return Path(env_sdk)
    default = Path.home() / "Library/Android/sdk"
    if default.is_dir():
        return default
    raise FileNotFoundError("Android SDK directory not found")


def find_ndk_root(ndk_version: str = DEFAULT_NDK_VERSION) -> Path:
    sdk = find_android_sdk()
    cand = sdk / "ndk" / ndk_version
    if (cand / "build/cmake/android.toolchain.cmake").is_file():
        return cand
    raise FileNotFoundError(f"Android NDK {ndk_version} not found at {cand}")


def find_cmake_and_ninja() -> tuple[Path, Path]:
    sdk = find_android_sdk()
    cmake_dir = sdk / "cmake"
    if cmake_dir.is_dir():
        for ver in sorted(cmake_dir.iterdir(), reverse=True):
            c = ver / "bin/cmake"
            n = ver / "bin/ninja"
            if c.is_file() and n.is_file():
                return c, n
    cmake_sys = shutil.which("cmake")
    ninja_sys = shutil.which("ninja")
    if cmake_sys and ninja_sys:
        return Path(cmake_sys), Path(ninja_sys)
    raise FileNotFoundError("Could not find cmake + ninja in Android SDK or PATH")


def build_cmake_args(
    *,
    source_dir: Path,
    build_dir: Path,
    llama_src_dir: Path,
    ndk_root: Path,
    ninja_bin: Path,
    abi: str = DEFAULT_ABI,
    min_api: int = DEFAULT_MIN_API,
    stl: str = DEFAULT_STL,
) -> list[str]:
    """Build deterministic CMake configure arguments for Android ARM64 NEON 16KB-aligned JNI."""
    toolchain = ndk_root / "build/cmake/android.toolchain.cmake"
    linker_flags = "-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384"
    return [
        "-S", str(source_dir),
        "-B", str(build_dir),
        "-G", "Ninja",
        f"-DCMAKE_MAKE_PROGRAM={ninja_bin}",
        f"-DCMAKE_TOOLCHAIN_FILE={toolchain}",
        f"-DANDROID_ABI={abi}",
        f"-DANDROID_PLATFORM=android-{min_api}",
        f"-DANDROID_STL={stl}",
        "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON",
        "-DCMAKE_BUILD_TYPE=Release",
        f"-DARES_LLAMA_SRC_DIR={llama_src_dir}",
        "-DBUILD_SHARED_LIBS=OFF",
        "-DGGML_BACKEND_DL=OFF",
        "-DGGML_OPENMP=OFF",
        "-DGGML_NATIVE=OFF",
        "-DGGML_LLAMAFILE=OFF",
        "-DGGML_CPU_KLEIDIAI=OFF",
        "-DGGML_VULKAN=OFF",
        "-DGGML_METAL=OFF",
        "-DGGML_CUDA=OFF",
        "-DLLAMA_BUILD_COMMON=ON",
        "-DLLAMA_BUILD_TESTS=OFF",
        "-DLLAMA_BUILD_TOOLS=OFF",
        "-DLLAMA_BUILD_EXAMPLES=OFF",
        "-DLLAMA_BUILD_SERVER=OFF",
        "-DLLAMA_BUILD_APP=OFF",
        "-DLLAMA_OPENSSL=OFF",
        "-DLLAMA_SUBPROCESS=OFF",
        "-DLLAMA_LLGUIDANCE=OFF",
        f"-DCMAKE_SHARED_LINKER_FLAGS={linker_flags}",
    ]


def evaluate_elf_audit(
    header_output: str,
    ph_output: str,
    dynamic_output: str,
    *,
    allowed_needed: frozenset[str] = ALLOWED_LLAMA_ANDROID_NEEDED,
) -> dict[str, Any]:
    """Evaluate llvm-readelf outputs for ELF64 AArch64 DYN, 16KB PT_LOAD, and allowed DT_NEEDED."""
    is_elf64 = "ELF64" in header_output
    is_aarch64 = "AArch64" in header_output
    is_dyn = bool(re.search(r"Type:\s+DYN\b", header_output))

    alignments: list[int] = []
    for line in ph_output.splitlines():
        m = _LOAD_ALIGN_RE.match(line)
        if m:
            raw = m.group(1)
            alignments.append(int(raw, 16) if raw.startswith("0x") else int(raw))

    page_size_ok = bool(alignments) and all(a >= MIN_16KB_ALIGN for a in alignments)
    needed = _NEEDED_RE.findall(dynamic_output)
    unexpected_needed = [lib for lib in needed if lib not in allowed_needed]
    ok = is_elf64 and is_aarch64 and is_dyn and page_size_ok and not unexpected_needed

    return {
        "ok": ok,
        "elf64": is_elf64,
        "aarch64": is_aarch64,
        "dyn": is_dyn,
        "pt_load_alignments": [hex(a) for a in alignments],
        "page_size_16kb_ok": page_size_ok,
        "needed": needed,
        "unexpected_needed": unexpected_needed,
    }


def audit_native_library(so_path: Path, *, ndk_root: Path | None = None) -> dict[str, Any]:
    """Run llvm-readelf on a compiled .so and return a full audit + SHA-256 manifest."""
    ndk_bin = android_wheels.find_ndk_bin(ndk_root)
    readelf = ndk_bin / "llvm-readelf"
    if not readelf.is_file():
        raise FileNotFoundError(f"llvm-readelf not found at {readelf}")

    hdr = subprocess.check_output([str(readelf), "-hW", str(so_path)], text=True)
    ph = subprocess.check_output([str(readelf), "-lW", str(so_path)], text=True)
    dyn = subprocess.check_output([str(readelf), "-d", str(so_path)], text=True)

    result = evaluate_elf_audit(hdr, ph, dyn)
    result["path"] = str(so_path)
    result["bytes"] = so_path.stat().st_size
    result["sha256"] = probe_lock.sha256_file(so_path)
    return result


def build_jni_library(
    *,
    lock_path: Path,
    jni_src_dir: Path,
    llama_src_dir: Path,
    build_dir: Path,
    output_dir: Path,
    jobs: int = MAX_PARALLEL_JOBS,
    verify_archive: Path | None = None,
) -> dict[str, Any]:
    """Validate lock, cross-compile libares_llama.so with NDK 28.2 (-j capped), and audit output."""
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    errors = validate_llama_lock(lock)
    if errors:
        raise ValueError(f"Invalid llama.lock.json: {'; '.join(errors)}")

    if verify_archive is not None:
        actual_sha = probe_lock.sha256_file(verify_archive)
        expected_sha = str(lock["llama_cpp"]["archive_sha256"])
        if actual_sha != expected_sha:
            raise ValueError(
                f"llama.cpp archive sha256 mismatch: expected {expected_sha}, got {actual_sha}"
            )

    if not (llama_src_dir / "CMakeLists.txt").is_file():
        raise FileNotFoundError(f"llama.cpp CMakeLists.txt not found in {llama_src_dir}")

    ndk_version = str(lock["android_build"]["ndk_version"])
    ndk_root = find_ndk_root(ndk_version)
    cmake_bin, ninja_bin = find_cmake_and_ninja()

    capped_jobs = max(1, min(int(jobs), MAX_PARALLEL_JOBS))
    cmake_args = build_cmake_args(
        source_dir=jni_src_dir,
        build_dir=build_dir,
        llama_src_dir=llama_src_dir,
        ndk_root=ndk_root,
        ninja_bin=ninja_bin,
    )

    build_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(cmake_bin), *cmake_args], check=True)
    subprocess.run(
        [str(cmake_bin), "--build", str(build_dir), "--target", "ares_llama", "-j", str(capped_jobs)],
        check=True,
    )

    built_so = build_dir / "libares_llama.so"
    if not built_so.is_file():
        candidates = list(build_dir.rglob("libares_llama.so"))
        if not candidates:
            raise FileNotFoundError(f"libares_llama.so not found under {build_dir}")
        built_so = candidates[0]

    abi_out = output_dir / DEFAULT_ABI
    abi_out.mkdir(parents=True, exist_ok=True)
    dest_so = abi_out / "libares_llama.so"
    shutil.copy2(built_so, dest_so)

    ndk_bin = android_wheels.find_ndk_bin(ndk_root)
    llvm_strip = ndk_bin / "llvm-strip"
    if llvm_strip.is_file():
        subprocess.run([str(llvm_strip), "--strip-debug", str(dest_so)], check=True)

    audit = audit_native_library(dest_so, ndk_root=ndk_root)
    if not audit["ok"]:
        raise RuntimeError(f"libares_llama.so failed ELF audit: {json.dumps(audit)}")

    manifest = {
        "llama_commit": lock["llama_cpp"]["commit"],
        "llama_archive_sha256": lock["llama_cpp"]["archive_sha256"],
        "ndk_version": ndk_version,
        "abi": DEFAULT_ABI,
        "jobs": capped_jobs,
        "library": audit,
        "licenses": {
            "llama.cpp": lock["llama_cpp"]["license"],
            **lock["llama_cpp"]["vendored_licenses"],
        },
    }
    return manifest


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build & audit Android ARM64 llama.cpp JNI library.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_val = sub.add_parser("validate")
    p_val.add_argument("--lock", type=Path, required=True)

    p_build = sub.add_parser("build")
    p_build.add_argument("--lock", type=Path, required=True)
    p_build.add_argument("--jni-src", type=Path, required=True)
    p_build.add_argument("--llama-src", type=Path, required=True)
    p_build.add_argument("--verify-archive", type=Path)
    p_build.add_argument("--build-dir", type=Path, required=True)
    p_build.add_argument("--output-dir", type=Path, required=True)
    p_build.add_argument("--manifest-out", type=Path)
    p_build.add_argument("--jobs", type=int, default=MAX_PARALLEL_JOBS)

    p_audit = sub.add_parser("audit")
    p_audit.add_argument("--so", type=Path, required=True)

    args = parser.parse_args(argv)
    if args.cmd == "validate":
        data = json.loads(args.lock.read_text(encoding="utf-8"))
        errs = validate_llama_lock(data)
        if errs:
            for e in errs:
                print(f"ERROR: {e}", file=sys.stderr)
            return 1
        print("OK: llama.lock.json validated")
        return 0

    if args.cmd == "build":
        manifest = build_jni_library(
            lock_path=args.lock,
            jni_src_dir=args.jni_src,
            llama_src_dir=args.llama_src,
            build_dir=args.build_dir,
            output_dir=args.output_dir,
            jobs=args.jobs,
            verify_archive=args.verify_archive,
        )
        if args.manifest_out:
            args.manifest_out.parent.mkdir(parents=True, exist_ok=True)
            args.manifest_out.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(json.dumps(manifest, indent=2))
        return 0

    if args.cmd == "audit":
        report = audit_native_library(args.so)
        print(json.dumps(report, indent=2))
        return 0 if report["ok"] else 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
