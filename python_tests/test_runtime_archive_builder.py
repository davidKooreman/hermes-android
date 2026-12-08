"""Runtime archive builder: any Hermes fork commit -> deterministic .tgz + manifest (+ optional pin update)."""

from __future__ import annotations

import gzip
import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.local_runtime import runtime_archive  # noqa: E402


def _git(repo: Path, *args: str) -> str:
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True,
                                   env={"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                                        "GIT_COMMITTER_EMAIL": "t@t", "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
                                        "HOME": str(repo)}).strip()


def _fake_fork(root: Path) -> tuple[Path, str, str]:
    repo = root / "fork"
    (repo / "agent").mkdir(parents=True)
    (repo / "locales").mkdir()
    (repo / "run_agent.py").write_text("print('agent')\n")
    (repo / "agent/__init__.py").write_text("")
    (repo / "agent/core.py").write_text("X = 1\n")
    (repo / "locales/en.yaml").write_text("a: b\n")
    (repo / "tests").mkdir()
    (repo / "tests/test_x.py").write_text("")
    _git(repo, "init", "-q", "-b", "main")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "-m", "one")
    c1 = _git(repo, "rev-parse", "HEAD")
    (repo / "agent/core.py").write_text("X = 2\n")
    (repo / "agent/untracked_local_edit.py").write_text("dirty\n")
    _git(repo, "add", "agent/core.py")
    _git(repo, "commit", "-q", "-m", "two")
    c2 = _git(repo, "rev-parse", "HEAD")
    return repo, c1, c2


class RuntimeArchiveBuilderTests(unittest.TestCase):
    def test_builds_exact_commit_deterministically_with_zero_gzip_mtime(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo, c1, c2 = _fake_fork(root)
            a = runtime_archive.build_runtime_archive(repo, c1, root / "out1", branch="feat/x")
            b = runtime_archive.build_runtime_archive(repo, c1, root / "out2", branch="feat/x")
            self.assertEqual(a["archive_sha256"], b["archive_sha256"])
            self.assertEqual(a["commit"], c1)
            archive = Path(a["archive_path"])
            self.assertEqual(archive.name, "hermes-mobile-runtime.tgz")
            raw = archive.read_bytes()
            self.assertEqual(raw[4:8], b"\x00\x00\x00\x00", "gzip MTIME must be normalised to 0")
            with tarfile.open(archive) as tf:
                names = tf.getnames()
                core = tf.extractfile("agent/core.py").read()
            self.assertEqual(core, b"X = 1\n", "must archive the requested commit, not the worktree")
            self.assertIn("locales/en.yaml", names)
            self.assertNotIn("tests/test_x.py", names)
            self.assertNotIn("agent/untracked_local_edit.py", names)
            manifest = json.loads(Path(a["manifest_path"]).read_text())
            self.assertEqual(manifest["archive_sha256"], a["archive_sha256"])
            self.assertEqual(manifest["commit"], c1)
            with gzip.open(archive) as g:
                g.read()

            c = runtime_archive.build_runtime_archive(repo, c2[:12], root / "out3")
            self.assertEqual(c["commit"], c2, "short refs resolve to the full SHA")
            self.assertNotEqual(c["archive_sha256"], a["archive_sha256"])

    def test_update_pins_rewrites_lock_and_catalog(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo, c1, _ = _fake_fork(root)
            built = runtime_archive.build_runtime_archive(repo, c1, root / "out", branch="feat/y")
            lock = root / "runtime-artifacts.lock.json"
            lock.write_text((REPO_ROOT / "android/local-runtime/runtime-artifacts.lock.json").read_text())
            catalog = root / "LocalRuntimeCatalog.kt"
            catalog.write_text((REPO_ROOT / "android/local-runtime-android/src/main/kotlin/com/hermesagent/ares/"
                                "localruntime/LocalRuntimeCatalog.kt").read_text())
            runtime_archive.update_pins(built, lock_path=lock, catalog_path=catalog)
            data = json.loads(lock.read_text())
            fork = data["hermes_fork"]
            self.assertEqual(fork["fork_commit"], c1)
            self.assertEqual(fork["fork_branch"], "feat/y")
            self.assertEqual(fork["archive_sha256"], built["archive_sha256"])
            self.assertEqual(fork["archive_bytes"], built["archive_bytes"])
            self.assertEqual(fork["file_count"], built["file_count"])
            kt = catalog.read_text()
            self.assertIn(f'HERMES_FORK_COMMIT = "{c1}"', kt)
            self.assertIn(f'HERMES_FORK_SHORT = "{c1[:8]}"', kt)
            self.assertIn('HERMES_FORK_BRANCH = "feat/y"', kt)


if __name__ == "__main__":
    unittest.main()
