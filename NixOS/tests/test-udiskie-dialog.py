"""Exercise the packaged GTK prompt with a fake device, without a disk or UDisks."""
import json
import os
import re
import subprocess
import sys
import tomllib
from pathlib import Path
from types import SimpleNamespace

from udiskie.prompt import get_password_gui
from gi.repository import GLib, Gtk

suite = Path(sys.argv[1])
palette = json.loads((suite / "OLO-Neon.json").read_text())
shell = tomllib.loads((suite / "session/noctalia.toml").read_text())
template = shell["theme"]["templates"]["user"]["udiskie"]
css = Path(os.path.expandvars(template["output_path"]))
css.parent.mkdir(parents=True, exist_ok=True)
device = SimpleNamespace(id_uuid="test", ui_label_dialog="/dev/test [<test label>]")
GLib.set_prgname("udiskie")
rules = tomllib.loads((suite / "session/umbriel.toml").read_text())["window_rule"]
assert any(rule.get("default_floating") and rule.get("default_maximize") is False
           and re.fullmatch(rule["match"].get("app_id", ""), GLib.get_prgname())
           for rule in rules)

# The same daemon handles a first login without a template and both theme modes.
for mode in (None, "light", "dark"):
    if mode:
        subprocess.run(["noctalia", "theme", "--theme-json", suite / "OLO-Neon.json",
                        "--default-mode", mode, "-r", f"{template['input_path']}:{css}"], check=True)
        assert "{{" not in css.read_text()
        Gtk.CssProvider().load_from_path(str(css))
    prompt = get_password_gui(device, dict(allow_keyfile=True, allow_cache=bool(mode), cache_hint=False))
    dialog = prompt.send(None)  # stop at the await for the user's response
    assert not dialog.entry.get_visibility() and not dialog.use_cache.get_active()
    assert dialog.use_cache.get_visible() == bool(mode)
    assert dialog.entry.get_activates_default()
    assert dialog.window.get_default_widget() == dialog.window.get_widget_for_response(Gtk.ResponseType.OK)
    if mode:
        # Orchis normally draws outside the space GTK gives its indicators.
        # Exercise both rows with the same theme used by the desktop.
        toggles = [child for child in dialog.entry.get_parent().get_children()
                   if isinstance(child, Gtk.CheckButton) and child.get_visible()]
        assert len(toggles) == 2
        for toggle in toggles:
            label = toggle.get_child()
            height = toggle.get_preferred_height().natural_height
            gap = label.get_style_context().get_margin(Gtk.StateFlags.NORMAL).left
            assert height <= 26 and gap >= 8, (mode, toggle.get_label(), height, gap)
        context = dialog.window.get_style_context()
        color = context.get_color(Gtk.StateFlags.NORMAL)
        rgb = "#" + "".join(f"{round(channel * 255):02X}" for channel in (color.red, color.green, color.blue))
        assert rgb == palette[mode]["on_surface"].upper(), (mode, rgb)
    dialog.entry.set_text(" example 你好 ")
    try:
        prompt.send(Gtk.ResponseType.OK if mode else Gtk.ResponseType.CANCEL)
    except StopIteration as done:
        if mode:
            assert done.value.password == " example 你好 "
        else:
            assert done.value is None
    else:
        raise AssertionError("dialog failed to finish")
print("udiskie floating rule, first login, light and dark, checkbox spacing, masked entry, cancel and submit passed")
