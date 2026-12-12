"""Live sync progress in scripts/gdrive-sync.py (USER 2026-12-12: the Google Drive tray
showed no percentage during a sync, so it looked stuck).

Run: python3 test-gdrive-progress.py SCRIPT   (rclone on PATH).  Uses a throwaway HOME.
"""
import atexit
import importlib.util
import os
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

script = Path(sys.argv[1]).resolve()
home = Path(tempfile.mkdtemp())
atexit.register(shutil.rmtree, home, True)
os.environ["HOME"] = str(home)  # the module derives its config/log/icon paths from HOME
spec = importlib.util.spec_from_file_location("gdrive_sync", script)
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)

failures = []


def check(ok, msg):
    if not ok:
        failures.append(msg)


# 1. Lines exactly as rclone 1.76 prints them with --stats-one-line (sync and bisync).
p = g.parse_stats_line("2026/12/12 09:10:42 INFO  :     3.988 MiB / 9 MiB, 44%, 3.988 MiB/s, ETA 1s")
check(p == {"done": "3.988 MiB", "total": "9 MiB", "percent": 44, "speed": "3.988 MiB/s", "eta": "1s"}, f"parse 44%: {p}")
p = g.parse_stats_line("2026/12/12 09:10:47 INFO  :     4.988 MiB / 9 MiB, 55%, 0 B/s, ETA -")
check(p and p["percent"] == 55 and p["speed"] == "0 B/s" and p["eta"] == "-", f"parse stalled: {p}")
p = g.parse_stats_line("2026/12/12 09:10:46 INFO  :         9 MiB / 9 MiB, 100%, 2.249 MiB/s, ETA 0s")
check(p and p["percent"] == 100, f"parse 100%: {p}")
idle = g.parse_stats_line("2026/12/12 09:11:00 INFO  :         0 B / 0 B, -, 0 B/s, ETA -")
check(idle and idle["percent"] is None, f"parse nothing queued: {idle}")
p = g.parse_stats_line("2026/12/12 09:11:00 INFO  :    1.500 GiB / 12.250 GiB, 12%, 48.000 MiB/s, ETA 3m49s")
check(p and p["total"] == "12.250 GiB" and p["eta"] == "3m49s", f"parse GiB: {p}")
for other in ["2026/12/12 09:10:45 INFO  : f1.bin: Copied (new)", "INFO  : Bisync successful", ""]:
    check(g.parse_stats_line(other) is None, f"not a stats line: {other!r}")

# 2. Text shown on hover and in the menu.
s44 = g.parse_stats_line("INFO  :     3.988 MiB / 9 MiB, 44%, 3.988 MiB/s, ETA 1s")
check(g.format_progress(s44) == "44% · 3.988 MiB of 9 MiB · 3.988 MiB/s · ETA 1s", g.format_progress(s44))
check(g.format_progress(idle) == "checking files…", "nothing queued yet must read 'checking files…'")
check(g.format_progress(None) == "checking files…", "before the first stats line")
check(g.progress_summary([("Docs", s44)]) == "Syncing Docs: 44% · 3.988 MiB of 9 MiB · 3.988 MiB/s · ETA 1s",
      g.progress_summary([("Docs", s44)]))
check(g.progress_summary([("Docs", s44), ("Photos", None)]) == "Syncing 2 folders: Docs 44%, Photos checking…",
      g.progress_summary([("Docs", s44), ("Photos", None)]))
check(g.progress_summary([]) == "", "no folders -> no text")

# 3. Icon pie: 5 % steps, mean of the folders with known progress.
check(g.progress_icon_step([("a", s44)]) == 45, f"44% -> step {g.progress_icon_step([('a', s44)])}")
check(g.progress_icon_step([("a", None), ("b", idle)]) is None, "no known progress -> plain syncing icon")
s100 = g.parse_stats_line("INFO  :         9 MiB / 9 MiB, 100%, 2.249 MiB/s, ETA 0s")
check(g.progress_icon_step([("a", s44), ("b", s100), ("c", None)]) == 70, "mean of 44 and 100 -> 70")
for step in (0, 5, 50, 55, 100):
    root = ET.fromstring(g.progress_icon_svg(step))
    paths = root.findall("{http://www.w3.org/2000/svg}path")
    circles = root.findall("{http://www.w3.org/2000/svg}circle")
    wedge = [e for e in paths if e.get("d", "").startswith("M 48 48")]
    if step == 0:
        check(not wedge and len(circles) == 1, "0 %: empty badge")
    elif step == 100:
        check(len(circles) == 2, "100 %: full badge")
    else:
        check(len(wedge) == 1, f"{step} %: one wedge")
        large = wedge[0].get("d").split(" A ")[1].split()[3]
        check(large == ("1" if step > 50 else "0"), f"{step} %: large-arc flag {large}")
icon = Path(g.progress_icon_path(45))
check(icon.is_file() and icon.parent == home / ".cache/gdrive-sync/icons", f"icon written to {icon}")
check(g.progress_icon_path(45) == str(icon), "same step -> same file")

# 4. A real rclone job through sync_folder: the callback sees the stats live, the log keeps few.
src, dst = home / "local", home / "remote"
src.mkdir()
for i in range(3):
    (src / f"f{i}.bin").write_bytes(os.urandom(3 * 1024 * 1024))
os.environ["RCLONE_BWLIMIT"] = "2M"  # 9 MiB at 2 MiB/s: about 4 s, two or three stats lines
seen = []
ok, msg = g.RcloneOps.sync_folder(
    {"id": "t", "local_path": str(src), "remote_path": str(dst), "mode": "sync_up", "last_sync": "2026-12-12 09:00:00"},
    on_progress=seen.append,
)
check(ok, f"sync_folder failed: {msg}")
check(sorted(f.name for f in dst.iterdir()) == ["f0.bin", "f1.bin", "f2.bin"], "files not copied")
pcts = [s["percent"] for s in seen]
check(len(seen) >= 2, f"expected live stats every 2 s, got {pcts}")
check(pcts and pcts[-1] == 100, f"last stats must be 100 %: {pcts}")
check(any(x is not None and x < 100 for x in pcts), f"no stats while copying: {pcts}")
logged = [g.parse_stats_line(line) for line in g.LOG_FILE.read_text().splitlines()]
logged = [s for s in logged if s]
check(0 < len(logged) <= len(seen), f"log keeps the first, minutely and last stats only: {len(logged)} of {len(seen)}")
check(all(s["percent"] == 100 for s in logged[1:]), f"stats logged between minutes: {[s['percent'] for s in logged]}")

if failures:
    print("\n".join("FAIL: " + f for f in failures))
    sys.exit(1)
print(f"gdrive-progress: all checks passed (live stats {pcts})")
