{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  desktop-file-utils,
  dpkg,
  makeWrapper,
  versionCheckHook,
  writableTmpDirAsHomeHook,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  bash,
  bubblewrap,
  cairo,
  coreutils,
  cups,
  dbus,
  dconf,
  expat,
  gdk-pixbuf,
  gitMinimal,
  glib,
  gtk3,
  libGL,
  libayatana-appindicator,
  libcap_ng,
  libdrm,
  libgbm,
  libnotify,
  libpulseaudio,
  libseccomp,
  libsecret,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxkbcommon,
  libxrandr,
  libxtst,
  nspr,
  nss,
  openssh,
  pango,
  pipewire,
  socat,
  systemdLibs,
  util-linux,
  vulkan-loader,
  xdg-utils,
}:

let
  runtimeDeps = [
    libGL
    libayatana-appindicator
    libnotify
    libpulseaudio
    libsecret
    pipewire
    vulkan-loader
  ];
in
stdenv.mkDerivation rec {
  pname = "claude-desktop";
  version = "20.3155.1";

  src = fetchurl {
    url = "https://downloads.claude.ai/claude-desktop/apt/stable/pool/main/c/claude-desktop/claude-desktop_${version}_amd64.deb";
    hash = "sha256-tBgsN6OKmKSLSODVePSlr5fsaZT53FkKNIfuDsQnaoI=";
  };

  strictDeps = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb --fsys-tarfile "$src" | tar -xf - --no-same-permissions --no-same-owner
    runHook postUnpack
  '';

  nativeBuildInputs = [
    autoPatchelfHook
    desktop-file-utils
    dpkg
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    dconf
    expat
    gdk-pixbuf
    glib
    gtk3
    libcap_ng
    libdrm
    libgbm
    libnotify
    libseccomp
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    libxtst
    nspr
    nss
    pango
    pipewire
    stdenv.cc.cc.lib
    systemdLibs
    util-linux
  ];

  runtimeDependencies = runtimeDeps;

  dontWrapGApps = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib/claude-desktop" "$out/share" "$out/bin"
    cp -r usr/lib/claude-desktop/. "$out/lib/claude-desktop/"
    cp -r usr/share/. "$out/share/"

    # SUID sandbox cannot be setuid in /nix/store; Chromium uses unprivileged
    # user namespaces on NixOS and fails if a non-SUID helper is present.
    rm -f "$out/lib/claude-desktop/chrome-sandbox"

    install -Dm644 \
      "$out/lib/claude-desktop/resources/linux-mime/com.anthropic.Claude.xml" \
      "$out/share/mime/packages/com.anthropic.Claude.xml"

    substituteInPlace "$out/share/applications/com.anthropic.Claude.desktop" \
      --replace-fail 'Keywords=AI;Chat;Assistant;Claude;Code;LLM;' \
                     'Keywords=AI;Chat;Assistant;Claude;Claude Code;Anthropic;Agent;Coding;LLM;'

    update-desktop-database "$out/share/applications"

    cat > "$out/bin/claude-desktop" <<EOF
    #!${bash}/bin/bash
    set -euo pipefail

    extraFlags=()
    if [[ -n "\''${WAYLAND_DISPLAY:-}" ]]; then
      extraFlags+=(
        --ozone-platform-hint=auto
        --enable-wayland-ime=true
      )
    fi

    hasPasswordStore=0
    for arg in "\$@"; do
      case "\$arg" in
        --password-store|--password-store=*)
          hasPasswordStore=1
          break
          ;;
      esac
    done
    if [[ "\$hasPasswordStore" -eq 0 && -n "\''${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
      extraFlags+=(--password-store=gnome-libsecret)
    fi

    exec "$out/lib/claude-desktop/claude-desktop" "\''${extraFlags[@]}" "\$@"
    EOF
    chmod 0755 "$out/bin/claude-desktop"

    runHook postInstall
  '';

  postFixup = ''
    wrapProgram "$out/bin/claude-desktop" \
      "''${gappsWrapperArgs[@]}" \
      --prefix PATH : ${
        lib.makeBinPath [
          bubblewrap
          coreutils
          gitMinimal
          openssh
          socat
          xdg-utils
        ]
      } \
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath runtimeDeps}
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook writableTmpDirAsHomeHook ];
  versionCheckKeepEnvironment = [ "HOME" ];

  meta = {
    description = "Official desktop application for Claude";
    homepage = "https://claude.ai";
    license = lib.licenses.unfree;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "claude-desktop";
  };
}
