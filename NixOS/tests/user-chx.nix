# chx (modules/user-chx.nix): a login user on M90aPro and CRUCIAL-SSD, not an admin,
# with the shared desktop (home.nix + Noctalia) and none of thinky's accounts
# (home-personal.nix).  Facts are read from the evaluated configurations.
{ pkgs, lib, configs }:
let
  m90 = configs.M90aPro.config;
  chx = m90.users.users.chx;
  hmChx = m90.home-manager.users.chx;
  hmThinky = m90.home-manager.users.thinky;
  crucial = configs.CRUCIAL-SSD.config;
  account = u: { inherit (u) isNormalUser uid extraGroups hashedPasswordFile; home = u.home; };
  facts = {
    crucialChx = {
      account = account crucial.users.users.chx;
      files = lib.attrNames crucial.home-manager.users.chx.home.file;
      configFiles = lib.attrNames crucial.home-manager.users.chx.xdg.configFile;
      activationEnv = crucial.systemd.services.home-manager-chx.environment;
      tmpfiles = crucial.systemd.tmpfiles.rules;
    };
    hostsWithChx = lib.attrNames (lib.filterAttrs (_: c: c.config.users.users ? chx) configs);
    hostsWithHmChx = lib.attrNames (lib.filterAttrs (_: c: c.config.home-manager.users ? chx) configs);
    chx = account chx;
    sudoUsers = lib.concatMap (r: r.users or [ ]) m90.security.sudo.extraRules;
    sudoGroups = lib.concatMap (r: r.groups or [ ]) m90.security.sudo.extraRules;
    polkitAdmins = m90.security.polkit.adminIdentities;
    doas = m90.security.doas.enable;
    mutableUsers = m90.users.mutableUsers;
    hm = lib.mapAttrs (_: h: {
      home = h.home.homeDirectory;
      username = h.home.username;
      services = lib.attrNames h.systemd.user.services;
      paths = lib.attrNames h.systemd.user.paths;
      desktopEntries = lib.mapAttrs (_: e: lib.mapAttrs (_: a: a.exec) e.actions) h.xdg.desktopEntries;
      files = lib.attrNames h.home.file;
      configFiles = lib.attrNames h.xdg.configFile;
      gitUser = h.programs.git.settings.user or { };
      gitEnabled = h.programs.git.enable;
    }) { chx = hmChx; thinky = hmThinky; };
    tmpfiles = m90.systemd.tmpfiles.rules;
    cargoHome = lib.mapAttrs (_: c: c.config.environment.sessionVariables.CARGO_HOME or null) configs;
    pamEnvironment = m90.environment.etc."pam/environment".text;
    chxActivationEnv = m90.systemd.services.home-manager-chx.environment;
    sharedGroup = m90.users.groups.shared or null;
    hostsWithSharedGroup = lib.attrNames (lib.filterAttrs (_: c: c.config.users.groups ? shared) configs);
    plumRefreshOnHosts = lib.attrNames (lib.filterAttrs (_: c:
      lib.any (p: lib.getName p == "plum-refresh") c.config.environment.systemPackages) configs);
    syncFolder = lib.mapAttrs (_: c: let f = c.config.services.syncthing.settings.folders.shared-files; in {
      inherit (f) path;
      ignorePerms = f.ignorePerms or false;
      versioning = f.versioning.type or null;
    }) configs;
    uvOnHosts = lib.mapAttrs (_: c: lib.any (p: lib.getName p == "uv") c.config.environment.systemPackages) configs;
  };
in
pkgs.runCommand "user-chx-checked" {
  nativeBuildInputs = [ pkgs.python3 ];
  facts = builtins.toJSON facts;
  passAsFile = [ "facts" ];
} ''
  python3 ${./test-user-chx.py} "$factsPath"
  touch $out
''
