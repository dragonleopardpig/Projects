# thinky's own home: accounts, cloud sync, work projects and the Emacs setup
# in ~/Projects.  Only thinky imports this (flake.nix); home.nix is the shared
# desktop that every login user gets (hosts/M90aPro/user-chx.nix).
{ config, lib, pkgs, ... }:
{
  imports = [
    ./modules/scramble-sync-home.nix
    ./modules/gdrive-sync-home.nix
    ./modules/protondrive-sync-home.nix
  ];

  programs.git.settings.user.name = "dragonleopardpig";
  programs.git.settings.user.email = "dragonleopardpig@gmail.com";

  # trident-optics: its window says it is "trident" (Qt's desktop file name), and the desktop
  # portal looks for trident.desktop to register it -- without one, every start warned "Could
  # not register app ID: App info not found for 'trident'". Launched in its devenv, as the
  # `trident-ui` script runs there (xcb; see trident-optics/devenv.nix).
  xdg.desktopEntries.trident = {
    name = "trident";
    genericName = "Optics design and simulation";
    # (bash by its full path: the portal's own PATH has none, and an entry whose program it
    # cannot find is no entry to it -- "App info not found" still)
    exec = ''${pkgs.bash}/bin/bash -lc "cd /home/thinky/Projects/trident-optics && exec direnv exec . trident-ui"'';
    # (trident's own logo, square and still -- the ribbon's moving one: trident.ui.ribbon_logo)
    icon = "/home/thinky/Projects/trident-optics/src/trident/ui/logo/trident_icon.svg";
    comment = "trident-optics: optical design, simulation and fabrication workbenches";
    categories = [ "Science" "Physics" "Engineering" ];
    terminal = false;
    settings.StartupWMClass = "trident";
  };

  # KrakenOS: its Qt shell names every window "kraken" (Kraken-Optical-Simulator bugs/1377) and its devenv's
  # `kraken-ui` starts it on X11, because VTK's render window is X11 (bugs/0856): x11-run gives
  # it the on-demand X server, as the desktop has no Xwayland.
  xdg.desktopEntries.kraken = {
    name = "KrakenOS";
    genericName = "Optical simulator";
    exec = ''${pkgs.x11-run}/bin/x11-run ${pkgs.bash}/bin/bash -lc "cd /home/thinky/Projects/Kraken-Optical-Simulator && exec direnv exec . kraken-ui"'';
    icon = "applications-science";
    comment = "KrakenOS optical simulator (Qt interface)";
    categories = [ "Science" "Physics" "Engineering" ];
    terminal = false;
    settings.StartupWMClass = "kraken";
  };

  # FileLuSync auto-updater tool
  home.file.".local/bin/filelu-update" = {
    source = ./scripts/filelu-update.sh;
    executable = true;
    force = true;
  };

  # FileLuSync window toggle & focus helper
  home.file.".local/bin/filelu-toggle" = {
    source = ./scripts/filelu-toggle.sh;
    executable = true;
    force = true;
  };

  # FileLuSync menu action trigger helper
  home.file.".local/bin/filelu-action" = {
    source = ./scripts/filelu-action.py;
    executable = true;
    force = true;
  };

  # FileLuSync status & transfer information monitor
  home.file.".local/bin/filelu-sync-status" = {
    source = ./scripts/filelu-sync-status.py;
    executable = true;
    force = true;
  };

  # FileLuSync runner: unpacked in ~/.local/opt/filelusync, executed in FHS with zstd
  home.file.".local/bin/filelusync" = {
    executable = true;
    text = ''
      #!/usr/bin/env bash
      set -eu

      APP_DIR="$HOME/.local/opt/filelusync"
      ZIP_PATH="$HOME/Downloads/filelusync_5.0.0.zip"

      # If an uninstalled update zip exists in Downloads, or if FileLuSync is not installed, run updater first
      if ls "$HOME/Downloads"/filelusync*.zip 2>/dev/null | grep -vq "\.installed$" || [ ! -f "$APP_DIR/FileLuSync.bin" ]; then
        "$HOME/.local/bin/filelu-update" || true
      fi

      if [ ! -f "$APP_DIR/FileLuSync.bin" ]; then
        mkdir -p "$APP_DIR"
        if [ -f "$ZIP_PATH" ]; then
          ${pkgs.unzip}/bin/unzip -q -o "$ZIP_PATH" -d "$APP_DIR"
          if [ -d "$APP_DIR/filelusync_5.0.0" ]; then
            mv "$APP_DIR"/filelusync_5.0.0/* "$APP_DIR"/
            rmdir "$APP_DIR/filelusync_5.0.0" 2>/dev/null || true
          fi
        fi
        chmod +x "$APP_DIR/FileLuSync.bin" 2>/dev/null || true
      fi

      # If FileLuSync is already running, toggle/bring its window to current workspace
      if pgrep -f "FileLuSync\.bin" >/dev/null 2>&1 || hyprctl clients 2>/dev/null | grep -q "class: FileLuSync"; then
        exec "$HOME/.local/bin/filelu-toggle"
      fi

      BIN_TO_RUN="$APP_DIR/FileLuSync.bin"
      if [ -x "$APP_DIR/app/FileLuSync.bin" ]; then
        BIN_TO_RUN="$APP_DIR/app/FileLuSync.bin"
      fi

      exec fhs -c 'export LD_LIBRARY_PATH="${pkgs.zstd.out}/lib:''${LD_LIBRARY_PATH:-}"; exec "$@"' _ "$BIN_TO_RUN" "$@"
    '';
  };

  # FileLu Cloud FUSE mount wrapper using bundled rclone backend
  home.file.".local/bin/filelu-mount" = {
    executable = true;
    text = ''
      #!/usr/bin/env bash
      set -eu

      CONF="$HOME/.FileLuSync/rcfslu.conf"
      BIN="$HOME/.local/opt/filelusync/filelu-rclone"
      MNT="$HOME/FileLu"

      if [ ! -f "$CONF" ] || [ ! -x "$BIN" ]; then
        echo "FileLu configuration or rclone binary not found." >&2
        exit 1
      fi

      REMOTE="$("$BIN" listremotes --config "$CONF" 2>/dev/null | head -n 1)"
      if [ -z "$REMOTE" ]; then
        echo "No remote found in $CONF" >&2
        exit 1
      fi

      # Clear any stale mount before starting
      /run/wrappers/bin/fusermount3 -u -z "$MNT" 2>/dev/null || true
      mkdir -p "$MNT"

      # Ensure the GTK cloud bookmark exists
      grep -q "file://$MNT FileLu" "$HOME/.config/gtk-3.0/bookmarks" 2>/dev/null || echo "file://$MNT FileLu" >> "$HOME/.config/gtk-3.0/bookmarks"

      exec "$BIN" mount "$REMOTE" "$MNT" \
        --config "$CONF" \
        --vfs-cache-mode=full \
        --vfs-cache-max-size=10G \
        --vfs-cache-max-age=24h \
        --umask=077 \
        --dir-cache-time=1m \
        --disable-http2 \
        --contimeout=10s \
        --timeout=30s \
        --low-level-retries=2
    '';
  };

  systemd.user.paths.filelu-update = {
    Unit = {
      Description = "Watch ~/Downloads for FileLuSync updates";
    };
    Path = {
      PathModified = "%h/Downloads/filelusync_amd.zip";
      Unit = "filelu-update.service";
    };
  };

  systemd.user.services.filelu-update = {
    Unit = {
      Description = "Automatically update FileLuSync when a new release is downloaded";
      After = [ "network.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "filelu-auto-update-trigger" ''
        sleep 2
        ${config.home.homeDirectory}/.local/bin/filelu-update
      ''}";
    };
  };

  systemd.user.services.filelu-mount = {
    Unit = {
      Description = "FileLu Cloud FUSE mount for file-manager access";
      Wants = [ "network-online.target" ];
      After = [ "graphical-session.target" "network-online.target" ];
      ConditionPathExists = "${config.home.homeDirectory}/.FileLuSync/rcfslu.conf";
    };
    Service = {
      Type = "notify";
      ExecStart = "${config.home.homeDirectory}/.local/bin/filelu-mount";
      ExecStop = "/run/wrappers/bin/fusermount3 -u -z '${config.home.homeDirectory}/FileLu'";
      Restart = "on-failure";
      RestartSec = 30;
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
  };

  xdg.desktopEntries.filelu-update = {
    name = "Update FileLuSync";
    exec = "/home/thinky/.local/bin/filelu-update --download";
    icon = "filelusync";
    comment = "Check and install latest FileLuSync update";
    categories = [ "Utility" "Network" ];
    terminal = false;
  };

  xdg.desktopEntries.filelusync = {
    name = "FileLuSync";
    exec = "/home/thinky/.local/bin/filelusync";
    icon = "filelusync";
    comment = "FileLu Cloud Storage & Sync Client";
    categories = [ "Utility" "Network" ];
    terminal = false;
  };

  # MEGAcmd runner: extracted from deb and run natively with FUSE support via nix-ld
  home.file.".local/bin/mega-runner" = {
    executable = true;
    force = true;
    text = ''
      #!/usr/bin/env bash
      cmd_name="$(basename "$0")"
      DEB_PATH="$HOME/Downloads/megacmd-Debian_13_amd64.deb"
      APP_DIR="$HOME/.local/opt/megacmd"

      if [ ! -d "$APP_DIR/usr/bin" ] && [ -f "$DEB_PATH" ]; then
        mkdir -p "$APP_DIR"
        ${pkgs.dpkg}/bin/dpkg -x "$DEB_PATH" "$APP_DIR"
        find "$APP_DIR/usr/bin" -type f -exec sed -i '1s|^#!/bin/bash|#!/usr/bin/env bash|' {} + 2>/dev/null || true
      fi

      if [ -z "''${NIX_LD_LIBRARY_PATH:-}" ] && [ -d /run/current-system/sw/share/nix-ld/lib ]; then
        export NIX_LD_LIBRARY_PATH=/run/current-system/sw/share/nix-ld/lib
      fi

      export PATH="$APP_DIR/usr/bin:/run/wrappers/bin:$PATH"
      export LD_LIBRARY_PATH="${pkgs.fuse2-legacy.out}/lib:${pkgs.fuse3.out}/lib:$APP_DIR/opt/megacmd/lib:''${LD_LIBRARY_PATH:-}"

      if [ "$cmd_name" = "mega-runner" ]; then
        cmd="$1"
        shift
        exec "$APP_DIR/usr/bin/$cmd" "$@"
      else
        exec "$APP_DIR/usr/bin/$cmd_name" "$@"
      fi
    '';
  };

  systemd.user.services.mega-cmd = {
    Unit = {
      Description = "MEGAcmd Background Server and FUSE Mount";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Type = "simple";
      Environment = [
        "NIX_LD_LIBRARY_PATH=/run/current-system/sw/share/nix-ld/lib"
      ];
      ExecStart = "${config.home.homeDirectory}/.local/bin/mega-runner mega-cmd-server";
      Restart = "on-failure";
      RestartSec = 10;
    };
  };

  home.activation.megaCmdLinks = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    for cmd in mega-cmd mega-exec mega-login mega-logout mega-whoami mega-ls mega-fuse-add mega-fuse-show mega-fuse-remove mega-fuse-enable mega-fuse-disable mega-sync mega-webdav mega-help; do
      ln -sf "$HOME/.local/bin/mega-runner" "$HOME/.local/bin/$cmd"
    done
  '';

  # Standalone Emacs thin loaders pointing at ~/Projects/emacs/.
  # Customize writes to ~/.emacs.d/custom.el so these symlinks never get mutated.
  home.file.".emacs.d/early-init.el" = {
    force = true;
    text = ''
      ;;; early-init.el --- generated by NixOS/home.nix -*- lexical-binding: t; -*-
      (let ((f (expand-file-name "~/Projects/emacs/early-init.el")))
        (when (file-readable-p f)
          (load f nil 'nomessage)))
    '';
  };
  home.file.".emacs.d/init.el" = {
    force = true;
    text = ''
      ;;; init.el --- generated by NixOS/home.nix -*- lexical-binding: t; -*-
      (let ((f (expand-file-name "~/Projects/emacs/init.el")))
        (when (file-readable-p f)
          (load f nil 'nomessage)))
    '';
  };

  # One-shot clean-machine bootstrap for the standalone Emacs setup.
  # Clones external Lisp repos not packaged in nixpkgs (lsp-bridge, flymake-bridge).
  home.file.".local/bin/emacs-bootstrap" = {
    executable = true;
    text = ''
      #!/usr/bin/env bash
      set -euo pipefail
      git=${pkgs.git}/bin/git
      proj="$HOME/Projects"

      clone_if_missing() {  # $1 = dir under ~/Projects, $2 = git URL
        if [ ! -e "$proj/$1/.git" ]; then
          echo "emacs-bootstrap: cloning $1 …"
          "$git" clone "$2" "$proj/$1"
        else
          echo "emacs-bootstrap: $1 already present, skipping"
        fi
      }
      clone_if_missing flymake-bridge git@github.com:dragonleopardpig/flymake-bridge.git
      clone_if_missing lsp-bridge     git@github.com:dragonleopardpig/lsp-bridge.git

      if [ ! -e "$HOME/.emacs.d/modules/emacs-minder/lib/libemacs_minder.so" ] && [ -f "$proj/emacs-minder/flake.nix" ]; then
        echo "emacs-bootstrap: building emacs-minder module …"
        mkdir -p "$HOME/.emacs.d/modules"
        nix build "$proj/emacs-minder" -o "$HOME/.emacs.d/modules/emacs-minder"
      fi

      echo "emacs-bootstrap: done."
    '';
  };
}
