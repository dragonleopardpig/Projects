# Noctalia's post_hook for the btop theme. It runs on every re-apply, also when the
# rendered theme did not change (each wallpaper rotation, once a minute). A btop reload
# drops what was toggled at run time, such as a box hidden with 1-5, so signal btop
# only for a theme it has not been told about yet.
theme=${XDG_CONFIG_HOME:-$HOME/.config}/btop/themes/noctalia.theme
stamp=${XDG_RUNTIME_DIR:?}/noctalia-btop-theme.sha256

sum=$(sha256sum < "$theme")
if [ -f "$stamp" ] && [ "$sum" = "$(cat "$stamp")" ]; then
  exit 0
fi
printf '%s\n' "$sum" > "$stamp"
pkill -USR2 -x btop || true
