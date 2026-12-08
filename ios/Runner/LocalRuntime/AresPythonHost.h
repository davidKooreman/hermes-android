// Embedded CPython host for the experimental iOS Local Hermes build.
//
// Compiled ONLY into the `*-localruntime` build configurations (see
// ios/Flutter/LocalRuntime-*.xcconfig); the default App Store build excludes
// this file and never links Python.framework.
//
// Threading contract:
// - ares_py_initialize() may be called from any thread, exactly once per
//   process (CPython cannot be re-initialised safely after finalisation). It
//   releases the GIL before returning.
// - ares_py_call_json() acquires the GIL with PyGILState_Ensure, so it may be
//   called from any thread; callers serialise lifecycle calls themselves.
// - Returned strings are heap-allocated UTF-8 and must be released with
//   ares_py_free(). They may contain the per-launch session token for
//   `start`, so callers must never log them.

#ifndef ARES_PYTHON_HOST_H
#define ARES_PYTHON_HOST_H

#ifdef __cplusplus
extern "C" {
#endif

/// Initialise the interpreter. `python_home` is `<bundle>/python`,
/// `app_path` holds the `ares_local_runtime` package and `app_packages_path`
/// the installed wheels (added with site.addsitedir so .pth files run).
/// Returns 0 on success; on failure returns non-zero and, when `error_out` is
/// non-NULL, stores a heap-allocated message (free with ares_py_free).
int ares_py_initialize(const char *python_home,
                       const char *app_path,
                       const char *app_packages_path,
                       char **error_out);

/// 1 once ares_py_initialize() succeeded.
int ares_py_is_initialized(void);

/// Call `module.function(json_arg)` where the Python function takes one str
/// and returns a str (JSON). Python exceptions are converted into a JSON error
/// object `{"ok": false, "error_code": "python_exception", ...}`.
char *ares_py_call_json(const char *module, const char *function, const char *json_arg);

void ares_py_free(char *p);

#ifdef __cplusplus
}
#endif

#endif  // ARES_PYTHON_HOST_H
