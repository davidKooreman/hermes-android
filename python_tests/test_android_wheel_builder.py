"""TDD tests for Android ARM64 cp314 wheel ELF/tag/linkage/RECORD auditor and builder."""

from __future__ import annotations

import base64
import hashlib
import unittest
import zipfile
from pathlib import Path
import tempfile

from tools.local_runtime import android_wheels


class ReadelfParserTests(unittest.TestCase):
    def test_accepts_valid_aarch64_16kb_cp314_so(self) -> None:
        hdr = """
ELF Header:
  Class:                             ELF64
  Data:                              2's complement, little endian
  Type:                              DYN (Shared object file)
  Machine:                           AArch64
"""
        phdr = """
Program Headers:
  Type           Offset   VirtAddr           PhysAddr           FileSiz  MemSiz   Flg Align
  LOAD           0x000000 0x0000000000000000 0x0000000000000000 0x04a120 0x04a120 R   0x4000
  LOAD           0x04c000 0x000000000004c000 0x000000000004c000 0x120000 0x120000 R E 0x4000
  LOAD           0x170000 0x0000000000170000 0x0000000000170000 0x004000 0x005000 RW  0x4000
"""
        dyn = """
DynamicSection [
  0x0000000000000001 (NEEDED)             Shared library: [libpython3.14.so]
  0x0000000000000001 (NEEDED)             Shared library: [libm.so]
  0x0000000000000001 (NEEDED)             Shared library: [libdl.so]
  0x0000000000000001 (NEEDED)             Shared library: [libc.so]
]
"""
        info = android_wheels.parse_readelf_sections(hdr, phdr, dyn)
        errors = android_wheels.validate_android_elf_info(info, require_abi3=False, target_python="3.14")
        self.assertEqual(errors, [])

    def test_rejects_4kb_alignment_and_missing_libpython_like_resvg_bug(self) -> None:
        hdr = """
ELF Header:
  Class:                             ELF64
  Type:                              DYN (Shared object file)
  Machine:                           AArch64
"""
        phdr = """
Program Headers:
  Type           Offset   VirtAddr           PhysAddr           FileSiz  MemSiz   Flg Align
  LOAD           0x000000 0x0000000000000000 0x0000000000000000 0x04a120 0x04a120 R E 0x1000
"""
        dyn = """
  0x0000000000000001 (NEEDED)             Shared library: [libc.so]
  0x0000000000000001 (NEEDED)             Shared library: [libdl.so]
"""
        info = android_wheels.parse_readelf_sections(hdr, phdr, dyn)
        errors = android_wheels.validate_android_elf_info(info, require_abi3=True, target_python="3.14")
        self.assertTrue(any("16" in e or "0x4000" in e for e in errors), errors)
        self.assertTrue(any("libpython3.so" in e for e in errors), errors)

    def test_rejects_desktop_glibc_or_wrong_arch(self) -> None:
        hdr = """
ELF Header:
  Class:                             ELF64
  Type:                              DYN (Shared object file)
  Machine:                           Advanced Micro Devices X86-64
"""
        phdr = """
  LOAD           0x000000 0x0000000000000000 0x0000000000000000 0x010000 0x010000 R E 0x4000
"""
        dyn = """
  0x0000000000000001 (NEEDED)             Shared library: [libpython3.14.so]
  0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]
"""
        info = android_wheels.parse_readelf_sections(hdr, phdr, dyn)
        errors = android_wheels.validate_android_elf_info(info, require_abi3=False, target_python="3.14")
        self.assertTrue(any("aarch64" in e.lower() for e in errors), errors)
        self.assertTrue(any("libc.so.6" in e for e in errors), errors)


class WheelAuditTests(unittest.TestCase):
    def _make_wheel(self, path: Path, files: dict[str, bytes], *, corrupt_record: bool = False) -> None:
        record_lines: list[str] = []
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for name, content in files.items():
                zf.writestr(name, content)
                digest = base64.urlsafe_b64encode(hashlib.sha256(content).digest()).rstrip(b"=").decode("ascii")
                if corrupt_record and name.endswith(".py"):
                    digest = "A" * 43
                record_lines.append(f"{name},sha256={digest},{len(content)}")
            dist_info = next(n.split("/")[0] for n in files if ".dist-info/" in n)
            rec_name = f"{dist_info}/RECORD"
            record_lines.append(f"{rec_name},,")
            zf.writestr(rec_name, "\n".join(record_lines) + "\n")

    def test_audit_rejects_corrupt_record_and_tag_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            whl = Path(tmp) / "demo-1.0.0-cp314-cp314-android_24_arm64_v8a.whl"
            self._make_wheel(
                whl,
                {
                    "demo/__init__.py": b"x = 1\n",
                    "demo-1.0.0.dist-info/METADATA": b"Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\nLicense: MIT\n",
                    "demo-1.0.0.dist-info/WHEEL": b"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: false\nTag: cp314-cp314-linux_aarch64\n",
                },
                corrupt_record=True,
            )
            report = android_wheels.audit_android_wheel(whl, readelf_path=None, require_native_so=False)
            self.assertFalse(report["ok"])
            self.assertTrue(any("tag" in e.lower() for e in report["errors"]), report["errors"])
            self.assertTrue(any("record" in e.lower() or "digest" in e.lower() for e in report["errors"]), report["errors"])

    def test_pyo3_config_generation_sets_cp314_and_lib_dir(self) -> None:
        cfg = android_wheels.render_pyo3_config(
            python_version="3.14",
            lib_dir=Path("/opt/target/jniLibs/arm64-v8a"),
            abi3=False,
        )
        self.assertIn("implementation=CPython", cfg)
        self.assertIn("version=3.14", cfg)
        self.assertIn("lib_name=python3.14", cfg)
        self.assertIn("lib_dir=/opt/target/jniLibs/arm64-v8a", cfg)
        self.assertIn("abi3=false", cfg)

    def test_source_manifest_pins_exact_sha256_and_permissive_licenses(self) -> None:
        for key in ("pydantic-core", "jiter", "psutil", "cffi", "cryptography", "rpds-py"):
            spec = android_wheels.WHEEL_SOURCES[key]
            self.assertEqual(len(spec["sha256"]), 64)
            self.assertTrue(spec["url"].startswith("https://"))
            self.assertNotIn("GPL", spec["license"].upper())

    def test_crypto_native_sources_are_pinned_and_statically_linked(self) -> None:
        self.assertTrue(android_wheels.WHEEL_SOURCES["cryptography"]["abi3"])
        self.assertTrue(android_wheels.WHEEL_SOURCES["cryptography"]["static_openssl"])
        self.assertEqual(android_wheels.WHEEL_SOURCES["cffi"]["kind"], "cffi-c")
        for key in ("openssl-3.5.9", "libffi-3.5.2"):
            spec = android_wheels.TOOLCHAIN_SOURCES[key]
            self.assertEqual(len(spec["sha256"]), 64)
            self.assertTrue(spec["url"].startswith("https://"))
            self.assertNotIn("GPL", spec["license"].upper())

    def test_abi3_pyo3_config_links_chaquopy_libpython3(self) -> None:
        cfg = android_wheels.render_pyo3_config(
            python_version="3.14", lib_dir=Path("/target/jniLibs/arm64-v8a"), abi3=True,
        )
        self.assertIn("lib_name=python3\n", cfg)
        self.assertIn("abi3=true", cfg)


if __name__ == "__main__":
    unittest.main()
