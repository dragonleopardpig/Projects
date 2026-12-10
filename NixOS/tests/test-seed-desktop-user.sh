#!/usr/bin/env bash
# scripts/seed-desktop-user.sh on a fake /home: what is copied, what is not,
# path rewriting, kept files, --force.  usage: test-seed-desktop-user.sh SCRIPT
set -euo pipefail
seed=$1
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export SEED_HOME_ROOT=$root SEED_NO_CHOWN=1
fail() { echo "FAIL: $*" >&2; exit 1; }

s=$root/thinky
mkdir -p "$s/.local/state/noctalia-suite/noctalia/plugins/data/barrulus/umbriel-shaders" \
  "$s/.config/umbriel/noctalia-shaders/abc" "$s/.config/kitty/themes" "$s/Pictures/Wallpapers"
printf '[wallpaper.last]\npath = "%s/Pictures/Wallpapers/a.jpg"\n' "$s" \
  > "$s/.local/state/noctalia-suite/noctalia/settings.toml"
echo secret > "$s/.local/state/noctalia-suite/noctalia/notification_history.enc"
echo '{"sel": 1}' > "$s/.local/state/noctalia-suite/noctalia/plugins/data/barrulus/umbriel-shaders/selection.json"
printf 'files = ["%s/.config/umbriel/noctalia-shaders/abc/effect.toml"]\n' "$s" \
  > "$s/.config/umbriel/noctalia-shaders.toml"
echo effect > "$s/.config/umbriel/noctalia-shaders/abc/effect.toml"
echo 'scale = 1' > "$s/.config/umbriel/outputs.toml"
echo 'blur = true' > "$s/.config/umbriel/kitty-blur.toml"
echo 'font_size 10.0' > "$s/.config/kitty/overrides.conf"
echo img > "$s/Pictures/Wallpapers/a.jpg"
ln -s /nix/store/x-kitty.conf "$s/.config/kitty/kitty.conf"

# No target home yet: refuse.
if bash "$seed" chx 2>/dev/null; then fail "ran without a target home"; fi

d=$root/chx
mkdir -p "$d/.config/umbriel"
echo 'scale = 2' > "$d/.config/umbriel/outputs.toml"   # the target's own

out=$(bash "$seed" chx)
echo "$out"
grep -q "copied  .local/state/noctalia-suite/noctalia/settings.toml" <<<"$out" || fail "settings not copied"
grep -q "kept    .config/umbriel/outputs.toml" <<<"$out" || fail "outputs not reported kept"
grep -q "absent  .config/umbriel/overrides.toml" <<<"$out" || fail "missing item not reported"

grep -qx "path = \"$d/Pictures/Wallpapers/a.jpg\"" "$d/.local/state/noctalia-suite/noctalia/settings.toml" \
  || fail "settings path not rewritten"
grep -q "$s/" "$d/.local/state/noctalia-suite/noctalia/settings.toml" && fail "source path left in settings"
grep -q "\"$d/.config/umbriel/noctalia-shaders/abc/effect.toml\"" "$d/.config/umbriel/noctalia-shaders.toml" \
  || fail "shader include not rewritten"
[ "$(cat "$d/.config/umbriel/noctalia-shaders/abc/effect.toml")" = effect ] || fail "shader dir not copied"
[ -f "$d/.local/state/noctalia-suite/noctalia/plugins/data/barrulus/umbriel-shaders/selection.json" ] \
  || fail "shader selection not copied"
[ "$(cat "$d/Pictures/Wallpapers/a.jpg")" = img ] || fail "wallpapers not copied"
[ "$(cat "$d/.config/kitty/overrides.conf")" = "font_size 10.0" ] || fail "kitty overrides not copied"
[ "$(cat "$d/.config/umbriel/outputs.toml")" = "scale = 2" ] || fail "target's own file replaced"
[ -e "$d/.local/state/noctalia-suite/noctalia/notification_history.enc" ] && fail "private state copied"
[ -e "$d/.config/kitty/kitty.conf" ] && fail "Nix-managed link copied"
[ "$(cat "$s/.local/state/noctalia-suite/noctalia/settings.toml")" = \
  "$(printf '[wallpaper.last]\npath = "%s/Pictures/Wallpapers/a.jpg"' "$s")" ] || fail "source changed"

# A second run keeps everything; --force replaces.
bash "$seed" chx | grep -q "kept    Pictures/Wallpapers" || fail "second run did not keep"
bash "$seed" --force chx >/dev/null
[ "$(cat "$d/.config/umbriel/outputs.toml")" = "scale = 1" ] || fail "--force did not replace"
[ ! -d "$d/Pictures/Wallpapers/Wallpapers" ] || fail "--force nested a directory copy"

echo "seed-desktop-user: all checks passed"
