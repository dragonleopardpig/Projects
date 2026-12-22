#!/usr/bin/env python3
"""
Google Drive Sync & Tray Manager for NixOS / Wayland
Manages rclone mount, bidirectional folder syncing (bisync), tray indicator,
settings GUI, and folder actions.
"""

import argparse
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time

CONFIG_DIR = Path.home() / ".config/gdrive-sync"
CONFIG_FILE = CONFIG_DIR / "config.json"
DEFAULT_MOUNT_POINT = Path.home() / "Google Drive"
LOG_FILE = Path.home() / ".local/state/gdrive-sync/sync.log"

# Search paths for custom icons
SCRIPT_DIR = Path(__file__).resolve().parent
ASSET_ICONS = SCRIPT_DIR.parent / "assets/gdrive-icons"
USER_ICONS = Path.home() / ".local/share/icons/hicolor/scalable/apps"


def get_icon_path(name: str) -> str:
    candidates = []
    if "GDRIVE_ICONS_DIR" in os.environ:
        candidates.append(Path(os.environ["GDRIVE_ICONS_DIR"]) / f"{name}.svg")
    candidates.extend([
        USER_ICONS / f"{name}.svg",
        Path.home() / "Projects/NixOS/assets/gdrive-icons" / f"{name}.svg",
        ASSET_ICONS / f"{name}.svg",
        ASSET_ICONS / f"{name}.png",
    ])
    for c in candidates:
        if c.exists():
            return str(c.resolve())
    # Fallback system icon names
    fallbacks = {
        "gdrive": "gdrive",
        "gdrive-syncing": "emblem-synchronizing",
        "gdrive-paused": "media-playback-pause",
        "gdrive-error": "dialog-warning",
    }
    return fallbacks.get(name, "gdrive")


# --- Live sync progress (USER 2026-12-12: "no live progress percentage shown, I have
# no idea it is working or stuck").  rclone runs with --stats 2s --stats-one-line;
# every line like "INFO  :     3.988 MiB / 9 MiB, 44%, 3.988 MiB/s, ETA 1s" updates the
# tray's hover title, its menu status line and a progress pie on the icon.
STATS_INTERVAL = "2s"
STATS_LOG_EVERY_S = 60  # the log keeps one stats line a minute (plus the last), not one per 2 s
_SIZE = r"[\d.]+ ?[KMGTPE]?i?B"
STATS_RE = re.compile(
    rf"INFO\s*:\s+(?P<done>{_SIZE}) / (?P<total>{_SIZE}), (?P<pct>\d+%|-), "
    rf"(?P<speed>{_SIZE}/s), ETA (?P<eta>\S+)"
)
PROGRESS_ICON_DIR = Path.home() / ".cache/gdrive-sync/icons"


def parse_stats_line(line: str) -> dict | None:
    """One rclone --stats-one-line line -> {done, total, percent (None if unknown), speed, eta}."""
    m = STATS_RE.search(line)
    if not m:
        return None
    pct = m["pct"]
    return {
        "done": m["done"],
        "total": m["total"],
        "percent": int(pct[:-1]) if pct.endswith("%") else None,
        "speed": m["speed"],
        "eta": m["eta"],
    }


def progress_known(p: dict | None) -> bool:
    """False while rclone is still comparing files (nothing queued yet: "0 B / 0 B, -")."""
    return bool(p) and p["percent"] is not None and not p["total"].startswith("0 ")


def format_progress(p: dict | None) -> str:
    if not progress_known(p):
        return "checking files…"
    eta = f" · ETA {p['eta']}" if p["eta"] not in ("-", "0s") else ""
    return f"{p['percent']}% · {p['done']} of {p['total']} · {p['speed']}{eta}"


def progress_summary(entries: list[tuple[str, dict | None]]) -> str:
    """Hover/menu text for the folders being synced: [(folder name, last stats or None)]."""
    if not entries:
        return ""
    if len(entries) == 1:
        name, p = entries[0]
        return f"Syncing {name}: {format_progress(p)}"
    parts = ", ".join(
        f"{name} {p['percent']}%" if progress_known(p) else f"{name} checking…" for name, p in entries
    )
    return f"Syncing {len(entries)} folders: {parts}"


def progress_icon_step(entries: list[tuple[str, dict | None]]) -> int | None:
    """Mean percent of the folders with known progress, in 5 % steps; None = none known yet."""
    known = [p["percent"] for _, p in entries if progress_known(p)]
    if not known:
        return None
    return min(100, int(round(sum(known) / len(known) / 5.0)) * 5)


def progress_icon_svg(step: int) -> str:
    """The Drive logo with a pie badge filled to `step` percent (the syncing icon's badge spot)."""
    import math

    cx, cy, r = 48, 48, 13
    if step >= 100:
        wedge = f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="#1A73E8" />'
    elif step <= 0:
        wedge = ""
    else:
        a = 2 * math.pi * step / 100.0
        x, y = cx + r * math.sin(a), cy - r * math.cos(a)
        large = 1 if step > 50 else 0
        wedge = (f'<path fill="#1A73E8" d="M {cx} {cy} L {cx} {cy - r} '
                 f'A {r} {r} 0 {large} 1 {x:.2f} {y:.2f} Z" />')
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">
  <path fill="#FFC107" d="M 22 4 L 42 4 L 62 39 L 42 39 Z" />
  <path fill="#4285F4" d="M 22 4 L 2 39 L 12 56 L 32 21 Z" />
  <path fill="#0F9D58" d="M 23 41 L 13 58 L 52 58 L 62 41 Z" />
  <!-- progress pie: {step} % -->
  <circle cx="{cx}" cy="{cy}" r="15" fill="#FFFFFF" stroke="#1A73E8" stroke-width="2" />
  {wedge}
</svg>
"""


def progress_icon_path(step: int) -> str:
    """Write (once) and return the progress icon for a 5 % step."""
    PROGRESS_ICON_DIR.mkdir(parents=True, exist_ok=True)
    path = PROGRESS_ICON_DIR / f"gdrive-progress-{step:03d}.svg"
    if not path.exists():
        tmp = path.with_suffix(".tmp")
        tmp.write_text(progress_icon_svg(step), encoding="utf-8")
        tmp.replace(path)
    return str(path)


def send_notification(title: str, message: str, icon: str = None, urgency: str = "normal"):
    notify_send = shutil.which("notify-send")
    if notify_send:
        try:
            icon_arg = icon or get_icon_path("gdrive")
            subprocess.run(
                [notify_send, "-a", "Google Drive", "-i", icon_arg, "-u", urgency, title, message],
                check=False,
            )
        except Exception:
            pass


class ConfigManager:
    def __init__(self):
        self.lock = threading.RLock()
        self.last_mtime = 0
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        self._data = self._load()

    def _load(self) -> dict:
        if CONFIG_FILE.exists():
            try:
                self.last_mtime = CONFIG_FILE.stat().st_mtime_ns
                with open(CONFIG_FILE, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    data.setdefault("remote", "gdrive")
                    data.setdefault("mount_point", str(DEFAULT_MOUNT_POINT))
                    data.setdefault("auto_sync_interval_minutes", 10)
                    data.setdefault("paused", False)
                    data.setdefault("folders", [])
                    return data
            except Exception as e:
                print(f"[gdrive-sync] Error reading {CONFIG_FILE}: {e}", file=sys.stderr)
        self.last_mtime = 0
        return {
            "remote": "gdrive",
            "mount_point": str(DEFAULT_MOUNT_POINT),
            "auto_sync_interval_minutes": 10,
            "paused": False,
            "notify_on_sync": False,
            "folders": [],
        }

    def has_changed_on_disk(self) -> bool:
        try:
            if CONFIG_FILE.exists():
                return CONFIG_FILE.stat().st_mtime_ns > self.last_mtime
        except Exception:
            pass
        return False

    def reload_if_needed(self):
        with self.lock:
            if self.has_changed_on_disk():
                self._data = self._load()

    @property
    def data(self) -> dict:
        self.reload_if_needed()
        return self._data

    @data.setter
    def data(self, value: dict):
        with self.lock:
            self._data = value

    def save(self):
        with self.lock:
            temp_file = CONFIG_FILE.with_suffix(".tmp")
            with open(temp_file, "w", encoding="utf-8") as f:
                json.dump(self._data, f, indent=2, ensure_ascii=False)
            temp_file.replace(CONFIG_FILE)
            try:
                self.last_mtime = CONFIG_FILE.stat().st_mtime_ns
            except Exception:
                pass

    def get_folders(self) -> list:
        with self.lock:
            self.reload_if_needed()
            return list(self._data.get("folders", []))

    def add_folder(self, local_path: str, remote_path: str, mode: str = "bisync", enabled: bool = True) -> dict:
        local_path = str(Path(local_path).resolve())
        with self.lock:
            self.reload_if_needed()
            for f in self._data["folders"]:
                if f["local_path"] == local_path:
                    if mode == "bisync" and (f.get("remote_path"), f.get("mode")) != (remote_path, mode):
                        f["baseline_pending"] = True
                    f["remote_path"] = remote_path
                    f["mode"] = mode
                    f["enabled"] = enabled
                    self.save()
                    return f

            folder_entry = {
                "id": f"folder-{int(time.time()*1000)}",
                "local_path": local_path,
                "remote_path": remote_path,
                "mode": mode,
                "enabled": enabled,
                "status": "idle",
                "last_sync": "Never",
                "last_error": "",
                "baseline_pending": mode == "bisync",
            }
            self._data["folders"].append(folder_entry)
            self.save()
            return folder_entry

    def remove_folder(self, folder_id: str):
        with self.lock:
            self.reload_if_needed()
            self._data["folders"] = [f for f in self._data["folders"] if f.get("id") != folder_id and f.get("local_path") != folder_id]
            self.save()

    def update_folder_status(self, folder_id: str, status: str, last_sync: str = None, error: str = ""):
        with self.lock:
            self.reload_if_needed()
            for f in self._data["folders"]:
                if f.get("id") == folder_id or f.get("local_path") == folder_id:
                    f["status"] = status
                    if last_sync:
                        f["last_sync"] = last_sync
                    f["last_error"] = error
                    if status == "idle" and last_sync:  # a success
                        f.pop("baseline_pending", None)
                    break
            self.save()


# --- Data safety (audit 2026-12-22) ---------------------------------------
# bisync: --resync only builds the first baseline (or when the user asks), never
# after a failure, because it copies back whatever was deleted on one side.
# One-way sync: never from an empty source, at most MAX_DELETE deletions, and
# replaced or deleted files are kept BACKUP_KEEP_DAYS days.
MAX_DELETE = 100
BACKUP_KEEP_DAYS = 30
BACKUP_DIR_NAME = ".sync-backups"
STAMP_FMT = "%Y-%m-%d_%H-%M-%S"


def backup_root(folder: dict) -> str:
    """Where a one-way sync moves the files it would otherwise destroy."""
    fid = str(folder.get("id") or "folder")
    if folder.get("mode") == "sync_down":
        return str(LOG_FILE.parent / "backups" / fid)
    remote = folder["remote_path"]
    if ":" in remote:
        return f"{remote.split(':', 1)[0]}:{BACKUP_DIR_NAME}/{fid}"
    return str(Path(remote).parent / BACKUP_DIR_NAME / fid)


def source_is_empty(rclone: str, source: str) -> bool:
    """True when the source is empty or cannot be listed."""
    try:
        listing = subprocess.run([rclone, "lsf", source, "--max-depth", "1"],
                                 capture_output=True, text=True, timeout=300)
    except Exception:
        return True
    names = [n for n in listing.stdout.splitlines() if n.rstrip("/") != BACKUP_DIR_NAME]
    return listing.returncode != 0 or not names


def prune_backups(rclone: str, root: str, now: datetime.datetime | None = None):
    """Remove the dated backup directories older than BACKUP_KEEP_DAYS."""
    limit = (now or datetime.datetime.now()) - datetime.timedelta(days=BACKUP_KEEP_DAYS)
    try:
        listing = subprocess.run([rclone, "lsf", root, "--dirs-only"],
                                 capture_output=True, text=True, timeout=300)
        for name in listing.stdout.splitlines():
            try:
                stamp = datetime.datetime.strptime(name.rstrip("/"), STAMP_FMT)
            except ValueError:
                continue
            if stamp < limit:
                subprocess.run([rclone, "purge", f"{root}/{name.rstrip('/')}"],
                               capture_output=True, text=True, timeout=600)
    except Exception:
        pass


class RcloneOps:
    @staticmethod
    def rclone_bin() -> str:
        for candidate in ["rclone", "/etc/profiles/per-user/thinky/bin/rclone", "/run/current-system/sw/bin/rclone"]:
            p = shutil.which(candidate)
            if p:
                return p
        return "rclone"

    @staticmethod
    def _drive_mount_id(remote: str, mount_point: Path) -> str | None:
        """Check the mount table without accessing a possibly stalled FUSE path."""
        escapes = str.maketrans({" ": r"\040", "\t": r"\011", "\n": r"\012", "\\": r"\134"})
        target = str(mount_point).translate(escapes)
        source = f"{remote}:".translate(escapes)
        matches = []
        for line in Path("/proc/self/mountinfo").read_text().splitlines():
            before, _, after = line.partition(" - ")
            fields = before.split()
            if len(fields) > 4 and fields[4] == target:
                matches.append((fields[0], fields[3], after.split()[:2]))
        if len(matches) == 1:
            mount_id, root, device = matches[0]
            if root == "/" and device == ["fuse.rclone", source]:
                return mount_id
        return None

    @classmethod
    def _list_folders(cls, target: str, timeout: int) -> list[str]:
        command = [
            cls.rclone_bin(), "lsjson", "--dirs-only", "--no-modtime", "--no-mimetype",
            "--contimeout", "5s", "--timeout", "10s", "--retries", "1",
            "--low-level-retries", "1", "--", target,
        ]
        process = subprocess.Popen(
            command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8",
        )
        try:
            output, error = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            process.stdout.close()
            process.stderr.close()
            # Waiting here can block even after SIGKILL if a FUSE request has stalled.
            process.poll()
            raise
        if process.returncode:
            error = error.strip()
            if "rateLimitExceeded" in error or "Quota exceeded" in error:
                raise RuntimeError("Google Drive is rate-limiting folder requests. Try again shortly.")
            raise RuntimeError(error or "rclone could not list the folder.")
        return sorted((item["Name"] for item in json.loads(output) or []), key=str.casefold)

    @classmethod
    def list_remote_folders(cls, remote: str, folder: str, mount_point: str) -> list[str]:
        """Reuse a matching Drive mount's directory cache before querying the API."""
        mount = Path(mount_point).expanduser().absolute()
        if not folder or all(part and part not in (".", "..") for part in folder.split("/")):
            try:
                mount_id = cls._drive_mount_id(remote, mount)
                if mount_id:
                    folders = cls._list_folders(str(mount / folder), timeout=3)
                    if cls._drive_mount_id(remote, mount) == mount_id:
                        return folders
            except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired):
                pass
        return cls._list_folders(f"{remote}:{folder}", timeout=20)

    @staticmethod
    def fusermount_bin() -> str:
        for candidate in ["/run/wrappers/bin/fusermount3", "fusermount3", "/run/wrappers/bin/fusermount", "fusermount"]:
            p = shutil.which(candidate)
            if p:
                return p
        return "fusermount3"

    @staticmethod
    def is_mounted(mount_point: str) -> bool:
        p = Path(mount_point).resolve()
        if not p.exists():
            return False
        try:
            with open("/proc/mounts", "r") as f:
                for line in f:
                    parts = line.split()
                    if len(parts) >= 2 and parts[1] == str(p):
                        return True
        except Exception:
            pass
        return os.path.ismount(str(p))

    @classmethod
    def mount_drive(cls, remote: str, mount_point: str) -> tuple[bool, str]:
        if cls.is_mounted(mount_point):
            return True, "Already mounted"
        Path(mount_point).mkdir(parents=True, exist_ok=True)

        # Check systemd user service first
        try:
            res = subprocess.run(["systemctl", "--user", "start", "gdrive-mount"], capture_output=True, text=True, timeout=15)
            if res.returncode == 0:
                cls.ensure_gtk_bookmark(mount_point, "Google Drive")
                return True, "Mounted successfully via systemd"
        except Exception:
            pass

        rclone = cls.rclone_bin()
        cmd = [
            rclone,
            "mount",
            f"{remote}:",
            str(mount_point),
            "--vfs-cache-mode=full",
            "--vfs-cache-max-size=10G",
            "--vfs-cache-max-age=24h",
            "--umask=077",
            "--dir-cache-time=1m",
            "--daemon",
        ]
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            if res.returncode == 0:
                cls.ensure_gtk_bookmark(mount_point, "Google Drive")
                return True, "Mounted successfully"
            return False, res.stderr or "Mount failed"
        except Exception as e:
            return False, str(e)

    @classmethod
    def unmount_drive(cls, mount_point: str) -> tuple[bool, str]:
        if not cls.is_mounted(mount_point):
            return True, "Not mounted"

        try:
            res = subprocess.run(["systemctl", "--user", "stop", "gdrive-mount"], capture_output=True, text=True, timeout=10)
            if res.returncode == 0:
                return True, "Unmounted successfully via systemd"
        except Exception:
            pass

        fuser = cls.fusermount_bin()
        try:
            res = subprocess.run([fuser, "-u", str(mount_point)], capture_output=True, text=True, timeout=10)
            if res.returncode == 0:
                return True, "Unmounted successfully"
            return False, res.stderr or "Unmount failed"
        except Exception as e:
            return False, str(e)

    @staticmethod
    def ensure_gtk_bookmark(path: str, label: str):
        bookmarks = Path.home() / ".config/gtk-3.0/bookmarks"
        uri = Path(path).resolve().as_uri()
        entry = f"{uri} {label}"
        try:
            content = bookmarks.read_text(encoding="utf-8") if bookmarks.exists() else ""
            if uri not in content:
                bookmarks.parent.mkdir(parents=True, exist_ok=True)
                with bookmarks.open("a", encoding="utf-8") as f:
                    if content and not content.endswith("\n"):
                        f.write("\n")
                    f.write(entry + "\n")
        except Exception:
            pass

    @staticmethod
    def _is_pid_alive(pid: int) -> bool:
        if pid <= 0:
            return False
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False

    @classmethod
    def sync_folder(cls, folder: dict, on_progress=None) -> tuple[bool, str]:
        """Run the folder's rclone job; on_progress(stats dict) is called every STATS_INTERVAL."""
        rclone = cls.rclone_bin()
        local_path = folder["local_path"]
        remote_path = folder["remote_path"]
        mode = folder.get("mode", "bisync")

        if not Path(local_path).exists():
            return False, f"Local path '{local_path}' does not exist"

        # Ensure local directory exists
        try:
            Path(local_path).mkdir(parents=True, exist_ok=True)
        except Exception:
            pass

        # Check for active bisync locks for this local path
        if mode == "bisync":
            cache_dir = Path.home() / ".cache/rclone/bisync"
            if cache_dir.exists():
                loc_pattern = local_path.replace("/", "_").strip("_")
                for lck in cache_dir.glob("*.lck"):
                    if loc_pattern in lck.name:
                        try:
                            lck_data = json.loads(lck.read_text(encoding="utf-8"))
                            lck_pid = int(lck_data.get("PID", 0))
                            if lck_pid > 0 and cls._is_pid_alive(lck_pid):
                                return False, f"Sync already in progress (PID {lck_pid})"
                            else:
                                lck.unlink(missing_ok=True)
                        except Exception:
                            pass

        # Ensure remote directory exists before syncing
        if ":" in remote_path:
            try:
                subprocess.run([rclone, "mkdir", remote_path], capture_output=True, text=True, timeout=60)
            except Exception:
                pass

        # A baseline (--resync) only for a folder that has none yet, or on request
        needs_resync = mode == "bisync" and bool(
            folder.get("force_resync")
            or folder.get("baseline_pending")
            or folder.get("last_sync") in ("Never", None, "", "null"))

        stats = ["--stats", STATS_INTERVAL, "--stats-one-line"]
        if mode == "bisync":
            cmd = [rclone, "bisync", local_path, remote_path, "--max-lock", "15m", "--resilient", "--recover", "--color", "NEVER", "--verbose", *stats]
            if needs_resync:
                cmd.append("--resync")
        elif mode in ("sync_up", "sync_down"):
            source, dest = (local_path, remote_path) if mode == "sync_up" else (remote_path, local_path)
            if source_is_empty(rclone, source):
                return False, (f"Not synced: '{source}' is empty or unreadable, "
                               "so syncing it would delete the other side")
            stamp = datetime.datetime.now().strftime(STAMP_FMT)
            cmd = [rclone, "sync", source, dest, "--verbose", *stats,
                   "--backup-dir", f"{backup_root(folder)}/{stamp}"]
            if ":" in remote_path and not remote_path.split(":", 1)[1].strip("/"):
                cmd += ["--exclude", f"/{BACKUP_DIR_NAME}/**"]
            if not folder.get("allow_deletes"):
                cmd += ["--max-delete", str(MAX_DELETE)]
        else:
            return False, f"Unknown sync mode: {mode}"

        def run_logged_cmd(command: list[str], timeout_s: int) -> tuple[int, str, str]:
            LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
            log_line = f"[{datetime.datetime.now().isoformat()}] RUN: {' '.join(command)}\n"
            stdout_chunks: list[str] = []
            stderr_chunks: list[str] = []
            with open(LOG_FILE, "a", encoding="utf-8") as log:
                log.write(log_line)
                log.flush()

            proc = subprocess.Popen(
                command,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
            )

            last_stats_logged = [0.0]

            def pump(stream, sink):
                try:
                    for line in iter(stream.readline, ""):
                        stats = parse_stats_line(line)
                        if stats is not None:
                            if on_progress is not None:
                                try:
                                    on_progress(stats)
                                except Exception:
                                    pass
                            now = time.monotonic()
                            if now - last_stats_logged[0] < STATS_LOG_EVERY_S and stats["percent"] != 100:
                                continue
                            last_stats_logged[0] = now
                        sink.append(line)
                        with open(LOG_FILE, "a", encoding="utf-8") as f:
                            f.write(line)
                            f.flush()
                except Exception:
                    pass
                finally:
                    stream.close()

            t_out = threading.Thread(target=pump, args=(proc.stdout, stdout_chunks), daemon=True)
            t_err = threading.Thread(target=pump, args=(proc.stderr, stderr_chunks), daemon=True)
            t_out.start()
            t_err.start()

            try:
                ret = proc.wait(timeout=timeout_s)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                with open(LOG_FILE, "a", encoding="utf-8") as f:
                    f.write(f"[{datetime.datetime.now().isoformat()}] KILLED: process timed out after {timeout_s}s\n")
                    f.flush()
                raise

            t_out.join(timeout=3)
            t_err.join(timeout=3)
            with open(LOG_FILE, "a", encoding="utf-8") as f:
                f.write(f"EXIT: {ret}\n")
                f.flush()

            return ret, "".join(stdout_chunks), "".join(stderr_chunks)

        timeout_s = 14400 if needs_resync else 3600
        try:
            retcode, stdout_str, stderr_str = run_logged_cmd(cmd, timeout_s)

            if retcode == 0:
                if mode in ("sync_up", "sync_down"):
                    prune_backups(rclone, backup_root(folder))
                return True, "Sync completed successfully"

            if mode == "bisync" and ("Must run --resync to recover" in stderr_str
                                     or "cannot find prior Path1 or Path2 listings" in stderr_str):
                return False, ("The two sides need a new baseline. Check them, then run: "
                               f'gdrive-control resync "{local_path}" (this copies back deleted files)')
            if "--max-delete threshold reached" in stderr_str:
                return False, (f"Stopped: more than {MAX_DELETE} files would be deleted. If that is "
                               f'intended, run: gdrive-control allow-deletes "{local_path}"')

            # Parse meaningful error message
            error_lines = [
                line.replace("ERROR :", "").strip()
                for line in stderr_str.splitlines()
                if "ERROR :" in line and "Must run --resync to recover" not in line and "Bisync aborted" not in line
            ]
            if error_lines:
                err_msg = error_lines[-1]
            elif stderr_str:
                err_msg = stderr_str.strip().splitlines()[-1]
            else:
                err_msg = f"Sync failed with exit code {retcode}"

            return False, err_msg
        except subprocess.TimeoutExpired:
            return False, "Sync timed out"
        except Exception as e:
            return False, str(e)



# ----------------------------------------------------------------------
# GOOGLE DRIVE ACCOUNT MANAGEMENT
# ----------------------------------------------------------------------

class AccountManager:
    """Manages Google Drive account profile, storage quota, and auth flow."""

    ACCOUNT_FILE = CONFIG_DIR / "account.json"
    AVATAR_FILE = CONFIG_DIR / "avatar.jpg"
    _mem_cache = None
    _mem_cache_time = 0

    @staticmethod
    def human_readable_bytes(size: int) -> str:
        if size <= 0:
            return "0 B"
        units = ["B", "KB", "MB", "GB", "TB", "PB"]
        idx = 0
        val = float(size)
        while val >= 1024.0 and idx < len(units) - 1:
            val /= 1024.0
            idx += 1
        return f"{val:.1f} {units[idx]}"

    @classmethod
    def get_account_info(cls, remote: str = "gdrive", force: bool = False, max_age_seconds: int = 300) -> dict:
        now = time.time()
        if not force and cls._mem_cache and (now - cls._mem_cache_time) < max_age_seconds:
            return cls._mem_cache

        # Check on-disk cache if not forced
        if not force and cls.ACCOUNT_FILE.exists():
            try:
                cached = json.loads(cls.ACCOUNT_FILE.read_text(encoding="utf-8"))
                age = now - cached.get("updated", 0)
                if age < max_age_seconds:
                    cls._mem_cache = cached
                    cls._mem_cache_time = now
                    return cached
            except Exception:
                pass

        info = cls._fetch_account_info(remote)
        if info.get("logged_in") or not cls.ACCOUNT_FILE.exists():
            try:
                CONFIG_DIR.mkdir(parents=True, exist_ok=True)
                cls.ACCOUNT_FILE.write_text(json.dumps(info, indent=2), encoding="utf-8")
            except Exception:
                pass
        cls._mem_cache = info
        cls._mem_cache_time = now
        return info

    @classmethod
    def _fetch_account_info(cls, remote: str) -> dict:
        import urllib.request
        import urllib.error

        default_result = {
            "logged_in": False,
            "name": "",
            "email": "",
            "photo_link": "",
            "usage_bytes": 0,
            "limit_bytes": 0,
            "usage_str": "0 B",
            "limit_str": "0 B",
            "percent_str": "0%",
            "percent_float": 0.0,
            "updated": time.time(),
            "error": None,
        }

        try:
            rclone = shutil.which("rclone") or "rclone"
            dump_res = subprocess.run([rclone, "config", "dump"], capture_output=True, text=True, timeout=5)
            if dump_res.returncode != 0:
                default_result["error"] = "rclone not available"
                return default_result

            all_conf = json.loads(dump_res.stdout or "{}")
            remote_conf = all_conf.get(remote)
            if not remote_conf:
                default_result["error"] = f"Account '{remote}' not configured"
                return default_result

            token_str = remote_conf.get("token")
            if not token_str:
                default_result["error"] = "No authentication token found"
                return default_result

            token = json.loads(token_str)
            access_token = token.get("access_token")

            user_data = None
            if access_token:
                try:
                    req = urllib.request.Request(
                        "https://www.googleapis.com/drive/v3/about?fields=user,storageQuota",
                        headers={"Authorization": f"Bearer {access_token}"}
                    )
                    with urllib.request.urlopen(req, timeout=5) as resp:
                        user_data = json.loads(resp.read().decode("utf-8"))
                except urllib.error.HTTPError as e:
                    # If rate limited (403), use on-disk cached data if available
                    if e.code == 403 and cls.ACCOUNT_FILE.exists():
                        try:
                            cached = json.loads(cls.ACCOUNT_FILE.read_text(encoding="utf-8"))
                            if cached.get("logged_in"):
                                return cached
                        except Exception:
                            pass
                except Exception:
                    pass

            # Token might be expired or invalid; trigger rclone about to refresh token
            if not user_data:
                try:
                    subprocess.run([rclone, "about", f"{remote}:", "--json"], capture_output=True, timeout=25)
                    dump_res = subprocess.run([rclone, "config", "dump"], capture_output=True, text=True, timeout=5)
                    all_conf = json.loads(dump_res.stdout or "{}")
                    remote_conf = all_conf.get(remote, {})
                    token_str = remote_conf.get("token", "")
                    if token_str:
                        token = json.loads(token_str)
                        access_token = token.get("access_token")
                        if access_token:
                            req = urllib.request.Request(
                                "https://www.googleapis.com/drive/v3/about?fields=user,storageQuota",
                                headers={"Authorization": f"Bearer {access_token}"}
                            )
                            with urllib.request.urlopen(req, timeout=5) as resp:
                                user_data = json.loads(resp.read().decode("utf-8"))
                except Exception as e:
                    if cls.ACCOUNT_FILE.exists():
                        try:
                            return json.loads(cls.ACCOUNT_FILE.read_text(encoding="utf-8"))
                        except Exception:
                            pass
                    default_result["error"] = str(e)
                    return default_result

            if not user_data or "user" not in user_data:
                if cls.ACCOUNT_FILE.exists():
                    try:
                        return json.loads(cls.ACCOUNT_FILE.read_text(encoding="utf-8"))
                    except Exception:
                        pass
                default_result["error"] = "Failed to retrieve user profile"
                return default_result

            user = user_data.get("user", {})
            quota = user_data.get("storageQuota", {})
            name = user.get("displayName", "")
            email = user.get("emailAddress", "")
            photo = user.get("photoLink", "")
            usage = int(quota.get("usage", 0))
            limit = int(quota.get("limit", 0))

            pct = (usage / limit * 100) if limit > 0 else 0.0

            result = {
                "logged_in": True,
                "name": name,
                "email": email,
                "photo_link": photo,
                "usage_bytes": usage,
                "limit_bytes": limit,
                "usage_str": cls.human_readable_bytes(usage),
                "limit_str": cls.human_readable_bytes(limit) if limit > 0 else "Unlimited",
                "percent_str": f"{pct:.1f}%" if limit > 0 else "N/A",
                "percent_float": min(1.0, max(0.0, usage / limit)) if limit > 0 else 0.0,
                "updated": time.time(),
                "error": None,
            }

            # Download avatar asynchronously
            if photo:
                try:
                    def dl_avatar():
                        try:
                            CONFIG_DIR.mkdir(parents=True, exist_ok=True)
                            urllib.request.urlretrieve(photo, str(cls.AVATAR_FILE))
                        except Exception:
                            pass
                    threading.Thread(target=dl_avatar, daemon=True).start()
                except Exception:
                    pass

            return result
        except Exception as e:
            if cls.ACCOUNT_FILE.exists():
                try:
                    return json.loads(cls.ACCOUNT_FILE.read_text(encoding="utf-8"))
                except Exception:
                    pass
            default_result["error"] = str(e)
            return default_result

    @classmethod
    def connect_account(cls, remote: str = "gdrive"):
        """Launches interactive terminal to authenticate with Google Drive."""
        rclone = shutil.which("rclone") or "rclone"
        terminal = shutil.which("kitty") or "foot"

        script = f"""
echo '======================================================='
echo '  Google Drive Account Authentication'
echo '======================================================='
echo 'Opening your default browser to sign in to Google...'
echo ''
if {rclone} listremotes | grep -qx '{remote}:'; then
    {rclone} config reconnect '{remote}:'
else
    {rclone} config create '{remote}' drive scope=drive
fi
echo ''
echo 'Authentication flow completed. You can close this window.'
sleep 1
"""
        cmd = [terminal, "-T", "Google Drive Account Login", "--", "bash", "-c", script]
        proc = subprocess.Popen(cmd)
        return proc

    @classmethod
    def disconnect_account(cls, remote: str = "gdrive", mount_point: str = None) -> tuple[bool, str]:
        """Unmounts and disconnects the Google Drive account."""
        if mount_point:
            RcloneOps.unmount_drive(mount_point)
        rclone = shutil.which("rclone") or "rclone"
        res = subprocess.run([rclone, "config", "disconnect", f"{remote}:"], capture_output=True, text=True)
        cls._mem_cache = None
        cls.clear_cache()
        if res.returncode == 0:
            return True, "Account disconnected successfully"
        return False, res.stderr or "Failed to disconnect account"

    @classmethod
    def remove_account(cls, remote: str = "gdrive", mount_point: str = None) -> tuple[bool, str]:
        """Unmounts and completely removes the Google Drive remote config."""
        if mount_point:
            RcloneOps.unmount_drive(mount_point)
        rclone = shutil.which("rclone") or "rclone"
        res = subprocess.run([rclone, "config", "delete", remote], capture_output=True, text=True)
        cls._mem_cache = None
        cls.clear_cache()
        if res.returncode == 0:
            return True, "Account removed successfully"
        return False, res.stderr or "Failed to remove account"

    @classmethod
    def clear_cache(cls):
        try:
            if cls.ACCOUNT_FILE.exists():
                cls.ACCOUNT_FILE.unlink()
            if cls.AVATAR_FILE.exists():
                cls.AVATAR_FILE.unlink()
        except Exception:
            pass


# ----------------------------------------------------------------------
# GTK3 GUI COMPONENTS
# ----------------------------------------------------------------------

def run_gui_app(start_mode: str = "tray", extra_arg: str = None):
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gtk, Gdk, GLib

    GLib.set_prgname("gdrive-settings")
    GLib.set_application_name("Google Drive Sync")

    config_mgr = ConfigManager()
    mount_point = config_mgr.data.get("mount_point", str(DEFAULT_MOUNT_POINT))
    remote = config_mgr.data.get("remote", "gdrive")

    class DriveFolderDialog(Gtk.Dialog):
        def __init__(self, parent):
            super().__init__(title="Choose a Google Drive folder", transient_for=parent, modal=True)
            self.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Select Folder", Gtk.ResponseType.OK)
            self.set_default_size(520, 380)
            self.set_border_width(12)
            self.folder = ""
            self.ready = False
            self.closed = False
            self.connect("destroy", self.on_destroy)

            content = self.get_content_area()
            content.set_spacing(8)
            navigation = Gtk.Box(spacing=8)
            self.up_button = Gtk.Button(label="Up")
            self.up_button.connect("clicked", lambda _: self.load(self.folder.rpartition("/")[0]))
            navigation.pack_start(self.up_button, False, False, 0)
            self.location = Gtk.Label(xalign=0)
            self.location.set_line_wrap(True)
            navigation.pack_start(self.location, True, True, 0)
            self.open_button = Gtk.Button(label="Open")
            self.open_button.connect("clicked", self.open_selected)
            navigation.pack_end(self.open_button, False, False, 0)
            content.pack_start(navigation, False, False, 0)

            self.folders = Gtk.ListStore(str)
            self.tree = Gtk.TreeView(model=self.folders, headers_visible=False)
            self.tree.append_column(Gtk.TreeViewColumn("Folder", Gtk.CellRendererText(), text=0))
            self.tree.connect("row-activated", self.open_selected)
            self.selection = self.tree.get_selection()
            self.selection.connect("changed", self.update_buttons)
            scroll = Gtk.ScrolledWindow()
            scroll.add(self.tree)
            content.pack_start(scroll, True, True, 0)

            self.status = Gtk.Label(xalign=0)
            self.status.set_line_wrap(True)
            message = Gtk.Box(spacing=8)
            message.pack_start(self.status, True, True, 0)
            self.retry_button = Gtk.Button(label="Retry", no_show_all=True)
            self.retry_button.connect("clicked", lambda _: self.load(self.folder))
            message.pack_end(self.retry_button, False, False, 0)
            content.pack_start(message, False, False, 0)
            self.show_all()
            self.load("")

        def on_destroy(self, _dialog):
            self.closed = True

        def target_folder(self):
            model, row = self.selection.get_selected()
            if row is None:
                return self.folder
            return f"{self.folder}/{model[row][0]}" if self.folder else model[row][0]

        def update_buttons(self, _selection=None):
            selected = self.selection.get_selected()[1] is not None
            self.open_button.set_sensitive(self.ready and selected)
            self.set_response_sensitive(Gtk.ResponseType.OK, self.ready and bool(self.target_folder()))

        def open_selected(self, *_args):
            if self.ready and self.selection.get_selected()[1] is not None:
                self.load(self.target_folder())

        def load(self, folder):
            self.folder = folder
            self.ready = False
            self.location.set_text(f"My Drive / {folder}" if folder else "My Drive")
            self.status.set_text("Loading folders…")
            self.retry_button.hide()
            self.folders.clear()
            self.up_button.set_sensitive(False)
            self.update_buttons()

            def worker():
                try:
                    folders = RcloneOps.list_remote_folders(remote, folder, mount_point)
                except subprocess.TimeoutExpired:
                    GLib.idle_add(self.show_folders, [], "Google Drive took too long to respond.")
                except (OSError, ValueError, RuntimeError) as error:
                    GLib.idle_add(self.show_folders, [], str(error))
                else:
                    GLib.idle_add(self.show_folders, folders)

            threading.Thread(target=worker, daemon=True).start()

        def show_folders(self, folders, error=None):
            if self.closed:
                return
            self.ready = error is None
            for folder in folders:
                self.folders.append([folder])
            self.up_button.set_sensitive(bool(self.folder))
            self.retry_button.set_visible(error is not None)
            self.status.set_text(f"Could not load folders. {error}" if error
                                 else "" if folders else "No subfolders.")
            self.update_buttons()

    class AddFolderDialog(Gtk.Dialog):
        def __init__(self, parent, prefilled_path: str = None):
            super().__init__(
                title="Sync folder with Google Drive",
                transient_for=parent,
                flags=0,
            )
            self.add_buttons(
                Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL,
                "Add & Sync Now", Gtk.ResponseType.OK,
            )
            self.set_default_size(520, 260)
            self.set_border_width(12)

            content = self.get_content_area()
            grid = Gtk.Grid(column_spacing=12, row_spacing=12)
            content.add(grid)

            # Local Path Chooser
            grid.attach(Gtk.Label(label="Local Folder:", xalign=0), 0, 0, 1, 1)
            self.file_chooser = Gtk.FileChooserButton(
                title="Select folder to sync",
                action=Gtk.FileChooserAction.SELECT_FOLDER,
            )
            self.file_chooser.set_hexpand(True)
            if prefilled_path and Path(prefilled_path).is_dir():
                self.file_chooser.set_current_folder(str(Path(prefilled_path).resolve()))
            grid.attach(self.file_chooser, 1, 0, 1, 1)

            # Remote Destination
            grid.attach(Gtk.Label(label="Google Drive Target:", xalign=0), 0, 1, 1, 1)
            self.remote_entry = Gtk.Entry()
            self.remote_entry.set_placeholder_text(f"{remote}:FolderName")
            self.remote_entry.set_hexpand(True)
            self.picked_target = None
            target_box = Gtk.Box(spacing=6)
            target_box.pack_start(self.remote_entry, True, True, 0)
            browse_button = Gtk.Button(label="Browse…")
            browse_button.connect("clicked", self.browse_drive)
            target_box.pack_start(browse_button, False, False, 0)
            grid.attach(target_box, 1, 1, 1, 1)

            # Sync Mode
            grid.attach(Gtk.Label(label="Sync Mode:", xalign=0), 0, 2, 1, 1)
            self.mode_combo = Gtk.ComboBoxText()
            self.mode_combo.append("bisync", "Two-Way Sync (Bidirectional bisync) [Recommended]")
            self.mode_combo.append("sync_up", "Upload to Drive Only (Backup / Mirror)")
            self.mode_combo.append("sync_down", "Download from Drive Only")
            self.mode_combo.set_active(0)
            grid.attach(self.mode_combo, 1, 2, 1, 1)

            def on_folder_set(_btn):
                folder = self.file_chooser.get_filename()
                if folder and not self.remote_entry.get_text():
                    name = Path(folder).name
                    self.remote_entry.set_text(f"{remote}:{name}")

            self.file_chooser.connect("file-set", on_folder_set)
            if prefilled_path:
                on_folder_set(None)

            self.show_all()

        def browse_drive(self, _button):
            dialog = DriveFolderDialog(self)
            if dialog.run() == Gtk.ResponseType.OK:
                self.picked_target = f"{remote}:{dialog.target_folder()}"
                self.remote_entry.set_text(self.picked_target)
            dialog.destroy()

        def get_details(self):
            local_path = self.file_chooser.get_filename()
            remote_path = self.remote_entry.get_text()
            if remote_path != self.picked_target:
                remote_path = remote_path.strip()
            if not remote_path and local_path:
                remote_path = f"{remote}:{Path(local_path).name}"
            elif ":" not in remote_path:
                remote_path = f"{remote}:{remote_path}"
            mode = self.mode_combo.get_active_id() or "bisync"
            return local_path, remote_path, mode


    # Handle Nemo Action: 'add'
    if start_mode == "add":
        dialog = AddFolderDialog(None, prefilled_path=extra_arg)
        res = dialog.run()
        if res == Gtk.ResponseType.OK:
            local_path, remote_path, mode = dialog.get_details()
            dialog.destroy()
            if local_path and remote_path:
                entry = config_mgr.add_folder(local_path, remote_path, mode)
                send_notification("Google Drive Sync", f"Initializing baseline sync for {Path(local_path).name}…")
                # Run sync in thread and notify
                def sync_worker():
                    ok, msg = RcloneOps.sync_folder(entry)
                    now_str = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
                    if "already in progress" in msg:
                        config_mgr.update_folder_status(entry["id"], "syncing")
                        send_notification("Google Drive Sync", f"Sync already running for {Path(local_path).name}")
                    elif ok:
                        config_mgr.update_folder_status(entry["id"], "idle", last_sync=now_str, error="")
                        send_notification("Google Drive Sync", f"✔ Successfully synced {Path(local_path).name} to Google Drive!")
                    else:
                        config_mgr.update_folder_status(entry["id"], "error", last_sync=now_str, error=msg)
                        send_notification("Google Drive Sync", f"⚠ Error syncing {Path(local_path).name}: {msg}", urgency="critical")
                    GLib.idle_add(Gtk.main_quit)

                threading.Thread(target=sync_worker, daemon=True).start()
                Gtk.main()
                return
        else:
            dialog.destroy()
        return

    # Handle Nemo Action: 'remove'
    if start_mode == "remove":
        target = str(Path(extra_arg).resolve()) if extra_arg else None
        if not target:
            return
        folder_name = Path(target).name
        folders = config_mgr.get_folders()
        entry = next((f for f in folders if str(Path(f["local_path"]).resolve()) == target), None)
        if not entry:
            return

        dialog = Gtk.MessageDialog(
            transient_for=None,
            flags=0,
            message_type=Gtk.MessageType.QUESTION,
            buttons=Gtk.ButtonsType.OK_CANCEL,
            text=f"Remove '{folder_name}' from Google Drive Sync?",
        )
        dialog.set_title("Remove from Google Drive Sync")
        remote_dest = entry.get("remote_path", f"{remote}:{folder_name}")
        dialog.format_secondary_text(
            f"Local Folder: {target}\n"
            f"Google Drive Destination: {remote_dest}\n\n"
            "This will remove the folder from automatic synchronization.\n"
            "Existing files on your computer and Google Drive will NOT be deleted."
        )
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        res = dialog.run()
        dialog.destroy()

        if res == Gtk.ResponseType.OK:
            config_mgr.remove_folder(entry["id"])
            send_notification("Google Drive Sync", f"Removed '{folder_name}' from Google Drive sync list.")
        return

    class SettingsWindow(Gtk.Window):
        def __init__(self, tray_ref=None, standalone=False):
            super().__init__(title="Google Drive Sync Settings")
            self.tray_ref = tray_ref
            self.standalone = standalone
            self.set_default_size(780, 560)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.set_border_width(12)

            main_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
            self.add(main_box)

            # Account Frame
            acc_frame = Gtk.Frame(label="Google Drive Account")
            acc_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14, border_width=10)
            acc_frame.add(acc_box)

            # Left: Avatar / Logo
            self.avatar_img = Gtk.Image()
            self.avatar_img.set_pixel_size(48)
            acc_box.pack_start(self.avatar_img, False, False, 0)

            # Middle: Name, Email, Quota, Progress bar
            acc_vbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
            acc_vbox.set_hexpand(True)
            self.acc_user_lbl = Gtk.Label(xalign=0)
            self.acc_user_lbl.set_use_markup(True)
            self.acc_quota_lbl = Gtk.Label(xalign=0)
            self.acc_quota_lbl.set_use_markup(True)
            self.acc_progress = Gtk.ProgressBar()
            self.acc_progress.set_show_text(False)
            acc_vbox.pack_start(self.acc_user_lbl, False, False, 0)
            acc_vbox.pack_start(self.acc_quota_lbl, False, False, 0)
            acc_vbox.pack_start(self.acc_progress, False, False, 0)
            acc_box.pack_start(acc_vbox, True, True, 0)

            # Right: Action buttons
            self.acc_btn_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
            self.btn_switch_acc = Gtk.Button(label="🔄 Switch Account…")
            self.btn_switch_acc.connect("clicked", self.on_switch_account_clicked)
            self.btn_logout_acc = Gtk.Button(label="🚪 Sign Out")
            self.btn_logout_acc.connect("clicked", self.on_logout_account_clicked)
            self.btn_remove_acc = Gtk.Button(label="🗑 Remove")
            self.btn_remove_acc.connect("clicked", self.on_remove_account_clicked)
            self.btn_login_acc = Gtk.Button(label="🔑 Sign In with Google…")
            self.btn_login_acc.connect("clicked", self.on_switch_account_clicked)

            self.acc_btn_box.pack_start(self.btn_switch_acc, False, False, 0)
            self.acc_btn_box.pack_start(self.btn_logout_acc, False, False, 0)
            self.acc_btn_box.pack_start(self.btn_remove_acc, False, False, 0)
            self.acc_btn_box.pack_start(self.btn_login_acc, False, False, 0)
            acc_box.pack_start(self.acc_btn_box, False, False, 0)

            main_box.pack_start(acc_frame, False, False, 0)

            # Mount status bar
            mount_frame = Gtk.Frame(label="Google Drive Cloud Mount (File Manager Access)")
            mount_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12, border_width=8)
            mount_frame.add(mount_box)

            self.mount_status_lbl = Gtk.Label(xalign=0)
            self.mount_status_lbl.set_hexpand(True)
            self.btn_toggle_mount = Gtk.Button(label="Mount")
            self.btn_toggle_mount.connect("clicked", self.on_toggle_mount)
            self.btn_open_mount = Gtk.Button(label="Open Folder")
            self.btn_open_mount.connect("clicked", lambda _: subprocess.Popen(["xdg-open", mount_point]))

            mount_box.pack_start(self.mount_status_lbl, True, True, 0)
            mount_box.pack_start(self.btn_toggle_mount, False, False, 0)
            mount_box.pack_start(self.btn_open_mount, False, False, 0)
            main_box.pack_start(mount_frame, False, False, 0)

            # Synced Folders Frame
            folders_frame = Gtk.Frame(label="Synced Local Folders")
            folders_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, border_width=8)
            folders_frame.add(folders_box)

            self.liststore = Gtk.ListStore(str, bool, str, str, str, str, str)
            self.treeview = Gtk.TreeView(model=self.liststore)

            toggle_rend = Gtk.CellRendererToggle()
            toggle_rend.connect("toggled", self.on_enabled_toggled)
            col_enable = Gtk.TreeViewColumn("Sync", toggle_rend, active=1)
            self.treeview.append_column(col_enable)

            col_local = Gtk.TreeViewColumn("Local Folder", Gtk.CellRendererText(), text=2)
            col_local.set_expand(True)
            self.treeview.append_column(col_local)

            col_remote = Gtk.TreeViewColumn("Google Drive Target", Gtk.CellRendererText(), text=3)
            self.treeview.append_column(col_remote)

            col_mode = Gtk.TreeViewColumn("Mode", Gtk.CellRendererText(), text=4)
            self.treeview.append_column(col_mode)

            col_status = Gtk.TreeViewColumn("Status", Gtk.CellRendererText(), text=5)
            self.treeview.append_column(col_status)

            col_sync = Gtk.TreeViewColumn("Last Synced", Gtk.CellRendererText(), text=6)
            self.treeview.append_column(col_sync)

            scroll = Gtk.ScrolledWindow()
            scroll.set_min_content_height(180)
            scroll.add(self.treeview)
            folders_box.pack_start(scroll, True, True, 0)

            # Folder toolbar
            tb_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            btn_add = Gtk.Button(label="+ Add Folder...")
            btn_add.connect("clicked", self.on_add_folder)
            btn_del = Gtk.Button(label="- Remove Selected")
            btn_del.connect("clicked", self.on_remove_folder)
            btn_sync_sel = Gtk.Button(label="🔄 Sync Selected Now")
            btn_sync_sel.connect("clicked", self.on_sync_selected)
            btn_open_sel = Gtk.Button(label="📁 Open Local Folder")
            btn_open_sel.connect("clicked", self.on_open_selected)

            tb_box.pack_start(btn_add, False, False, 0)
            tb_box.pack_start(btn_del, False, False, 0)
            tb_box.pack_start(btn_sync_sel, False, False, 0)
            tb_box.pack_start(btn_open_sel, False, False, 0)
            folders_box.pack_start(tb_box, False, False, 0)

            main_box.pack_start(folders_frame, True, True, 0)

            # General Options
            opts_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
            opts_box.pack_start(Gtk.Label(label="Background Sync Interval (minutes):"), False, False, 0)
            self.interval_spin = Gtk.SpinButton.new_with_range(1, 120, 1)
            self.interval_spin.set_value(config_mgr.data.get("auto_sync_interval_minutes", 10))
            self.interval_spin.connect("value-changed", self.on_interval_changed)
            opts_box.pack_start(self.interval_spin, False, False, 0)

            self.chk_notifications = Gtk.CheckButton(label="Show sync popups")
            self.chk_notifications.set_active(config_mgr.data.get("notify_on_sync", False))
            self.chk_notifications.connect("toggled", self.on_notifications_toggled)
            opts_box.pack_start(self.chk_notifications, False, False, 0)

            btn_sync_all = Gtk.Button(label="🔄 Sync All Folders")
            btn_sync_all.connect("clicked", self.on_sync_all)
            opts_box.pack_end(btn_sync_all, False, False, 0)

            main_box.pack_start(opts_box, False, False, 0)

            self.refresh_account_ui()
            self.refresh_mount_status()
            self.refresh_folder_list()
            self.set_role("gdrive-settings")
            icon_file = get_icon_path("gdrive")
            if os.path.exists(icon_file):
                self.set_icon_from_file(icon_file)
            self.show_all()

            if self.standalone:
                self.connect("destroy", Gtk.main_quit)
            else:
                self.connect("delete-event", lambda w, e: self.hide_on_delete())

        def refresh_account_ui(self, force=False):
            def worker():
                info = AccountManager.get_account_info(remote, force=force)
                GLib.idle_add(self._apply_account_info, info)
            threading.Thread(target=worker, daemon=True).start()

        def _apply_account_info(self, info: dict):
            avatar_file = AccountManager.AVATAR_FILE
            if info.get("logged_in"):
                name = info.get("name") or "Google Drive User"
                email = info.get("email") or ""
                self.acc_user_lbl.set_markup(f"<b><span size='large'>{name}</span></b> ({email})")

                usage = info.get("usage_str", "0 B")
                limit = info.get("limit_str", "Unlimited")
                pct = info.get("percent_str", "0%")
                self.acc_quota_lbl.set_markup(f"<span color='#555555'>Storage Quota:</span> <b>{usage}</b> of <b>{limit}</b> used ({pct})")

                frac = float(info.get("percent_float", 0.0))
                self.acc_progress.set_fraction(frac)
                self.acc_progress.show()

                self.btn_switch_acc.show()
                self.btn_logout_acc.show()
                self.btn_remove_acc.show()
                self.btn_login_acc.hide()

                if avatar_file.exists():
                    try:
                        import gi
                        gi.require_version("GdkPixbuf", "2.0")
                        from gi.repository import GdkPixbuf
                        pixbuf = GdkPixbuf.Pixbuf.new_from_file_at_scale(str(avatar_file), 48, 48, True)
                        self.avatar_img.set_from_pixbuf(pixbuf)
                    except Exception:
                        self.avatar_img.set_from_file(get_icon_path("gdrive"))
                else:
                    self.avatar_img.set_from_file(get_icon_path("gdrive"))
            else:
                self.acc_user_lbl.set_markup("<b><span size='large'>Not Signed In</span></b>")
                err_text = info.get("error") or "No Google Drive account is currently linked."
                self.acc_quota_lbl.set_markup(f"<span color='#d9534f'>{err_text}</span>")
                self.acc_progress.set_fraction(0.0)
                self.acc_progress.hide()

                self.btn_switch_acc.hide()
                self.btn_logout_acc.hide()
                self.btn_remove_acc.hide()
                self.btn_login_acc.show()

                self.avatar_img.set_from_file(get_icon_path("gdrive"))

        def on_switch_account_clicked(self, _btn):
            proc = AccountManager.connect_account(remote)
            def wait_proc():
                proc.wait()
                AccountManager.get_account_info(remote, force=True)
                GLib.idle_add(self.refresh_account_ui, True)
                GLib.idle_add(self.refresh_mount_status)
                if self.tray_ref:
                    GLib.idle_add(self.tray_ref.build_menu)
                send_notification("Google Drive", "Account connected / re-authenticated.")
            threading.Thread(target=wait_proc, daemon=True).start()

        def on_logout_account_clicked(self, _btn):
            info = AccountManager.get_account_info(remote)
            name = info.get("name", "Google Drive Account")
            email = info.get("email", "")

            dlg = Gtk.MessageDialog(
                transient_for=self,
                flags=0,
                message_type=Gtk.MessageType.QUESTION,
                buttons=Gtk.ButtonsType.OK_CANCEL,
                text=f"Sign Out of {name}?",
            )
            dlg.format_secondary_text(
                f"Account: {email}\n\n"
                "This will unmount Google Drive and disconnect your login credentials.\n"
                "Your files on Google Drive will remain safe."
            )
            res = dlg.run()
            dlg.destroy()
            if res == Gtk.ResponseType.OK:
                ok, msg = AccountManager.disconnect_account(remote, mount_point)
                self.refresh_account_ui(force=True)
                self.refresh_mount_status()
                if self.tray_ref:
                    self.tray_ref.build_menu()
                send_notification("Google Drive", msg if ok else f"Sign out failed: {msg}")

        def on_remove_account_clicked(self, _btn):
            info = AccountManager.get_account_info(remote)
            email = info.get("email", "")
            dlg = Gtk.MessageDialog(
                transient_for=self,
                flags=0,
                message_type=Gtk.MessageType.WARNING,
                buttons=Gtk.ButtonsType.OK_CANCEL,
                text="Remove Google Drive Account Configuration?",
            )
            dlg.format_secondary_text(
                f"Account: {email}\n\n"
                "This will unmount Google Drive and completely remove the remote configuration.\n"
                "You will need to sign in again to use Google Drive."
            )
            res = dlg.run()
            dlg.destroy()
            if res == Gtk.ResponseType.OK:
                ok, msg = AccountManager.remove_account(remote, mount_point)
                self.refresh_account_ui(force=True)
                self.refresh_mount_status()
                if self.tray_ref:
                    self.tray_ref.build_menu()
                send_notification("Google Drive", msg if ok else f"Removal failed: {msg}")

        def refresh_mount_status(self):
            mounted = RcloneOps.is_mounted(mount_point)
            if mounted:
                self.mount_status_lbl.set_markup(f"<b>Status:</b> <span color='#0F9D58'>Mounted</span> at <tt>{mount_point}</tt>")
                self.btn_toggle_mount.set_label("Unmount")
                self.btn_open_mount.set_sensitive(True)
            else:
                self.mount_status_lbl.set_markup(f"<b>Status:</b> <span color='#727272'>Unmounted</span> (<tt>{mount_point}</tt>)")
                self.btn_toggle_mount.set_label("Mount")
                self.btn_open_mount.set_sensitive(False)

        def refresh_folder_list(self):
            self.liststore.clear()
            for f in config_mgr.get_folders():
                self.liststore.append([
                    f["id"],
                    f.get("enabled", True),
                    f["local_path"],
                    f["remote_path"],
                    f.get("mode", "bisync"),
                    f.get("status", "idle"),
                    f.get("last_sync", "Never"),
                ])

        def on_toggle_mount(self, _btn):
            if RcloneOps.is_mounted(mount_point):
                ok, err = RcloneOps.unmount_drive(mount_point)
            else:
                ok, err = RcloneOps.mount_drive(remote, mount_point)
            if not ok:
                send_notification("Google Drive Mount", f"Error: {err}", urgency="critical")
            self.refresh_mount_status()

        def on_enabled_toggled(self, _rend, path):
            tree_iter = self.liststore.get_iter(path)
            f_id = self.liststore.get_value(tree_iter, 0)
            cur = self.liststore.get_value(tree_iter, 1)
            new_val = not cur
            self.liststore.set_value(tree_iter, 1, new_val)
            for f in config_mgr.data["folders"]:
                if f["id"] == f_id:
                    f["enabled"] = new_val
                    config_mgr.save()
                    break

        def on_add_folder(self, _btn):
            dialog = AddFolderDialog(self)
            res = dialog.run()
            if res == Gtk.ResponseType.OK:
                local_path, remote_path, mode = dialog.get_details()
                if local_path and remote_path:
                    entry = config_mgr.add_folder(local_path, remote_path, mode)
                    self.refresh_folder_list()
                    if self.tray_ref:
                        self.tray_ref.sync_folder_thread(entry)
            dialog.destroy()

        def on_remove_folder(self, _btn):
            sel = self.treeview.get_selection()
            model, tree_iter = sel.get_selected()
            if tree_iter:
                f_id = model.get_value(tree_iter, 0)
                config_mgr.remove_folder(f_id)
                self.refresh_folder_list()
                if self.tray_ref:
                    self.tray_ref.update_menu()

        def on_sync_selected(self, _btn):
            sel = self.treeview.get_selection()
            model, tree_iter = sel.get_selected()
            if tree_iter:
                f_id = model.get_value(tree_iter, 0)
                for f in config_mgr.get_folders():
                    if f["id"] == f_id:
                        if self.tray_ref:
                            self.tray_ref.sync_folder_thread(f)
                        else:
                            def worker():
                                RcloneOps.sync_folder(f)
                                GLib.idle_add(self.refresh_folder_list)
                            threading.Thread(target=worker, daemon=True).start()
                        break

        def on_sync_all(self, _btn):
            if self.tray_ref:
                self.tray_ref.trigger_sync_all()
            else:
                def worker():
                    for f in config_mgr.get_folders():
                        if f.get("enabled", True):
                            RcloneOps.sync_folder(f)
                    GLib.idle_add(self.refresh_folder_list)
                threading.Thread(target=worker, daemon=True).start()

        def on_open_selected(self, _btn):
            sel = self.treeview.get_selection()
            model, tree_iter = sel.get_selected()
            if tree_iter:
                local_path = model.get_value(tree_iter, 2)
                subprocess.Popen(["xdg-open", local_path])

        def on_interval_changed(self, spin):
            config_mgr.data["auto_sync_interval_minutes"] = int(spin.get_value())
            config_mgr.save()

        def on_notifications_toggled(self, chk):
            config_mgr.data["notify_on_sync"] = bool(chk.get_active())
            config_mgr.save()

    # Handle Settings Standalone mode
    if start_mode == "settings":
        win = SettingsWindow(standalone=True)
        win.show_all()
        Gtk.main()
        return

    # Handle Tray Mode
    gi.require_version("AyatanaAppIndicator3", "0.1")
    from gi.repository import AyatanaAppIndicator3

    class TrayApp:
        def __init__(self):
            icon_path = get_icon_path("gdrive")
            icon_dir = os.path.dirname(icon_path) if os.path.isabs(icon_path) else ""
            if icon_dir:
                self.indicator = AyatanaAppIndicator3.Indicator.new_with_path(
                    "google-drive-sync",
                    icon_path,
                    AyatanaAppIndicator3.IndicatorCategory.APPLICATION_STATUS,
                    icon_dir,
                )
            else:
                self.indicator = AyatanaAppIndicator3.Indicator.new(
                    "google-drive-sync",
                    icon_path,
                    AyatanaAppIndicator3.IndicatorCategory.APPLICATION_STATUS,
                )
            self.indicator.set_status(AyatanaAppIndicator3.IndicatorStatus.ACTIVE)
            self.indicator.set_title("Google Drive")

            self.settings_window = None
            self.syncing_folders = set()
            self.progress = {}  # folder id -> (folder name, last rclone stats or None)
            self.shown_title = "Google Drive"
            self.shown_step = None
            self.menu = Gtk.Menu()
            self.build_menu()
            self.indicator.set_menu(self.menu)

            # Auto-mount drive on startup if not already mounted
            if not RcloneOps.is_mounted(mount_point):
                threading.Thread(target=lambda: RcloneOps.mount_drive(remote, mount_point), daemon=True).start()

            self.timer_source = None
            self.setup_timer()
            GLib.timeout_add_seconds(2, self.check_config_changes)

        def check_config_changes(self):
            if config_mgr.has_changed_on_disk():
                config_mgr.reload_if_needed()
                self.setup_timer()
                self.build_menu()
                if self.settings_window and self.settings_window.get_visible():
                    self.settings_window.refresh_folder_list()
            return True

        def set_tray_icon(self, state: str):
            icon_path = get_icon_path(state)
            icon_dir = os.path.dirname(icon_path) if os.path.isabs(icon_path) else ""
            if icon_dir:
                self.indicator.set_icon_theme_path(icon_dir)
            self.indicator.set_icon_full(icon_path, f"Google Drive - {state}")

        def setup_timer(self):
            if self.timer_source:
                GLib.source_remove(self.timer_source)
            interval_mins = max(1, config_mgr.data.get("auto_sync_interval_minutes", 10))
            self.timer_source = GLib.timeout_add_seconds(interval_mins * 60, self.on_periodic_sync)

        def on_periodic_sync(self):
            if not config_mgr.data.get("paused", False):
                self.trigger_sync_all()
            return True

        def build_menu(self):
            for child in self.menu.get_children():
                self.menu.remove(child)

            # --- Account Section ---
            acc = AccountManager.get_account_info(remote)
            if acc.get("logged_in"):
                name = acc.get("name") or "Google User"
                email = acc.get("email") or ""
                usage = acc.get("usage_str", "0 B")
                limit = acc.get("limit_str", "Unlimited")
                pct = acc.get("percent_str", "0%")

                acc_header = Gtk.MenuItem(label=f"👤 {name} ({email})")
                acc_header.set_sensitive(False)
                self.menu.append(acc_header)

                quota_item = Gtk.MenuItem(label=f"📊 Storage: {usage} / {limit} ({pct})")
                quota_item.set_sensitive(False)
                self.menu.append(quota_item)

                acc_menu_item = Gtk.MenuItem(label="⚙ Account Settings")
                acc_sub = Gtk.Menu()

                item_switch = Gtk.MenuItem(label="🔄 Switch / Reconnect Account…")
                item_switch.connect("activate", self.on_switch_account)
                acc_sub.append(item_switch)

                item_logout = Gtk.MenuItem(label="🚪 Sign Out / Disconnect")
                item_logout.connect("activate", self.on_logout_account)
                acc_sub.append(item_logout)

                item_remove = Gtk.MenuItem(label="🗑 Remove Account…")
                item_remove.connect("activate", self.on_remove_account)
                acc_sub.append(item_remove)

                acc_menu_item.set_submenu(acc_sub)
                self.menu.append(acc_menu_item)
            else:
                acc_header = Gtk.MenuItem(label="👤 Not Signed In")
                acc_header.set_sensitive(False)
                self.menu.append(acc_header)

                item_login = Gtk.MenuItem(label="🔑 Sign In with Google…")
                item_login.connect("activate", self.on_switch_account)
                self.menu.append(item_login)

            self.menu.append(Gtk.SeparatorMenuItem())

            # --- Cloud Mount Status & Actions ---
            is_mounted = RcloneOps.is_mounted(mount_point)
            if is_mounted:
                item_open_drive = Gtk.MenuItem(label="☁ Open Google Drive (Cloud)")
                item_open_drive.connect("activate", lambda _: subprocess.Popen(["xdg-open", mount_point]))
                self.menu.append(item_open_drive)

                item_mount = Gtk.MenuItem(label="⏏ Unmount Google Drive")
                item_mount.connect("activate", self.on_toggle_mount_tray)
                self.menu.append(item_mount)
            else:
                item_mount = Gtk.MenuItem(label="☁ Mount Google Drive")
                item_mount.connect("activate", self.on_toggle_mount_tray)
                self.menu.append(item_mount)

            self.menu.append(Gtk.SeparatorMenuItem())

            # --- Sync Status & Actions ---
            status_text = "✔ All folders synchronized"
            if self.syncing_folders:
                status_text = "⏳ " + (self.progress_text() or f"Syncing ({len(self.syncing_folders)} in progress)...")
            elif config_mgr.data.get("paused", False):
                status_text = "⏸ Auto-sync paused"

            self.status_item = Gtk.MenuItem(label=status_text)
            self.status_item.set_sensitive(False)
            self.menu.append(self.status_item)

            item_sync = Gtk.MenuItem(label="🔄 Sync All Now")
            item_sync.connect("activate", lambda _: self.trigger_sync_all())
            self.menu.append(item_sync)

            folders = [f for f in config_mgr.get_folders() if f.get("enabled", True)]
            folders_menu_item = Gtk.MenuItem(label=f"📂 Synced Folders ({len(folders)})")
            sub_menu = Gtk.Menu()
            if folders:
                for f in folders:
                    folder_name = Path(f["local_path"]).name
                    f_item = Gtk.MenuItem(label=f"{folder_name} ({f.get('status', 'idle')})")
                    f_item.connect("activate", lambda _, path=f["local_path"]: subprocess.Popen(["xdg-open", path]))
                    sub_menu.append(f_item)
            else:
                none_item = Gtk.MenuItem(label="(No folders configured)")
                none_item.set_sensitive(False)
                sub_menu.append(none_item)
            folders_menu_item.set_submenu(sub_menu)
            self.menu.append(folders_menu_item)

            self.menu.append(Gtk.SeparatorMenuItem())

            paused = config_mgr.data.get("paused", False)
            pause_label = "▶ Resume Auto-Sync" if paused else "⏸ Pause Auto-Sync"
            item_pause = Gtk.MenuItem(label=pause_label)
            item_pause.connect("activate", self.toggle_pause)
            self.menu.append(item_pause)

            item_settings = Gtk.MenuItem(label="⚙ Settings & Manage Folders…")
            item_settings.connect("activate", self.open_settings)
            self.menu.append(item_settings)

            self.menu.append(Gtk.SeparatorMenuItem())

            item_quit = Gtk.MenuItem(label="Quit Google Drive Tray")
            item_quit.connect("activate", self.on_quit)
            self.menu.append(item_quit)

            self.menu.show_all()

        def on_toggle_mount_tray(self, _item):
            # Say what happened: the menu item swaps Mount/Unmount in place, so
            # without this a mount looked like nothing, and the next click on
            # the same spot unmounted it again.
            if RcloneOps.is_mounted(mount_point):
                ok, err = RcloneOps.unmount_drive(mount_point)
                if ok:
                    send_notification("Google Drive", "Unmounted.")
            else:
                ok, err = RcloneOps.mount_drive(remote, mount_point)
                if ok:
                    send_notification("Google Drive", f"Mounted at {mount_point}.")
                    subprocess.Popen(["xdg-open", mount_point])
            if not ok:
                send_notification("Google Drive Mount", f"Error: {err}", urgency="critical")
            self.build_menu()
            if self.settings_window and self.settings_window.get_visible():
                self.settings_window.refresh_mount_status()

        def on_switch_account(self, _item):
            proc = AccountManager.connect_account(remote)
            def wait_proc():
                proc.wait()
                AccountManager.get_account_info(remote, force=True)
                GLib.idle_add(self.build_menu)
                if self.settings_window and self.settings_window.get_visible():
                    GLib.idle_add(self.settings_window.refresh_account_ui, True)
                    GLib.idle_add(self.settings_window.refresh_mount_status)
                send_notification("Google Drive", "Account connected / re-authenticated.")
            threading.Thread(target=wait_proc, daemon=True).start()

        def on_logout_account(self, _item):
            if not self.settings_window:
                self.settings_window = SettingsWindow(tray_ref=self)
            self.settings_window.on_logout_account_clicked(None)

        def on_remove_account(self, _item):
            if not self.settings_window:
                self.settings_window = SettingsWindow(tray_ref=self)
            self.settings_window.on_remove_account_clicked(None)

        def on_quit(self, _item=None):
            try:
                subprocess.run(["systemctl", "--user", "stop", "gdrive-tray.service"], check=False, timeout=5)
            except Exception:
                pass
            Gtk.main_quit()
            os._exit(0)

        def update_menu(self):
            GLib.idle_add(self.build_menu)

        def progress_text(self) -> str:
            return progress_summary([self.progress[f] for f in sorted(self.syncing_folders) if f in self.progress])

        def show_progress(self):
            """Hover title, menu status line and icon pie from the latest rclone stats (GTK thread)."""
            if not self.syncing_folders:
                return False
            text = self.progress_text()
            title = f"Google Drive - {text}" if text else "Google Drive"
            if title != self.shown_title:
                self.indicator.set_title(title)
                self.shown_title = title
                item = getattr(self, "status_item", None)
                if item is not None and text:
                    item.set_label("⏳ " + text)
            step = progress_icon_step([self.progress[f] for f in self.syncing_folders if f in self.progress])
            if step != self.shown_step:
                self.shown_step = step
                if step is None:
                    self.set_tray_icon("gdrive-syncing")
                else:
                    path = progress_icon_path(step)
                    self.indicator.set_icon_theme_path(os.path.dirname(path))
                    self.indicator.set_icon_full(path, f"Google Drive - syncing {step}%")
            return False

        def toggle_pause(self, _item):
            paused = not config_mgr.data.get("paused", False)
            config_mgr.data["paused"] = paused
            config_mgr.save()
            self.set_tray_icon("gdrive-paused" if paused else "gdrive")
            self.build_menu()

        def open_settings(self, _item=None):
            if not self.settings_window:
                self.settings_window = SettingsWindow(tray_ref=self)
            self.settings_window.refresh_account_ui()
            self.settings_window.refresh_mount_status()
            self.settings_window.refresh_folder_list()
            self.settings_window.show_all()
            self.settings_window.present()

        def sync_folder_thread(self, folder: dict):
            f_id = folder["id"]
            if f_id in self.syncing_folders:
                return
            self.syncing_folders.add(f_id)

            config_mgr.update_folder_status(f_id, "syncing")
            name = Path(folder["local_path"]).name
            self.progress[f_id] = (name, None)
            self.shown_step = None
            GLib.idle_add(self.set_tray_icon, "gdrive-syncing")
            GLib.idle_add(self.show_progress)
            self.update_menu()
            if config_mgr.data.get("notify_on_sync", False):
                send_notification("Google Drive Sync", f"Syncing {Path(folder['local_path']).name}…")

            def on_progress(stats: dict):
                self.progress[f_id] = (name, stats)
                GLib.idle_add(self.show_progress)

            def worker():
                success, msg = RcloneOps.sync_folder(folder, on_progress=on_progress)
                now_str = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
                self.syncing_folders.discard(f_id)
                self.progress.pop(f_id, None)

                if "already in progress" in msg:
                    config_mgr.update_folder_status(f_id, "syncing")
                    GLib.idle_add(self._on_sync_finished)
                    return

                if success:
                    config_mgr.update_folder_status(f_id, "idle", last_sync=now_str, error="")
                    if config_mgr.data.get("notify_on_sync", False):
                        send_notification("Google Drive Sync", f"✔ Completed: {Path(folder['local_path']).name}")
                else:
                    config_mgr.update_folder_status(f_id, "error", last_sync=now_str, error=msg)
                    send_notification("Google Drive Sync", f"⚠ Error in {Path(folder['local_path']).name}: {msg}", urgency="critical")

                GLib.idle_add(self._on_sync_finished)

            threading.Thread(target=worker, daemon=True).start()

        def _on_sync_finished(self):
            if not self.syncing_folders:
                self.shown_step = None
                if self.shown_title != "Google Drive":
                    self.indicator.set_title("Google Drive")
                    self.shown_title = "Google Drive"
                any_error = any(f.get("status") == "error" for f in config_mgr.get_folders())
                paused = config_mgr.data.get("paused", False)
                if any_error:
                    self.set_tray_icon("gdrive-error")
                elif paused:
                    self.set_tray_icon("gdrive-paused")
                else:
                    self.set_tray_icon("gdrive")
            self.build_menu()
            if self.settings_window and self.settings_window.get_visible():
                self.settings_window.refresh_folder_list()

        def trigger_sync_all(self):
            folders = [f for f in config_mgr.get_folders() if f.get("enabled", True)]
            for f in folders:
                self.sync_folder_thread(f)

    app = TrayApp()
    Gtk.main()


# ----------------------------------------------------------------------
# CLI ENTRYPOINT
# ----------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="Google Drive Sync & Tray Tool")
    parser.add_argument("command", nargs="?", default="tray",
                        choices=["tray", "settings", "add", "remove", "is-synced", "not-synced", "sync-all", "mount", "unmount", "status", "resync", "allow-deletes"],
                        help="Action to perform")
    parser.add_argument("target", nargs="?", default=None, help="Target folder")

    args = parser.parse_args()
    config_mgr = ConfigManager()
    remote = config_mgr.data.get("remote", "gdrive")
    mount_point = config_mgr.data.get("mount_point", str(DEFAULT_MOUNT_POINT))

    clean_target = args.target.strip("\"'") if args.target else None

    if args.command == "is-synced":
        if not clean_target:
            sys.exit(1)
        target = str(Path(clean_target).resolve())
        is_synced = any(str(Path(f["local_path"]).resolve()) == target for f in config_mgr.get_folders())
        sys.exit(0 if is_synced else 1)

    elif args.command == "not-synced":
        if not clean_target:
            sys.exit(1)
        target = Path(clean_target).resolve()
        mount = Path(mount_point).resolve()
        # Inside Google Drive mount: never show sync/unsync action
        try:
            target.relative_to(mount)
            sys.exit(1)
        except ValueError:
            pass
        is_synced = any(str(Path(f["local_path"]).resolve()) == str(target) for f in config_mgr.get_folders())
        sys.exit(1 if is_synced else 0)

    elif args.command == "mount":
        ok, msg = RcloneOps.mount_drive(remote, mount_point)
        print(f"[{'OK' if ok else 'ERROR'}] {msg}")
        sys.exit(0 if ok else 1)

    elif args.command == "unmount":
        ok, msg = RcloneOps.unmount_drive(mount_point)
        print(f"[{'OK' if ok else 'ERROR'}] {msg}")
        sys.exit(0 if ok else 1)

    elif args.command == "status":
        mounted = RcloneOps.is_mounted(mount_point)
        print(f"Mount Point: {mount_point} (Mounted: {mounted})")
        print(f"Configured Folders ({len(config_mgr.get_folders())}):")
        for f in config_mgr.get_folders():
            print(f" - [{f.get('status','idle')}] {f['local_path']} <-> {f['remote_path']} (Last sync: {f.get('last_sync','Never')})")
        sys.exit(0)

    elif args.command == "sync-all":
        folders = [f for f in config_mgr.get_folders() if f.get("enabled", True)]
        all_ok = True
        live = sys.stdout.isatty()
        for f in folders:
            print(f"Syncing {f['local_path']} ...")
            name = Path(f["local_path"]).name

            def show(stats: dict, name=name):
                print(f"\r\033[K  {name}: {format_progress(stats)}", end="", flush=True)

            ok, msg = RcloneOps.sync_folder(f, on_progress=show if live else None)
            if live:
                print("\r\033[K", end="")
            print(f" -> {'OK' if ok else 'ERROR'}: {msg}")
            if not ok:
                all_ok = False
        sys.exit(0 if all_ok else 1)

    elif args.command in ("resync", "allow-deletes"):
        target = str(Path(clean_target).resolve()) if clean_target else None
        entry = next((f for f in config_mgr.get_folders()
                      if str(Path(f["local_path"]).resolve()) == target), None)
        wanted = ("bisync",) if args.command == "resync" else ("sync_up", "sync_down")
        if not entry or entry.get("mode", "bisync") not in wanted:
            print(f"'{args.command}' needs a synced folder in mode {' or '.join(wanted)}: {target}")
            sys.exit(1)
        once = "force_resync" if args.command == "resync" else "allow_deletes"
        ok, msg = RcloneOps.sync_folder({**entry, once: True})
        now_str = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        if ok:
            config_mgr.update_folder_status(entry["id"], "idle", last_sync=now_str, error="")
        else:
            config_mgr.update_folder_status(entry["id"], "error", error=msg)
        print(f"[{'OK' if ok else 'ERROR'}] {msg}")
        sys.exit(0 if ok else 1)

    elif args.command in ("tray", "settings", "add", "remove"):
        run_gui_app(start_mode=args.command, extra_arg=clean_target)


if __name__ == "__main__":
    main()
