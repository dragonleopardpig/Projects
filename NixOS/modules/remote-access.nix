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
# address only and checks the tailnet login. It needs no sshd, open LAN port
# or authorized_keys. CRUCIAL-SSD separately runs key-based OpenSSH on
# tailscale0 port 2222 for chx. Who may log in on port 22 is set by the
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
# viaVpnInterface (e.g. "proton0"): while that VPN is up, Tailscale's own
# traffic goes through it, so the local network sees only the VPN; with the
# VPN down it connects directly (scripts/tailscale-via-vpn.sh).
#
# On impermanent hosts /var/lib/tailscale is persisted (modules/impermanence.nix),
# or the machine would rejoin as a new device after every boot.
{ config, lib, pkgs, ... }:
let
  cfg = config.custom.remoteAccess;

  viaVpn = pkgs.writeShellApplication {
    name = "tailscale-via-vpn";
    runtimeInputs = [ pkgs.iproute2 pkgs.gawk config.services.tailscale.package ];
    text = builtins.readFile ../scripts/tailscale-via-vpn.sh;
  };
  viaVpnCommand = "${viaVpn}/bin/tailscale-via-vpn ${lib.escapeShellArg (toString cfg.viaVpnInterface)}";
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

    viaVpnInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "proton0";
      description = "NetworkManager VPN interface that carries Tailscale's own traffic while it is up.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [ {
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
  }

  (lib.mkIf (cfg.viaVpnInterface != null) {
    # Covers a VPN that is already up at boot or rebuild; stopping the unit
    # (option turned off) removes the rules.
    systemd.services.tailscale-via-vpn = {
      description = "Route Tailscale's traffic through ${cfg.viaVpnInterface}";
      wantedBy = [ "multi-user.target" ];
      after = [ "NetworkManager.service" "tailscaled.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = viaVpnCommand;
        ExecReload = viaVpnCommand;
        ExecStop = "${viaVpnCommand} remove";
      };
    };

    # Follow the VPN going up and down.  Through systemd, so runs never overlap.
    networking.networkmanager.dispatcherScripts = [ {
      type = "basic";
      source = pkgs.writeShellScript "tailscale-via-vpn-dispatch" ''
        [ "$1" = ${lib.escapeShellArg cfg.viaVpnInterface} ] || exit 0
        case "$2" in
          up | down) ${config.systemd.package}/bin/systemctl reload-or-restart --no-block tailscale-via-vpn.service ;;
        esac
      '';
    } ];
  })
  ]);
}
