"""Reproducible, hash-verified input preparer for the optional Android local-runtime module.

Stages verified native wheels, libares_llama.so, Hermes fork source snapshot (.tgz + manifest),
and third-party licence notices into a build-output directory without embedding host-specific
absolute paths in Gradle or committing generated binaries/models to git.

Cache sources can be provided via ``--cache-dir`` or the ``ARES_LOCAL_RUNTIME_CACHE`` environment
variable (read-only). Never stages any ``.gguf`` model weights into APK assets.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
from pathlib import Path
from typing import Any, Mapping, Sequence

from tools.local_runtime import probe_lock

REQUIRED_NOTICE_FILES: tuple[str, ...] = (
    "third_party/local-runtime-notice.md",
    "third_party/licenses/hermes-agent-MIT.txt",
    "third_party/licenses/llama.cpp-MIT.txt",
    "third_party/licenses/chaquopy-MIT.txt",
    "third_party/licenses/Apache-2.0.txt",
)


def _verify_file(path: Path, *, expected_sha256: str, expected_bytes: int | None = None) -> dict[str, Any]:
    if not path.is_file():
        raise FileNotFoundError(f"Required local-runtime artifact missing: {path}")
    actual_bytes = path.stat().st_size
    if expected_bytes is not None and actual_bytes != expected_bytes:
        raise ValueError(
            f"Size mismatch for {path.name}: expected {expected_bytes} bytes, got {actual_bytes}"
        )
    actual_sha = probe_lock.sha256_file(path)
    if actual_sha != expected_sha256:
        raise ValueError(
            f"SHA-256 mismatch for {path.name}: expected {expected_sha256}, got {actual_sha}"
        )
    return {"path": str(path), "bytes": actual_bytes, "sha256": actual_sha}


def _find_candidate(candidates: Sequence[Path]) -> Path | None:
    for cand in candidates:
        if cand.is_file():
            return cand
    return None


def _copy_if_different(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists() and src.resolve() == dst.resolve():
        return
    if dst.is_file() and dst.stat().st_size == src.stat().st_size:
        if probe_lock.sha256_file(dst) == probe_lock.sha256_file(src):
            return
    shutil.copy2(src, dst)


def validate_runtime_artifacts_lock(data: Mapping[str, Any]) -> list[str]:
    """Validate android/local-runtime/runtime-artifacts.lock.json schema and pins."""
    errors: list[str] = []
    if data.get("schema") != 1:
        errors.append("schema must equal 1")

    hermes = data.get("hermes_fork")
    if not isinstance(hermes, Mapping):
        errors.append("hermes_fork section missing")
    else:
        for key in ("upstream_base_commit", "fork_commit"):
            val = str(hermes.get(key, ""))
            if len(val) != 40 or any(c not in "0123456789abcdef" for c in val):
                errors.append(f"hermes_fork.{key} must be 40-char lowercase hex SHA")
        sha = str(hermes.get("archive_sha256", ""))
        if len(sha) != 64 or any(c not in "0123456789abcdef" for c in sha):
            errors.append("hermes_fork.archive_sha256 must be 64-char lowercase hex SHA-256")
        if str(hermes.get("archive_name", "")) != "hermes-mobile-runtime.tgz":
            errors.append("hermes_fork.archive_name must be hermes-mobile-runtime.tgz")

    llama = data.get("llama_jni")
    if not isinstance(llama, Mapping):
        errors.append("llama_jni section missing")
    else:
        if str(llama.get("abi", "")) != "arm64-v8a":
            errors.append("llama_jni.abi must be arm64-v8a")
        if str(llama.get("library_name", "")) != "libares_llama.so":
            errors.append("llama_jni.library_name must be libares_llama.so")
        sha = str(llama.get("sha256", ""))
        if len(sha) != 64 or any(c not in "0123456789abcdef" for c in sha):
            errors.append("llama_jni.sha256 must be 64-char lowercase hex SHA-256")

    wheels = data.get("native_wheels")
    if not isinstance(wheels, list) or not wheels:
        errors.append("native_wheels must be a non-empty list")
    else:
        for idx, whl in enumerate(wheels):
            if not isinstance(whl, Mapping):
                errors.append(f"native_wheels[{idx}] must be an object")
                continue
            fname = str(whl.get("filename", ""))
            if not fname.endswith("-android_24_arm64_v8a.whl"):
                errors.append(f"native_wheels[{idx}] must target android_24_arm64_v8a: {fname!r}")
            sha = str(whl.get("sha256", ""))
            if len(sha) != 64 or any(c not in "0123456789abcdef" for c in sha):
                errors.append(f"native_wheels[{idx}].sha256 must be 64-char hex")

    return errors


def stage_python_launcher(output_dir: Path, *, abi: str = "arm64-v8a") -> dict[str, Any]:
    """Build ``<output>/python-launcher/<abi>/libhermes_python.so`` and fail closed on audit errors."""
    from tools.local_runtime import android_python_launcher

    out = output_dir / "python-launcher" / abi / android_python_launcher.LAUNCHER_NAME
    report = android_python_launcher.build_launcher(out)
    if report["errors"]:
        raise RuntimeError(f"libhermes_python.so failed ELF audit: {report['errors']}")
    return {k: report[k] for k in ("path", "bytes", "sha256", "source_sha256", "ndk_version")}


def prepare_local_runtime_inputs(
    *,
    repo_root: Path,
    output_dir: Path,
    cache_dir: Path | None = None,
    hermes_repo: Path | None = None,
) -> dict[str, Any]:
    """Verify and stage all local-runtime build inputs into ``output_dir``."""
    lock_path = repo_root / "android/local-runtime/runtime-artifacts.lock.json"
    lock_data = json.loads(lock_path.read_text(encoding="utf-8"))
    errors = validate_runtime_artifacts_lock(lock_data)
    if errors:
        raise ValueError(f"Invalid runtime-artifacts.lock.json: {'; '.join(errors)}")

    req_lock_path = repo_root / "android/local-runtime/requirements-hermes-mobile-android-314.lock"
    req_lines = req_lock_path.read_text(encoding="utf-8").splitlines()
    req_errors = probe_lock.validate_requirements_lock(req_lines)
    if req_errors:
        raise ValueError(f"Invalid mobile requirements lock: {'; '.join(req_errors)}")

    search_roots: list[Path] = [output_dir]
    if cache_dir is not None:
        search_roots.append(cache_dir)

    # 1. Stage and verify cross-compiled Android ARM64 cp314 wheels
    wheels_out = output_dir / "wheels"
    wheels_out.mkdir(parents=True, exist_ok=True)
    staged_wheels: list[dict[str, Any]] = []
    for whl in lock_data["native_wheels"]:
        fname = str(whl["filename"])
        expected_sha = str(whl["sha256"])
        expected_bytes = int(whl["bytes"])
        src = _find_candidate([root / "wheels" / fname for root in search_roots])
        if src is None:
            raise FileNotFoundError(
                f"Missing verified native wheel {fname}. Supply --cache-dir or "
                f"ARES_LOCAL_RUNTIME_CACHE pointing to a verified local-runtime build cache."
            )
        _verify_file(src, expected_sha256=expected_sha, expected_bytes=expected_bytes)
        dst = wheels_out / fname
        _copy_if_different(src, dst)
        staged_wheels.append(_verify_file(dst, expected_sha256=expected_sha, expected_bytes=expected_bytes))

    # 2. Stage and verify libares_llama.so
    llama_cfg = lock_data["llama_jni"]
    abi = str(llama_cfg["abi"])
    lib_name = str(llama_cfg["library_name"])
    llama_src = _find_candidate([root / "llama-jni" / abi / lib_name for root in search_roots])
    if llama_src is None:
        raise FileNotFoundError(
            f"Missing verified {lib_name}. Build via tools/local_runtime/android_llama.py or "
            f"supply --cache-dir / ARES_LOCAL_RUNTIME_CACHE."
        )
    _verify_file(llama_src, expected_sha256=str(llama_cfg["sha256"]), expected_bytes=int(llama_cfg["bytes"]))
    llama_dst = output_dir / "llama-jni" / abi / lib_name
    _copy_if_different(llama_src, llama_dst)
    staged_llama = _verify_file(
        llama_dst,
        expected_sha256=str(llama_cfg["sha256"]),
        expected_bytes=int(llama_cfg["bytes"]),
    )

    # 3. Stage and verify Hermes fork source snapshot (.tgz + manifest)
    hermes_cfg = lock_data["hermes_fork"]
    archive_name = str(hermes_cfg["archive_name"])
    assets_out = output_dir / "assets/local-runtime"
    assets_out.mkdir(parents=True, exist_ok=True)
    archive_dst = assets_out / archive_name

    archive_src = _find_candidate(
        [
            *(root / "assets/local-runtime" / archive_name for root in search_roots),
            *(root / "probe-assets" / archive_name for root in search_roots),
        ]
    )
    if archive_src is None and hermes_repo is not None and hermes_repo.is_dir():
        # Build the exact locked commit from the fork's git objects (never its dirty worktree);
        # the result is still verified against the lock below.
        from tools.local_runtime import runtime_archive

        built = runtime_archive.build_runtime_archive(
            hermes_repo,
            str(hermes_cfg["fork_commit"]),
            output_dir / "runtime-archive-build",
            branch=str(hermes_cfg.get("fork_branch", "")),
        )
        archive_src = Path(built["archive_path"])
    if archive_src is None:
        raise FileNotFoundError(
            f"Missing verified {archive_name} (fork {hermes_cfg['fork_commit']}). "
            f"Supply --cache-dir / ARES_LOCAL_RUNTIME_CACHE or --hermes-repo."
        )
    _verify_file(
        archive_src,
        expected_sha256=str(hermes_cfg["archive_sha256"]),
        expected_bytes=int(hermes_cfg["archive_bytes"]),
    )
    _copy_if_different(archive_src, archive_dst)
    staged_archive = _verify_file(
        archive_dst,
        expected_sha256=str(hermes_cfg["archive_sha256"]),
        expected_bytes=int(hermes_cfg["archive_bytes"]),
    )

    manifest_payload = {
        "commit": str(hermes_cfg["fork_commit"]),
        "upstream_base_commit": str(hermes_cfg["upstream_base_commit"]),
        "branch": str(hermes_cfg["fork_branch"]),
        "published_upstream": bool(hermes_cfg.get("published_upstream", False)),
        "file_count": int(hermes_cfg["file_count"]),
        "archive_name": archive_name,
        "archive_bytes": int(hermes_cfg["archive_bytes"]),
        "archive_sha256": str(hermes_cfg["archive_sha256"]),
    }
    manifest_dst = assets_out / "hermes-mobile-runtime.manifest.json"
    manifest_dst.write_text(json.dumps(manifest_payload, indent=2) + "\n", encoding="utf-8")

    # 4. Stage source licence notices into APK assets
    notices_out = assets_out / "notices"
    notices_out.mkdir(parents=True, exist_ok=True)
    staged_notices: list[str] = []
    for rel in REQUIRED_NOTICE_FILES:
        src_notice = repo_root / rel
        if not src_notice.is_file():
            raise FileNotFoundError(f"Required licence notice file missing: {src_notice}")
        dst_notice = notices_out / src_notice.name
        _copy_if_different(src_notice, dst_notice)
        staged_notices.append(dst_notice.name)

    # 5. Build the executable python3 launcher into its own jniLibs root (lands in nativeLibraryDir,
    #    the only place Android lets the app execve). Built from tracked source with the pinned NDK.
    staged_launcher = stage_python_launcher(output_dir)

    # 6. Guardrail: never allow any .gguf model weights inside staged APK assets
    ggufs = list(assets_out.rglob("*.gguf"))
    if ggufs:
        raise RuntimeError(f"GGUF model files are forbidden in APK assets: {ggufs}")

    summary = {
        "ok": True,
        "output_dir": str(output_dir),
        "wheels": staged_wheels,
        "llama_jni": staged_llama,
        "hermes_snapshot": {
            **manifest_payload,
            "path": staged_archive["path"],
        },
        "notices": staged_notices,
        "python_launcher": staged_launcher,
    }
    (output_dir / "prepared-manifest.json").write_text(
        json.dumps(summary, indent=2) + "\n",
        encoding="utf-8",
    )
    return summary


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify and stage optional Android local-runtime build inputs."
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parents[2],
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Destination directory (e.g. build/local-runtime/staged)",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=None,
        help="Optional read-only cache directory (or set ARES_LOCAL_RUNTIME_CACHE)",
    )
    parser.add_argument(
        "--hermes-repo",
        type=Path,
        default=None,
        help="Optional local hermes-ares-runtime checkout to bundle if snapshot absent",
    )
    args = parser.parse_args(argv)

    env_cache = os.environ.get("ARES_LOCAL_RUNTIME_CACHE", "").strip()
    cache_dir = args.cache_dir or (Path(env_cache) if env_cache else None)
    env_hermes = os.environ.get("ARES_LOCAL_HERMES_REPO", "").strip()
    hermes_repo = args.hermes_repo or (Path(env_hermes) if env_hermes else None)

    summary = prepare_local_runtime_inputs(
        repo_root=args.repo_root.resolve(),
        output_dir=args.output.resolve(),
        cache_dir=cache_dir.resolve() if cache_dir else None,
        hermes_repo=hermes_repo.resolve() if hermes_repo else None,
    )
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
