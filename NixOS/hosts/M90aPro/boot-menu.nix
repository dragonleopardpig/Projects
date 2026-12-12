# M90aPro boot menu (USER 2026-12-12): Windows is the first entry and GRUB has
# no countdown -- it waits until an entry is picked.
#
# os-prober is off on this host: it only ever found this Windows, and it puts
# its entries after NixOS's.  The entry below finds Windows' own EFI partition
# by its UUID (as os-prober did), or, if Windows is reinstalled and the UUID
# changes, by the Windows boot manager file on any partition -- GRUB then shows
# "no such device: BE32-A3AA" and waits for one key before booting it; put the
# new UUID here (`sudo blkid /dev/nvme0n1p1`).  Both paths were booted in QEMU
# against a stand-in partition (2026-12-12).
#
# A plain reboot therefore stops at the menu.  For a remote reboot (nobody at
# the keyboard) use `sudo reboot-nixos`: it marks NixOS for the next boot only
# (grubenv next_entry, which grub.cfg boots after 1 s) and reboots; the boot
# after that waits at the menu again.
{ lib, pkgs, ... }:
let
  rebootNixos = pkgs.writeShellApplication {
    name = "reboot-nixos";
    runtimeInputs = [ pkgs.grub2 pkgs.systemd ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "reboot-nixos: run it with sudo" >&2
        exit 1
      fi
      grub-editenv /boot/grub/grubenv set next_entry=NixOS
      echo "Next boot: NixOS (once); rebooting."
      systemctl reboot
    '';
  };
in
{
  environment.systemPackages = [ rebootNixos ];

  # null = GRUB "set timeout=-1": show the menu until something is picked.
  boot.loader.timeout = null;

  boot.loader.grub = {
    useOSProber = lib.mkForce false;
    extraEntriesBeforeNixOS = true;
    extraEntries = ''
      menuentry "Windows" --class windows --class os --id windows {
        insmod part_gpt
        insmod fat
        if ! search --no-floppy --fs-uuid --set=root BE32-A3AA; then
          search --no-floppy --file --set=root /EFI/Microsoft/Boot/bootmgfw.efi
        fi
        chainloader /EFI/Microsoft/Boot/bootmgfw.efi
      }
    '';
  };
}
