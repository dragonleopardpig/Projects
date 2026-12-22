# guest (modules/guest.nix) and Switch User (noctalia/suite: greetd on VT2/VT3)
# on every host.  Facts are read from the evaluated configurations.
{ pkgs, lib, configs }:
let
  unitFacts = u: {
    wantedBy = u.wantedBy or [ ];
    wants = u.wants or [ ];
    requires = u.requires or [ ];
    after = u.after or [ ];
    before = u.before or [ ];
    partOf = u.partOf or [ ];
    conflicts = u.conflicts or [ ];
    enable = u.enable or true;
    restartIfChanged = u.restartIfChanged or true;
    overrideStrategy = u.overrideStrategy or null;
    environment = u.environment or { };
    serviceConfig = lib.filterAttrs (_: v: builtins.isString v || builtins.isBool v || builtins.isInt v)
      (u.serviceConfig or { });
  };
  # Does this Home Manager config compile the Rime dictionaries at activation?
  rimeBuilds = hm: lib.hasInfix "rime_deployer --build" hm.home.activation.configureFcitx5Rime.data;
  hostFacts = c: let
    cfg = c.config;
    g = cfg.users.users.guest or null;
    svc = cfg.systemd.services;
    hm = cfg.home-manager.users.guest or null;
  in {
    guest = if g == null then null else {
      inherit (g) isNormalUser uid extraGroups home hashedPassword description;
      hashedPasswordFile = g.hashedPasswordFile or null;
      group = g.group;
    };
    groupsWithGuest = lib.attrNames (lib.filterAttrs (_: grp: lib.elem "guest" (grp.members or [ ])) cfg.users.groups);
    sudoUsers = lib.concatMap (r: r.users or [ ]) cfg.security.sudo.extraRules;
    sudoGroups = lib.concatMap (r: r.groups or [ ]) cfg.security.sudo.extraRules;
    polkitAdmins = cfg.security.polkit.adminIdentities;
    logind = cfg.services.logind.settings.Login;
    tmpfiles = cfg.systemd.tmpfiles.rules;
    pamLoginNullok = cfg.security.pam.services.login.allowNullPassword;
    sshd = let ssh = cfg.services.openssh; in lib.optionalAttrs ssh.enable {
      inherit (ssh) startWhenNeeded ports openFirewall;
      inherit (ssh.settings) AllowUsers AuthenticationMethods PasswordAuthentication
        KbdInteractiveAuthentication PermitEmptyPasswords PermitRootLogin;
      socket = cfg.systemd.sockets.sshd.socketConfig.BindToDevice or null;
      wantedBy = cfg.systemd.sockets.sshd.wantedBy or [ ];
      globalPorts = cfg.networking.firewall.allowedTCPPorts;
      tailnetPorts = cfg.networking.firewall.interfaces.tailscale0.allowedTCPPorts or [ ];
      tailscaleSSH = lib.elem "--ssh=true" cfg.services.tailscale.extraSetFlags;
      hostKeys = map (k: k.path) ssh.hostKeys;
      persisted = map (f: f.file) cfg.environment.persistence.${cfg.custom.impermanence.persistDir}.files;
    };
    units = lib.mapAttrs (_: unitFacts) (lib.filterAttrs (n: _: lib.elem n [
      "guest-home-reset" "home-manager-guest" "user@1900" "greetd"
      "greetd-vt2" "greetd-vt3" "autovt@tty2" "autovt@tty3"
    ]) svc);
    greetdVt = cfg.services.greetd.settings.terminal.vt or null;
    hm = if hm == null then null else {
      home = hm.home.homeDirectory;
      username = hm.home.username;
      allowEmptyPassword = hm.noctaliaSuite.lockscreen.allowEmptyPassword;
      shellConfig = toString hm.xdg.configFile."noctalia-suite/noctalia/config.toml".source;
      configFiles = lib.attrNames hm.xdg.configFile;
      services = lib.attrNames hm.systemd.user.services;
      desktopEntries = lib.attrNames hm.xdg.desktopEntries;
      files = lib.attrNames hm.home.file;
      gitUser = hm.programs.git.settings.user or { };
      rimeBuildAtLogin = rimeBuilds hm;
    };
    thinkyShellConfig = toString cfg.home-manager.users.thinky.xdg.configFile."noctalia-suite/noctalia/config.toml".source;
    thinkyRimeBuild = rimeBuilds cfg.home-manager.users.thinky;
  };
  facts.hosts = lib.mapAttrs (_: hostFacts) configs;
in
pkgs.runCommand "user-guest-checked" {
  nativeBuildInputs = [ pkgs.python3 ];
  facts = builtins.toJSON facts;
  passAsFile = [ "facts" ];
} ''
  python3 ${./test-user-guest.py} "$factsPath" ${../hosts/M90aPro/backup.nix}
  touch $out
''
