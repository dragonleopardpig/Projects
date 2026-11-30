"""Stream local and peer status for Shared Files without exposing the API key."""

from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
import time
from xml.etree import ElementTree

FOLDER = "shared-files"
CONFIG = Path.home() / ".local/state/syncthing/config.xml"
EVENTS = (
    "StateChanged,FolderSummary,FolderCompletion,RemoteDownloadProgress,"
    "DeviceConnected,DeviceDisconnected,ConfigSaved"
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


def snapshot(api_key):
    folder = get(api_key, f"config/folders/{FOLDER}")
    connections = get(api_key, "system/connections")["connections"]
    peers = connections.keys() & {device["deviceID"] for device in folder["devices"]}
    online = sorted(peer for peer in peers if connections[peer]["connected"])
    status = {"peers": len(peers), "connected": len(online)}
    if folder.get("paused"):
        return dict(status, state="paused")

    summary = get(api_key, f"db/status?folder={FOLDER}")
    state = summary["state"]
    pending = summary["needTotalItems"]
    if summary.get("error") or summary.get("pullErrors"):
        state = "error"
    elif state == "idle":
        if not peers:
            state = "unshared"
        elif not online:
            state = "disconnected"
        elif pending:
            state = "pending"
        else:
            remaining = 0
            waiting = len(peers) - len(online)
            for peer in online:
                completion = get(api_key, f"db/completion?folder={FOLDER}&device={peer}")
                if completion["remoteState"] != "valid":
                    waiting += 1
                    continue
                remaining += completion["needItems"] + completion["needDeletes"]
            if remaining:
                state = "peer-syncing"
                status["peer_pending"] = remaining
            elif waiting:
                state = "peer-waiting"
    return dict(status, state=state, files=summary["localFiles"], pending=pending)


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
