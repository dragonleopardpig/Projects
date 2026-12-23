"""The player's Subtitles on/off button, right-click tick and key v (scripts/mpv-subtitles.lua), in a real mpv without a window.

usage: test-mpv-subtitles.py <mpv config folder>

A stand-in for uosc keeps what the script tells the button and the open menu; the button's own click is the message uosc sends for it."""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

config = Path(sys.argv[1])
work = Path(tempfile.mkdtemp())
home = work / "mpv"
(home / "scripts").mkdir(parents=True)
shutil.copy(config / "scripts/subtitles.lua", home / "scripts/subtitles.lua")
shutil.copy(config / "input.conf", home / "input.conf")
(home / "scripts/uosc.lua").write_text("""
mp.commandv('script-message', 'uosc-version', 'test')
mp.register_script_message('set', function(name, value) mp.set_property('user-data/' .. name, value) end)
mp.register_script_message('update-menu', function(json) mp.set_property('user-data/menu', json) end)
""")

controls = (config / "script-opts/uosc.conf").read_text()
button = re.search(r"<has_sub>cycle:\w+:(\w+)@(\w+):no/yes=\w+!\?Subtitles on/off \(v\)", controls)
assert button, "the control bar has no Subtitles on/off button"
prop, owner = button.groups()

(work / "words.srt").write_text("1\n00:00:00,000 --> 00:00:09,000\nHello\n")


def film(name, *marks):
    """A short film with one subtitle track for each of `marks` (its disposition)."""
    tracks = [part for i, mark in enumerate(marks) for part in ("-map", "1", f"-disposition:s:{i}", mark)]
    subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=10:duration=9",
         "-i", work / "words.srt", "-map", "0", *tracks, "-c:v", "mpeg4", "-c:s", "srt", work / name], check=True)
    return str(work / name)


marked = film("marked.mkv", "0", "default")
unmarked = film("unmarked.mkv", "0", "0")
bare = film("bare.mkv")
sock = work / "ipc"
player = subprocess.Popen(
    ["mpv", "--vo=null", "--ao=null", "--pause", "--keep-open", f"--input-ipc-server={sock}", marked],
    env={**os.environ, "MPV_HOME": str(home), "HOME": str(work)}, stdout=subprocess.DEVNULL)


def wait(what, ready):
    end = time.monotonic() + 8
    while time.monotonic() < end:
        if ready():
            return
        time.sleep(0.05)
    raise AssertionError(what())


try:
    wait(lambda: "mpv did not start", sock.exists)
    link = socket.socket(socket.AF_UNIX)
    link.settimeout(10)
    link.connect(str(sock))
    replies = link.makefile()

    def ask(*command):
        link.sendall((json.dumps({"command": command}) + "\n").encode())
        for line in replies:
            reply = json.loads(line)
            if "event" not in reply:
                return reply.get("data")

    def seen():
        """The track whose words are on the picture (None: no words), and what the button shows."""
        track = ask("get_property", "sid") if ask("get_property", "sub-visibility") else None
        return track or None, ask("get_property", "user-data/" + prop)

    def expect(step, track):
        want = (track, "yes" if track else "no")
        wait(lambda: f"{step}: track and button are {seen()}, not {want}", lambda: seen() == want)
        print("ok:", step)

    def click(value):
        ask("script-message-to", owner, "set", prop, value)

    def load(path):
        ask("loadfile", path)
        wait(lambda: f"{path} did not open", lambda: ask("get_property", "path") == path and ask("get_property", "duration"))

    def tick():
        """The right-click menu's Subtitles entry: ticked, and can be chosen."""
        menu = json.loads(ask("get_property", "user-data/menu") or '{"items": []}')
        entry = next((item for item in menu["items"] if item["title"] == "Subtitles"), None)
        return entry and ({"check_box": True, "check_box_outline_blank": False}[entry["icon"]], entry["selectable"])

    def expect_tick(step, *want):
        wait(lambda: f"{step}: the entry is {tick()}, not {want}", lambda: tick() == want)
        print("ok:", step)

    expect("a film's default subtitles start on", 2)
    click("no")
    expect("the button turns them off", None)
    click("yes")
    expect("the button turns them on", 2)
    ask("set_property", "sid", "no")
    expect("the Subtitles list turns them off, and the button shows it", None)
    click("yes")
    expect("the button turns them on after the list", 2)
    ask("keypress", "v")
    expect("v turns them off", None)
    ask("keypress", "v")
    expect("v turns them on", 2)
    ask("set_property", "user-data/" + prop, "")  # The button is told again once the script has seen the new track.
    ask("set_property", "sid", 1)
    expect("another track is chosen in the list", 1)
    ask("set_property", "sid", "no")
    expect("then off in the list", None)
    ask("keypress", "v")
    expect("v brings back the track that was chosen", 1)

    # The menu's own entries come from input.conf; the script sends them all again with the tick.
    assert not ask("get_property", "user-data/menu"), "a closed menu was updated"
    ask("set_property", "user-data/uosc/menu/type", "menu")
    expect_tick("the right-click menu has a tick while subtitles are on", True, True)
    menu = json.loads(ask("get_property", "user-data/menu"))
    assert menu["type"] == "menu" and menu["search_submenus"]
    labels = re.findall(r"^ *(\S+) +([^#\n]*?) *#! *(.*?) *$", (config / "input.conf").read_text(), re.M)
    flat = []
    for item in menu["items"]:
        for inner in item.get("items", [item]):
            title = inner["title"] if inner is item else f"{item['title']} > {inner['title']}"
            flat.append((inner.get("hint", "#"), inner["value"], title))
    assert flat == labels and len(flat) > 10, f"the menu's entries changed:\n{flat}\n{labels}"
    print("ok: every other entry of the menu is as input.conf has it")
    entry = next(item for item in menu["items"] if item["title"] == "Subtitles")
    ask("script-binding", entry["value"].removeprefix("script-binding "))
    expect("choosing the ticked entry turns them off", None)
    expect_tick("the tick goes while the menu is open", False, True)
    ask("script-binding", entry["value"].removeprefix("script-binding "))
    expect("choosing it without a tick turns them on", 1)
    expect_tick("the tick is back", True, True)
    ask("set_property", "sid", "no")
    expect_tick("off in the Subtitles list is no tick", False, True)

    load(unmarked)
    expect("subtitles that are not marked as default start off", None)
    click("yes")
    expect("the button turns on the first of them", 1)

    load(bare)
    click("yes")
    expect("a film without subtitles stays without", None)
    expect_tick("the entry is greyed for a film without subtitles", False, False)
    assert player.poll() is None, "mpv stopped"
finally:
    player.kill()
    player.wait()
    shutil.rmtree(work)
