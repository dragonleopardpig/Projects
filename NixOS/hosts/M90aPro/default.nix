# M90aPro Laptop - Host-specific configuration
{ lib, pkgs, ... }:
let
  sioyekKeyboardApply = pkgs.callPackage ../../packages/sioyek-keyboard-lights.nix {};
in
{
  imports = [
    ./hardware-configuration.nix
    ./layouts.nix
    ./backup.nix
    ./nvidia-prime.nix
    ./user-chx.nix
    ./boot-menu.nix
  ];

  # Noctalia Suite desktop (Shell, Umbriel, Greeter + Strata), as on CRUCIAL-SSD.
  desktop.noctaliaSuite.greeter.enable = true;

  networking.hostName = "M90aPro";

  # Joins the tailnet to SSH into CRUCIAL-SSD from home: modules/remote-access.nix.
  custom.remoteAccess.enable = true;

  # Quiet splash boot.  This lives per-host rather than in configuration.nix so
  # that portable images can stay verbose (see hosts/universal-boot.nix).
  boot.kernelParams = [ "quiet" "splash" "rd.systemd.show_status=auto" ];

  # Swap (the /swapfile on ext4, a partition on btrfs) is in layouts.nix.

  # The pool has no second copy of its data (pool.nix): warn on the desktop as
  # soon as an SSD's SMART health turns bad, while its files can still be read.
  services.smartd = {
    enable = true;
    notifications.systembus-notify.enable = true;
  };

  # Apply Sioyek per-key palette to Logitech PRO X TKL (046d:c352) on boot,
  # USB plug-in, and suspend/hibernate resume. Its PER_KEY_LIGHTING_V2 colors
  # live only in volatile RAM under software LED control, so power cycles or
  # disconnects drop back to the onboard profile unless re-applied.
  services.udev.extraRules = ''
    # Apply Sioyek per-key palette when Logitech PRO X TKL HID++ interface appears
    ACTION=="add", SUBSYSTEM=="hidraw", ENV{ID_VENDOR_ID}=="046d", ENV{ID_MODEL_ID}=="c352", ENV{ID_USB_INTERFACE_NUM}=="02", TAG+="systemd", ENV{SYSTEMD_WANTS}+="pro-x-tkl-sioyek.service"
  '';

  systemd.services.pro-x-tkl-sioyek = {
    description = "Apply Sioyek per-key lighting palette to Logitech PRO X TKL";
    wantedBy = [
      "multi-user.target"
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    after = [
      "systemd-udev-trigger.service"
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      PrivateTmp = true;
      Environment = [ "XDG_CONFIG_HOME=/tmp" ];
      # Give USB/firmware LED controller a moment to settle after boot, hotplug, or wake.
      ExecStartPre = "${pkgs.coreutils}/bin/sleep 1";
      ExecStart = "${sioyekKeyboardApply.solaarSioyek}/bin/pro-x-tkl-sioyek";
      # Exit 2 means the keyboard is currently disconnected.
      SuccessExitStatus = [ 0 2 ];
    };
  };
}
