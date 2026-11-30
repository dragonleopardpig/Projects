"""Stream folder and peer status without exposing the Syncthing API key."""

from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
import time
from urllib.parse import urlencode
from xml.etree import ElementTree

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
    connections = get(api_key, "system/connections")["connections"]
    connected = {peer for peer, connection in connections.items() if connection["connected"]}
    folders = []
    all_peers = set()
    for folder in get(api_key, "config/folders"):
        peers = connections.keys() & {device["deviceID"] for device in folder["devices"]}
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


def watch():
    previous = None
    while True:
        try:
            api_key = ElementTree.parse(CONFIG).findtext("gui/apikey")
            if not api_key:
                raise ValueError("Syncthing API key unavailable")
            cursor = 0
            while True:
                status = snapshot(api_key)
                if status != previous:
                    print(json.dumps(status), flush=True)
                    previous = status
                events = get(
                    api_key,
                    f"events?events={EVENTS}&since={cursor}&limit=1&timeout=30",
                    timeout=35,
                )
                cursor = events[-1]["id"] if events else cursor
        except (OSError, HTTPException, ElementTree.ParseError, ValueError, KeyError):
            status = {"state": "unavailable"}
            if status != previous:
                print(json.dumps(status), flush=True)
                previous = status
            time.sleep(5)


if __name__ == "__main__":
    watch()
