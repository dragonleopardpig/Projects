{ pkgs }:
let
  neon = "#FF149E";
  dark = {
    # Filled controls use Olo-inspired teal with dark, high-contrast text.
    # Magenta is a separate decorative accent for outlines and curves.
    primary = "#00F5C8"; on_primary = "#00251F";
    secondary = "#77F9E0"; on_secondary = "#032C25";
    tertiary = "#61E8FF"; on_tertiary = "#002932";
    error = "#FF6B87"; on_error = "#370018";
    surface = "#080D19"; on_surface = "#E9FFF8";
    surface_container = "#121C2E"; on_surface_variant = "#A6BDC9";
    outline_variant = "#2A4757"; shadow = "#00040B";
    hover = "#164A43"; on_hover = "#C8FFF0";
    terminal = {
      background = "#080D19"; foreground = "#E9FFF8";
      cursor = "#00F5C8"; cursor_text = "#080D19";
      selection_bg = "#164A43"; selection_fg = "#E9FFF8";
      normal = {
        black = "#142033"; red = "#FF6B87"; green = "#00F5C8"; yellow = "#F6DF82";
        blue = "#73B7FF"; magenta = "#FF24AE"; cyan = "#61E8FF"; white = "#CBDFE7";
      };
      bright = {
        black = "#65808F"; red = "#FF9CAE"; green = "#7AFFDE"; yellow = "#FFF0B3";
        blue = "#A5D1FF"; magenta = "#FF8DDB"; cyan = "#A3F3FF"; white = "#FFF3FC";
      };
    };
  };
  light = dark // {
    primary = "#007B65"; on_primary = "#F1FFFA";
    secondary = "#006B60"; on_secondary = "#F1FFFA";
    tertiary = "#006A80"; on_tertiary = "#F1FFFA";
    error = "#B7274B"; on_error = "#FFFFFF";
    surface = "#EDF9F5"; on_surface = "#102B2B";
    surface_container = "#DDEEE8"; on_surface_variant = "#405F5B";
    outline_variant = "#90B4AA"; shadow = "#A1C6BD";
    hover = "#BDEBDF"; on_hover = "#123E35";
    terminal = dark.terminal // {
      # Frosted pearl-white canvas harmonized with Noctalia's #EDF9F5 glass surface
      # (same cool hue lane, half the green cast, higher luminance for clarity under
      # translucency) with deep midnight-slate ink and vivid daylight-jewel ANSI hues.
      background = "#F4FAF8"; foreground = "#13262E";
      cursor = "#007B65"; cursor_text = "#FFFFFF";
      selection_bg = "#B6E7DB"; selection_fg = "#0E2428";
      normal = {
        black = "#233844"; red = "#C81E32"; green = "#127A43"; yellow = "#965700";
        blue = "#2450C8"; magenta = "#B21286"; cyan = "#007182"; white = "#445E6A";
      };
      bright = {
        black = "#58707B"; red = "#D92B2B"; green = "#098345"; yellow = "#A85F00";
        blue = "#2E5DF0"; magenta = "#9F1DB8"; cyan = "#007E8F"; white = "#0E1F28";
      };
    };
  };
  stripHash = pkgs.lib.removePrefix "#";
in {
  name = "OLO-Neon";
  inherit dark light neon;
  # Each pair gives the dark-shell and light-shell colours in that order.
  barAccents = {
    apricot = "#F2995A/#684227";
    brightVermilion = "#FF8142/#6E371C";
    darkOrange = "#FF8800/#6E3A00";
    amber = "#FFB300/#6E4D00";
    schoolBusYellow = "#F9DC05/#6B5F02";
    neonYellowGreen = "#CCFF00/#586E00";
    neonLime = "#7CFF2B/#356E12";
    neonGreen = "#1EFF6E/#0D6E2F";
    aquamarine = "#00FFC8/#006E56";
    electricBlue = "#00ECFF/#00656E";
    brightDodgerBlue = "#4DA9FF/#21496E";
    periwinkle = "#8A9FFF/#3B446E";
    brightViolet = "#AD94FF/#4A406E";
    brightPurple = "#D681FE/#5C376D";
    brightMagenta = "#FF63FC/#6E2B6C";
    brightHotPink = "#FF70CE/#6E3059";
    brightRose = "#F58099/#693742";
    candyPink = "#FF8ABB/#6E3B50";
    # tints
    skyBlue = "#6BC5FF/#2E556E";
    peach = "#FFA07A/#6E4534";
    lemon = "#FFF57A/#6E6934";
    mint = "#9CFFD0/#436E59";
    springBud = "#C4FF7A/#546E34";
    vividSky = "#3DD8FF/#03586D";  # the Ollama button (2026-12-17): of the hues tried, the bar check passed only this and a pale lime
    lilac = "#E6A3FF/#63466E";
    bubblegum = "#FF9AE0/#6E4260";
    coral = "#FF8A8A/#6E3B3B";
    turquoise = "#42E8CB/#1C6457";
    gold = "#FFC86B/#6E562E";
    paleGold = "#FFE4A0/#6E6245";
    teal = "#20B9B9/#0E5050";
    marigold = "#FFAA44/#6E491D";
  };
  fontConfig = pkgs.writeText "olo-neon-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
    <fontconfig>
      <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
      <dir>${pkgs.inter}/share/fonts</dir>
      <dir>${pkgs.nerd-fonts.jetbrains-mono}/share/fonts</dir>
    </fontconfig>
  '';
  palette = pkgs.writeText "OLO-Neon.json" (builtins.toJSON { version = 2; inherit dark light; });
  kittyPalettes = pkgs.lib.mapAttrs (mode: colors:
    let
      inherit (colors) terminal;
      names = [ "black" "red" "green" "yellow" "blue" "magenta" "cyan" "white" ];
      ansi = offset: palette: pkgs.lib.concatImapStrings (i: name:
        "color${toString (offset + i - 1)} ${palette.${name}}\n"
      ) names;
    in pkgs.writeText "olo-neon-kitty-${mode}.conf" (
      ansi 0 terminal.normal + ansi 8 terminal.bright + ''
        background ${terminal.background}
        foreground ${terminal.foreground}
        cursor ${terminal.cursor}
        cursor_text_color ${terminal.cursor_text}
        selection_background ${terminal.selection_bg}
        selection_foreground ${terminal.selection_fg}
        active_border_color ${colors.primary}
        inactive_border_color ${colors.surface_container}
        url_color ${colors.primary}
        active_tab_foreground ${colors.on_primary}
        active_tab_background ${colors.primary}
        inactive_tab_foreground ${colors.on_surface_variant}
        inactive_tab_background ${colors.surface_container}
        cursor_trail_color ${colors.on_surface_variant}
      '')
  ) { inherit light dark; };
  greeterPalette = builtins.removeAttrs dark [ "terminal" "surface_container" "outline_variant" ] // {
    surface_variant = dark.surface_container;
    outline = dark.outline_variant;
  };
  wallpaper = pkgs.runCommand "olo-neon-wallpaper.png" { nativeBuildInputs = [ pkgs.librsvg ]; } ''
    rsvg-convert --width 3840 --height 2160 ${./theme/wallpaper.svg} --output $out
  '';
  terminalConfig = pkgs.writeText "olo-neon-foot.ini" (''
    [main]
    font=JetBrainsMono Nerd Font:size=11
    pad=18x18
    [colors-dark]
    alpha=0.96
    background=${stripHash dark.surface}
    foreground=${stripHash dark.on_surface}
    selection-background=${stripHash dark.terminal.selection_bg}
    selection-foreground=${stripHash dark.terminal.selection_fg}
  '' + pkgs.lib.concatImapStrings (i: name: ''
    regular${toString (i - 1)}=${stripHash dark.terminal.normal.${name}}
    bright${toString (i - 1)}=${stripHash dark.terminal.bright.${name}}
  '') [ "black" "red" "green" "yellow" "blue" "magenta" "cyan" "white" ]);
}
