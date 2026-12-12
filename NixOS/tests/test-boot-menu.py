"""Checks for tests/boot-menu.nix (facts JSON from the evaluated hosts)."""
import json
import re
import struct
import sys
from pathlib import Path

hosts = json.loads(Path(sys.argv[1]).read_text())
failures = []


def check(ok, msg):
    if not ok:
        failures.append(msg)


def pf2_name(path):
    """The NAME section of a GRUB PF2 font: the name theme.txt must use."""
    b = path.read_bytes()
    i = 0
    while i + 8 <= len(b):
        tag, n = b[i:i + 4], struct.unpack(">I", b[i + 4:i + 8])[0]
        if tag == b"NAME":
            return b[i + 8:i + 8 + n].rstrip(b"\0").decode()
        i += 8 + n
    return None


m90 = hosts["M90aPro"]
check(m90["timeout"] is None, f"M90aPro: GRUB must wait for a pick (timeout null), got {m90['timeout']}")
check(m90["useOSProber"] is False, "M90aPro: os-prober would add Windows a second time, after NixOS")
check(m90["extraEntriesBeforeNixOS"] is True, "M90aPro: the Windows entry must come before NixOS")
check(str(m90["default"]) == "0", f"M90aPro: the highlighted entry is the first one (default 0), got {m90['default']}")
entries = m90["extraEntries"]
check(entries.lstrip().startswith('menuentry "Windows"'), "M90aPro: extraEntries must start with the Windows entry")
check(entries.count("menuentry ") == 1, "M90aPro: only the Windows entry is added")
check("search --no-floppy --fs-uuid --set=root BE32-A3AA" in entries, "M90aPro: Windows entry must look for Windows' EFI partition")
check("search --no-floppy --file --set=root /EFI/Microsoft/Boot/bootmgfw.efi" in entries,
      "M90aPro: Windows entry needs the boot-manager file fallback (Windows reinstalled)")
check("chainloader /EFI/Microsoft/Boot/bootmgfw.efi" in entries, "M90aPro: Windows entry must chainload the Windows boot manager")

# reboot-nixos: next_entry must name the NixOS entry install-grub writes ("menuentry \"<distroName>\"").
check(m90["rebootNixos"] is not None, "M90aPro: reboot-nixos is missing")
if m90["rebootNixos"]:
    script = Path(m90["rebootNixos"], "bin/reboot-nixos").read_text()
    check(f"set next_entry={m90['distroName']}" in script,
          f"reboot-nixos must set next_entry to the NixOS entry title {m90['distroName']!r}")
    check("grub-editenv /boot/grub/grubenv" in script, "reboot-nixos must write /boot/grub/grubenv")
    check("systemctl reboot" in script, "reboot-nixos must reboot")

for name, h in hosts.items():
    if name == "M90aPro":
        continue
    check(h["timeout"] == 5, f"{name}: boot menu countdown must stay 5 s, got {h['timeout']}")
    check(h["useOSProber"] is True, f"{name}: os-prober must stay on")
    check(h["extraEntriesBeforeNixOS"] is False, f"{name}: entry order must stay NixOS first")
    check(h["rebootNixos"] is None, f"{name}: reboot-nixos is M90aPro's only")

for name, h in hosts.items():
    theme = Path(h["theme"])
    text = (theme / "theme.txt").read_text()
    wanted = set(re.findall(r'(?:item_font|font|terminal-font)\s*[=:]\s*"([^"]+)"', text))
    bundled = {pf2_name(f): f.name for f in theme.glob("*.pf2")}
    check(wanted, f"{name}: theme.txt names no fonts")
    for font in wanted:
        check(font in bundled, f"{name}: theme.txt asks for {font!r}, bundled are {sorted(bundled)}")
    item = re.search(r'item_font\s*=\s*"([^"]+)"', text)
    check(item and item.group(1) == "DejaVu Sans Bold 28",
          f"{name}: menu entries must use DejaVu Sans Bold 28 (2k theme), got {item and item.group(1)}")
    check("DejaVu Sans Regular" not in text, f"{name}: the thin DejaVu Sans Regular is still named in theme.txt")
    check(not any(f.startswith("dejavu_sans_") and "bold" not in f for f in bundled.values()),
          f"{name}: unused DejaVu Sans Regular font still bundled: {sorted(bundled.values())}")

if failures:
    print("\n".join("FAIL: " + f for f in failures))
    sys.exit(1)
print(f"boot-menu: all checks passed for {len(hosts)} hosts")
