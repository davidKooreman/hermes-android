"""Lockfile, Android wheel tag, licence, and verified Hermes source staging utilities.

Pure Python 3.14 stdlib so Phase A build/verification scripts have zero unpinned
host tool dependencies.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import posixpath
import re
import shutil
import sys
import tarfile
from pathlib import Path
from typing import Iterable, Mapping, Sequence

_COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_EXACT_PIN_RE = re.compile(r"^[A-Za-z0-9_.-]+(?:\[[A-Za-z0-9_,.-]+\])?==[A-Za-z0-9_.+-]+$")
_HASH_OPT_RE = re.compile(r"^--hash=sha256:([0-9a-f]{64})$")
_ANDROID_PLAT_RE = re.compile(r"^android_(\d+)_([a-z0-9_]+)$")
_CP_TAG_RE = re.compile(r"^cp(\d)(\d+)$")
# Core-surface catalogs only (agent.i18n reads <source>/locales/<lang>.yaml for every server-rendered
# label, e.g. gateway.context.category.*); TUI/desktop surfaces (<lang>.tui.yaml, _keys.*.json) are
# client-side catalogs the mobile runtime never renders.
_LOCALE_DATA_DIR = "locales"
# Ares-owned Hermes plugins shipped inside the runtime archive (tools/local_runtime/runtime_archive.py);
# the device installs them under $HERMES_HOME/plugins (ares_local_runtime.mobile_config).
ARES_BUNDLED_PLUGINS_DIR = "ares_plugins"
_CORE_LOCALE_RE = re.compile(r"^[a-z]{2,3}(?:-[a-z]+)?\.yaml$")

# Matches [tool.setuptools.packages.find] in NousResearch/hermes-agent pyproject.toml.
HERMES_RUNTIME_PACKAGES: frozenset[str] = frozenset({
    "agent",
    "tools",
    "hermes_cli",
    "gateway",
    "tui_gateway",
    "cron",
    "acp_adapter",
    "plugins",
    "providers",
    "hermes_platform",
    "hermes_agent",
    "pm",
    "persistence",
    "session_rules",
    "utils",
    "browser",
    "speech",
    "approval",
    "bots",
    "terminal_backends",
})

_DISALLOWED_BINARY_SUFFIXES: frozenset[str] = frozenset({
    ".so",
    ".dylib",
    ".dll",
    ".pyd",
    ".exe",
    ".pyc",
    ".pyo",
})


def _join_continuation_lines(lines: Iterable[str]) -> list[str]:
    joined: list[str] = []
    buf = ""
    for raw in lines:
        line = raw.split("#", 1)[0].strip()
        if not line:
            if buf:
                joined.append(buf.strip())
                buf = ""
            continue
        if line.endswith("\\"):
            buf += " " + line[:-1].strip()
        else:
            buf += " " + line
            joined.append(buf.strip())
            buf = ""
    if buf.strip():
        joined.append(buf.strip())
    return joined


def validate_requirements_lock(lines: Iterable[str]) -> list[str]:
    """Validate that every requirement is exact-pinned, non-VCS, and SHA-256 hashed."""
    errors: list[str] = []
    entries = _join_continuation_lines(lines)
    if not entries:
        return ["requirements lock is empty"]

    for idx, entry in enumerate(entries, start=1):
        tokens = entry.split()
        if not tokens:
            continue
        if tokens[0].startswith("-"):
            errors.append(f"entry {idx}: disallowed pip option in lockfile: {entry}")
            continue
        if "git+" in entry or " @" in entry or "http://" in entry or "https://" in entry:
            errors.append(f"entry {idx}: VCS or direct URL requirement disallowed in Android wheel lock: {entry}")
            continue

        spec = tokens[0]
        opts = tokens[1:]
        if not _EXACT_PIN_RE.fullmatch(spec):
            errors.append(f"entry {idx}: unpinned requirement (exact ==X.Y.Z required): {spec}")

        hashes = [o for o in opts if o.startswith("--hash=")]
        if not hashes:
            errors.append(f"entry {idx}: missing --hash=sha256:... pin for {spec}")
        else:
            for h in hashes:
                if not _HASH_OPT_RE.fullmatch(h):
                    errors.append(f"entry {idx}: invalid sha256 hash option for {spec}: {h}")
        unknown_opts = [o for o in opts if not o.startswith("--hash=")]
        if unknown_opts:
            errors.append(f"entry {idx}: unexpected options for {spec}: {' '.join(unknown_opts)}")
    return errors


def is_wheel_compatible_with_android(
    filename: str,
    *,
    target_python: str = "3.14",
    min_api: int = 24,
    abi: str = "arm64_v8a",
) -> bool:
    """Check PEP 427 + PEP 738 compatibility for a target Android Python/API/ABI."""
    if not filename.endswith(".whl"):
        return False
    stem = filename[:-4]
    parts = stem.split("-")
    if len(parts) < 5:
        return False
    py_tag, abi_tag, plat_tag = parts[-3], parts[-2], parts[-1]

    # Target Python minor (e.g., "3.14" -> (3, 14))
    t_major, t_minor = (int(x) for x in target_python.split(".", 1))
    expected_cp = f"cp{t_major}{t_minor}"

    # Pure Python wheels: py3-none-any or py2.py3-none-any
    py_tags = py_tag.split(".")
    abi_tags = abi_tag.split(".")
    plat_tags = plat_tag.split(".")

    if abi_tag == "none" and "any" in plat_tags:
        return any(t in (f"py{t_major}", expected_cp, f"py{t_major}{t_minor}") for t in py_tags)

    # Native wheel: must match android_<api>_<abi> with wheel_api <= min_api
    plat_ok = False
    for pt in plat_tags:
        m = _ANDROID_PLAT_RE.fullmatch(pt)
        if m and int(m.group(1)) <= min_api and m.group(2) == abi:
            plat_ok = True
            break
    if not plat_ok:
        return False

    # Native wheel Python/ABI compatibility: exact cpXY, abi3 with cp3N <= target, or py3-none-android_*
    if abi_tag == "none":
        return any(t in (f"py{t_major}", expected_cp) for t in py_tags)
    if "abi3" in abi_tags:
        for pt in py_tags:
            m = _CP_TAG_RE.fullmatch(pt)
            if m and int(m.group(1)) == t_major and int(m.group(2)) <= t_minor:
                return True
        return False
    return expected_cp in py_tags and expected_cp in abi_tags


def validate_hermes_lock(data: Mapping[str, object]) -> list[str]:
    """Validate an immutable android/local-runtime/hermes.lock.json structure."""
    errors: list[str] = []
    if data.get("schema") != 1:
        errors.append("schema must equal 1")

    repo = str(data.get("repository", ""))
    if repo != "https://github.com/NousResearch/hermes-agent":
        errors.append(f"unexpected repository: {repo!r}")

    commit = str(data.get("commit", ""))
    if not _COMMIT_RE.fullmatch(commit):
        errors.append(f"commit must be a 40-char lowercase hex SHA, got {commit!r}")

    url = str(data.get("archive_url", ""))
    if not url.startswith("https://") or (commit and commit not in url):
        errors.append(f"archive_url must be HTTPS and pin exact commit {commit!r}, got {url!r}")

    sha = str(data.get("archive_sha256", ""))
    if not _SHA256_RE.fullmatch(sha):
        errors.append(f"archive_sha256 must be a 64-char lowercase hex SHA-256, got {sha!r}")

    if not str(data.get("license", "")).strip():
        errors.append("license is required")
    if not str(data.get("target_python", "")).strip():
        errors.append("target_python is required")
    return errors


def find_copyleft_flags(entries: Sequence[Mapping[str, object]]) -> list[dict[str, str]]:
    """Flag GPL/AGPL (hard review gate) and LGPL/MPL (weak copyleft notice) dependencies."""
    flagged: list[dict[str, str]] = []
    for item in entries:
        name = str(item.get("name", ""))
        combined = " ".join(
            str(item.get(k, "") or "")
            for k in ("license", "license_summary", "license_expression", "bundled_native_license")
        )
        upper = combined.upper()
        # Distinguish LGPL from standalone GPL/AGPL carefully.
        without_lgpl = re.sub(r"\bLGPL(?:V?\d+(?:\.\d+)?)?(?:-[A-Z0-9.-]+)?\b", "", upper)
        has_agpl = bool(re.search(r"\bAGPL", upper))
        has_gpl = bool(re.search(r"\bGPL", without_lgpl))
        has_lgpl = bool(re.search(r"\bLGPL", upper))
        has_mpl = bool(re.search(r"\bMPL", upper))

        if has_agpl or has_gpl:
            flagged.append({"name": name, "severity": "GPL/AGPL_BLOCK", "license": combined.strip()})
        elif has_lgpl or has_mpl:
            flagged.append({"name": name, "severity": "WEAK_COPYLEFT_NOTICE", "license": combined.strip()})
    return flagged


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _is_staged_runtime_member(rel_path: str) -> bool:
    parts = rel_path.split("/")
    if len(parts) == 1:
        name = parts[0]
        return name.endswith(".py") and name not in ("setup.py", "conftest.py")
    top = parts[0]
    if top == _LOCALE_DATA_DIR:
        return len(parts) == 2 and bool(_CORE_LOCALE_RE.fullmatch(parts[1]))
    if top not in HERMES_RUNTIME_PACKAGES and top != ARES_BUNDLED_PLUGINS_DIR:
        return False
    lower = rel_path.lower()
    if any(lower.endswith(ext) for ext in _DISALLOWED_BINARY_SUFFIXES):
        return False
    # Exclude tests/sub-tests inside packages if any, keep Python sources and JSON/YAML package data.
    return lower.endswith((".py", ".json", ".yaml", ".yml", ".txt", ".md"))


def stage_hermes_source(
    archive_path: Path,
    lock_path: Path,
    dest_dir: Path,
    *,
    max_files: int = 50000,
    max_uncompressed_bytes: int = 128 * 1024 * 1024,
) -> int:
    """Verify tarball SHA-256 against lockfile and safely stage Hermes runtime Python source."""
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    errors = validate_hermes_lock(lock)
    if errors:
        raise ValueError(f"invalid hermes lockfile: {'; '.join(errors)}")

    actual_sha = sha256_file(archive_path)
    expected_sha = str(lock["archive_sha256"])
    if actual_sha != expected_sha:
        raise ValueError(f"archive sha256 mismatch: expected {expected_sha}, got {actual_sha}")

    # First pass: validate EVERY member of the archive before writing anything.
    selected: list[tuple[tarfile.TarInfo, str]] = []
    seen_norm: set[str] = set()
    total_bytes = 0

    with tarfile.open(archive_path, "r:gz") as tf:
        members = tf.getmembers()
        if len(members) > max_files:
            raise ValueError(f"archive member count {len(members)} exceeds cap {max_files}")

        for member in members:
            raw_name = member.name
            if raw_name.startswith("/") or "\\" in raw_name:
                raise ValueError(f"unsafe archive member path: {raw_name!r}")
            raw_parts = raw_name.split("/")
            if any(p == ".." for p in raw_parts):
                raise ValueError(f"path traversal in archive member: {raw_name!r}")
            if member.issym() or member.islnk():
                # Strip top dir; reject symlinks/hardlinks anywhere in staged runtime tree or with traversal
                link_target = member.linkname or ""
                if link_target.startswith("/") or ".." in link_target.split("/"):
                    raise ValueError(f"unsafe link target in archive: {raw_name!r} -> {link_target!r}")
                if len(raw_parts) > 1 and _is_staged_runtime_member("/".join(raw_parts[1:])):
                    raise ValueError(f"symlink/hardlink disallowed in runtime source: {raw_name!r}")
                continue
            if not member.isfile():
                continue
            if len(raw_parts) < 2:
                continue
            rel = posixpath.normpath("/".join(raw_parts[1:]))
            if rel in ("", ".") or rel.startswith("..") or rel.startswith("/"):
                raise ValueError(f"unsafe normalized path: {rel!r}")
            if not _is_staged_runtime_member(rel):
                continue
            if rel in seen_norm:
                raise ValueError(f"duplicate normalized member: {rel!r}")
            seen_norm.add(rel)
            total_bytes += member.size
            if total_bytes > max_uncompressed_bytes:
                raise ValueError(f"staged uncompressed size exceeds cap {max_uncompressed_bytes}")
            selected.append((member, rel))

        # Write atomically into a fresh destination directory
        if dest_dir.exists():
            shutil.rmtree(dest_dir)
        dest_dir.mkdir(parents=True, exist_ok=True)
        resolved_dest = dest_dir.resolve()

        for member, rel in selected:
            out_path = (dest_dir / rel).resolve()
            if not out_path.is_relative_to(resolved_dest):
                raise ValueError(f"escaped destination directory: {rel!r}")
            out_path.parent.mkdir(parents=True, exist_ok=True)
            src = tf.extractfile(member)
            if src is None:
                continue
            with src, out_path.open("wb") as dst:
                shutil.copyfileobj(src, dst)

    return len(selected)


def bundle_hermes_worktree(
    source_dir: Path,
    output_archive: Path,
    *,
    commit: str,
    branch: str = "",
) -> dict[str, object]:
    """Deterministically archive verified runtime Python/data files from a local Hermes worktree."""
    src_root = source_dir.resolve()
    if not (src_root / "run_agent.py").is_file():
        raise ValueError(f"Not a Hermes worktree (missing run_agent.py): {src_root}")

    selected: list[tuple[str, Path]] = []
    for root, dirs, files in os.walk(src_root):
        rel_dir = Path(root).relative_to(src_root)
        # Prune non-runtime top-level dirs and __pycache__ / .git immediately.
        if rel_dir == Path("."):
            dirs[:] = sorted(d for d in dirs if d in HERMES_RUNTIME_PACKAGES or d in (
                _LOCALE_DATA_DIR, ARES_BUNDLED_PLUGINS_DIR))
        else:
            dirs[:] = sorted(d for d in dirs if d != "__pycache__" and not d.startswith("."))

        for fname in sorted(files):
            full = Path(root) / fname
            if full.is_symlink():
                continue
            rel = (rel_dir / fname).as_posix() if rel_dir != Path(".") else fname
            if _is_staged_runtime_member(rel):
                selected.append((rel, full))

    output_archive.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(output_archive, "w:gz") as tf:
        for rel, full in sorted(selected, key=lambda x: x[0]):
            data = full.read_bytes()
            ti = tarfile.TarInfo(name=rel)
            ti.size = len(data)
            ti.mode = 0o644
            ti.mtime = 0
            tf.addfile(ti, io.BytesIO(data))

    return {
        "commit": commit,
        "branch": branch,
        "file_count": len(selected),
        "archive_name": output_archive.name,
        "archive_bytes": output_archive.stat().st_size,
        "archive_sha256": sha256_file(output_archive),
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate local-runtime lockfiles and stage Hermes source.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_val = sub.add_parser("validate-lock")
    p_val.add_argument("--hermes-lock", type=Path, required=True)
    p_val.add_argument("--requirements-lock", type=Path)

    p_stage = sub.add_parser("stage-hermes")
    p_stage.add_argument("--archive", type=Path, required=True)
    p_stage.add_argument("--hermes-lock", type=Path, required=True)
    p_stage.add_argument("--output", type=Path, required=True)

    p_bundle = sub.add_parser("bundle-hermes-worktree")
    p_bundle.add_argument("--source-dir", type=Path, required=True)
    p_bundle.add_argument("--output-archive", type=Path, required=True)
    p_bundle.add_argument("--manifest-out", type=Path, required=True)
    p_bundle.add_argument("--commit", required=True)
    p_bundle.add_argument("--branch", default="")

    args = parser.parse_args(argv)
    if args.cmd == "validate-lock":
        lock_data = json.loads(args.hermes_lock.read_text(encoding="utf-8"))
        errs = validate_hermes_lock(lock_data)
        if args.requirements_lock:
            errs.extend(validate_requirements_lock(args.requirements_lock.read_text(encoding="utf-8").splitlines()))
        if errs:
            for e in errs:
                print(f"ERROR: {e}", file=sys.stderr)
            return 1
        print("OK: lock validation passed")
        return 0

    if args.cmd == "stage-hermes":
        count = stage_hermes_source(args.archive, args.hermes_lock, args.output)
        print(f"OK: staged {count} verified Hermes runtime files to {args.output}")
        return 0

    if args.cmd == "bundle-hermes-worktree":
        manifest = bundle_hermes_worktree(
            args.source_dir,
            args.output_archive,
            commit=args.commit,
            branch=args.branch,
        )
        args.manifest_out.parent.mkdir(parents=True, exist_ok=True)
        args.manifest_out.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(
            f"OK: bundled {manifest['file_count']} Hermes runtime files -> {args.output_archive} "
            f"({manifest['archive_bytes']} B, sha256={manifest['archive_sha256']})"
        )
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
