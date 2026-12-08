/*
 * Minimal public-SDK iOS extension for psutil (BSD-3-Clause compatible).
 *
 * Uses ONLY public iOS SDK APIs (mach_task_basic_info, host_statistics64,
 * sysctl, getifaddrs, getrusage) — never private libproc.h or IOKit.
 * Compiled into psutil/_psutil_ios.cpython-314-{iphonesimulator,iphoneos}.so.
 */
#define PY_SSIZE_T_CLEAN
#include <Python/Python.h>

#include <arpa/inet.h>
#include <errno.h>
#include <ifaddrs.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/task.h>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

static PyObject *ios_virtual_memory(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    uint64_t total = 0;
    size_t len = sizeof(total);
    int mib[2] = {CTL_HW, HW_MEMSIZE};
    if (sysctl(mib, 2, &total, &len, NULL, 0) != 0) {
        return PyErr_SetFromErrno(PyExc_OSError);
    }

    vm_size_t page_size = 0;
    host_page_size(mach_host_self(), &page_size);
    vm_statistics64_data_t vm_stat;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    uint64_t active = 0, inactive = 0, wired = 0, free_mem = 0, speculative = 0;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm_stat, &count) == KERN_SUCCESS) {
        active = (uint64_t)vm_stat.active_count * (uint64_t)page_size;
        inactive = (uint64_t)vm_stat.inactive_count * (uint64_t)page_size;
        wired = (uint64_t)vm_stat.wire_count * (uint64_t)page_size;
        free_mem = (uint64_t)vm_stat.free_count * (uint64_t)page_size;
        speculative = (uint64_t)vm_stat.speculative_count * (uint64_t)page_size;
    }
    uint64_t available = free_mem + inactive;
    if (available > total) available = total;
    uint64_t used = active + wired;
    if (used > total) used = total;
    return Py_BuildValue("(KKKKKK)",
                         (unsigned long long)total,
                         (unsigned long long)available,
                         (unsigned long long)used,
                         (unsigned long long)(free_mem + speculative),
                         (unsigned long long)active,
                         (unsigned long long)inactive);
}

static PyObject *ios_boot_time(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    struct timeval tv;
    size_t len = sizeof(tv);
    int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    if (sysctl(mib, 2, &tv, &len, NULL, 0) != 0) {
        return PyErr_SetFromErrno(PyExc_OSError);
    }
    return PyFloat_FromDouble((double)tv.tv_sec + (double)tv.tv_usec / 1e6);
}

static PyObject *ios_self_memory_info(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) {
        return Py_BuildValue("(KK)", 0ULL, 0ULL);
    }
    return Py_BuildValue("(KK)",
                         (unsigned long long)info.resident_size,
                         (unsigned long long)info.virtual_size);
}

static PyObject *ios_self_cpu_times(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) != 0) {
        return PyErr_SetFromErrno(PyExc_OSError);
    }
    double user = (double)ru.ru_utime.tv_sec + (double)ru.ru_utime.tv_usec / 1e6;
    double sys = (double)ru.ru_stime.tv_sec + (double)ru.ru_stime.tv_usec / 1e6;
    return Py_BuildValue("(dddd)", user, sys, 0.0, 0.0);
}

static PyObject *ios_net_if_addrs(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) {
        return PyErr_SetFromErrno(PyExc_OSError);
    }
    PyObject *list = PyList_New(0);
    if (list == NULL) {
        freeifaddrs(ifap);
        return NULL;
    }
    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == NULL) continue;
        int family = ifa->ifa_addr->sa_family;
        if (family != AF_INET && family != AF_INET6) continue;
        char addr_buf[INET6_ADDRSTRLEN] = {0};
        char mask_buf[INET6_ADDRSTRLEN] = {0};
        if (family == AF_INET) {
            struct sockaddr_in *sa = (struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &sa->sin_addr, addr_buf, sizeof(addr_buf));
            if (ifa->ifa_netmask != NULL) {
                struct sockaddr_in *nm = (struct sockaddr_in *)ifa->ifa_netmask;
                inet_ntop(AF_INET, &nm->sin_addr, mask_buf, sizeof(mask_buf));
            }
        } else {
            struct sockaddr_in6 *sa6 = (struct sockaddr_in6 *)ifa->ifa_addr;
            inet_ntop(AF_INET6, &sa6->sin6_addr, addr_buf, sizeof(addr_buf));
            if (ifa->ifa_netmask != NULL) {
                struct sockaddr_in6 *nm6 = (struct sockaddr_in6 *)ifa->ifa_netmask;
                inet_ntop(AF_INET6, &nm6->sin6_addr, mask_buf, sizeof(mask_buf));
            }
        }
        PyObject *item = Py_BuildValue("(sisz)",
                                       ifa->ifa_name ? ifa->ifa_name : "",
                                       family,
                                       addr_buf,
                                       mask_buf[0] ? mask_buf : NULL);
        if (item == NULL) {
            Py_DECREF(list);
            freeifaddrs(ifap);
            return NULL;
        }
        if (PyList_Append(list, item) != 0) {
            Py_DECREF(item);
            Py_DECREF(list);
            freeifaddrs(ifap);
            return NULL;
        }
        Py_DECREF(item);
    }
    freeifaddrs(ifap);
    return list;
}

static PyObject *ios_check_pid_range(PyObject *self, PyObject *args) {
    (void)self;
    long long pid = 0;
    if (!PyArg_ParseTuple(args, "L", &pid)) {
        return NULL;
    }
    if (pid < -2147483648LL || pid > 2147483647LL) {
        PyErr_SetString(PyExc_OverflowError, "PID out of range");
        return NULL;
    }
    Py_RETURN_NONE;
}

static PyObject *ios_set_debug(PyObject *self, PyObject *args) {
    (void)self;
    int val = 0;
    if (!PyArg_ParseTuple(args, "p", &val)) {
        return NULL;
    }
    Py_RETURN_NONE;
}

static PyObject *ios_disk_usage_used(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *path = NULL;
    PyObject *used = NULL;
    if (!PyArg_ParseTuple(args, "OO", &path, &used)) {
        return NULL;
    }
    Py_INCREF(used);
    return used;
}

static PyObject *ios_getpagesize(PyObject *self, PyObject *args) {
    (void)self;
    (void)args;
    return PyLong_FromLong(getpagesize());
}

static PyMethodDef PsutilIosMethods[] = {
    {"virtual_memory", ios_virtual_memory, METH_NOARGS, "System virtual memory stats."},
    {"boot_time", ios_boot_time, METH_NOARGS, "System boot time in epoch seconds."},
    {"self_memory_info", ios_self_memory_info, METH_NOARGS, "Current process (rss, vms)."},
    {"self_cpu_times", ios_self_cpu_times, METH_NOARGS, "Current process CPU times."},
    {"net_if_addrs", ios_net_if_addrs, METH_NOARGS, "Network interface addresses."},
    {"check_pid_range", ios_check_pid_range, METH_VARARGS, "Validate PID fits in 32-bit signed int."},
    {"set_debug", ios_set_debug, METH_VARARGS, "No-op debug toggle."},
    {"disk_usage_used", ios_disk_usage_used, METH_VARARGS, "Return used disk bytes."},
    {"getpagesize", ios_getpagesize, METH_NOARGS, "Return OS memory page size."},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef psutil_ios_module = {
    PyModuleDef_HEAD_INIT,
    "_psutil",
    "Minimal public-SDK iOS backend for psutil.",
    -1,
    PsutilIosMethods,
};

PyMODINIT_FUNC PyInit__psutil(void) {
    PyObject *mod = PyModule_Create(&psutil_ios_module);
    if (mod == NULL) return NULL;
    if (PyModule_AddIntConstant(mod, "version", 800) != 0) {
        Py_DECREF(mod);
        return NULL;
    }
    return mod;
}
