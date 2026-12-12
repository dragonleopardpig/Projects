# GRUB boot menu (USER 2026-12-12):
#   - M90aPro: Windows is the first entry, no countdown (GRUB waits for a pick),
#     `reboot-nixos` for a remote reboot; the other hosts keep os-prober and 5 s.
#   - every host: the theme draws its menu in DejaVu Sans Bold (GRUB fonts are
#     1-bit, the thin Regular face looked jagged), and every font theme.txt
#     names is bundled under exactly that name.
# Facts are read from the evaluated configurations; the theme files from the
# built theme packages.
{ pkgs, lib, configs }:
let
  grub = c: c.config.boot.loader.grub;
  facts = {
    hosts = lib.mapAttrs (_: c: {
      timeout = c.config.boot.loader.timeout;
      useOSProber = (grub c).useOSProber;
      extraEntriesBeforeNixOS = (grub c).extraEntriesBeforeNixOS;
      extraEntries = (grub c).extraEntries;
      default = (grub c).default;
      theme = "${(grub c).theme}";
      distroName = c.config.system.nixos.distroName;
      rebootNixos = lib.findFirst (p: lib.getName p == "reboot-nixos") null c.config.environment.systemPackages;
    }) configs;
  };
  factsFile = pkgs.writeText "boot-menu-facts.json" (builtins.toJSON (lib.mapAttrs (_: h:
    h // { rebootNixos = if h.rebootNixos == null then null else "${h.rebootNixos}"; }) facts.hosts));
in
pkgs.runCommand "boot-menu-check" {
  nativeBuildInputs = [ pkgs.python3 ];
} ''
  python3 ${./test-boot-menu.py} ${factsFile}
  touch $out
''
