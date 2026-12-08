"""TDD tests for pinned Android llama.cpp JNI build config and ELF auditor."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from tools.local_runtime import android_llama


class AndroidLlamaBuilderTests(unittest.TestCase):
    def setUp(self) -> None:
        self.repo_root = Path(__file__).resolve().parent.parent
        self.lock_path = self.repo_root / "android/local-runtime/llama.lock.json"

    def test_committed_llama_lock_is_valid_and_copyleft_free(self) -> None:
        data = json.loads(self.lock_path.read_text(encoding="utf-8"))
        errors = android_llama.validate_llama_lock(data)
        self.assertEqual(errors, [])

    def test_validate_llama_lock_rejects_bad_sha_and_gpl_license(self) -> None:
        data = json.loads(self.lock_path.read_text(encoding="utf-8"))
        data["llama_cpp"]["archive_sha256"] = "not-a-sha"
        data["llama_cpp"]["vendored_licenses"]["bad_dep"] = "GPL-3.0-only"
        data["android_build"]["page_size_bytes"] = 4096
        errors = android_llama.validate_llama_lock(data)
        self.assertTrue(any("archive_sha256" in e for e in errors))
        self.assertTrue(any("GPL" in e.upper() for e in errors))
        self.assertTrue(any("16384" in e for e in errors))

    def test_cmake_args_enforce_ndk28_16kb_neon_static_and_no_gpu(self) -> None:
        args = android_llama.build_cmake_args(
            source_dir=Path("/src/jni"),
            build_dir=Path("/tmp/build"),
            llama_src_dir=Path("/src/llama"),
            ndk_root=Path("/sdk/ndk/28.2.13676358"),
            ninja_bin=Path("/sdk/cmake/3.31.0/bin/ninja"),
        )
        joined = " ".join(args)
        self.assertIn("-DANDROID_ABI=arm64-v8a", args)
        self.assertIn("-DANDROID_PLATFORM=android-24", args)
        self.assertIn("-DANDROID_STL=c++_static", args)
        self.assertIn("-DBUILD_SHARED_LIBS=OFF", args)
        self.assertIn("-DGGML_VULKAN=OFF", args)
        self.assertIn("-DGGML_OPENMP=OFF", args)
        self.assertIn("-DGGML_CPU_KLEIDIAI=OFF", args)
        self.assertIn("-DLLAMA_SUBPROCESS=OFF", args)
        self.assertIn("-DLLAMA_OPENSSL=OFF", args)
        self.assertIn("-Wl,-z,max-page-size=16384", joined)

    def test_parse_and_audit_elf_rejects_4kb_and_unexpected_needed(self) -> None:
        good_hdr = "  Class: ELF64\n  Type: DYN (Shared object file)\n  Machine: AArch64\n"
        good_ph = "  LOAD 0x000000 0x0000000000000000 0x0000000000000000 0x1000 0x1000 R E 0x4000\n"
        good_dyn = " 0x0000000000000001 (NEEDED) Shared library: [liblog.so]\n 0x0000000000000001 (NEEDED) Shared library: [libc.so]\n"
        report = android_llama.evaluate_elf_audit(good_hdr, good_ph, good_dyn)
        self.assertTrue(report["ok"], report)

        bad_ph = "  LOAD 0x000000 0x0000000000000000 0x0000000000000000 0x1000 0x1000 R E 0x1000\n"
        bad_dyn = " 0x0000000000000001 (NEEDED) Shared library: [libomp.so]\n"
        bad_report = android_llama.evaluate_elf_audit(good_hdr, bad_ph, bad_dyn)
        self.assertFalse(bad_report["ok"])
        self.assertFalse(bad_report["page_size_16kb_ok"])
        self.assertIn("libomp.so", bad_report["unexpected_needed"])


if __name__ == "__main__":
    unittest.main()
