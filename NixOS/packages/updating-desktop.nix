# Keep the system package and desktop entries intact. Only the command in
# the system profile checks for a newer, per-user build.
{ pkgs, nixpkgs }:
package:
let
  inherit (pkgs) lib;
  app = package.pname;
  # Pinned public keys from downloads.claude.ai/claude-desktop/key.asc and
  # the chatgpt 26.1218.51550 Debian package's postinst, respectively.
  keys = pkgs.runCommand "desktop-repository-keys" {} ''
    mkdir -p "$out"
    for key in ${../scripts/desktop-update}/*.asc; do
      ${pkgs.gnupg}/bin/gpg --batch --dearmor < "$key" > "$out/$(basename "$key" .asc).gpg"
    done
  '';
  # Import only the locked nixpkgs and the installed recipes. No checkout,
  # flake update, sudo or evaluation of downloaded Nix code at launch.
  recipe = pkgs.writeText "update-${app}.nix" ''
    { version, url, sha256 }:
    let
      pkgs = import ${nixpkgs} {
        system = "x86_64-linux";
        config.allowUnfreePredicate = p: pkgs.lib.getName p == "${app}";
        overlays = [];
      };
      package = (import ${./.}/desktop-apps.nix pkgs).${app};
    in package.overrideAttrs {
      inherit version;
      src = pkgs.fetchurl { inherit url sha256; };
    }
  '';
  config = pkgs.writeText "${app}-launcher.json" (builtins.toJSON {
    inherit app keys recipe;
    systemPackage = package;
    tools = lib.makeBinPath [ pkgs.curl pkgs.gnupg pkgs.nix pkgs.zenity pkgs.libnotify pkgs.systemd ];
  });
  launch = pkgs.writeShellScript "launch-${app}" ''
    exec ${pkgs.python3}/bin/python3 -I ${../scripts/desktop-update/launch.py} ${config} "$@"
  '';
in
pkgs.symlinkJoin {
  name = "${package.name}-launcher";
  paths = [ package ];
  inherit (package) meta;
  postBuild = ''
    test -x "$out/bin/${app}"
    ln -sfn ${launch} "$out/bin/${app}"
  '';
}
