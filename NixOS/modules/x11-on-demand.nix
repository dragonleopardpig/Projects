{ pkgs, ... }:
# No Xwayland in the desktop: Umbriel runs with `xwayland = false` (noctalia/suite/umbriel.nix)
# and sets no DISPLAY, so every program has to open a native Wayland window.  The few that
# cannot (ONLYOFFICE, KrakenOS's Qt and Tk interfaces, GParted, WinApps' single-app windows)
# are started through `x11-run` (packages/x11-run.nix), which gives them this X server only
# while one of them is open.
let
  inherit (pkgs.x11-run) display;
in
{
  environment.systemPackages = [ pkgs.x11-run ];

  # xwayland-satellite: a rootless Xwayland that is an ordinary Wayland client, so it needs
  # nothing from the compositor.  Wanted by each x11-run scope; StopWhenUnneeded stops it
  # once the last of them has exited.  Type=notify: it reports ready once Xwayland accepts
  # clients, and x11-run's After= holds the program back until then.
  systemd.user.services.xwayland-on-demand = {
    description = "X11 for X11-only programs (xwayland-satellite on :${display}, started by x11-run)";
    unitConfig.StopWhenUnneeded = true;
    serviceConfig = {
      Type = "notify";
      NotifyAccess = "all";
      ExecStart = "${pkgs.xwayland-satellite}/bin/xwayland-satellite :${display}";
    };
  };

  # Electron 28-37 still picks X11 by default; with no X display it would not start at all.
  # Newer Electron and Chromium choose Wayland themselves and ignore this.
  environment.sessionVariables.ELECTRON_OZONE_PLATFORM_HINT = "auto";
}
