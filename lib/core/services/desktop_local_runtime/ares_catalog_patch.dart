// The block Ares appends to its private Hermes checkout's
// hermes_cli/local_runtime/catalog.py (desktop only). Kept in Dart rather than
// as a bundled asset: App Store export sniffs bundled files and refuses this
// Python text inside the app as unsigned code, whatever its extension.
const String aresCatalogPatch = r'''
# >>> ares-local-catalog v2 >>>
# Added by Ares to its private Hermes copy and re-added after every install or update; Ares
# removes it before running the Hermes installer. With ARES_LOCAL_CATALOG naming a catalog file,
# that file replaces the built-in catalog (packaged and refreshed alike), its sampling outranks the
# GGUF's own, DeepSeek V4.1's Engram table counts as read from disk, and ternary GGUFs can be sized. Without the variable, or
# if anything here fails, Hermes runs unchanged.
def _ares_install_local_catalog():
    import os as _ares_os

    path = _ares_os.environ.get("ARES_LOCAL_CATALOG", "").strip()
    if not path:
        return
    original_load = _load_catalog

    def _ares_entries():
        try:
            with open(path, encoding="utf-8-sig") as fh:
                return original_load(json.load(fh))
        except Exception as exc:  # noqa: BLE001 - any failure keeps Hermes's own catalog
            logger.warning("Ares local catalog skipped: %s", exc)
            return None

    def _ares_load_catalog(doc):
        entries = _ares_entries()
        return entries if entries is not None else original_load(doc)

    entries = _ares_entries()
    if entries is None:
        return
    globals()["_load_catalog"] = _ares_load_catalog
    globals()["CATALOG"] = entries
    ids = frozenset(entry.id for entry in entries)

    from pathlib import Path as _AresPath

    from hermes_cli.local_runtime import gguf as _ares_gguf

    # Ternary quants (Gemma 4's mobile QAT builds): ggml's block_tq1_0 is 54 bytes and
    # block_tq2_0 66 bytes per 256 weights. Hermes's reader refuses a file it cannot size.
    _ares_gguf._GGML_TYPE_SIZES.setdefault(34, (54, 256))
    _ares_gguf._GGML_TYPE_SIZES.setdefault(35, (66, 256))

    lazy = dict(_ares_gguf._LAZY_READ_TENSORS)
    lazy.setdefault("deepseek41", frozenset({"per_layer_token_embd.weight"}))
    _ares_gguf._LAZY_READ_TENSORS = lazy

    # Hermes lets a GGUF's general.sampling.* keys win over catalog sampling. For Ares's entries
    # the author's settings win: drop the file's value for every key the entry sets, so the
    # catalog value lands in the preset. Hooked on the header, which preset_for_model reads after
    # importing this module, so it holds from the first preset on.
    header_cls = _ares_gguf.GGUFHeader
    original_sampling = header_cls.sampling_defaults
    if getattr(original_sampling.fget, "_ares_local_catalog", False):
        return

    def _ares_sampling_defaults(self):
        out = original_sampling.fget(self)
        try:
            model_id = _ares_gguf.model_id_from_stem(_AresPath(self.path).name.removesuffix(".gguf"))
            entry = entry_for_model(model_id)
            if entry is not None and entry.id in ids:
                out = {k: v for k, v in out.items() if k not in (entry.sampling or {})}
        except Exception as exc:  # noqa: BLE001
            logger.warning("Ares sampling skipped for %s: %s", self.path, exc)
        return out

    hooked = property(_ares_sampling_defaults)
    hooked.fget._ares_local_catalog = True
    header_cls.sampling_defaults = hooked


try:
    _ares_install_local_catalog()
except Exception as _ares_exc:  # noqa: BLE001
    logger.warning("Ares local catalog not installed: %s", _ares_exc)
# <<< ares-local-catalog v2 <<<
''';
