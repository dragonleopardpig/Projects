# Remote access over Tailscale: a private WireGuard network between the
# user's own machines.  Both ends only dial out, so it works from behind the
# office router (CRUCIAL-SSD has a private 192.168.3.x address, no inbound
# path) and the home router, with no port forwarding.  When UDP is blocked,
# Tailscale relays over HTTPS (port 443) by itself.
#
# Imported by every host through flake.nix; inert until a host sets
#   custom.remoteAccess.enable = true;     # join the tailnet
#   custom.remoteAccess.sshServer = true;  # tailnet devices may `ssh` in
#
# sshServer turns on Tailscale SSH: tailscaled answers port 22 on the tailnet
# address only and checks the tailnet login, so there is no sshd, no open LAN
# port and no authorized_keys to keep in sync.  Who may log in is set by the
# tailnet policy (default: your own devices, browser re-check every 12 h).
#
# First time on each host, as thinky (the login URL opens on any device):
#   tailscale up --ssh     # where sshServer = true
#   tailscale up           # elsewhere
# A bare `tailscale up` resets RunSSH to false (seen 2026-12-20): pass --ssh,
# or run `tailscale set --ssh` / restart tailscaled-set.service afterwards.
# Then from another tailnet machine:  ssh thinky@crucial-ssd
# For an always-on host, turn off key expiry in the admin console, or it
# drops off the tailnet after 180 days.
#
# On impermanent hosts /var/lib/tailscale is persisted (modules/impermanence.nix),
# or the machine would rejoin as a new device after every boot.
{ config, lib, ... }:
let
  cfg = config.custom.remoteAccess;
in
{
  options.custom.remoteAccess = {
    enable = lib.mkEnableOption "Tailscale: join the user's tailnet";

    sshServer = lib.mkEnableOption "Tailscale SSH: tailnet devices may SSH into this host";

    operator = lib.mkOption {
      type = lib.types.str;
      default = "thinky";
      description = "User allowed to run `tailscale` commands without sudo.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.tailscale = {
      enable = true;
      # UDP 41641 open: direct paths between the machines instead of relays.
      openFirewall = true;
      # Applied by tailscaled-set.service on every start, so turning
      # sshServer off later really turns Tailscale SSH off.
      extraSetFlags = [
        "--operator=${cfg.operator}"
        "--ssh=${lib.boolToString cfg.sshServer}"
      ];
    };
  };
}
