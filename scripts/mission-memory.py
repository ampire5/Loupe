"""Measure the physical footprint of a running Loupe probe and its WebKit services."""

import argparse
import ctypes as c
import json
import math
import os
from pathlib import Path
import sys
import time


# Match the resource coalition and proc_pid_rusage fields used by the Pilot 40 sampler.
PROC_PIDCOALITIONINFO = 20
RUSAGE_INFO_V0 = 0
PHYSICAL_FOOTPRINT_INDEX = 9
MIB = 1024 ** 2
WEBKIT_FRAMEWORK = '/System/Library/Frameworks/WebKit.framework/'
WEBKIT_SERVICE_PREFIXES = (WEBKIT_FRAMEWORK, '/System/Volumes/Preboot/Cryptexes/OS' + WEBKIT_FRAMEWORK)

lib = c.CDLL('/usr/lib/libproc.dylib', use_errno=True)
lib.proc_listallpids.argtypes = [c.c_void_p, c.c_int]
lib.proc_pidpath.argtypes = [c.c_int, c.c_void_p, c.c_uint32]
lib.proc_pidinfo.argtypes = [c.c_int, c.c_int, c.c_uint64, c.c_void_p, c.c_int]
lib.proc_pid_rusage.argtypes = [c.c_int, c.c_int, c.c_void_p]
lib.responsibility_get_pid_responsible_for_pid.argtypes = [c.c_int]


def process_ids():
    count = lib.proc_listallpids(None, 0)
    if count <= 0:
        raise RuntimeError('Cannot enumerate process IDs')
    buffer = (c.c_int * (count + 256))()
    read = lib.proc_listallpids(buffer, c.sizeof(buffer))
    if read <= 0 or read >= len(buffer):
        raise RuntimeError('Incomplete process ID enumeration')
    return sorted(pid for pid in buffer[:read] if pid > 0)


def executable(pid):
    buffer = c.create_string_buffer(4096)
    if lib.proc_pidpath(pid, buffer, len(buffer)) > 0:
        return os.fsdecode(buffer.value)
    return None


def coalition(pid):
    buffer = (c.c_uint64 * 128)()
    if lib.proc_pidinfo(pid, PROC_PIDCOALITIONINFO, 0, buffer, c.sizeof(buffer)) >= 16:
        return buffer[0] or None
    return None


def responsible(pid):
    return lib.responsibility_get_pid_responsible_for_pid(pid)


def physical_footprint(pid):
    data = (c.c_uint64 * 12)()
    if lib.proc_pid_rusage(pid, RUSAGE_INFO_V0, data) == 0:
        return data[PHYSICAL_FOOTPRINT_INDEX]
    return None


def find_host(target, ids):
    exact_path = str(Path(target).resolve()) if '/' in target else None
    matches = []
    for pid in ids:
        path = executable(pid)
        if path and (path == exact_path if exact_path else os.path.basename(path) == target):
            matches.append((pid, path))
    if not matches:
        raise RuntimeError('No running process matches this executable')
    if len(matches) != 1:
        raise RuntimeError('Multiple processes match. Select one with --pid')
    return matches[0]


def sample(host, host_path, group):
    if executable(host) != host_path:
        raise RuntimeError('The target exited during sampling')
    rows = [dict(pid=host, role='host', bytes=physical_footprint(host))]
    for pid in process_ids():
        if pid == host:
            continue
        path = executable(pid)
        if not path or not path.startswith(WEBKIT_SERVICE_PREFIXES):
            continue
        name = os.path.basename(path)
        if not name.startswith('com.apple.WebKit.'):
            continue
        owner_matches = responsible(pid) == host
        if not owner_matches and (group is None or coalition(pid) != group):
            continue
        rows.append(dict(pid=pid, role=name.removeprefix('com.apple.WebKit.'),
                         bytes=physical_footprint(pid),
                         attribution='responsibility' if owner_matches else 'coalition'))
    total = sum(row['bytes'] for row in rows) if all(row['bytes'] is not None for row in rows) else None
    return dict(bytes=total, webkit_processes=len(rows) - 1, processes=rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable', nargs='?', help='Exact process basename or full executable path')
    parser.add_argument('--pid', type=int, help='Explicit host PID for a renamed app bundle')
    parser.add_argument('--duration', type=float, default=0, help='Seconds to sample (default is one snapshot)')
    parser.add_argument('--interval', type=float, default=1, help='Seconds between samples (default 1, minimum 0.1)')
    args = parser.parse_args()
    if (args.pid is None) == (args.executable is None):
        parser.error('supply either the executable or --pid')
    if not math.isfinite(args.duration) or args.duration < 0:
        parser.error('--duration requires a finite nonnegative value')
    if not math.isfinite(args.interval) or args.interval < 0.1:
        parser.error('--interval requires a finite value of at least 0.1 seconds')

    if args.pid is not None:
        host = args.pid
        host_path = executable(host)
        if not host_path:
            raise RuntimeError('Cannot inspect the selected host PID')
    else:
        host, host_path = find_host(args.executable, process_ids())

    host_group = coalition(host)
    if responsible(host) != host or host_group == coalition(os.getpid()):
        host_group = None
        print('Host lacks an isolated coalition. Only directly attributed WebKit services will count.',
              file=sys.stderr)

    start = time.monotonic()
    complete = 0
    first = last = peak = None
    webkit_seen = False
    while True:
        now = time.monotonic()
        result = sample(host, host_path, host_group)
        print(json.dumps(dict(t=round(now - start, 4), **result)), flush=True)
        webkit_seen |= result['webkit_processes'] > 0
        total = result['bytes']
        if total is not None:
            if complete == 0:
                first = peak = total
            last = total
            peak = max(peak, total)
            complete += 1
        remaining = args.duration - (time.monotonic() - start)
        if remaining <= 0:
            break
        time.sleep(min(args.interval, remaining))

    if not complete:
        raise RuntimeError('No complete footprint sample')
    if not webkit_seen:
        print('Zero WebKit services attributed. Confirm the probe is showing a WebKit page and has isolated ownership.',
              file=sys.stderr)
    print(f'{complete} complete samples, first {first / MIB:.1f} MiB, '
          f'last {last / MIB:.1f} MiB, peak {peak / MIB:.1f} MiB',
          file=sys.stderr)


if __name__ == '__main__':
    try:
        main()
    except RuntimeError as error:
        sys.exit(str(error))
