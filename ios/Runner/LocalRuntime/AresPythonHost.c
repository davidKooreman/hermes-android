// See AresPythonHost.h. Modelled on the BeeWare Python-Apple-support testbed
// (testbed/TestbedTests/TestbedTests.m) embedding sequence, adapted for a
// long-lived in-process runtime instead of Py_RunMain.

#define PY_SSIZE_T_CLEAN
#include <Python/Python.h>

#include <os/log.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "AresPythonHost.h"

static pthread_mutex_t g_init_mu = PTHREAD_MUTEX_INITIALIZER;
static int g_initialized = 0;
static os_log_t g_log;

static os_log_t ares_log(void) {
  if (g_log == NULL) {
    g_log = os_log_create("com.hermesagent.ares", "local-runtime-python");
  }
  return g_log;
}

static char *dup_cstr(const char *s) {
  if (s == NULL) return NULL;
  size_t n = strlen(s);
  char *out = (char *)malloc(n + 1);
  if (out != NULL) memcpy(out, s, n + 1);
  return out;
}

static void set_error(char **error_out, const char *prefix, const char *detail) {
  if (error_out == NULL) return;
  const char *d = detail != NULL ? detail : "";
  size_t n = strlen(prefix) + strlen(d) + 3;
  char *msg = (char *)malloc(n);
  if (msg != NULL) snprintf(msg, n, "%s: %s", prefix, d);
  *error_out = msg;
}

static int add_site_dir(const char *path) {
  PyObject *site = PyImport_ImportModule("site");
  if (site == NULL) return -1;
  PyObject *result = PyObject_CallMethod(site, "addsitedir", "s", path);
  Py_DECREF(site);
  if (result == NULL) return -1;
  Py_DECREF(result);
  return 0;
}

static int prepend_sys_path(const char *path) {
  PyObject *sys_path = PySys_GetObject("path");  // borrowed
  if (sys_path == NULL) return -1;
  PyObject *entry = PyUnicode_FromString(path);
  if (entry == NULL) return -1;
  int rc = PyList_Insert(sys_path, 0, entry);
  Py_DECREF(entry);
  return rc;
}

int ares_py_initialize(const char *python_home,
                       const char *app_path,
                       const char *app_packages_path,
                       char **error_out) {
  pthread_mutex_lock(&g_init_mu);
  if (g_initialized) {
    pthread_mutex_unlock(&g_init_mu);
    return 0;
  }

  PyStatus status;
  PyPreConfig preconfig;
  PyConfig config;

  PyPreConfig_InitIsolatedConfig(&preconfig);
  PyConfig_InitIsolatedConfig(&config);
  preconfig.utf8_mode = 1;
  // stdout/stderr go to the unified log (visible in `log stream`/Console).
  config.use_system_logger = 1;
  config.buffered_stdio = 0;
  // The bundle is signed and read-only; .pyc files are precompiled at build time.
  config.write_bytecode = 0;
  // Never steal the host app's signal handlers.
  config.install_signal_handlers = 0;

  status = Py_PreInitialize(&preconfig);
  if (PyStatus_Exception(status)) {
    set_error(error_out, "Py_PreInitialize failed", status.err_msg);
    PyConfig_Clear(&config);
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  wchar_t *whome = Py_DecodeLocale(python_home, NULL);
  status = PyConfig_SetString(&config, &config.home, whome);
  PyMem_RawFree(whome);
  if (PyStatus_Exception(status)) {
    set_error(error_out, "PyConfig home failed", status.err_msg);
    PyConfig_Clear(&config);
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  status = PyConfig_Read(&config);
  if (PyStatus_Exception(status)) {
    set_error(error_out, "PyConfig_Read failed", status.err_msg);
    PyConfig_Clear(&config);
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  char *argv[] = {"AresLocalHermes"};
  status = PyConfig_SetBytesArgv(&config, 1, argv);
  if (PyStatus_Exception(status)) {
    set_error(error_out, "PyConfig argv failed", status.err_msg);
    PyConfig_Clear(&config);
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  os_log_info(ares_log(), "Initializing embedded CPython (home=%{public}s)", python_home);
  status = Py_InitializeFromConfig(&config);
  PyConfig_Clear(&config);
  if (PyStatus_Exception(status)) {
    set_error(error_out, "Py_InitializeFromConfig failed", status.err_msg);
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  if (add_site_dir(app_packages_path) != 0 || prepend_sys_path(app_path) != 0) {
    PyErr_Print();
    set_error(error_out, "sys.path setup failed", app_packages_path);
    // The interpreter is up but unusable; leave it initialised (it cannot be
    // re-created in-process) and report failure.
    PyEval_SaveThread();
    pthread_mutex_unlock(&g_init_mu);
    return 1;
  }

  // Release the GIL so other threads (and Python's own threads) can run.
  PyEval_SaveThread();
  g_initialized = 1;
  pthread_mutex_unlock(&g_init_mu);
  os_log_info(ares_log(), "Embedded CPython %{public}s initialized", Py_GetVersion());
  return 0;
}

int ares_py_is_initialized(void) {
  pthread_mutex_lock(&g_init_mu);
  int v = g_initialized;
  pthread_mutex_unlock(&g_init_mu);
  return v;
}

/// Format the current exception as a JSON error (GIL held). Never includes
/// local variables, only the exception type/message and last traceback lines.
static char *exception_json(const char *where) {
  PyObject *exc = PyErr_GetRaisedException();
  char *out = NULL;
  PyObject *json = PyImport_ImportModule("json");
  PyObject *tb = PyImport_ImportModule("traceback");
  if (exc != NULL && json != NULL && tb != NULL) {
    PyObject *lines = PyObject_CallMethod(tb, "format_exception", "O", exc);
    PyObject *payload = PyDict_New();
    if (payload != NULL) {
      PyObject *f = Py_False;
      PyDict_SetItemString(payload, "ok", f);
      PyObject *code = PyUnicode_FromString("python_exception");
      PyDict_SetItemString(payload, "error_code", code);
      Py_XDECREF(code);
      PyObject *msg = PyObject_Str(exc);
      if (msg != NULL) {
        PyDict_SetItemString(payload, "error", msg);
        Py_DECREF(msg);
      }
      PyObject *w = PyUnicode_FromString(where);
      PyDict_SetItemString(payload, "where", w);
      Py_XDECREF(w);
      if (lines != NULL && PyList_Check(lines)) {
        Py_ssize_t n = PyList_Size(lines);
        Py_ssize_t start = n > 12 ? n - 12 : 0;
        PyObject *tail = PyList_GetSlice(lines, start, n);
        if (tail != NULL) {
          PyDict_SetItemString(payload, "traceback_tail", tail);
          Py_DECREF(tail);
        }
      }
      PyObject *dumped = PyObject_CallMethod(json, "dumps", "O", payload);
      if (dumped != NULL) {
        out = dup_cstr(PyUnicode_AsUTF8(dumped));
        Py_DECREF(dumped);
      }
      Py_DECREF(payload);
    }
    Py_XDECREF(lines);
  }
  Py_XDECREF(json);
  Py_XDECREF(tb);
  Py_XDECREF(exc);
  PyErr_Clear();
  if (out == NULL) {
    out = dup_cstr("{\"ok\": false, \"error_code\": \"python_exception\", \"error\": \"unformattable exception\"}");
  }
  return out;
}

char *ares_py_call_json(const char *module, const char *function, const char *json_arg) {
  if (!ares_py_is_initialized()) {
    return dup_cstr("{\"ok\": false, \"error_code\": \"python_not_initialized\", \"error\": \"Embedded Python is not running.\"}");
  }
  PyGILState_STATE gil = PyGILState_Ensure();
  char *out = NULL;
  PyObject *mod = PyImport_ImportModule(module);
  if (mod == NULL) {
    out = exception_json("import");
    PyGILState_Release(gil);
    return out;
  }
  PyObject *fn = PyObject_GetAttrString(mod, function);
  Py_DECREF(mod);
  if (fn == NULL) {
    out = exception_json("getattr");
    PyGILState_Release(gil);
    return out;
  }
  PyObject *result = PyObject_CallFunction(fn, "s", json_arg != NULL ? json_arg : "{}");
  Py_DECREF(fn);
  if (result == NULL) {
    out = exception_json("call");
  } else {
    PyObject *text = PyUnicode_Check(result) ? Py_NewRef(result) : PyObject_Str(result);
    Py_DECREF(result);
    if (text == NULL) {
      out = exception_json("str");
    } else {
      const char *utf8 = PyUnicode_AsUTF8(text);
      out = utf8 != NULL ? dup_cstr(utf8) : exception_json("utf8");
      Py_DECREF(text);
    }
  }
  PyGILState_Release(gil);
  return out;
}

void ares_py_free(char *p) { free(p); }
