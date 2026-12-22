"""Data safety of the Drive sync scripts (audit 2026-12-22), with real rclone on
local directories standing in for the remote.

Run: python3 test-sync-safety.py SCRIPT   (rclone on PATH).  Uses a throwaway HOME.
"""
import atexit
import datetime
import importlib.util
import os
import shutil
import sys
import tempfile
from pathlib import Path

script = Path(sys.argv[1]).resolve()
home = Path(tempfile.mkdtemp())
atexit.register(shutil.rmtree, home, True)
os.environ["HOME"] = str(home)
spec = importlib.util.spec_from_file_location("sync_script", script)
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)

failures = []


def check(ok, msg):
    if not ok:
        failures.append(msg)


def make(name, mode, files=("a.txt", "b.txt", "c.txt")):
    local, remote = home / name / "local", home / name / "remote"
    local.mkdir(parents=True)
    remote.mkdir()
    for f in files:
        (remote if mode == "sync_down" else local).joinpath(f).write_text(f)
    entry = cfg.add_folder(str(local), str(remote), mode)
    return entry["id"], local, remote


def sync(fid, **once):
    """One run as the tray makes it: sync, then record the result."""
    folder = next(f for f in cfg.get_folders() if f["id"] == fid)
    ok, msg = g.RcloneOps.sync_folder({**folder, **once})
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    cfg.update_folder_status(fid, "idle" if ok else "error", last_sync=now, error="" if ok else msg)
    return ok, msg


g.CONFIG_DIR.mkdir(parents=True, exist_ok=True)
g.LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
cfg = g.ConfigManager()

# bisync: baseline once; a deletion stays deleted; a failure never forces --resync.
fid, local, remote = make("bi", "bisync")
ok, msg = sync(fid)
check(ok and (remote / "a.txt").exists(), f"first bisync builds the baseline: {msg}")
(local / "a.txt").unlink()
ok, msg = sync(fid)
check(ok and not (remote / "a.txt").exists(), f"a deletion propagates: {msg}")
(local / "b.txt").unlink()
shutil.rmtree(home / ".cache/rclone/bisync")  # listings lost: rclone wants --resync
ok, msg = sync(fid)
check(not ok and "resync" in msg, f"lost listings must be reported: {ok} {msg}")
ok, msg = sync(fid)
check(not ok and not (local / "b.txt").exists(), f"the run after a failure must not resync: {ok} {msg}")
ok, msg = sync(fid, force_resync=True)
check(ok and (local / "b.txt").exists(), f"asked-for resync works: {msg}")

# one-way, both directions.
for mode in ("sync_up", "sync_down"):
    fid, local, remote = make(mode, mode)
    src, dst = (local, remote) if mode == "sync_up" else (remote, local)
    ok, msg = sync(fid)
    check(ok and (dst / "a.txt").exists(), f"{mode} copies: {msg}")

    (src / "a.txt").unlink()
    (src / "b.txt").write_text("changed")
    ok, msg = sync(fid)
    folder = next(f for f in cfg.get_folders() if f["id"] == fid)
    backups = Path(g.backup_root(folder))
    kept = {p.name: p.read_text() for p in backups.rglob("*.txt")}
    check(ok and not (dst / "a.txt").exists(), f"{mode} mirrors the deletion: {msg}")
    check(kept == {"a.txt": "a.txt", "b.txt": "b.txt"}, f"{mode} keeps what it destroyed: {kept}")

    old = backups / "2000-01-01_00-00-00"
    old.mkdir()
    (old / "old.txt").write_text("old")
    (src / "new.txt").write_text("new")
    ok, msg = sync(fid)
    check(ok and not old.exists(), f"{mode} prunes backups past the keep time: {msg}")
    check(any(backups.rglob("a.txt")), f"{mode} keeps recent backups")

    for p in src.iterdir():
        p.unlink()
    before = sorted(p.name for p in dst.iterdir())
    ok, msg = sync(fid)
    check(not ok and "empty" in msg and sorted(p.name for p in dst.iterdir()) == before,
          f"{mode} refuses an empty source: {ok} {msg}")

g.MAX_DELETE = 2
fid, local, remote = make("many", "sync_up", files=[f"{i}.txt" for i in range(9)])
sync(fid)
for i in range(8):
    (local / f"{i}.txt").unlink()
ok, msg = sync(fid)
left = len(list(remote.glob("*.txt")))
check(not ok and "allow-deletes" in msg and left >= 7, f"mass deletion is stopped: {ok} {msg} left={left}")
ok, msg = sync(fid, allow_deletes=True)
check(ok and len(list(remote.glob("*.txt"))) == 1, f"allow-deletes goes through: {msg}")

if failures:
    sys.exit("\n".join(failures))
print("ok")
