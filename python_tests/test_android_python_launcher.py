"""Android ARM64 python3 launcher (libhermes_python.so) build + ELF audit.

The build case needs Android NDK 28.2 (as the llama JNI build does); without it that case is
skipped with that reason (a skip is not a pass). The audit rules are also unit-tested on text.
"""

from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.local_runtime import android_python_launcher as launcher  # noqa: E402

GOOD = {
    "elf_class": "ELF64", "elf_type": "DYN", "machine": "AArch64", "load_aligns": [0x4000, 0x4000],
    "needed": ["libdl.so", "libc.so"], "interp": "/system/bin/linker64", "pie": True,
}


class LauncherAuditRuleTests(unittest.TestCase):
    def test_good_executable_passes(self) -> None:
        self.assertEqual(launcher.validate_launcher_elf(GOOD), [])

    def test_rejects_4k_alignment_libpython_link_and_missing_interpreter(self) -> None:
        bad = dict(GOOD, load_aligns=[0x1000], needed=["libpython3.14.so", "libc.so"], interp="")
        errs = " | ".join(launcher.validate_launcher_elf(bad))
        self.assertIn("16 KB", errs)
        self.assertIn("libpython3.14.so", errs)
        self.assertIn("linker64", errs)

    def test_rejects_non_pie(self) -> None:
        errs = launcher.validate_launcher_elf(dict(GOOD, elf_type="EXEC", pie=False))
        self.assertTrue(errs)

    def test_parses_interp_and_pie_flag(self) -> None:
        phdr = "\n".join([
            "  PHDR           0x000040 0x0000000000000040 0x0000000000000040 0x000230 0x000230 R   0x8",
            "  INTERP         0x000270 0x0000000000000270 0x0000000000000270 0x000015 0x000015 R   0x1",
            "      [Requesting program interpreter: /system/bin/linker64]",
            "  LOAD           0x000000 0x0000000000000000 0x0000000000000000 0x000818 0x000818 R   0x4000",
        ])
        dyn = "0x000000006ffffffb (FLAGS_1)            PIE\n 0x0000000000000001 (NEEDED) Shared library: [libdl.so]"
        info = launcher.parse_launcher_elf("Class: ELF64\nType: DYN (Shared object file)\nMachine: AArch64", phdr, dyn)
        self.assertEqual(info["interp"], "/system/bin/linker64")
        self.assertTrue(info["pie"])
        self.assertEqual(info["needed"], ["libdl.so"])
        self.assertEqual(info["load_aligns"], [0x4000])


def _ndk_available() -> bool:
    try:
        launcher.find_clang()
        return True
    except FileNotFoundError:
        return False


@unittest.skipUnless(_ndk_available(), "Android NDK 28.2 not installed")
class LauncherBuildTests(unittest.TestCase):
    def test_builds_deterministic_16kb_pie_launcher(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out1 = Path(tmp) / "a/libhermes_python.so"
            out2 = Path(tmp) / "b/libhermes_python.so"
            r1 = launcher.build_launcher(out1)
            r2 = launcher.build_launcher(out2)
            self.assertEqual(r1["errors"], [])
            self.assertEqual(r1["sha256"], r2["sha256"], "launcher build must be reproducible")
            self.assertTrue(os.access(out1, os.X_OK))
            self.assertNotIn("libpython3.14.so", r1["elf"]["needed"])
            self.assertTrue(all(a >= 0x4000 for a in r1["elf"]["load_aligns"]))
            self.assertNotIn(tmp.encode(), out1.read_bytes(), "no host build paths embedded")


if __name__ == "__main__":
    unittest.main()
