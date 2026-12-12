# GRUB2 graphical theme module based on inputs.grub2-themes (vinceliuice/grub2-themes).
#
# Replaces the upstream flake module so we can:
#   1. Pass an ordered list of UEFI GOP modes (highest native resolution first)
#      instead of a single mode that firmware may omit and fall back from.
#   2. Copy only the .pf2 fonts actually referenced by the active theme.txt,
#      avoiding ~15 MiB of unused unifont rasterization at boot.
#   3. Draw the menu in DejaVu Sans Bold (boldMenuFont): GRUB fonts are 1-bit,
#      without anti-aliasing, so the theme's thin Regular face looks jagged.
#   4. Bundle all selected theme wallpapers into /boot/theme/backgrounds/ and
#      cycle /boot/theme/background.jpg once per boot via systemd, keeping
#      grub.cfg static and compatible with FAT32 /boot and impermanence.
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.custom.grubTheme;
  src = inputs.grub2-themes;

  assetTypeMap = {
    "1080p" = "1080p";
    "ultrawide" = "1080p";
    "2k" = "2k";
    "ultrawide2k" = "2k";
    "4k" = "4k";
  };
  assetType = assetTypeMap.${cfg.screen};

  fontFilesMap = {
    "1080p" = [ "dejavu_sans_16.pf2" "terminus-14.pf2" ];
    "2k" = [ "dejavu_sans_24.pf2" "terminus-18.pf2" ];
    "4k" = [ "dejavu_sans_32.pf2" "terminus-18.pf2" ];
  };
  # GRUB draws text without anti-aliasing: grub-mkfont stores every glyph as a
  # 1-bit bitmap, so thin curves show stair-steps at any resolution.  Bold
  # strokes at half the row height (theme item_height 36/56/80) hide them
  # (USER 2026-12-12: "text are not smooth stroke").
  themeFontSize = { "1080p" = 16; "2k" = 24; "4k" = 32; }.${assetType};
  menuFontSize = toString { "1080p" = 18; "2k" = 28; "4k" = 40; }.${assetType};
  menuFontName = "DejaVu Sans Bold ${menuFontSize}";
  menuFontFile = "dejavu_sans_bold_${menuFontSize}.pf2";

  fontFiles =
    if cfg.boldMenuFont
    then lib.filter (f: !lib.hasPrefix "dejavu_sans_" f) fontFilesMap.${assetType}
    else fontFilesMap.${assetType};

  pad2 = n: if n < 10 then "0${toString n}" else toString n;

  builtinCount = builtins.length cfg.wallpapers;
  builtinWallpaperCmds = lib.imap0 (i: name:
    let
      dst = "${pad2 i}-${name}.jpg";
    in ''
      cp --no-preserve=mode,ownership \
        ${lib.escapeShellArg "${src}/backgrounds/${cfg.screen}/background-${name}.jpg"} \
        "$out/backgrounds/"${lib.escapeShellArg dst}
    ''
  ) cfg.wallpapers;

  extraNames = builtins.sort builtins.lessThan (builtins.attrNames cfg.extraWallpapers);
  extraWallpaperCmds = lib.imap0 (i: name:
    let
      dst = "${pad2 (builtinCount + i)}-${name}.jpg";
    in ''
      magick ${lib.escapeShellArg (toString cfg.extraWallpapers.${name})} \
        -auto-orient -interlace none -quality 92 \
        "$out/backgrounds/"${lib.escapeShellArg dst}
    ''
  ) extraNames;

  grubThemePkg = pkgs.runCommand "grub2-theme-${cfg.screen}" {
    nativeBuildInputs = lib.optional (cfg.extraWallpapers != { }) pkgs.imagemagick
      ++ lib.optional cfg.boldMenuFont pkgs.grub2;
  } ''
    mkdir -p "$out/backgrounds"

    cp --no-preserve=mode,ownership \
      ${lib.escapeShellArg "${src}/config/theme-${cfg.screen}.txt"} \
      "$out/theme.txt"
    ${lib.optionalString (!cfg.footer) ''
      sed -i ':again;$!N;$!b again; s/\+ image {[^}]*}//g' "$out/theme.txt"
    ''}

    ${lib.optionalString cfg.boldMenuFont ''
      grub-mkfont -s ${menuFontSize} -o "$out/${menuFontFile}" \
        ${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans-Bold.ttf
      # theme.txt names fonts by the name stored in the .pf2
      grep -q ${lib.escapeShellArg menuFontName} "$out/${menuFontFile}"
      sed -i 's/"DejaVu Sans Regular ${toString themeFontSize}"/"${menuFontName}"/g' "$out/theme.txt"
      if grep -n 'DejaVu Sans Regular' "$out/theme.txt"; then
        echo "theme.txt still asks for a font that is not bundled" >&2
        exit 1
      fi
    ''}

    ${lib.concatMapStringsSep "\n" (font: ''
      cp --no-preserve=mode,ownership \
        ${lib.escapeShellArg "${src}/common/${font}"} \
        "$out/"${lib.escapeShellArg font}
    '') fontFiles}

    cp -r --no-preserve=mode,ownership \
      ${lib.escapeShellArg "${src}/assets/assets-${cfg.icon}/icons-${assetType}"} \
      "$out/icons"
    cp --no-preserve=mode,ownership \
      ${lib.escapeShellArg "${src}/assets/assets-select/select-${assetType}"}/select_*.png \
      "$out/"
    cp --no-preserve=mode,ownership \
      ${lib.escapeShellArg "${src}/assets/info-${assetType}.png"} \
      "$out/info.png"

    ${lib.concatStringsSep "\n" builtinWallpaperCmds}
    ${lib.concatStringsSep "\n" extraWallpaperCmds}

    first_bg=$(find "$out/backgrounds" -maxdepth 1 -type f | LC_ALL=C sort | head -n 1)
    test -n "$first_bg"
    cp --no-preserve=mode,ownership "$first_bg" "$out/background.jpg"
  '';

  grubWallpaperBin = pkgs.writeShellApplication {
    name = "grub-wallpaper";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.diffutils ];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: grub-wallpaper [COMMAND] [--boot-dir DIR]

      Manage the active GRUB theme wallpaper stored under DIR/theme/backgrounds.

      Commands:
        status              Show the staged wallpaper and list available options (default)
        next                Advance to the next wallpaper for the next boot
        sync                Re-copy the currently indexed wallpaper to background.jpg
        set <name|index>    Select a specific wallpaper by short name, filename, or index
      EOF
      }

      boot_dir="/boot"
      pos=()
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --boot-dir)
            if [ "$#" -lt 2 ]; then
              echo "grub-wallpaper: --boot-dir requires an argument" >&2
              exit 2
            fi
            boot_dir="$2"
            shift 2
            ;;
          --boot-dir=*)
            boot_dir="''${1#--boot-dir=}"
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          -*)
            echo "grub-wallpaper: unknown option '$1'" >&2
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

      theme_dir="$boot_dir/theme"
      bg_dir="$theme_dir/backgrounds"
      state_file="$boot_dir/grub/wallpaper-index"

      if [ ! -d "$bg_dir" ]; then
        echo "grub-wallpaper: missing backgrounds directory: $bg_dir" >&2
        exit 1
      fi

      mapfile -d "" -t files < <(
        find "$bg_dir" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' \) -printf '%f\0' \
          | LC_ALL=C sort -z
      )
      count="''${#files[@]}"
      if [ "$count" -eq 0 ]; then
        echo "grub-wallpaper: no wallpapers found in $bg_dir" >&2
        exit 1
      fi

      short_name() {
        local f="$1"
        local base="''${f%.*}"
        if [[ "$base" =~ ^[0-9]+-(.+)$ ]]; then
          printf '%s\n' "''${BASH_REMATCH[1]}"
        else
          printf '%s\n' "$base"
        fi
      }

      read_index() {
        local raw=""
        if [ -f "$state_file" ]; then
          IFS= read -r raw < "$state_file" || true
          raw="''${raw//[[:space:]]/}"
        fi
        if [[ "$raw" =~ ^[0-9]+$ ]]; then
          printf '%d\n' "$(( 10#$raw % count ))"
        else
          printf '0\n'
        fi
      }

      # FAT32 (/boot) uses fmask=0077,dmask=0077 and rejects chmod/chown, so use
      # --no-preserve=mode,ownership and atomic mv within the same directory.
      apply_index() {
        local target="$1"
        local file="''${files[$target]}"
        local src="$bg_dir/$file"
        local bg_dst="$theme_dir/background.jpg"
        local bg_tmp="$theme_dir/background.jpg.tmp"
        local state_dir
        state_dir="$(dirname "$state_file")"
        local state_tmp="$state_file.tmp"

        mkdir -p "$state_dir"
        cp --no-preserve=mode,ownership "$src" "$bg_tmp"
        mv -f "$bg_tmp" "$bg_dst"
        printf '%s\n' "$target" > "$state_tmp"
        mv -f "$state_tmp" "$state_file"
      }

      case "$cmd" in
        status)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "grub-wallpaper: unexpected arguments for 'status'" >&2
            exit 2
          fi
          idx="$(read_index)"
          staged_file="''${files[$idx]}"
          staged_name="$(short_name "$staged_file")"
          in_sync="no"
          if [ -f "$theme_dir/background.jpg" ] && cmp -s "$theme_dir/background.jpg" "$bg_dir/$staged_file"; then
            in_sync="yes"
          fi
          printf 'Staged for next boot: [%d] %s (%s) [in-sync: %s]\n' \
            "$idx" "$staged_name" "$staged_file" "$in_sync"
          printf 'Available wallpapers (%d):\n' "$count"
          for i in "''${!files[@]}"; do
            marker=" "
            if [ "$i" -eq "$idx" ]; then
              marker="*"
            fi
            printf '  %s [%d] %s (%s)\n' "$marker" "$i" "$(short_name "''${files[$i]}")" "''${files[$i]}"
          done
          ;;
        sync)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "grub-wallpaper: unexpected arguments for 'sync'" >&2
            exit 2
          fi
          idx="$(read_index)"
          apply_index "$idx"
          echo "grub-wallpaper: synced [$idx] $(short_name "''${files[$idx]}") (''${files[$idx]})"
          ;;
        next)
          if [ "''${#pos[@]}" -gt 1 ]; then
            echo "grub-wallpaper: unexpected arguments for 'next'" >&2
            exit 2
          fi
          idx="$(read_index)"
          next_idx=$(( (idx + 1) % count ))
          apply_index "$next_idx"
          echo "grub-wallpaper: staged next [$next_idx] $(short_name "''${files[$next_idx]}") (''${files[$next_idx]})"
          ;;
        set)
          if [ "''${#pos[@]}" -ne 2 ]; then
            echo "grub-wallpaper: 'set' requires <name|index>" >&2
            exit 2
          fi
          arg="''${pos[1]}"
          match=""
          if [[ "$arg" =~ ^[0-9]+$ ]] && [ "$(( 10#$arg ))" -lt "$count" ]; then
            match="$(( 10#$arg ))"
          else
            for i in "''${!files[@]}"; do
              f="''${files[$i]}"
              s="$(short_name "$f")"
              if [ "$arg" = "$f" ] || [ "$arg" = "$s" ]; then
                match="$i"
                break
              fi
            done
          fi
          if [ -z "$match" ]; then
            echo "grub-wallpaper: unknown wallpaper '$arg'" >&2
            echo "Available wallpapers:" >&2
            for i in "''${!files[@]}"; do
              printf '  [%d] %s (%s)\n' "$i" "$(short_name "''${files[$i]}")" "''${files[$i]}" >&2
            done
            exit 1
          fi
          apply_index "$match"
          echo "grub-wallpaper: staged [$match] $(short_name "''${files[$match]}") (''${files[$match]})"
          ;;
        *)
          echo "grub-wallpaper: unknown command '$cmd'" >&2
          usage >&2
          exit 2
          ;;
      esac
    '';
  };

  bootPaths =
    if config.boot.loader.grub.mirroredBoots != [ ]
    then lib.unique (map (b: b.path) config.boot.loader.grub.mirroredBoots)
    else [ "/boot" ];
in
{
  options.custom.grubTheme = {
    enable = lib.mkEnableOption "vinceliuice/grub2-themes with multi-resolution UEFI gfxmode and per-boot wallpaper cycling";

    screen = lib.mkOption {
      type = lib.types.enum [ "1080p" "2k" "4k" "ultrawide" "ultrawide2k" ];
      default = "2k";
      description = "Theme layout and background resolution variant.";
    };

    icon = lib.mkOption {
      type = lib.types.enum [ "color" "white" "whitesur" ];
      default = "white";
      description = "GRUB menu icon variant.";
    };

    footer = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to include the bottom key-hint footer image.";
    };

    wallpapers = lib.mkOption {
      type = lib.types.listOf (lib.types.enum [ "stylish" "tela" "vimix" "whitesur" ]);
      default = [ "stylish" "tela" "vimix" "whitesur" ];
      description = "Ordered list of built-in vinceliuice/grub2-themes wallpapers to bundle.";
    };

    extraWallpapers = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Additional custom wallpapers keyed by short name, converted to baseline JPEGs.";
    };

    boldMenuFont = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Draw the menu entries and the countdown in DejaVu Sans Bold at half the
        row height instead of the theme's thin DejaVu Sans Regular.  GRUB fonts
        are 1-bit (no anti-aliasing), so thin curves look stair-stepped.
      '';
    };

    gfxmodeEfi = lib.mkOption {
      type = lib.types.str;
      default = "3840x2160,3440x1440,2880x1800,2560x1600,2560x1440,2560x1080,1920x1200,1920x1080,auto";
      description = "Ordered list of UEFI GOP video modes passed to GRUB gfxmode.";
    };

    gfxmodeBios = lib.mkOption {
      type = lib.types.str;
      default = "2560x1440,1920x1080,auto";
      description = "Ordered list of legacy BIOS VBE video modes passed to GRUB gfxmode.";
    };

    cycleOnBoot = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Advance the GRUB wallpaper index once on each boot for the following boot.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.wallpapers != [ ] || cfg.extraWallpapers != { };
        message = "custom.grubTheme requires at least one wallpaper in 'wallpapers' or 'extraWallpapers'.";
      }
    ];

    environment.systemPackages = [ grubWallpaperBin ];

    boot.loader.grub = {
      theme = grubThemePkg;
      splashImage = null;
      gfxmodeEfi = cfg.gfxmodeEfi;
      gfxmodeBios = cfg.gfxmodeBios;
      extraInstallCommands = lib.concatMapStringsSep "\n" (p: ''
        if [ -d ${lib.escapeShellArg "${p}/theme/backgrounds"} ]; then
          ${grubWallpaperBin}/bin/grub-wallpaper sync --boot-dir ${lib.escapeShellArg p}
        fi
      '') bootPaths;
    };

    systemd.services.grub-wallpaper-cycle = lib.mkIf cfg.cycleOnBoot {
      description = "Cycle GRUB boot menu wallpaper for the next boot";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];
      restartIfChanged = false;
      stopIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "grub-wallpaper-cycle" ''
          set -eu
          ${lib.concatMapStringsSep "\n" (p: ''
            if [ -d ${lib.escapeShellArg "${p}/theme/backgrounds"} ]; then
              ${grubWallpaperBin}/bin/grub-wallpaper next --boot-dir ${lib.escapeShellArg p}
            fi
          '') bootPaths}
        '';
      };
    };
  };
}
