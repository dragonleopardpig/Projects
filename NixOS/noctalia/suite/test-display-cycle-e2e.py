#!/usr/bin/env python3
"""End-to-end check of F7 Duplicate against a real, headless Umbriel.

Usage: test-display-cycle-e2e.py [UMBRIEL_BINARY]   (default: `umbriel` on PATH)

The binary must carry umbriel-output-mirror.patch.  Everything is contained:
a private XDG_RUNTIME_DIR, XDG_CONFIG_HOME and XDG_STATE_HOME under
~/.local/state/noctalia-display-cycle-e2e/, no session bus, no WAYLAND_DISPLAY
of the user's, and the watchers run as this test's own child processes, not as
units of the user's systemd.  The user's screens and F7 are never touched.

It presses F7 the way the user does (Laptop only -> Duplicate -> Extend ->
External only -> Laptop only) and then plays what no F7 press covers: the
umbriel-displays plugin writing `enabled = false` for the mirror, the TV
unplugged and plugged in again, the lid closing, and a re-login.
"""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
LAPTOP, TV = "HEADLESS-1", "HDMI-A-1"
ROOT = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "noctalia-display-cycle-e2e"


def load_cycle():
    spec = importlib.util.spec_from_file_location("display_cycle", HERE / "display-cycle.py")
    cycle = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(cycle)
    registry = ROOT / "watchers.json"

    def alive(pid: int) -> bool:
        try:
            return Path(f"/proc/{pid}/stat").read_text().split(") ", 1)[1].split()[0] != "Z"
        except (OSError, IndexError):
            return False

    def read_registry() -> dict:
        try:
            return {t: pid for t, pid in json.loads(registry.read_text()).items() if alive(pid)}
        except (OSError, ValueError):
            return {}

    def start_mirror_watchers(source, targets):
        reg = read_registry()
        for target, keys in targets.items():
            child = subprocess.Popen([sys.executable, __file__, "--watch", source, target, *keys])
            reg[target] = child.pid
        registry.write_text(json.dumps(reg))

    def running_mirror_units():
        return [cycle.mirror_unit(t) + ".service" for t in read_registry()]

    def stop_mirrors():
        for pid in read_registry().values():
            os.kill(pid, signal.SIGTERM)  # only watchers this test started
        registry.write_text("{}")

    def no_wl_mirror(*_args, **_kwargs):
        raise AssertionError("native Duplicate must not start wl-mirror")

    cycle.is_internal_name = lambda name: name == LAPTOP
    cycle.is_lid_closed = lambda *_a, **_k: (ROOT / "lid-closed").exists()
    cycle.is_internal_on_secondary_gpu = lambda *_a, **_k: False
    cycle.start_mirror_watchers = start_mirror_watchers
    cycle.running_mirror_units = running_mirror_units
    cycle.stop_mirrors = stop_mirrors
    cycle.start_mirrors = no_wl_mirror
    return cycle


if len(sys.argv) >= 5 and sys.argv[1] == "--watch":
    sys.exit(load_cycle().mirror_watch(sys.argv[2], sys.argv[3], sys.argv[4:]))

UMBRIEL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(shutil.which("umbriel") or "umbriel")
failures = []


def check(what: str, ok: bool, detail="") -> None:
    print(f"  {'ok  ' if ok else 'FAIL'} {what}" + (f"  ({detail})" if detail and not ok else ""))
    if not ok:
        failures.append(what)


def main() -> int:
    shutil.rmtree(ROOT, ignore_errors=True)
    run, config, state, fake_bin = ROOT / "run", ROOT / "config", ROOT / "state", ROOT / "bin"
    for d in (run, config / "umbriel", state, fake_bin):
        d.mkdir(parents=True)
    run.chmod(0o700)
    log = ROOT / "notify.log"
    for name in ("notify-send", "noctalia"):
        fake = fake_bin / name
        fake.write_text(f'#!/bin/sh\necho "{name} $*" >> "{log}"\n')
        fake.chmod(0o755)
    umbriel_dir = config / "umbriel"
    outputs_toml, rules_toml = umbriel_dir / "outputs.toml", umbriel_dir / "display-mirror.toml"
    (umbriel_dir / "config.toml").write_text(
        "[general]\nxwayland = false\n\n[include.optional]\n"
        f'files = ["{outputs_toml}", "{rules_toml}"]\n'
    )
    # Start in Laptop only: the TV's section says it is off.
    outputs_toml.write_text(
        f'[output.{LAPTOP}]\nmode = "2560x1600"\nscale = 1.25\nposition = [0, 0]\n\n'
        f'[output.{TV}]\nscale = 1.25\nenabled = false\n'
    )
    env = {k: v for k, v in os.environ.items()
           if k not in ("WAYLAND_DISPLAY", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "UMBRIEL_SOCKET")}
    env.update(XDG_RUNTIME_DIR=str(run), XDG_CONFIG_HOME=str(config), XDG_STATE_HOME=str(state),
               DBUS_SYSTEM_BUS_ADDRESS=f"unix:path={run}/no-system-bus",
               PATH=f"{fake_bin}:{UMBRIEL.parent}:{env.get('PATH', '')}")
    compositor = subprocess.Popen(
        [str(UMBRIEL), "-c", str(umbriel_dir / "config.toml")],
        env={**env, "WLR_BACKENDS": "headless", "WLR_LIBINPUT_NO_DEVICES": "1", "WLR_HEADLESS_OUTPUTS": "1"},
        stdout=open(ROOT / "umbriel.log", "w"), stderr=subprocess.STDOUT, start_new_session=True,
    )
    try:
        for _ in range(200):
            socks = list(run.glob("umbriel-*.sock"))
            if socks:
                break
            time.sleep(0.05)
        else:
            print("compositor did not start; see", ROOT / "umbriel.log")
            return 1
        env.update(UMBRIEL_SOCKET=str(socks[0]), WAYLAND_DISPLAY=socks[0].stem.removeprefix("umbriel-"))
        os.environ.clear()
        os.environ.update(env)
        return play(load_cycle(), outputs_toml, rules_toml, log)
    finally:
        cycle_stop = load_cycle()
        cycle_stop.stop_mirrors()
        compositor.send_signal(signal.SIGTERM)
        code = compositor.wait(timeout=10)
        check("compositor exits cleanly", code == 0, f"exit {code}")
        print("result:", "PASS" if not failures else f"FAIL ({len(failures)})", "-- logs in", ROOT)


def umbriel(*args: str) -> str:
    return subprocess.run(["umbriel", *args], capture_output=True, text=True, check=False).stdout


def outputs() -> dict:
    umbriel("settle")
    return {o["name"]: o for o in json.loads(umbriel("outputs", "--json"))}


def f7(cycle, *args: str) -> None:
    sys.argv = ["display-cycle", *args]
    try:
        cycle.main()
    except SystemExit:
        pass
    umbriel("settle")


def wait_for(condition, timeout_s: float = 6.0) -> bool:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if condition():
            return True
        time.sleep(0.2)
    return condition()


def tv_sections(path: Path) -> dict:
    import tomllib
    data = tomllib.loads(path.read_text()).get("output", {})
    return {k: v for k, v in data.items() if k != LAPTOP}


def side_by_side(o: dict) -> bool:
    """The user's arrangement: TV on the laptop's left, tops level, so the
    pointer crosses at the laptop's left edge."""
    tv, lap = o[TV], o[LAPTOP]
    return (tv["enabled"] and lap["enabled"] and tv["position"]["y"] == lap["position"]["y"]
            and tv["position"]["x"] + tv["logical_size"]["width"] == lap["position"]["x"])


def play(cycle, outputs_toml: Path, rules_toml: Path, log: Path) -> int:
    print("0. Laptop only, TV plugged in")
    umbriel("output-create", TV, "3840x2160")
    o = outputs()
    check("TV is off, laptop on", not o[TV]["enabled"] and o[LAPTOP]["enabled"], o[TV])
    check("this Umbriel reports \"mirror\" (native mirroring)", "mirror" in o[TV])

    print("1. F7 -> Duplicate")
    f7(cycle)
    o = outputs()
    check("TV mirrors the laptop", o[TV].get("mirror") == LAPTOP, o[TV])
    check("TV is powered", o[TV]["powered"])
    check("TV zoom covers it (1.875 for 2048x1280 on 3840x2160)", abs(o[TV]["scale"] - 1.875) < 1e-6, o[TV]["scale"])
    check("laptop keeps its own desktop", o[LAPTOP]["enabled"] and o[LAPTOP]["scale"] == 1.25)
    rules = rules_toml.read_text()
    check("struts keep windows in the 16:9 area", "[layout.struts]" in rules and "top = 64" in rules
          and "bottom = 64" in rules, rules)
    check("no wl-mirror window rule", "[[window_rule]]" not in rules)
    check("one watcher runs", len(cycle.running_mirror_units()) == 1)
    check("message said Duplicate", "Duplicate displays" in log.read_text())

    print("2. The umbriel-displays plugin writes enabled = false for the mirror")
    secs = cycle.read_outputs_toml(str(outputs_toml))
    for sec in tv_sections(outputs_toml):
        secs[sec]["enabled"] = False
    outputs_toml.write_text(cycle.render_outputs_toml(secs))
    umbriel("msg", "config-reload")
    o = outputs()
    check("TV still mirrors", o[TV].get("mirror") == LAPTOP and o[TV]["powered"], o[TV])
    check("watcher still runs", len(cycle.running_mirror_units()) == 1)

    print("3. F7 -> Extend")
    f7(cycle)
    o = outputs()
    check("TV is its own screen again", o[TV]["enabled"] and o[TV].get("mirror") is None, o[TV])
    check("TV back at its own scale 1.25", o[TV]["scale"] == 1.25, o[TV]["scale"])
    tv = tv_sections(outputs_toml)
    check("no mirror / enabled = false left in outputs.toml",
          all("mirror" not in s and s.get("enabled") is not False for s in tv.values()), tv)
    check("struts gone", "[layout.struts]" not in rules_toml.read_text())
    check("watcher stopped", not cycle.running_mirror_units())
    check("nothing saved left", not cycle.read_saved_settings())

    print("3b. In Extend the user drags the TV to the laptop's left (arrangement window)")
    secs = cycle.read_outputs_toml(str(outputs_toml))
    tv_key = next(iter(tv_sections(outputs_toml)))
    secs[tv_key]["position"], secs[LAPTOP]["position"] = [0, 0], [3072, 0]
    outputs_toml.write_text(cycle.render_outputs_toml(secs))
    umbriel("msg", "config-reload")
    check("TV left of the laptop", side_by_side(outputs()))

    print("4. F7 -> External only, 5. F7 -> Laptop only")
    f7(cycle)
    o = outputs()
    check("External only", o[TV]["enabled"] and not o[LAPTOP]["enabled"])
    f7(cycle)
    o = outputs()
    check("Laptop only", not o[TV]["enabled"] and o[LAPTOP]["enabled"] and o[TV].get("mirror") is None)

    print("5b. F7 -> Duplicate, F7 -> Extend: the TV is back on the laptop's left")
    f7(cycle)
    check("mirroring", outputs()[TV].get("mirror") == LAPTOP)
    f7(cycle)
    check("Extend keeps the user's arrangement", side_by_side(outputs()), outputs())
    f7(cycle)
    f7(cycle)  # External only -> Laptop only

    print("6. F7 -> Duplicate, then the TV is unplugged")
    f7(cycle)
    check("mirroring", outputs()[TV].get("mirror") == LAPTOP)
    umbriel("output-destroy", TV)
    check("watcher finished", wait_for(lambda: not cycle.running_mirror_units()))
    check("struts gone", wait_for(lambda: "[layout.struts]" not in rules_toml.read_text()))
    tv = tv_sections(outputs_toml)
    check("TV's sections lost mirror and enabled = false",
          all("mirror" not in s and s.get("enabled") is not False for s in tv.values()), tv)

    print("7. TV plugged in again")
    umbriel("output-create", TV, "3840x2160")
    o = outputs()
    check("TV comes back as a screen, not dark, not mirroring",
          o[TV]["enabled"] and o[TV].get("mirror") is None, o[TV])
    check("...and where the user arranged it (left of the laptop)", side_by_side(o), o)

    print("8. Duplicate, then the lid closes (relayout)")
    f7(cycle, "duplicate")
    check("mirroring", outputs()[TV].get("mirror") == LAPTOP)
    (ROOT / "lid-closed").touch()
    f7(cycle, "relayout")
    (ROOT / "lid-closed").unlink()
    o = outputs()
    check("External only: TV a screen, laptop off", o[TV]["enabled"] and not o[LAPTOP]["enabled"], o)
    check("struts gone", "[layout.struts]" not in rules_toml.read_text())
    check("watcher stopped", not cycle.running_mirror_units())

    print("9. Duplicate kept across a re-login (relayout at login, no watchers yet)")
    f7(cycle, "laptop")
    f7(cycle, "duplicate")
    cycle.stop_mirrors()  # a re-login leaves no watcher behind
    f7(cycle, "relayout")
    o = outputs()
    check("still mirroring", o[TV].get("mirror") == LAPTOP, o[TV])
    check("watcher started again", len(cycle.running_mirror_units()) == 1)
    f7(cycle)
    check("F7 then goes to Extend", outputs()[TV]["enabled"] and not cycle.running_mirror_units())
    return 1 if failures else 0


if __name__ == "__main__":
    code = main()
    sys.exit(1 if failures else code)
