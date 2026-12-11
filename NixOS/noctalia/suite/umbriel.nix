{ lib, pkgs, shellCommand, terminalCommand, dark, neon, displayCycleCommand, stopRecordingCommand, screenshotSeriesCommand, killWindowCommand, lockCommand, agentCommand, kittyBlurCommand, volumeStepCommand }:
let
  spawn = cmd: { action = "spawn:${cmd}"; repeat = false; };
  capture = cmd: (spawn cmd) // { allow_when_inhibited = true; };
  screenshot = cmd: capture "noctalia msg ${cmd}";
  volume = step: {
    action = "spawn:${volumeStepCommand} ${step}";
    allow_when_locked = true;
    allow_when_inhibited = true;
    repeat = true;
  };
  control = cmd: {
    action = "spawn:noctalia msg ${cmd}";
    allow_when_locked = true;
    repeat = !builtins.elem cmd [ "volume-mute" "mic-mute" "media toggle" ];
  };
in {
  include.files = [
    "${./effects/random-window}/effect.toml"
    "${./effects/random-workspace}/effect.toml"
  ];
  general = {
    mod_key = "Super";
    autostart = [ kittyBlurCommand shellCommand "${displayCycleCommand} relayout" ];
    # No Xwayland and no DISPLAY: programs open native Wayland windows.  The
    # X11-only ones go through x11-run (modules/x11-on-demand.nix).  Read at
    # startup only, so a switch takes effect at the next login.
    xwayland = false;
  };
  events = {
    lid_close = "${displayCycleCommand} relayout";
    lid_open = "${displayCycleCommand} relayout";
  };
  colors = {
    background = dark.surface; text_primary = dark.on_surface;
    text_muted = dark.on_surface_variant;
    accent_primary = dark.primary; accent_secondary = dark.secondary;
    warning = "#F6DF82"; error = dark.error; insert_hint = "${dark.primary}55";
    backdrop = dark.surface; shadow = "${neon}1A";
    border = { focused = neon; unfocused = "#213846"; outer = dark.surface; };
    overview = { background_tint = "#040A1490"; workspace_background = "#0B1726CC"; badge = dark.primary; };
  };
  appearance = {
    corner_radius = 14;
    border_width = 2;
    blur.radius = 4;
    shadow = { enabled = true; softness = 24; offset_x = 0; offset_y = 4; };
  };
  input = {
    keyboard.numlock_toggle = true;
    mouse.natural_scroll = true;
    touchpad.natural_scroll = true;
    focus.follows_mouse = true;
    cursor = { theme = "Hyprland-Logo"; size = 24; };
  };
  layout = {
    mode = "dwindle";
    extent_presets = [ 0.333 0.5 0.667 ];
    scrolling.default_extent_fraction = 0.5;
  };
  effects.background_only = true;
  animation = {
    windows_in = { effect = "random_window"; duration_ms = 320; curve = "easeout"; };
    windows_out = { effect = "random_window"; duration_ms = 240; curve = "easeinoutcubic"; };
    workspaces = { style = "reveal"; effect = "random_workspace"; duration_ms = 320; curve = "easeout"; };
    scratchpad = {
      dim = 0.0;
      blur = false;
    };
  };
  keybinds = {
    # Keep daily Hyprland app chords; give Suite additions separate bindings.
    "Mod+F" = spawn "firefox";
    "Mod+Q" = spawn "kitty";
    "Mod+E" = spawn "emacs";
    "Mod+P" = spawn "protonvpn-app";
    "Mod+W" = spawn "walker";
    "Mod+B" = spawn "kitty -e btop";
    "Mod+H" = spawn "hyprfm";
    "Mod+S" = spawn "$HOME/.local/bin/sioyek --new-window";
    "Mod+Y" = spawn "kitty -e yazi";
    "Mod+M" = spawn "minder";
    "Mod+L" = spawn "luciole";
    "Mod+T" = spawn "${lib.getExe' pkgs.gtk3 "gtk-launch"} trident";
    "Mod+Return" = spawn terminalCommand;
    "Mod+Space" = spawn "noctalia msg panel-toggle launcher";
    "Mod+Shift+V" = spawn "noctalia msg panel-toggle clipboard";
    "Mod+Comma" = spawn "noctalia msg settings-open";
    "Mod+Shift+E" = spawn "noctalia msg panel-toggle session";
    "Mod+Shift+W" = spawn "noctalia msg panel-toggle wallpaper";
    "Mod+O" = "overview-toggle";
    "Pause" = "overview-toggle";
    "Mod+K" = { action = "window-close"; repeat = false; };
    "Mod+Shift+K" = spawn killWindowCommand;
    "Ctrl+Alt+Escape" = spawn killWindowCommand;
    "Mod+Escape" = "session-quit";
    "Mod+Shift+F" = "window-toggle-maximize";
    "Mod+Z" = "window-toggle-maximize-to-edges";
    "Mod+Ctrl+F" = "window-toggle-fullscreen";
    "Mod+Shift+T" = "window-toggle-floating";
    "Mod+MouseMiddle" = "window-toggle-floating";
    "Mod+R" = "window-cycle-primary-extent";
    "Mod+Left" = "window-focus-or-output-left";
    "Mod+Right" = "window-focus-or-output-right";
    "Mod+Up" = "window-focus-or-output-up";
    "Mod+Down" = "window-focus-or-output-down";
    "Mod+Shift+Left" = "window-move-left";
    "Mod+Shift+Right" = "window-move-right";
    "Mod+Shift+Up" = "window-move-up";
    "Mod+Shift+Down" = "window-move-down";
    "Mod+Alt+T" = "layout-toggle-split";
    "Ctrl+Alt+Left" = "workspace-previous";
    "Ctrl+Alt+Right" = "workspace-next";
    "Alt+Tab" = spawn "noctalia msg window-switcher";
    "Mod+Tab" = "window-focus-previous";
    "Mod+Ctrl+T" = "scratchpad-toggle:terminal";
    "Mod+C" = spawn "google-chrome-stable";
    "Mod+A" = "scratchpad-toggle:agent";
    "Mod+Shift+C" = "window-toggle-scratchpad:agent";
    "Mod+V" = "scratchpad-toggle:volume";
    "Mod+X" = "scratchpad-toggle:notepad";
    "Mod+Ctrl+A" = spawn "noctalia msg config-reload";
    "Mod+Shift+A" = spawn "noctalia msg bar-toggle";
    "Mod+F7" = spawn "sioyek-keyboard-lights";
    "Mod+Shift+D" = screenshot "annotate --no-freeze-screen";
    "Mod+Alt+Z" = capture "wayscriber --active";
    "Print" = capture "noctalia msg panel-toggle crian/screenshot-menu:panel";
    "Shift+Print" = screenshot "screenshot-fullscreen all";
    "Ctrl+Print" = screenshot "screenshot-fullscreen pick";
    "Alt+Print" = screenshot "screenshot-window";
    "Mod+Print" = capture screenshotSeriesCommand;
    "Mod+Shift+Print" = capture "${screenshotSeriesCommand} new";
    "F5" = control "brightness-down";
    "F6" = control "brightness-up";
    "XF86MonBrightnessDown" = control "brightness-down";
    "XF86MonBrightnessUp" = control "brightness-up";
    "XF86AudioRaiseVolume" = volume "5%+";
    "XF86AudioLowerVolume" = volume "5%-";
    "XF86AudioMute" = control "volume-mute";
    "XF86AudioMicMute" = control "mic-mute";
    "XF86AudioPlay" = control "media toggle";
    "XF86AudioPause" = control "media toggle";
    "XF86AudioNext" = control "media next";
    "XF86AudioPrev" = control "media previous";
  } // {
    "Mod+Shift+Escape" = spawn stopRecordingCommand;
    "F1" = spawn lockCommand;
    "Mod+Ctrl+L" = spawn lockCommand;
    "Ctrl+Alt+L" = { action = "spawn:${lockCommand}"; allow_when_locked = true; repeat = false; };
    "F7" = spawn displayCycleCommand;
    "XF86Display" = spawn displayCycleCommand;
    "F8" = spawn "${displayCycleCommand} input";
  } // builtins.listToAttrs (lib.concatMap (n: [
    { name = "Mod+${toString n}"; value = "workspace-switch:${toString n}"; }
    { name = "Mod+Shift+${toString n}"; value = "window-move-to-workspace:${toString n}"; }
  ]) (lib.range 1 9));
  scratchpad = [
    { name = "terminal"; spawn_when_empty = "kitty --class kitty-dropterm"; }
    { name = "agent"; spawn_when_empty = "kitty --class kitty-agent -d ~/Projects -e ${agentCommand}"; }
    { name = "volume"; spawn_when_empty = "pavucontrol"; }
    { name = "notepad"; spawn_when_empty = "xed --name notepad --standalone"; }
  ];
  window_rule = [
    # The region selector uses the overlay layer. Pin the editor and its
    # Save As chooser so they also appear above fullscreen application windows.
    { match.app_id = "^(swappy|me[.]jtheoof[.]swappy)$"; default_pinned = true; default_focused = true; }
    { match.title = "^Save Screenshot As$"; default_pinned = true; default_focused = true; }
    { match.app_id = "^dev.noctalia.Noctalia$"; default_floating = true; default_floating_size_px = { width = 1020; height = 900; }; }
    { match.app_id = "^kitty-dropterm$"; default_scratchpad = "terminal"; default_floating_size_px = { width = 1400; height = 800; }; }
    { match.app_id = "^kitty-agent$"; default_scratchpad = "agent"; default_floating_size_px = { width = 1200; height = 850; }; }
    { match.app_id = "^(org.pulseaudio.pavucontrol|pavucontrol)$"; default_scratchpad = "volume"; default_floating_size_px = { width = 650; height = 850; }; }
    { match.app_id = "^notepad$"; default_scratchpad = "notepad"; default_floating_size_px = { width = 960; height = 950; }; }
    { match.app_id = "^(io\\.github\\.winapps\\.Settings|yad)$"; default_floating = true; default_maximize = false; }
    { match.app_id = "^(org\\.fcitx\\..*|fcitx5-config-qt)$"; default_floating = true; default_floating_size_px = { width = 920; height = 680; }; }
    { match.app_id = "^(Microsoft .*|Command Prompt|Internet Explorer|Adobe .*|Affinity .*|Autodesk .*|SQL Server .*|LINQPad .*|Paint\\.NET|PDF Gear|xfreerdp|FreeRDP)$"; default_floating = true; default_maximize = false; }
    {
      match.app_id = "^Microsoft Windows$";
      border_effect = "off";
      window_effect = "off";
      inhibit_output_effects = true;
    }
    { match.title = "^RemoteApp Marker Window$"; border_width = 0; shadow = false; default_floating = true; default_focused = false; }
  ];
  layer_rule = [ { match.namespace = "^noctalia-.*$"; blur = true; blur_ignore_alpha = 0.5; } ];
}
