# chx: a second login user on this host only (USER 2026-12-10), not an admin.
# Same desktop as thinky: the shared home.nix and the Noctalia suite, without
# thinky's accounts and work setup (home-personal.nix).  thinky's GUI tweaks and
# wallpapers are copied once by scripts/seed-desktop-user.sh.
#
# The root is wiped on every boot and users are immutable, so the password is
# the hash in /persist/passwords/chx, as for thinky.  Until that file exists
# the account is locked.  To set or change the password:
#   mkpasswd -m yescrypt | sudo tee /persist/passwords/chx >/dev/null
#   sudo chmod 600 /persist/passwords/chx
#   sudo /run/current-system/bin/switch-to-configuration switch
#
# The Seagate's Linux-Data (/mnt/backup, ext4) stays thinky's (USER 2026-12-10,
# set by hand on the disk, not here): top folder 711 with a default ACL
# u::rwx,g::---,o::--- (new items private), every existing item go-rwx (chx is
# in "users"), and /mnt/backup/chx (chx, 700) for chx.  Modes before:
# ~/.local/state/linux-data-modes-2026-12-10.txt.  WIN-BACKUP (vfat) left
# mountable by chx: the user's choice.
{ config, lib, inputs, ... }:
let
  imp = config.custom.impermanence;
in
{
  users.users.chx = {
    isNormalUser = true;
    uid = 1001;
    description = "chx";
    # No "wheel" and no sudo rule: not an administrator.  The rest as thinky:
    # network settings, backlight, DDC monitor brightness, printer, scanner.
    extraGroups = [ "networkmanager" "video" "i2c" "lp" "scanner" ];
    # Rootless podman/distrobox, above thinky's 100000-165535.
    subUidRanges = [ { startUid = 165536; count = 65536; } ];
    subGidRanges = [ { startGid = 165536; count = 65536; } ];
    hashedPasswordFile = lib.mkIf imp.enable "${imp.persistDir}/passwords/chx";
  };

  # Its own build/package caches under /var/cache/dev/chx (thinky's are 0700).
  custom.impermanence.extraDevScratchUsers = [ "chx" ];

  # Activation runs with no session bus (at boot, or a switch from thinky's
  # session): Home Manager's dconf step then starts a throwaway D-Bus, which
  # pulls in gvfs; gvfsd-fuse mounted ~/.gvfs and died, leaving a dead FUSE
  # mount that root's restic backup of /home cannot read (2026-12-10).
  systemd.services.home-manager-chx.environment.GIO_USE_VFS = "local";

  home-manager.users.chx = {
    imports = [
      ../../home.nix
      inputs.noctalia-suite.homeManagerModules.suite
    ];
  };
}
