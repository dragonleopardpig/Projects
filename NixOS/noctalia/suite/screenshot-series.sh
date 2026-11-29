# Use the focused monitor, as Noctalia's default fullscreen capture does.
output=$(umbriel outputs --json | jq -er '.[] | select(.focused and .enabled and .powered) | .name')
pictures=$(xdg-user-dir PICTURES)
root="$pictures/Screenshots"
state="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia-screenshot-series"
mkdir -p -- "$root" "$state"

# Serialize capture, numbering, and changes to the active series.
exec 9>"$state/lock"
flock 9

series=
if [[ ${1:-} != new && -f "$state/active" ]]; then
  read -r series < "$state/active"
fi

new_directory=
capture=
active_tmp=
cleanup() {
  if [[ -n "$capture" ]]; then rm -f -- "$capture"; fi
  if [[ -n "$active_tmp" ]]; then rm -f -- "$active_tmp"; fi
  if [[ -n "$new_directory" ]]; then rmdir -- "$new_directory" || true; fi
}
trap cleanup EXIT

if [[ "$series" != Screenshot-* || "$series" == */* || ! -d "$root/$series" ]]; then
  new_directory=$(mktemp -d -- "$root/Screenshot-$(date +%Y%m%d-%H%M%S)-XXXX")
  series=${new_directory##*/}
fi
directory="$root/$series"

number=1
for image in "$directory/$series-"*.png; do
  suffix=${image##*/}
  suffix=${suffix#"$series-"}
  suffix=${suffix%.png}
  if [[ "$suffix" =~ ^[0-9]{2,10}$ ]] && (( 10#$suffix >= number )); then
    number=$((10#$suffix + 1))
  fi
done

printf -v filename '%s-%02d.png' "$series" "$number"
capture=$(mktemp --suffix=.png -- "$directory/.capture-XXXXXX")
grim -o "$output" "$capture"
mv -T -- "$capture" "$directory/$filename"
capture=

if [[ -n "$new_directory" ]]; then
  new_directory=
  active_tmp=$(mktemp -- "$state/.active-XXXXXX")
  printf '%s\n' "$series" > "$active_tmp"
  mv -T -- "$active_tmp" "$state/active"
  active_tmp=
fi
