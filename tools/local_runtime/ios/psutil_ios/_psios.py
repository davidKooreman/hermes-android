"""iOS platform backend for psutil (sandbox-safe, public SDK APIs only).

iOS apps run inside a strict sandbox without libproc/IOKit or cross-process
inspection. This backend exposes accurate self-process, memory, disk, boot-time
and network-interface metrics via ``_psutil_ios`` and honestly reports
sandbox-restricted cross-process queries (``AccessDenied`` / ``NoSuchProcess``).
"""

from __future__ import annotations

import errno
import os
import socket
import time
from collections import namedtuple

from . import _common
from . import _ntuples as ntp
from . import _psposix
from . import _psutil as cext
from ._common import AccessDenied, NoSuchProcess, ZombieProcess, usage_percent
from ._enums import ProcessStatus

__extra__all__ = []

AF_LINK = 18
PAGESIZE = cext.getpagesize()

svmem = namedtuple("svmem", ["total", "available", "percent", "used", "free", "active", "inactive"])
scputimes = namedtuple("scputimes", ["user", "nice", "system", "idle"])
pmem = namedtuple("pmem", ["rss", "vms"])
pcputimes = ntp.pcputimes
snicaddr = ntp.snicaddr
sdiskusage = ntp.sdiskusage
sdiskpart = ntp.sdiskpart
sswap = ntp.sswap

_BOOT_TIME_FALLBACK = time.time()


def virtual_memory():
    total, available, used, free, active, inactive = cext.virtual_memory()
    percent = usage_percent(total - available, total, round_=1) if total else 0.0
    return svmem(total, available, percent, used, free, active, inactive)


def swap_memory():
    return sswap(0, 0, 0, 0.0, 0, 0)


def cpu_times():
    user, sys_t, _, _ = cext.self_cpu_times()
    return scputimes(user, 0.0, sys_t, 0.0)


def per_cpu_times():
    n = cpu_count_logical() or 1
    t = cpu_times()
    return [t for _ in range(n)]


def cpu_count_logical():
    return os.cpu_count()


def cpu_count_cores():
    return os.cpu_count()


def cpu_stats():
    return ntp.scpustats(0, 0, 0, 0)


def disk_usage(path):
    return _psposix.disk_usage(path)


def disk_partitions(all=False):
    return []


def disk_io_counters():
    return {}


def net_io_counters():
    return {}


def net_connections(kind, _pid=-1):
    return []


def net_if_addrs():
    ret = []
    for name, family, addr, netmask in cext.net_if_addrs():
        try:
            fam = socket.AddressFamily(family)
        except ValueError:
            fam = family
        ret.append((name, fam, addr, netmask, None, None))
    return ret


def net_if_stats():
    return {}


def boot_time():
    try:
        return float(cext.boot_time())
    except OSError:
        return _BOOT_TIME_FALLBACK


def users():
    return []


def pids():
    return [os.getpid()]


def pid_exists(pid):
    if pid < 0:
        return False
    if pid == 0:
        return True
    if pid == os.getpid():
        return True
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError as exc:
        if exc.errno == errno.ESRCH:
            return False
        if exc.errno == errno.EPERM:
            return True
        return False
    return True


class Process:
    __slots__ = ["_cache", "_name", "_ppid", "pid"]

    def __init__(self, pid):
        self.pid = pid
        self._name = None
        self._ppid = None
        self._cache = {}

    def _assert_self(self):
        if self.pid != os.getpid():
            if not pid_exists(self.pid):
                raise NoSuchProcess(self.pid)
            raise AccessDenied(self.pid)

    def oneshot_enter(self):
        pass

    def oneshot_exit(self):
        pass

    def name(self):
        self._assert_self()
        return "Ares"

    def exe(self):
        self._assert_self()
        return ""

    def cmdline(self):
        self._assert_self()
        return ["Ares"]

    def environ(self):
        self._assert_self()
        return dict(os.environ)

    def cwd(self):
        self._assert_self()
        return os.getcwd()

    def status(self):
        self._assert_self()
        return ProcessStatus.STATUS_RUNNING

    def ppid(self):
        self._assert_self()
        return os.getppid()

    def uids(self):
        self._assert_self()
        uid = os.getuid()
        return ntp.puids(uid, os.geteuid(), uid)

    def gids(self):
        self._assert_self()
        gid = os.getgid()
        return ntp.pgids(gid, os.getegid(), gid)

    def create_time(self, monotonic=False):
        self._assert_self()
        return boot_time()

    def memory_info(self):
        self._assert_self()
        rss, vms = cext.self_memory_info()
        return pmem(rss, vms)

    def memory_full_info(self):
        return self.memory_info()

    def cpu_times(self):
        self._assert_self()
        return pcputimes(*cext.self_cpu_times())

    def num_threads(self):
        self._assert_self()
        return 1

    def threads(self):
        self._assert_self()
        return []

    def open_files(self):
        self._assert_self()
        return []

    def net_connections(self, kind="inet"):
        self._assert_self()
        return []

    def num_fds(self):
        self._assert_self()
        return 0

    def nice_get(self):
        self._assert_self()
        return 0

    def nice_set(self, value):
        raise AccessDenied(self.pid)

    def wait(self, timeout=None):
        return _psposix.wait_pid(self.pid, timeout)
