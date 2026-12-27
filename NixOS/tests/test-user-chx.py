"""Assertions for tests/user-chx.nix.  usage: test-user-chx.py FACTS.json"""
import json
import sys

facts = json.load(open(sys.argv[1]))
errors = []


def check(ok, message):
    if not ok:
        errors.append(message)


# Only on M90aPro (USER 2026-12-10) and CRUCIAL-SSD (USER 2026-12-22), system and Home Manager alike.
HOSTS = ["CRUCIAL-SSD", "M90aPro"]
check(facts["hostsWithChx"] == HOSTS, f"chx on hosts {facts['hostsWithChx']}")
check(facts["hostsWithHmChx"] == HOSTS, f"chx home on hosts {facts['hostsWithHmChx']}")

# A login user, not an administrator.
chx = facts["chx"]
check(chx["isNormalUser"], "chx is not a normal (login) user")
check(chx["uid"] == 1001, f"chx uid {chx['uid']}")
check(chx["home"] == "/home/chx", f"chx home {chx['home']}")
check("wheel" not in chx["extraGroups"], "chx is in wheel")
check("chx" not in facts["sudoUsers"], "chx has a sudo rule")
check(all(g not in chx["extraGroups"] for g in facts["sudoGroups"]), "chx is in a sudo group")
check(not facts["doas"], "doas is enabled")
check(not any(a.endswith(":chx") for a in facts["polkitAdmins"]), "chx is a polkit admin")
check(not any(a == f"unix-group:{g}" for a in facts["polkitAdmins"] for g in chx["extraGroups"]),
      "a chx group is a polkit admin group")
# Immutable users on the wiped root: the password must come from /persist.
check(not facts["mutableUsers"], "users are mutable")
check(chx["hashedPasswordFile"] == "/persist/passwords/chx",
      f"chx password file {chx['hashedPasswordFile']}")

# The same desktop as thinky.
hm_chx, hm_thinky = facts["hm"]["chx"], facts["hm"]["thinky"]
check(hm_chx["home"] == "/home/chx" and hm_chx["username"] == "chx", "chx home-manager identity")
for f in ["umbriel/config.toml", "noctalia-suite/noctalia/config.toml",
          "systemd/user/umbriel.service.d/zz-noctalia-user-config.conf"]:
    check(f in hm_chx["configFiles"], f"chx lacks the desktop file {f}")
shared = set(hm_thinky["configFiles"]) & set(hm_chx["configFiles"])
check(len(shared) >= 0.9 * len(hm_chx["configFiles"]), "chx config files differ from thinky's")
check(hm_chx["gitEnabled"], "git not enabled for chx")

# None of thinky's accounts, sync daemons, work launchers or Emacs setup.
personal_services = ["filelu-update", "filelu-mount", "mega-cmd"]
personal_prefixes = ("scramble", "gdrive", "protondrive", "rclone-mega")
for s in personal_services:
    check(s in hm_thinky["services"], f"thinky lost the service {s}")
    check(s not in hm_chx["services"], f"chx has thinky's service {s}")
check(not [s for s in hm_chx["services"] if s.startswith(personal_prefixes)],
      f"chx has cloud-sync services {[s for s in hm_chx['services'] if s.startswith(personal_prefixes)]}")
check(any(s.startswith(personal_prefixes) for s in hm_thinky["services"]), "thinky lost cloud sync")
check("filelu-update" not in hm_chx["paths"], "chx has the FileLu path unit")
for e in ["trident", "kraken", "filelusync", "gdrive-settings", "protondrive-settings"]:
    check(e in hm_thinky["desktopEntries"], f"thinky lost the launcher {e}")
    check(e not in hm_chx["desktopEntries"], f"chx has thinky's launcher {e}")
for app, action, command, old in [
    ("filelusync", "Update", "/filelu-update --download", "filelu-update"),
    ("gdrive-settings", "StartTray", "start gdrive-tray.service", "gdrive-tray"),
    ("protondrive-settings", "StartTray", "start protondrive-tray.service", "protondrive-tray"),
]:
    check(hm_thinky["desktopEntries"].get(app, {}).get(action, "").endswith(command),
          f"{app} lost its {action} action")
    for user in [hm_thinky, hm_chx]:
        check(old not in user["desktopEntries"], f"{user['username']} has the old {old} launcher")
for f in [".emacs.d/init.el", ".emacs.d/early-init.el", ".local/bin/emacs-bootstrap", ".local/bin/mega-runner"]:
    check(f in hm_thinky["files"], f"thinky lost {f}")
    check(f not in hm_chx["files"], f"chx has thinky's {f}")
check(hm_chx["gitUser"] == {}, f"chx has a git identity {hm_chx['gitUser']}")
check(hm_thinky["gitUser"].get("name") == "dragonleopardpig", "thinky lost the git identity")

# Own dev caches on M90aPro.  Every host has a second login user now (guest,
# modules/guest.nix), so every host points the caches at the user's own dir.
check("d /var/cache/dev/chx 0700 chx users -" in facts["tmpfiles"], "no /var/cache/dev/chx")
check("d /var/cache/dev/thinky 0700 thinky users -" in facts["tmpfiles"], "no /var/cache/dev/thinky")
cargo = facts["cargoHome"]
for host, value in cargo.items():
    check(value == "/var/cache/dev/$USER/cargo-home", f"{host} CARGO_HOME {value}")
check('CARGO_HOME   DEFAULT="/var/cache/dev/@{PAM_USER}/cargo-home"' in facts["pamEnvironment"],
      "PAM does not expand the cache dir per user")

# No gvfs during activation: it left a dead ~/.gvfs FUSE mount (backup error).
check(facts["chxActivationEnv"].get("GIO_USE_VFS") == "local", "chx activation may start gvfs")

# /home/shared for thinky and chx (USER 2026-12-11): fixed gid (the Seagate's ACL
# stores it), setgid folders with a group read/write default ACL, chx's guide paths.
group = facts["sharedGroup"]
check(group is not None and group["gid"] == 1500, f"shared group {group}")
check(group is not None and sorted(group["members"]) == ["chx", "thinky"], "shared group members")
check(facts["hostsWithSharedGroup"] == ["M90aPro"], f"shared group on {facts['hostsWithSharedGroup']}")
for d in ["/home/shared", "/home/shared/plum", "/home/shared/plum-work"]:
    check(f"d {d} 2770 thinky shared -" in facts["tmpfiles"], f"no setgid folder {d}")
    check(f"a+ {d} - - - - default:user::rwx,default:group::rwx,default:mask::rwx,default:other::---"
          in facts["tmpfiles"], f"no group default ACL on {d}")
check("Sync" in hm_chx["files"], "chx lacks the guide path ~/Sync")
# One Plum folder (USER 2026-12-18): both users' ~/Sync is the shared folder, which Syncthing syncs.
check("Sync" in hm_thinky["files"], "thinky's ~/Sync is not linked to the shared folder")
sync = facts["syncFolder"]
check(sync["M90aPro"]["path"] == "/home/shared/plum", f"M90aPro syncs {sync['M90aPro']['path']}, not the shared folder")
check(sync["M90aPro"]["ignorePerms"] is True, "M90aPro applies CRUCIAL-SSD's 0644 modes (chx could not write)")
check(sync["M90aPro"]["versioning"] == "trashcan", "M90aPro keeps no trashcan for far-off deletes")
for h, f in sync.items():
    if h != "M90aPro":
        check(f["path"] == "/home/thinky/Sync", f"{h} syncs {f['path']}")
# The scripts moved into the shared ~/Sync copy (plum/plum-blossom-act2): no old link or folder.
check("Projects/plum-blossom-act2" not in hm_chx["files"], "chx still links ~/Projects/plum-blossom-act2")
check(not any("plum-blossom-act2" in r for r in facts["tmpfiles"]), "tmpfiles still create /home/shared/plum-blossom-act2")
# plum-refresh (the one-way copy) is gone: there is one folder now.
check(facts["plumRefreshOnHosts"] == [], f"plum-refresh still on {facts['plumRefreshOnHosts']}")

# CRUCIAL-SSD: the same account, but thinky's ~/Sync there is private: no shared folder, no link.
crucial = facts["crucialChx"]
check(crucial["account"] == chx, f"CRUCIAL-SSD chx differs from M90aPro's: {crucial['account']}")
check("Sync" not in crucial["files"], "CRUCIAL-SSD chx has a ~/Sync link")
check("umbriel/config.toml" in crucial["configFiles"], "CRUCIAL-SSD chx lacks the desktop")
check(crucial["activationEnv"].get("GIO_USE_VFS") == "local", "CRUCIAL-SSD chx activation may start gvfs")
check("d /var/cache/dev/chx 0700 chx users -" in crucial["tmpfiles"], "CRUCIAL-SSD: no /var/cache/dev/chx")

# uv for every user on every host (the guide's uvx).
check(all(facts["uvOnHosts"].values()), f"uv missing on {[h for h, v in facts['uvOnHosts'].items() if not v]}")

if errors:
    print("user-chx: FAILED\n  " + "\n  ".join(errors))
    sys.exit(1)
print("user-chx: all checks passed")
