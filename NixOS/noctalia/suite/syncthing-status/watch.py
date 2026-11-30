"""Stream folder and peer status without exposing the Syncthing API key."""

from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from urllib.parse import urlencode
from xml.etree import ElementTree

SERVICE_DIRECTORY = "noctalia-syncthing-poweroff"
POWER_OFF_DELAY = 30
CONFIG = Path.home() / ".local/state/syncthing/config.xml"
EVENTS = (
    "StateChanged,FolderSummary,FolderCompletion,DownloadProgress,RemoteDownloadProgress,"
    "DeviceConnected,DeviceDisconnected,ConfigSaved"
)
STATE_PRIORITY = (
    "error", "syncing", "peer-syncing", "scanning", "pending", "peer-waiting",
    "disconnected", "unshared", "paused",
)


def get(api_key, path, timeout=4):
    connection = HTTPConnection("127.0.0.1", 8384, timeout=timeout)
    try:
        connection.request("GET", f"/rest/{path}", headers={"X-API-Key": api_key})
        response = connection.getresponse()
        if response.status != 200:
            raise HTTPException(f"Syncthing returned HTTP {response.status}")
        return json.load(response)
    finally:
        connection.close()


def folder_status(api_key, folder, peers, online):
    folder_id = folder["id"]
    status = {"label": folder.get("label") or folder_id}
    if folder.get("paused"):
        return dict(status, state="paused")

    query = urlencode({"folder": folder_id})
    summary = get(api_key, f"db/status?{query}")
    state = summary["state"]
    pending = summary["needTotalItems"]
    completion_path = f"db/completion?{query}"
    status["local_completion"] = get(api_key, completion_path)["completion"]
    remaining = 0
    waiting = len(peers) - len(online)
    percentages = []
    for peer in sorted(online):
        completion = get(api_key, f"{completion_path}&{urlencode({'device': peer})}")
        if completion["remoteState"] != "valid":
            waiting += 1
            continue
        percentages.append(completion["completion"])
        remaining += completion["needItems"] + completion["needDeletes"]
    if percentages:
        status["peer_completion"] = min(percentages)
    if remaining:
        status["peer_pending"] = remaining
    if summary.get("error") or summary.get("pullErrors"):
        state = "error"
    elif state == "idle":
        if not peers:
            state = "unshared"
        elif not online:
            state = "disconnected"
        elif pending:
            state = "pending"
        elif remaining:
            state = "peer-syncing"
        elif waiting:
            state = "peer-waiting"
    return dict(status, state=state, pending=pending)


def snapshot(api_key):
    local_id = get(api_key, "system/status")["myID"]
    connections = get(api_key, "system/connections")["connections"]
    connected = {peer for peer, connection in connections.items() if connection["connected"]}
    folders = []
    all_peers = set()
    for folder in get(api_key, "config/folders"):
        peers = {device["deviceID"] for device in folder["devices"]} - {local_id}
        all_peers.update(peers)
        folders.append(folder_status(api_key, folder, peers, peers & connected))

    states = {folder["state"] for folder in folders}
    state = next((candidate for candidate in STATE_PRIORITY if candidate in states), None)
    if state is None:
        state = next((folder["state"] for folder in folders if folder["state"] != "idle"), None)
    return {
        "state": state or ("idle" if folders else "empty"),
        "peers": len(all_peers),
        "connected": len(all_peers & connected),
        "folders": folders,
    }


def read_api_key():
    api_key = ElementTree.parse(CONFIG).findtext("gui/apikey")
    if not api_key:
        raise ValueError("Syncthing API key unavailable")
    return api_key


STATUS_ERRORS = (OSError, HTTPException, ElementTree.ParseError, ValueError, KeyError)


def poweroff_armed():
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    return bool(runtime and (Path(runtime) / SERVICE_DIRECTORY).is_dir())


def watch():
    previous = None

    def emit(status):
        nonlocal previous
        status = dict(status, poweroff_armed=poweroff_armed())
        if status != previous:
            print(json.dumps(status), flush=True)
            previous = status

    while True:
        try:
            api_key = read_api_key()
            cursor = 0
            while True:
                status = snapshot(api_key)
                emit(status)
                refresh_at = time.monotonic() + 30
                while time.monotonic() < refresh_at:
                    events = get(
                        api_key,
                        f"events?events={EVENTS}&since={cursor}&limit=1&timeout=3",
                        timeout=6,
                    )
                    if events:
                        cursor = events[-1]["id"]
                        break
                    emit(status)
        except STATUS_ERRORS:
            emit({"state": "unavailable"})
            time.sleep(3)


def complete(status):
    folders = status["folders"]
    return bool(folders) and status["state"] == "idle" and all(
        folder["local_completion"] == 100 and folder["peer_completion"] == 100
        for folder in folders
    )


def poweroff_when_complete():
    since = None
    while True:
        try:
            ready = complete(snapshot(read_api_key()))
        except STATUS_ERRORS:
            ready = False

        now = time.monotonic()
        if not ready:
            since = None
        elif since is None:
            since = now
        elif now - since >= POWER_OFF_DELAY:
            result = subprocess.run(
                ["systemctl", "--check-inhibitors=yes", "--no-ask-password", "poweroff"]
            )
            if result.returncode == 0:
                return
            # An inhibitor can clear. Repeat the full completion interval before retrying.
            since = None
        time.sleep(5)


if __name__ == "__main__":
    if sys.argv[1:] == ["--poweroff"]:
        poweroff_when_complete()
    else:
        watch()
