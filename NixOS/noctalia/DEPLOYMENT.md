# Desktop deployment

The Noctalia Suite is Noctalia Shell, the Umbriel compositor and Noctalia Greeter. All four hosts (CRUCIAL-SSD, X299-SSD, M90aPro, PortableSSD) offer it at login, next to the previous Hyprland + AGS session. On CRUCIAL-SSD, `Crucial-SSD` remains a flake alias and the old hostname `X299-SSD` still resolves to the local machine.

## Build and boot

From `~/Projects/NixOS`:

```sh
./rebuild.sh boot      # install for the next boot, leaving the running desktop alone
./rebuild.sh switch    # apply now
```

The script picks the host automatically and builds from a `path:` flake, so local files are included before they are committed. On PortableSSD use `boot`.

A switch does not restart the running compositor. Changes to Umbriel itself, or to settings it reads only at startup, take effect at the next login.

## X11 applications

Umbriel runs with `xwayland = false` and sets no `DISPLAY`, so programs open native Wayland windows. The few that need X11 start through `x11-run` (see `modules/x11-on-demand.nix`), which runs `xwayland-satellite` only while one of them is open.

## Rollback

Choose an earlier entry from GRUB's NixOS configurations menu. To make one the boot default, list the generations and switch the profile to it, replacing `N` with its number:

```sh
sudo nix-env --profile /nix/var/nix/profiles/system --list-generations
sudo nix-env --profile /nix/var/nix/profiles/system --switch-generation N
sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot
```

GRUB keeps up to 50 generations. Cleaning old generations (`./rebuild.sh clean`) removes the ones you could roll back to.

## Checks

The configuration, lock/power and tray checks are listed in [README.md](README.md). They run without touching the live desktop.
