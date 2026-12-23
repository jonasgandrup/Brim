#!/usr/bin/env python3
"""Temporary: where the first Settings opening spends its time."""
from pathlib import Path
import os, runpy, statistics, subprocess, tempfile
HERE = Path(__file__).resolve().parent
c = runpy.run_path(str(HERE / "compare-mac.py"))
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp) / "head"
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    c["prepare"](root, head, isolated=True)
    c["replace"](root / "Sources/Brim/App/BrimApp.swift", "AppMeasurements.background(model)", "SettingsDiagnosis.run(model)")
    (root / "Sources/Brim/SettingsDiagnosis.swift").write_bytes((HERE / "SettingsDiagnosis.swift").read_bytes())
    subprocess.run(["./build.sh", "release"], cwd=root, env=dict(os.environ, BRIM_SIGN_IDENTITY="-"), check=True)
    exe = root / "dist/Brim.app/Contents/MacOS/Brim"
    variants = ("none", "controls", "settings", "window")
    rows = {v: {} for v in variants}
    for i in range(9):
        for v in variants:
            with c["measured_process"]([exe, "--smoke-test", "--measure-background", "--variant", v], timeout=30) as p:
                for line in p.stdout:
                    if line.startswith("STAGE "):
                        _, name, wall, cpu = line.split()
                        if i: rows[v].setdefault(name, []).append((float(wall), float(cpu)))
    names = list(dict.fromkeys(n for v in variants for n in rows[v]))
    for n in names:
        print("DIAG", n.ljust(18), *(("%s %.1f/%.1f" % (v, *(statistics.median(x[k] for x in rows[v][n]) for k in (0, 1)))).ljust(24) if n in rows[v] else (v + " -").ljust(24) for v in variants))
    with c["measured_process"]([exe, "--smoke-test", "--measure-background", "--sampled", "--variant", "none"], timeout=60) as p:
        for line in p.stdout:
            if line.strip() == "OPENING":
                subprocess.run(["sudo", "sample", str(p.pid), "3", "1", "-mayDie", "-file", "/tmp/s.txt"])
    print(Path("/tmp/s.txt").read_text())
