/*
 * libhermes_python.so — executable python3 CLI launcher for the Ares embedded Hermes runtime.
 *
 * Android forbids execve() of files in app-writable storage (W^X, targetSdk >= 29), but files the
 * package manager extracts into the app's nativeLibraryDir are executable. This tiny PIE executable
 * is therefore packaged as a "lib*.so" in jniLibs (with legacy/extracted native-lib packaging) and
 * starts the very same Chaquopy CPython 3.14 build (libpython3.14.so in the same directory) via
 * Py_BytesMain, so it behaves like the `python3` CLI: -c, -m, script path, stdin, argv.
 *
 * Environment (set by ares_local_runtime.runtime_service before Hermes is imported):
 *   PYTHONHOME / HERMES_MOBILE_PYTHONHOME  standalone prefix extracted from the APK's Chaquopy assets
 *   PYTHONPATH / HERMES_MOBILE_PYTHONPATH  extracted Hermes source directory
 *   HERMES_HOME                            fallback: $HERMES_HOME/.python-home names the prefix
 *
 * Extension modules (e.g. _ssl -> libssl_python.so) resolve their DT_NEEDED libraries through the
 * default linker namespace, whose search path is fixed at process start. If LD_LIBRARY_PATH lacks
 * this directory the launcher adds it and re-executes itself exactly once.
 */
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define REEXEC_GUARD "HERMES_MOBILE_PYTHON_REEXEC"
#define LIBPYTHON "libpython3.14.so"

typedef int (*py_bytes_main_fn)(int, char **);

static int path_list_contains(const char *list, const char *dir) {
    size_t n = strlen(dir);
    const char *p = list;
    while (p && *p) {
        const char *end = strchr(p, ':');
        size_t len = end ? (size_t)(end - p) : strlen(p);
        if (len == n && strncmp(p, dir, n) == 0) return 1;
        p = end ? end + 1 : NULL;
    }
    return 0;
}

static void set_if_unset_from(const char *name, const char *fallback_env) {
    const char *cur = getenv(name);
    if (cur && *cur) return;
    const char *fb = getenv(fallback_env);
    if (fb && *fb) setenv(name, fb, 1);
}

static void python_home_from_hermes_home(void) {
    const char *cur = getenv("PYTHONHOME");
    if (cur && *cur) return;
    const char *hh = getenv("HERMES_HOME");
    if (!hh || !*hh) return;
    char path[PATH_MAX];
    if (snprintf(path, sizeof path, "%s/.python-home", hh) >= (int)sizeof path) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    char buf[PATH_MAX];
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = '\0';
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) buf[--n] = '\0';
    if (n > 0) setenv("PYTHONHOME", buf, 1);
}

int main(int argc, char **argv) {
    char self[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", self, sizeof self - 1);
    if (n <= 0) {
        fprintf(stderr, "hermes-python: cannot resolve /proc/self/exe: %s\n", strerror(errno));
        return 127;
    }
    self[n] = '\0';
    char dir[PATH_MAX];
    memcpy(dir, self, (size_t)n + 1);
    char *slash = strrchr(dir, '/');
    if (!slash) {
        fprintf(stderr, "hermes-python: unexpected executable path %s\n", self);
        return 127;
    }
    *slash = '\0';

    const char *ld = getenv("LD_LIBRARY_PATH");
    if (!ld || !path_list_contains(ld, dir)) {
        if (getenv(REEXEC_GUARD) == NULL) {
            char newld[PATH_MAX * 4];
            if (ld && *ld)
                snprintf(newld, sizeof newld, "%s:%s", dir, ld);
            else
                snprintf(newld, sizeof newld, "%s", dir);
            setenv("LD_LIBRARY_PATH", newld, 1);
            setenv(REEXEC_GUARD, "1", 1);
            execv(self, argv);
            fprintf(stderr, "hermes-python: re-exec failed: %s\n", strerror(errno));
            /* fall through: still try to run; only native extensions with extra deps may fail */
        }
    }
    unsetenv(REEXEC_GUARD);

    set_if_unset_from("PYTHONHOME", "HERMES_MOBILE_PYTHONHOME");
    python_home_from_hermes_home();
    set_if_unset_from("PYTHONPATH", "HERMES_MOBILE_PYTHONPATH");

    char libpath[PATH_MAX];
    if (snprintf(libpath, sizeof libpath, "%s/%s", dir, LIBPYTHON) >= (int)sizeof libpath) return 127;
    void *h = dlopen(libpath, RTLD_NOW | RTLD_GLOBAL);
    if (!h) {
        fprintf(stderr, "hermes-python: dlopen %s failed: %s\n", libpath, dlerror());
        return 127;
    }
    py_bytes_main_fn py_main = (py_bytes_main_fn)dlsym(h, "Py_BytesMain");
    if (!py_main) {
        fprintf(stderr, "hermes-python: Py_BytesMain missing: %s\n", dlerror());
        return 127;
    }
    return py_main(argc, argv);
}
