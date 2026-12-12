{ config, lib, ... }:

let
  home = config.users.users.thinky.home;
  # Device IDs are public. Each host keeps its own private key in its local home.
  deviceIds = {
    CRUCIAL-SSD = "FKJBMS3-J3WGSID-JFQM5EG-JVGAVKS-M3PUHCI-NPMYOA5-FRJX44Q-T5C4DAR";
    M90aPro = "EXL22Y2-7QOMRVZ-EZXVRDC-OLBK3G6-JVBJ5DF-SCC2G6C-BLFQABB-H74FDAP";
  };
  peers = builtins.removeAttrs deviceIds [ config.networking.hostName ];
  # Only the hosts with a device ID above share project folders; the others keep ~/Sync alone.
  paired = deviceIds ? ${config.networking.hostName};
in
{
  services.syncthing = {
    enable = true;
    user = "thinky";
    group = config.users.users.thinky.group;
    dataDir = home;
    configDir = "${home}/.local/state/syncthing";
    guiAddress = "127.0.0.1:8384";
    openDefaultPorts = true;
    # Extra folders added in the dashboard should survive NixOS activation.
    overrideFolders = false;

    settings = {
      devices = lib.mapAttrs (_: id: { inherit id; }) peers;
      folders = {
        shared-files = {
          label = "Shared Files";
          path = "${home}/Sync";
          type = "sendreceive";
          devices = builtins.attrNames peers;
        };
      } // lib.optionalAttrs paired {
        # trident-optics' git-ignored local folder, kept the same on both machines.
        # Deleted or replaced files are kept 30 days in its .stversions.
        trident-attachment = {
          label = "trident attachment";
          path = "${home}/Projects/trident-optics/attachment";
          type = "sendreceive";
          devices = builtins.attrNames peers;
          versioning = {
            type = "trashcan";
            params.cleanoutDays = "30";
          };
        };
      };
    };
  };

  systemd.services.syncthing.environment.STNODEFAULTFOLDER = "true";
}
