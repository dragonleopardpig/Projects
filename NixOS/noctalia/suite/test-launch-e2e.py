#!/usr/bin/env python3
"""End-to-end check of where launches land, against a real, headless Umbriel.

Usage: test-launch-e2e.py [UMBRIEL_BINARY]   (default: `umbriel` on PATH)

The binary must carry the suite's Umbriel patches.  Everything is
contained: a private XDG_RUNTIME_DIR under ~/.local/state/noctalia-launch-e2e/, no
WAYLAND_DISPLAY or UMBRIEL_SOCKET of the user's.  The user's screens, windows and
scratchpads are never touched.  Windows are `foot` clients with the app ids of the
real ones; "agy" and the drop-down terminal run until the test removes their file.

1. The drop-down terminal (scratchpad-toggle:terminal, Mod+Ctrl+T): Super+Q while it
   shows, closing it, Super+Q again, opening it again.  Before the patch, closing it
   left the pad open, empty and invisible: Super+Q's kitty then floated in the pad
   on every workspace, and the next toggle only closed the pad.
2. The agent (agent-open.sh, run by Super+A and the AI widget): agy opens as an
   ordinary tiled window, a double click opens one agy, Super+Q tiles beside it,
   the icon goes back to agy from another workspace, and once agy is closed one
   click starts it again (the real command adds --continue, checked by the
   suite's agentOpen flake check).
3. Switch away while a terminal command and a launcher app are starting. Their
   windows belong beside the caller, without disturbing the new workspace.
4. Switch away while Windows is starting (the real scripts/winapps-memory.py, with
   stand-ins for the VM and its viewer).  It opens where it was launched, the view
   and focus stay put, and it goes fullscreen once its workspace is visited.
"""

import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
WINAPPS = HERE.parents[1] / "scripts/winapps-memory.py"
ROOT = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "noctalia-launch-e2e"
UMBRIEL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(shutil.which("umbriel") or "umbriel")
FOOT = shutil.which("foot") or "foot"
failures = []


def check(what: str, ok: bool, detail="") -> None:
    print(f"  {'ok  ' if ok else 'FAIL'} {what}" + (f"  ({detail})" if detail and not ok else ""))
    if not ok:
        failures.append(what)


def until_removed(app_id: str, alive: Path) -> str:
    return f"{FOOT} --app-id {app_id} sh -c 'while [ -e {alive} ]; do sleep 0.1; done'"


def config(term_alive: Path) -> str:
    # The parts of suite/umbriel.nix that decide where these windows go.
    term = until_removed("kitty-dropterm", term_alive).replace('"', '\\"')
    return f"""[general]
xwayland = false

[input.focus]
follows_mouse = true

[layout]
mode = "dwindle"

[animation]
enabled = false

[animation.scratchpad]
dim = 0.0
blur = false

[[scratchpad]]
name = "terminal"
spawn_when_empty = "{term}"

[[window_rule]]
default_scratchpad = "terminal"
[window_rule.default_floating_size_px]
height = 800
width = 1400
[window_rule.match]
app_id = "^kitty-dropterm$"
"""


class Desktop:
    def __init__(self, env: dict):
        self.env = env

    def windows(self) -> list:
        out = subprocess.run([str(UMBRIEL), "windows", "--json"], env=self.env,
                             capture_output=True, text=True, check=True)
        return json.loads(out.stdout)

    def focused_workspace(self) -> str:
        out = subprocess.run([str(UMBRIEL), "workspaces", "--json"], env=self.env,
                             capture_output=True, text=True, check=True)
        return next((w["id"] for w in json.loads(out.stdout) if w.get("focused")), "")

    def msg(self, action: str) -> None:
        subprocess.run([str(UMBRIEL), "msg", action], env=self.env, capture_output=True, text=True, check=True)

    def wait_for(self, predicate, timeout=8.0) -> list:
        deadline = time.monotonic() + timeout
        while True:
            current = self.windows()
            if predicate(current) or time.monotonic() > deadline:
                return current
            time.sleep(0.05)

    def super_q(self) -> None:
        self.msg(f"spawn:{FOOT} --app-id kitty sleep 120")


def by_app(current: list, app_id: str) -> list:
    return [w for w in current if w["app_id"] == app_id]


def tiled(w: dict) -> bool:
    return w["scratchpad"] == "" and not w["floating"] and w["workspace"] != ""


def describe(current: list) -> str:
    keys = ("app_id", "scratchpad", "floating", "visible", "workspace", "active")
    return json.dumps([{k: w.get(k) for k in keys} for w in current])


def play_terminal(d: Desktop, alive: Path) -> None:
    print("1. Drop-down terminal (scratchpad)")
    alive.touch()
    d.msg("scratchpad-toggle:terminal")
    now = d.wait_for(lambda c: any(w["visible"] for w in by_app(c, "kitty-dropterm")))
    term = by_app(now, "kitty-dropterm")
    check("one toggle shows the drop-down", len(term) == 1 and term[0]["visible"]
          and term[0]["scratchpad"] == "terminal", describe(now))

    d.super_q()
    now = d.wait_for(lambda c: len(by_app(c, "kitty")) == 1)
    check("Super+Q while it shows tiles on the workspace",
          len(by_app(now, "kitty")) == 1 and tiled(by_app(now, "kitty")[0]), describe(now))

    alive.unlink()
    now = d.wait_for(lambda c: not by_app(c, "kitty-dropterm"))
    check("the drop-down closed", not by_app(now, "kitty-dropterm"), describe(now))
    d.super_q()
    now = d.wait_for(lambda c: len(by_app(c, "kitty")) == 2)
    check("Super+Q after it closed tiles too (no stale pad)",
          len(by_app(now, "kitty")) == 2 and all(tiled(w) for w in by_app(now, "kitty")), describe(now))

    alive.touch()
    d.msg("scratchpad-toggle:terminal")
    now = d.wait_for(lambda c: any(w["visible"] for w in by_app(c, "kitty-dropterm")))
    check("one toggle opens it again", len(by_app(now, "kitty-dropterm")) == 1
          and by_app(now, "kitty-dropterm")[0]["visible"], describe(now))
    d.msg("scratchpad-toggle:terminal")
    now = d.wait_for(lambda c: not any(w["visible"] for w in by_app(c, "kitty-dropterm")))
    check("the next toggle hides it", len(by_app(now, "kitty-dropterm")) == 1
          and not by_app(now, "kitty-dropterm")[0]["visible"], describe(now))
    alive.unlink(missing_ok=True)
    d.wait_for(lambda c: not by_app(c, "kitty-dropterm"))


def play_agent(d: Desktop, alive: Path) -> None:
    print("2. Agent (agent-open.sh: Super+A and the AI widget)")
    opener = [str(HERE / "agent-open.sh"), "kitty-agent", until_removed("kitty-agent", alive)]

    def click() -> None:
        subprocess.run(opener, env=d.env, capture_output=True, text=True, check=True, timeout=20)

    start = d.focused_workspace()
    kitties = len(by_app(d.windows(), "kitty"))
    alive.touch()
    click()
    click()  # a double click
    now = d.wait_for(lambda c: by_app(c, "kitty-agent"))
    time.sleep(1.0)
    now = d.windows()
    agents = by_app(now, "kitty-agent")
    check("a double click opens one agy", len(agents) == 1, describe(now))
    check("agy is an ordinary tiled window", len(agents) == 1 and tiled(agents[0]), describe(now))
    check("agy has the focus", len(agents) == 1 and agents[0]["active"], describe(now))

    d.super_q()
    now = d.wait_for(lambda c: len(by_app(c, "kitty")) == kitties + 1)
    new = by_app(now, "kitty")[-1:]
    check("Super+Q tiles beside agy", len(by_app(now, "kitty")) == kitties + 1
          and all(tiled(w) for w in new), describe(now))

    d.msg("workspace-switch:2")
    time.sleep(0.3)
    away = d.focused_workspace()
    click()
    deadline = time.monotonic() + 5
    while d.focused_workspace() != start and time.monotonic() < deadline:
        time.sleep(0.05)
    now = d.windows()
    agents = by_app(now, "kitty-agent")
    check("from another workspace the icon goes back to agy", away != start
          and d.focused_workspace() == start and len(agents) == 1 and agents[0]["active"],
          f"start={start} away={away} now={d.focused_workspace()} {describe(now)}")

    alive.unlink()
    now = d.wait_for(lambda c: not by_app(c, "kitty-agent"))
    check("closing agy's window ends it", not by_app(now, "kitty-agent"), describe(now))
    alive.touch()
    click()
    now = d.wait_for(lambda c: by_app(c, "kitty-agent"))
    agents = by_app(now, "kitty-agent")
    check("after closing, one click starts agy again", len(agents) == 1 and tiled(agents[0]), describe(now))
    alive.unlink(missing_ok=True)


def play_delayed_launch(d: Desktop) -> None:
    print("3. Delayed launches")
    origin = d.focused_workspace()
    gate = ROOT / "launch"
    os.mkfifo(gate)
    # Hold each client before it connects to Wayland, without a timing race.
    with gate.open("r+b", buffering=0) as release:
        def delayed(app_id: str) -> str:
            return (f"read -r go < {shlex.quote(str(gate))}; "
                    f"exec {shlex.quote(FOOT)} --app-id {app_id} sleep 120")

        # No fresh activation token for a command from a long-running shell.
        command = ["env", "-u", "XDG_ACTIVATION_TOKEN", "-u", "UMBRIEL_LAUNCH_TOKEN",
                   "-u", "DESKTOP_STARTUP_ID", "sh", "-c", delayed("child")]
        d.msg("spawn:" + shlex.join([FOOT, "--app-id", "caller", *command]))
        now = d.wait_for(lambda c: by_app(c, "caller"))
        check("the caller opens here and gets focus", any(
            w["workspace"] == origin and w["active"] for w in by_app(now, "caller")), describe(now))
        # A desktop launcher passes the standard token, not Umbriel's private one.
        d.msg("spawn:unset UMBRIEL_LAUNCH_TOKEN; " + delayed("launcher-app"))
        d.msg("workspace-switch:2")
        away = d.focused_workspace()
        d.msg("spawn:" + shlex.join([FOOT, "--app-id", "current", "sleep", "120"]))
        now = d.wait_for(lambda c: any(w["active"] for w in by_app(c, "current")))
        check("another workspace is active", away != origin and any(
            w["workspace"] == away and w["active"] for w in by_app(now, "current")), describe(now))
        release.write(b"go\ngo\n")
        now = d.wait_for(lambda c: by_app(c, "child") and by_app(c, "launcher-app"))
        for app in ("child", "launcher-app"):
            check(f"{app} opens silently on the calling workspace", any(
                w["workspace"] == origin and not w["visible"] and not w["active"]
                for w in by_app(now, app)), describe(now))
        check("workspace and keyboard focus stay put", d.focused_workspace() == away
              and any(w["active"] for w in by_app(now, "current")), describe(now))


def play_windows(d: Desktop) -> None:
    print("4. Windows (winapps-memory.py)")
    home, tools, gate, said = ROOT / "home", ROOT / "winapps-bin", ROOT / "windows-gate", ROOT / "windows-said"
    (home / ".config/winapps").mkdir(parents=True)
    (home / ".config/winapps/memory.env").write_text(
        "WINAPPS_RAM_SIZE=4G\nWINAPPS_CPU_CORES=1\nWINAPPS_DESKTOP_SCALE=100\nWINAPPS_FULLSCREEN=1\n")
    tools.mkdir()
    os.mkfifo(gate)
    viewer = f"read -r go < {shlex.quote(str(gate))}; exec {shlex.quote(FOOT)} --app-id 'Microsoft Windows' sleep 120"
    for name, body in (("winapps", viewer), ("podman", "echo exited")):
        (tools / name).write_text(f"#!/bin/sh\n{body}\n")
        (tools / name).chmod(0o755)

    def launch() -> None:
        said.unlink(missing_ok=True)
        # The manager's window is the viewer's ancestor; neither passes on an activation token.
        command = ["env", "-u", "XDG_ACTIVATION_TOKEN", "-u", "UMBRIEL_LAUNCH_TOKEN", "-u", "DESKTOP_STARTUP_ID",
                   f"HOME={home}", f"PATH={tools}:{d.env['PATH']}", "XDG_CURRENT_DESKTOP=umbriel", "sh", "-c",
                   shlex.join([sys.executable, str(WINAPPS), "windows"])
                   + f" > {shlex.quote(str(said))} 2>&1; echo finished >> {shlex.quote(str(said))}; sleep 120"]
        d.msg("spawn:" + shlex.join([FOOT, "--app-id", "io.github.winapps.Settings", *command]))

    def windows(current: list) -> dict:
        return next(iter(by_app(current, "Microsoft Windows")), {})

    def finished() -> bool:
        return said.exists() and "finished" in said.read_text()

    def ready(current: list) -> bool:
        w = windows(current)
        return bool(w.get("fullscreen") and w["active"]) and finished() and "is ready" in said.read_text()

    d.msg("workspace-switch:3")
    origin = d.focused_workspace()
    with gate.open("r+b", buffering=0) as release:
        launch()
        d.wait_for(lambda c: any(w["active"] for w in by_app(c, "io.github.winapps.Settings")))
        d.msg("workspace-switch:4")
        away = d.focused_workspace()
        d.msg("spawn:" + shlex.join([FOOT, "--app-id", "working", "sleep", "120"]))
        d.wait_for(lambda c: any(w["active"] for w in by_app(c, "working")))
        release.write(b"go\n")
        d.wait_for(windows)
        time.sleep(1.5)  # the launcher looks for the viewer every half second
        now = d.windows()
        check("Windows opens on the workspace it was launched from", away != origin
              and windows(now).get("workspace") == origin, describe(now))
        check("the view and keyboard focus stay put", d.focused_workspace() == away
              and any(w["active"] for w in by_app(now, "working")), f"now={d.focused_workspace()} {describe(now)}")
        d.msg("workspace-switch:3")
        now = d.wait_for(ready)
        check("going to it shows it fullscreen", ready(now), describe(now))

        for w in [windows(now), *by_app(now, "io.github.winapps.Settings")]:
            if w:
                d.msg(f"window-close:{w['id']}")
        d.wait_for(lambda c: not windows(c) and not by_app(c, "io.github.winapps.Settings"))
        launch()
        release.write(b"go\n")
        now = d.wait_for(ready)
        check("staying there shows it fullscreen at once", d.focused_workspace() == origin and ready(now), describe(now))


def main() -> int:
    shutil.rmtree(ROOT, ignore_errors=True)
    run = ROOT / "run"
    run.mkdir(parents=True)
    run.chmod(0o700)
    term_alive, agent_alive = ROOT / "terminal-alive", ROOT / "agent-alive"
    conf = ROOT / "config.toml"
    conf.write_text(config(term_alive))
    env = {k: v for k, v in os.environ.items()
           if k not in ("WAYLAND_DISPLAY", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "UMBRIEL_SOCKET")}
    env.update(XDG_RUNTIME_DIR=str(run), DBUS_SYSTEM_BUS_ADDRESS=f"unix:path={run}/no-system-bus",
               PATH=f"{UMBRIEL.parent}:{env.get('PATH', '')}")
    compositor = subprocess.Popen(
        [str(UMBRIEL), "-c", str(conf)],
        env={**env, "WLR_BACKENDS": "headless", "WLR_LIBINPUT_NO_DEVICES": "1", "WLR_HEADLESS_OUTPUTS": "1"},
        stdout=open(ROOT / "umbriel.log", "w"), stderr=subprocess.STDOUT, start_new_session=True,
    )
    try:
        for _ in range(300):
            socks = list(run.glob("umbriel-*.sock"))
            if socks:
                break
            time.sleep(0.05)
        else:
            print("compositor did not start; see", ROOT / "umbriel.log")
            return 1
        env.update(UMBRIEL_SOCKET=str(socks[0]), WAYLAND_DISPLAY=socks[0].stem.removeprefix("umbriel-"))
        desktop = Desktop(env)
        play_terminal(desktop, term_alive)
        play_agent(desktop, agent_alive)
        play_delayed_launch(desktop)
        play_windows(desktop)
    finally:
        term_alive.unlink(missing_ok=True)
        agent_alive.unlink(missing_ok=True)
        # Only the compositor this test started; its clients lose their display and exit with it.
        os.killpg(compositor.pid, signal.SIGTERM)
        try:
            compositor.wait(timeout=10)
        except subprocess.TimeoutExpired:
            os.killpg(compositor.pid, signal.SIGKILL)
    print("FAILED: " + ", ".join(failures) if failures else "all checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
