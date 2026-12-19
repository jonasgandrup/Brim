"""Validate Brim's own-window rendering without publishing any captures."""
import json
from pathlib import Path
import sys

directory = Path(sys.argv[1])
report = json.loads((directory / "report.json").read_text())
pages = ["welcome", "general", "island", "window-switcher", "labs", "permissions"]
required = {f"{page}-{mode}.png" for page in pages for mode in ("light", "dark")}
required.update(["file-shelf-items.png", "file-shelf-empty.png", "island-expanded.png"])
rendered = set(report["rendered"])
print(f"{len(rendered)} distinct previews on {report['screens']} display(s), {report['notchedScreens']} notched")
errors = sorted(required - rendered)
if not report["menuBarIconVisible"]:
    errors.append("status icon unavailable")
if len(report["menuEntries"]) < 5:
    errors.append(f"only {len(report['menuEntries'])} status menu entries")
for name in sorted(rendered):
    with (directory / name).open("rb") as image:
        header = image.read(24)
        if (len(header) != 24 or not header.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")
                or int.from_bytes(header[16:20], "big") == 0 or int.from_bytes(header[20:24], "big") == 0):
            errors.append(name)

checks = ("applicationMenuCommands", "menuImagesOnOpen", "settingsWindow", "settingsHostReused", "settingsHostReleased", "settingsReopened", "islandTransitionsKeepPanelStable", "islandRapidTabChangesSettle",
          "islandPointerExitClosesPromptly", "nativeMenusRetainIsland", "switcherTucksIsland",
          "islandIdleHoverOpens", "islandHoverAfterTransitions")
for check in checks:
    if not report[check]:
        errors.append(check)
if "swipeHidesUntilSomethingNewArrives" not in report["activitiesAndPresentation"]:
    errors.append("missing swipe check")
for check, passed in report["activitiesAndPresentation"].items():
    if not passed:
        errors.append(check)
if errors:
    print("Hover checks", report["hoverChecks"])
    print("Transition state", report["islandTransitionState"])
    raise SystemExit("Failed rendering or interaction checks: " + ", ".join(errors))
print(f"Passed {len(checks)} window checks and {len(report['activitiesAndPresentation'])} activity checks")
