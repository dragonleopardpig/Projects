{ themeName, wallpaper, barAccents, barLogos, launcherIcon, lucioleIcon, lucioleCommand, agentOpenCommand, killWindowCommand, ollamaToggleCommand, openUrlCommand, displayOrientationCommand, launchGuardCommand, switchUserCommand, kittyTemplate, kittyReloadCommand, btopTemplate, btopReloadCommand, lucioleTemplate, kvantumTemplate, yaziTemplate, yaziReloadCommand }:
let
  barStart = [ "launcher" "workspaces" "luciole" "agent-status" "umbriel-companion" "notes" "screen-recorder" "taskbar" ];
  barCenter = [ "active_window" ];
  barEnd = [ "media" "weather" "clock" "control-center" "privacy" "caffeine" "always-on" "volume" "network" "bluetooth" "battery" "notifications" "keyboard_layout" "tray" "syncthing-status" "rsync-status" "rclone-status" "backup-status" "gpu-status" "umbriel-displays" "umbriel-shaders" "kitty-control" "screen-toolkit" "kill-window" "ollama" "display-orientation" "session" ];
  # PIN / UNPIN (suite/tray-drawer-unpinned-widgets.patch): right click on any icon opens
  # Noctalia's native menu (the tray's look) with the icon's own right-click action first (if
  # it has one) and "Unpin from bar".  An unpinned icon moves into the tray's down-arrow
  # drawer: a click there runs its left-click action, a right click opens the same menu with
  # "Pin to bar" and the drawer stays open.  Not for the tray and the taskbar: their items
  # have their own Pin/Unpin.
  ownRightClick = [ "tray" "taskbar" ];
  pinnable = builtins.filter (name: !(builtins.elem name ownRightClick)) (barStart ++ barCenter ++ barEnd);
  withPinMenu = widgets: widgets // builtins.listToAttrs (map (name: {
    inherit name;
    value = let own = widgets.${name} or { }; in own // {
      actions = (own.actions or { }) // { right = "widget-menu"; };
    };
  }) pinnable);
in
{
  storage.key_source = "secret-service";
  shell = {
    font_family = "Inter";
    setup_wizard_enabled = false;
    clipboard_enabled = true;
    # Applications inherit the active session's display.
    launch_apps_as_systemd_services = false;
    # Their output is otherwise discarded: a failed launch becomes a notification with an
    # "Ask agent" action (launch-guard.py).
    launch_apps_custom_command = "${launchGuardCommand} $CMD";
    polkit_agent = true;
    keyboard_layout = {
      custom_labels = {
        "Keyboard - English (US)" = "US";
        "English (US)" = "US";
        "Rime" = "中文";
        "rime" = "中文";
        "Rime (雾凇拼音)" = "中文";
        "Rime - 雾凇拼音" = "中文";
        "雾凇拼音" = "中文";
        "Rime (Latin Mode)" = "EN";
        "ㄓ" = "中文";
        "Pinyin" = "中文";
        "pinyin" = "中文";
      };
    };
    # Familiar AGS app-drawer browsing, using the native shell launcher.
    launcher = {
      layout = "full";
      fullscreen = true;
      width = 1100;
      search_position = "top";
      default_view = "all";
      app_grid = true;
      show_icons = true;
      colorize_icons = false;
      sort_by_usage = false;
    };
    panel.open_near_click_control_center = true;
    panel.launcher_placement = "floating";
    screenshot = {
      directory = "~/Pictures/Screenshots";
      pipe_to_command = false;
      save_to_file = false;
      copy_to_clipboard = true;
    };
    session.actions = [
      { action = "lock"; }
      # Lock, then go to a free login screen (VTs 1-3); another person logs in beside this desktop.
      { action = "command"; label = "Switch User"; glyph = "users"; command = switchUserCommand; }
      { action = "logout"; command = "umbriel msg session-quit"; }
      { action = "lock_and_suspend"; }
      { action = "reboot"; countdown_seconds = 5; }
      { action = "shutdown"; countdown_seconds = 5; }
    ];
  };
  wallpaper = {
    enabled = true;
    default.path = toString wallpaper;
    # (~ expands per user on read: Noctalia pathStringField)
    directory = "~/Pictures/Wallpapers";
    transition = [ "fade" "wipe" "disc" "stripes" "zoom" "honeycomb" "vortex" "pixel" "diamond" "golden" "melt" ];
    transition_duration = 1500;
    automation = {
      enabled = true;
      interval_seconds = 60;
      order = "random";
      recursive = false;
    };
  };
  theme = {
    mode = "dark";
    source = "custom";
    custom_palette = themeName;
    sync_color_scheme = true;
    templates = {
      builtin_ids = [ ];
      community_ids = [ ];
      user.kitty-desktop = {
        input_path = kittyTemplate;
        output_path = "$XDG_CONFIG_HOME/kitty/themes/noctalia-desktop.conf";
        post_hook = kittyReloadCommand;
      };
      user.btop = {
        input_path = btopTemplate;
        output_path = "$XDG_CONFIG_HOME/btop/themes/noctalia.theme";
        post_hook = btopReloadCommand;
      };
      user.luciole = {
        input_path = lucioleTemplate;
        output_path = "$XDG_CONFIG_HOME/luciole/colors.toml";
      };
      user.udiskie = {
        input_path = "${./udiskie.css}";
        output_path = "$XDG_CONFIG_HOME/udiskie/noctalia.css";
      };
      user.kvantum = {
        input_path = kvantumTemplate;
        output_path = "$XDG_CONFIG_HOME/Kvantum/kvantum.kvconfig";
      };
      user.yazi = {
        input_path = yaziTemplate;
        output_path = "$XDG_CONFIG_HOME/yazi/flavors/noctalia.yazi/flavor.toml";
        post_hook = yaziReloadCommand;
      };
    };
  };
  notification.enable_daemon = true;
  location = { auto_locate = false; latitude = 1.3521; longitude = 103.8198; };
  weather = { enabled = true; unit = "celsius"; };
  control_center = {
    width = 800;
    shortcuts = map (type: { inherit type; }) [
      "wifi" "bluetooth" "caffeine" "nightlight" "notification" "power_profile"
      "alexander/screen-toolkit:toggle"
    ];
    calendar = {
      show_lunar_calendar = true;
    };
  };
  calendar = {
    enabled = true;
    refresh_minutes = 60;
    reminders.all_day_digest_time = "";
    account.sg_holidays = {
      type = "vdir";
      name = "Singapore Public Holidays";
      color = "error";
      path = "~/.local/share/noctalia-suite/calendars/sg-holidays";
    };
  };
  # Auto-select kernel backlight per output, with DDC/CI for external monitors.
  brightness.enable_ddcutil = true;
  lockscreen = { enabled = true; lock_before_suspend = true; };
  # Safety net for the keyboard lights put out by F1 (noctalia-lock-and-blank):
  # its own waiter turns them back on when a key wakes the screens, but if that
  # waiter dies (2026-12-10: a nixos-rebuild switch while locked ended it) the
  # lights stayed off after unlock.  keys-back is a no-op unless keys-dark is set.
  hooks.session_unlocked = "$HOME/.local/bin/night-look keys-back";
  idle.behavior = {
    lock = { enabled = true; timeout = 900; action = "lock"; };
    # The existing desktop has hardware-specific DPMS workarounds. Keep blanking opt-in.
    screen-off = { enabled = false; timeout = 1200; action = "screen_off"; };
  };
  # Fetched from the default official/community sources on first start (no background updates);
  # the rest of both catalogs stays available in Settings → Plugins.
  plugins = {
    enabled = [
      "noctalia/umbriel-companion"      # official: layout/submap in the bar, layout + window panel
      "noctalia/notes"
      "noctalia/screen_recorder"
      "noctalia/bitwarden"
      "prponkshe/umbriel-displays"      # community: resolution/scale/arrangement -> umbriel/outputs.toml
      "barrulus/umbriel-shaders"        # official: choose GPU effects and animations
      "alexander/screen-toolkit"
      "crian/screenshot-menu"
      "community/kitty-control"         # local/community: kitty terminal control panel
      "local/agent-status"              # local: Antigravity lifecycle status + scratchpad toggle
      "local/gpu-status"                # local: active renderer GPU + per-monitor scanout GPU
      "local/display-orientation"
      "local/always-on"                 # local: always-on mode cup (modules/always-on-umbriel.nix)
      "local/syncthing-status"
      "local/rsync-status"              # local: sync-projects rsync status icon + per-target dropdown
      "local/rclone-status"             # local: rclone mount/remote status icon + dropdown
      "local/backup-status"             # local: restic backup status icon + dropdown (hidden without a backup)
    ];
    auto_update = "none";
  };
  plugin_settings = {
    "noctalia/umbriel-companion" = {
      panel_placement = "attached";
      panel_position = "top_left";
      panel_open_near_click = true;
    };
    "alexander/screen-toolkit".hide-when-unused = false;
    # All Print menu actions share these flags. Direct shortcuts keep their defaults.
    "crian/screenshot-menu".extra_flags = "--save-to-file --copy-to-clipboard";
    "community/kitty-control" = {
      bar_logo = "${barLogos.kitty}";
      panel_placement = "attached";
      panel_position = "top_right";
      panel_open_near_click = true;
    };
    "local/rsync-status" = {
      bar_logo = "${barLogos.rsync}";
      panel_placement = "attached";
      panel_position = "top_right";
      panel_open_near_click = true;
    };
    "local/rclone-status" = {
      bar_logo = "${barLogos.rclone}";
      panel_placement = "attached";
      panel_position = "top_right";
      panel_open_near_click = true;
    };
    "local/backup-status" = {
      bar_logo = "${barLogos.restic}";
      panel_placement = "attached";
      panel_position = "top_right";
      panel_open_near_click = true;
    };
    "local/agent-status".bar_logo = "${barLogos.antigravity}";
    "local/syncthing-status".bar_logo = "${barLogos.syncthing.default}";
  };
  bar.main = {
    position = "top";
    thickness = 42;
    margin_ends = 16;
    margin_edge = 0;
    padding = 12;
    widget_spacing = 8;
    radius = 16;
    background_opacity = 0.94;
    compositor_blur = true;
    reserve_space = true;
    start = barStart;
    center = barCenter;
    end = barEnd;
  };
  # Each icon has a distinct accent in either shell theme.
  widget = withPinMenu {
    launcher = {
      custom_image = launcherIcon;
      custom_image_colorize = true;
      color = barAccents.skyBlue;
      scale = 1.25;
    };
    workspaces = { color = barAccents.aquamarine; labels_only_when_occupied = true; hide_when_empty = true; };
    luciole = {
      type = "custom_button";
      custom_image = lucioleIcon;
      custom_image_colorize = false;
      tooltip = "Luciole file manager · Super+L";
      color = barAccents.marigold;
      actions.left = "exec ${lucioleCommand}";
    };
    taskbar = { only_active_workspace = true; taskbar_max_width = 280; };
    active_window = { display = "text_only"; max_length = 800; title_scroll = "none"; show_empty_label = false; };
    media = { color = barAccents.mint; hide_when_no_media = true; hide_artist = true; max_length = 100; };
    weather = { color = barAccents.amber; show_condition = false; actions.left = "panel-toggle control-center weather"; };
    clock = { color = barAccents.neonYellowGreen; format = "{:%a %d %b  %H:%M}"; actions.left = "panel-toggle control-center calendar"; };
    control-center = { color = barAccents.brightRose; glyph = "adjustments"; };
    privacy = { color = barAccents.apricot; hide_inactive = true; };
    caffeine.color = barAccents.brightHotPink;
    volume = { color = barAccents.brightDodgerBlue; show_label = false; };
    network = { color = barAccents.darkOrange; show_label = false; };
    bluetooth.color = barAccents.schoolBusYellow;
    battery.color = barAccents.lilac;
    notifications.color = barAccents.electricBlue;
    keyboard_layout = {
      color = barAccents.periwinkle;
      glyph = "keyboard";
      display = "short";
      show_glyph = true;
      show_label = true;
      hide_when_single_layout = false;
      actions.left = "exec fcitx5-remote -t";
    };
    tray = { color = barAccents.bubblegum; drawer = true; };
    kill-window = {
      type = "custom_button";
      glyph = "skull";
      tooltip = "Kill window: click, then click any frozen window (Esc cancels) · Super+Shift+K / Ctrl+Alt+Escape";
      color = barAccents.brightViolet;
      actions.left = "exec ${killWindowCommand}";
    };
    display-orientation = {
      type = "local/display-orientation:bar";
      color = barAccents.turquoise;
      actions.left = "exec ${displayOrientationCommand}";
    };
    ollama = {
      type = "custom_button";
      glyph = "brain";
      tooltip = "Ollama: click to start or stop";
      color = barAccents.vividSky;
      actions.left = "exec ${ollamaToggleCommand}";
    };
    session.color = "#FFFFFF/#102B2B";
    # Plugin bar widgets (see plugins.enabled above).  A plugin's resting colour is this
    # `color`; it switches to its own colour only for a failure.  Their left click is spelt
    # out as an action (the same thing their script did) so it also works from the tray
    # drawer once unpinned, where the plugin's script does not run.  What their right click
    # did, and more, is in plugin.toml's `menu` entries, listed in the Pin/Unpin menu.
    umbriel-companion = { type = "noctalia/umbriel-companion:bar"; color = barAccents.peach; actions.left = "panel-toggle noctalia/umbriel-companion:panel"; };
    notes = { type = "noctalia/notes:notes"; color = barAccents.paleGold; actions.left = "panel-toggle noctalia/notes:panel"; };
    screen-recorder = {
      type = "noctalia/screen_recorder:recorder";
      color = barAccents.teal;
      actions.left = "plugin noctalia/screen_recorder:service all toggle";
    };
    agent-status = { type = "local/agent-status:bar"; color = barAccents.candyPink; actions.left = "exec ${agentOpenCommand}"; };
    # ALWAYS-ON MODE (modules/always-on-umbriel.nix): a local plugin (plugins/always-on), so
    # its cup / infinity and tooltip change in place; a left click switches it.
    always-on = { type = "local/always-on:bar"; color = barAccents.neonLime; actions.left = "exec /run/current-system/sw/bin/always-on-toggle"; };
    syncthing-status = {
      type = "local/syncthing-status:bar";
      color = barAccents.gold;
      actions.left = "exec ${openUrlCommand} http://127.0.0.1:8384/";
    };
    rsync-status = { type = "local/rsync-status:bar"; color = barAccents.neonGreen; actions.left = "panel-toggle local/rsync-status:panel"; };
    rclone-status = { type = "local/rclone-status:bar"; color = barAccents.brightVermilion; actions.left = "panel-toggle local/rclone-status:panel"; };
    backup-status = { type = "local/backup-status:bar"; color = barAccents.brightMagenta; actions.left = "panel-toggle local/backup-status:panel"; };
    gpu-status = { type = "local/gpu-status:bar"; color = barAccents.springBud; actions.left = "panel-toggle prponkshe/umbriel-displays:panel"; };
    umbriel-displays = { type = "prponkshe/umbriel-displays:bar"; color = barAccents.brightPurple; actions.left = "panel-toggle prponkshe/umbriel-displays:panel"; };
    umbriel-shaders = {
      type = "barrulus/umbriel-shaders:shaders-bar";
      color = barAccents.lemon;
      enabled = false;
      actions.left = "panel-toggle barrulus/umbriel-shaders:shaders";
    };
    screen-toolkit = {
      type = "alexander/screen-toolkit:widget";
      color = "#78C078/#205F31";
      actions.left = "panel-toggle alexander/screen-toolkit:panel";
    };
    kitty-control = { type = "community/kitty-control:bar"; color = barAccents.coral; actions.left = "panel-toggle community/kitty-control:panel"; };
  };
}
