wallpaper_dir="$HOME/Pictures/Wallpapers"
mkdir -p "$wallpaper_dir"
shopt -s nullglob

exec 9>"$wallpaper_dir/.wallhaven-daily.lock"
flock 9
today=$(date +%F)
for image in "$wallpaper_dir"/wallhaven-"$today"-*.{jpg,png}; do
  if [[ -s $image ]]; then
    echo "Wallhaven wallpaper already saved today: $image"
    exit 0
  fi
done

candidates=$(curl -fsS --retry 2 --max-time 20 --get 'https://wallhaven.cc/api/v1/search' \
  --data 'categories=100' --data 'purity=100' --data 'sorting=random' \
  --data 'atleast=1920x1080' --data 'ratios=landscape' |
  jq -r '
    .data[] | select(.purity == "sfw" and .dimension_x >= .dimension_y)
    | .id as $id
    | select($id | test("^[a-z0-9]{6}$"))
    | select(.path | test("^https://w[.]wallhaven[.]cc/full/[a-z0-9]{2}/wallhaven-" + $id + "[.](jpg|png)$"))
    | [$id, .path] | @tsv
  ')

pending=$(mktemp "$wallpaper_dir/.wallhaven-download.XXXXXX")
trap 'rm -f "$pending"' EXIT
while IFS=$'\t' read -r id url; do
  [[ -n $id ]] || continue
  ext=${url##*.}
  existing=("$wallpaper_dir"/wallhaven-????-??-??-"$id".{jpg,png})
  if [[ -s $wallpaper_dir/wallhaven-$id.jpg || -s $wallpaper_dir/wallhaven-$id.png ]] ||
    (( ${#existing[@]} > 0 )); then
    continue
  fi

  if curl -fsS --retry 2 --max-time 60 --max-filesize 50000000 "$url" -o "$pending"; then
    mime=$(file -b --mime-type "$pending")
    if [[ $ext:$mime == jpg:image/jpeg || $ext:$mime == png:image/png ]]; then
      image="$wallpaper_dir/wallhaven-$today-$id.$ext"
      chmod 0644 "$pending"
      mv -f "$pending" "$image"
      echo "Saved: $image"
      exit 0
    fi
  fi
done <<< "$candidates"

echo "No new Wallhaven wallpaper could be downloaded." >&2
exit 1
