"""Build and run instrumented release apps from committed snapshots on one Mac."""
from itertools import permutations
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time

BASE = "520da36d77314f7af36b2d936f19062835c8f564"
PREVIOUS = "eb555ac12a79e27bcffdd5ef24ddbf424f10c2a9"
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]


def replace(path, anchor, replacement):
    text = path.read_text()
    if text.count(anchor) != 1:
        raise ValueError(f"Expected one {anchor!r} in {path}")
    path.write_text(text.replace(anchor, replacement))


def prepare(root, ref):
    root.mkdir()
    archive = subprocess.check_output(["git", "archive", "--format=tar", ref], cwd=REPO)
    subprocess.run(["tar", "-xf", "-"], cwd=root, input=archive, check=True)
    source = root / "Sources/Brim"
    entry = source / "App/BrimApp.swift"
    replace(entry, "        statusBar = StatusBarController(model: model)", """
        precondition(AppEnvironment.isSmokeTest)
        model.preferences.showOnExternal = true
        model.preferences.level = .everything
        statusBar = StatusBarController(model: model)""")
    replace(entry, "        #if DEBUG\n        if AppEnvironment.isSmokeTest {", """
        Task { @MainActor in
            try! await AppMeasurements.run(model)
            NSApp.terminate(nil)
        }
        #if DEBUG
        if AppEnvironment.isSmokeTest {""")
    (source / "AppMeasurements.swift").write_bytes((HERE / "AppMeasurements.swift").read_bytes())
    if ref == BASE:
        # The unmodified setter crashes Swift 6.3.3 IRGen. This is the entire
        # compatibility change from 39c6a92, also present in both newer apps.
        replace(source / "Features/Notch/NowPlayingPane.swift",
                "set: seek)", "set: { value in seek(value) })")
    if ref in (BASE, PREVIOUS):
        flag = "ORIGINAL_BRIM" if ref == BASE else "PREVIOUS_BRIM"
        replace(root / "build.sh", "\nswift build --disable-sandbox --build-system native --cache-path",
                f"\nswift build -Xswiftc -D{flag} --disable-sandbox --build-system native --cache-path")


def build(root, ref):
    print("Building", ref, flush=True)
    prepare(root, ref)
    env = dict(os.environ, BRIM_SIGN_IDENTITY="-")
    subprocess.run(["./build.sh", "release"], cwd=root, env=env, check=True)
    return root / "dist/Brim.app/Contents/MacOS/Brim"


def launch(executable, checks):
    start = time.perf_counter()
    with subprocess.Popen([executable, "--smoke-test"], stdout=subprocess.PIPE, text=True) as proc:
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
    print("Medians in ms except peak_RSS_MiB. Original, previous, optimized, original / optimized.")
    for name in results["original"][0]:
        before, prior, after = [statistics.median(r[name] for r in results[label]) for label in apps]
        print(f"BRIM_RESULT {name} {before:.5f} {prior:.5f} {after:.5f} {before / after:.3f}")


if __name__ == "__main__":
    if platform.system() != "Darwin":
        raise SystemExit("Run the app comparison on a Mac.")
    compare()
