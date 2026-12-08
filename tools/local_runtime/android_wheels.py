"""Reproducible Android ARM64 CPython 3.14 wheel builder and ELF/tag/RECORD auditor.

Builds pinned native Android wheels (`android_24_arm64_v8a`, CPython 3.14, 16 KB page
aligned, explicitly linked against the appropriate Chaquopy CPython shared library) from official verified
source archives without mutating host toolchains or system temporary directories.
"""

from __future__ import annotations

import argparse
import base64
import csv
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Mapping, Sequence

from tools.local_runtime import probe_lock

DEFAULT_MIN_API = 24
DEFAULT_ABI = "arm64_v8a"
DEFAULT_TARGET_TRIPLE = "aarch64-linux-android"
DEFAULT_PYTHON = "3.14"
MIN_16KB_ALIGN = 0x4000

ALLOWED_ANDROID_NEEDED: frozenset[str] = frozenset({
    "libpython3.14.so",
    "libpython3.so",
    "libc.so",
    "libm.so",
    "libdl.so",
    "liblog.so",
    "libandroid.so",
    "libz.so",
})

# Verified official upstream source tarballs and toolchain inputs.
WHEEL_SOURCES: dict[str, dict[str, Any]] = {
    "pydantic-core": {
        "name": "pydantic_core",
        "version": "2.50.1",
        "filename": "pydantic_core-2.50.1.tar.gz",
        "url": "https://files.pythonhosted.org/packages/a6/24/af4ec4be49fbc810f35b0bdcacc3d433b56bbfa469fd3bfd4ae116cd9bf1/pydantic_core-2.50.1.tar.gz",
        "sha256": "e50d7b94baac6c7d09927fa5ca5800a0c7ee5015c7fcff65beb3a1931b5a6e09",
        "license": "MIT",
        "kind": "maturin",
    },
    "jiter": {
        "name": "jiter",
        "version": "0.17.0",
        "filename": "jiter-0.17.0.tar.gz",
        "url": "https://files.pythonhosted.org/packages/9c/1f/8176d92e001f86505424b41664032ae26a882bc9ca41a32c803f373f9195/jiter-0.17.0.tar.gz",
        "sha256": "03e432f226a453851079fb84cd17c6da9991eab723e28d716f14ae3d906e0c12",
        "license": "MIT",
        "kind": "maturin",
    },
    "psutil": {
        "name": "psutil",
        "version": "8.0.0",
        "commit": "380bd2b59c67b0e1b04bbf3a90b11744f4f96644",
        "filename": "psutil-380bd2b59c67b0e1b04bbf3a90b11744f4f96644.tar.gz",
        "url": "https://codeload.github.com/giampaolo/psutil/tar.gz/380bd2b59c67b0e1b04bbf3a90b11744f4f96644",
        "sha256": "81edb4d4fc8eed2fbaedaf776061104edf9c902722c59628b0149c0712c1ddc8",
        "license": "BSD-3-Clause",
        "kind": "psutil-c",
    },
    "cffi": {
        "name": "cffi",
        "version": "2.1.1",
        "filename": "cffi-2.1.1.tar.gz",
        "url": "https://files.pythonhosted.org/packages/9e/ef/008a1939e372c06329a3fce4279c02f328488f3526744906eeec3da7ad5f/cffi-2.1.1.tar.gz",
        "sha256": "dd31f52ea1086513bb9df30f8fcee9b8918323ae067a3d5b78bc826a000712be",
        "license": "MIT-0",
        "kind": "cffi-c",
    },
    "cryptography": {
        "name": "cryptography",
        "version": "50.0.2",
        "filename": "cryptography-50.0.2.tar.gz",
        "url": "https://files.pythonhosted.org/packages/9d/af/182eb91b0df3fe75c4d9f26fe70684569566745f6ba7e5c9c73a862c5252/cryptography-50.0.2.tar.gz",
        "sha256": "7b46165bb56eb4704e2eaaf86f3c940d19154535d9b0ca7d6d590b04060e00d5",
        "license": "Apache-2.0 OR BSD-3-Clause",
        "kind": "maturin",
        "abi3": True,
        "static_openssl": True,
    },
    "rpds-py": {
        "name": "rpds_py",
        "version": "2026.9.1",
        "filename": "rpds_py-2026.9.1.tar.gz",
        "url": "https://files.pythonhosted.org/packages/42/68/3bd46b8a5e01d3c2ebdf9c5e9497912e3fe0cde02bac21a7130ca866e403/rpds_py-2026.9.1.tar.gz",
        "sha256": "4793ef7f78268b124b73fa933440f01d258bbae01de9fa53e9080c9ab0425a12",
        "license": "MIT",
        "kind": "maturin",
    },
}

TOOLCHAIN_SOURCES: dict[str, dict[str, str]] = {
    "chaquopy-target-3.14.8-0-arm64-v8a": {
        "filename": "target-3.14.8-0-arm64-v8a.zip",
        "url": "https://repo1.maven.org/maven2/com/chaquo/python/target/3.14.8-0/target-3.14.8-0-arm64-v8a.zip",
        "sha256": "13e1b17b2bd52983e13bf830a47317109f51a00ed23ecd91e8bc7d007c3f9033",
        "license": "PSF-2.0",
    },
    "rust-1.99.1-aarch64-apple-darwin": {
        "filename": "rust-1.99.1-aarch64-apple-darwin.tar.xz",
        "url": "https://static.rust-lang.org/dist/rust-1.99.1-aarch64-apple-darwin.tar.xz",
        "sha256": "30976378b6aaefd1861ba475905c6ba22a44c981418ce52285006af26337f98c",
        "license": "MIT OR Apache-2.0",
    },
    "rust-std-1.99.1-aarch64-linux-android": {
        "filename": "rust-std-1.99.1-aarch64-linux-android.tar.xz",
        "url": "https://static.rust-lang.org/dist/rust-std-1.99.1-aarch64-linux-android.tar.xz",
        "sha256": "7463b06bb5f734c02d3bac967538b4de4da910fb90668398bc21b10b5620e35d",
        "license": "MIT OR Apache-2.0",
    },
    "openssl-3.5.9": {
        "filename": "openssl-3.5.9.tar.gz",
        "url": "https://github.com/openssl/openssl/releases/download/openssl-3.5.9/openssl-3.5.9.tar.gz",
        "sha256": "603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a",
        "license": "Apache-2.0",
    },
    "libffi-3.5.2": {
        "filename": "libffi-3.5.2.tar.gz",
        "url": "https://github.com/libffi/libffi/releases/download/v3.5.2/libffi-3.5.2.tar.gz",
        "sha256": "f3a3082a23b37c293a4fcd1053147b371f2ff91fa7ea1b2a52e335676bac82dc",
        "license": "MIT",
    },
}


def find_ndk_bin(ndk_root: Path | None = None) -> Path:
    """Locate the Android NDK LLVM prebuilt bin directory on macOS/Linux."""
    candidates: list[Path] = []
    if ndk_root is not None:
        candidates.append(ndk_root)
    env_ndk = os.environ.get("ANDROID_NDK_HOME") or os.environ.get("ANDROID_NDK_ROOT")
    if env_ndk:
        candidates.append(Path(env_ndk))
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or (Path.home() / "Library/Android/sdk"))
    candidates.append(sdk / "ndk/28.2.13676358")
    if (sdk / "ndk").is_dir():
        for entry in sorted((sdk / "ndk").iterdir(), reverse=True):
            if entry.is_dir():
                candidates.append(entry)

    for cand in candidates:
        for host_tag in ("darwin-x86_64", "darwin-arm64", "linux-x86_64"):
            bin_dir = cand / "toolchains/llvm/prebuilt" / host_tag / "bin"
            if (bin_dir / f"aarch64-linux-android{DEFAULT_MIN_API}-clang").is_file():
                return bin_dir
    raise FileNotFoundError("Could not find Android NDK LLVM bin directory with aarch64-linux-android24-clang")


def render_pyo3_config(*, python_version: str, lib_dir: Path, abi3: bool = False) -> str:
    """Render a deterministic PYO3_CONFIG_FILE targeting Chaquopy Android CPython."""
    lib_name = "python3" if abi3 else f"python{python_version}"
    lines = [
        "implementation=CPython",
        f"version={python_version}",
        "shared=true",
        f"abi3={'true' if abi3 else 'false'}",
        f"lib_name={lib_name}",
        f"lib_dir={lib_dir}",
        "executable=",
        "pointer_width=64",
        "build_flags=",
        "suppress_build_script_link_lines=false",
    ]
    return "\n".join(lines) + "\n"


def parse_readelf_sections(header_text: str, phdr_text: str, dynamic_text: str) -> dict[str, Any]:
    """Parse llvm-readelf -hW, -lW, -dW outputs into structured ELF metadata."""
    elf_class = ""
    elf_type = ""
    machine = ""
    for line in header_text.splitlines():
        s = line.strip()
        if s.startswith("Class:"):
            elf_class = s.split(":", 1)[1].strip()
        elif s.startswith("Type:"):
            elf_type = s.split(":", 1)[1].strip().split()[0]
        elif s.startswith("Machine:"):
            machine = s.split(":", 1)[1].strip()

    load_aligns: list[int] = []
    for line in phdr_text.splitlines():
        s = line.strip()
        if s.startswith("LOAD"):
            parts = s.split()
            if parts:
                align_tok = parts[-1]
                try:
                    load_aligns.append(int(align_tok, 16) if align_tok.startswith("0x") else int(align_tok))
                except ValueError:
                    pass

    needed: list[str] = []
    for m in re.finditer(r"\(NEEDED\)\s+Shared library:\s+\[([^\]]+)\]", dynamic_text):
        needed.append(m.group(1))

    return {
        "elf_class": elf_class,
        "elf_type": elf_type,
        "machine": machine,
        "load_aligns": load_aligns,
        "needed": needed,
    }


def validate_android_elf_info(
    info: Mapping[str, Any],
    *,
    require_abi3: bool,
    target_python: str = DEFAULT_PYTHON,
) -> list[str]:
    """Validate parsed ELF metadata for Android ARM64 API 24+ 16 KB CPython compliance."""
    errors: list[str] = []
    if info.get("elf_class") != "ELF64":
        errors.append(f"Expected ELF64, got {info.get('elf_class')!r}")
    if "aarch64" not in str(info.get("machine", "")).lower():
        errors.append(f"Expected AArch64 machine, got {info.get('machine')!r}")
    if info.get("elf_type") != "DYN":
        errors.append(f"Expected DYN shared object, got {info.get('elf_type')!r}")

    aligns = list(info.get("load_aligns") or [])
    if not aligns:
        errors.append("No PT_LOAD segments found")
    else:
        bad = [hex(a) for a in aligns if a < MIN_16KB_ALIGN]
        if bad:
            errors.append(f"PT_LOAD segments fail 16 KB (0x4000) alignment: {', '.join(bad)}")

    needed = list(info.get("needed") or [])
    expected_pylib = "libpython3.so" if require_abi3 else f"libpython{target_python}.so"
    if expected_pylib not in needed:
        errors.append(f"Missing required DT_NEEDED {expected_pylib} (found: {needed})")

    disallowed = [lib for lib in needed if lib not in ALLOWED_ANDROID_NEEDED]
    if disallowed:
        errors.append(f"Disallowed DT_NEEDED libraries for Android Bionic: {', '.join(disallowed)}")

    return errors


def inspect_so_with_readelf(so_path: Path, readelf_path: Path) -> dict[str, Any]:
    """Run llvm-readelf on a single .so file and return parsed ELF info."""
    hdr = subprocess.check_output([str(readelf_path), "-hW", str(so_path)], text=True)
    phdr = subprocess.check_output([str(readelf_path), "-lW", str(so_path)], text=True)
    dyn = subprocess.check_output([str(readelf_path), "-dW", str(so_path)], text=True)
    return parse_readelf_sections(hdr, phdr, dyn)


def _record_digest(data: bytes) -> str:
    return "sha256=" + base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")


def audit_android_wheel(
    wheel_path: Path,
    *,
    readelf_path: Path | None,
    target_python: str = DEFAULT_PYTHON,
    min_api: int = DEFAULT_MIN_API,
    abi: str = DEFAULT_ABI,
    require_native_so: bool = True,
    scratch_dir: Path | None = None,
) -> dict[str, Any]:
    """Audit wheel PEP 738 tag, WHEEL metadata, RECORD digests, licenses, and .so ELF alignment/linkage."""
    errors: list[str] = []
    wheel_name = wheel_path.name
    wheel_sha256 = probe_lock.sha256_file(wheel_path)
    wheel_bytes = wheel_path.stat().st_size

    if not probe_lock.is_wheel_compatible_with_android(
        wheel_name, target_python=target_python, min_api=min_api, abi=abi
    ):
        errors.append(f"Wheel filename tag incompatible with Android {min_api}/{abi}/cp{target_python}: {wheel_name}")

    stem_parts = wheel_name[:-4].split("-")
    expected_tag = "-".join(stem_parts[-3:]) if len(stem_parts) >= 5 else ""
    is_abi3 = len(stem_parts) >= 5 and "abi3" in stem_parts[-2].split(".")

    so_audits: list[dict[str, Any]] = []
    metadata_license = ""
    wheel_tags: list[str] = []

    with zipfile.ZipFile(wheel_path, "r") as zf:
        names = zf.namelist()
        dist_infos = sorted({n.split("/", 1)[0] for n in names if ".dist-info/" in n})
        if len(dist_infos) != 1:
            errors.append(f"Expected exactly 1 .dist-info directory, found {dist_infos}")
            dist_info = dist_infos[0] if dist_infos else ""
        else:
            dist_info = dist_infos[0]

        wheel_meta_name = f"{dist_info}/WHEEL"
        if wheel_meta_name in names:
            for line in zf.read(wheel_meta_name).decode("utf-8").splitlines():
                if line.startswith("Tag:"):
                    wheel_tags.append(line.split(":", 1)[1].strip())
            if expected_tag and expected_tag not in wheel_tags:
                errors.append(f"WHEEL Tag {wheel_tags} does not match filename tag {expected_tag!r}")
        else:
            errors.append("Missing dist-info/WHEEL metadata file")

        meta_name = f"{dist_info}/METADATA"
        if meta_name in names:
            lic_parts: list[str] = []
            for line in zf.read(meta_name).decode("utf-8", errors="replace").splitlines():
                if line == "":
                    break
                if line.startswith(("License:", "License-Expression:")):
                    lic_parts.append(line.split(":", 1)[1].strip())
            metadata_license = " ; ".join(p for p in lic_parts if p)
            flags = probe_lock.find_copyleft_flags([{"name": wheel_name, "license": metadata_license}])
            for fl in flags:
                if fl["severity"] == "GPL/AGPL_BLOCK":
                    errors.append(f"GPL/AGPL license flagged: {fl['license']}")
        else:
            errors.append("Missing dist-info/METADATA file")

        record_name = f"{dist_info}/RECORD"
        if record_name in names:
            recorded: dict[str, tuple[str, str]] = {}
            rec_text = zf.read(record_name).decode("utf-8")
            for row in csv.reader(io.StringIO(rec_text)):
                if not row:
                    continue
                path_entry = row[0]
                digest_entry = row[1] if len(row) > 1 else ""
                size_entry = row[2] if len(row) > 2 else ""
                recorded[path_entry] = (digest_entry, size_entry)

            for member in names:
                if member.endswith("/"):
                    continue
                if member not in recorded:
                    errors.append(f"RECORD missing entry for {member}")
                    continue
                if member == record_name:
                    continue
                rec_digest, rec_size = recorded[member]
                raw = zf.read(member)
                actual_digest = _record_digest(raw)
                if rec_digest != actual_digest:
                    errors.append(f"RECORD digest mismatch for {member}: expected {rec_digest}, got {actual_digest}")
                if rec_size and str(len(raw)) != rec_size:
                    errors.append(f"RECORD size mismatch for {member}: expected {rec_size}, got {len(raw)}")
        else:
            errors.append("Missing dist-info/RECORD file")

        so_members = [n for n in names if n.endswith(".so")]
        if require_native_so and not so_members:
            errors.append("No native .so extensions found inside wheel")

        if so_members:
            if readelf_path is None:
                errors.append("readelf_path is required to audit native .so files")
            else:
                tmp_base = str(scratch_dir) if scratch_dir else None
                if scratch_dir:
                    scratch_dir.mkdir(parents=True, exist_ok=True)
                with tempfile.TemporaryDirectory(dir=tmp_base) as tmpdir:
                    for member in so_members:
                        out_so = Path(tmpdir) / Path(member).name
                        out_so.write_bytes(zf.read(member))
                        elf_info = inspect_so_with_readelf(out_so, readelf_path)
                        elf_errs = validate_android_elf_info(
                            elf_info,
                            require_abi3=is_abi3 or member.endswith(".abi3.so"),
                            target_python=target_python,
                        )
                        so_audits.append({
                            "member": member,
                            "size_bytes": out_so.stat().st_size,
                            "elf": elf_info,
                            "errors": elf_errs,
                        })
                        for err in elf_errs:
                            errors.append(f"{member}: {err}")

    return {
        "ok": len(errors) == 0,
        "wheel": wheel_name,
        "path": str(wheel_path),
        "size_bytes": wheel_bytes,
        "sha256": wheel_sha256,
        "tags": wheel_tags,
        "license": metadata_license,
        "so_files": so_audits,
        "errors": errors,
    }


def rewrite_wheel_tags_and_record(
    src_wheel: Path,
    dest_dir: Path,
    *,
    target_py_tag: str,
    target_abi_tag: str,
    target_plat_tag: str,
    rename_so_map: Mapping[str, str] | None = None,
    extra_dist_info_files: Mapping[str, bytes] | None = None,
) -> Path:
    """Repackage a freshly cross-built wheel with PEP 738 Android tag & freshly computed RECORD."""
    stem_parts = src_wheel.name[:-4].split("-")
    prefix = "-".join(stem_parts[:-3])
    new_tag = f"{target_py_tag}-{target_abi_tag}-{target_plat_tag}"
    dest_wheel = dest_dir / f"{prefix}-{new_tag}.whl"
    dest_dir.mkdir(parents=True, exist_ok=True)

    rename_so_map = rename_so_map or {}
    entries: list[tuple[str, bytes]] = []
    dist_info = ""

    with zipfile.ZipFile(src_wheel, "r") as zf:
        for info in zf.infolist():
            name = info.filename
            if name.endswith("/"):
                continue
            if ".dist-info/" in name and not dist_info:
                dist_info = name.split("/", 1)[0]
            if name.endswith(".dist-info/RECORD"):
                continue
            data = zf.read(name)
            if name == f"{dist_info}/WHEEL":
                out_lines = []
                replaced = False
                for line in data.decode("utf-8").splitlines():
                    if line.startswith("Tag:"):
                        if not replaced:
                            out_lines.append(f"Tag: {new_tag}")
                            replaced = True
                    else:
                        out_lines.append(line)
                if not replaced:
                    out_lines.append(f"Tag: {new_tag}")
                data = ("\n".join(out_lines) + "\n").encode("utf-8")
            new_name = rename_so_map.get(name, name)
            entries.append((new_name, data))

    record_name = f"{dist_info}/RECORD"
    for rel_name, data in (extra_dist_info_files or {}).items():
        if rel_name.startswith("/") or ".." in rel_name.split("/"):
            raise ValueError(f"Unsafe extra dist-info path: {rel_name}")
        entries.append((f"{dist_info}/{rel_name}", data))
    record_rows: list[str] = []
    with zipfile.ZipFile(dest_wheel, "w", compression=zipfile.ZIP_DEFLATED) as out_zf:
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

    return dest_wheel


def _ensure_source(spec: Mapping[str, Any], sources_dir: Path) -> Path:
    sources_dir.mkdir(parents=True, exist_ok=True)
    target = sources_dir / str(spec["filename"])
    if not target.is_file():
        req = urllib.request.Request(str(spec["url"]), headers={"User-Agent": "ares-android-wheel-builder/1.0"})
        with urllib.request.urlopen(req) as resp, target.open("wb") as fh:
            shutil.copyfileobj(resp, fh)
    actual_sha = probe_lock.sha256_file(target)
    if actual_sha != spec["sha256"]:
        raise ValueError(f"SHA-256 mismatch for {target.name}: expected {spec['sha256']}, got {actual_sha}")
    return target


def _safe_extract_tar(archive_path: Path, dest_dir: Path) -> Path:
    if dest_dir.exists():
        shutil.rmtree(dest_dir)
    dest_dir.mkdir(parents=True, exist_ok=True)
    resolved = dest_dir.resolve()
    with tarfile.open(archive_path, "r:*") as tf:
        for member in tf.getmembers():
            if member.name.startswith("/") or ".." in member.name.split("/"):
                raise ValueError(f"Unsafe tar path: {member.name}")
            if member.issym() or member.islnk():
                if (member.linkname or "").startswith("/") or ".." in (member.linkname or "").split("/"):
                    raise ValueError(f"Unsafe tar link: {member.name} -> {member.linkname}")
        tf.extractall(dest_dir, filter="data")
    children = [p for p in dest_dir.iterdir() if p.is_dir()]
    if len(children) != 1:
        raise ValueError(f"Expected single top-level dir in {archive_path}, got {children}")
    if not children[0].resolve().is_relative_to(resolved):
        raise ValueError("Extracted directory escaped destination")
    return children[0]


def build_static_openssl(*, build_root: Path, ndk_bin: Path) -> Path:
    """Cross-compile pinned OpenSSL as private static archives for cryptography.

    Static linking deliberately avoids any runtime dependency on Chaquopy's renamed
    libcrypto_python.so/libssl_python.so. Only the requested Android target libraries
    are installed; OpenSSL tests and command-line applications are not packaged.
    """
    spec = TOOLCHAIN_SOURCES["openssl-3.5.9"]
    archive = _ensure_source(spec, build_root / "sources")
    work_dir = build_root / "scratch" / "build-openssl"
    src_dir = _safe_extract_tar(archive, work_dir / "src")
    prefix = build_root / "openssl-android-arm64"
    required = (prefix / "include/openssl/ssl.h", prefix / "lib/libssl.a", prefix / "lib/libcrypto.a")
    if all(path.is_file() for path in required) and (work_dir / "src/openssl-3.5.9/LICENSE.txt").is_file():
        return prefix
    if prefix.exists():
        shutil.rmtree(prefix)
    prefix.mkdir(parents=True)

    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    env["PATH"] = f"{ndk_bin}:{env.get('PATH', '')}"
    ndk_root = ndk_bin.parents[4]
    env["ANDROID_NDK_ROOT"] = str(ndk_root)
    env["ANDROID_NDK_HOME"] = str(ndk_root)
    env["TMPDIR"] = str(build_root / "scratch/tmp")
    Path(env["TMPDIR"]).mkdir(parents=True, exist_ok=True)
    configure = [
        str(src_dir / "Configure"),
        "android-arm64",
        f"-D__ANDROID_API__={DEFAULT_MIN_API}",
        "-fPIC",
        "no-shared",
        "no-tests",
        "no-docs",
        f"--prefix={prefix}",
        f"--openssldir={prefix / 'ssl'}",
    ]
    subprocess.run(configure, cwd=src_dir, env=env, check=True)
    subprocess.run(["make", "-j2"], cwd=src_dir, env=env, check=True)
    subprocess.run(["make", "install_sw"], cwd=src_dir, env=env, check=True)
    for required in (prefix / "include/openssl/ssl.h", prefix / "lib/libssl.a", prefix / "lib/libcrypto.a"):
        if not required.is_file():
            raise RuntimeError(f"Static OpenSSL build did not produce {required}")
    return prefix


def build_static_libffi(*, build_root: Path, ndk_bin: Path) -> Path:
    """Cross-compile pinned libffi as a private static archive for _cffi_backend."""
    spec = TOOLCHAIN_SOURCES["libffi-3.5.2"]
    archive = _ensure_source(spec, build_root / "sources")
    work_dir = build_root / "scratch" / "build-libffi"
    src_dir = _safe_extract_tar(archive, work_dir / "src")
    prefix = build_root / "libffi-android-arm64"
    if (prefix / "include/ffi.h").is_file() and (prefix / "lib/libffi.a").is_file():
        return prefix
    if prefix.exists():
        shutil.rmtree(prefix)
    prefix.mkdir(parents=True)

    clang = ndk_bin / f"aarch64-linux-android{DEFAULT_MIN_API}-clang"
    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    env.update({
        "PATH": f"{ndk_bin}:{env.get('PATH', '')}",
        "CC": str(clang),
        "AR": str(ndk_bin / "llvm-ar"),
        "RANLIB": str(ndk_bin / "llvm-ranlib"),
        "STRIP": str(ndk_bin / "llvm-strip"),
        "CFLAGS": "-O2 -fPIC",
        "TMPDIR": str(build_root / "scratch/tmp"),
    })
    Path(env["TMPDIR"]).mkdir(parents=True, exist_ok=True)
    configure = [
        str(src_dir / "configure"),
        "--host=aarch64-linux-android",
        "--enable-static",
        "--disable-shared",
        "--disable-docs",
        f"--prefix={prefix}",
        f"--libdir={prefix / 'lib'}",
    ]
    subprocess.run(configure, cwd=src_dir, env=env, check=True)
    subprocess.run(["make", "-j2"], cwd=src_dir, env=env, check=True)
    subprocess.run(["make", "install"], cwd=src_dir, env=env, check=True)
    for required in (prefix / "include/ffi.h", prefix / "lib/libffi.a"):
        if not required.is_file():
            raise RuntimeError(f"Static libffi build did not produce {required}")
    return prefix


def build_maturin_wheel(
    pkg_key: str,
    *,
    build_root: Path,
    wheels_dir: Path,
    ndk_bin: Path,
    chaquopy_target_dir: Path,
    rust_toolchain: Path,
    maturin_bin: Path,
) -> Path:
    """Cross-compile a PyO3/maturin package for Android ARM64 CPython 3.14."""
    spec = WHEEL_SOURCES[pkg_key]
    abi3 = bool(spec.get("abi3", False))
    archive = _ensure_source(spec, build_root / "sources")
    work_dir = build_root / "scratch" / f"build-{pkg_key}"
    src_dir = _safe_extract_tar(archive, work_dir / "src")
    raw_out = work_dir / "raw-wheels"
    if raw_out.exists():
        shutil.rmtree(raw_out)
    raw_out.mkdir(parents=True, exist_ok=True)

    lib_dir = chaquopy_target_dir / "jniLibs/arm64-v8a"
    pyo3_cfg_path = work_dir / "pyo3-android-cp314.cfg"
    pyo3_cfg_path.write_text(
        render_pyo3_config(python_version=DEFAULT_PYTHON, lib_dir=lib_dir, abi3=abi3),
        encoding="utf-8",
    )

    clang = ndk_bin / f"aarch64-linux-android{DEFAULT_MIN_API}-clang"
    clangxx = ndk_bin / f"aarch64-linux-android{DEFAULT_MIN_API}-clang++"
    ar = ndk_bin / "llvm-ar"
    ranlib = ndk_bin / "llvm-ranlib"

    env = os.environ.copy()
    env.pop("PYTHONPATH", None)
    rust_bin = rust_toolchain / "bin"
    env["PATH"] = f"{rust_bin}:{ndk_bin}:{env.get('PATH', '')}"
    env["RUSTC"] = str(rust_bin / "rustc")
    env["CARGO"] = str(rust_bin / "cargo")
    env["TMPDIR"] = str(build_root / "scratch/tmp")
    Path(env["TMPDIR"]).mkdir(parents=True, exist_ok=True)
    env["CARGO_HOME"] = str(build_root / "cargo")
    if sys.platform == "darwin":
        env["DYLD_FALLBACK_LIBRARY_PATH"] = str(rust_toolchain / "lib")
    env["CARGO_TARGET_DIR"] = str(work_dir / "target")
    env["PYO3_CONFIG_FILE"] = str(pyo3_cfg_path)
    env["PYO3_CROSS_LIB_DIR"] = str(lib_dir)
    env["PYO3_CROSS_PYTHON_VERSION"] = DEFAULT_PYTHON
    env["CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER"] = str(clang)
    env["CARGO_TARGET_AARCH64_LINUX_ANDROID_AR"] = str(ar)
    env["CC_aarch64_linux_android"] = str(clang)
    env["CXX_aarch64_linux_android"] = str(clangxx)
    env["AR_aarch64_linux_android"] = str(ar)
    env["RANLIB_aarch64_linux_android"] = str(ranlib)
    env["CFLAGS_aarch64_linux_android"] = f"-fPIC -I{chaquopy_target_dir / 'include/python3.14'}"
    env["ANDROID_API_LEVEL"] = str(DEFAULT_MIN_API)
    # Explicit 16 KB page alignment + direct CPython linkage for Android Bionic dlopen.
    python_link_lib = "python3" if abi3 else f"python{DEFAULT_PYTHON}"
    target_rustflags = " ".join([
        "-C", "link-arg=-Wl,-z,max-page-size=16384",
        "-C", "link-arg=-Wl,-z,common-page-size=16384",
        "-C", f"link-arg=-L{lib_dir}",
        "-C", "link-arg=-Wl,--no-as-needed",
        "-C", f"link-arg=-l{python_link_lib}",
        "-C", "link-arg=-Wl,--as-needed",
    ])
    env["CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS"] = target_rustflags
    env.pop("RUSTFLAGS", None)
    if spec.get("static_openssl"):
        openssl_dir = build_static_openssl(build_root=build_root, ndk_bin=ndk_bin)
        env.update({
            "OPENSSL_DIR": str(openssl_dir),
            "OPENSSL_LIB_DIR": str(openssl_dir / "lib"),
            "OPENSSL_INCLUDE_DIR": str(openssl_dir / "include"),
            "OPENSSL_STATIC": "1",
            "OPENSSL_NO_VENDOR": "1",
        })

    cmd = [
        str(maturin_bin),
        "build",
        "--release",
        "--locked",
        "--target",
        DEFAULT_TARGET_TRIPLE,
        "--compatibility",
        "off",
        "--out",
        str(raw_out),
    ]
    subprocess.run(cmd, cwd=src_dir, env=env, check=True)

    built = sorted(raw_out.glob("*.whl"))
    if len(built) != 1:
        raise RuntimeError(f"Expected 1 wheel from maturin for {pkg_key}, got {built}")
    raw_whl = built[0]

    # Ensure PEP 738 android_24_arm64_v8a platform tag and CPython 3.14 Android SO suffix.
    rename_map: dict[str, str] = {}
    with zipfile.ZipFile(raw_whl, "r") as zf:
        for member in zf.namelist():
            if member.endswith(".so"):
                # Normalize e.g. _pydantic_core.cpython-314-aarch64-linux-gnu.so -> cpython-314-aarch64-linux-android.so
                new_member = re.sub(
                    r"\.cpython-314-[^/]+\.so$",
                    ".cpython-314-aarch64-linux-android.so",
                    member,
                )
                if new_member != member:
                    rename_map[member] = new_member

    extra_dist_info_files: dict[str, bytes] = {}
    if spec.get("static_openssl"):
        # The statically linked OpenSSL licence must travel with the native wheel.
        openssl_license = build_root / "scratch/build-openssl/src/openssl-3.5.9/LICENSE.txt"
        if not openssl_license.is_file():
            raise FileNotFoundError(f"OpenSSL licence missing after static build: {openssl_license}")
        extra_dist_info_files["licenses/LICENSE.openssl"] = openssl_license.read_bytes()
    raw_parts = raw_whl.name[:-4].split("-")
    raw_py_tag, raw_abi_tag = raw_parts[-3], raw_parts[-2]
    if abi3 and "abi3" not in raw_abi_tag.split("."):
        raise RuntimeError(f"Expected abi3 wheel for {pkg_key}, got {raw_whl.name}")
    final_whl = rewrite_wheel_tags_and_record(
        raw_whl,
        wheels_dir,
        target_py_tag=raw_py_tag if abi3 else "cp314",
        target_abi_tag=raw_abi_tag if abi3 else "cp314",
        target_plat_tag=f"android_{DEFAULT_MIN_API}_{DEFAULT_ABI}",
        rename_so_map=rename_map,
        extra_dist_info_files=extra_dist_info_files,
    )
    return final_whl


def build_psutil_wheel(
    *,
    build_root: Path,
    wheels_dir: Path,
    ndk_bin: Path,
    chaquopy_target_dir: Path,
) -> Path:
    """Cross-compile Hermes's pinned psutil Android commit into a cp314 android_24_arm64_v8a wheel."""
    spec = WHEEL_SOURCES["psutil"]
    archive = _ensure_source(spec, build_root / "sources")
    work_dir = build_root / "scratch" / "build-psutil"
    src_dir = _safe_extract_tar(archive, work_dir / "src")

    clang = ndk_bin / f"aarch64-linux-android{DEFAULT_MIN_API}-clang"
    include_dir = chaquopy_target_dir / "include/python3.14"
    lib_dir = chaquopy_target_dir / "jniLibs/arm64-v8a"
    if not (include_dir / "Python.h").is_file():
        raise FileNotFoundError(f"Chaquopy Python.h not found under {include_dir}")

    c_sources: list[Path] = sorted(
        list((src_dir / "psutil/arch/all").glob("*.c"))
        + list((src_dir / "psutil/arch/posix").glob("*.c"))
        + [src_dir / "psutil/_psutil_linux.c"]
        + list((src_dir / "psutil/arch/linux").glob("*.c"))
    )

    so_name = "_psutil.cpython-314-aarch64-linux-android.so"
    out_so = work_dir / so_name
    version = str(spec["version"])
    version_int = int(version.replace(".", ""))

    # Probe whether <linux/ethtool.h> compiles cleanly with Android NDK API 24 headers.
    ethtool_probe = work_dir / "probe_ethtool.c"
    ethtool_probe.write_text("#include <linux/ethtool.h>\nint main(void){return 0;}\n", encoding="utf-8")
    ethtool_res = subprocess.run(
        [str(clang), "-c", str(ethtool_probe), "-o", str(work_dir / "probe_ethtool.o")],
        capture_output=True,
    )

    compile_cmd = [
        str(clang),
        "-shared",
        "-fPIC",
        "-O2",
        "-DPSUTIL_POSIX=1",
        "-DPSUTIL_LINUX=1",
        "-DPSUTIL_SIZEOF_PID_T=4",
        f"-DPSUTIL_VERSION={version_int}",
        *(["-DPSUTIL_ETHTOOL_MISSING_TYPES=1"] if ethtool_res.returncode != 0 else []),
        f"-I{include_dir}",
        f"-I{src_dir}",
        *(str(p) for p in c_sources),
        f"-L{lib_dir}",
        f"-lpython{DEFAULT_PYTHON}",
        "-Wl,-z,max-page-size=16384",
        "-Wl,-z,common-page-size=16384",
        f"-Wl,-soname,{so_name}",
        "-o",
        str(out_so),
    ]
    subprocess.run(compile_cmd, check=True)

    # Assemble clean PEP 427/738 wheel containing psutil/*.py, compiled _psutil*.so, and dist-info.
    tag = f"cp314-cp314-android_{DEFAULT_MIN_API}_{DEFAULT_ABI}"
    dist_info = f"psutil-{version}.dist-info"
    dest_wheel = wheels_dir / f"psutil-{version}-{tag}.whl"
    wheels_dir.mkdir(parents=True, exist_ok=True)

    files: list[tuple[str, bytes]] = []
    psutil_pkg = src_dir / "psutil"
    for py_file in sorted(psutil_pkg.glob("*.py")):
        files.append((f"psutil/{py_file.name}", py_file.read_bytes()))
    files.append((f"psutil/{so_name}", out_so.read_bytes()))

    license_file = src_dir / "LICENSE"
    if license_file.is_file():
        files.append((f"{dist_info}/licenses/LICENSE", license_file.read_bytes()))

    metadata = "\n".join([
        "Metadata-Version: 2.1",
        "Name: psutil",
        f"Version: {version}",
        "Summary: Cross-platform lib for process and system monitoring in Python (Android ARM64 cp314 build from Hermes pinned commit 380bd2b59c67b0e1b04bbf3a90b11744f4f96644).",
        "Home-page: https://github.com/giampaolo/psutil",
        "License: BSD-3-Clause",
        "Requires-Python: >=3.14",
        "",
    ]).encode("utf-8")
    wheel_meta = "\n".join([
        "Wheel-Version: 1.0",
        "Generator: ares-android-wheel-builder",
        "Root-Is-Purelib: false",
        f"Tag: {tag}",
        "",
    ]).encode("utf-8")
    top_level = b"psutil\n"
    direct_url = json.dumps({
        "url": "https://github.com/giampaolo/psutil.git",
        "vcs_info": {"vcs": "git", "commit_id": spec["commit"]},
    }).encode("utf-8")

    files.append((f"{dist_info}/METADATA", metadata))
    files.append((f"{dist_info}/WHEEL", wheel_meta))
    files.append((f"{dist_info}/top_level.txt", top_level))
    files.append((f"{dist_info}/source_provenance.json", direct_url))

    record_name = f"{dist_info}/RECORD"
    record_rows: list[str] = []
    with zipfile.ZipFile(dest_wheel, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data in sorted(files, key=lambda x: x[0]):
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = (0o755 if name.endswith(".so") else 0o644) << 16
            zf.writestr(zi, data)
            record_rows.append(f"{name},{_record_digest(data)},{len(data)}")
        record_rows.append(f"{record_name},,")
        rec_zi = zipfile.ZipInfo(record_name, date_time=(2026, 1, 1, 0, 0, 0))
        rec_zi.compress_type = zipfile.ZIP_DEFLATED
        rec_zi.external_attr = 0o644 << 16
        zf.writestr(rec_zi, ("\n".join(record_rows) + "\n").encode("utf-8"))

    return dest_wheel


def build_cffi_wheel(
    *,
    build_root: Path,
    wheels_dir: Path,
    ndk_bin: Path,
    chaquopy_target_dir: Path,
) -> Path:
    """Cross-compile cffi's C backend against static Android libffi and package cp314."""
    spec = WHEEL_SOURCES["cffi"]
    archive = _ensure_source(spec, build_root / "sources")
    work_dir = build_root / "scratch" / "build-cffi"
    src_dir = _safe_extract_tar(archive, work_dir / "src")
    libffi_dir = build_static_libffi(build_root=build_root, ndk_bin=ndk_bin)

    clang = ndk_bin / f"aarch64-linux-android{DEFAULT_MIN_API}-clang"
    include_dir = chaquopy_target_dir / "include/python3.14"
    python_lib_dir = chaquopy_target_dir / "jniLibs/arm64-v8a"
    so_name = "_cffi_backend.cpython-314-aarch64-linux-android.so"
    out_so = work_dir / so_name
    compile_cmd = [
        str(clang),
        "-shared",
        "-fPIC",
        "-O2",
        "-DFFI_BUILDING=1",
        "-DUSE__THREAD",
        "-DHAVE_SYNC_SYNCHRONIZE",
        f"-I{include_dir}",
        f"-I{libffi_dir / 'include'}",
        f"-I{src_dir / 'src/c'}",
        str(src_dir / "src/c/_cffi_backend.c"),
        str(libffi_dir / "lib/libffi.a"),
        f"-L{python_lib_dir}",
        f"-lpython{DEFAULT_PYTHON}",
        "-Wl,-z,max-page-size=16384",
        "-Wl,-z,common-page-size=16384",
        "-Wl,--exclude-libs,ALL",
        f"-Wl,-soname,{so_name}",
        "-o",
        str(out_so),
    ]
    subprocess.run(compile_cmd, check=True)

    version = str(spec["version"])
    tag = f"cp314-cp314-android_{DEFAULT_MIN_API}_{DEFAULT_ABI}"
    dist_info = f"cffi-{version}.dist-info"
    dest_wheel = wheels_dir / f"cffi-{version}-{tag}.whl"
    wheels_dir.mkdir(parents=True, exist_ok=True)
    files: list[tuple[str, bytes]] = []
    for path in sorted((src_dir / "src/cffi").rglob("*")):
        if path.is_file() and "__pycache__" not in path.parts and path.suffix not in {".pyc", ".pyo"}:
            files.append((str(path.relative_to(src_dir / "src")), path.read_bytes()))
    files.append((so_name, out_so.read_bytes()))

    # Preserve upstream's complete metadata and add the static libffi licence.
    files.append((f"{dist_info}/METADATA", (src_dir / "PKG-INFO").read_bytes()))
    files.append((f"{dist_info}/licenses/LICENSE", (src_dir / "LICENSE").read_bytes()))
    libffi_license = build_root / "scratch/build-libffi/src/libffi-3.5.2/LICENSE"
    if not libffi_license.is_file():
        raise FileNotFoundError(f"libffi licence missing after static build: {libffi_license}")
    files.append((f"{dist_info}/licenses/LICENSE.libffi", libffi_license.read_bytes()))
    wheel_meta = "\n".join([
        "Wheel-Version: 1.0",
        "Generator: ares-android-wheel-builder",
        "Root-Is-Purelib: false",
        f"Tag: {tag}",
        "",
    ]).encode("utf-8")
    files.extend([
        (f"{dist_info}/WHEEL", wheel_meta),
        (f"{dist_info}/top_level.txt", b"_cffi_backend\ncffi\n"),
        (f"{dist_info}/source_provenance.json", json.dumps({
            "cffi_sdist_sha256": spec["sha256"],
            "libffi": TOOLCHAIN_SOURCES["libffi-3.5.2"],
            "linkage": "static libffi; dynamic Chaquopy libpython3.14.so",
        }, sort_keys=True).encode("utf-8")),
    ])

    record_name = f"{dist_info}/RECORD"
    record_rows: list[str] = []
    with zipfile.ZipFile(dest_wheel, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data in sorted(files, key=lambda x: x[0]):
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = (0o755 if name.endswith(".so") else 0o644) << 16
            zf.writestr(zi, data)
            record_rows.append(f"{name},{_record_digest(data)},{len(data)}")
        record_rows.append(f"{record_name},,")
        rec_zi = zipfile.ZipInfo(record_name, date_time=(2026, 1, 1, 0, 0, 0))
        rec_zi.compress_type = zipfile.ZIP_DEFLATED
        rec_zi.external_attr = 0o644 << 16
        zf.writestr(rec_zi, ("\n".join(record_rows) + "\n").encode("utf-8"))
    return dest_wheel


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build and audit Android ARM64 cp314 wheels.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_build = sub.add_parser("build")
    p_build.add_argument(
        "--package",
        choices=["pydantic-core", "jiter", "psutil", "cffi", "cryptography", "rpds-py", "all"],
        default="all",
    )
    p_build.add_argument("--build-root", type=Path, default=Path("build/local-runtime"))
    p_build.add_argument("--wheels-dir", type=Path, default=Path("build/local-runtime/wheels"))
    p_build.add_argument("--ndk-root", type=Path)
    p_build.add_argument("--report-out", type=Path)

    p_audit = sub.add_parser("audit")
    p_audit.add_argument("wheels", nargs="+", type=Path)
    p_audit.add_argument("--ndk-root", type=Path)
    p_audit.add_argument("--report-out", type=Path)

    args = parser.parse_args(argv)
    ndk_bin = find_ndk_bin(getattr(args, "ndk_root", None))
    readelf = ndk_bin / "llvm-readelf"

    if args.cmd == "build":
        build_root = args.build_root.resolve()
        wheels_dir = args.wheels_dir.resolve()
        chaquopy_target = build_root / "chaquopy-target"
        rust_toolchain = build_root / "rust-toolchain"
        maturin_bin = build_root / "wheel-builder-venv/bin/maturin"

        targets = ["psutil", "jiter", "pydantic-core", "cffi", "cryptography", "rpds-py"] if args.package == "all" else [args.package]
        reports: list[dict[str, Any]] = []
        for pkg in targets:
            print(f"=== Building {pkg} for android_{DEFAULT_MIN_API}_{DEFAULT_ABI} cp{DEFAULT_PYTHON} ===", flush=True)
            if pkg == "psutil":
                whl = build_psutil_wheel(
                    build_root=build_root,
                    wheels_dir=wheels_dir,
                    ndk_bin=ndk_bin,
                    chaquopy_target_dir=chaquopy_target,
                )
            elif pkg == "cffi":
                whl = build_cffi_wheel(
                    build_root=build_root,
                    wheels_dir=wheels_dir,
                    ndk_bin=ndk_bin,
                    chaquopy_target_dir=chaquopy_target,
                )
            else:
                whl = build_maturin_wheel(
                    pkg,
                    build_root=build_root,
                    wheels_dir=wheels_dir,
                    ndk_bin=ndk_bin,
                    chaquopy_target_dir=chaquopy_target,
                    rust_toolchain=rust_toolchain,
                    maturin_bin=maturin_bin,
                )
            rep = audit_android_wheel(
                whl,
                readelf_path=readelf,
                scratch_dir=build_root / "scratch/tmp",
            )
            reports.append(rep)
            print(f"BUILT: {whl.name} sha256={rep['sha256']} ok={rep['ok']}", flush=True)
            if not rep["ok"]:
                for err in rep["errors"]:
                    print(f"  AUDIT ERROR: {err}", file=sys.stderr)
                return 1

        if args.report_out:
            args.report_out.parent.mkdir(parents=True, exist_ok=True)
            args.report_out.write_text(json.dumps(reports, indent=2) + "\n", encoding="utf-8")
        return 0

    if args.cmd == "audit":
        reports = [audit_android_wheel(w, readelf_path=readelf) for w in args.wheels]
        if args.report_out:
            args.report_out.parent.mkdir(parents=True, exist_ok=True)
            args.report_out.write_text(json.dumps(reports, indent=2) + "\n", encoding="utf-8")
        ok = all(r["ok"] for r in reports)
        print(json.dumps(reports, indent=2))
        return 0 if ok else 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
