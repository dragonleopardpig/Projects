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
# The Seagate's Linux-Data (/mnt/backup, ext4) is set by hand on the disk, not
# here (USER 2026-12-10/11): chx may open it and write to it, thinky's files
# stay invisible.  Top folder 1771 (sticky: nobody deletes or renames another's
# items) with ACL group:shared:rwx (gid 1500 below) and a default ACL
# u::rwx,g::---,o::--- (every new item private to its owner).  All of thinky's
# items moved into archive/ (thinky, 700) on 2026-12-11; list in
# ~/.local/state/linux-data-archive-2026-12-11.txt.  Left at the top: restic/
# (this host's backup repository, root 700), lost+found, .Trash-1000 and chx/.
# Syncthing's CRUCIALDATA folder now syncs /mnt/backup/archive/CRUCIALDATA.
# Modes before: ~/.local/state/linux-data-modes-2026-12-10.txt.
# WIN-BACKUP (vfat) left mountable by chx: the user's choice.
{ config, lib, pkgs, inputs, ... }:
let
  imp = config.custom.impermanence;
  shared = "/home/shared";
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

  # thinky and chx: /home/shared, and writing to the Seagate's Linux-Data.  A
  # fixed gid, because the Seagate's ACL stores the number and travels with
  # the disk.  (A new group reaches a session at its next login.)
  users.groups.shared = {
    gid = 1500;
    members = [ "thinky" "chx" ];
  };

  # Folders both users work in (USER 2026-12-11).  setgid keeps the group on
  # everything created inside, and the default ACL gives the group read/write
  # whatever the umask (files copied in with mode 644 come in group read-only:
  # chmod g+w them).
  #   plum       the Plum Blossom files (cuts, guide, plum-blossom-act2/
  #              scripts): ~/Sync for BOTH users and Syncthing's "Shared Files"
  #              here, so it is the same folder as CRUCIAL-SSD's ~/Sync (below)
  #   plum-work  models and intermediate frames (CRUCIAL-SSD keeps them in
  #              ~/.local/state/plum-work), shared so either user can go on
  #              with the other's cut.  Installed 2026-12-12: models/ (LaMa,
  #              Real-ESRGAN x4plus, CodeFormer), dl_rife/ (RIFE v4.6),
  #              LivePortrait/ (face detector + .venv with CUDA torch) on a
  #              uv Python in python/ -- a venv on thinky's own uv Python
  #              would not start for chx (it links into thinky's home).
  #              check_enhance.py runs one frame through all of it.
  systemd.tmpfiles.rules = lib.concatMap (dir: [
    "d ${dir} 2770 thinky shared -"
    "a+ ${dir} - - - - default:user::rwx,default:group::rwx,default:mask::rwx,default:other::---"
  ]) [ shared "${shared}/plum" "${shared}/plum-work" ];

  # One Plum folder (USER 2026-12-18: what changed in ~/Sync never reached the
  # shared folder, and back).  Until then thinky's ~/Sync was a second copy and
  # `plum-refresh` copied it in one way, by hand.  Now Syncthing syncs the
  # shared folder itself with CRUCIAL-SSD's ~/Sync, and thinky's ~/Sync links
  # to it, as chx's does: one set of files for thinky, chx and CRUCIAL-SSD.
  #   ignorePerms  CRUCIAL-SSD sends mode 0644; files Syncthing writes here
  #                take the folder's default ACL instead (group read/write).
  #   trashcan     what CRUCIAL-SSD deletes or replaces stays 30 days in
  #                .stversions, so chx's work is never lost to a far-off delete.
  # .stignore in the folder (local, not synced) keeps plum-blossom-act2/ here:
  # CRUCIAL-SSD's ~/Sync has not held it since 2026-12-12.
  services.syncthing.settings.folders.shared-files = {
    path = lib.mkForce "${shared}/plum";
    ignorePerms = true;
    versioning = {
      type = "trashcan";
      params.cleanoutDays = "30";
    };
  };
  home-manager.users.thinky = hm: {
    home.file."Sync".source = hm.config.lib.file.mkOutOfStoreSymlink "${shared}/plum";
  };

  # Its own build/package caches under /var/cache/dev/chx (thinky's are 0700).
  custom.impermanence.extraDevScratchUsers = [ "chx" ];

  # Activation runs with no session bus (at boot, or a switch from thinky's
  # session): Home Manager's dconf step then starts a throwaway D-Bus, which
  # pulls in gvfs; gvfsd-fuse mounted ~/.gvfs and died, leaving a dead FUSE
  # mount that root's restic backup of /home cannot read (2026-12-10).
  systemd.services.home-manager-chx.environment.GIO_USE_VFS = "local";

  home-manager.users.chx = hm: {
    imports = [
      ../../home.nix
      inputs.noctalia-suite.homeManagerModules.suite
    ];
    # The Plum Blossom guide (~/Sync/Plum_Blossom_hybrid_pipeline.md) names
    # ~/Sync and ~/Sync/plum-blossom-act2: the shared folder, as for thinky.
    home.file."Sync".source = hm.config.lib.file.mkOutOfStoreSymlink "${shared}/plum";
  };
}
