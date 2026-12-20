{ suite, pkgs, luciole }:
let desktopPkgs = pkgs;
in { config, lib, pkgs, ... }:
let
  cfg = config.desktop.noctaliaSuite;
  # Switch User: greetd runs one session per instance, so VT1's greetd gets company on
  # the other VTs noctalia-switch-user moves between (suite.switchUserVts, e.g. "1,2,3").
  # switch = false: an instance waits until its VT is shown (Ctrl+Alt+Fn or Switch User)
  # and never pulls the screen away from a running desktop.
  extraGreeterVts = lib.remove 1 (map lib.toInt (lib.splitString "," suite.switchUserVts));
  greetdVtConfig = vt: (pkgs.formats.toml { }).generate "greetd-vt${toString vt}.toml"
    (lib.recursiveUpdate config.services.greetd.settings {
      terminal = { inherit vt; switch = false; };
      general.runfile = "/run/greetd-vt${toString vt}.run";
    });
  extraGreeterUnit = vt: let tty = "tty${toString vt}"; in {
    description = "Noctalia login screen on VT${toString vt} (Switch User)";
    wantedBy = [ "graphical.target" ];
    wants = [ "systemd-user-sessions.service" ];
    after = [ "systemd-user-sessions.service" "plymouth-quit-wait.service" "getty@${tty}.service" "autovt@${tty}.service" ];
    conflicts = [ "getty@${tty}.service" ];
    # Like greetd.service: a rebuild must not end the sessions it runs.
    restartIfChanged = false;
    # A greeter that exits ends greetd; come back for the next visit to this VT.
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      ExecStart = "${lib.getExe config.services.greetd.package} --config ${greetdVtConfig vt}";
      Restart = "always";
      RestartSec = "2s";
      IgnoreSIGPIPE = false;
      SendSIGHUP = true;
      TimeoutStopSec = "30s";
      KeyringMode = "shared";
      Type = "idle";
    };
  };
  hyprlandLoginSession = pkgs.runCommand "hyprland-login-session" {
    passthru.providedSessions = [ "hyprland-uwsm" ];
  } ''
    mkdir -p $out/share/wayland-sessions
    cat > $out/share/wayland-sessions/hyprland-uwsm.desktop <<EOF
    [Desktop Entry]
    Name=Hyprland
    Comment=Hyprland desktop managed by UWSM
    Exec=${lib.getExe config.programs.uwsm.package} start -F -- /run/current-system/sw/bin/start-hyprland
    Type=Application
    DesktopNames=Hyprland
    EOF
  '';
in {
  options.desktop.noctaliaSuite = {
    enable = lib.mkEnableOption "the Noctalia Suite desktop session";
    greeter.enable = lib.mkEnableOption "Noctalia Greeter in place of SDDM";
  };
  config = lib.mkIf cfg.enable (lib.mkMerge [ {
    environment.systemPackages = [ (lib.lowPrio suite.suiteTools) ];
    fonts.packages = [ desktopPkgs.inter desktopPkgs.nerd-fonts.jetbrains-mono ];
    environment.etc = {
      "noctalia-suite/session-enabled".text = "Noctalia Suite login integration enabled\n";
    };
    # Use one UWSM-managed Hyprland entry in every display manager.
    services.displayManager.sessionPackages = lib.mkForce [ suite.sessionEntry hyprlandLoginSession ];
    systemd.packages = [ suite.umbriel ];
    systemd.user.services.umbriel = {
      restartIfChanged = false;
      enableDefaultPath = false;
      serviceConfig.ExecStart = [
        ""
        "${lib.getExe suite.drmLauncher} ${lib.getExe suite.umbriel} -c ${suite.sessionCompositorConfig}"
      ];
    };
    # The pinned Noctalia authenticates through the existing PAM login stack.
    security.polkit.enable = true;
    networking.networkmanager.enable = lib.mkDefault true;
    hardware.bluetooth.enable = lib.mkDefault true;
    hardware.i2c.enable = lib.mkDefault true;
    services.upower.enable = lib.mkDefault true;
    services.power-profiles-daemon.enable = lib.mkDefault true;
    xdg.portal = {
      enable = true;
      extraPortals = [ desktopPkgs.xdg-desktop-portal-umbriel luciole pkgs.xdg-desktop-portal-gtk ];
      config.umbriel = {
        default = [ "umbriel" "gtk" ];
        "org.freedesktop.impl.portal.FileChooser" = [ "luciole" "gtk" ];
      };
    };
    # The main configuration pins these to Hyprland/wayland-1. Both desktop
    # sessions publish their actual display into the user manager at startup.
    systemd.user.services.xdg-desktop-portal.serviceConfig.Environment = lib.mkForce [
      "XDG_SESSION_TYPE=wayland"
    ];
    systemd.user.services.xdg-desktop-portal-gtk.serviceConfig.Environment = lib.mkForce [
      "GDK_BACKEND=wayland" "XDG_SESSION_TYPE=wayland"
    ];
  } {
    # Let the systemd module assemble these inside its immutable user-units
    # directory. They also apply when Home Manager supplies the base unit.
    # enableDefaultPath = false: without it the drop-in also sets PATH to NixOS's
    # five-package default, hiding the session PATH, so AGS died on swaync-client
    # and hypridle's lock/dpms commands could not be found.
    systemd.user.services = lib.genAttrs [ "ags" "swaync" "hypridle" "hyprpolkitagent" ] (_: {
      overrideStrategy = "asDropin";
      enableDefaultPath = false;
      unitConfig.ConditionEnvironment = "!XDG_CURRENT_DESKTOP=umbriel";
    });
  } (lib.mkIf cfg.greeter.enable {
    services.displayManager.sddm.enable = lib.mkForce false;
    systemd.services.sddm-random-theme.enable = false;
    services.accounts-daemon.enable = true;
    services.greetd = {
      enable = true;
      settings.default_session.command = "${pkgs.coreutils}/bin/env XDG_DATA_DIRS=${config.services.displayManager.sessionData.desktops}/share ${lib.getExe suite.drmLauncher} ${suite.greeter}/bin/noctalia-greeter-session";
    };
    systemd.tmpfiles.rules = [
      "d /var/lib/noctalia-greeter 0750 greeter greeter -"
      "L+ /var/lib/noctalia-greeter/greeter.toml - - - - ${suite.greeterSettings}"
      "C /var/lib/noctalia-greeter/wallpaper.png 0640 greeter greeter - ${suite.theme.wallpaper}"
    ];
    systemd.services.noctalia-greeter-wallpaper-cycle = {
      description = "Cycle Noctalia Greeter wallpaper for this boot";
      wantedBy = [ "greetd.service" ];
      before = [ "greetd.service" ];
      after = [ "local-fs.target" "systemd-tmpfiles-setup.service" ];
      restartIfChanged = false;
      stopIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${lib.getExe suite.greeterWallpaper} next";
      };
    };
  }) (lib.mkIf cfg.greeter.enable {
    systemd.services = lib.listToAttrs (lib.concatMap (vt: [
      (lib.nameValuePair "greetd-vt${toString vt}" (extraGreeterUnit vt))
      # As greetd does for tty1: logind's text login on a shown VT would replace the greeter.
      (lib.nameValuePair "autovt@tty${toString vt}" { enable = false; })
    ]) extraGreeterVts);
  }) ]);
}
