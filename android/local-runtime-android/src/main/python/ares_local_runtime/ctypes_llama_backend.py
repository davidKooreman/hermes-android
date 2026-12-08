"""ctypes adapter for the AresLlama C ABI (iOS / macOS host), mirroring ``JniLlamaBackend``.

On Android the loopback server drives llama.cpp through Chaquopy JNI
(``local_llama_server.JniLlamaBackend``). On iOS the same engine is compiled
into ``AresLlama.framework`` (or ``libares_llama.dylib`` on a macOS host) with a
plain C ABI (``tools/local_runtime/ios/llama/ares_llama.h``); this module binds
it with :mod:`ctypes` and exposes the identical method surface so
``LocalLlamaHttpServer`` is unchanged (Bearer auth, 409 busy and cancellation
semantics stay in Python).

Memory contract: every ``char *`` returned by the library is malloc'd and is
released here with ``ares_llama_free`` immediately after copying. The library
is opened lazily on first use, so importing this module never dlopens anything.
"""

from __future__ import annotations

import ctypes
import json
import os
import threading
from typing import Any

LIBRARY_ENV = "ARES_LLAMA_LIBRARY"
GPU_LAYERS_ENV = "ARES_LLAMA_GPU_LAYERS"

_lib_cache: dict[str, ctypes.CDLL] = {}
_lib_cache_lock = threading.Lock()


def _encode(value: str | bytes | None) -> bytes:
    if value is None:
        return b""
    if isinstance(value, bytes):
        return value
    # Standard UTF-8 (surrogates rejected), NUL bytes would truncate the C string.
    encoded = str(value).encode("utf-8")
    if b"\x00" in encoded:
        raise ValueError("strings passed to AresLlama must not contain NUL bytes")
    return encoded


def _configure(lib: ctypes.CDLL) -> ctypes.CDLL:
    c_char_p, c_int32, c_float, c_void_p = ctypes.c_char_p, ctypes.c_int32, ctypes.c_float, ctypes.c_void_p
    signatures: dict[str, tuple[Any, list[Any]]] = {
        "ares_llama_init": (c_void_p, []),
        "ares_llama_load_model": (c_void_p, [c_char_p, c_char_p, c_int32, c_int32, c_int32, c_int32]),
        "ares_llama_model_info": (c_void_p, []),
        "ares_llama_format_chat": (c_void_p, [c_char_p, c_int32]),
        "ares_llama_begin_generation": (
            c_void_p,
            [c_char_p, c_int32, c_int32, c_float, c_float, c_int32, c_int32, c_char_p],
        ),
        "ares_llama_next_delta": (c_void_p, []),
        "ares_llama_end_generation": (c_void_p, []),
        "ares_llama_cancel": (None, []),
        "ares_llama_unload": (c_void_p, []),
        "ares_llama_free": (None, [c_void_p]),
        "ares_llama_build_info": (c_char_p, []),  # static string, never freed
    }
    for name, (restype, argtypes) in signatures.items():
        fn = getattr(lib, name)
        fn.restype = restype
        fn.argtypes = argtypes
    return lib


def load_library(library_path: str) -> ctypes.CDLL:
    """dlopen (once per path) and type the AresLlama C ABI."""
    with _lib_cache_lock:
        lib = _lib_cache.get(library_path)
        if lib is None:
            lib = _configure(ctypes.CDLL(library_path, mode=getattr(ctypes, "RTLD_LOCAL", 0)))
            _lib_cache[library_path] = lib
        return lib


class CtypesLlamaBackend:
    """In-process adapter calling the AresLlama C ABI; same surface as ``JniLlamaBackend``."""

    def __init__(self, library_path: str | None = None, n_gpu_layers: int | None = None) -> None:
        path = library_path or os.environ.get(LIBRARY_ENV, "")
        if not path:
            raise ValueError(f"AresLlama library path not given and ${LIBRARY_ENV} is unset")
        self.library_path = path
        if n_gpu_layers is None:
            raw = os.environ.get(GPU_LAYERS_ENV, "").strip()
            n_gpu_layers = int(raw) if raw else 0
        self.n_gpu_layers = int(n_gpu_layers)
        self._lib: ctypes.CDLL | None = None

    # -- plumbing -----------------------------------------------------------------
    @property
    def lib(self) -> ctypes.CDLL:
        if self._lib is None:
            self._lib = load_library(self.library_path)
        return self._lib

    def _take(self, ptr: int | None) -> dict[str, Any]:
        """Copy a malloc'd JSON C string, free it, and parse it."""
        if not ptr:
            return {"ok": False, "error_code": "native_null", "error": "AresLlama returned NULL"}
        try:
            raw = ctypes.string_at(ptr)
        finally:
            self.lib.ares_llama_free(ptr)
        return json.loads(raw.decode("utf-8"))

    # -- engine API (mirrors JniLlamaBackend) -------------------------------------------
    def build_info(self) -> dict[str, Any]:
        raw = self.lib.ares_llama_build_info()
        return json.loads(raw.decode("utf-8")) if raw else {}

    def init(self) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_init())

    def load_model(
        self,
        model_path: str,
        *,
        draft_model_path: str = "",
        n_ctx: int = 2048,
        n_batch: int = 256,
        n_threads: int = 2,
        n_gpu_layers: int | None = None,
    ) -> dict[str, Any]:
        layers = self.n_gpu_layers if n_gpu_layers is None else int(n_gpu_layers)
        return self._take(self.lib.ares_llama_load_model(
            _encode(model_path),
            _encode(draft_model_path),
            int(n_ctx),
            int(n_batch),
            int(n_threads),
            layers,
        ))

    def model_info(self) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_model_info())

    def format_chat(self, messages_json: str, *, enable_thinking: bool = False) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_format_chat(_encode(messages_json), 1 if enable_thinking else 0))

    def begin_generation(
        self,
        messages_json: str,
        *,
        max_tokens: int,
        output_reserve: int,
        temperature: float,
        top_p: float,
        enable_thinking: bool,
        seed: int,
        stops_json: str,
    ) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_begin_generation(
            _encode(messages_json),
            int(max_tokens),
            int(output_reserve),
            float(temperature),
            float(top_p),
            1 if enable_thinking else 0,
            int(seed),
            _encode(stops_json),
        ))

    def next_delta(self) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_next_delta())

    def end_generation(self) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_end_generation())

    def cancel(self) -> None:
        self.lib.ares_llama_cancel()

    def unload(self) -> dict[str, Any]:
        return self._take(self.lib.ares_llama_unload())
