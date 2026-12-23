from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch
from regression import LIMITS, MODES, RESPONSIVENESS, evaluate, repetitions, selected_modes


class ComparisonTests(unittest.TestCase):
    def results(self, metric, before, after):
        # Supply all metrics for this mode, changing just the one under test.
        mode, key = metric
        row = {name: 0.0 for group, name in LIMITS if group == mode}
        return evaluate({mode: {label: [{**row, key: x} for x in values]
                                 for label, values in [("before", before), ("after", after)]}})

    def test_all_standard_modes_have_limits(self):
        self.assertEqual(set(MODES), {mode for mode, _ in LIMITS} - {"lid-only", "island-stress", *RESPONSIVENESS})
        self.assertEqual(selected_modes("responsiveness"), RESPONSIVENESS)

    def test_opening_samples_are_balanced_without_extending_idle_measurements(self):
        for mode in ("startup-only", "essentials-first", "island-first", "settings-first", "player-first", "hover-first"):
            self.assertEqual(repetitions(mode, 2), 20)
            self.assertEqual(repetitions(mode, 24), 24)
        self.assertEqual(repetitions("idle", 2), 2)
        self.assertEqual(repetitions("island-memory", 2), 4)
        self.assertEqual(repetitions("island-memory", 6), 6)
        self.assertEqual(repetitions("suite", 2), 6)

    def test_essentials_checks_launch_and_direct_opening(self):
        for name in ("background_ready_ms", "displayed_ms"):
            metric = ("essentials-first", name)
            _, flags = self.results(metric, [100, 105], [155, 150])
            self.assertEqual(flags, ["/".join(metric)])

    def test_openings_reuses_one_build_pair_and_excludes_long_idle_runs(self):
        self.assertEqual(selected_modes("openings"), ("startup-only", "essentials-first", "island-first",
                                                      "settings-first", "player-first", "hover-first"))
        self.assertEqual(selected_modes("idle"), ("idle",))
        self.assertEqual(selected_modes(None), MODES)
        self.assertEqual(selected_modes(None, lid=True), (*MODES, "lid-only"))

    def test_idle_noise(self):
        _, flags = self.results(("idle", "settled_cpu_pct"), [0, 0], [0.01, 0.03])
        self.assertEqual(flags, [])

    def test_relative_tolerance(self):
        _, flags = self.results(("startup-only", "background_ready_ms"), [400], [430])
        self.assertEqual(flags, [])

    def test_display_regression_even_when_layout_is_unchanged(self):
        metric = ("player-first", "displayed_ms")
        _, flags = self.results(metric, [60, 62], [75, 76])
        self.assertEqual(flags, ["/".join(metric)])

    def test_memory_after_island_eviction(self):
        metric = ("island-memory", "after_eviction_with_helpers_MiB")
        _, flags = self.results(metric, [24, 25], [29, 30])
        self.assertEqual(flags, ["/".join(metric)])

    def test_transition_stall_after_repeated_opens(self):
        metric = ("island-memory", "transition_gap_ms")
        _, flags = self.results(metric, [17, 18], [58, 61])
        self.assertEqual(flags, ["/".join(metric)])

    def test_transition_and_launch_costs_are_checked_separately(self):
        for metric in [("startup-only", "launch_cpu_ms"),
                       *(("island-memory", key) for key in ("reopen_display_ms", "close_display_ms",
                         "seven_cycles_cpu_ms", "interrupted_cpu_ms", "lifetime_cpu_ms", "open_app_MiB", "closed_app_MiB"))]:
            with self.subTest(metric=metric):
                _, flags = self.results(metric, [100, 105], [300, 310])
                self.assertEqual(flags, ["/".join(metric)])

    def test_stalled_measurement_has_a_deadline_even_while_reading_stdout(self):
        comparison = runpy.run_path(str(Path(__file__).with_name("compare-mac.py")))
        command = [sys.executable, "-c", "import time; time.sleep(10)"]
        with self.assertRaisesRegex(TimeoutError, "Timed out"):
            with comparison["measured_process"](command, timeout=0.1) as proc:
                proc.stdout.read()
        self.assertIsNotNone(proc.returncode)

    def test_mac_transition_signals_and_footprint_phases(self):
        comparison = runpy.run_path(str(Path(__file__).with_name("compare-mac.py")))
        signals = [
            "BACKGROUND_READY", "IDLE before_open 0 8", "DISPLAYED 28", "ISLAND_FIRST 25",
            "TRANSITION_GAP 18", "REVERSAL_DURATION 4650", "FOOTPRINT open", "TRANSITIONS 4.5 2 321 423",
            "FOOTPRINT closed", "IDLE after_idle 0.008 8", "LIFETIME_CPU 996",
            "RETAINED 1", "IDLE_REOPEN 6", "FOOTPRINT after_eviction", "COLD_REOPEN 21",
        ]
        phases = []
        def observe(pid, phase, row):
            phases.append(phase)
            row[phase + "_app_MiB"] = 20 + len(phases)

        with patch("subprocess.Popen") as popen, patch("subprocess.check_output", return_value="42 1 26624"):
            process = popen.return_value.__enter__.return_value
            process.pid = 42
            process.wait.return_value = 0
            process.stdout = signals
            row = comparison["background"]("Brim", "island-memory", observe=observe)
            self.assertEqual(phases, ["before_open", "open", "closed", "after_idle", "after_eviction"])
            self.assertEqual([row["open_app_MiB"], row["closed_app_MiB"]], [22, 23])
            self.assertEqual([row["reopen_display_ms"], row["close_display_ms"]], [4.5, 2])
            self.assertEqual([row["seven_cycles_cpu_ms"], row["interrupted_cpu_ms"]], [321, 423])
            self.assertEqual(row["lifetime_cpu_ms"], 996)
            self.assertEqual(row["reversal_duration_ms"], 4650)
            self.assertEqual(row["after_idle_cpu_pct"], 0.1)
            self.assertEqual(row["retained_after_idle"], 1)
            self.assertEqual([row["idle_reopen_ms"], row["cold_reopen_ms"]], [6, 21])
            process.stdout = signals[:-1]
            with self.assertRaisesRegex(RuntimeError, "Incomplete"):
                comparison["background"]("Brim", "island-memory", observe=observe)

    def test_stress_requires_all_cycles_and_reports_only_available_rates(self):
        self.assertEqual(selected_modes("island-memory"), ("island-memory", "island-stress"))
        self.assertEqual(repetitions("island-stress", 2), 2)
        comparison = runpy.run_path(str(Path(__file__).with_name("compare-mac.py")))
        signals = ["BACKGROUND_READY", "MAX_HZ 60", "CADENCE 60 16.7 35 4 200", "FOOTPRINT cycles_0"]
        for n in range(50, 201, 50):
            signals += ["BLOCK_CPU 77", f"FOOTPRINT cycles_{n}"]
        signals.append("FOOTPRINT released")
        with patch("subprocess.Popen") as popen:
            process = popen.return_value.__enter__.return_value
            process.wait.return_value = 0
            process.stdout = signals
            row = comparison["background"]("Brim", "island-stress")
            self.assertEqual(row["cycles_200_cpu_ms"], 308)
            self.assertEqual(row["callbacks_60_long_pct"], 2)
            self.assertNotIn("callbacks_120_median_ms", row)
            process.stdout = signals[:-1]
            with self.assertRaisesRegex(RuntimeError, "Incomplete"):
                comparison["background"]("Brim", "island-stress")

    def test_responsiveness_needs_every_stall(self):
        comparison = runpy.run_path(str(Path(__file__).with_name("compare-mac.py")))
        signals = ["BACKGROUND_READY", "MENU_ITEMS 9", "STALL menu_read 2.5", "STALL frozen_close 0.4", "STALL frozen_switch 1.5"]
        with patch("subprocess.Popen") as popen:
            process = popen.return_value.__enter__.return_value
            process.wait.return_value = 0
            process.stdout = signals
            row = comparison["background"]("Brim", "frozen-app")
            self.assertEqual([row["menu_items"], row["menu_read_ms"], row["frozen_switch_ms"]], [9, 2.5, 1.5])
            process.stdout = signals[:-1]
            with self.assertRaisesRegex(RuntimeError, "Incomplete"):
                comparison["background"]("Brim", "frozen-app")

    def test_large_shelf_and_bookmark_regressions(self):
        for name in ("shelf_add_1000", "shelf_select_20_of_1000", "bookmark_edit_100"):
            with self.subTest(name=name):
                _, flags = self.results(("suite", name), [6, 7, 9], [20, 22, 23])
                self.assertEqual(flags, ["suite/" + name])

    def test_incomplete_pairs_do_not_pass(self):
        for after in ([], [float("nan")], [float("inf")], [-1], [1, 2]):
            with self.subTest(after=after), self.assertRaises(ValueError):
                self.results(("startup-only", "background_ready_ms"), [1], after)

    def test_memory_growth_with_outlier(self):
        metric = ("idle", "settled_with_helpers_MiB")
        summary, flags = self.results(metric, [16, 16, 100], [21, 21, 21])
        self.assertEqual(flags, ["/".join(metric)])
        self.assertEqual(summary[flags[0]], [16, 21])


if __name__ == "__main__":
    unittest.main()
