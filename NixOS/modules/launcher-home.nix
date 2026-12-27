# thinky's app grid. Desktop IDs here shadow the system entries through XDG
# precedence. Keep the commands installed and the secondary actions nearby.
{ lib, pkgs, ... }:
let
  components = [ "base" "calc" "draw" "impress" "math" "writer" ];
  # qvidcap fails in InitializeGL (0x506) on native Wayland, even with -T.
  # Request xcb explicitly: setting DISPLAY alone leaves Qt on Wayland.
  qtCapture = "${pkgs.x11-run}/bin/x11-run ${pkgs.coreutils}/bin/env QT_QPA_PLATFORM=xcb ${pkgs.v4l-utils}/bin/qvidcap";
  helper = name: exec: { inherit name exec; noDisplay = true; };
in
{
  # Chrome's old Claude web app is in the *user* applications directory.
  # A profile-level override would lose to it. Leave the native app, its
  # claude:// association and other Chrome shortcuts alone.
  xdg.dataFile."applications/chrome-fmpnliohjhemenmnlpbfagaolkdacoja-Default.desktop" = {
    force = true;
    text = ''
      [Desktop Entry]
      Type=Application
      Name=Claude (Chrome)
      Hidden=true
      NoDisplay=true
    '';
  };

  xdg.desktopEntries = {
    foot-server = helper "Foot Server" "foot --server";
    footclient = helper "Foot Client" "footclient";
    "org.fcitx.fcitx5-migrator" = helper "Fcitx 5 Migration Wizard" "fcitx5-migrator";
    # X server, legacy wallpaper and UWSM tools from the Hyprland session.
    nvidia-settings = helper "NVIDIA X Server Settings" "nvidia-settings";
    waypaper = helper "Waypaper" "waypaper";
    uuctl = helper "User Unit Manager" "uuctl";

    "dev.noctalia.Noctalia" = {
      name = "Noctalia Settings";
      exec = "noctalia msg settings-open";
      icon = "noctalia";
      categories = [ "Settings" "DesktopSettings" ];
    };

    qvidcap = helper "Qt V4L2 video capture" qtCapture;
    qv4l2 = helper "Qt V4L2 test utility" "qv4l2";
    guvcview = {
      name = "Webcam";
      genericName = "guvcview";
      exec = "guvcview";
      icon = "${pkgs.guvcview}/share/pixmaps/guvcview.png";
      categories = [ "Video" "AudioVideo" ];
      settings.Keywords = "camera;video;capture;record;guvcview;V4L2;qvidcap;qv4l2;";
      actions.Capture = {
        name = "Qt V4L2 video capture";
        exec = qtCapture;
      };
      actions.Test = {
        name = "Qt V4L2 test utility";
        exec = "qv4l2";
      };
    };
  };

  # Preserve the upstream desktop IDs and file handlers. The LibreOffice
  # start center already has all six actions. Also offer it in Open With
  # for the same formats as the individual components.
  home.packages = [
    (pkgs.runCommand "launcher-overrides" {
      nativeBuildInputs = [ pkgs.desktop-file-utils ];
    } ''
      mkdir -p "$out/share/applications"
      cd "$out/share/applications"
      office=${pkgs.libreoffice}/share/applications
      components=(${lib.concatMapStringsSep " " (name: "${name}.desktop") components})
      for file in startcenter.desktop "''${components[@]}"; do
        cp "$office/$file" .
      done
      cp ${pkgs.emacs-pgtk}/share/applications/{emacs,emacsclient}.desktop .
      cp ${pkgs.usbimager}/share/applications/usbimager.desktop .
      cp ${pkgs.zettlr}/share/applications/Zettlr.desktop .
      chmod u+w *.desktop

      # USBImager puts the app version in the desktop format version field.
      # Zettlr declares text/markdown three times.
      desktop-file-edit --remove-key=Version --remove-category=Application usbimager.desktop
      desktop-file-edit --set-key=MimeType --set-value='text/markdown;' Zettlr.desktop

      for file in emacsclient.desktop "''${components[@]}"; do
        desktop-file-edit --set-key=NoDisplay --set-value=true "$file"
      done

      types=$(sed -n 's/^MimeType=//p' startcenter.desktop "''${components[@]}" |
        tr ';' '\n' | sed '/^$/d' | sort -u | tr '\n' ';')
      desktop-file-edit --set-key=MimeType --set-value="$types" \
        --set-key=Keywords --set-value='Writer;Calc;Impress;Draw;Base;Math;Spreadsheet;Presentation;' startcenter.desktop

      cat >> emacs.desktop <<'ACTION'
      Keywords=emacsclient;
      Actions=Client;

      [Desktop Action Client]
      Name=Emacs Client
      Exec=emacsclient --alternate-editor= --create-frame
      ACTION
      desktop-file-validate *.desktop
    '')
  ];

  home.extraProfileCommands = lib.mkAfter (builtins.readFile ../scripts/launcher-mime-priority.sh);
}
