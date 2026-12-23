"""Build and run instrumented release apps from committed snapshots on one Mac."""
from contextlib import contextmanager
from itertools import permutations
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
from threading import Timer
import time

BASE = "520da36d77314f7af36b2d936f19062835c8f564"
PREVIOUS = "fa0d51ae8d44a0190d8c607c2c191233e3bc0274"
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]


def replace(path, anchor, replacement):
    text = path.read_text()
    if text.count(anchor) != 1:
        raise ValueError(f"Expected one {anchor!r} in {path}")
    path.write_text(text.replace(anchor, replacement))


def prepare(root, ref, *, isolated=False):
    root.mkdir()
    archive = subprocess.check_output(["git", "archive", "--format=tar", ref], cwd=REPO)
    subprocess.run(["tar", "-xf", "-"], cwd=root, input=archive, check=True)
    source = root / "Sources/Brim"
    entry = source / "App/BrimApp.swift"
    replace(entry, "        statusBar = StatusBarController(model: model)", """
        precondition(AppEnvironment.isSmokeTest)
        model.preferences.showOnExternal = true
        model.preferences.level = .everything
        AppMeasurements.prepareOpening(model)
        statusBar = StatusBarController(model: model)""")
    if isolated:
        replace(source / "App/AppEnvironment.swift", 'static let smokeSuite = "dk.jonasgandrup.Sense.SmokeTest"',
                'static let smokeSuite = "dk.jonasgandrup.Sense.Performance"')
        anchor = "        model.preferences.level = .everything"
        replace(entry, anchor, """
        model.preferences.level = CommandLine.arguments.contains("--essentials-first") ? .essentials : .everything
        model.preferences.lidEffectEnabled = CommandLine.arguments.contains("--lid-only")""")
    # A separate launch stops before the smoke flag opens Settings. The
    # standard comparison below retains its original startup and workloads.
    anchor = "        if let page = AppEnvironment.reopensSettingsPage"
    replace(entry, anchor, """
        if CommandLine.arguments.contains("--measure-background") {
            Task { @MainActor in
                try? await AppMeasurements.background(model)
                NSApp.terminate(nil)
            }
            return
        }
""" + anchor)
    replace(entry, "        #if DEBUG\n        if AppEnvironment.isSmokeTest {", """
        Task { @MainActor in
            try! await AppMeasurements.run(model)
            NSApp.terminate(nil)
        }
        #if DEBUG
        if AppEnvironment.isSmokeTest {""")
    (source / "AppMeasurements.swift").write_bytes((HERE / "AppMeasurements.swift").read_bytes())
    # The historical snapshots predate explicit surface eviction.
    controller = source / "Features/Notch/NotchController.swift"
    if not controller.exists() or "func discardIdleSurface()" not in controller.read_text():
        for receiver in ("model.notch", "island"):
            replace(source / "AppMeasurements.swift", receiver + ".discardIdleSurface()",
                    'signal("INTERRUPTED unsupported")')
    if (source / "App/LoginItem.swift").exists():
        replace(root / "build.sh", "\nswift build --disable-sandbox --build-system native --cache-path",
                "\nswift build -Xswiftc -DASYNC_LOGIN_ITEM --disable-sandbox --build-system native --cache-path")
    if ref == BASE:
        # The unmodified setter crashes Swift 6.3.3 IRGen. This is the entire
        # compatibility change from 39c6a92, also present in both newer apps.
        replace(source / "Features/Notch/NowPlayingPane.swift",
                "set: seek)", "set: { value in seek(value) })")
        replace(root / "build.sh", "\nswift build --disable-sandbox --build-system native --cache-path",
                "\nswift build -Xswiftc -DORIGINAL_BRIM --disable-sandbox --build-system native --cache-path")


def build(root, ref, *, isolated=False):
    print("Building", ref, flush=True)
    prepare(root, ref, isolated=isolated)
    env = dict(os.environ, BRIM_SIGN_IDENTITY="-")
    subprocess.run(["./build.sh", "release"], cwd=root, env=env, check=True)
    return root / "dist/Brim.app/Contents/MacOS/Brim"


@contextmanager
def measured_process(command, timeout=120):
    """Bound even a blocked stdout read. Only stop the test process we started."""
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        expired = False

        def stop():
            nonlocal expired
            if proc.poll() is None:
                expired = True
                proc.kill()

        watchdog = Timer(timeout, stop)
        watchdog.start()
        try:
            yield proc
        finally:
            watchdog.cancel()
            watchdog.join()
            if expired:
                raise TimeoutError(f"Timed out after {timeout}s running {command}")


def launch(executable, checks):
    start = time.perf_counter()
    with measured_process([executable, "--smoke-test"]) as proc:
        rows = {}
        for line in proc.stdout:
            if line.strip() == "SETTINGS_READY":
                rows["settings_ready"] = (time.perf_counter() - start) * 1000
            elif line.startswith("SAMPLE "):
                _, name, value, check = line.split()
                rows[name] = float(value)
                if checks.setdefault(name, check) != check:
                    raise ValueError(f"Different results for {name}")
        _, status, usage = os.wait4(proc.pid, 0)
        proc.returncode = os.waitstatus_to_exitcode(status)
        if proc.returncode or "settings_ready" not in rows or "search_200" not in rows:
            raise RuntimeError(f"Incomplete run of {executable}, exit {proc.returncode}")
    rows["suite_wall"] = (time.perf_counter() - start) * 1000
    rows["suite_cpu"] = (usage.ru_utime + usage.ru_stime) * 1000
    rows["peak_RSS_MiB"] = usage.ru_maxrss / 1048576
    return rows


def resident_memory(pid):
    # ps reports KiB. Keep child processes separate since shared pages can
    # occur in both RSS totals. No process names or arguments are collected.
    output = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss="], text=True)
    records = [tuple(map(int, line.split())) for line in output.splitlines() if line.strip()]
    parent = next(rss for process, _, rss in records if process == pid)
    children = sum(rss for _, owner, rss in records if owner == pid)
    return parent / 1024, children / 1024


def background(executable, mode="idle", *, observe=None):
    command = [executable, "--smoke-test", "--measure-background"]
    if mode != "idle":
        command.append("--" + mode)
    row = {}
    extra = {}
    start = time.perf_counter()
    interruption = None
    blocks = []
    checkpoints = []
    with measured_process(command) as proc:
        for line in proc.stdout:
            if line.strip() == "BACKGROUND_READY":
                row["background_ready_ms"] = (time.perf_counter() - start) * 1000
            elif line.startswith("LAUNCH_CPU "):
                row["launch_cpu_ms"] = float(line.split()[1])
            elif line.startswith("HOVER_FIRST "):
                _, hover, releases = line.split()
                row["hover_first_ms"] = float(hover)
                row["mouse_releases_1000"] = float(releases)
            elif line.startswith("ISLAND_FIRST "):
                row["island_first_ms"] = float(line.split()[1])
            elif line.startswith("INTERRUPTED "):
                interruption = line.split()[1]
            elif line.startswith("DISPLAYED "):
                _, display = line.split()
                row["displayed_ms"] = float(display)
            elif line.startswith("STALL "):
                _, name, elapsed = line.split()
                row[name + "_ms"] = float(elapsed)
            elif line.startswith("MENU_ITEMS "):
                extra["menu_items"] = int(line.split()[1])
            elif line.startswith("RETAINED "):
                row["retained_after_idle"] = int(line.split()[1])
            elif line.startswith("IDLE_REOPEN "):
                row["idle_reopen_ms"] = float(line.split()[1])
            elif line.startswith("COLD_REOPEN "):
                row["cold_reopen_ms"] = float(line.split()[1])
            elif line.startswith("LIFETIME_CPU "):
                row["lifetime_cpu_ms"] = float(line.split()[1])
            elif line.startswith("REVERSAL_DURATION "):
                row["reversal_duration_ms"] = float(line.split()[1])
            elif line.startswith("TRANSITION_GAP "):
                row["transition_gap_ms"] = float(line.split()[1])
            elif line.startswith("TRANSITIONS "):
                _, opened, closed, cpu, interrupted = line.split()
                row["reopen_display_ms"] = float(opened)
                row["close_display_ms"] = float(closed)
                row["seven_cycles_cpu_ms"] = float(cpu)
                row["interrupted_cpu_ms"] = float(interrupted)
            elif line.startswith("MAX_HZ "):
                row["display_max_hz"] = int(line.split()[1])
            elif line.startswith("CADENCE "):
                _, hz, median, p95, long, total = line.split()
                prefix = "callbacks_" + hz + "_"
                extra[prefix + "median_ms"] = float(median)
                extra[prefix + "p95_ms"] = float(p95)
                extra[prefix + "long_pct"] = 100 * int(long) / int(total)
                extra[prefix + "count"] = int(total)
            elif line.startswith("BLOCK_CPU "):
                blocks.append(float(line.split()[1]))
            elif line.startswith("FOOTPRINT "):
                phase = line.split()[1]
                checkpoints.append(phase)
                if observe:
                    observe(proc.pid, phase, extra)
            elif line.startswith("IDLE "):
                _, phase, cpu, seconds = line.split()
                row[phase + "_cpu_pct"] = float(cpu) * 100 / float(seconds)
                row[phase + "_seconds"] = float(seconds)
                if observe:
                    observe(proc.pid, phase, extra)
                rss, children = resident_memory(proc.pid)
                row[phase + "_rss_MiB"] = rss
                row[phase + "_children_MiB"] = children
            elif line.startswith("INTERACTIONS "):
                _, first, reopen, cold, expand = line.split()
                row["first_settings_ms"] = float(first)
                row["reopen_settings_ms"] = float(reopen)
                row["later_settings_ms"] = float(cold)
                row["expand_ms"] = float(expand)
        if mode == "island-stress":
            if len(blocks) != 4 or checkpoints != ["cycles_0", "cycles_50", "cycles_100", "cycles_150", "cycles_200", "released"]:
                raise RuntimeError("Incomplete island stress run")
            row["cycles_200_cpu_ms"] = sum(blocks)
        expected = {"island-stress": 3, "startup-only": 2, "essentials-first": 3, "island-first": 3, "settings-first": 3, "player-first": 3,
                    "hover-first": 3, "clipboard-images": 4, "frozen-app": 4, "lid-only": 9, "island-memory": 21, "idle": 18}[mode]
        status = proc.wait()
        if interruption:
            raise RuntimeError(f"Interrupted {mode} run ({interruption}). Check desktop activity, sensor and permissions.")
        if status or "background_ready_ms" not in row or len(row) != expected:
            raise RuntimeError(f"Incomplete background run of {executable}")
    return {**row, **extra}


def compare_background(apps):
    samples = {label: [] for label in apps}
    labels = list(apps)
    # Adjacent launch measurements are less exposed to changing host load
    # than starts separated by the long idle intervals.
    # Keep hover and direct expansion in separate fresh processes.
    for mode, marker in [("startup-only", "BRIM_START_RUN"), ("island-first", "BRIM_ISLAND_RUN"),
                         ("hover-first", "BRIM_HOVER_RUN")]:
        for group, order in enumerate(permutations(apps), 1):
            for label in order:
                row = background(apps[label], mode)
                print(marker, group, label, json.dumps(row), flush=True)
    # Rotate first position equally. All builds exercise both quick and delayed reopening.
    for index in range(len(labels)):
        for label in labels[index:] + labels[:index]:
            row = background(apps[label])
            samples[label].append(row)
            print("BRIM_IDLE_RUN", index + 1, label, json.dumps(row, sort_keys=True), flush=True)
    for name in samples[labels[0]][0]:
        medians = [statistics.median(r[name] for r in samples[label]) for label in labels]
        print("BRIM_IDLE_RESULT", name, *medians)


def compare():
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
    print(platform.platform(), platform.machine(), BASE, PREVIOUS, head, flush=True)
    checks = {}
    with tempfile.TemporaryDirectory() as temp:
        apps = {"original": build(Path(temp) / "original", BASE),
                "previous": build(Path(temp) / "previous", PREVIOUS),
                "optimized": build(Path(temp) / "optimized", head)}
        results = {label: [] for label in apps}
        # Prime each bundle once. Every version then runs first, second and last twice.
        for executable in apps.values():
            launch(executable, checks)
        for group, order in enumerate(permutations(apps), 1):
            for label in order:
                row = launch(apps[label], checks)
                if set(row) != set(checks) | {"settings_ready", "suite_cpu", "suite_wall", "peak_RSS_MiB"}:
                    raise RuntimeError(f"Different workloads for {label}")
                results[label].append(row)
                print("BRIM_RUN", group, label, json.dumps(row, sort_keys=True), flush=True)
        compare_background(apps)
    print("Medians in ms except peak_RSS_MiB. Original, previous, optimized, original / optimized.")
    for name in results["original"][0]:
        before, prior, after = [statistics.median(r[name] for r in results[label]) for label in apps]
        print(f"BRIM_RESULT {name} {before:.5f} {prior:.5f} {after:.5f} {before / after:.3f}")


if __name__ == "__main__":
    if platform.system() != "Darwin":
        raise SystemExit("Run the app comparison on a Mac.")
    compare()
