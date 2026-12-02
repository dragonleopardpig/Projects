{ fetchurl }:
let
  syncthingLogo = name: hash: fetchurl {
    url = "https://raw.githubusercontent.com/syncthing/syncthing/76540b6d21c800b81bfd464459ee464b986a3bf3/assets/${name}";
    inherit hash;
  };
in
{
  kitty = fetchurl {
    url = "https://raw.githubusercontent.com/kovidgoyal/kitty/fc466b3c2a44adb0075ff937b0e2ad98f8a012c6/logo/kitty.png";
    hash = "sha256-I40k4nMMlOmq7XbSUUC7PireJB7DE8wLKdIG5Gy/2r4=";
  };
  rsync = ./rsync-transfer.svg;
  rclone = fetchurl {
    url = "https://raw.githubusercontent.com/rclone/rclone/54e64ca45d4249a600b78a8e45fd003e4e7893a2/graphics/logo/svg/logo_symbol_color.svg";
    hash = "sha256-v8jxslraOjHPPCXrgY1GwRx4cXwMoNPULADyWvabPrU=";
  };
  syncthing = {
    default = syncthingLogo "logo-only.svg" "sha256-MqWbpeFu6jFcUz04NYEHmEBJ1UyBMBIs0KY0gP/6gN0=";
    notify = syncthingLogo "statusicons/notify.svg" "sha256-EuALm6LzijAyZywyxmY2ALyNLQoPe8+Q/MBRPdWqAnc=";
    pause = syncthingLogo "statusicons/pause.svg" "sha256-VRJoUwcFG7u8XjIA5HUzJ96t4X0dLccwutwE5RkbuEw=";
    sync = syncthingLogo "statusicons/sync.svg" "sha256-NzFaiOC2I1L/8ddrZcbkiYMP46bUMfvEEx3Xxoj6lr8=";
  };
  restic = fetchurl {
    url = "https://raw.githubusercontent.com/restic/restic/9a2accfdde2fcfa9a831d560677868bf3761e7e4/doc/logo/logo.png";
    hash = "sha256-hJdVI4FpLbmQdMPsUfzmr8F7LOdL8qXVIwHMo0tb2hM=";
  };
  antigravity = fetchurl {
    url = "https://antigravity.google/assets/image/brand/antigravity-icon__full-color.png";
    hash = "sha256-4M0IzNEM2NCMzwukSYI+6ISVglwIQWGWGBANOrCJ9R4=";
  };
}
