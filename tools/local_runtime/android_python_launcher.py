"""Build and audit the Android ARM64 ``libhermes_python.so`` python3 CLI launcher.

Compiled with the pinned NDK (28.2, same as the llama.cpp JNI) as a 16 KB-page-aligned PIE that
``dlopen``s ``libpython3.14.so`` from its own directory (no DT_NEEDED on libpython, so the
dynamic linker never needs nativeLibraryDir on its search path before ``main``).

Usage::

    python3.14 -m tools.local_runtime.android_python_launcher --output build/.../libhermes_python.so
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
from pathlib import Path
from typing import Any, Mapping, Sequence

from tools.local_runtime.android_llama import DEFAULT_NDK_VERSION, find_ndk_root

SOURCE = Path(__file__).resolve().parent / "python-launcher" / "hermes_python_launcher.c"
LAUNCHER_NAME = "libhermes_python.so"
MIN_API = 24
MIN_16KB_ALIGN = 0x4000
ALLOWED_NEEDED = frozenset({"libc.so", "libdl.so", "libm.so", "liblog.so"})


def _host_bin(ndk_root: Path) -> Path:
    for host_tag in ("darwin-x86_64", "darwin-arm64", "linux-x86_64"):
        cand = ndk_root / "toolchains/llvm/prebuilt" / host_tag / "bin"
        if (cand / "clang").is_file():
            return cand
    raise FileNotFoundError(f"No LLVM toolchain under {ndk_root}")


def find_clang(ndk_version: str = DEFAULT_NDK_VERSION) -> tuple[Path, Path]:
    """Return (clang, llvm-readelf) from the pinned NDK."""
    bin_dir = _host_bin(find_ndk_root(ndk_version))
    return bin_dir / "clang", bin_dir / "llvm-readelf"


def parse_launcher_elf(header_text: str, phdr_text: str, dynamic_text: str) -> dict[str, Any]:
    info: dict[str, Any] = {"elf_class": "", "elf_type": "", "machine": "", "load_aligns": [], "needed": [],
                            "interp": "", "pie": False}
    for line in header_text.splitlines():
        s = line.strip()
        if s.startswith("Class:"):
            info["elf_class"] = s.split(":", 1)[1].strip()
        elif s.startswith("Type:"):
            info["elf_type"] = s.split(":", 1)[1].strip().split()[0]
        elif s.startswith("Machine:"):
            info["machine"] = s.split(":", 1)[1].strip()
    for line in phdr_text.splitlines():
        s = line.strip()
        m = re.search(r"Requesting program interpreter:\s*([^\]]+)\]", s)
        if m:
            info["interp"] = m.group(1).strip()
        if s.startswith("LOAD"):
            tok = s.split()[-1]
            try:
                info["load_aligns"].append(int(tok, 16) if tok.startswith("0x") else int(tok))
            except ValueError:
                pass
    info["needed"] = re.findall(r"\(NEEDED\)\s+Shared library:\s+\[([^\]]+)\]", dynamic_text)
    info["pie"] = bool(re.search(r"\(FLAGS_1\).*\bPIE\b", dynamic_text))
    return info


def validate_launcher_elf(info: Mapping[str, Any]) -> list[str]:
    errors: list[str] = []
    if info.get("elf_class") != "ELF64":
        errors.append(f"Expected ELF64, got {info.get('elf_class')!r}")
    if "aarch64" not in str(info.get("machine", "")).lower():
        errors.append(f"Expected AArch64, got {info.get('machine')!r}")
    if info.get("elf_type") != "DYN" or not info.get("pie"):
        errors.append("Launcher must be a position-independent executable (ET_DYN + FLAGS_1 PIE)")
    if info.get("interp") != "/system/bin/linker64":
        errors.append(f"Launcher must request /system/bin/linker64, got {info.get('interp')!r}")
    aligns = list(info.get("load_aligns") or [])
    if not aligns or any(a < MIN_16KB_ALIGN for a in aligns):
        errors.append(f"PT_LOAD segments must be 16 KB aligned: {[hex(a) for a in aligns]}")
    needed = list(info.get("needed") or [])
    if any(n.startswith("libpython") for n in needed):
        errors.append(f"Launcher must dlopen libpython3.14.so, not link it (DT_NEEDED: {needed})")
    bad = [n for n in needed if n not in ALLOWED_NEEDED]
    if bad:
        errors.append(f"Disallowed DT_NEEDED: {bad}")
    return errors


def inspect_launcher(path: Path, readelf: Path) -> dict[str, Any]:
    run = lambda flag: subprocess.check_output([str(readelf), flag, str(path)], text=True)  # noqa: E731
    return parse_launcher_elf(run("-hW"), run("-lW"), run("-dW"))


def build_launcher(output: Path, *, ndk_version: str = DEFAULT_NDK_VERSION) -> dict[str, Any]:
    clang, readelf = find_clang(ndk_version)
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_name(output.name + ".tmp")
    cmd = [
        str(clang),
        f"--target=aarch64-linux-android{MIN_API}",
        "-O2", "-fPIE", "-pie", "-Wall", "-Wextra", "-Werror",
        "-fno-ident",
        f"-ffile-prefix-map={SOURCE.parent}=.",
        "-Wl,-z,max-page-size=16384", "-Wl,-z,common-page-size=16384",
        "-Wl,--build-id=none", "-Wl,-z,relro", "-Wl,-z,now",
        "-o", str(tmp), str(SOURCE), "-ldl",
    ]
    subprocess.run(cmd, check=True, cwd=str(SOURCE.parent))
    os.chmod(tmp, 0o755)
    os.replace(tmp, output)
    elf = inspect_launcher(output, readelf)
    data = output.read_bytes()
    return {
        "path": str(output),
        "bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "source_sha256": hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
        "ndk_version": ndk_version,
        "elf": elf,
        "errors": validate_launcher_elf(elf),
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    report = build_launcher(args.output)
    print(json.dumps(report, indent=2))
    return 1 if report["errors"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
