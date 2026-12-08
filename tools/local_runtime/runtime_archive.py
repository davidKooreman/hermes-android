"""Build the bundled Hermes runtime archive from ANY fork commit (default pin stays in the lock).

    env -u PYTHONPATH python3.14 -m tools.local_runtime.runtime_archive \\
        --fork-repo /path/to/hermes-fork --commit <sha-or-ref> [--branch NAME] \\
        --output-dir build/runtime-refresh/<run> [--update-pins]

Steps: ``git archive <commit>`` (exact committed tree, never the dirty worktree) -> the production
``probe_lock.bundle_hermes_worktree`` runtime filter -> gzip header MTIME normalised to 0 (so two runs
are byte-identical) -> ``hermes-mobile-runtime.manifest.json``. ``--update-pins`` rewrites
``android/local-runtime/runtime-artifacts.lock.json`` (hermes_fork) and the fork constants in
``LocalRuntimeCatalog.kt``; then point ``ARES_LOCAL_RUNTIME_CACHE`` at a cache whose
``assets/local-runtime/`` holds the new archive (the preparer re-verifies it against the lock).
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import re
import subprocess
import tarfile
import tempfile
from pathlib import Path
from typing import Any, Sequence

from tools.local_runtime import probe_lock

ARCHIVE_NAME = "hermes-mobile-runtime.tgz"
MANIFEST_NAME = "hermes-mobile-runtime.manifest.json"
REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_LOCK = REPO_ROOT / "android/local-runtime/runtime-artifacts.lock.json"
DEFAULT_CATALOG = (REPO_ROOT / "android/local-runtime-android/src/main/kotlin/com/hermesagent/ares/localruntime/"
                   "LocalRuntimeCatalog.kt")
# Ares-owned Hermes plugins bundled into every runtime archive at ``ares_plugins/<name>/``.
PLUGINS_ROOT = REPO_ROOT / "hermes_plugins"
BUNDLED_PLUGINS: tuple[str, ...] = ("ares_phone",)


def _plugin_files(src: Path) -> list[Path]:
    return sorted(p for p in Path(src).rglob("*")
                  if p.is_file() and not p.is_symlink() and "__pycache__" not in p.parts
                  and probe_lock._is_staged_runtime_member(
                      f"{probe_lock.ARES_BUNDLED_PLUGINS_DIR}/x/{p.relative_to(src).as_posix()}"))


def plugin_tree_digest(src: Path) -> str:
    """SHA-256 over (relative path, bytes) of a plugin's shipped files (same rule as the device copy)."""
    h = hashlib.sha256()
    for p in _plugin_files(Path(src)):
        rel = p.relative_to(src).as_posix().encode()
        data = p.read_bytes()
        h.update(len(rel).to_bytes(4, "big") + rel + len(data).to_bytes(8, "big") + data)
    return h.hexdigest()


def _add_bundled_plugins(tree: Path, plugins_root: Path, names: Sequence[str]) -> dict[str, str]:
    digests: dict[str, str] = {}
    for name in names:
        src = Path(plugins_root) / name
        if not (src / "plugin.yaml").is_file():
            raise FileNotFoundError(f"Bundled plugin {name!r} missing plugin.yaml under {plugins_root}")
        dest = tree / probe_lock.ARES_BUNDLED_PLUGINS_DIR / name
        for f in _plugin_files(src):
            out = dest / f.relative_to(src)
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(f.read_bytes())
        digests[name] = plugin_tree_digest(src)
    return digests


def _git(repo: Path, *args: str, binary: bool = False):
    out = subprocess.check_output(["git", "-C", str(repo), *args])
    return out if binary else out.decode().strip()


def normalise_gzip_mtime(path: Path, mtime: int = 0) -> None:
    """Rewrite only the 4-byte gzip header MTIME (no FHCRC is written by tarfile/gzip)."""
    data = bytearray(path.read_bytes())
    if data[:2] != b"\x1f\x8b":
        raise ValueError(f"Not a gzip file: {path}")
    if data[3] & 0x02:
        raise ValueError("gzip FHCRC set; refusing to patch header in place")
    data[4:8] = int(mtime).to_bytes(4, "little")
    path.write_bytes(bytes(data))


def build_runtime_archive(fork_repo: Path, commit: str, output_dir: Path, *, branch: str = "",
                          plugins_root: Path = PLUGINS_ROOT,
                          plugins: Sequence[str] = BUNDLED_PLUGINS) -> dict[str, Any]:
    fork_repo = Path(fork_repo)
    full = _git(fork_repo, "rev-parse", "--verify", f"{commit}^{{commit}}")
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    archive = output_dir / ARCHIVE_NAME
    with tempfile.TemporaryDirectory(prefix="hermes-src-") as tmp:
        tar_bytes = _git(fork_repo, "archive", "--format=tar", full, binary=True)
        with tarfile.open(fileobj=io.BytesIO(tar_bytes)) as tf:
            tf.extractall(tmp, filter="data")
        plugin_digests = _add_bundled_plugins(Path(tmp), plugins_root, plugins)
        bundled = probe_lock.bundle_hermes_worktree(Path(tmp), archive, commit=full, branch=branch)
    normalise_gzip_mtime(archive, 0)
    manifest = {
        "commit": full,
        "branch": branch,
        "file_count": int(bundled["file_count"]),
        "archive_name": ARCHIVE_NAME,
        "archive_bytes": archive.stat().st_size,
        "archive_sha256": probe_lock.sha256_file(archive),
        "bundled_plugins": plugin_digests,
    }
    manifest_path = output_dir / MANIFEST_NAME
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return {**manifest, "archive_path": str(archive), "manifest_path": str(manifest_path)}


def update_pins(built: dict[str, Any], *, lock_path: Path = DEFAULT_LOCK, catalog_path: Path = DEFAULT_CATALOG) -> None:
    data = json.loads(Path(lock_path).read_text(encoding="utf-8"))
    fork = data["hermes_fork"]
    fork["fork_commit"] = built["commit"]
    if built.get("branch"):
        fork["fork_branch"] = built["branch"]
    fork["archive_bytes"] = int(built["archive_bytes"])
    fork["archive_sha256"] = built["archive_sha256"]
    fork["file_count"] = int(built["file_count"])
    fork["bundled_plugins"] = dict(built.get("bundled_plugins") or {})
    Path(lock_path).write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")

    kt = Path(catalog_path).read_text(encoding="utf-8")
    kt = re.sub(r'(HERMES_FORK_COMMIT = )"[0-9a-f]{40}"', rf'\1"{built["commit"]}"', kt)
    kt = re.sub(r'(HERMES_FORK_SHORT = )"[0-9a-f]+"', rf'\1"{built["commit"][:8]}"', kt)
    if built.get("branch"):
        kt = re.sub(r'(HERMES_FORK_BRANCH = )"[^"]*"', rf'\1"{built["branch"]}"', kt)
    Path(catalog_path).write_text(kt, encoding="utf-8")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--fork-repo", type=Path, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--branch", default="")
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--update-pins", action="store_true")
    args = parser.parse_args(argv)
    built = build_runtime_archive(args.fork_repo, args.commit, args.output_dir, branch=args.branch)
    if args.update_pins:
        update_pins(built)
    print(json.dumps(built, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
