"""Assertions for tests/user-guest.nix.  usage: test-user-guest.py FACTS.json M90-BACKUP.nix"""
import json
import sys
import tomllib

facts = json.load(open(sys.argv[1]))
m90_backup = open(sys.argv[2]).read()
errors = []


def check(ok, message):
    if not ok:
        errors.append(message)


HOSTS = ["CRUCIAL-SSD", "M90aPro", "PortableSSD", "X299-SSD"]
check(sorted(facts["hosts"]) == HOSTS, f"hosts {sorted(facts['hosts'])}")

for host, f in sorted(facts["hosts"].items()):
    def hcheck(ok, message):
        check(ok, f"{host}: {message}")

    # A passwordless login user (USER 2026-12-20), on every host.
    g = f["guest"]
    hcheck(g is not None, "no guest account")
    if g is None:
        continue
    hcheck(g["isNormalUser"], "guest is not a normal (login) user")
    hcheck(g["uid"] == 1900, f"guest uid {g['uid']}")
    hcheck(g["home"] == "/home/guest", f"guest home {g['home']}")
    hcheck(g["description"] == "Guest", f"guest name {g['description']}")
    # Empty, not locked ("!") and not from /persist: Enter at the login screen.
    hcheck(g["hashedPassword"] == "", f"guest password hash {g['hashedPassword']!r}")
    hcheck(g["hashedPasswordFile"] is None, "guest password comes from a file")
    hcheck(f["pamLoginNullok"], "PAM login refuses empty passwords (guest cannot log in)")

    # Not an administrator, in no group but its own primary one.
    hcheck(g["extraGroups"] == [], f"guest extra groups {g['extraGroups']}")
    hcheck(f["groupsWithGuest"] == [], f"guest is a member of {f['groupsWithGuest']}")
    hcheck("guest" not in f["sudoUsers"], "guest has a sudo rule")
    hcheck(g["group"] not in f["sudoGroups"], "guest's group has a sudo rule")
    hcheck(not any(a in ("unix-user:guest", f"unix-group:{g['group']}") for a in f["polkitAdmins"]),
           "guest is a polkit admin")
    ssh = f["sshd"]
    if host == "CRUCIAL-SSD":
        hcheck(ssh.get("AllowUsers") == ["chx"], "OpenSSH must allow only chx")
        hcheck(ssh.get("AuthenticationMethods") == "publickey" and ssh.get("PermitRootLogin") == "no",
               "OpenSSH must require keys and deny root")
        for option in ("PasswordAuthentication", "KbdInteractiveAuthentication", "PermitEmptyPasswords"):
            hcheck(ssh.get(option) is False, f"OpenSSH must disable {option}")
        hcheck(ssh.get("startWhenNeeded") and ssh.get("socket") == "tailscale0"
               and ssh.get("wantedBy") == ["sys-subsystem-net-devices-tailscale0.device"],
               "OpenSSH must listen only when tailscale0 exists and only on that interface")
        hcheck(ssh.get("ports") == [2222] and ssh.get("tailscaleSSH"),
               "keep Tailscale SSH on 22 and OpenSSH on 2222")
        hcheck(ssh.get("openFirewall") is False and 2222 not in ssh["globalPorts"]
               and 2222 in ssh["tailnetPorts"], "only open TCP 2222 on tailscale0")
        for key in ssh.get("hostKeys", []):
            hcheck(key in ssh["persisted"] and key + ".pub" in ssh["persisted"],
                   f"SSH host key would change on reboot: {key}")
    else:
        hcheck(not ssh, "unexpected OpenSSH server")

    # Logout ends every guest process (and only the guest's).
    login = f["logind"]
    hcheck(login.get("KillUserProcesses") is True, f"KillUserProcesses {login.get('KillUserProcesses')}")
    hcheck(login.get("KillOnlyUsers") == "guest", f"KillOnlyUsers {login.get('KillOnlyUsers')}")

    # Its own build caches (thinky's are 0700).
    hcheck("d /var/cache/dev/guest 0700 guest users -" in f["tmpfiles"], "no /var/cache/dev/guest")

    units = f["units"]
    # The wipe: at each guest login (start) and after logout (stop), tied to user@1900.
    reset = units.get("guest-home-reset")
    hcheck(reset is not None, "no guest-home-reset unit")
    if reset:
        sc = reset["serviceConfig"]
        hcheck(sc.get("Type") == "oneshot" and sc.get("RemainAfterExit") is True,
               "guest-home-reset is not a oneshot that stays up (no stop = no wipe after logout)")
        hcheck("ExecStart" in sc and "ExecStop" in sc, "guest-home-reset lacks the start or stop wipe")
        hcheck(reset["partOf"] == ["user@1900.service"], f"guest-home-reset partOf {reset['partOf']}")
        hcheck("home-manager-guest.service" in reset["before"], "wipe not ordered before Home Manager")
        hcheck(reset["wantedBy"] == [], f"guest-home-reset wanted by {reset['wantedBy']}")
        hcheck(not reset["restartIfChanged"], "a switch would re-run the wipe under a live guest session")

    # Home Manager fills the fresh home at login, not at boot, not on a switch.
    hm_unit = units.get("home-manager-guest")
    hcheck(hm_unit is not None, "no home-manager-guest unit")
    if hm_unit:
        hcheck(hm_unit["wantedBy"] == [], f"home-manager-guest runs at boot ({hm_unit['wantedBy']})")
        hcheck("guest-home-reset.service" in hm_unit["requires"]
               and "guest-home-reset.service" in hm_unit["after"], "Home Manager not after the wipe")
        hcheck(hm_unit["partOf"] == ["user@1900.service"], f"home-manager-guest partOf {hm_unit['partOf']}")
        hcheck(not hm_unit["restartIfChanged"], "a switch would re-activate under a live guest session")
        hcheck(hm_unit["environment"].get("GIO_USE_VFS") == "local", "guest activation may start gvfs")

    # The guest's user manager waits for both; Wants, so a switch never restarts it.
    um = units.get("user@1900")
    hcheck(um is not None, "no user@1900 drop-in")
    if um:
        hcheck(um["overrideStrategy"] == "asDropin", "user@1900 is a full unit, not a drop-in")
        hcheck("home-manager-guest.service" in um["wants"] and "home-manager-guest.service" in um["after"],
               "user@1900 does not wait for the guest's home")
        hcheck("home-manager-guest.service" not in um["requires"],
               "user@1900 Requires Home Manager: a restart of it would kill the guest session")

    # The same desktop as thinky, its lock screen open with an empty password.
    hm = f["hm"]
    hcheck(hm is not None, "no Home Manager config for guest")
    if hm:
        hcheck(hm["home"] == "/home/guest" and hm["username"] == "guest", "guest home-manager identity")
        hcheck(hm["allowEmptyPassword"], "guest's lock screen needs a password it does not have")
        for c in ["umbriel/config.toml", "noctalia-suite/noctalia/config.toml",
                  "systemd/user/umbriel.service.d/zz-noctalia-user-config.conf"]:
            hcheck(c in hm["configFiles"], f"guest lacks the desktop file {c}")
        guest_cfg = tomllib.load(open(hm["shellConfig"], "rb"))
        thinky_cfg = tomllib.load(open(f["thinkyShellConfig"], "rb"))
        hcheck(guest_cfg.get("lockscreen", {}).get("allow_empty_password") is True,
               "guest's shell config does not allow an empty lock-screen password")
        hcheck(thinky_cfg.get("lockscreen", {}).get("allow_empty_password") is not True,
               "thinky's lock screen opens with an empty password")
        # The login waits for the guest's activation: no 10 s Rime compile there.
        hcheck(not hm["rimeBuildAtLogin"], "guest's activation compiles Rime (slows every guest login)")
        hcheck(f["thinkyRimeBuild"], "thinky's activation no longer compiles Rime")
        # Switch User sits just above Logout in both session menus.
        for who, cfg in (("guest", guest_cfg), ("thinky", thinky_cfg)):
            actions = cfg.get("shell", {}).get("session", {}).get("actions", [])
            names = [a.get("label") or a.get("action") for a in actions]
            hcheck("Switch User" in names and "logout" in names
                   and names.index("Switch User") + 1 == names.index("logout"),
                   f"{who}'s session menu {names}: Switch User not just above Logout")
            sw = [a for a in actions if a.get("label") == "Switch User"]
            hcheck(bool(sw) and sw[0].get("action") == "command"
                   and sw[0].get("command", "").endswith("/bin/noctalia-switch-user switch"),
                   f"{who}'s Switch User runs {sw[0].get('command') if sw else None}")
        # None of thinky's accounts or work setup.
        for s in ["filelu-update", "filelu-mount", "mega-cmd"]:
            hcheck(s not in hm["services"], f"guest has thinky's service {s}")
        for e in ["trident", "kraken", "filelu-update", "filelusync", "gdrive-settings", "protondrive-settings"]:
            hcheck(e not in hm["desktopEntries"], f"guest has thinky's launcher {e}")
        for p in [".emacs.d/init.el", ".local/bin/mega-runner"]:
            hcheck(p not in hm["files"], f"guest has thinky's {p}")
        hcheck(hm["gitUser"] == {}, f"guest has a git identity {hm['gitUser']}")

    # Switch User: login screens on VT2 and VT3 beside greetd's VT1.
    hcheck(f["greetdVt"] == 1, f"greetd on VT{f['greetdVt']}")
    for vt in (2, 3):
        u = units.get(f"greetd-vt{vt}")
        hcheck(u is not None, f"no login screen on VT{vt}")
        if u:
            sc = u["serviceConfig"]
            hcheck("graphical.target" in u["wantedBy"], f"greetd-vt{vt} not started at boot")
            hcheck(f"getty@tty{vt}.service" in u["conflicts"], f"greetd-vt{vt} does not replace getty on tty{vt}")
            hcheck(sc.get("Restart") == "always", f"greetd-vt{vt} does not come back after a session ends")
            hcheck(not u["restartIfChanged"], f"a switch would restart greetd-vt{vt} and end its session")
            exec_start = sc.get("ExecStart", "").split()
            hcheck("--config" in exec_start, f"greetd-vt{vt} runs without its VT config")
            if "--config" in exec_start:
                vt_cfg = tomllib.load(open(exec_start[exec_start.index("--config") + 1], "rb"))
                term = vt_cfg.get("terminal", {})
                hcheck(term.get("vt") == vt, f"greetd-vt{vt} config runs on VT{term.get('vt')}")
                # switch=false: it waits for its VT instead of taking the screen at boot.
                hcheck(term.get("switch") is False, f"greetd-vt{vt} would switch the screen to VT{vt}")
                hcheck(vt_cfg.get("general", {}).get("runfile") == f"/run/greetd-vt{vt}.run",
                       f"greetd-vt{vt} shares a runfile")
                hcheck("default_session" in vt_cfg, f"greetd-vt{vt} has no login screen")
        a = units.get(f"autovt@tty{vt}")
        hcheck(a is not None and a["enable"] is False, f"autovt@tty{vt} would start a text login on VT{vt}")

# M90aPro's restic backup skips the wiped guest home.
check('"/home/guest"' in m90_backup, "M90aPro backs up /home/guest")

if errors:
    print("user-guest: FAILED\n  " + "\n  ".join(errors))
    sys.exit(1)
print("user-guest: all checks passed")
