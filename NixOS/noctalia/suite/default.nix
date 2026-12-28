{ pkgs, shell, pluginInputs, luciole }:
let
  inherit (pkgs) lib;
  system = pkgs.stdenv.hostPlatform.system;
  toml = pkgs.formats.toml { };
  theme = import ./theme.nix { inherit pkgs; };
  barLogos = pkgs.callPackage ./bar-logos.nix { };
  umbriel = pkgs.umbriel.overrideAttrs (previous: {
    # This revision adds Stacking and retains the IPC used by the shell and desktop tools.
    version = "0-unstable-2026-10-29";
    src = pkgs.fetchFromGitHub {
      owner = "noctalia-dev";
      repo = "umbriel";
      rev = "b95c1ae51dfba29413d49d793a4eb11a3dab940b";
      hash = "sha256-OBg6c0TRi1IhoYmT+uA2NNsIGypve09pFDs4T/pTLvI=";
    };
    buildInputs = previous.buildInputs ++ [ pkgs.libei pkgs.systemd ];
    postInstall = builtins.replaceStrings
      [ (lib.makeBinPath [ pkgs.xwayland-satellite ]) ]
      [ (lib.makeBinPath [ pkgs.xwayland ]) ]
      previous.postInstall;
    patches = (previous.patches or [ ]) ++ [
      ./keyboard-only-wake.patch
      ./rotate-relative-pointer.patch
      ./protect-typing-focus.patch
      ./winapps-output-effects.patch
      ./background-only-shaders.patch
      # Backport the config validator used by Umbriel Shaders (upstream 9180a95).
      ./umbriel-validate-json.patch
      # Native output mirroring for F7 Duplicate: [output.X] mirror = "eDP-1".
      ./umbriel-output-mirror.patch
      # A pad hides when its last window closes; only its own spawn_when_empty joins it, so
      # Super+Q and other launches tile on the workspace while the agent pad is open.
      ./umbriel-scratchpad-close-and-launch.patch
      # Keep a delayed shell command or launcher app on the workspace that started it.
      ./umbriel-calling-workspace.patch
    ];
  });
  lockAndBlank = pkgs.writeShellApplication {
    name = "noctalia-lock-and-blank";
    runtimeInputs = [ shell umbriel pkgs.systemd pkgs.jq pkgs.coreutils ];
    text = ''
      # ALWAYS-ON MODE (modules/always-on-umbriel.nix): the night look -- this same lock screen
      # and screen-off, by ~/.local/bin/night-look, which also puts things back on unlock; the
      # mode already has logind ignore the lid, so no inhibitor here.
      if [ -e /run/systemd/logind.conf.d/50-always-on.conf ]; then
        exec "$HOME/.local/bin/night-look" on
      fi
      if [ "''${1:-}" != --inhibited ]; then
        # A closed lid must not turn monitor power-off into machine suspend.
        exec systemd-inhibit --what=handle-lid-switch --mode=block \
          --who="Noctalia lock" --why="Keep the locked desktop awake while displays are off" \
          "$0" --inhibited
      fi
      gen_file="''${XDG_RUNTIME_DIR:-/tmp}/noctalia-lock-and-blank.gen"
      gen="$$-$(date +%s%N)"
      printf '%s\n' "$gen" > "$gen_file"
      noctalia msg session lock
      # Noctalia waits for an acknowledged safe lock frame before powering off.
      noctalia msg dpms-off
      # The keyboard's lights out with the screens, back when a key wakes them
      # (~/.local/bin/night-look keys-dark / keys-back; asked 2026-11-23).
      "$HOME/.local/bin/night-look" keys-dark || true
      screens_off() {
        umbriel outputs --json | jq -e 'any(.[]; .enabled and (.powered | not)) and all(.[]; (.enabled | not) or (.powered | not))' >/dev/null
      }
      no_screen_lit() {
        umbriel outputs --json | jq -e 'all(.[]; (.enabled | not) or (.powered | not))' >/dev/null
      }
      for _ in {1..50}; do
        screens_off && break
        sleep 0.1
      done
      # Release the lid inhibitor when a keyboard wakes the displays, or when
      # the compositor exits. Pointer activity and transient output disconnects
      # do not power them back on.
      while no_screen_lit; do sleep 0.5; done
      if [ "$(cat "$gen_file" 2>/dev/null || true)" = "$gen" ]; then
        "$HOME/.local/bin/night-look" keys-back || true
      fi
    '';
  };
  greeter = pkgs.noctalia-greeter;
  drmLauncher = pkgs.writeShellApplication {
    name = "noctalia-drm-launch";
    text = builtins.readFile ./gpu-selection.sh + ''
      configure_drm_devices
      exec "$@"
    '';
  };
  lockPowerTest = pkgs.writeShellApplication {
    name = "noctalia-lock-power-test";
    runtimeInputs = [ shell umbriel drmLauncher lockAndBlank pkgs.dbus pkgs.jq pkgs.coreutils pkgs.util-linux pkgs.wlrctl pkgs.wtype ];
    text = builtins.readFile ./test-lock-power.sh;
  };
  # End to end, on a private headless desktop with a real pointer: the native Pin/Unpin
  # menus on the bar and in the tray's down-arrow drawer (tray-drawer-unpinned-widgets.patch).
  trayDrawerTest = pkgs.writeShellApplication {
    name = "noctalia-tray-drawer-test";
    runtimeInputs = [ shell umbriel drmLauncher pkgs.dbus pkgs.jq pkgs.coreutils pkgs.util-linux pkgs.imagemagick pkgs.wlrctl ];
    text = builtins.readFile ./test-tray-drawer.sh;
  };
  gpuSelectionCheck = pkgs.runCommand "noctalia-gpu-selection-checked" {
    nativeBuildInputs = [ pkgs.bash ];
  } ''
    bash ${./gpu-selection-test.sh} ${./gpu-selection.sh}
    touch $out
  '';
  displayCycleCheck = pkgs.runCommand "noctalia-display-cycle-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    python3 ${./test-display-cycle.py} ${./display-cycle.py}
    touch $out
  '';
  displayCycle = pkgs.writeShellApplication {
    name = "noctalia-display-cycle";
    # wl-mirror + systemd-run: F7 Duplicate (one supervised mirror unit per external screen).
    runtimeInputs = [ umbriel pkgs.python3 pkgs.libnotify pkgs.ddcutil pkgs.coreutils pkgs.wl-mirror pkgs.systemd ];
    text = ''
      exec python3 ${./display-cycle.py} "$@"
    '';
  };
  displayOrientation = pkgs.writeShellApplication {
    name = "noctalia-display-orientation";
    runtimeInputs = [ umbriel pkgs.jq pkgs.wlr-randr ];
    text = ''
      focused=$(umbriel outputs --json | jq -er '.[] | select(.focused and .enabled) | [.name, .transform] | @tsv')
      read -r output transform <<< "$focused"
      case "$transform" in
        90|270|flipped-90|flipped-270) target=normal ;;
        *) target=90 ;;
      esac
      exec wlr-randr --output "$output" --transform "$target"
    '';
  };
  stopRecording = pkgs.writeShellApplication {
    name = "noctalia-stop-recording";
    runtimeInputs = [ pkgs.procps pkgs.coreutils pkgs.libnotify ];
    text = builtins.readFile ./stop-recording.sh;
  };
  screenshotSeries = pkgs.writeShellApplication {
    name = "noctalia-screenshot-series";
    runtimeInputs = [ umbriel pkgs.grim pkgs.jq pkgs.xdg-user-dirs pkgs.util-linux pkgs.coreutils ];
    text = builtins.readFile ./screenshot-series.sh;
  };
  # Launcher/dock/taskbar apps run through this (settings.nix launch_apps_custom_command):
  # a failed launch becomes a notification whose "Ask agent" action opens the agent.
  launchGuardCheck = pkgs.runCommand "noctalia-launch-guard-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    python3 ${./test-launch-guard.py} ${./launch-guard.py}
    touch $out
  '';
  launchGuard = pkgs.writeShellApplication {
    name = "noctalia-launch-guard";
    # notify-send only; the app and kitty come from the session PATH as before.
    runtimeInputs = [ pkgs.python3 pkgs.libnotify ];
    text = ''
      # agy itself, not `agent-status run`: that adds --dangerously-skip-permissions,
      # and the prompt carries the failed app's output.
      export LAUNCH_GUARD_AGENT="$HOME/.local/bin/agy"
      exec python3 ${./launch-guard.py} "$@"
    '';
  };
  killWindowCheck = pkgs.runCommand "noctalia-kill-window-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    python3 ${./test-kill-window.py} ${./kill-window.py}
    touch $out
  '';
  killWindow = pkgs.writeShellApplication {
    name = "noctalia-kill-window";
    runtimeInputs = [ umbriel pkgs.slurp pkgs.python3 pkgs.libnotify ];
    text = ''
      exec python3 ${./kill-window.py} "$@"
    '';
  };
  # Switch User (session menu, above Logout): lock, then change to a free login screen
  # (greetd runs on VTs 1-3, nixos-module.nix).  The same script's `guard` keeps one
  # desktop per user: a second login of a user goes back to their running desktop.
  switchUserVts = "1,2,3";
  switchUserCheck = pkgs.runCommand "noctalia-switch-user-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    python3 ${./test-switch-user.py} ${./switch-user.py}
    touch $out
  '';
  switchUser = pkgs.writeShellApplication {
    name = "noctalia-switch-user";
    runtimeInputs = [ shell pkgs.systemd pkgs.libnotify pkgs.python3 ];
    text = ''
      exec python3 ${./switch-user.py} --vts ${switchUserVts} "$@"
    '';
  };
  # The bar's Ollama button: a click starts or stops the user's ollama.service (a USER unit,
  # ~/.config/systemd/user/ollama.service), and says which in a notification.
  ollamaToggle = pkgs.writeShellApplication {
    name = "noctalia-ollama-toggle";
    runtimeInputs = [ pkgs.systemd pkgs.libnotify ];
    text = ''
      if systemctl --user is-active -q ollama.service; then
        systemctl --user stop ollama.service && notify-send "Ollama stopped"
      else
        systemctl --user start ollama.service && notify-send "Ollama started"
      fi
    '';
  };
  sgHolidaysUpdate = pkgs.writeShellApplication {
    name = "sg-holidays-update";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./sg-holidays-update.py} "$@"
    '';
  };
  sgHolidaysUpdateCheck = pkgs.runCommand "sg-holidays-update-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    python3 ${./test-sg-holidays-update.py} ${./sg-holidays-update.py}
    touch $out
  '';
  lunarCalendarCheck = pkgs.runCommand "noctalia-lunar-calendar-checked" {
    nativeBuildInputs = [ pkgs.stdenv.cc ];
  } ''
    cp -r ${shell.src} src && chmod -R u+w src
    patch -d src -p1 -s < ${./calendar-lunar-overlay.patch}
    $CXX -std=c++23 -O2 -Wall -Wextra -I src/src \
      src/src/shell/calendar/lunar_calendar.cpp \
      ${./test-lunar-calendar.cpp} \
      -o test-lunar-calendar
    ./test-lunar-calendar
    touch $out
  '';
  # Noctalia's own tray naming test, with our case: a pin survives the app restarting.
  trayPinCheck = pkgs.runCommand "noctalia-tray-pin-checked" {
    nativeBuildInputs = [ pkgs.stdenv.cc pkgs.pkg-config ];
    buildInputs = [ pkgs.glib pkgs.sdbus-cpp_2 ];
  } ''
    cp -r ${shell.src} src && chmod -R u+w src
    patch -d src -p1 -s < ${./tray-pin-stable-name.patch}
    $CXX -std=c++23 -Wall -I src -I src/src -I src/lib $(pkg-config --cflags glib-2.0 sdbus-c++) \
      src/tests/tray_identifier_test.cpp src/lib/util/string_utils.cpp \
      $(pkg-config --libs glib-2.0) -o test-tray-identifier
    ./test-tray-identifier
    touch $out
  '';
  agentStatus = pluginInputs.agent-status.packages.${system}.helper;
  # Super+A and the AI widget: agy as an ordinary tiled window, or the one already open.
  # Closing it ends agy; the next open runs `agy update` (best-effort so offline/errors do not
  # block launch) and then resumes the conversation (--continue).
  # The helper's `run` starts ~/.local/bin/agy --dangerously-skip-permissions, then these flags.
  agentRun = pkgs.writeShellApplication {
    name = "noctalia-agent-run";
    text = ''
      if [ -x "$HOME/.local/bin/agy" ]; then
        "$HOME/.local/bin/agy" update || true
      fi
      exec ${lib.getExe agentStatus} run --continue
    '';
  };
  agentCommand = lib.getExe agentRun;
  agentLaunch = "kitty --class kitty-agent -d ~/Projects -e ${agentCommand}";
  agentOpen = pkgs.writeShellApplication {
    name = "noctalia-agent-open";
    runtimeInputs = [ umbriel pkgs.jq pkgs.coreutils pkgs.util-linux ];
    text = ''
      exec bash ${./agent-open.sh} kitty-agent ${lib.escapeShellArg agentLaunch}
    '';
  };
  # What Super+A and the AI widget start: agy update (best-effort), then agy with full
  # permissions resuming the conversation, in a kitty with the class agent-open.sh looks for.
  agentOpenCheck = pkgs.runCommand "noctalia-agent-open-checked" { } ''
    grep -qF -- ${lib.escapeShellArg (lib.escapeShellArg agentLaunch)} ${lib.getExe agentOpen}
    case ${lib.escapeShellArg agentLaunch} in
      "kitty --class kitty-agent "*" -e "*) ;;
      *) echo "agent launch is not a kitty-agent window"; exit 1 ;;
    esac
    export HOME=$PWD/home NOCTALIA_AGENT_STATUS_DIR=$PWD/status
    mkdir -p home/.local/bin
    {
      echo '#!${pkgs.runtimeShell}'
      cat <<'EOF'
    printf '%s\n' "$*" >> "$MOCK_CALLS"
    if [ "''${1:-}" = update ]; then
      exit "''${MOCK_UPDATE_EXIT:-0}"
    fi
    EOF
    } > home/.local/bin/agy
    chmod +x home/.local/bin/agy
    MOCK_CALLS="$PWD/calls" MOCK_UPDATE_EXIT=0 ${agentCommand}
    printf 'update\n--dangerously-skip-permissions --continue\n' | cmp - calls
    : > calls
    MOCK_CALLS="$PWD/calls" MOCK_UPDATE_EXIT=1 ${agentCommand}
    printf 'update\n--dangerously-skip-permissions --continue\n' | cmp - calls
    touch $out
  '';
  agentHooks = pluginInputs.agent-status.packages.${system}.hooks;
  agentStatusCheck = pluginInputs.agent-status.checks.${system}.helper;
  gpuStatus = pluginInputs.gpu-status.lib.mkHelper { inherit pkgs umbriel; };
  gpuStatusCheck = pluginInputs.gpu-status.checks.${system}.helper;
  rsyncStatus = pluginInputs.rsync-status.packages.${system}.helper;
  rsyncStatusCheck = pluginInputs.rsync-status.checks.${system}.helper;
  rsyncStatusPluginCheck = pluginInputs.rsync-status.checks.${system}.plugin;
  rcloneStatus = pluginInputs.rclone-control.packages.${system}.helper;
  rcloneStatusCheck = pluginInputs.rclone-control.checks.${system}.helper;
  rcloneStatusPluginCheck = pluginInputs.rclone-control.checks.${system}.plugin;
  # The backup icon (plugins/backup-status): hidden without the helper, the percentage while
  # it runs, Run/Stop/Browse and the settings form call `backup-pool` (scripts/backup-pool.py,
  # tested with the M90aPro backup in the main flake: tests/test-backup-pool.py, m90-backup).
  backupStatusPluginCheck = pluginInputs.backup-status.checks.${system}.plugin;
  syncthingStatusCommand = pkgs.writeShellApplication {
    name = "noctalia-syncthing-status";
    runtimeInputs = [ pkgs.python3 pkgs.systemd ];
    text = ''
      exec python3 ${./syncthing-status/watch.py} "$@"
    '';
  };
  syncthingPoweroffToggle = pkgs.writeShellApplication {
    name = "noctalia-syncthing-poweroff-toggle";
    runtimeInputs = [ pkgs.systemd pkgs.util-linux ];
    text = ''
      exec 9>"$XDG_RUNTIME_DIR/noctalia-syncthing-poweroff.lock"
      flock 9
      if systemctl --user is-active --quiet noctalia-syncthing-poweroff.service; then
        systemctl --user stop noctalia-syncthing-poweroff.service
      else
        systemctl --user start noctalia-syncthing-poweroff.service
      fi
    '';
  };
  syncthingStatusPlugin = pkgs.runCommand "noctalia-syncthing-status-plugin" { } ''
    mkdir -p "$out"
    cp -r ${./syncthing-status/translations} "$out/translations"
    substitute ${./syncthing-status/plugin.toml} "$out/plugin.toml" \
      --replace-fail @poweroffToggle@ ${lib.getExe syncthingPoweroffToggle}
    substitute ${./syncthing-status/bar.luau} "$out/bar.luau" \
      --replace-fail @statusCommand@ ${lib.getExe syncthingStatusCommand} \
      --replace-fail @defaultLogo@ ${barLogos.syncthing.default} \
      --replace-fail @notifyLogo@ ${barLogos.syncthing.notify} \
      --replace-fail @pauseLogo@ ${barLogos.syncthing.pause} \
      --replace-fail @syncLogo@ ${barLogos.syncthing.sync}
  '';
  kittyBlur = pkgs.writeShellApplication {
    name = "noctalia-kitty-blur";
    runtimeInputs = [ umbriel pkgs.coreutils pkgs.diffutils pkgs.gawk ];
    text = ''
      config_dir="''${XDG_CONFIG_HOME:-$HOME/.config}"
      blur=true
      if [[ -r "$config_dir/kitty/overrides.conf" ]]; then
        blur=$(awk '
          BEGIN { enabled = "true" }
          $1 == "background_blur" && $2 ~ /^[0-9]+$/ { enabled = ($2 > 0 ? "true" : "false") }
          END { print enabled }
        ' "$config_dir/kitty/overrides.conf")
      fi

      rule="$config_dir/umbriel/kitty-blur.toml"
      mkdir -p "$(dirname "$rule")"
      pending=$(mktemp "$rule.XXXXXX")
      trap 'rm -f "$pending"' EXIT
      cat > "$pending" <<EOF
      [[window_rule]]
      match.app_id = '^(kitty|kitty-dropterm|kitty-agent)$'
      blur = $blur
      EOF
      if ! cmp -s "$pending" "$rule"; then
        mv -f "$pending" "$rule"
        if [[ -n "''${UMBRIEL_SOCKET:-}" ]]; then
          umbriel msg config-reload
        fi
      fi
    '';
  };
  kittyControlPlugin = pkgs.runCommand "noctalia-kitty-control-themed" { nativeBuildInputs = [ pkgs.patch ]; } ''
    cp -r ${pluginInputs.kitty-control.lib.pluginDir} "$out"
    chmod -R u+w "$out"
    patch -d "$out" -p1 < ${./kitty-control-desktop-theme.patch}
    patch -d "$out" -p1 < ${./kitty-control-wayland-blur.patch}
    patch -d "$out" -p1 < ${./kitty-control-theme-modes.patch}
    patch -d "$out" -p1 < ${./kitty-control-text-gamma.patch}
    substituteInPlace "$out/panel.luau" --replace-fail @kittyBlur@ ${lib.getExe kittyBlur}
  '';
  umbrielShadersSource = pkgs.fetchFromGitHub {
    owner = "noctalia-dev";
    repo = "official-plugins";
    rev = "41110b6f3c6989751d64df432cf35b89c51958f7";
    hash = "sha256-siGcxks5+1abZFZW0NcJMKmP16INfXWPAYsST/oo5kw=";
  };
  umbrielShadersPlugin = "${umbrielShadersSource}/umbriel-shaders";
  screenPluginsSource = pkgs.fetchFromGitHub {
    owner = "noctalia-dev";
    repo = "community-plugins";
    rev = "875b56073155f2c858d394210228cffca855f744";
    hash = "sha256-DVmwaWXecrkwGdfDLpTPko/fnYC/xvYrOz4XRkcFVF4=";
  };
  screenToolkitPlugin = pkgs.runCommand "noctalia-screen-toolkit-plugin" { } ''
    mkdir -p "$out"
    cp -r ${screenPluginsSource}/screen-toolkit/. "$out/"
    chmod u+w "$out/widget.luau"
    substituteInPlace "$out/widget.luau" \
      --replace-fail 'name = "crosshair", size = 14' 'name = "crosshair", size = 20'
  '';
  screenshotMenuPlugin = pkgs.runCommand "noctalia-screenshot-menu-plugin" { } ''
    mkdir -p "$out"
    cp -r ${screenPluginsSource}/screenshot-menu/. "$out/"
    chmod u+w "$out/plugin.toml"
    substituteInPlace "$out/plugin.toml" \
      --replace-fail 'placement = "floating"' $'placement = "floating"\nlayer = "overlay"'
  '';
  pluginsDir = pkgs.runCommand "noctalia-local-plugins" { } ''
    mkdir -p $out
    cp -r ${pluginInputs.agent-status.lib.pluginDir} $out/agent-status
    cp -r ${./display-orientation} $out/display-orientation
    cp -r ${syncthingStatusPlugin} $out/syncthing-status
    cp -r ${pluginInputs.always-on.lib.pluginDir} $out/always-on
    cp -r ${pluginInputs.backup-status.lib.pluginDir} $out/backup-status
    cp -r ${pluginInputs.gpu-status.lib.pluginDir} $out/gpu-status
    cp -r ${kittyControlPlugin} $out/kitty-control
    cp -r ${umbrielShadersPlugin} $out/umbriel-shaders
    cp -r ${pluginInputs.rclone-control.lib.pluginDir} $out/rclone-status
    cp -r ${pluginInputs.rsync-status.lib.pluginDir} $out/rsync-status
  '';
  # Keep the official Screen Recorder's widget and service, with a label for hover.
  screenRecorderSource = pkgs.fetchFromGitHub {
    owner = "noctalia-dev";
    repo = "official-plugins";
    rev = "78dda05830933d296a870413367f0c4fa42cfb9c";
    hash = "sha256-g/TGt9o44TtqLc2hCuREOyFlJIY297vOqjMuBrTFKHI=";
  };
  screenRecorderPlugin = pkgs.runCommand "noctalia-screen-recorder-plugin" { } ''
    mkdir -p "$out"
    cp -r ${screenRecorderSource}/screen_recorder/. "$out/"
    chmod u+w "$out/recorder.luau"
    substituteInPlace "$out/recorder.luau" \
      --replace-fail 'local state = "idle"' 'barWidget.setTooltip("Screen Recorder")

local state = "idle"'
  '';
  # Noctalia's own lint of every local plugin: a manifest it rejects leaves the plugin
  # silently missing from the bar (a menu panel once lacked max_height).  The
  # self-test first proves such a manifest fails.
  pluginLintCheck = pkgs.runCommand "noctalia-plugin-lint-checked" { } ''
    export HOME="$TMPDIR" XDG_CONFIG_HOME="$TMPDIR/config" XDG_STATE_HOME="$TMPDIR/state"
    cp -r ${pluginsDir}/backup-status bad && chmod -R u+w bad
    sed -i '/^max_height = /d' bad/plugin.toml
    if ${lib.getExe shell} plugins lint bad > bad.log 2>&1; then
      echo "self-test: a panel without max_height passed the lint"; exit 1
    fi
    grep -q 'requires max_height' bad.log
    ${lib.getExe shell} plugins lint ${pluginsDir}/*/ ${screenRecorderPlugin}/ ${screenToolkitPlugin}/ ${screenshotMenuPlugin}/
    touch $out
  '';
  # Every bar icon has its own neon colour (no two alike, neighbours clearly apart) and the
  # Pin/Unpin menu on right click.  The self-test first proves a repeated colour and one too
  # dark for the see-through bar both fail.
  barIconsCheck = pkgs.runCommand "noctalia-bar-icons-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    icons() {
      python3 ${./check-bar-icons.py} --plugins ${pluginsDir} "$@"
    }
    sed 's/^color = "#4DA9FF\//color = "#CCFF00\//' ${shellConfig} > repeated.toml
    sed 's/^color = "#4DA9FF\//color = "#2A3BA0\//' ${shellConfig} > dark.toml
    if cmp -s repeated.toml ${shellConfig}; then
      echo "self-test: the volume colour was not found to change"; exit 1
    fi
    if icons --config repeated.toml 2> bad.log; then
      echo "self-test: a repeated colour was not caught"; exit 1
    fi
    grep -q "too alike" bad.log
    if icons --config dark.toml 2> dark.log; then
      echo "self-test: a colour too dark for the bar was not caught"; exit 1
    fi
    grep -q "too dark on the bar" dark.log
    icons --config ${shellConfig}
    touch $out
  '';
  # Every glyph name the plugins, helpers and bar settings use is one Noctalia knows (an
  # unknown one draws a skull).  The self-test first proves a bad name is caught.
  pluginGlyphsCheck = pkgs.runCommand "noctalia-plugin-glyphs-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    glyphs() {
      python3 ${./check-plugin-glyphs.py} \
        --tabler ${shell}/share/noctalia/assets/fonts/tabler.json \
        --registry ${shell.src}/lib/render/text/glyph_registry.cpp "$@"
    }
    cp -r ${pluginsDir} plugins && chmod -R u+w plugins
    printf 'ui.button({ glyph = "rotate-ccw" })\n' >> plugins/rsync-status/panel.luau
    if glyphs --plugins plugins 2> bad.log; then
      echo "self-test: an unknown glyph was not caught"; exit 1
    fi
    grep -q "unknown glyph 'rotate-ccw'" bad.log
    glyphs --plugins ${pluginsDir} ${./settings.nix} \
      ${pluginInputs.gpu-status.lib.helperScript} \
      ${pluginInputs.rsync-status.lib.helperScript} \
      ${pluginInputs.rclone-control.lib.helperScript} \
      ${pluginInputs.agent-status.lib.helperScript}
    touch $out
  '';
  # The always-on cup (plugins/always-on): a click shows the new glyph at once, a failed
  # switch puts it back, a terminal `always-on off` reaches it through the status stream.
  alwaysOnPluginCheck = pluginInputs.always-on.checks.${system}.plugin;
  syncPython = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
  syncSettings = pkgs.writeShellApplication {
    name = "noctalia-sync-settings";
    runtimeInputs = [ suiteTools syncPython ];
    text = ''
      exec python3 ${./sync-settings.py} --config ${shellConfig} "$@"
    '';
  };
  syncSettingsCheck = pkgs.runCommand "noctalia-sync-settings-checked" {
    nativeBuildInputs = [ syncPython ];
  } ''
    python3 ${./test-sync-settings.py} ${./sync-settings.py}
    touch $out
  '';
  greeterWallpapers = pkgs.runCommand "noctalia-greeter-wallpapers" {
    nativeBuildInputs = [ pkgs.librsvg ];
  } ''
    mkdir -p "$out/rendered" "$out/sources"
    cp --no-preserve=mode,ownership ${theme.wallpaper} "$out/rendered/00-olo-neon.png"
    ${lib.concatImapStringsSep "\n" (i: name:
      let
        pad2 = n: if n < 10 then "0${toString n}" else toString n;
        svg = ./greeter-wallpapers/${name}.svg;
      in ''
        cp --no-preserve=mode,ownership ${svg} "$out/sources/${name}.svg"
        rsvg-convert --width 3840 --height 2160 ${svg} --output "$out/rendered/${pad2 i}-${name}.png"
      ''
    ) [ "noctalia-aurora" "noctalia-moonrise" "noctalia-orbit" "noctalia-tides" ]}
  '';
  greeterWallpaper = pkgs.writeShellApplication {
    name = "noctalia-greeter-wallpaper";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.diffutils pkgs.librsvg pkgs.imagemagick ];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: noctalia-greeter-wallpaper [COMMAND] [--state-dir DIR] [--extra-dir DIR] [--bundled-dir DIR]

      Manage and cycle the active Noctalia Greeter wallpaper.

      Commands:
        status              Show the active wallpaper and list available options (default)
        next                Advance to the next wallpaper and stage wallpaper.png
        sync                Re-stage the currently indexed wallpaper without advancing
        set <name|index>    Select a wallpaper by short name, filename, or index
      EOF
      }

      state_dir="/var/lib/noctalia-greeter"
      extra_dir="/home/thinky/Pictures/Greeter"
      bundled_dir="${greeterWallpapers}"
      pos=()

      while [ "$#" -gt 0 ]; do
        case "$1" in
          --state-dir)
            if [ "$#" -lt 2 ]; then
              echo "noctalia-greeter-wallpaper: --state-dir requires an argument" >&2
              exit 2
            fi
            state_dir="$2"
            shift 2
            ;;
          --state-dir=*)
            state_dir="''${1#--state-dir=}"
            shift
            ;;
          --extra-dir)
            if [ "$#" -lt 2 ]; then
              echo "noctalia-greeter-wallpaper: --extra-dir requires an argument" >&2
              exit 2
            fi
            extra_dir="$2"
            shift 2
            ;;
          --extra-dir=*)
            extra_dir="''${1#--extra-dir=}"
            shift
            ;;
          --bundled-dir)
            if [ "$#" -lt 2 ]; then
              echo "noctalia-greeter-wallpaper: --bundled-dir requires an argument" >&2
              exit 2
            fi
            bundled_dir="$2"
            shift 2
            ;;
          --bundled-dir=*)
            bundled_dir="''${1#--bundled-dir=}"
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          -*)
            echo "noctalia-greeter-wallpaper: unknown option '$1'" >&2
            usage >&2
            exit 2
            ;;
          *)
            pos+=("$1")
            shift
            ;;
        esac
      done

      cmd="''${pos[0]:-status}"

      short_name() {
        local f="$1"
        local base="''${f%.*}"
        if [[ "$base" =~ ^[0-9]+-(.+)$ ]]; then
          printf '%s\n' "''${BASH_REMATCH[1]}"
        else
          printf '%s\n' "$base"
        fi
      }

      if [ ! -d "$bundled_dir/rendered" ]; then
        echo "noctalia-greeter-wallpaper: missing bundled wallpapers directory: $bundled_dir/rendered" >&2
        exit 1
      fi

      names=()
      paths=()
      origins=()
      exts=()
      filenames=()

      mapfile -d "" -t bundled_files < <(
        find "$bundled_dir/rendered" -maxdepth 1 -type f -iname '*.png' -print0 | LC_ALL=C sort -z
      )
      for f in "''${bundled_files[@]}"; do
        bn="$(basename "$f")"
        names+=("$(short_name "$bn")")
        paths+=("$f")
        origins+=("bundled")
        exts+=("png")
        filenames+=("$bn")
      done

      if [ -d "$extra_dir" ]; then
        mapfile -d "" -t extra_files < <(
          find "$extra_dir" -maxdepth 1 -type f \
            \( -iname '*.svg' -o -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' \) \
            -print0 | LC_ALL=C sort -z
        )
        for f in "''${extra_files[@]}"; do
          bn="$(basename "$f")"
          sname="$(short_name "$bn")"
          ext="''${bn##*.}"
          ext="''${ext,,}"
          found_idx=""
          for i in "''${!names[@]}"; do
            if [ "''${names[i]}" = "$sname" ]; then
              found_idx="$i"
              break
            fi
          done
          if [ -n "$found_idx" ]; then
            if [ "$ext" = "svg" ] && [ -f "$bundled_dir/sources/''${sname}.svg" ] \
               && cmp -s "$f" "$bundled_dir/sources/''${sname}.svg"; then
              continue
            fi
            paths[found_idx]="$f"
            origins[found_idx]="extra"
            exts[found_idx]="$ext"
            filenames[found_idx]="$bn"
          else
            names+=("$sname")
            paths+=("$f")
            origins+=("extra")
            exts+=("$ext")
            filenames+=("$bn")
          fi
        done
      fi

      count="''${#names[@]}"
      if [ "$count" -eq 0 ]; then
        echo "noctalia-greeter-wallpaper: no wallpapers found" >&2
        exit 1
      fi

      state_index_file="$state_dir/wallpaper-index"
      state_current_file="$state_dir/wallpaper-current"
      wallpaper_dst="$state_dir/wallpaper.png"

      read_index() {
        local raw=""
        if [ -f "$state_index_file" ]; then
          IFS= read -r raw < "$state_index_file" || true
          raw="''${raw//[[:space:]]/}"
        fi
        if [[ "$raw" =~ ^[0-9]+$ ]]; then
          printf '%d\n' "$(( 10#$raw % count ))"
        else
          printf '0\n'
        fi
      }

      set_owner_and_mode() {
        local path="$1"
        chmod 0640 "$path"
        if [ "$(id -u)" -eq 0 ] && id -u greeter >/dev/null 2>&1; then
          chown greeter:greeter "$path"
        fi
      }

      render_to_tmp() {
        local src="$1"
        local ext="$2"
        local tmp_png="$3"
        case "$ext" in
          png)
            cp --no-preserve=mode,ownership "$src" "$tmp_png"
            ;;
          svg)
            rsvg-convert --width 3840 --height 2160 "$src" --output "$tmp_png"
            ;;
          jpg|jpeg|webp)
            magick "$src" -auto-orient "PNG:$tmp_png"
            ;;
          *)
            return 1
            ;;
        esac
      }

      apply_index() {
        local target="$1"
        local src="''${paths[target]}"
        local origin="''${origins[target]}"
        local ext="''${exts[target]}"
        local name="''${names[target]}"
        local tmp_png="$state_dir/.wallpaper.png.tmp"
        local idx_tmp="$state_index_file.tmp"
        local cur_tmp="$state_current_file.tmp"

        mkdir -p "$state_dir"
        if [ "$(id -u)" -eq 0 ] && id -u greeter >/dev/null 2>&1; then
          chown greeter:greeter "$state_dir" || true
          chmod 0750 "$state_dir" || true
        fi

        if ! render_to_tmp "$src" "$ext" "$tmp_png"; then
          rm -f "$tmp_png"
          if [ "$origin" = "extra" ] && [ "''${#bundled_files[@]}" -gt 0 ]; then
            echo "noctalia-greeter-wallpaper: failed to render '$src'; falling back to bundled default" >&2
            cp --no-preserve=mode,ownership "''${bundled_files[0]}" "$tmp_png"
            target=0
            name="$(short_name "$(basename "''${bundled_files[0]}")")"
          else
            echo "noctalia-greeter-wallpaper: failed to render bundled wallpaper '$src'" >&2
            exit 1
          fi
        fi

        set_owner_and_mode "$tmp_png"
        mv -f "$tmp_png" "$wallpaper_dst"

        printf '%s\n' "$target" > "$idx_tmp"
        set_owner_and_mode "$idx_tmp"
        mv -f "$idx_tmp" "$state_index_file"

        printf '%s\n' "$name" > "$cur_tmp"
        set_owner_and_mode "$cur_tmp"
        mv -f "$cur_tmp" "$state_current_file"
      }

      case "$cmd" in
        status)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "noctalia-greeter-wallpaper: unexpected arguments for 'status'" >&2
            exit 2
          fi
          idx="$(read_index)"
          present="no"
          if [ -f "$wallpaper_dst" ]; then
            present="yes"
          fi
          printf 'Active greeter wallpaper: [%d] %s (%s) [staged: %s]\n' \
            "$idx" "''${names[idx]}" "''${origins[idx]}" "$present"
          printf 'Available wallpapers (%d):\n' "$count"
          for i in "''${!names[@]}"; do
            marker=" "
            if [ "$i" -eq "$idx" ]; then
              marker="*"
            fi
            printf '  %s [%d] %s (%s: %s)\n' "$marker" "$i" "''${names[i]}" "''${origins[i]}" "''${filenames[i]}"
          done
          ;;
        sync)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "noctalia-greeter-wallpaper: unexpected arguments for 'sync'" >&2
            exit 2
          fi
          idx="$(read_index)"
          apply_index "$idx"
          echo "noctalia-greeter-wallpaper: synced [$idx] ''${names[idx]} (''${origins[idx]})"
          ;;
        next)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "noctalia-greeter-wallpaper: unexpected arguments for 'next'" >&2
            exit 2
          fi
          idx="$(read_index)"
          next_idx=$(( (idx + 1) % count ))
          apply_index "$next_idx"
          echo "noctalia-greeter-wallpaper: staged next [$next_idx] ''${names[next_idx]} (''${origins[next_idx]})"
          ;;
        set)
          if [ "''${#pos[@]}" -ne 2 ]; then
            echo "noctalia-greeter-wallpaper: 'set' requires <name|index>" >&2
            exit 2
          fi
          arg="''${pos[1]}"
          match=""
          if [[ "$arg" =~ ^[0-9]+$ ]] && [ "$(( 10#$arg ))" -lt "$count" ]; then
            match="$(( 10#$arg ))"
          else
            for i in "''${!names[@]}"; do
              if [ "$arg" = "''${names[i]}" ] || [ "$arg" = "''${filenames[i]}" ]; then
                match="$i"
                break
              fi
            done
          fi
          if [ -z "$match" ]; then
            echo "noctalia-greeter-wallpaper: unknown wallpaper '$arg'" >&2
            echo "Available wallpapers:" >&2
            for i in "''${!names[@]}"; do
              printf '  [%d] %s (%s: %s)\n' "$i" "''${names[i]}" "''${origins[i]}" "''${filenames[i]}" >&2
            done
            exit 1
          fi
          apply_index "$match"
          echo "noctalia-greeter-wallpaper: staged [$match] ''${names[match]} (''${origins[match]})"
          ;;
        *)
          echo "noctalia-greeter-wallpaper: unknown command '$cmd'" >&2
          usage >&2
          exit 2
          ;;
      esac
    '';
  };
  greeterWallpaperCheck = pkgs.runCommand "noctalia-greeter-wallpaper-checked" {
    nativeBuildInputs = [ pkgs.file pkgs.gnugrep pkgs.diffutils pkgs.imagemagick ];
  } ''
    set -euo pipefail
    gw="${lib.getExe greeterWallpaper}"

    # 1. Verify all 5 bundled PNGs are 3840x2160 PNGs
    expected=(
      00-olo-neon.png
      01-noctalia-aurora.png
      02-noctalia-moonrise.png
      03-noctalia-orbit.png
      04-noctalia-tides.png
    )
    for f in "''${expected[@]}"; do
      test -f "${greeterWallpapers}/rendered/$f"
      info=$(file -b "${greeterWallpapers}/rendered/$f")
      echo "$f: $info"
      echo "$info" | grep -q "PNG image data, 3840 x 2160"
    done

    state="$TMPDIR/state"
    noextra="$TMPDIR/nonexistent-extra"

    # 2. Verify sync and 5-step wraparound cycling with bundled wallpapers only
    "$gw" sync --state-dir "$state" --extra-dir "$noextra"
    test "$(cat "$state/wallpaper-index")" = "0"
    test "$(cat "$state/wallpaper-current")" = "olo-neon"
    cmp -s "$state/wallpaper.png" "${greeterWallpapers}/rendered/00-olo-neon.png"

    for idx in 1 2 3 4; do
      "$gw" next --state-dir "$state" --extra-dir "$noextra"
      test "$(cat "$state/wallpaper-index")" = "$idx"
      cmp -s "$state/wallpaper.png" "${greeterWallpapers}/rendered/''${expected[$idx]}"
    done

    "$gw" next --state-dir "$state" --extra-dir "$noextra"
    test "$(cat "$state/wallpaper-index")" = "0"
    test "$(cat "$state/wallpaper-current")" = "olo-neon"
    cmp -s "$state/wallpaper.png" "${greeterWallpapers}/rendered/00-olo-neon.png"

    # 3. Verify deduplication when extra-dir has byte-identical bundled SVGs
    extra="$TMPDIR/extra"
    mkdir -p "$extra"
    cp --no-preserve=mode,ownership "${greeterWallpapers}/sources/"*.svg "$extra/"
    status_dedup=$("$gw" status --state-dir "$state" --extra-dir "$extra")
    echo "$status_dedup"
    echo "$status_dedup" | grep -q "Available wallpapers (5):"
    echo "$status_dedup" | grep -q "noctalia-aurora (bundled:"

    # 4. Verify edited SVG override + new SVG + new JPEG
    printf '<!-- edited -->\n' >> "$extra/noctalia-aurora.svg"
    cat > "$extra/custom-extra.svg" <<'EOF'
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1920 1080">
      <rect width="1920" height="1080" fill="#123456"/>
    </svg>
    EOF
    magick -size 64x36 xc:#112233 "$extra/custom-jpg.jpg"

    status_extra=$("$gw" status --state-dir "$state" --extra-dir "$extra")
    echo "$status_extra"
    echo "$status_extra" | grep -q "Available wallpapers (7):"
    echo "$status_extra" | grep -q "noctalia-aurora (extra:"

    "$gw" set noctalia-aurora --state-dir "$state" --extra-dir "$extra"
    file -b "$state/wallpaper.png" | grep -q "PNG image data, 3840 x 2160"
    ! cmp -s "$state/wallpaper.png" "${greeterWallpapers}/rendered/01-noctalia-aurora.png"

    "$gw" set custom-extra --state-dir "$state" --extra-dir "$extra"
    file -b "$state/wallpaper.png" | grep -q "PNG image data, 3840 x 2160"

    "$gw" set custom-jpg --state-dir "$state" --extra-dir "$extra"
    file -b "$state/wallpaper.png" | grep -q "PNG image data"

    # 5. Verify corrupt wallpaper-index recovers to 0 (olo-neon)
    printf 'garbage\n' > "$state/wallpaper-index"
    "$gw" sync --state-dir "$state" --extra-dir "$noextra"
    test "$(cat "$state/wallpaper-index")" = "0"
    test "$(cat "$state/wallpaper-current")" = "olo-neon"
    cmp -s "$state/wallpaper.png" "${greeterWallpapers}/rendered/00-olo-neon.png"

    touch "$out"
  '';
  # btop theme hook: Noctalia runs a post_hook on every re-apply (each wallpaper
  # rotation), and a btop reload undoes boxes toggled at run time.
  btopReload = pkgs.writeShellApplication {
    name = "noctalia-btop-reload";
    runtimeInputs = [ pkgs.procps pkgs.coreutils ];
    text = builtins.readFile ./btop-reload.sh;
  };
  btopReloadCheck = pkgs.runCommand "noctalia-btop-reload-checked" { } ''
    bash ${./test-btop-reload-hook.sh} ${./btop-reload.sh}
    touch $out
  '';
  suiteTools = pkgs.symlinkJoin {
    name = "noctalia-suite-tools";
    paths = [ shell umbriel greeter greeterWallpaper pkgs.foot pkgs.wl-clipboard pkgs.libnotify displayCycle killWindow agentOpen sgHolidaysUpdate gpuStatus rsyncStatus rcloneStatus ];
  };
  btopTemplate = pkgs.writeText "noctalia-btop.theme" ''
    # btop theme generated by noctalia (system-theme aware, multi-hue text & meters)

    theme[main_bg]="{{colors.surface.default.hex}}"
    theme[main_fg]="{{colors.on_surface.default.hex}}"
    theme[title]="{{colors.terminal_normal_blue.default.hex}}"
    theme[hi_fg]="{{colors.terminal_normal_magenta.default.hex}}"
    theme[selected_bg]="{{colors.hover.default.hex}}"
    theme[selected_fg]="{{colors.on_hover.default.hex}}"
    theme[inactive_fg]="{{colors.terminal_bright_black.default.hex}}"
    theme[graph_text]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[meter_bg]="{{colors.outline_variant.default.hex}}"
    theme[proc_misc]="{{colors.terminal_bright_magenta.default.hex}}"

    theme[cpu_box]="{{colors.terminal_normal_cyan.default.hex}}"
    theme[mem_box]="{{colors.terminal_normal_green.default.hex}}"
    theme[net_box]="{{colors.terminal_bright_magenta.default.hex}}"
    theme[proc_box]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[div_line]="{{colors.outline_variant.default.hex}}"

    theme[temp_start]="{{colors.terminal_normal_cyan.default.hex}}"
    theme[temp_mid]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[temp_end]="{{colors.terminal_normal_red.default.hex}}"

    theme[cpu_start]="{{colors.terminal_normal_green.default.hex}}"
    theme[cpu_mid]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[cpu_end]="{{colors.terminal_normal_red.default.hex}}"

    theme[free_start]="{{colors.terminal_normal_cyan.default.hex}}"
    theme[free_mid]="{{colors.terminal_normal_green.default.hex}}"
    theme[free_end]="{{colors.terminal_bright_green.default.hex}}"

    theme[cached_start]="{{colors.terminal_bright_magenta.default.hex}}"
    theme[cached_mid]="{{colors.terminal_normal_magenta.default.hex}}"
    theme[cached_end]="{{colors.terminal_normal_blue.default.hex}}"

    theme[available_start]="{{colors.terminal_normal_blue.default.hex}}"
    theme[available_mid]="{{colors.terminal_bright_blue.default.hex}}"
    theme[available_end]="{{colors.terminal_normal_cyan.default.hex}}"

    theme[used_start]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[used_mid]="{{colors.terminal_bright_red.default.hex}}"
    theme[used_end]="{{colors.error.default.hex}}"

    theme[download_start]="{{colors.terminal_normal_blue.default.hex}}"
    theme[download_mid]="{{colors.terminal_normal_cyan.default.hex}}"
    theme[download_end]="{{colors.terminal_normal_green.default.hex}}"

    theme[upload_start]="{{colors.terminal_bright_magenta.default.hex}}"
    theme[upload_mid]="{{colors.terminal_normal_magenta.default.hex}}"
    theme[upload_end]="{{colors.terminal_normal_red.default.hex}}"

    theme[process_start]="{{colors.terminal_normal_green.default.hex}}"
    theme[process_mid]="{{colors.terminal_normal_yellow.default.hex}}"
    theme[process_end]="{{colors.terminal_normal_red.default.hex}}"

    theme[proc_pause_bg]="{{colors.error.default.hex}}"
    theme[proc_follow_bg]="{{colors.tertiary.default.hex}}"
    theme[proc_banner_bg]="{{colors.primary.default.hex}}"
    theme[proc_banner_fg]="{{colors.on_primary.default.hex}}"
    theme[followed_bg]="{{colors.secondary.default.hex}}"
    theme[followed_fg]="{{colors.on_secondary.default.hex}}"
  '';
  btopThemeCheck = pkgs.runCommand "noctalia-btop-theme-checked" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    export HOME="$TMPDIR/home"
    export XDG_CONFIG_HOME="$TMPDIR/cfg"
    export XDG_STATE_HOME="$TMPDIR/state"
    mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME"
    ${lib.getExe shell} theme --theme-json ${theme.palette} --default-mode light -r ${btopTemplate}:"$TMPDIR/light.theme"
    ${lib.getExe shell} theme --theme-json ${theme.palette} --default-mode dark -r ${btopTemplate}:"$TMPDIR/dark.theme"
    python3 - "$TMPDIR/light.theme" "$TMPDIR/dark.theme" <<'PY'
import pathlib
import re
import sys

expected_keys = {
    "main_bg", "main_fg", "title", "hi_fg", "selected_bg", "selected_fg",
    "inactive_fg", "graph_text", "meter_bg", "proc_misc",
    "cpu_box", "mem_box", "net_box", "proc_box", "div_line",
    "temp_start", "temp_mid", "temp_end",
    "cpu_start", "cpu_mid", "cpu_end",
    "free_start", "free_mid", "free_end",
    "cached_start", "cached_mid", "cached_end",
    "available_start", "available_mid", "available_end",
    "used_start", "used_mid", "used_end",
    "download_start", "download_mid", "download_end",
    "upload_start", "upload_mid", "upload_end",
    "process_start", "process_mid", "process_end",
    "proc_pause_bg", "proc_follow_bg", "proc_banner_bg", "proc_banner_fg",
    "followed_bg", "followed_fg",
}

def rel_lum(hex_color):
    h = hex_color.lstrip("#")
    vals = [int(h[i:i+2], 16) / 255.0 for i in (0, 2, 4)]
    lin = [v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4 for v in vals]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]

def contrast(a, b):
    la, lb = rel_lum(a), rel_lum(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)

for mode, path_str in (("light", sys.argv[1]), ("dark", sys.argv[2])):
    text = pathlib.Path(path_str).read_text(encoding="utf-8")
    assert "{{" not in text, f"{mode}: unresolved template placeholder in {path_str}"
    parsed = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r'theme\[([a-z0-9_]+)\]="(#[0-9a-fA-F]{6})"', line)
        assert m, f"{mode}: unexpected line: {line!r}"
        key, val = m.group(1), m.group(2).lower()
        assert key not in parsed, f"{mode}: duplicate key {key}"
        parsed[key] = val

    assert set(parsed.keys()) == expected_keys, (
        f"{mode}: key mismatch missing={expected_keys - set(parsed.keys())} "
        f"extra={set(parsed.keys()) - expected_keys}"
    )

    bg = parsed["main_bg"]
    bg_lum = rel_lum(bg)
    if mode == "light":
        assert bg_lum > 0.7, f"light main_bg luminance {bg_lum:.3f} <= 0.7"
    else:
        assert bg_lum < 0.1, f"dark main_bg luminance {bg_lum:.3f} >= 0.1"

    text_roles = ("main_fg", "title", "hi_fg", "graph_text", "proc_misc", "inactive_fg")
    text_colors = [parsed[k] for k in text_roles]
    assert len(set(text_colors)) == len(text_roles), f"{mode}: text roles not distinct: {dict(zip(text_roles, text_colors))}"
    for role in text_roles:
        cr = contrast(parsed[role], bg)
        assert cr >= 4.5, f"{mode}: {role} ({parsed[role]}) contrast {cr:.2f} < 4.5 on {bg}"

    sel_cr = contrast(parsed["selected_fg"], parsed["selected_bg"])
    assert sel_cr >= 4.5, f"{mode}: selected_fg contrast {sel_cr:.2f} < 4.5"

    for fg_key, bg_key in (
        ("proc_banner_fg", "proc_pause_bg"),
        ("proc_banner_fg", "proc_follow_bg"),
        ("proc_banner_fg", "proc_banner_bg"),
        ("followed_fg", "followed_bg"),
    ):
        cr = contrast(parsed[fg_key], parsed[bg_key])
        assert cr >= 4.5, f"{mode}: {fg_key} on {bg_key} contrast {cr:.2f} < 4.5"

    gradients = ("temp", "cpu", "free", "cached", "available", "used", "download", "upload", "process")
    for grad in gradients:
        stops = [parsed[f"{grad}_{s}"] for s in ("start", "mid", "end")]
        assert len(set(stops)) >= 2, f"{mode}: gradient {grad} has fewer than 2 distinct stops: {stops}"
        for s_name, col in zip(("start", "mid", "end"), stops):
            cr = contrast(col, bg)
            assert cr >= 4.4, f"{mode}: {grad}_{s_name} ({col}) contrast {cr:.2f} < 4.4 on {bg}"
PY
    touch $out
  '';
  # Use the official Luciole template with the pinned shell.
  lucioleTemplate = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/noctalia-dev/noctalia/a5444b9a2c2bc7c1aed5c59298a268e45de14055/assets/templates/luciole/colors.toml";
    hash = "sha256-IBqEGxaZit1qZHEv7LzpTjpZ0ZndntYpLQasZSQ6J/g=";
  };
  kvantumTemplate = pkgs.writeText "noctalia-kvantum.kvconfig" ''
    [General]
    theme=KvOloNeon-{{ mode }}
  '';
  shellSettings = import ./settings.nix {
    themeName = theme.name;
    inherit (theme) wallpaper barAccents;
    kittyTemplate = "${shell.src}/assets/templates/kitty/kitty.conf";
    kittyReloadCommand = "${pkgs.procps}/bin/pkill -USR1 -x kitty || true; ${pkgs.procps}/bin/pkill -USR1 -x '[.]kitty-wrapped' || true";
    btopTemplate = toString btopTemplate;
    btopReloadCommand = lib.getExe btopReload;
    lucioleTemplate = toString lucioleTemplate;
    kvantumTemplate = toString kvantumTemplate;
    # Yazi re-reads its flavor when kitty reports a scheme change; the hook makes
    # every open Yazi rebuild its theme once the new palette is on disk.
    yaziTemplate = "${./yazi-flavor.toml}";
    yaziReloadCommand = "${pkgs.yazi}/bin/ya emit-to 0 app:theme >/dev/null 2>&1 || true";
    inherit barLogos;
    launcherIcon = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake-white.svg";
    lucioleIcon = "${luciole}/share/icons/hicolor/scalable/apps/dev.noctalia.luciole.svg";
    lucioleCommand = lib.getExe luciole;
    killWindowCommand = lib.getExe killWindow;
    ollamaToggleCommand = lib.getExe ollamaToggle;
    agentOpenCommand = lib.getExe agentOpen;
    openUrlCommand = lib.getExe' pkgs.xdg-utils "xdg-open";
    displayOrientationCommand = lib.getExe displayOrientation;
    launchGuardCommand = lib.getExe launchGuard;
    switchUserCommand = "${lib.getExe switchUser} switch";
  };
  shellConfig = toml.generate "noctalia-suite.toml" shellSettings;
  # The guest account (modules/guest.nix) has an empty password; its lock screen
  # (idle lock, Switch User) must take that, or the guest is locked out of their desktop.
  guestShellConfig = toml.generate "noctalia-suite-guest.toml"
    (lib.recursiveUpdate shellSettings { lockscreen.allow_empty_password = true; });
  configHome = pkgs.runCommand "noctalia-suite-config" { } ''
    mkdir -p $out/noctalia/palettes
    cp ${shellConfig} $out/noctalia/config.toml
    cp ${theme.palette} $out/noctalia/palettes/${theme.name}.json
  '';
  shellRunner = pkgs.writeShellApplication {
    name = "noctalia-suite-shell";
    runtimeInputs = [
      suiteTools pkgs.coreutils pkgs.ddcutil pkgs.brightnessctl
      pkgs.hyprpicker pkgs.zbar pkgs.qrencode pkgs.translate-shell pkgs.pulseaudio
    ];
    text = ''
      export NOCTALIA_CONFIG_HOME=${configHome}
      user_config_home="''${XDG_CONFIG_HOME:-$HOME/.config}/noctalia-suite"
      if [ -f "$user_config_home/noctalia/config.toml" ]; then
        export NOCTALIA_CONFIG_HOME="$user_config_home"
      fi
      export FONTCONFIG_FILE=${theme.fontConfig}
      export NOCTALIA_STATE_HOME="''${XDG_STATE_HOME:-$HOME/.local/state}/noctalia-suite"
      export NOCTALIA_DATA_HOME="''${XDG_DATA_HOME:-$HOME/.local/share}/noctalia-suite"
      exec noctalia
    '';
  };
  volumeStep = pkgs.writeShellApplication {
    name = "umbriel-volume-step";
    runtimeInputs = [ pkgs.util-linux pkgs.wireplumber ];
    text = ''
      # Serialize relative changes so a burst of wheel ticks keeps every step.
      exec flock "$XDG_RUNTIME_DIR/umbriel-volume.lock" \
        wpctl set-volume --limit 1.0 @DEFAULT_AUDIO_SINK@ "$1"
    '';
  };
  compositorConfig = toml.generate "umbriel-suite.toml" (import ./umbriel.nix {
    inherit lib pkgs;
    shellCommand = lib.getExe shellRunner;
    terminalCommand = "${lib.getExe pkgs.foot} --config=${theme.terminalConfig}";
    displayCycleCommand = lib.getExe displayCycle;
    stopRecordingCommand = lib.getExe stopRecording;
    screenshotSeriesCommand = lib.getExe screenshotSeries;
    killWindowCommand = lib.getExe killWindow;
    agentOpenCommand = lib.getExe agentOpen;
    lockCommand = lib.getExe lockAndBlank;
    kittyBlurCommand = lib.getExe kittyBlur;
    volumeStepCommand = lib.getExe volumeStep;
    inherit (theme) dark neon;
  });
  # Keep the suite defaults declarative and display preferences user-writable.
  # Includes are merged before this small entrypoint, in the order shown.
  userCompositorConfig = toml.generate "umbriel-user.toml" {
    include.files = [ compositorConfig ];
    include.optional.files = [ "~/.config/umbriel/noctalia-shaders.toml" "~/.config/umbriel/kitty-blur.toml" "~/.config/umbriel/outputs.toml" "~/.config/umbriel/display-mirror.toml" "~/.config/umbriel/overrides.toml" ];
  };
  userCompositorService = pkgs.writeText "umbriel-user-config.conf" ''
    [Service]
    ExecStart=
    ExecStart=${lib.getExe drmLauncher} ${lib.getExe umbriel} -c %h/.config/umbriel/config.toml
  '';
  greeterSettings = toml.generate "greeter-suite.toml" (import ./greeter-settings.nix {
    inherit theme;
    wallpaperPath = "/var/lib/noctalia-greeter/wallpaper.png";
  });
  validatedSuite = pkgs.runCommand "noctalia-suite-validated" { } ''
    test -f ${gpuSelectionCheck}
    test -f ${displayCycleCheck}
    test -f ${killWindowCheck}
    test -f ${launchGuardCheck}
    test -f ${switchUserCheck}
    test -f ${sgHolidaysUpdateCheck}
    test -f ${lunarCalendarCheck}
    test -f ${trayPinCheck}
    test -f ${gpuStatusCheck}
    test -f ${rsyncStatusCheck}
    test -f ${rsyncStatusPluginCheck}
    test -f ${rcloneStatusCheck}
    test -f ${rcloneStatusPluginCheck}
    test -f ${backupStatusPluginCheck}
    test -f ${pluginGlyphsCheck}
    test -f ${barIconsCheck}
    test -f ${pluginLintCheck}
    test -f ${alwaysOnPluginCheck}
    test -f ${btopThemeCheck}
    test -f ${btopReloadCheck}
    test -f ${greeterWallpaperCheck}
    export NOCTALIA_STATE_HOME="$TMPDIR/noctalia-suite-validation"
    export NOCTALIA_CONFIG_HOME=${configHome}
    ${lib.getExe shell} config validate ${shellConfig}
    ${lib.getExe shell} config validate ${guestShellConfig}
    ${lib.getExe umbriel} config validate -c ${compositorConfig}
    ${lib.getExe umbriel} config validate -c ${userCompositorConfig}
    ${lib.getExe pkgs.foot} --check-config --config=${theme.terminalConfig}
    touch $out
  '';
  suiteConfig = pkgs.runCommand "noctalia-suite-configs" { } ''
    mkdir -p $out/session
    cp ${shellConfig} $out/session/noctalia.toml
    cp ${compositorConfig} $out/session/umbriel.toml
    cp ${greeterSettings} $out/greeter.toml
    cp ${theme.palette} $out/${theme.name}.json
    cp ${theme.wallpaper} $out/wallpaper.png
  '';
  suiteSession = pkgs.writeShellApplication {
    name = "noctalia-suite-session";
    runtimeInputs = [ suiteTools pkgs.dbus pkgs.systemd ];
    text = ''
      test -f ${validatedSuite}
      if [ -n "''${WAYLAND_DISPLAY:-}" ] || [ -n "''${DISPLAY:-}" ]; then
        echo "Start Noctalia Suite from a TTY or login manager." >&2
        exit 1
      fi
      if [ ! -f /etc/noctalia-suite/session-enabled ]; then
        echo "Install the optional NixOS suite module first; it wires the session and portals." >&2
        exit 1
      fi
      # One desktop per user: umbriel.service is a unit of the user's one systemd
      # manager, so a second login of the same user (another VT's login screen)
      # goes back to the running desktop instead of starting a second Umbriel.
      if ! ${lib.getExe switchUser} guard; then
        exit 0
      fi
      unset HYPRLAND_INSTANCE_SIGNATURE SWAYSOCK NIRI_SOCKET UWSM_ID
      export XDG_CURRENT_DESKTOP=umbriel XDG_SESSION_DESKTOP=umbriel XDG_SESSION_TYPE=wayland
      # The host's graphical-session services may already be active (user lingering).
      # Stop only known conflicting services, and restore their previous active state.
      stopped=()
      restore_services() {
        for unit in "''${stopped[@]}"; do systemctl --user start "$unit" || true; done
      }
      trap restore_services EXIT
      for unit in ags.service swaync.service hypridle.service hyprpolkitagent.service; do
        if systemctl --user is-active --quiet "$unit"; then
          systemctl --user stop "$unit"
          stopped+=("$unit")
        fi
      done
      # The optional module sets umbriel.service's ExecStart to our config.
      # Upstream's launcher manages session targets and clears stale display
      # variables when the compositor exits.
      start-umbriel "$@"
    '';
  };
  sessionEntry = pkgs.runCommand "noctalia-suite-session-entry" {
    passthru.providedSessions = [ "noctalia-suite" ];
  } ''
    mkdir -p $out/share/wayland-sessions
    cat > $out/share/wayland-sessions/noctalia-suite.desktop <<EOF
    [Desktop Entry]
    Name=Noctalia Suite
    Comment=Umbriel with the native Noctalia desktop
    Exec=${lib.getExe suiteSession}
    Type=Application
    DesktopNames=umbriel
    EOF
  '';
in {
  inherit (theme) kittyPalettes;
  inherit umbrielShadersPlugin;
  inherit screenToolkitPlugin screenshotMenuPlugin;
  inherit kittyControlPlugin syncthingStatusCommand syncthingStatusPlugin screenRecorderPlugin suiteTools suiteSession suiteConfig validatedSuite greeterSettings greeterWallpapers greeterWallpaper greeterWallpaperCheck sessionEntry syncSettings syncSettingsCheck;
  inherit agentStatus agentOpen agentOpenCheck agentHooks agentStatusCheck gpuStatus gpuStatusCheck rsyncStatus rsyncStatusCheck rsyncStatusPluginCheck rcloneStatus rcloneStatusCheck rcloneStatusPluginCheck backupStatusPluginCheck pluginGlyphsCheck barIconsCheck pluginLintCheck displayCycle displayCycleCheck killWindow killWindowCheck launchGuard launchGuardCheck switchUser switchUserCheck switchUserVts sgHolidaysUpdate sgHolidaysUpdateCheck lunarCalendarCheck alwaysOnPluginCheck btopThemeCheck btopReload btopReloadCheck trayPinCheck;
  inherit umbriel greeter drmLauncher gpuSelectionCheck userCompositorConfig userCompositorService lockPowerTest trayDrawerTest;
  sessionCompositorConfig = compositorConfig;
  userShellConfig = shellConfig;
  inherit guestShellConfig;
  inherit theme;
}
