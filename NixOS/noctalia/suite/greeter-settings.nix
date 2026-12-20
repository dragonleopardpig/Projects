{ theme, wallpaperPath ? toString theme.wallpaper }:
{
  session.default = "Noctalia Suite";
  appearance = {
    scheme = "Synced";
    theme_mode = "dark";
    font_family = "Inter";
    corner_radius_scale = 1.15;
    palette = theme.greeterPalette;
    wallpaper = { path = wallpaperPath; fill_mode = "crop"; };
  };
  # The guest account (modules/guest.nix) has no password: the login screen takes an empty one.
  auth.allow_empty_password = true;
  keyboard.layout = "us";
  cursor.size = 24;
}
