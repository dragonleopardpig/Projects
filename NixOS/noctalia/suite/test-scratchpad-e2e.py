#!/usr/bin/env python3
"""End-to-end check of the agent scratchpad against a real, headless Umbriel.

Usage: test-scratchpad-e2e.py [UMBRIEL_BINARY]   (default: `umbriel` on PATH)

The binary must carry umbriel-scratchpad-close-and-launch.patch.  Everything is
contained: a private XDG_RUNTIME_DIR under ~/.local/state/noctalia-scratchpad-e2e/,
no WAYLAND_DISPLAY or UMBRIEL_SOCKET of the user's.  The user's screens and
scratchpads are never touched.  Windows are `foot` clients: "agy" is a foot with
the app id kitty-agent that runs until the test removes its file, "kitty" is a foot
with the app id kitty.

It plays what the user does: click the agy icon (scratchpad-toggle:agent, the
bar's action and Super+A), press Super+Q (spawn:kitty) while agy shows, quit agy,
press Super+Q again, and click the agy icon once more.  Before the patch, quitting
agy left the agent pad open, empty and invisible: Super+Q's kitty then floated in
the agent pad on every workspace, and the next click only closed the pad.
"""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

ROOT = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "noctalia-scratchpad-e2e"
UMBRIEL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(shutil.which("umbriel") or "umbriel")
FOOT = shutil.which("foot") or "foot"
failures = []


def check(what: str, ok: bool, detail="") -> None:
    print(f"  {'ok  ' if ok else 'FAIL'} {what}" + (f"  ({detail})" if detail and not ok else ""))
    if not ok:
        failures.append(what)


def config(agent_alive: Path) -> str:
    # The parts of suite/umbriel.nix that decide where the agent and Super+Q's kitty go.
    agent = f"{FOOT} --app-id kitty-agent sh -c 'while [ -e {agent_alive} ]; do sleep 0.1; done'"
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
name = "agent"
spawn_when_empty = "{agent.replace('"', '\\"')}"

[[window_rule]]
default_scratchpad = "agent"
[window_rule.default_floating_size_px]
height = 850
width = 1200
[window_rule.match]
app_id = "^kitty-agent$"
"""


def windows(env: dict) -> list:
    out = subprocess.run([str(UMBRIEL), "windows", "--json"], env=env, capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def msg(env: dict, action: str) -> None:
    subprocess.run([str(UMBRIEL), "msg", action], env=env, capture_output=True, text=True, check=True)


def wait_for(env: dict, predicate, timeout=8.0) -> list:
    deadline = time.monotonic() + timeout
    while True:
        current = windows(env)
        if predicate(current) or time.monotonic() > deadline:
            return current
        time.sleep(0.05)


def by_app(current: list, app_id: str) -> list:
    return [w for w in current if w["app_id"] == app_id]


def describe(current: list) -> str:
    return json.dumps([{k: w[k] for k in ("app_id", "scratchpad", "floating", "visible")} for w in current])


def play(env: dict, agent_alive: Path) -> None:
    print("Click the agy icon (scratchpad-toggle:agent)")
    agent_alive.touch()
    msg(env, "scratchpad-toggle:agent")
    now = wait_for(env, lambda c: any(w["visible"] for w in by_app(c, "kitty-agent")))
    agents = by_app(now, "kitty-agent")
    check("one click shows agy", len(agents) == 1 and agents[0]["visible"], describe(now))
    check("agy is in the agent pad", len(agents) == 1 and agents[0]["scratchpad"] == "agent", describe(now))

    print("Super+Q while agy shows (spawn:kitty)")
    msg(env, f"spawn:{FOOT} --app-id kitty sleep 120")
    now = wait_for(env, lambda c: len(by_app(c, "kitty")) == 1)
    kitty = by_app(now, "kitty")
    check("Super+Q's kitty tiles on the workspace", len(kitty) == 1 and kitty[0]["scratchpad"] == ""
          and not kitty[0]["floating"] and kitty[0]["workspace"] != "", describe(now))

    print("Quit agy")
    agent_alive.unlink()
    now = wait_for(env, lambda c: not by_app(c, "kitty-agent"))
    check("agy's window closed", not by_app(now, "kitty-agent"), describe(now))

    print("Super+Q after agy quit")
    msg(env, f"spawn:{FOOT} --app-id kitty sleep 120")
    now = wait_for(env, lambda c: len(by_app(c, "kitty")) == 2)
    kitty = by_app(now, "kitty")
    check("the second kitty tiles too (no stale agent pad)", len(kitty) == 2
          and all(w["scratchpad"] == "" and not w["floating"] for w in kitty), describe(now))

    print("Click the agy icon once")
    agent_alive.touch()
    msg(env, "scratchpad-toggle:agent")
    now = wait_for(env, lambda c: any(w["visible"] for w in by_app(c, "kitty-agent")))
    agents = by_app(now, "kitty-agent")
    check("one click launches agy again", len(agents) == 1 and agents[0]["visible"], describe(now))
    check("the kitties stay out of the agent pad",
          all(w["scratchpad"] == "" for w in by_app(now, "kitty")), describe(now))

    print("Click twice more: hide, then show")
    msg(env, "scratchpad-toggle:agent")
    now = wait_for(env, lambda c: not any(w["visible"] for w in by_app(c, "kitty-agent")))
    check("a click hides agy", len(by_app(now, "kitty-agent")) == 1
          and not by_app(now, "kitty-agent")[0]["visible"], describe(now))
    msg(env, "scratchpad-toggle:agent")
    now = wait_for(env, lambda c: any(w["visible"] for w in by_app(c, "kitty-agent")))
    check("the next click shows the same agy", len(by_app(now, "kitty-agent")) == 1
          and by_app(now, "kitty-agent")[0]["visible"], describe(now))
    agent_alive.unlink(missing_ok=True)


def main() -> int:
    shutil.rmtree(ROOT, ignore_errors=True)
    run = ROOT / "run"
    run.mkdir(parents=True)
    run.chmod(0o700)
    agent_alive = ROOT / "agent-alive"
    conf = ROOT / "config.toml"
    conf.write_text(config(agent_alive))
    env = {k: v for k, v in os.environ.items()
           if k not in ("WAYLAND_DISPLAY", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "UMBRIEL_SOCKET")}
    env.update(XDG_RUNTIME_DIR=str(run), DBUS_SYSTEM_BUS_ADDRESS=f"unix:path={run}/no-system-bus")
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
        play(env, agent_alive)
    finally:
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
