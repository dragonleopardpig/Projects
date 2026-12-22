# chx on M90aPro: the account is modules/user-chx.nix; here is what only this
# host has, the folders thinky and chx share and the Seagate.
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
{ lib, ... }:
let
  shared = "/home/shared";
in
{
  imports = [ ../../modules/user-chx.nix ];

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

  # The Plum Blossom guide (~/Sync/Plum_Blossom_hybrid_pipeline.md) names
  # ~/Sync and ~/Sync/plum-blossom-act2: the shared folder, as for thinky.
  home-manager.users.chx = hm: {
    home.file."Sync".source = hm.config.lib.file.mkOutOfStoreSymlink "${shared}/plum";
  };
}
