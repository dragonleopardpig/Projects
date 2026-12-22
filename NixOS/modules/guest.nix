# guest: a passwordless visitor account on every host (USER 2026-12-20).
#
# Pick "Guest" on the login screen (or Switch User from a desktop) and press
# Enter with an empty password.  The guest gets the shared desktop (home.nix +
# Noctalia, none of thinky's accounts), no admin rights and no extra groups.
# Its lock screen also opens with an empty password.
#
# Nothing a guest does is kept:
#   - at each guest login, /home/guest is wiped and Home Manager fills it again
#     before the desktop starts (user@1900 waits for both);
#   - when the guest logs out, logind kills all its processes (KillOnlyUsers),
#     the user manager stops, and the home, the guest's files in /tmp, /var/tmp
#     and /dev/shm, and its build caches in /var/cache/dev/guest are wiped.
#
# Empty passwords work only where PAM allows them: the "login" service, which
# greetd and the Noctalia lock screen use.  OpenSSH on CRUCIAL-SSD permits
# only chx with a public key. Tailscale SSH has its own tailnet policy.
{ config, lib, pkgs, inputs, ... }:
let
  user = "guest";
  uid = 1900;
  home = config.users.users.${user}.home;
  group = config.users.users.${user}.group;
  imp = config.custom.impermanence;
  scratch = "${imp.devScratchDir}/${user}";

  # The wipe script, tested at build time (no root needed: stubs, temp root).
  resetChecked = pkgs.runCommand "guest-reset-checked" {
    nativeBuildInputs = with pkgs; [ bash coreutils findutils gawk ];
  } ''
    bash ${../tests/test-guest-reset.sh} ${./guest-reset.sh}
    touch $out
  '';

  reset = action: args: pkgs.writeShellApplication {
    name = "guest-home-reset-${action}";
    runtimeInputs = with pkgs; [ bash coreutils util-linux gawk findutils systemd ];
    text = ''
      test -e ${resetChecked}
      exec bash ${./guest-reset.sh} ${action} ${lib.escapeShellArgs args}
    '';
  };
  resetStart = reset "start" [ home user group ];
  resetStop = reset "stop"
    ([ home user group ] ++ lib.optional imp.cleanDevArtifacts scratch);
in
{
  # The wipe removes this folder: never anything but the guest's own.
  assertions = [ {
    assertion = home == "/home/${user}";
    message = "guest home is ${home}; modules/guest.nix wipes only /home/${user}";
  } ];

  users.users.${user} = {
    isNormalUser = true;
    inherit uid;
    description = "Guest";
    # Empty, not locked: the login screen and lock screen take an empty password.
    hashedPassword = "";
  };

  # Own build/package caches under /var/cache/dev/guest (thinky's are 0700).
  custom.impermanence.extraDevScratchUsers = [ user ];

  # Keeps the wipe test's result, so a rebuild cannot skip it.
  system.extraDependencies = [ resetChecked ];

  home-manager.users.${user} = {
    imports = [
      ../home.nix
      inputs.noctalia-suite.homeManagerModules.suite
    ];
    noctaliaSuite.lockscreen.allowEmptyPassword = true;
    # The login waits for activation; the 10 s Rime compile moves to fcitx5.
    custom.rime.buildAtActivation = false;
  };

  systemd.services = {
    # Wipes the home at each guest login (start) and after logout (stop).
    guest-home-reset = {
      description = "Wipe the guest's home and files";
      partOf = [ "user@${toString uid}.service" ];
      before = [ "home-manager-${user}.service" ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe resetStart;
        ExecStop = lib.getExe resetStop;
      };
    };

    # Not at boot: at each guest login, into the freshly wiped home.  Not
    # restarted by a switch either; a new config reaches the next guest login.
    "home-manager-${user}" = {
      wantedBy = lib.mkForce [ ];
      requires = [ "guest-home-reset.service" ];
      after = [ "guest-home-reset.service" ];
      partOf = [ "user@${toString uid}.service" ];
      restartIfChanged = false;
      # See hosts/M90aPro/user-chx.nix: no gvfs (dead ~/.gvfs FUSE mount).
      environment.GIO_USE_VFS = "local";
    };

    # The guest's user manager (and so its desktop) waits for a fresh home.
    # Wants, not Requires: a switch that touches the units above must not
    # restart a running guest session.
    "user@${toString uid}" = {
      overrideStrategy = "asDropin";
      wants = [ "home-manager-${user}.service" ];
      after = [ "home-manager-${user}.service" ];
    };
  };

  # Logout ends every guest process, so the user manager stops and the wipe runs.
  services.logind.settings.Login = {
    KillUserProcesses = true;
    KillOnlyUsers = user;
  };
}
