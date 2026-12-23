#!/usr/bin/env python3
"""Alternate two release builds on a quiet Mac, checking absolute and relative changes."""
import argparse
import json
import math
from pathlib import Path
import platform
import runpy
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
# A flag requires exceeding BOTH tolerances. The absolute allowance keeps
# differences around the CPU measurement floor from becoming noisy ratios.
LIMITS = {
    ("startup-only", "background_ready_ms"): (0.15, 25),
    ("startup-only", "launch_cpu_ms"): (0.15, 25),
    ("essentials-first", "background_ready_ms"): (0.15, 25),
    ("essentials-first", "displayed_ms"): (0.20, 10),
    ("island-first", "island_first_ms"): (0.20, 10),
    ("island-first", "displayed_ms"): (0.20, 10),
    ("settings-first", "displayed_ms"): (0.20, 10),
    ("player-first", "displayed_ms"): (0.20, 10),
    ("hover-first", "hover_first_ms"): (0.15, 25),
    ("island-stress", "cycles_200_cpu_ms"): (0.25, 100),
    ("island-stress", "cycles_200_with_helpers_MiB"): (0.10, 3),
    ("island-stress", "released_with_helpers_MiB"): (0.10, 3),
    ("island-memory", "displayed_ms"): (0.20, 10),
    ("island-memory", "idle_reopen_ms"): (0.25, 4),
    ("island-memory", "cold_reopen_ms"): (0.25, 8),
    ("island-memory", "after_idle_with_helpers_MiB"): (0.10, 3),
    ("island-memory", "after_eviction_with_helpers_MiB"): (0.10, 3),
    ("island-memory", "reopen_display_ms"): (0.25, 2),
    ("island-memory", "close_display_ms"): (0.25, 2),
    ("island-memory", "seven_cycles_cpu_ms"): (0.20, 50),
    ("island-memory", "interrupted_cpu_ms"): (0.20, 50),
    ("island-memory", "lifetime_cpu_ms"): (0.15, 75),
    ("island-memory", "open_app_MiB"): (0.10, 3),
    ("island-memory", "closed_app_MiB"): (0.10, 3),
    ("island-memory", "transition_gap_ms"): (0.35, 18),
    ("hover-first", "mouse_releases_1000"): (0.25, 2),
    ("suite", "shelf_add_1000"): (0.25, 5),
    ("suite", "shelf_select_20_of_1000"): (0.25, 2),
    ("suite", "bookmark_edit_100"): (0.25, 3),
    ("suite", "peak_RSS_MiB"): (0.15, 10),
    ("suite", "island_layout_10"): (0.15, 3),
    ("suite", "suite_cpu"): (0.15, 50),
    ("idle", "settled_cpu_pct"): (0.25, 0.1),
    ("idle", "settled_with_helpers_MiB"): (0.10, 3),
    ("idle", "after_close_with_helpers_MiB"): (0.10, 4),
    ("idle", "first_settings_ms"): (0.20, 30),
    ("idle", "reopen_settings_ms"): (0.25, 12),
    ("idle", "later_settings_ms"): (0.25, 15),
    ("lid-only", "settled_cpu_pct"): (0.30, 0.2),
    ("clipboard-images", "clipboard_open_ms"): (0.25, 20),
    ("clipboard-images", "image_pin_ms"): (0.25, 20),
    ("clipboard-images", "image_pin_ready_ms"): (0.25, 100),
    ("frozen-app", "menu_read_ms"): (0.25, 5),
    ("frozen-app", "frozen_close_ms"): (0.25, 20),
    ("frozen-app", "frozen_switch_ms"): (0.25, 20),
}


def evaluate(records):
    failures = []
    summary = {}
    for (mode, key), (relative, absolute) in LIMITS.items():
        if mode not in records:
            continue
        metric = mode + "/" + key
        samples = [[r[key] for r in records[mode][label]] for label in ("before", "after")]
        if not samples[0] or len(samples[0]) != len(samples[1]):
            raise ValueError(f"Incomplete pairs for {metric}")
        if any(not math.isfinite(value) or value < 0 for group in samples for value in group):
            raise ValueError(f"Invalid measurement for {metric}")
        before, after = map(statistics.median, samples)
        summary[metric] = [before, after]
        if after - before > max(absolute, relative * before):
            failures.append(metric)
    return summary, failures


OPENINGS = ("startup-only", "essentials-first", "island-first", "settings-first", "player-first", "hover-first")
MODES = ("suite", *OPENINGS, "idle", "island-memory")
# How long large images and apps that stop answering hold up the main thread. The second needs Accessibility.
RESPONSIVENESS = ("clipboard-images", "frozen-app")


def selected_modes(mode, lid=False):
    if mode == "island-memory":
        # Run the longer endurance check only on a focused pass.
        return ("island-memory", "island-stress")
    if mode == "openings":
        return OPENINGS
    if mode == "responsiveness":
        return RESPONSIVENESS
    if mode:
        return (mode,)
    return (*MODES, "lid-only") if lid else MODES


def repetitions(mode, rounds):
    # Sample both launch orders twice before comparing transition times.
    if mode == "island-memory":
        return max(4, rounds)
    if mode in ("idle", "lid-only", "island-stress"):
        return rounds
    # Fresh process and window server costs vary considerably on hosted Macs.
    # Sample each opening path in both orders ten times before comparing medians.
    if mode in OPENINGS:
        return max(20, rounds)
    return max(6, rounds)


def measure(apps, rounds, modes, output):
    compare = runpy.run_path(str(HERE / "compare-mac.py"))
    profile = runpy.run_path(str(HERE.parent / "profile-brim.py"))

    def observe(pid, phase, row):
        _, processes = profile["sample"](pid)
        footprints = {child: profile["footprint"](child) for child in processes}
        if None in footprints.values():
            raise RuntimeError("A process disappeared during memory sampling. Repeat on a quiet desktop.")
        row[phase + "_app_MiB"] = footprints[pid]
        row[phase + "_with_helpers_MiB"] = sum(footprints.values())
        row[phase + "_helpers"] = len(processes) - 1

    checks = {}
    for executable in apps.values():
        subprocess.run(["codesign", "--verify", "--strict", executable.parents[2]], check=True)
        compare["launch"](executable, checks)
    records = {}
    for mode in modes:
        records[mode] = {label: [] for label in apps}
        for index in range(repetitions(mode, rounds)):
            for label in (list(apps) if index % 2 == 0 else reversed(list(apps))):
                if mode == "suite":
                    row = compare["launch"](apps[label], checks)
                    if set(row) != set(checks) | {"settings_ready", "suite_cpu", "suite_wall", "peak_RSS_MiB"}:
                        raise RuntimeError("Different release workloads")
                else:
                    row = compare["background"](apps[label], mode, observe=observe)
                records[mode][label].append(row)
                print(mode, index + 1, label, json.dumps(row), flush=True)
                output.write_text(json.dumps(records, indent=2) + "\n")
    return evaluate(records)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="6614fd540579be5788b322b034bc3264c546cc35")
    parser.add_argument("--rounds", type=int, default=4)
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--mode", choices=(*MODES, "openings", "island-stress", "responsiveness", *RESPONSIVENESS), help="compare a single workload or all startup and opening paths")
    scope.add_argument("--lid", action="store_true", help="also measure Lid Fold on a compatible laptop")
    parser.add_argument("--output", type=Path, default=REPO / "dist/performance.json")
    args = parser.parse_args()
    if platform.system() != "Darwin" or args.rounds < 2 or args.rounds % 2:
        parser.error("Use a Mac and an even number of rounds (at least two)")
    args.output.parent.mkdir(exist_ok=True, parents=True)
    compare = runpy.run_path(str(HERE / "compare-mac.py"))
    with tempfile.TemporaryDirectory() as temp:
        apps = {}
        for label, ref in [("before", args.base), ("after", "HEAD")]:
            sha = subprocess.check_output(["git", "rev-parse", "--verify", ref + "^{commit}"],
                                          cwd=REPO, text=True).strip()
            apps[label] = compare["build"](Path(temp) / label, sha, isolated=True)
        modes = selected_modes(args.mode, args.lid)
        summary, failures = measure(apps, args.rounds, modes, args.output)
        print(json.dumps(summary, indent=2))
        if failures:
            raise SystemExit("Check regressions in " + ", ".join(failures))


if __name__ == "__main__":
    main()
