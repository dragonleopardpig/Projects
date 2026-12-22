#!/usr/bin/env python3
"""Switch User for the Noctalia suite (Umbriel).

greetd runs one session per instance, so every host runs a login screen on
several VTs (VT1 plus the extra instances in nixos-module.nix).

  switch  (the session menu's "Switch User", above Logout) locks this session
          and changes to the first of those VTs that has no user session, so
          another person logs in beside the running desktop.  With every VT
          taken it moves on to the next one in use (that session is locked).
  guard   (noctalia-suite-session, before Umbriel starts) when the same user
          already has a desktop on another VT, changes to it and exits, so a
          user never gets a second Umbriel on the one user manager.

Usage: switch-user.py [--vts 1,2,3] switch|guard
"""

import argparse
import os
import subprocess
import sys
import time

SEAT = "seat0"
LIVE = {"active", "online"}
PROPS = ["Id", "Name", "User", "Seat", "VTNr", "Class", "Type", "State", "Remote", "LockedHint"]


def run(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True)
    except OSError as error:
        return subprocess.CompletedProcess(cmd, 127, "", str(error))


def parse_props(text):
    props = {}
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if sep:
            props[key] = value
    return props


def sessions(runner):
    listing = runner(["loginctl", "list-sessions", "--no-legend"])
    found = []
    for line in listing.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        cmd = ["loginctl", "show-session", fields[0]]
        for prop in PROPS:
            cmd += ["-p", prop]
        props = parse_props(runner(cmd).stdout)
        if props.get("Id"):
            found.append(props)
    return found


def vt_number(session):
    try:
        return int(session.get("VTNr") or 0)
    except ValueError:
        return 0


def is_desktop(session):
    """A live login on this seat's VTs (not a greeter, an SSH login or a closing one)."""
    return (session.get("Seat") == SEAT
            and session.get("Class") == "user"
            and session.get("State") in LIVE
            and session.get("Remote") != "yes"
            and vt_number(session) > 0)


def active_vt(read_active=None):
    if read_active is None:
        def read_active():
            with open("/sys/class/tty/tty0/active") as f:
                return f.read()
    name = read_active().strip()
    return int(name[3:]) if name.startswith("tty") and name[3:].isdigit() else 0


def pick_target(vts, current, desktops):
    """The VT to change to and whether it is a free login screen."""
    busy = {vt_number(s) for s in desktops}
    for vt in vts:
        if vt != current and vt not in busy:
            return vt, True
    taken = sorted(v for v in busy if v != current)
    if not taken:
        return None, False
    later = [v for v in taken if v > current]
    return (later or taken)[0], False


def lock(runner, session, wait=5.0, sleep=time.sleep):
    """Lock the session; True only once the shell reports it locked."""
    result = runner(["noctalia", "msg", "session", "lock"])
    if result.returncode != 0 or "error" in (result.stdout or ""):
        runner(["loginctl", "lock-session", session["Id"]])
    steps = int(wait / 0.1)
    for _ in range(steps):
        state = parse_props(runner(["loginctl", "show-session", session["Id"], "-p", "LockedHint"]).stdout)
        if state.get("LockedHint") == "yes":
            # The lock surface is mapped when the hint flips; let it draw one frame.
            sleep(0.2)
            return True
        sleep(0.1)
    return False


def change_vt(runner, vt):
    return runner(["busctl", "call", "org.freedesktop.login1",
                   f"/org/freedesktop/login1/seat/{SEAT}",
                   "org.freedesktop.login1.Seat", "SwitchTo", "u", str(vt)]).returncode == 0


def notify(runner, text):
    runner(["notify-send", "-a", "Switch User", "-i", "system-users", "Switch User", text])


def do_switch(vts, runner=run, read_active=None, sleep=time.sleep):
    current = active_vt(read_active)
    all_sessions = sessions(runner)
    desktops = [s for s in all_sessions if is_desktop(s)]
    mine = next((s for s in desktops if vt_number(s) == current), None)
    target, free = pick_target(vts, current, desktops)
    if target is None:
        notify(runner, "No other login screen is set up on this computer.")
        return 1
    if not free:
        notify(runner, f"Every login screen is in use; going to the session on VT{target}.")
    if mine is not None and not lock(runner, mine, sleep=sleep):
        # Fail closed: an unlocked desktop left behind is open to the next person.
        notify(runner, "The screen did not lock, so the screen was not switched.")
        return 1
    if not change_vt(runner, target):
        notify(runner, f"Could not change to VT{target}.")
        return 1
    return 0


def do_guard(runner=run, env=None):
    """Return 0 to start the desktop, 3 when the user's other desktop was activated."""
    env = os.environ if env is None else env
    own_id = env.get("XDG_SESSION_ID", "")
    user = env.get("USER") or env.get("LOGNAME") or ""
    others = [s for s in sessions(runner)
              if is_desktop(s) and s.get("Name") == user and s.get("Id") != own_id
              and s.get("Type") in ("wayland", "x11")]
    if not others:
        return 0
    other = others[0]
    runner(["loginctl", "activate", other["Id"]])
    return 3


def main(argv=None):
    parser = argparse.ArgumentParser(description="Switch User for the Noctalia suite")
    parser.add_argument("--vts", default="1,2,3", help="VTs that run a login screen, e.g. 1,2,3")
    parser.add_argument("command", choices=["switch", "guard"])
    args = parser.parse_args(argv)
    vts = [int(v) for v in args.vts.split(",") if v.strip()]
    if args.command == "switch":
        return do_switch(vts)
    return do_guard()


if __name__ == "__main__":
    sys.exit(main())
