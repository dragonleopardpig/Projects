# usage: test-seed-localsend-tray.sh <seed-localsend-tray.sh>
set -euo pipefail
script=$1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
p=$t/app/shared_preferences.json
on='."flutter.ls_minimize_to_tray"'
run() { bash -euo pipefail "$script" "$p"; }

# LocalSend never started: the file is made with the setting on.
run
[ "$(jq "$on" "$p")" = true ]

# Already used: the setting is added, the rest and the file mode are kept.
printf '{"flutter.ls_alias":"A"}' > "$p"
chmod 600 "$p"
run
[ "$(jq "$on" "$p")" = true ]
[ "$(jq -r '."flutter.ls_alias"' "$p")" = A ]
[ "$(stat -c %a "$p")" = 600 ]

# Switched off in LocalSend's Settings: stays off.
printf '{"flutter.ls_minimize_to_tray":false}' > "$p"
run
[ "$(cat "$p")" = '{"flutter.ls_minimize_to_tray":false}' ]

# A file jq cannot read is left alone and does not fail the activation.
printf '{broken' > "$p"
run
[ "$(cat "$p")" = '{broken' ]

echo "seed-localsend-tray: ok"
