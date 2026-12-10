#!/usr/bin/env bash
# Copy one user's desktop look to another user, once, before that user's first
# login: what the GUI saved (Noctalia bar/panel/wallpaper choices, the umbriel
# shader/blur/display/scratchpad overrides, Kitty Control) and the wallpaper
# folder.  The rest of the desktop is Nix-managed (home.nix) and already shared.
# Private state -- notification history, clipboard, launcher usage, screen
# toolkit history -- is never copied.  Paths under the source home are
# rewritten to the target home.  Wallpapers are reflinked on btrfs (no space).
#
# usage: sudo seed-desktop-user.sh [--force] TARGET [SOURCE]   (SOURCE: thinky)
#   Files the target already has are kept; --force replaces them.
#   (SEED_HOME_ROOT, default /home, and SEED_NO_CHOWN=1 are for the test:
#   tests/test-seed-desktop-user.sh)
set -euo pipefail

force=0
if [ "${1-}" = --force ]; then force=1; shift; fi
target=${1:?usage: seed-desktop-user.sh [--force] TARGET [SOURCE]}
source_user=${2:-thinky}
home_root=${SEED_HOME_ROOT:-/home}
src="$home_root/$source_user"
dst="$home_root/$target"

if [ "$target" = "$source_user" ]; then echo "seed-desktop-user: TARGET is SOURCE" >&2; exit 2; fi
[ -d "$src" ] || { echo "seed-desktop-user: no home $src" >&2; exit 1; }
[ -d "$dst" ] || { echo "seed-desktop-user: no home $dst (rebuild first)" >&2; exit 1; }
if [ -z "${SEED_NO_CHOWN-}" ]; then
  [ "$(id -u)" -eq 0 ] || { echo "seed-desktop-user: run as root (sudo)" >&2; exit 1; }
  group=$(id -gn "$target")
fi

items=(
  .local/state/noctalia-suite/noctalia/settings.toml
  .local/state/noctalia-suite/noctalia/plugins/data/barrulus/umbriel-shaders
  .config/umbriel/kitty-blur.toml
  .config/umbriel/noctalia-shaders.toml
  .config/umbriel/noctalia-shaders
  .config/umbriel/outputs.toml
  .config/umbriel/overrides.toml
  .config/kitty/overrides.conf
  .config/kitty/shell-env.sh
  .config/kitty/themes/noctalia-desktop.conf
  Pictures/Wallpapers
)

own() {
  [ -n "${SEED_NO_CHOWN-}" ] || chown -hR "$target:$group" "$1"
}

# Create the missing directories above $1 (relative to $dst), owned by the target.
make_parents() {
  local path=$dst part parts
  IFS=/ read -ra parts <<<"$(dirname "$1")"
  for part in "${parts[@]}"; do
    [ "$part" = . ] && continue
    path="$path/$part"
    if [ ! -d "$path" ]; then
      mkdir "$path"
      own "$path"
    fi
  done
}

for item in "${items[@]}"; do
  from="$src/$item" to="$dst/$item"
  if [ ! -e "$from" ]; then
    echo "absent  $item"
    continue
  fi
  if [ -e "$to" ] || [ -L "$to" ]; then
    if [ "$force" -eq 0 ]; then
      echo "kept    $item (already there; --force replaces it)"
      continue
    fi
    rm -rf -- "$to"
  fi
  make_parents "$item"
  cp -a --reflink=auto -- "$from" "$to"
  find "$to" -type f \( -name '*.toml' -o -name '*.json' -o -name '*.conf' -o -name '*.sh' \) \
    -exec sed -i "s|$src/|$dst/|g" {} +
  own "$to"
  echo "copied  $item"
done
