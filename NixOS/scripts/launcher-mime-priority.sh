# Sourced after update-desktop-database in both profile builders. Only the
# grouped launcher profile has a hidden Writer. Keep the original profile
# handlers ahead of the newly shadowed system apps, so e.g. a spreadsheet
# still opens in ONLYOFFICE. The suite is an extra Open With option.
apps="$out/share/applications"
if [ -e "$apps/writer.desktop" ] && grep -qx 'NoDisplay=true' "$apps/writer.desktop"; then
  awk -F '[=;]' '
    /=/ {
      profile = editors = suite = ""
      for (i = 2; i <= NF; i++) {
        if ($i == "") continue
        if ($i == "startcenter.desktop") suite = $i ";"
        else if ($i ~ /^(base|calc|draw|impress|math|writer|emacs|emacsclient)\.desktop$/) editors = editors $i ";"
        else profile = profile $i ";"
      }
      $0 = $1 "=" profile editors suite
    }
    { print }
  ' "$apps/mimeinfo.cache" > "$apps/mimeinfo.cache.new"
  mv "$apps/mimeinfo.cache.new" "$apps/mimeinfo.cache"
fi
