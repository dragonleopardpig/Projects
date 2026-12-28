# Shared by the system overlay and the per-user builds in updating-desktop.nix.
pkgs: {
  claude-desktop = pkgs.callPackage ./claude-desktop.nix { };

  # Use the bundled, version-matched Codex binary.
  chatgpt = (pkgs.chatgpt.override { codex = null; }).overrideAttrs (old: rec {
    version = "26.1218.51550";
    src = pkgs.fetchurl {
      url = "https://persistent.oaistatic.com/codex-app-prod/linux/deb/pool/main/c/chatgpt/chatgpt_${version}_amd64.deb";
      hash = "sha256-yyNjmfhOfHH1UHvzxfG+vtXh0j5pyUH/0zaJmgBEQgE=";
    };
    buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.openssl ];
    postInstall = (old.postInstall or "") + ''
      # Present the OpenAI Codex / ChatGPT desktop app clearly as Codex in
      # app launchers while matching both "Codex" and "ChatGPT" searches,
      # and avoid claiming browser HTTP(S) or Office document MIME types.
      cat > "$out/share/applications/chatgpt.desktop" <<'EOF'
      [Desktop Entry]
      Name=Codex
      GenericName=ChatGPT Desktop
      Comment=OpenAI Codex & ChatGPT desktop application
      Keywords=ai;codex;openai;chatgpt;agent;coding;
      Exec=chatgpt %U
      Icon=chatgpt
      Type=Application
      StartupNotify=true
      Categories=Utility;Development;
      MimeType=x-scheme-handler/codex;
      EOF
    '';
    postFixup = (old.postFixup or "") + ''
      mv "$out/bin/chatgpt" "$out/bin/.chatgpt-ozone-wrapped"
      makeWrapper "$out/bin/.chatgpt-ozone-wrapped" "$out/bin/chatgpt" \
        --set-default NIXOS_OZONE_WL 1
    '';
  });

  antigravity-ide = pkgs.antigravity-ide.overrideAttrs (old: {
    # The upstream launch scripts assume /usr/bin/env, absent in Nix checks.
    postFixup = (old.postFixup or "") + ''
      patchShebangs --build "$out/bin/.antigravity-ide-wrapped" "$out/lib/antigravity-ide/bin"
    '';
  } // pkgs.lib.optionalAttrs (pkgs.lib.versionOlder old.version "2.10.0") {
      version = "2.10.0";
      src = pkgs.fetchurl {
        url = "https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.10.0-5643617398816768/linux-x64/Antigravity%20IDE.tar.gz";
        sha256 = "f95d60362a342e7a19186825b4dde57d5031eb9d1c820519a967ed2fc824d09d";
      };
  });
}
