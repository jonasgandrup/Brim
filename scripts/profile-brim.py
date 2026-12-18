#!/usr/bin/env python3
"""Sample an already-running Brim with stock macOS tools. No privilege or app changes."""
import argparse
import ctypes
import json
import re
import statistics
import subprocess
import time


class RUsageInfoV0(ctypes.Structure):
    """macOS sys/resource.h, RUSAGE_INFO_V0."""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (field, ctypes.c_uint64) for field in (
            "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins",
            "wired_size", "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime",
        )
    ]


proc_pid_rusage = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage
proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(RUsageInfoV0)]
proc_pid_rusage.restype = ctypes.c_int


def footprint(pid):
    info = RUsageInfoV0()
    if proc_pid_rusage(pid, 0, ctypes.byref(info)) != 0:
        return None  # A short-lived child may already have exited.
    return info.phys_footprint / (1024 * 1024)


def battery():
    result = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True)
    match = re.search(r"(\d+)%", result.stdout)
    return int(match.group(1)) if match and "Battery Power" in result.stdout else None


def cpu_seconds(cpu):
    days, _, clock = cpu.rpartition("-")
    seconds = 0.0
    for part in clock.split(":"):
        seconds = seconds * 60 + float(part)
    return seconds + int(days or 0) * 86400


def sample(pid):
    # Ask for executable names only. A media helper's command arguments could contain a title.
    rows = subprocess.check_output(["ps", "-ax", "-o", "pid=,ppid=,time=,rss=,comm="], text=True)
    processes = {}
    for line in rows.splitlines():
        fields = line.split(None, 4)
        if len(fields) != 5:
            continue
        child, parent, cpu, rss, command = fields
        if child == str(pid) and command.rsplit("/", 1)[-1] != "Brim":
            raise SystemExit("The requested process is not Brim.")
        if child == str(pid) or parent == str(pid):
            processes[int(child)] = cpu_seconds(cpu), int(rss) / 1024
    if pid not in processes:
        raise SystemExit("Brim exited during the sample.")
    return time.monotonic(), processes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", type=int, help="Defaults to the running Brim process")
    parser.add_argument("--seconds", type=int, default=60)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("Choose a positive duration.")
    pid = args.pid
    if not pid:
        pids = subprocess.run(["pgrep", "-x", "Brim"], capture_output=True, text=True).stdout.split()
        if len(pids) != 1:
            parser.error("Start Brim or specify its process with --pid.")
        pid = int(pids[0])
    app_footprints, combined_footprints = [], []

    def record_footprint(processes):
        values = {process: footprint(process) for process in processes}
        if values[pid] is not None:
            app_footprints.append(values[pid])
        if None not in values.values():
            combined_footprints.append(sum(values.values()))

    before = battery()
    first, previous = sample(pid)
    record_footprint(previous)
    cpu0, rss0 = previous[pid]
    child_cpu = 0.0
    combined = [sum(rss for _, rss in previous.values())]
    memory = [rss0]
    while True:
        time.sleep(min(2, max(0, args.seconds - (time.monotonic() - first))))
        now, current = sample(pid)
        record_footprint(current)
        cpu, rss = current[pid]
        # Never subtract one helper's CPU time from its replacement's.
        for child, (used, _) in current.items():
            if child != pid:
                child_cpu += max(0, used - previous.get(child, (0, 0))[0])
        combined.append(sum(value for _, value in current.values()))
        previous = current
        memory.append(rss)
        if now - first >= args.seconds:
            break
    after = battery()
    print("BrimProfile", json.dumps({
        "seconds": round(now - first, 2),
        "meanCPUPercentOfOneCore": round(100 * (cpu - cpu0) / (now - first), 3),
        "withSampledHelpersCPUPercentOfOneCore": round(100 * (cpu - cpu0 + child_cpu) / (now - first), 3),
        "withSampledHelpersMedianResidentMiB": round(statistics.median(combined), 2),
        "medianPhysicalFootprintMiB": round(statistics.median(app_footprints), 2) if app_footprints else None,
        "withSampledHelpersMedianPhysicalFootprintMiB": (
            round(statistics.median(combined_footprints), 2) if combined_footprints else None
        ),
        "medianResidentMiB": round(statistics.median(memory), 2),
        "maxSampledResidentMiB": round(max(memory), 2),
        "residentChangeMiB": round(rss - rss0, 2),
        "systemBatteryPercentStart": before,
        "systemBatteryPercentEnd": after,
    }))


if __name__ == "__main__":
    main()
