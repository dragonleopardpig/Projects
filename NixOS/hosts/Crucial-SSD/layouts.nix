# Root filesystem layout for CRUCIAL-SSD.
#
# btrfs since 2026-11-20 (MIGRATE.md): btrfs subvolumes inside the LUKS
# container, / wiped on every boot (modules/impermanence.nix), dev artifacts
# cleaned, dependency environments (.devenv/.venv/node_modules) kept.  The ext4
# layout before it was dropped on 2026-11-30: its image is gone, so there is
# nothing to roll back to.
#
# If this ever disagrees with the running disk, the impermanence pre-switch
# check refuses the switch.
#
# No disko here on purpose: this disk also holds CRUCIALDATA (sda3) and the
# WinApps partition (sda4); a disko spec run by mistake would erase them.
{ ... }:
let
  luksRoot = "/dev/mapper/cryptroot";
  btrfsOpts = [ "compress=zstd" "noatime" ];
  subvol = name: extra: {
    device = luksRoot;
    fsType = "btrfs";
    options = [ "subvol=${name}" ] ++ extra;
  };
in
{
  fileSystems."/" = subvol "@root" btrfsOpts;
  fileSystems."/nix" = subvol "@nix" btrfsOpts;
  fileSystems."/persist" = subvol "@persist" btrfsOpts;
  fileSystems."/home" = subvol "@home" btrfsOpts;
  # No compression: the swap module makes the file with
  # `btrfs filesystem mkswapfile` (NOCOW), which swap on btrfs requires.
  fileSystems."/swap" = subvol "@swap" [ "noatime" ];
  swapDevices = [ { device = "/swap/swapfile"; size = 16384; } ];

  custom.impermanence = {
    enable = true;
    # Kraken/trident gates need their devenv right after a reboot, and
    # trident's venv alone is 5.7G of wheels; these don't grow anyway.
    cleanDevEnvironments = false;
  };
}
