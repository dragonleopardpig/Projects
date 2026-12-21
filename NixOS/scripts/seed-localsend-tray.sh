# Closing LocalSend's window (Mod+K, or its close button) must hide it to the
# tray, not quit it.  That is LocalSend's own setting, off by default.  Written
# only while the setting is absent, so a later choice in LocalSend's Settings
# stays.
#
# usage: seed-localsend-tray <path to LocalSend's shared_preferences.json>
prefs=$1
key=flutter.ls_minimize_to_tray

if [ -s "$prefs" ]; then
  # A file that has the setting, or that jq cannot read, is left alone.
  jq -e --arg k "$key" 'type == "object" and (has($k) | not)' "$prefs" >/dev/null 2>&1 || exit 0
  cp -p "$prefs" "$prefs.new" # keeps the mode: the file holds the app's private key
  jq -c --arg k "$key" '.[$k] = true' "$prefs" > "$prefs.new"
else
  mkdir -p "$(dirname "$prefs")"
  jq -cn --arg k "$key" '{($k): true}' > "$prefs.new"
fi
mv "$prefs.new" "$prefs"
