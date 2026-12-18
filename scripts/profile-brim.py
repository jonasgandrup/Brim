#!/usr/bin/env python3
"""Sample an already-running Brim with stock macOS tools. No privilege or app changes."""
import argparse
import json
import re
import statistics
import subprocess
import time


def battery():
    result = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True)
    match = re.search(r"(\d+)%", result.stdout)
    return int(match.group(1)) if match and "Battery Power" in result.stdout else None


def sample(pid):
    # Cumulative process CPU avoids the decaying average reported by ps %cpu.
    output = subprocess.check_output(
        ["ps", "-p", str(pid), "-o", "time=", "-o", "rss=", "-o", "comm="], text=True
    )
    cpu, rss, command = output.strip().split(None, 2)
    if command.rsplit("/", 1)[-1] != "Brim":
        raise SystemExit("The requested process is not Brim.")
    days, _, clock = cpu.rpartition("-")
    seconds = 0.0
    for part in clock.split(":"):
        seconds = seconds * 60 + float(part)
    return time.monotonic(), seconds + int(days or 0) * 86400, int(rss) / 1024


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
    before = battery()
    first, cpu0, rss0 = sample(pid)
    memory = [rss0]
    while True:
        time.sleep(min(2, max(0, args.seconds - (time.monotonic() - first))))
        now, cpu, rss = sample(pid)
        memory.append(rss)
        if now - first >= args.seconds:
            break
    after = battery()
    print("BrimProfile", json.dumps({
        "seconds": round(now - first, 2),
        "meanCPUPercentOfOneCore": round(100 * (cpu - cpu0) / (now - first), 3),
        "medianResidentMiB": round(statistics.median(memory), 2),
        "maxSampledResidentMiB": round(max(memory), 2),
        "residentChangeMiB": round(rss - rss0, 2),
        "systemBatteryPercentStart": before,
        "systemBatteryPercentEnd": after,
    }))


if __name__ == "__main__":
    main()
